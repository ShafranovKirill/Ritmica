defmodule RitmicaWeb.StudioLive.StaffEditor do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1]
  import RitmicaWeb.WorkplaceLayout, only: [role_label: 1, role_label: 2]
  alias Ritmica.{Access, Catalog, Permissions, Workplace}
  alias Ritmica.Media
  alias RitmicaWeb.AdminFields

  @impl true
  def mount(socket), do: {:ok, socket}

  @impl true
  def update(input, socket) do
    if Map.has_key?(socket.assigns, :values) do
      {:ok, assign(socket, context: input.context, data: input.data)}
    else
      %{data: data, context: context, person: person, member: member, pending: pending} = input
      assigned = if person, do: data.assignments[person.id] || [], else: []
      grants = if member, do: data.grants[member.id] || [], else: []

      scope =
        cond do
          member && member.all_branches -> "organization"
          member && Enum.sort(grants) != Enum.sort(assigned) -> "custom"
          true -> "selected"
        end

      login =
        if member do
          case Workplace.staff_login_settings(context.actor, context.org, member.account_id) do
            {:ok, info} -> info
            _ -> %{email: "", editable: false}
          end
        else
          %{email: "", editable: true}
        end

      role = member || pending

      values = %{
        "name" => input.name,
        "position" => person && person.position,
        "specialization" => person && person.specialization,
        "schedule_color" => person && person.schedule_color,
        "booking_visible" => is_nil(person) or person.booking_visible,
        "public_description" => person && person.public_description,
        "role" => if(role, do: to_string(Permissions.profile(role)), else: "none"),
        "access_method" => "invite",
        "email" => login.email,
        "scope" => scope,
        "branch_ids" => Enum.map(assigned, &to_string/1),
        "grant_ids" => Enum.map(grants, &to_string/1)
      }

      {:ok,
       socket
       |> assign(input)
       |> assign(
         values: values,
         assigned: assigned,
         standalone: not is_nil(member) and is_nil(person),
         grants: grants,
         login: login,
         errors: %{},
         notice: nil,
         review: nil,
         photo: nil,
         upload_id: nil,
         photo_status: photo_status(context, person)
       )}
    end
  end

  @impl true
  def handle_event("validate", params, socket) do
    socket = select_profile(socket, params)
    {:noreply, assign(socket, review: nil, errors: %{}, notice: nil)}
  end

  def handle_event("photo:" <> event, params, socket) do
    context = socket.assigns.context

    case RitmicaWeb.WorkplaceAuth.current(context.token, "staff", context.actor) do
      {:ok, _} -> handle_photo_event(event, params, socket)
      _ -> photo_error(socket)
    end
  end

  def handle_event("save", _, %{assigns: %{upload_id: id}} = socket) when not is_nil(id) do
    invalid(socket, {:invalid_field, :photo})
  end

  def handle_event("save", params, socket) do
    socket = select_profile(socket, params)
    %{context: context, person: person, assigned: assigned, values: values} = socket.assigns
    selected = ids(values["branch_ids"])

    with {:ok, actor} <- RitmicaWeb.WorkplaceAuth.current(context.token, "staff", context.actor),
         {:ok, _} <- Access.authorize(context.actor, context.org, :manage) do
      if person && assigned -- selected != [] && is_nil(socket.assigns.review) do
        case Catalog.preview_assignments(
               actor,
               context.org,
               :performer,
               person.id,
               selected,
               Ritmica.Revision.of(person)
             ) do
          {:ok, preview} -> {:noreply, assign(socket, review: preview, notice: nil)}
          {:error, reason} -> invalid(socket, reason)
        end
      else
        case persist(socket.assigns, values, selected, params["password"] || "") do
          {:ok, _} ->
            send(self(), {:studio_saved, context.scope})
            {:noreply, push_event(socket, "editor:saved", %{id: socket.assigns.form_id})}

          {:error, reason} ->
            invalid(socket, reason)
        end
      end
    else
      _ -> invalid(socket, :forbidden)
    end
  end

  defp handle_photo_event("start", params, socket) do
    %{context: context, person: person} = socket.assigns

    case Media.start_upload(context.actor, context.org, person && person.id, %{
           mime_type: params["mime_type"],
           size: params["size"],
           crop: params["crop"]
         }) do
      {:ok, upload} ->
        {:reply, %{ok: true, upload: upload}, assign(socket, :upload_id, upload.id)}

      {:error, _} ->
        photo_error(socket)
    end
  end

  defp handle_photo_event("confirm", %{"id" => id}, %{assigns: %{upload_id: id}} = socket)
       when is_binary(id) do
    %{context: context, person: person} = socket.assigns

    case Media.confirm_upload(context.actor, context.org, person && person.id, id) do
      {:ok, _} ->
        {:reply, %{ok: true}, assign(socket, photo: {:upload, id}, upload_id: nil)}

      {:error, _} ->
        photo_error(assign(socket, :upload_id, nil))
    end
  end

  defp handle_photo_event("original", _, socket) do
    %{context: context, person: person} = socket.assigns

    with %{id: id} <- person,
         %{active: %{id: asset_id, crop: crop}} <- photo_status(context, person),
         {:ok, url} <- Media.original_url(context.actor, context.org, id, asset_id) do
      {:reply, %{ok: true, url: url, crop: Map.put(crop, "asset_id", asset_id)}, socket}
    else
      _ -> photo_error(socket)
    end
  end

  defp handle_photo_event("recrop", %{"crop" => crop}, socket) when is_map(crop) do
    if socket.assigns.person do
      {:reply, %{ok: true}, assign(socket, :photo, {:recrop, crop})}
    else
      photo_error(socket)
    end
  end

  defp handle_photo_event("cancel-upload", _, socket),
    do: {:reply, %{ok: true}, assign(socket, :upload_id, nil)}

  defp handle_photo_event("discard", _, socket),
    do: {:reply, %{ok: true}, assign(socket, photo: nil, upload_id: nil)}

  defp handle_photo_event("status", _, socket) do
    status = photo_status(socket.assigns.context, socket.assigns.person)
    {:reply, %{ok: true}, assign(socket, :photo_status, status)}
  end

  defp handle_photo_event("retry", _, socket) do
    %{context: context, person: person, photo_status: status} = socket.assigns

    with %{id: performer_id} <- person,
         %{pending: %{id: asset_id, status: :failed}} <- status,
         {:ok, _} <- Media.retry(context.actor, context.org, performer_id, asset_id) do
      {:reply, %{ok: true}, assign(socket, :photo_status, photo_status(context, person))}
    else
      _ -> photo_error(socket)
    end
  end

  defp handle_photo_event(_, _, socket), do: photo_error(socket)

  defp photo_status(context, %{id: id}) do
    case Media.status(context.actor, context.org, id) do
      {:ok, status} -> status
      _ -> %{active: nil, pending: nil}
    end
  end

  defp photo_status(_, _), do: %{active: nil, pending: nil}

  defp current_photo(context, %{id: id}, %{active: %{id: asset}}),
    do: "/panel/companies/#{context.org}/staff/#{id}/photos/#{asset}/admin"

  defp current_photo(_, person, _), do: person && person.thumbnail_data

  defp photo_error(socket), do: {:reply, %{ok: false}, socket}

  # An existing account may acquire a performer role by linking its existing
  # catalog profile. Reload profile fields when the user chooses the card.
  defp select_profile(socket, params) do
    a = socket.assigns
    values = merge_values(socket, params)

    target =
      if a.standalone &&
           Ritmica.SaveStaff.own_profile_role?(values["role"], a.data.org.role_policies),
         do: values["profile_id"] || "",
         else: ""

    if target != (a.values["profile_id"] || "") do
      person = Enum.find(available_profiles(a.data), &(to_string(&1.id) == target))
      assigned = if person, do: a.data.assignments[person.id] || [], else: []

      updated =
        Map.merge(Map.delete(values, "translations"), %{
          "profile_id" => target,
          "name" => if(person, do: person.name, else: a.name),
          "position" => person && person.position,
          "specialization" => person && person.specialization,
          "schedule_color" => person && person.schedule_color,
          "booking_visible" => is_nil(person) or person.booking_visible,
          "public_description" => person && person.public_description,
          "branch_ids" => Enum.map(assigned, &to_string/1)
        })

      assign(socket,
        person: person,
        values: updated,
        assigned: assigned,
        photo: nil,
        upload_id: nil,
        photo_status: photo_status(a.context, person)
      )
    else
      assign(socket, :values, values)
    end
  end

  defp available_profiles(data),
    do:
      Enum.filter(
        data.performers,
        &(is_nil(&1.account_id) and is_nil(&1.dismissed_at) and not &1.archived and
            !Map.has_key?(data.pending_by_performer, &1.id))
      )

  defp merge_values(socket, params) do
    Map.merge(
      socket.assigns.values,
      Map.take(
        params,
        ~w(name position specialization translations schedule_color booking_visible public_description role access_method email scope branch_ids grant_ids profile_id)
      )
    )
  end

  defp ids(values) when is_list(values),
    do: values |> Enum.reject(&(&1 == "")) |> Enum.map(&AdminFields.id/1) |> Enum.uniq()

  defp ids(_), do: [nil]

  defp invalid(socket, reason) do
    errors =
      case reason do
        :weak_password -> %{"password" => RitmicaWeb.StudioErrors.error_message(reason)}
        :invalid_email -> %{"email" => RitmicaWeb.StudioErrors.error_message(reason)}
        _ -> AdminFields.errors({:error, reason})
      end

    {:noreply,
     socket
     |> assign(
       errors: errors,
       review: nil,
       notice: if(errors == %{}, do: RitmicaWeb.StudioErrors.error_message(reason))
     )
     |> push_event("editor:invalid", %{id: socket.assigns.form_id})}
  end

  defp persist(a, values, branches, password) do
    state =
      a
      |> Map.take([
        :context,
        :member,
        :person,
        :standalone,
        :name,
        :photo,
        :review,
        :pending,
        :login,
        :grants
      ])
      |> Map.put(:role_policies, a.data.org.role_policies)

    Ritmica.SaveStaff.save(
      state,
      Map.update(values, "grant_ids", [nil], &ids/1),
      branches,
      password
    )
  end

  defp impact_path(org, _branch, %{type: :visit, id: id}, day) do
    RitmicaWeb.JournalPaths.visit_path(org, id, %{"day" => day})
  end

  defp impact_path(org, branch, row, day) do
    RitmicaWeb.GroupNavigation.session_path(org, branch.id, row.id, %{"day" => day})
  end

  defp staff_role_options(member, policies) do
    roles = Permissions.editable_roles(policies)
    options = Enum.map(roles, &{role_label(&1, policies), to_string(&1)})

    if member,
      do: options,
      else: [{gettext("Без доступа в кабинет"), "none"}, {role_label(:owner), "owner"} | options]
  end

  defp branches(assigns) do
    ~H"""
    <fieldset class="admin-options"><legend>{@label}</legend>
      <input type="hidden" name={@name <> "[]"} value="" />
      <SaladUI.Label.label :for={branch <- @branches}>
        <RitmicaWeb.WorkplaceControls.checkbox name={@name <> "[]"} value={branch.id} checked={to_string(branch.id) in @selected} />
        {branch.name}
      </SaladUI.Label.label>
    </fieldset>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <form id={@form_id} class="admin-stack staff-editor-form" phx-target={@myself} phx-change="validate" phx-submit="save" data-admin-editor data-editor-key={@id}>
      <% sections = [
        {"identity", gettext("Основное"), ~w(name position specialization translations)},
        {"work", gettext("Место работы"), ~w(branch_ids schedule_color)},
        {"access", gettext("Доступ в кабинет"), ~w(role profile_id scope grant_ids email address password)},
        {"public", gettext("Данные для клиентов"), ~w(booking_visible photo photo_data public_description)}
      ] %>
      <AdminFields.section_nav sections={for {key, label, fields} <- sections, do: {@id <> "-" <> key, label, Enum.any?(fields, &@errors[&1])}} />
      <SaladUI.Card.card id={@id <> "-identity"} tabindex="-1" class="work-card admin-stack catalog-field-group">
        <h3>{gettext("Основное")}</h3>
        <.field name="name" label={gettext("Имя сотрудника")} value={@values["name"]} required maxlength="160" error={@errors["name"]} />
        <RitmicaWeb.BookingTranslation.field context={@context} prefix={@id <> "-" <> to_string(@person && @person.id)} values={@values} errors={@errors} record={@person} field="name" label={gettext("Имя сотрудника")} />
        <div class="staff-editor-fields">
          <div class="admin-stack">
            <.field name="position" label={gettext("Должность")} value={@values["position"]} maxlength="160" error={@errors["position"]} />
            <RitmicaWeb.BookingTranslation.field context={@context} prefix={@id <> "-" <> to_string(@person && @person.id)} values={@values} errors={@errors} record={@person} field="position" label={gettext("Должность")} />
          </div>
          <div class="admin-stack">
            <.field name="specialization" label={gettext("Специализация")} value={@values["specialization"]} maxlength="160" error={@errors["specialization"]} />
            <RitmicaWeb.BookingTranslation.field context={@context} prefix={@id <> "-" <> to_string(@person && @person.id)} values={@values} errors={@errors} record={@person} field="specialization" label={gettext("Специализация")} />
          </div>
        </div>
      </SaladUI.Card.card>
      <SaladUI.Card.card id={@id <> "-work"} tabindex="-1" class="work-card admin-stack catalog-field-group">
        <h3>{gettext("Место работы")}</h3>
        <.branches name="branch_ids" label={gettext("Где работает сотрудник")} branches={@data.branches} selected={@values["branch_ids"]} />
        <p class="work-hint">{gettext("Эти назначения определяют, где сотрудника можно поставить в расписание. Доступ в кабинет настраивается отдельно.")}</p>
        <AdminFields.schedule_palette id={@id <> "-color"} value={@values["schedule_color"]} sample={@values["name"]} error={@errors["schedule_color"]} />
      </SaladUI.Card.card>
      <SaladUI.Card.card id={@id <> "-access"} tabindex="-1" class="work-card admin-stack catalog-field-group">
        <h3>{gettext("Доступ в кабинет")}</h3>
        <.field :if={!@pending && !(@member && @member.role == :owner)} id={@id <> "-role"} name="role" type="select" label={gettext("Роль")} value={@values["role"]}
          options={staff_role_options(@member, @data.org.role_policies)} error={@errors["role"]} />
        <p :if={@values["role"] == "none"} class="work-hint">{gettext("Сотрудника можно назначать на услуги и добавлять в расписание без учётной записи.")}</p>
        <.field :if={@standalone && Ritmica.SaveStaff.own_profile_role?(@values["role"], @data.org.role_policies)} id={@id <> "-profile"} name="profile_id" type="select" label={gettext("Карточка сотрудника")} value={@values["profile_id"] || ""} options={[{gettext("Новая карточка"), ""} | AdminFields.options(available_profiles(@data))]} />
        <p :if={@pending}>{role_label(Permissions.profile(@pending), @data.org.role_policies)} {gettext("Ожидает принятия")} {@pending.recipient}</p>
        <p :if={@member && @member.role == :owner}>{role_label(:owner)} {gettext("Вся компания")}</p>
        <div :if={!@pending && @values["role"] != "none"} class="admin-stack">
          <.field :if={@values["role"] != "owner"} id={@id <> "-scope"} name="scope" type="select" label={gettext("Доступ к локациям")} value={@values["scope"]}
            options={[{gettext("Все места работы"), "selected"}, {gettext("Вся компания"), "organization"}, {gettext("Выбрать отдельно"), "custom"}]} />
          <.branches :if={@values["role"] != "owner" && @values["scope"] == "custom"} name="grant_ids" label={gettext("Локации для доступа в кабинет")} branches={@data.branches} selected={@values["grant_ids"]} />
          <div :if={@login.editable} class="staff-editor-fields">
            <.field name="email" label={gettext("Почта для входа")} type="email" value={@values["email"]} required autocomplete="off" error={@errors["email"] || @errors["address"]} />
            <.field :if={@member && @values["role"] != "owner"} name="password" label={gettext("Новый пароль")} type="password" autocomplete="new-password" maxlength="512" error={@errors["password"]} />
          </div>
          <AdminFields.new_login_fields :if={@login.editable && !@member} id={@id <> "-login"} method={@values["access_method"]} error={@errors["password"]} />
          <p :if={!@login.editable && @login.email not in [nil, ""]} class="work-hint">{gettext("Почта для входа")} {@login.email}</p>
        </div>
      </SaladUI.Card.card>
      <SaladUI.Card.card id={@id <> "-public"} tabindex="-1" class="work-card admin-stack catalog-field-group">
        <h3>{gettext("Данные для клиентов")}</h3>
        <div :if={:online_booking in @data.org.enabled_blocks} class="catalog-booking-setting">
          <SaladUI.Label.label class="service-toggle">
            <RitmicaWeb.WorkplaceControls.checkbox name="booking_visible" role="switch" value="true"
              aria-describedby={@id <> "-booking-scope"} checked={@values["booking_visible"] in [true, "true"]} />
            {gettext("Показывать сотрудника в онлайн-записи")}
          </SaladUI.Label.label>
          <p class="work-hint" id={@id <> "-booking-scope"}>{gettext("Для всех назначенных локаций.")}</p>
          <% visible = @values["booking_visible"] in [true, "true"] %>
          <% changed = @person && @person.booking_visible != visible %>
          <div :if={changed || !visible} class="catalog-booking-impact" role="status">
            <p :if={changed}>
              <strong>{gettext("Уже действует")}</strong> · {if @person.booking_visible, do: gettext("видимость включена"), else: gettext("сотрудник скрыт")}
            </p>
            <p :if={changed || !@person}>
              <strong>{gettext("После сохранения")}</strong> · {if visible, do: gettext("видимость будет включена"), else: gettext("сотрудник будет скрыт")}
            </p>
            <p :if={!visible}>{gettext("Клиенты не смогут записаться к сотруднику через сайт или виджет. Будущие визиты, назначения, график, цены и фото сохранятся.")}</p>
          </div>
        </div>
        <RitmicaWeb.PhotoUpload.photo_upload
          id={@id <> "-photo-" <> to_string(@person && @person.id)}
          preset={:employee_photo}
          target={@myself}
          name={@values["name"] || ""}
          photo={current_photo(@context, @person, @photo_status)}
          status={@photo_status}
        />
        <p :if={@errors["photo"] || @errors["photo_data"]} role="alert" class="admin-error">{gettext("Не удалось сохранить фотографию. Проверьте загрузку и попробуйте снова.")}</p>
        <RitmicaWeb.RichDescription.editor id={@id <> "-description-" <> to_string(@person && @person.id)}
          name="public_description" label={gettext("Описание для онлайн-записи")}
          value={@values["public_description"]} error={@errors["public_description"]} />
        <RitmicaWeb.BookingTranslation.field context={@context} prefix={@id <> "-" <> to_string(@person && @person.id)} values={@values} errors={@errors} record={@person} field="public_description" label={gettext("Описание для онлайн-записи")} rich />
      </SaladUI.Card.card>
      <div :if={@review} class="admin-stack" role="status">
        <p>{gettext("Подтвердите снятие сотрудника с выбранных локаций. Уже созданные записи сохранятся.")}</p>
        <ul><li :for={row <- @review.rows}>
          <% branch = Enum.find(@data.branches, &(&1.id == row.branch_id)) %>
          <% local = DateTime.shift_zone!(row.starts_at, branch.time_zone) %>
          <.link class="work-inline-link" navigate={impact_path(@context.org, branch, row, DateTime.to_date(local))}>
            {branch.name} {Calendar.strftime(local, "%d.%m.%Y %H:%M")} {if row.type == :visit, do: gettext("Визит"), else: gettext("Занятие")} №{row.id}
          </.link>
        </li></ul>
      </div>
      <RitmicaWeb.WorkplaceControls.toast :if={@notice} kind="error">{@notice}</RitmicaWeb.WorkplaceControls.toast>
      <footer class="form-save-bar">
        <SaladUI.Button.button type="submit" disabled={not is_nil(@upload_id)} class="work-button work-primary" phx-disable-with={gettext("Сохраняем…")}>{if @review, do: gettext("Подтвердить назначения"), else: gettext("Сохранить")}</SaladUI.Button.button>
      </footer>
    </form>
    """
  end
end
