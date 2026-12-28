defmodule RitmicaWeb.LocationBookingLive do
  @moduledoc false
  use Phoenix.LiveView, log: false
  use Gettext, backend: Ritmica.Gettext
  alias Ritmica.{Organizations, PublicBooking, Publication}

  alias RitmicaWeb.{
    AdminFields,
    BranchSettingsNavigation,
    LocationBookingCheck,
    NetworkWorkspace,
    PublicationNavigation,
    StudioNavigation
  }

  alias RitmicaWeb.BookingAppearance
  @colors ~w(icon_color button_color gradient_color)

  @impl true
  def handle_params(params, _, socket) do
    socket = load(socket, params)

    if connected?(socket) && params["booking_return"] == "1",
      do: {:noreply, open_check(socket, params)},
      else: {:noreply, socket}
  end

  defp load(socket, params) do
    Publication.clear_preview()

    socket =
      assign(socket,
        device: "phone",
        preview_open: false,
        editing_gradient: false,
        preview: nil,
        errors: %{},
        check: nil
      )

    actor = socket.assigns.actor
    org_id = AdminFields.id(params["org"])

    socket =
      assign(socket,
        params: params,
        org: nil,
        branches: [],
        branch: nil,
        page: nil,
        values: nil,
        notice: nil
      )

    with {:ok, orgs} <- Organizations.list_for_account(actor),
         %{id: ^org_id} = org <- Enum.find(orgs, &(&1.id == org_id)),
         enabled = PublicationNavigation.enabled?(org),
         true <- enabled or (socket.assigns.live_action == :staff and org.role == :owner),
         true <- socket.assigns.live_action != :booking_settings or org.role == :owner,
         {:ok, branches} <- Organizations.list_branches(actor, org_id) do
      socket = assign(socket, org: org, branches: branches)

      with {:ok, id} <- PublicationNavigation.resolve(actor, org_id, branches, params),
           %{} = branch <- Enum.find(branches, &(&1.id == id)),
           {:ok, page} <- location_page(enabled, actor, org_id, id) do
        if socket.assigns.live_action == :staff do
          summary =
            page
            |> Map.take([:visible, :url, :reason, :empty, :new])
            |> Map.put(:status, if(page[:status] == :review, do: :review, else: :viewer))

          assign(socket, branch: branch, page: summary)
        else
          assign(socket, branch: branch, page: page, values: page[:values]) |> preview()
        end
      else
        {:error, :choose_location} ->
          assign(socket, notice: gettext("Выберите локацию в боковом меню."))

        _ ->
          denied(socket)
      end
    else
      _ -> denied(socket)
    end
  end

  defp location_page(true, actor, org, id), do: Publication.location_page(actor, org, id)

  defp location_page(false, _, _, _),
    do: {:ok, %{visible: false, url: nil, reason: :block_disabled}}

  defp denied(socket) do
    Publication.clear_preview()

    assign(socket,
      org: nil,
      branches: [],
      branch: nil,
      page: nil,
      values: nil,
      notice: gettext("Нет доступа к странице."),
      preview: nil,
      preview_open: false,
      check: nil
    )
  end

  @impl true
  def handle_info(:workplace_access_changed, socket),
    do: {:noreply, refresh_booking_state(socket)}

  @impl true
  def handle_event(
        event,
        %{"settings" => attrs} = params,
        %{assigns: %{page: %{status: :editor}} = a} = socket
      )
      when event in ["change", "save"] and is_map(attrs) do
    forbidden = ~w(branch branch_id form form_id org organization_id)

    if Enum.any?(forbidden, &(Map.has_key?(params, &1) or Map.has_key?(attrs, &1))) do
      {:noreply, denied(socket)}
    else
      apply_settings(socket, a, event, attrs, params)
    end
  end

  def handle_event(
        "open-preview",
        _,
        %{assigns: %{page: %{status: :editor}, preview: token, check: check}} = socket
      )
      when is_binary(token) do
    if check && check.open,
      do: {:noreply, socket},
      else: {:noreply, assign(socket, preview_open: true)}
  end

  def handle_event("close-preview", _, socket),
    do: {:noreply, assign(socket, preview_open: false)}

  def handle_event("device", %{"value" => device}, socket) when device in ~w(phone desktop),
    do: {:noreply, assign(socket, device: device)}

  def handle_event(
        "page-colors",
        %{"value" => action},
        %{assigns: %{page: %{status: :editor}}} = socket
      ) do
    fields =
      case action do
        "add" -> %{"gradient_color" => Publication.Branding.default_color("gradient_color")}
        "remove" -> %{"gradient_color" => ""}
        "reset" -> Publication.Branding.page_colors(%{})
        _ -> %{}
      end

    {:noreply,
     socket
     |> assign(editing_gradient: action == "add")
     |> update(:values, &Map.merge(&1, fields))
     |> preview()}
  end

  def handle_event("open-booking-check", _, socket),
    do: {:noreply, open_check(socket, %{})}

  def handle_event("close-booking-check", _, %{assigns: %{check: %{} = check}} = socket),
    do: {:noreply, assign(socket, check: %{check | open: false, task: nil})}

  def handle_event(event, %{"check_id" => raw_id, "check" => params}, socket)
      when event in ["booking-check-change", "booking-check-submit"] and is_map(params) do
    case socket.assigns.check do
      %{id: id, open: true} = check ->
        if AdminFields.id(raw_id) == id do
          selection = LocationBookingCheck.selection(check.options, params)

          check =
            if selection != check.selection do
              %{
                check
                | selection: selection,
                  result: nil,
                  task: nil,
                  checked_at: nil,
                  date_error: nil
              }
            else
              check
            end

          socket = assign(socket, check: check)

          requested_performer = AdminFields.id(params["performer"])

          if event == "booking-check-submit" && !check.task &&
               (socket.assigns.org.mode == :master || requested_performer == selection.performer),
             do: {:noreply, check_time(socket, check)},
             else: {:noreply, socket}
        else
          {:noreply, socket}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("save", %{}, socket),
    do: {:noreply, push_event(socket, "editor:invalid", %{id: "publication-settings"})}

  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def handle_async({:booking_time, _} = name, result, socket) do
    case socket.assigns.check do
      %{task: ^name, open: true} = check ->
        booking_checked(socket, check, result)

      _ ->
        {:noreply, socket}
    end
  end

  defp open_check(%{assigns: %{page: %{} = page, preview_open: false} = a} = socket, params) do
    if LocationBookingCheck.can_check?(page) do
      case PublicBooking.check_options(a.actor, a.org.id, a.branch.id) do
        {:ok, options} ->
          resume =
            if params == %{} && a.check do
              %{
                "booking_service" => to_string(a.check.selection.service),
                "booking_performer" => to_string(a.check.selection.performer),
                "booking_day" => a.check.selection.day
              }
            else
              params
            end

          check = LocationBookingCheck.start(a.branch, options, resume)

          check =
            case a.check do
              %{options: ^options, selection: selection, result: {:ok, _} = result} = previous
              when selection == check.selection ->
                %{check | result: result, checked_at: previous.checked_at}

              _ ->
                check
            end

          assign(socket, check: check)

        {:error, reason} when reason in [:forbidden, :block_disabled, :not_visible] ->
          refresh_booking_state(socket)

        _ ->
          check = LocationBookingCheck.start(a.branch, [], params)
          assign(socket, check: %{check | result: {:error, :unavailable}})
      end
    else
      socket
    end
  end

  defp open_check(socket, _), do: socket

  defp check_time(%{assigns: a} = socket, check) do
    today = LocationBookingCheck.local_today(a.branch)

    with %{service_id: service, performer_id: performer} <- LocationBookingCheck.pair(check),
         {:ok, day} <- Date.from_iso8601(check.selection.day),
         true <- Date.compare(day, today) != :lt do
      request = {:booking_time, make_ref()}
      %{actor: actor, org: %{id: org}, branch: %{id: branch}} = a

      socket
      |> assign(check: %{check | task: request, result: nil, date_error: nil})
      |> start_async(request, fn ->
        PublicBooking.check_time(actor, org, branch, service, performer, day)
      end)
    else
      _ ->
        assign(socket,
          check: %{
            check
            | date_error: gettext("Выберите сегодняшний день или более позднюю дату.")
          }
        )
        |> push_event("editor:invalid", %{id: "booking-check-form"})
    end
  end

  defp booking_checked(socket, _, {:ok, {:error, reason}})
       when reason in [:forbidden, :block_disabled, :not_visible],
       do: {:noreply, refresh_booking_state(socket)}

  defp booking_checked(%{assigns: a} = socket, check, async_result) do
    with {:ok, %{url: url, visible: true, reason: nil} = page} <-
           Publication.location_page(a.actor, a.org.id, a.branch.id),
         true <- url == a.page.url && !page[:new] && page[:status] != :review,
         true <- a.page.status != :editor || a.page.stamp == page.stamp do
      result =
        case async_result do
          {:ok, {:ok, %{time: _, payment: _}} = result} -> result
          {:ok, {:error, reason}} when reason in [:no_pair, :no_time] -> {:error, reason}
          _ -> {:error, :unavailable}
        end

      moment =
        DateTime.utc_now()
        |> DateTime.shift_zone!(a.branch.time_zone)
        |> Calendar.strftime("%d.%m.%Y %H:%M")

      {:noreply, assign(socket, check: %{check | result: result, task: nil, checked_at: moment})}
    else
      _ -> {:noreply, refresh_booking_state(socket)}
    end
  end

  defp refresh_booking_state(%{assigns: a} = socket) do
    updated = load(socket, a.params)

    case {a, updated.assigns} do
      {%{page: %{status: :editor, values: saved} = previous, values: draft, branch: %{id: id}},
       %{page: %{status: :editor} = current, branch: %{id: id}}}
      when draft != saved ->
        notice =
          if previous.stamp != current.stamp || previous.url != current.url ||
               previous.reason != current.reason do
            gettext(
              "Настройки страницы изменились. Ваш черновик сохранён в редакторе. Сверьте его с действующей версией."
            )
          else
            a.notice
          end

        updated
        |> assign(
          page: %{current | stamp: previous.stamp},
          values: draft,
          editing_gradient: a.editing_gradient,
          notice: notice
        )
        |> preview()

      _ ->
        updated
    end
  end

  defp preview(%{assigns: %{page: %{status: :editor} = page} = a} = socket) do
    case Publication.configure_location(page.draft, a.values) do
      {:ok, content} ->
        token =
          if connected?(socket),
            do:
              Publication.put_preview(
                {a.actor, a.org.id, :location},
                {a.branch.id, page.form, page.revision, Map.put(content, "booking_page", true),
                 nil}
              )

        assign(socket, preview: token, errors: %{})

      {:error, {:invalid_branding, errors}} ->
        assign(socket, errors: errors)

      _ ->
        assign(socket, notice: gettext("Проверьте настройки страницы."))
    end
  end

  defp preview(socket), do: socket

  defp apply_settings(socket, a, event, attrs, params) do
    values =
      Map.merge(
        a.values,
        Map.take(attrs, Map.keys(headings(a.org)) ++ @colors ++ ~w(visible address_visible))
      )

    values =
      case params["_target"] do
        ["sample_" <> key = name] when key in @colors -> Map.put(values, key, params[name])
        _ -> values
      end

    editing_gradient = a.editing_gradient || a.values["gradient_color"] != ""
    socket = assign(socket, values: values, editing_gradient: editing_gradient, notice: nil)

    if event == "change" do
      case Publication.location_page(a.actor, a.org.id, a.branch.id) do
        {:ok, %{status: :editor}} -> {:noreply, preview(socket)}
        _ -> {:noreply, denied(socket)}
      end
    else
      case Publication.save_location_page(
             a.actor,
             a.org.id,
             a.branch.id,
             a.page.stamp,
             values
           ) do
        {:ok, page} ->
          {:noreply,
           socket
           |> assign(
             page: page,
             values: page.values,
             check: nil,
             editing_gradient: false,
             notice: gettext("Настройки сохранены.")
           )
           |> preview()
           |> push_event("editor:saved", %{id: "publication-settings"})}

        {:error, reason} when reason in [:forbidden, :not_found, :block_disabled] ->
          {:noreply, denied(socket)}

        {:error, reason} ->
          message =
            case reason do
              {:invalid_branding, errors} ->
                List.first(Map.values(errors))

              :stale ->
                gettext(
                  "Страница изменилась в другой вкладке. Ваши правки не записаны. Обновите страницу и повторите изменения."
                )

              :address_not_ready ->
                gettext("Адрес компании ещё не готов.")

              :invalid_settings ->
                gettext("Выберите заголовок из списка.")

              _ ->
                gettext("Не удалось сохранить. Проверьте актуальную версию страницы.")
            end

          {:noreply,
           socket
           |> assign(notice: message)
           |> push_event("editor:invalid", %{id: "publication-settings"})}
      end
    end
  end

  defp headings(org) do
    headings = Publication.Branding.headings()
    if org.mode == :master, do: Map.delete(headings, "performers"), else: headings
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="admin-screen" id="location-booking" phx-hook="AdminForms">
      <div
        id="location-navigation"
        class="work-shell"
        data-unsaved={if @page && @values != @page[:values], do: "true"}
      >
        <RitmicaWeb.WorkplaceSidebar.sidebar
          actor={@actor}
          work_token={@work_token}
          organization={@org}
          branches={@branches}
          branch={@branch}
          section={if @live_action == :staff, do: :publication, else: :booking_settings}
        />
        <div class="work-workspace">
          <% section_nav = @org && (@live_action != :staff && @org.role == :owner) && BranchSettingsNavigation.active(@org, @branch && @branch.id, :booking_settings) %>
          <AdminFields.page_header heading_id="publication-title" title={if section_nav, do: section_nav.title, else: gettext("Онлайн-запись")}>
            <:compact_actions :if={section_nav}>
              <BranchSettingsNavigation.back section={section_nav} />
            </:compact_actions>
            <:action :if={@org && RitmicaWeb.SetupNavigation.active?(@org, @params)}>
              <.link id="setup-return" navigate={RitmicaWeb.SetupNavigation.path(@org.id, @branch && @branch.id)}
                class="work-inline-link work-back-link">{gettext("Вернуться к началу работы")}</.link>
            </:action>
            <:action :if={@live_action == :staff && @page && @org.role == :owner && @page.reason != :block_disabled}>
              <.link id="configure-booking" class="work-button work-primary" navigate={PublicationNavigation.settings_path(@org.id, @branch.id, Map.take(@params, ["via"]))}>
                {gettext("Настроить онлайн-запись")}
              </.link>
            </:action>
            <:action :if={@page && @page.status == :editor}>
              <span :if={@values != @page.values} class="work-hint booking-unsaved" role="status">
                {gettext("Есть несохранённые изменения")}
              </span>
              <SaladUI.Button.button
                id="location-preview-trigger"
                phx-hook="HeaderTabs"
                type="button"
                variant="outline"
                class="work-button work-outline"
                aria-haspopup="dialog"
                phx-click="open-preview"
                disabled={!@preview}
              >
                {gettext("Предпросмотр")}
              </SaladUI.Button.button>
              <SaladUI.Button.button
                type="submit"
                form="publication-settings"
                class="work-button work-primary"
                disabled={!@page.new && @values == @page.values}
              >
                {gettext("Сохранить")}
              </SaladUI.Button.button>
            </:action>
            <:navigation :if={section_nav}>
              <BranchSettingsNavigation.tabs section={section_nav} />
            </:navigation>
          </AdminFields.page_header>
          <main class="work-main admin-main admin-stack">
            <p :if={@notice} role="status">{@notice}</p>
            <% compact_check = @page && @page.status == :editor && LocationBookingCheck.status(@page, @check) == :unchecked %>
            <LocationBookingCheck.summary :if={@page && !compact_check}
              page={@page} org={@org} branch={@branch} check={@check} viewer={@live_action == :staff}
              editor={@page.status == :editor} />
            <.access_card :if={@page && @page.reason != :block_disabled}
              page={@page} values={@values} compact_check={compact_check} />
            <div :if={@page && @page.status == :editor} class="booking-design">
              <form
                data-server-dirty={to_string(@values != @page.values)}
                id="publication-settings"
                data-admin-editor
                data-editor-key={"location-#{@org.id}-#{@branch.id}"}
                phx-change="change"
                phx-submit="save"
                class="admin-stack"
              >
                <SaladUI.Card.card class="work-card admin-card admin-stack">
                  <h2>{gettext("Фотографии на странице")}</h2>
                  <a class="work-inline-link" href={StudioNavigation.path(@org.id, "branches", @branch.id, %{"via" => "booking"}) <> "#branch-photos-#{@branch.id}"}>
                    {gettext("Описание и фото локации")}
                  </a>
                </SaladUI.Card.card>
                <SaladUI.Card.card class="work-card admin-card admin-stack">
                  <h2>{gettext("Адрес для клиентов")}</h2>
                  <label class="service-toggle">
                    <RitmicaWeb.WorkplaceControls.checkbox id="location-address-visible" role="switch" name="settings[address_visible]"
                      value="true" checked={@values["address_visible"] == "true"} aria-checked={@values["address_visible"]}
                      aria-describedby="location-address-hint" />
                    {gettext("Показывать адрес")}
                  </label>
                  <p id="location-address-hint" class="work-hint">{gettext("Скрытие адреса также скрывает карту, подсказку «Как пройти» и ссылку на Яндекс Карты.")}</p>
                </SaladUI.Card.card>
                <SaladUI.Card.card class="work-card admin-card admin-stack">
                  <h2>{gettext("Заголовки разделов")}</h2>
                  <div class="booking-headings">
                    <AdminFields.field
                      :for={{key, options} <- headings(@org)}
                      type="select"
                      name={"settings[#{key}]"}
                      label={hd(options)}
                      value={@values[key]}
                      options={Enum.map(options, &{&1, &1})}
                    />
                  </div>
                </SaladUI.Card.card>
                <.colors values={@values} errors={@errors} gradient={@editing_gradient || @values["gradient_color"] != ""} />
              </form>
            </div>
            <.related_settings :if={@page && @page.status == :editor && @org.role == :owner}
              org={@org} page={@page} branch={@branch} />
          </main>
        </div>
        <LocationBookingCheck.drawer :if={@page && @check && @check.open}
          check={@check} page={@page} org={@org} branch={@branch} viewer={@live_action == :staff}
          dirty={@page.status == :editor && @values != @page.values} />
        <.preview_dialog :if={@page && @preview_open && @preview}
          org={@org} branch={@branch} device={@device} errors={@errors} preview={@preview} />
        <.leave_dialog :if={@live_action != :staff} />
      </div>
    </div>
    """
  end

  defp access_card(assigns) do
    ~H"""
    <SaladUI.Card.card id="booking-status-and-link" class="work-card admin-card admin-stack booking-access">
      <div class="admin-heading">
        <h2 tabindex="-1">{gettext("Статус и ссылка")}</h2>
        <form :if={@page.status == :editor} id="location-visibility" phx-change="change">
          <label class="service-toggle">
            <RitmicaWeb.WorkplaceControls.checkbox id="location-visible" role="switch" name="settings[visible]"
              value="true" checked={@values["visible"] == "true"} aria-checked={@values["visible"]}
              aria-label={gettext("Онлайн-запись")} />
            {if @values["visible"] == "true", do: gettext("Запись включена"), else: gettext("Запись выключена")}
          </label>
        </form>
        <span :if={@page.status != :editor} role="status">
          {if @page.visible, do: gettext("Запись включена"), else: gettext("Запись выключена")}
        </span>
      </div>
      <div :if={@page.status == :editor && @values["visible"] != to_string(@page.visible)} role="status" class="work-hint booking-visibility-change">
        <p><strong>{gettext("Уже действует")}</strong> · {if @page.visible, do: gettext("Видимость записи включена."), else: gettext("Видимость записи выключена.")}</p>
        <p><strong>{gettext("После сохранения")}</strong> · {if @page.visible, do: gettext("Клиенты смогут открыть страницу без возможности записаться."), else: gettext("Клиенты смогут выбрать доступную услугу и время при готовом адресе.")}</p>
      </div>
      <div :if={@page.url} data-copy-group class="booking-address">
        <div class="work-field">
          <RitmicaWeb.WorkplaceControls.input id="publication-link" aria-label={gettext("Ссылка локации")} readonly value={@page.url} />
        </div>
        <div class="admin-actions">
          <SaladUI.Button.button type="button" variant="outline" class="work-button work-outline" data-copy-field="publication-link">{gettext("Скопировать")}</SaladUI.Button.button>
          <a class="work-button work-outline" href={@page.url} target="_blank" rel="noopener">{gettext("Открыть")}</a>
        </div>
        <span data-copy-feedback role="status"></span>
      </div>

      <div :if={@compact_check} class="admin-actions">
        <LocationBookingCheck.trigger />
      </div>
      <p :if={@page.reason == :missing_path}>{gettext("Путь локации ещё не назначен.")}</p>
      <p :if={@page.reason == :address_not_ready}>{gettext("Платформа ещё не подтвердила доступность поддомена.")}</p>
      <p :if={@page.reason == :missing_address}>{gettext("Платформа ещё не назначила адрес локации.")}</p>
      <p :if={@page.reason == :catalog_closed}>{gettext("Публичный каталог компании закрыт.")}</p>
      <p :if={@page.reason == :unpublished}>{gettext("Страница по этому адресу ещё не опубликована.")}</p>

    </SaladUI.Card.card>
    """
  end

  defp related_settings(assigns) do
    ~H"""
    <SaladUI.Card.card class="work-card admin-card admin-stack booking-details">
        <div class="admin-heading">
          <h3 id="booking-related-title">{gettext("Где настроить данные для записи")}</h3>
          <span class="work-hint">{gettext("Язык страницы")} · {language(@org, @page)}</span>
        </div>
        <% via = %{"via" => "booking"} %>
        <nav id="booking-related" class="booking-headings" aria-labelledby="booking-related-title">
          <div>
            <.link class="work-inline-link" navigate={StudioNavigation.path(@org.id, "branches", @branch.id, via) <> "#branch-main-#{@branch.id}"}>
              {gettext("Настройки локации")}
            </.link>
            <p class="work-hint">{gettext("Название, телефон, адрес, описание и фото.")}</p>
          </div>
          <div>
            <.link class="work-inline-link" navigate={StudioNavigation.path(@org.id, "branches", @branch.id, via) <> "#branch-location-#{@branch.id}"}>
              {gettext("Адрес и карта")}
            </.link>
            <p class="work-hint">{gettext("Текст адреса, метка, «Как пройти» и ссылка на Яндекс Карты.")}</p>
          </div>
          <div :if={Ritmica.Permissions.available?(@org, :catalog)}>
            <.link class="work-inline-link" navigate={StudioNavigation.path(@org.id, "services", @branch.id, via)}>
              {gettext("Услуги")}
            </.link>
            <p class="work-hint">{gettext("В карточке услуги откройте «Онлайн-запись» и включите её для всех локаций.")}</p>
          </div>
          <div :if={@org.mode != :master}>
            <.link class="work-inline-link" navigate={NetworkWorkspace.path(@org.id, :team, @branch.id, via)}>
              {gettext("Сотрудники")}
            </.link>
            <p class="work-hint">{gettext("В карточке сотрудника настройте онлайн-запись для всех локаций и добавьте описание.")}</p>
          </div>
          <div>
            <.link class="work-inline-link" navigate={NetworkWorkspace.path(@org.id, "settings/profile", @branch.id, via)}>
              {gettext("Профиль компании")}
            </.link>
            <p class="work-hint">{gettext("Название компании для всех локаций.")}</p>
          </div>
        </nav>
    </SaladUI.Card.card>
    """
  end

  defp language(org, page) do
    cond do
      org.booking_english == true -> "Русский / English"
      org.booking_english == false -> "Русский"
      page.draft["bilingual"] -> "Русский / English"
      page.draft["locale"] == "en" -> "English"
      true -> "Русский"
    end
  end

  defp colors(assigns) do
    ~H"""
    <SaladUI.Card.card class="work-card admin-card admin-stack">
      <h2>{gettext("Цвета")}</h2>
      <div
        :for={
          {key, label} <- [
            {"icon_color", gettext("Цвет иконок")},
            {"button_color", gettext("Цвет кнопок")},
            {"gradient_color", gettext("Градиент кнопок")}
          ]
        }
        :if={key != "gradient_color" || @gradient}
        class="booking-color"
      >
        <AdminFields.field
          type="color"
          name={"sample_#{key}"}
          label={label}
          value={
            if @values[key] in [nil, ""] || @errors[key],
              do: Publication.Branding.default_color(key),
              else: @values[key]
          }
        />
        <AdminFields.field
          name={"settings[#{key}]"}
          label={gettext("HEX · %{name}", name: label)}
          value={@values[key]}
          placeholder={Publication.Branding.default_color(key)}
          error={@errors[key]}
        />
      </div>
      <div class="admin-actions">
        <SaladUI.Button.button
          type="button"
          variant="outline" class="work-button work-outline"
          phx-click="page-colors"
          value={if @gradient, do: "remove", else: "add"}
        >
          {if @gradient, do: gettext("Убрать второй цвет"), else: gettext("Добавить второй цвет")}
        </SaladUI.Button.button>
        <SaladUI.Button.button
          type="button"
          variant="outline" class="work-button work-outline"
          phx-click="page-colors"
          value="reset"
        >
          {gettext("Сбросить цвета")}
        </SaladUI.Button.button>
      </div>
    </SaladUI.Card.card>
    """
  end

  defp preview_dialog(assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.dialog
      id="publication-live-preview"
      phx-hook="GroupSheet"
      data-return-focus="location-preview-trigger"
      class="work-card work-confirm studio-create-dialog studio-create-dialog-large booking-preview-dialog"
      aria-labelledby="location-preview-title"
      data-device={@device}
    >
      <header class="studio-create-dialog-header">
        <h2 id="location-preview-title">{gettext("Предпросмотр")}</h2>
        <div class="admin-actions">
          <SaladUI.Button.button
            :for={{device, title} <- [{"phone", gettext("Телефон")}, {"desktop", gettext("ПК")}]}
            type="button"
            variant={if device == @device, do: "default", else: "outline"}
            class={["work-button", if(device == @device, do: "work-primary", else: "work-outline")]}
            phx-click="device"
            value={device}
            aria-pressed={to_string(device == @device)}
          >
            {title}
          </SaladUI.Button.button>
        </div>
        <SaladUI.Button.button type="button" class="ritmica-dialog-close" aria-label={gettext("Закрыть")}
          data-group-close phx-click="close-preview">
          <span class="work-sr-only">{gettext("Закрыть")}</span>
        </SaladUI.Button.button>
      </header>
      <p :if={@errors != %{}} role="status" class="work-hint">
        {gettext("Исправьте ошибки в цветах. Сейчас показан последний корректный вариант.")}
      </p>
      <BookingAppearance.preview
        role={:staff}
        org={@org.id}
        form={"location-" <> @preview}
        name={@branch.name}
        editor
        options={%{"container" => @device}}
      />
    </RitmicaWeb.WorkplaceControls.dialog>
    """
  end

  def leave_dialog(assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.dialog
      id="location-leave"
      class="work-card work-confirm"
      aria-labelledby="leave-title"
    >
      <h2 id="leave-title">{gettext("Сохранить изменения перед переходом?")}</h2>
      <div class="work-confirm-actions">
        <SaladUI.Button.button type="button" class="work-button work-primary" data-save>
          {gettext("Сохранить и перейти")}
        </SaladUI.Button.button>
        <SaladUI.Button.button
          type="button"
          variant="outline"
          class="work-button work-outline"
          data-discard
        >
          {gettext("Перейти без сохранения")}
        </SaladUI.Button.button>
        <SaladUI.Button.button
          type="button"
          variant="outline"
          class="work-button work-outline"
          data-stay
        >
          {gettext("Продолжить редактирование")}
        </SaladUI.Button.button>
      </div>
    </RitmicaWeb.WorkplaceControls.dialog>
    """
  end
end
