defmodule RitmicaWeb.LocationBookingLive do
  @moduledoc false
  use Phoenix.LiveView, log: false
  use Gettext, backend: Ritmica.Gettext
  alias Ritmica.{Organizations, Publication}
  alias RitmicaWeb.{AdminFields, NetworkWorkspace, PublicationNavigation, StudioNavigation}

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
         true <- PublicationNavigation.enabled?(org),
         {:ok, branches} <- Organizations.list_branches(actor, org_id) do
      socket = assign(socket, org: org, branches: branches)

      with {:ok, id} <- PublicationNavigation.resolve(actor, org_id, branches, params),
           %{} = branch <- Enum.find(branches, &(&1.id == id)),
           {:ok, page} <- Publication.location_page(actor, org_id, id) do
        assign(socket, branch: branch, page: page, values: page[:values]) |> preview()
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

  def handle_event("visibility", _, %{assigns: %{page: %{status: :editor}} = a} = socket) do
    apply_settings(
      socket,
      a,
      "change",
      %{"visible" => to_string(a.values["visible"] != "true")},
      %{}
    )
  end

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
        "add" -> %{"gradient_color" => "#515151"}
        "remove" -> %{"gradient_color" => ""}
        "reset" -> Map.new(@colors, &{&1, ""})
        _ -> %{}
      end

    {:noreply, socket |> update(:values, &Map.merge(&1, fields)) |> preview()}
  end

  def handle_event("save", %{}, socket),
    do: {:noreply, push_event(socket, "editor:invalid", %{id: "publication-settings"})}

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp progress(:cover, %{done?: true} = entry, socket) do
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
      Map.merge(a.values, Map.take(attrs, Map.keys(headings(a.org)) ++ @colors ++ ["visible"]))

    values =
      case params["_target"] do
        ["sample_" <> key = name] when key in @colors -> Map.put(values, key, params[name])
        _ -> values
      end

    socket = assign(socket, values: values, notice: nil)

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
          section={:publication}
        />
        <div class="work-workspace">
          <AdminFields.page_header heading_id="publication-title" title={gettext("Онлайн-запись")}>
            <:action :if={@page && @page.status == :editor}>
              <SaladUI.Button.button
                type="submit"
                form="publication-settings"
                class="work-button work-primary"
                disabled={!!@task || (!@page.new && @values == @page.values)}
              >
                {gettext("Сохранить")}
              </SaladUI.Button.button>
            </:action>
          </AdminFields.page_header>
          <main class="work-main admin-main admin-stack">
            <p :if={@page && @page.status == :editor && @values != @page.values} class="work-hint">
              {gettext("Есть несохранённые изменения")}
            </p>
            <p :if={@notice} role="status">{@notice}</p>
            <div :if={@page} class="admin-stack">
              <nav class="admin-tabs" aria-label={gettext("Онлайн-запись")}>
                <.link navigate={PublicationNavigation.path(@org.id, @branch.id)} aria-current="page">
                  {gettext("Страница")}
                </.link>
                <.link
                  :if={@org.role == :owner}
                  navigate={
                    StudioNavigation.availability_path(@org.id, @branch.id, %{"via" => "booking"})
                  }
                >
                  {gettext("Правила записи")}
                </.link>
              </nav>
              <SaladUI.Card.card class="work-card admin-card admin-stack">
                <div class="work-actions">
                  <SaladUI.Button.button :if={@page.status == :editor} type="button" class="work-button work-outline"
                    role="switch" id="location-visible" aria-label={gettext("Онлайн-запись")}
                    aria-checked={@values["visible"]} phx-click="visibility">
                    {gettext("Онлайн-запись")} · {if @values["visible"] == "true", do: gettext("Включена"), else: gettext("Выключена")}
                  </SaladUI.Button.button>
                  <span :if={@page.status != :editor || @values["visible"] != to_string(@page.visible)} role="status">{if @page.visible, do: gettext("Онлайн-запись включена"), else: gettext("Онлайн-запись выключена")}</span>
                </div>
                <p :if={@page[:empty]}>{gettext("Нет доступных услуг")}</p>
                <p :if={@page.reason == :missing_path}>{gettext("Путь локации ещё не назначен.")}</p>
                <p :if={@page.reason == :address_not_ready}>{gettext("Платформа ещё не подтвердила доступность поддомена.")}</p>
                <p :if={@page.reason == :missing_address}>{gettext("Платформа ещё не назначила адрес локации.")}</p>
                <p :if={@page.reason == :catalog_closed}>{gettext("Публичный каталог компании закрыт.")}</p>
                <p :if={@page.reason == :unpublished}>{gettext("Страница по этому адресу ещё не опубликована.")}</p>
                <div :if={@page.url} data-copy-group class="admin-stack">
                  <SaladUI.Input.input id="publication-link" aria-label={gettext("Ссылка локации")} readonly value={@page.url} />
                  <div class="work-actions">
                    <a class="work-button work-outline" href={@page.url} target="_blank" rel="noopener">{gettext("Открыть")}</a>
                    <SaladUI.Button.button type="button" class="work-button work-outline" data-copy-field="publication-link">{gettext("Скопировать")}</SaladUI.Button.button>
                    <span data-copy-feedback role="status"></span>
                  </div>
                </div>
                <p :if={@page.status == :review}>
                  {gettext(
                    "Требуется сверить прежние настройки этой локации. Публикации сохранены без изменений."
                  )}
                </p>
              </SaladUI.Card.card>
              <div
                :if={@page.status == :editor}
                id={"location-workbench-#{@branch.id}"}
                class="publication-workbench publication-with-preview"
                phx-hook="PublicationWorkbench"
                data-location-editor
              >
                <SaladUI.Button.button
                  type="button"
                  class="work-button work-outline publication-mobile-switch"
                  data-preview-switch
                  aria-controls="publication-live-preview"
                  aria-expanded="false"
                >
                  {gettext("Предпросмотр")}
                </SaladUI.Button.button>
                <div class="admin-stack publication-settings-pane" data-editor-pane>
                  <SaladUI.Card.card class="work-card admin-card admin-stack">
                    <h2>{gettext("Фоновое изображение")}</h2>
                    <div
                      id={"page-cover-#{@branch.id}"}
                      phx-hook="PageCover"
                      data-form={@branch.id}
                      class="admin-stack"
                    >
                      <RitmicaWeb.PhotoUpload.crop_dialog id="page-cover" cover />
                      <% cover = @values["cover"] %>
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
                          class="work-button work-outline"
                          data-cover-new
                          disabled={!!@task}
                        >
                          {if cover, do: gettext("Заменить"), else: gettext("Загрузить обложку")}
                        </SaladUI.Button.button>
                        <SaladUI.Button.button
                          :if={cover}
                          type="button"
                          class="work-button work-outline"
                          data-cover-original={"/panel/companies/#{@org.id}/booking-media/location-#{@preview}/#{cover}/original"}
                          disabled={!!@task}
                        >
                          {gettext("Изменить кадр")}
                        </SaladUI.Button.button>
                        <SaladUI.Button.button
                          :if={cover}
                          type="button"
                          class="work-button work-outline"
                          phx-click="remove-media"
                          phx-value-kind="cover"
                          disabled={!!@task}
                        >
                          {gettext("Убрать")}
                        </SaladUI.Button.button>
                      </div>
                    </div>
                    <p class="work-hint">{gettext("Рекомендованная ширина: 1900px")}</p>
                  </SaladUI.Card.card>
                  <form
                    data-server-dirty={to_string(@values != @page.values || !!@task)}
                    id="publication-settings"
                    data-admin-editor
                    data-editor-key={"location-#{@org.id}-#{@branch.id}"}
                    phx-change="change"
                    phx-submit="save"
                    class="admin-stack"
                  >
                    <AdminFields.field
                      :for={{key, options} <- headings(@org)}
                      type="select"
                      name={"settings[#{key}]"}
                      label={hd(options)}
                      value={@values[key]}
                      options={Enum.map(options, &{&1, &1})}
                    />
                    <SaladUI.Card.card class="work-card admin-card admin-stack">
                      <h2>{gettext("Цвета")}</h2>
                      <div
                        :for={
                          {key, label} <- [
                            {"icon_color", gettext("Цвет иконок")},
                            {"button_color", gettext("Цвет кнопок")},
                            {"gradient_color", gettext("Второй цвет")}
                          ]
                        }
                        :if={key != "gradient_color" || @values[key] != ""}
                        class="admin-form-grid"
                      >
                        <AdminFields.field
                          type="color"
                          name={"sample_#{key}"}
                          label={label}
                          value={
                            if @values[key] in [nil, ""] || @errors[key],
                              do: "#292929",
                              else: @values[key]
                          }
                        />
                        <AdminFields.field
                          name={"settings[#{key}]"}
                          label="HEX"
                          value={@values[key]}
                          placeholder="#292929"
                          error={@errors[key]}
                        />
                      </div>
                      <div class="admin-actions">
                        <SaladUI.Button.button
                          type="button"
                          class="work-button work-outline"
                          phx-click="page-colors"
                          value={if @values["gradient_color"] == "", do: "add", else: "remove"}
                        >
                          {if @values["gradient_color"] == "",
                            do: gettext("Добавить второй цвет"),
                            else: gettext("Убрать второй цвет")}
                        </SaladUI.Button.button>
                        <SaladUI.Button.button
                          type="button"
                          class="work-button work-outline"
                          phx-click="page-colors"
                          value="reset"
                        >
                          {gettext("Сбросить цвета")}
                        </SaladUI.Button.button>
                      </div>
                    </SaladUI.Card.card>
                  </form>
                  <SaladUI.Card.card
                    :if={@org.role == :owner}
                    class="work-card admin-card admin-stack"
                  >
                    <p>
                      {gettext("Язык страницы")} · {cond do
                        @org.booking_english == true -> "Русский / English"
                        @org.booking_english == false -> "Русский"
                        @page.draft["bilingual"] -> "Русский / English"
                        @page.draft["locale"] == "en" -> "English"
                        true -> "Русский"
                      end}
                      <.link class="work-inline-link" navigate={StudioNavigation.path(@org.id,"languages",@branch.id,%{"via"=>"booking"})}>{gettext("Настройки → Языки")}</.link>
                    </p>
                    <p>
                      {gettext(
                        "Изменения цен, контактов и доступа в общих карточках могут сразу повлиять на запись в нескольких локациях."
                      )}
                    </p>
                    <div class="admin-actions">
                      <.link
                        :for={
                          {anchor, title} <- [
                            {"main", gettext("Название и телефон")},
                            {"location", gettext("Адрес и карта")},
                            {"photos", gettext("Описание и фото")}
                          ]
                        }
                        class="work-inline-link"
                        navigate={StudioNavigation.path(@org.id,"branches",@branch.id,%{"via"=>"booking"}) <> "#branch-#{anchor}-#{@branch.id}"}
                      >
                        {title}
                      </.link>
                      <.link
                        class="work-inline-link"
                        navigate={
                          StudioNavigation.path(@org.id, "services", @branch.id, %{"via" => "booking"})
                        }
                      >
                        {gettext("Услуги")}
                      </.link>
                      <.link
                        :if={@org.mode != :master}
                        class="work-inline-link"
                        navigate={
                          NetworkWorkspace.path(@org.id, :team, @branch.id, %{"via" => "booking"})
                        }
                      >
                        {gettext("Сотрудники")}
                      </.link>
                      <.link
                        class="work-inline-link"
                        navigate={
                          NetworkWorkspace.path(@org.id, "settings/profile", @branch.id, %{
                            "via" => "booking"
                          })
                        }
                      >
                        {gettext("Профиль")}
                      </.link>
                      <.link
                        class="work-inline-link"
                        navigate={
                          StudioNavigation.path(@org.id, "branches", @branch.id, %{"via" => "booking"})
                        }
                      >
                        {gettext("Настройки локации")}
                      </.link>
                    </div>
                  </SaladUI.Card.card>
                </div>
                <aside
                  id="publication-live-preview"
                  class="work-card admin-card admin-stack publication-preview-pane"
                >
                  <div class="admin-actions">
                    <SaladUI.Button.button
                      :for={
                        {device, title} <- [{"phone", gettext("Телефон")}, {"desktop", gettext("ПК")}]
                      }
                      type="button"
                      class="work-button work-outline"
                      phx-click="device"
                      value={device}
                      aria-pressed={to_string(device == @device)}
                    >
                      {title}
                    </SaladUI.Button.button>
                  </div>
                  <p :if={@errors != %{}} role="status">
                    {gettext("В предпросмотре последнее доступное состояние.")}
                  </p>
                  <BookingAppearance.preview
                    :if={@preview}
                    role={:staff}
                    org={@org.id}
                    form={"location-" <> @preview}
                    name={@branch.name}
                    editor
                    options={%{"container" => @device}}
                  />
                </aside>
              </div>
            </div>
          </main>
        </div>
        <.leave_dialog />
      </div>
    </div>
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
