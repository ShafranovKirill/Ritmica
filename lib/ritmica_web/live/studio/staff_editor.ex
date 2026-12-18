defmodule RitmicaWeb.StudioLive.StaffEditor do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1]
  import RitmicaWeb.WorkplaceLayout, only: [role_label: 1, role_label: 2]
  alias Ritmica.{Access, Catalog, Identity, Permissions, Repo, Workplace}
  alias Ritmica.Catalog.Assignments
  alias Ritmica.Media
  alias RitmicaWeb.{AdminFields, StudioLive}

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
        "schedule_color" => person && person.schedule_color,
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
        case Assignments.preview(
               actor,
               context.org,
               :performer,
               person.id,
               selected,
               Repo.revision(person)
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
      if a.standalone && own_profile_role?(values["role"], a.data.org.role_policies),
        do: values["profile_id"] || "",
        else: ""

    if target != (a.values["profile_id"] || "") do
      person = Enum.find(available_profiles(a.data), &(to_string(&1.id) == target))
      assigned = if person, do: a.data.assignments[person.id] || [], else: []

      updated =
        Map.merge(values, %{
          "profile_id" => target,
          "name" => if(person, do: person.name, else: a.name),
          "position" => person && person.position,
          "schedule_color" => person && person.schedule_color,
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

  defp own_profile_role?(value, policies) do
    role = Enum.find(Permissions.editable_roles(policies), &(to_string(&1) == value))
    role != nil and Permissions.data_scope(role, policies) == "own"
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
        ~w(name position schedule_color public_description role access_method email scope branch_ids grant_ids profile_id)
      )
    )
  end

  defp ids(values) when is_list(values),
    do: values |> Enum.reject(&(&1 == "")) |> Enum.map(&AdminFields.id/1) |> Enum.uniq()

  defp ids(_), do: [nil]

  defp invalid(socket, reason) do
    errors =
      case reason do
        :weak_password -> %{"password" => StudioLive.error_message(reason)}
        :invalid_email -> %{"email" => StudioLive.error_message(reason)}
        _ -> AdminFields.errors({:error, reason})
      end

    {:noreply,
     socket
     |> assign(
       errors: errors,
       review: nil,
       notice: if(errors == %{}, do: StudioLive.error_message(reason))
     )
     |> push_event("editor:invalid", %{id: socket.assigns.form_id})}
  end

  defp persist(a, values, branches, password) do
    %{actor: actor, org: org} = a.context
    attrs = Map.take(values, ["name", "position", "public_description", "schedule_color"])

    Access.run_locked(actor, org, :manage, "FOR NO KEY UPDATE", fn _ ->
      with :ok <- valid_link(a, values),
           :ok <- current_member(a),
           {:ok, person} <-
             profile(
               a,
               attrs,
               branches,
               own_profile_role?(values["role"], a.data.org.role_policies)
             ),
           {:ok, _} <- link_existing_profile(a, person),
           {:ok, _} <- access(a, person, values, branches, password),
           :ok <- persist_photo(a, person) do
        {:ok, person}
      end
    end)
  end

  defp persist_photo(%{photo: nil}, _), do: :ok

  defp persist_photo(%{context: c, photo: {:upload, id}}, %{id: performer_id}) do
    case Media.attach_upload(c.actor, c.org, performer_id, id) do
      {:ok, _} -> :ok
      _ -> {:error, {:invalid_field, :photo}}
    end
  end

  defp persist_photo(%{context: c, photo: {:recrop, crop}}, %{id: performer_id}) do
    case Media.recrop(c.actor, c.org, performer_id, crop) do
      {:ok, _} -> :ok
      _ -> {:error, {:invalid_field, :photo}}
    end
  end

  defp persist_photo(_, _), do: {:error, {:invalid_field, :photo}}

  defp valid_link(%{standalone: true, person: nil}, %{"profile_id" => target})
       when target not in [nil, ""], do: {:error, :stale_editor}

  defp valid_link(_, _), do: :ok

  defp link_existing_profile(
         %{standalone: true, context: c, member: member},
         %{account_id: nil} = person
       ),
       do: Catalog.link_performer_account(c.actor, c.org, person.id, member.account_id)

  defp link_existing_profile(_, person), do: {:ok, person}

  defp current_member(%{member: nil}), do: :ok

  defp current_member(%{member: member, context: c}),
    do: Identity.check_membership_revision(c.org, member)

  defp profile(
         %{person: nil, member: member, name: name, photo: nil},
         %{"name" => name, "position" => position, "public_description" => biography} = attrs,
         [],
         false
       )
       when not is_nil(member) and position in [nil, ""] and
              :erlang.map_get("schedule_color", attrs) in [nil, ""] and
              biography in [nil, ""],
       do: {:ok, nil}

  defp profile(%{person: nil, context: c, member: member}, attrs, branches, _role) do
    with {:ok, person} <- Catalog.create_performer(c.actor, c.org, attrs),
         {:ok, assigned} <-
           Assignments.replace(
             c.actor,
             c.org,
             :performer,
             person.id,
             branches,
             Repo.revision(person),
             nil
           ) do
      if member,
        do: Catalog.link_performer_account(c.actor, c.org, person.id, member.account_id),
        else: {:ok, assigned}
    end
  end

  defp profile(%{person: person, context: c, review: review}, attrs, branches, _role) do
    with {:ok, assigned} <-
           Assignments.replace(
             c.actor,
             c.org,
             :performer,
             person.id,
             branches,
             Repo.revision(person),
             review && review.token
           ) do
      Catalog.update_performer(c.actor, c.org, person.id, attrs, Repo.revision(assigned))
    end
  end

  defp access(%{pending: pending, member: nil}, _, _, _, _) when not is_nil(pending),
    do: {:ok, pending}

  defp access(%{member: nil}, _, %{"role" => "none"}, _, _), do: {:ok, nil}

  defp access(a, person, values, branches, password) do
    %{actor: actor, org: org} = a.context
    roles = [:owner | Permissions.editable_roles(a.data.org.role_policies)]
    role = Enum.find(roles, &(to_string(&1) == values["role"]))
    all = values["scope"] == "organization" && role != :owner

    grants =
      cond do
        all || role == :owner -> []
        values["scope"] == "custom" -> ids(values["grant_ids"])
        true -> branches
      end

    opts = [performer_id: person && person.id, all_branches: all]

    cond do
      is_nil(role) ->
        {:error, {:invalid_field, :role}}

      a.member ->
        with {:ok, _} <- credentials(a, values["email"], password) do
          change_role(a, person, role, grants, all)
        end

      String.trim(values["email"] || "") == "" ->
        {:error, :invalid_email}

      values["access_method"] == "password" ->
        Identity.create_staff(
          actor,
          org,
          values["email"],
          person.name,
          role,
          grants,
          password,
          opts
        )

      true ->
        Identity.invite_staff(actor, org, values["email"], person.name, role, grants, opts)
    end
  end

  defp credentials(%{login: %{email: email}}, email, ""), do: {:ok, nil}

  defp credentials(%{context: c, member: member, login: login}, email, password) do
    Workplace.update_staff_credentials(
      c.actor,
      c.org,
      member.account_id,
      email,
      password,
      login.email
    )
  end

  defp change_role(%{member: %{role: :owner} = member}, _, :owner, _, _), do: {:ok, member}

  defp change_role(%{context: c, member: member, grants: previous}, person, role, grants, all) do
    if Permissions.profile(member) == role && member.all_branches == all &&
         Enum.sort(previous) == Enum.sort(grants) do
      {:ok, member}
    else
      Identity.update_member_access(
        c.actor,
        c.org,
        member.id,
        grants,
        %{
          "role" => to_string(role),
          "performer_id" => person && person.id,
          "all_branches" => all
        },
        Repo.revision(member)
      )
    end
  end

  defp impact_path(org, _branch, %{type: :visit, id: id}, day) do
    RitmicaWeb.JournalPaths.visit_path(org, id, %{"day" => day})
  end

  defp impact_path(org, branch, row, day) do
    RitmicaWeb.GroupsLive.session_path(org, branch.id, row.id, %{"day" => day})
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
      <.field :if={@standalone && own_profile_role?(@values["role"], @data.org.role_policies)} id={@id <> "-profile"} name="profile_id" type="select" label={gettext("Карточка сотрудника")} value={@values["profile_id"] || ""} options={[{gettext("Новая карточка"), ""} | AdminFields.options(available_profiles(@data))]} />
      <RitmicaWeb.PhotoUpload.photo_upload
        id={@id <> "-photo-" <> to_string(@person && @person.id)}
        preset={:employee_photo}
        target={@myself}
        name={@values["name"] || ""}
        photo={current_photo(@context, @person, @photo_status)}
        status={@photo_status}
      />
      <p :if={@errors["photo"] || @errors["photo_data"]} role="alert" class="admin-error">{gettext("Не удалось сохранить фотографию. Проверьте загрузку и попробуйте снова.")}</p>
      <div class="staff-editor-fields">
        <.field name="name" label={gettext("Имя сотрудника")} value={@values["name"]} required maxlength="160" error={@errors["name"]}/>
        <.field name="position" label={gettext("Должность")} value={@values["position"]} maxlength="160" error={@errors["position"]}/>
      </div>
      <AdminFields.schedule_palette id={@id <> "-color"} value={@values["schedule_color"]} sample={@values["name"]} error={@errors["schedule_color"]} />
      <RitmicaWeb.RichDescription.editor id={@id <> "-description-" <> to_string(@person && @person.id)}
        name="public_description" label={gettext("Описание для онлайн-записи")}
        value={@values["public_description"]} error={@errors["public_description"]} />
      <.branches name="branch_ids" label={gettext("Локации")} branches={@data.branches} selected={@values["branch_ids"]}/>
      <.field :if={!@pending && !(@member && @member.role == :owner)} id={@id <> "-role"} name="role" type="select" label={gettext("Роль")} value={@values["role"]}
        options={staff_role_options(@member, @data.org.role_policies)} error={@errors["role"]}/>
      <p :if={@pending}>{role_label(Permissions.profile(@pending), @data.org.role_policies)} {gettext("Ожидает принятия")} {@pending.recipient}</p>
      <p :if={@member && @member.role == :owner}>{role_label(:owner)} {gettext("Вся компания")}</p>
      <div :if={!@pending && @values["role"] != "none"} class="admin-stack">
        <.field :if={@values["role"] != "owner"} id={@id <> "-scope"} name="scope" type="select" label={gettext("Доступ к локациям")} value={@values["scope"]}
          options={[{gettext("Выбранные локации"),"selected"},{gettext("Вся компания"),"organization"},{gettext("Другие локации"),"custom"}]}/>
        <.branches :if={@values["role"] != "owner" && @values["scope"] == "custom"} name="grant_ids" label={gettext("Локации для доступа в кабинет")} branches={@data.branches} selected={@values["grant_ids"]}/>
        <div :if={@login.editable} class="staff-editor-fields">
          <.field name="email" label={gettext("Почта для входа")} type="email" value={@values["email"]} required autocomplete="off" error={@errors["email"] || @errors["address"]}/>
          <.field :if={@member && @values["role"] != "owner"} name="password" label={gettext("Новый пароль")} type="password" autocomplete="new-password" maxlength="512" error={@errors["password"]}/>
        </div>
        <AdminFields.new_login_fields :if={@login.editable && !@member} id={@id <> "-login"}
          method={@values["access_method"]} error={@errors["password"]} />
        <p :if={!@login.editable && @login.email not in [nil, ""]} class="work-hint">{gettext("Почта для входа")} {@login.email}</p>
      </div>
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
      <SaladUI.Button.button type="submit" disabled={not is_nil(@upload_id)} class="work-button work-primary" phx-disable-with={gettext("Сохраняем…")}>{if @review, do: gettext("Подтвердить назначения"), else: gettext("Сохранить")}</SaladUI.Button.button>
    </form>
    """
  end
end
