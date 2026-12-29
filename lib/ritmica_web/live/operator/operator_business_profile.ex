defmodule RitmicaWeb.OperatorBusinessProfile do
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext
  alias RitmicaWeb.AdminFields

  def mode_options,
    do: [
      {gettext("Мастер · Работаю один, открываю время сам"), "master"},
      {gettext("Компания · Команда, расписание по сменам"), "pro"}
    ]

  def mode_label(:master), do: gettext("Мастер")
  def mode_label(:pro), do: gettext("Компания")

  @impl true
  def mount(socket),
    do:
      {:ok,
       allow_upload(socket, :logo,
         accept: ~w(.png .jpeg .jpg .webp),
         max_entries: 1,
         max_file_size: 5 * 1024 * 1024
       )}

  @impl true
  def update(%{data: data} = assigns, socket) do
    profile = data.settings.profile
    branch = Enum.find(data.branches, & &1.default)

    socket =
      socket
      |> assign(assigns)
      |> assign(profile: profile, branch: branch)
      |> assign_new(:original_zone, fn -> branch && branch.time_zone end)
      |> assign_new(:values, fn ->
        Map.new(
          ~w(name phone email),
          &{&1, Map.get(profile, String.to_existing_atom(&1))}
        )
        |> Map.merge(%{
          "name" => data.organization.name,
          "time_zone" => (branch && branch.time_zone) || "Europe/Moscow"
        })
      end)
      |> assign_new(:errors, fn -> %{} end)
      |> assign_new(:error, fn -> nil end)

    {:ok, socket}
  end

  @impl true
  def handle_event("change", params, socket),
    do: {:noreply, assign(socket, values: Map.merge(socket.assigns.values, params))}

  def handle_event("cancel-logo", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :logo, ref)}

  def handle_event("save", params, %{assigns: a} = socket) do
    result =
      with {:ok, _} <- RitmicaWeb.WorkplaceAuth.current(a.token, "operator", a.actor) do
        save(socket, Map.put(params, "previous_zone", a.original_zone))
      end

    case result do
      {:ok, _} ->
        send(self(), {:business_settings_saved, a.data.organization.id})
        {:noreply, socket}

      error ->
        message =
          case error do
            {:error, {:stale, _}} ->
              gettext("Профиль уже изменился. Откройте его заново.")

            {:error, :stale_revision} ->
              gettext("Часовой пояс уже изменился. Откройте профиль заново.")

            {:error, :invalid_logo} ->
              gettext("Выберите PNG, JPEG или WebP до 5 МБ.")

            _ ->
              gettext("Не удалось сохранить. Проверьте поля и доступ.")
          end

        {:noreply,
         assign(socket,
           values: Map.merge(a.values, params),
           errors: AdminFields.errors(error),
           error: message
         )}
    end
  end

  defp save(%{assigns: a} = socket, params) do
    persist = fn attrs ->
      Ritmica.Organizations.save_owner_setup(
        a.actor,
        a.data.organization.id,
        a.profile.setup_revision,
        attrs
      )
    end

    params =
      Map.take(
        params,
        ~w(name phone email time_zone previous_zone instagram_url vk_url telegram_url yandex_url)
      )

    case a.uploads.logo.entries do
      [] ->
        persist.(params)

      [%{valid?: true, done?: true}] ->
        [result] =
          consume_uploaded_entries(socket, :logo, fn %{path: path}, _ ->
            result = persist.(Map.put(params, "logo_data", File.read!(path)))
            if match?({:ok, _}, result), do: {:ok, result}, else: {:postpone, result}
          end)

        result

      _ ->
        {:error, :invalid_logo}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id} class="admin-stack admin-editor">
      <RitmicaWeb.WorkplaceControls.alert :if={@error}>{@error}</RitmicaWeb.WorkplaceControls.alert>
      <form id="operator-business-profile" phx-change="change" phx-submit="save" phx-target={@myself} class="work-card admin-card admin-stack" novalidate>
        <RitmicaWeb.Settings.section title={if @data.organization.mode == :master, do: gettext("Данные мастера"), else: gettext("Данные компании")}
          description={gettext("Название и рабочие контакты кабинета.")}>
          <RitmicaWeb.Settings.field id="operator-profile-name" name="name" label={if @data.organization.mode == :master, do: gettext("Название кабинета мастера"), else: gettext("Название компании")}
            description={gettext("Отображается в списке кабинетов.")} required value={@values["name"]} error={@errors["name"]} />
          <RitmicaWeb.Settings.field id="operator-profile-phone" name="phone" type="tel" label={gettext("Рабочий телефон")}
            description={gettext("Номер для связи по рабочим вопросам.")} value={@values["phone"]} error={@errors["phone"]} />
          <RitmicaWeb.Settings.field id="operator-profile-email" name="email" type="email"
            label={if @data.organization.mode == :master, do: gettext("Контактная почта мастера"), else: gettext("Контактная почта компании")}
            description={gettext("Адрес для деловой переписки.")} value={@values["email"]} error={@errors["email"]} />
        </RitmicaWeb.Settings.section>
        <RitmicaWeb.LocationLinks.booking_links :if={@branch && @data.organization.mode == :master && @profile.setup_step == :complete} values={@values} errors={@errors} branch={@branch} />
        <.live_component :if={@profile.setup_owner_id && @data.organization.mode == :master} module={RitmicaWeb.TimeZoneField} id="operator-master-zone" value={@values["time_zone"]} error={@errors["time_zone"]} />
        <img :if={@profile.logo_url && @uploads.logo.entries == []} src={@profile.logo_url} alt={if @data.organization.mode == :master, do: gettext("Логотип мастера"), else: gettext("Логотип компании")} width="80" />
        <SaladUI.Label.label class="work-button work-outline gallery-upload">{gettext("Загрузить логотип до 5 МБ")}<.live_file_input upload={@uploads.logo} class="work-sr-only" /></SaladUI.Label.label>
        <div :for={entry <- @uploads.logo.entries} class="admin-actions"><.live_img_preview :if={entry.valid?} entry={entry} width="80" /><p :if={!entry.valid?} role="alert">{gettext("Выберите PNG, JPEG или WebP до 5 МБ.")}</p><RitmicaWeb.WorkplaceControls.button type="button" variant="outline" phx-click="cancel-logo" phx-target={@myself} phx-value-ref={entry.ref}>{gettext("Убрать файл")}</RitmicaWeb.WorkplaceControls.button></div>
        <p :if={@errors["logo_url"]} role="alert">{@errors["logo_url"]}</p>
        <div class="admin-actions">
          <RitmicaWeb.WorkplaceControls.save_button>{gettext("Сохранить профиль")}</RitmicaWeb.WorkplaceControls.save_button>
          <RitmicaWeb.WorkplaceControls.action_link patch={@cancel} variant="outline">{gettext("Отмена")}</RitmicaWeb.WorkplaceControls.action_link>
        </div>
      </form>
    </section>
    """
  end
end
