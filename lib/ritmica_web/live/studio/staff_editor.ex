defmodule RitmicaWeb.StudioLive.StaffEditor do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1]
  import RitmicaWeb.WorkplaceLayout, only: [role_label: 1]
  alias Ritmica.{Access, Catalog, Identity, Permissions, Repo, Workplace}
  alias Ritmica.Catalog.Assignments
  alias RitmicaWeb.{AdminFields, StaffPhotoUpload, StudioLive}

  @impl true
  def mount(socket) do
    {:ok,
     allow_upload(socket, :photo,
       accept: ~w(.png .jpg .jpeg .webp),
       max_entries: 1,
       max_file_size: 512_000
     )}
  end

  @impl true
  def update(input, socket) do
    if Map.has_key?(socket.assigns, :values) do
      {:ok, assign(socket, :context, input.context)}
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
        "public_description" => person && person.public_description,
        "role" => if(role, do: to_string(Permissions.profile(role)), else: "none"),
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
         photo: nil
       )}
    end
  end

  @impl true
  def handle_event("validate", params, socket) do
    socket = select_profile(socket, params)
    {:noreply, assign(socket, review: nil, errors: %{}, notice: nil)}
  end

  def handle_event("remove-upload", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :photo, ref)}

  def handle_event("save", params, socket) do
    socket = select_profile(socket, params)
    %{context: context, person: person, assigned: assigned, values: values} = socket.assigns
    selected = ids(values["branch_ids"])

    with {:ok, %{account_id: actor}} when actor == context.actor <-
           Workplace.authenticate(context.token, "staff"),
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
        photo =
          consume_uploaded_entries(socket, :photo, fn %{path: path}, _ ->
            {:ok, StaffPhotoUpload.read(path)}
          end)
          |> List.first() || socket.assigns.photo

        if photo == :invalid do
          invalid(socket, {:invalid_field, :photo})
        else
          socket = assign(socket, :photo, photo)

          case persist(socket.assigns, values, selected, params["password"] || "") do
            {:ok, _} ->
              send(self(), {:studio_saved, context.scope})
              {:noreply, push_event(socket, "admin:saved", %{id: socket.assigns.form_id})}

            {:error, reason} ->
              invalid(socket, reason)
          end
        end
      end
    else
      _ -> invalid(socket, :forbidden)
    end
  end

  # An existing account may acquire a performer role by linking its existing
  # catalog profile. Reload profile fields when the user chooses the card.
  defp select_profile(socket, params) do
    a = socket.assigns
    values = merge_values(socket, params)

    target =
      if a.standalone && values["role"] == "performer", do: values["profile_id"] || "", else: ""

    if target != (a.values["profile_id"] || "") do
      person = Enum.find(available_profiles(a.data), &(to_string(&1.id) == target))
      assigned = if person, do: a.data.assignments[person.id] || [], else: []

      updated =
        Map.merge(values, %{
          "profile_id" => target,
          "name" => if(person, do: person.name, else: a.name),
          "position" => person && person.position,
          "public_description" => person && person.public_description,
          "branch_ids" => Enum.map(assigned, &to_string/1)
        })

      assign(socket, person: person, values: updated, assigned: assigned, photo: nil)
    else
      assign(socket, :values, values)
    end
  end

  defp available_profiles(data),
    do:
      Enum.filter(
        data.performers,
        &(is_nil(&1.account_id) and !Map.has_key?(data.pending_by_performer, &1.id))
      )

  defp merge_values(socket, params) do
    Map.merge(
      socket.assigns.values,
      Map.take(
        params,
        ~w(name position public_description role email scope branch_ids grant_ids profile_id)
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

    socket =
      if errors["photo_data"] || errors["photo"], do: assign(socket, :photo, nil), else: socket

    {:noreply,
     socket
     |> assign(
       errors: errors,
       review: nil,
       notice: if(errors == %{}, do: StudioLive.error_message(reason))
     )
     |> push_event("admin:invalid", %{id: socket.assigns.form_id})}
  end

  defp persist(a, values, branches, password) do
    %{actor: actor, org: org} = a.context
    attrs = Map.take(values, ["name", "position", "public_description"])
    attrs = if a.photo, do: Map.put(attrs, "photo_data", a.photo), else: attrs

    Access.run_locked(actor, org, :manage, "FOR NO KEY UPDATE", fn _ ->
      with :ok <- valid_link(a, values),
           :ok <- current_member(a),
           {:ok, person} <- profile(a, attrs, branches, values["role"]),
           {:ok, _} <- link_existing_profile(a, person),
           {:ok, _} <- access(a, person, values, branches, password) do
        {:ok, person}
      end
    end)
  end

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

  defp current_member(%{member: member, context: c}) do
    case Repo.get_by(Identity.Membership, organization_id: c.org, id: member.id) do
      %{revoked_at: nil} = current -> Repo.check_revision(current, Repo.revision(member))
      _ -> {:error, :stale_editor}
    end
  end

  defp profile(
         %{person: nil, member: member, name: name},
         %{"name" => name, "position" => position, "public_description" => biography} = attrs,
         [],
         role
       )
       when not is_nil(member) and position in [nil, ""] and not is_map_key(attrs, "photo_data") and
              role != "performer" and biography in [nil, ""],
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

  defp access(%{member: nil}, _, %{"role" => "none"}, _, ""), do: {:ok, nil}

  defp access(a, person, values, branches, password) do
    %{actor: actor, org: org} = a.context
    roles = [:owner | Permissions.editable_roles()]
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

      role == :owner && password != "" ->
        {:error, :forbidden}

      String.trim(values["email"] || "") == "" ->
        {:error, :invalid_email}

      password == "" ->
        Identity.invite_staff(actor, org, values["email"], person.name, role, grants, opts)

      true ->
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
    <form id={@form_id} class="admin-stack staff-editor-form" phx-target={@myself} phx-change="validate" phx-submit="save" data-admin-editor>
      <.field :if={@standalone && @values["role"] == "performer"} id={@id <> "-profile"} name="profile_id" type="select" label={gettext("Карточка сотрудника")} value={@values["profile_id"] || ""} options={[{gettext("Новая карточка"), ""} | AdminFields.options(available_profiles(@data))]} />
      <div class="staff-editor-photo">
        <RitmicaWeb.StaffAvatar.avatar :if={@uploads.photo.entries == []} name={@values["name"] || ""} photo={@photo || (@person && @person.thumbnail_data)} size={:large} />
        <.live_img_preview :for={entry <- @uploads.photo.entries} :if={entry.valid?} entry={entry} class="staff-editor-preview" />
        <SaladUI.Label.label class="work-field staff-photo-field"><span>{gettext("Фото сотрудника")}</span>
          <span class="work-button work-outline staff-editor-upload">{gettext("Выбрать фото")}<.live_file_input upload={@uploads.photo} class="work-sr-only" /></span>
          <small>{gettext("PNG, JPG или WebP до 512 КБ")}</small>
        </SaladUI.Label.label>
      </div>
      <div :for={entry <- @uploads.photo.entries}>
        <p :for={_ <- upload_errors(@uploads.photo, entry)} class="admin-error" role="alert">{gettext("Проверьте размер и формат фотографии.")}</p>
        <SaladUI.Button.button type="button" class="work-button work-outline" phx-click="remove-upload" phx-value-ref={entry.ref} phx-target={@myself}>{gettext("Отменить загрузку")}</SaladUI.Button.button>
      </div>
      <p :if={@errors["photo"] || @errors["photo_data"]} role="alert" class="admin-error">{gettext("Файл фотографии повреждён")}</p>
      <div class="staff-editor-fields">
        <.field name="name" label={gettext("Имя сотрудника")} value={@values["name"]} required maxlength="160" error={@errors["name"]}/>
        <.field name="position" label={gettext("Должность")} value={@values["position"]} maxlength="160" error={@errors["position"]}/>
      </div>
      <div id={@id <> "-description-" <> to_string(@person && @person.id)} phx-hook="StaffDescription" phx-update="ignore" class="staff-rich-editor" data-label={gettext("Описание для онлайн-записи")} data-invalid-link={gettext("Введите ссылку с http:// или https://")}>
        <strong>{gettext("Описание для онлайн-записи")}</strong>
        <div class="admin-actions" role="toolbar" aria-label={gettext("Форматирование текста")}>
          <SaladUI.Button.button :for={{command, label} <- [{"heading",gettext("Заголовок")},{"toggleBold",gettext("Жирный")},{"toggleItalic",gettext("Курсив")},{"toggleBulletList",gettext("Список")},{"toggleOrderedList",gettext("Нумерованный список")},{"toggleBlockquote",gettext("Цитата")},{"link",gettext("Ссылка")}]} type="button" class="work-button work-outline" data-format={command}>{label}</SaladUI.Button.button>
        </div>
        <div data-link-panel hidden>
          <SaladUI.Label.label><span>{gettext("Адрес ссылки")}</span><SaladUI.Input.input type="text" inputmode="url" /></SaladUI.Label.label>
          <SaladUI.Button.button type="button" class="work-button work-outline" data-format="link">{gettext("Применить")}</SaladUI.Button.button>
        </div>
        <input type="hidden" name="public_description" value={@values["public_description"]} />
        <div data-surface></div>
      </div>
      <p :if={@errors["public_description"]} role="alert" class="admin-error">{@errors["public_description"]}</p>
      <.branches name="branch_ids" label={gettext("Филиалы")} branches={@data.branches} selected={@values["branch_ids"]}/>
      <.field :if={!@pending && !(@member && @member.role == :owner)} id={@id <> "-role"} name="role" type="select" label={gettext("Роль")} value={@values["role"]}
        options={if(@member, do: [], else: [{gettext("Без доступа в кабинет"),"none"}]) ++ (for role <- if(@member, do: Permissions.editable_roles(), else: [:owner | Permissions.editable_roles()]), do: {role_label(role),to_string(role)})} error={@errors["role"]}/>
      <p :if={@pending}>{role_label(Permissions.profile(@pending))} · {gettext("Ожидает принятия")} · {@pending.recipient}</p>
      <p :if={@member && @member.role == :owner}>{role_label(:owner)} · {gettext("Вся организация")}</p>
      <div :if={!@pending && @values["role"] != "none"} class="admin-stack">
        <.field :if={@values["role"] != "owner"} id={@id <> "-scope"} name="scope" type="select" label={gettext("Доступ к филиалам")} value={@values["scope"]}
          options={[{gettext("Выбранные филиалы"),"selected"},{gettext("Вся организация"),"organization"},{gettext("Другие филиалы"),"custom"}]}/>
        <.branches :if={@values["role"] != "owner" && @values["scope"] == "custom"} name="grant_ids" label={gettext("Филиалы для доступа в кабинет")} branches={@data.branches} selected={@values["grant_ids"]}/>
        <div :if={@login.editable} class="staff-editor-fields">
          <.field name="email" label={gettext("Почта для входа")} type="email" value={@values["email"]} required autocomplete="off" error={@errors["email"] || @errors["address"]}/>
          <.field :if={@values["role"] != "owner"} name="password" label={if(@member, do: gettext("Новый пароль"), else: gettext("Пароль"))} type="password" autocomplete="new-password" maxlength="512" error={@errors["password"]}/>
        </div>
        <small :if={@login.editable && !@member && @values["role"] != "owner"} class="work-hint">{gettext("Для приглашения по почте оставьте пароль пустым. Если сотрудник уже работает в другой вашей организации, укажите его действующую рабочую почту.")}</small>
        <small :if={!@member && @values["role"] == "owner"} class="work-hint">{gettext("Владелец получит приглашение на указанную почту.")}</small>
        <p :if={!@login.editable && @login.email not in [nil, ""]} class="work-hint">{gettext("Почта для входа")} · {@login.email}</p>
      </div>
      <div :if={@review} class="admin-stack" role="status">
        <p>{gettext("Подтвердите снятие сотрудника с выбранных филиалов. Уже созданные записи сохранятся.")}</p>
        <ul><li :for={row <- @review.rows}>
          <% branch = Enum.find(@data.branches, &(&1.id == row.branch_id)) %>
          <% local = DateTime.shift_zone!(row.starts_at, branch.time_zone) %>
          <.link class="work-inline-link" navigate={impact_path(@context.org, branch, row, DateTime.to_date(local))}>
            {branch.name} · {Calendar.strftime(local, "%d.%m.%Y %H:%M")} · {if row.type == :visit, do: gettext("Визит"), else: gettext("Занятие")} №{row.id}
          </.link>
        </li></ul>
      </div>
      <p :if={@notice} role="alert" class="admin-error">{@notice}</p>
      <SaladUI.Button.button type="submit" class="work-button work-primary" phx-disable-with={gettext("Сохраняем…")}>{if @review, do: gettext("Подтвердить назначения"), else: gettext("Сохранить")}</SaladUI.Button.button>
    </form>
    """
  end
end
