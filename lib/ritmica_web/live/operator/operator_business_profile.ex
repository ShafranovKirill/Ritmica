defmodule RitmicaWeb.OperatorBusinessProfile do
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext
  alias Ritmica.Organizations.OwnerSetup
  alias RitmicaWeb.AdminFields

  def mode_options,
    do: [
      {gettext("Master · Работаю один, открываю время сам"), "master"},
      {gettext("Pro · Команда, расписание по сменам"), "pro"}
    ]

  def mode_label(%{settings: %{profile: %{setup_owner_id: nil}}}),
    do: gettext("Прежний порядок расписания")

  def mode_label(%{organization: %{mode: :master}}), do: "Master"
  def mode_label(%{organization: %{mode: :pro}}), do: "Pro"
  def mode_label(_), do: gettext("Режим ещё не выбран")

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
      |> assign(profile: profile)
      |> assign_new(:original_zone, fn -> branch && branch.time_zone end)
      |> assign_new(:values, fn ->
        Map.new(
          ~w(owner_kind name country phone email tax_id),
          &{&1, Map.get(profile, String.to_existing_atom(&1))}
        )
        |> Map.merge(
          Map.new(OwnerSetup.director_names(profile), fn {key, value} ->
            {Atom.to_string(key), value}
          end)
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

  def handle_event(event, params, %{assigns: a} = socket) when event in ["mode", "save"] do
    result =
      with {:ok, %{account_id: actor}} when actor == a.actor <-
             Ritmica.Workplace.authenticate(a.token, "operator") do
        if event == "mode" do
          OwnerSetup.operator_mode(
            actor,
            a.data.organization.id,
            a.profile.setup_revision,
            params["mode"]
          )
        else
          save(socket, Map.put(params, "previous_zone", a.original_zone))
        end
      end

    case result do
      {:ok, _} ->
        send(self(), :business_settings_saved)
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
      OwnerSetup.operator_save(a.actor, a.data.organization.id, a.profile.setup_revision, attrs)
    end

    params =
      Map.take(
        params,
        ~w(name director_last_name director_first_name director_patronymic country phone email tax_id owner_kind time_zone previous_zone)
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
      <SaladUI.Card.card class="work-card admin-card admin-stack">
        <h2>{gettext("Режим работы")} · {mode_label(@data)}</h2>
        <p :if={@profile.setup_owner_id && @data.organization.mode == :master}>{gettext("Мастер сам открывает интервалы для записи.")}</p>
        <p :if={@profile.setup_owner_id && @data.organization.mode == :pro}>{gettext("Клиенты записываются на свободное время в сменах команды.")}</p>
        <p :if={!@profile.setup_owner_id}>{gettext("Организация использует прежние правила расписания. Выбор нового режима требует проверки действующих записей.")}</p>
        <form :if={@profile.setup_step == :mode} phx-submit="mode" phx-target={@myself} class="admin-stack">
          <AdminFields.field name="mode" type="select" label={gettext("Выберите режим работы")} required options={[{gettext("Выберите режим"), ""} | mode_options()]} />
          <SaladUI.Button.button class="work-button work-primary">{gettext("Продолжить к профилю")}</SaladUI.Button.button>
        </form>
        <dl class="operator-facts"><div><dt>{gettext("Владелец кабинета")}</dt><dd :for={owner <- @data.settings.owners}>{owner.name} {owner.email}</dd><dd :if={@data.settings.owners == []}>{gettext("Не назначен")}</dd></div></dl>
      </SaladUI.Card.card>
      <p :if={@error} class="work-alert" role="alert">{@error}</p>
      <form :if={@profile.setup_step != :mode} id="operator-business-profile" phx-change="change" phx-submit="save" phx-target={@myself} class="work-card admin-card admin-stack" novalidate>
        <h2>{gettext("Профиль и реквизиты")}</h2>
        <AdminFields.field name="name" label={gettext("Название организации")} required value={@values["name"]} error={@errors["name"]} />
        <AdminFields.field name="owner_kind" type="select" label={gettext("Вид владельца")} value={@values["owner_kind"]} required error={@errors["owner_kind"]} options={[{gettext("Выберите вид владельца"),""},{gettext("Физлицо"),"individual"},{gettext("Самозанятый"),"self_employed"},{gettext("ИП"),"sole_trader"},{gettext("Юрлицо"),"legal_entity"}]} />
        <div class="staff-editor-fields">
          <AdminFields.field name="tax_id" label={gettext("ИНН")} required={@values["owner_kind"] == "legal_entity"} value={@values["tax_id"]} error={@errors["tax_id"]} />
          <AdminFields.field name="country" label={gettext("Страна")} value={@values["country"]} error={@errors["country"]} />
        </div>
        <div role="group" aria-labelledby="operator-director-heading" class="admin-stack">
          <h3 id="operator-director-heading">{gettext("Руководитель")}</h3>
          <div class="staff-editor-fields">
            <AdminFields.field :for={{key, label} <- [{"director_last_name", gettext("Фамилия")}, {"director_first_name", gettext("Имя")}, {"director_patronymic", gettext("Отчество")}]} name={key} label={label} value={@values[key]} error={@errors[key]} />
          </div>
        </div>
        <div class="staff-editor-fields operator-profile-contacts">
          <div>
            <AdminFields.field name="phone" type="tel" label={gettext("Рабочий телефон")} value={@values["phone"]} error={@errors["phone"]} />
          </div>
          <div>
            <AdminFields.field name="email" type="email" label={gettext("Контактная почта организации")} value={@values["email"]} error={@errors["email"]} />
          </div>
        </div>
        <.live_component :if={@profile.setup_owner_id && @data.organization.mode == :master} module={RitmicaWeb.TimeZoneField} id="operator-master-zone" value={@values["time_zone"]} error={@errors["time_zone"]} />
        <img :if={@profile.logo_url && @uploads.logo.entries == []} src={@profile.logo_url} alt={gettext("Логотип организации")} width="80" />
        <SaladUI.Label.label class="work-button work-outline gallery-upload">{gettext("Загрузить логотип до 5 МБ")}<.live_file_input upload={@uploads.logo} class="work-sr-only" /></SaladUI.Label.label>
        <div :for={entry <- @uploads.logo.entries} class="admin-actions"><.live_img_preview :if={entry.valid?} entry={entry} width="80" /><p :if={!entry.valid?} role="alert">{gettext("Выберите PNG, JPEG или WebP до 5 МБ.")}</p><SaladUI.Button.button type="button" class="work-button work-outline" variant="outline" phx-click="cancel-logo" phx-target={@myself} phx-value-ref={entry.ref}>{gettext("Убрать файл")}</SaladUI.Button.button></div>
        <p :if={@errors["logo_url"]} role="alert">{@errors["logo_url"]}</p>
        <SaladUI.Button.button class="work-button work-primary" phx-disable-with={gettext("Сохраняем…")}>{gettext("Сохранить профиль")}</SaladUI.Button.button>
      </form>
      <SaladUI.Card.card :if={@profile.setup_step == :complete} class="work-card admin-card admin-stack">
        <h2>{gettext("Дальнейшая настройка")}</h2>
        <p>{next_label(@data.settings.next)}</p>
        <.link :if={@data.organization.mode == :pro} patch={"/operator/organizations/#{@data.organization.id}?tab=branches"} class="work-inline-link">{gettext("Филиалы организации")}</.link>
        <div :if={@data.organization.mode == :pro} class="admin-stack">
          <div :for={branch <- @data.branches} class="admin-row">
            <div><strong>{branch.name}</strong><p class="work-hint">{branch.time_zone}</p></div>
            <form action={"/operator/organizations/#{@data.organization.id}/enter"} method="post" class="admin-actions">
              <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
              <input type="hidden" name="branch" value={branch.id} />
              <SaladUI.Button.button name="section" value="branch" variant="outline" class="work-button work-outline">{gettext("Настройки филиала")}</SaladUI.Button.button>
              <SaladUI.Button.button name="section" value="schedule" variant="outline" class="work-button work-outline">{gettext("График смен")}</SaladUI.Button.button>
            </form>
          </div>
        </div>
        <form action={"/operator/organizations/#{@data.organization.id}/enter"} method="post" class="admin-actions">
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <SaladUI.Button.button :for={{dest,label} <- destinations(@data.organization.mode,@data.branches)} name="section" value={dest} variant="outline" class="work-button work-outline">{label}</SaladUI.Button.button>
        </form>
      </SaladUI.Card.card>
    </section>
    """
  end

  defp destinations(:master, _),
    do: [
      {"master_profile", gettext("Профиль мастера")},
      {"services", gettext("Услуги")},
      {"journal", gettext("Календарь мастера")}
    ]

  defp destinations(_, _), do: [{"team", gettext("Команда")}, {"services", gettext("Услуги")}]

  defp next_label(step),
    do:
      Map.get(
        %{
          create_branch: gettext("Следующий шаг — создать первый филиал."),
          create_staff: gettext("Следующий шаг — добавить сотрудника."),
          create_category: gettext("Следующий шаг — создать категорию услуг."),
          create_service: gettext("Следующий шаг — добавить услугу."),
          open_window: gettext("Следующий шаг — открыть время для записи."),
          set_schedule: gettext("Следующий шаг — указать смены."),
          enable_booking: gettext("Следующий шаг — включить онлайн-запись в модулях."),
          preview_booking: gettext("Следующий шаг — проверить и опубликовать онлайн-запись.")
        },
        step,
        gettext("Организация готова к работе.")
      )
end
