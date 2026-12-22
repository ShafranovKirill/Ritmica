defmodule Ritmica.Scheduling.WorkSchedule do
  @moduledoc false
  import Ecto.Query
  require Ritmica.Search
  alias Ritmica.Access
  alias Ritmica.Repo
  alias Ritmica.StaffPersonnel
  alias Ritmica.Phone
  alias Ritmica.Scheduling.StaffSearch.{Membership, Credential}
  alias Ritmica.Scheduling.Rule
  alias Ritmica.Scheduling.Scope

  defstruct staff: [], position: "", specialization: "", search: "", pro?: false

  def work_schedule(actor, org, branch_id) do
    with {:ok, {_, people, rules}} <- read(actor, org, branch_id, nil), do: {:ok, {people, rules}}
  end

  def filtered_schedule(actor, org, branch_id, filters, pro?) do
    criteria = %__MODULE__{
      staff: filters.staff,
      position: filters.position,
      specialization: filters.specialization,
      search: filters.search,
      pro?: pro?
    }

    if is_binary(criteria.search) and is_list(criteria.staff) and
         Enum.all?(criteria.staff, &is_binary/1) and
         is_binary(criteria.position) and is_binary(criteria.specialization) and is_boolean(pro?) and
         Ritmica.TextValidation.optional_text?(criteria.search, 160) do
      read(actor, org, branch_id, criteria)
    else
      {:error, :invalid_filters}
    end
  end

  defp read(actor, org, branch_id, criteria) do
    Access.run(actor, org, :schedule, fn member ->
      with {:ok, _} <- Access.branch(member, branch_id),
           {:ok, matches} <- contacts(actor, org, member, branch_id, criteria) do
        assigned = schedule_performers(member, branch_id)

        query =
          if criteria,
            do:
              select(
                assigned,
                [p],
                struct(p, [:id, :name, :position, :specialization, :thumbnail_data])
              ),
            else: assigned

        people = Repo.all(query)

        selected =
          if criteria,
            do: filter_performers(people, criteria, matches, criteria.pro?),
            else: people

        ids = Enum.map(selected, & &1.id)

        rules =
          if ids == [],
            do: [],
            else:
              Repo.all(
                from(r in Rule,
                  where:
                    r.branch_id == ^branch_id and r.organization_id == ^org and
                      r.performer_id in ^ids
                )
              )

        {:ok, {people, selected, Enum.group_by(rules, & &1.performer_id)}}
      end
    end)
  end

  defp contacts(actor, org, member, branch, %{pro?: true, search: search}) when search != "" do
    case Access.authorize(actor, org, :manage) do
      {:ok, _} -> matching_ids(member, branch, search)
      {:error, :forbidden} -> {:ok, MapSet.new()}
      error -> error
    end
  end

  defp contacts(_, _, _, _, _), do: {:ok, MapSet.new()}

  defp filter_performers(performers, filters, contact_matches, plan?) do
    search = search_name(filters.search, plan?)

    Enum.filter(performers, fn person ->
      (filters.staff == [] or to_string(person.id) in filters.staff) and
        (filters.position == "" or person.position == filters.position) and
        (filters.specialization == "" or person.specialization == filters.specialization) and
        (search == "" or String.contains?(search_name(person.name, plan?), search) or
           MapSet.member?(contact_matches, person.id))
    end)
  end

  defp search_name(name, true) do
    name |> String.normalize(:nfc) |> String.downcase() |> String.replace("ё", "е")
  end

  defp search_name(name, _), do: String.downcase(name)

  @doc "Find schedule performer IDs by contacts available to the organization owner."
  def work_schedule_contact_matches(actor, org, branch_id, search) do
    if branch_id in 1..9_223_372_036_854_775_807 and
         Ritmica.TextValidation.valid_text?(search, 160) do
      contact_matches(actor, org, branch_id, search)
    else
      {:error, :invalid_filters}
    end
  end

  defp contact_matches(actor, org, branch_id, search) do
    Access.run(actor, org, :schedule, fn member ->
      with {:ok, _} <- Access.branch(member, branch_id),
           {:ok, _} <- Access.authorize(actor, org, :manage) do
        matching_ids(member, branch_id, search)
      end
    end)
  end

  defp matching_ids(member, branch_id, search) do
    phone_patterns = Phone.search_patterns(search)
    search = String.downcase(search)

    matching =
      from(p in schedule_performers(member, branch_id),
        left_join: credential in Credential,
        on: credential.account_id == p.account_id,
        left_join: personnel in StaffPersonnel,
        on: personnel.organization_id == p.organization_id and personnel.performer_id == p.id,
        left_join: membership in Membership,
        on:
          membership.organization_id == p.organization_id and
            membership.account_id == p.account_id and is_nil(personnel.id),
        left_join: membership_personnel in StaffPersonnel,
        on:
          membership_personnel.organization_id == p.organization_id and
            membership_personnel.membership_id == membership.id,
        where:
          Ritmica.Search.contains_ci(credential.address, ^search) or
            Ritmica.Search.phone_matches(
              coalesce(personnel.phone, membership_personnel.phone),
              ^phone_patterns
            ),
        select: p.id
      )

    {:ok, MapSet.new(Repo.all(matching, log: false))}
  end

  defp schedule_performers(member, branch_id) do
    from(p in Scope.performers(member),
      join: a in "performer_branches",
      on: a.organization_id == p.organization_id and a.performer_id == p.id,
      where: a.branch_id == ^branch_id and a.active and not p.archived and is_nil(p.dismissed_at),
      order_by: [p.name, p.id]
    )
  end

  def setup_step(org, mode) do
    cond do
      mode == :master and
          not Repo.exists?(
            from(w in Ritmica.Scheduling.Window,
              where: w.organization_id == ^org and w.kind in [:open, :exact]
            )
          ) ->
        :open_window

      mode == :pro and
          not Repo.exists?(
            from(r in Ritmica.Scheduling.Rule,
              where: r.organization_id == ^org and r.kind == :shift
            )
          ) ->
        :set_schedule

      true ->
        nil
    end
  end
end
