defmodule Ritmica.Identity.StaffDismissal do
  @moduledoc false
  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]
  alias Ritmica.{Access, Audit, Repo, Workplace}
  alias Ritmica.Identity.StaffLink, as: Performer
  alias Ritmica.Identity.{Invitation, Membership}
  alias Ritmica.Identity.Sources.{Booking, BookingReservations, Session}

  def run(actor, org, target) do
    result =
      Access.run_locked(actor, org, :manage, "FOR NO KEY UPDATE", fn _ ->
        with {:ok, {person, member}} <- target(org, target),
             :ok <- allowed(actor, member),
             :ok <-
               Ritmica.RelationRead.references(
                 Ritmica.Identity.RelationDirectory,
                 {:identity, :team_members},
                 {:company, org},
                 :membership,
                 List.wrap(member),
                 [:all_branches]
               ) do
          if already_dismissed?(person, member) do
            {:ok, nil}
          else
            now = DateTime.utc_now()

            case upcoming(person, now) do
              [] ->
                if person, do: person |> change(dismissed_at: now) |> Repo.update!()

                if member,
                  do:
                    member
                    |> change(dismissed_at: now, revoked_at: member.revoked_at || now)
                    |> Repo.update!()

                revoke_invitations(org, person, member, now)

                {action, id} =
                  if person,
                    do: {"performer.dismissed", person.id},
                    else: {"membership.dismissed", member.id}

                {:ok, _} = Audit.record(actor, org, action, id)
                {:ok, member && member.account_id}

              rows ->
                {:error, {:upcoming, rows}}
            end
          end
        end
      end)

    case result do
      {:ok, account} when is_integer(account) ->
        Phoenix.PubSub.broadcast(
          Ritmica.PubSub,
          Workplace.access_topic(account),
          :workplace_access_changed
        )

        {:ok, :dismissed}

      {:ok, nil} ->
        {:ok, :dismissed}

      error ->
        error
    end
  end

  defp target(org, {:performer, id}) when is_integer(id) do
    with {:ok, p} <-
           Access.found(
             Repo.one(
               from(p in Performer,
                 where: p.organization_id == ^org and p.id == ^id,
                 lock: "FOR UPDATE"
               )
             )
           ) do
      member =
        if p.account_id,
          do: Repo.get_by(Membership, organization_id: org, account_id: p.account_id)

      {:ok, {p, member}}
    end
  end

  defp target(org, {:member, id}) when is_integer(id) do
    with {:ok, m} <-
           Access.found(
             Repo.one(
               from(m in Membership,
                 where:
                   m.organization_id == ^org and m.id == ^id and
                     (is_nil(m.revoked_at) or not is_nil(m.dismissed_at))
               )
             )
           ) do
      p =
        Repo.one(
          from(p in Performer,
            where: p.organization_id == ^org and p.account_id == ^m.account_id,
            where: is_nil(p.dismissed_at) or ^(not is_nil(m.dismissed_at)),
            lock: "FOR UPDATE"
          )
        )

      {:ok, {p, m}}
    end
  end

  defp target(_, _), do: {:error, :not_found}
  defp allowed(actor, %{account_id: actor}), do: {:error, :cannot_revoke_self}
  defp allowed(_, %{role: :owner, revoked_at: nil}), do: {:error, :forbidden}
  defp allowed(_, _), do: :ok
  defp already_dismissed?(nil, m), do: not is_nil(m.dismissed_at)

  defp already_dismissed?(p, _member), do: not is_nil(p.dismissed_at)

  defp upcoming(nil, _now), do: []

  defp upcoming(person, now) do
    queries = [
      {:visit, from(b in Booking, where: b.status == :confirmed and is_nil(b.session_id))},
      {:session, from(s in Session, where: is_nil(s.cancelled_at))},
      {:reservation,
       from(r in BookingReservations,
         where: is_nil(r.cancelled_at) and is_nil(r.converted_booking_id)
       )}
    ]

    for {type, query} <- queries,
        row <-
          Repo.all(
            from(r in query,
              where:
                r.organization_id == ^person.organization_id and r.performer_id == ^person.id and
                  r.ends_at > ^now,
              select: %{id: r.id, branch_id: r.branch_id, starts_at: r.starts_at}
            )
          ) do
      Map.put(row, :type, type)
    end
    |> Enum.sort_by(&{DateTime.to_unix(&1.starts_at, :microsecond), &1.id})
  end

  defp revoke_invitations(org, person, member, now) do
    filter = dynamic(false)

    filter =
      if person,
        do:
          dynamic([i], ^filter or coalesce(i.studio_performer_id, i.performer_id) == ^person.id),
        else: filter

    filter =
      if member, do: dynamic([i], ^filter or i.account_id == ^member.account_id), else: filter

    Repo.update_all(
      from(i in Invitation,
        where: i.organization_id == ^org and is_nil(i.revoked_at) and is_nil(i.accepted_at),
        where: ^filter
      ),
      set: [revoked_at: now]
    )
  end
end
