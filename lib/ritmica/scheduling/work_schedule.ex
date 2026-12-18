defmodule Ritmica.Scheduling.WorkSchedule do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Access
  alias Ritmica.Repo
  alias Ritmica.StaffPersonnel
  alias Ritmica.Customers.Phone
  alias Ritmica.Identity.Membership
  alias Ritmica.Workplace.Credential
  alias Ritmica.Scheduling.Rule
  alias Ritmica.Scheduling.Scope

  def work_schedule(actor, org, branch_id) do
    Access.run(actor, org, :schedule, fn member ->
      with {:ok, _} <- Access.branch(member, branch_id) do
        assigned = schedule_performers(member, branch_id)

        people = Repo.all(assigned)

        rules =
          Repo.all(
            from(r in Rule,
              where:
                r.branch_id == ^branch_id and r.organization_id == ^org and
                  r.performer_id in subquery(select(assigned, [p], p.id))
            )
          )

        {:ok, {people, Enum.group_by(rules, & &1.performer_id)}}
      end
    end)
  end

  @doc "Find schedule performer IDs by contacts available to the organization owner."
  def work_schedule_contact_matches(actor, org, branch_id, search)
      when is_binary(search) and search != "" do
    phone_patterns = contact_phone_patterns(search)
    search = String.downcase(search)

    Access.run(actor, org, :schedule, fn member ->
      with {:ok, _} <- Access.branch(member, branch_id),
           {:ok, _} <- Access.authorize(actor, org, :manage) do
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
              fragment("strpos(lower(?), ?) > 0", credential.address, ^search) or
                fragment(
                  "regexp_replace(coalesce(?, ?), '[^0-9]', '', 'g') LIKE ANY(?)",
                  personnel.phone,
                  membership_personnel.phone,
                  type(^phone_patterns, {:array, :string})
                ),
            select: p.id
          )

        {:ok, MapSet.new(Repo.all(matching, log: false))}
      end
    end)
  end

  defp schedule_performers(member, branch_id) do
    from(p in Scope.performers(member),
      join: a in "performer_branches",
      on: a.organization_id == p.organization_id and a.performer_id == p.id,
      where: a.branch_id == ^branch_id and a.active and not p.archived and is_nil(p.dismissed_at),
      order_by: [p.name, p.id]
    )
  end

  defp contact_phone_patterns(search) do
    if Regex.match?(~r/\A[0-9+().\s-]+\z/u, search) do
      digits = String.replace(search, ~r/[^0-9]/, "")

      case Phone.normalize(search) do
        {:ok, "+" <> canonical} ->
          case digits do
            <<prefix, rest::binary-size(9)>> when prefix in [?7, ?8] ->
              if String.starts_with?(search, "+"),
                do: ["%#{canonical}%"],
                else: ["%#{canonical}%", "7#{rest}%"]

            _ ->
              ["%#{canonical}%"]
          end

        {:error, _} ->
          case {String.starts_with?(search, "+"), digits} do
            {_, ""} -> []
            {false, "8" <> rest} when byte_size(rest) in 1..9 -> ["%#{digits}%", "7#{rest}%"]
            {_, digits} -> ["%#{digits}%"]
          end
      end
    else
      []
    end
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
