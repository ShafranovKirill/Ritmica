defmodule Ritmica.SaveStaff do
  @moduledoc "Atomic profile, assignments, account access and photo update."
  alias Ritmica.{Access, Catalog, Identity, Media, Permissions, Repo, Workplace}

  def save(a, values, branches, password) do
    %{actor: actor, org: org} = a.context

    attrs =
      Map.take(values, [
        "name",
        "position",
        "specialization",
        "translations",
        "booking_visible",
        "public_description",
        "schedule_color"
      ])

    Access.run_locked(actor, org, :manage, "FOR NO KEY UPDATE", fn _ ->
      with :ok <- valid_link(a, values),
           :ok <- current_member(a),
           {:ok, person} <-
             profile(
               a,
               attrs,
               branches,
               own_profile_role?(values["role"], a.role_policies)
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
           Catalog.replace_assignments(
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
           Catalog.replace_assignments(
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
    roles = [:owner | Permissions.editable_roles(a.role_policies)]
    role = Enum.find(roles, &(to_string(&1) == values["role"]))
    all = values["scope"] == "organization" && role != :owner

    grants =
      cond do
        all || role == :owner -> []
        values["scope"] == "custom" -> values["grant_ids"]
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

  def own_profile_role?(value, policies) do
    role = Enum.find(Permissions.editable_roles(policies), &(to_string(&1) == value))
    role != nil and Permissions.data_scope(role, policies) == "own"
  end
end
