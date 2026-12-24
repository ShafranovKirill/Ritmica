defmodule RitmicaWeb.LocationBookingLive do
  @moduledoc false
  use Phoenix.LiveView, log: false
  use Gettext, backend: Ritmica.Gettext
  alias Ritmica.{Organizations, Publication}

  alias RitmicaWeb.{
    AdminFields,
    BranchSettingsNavigation,
    NetworkWorkspace,
    PublicationNavigation,
    StudioNavigation
  }

  alias RitmicaWeb.BookingAppearance
  @colors ~w(icon_color button_color gradient_color)

  @impl true
  def mount(_, _, socket) do
    {:ok,
     allow_upload(socket, :cover,
       accept: ~w(.png .jpg .jpeg .webp),
       max_file_size: 10_000_000,
       auto_upload: true,
       progress: &progress/3
     )}
  end

  @impl true
  def handle_params(params, _, socket), do: {:noreply, load(socket, params)}

  defp load(socket, params) do
    Publication.clear_preview()

    socket =
      Enum.reduce(
        socket.assigns.uploads.cover.entries,
        socket,
        &cancel_upload(&2, :cover, &1.ref)
      )

    socket =
      assign(socket,
        device: "phone",
        preview_open: false,
        editing_gradient: false,
        pending: nil,
        task: nil,
        frame: nil,
        preview: nil,
        errors: %{}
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
          summary = page |> Map.take([:visible, :url, :reason]) |> Map.put(:status, :viewer)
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
      pending: nil,
      preview: nil,
      task: nil
    )
  end

  @impl true
  def handle_info(:workplace_access_changed, socket),
    do: {:noreply, load(socket, socket.assigns.params)}

  @impl true
  def handle_event(
        event,
        %{"settings" => attrs} = params,
        %{assigns: %{page: %{status: :editor}} = a} = socket
      )
      when event in ["change", "save"] and is_map(attrs) do
    forbidden = ~w(branch branch_id form form_id org organization_id)

    if event == "save" and (a.task != nil or a.uploads.cover.entries != []) do
      {:noreply,
       socket
       |> assign(notice: gettext("Дождитесь обработки фотографии."))
       |> push_event("editor:invalid", %{id: "publication-settings"})}
    else
      if Enum.any?(forbidden, &(Map.has_key?(params, &1) or Map.has_key?(attrs, &1))) do
        {:noreply, denied(socket)}
      else
        apply_settings(socket, a, event, attrs, params)
      end
    end
  end

  def handle_event(
        "open-preview",
        _,
        %{assigns: %{page: %{status: :editor}, preview: token}} = socket
      )
      when is_binary(token),
      do: {:noreply, assign(socket, preview_open: true)}

  def handle_event("close-preview", _, socket),
    do: {:noreply, assign(socket, preview_open: false)}

  def handle_event("device", %{"value" => device}, socket) when device in ~w(phone desktop),
    do: {:noreply, assign(socket, device: device)}

  def handle_event(
        "cover-frame",
        %{"form" => key, "frame" => frame},
        %{assigns: %{page: %{status: :editor}, branch: branch}} = socket
      ) do
    if key == to_string(branch.id),
      do: {:noreply, assign(socket, frame: frame, task: nil)},
      else: {:noreply, socket}
  end

  def handle_event("remove-media", _, %{assigns: %{page: %{status: :editor}}} = socket) do
    {:noreply,
     socket
     |> assign(task: nil, pending: nil, frame: nil)
     |> update(:values, &Map.put(&1, "cover", nil))
     |> preview()}
  end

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

  def handle_event("save", %{}, socket),
    do: {:noreply, push_event(socket, "editor:invalid", %{id: "publication-settings"})}

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp progress(:cover, %{done?: true} = entry, %{assigns: %{page: %{status: :editor}}} = socket) do
    frame = socket.assigns.frame
    ref = make_ref()
    bytes = consume_uploaded_entry(socket, entry, fn %{path: path} -> {:ok, File.read!(path)} end)

    {:noreply,
     socket
     |> assign(frame: nil, task: ref, notice: nil)
     |> start_async(ref, fn -> Publication.prepare_cover(bytes, frame) end)}
  end

  defp progress(_, _, socket), do: {:noreply, socket}

  @impl true
  def handle_async(ref, result, %{assigns: %{task: ref, page: %{status: :editor}}} = socket) do
    socket = assign(socket, task: nil)

    case result do
      {:ok, {:ok, asset}} ->
        {:noreply,
         socket
         |> assign(pending: asset)
         |> update(:values, &Map.put(&1, "cover", asset.id))
         |> preview()}

      {:ok, {:error, reason}} ->
        {:noreply, assign(socket, notice: BookingAppearance.error(reason))}

      _ ->
        {:noreply, assign(socket, notice: BookingAppearance.error(:failed))}
    end
  end

  def handle_async(_, _, socket), do: {:noreply, socket}

  defp preview(%{assigns: %{page: %{status: :editor} = page} = a} = socket) do
    case Publication.configure_location(page.draft, a.values) do
      {:ok, content} ->
        token =
          if connected?(socket),
            do:
              Publication.put_preview(
                {a.actor, a.org.id, :location},
                {a.branch.id, page.form, page.revision, Map.put(content, "booking_page", true),
                 a.pending}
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
             values,
             a.pending
           ) do
        {:ok, page} ->
          {:noreply,
           socket
           |> assign(
             page: page,
             pending: nil,
             values: page.values,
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
            <:action :if={@live_action == :staff && @page && @org.role == :owner && @page.reason != :block_disabled}>
              <.link id="configure-booking" class="work-button work-primary" navigate={PublicationNavigation.settings_path(@org.id, @branch.id)}>
                {gettext("Настроить онлайн-запись")}
              </.link>
            </:action>
            <:action :if={@page && @page.status == :editor}>
              <span :if={@values != @page.values} class="work-hint booking-unsaved" role="status">
                {gettext("Есть несохранённые изменения")}
              </span>
              <SaladUI.Button.button
                id="location-preview-trigger"
                type="button"
                variant="outline"
                class="work-button work-outline"
                aria-haspopup="dialog"
                phx-click="open-preview"
                disabled={!@preview || !!@task}
              >
                {gettext("Предпросмотр")}
              </SaladUI.Button.button>
              <SaladUI.Button.button
                type="submit"
                form="publication-settings"
                class="work-button work-primary"
                disabled={!!@task || (!@page.new && @values == @page.values)}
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
            <.access_card :if={@page} org={@org} page={@page} values={@values} branch={@branch} />
            <div :if={@page && @page.status == :editor} class="booking-design">
              <.cover_card org={@org} branch={@branch} values={@values} preview={@preview} uploads={@uploads} task={@task} />
              <form
                data-server-dirty={to_string(@values != @page.values || !!@task)}
                id="publication-settings"
                data-admin-editor
                data-editor-key={"location-#{@org.id}-#{@branch.id}"}
                phx-change="change"
                phx-submit="save"
                class="admin-stack"
              >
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
          </main>
        </div>
        <.preview_dialog :if={@page && @preview_open && @preview}
          org={@org} branch={@branch} device={@device} errors={@errors} preview={@preview} />
        <.leave_dialog :if={@live_action != :staff} />
      </div>
    </div>
    """
  end

  defp access_card(assigns) do
    ~H"""
    <SaladUI.Card.card class="work-card admin-card admin-stack booking-access">
      <div class="admin-heading">
        <h2>{@branch.name}</h2>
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
      <p :if={@page.status == :editor && @values["visible"] != to_string(@page.visible)} role="status" class="work-hint">
        {if @page.visible,
          do: gettext("После сохранения клиенты смогут открыть страницу, но не смогут записаться."),
          else: gettext("Сейчас запись выключена. Она станет доступна после сохранения.")}
      </p>
      <div :if={@page.url} data-copy-group class="booking-address">
        <div class="work-field">
          <SaladUI.Input.input id="publication-link" aria-label={gettext("Ссылка локации")} readonly value={@page.url} />
        </div>
        <div class="admin-actions">
          <SaladUI.Button.button type="button" variant="outline" class="work-button work-outline" data-copy-field="publication-link">{gettext("Скопировать")}</SaladUI.Button.button>
          <a class="work-button work-outline" href={@page.url} target="_blank" rel="noopener">{gettext("Открыть")}</a>
        </div>
        <span data-copy-feedback role="status"></span>
      </div>
      <p :if={@page[:empty]}>{gettext("Нет доступных услуг")}</p>
      <p :if={@page.reason == :block_disabled}>{gettext("Модуль онлайн-записи отключён для компании.")}</p>
      <p :if={@page.reason == :missing_path}>{gettext("Путь локации ещё не назначен.")}</p>
      <p :if={@page.reason == :address_not_ready}>{gettext("Платформа ещё не подтвердила доступность поддомена.")}</p>
      <p :if={@page.reason == :missing_address}>{gettext("Платформа ещё не назначила адрес локации.")}</p>
      <p :if={@page.reason == :catalog_closed}>{gettext("Публичный каталог компании закрыт.")}</p>
      <p :if={@page.reason == :unpublished}>{gettext("Страница по этому адресу ещё не опубликована.")}</p>
      <p :if={@page.status == :review}>
        {gettext("Требуется сверить прежние настройки этой локации. Публикации сохранены без изменений.")}
      </p>
      <div :if={@page.status == :editor && @org.role == :owner} class="booking-details admin-stack">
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
          <div>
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
      </div>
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

  defp cover_card(assigns) do
    ~H"""
    <% media = @preview && @values["cover"] && "/panel/companies/#{@org.id}/booking-media/location-#{@preview}/#{@values["cover"]}" %>
    <SaladUI.Card.card class="work-card admin-card admin-stack booking-cover">
      <h2>{gettext("Фоновое изображение")}</h2>
      <div id={"page-cover-#{@branch.id}"} phx-hook="PageCover" data-form={@branch.id} class="admin-stack">
        <RitmicaWeb.PhotoUpload.crop_dialog id="page-cover" cover />
        <img :if={media} alt={gettext("Обложка страницы записи")} src={media <> "/480"}
          srcset={media <> "/480 480w, " <> media <> "/960 960w"} sizes="(max-width: 760px) 90vw, 36rem"
          width="400" height="237" />
        <p class="work-hint">{gettext("Рекомендованная ширина: 1900px")} · {gettext("JPG, PNG или WebP до 10 МБ")}</p>
        <form phx-change="upload-media" id="page-cover-upload">
          <.live_file_input upload={@uploads.cover} hidden />
          <p :for={problem <- upload_errors(@uploads.cover)} role="alert">
            {BookingAppearance.error(problem)}
          </p>
        </form>
        <p data-gallery-error role="alert"></p>
        <RitmicaWeb.Loading.skeleton
          :if={@task}
          type={:cards}
          visible_label
          label={gettext("Обработка фотографии…")}
        />
        <div class="admin-actions">
          <SaladUI.Button.button
            type="button"
            variant="outline" class="work-button work-outline"
            data-cover-new
            disabled={!!@task}
          >
            {if @values["cover"], do: gettext("Заменить"), else: gettext("Загрузить обложку")}
          </SaladUI.Button.button>
          <SaladUI.Button.button
            :if={@values["cover"]}
            type="button"
            variant="outline" class="work-button work-outline"
            data-cover-original={media && media <> "/original"}
            disabled={!media || !!@task}
          >
            {gettext("Изменить кадр")}
          </SaladUI.Button.button>
          <SaladUI.Button.button
            :if={@values["cover"]}
            type="button"
            variant="outline" class="work-button work-outline"
            phx-click="remove-media"
            phx-value-kind="cover"
            disabled={!!@task}
          >
            {gettext("Убрать")}
          </SaladUI.Button.button>
        </div>
      </div>
    </SaladUI.Card.card>
    """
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
