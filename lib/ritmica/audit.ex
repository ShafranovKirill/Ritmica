defmodule Ritmica.Audit do
  @moduledoc "Server-generated audit events. Includes transactional business changes and the existing booking event stream."
  use Ecto.Schema
  import Ecto.Query

  alias Ritmica.{Access, OrganizationStorage, Repo}

  schema "audit_events" do
    field(:organization_id, :id)
    field(:actor_id, :id)
    field(:branch_id, :id)
    field(:operation, :string)
    field(:action, :string)
    field(:subject_key, :string)
    field(:subject_type, :string)
    field(:initiator, :string)
    field(:changes, :map, default: %{})
    field(:subject_id, :id)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def transact_as(kind, actor, fun), do: Repo.transact(fn -> with_source(kind, actor, fun) end)

  # Scope PostgreSQL triggers to the authenticated command, including bulk writes.
  # Restore an outer scope when commands nest inside the same transaction.
  def with_source(kind, actor, fun)
      when kind in [:staff, :operator, :guest, :customer, :account, :system] do
    actual_actor =
      if kind in [:staff, :account], do: Ritmica.Workplace.audit_actor(actor), else: actor

    kind = if actual_actor != actor, do: :operator, else: kind

    %{rows: [[previous_actor, previous_kind]]} =
      Repo.query!(
        """
        WITH previous AS MATERIALIZED (
          SELECT current_setting('ritmica.actor', true) AS actor,
                 current_setting('ritmica.initiator', true) AS kind
        )
        SELECT actor, kind FROM previous
        WHERE set_config('ritmica.actor',$1,true) IS NOT NULL
          AND set_config('ritmica.initiator',$2,true) IS NOT NULL
        """,
        [to_string(actual_actor), to_string(kind)]
      )

    case fun.() do
      {:error, _} = error ->
        # A failed nested Ecto transaction can already be rollback-only.
        # PostgreSQL restores the previous settings on rollback.
        error

      result ->
        Repo.query!(
          "SELECT set_config('ritmica.actor',$1,true), set_config('ritmica.initiator',$2,true)",
          [previous_actor || "", previous_kind || ""]
        )

        result
    end
  end

  @doc false
  def record(
        actor_id,
        organization_id,
        action,
        subject_id \\ nil,
        branch_id \\ nil,
        subject_type \\ nil,
        opts \\ []
      ) do
    audit = %__MODULE__{
      actor_id: Ritmica.Workplace.audit_actor(actor_id),
      organization_id: organization_id,
      action: action,
      subject_type: subject_type,
      subject_id: if(is_integer(subject_id), do: subject_id),
      subject_key: if(is_binary(subject_id), do: subject_id),
      branch_id: branch_id
    }

    opts = Keyword.put(opts, :returning, true)

    if is_integer(organization_id) and
         String.starts_with?(
           action,
           ~w(schedule. schedule_rule. class_ space. service. performer. offering. category. publication.)
         ) do
      Oban.Notifier.notify(:journal_schedule, %{org: organization_id, branch: branch_id})
    end

    cond do
      is_nil(organization_id) ->
        Repo.insert(audit, Keyword.put(opts, :prefix, "public"))

      Repo.organization_id() == organization_id or Keyword.has_key?(opts, :prefix) ->
        Repo.insert(audit, opts)

      true ->
        OrganizationStorage.for_organization(organization_id, fn context ->
          Repo.insert(audit, Keyword.put(opts, :prefix, OrganizationStorage.prefix(context)))
        end)
    end
  end

  def list_for_organization(actor, organization_id) do
    OrganizationStorage.for_account(actor, organization_id, :manage, fn context, _ ->
      {:ok,
       Repo.all(
         from(event in __MODULE__,
           where: event.organization_id == ^organization_id,
           order_by: event.id
         ),
         prefix: OrganizationStorage.prefix(context)
       )}
    end)
  end

  def overview(actor, org, filters, before) do
    OrganizationStorage.for_account(actor, org, :manage, fn context, _ ->
      # Comment undo also emits a booking event; keep its legacy detail URL accessible.
      rows = from(e in audit_rows(org), where: e.action != "visit.comment_undo")
      audit = filter(rows, filters, before, "audit")
      visits = filter(visit_rows(org), filters, before, "visit")

      opts = [prefix: OrganizationStorage.prefix(context)]

      rows =
        (Repo.all(audit, opts) ++ Repo.all(visits, opts))
        |> Enum.sort_by(&{DateTime.to_unix(&1.date, :microsecond), &1.source, &1.id}, :desc)

      {:ok, %{rows: Enum.take(rows, 50), more?: length(rows) > 50}}
    end)
  end

  def detail(actor, org, source, id) when source in ["audit", "visit"] do
    OrganizationStorage.for_account(actor, org, :manage, fn context, _ ->
      rows = if source == "audit", do: audit_rows(org), else: visit_rows(org)

      opts = [prefix: OrganizationStorage.prefix(context)]
      entry = Repo.one(from(row in subquery(rows), where: row.id == ^id), opts)
      {:ok, with_space_names(entry, org, opts)}
    end)
  end

  defp with_space_names(%{changes: %{"space_id" => change}} = entry, org, opts) do
    ids = Enum.filter(Map.values(change), &is_integer/1)

    names =
      Repo.all(
        from(space in Ritmica.Spaces.Space,
          where: space.organization_id == ^org and space.id in ^ids,
          select: {space.id, space.name}
        ),
        opts
      )
      |> Map.new()

    Map.put(entry, :space_names, names)
  end

  defp with_space_names(entry, _org, _opts), do: entry

  defp audit_rows(org) do
    from(e in __MODULE__,
      left_join: a in Ritmica.Identity.Account,
      prefix: "public",
      on: a.id == e.actor_id,
      left_join: c in Ritmica.Customers.Customer,
      on:
        c.id == e.subject_id and c.organization_id == e.organization_id and
          like(e.action, "customer.%"),
      left_join: f in Ritmica.DataExchange,
      on:
        f.id == e.subject_id and f.organization_id == e.organization_id and
          like(e.action, "xlsx.%"),
      left_join: w in Ritmica.Waitlist.Entry,
      on:
        w.id == e.subject_id and w.organization_id == e.organization_id and
          like(e.action, "wait_entry.%"),
      left_join: i in Ritmica.Waitlist.Invitation,
      on: i.id == e.subject_id and e.action == "wait_invitation.created",
      left_join: invited in Ritmica.Waitlist.Entry,
      on: invited.id == i.entry_id and invited.organization_id == e.organization_id,
      where: e.organization_id == ^org,
      select: %{
        id: e.id,
        date: e.inserted_at,
        action: e.action,
        operation: e.operation,
        actor: a.name,
        actor_id: e.actor_id,
        source: "audit",
        subject_key: e.subject_key,
        subject: e.subject_id,
        subject_type: e.subject_type,
        initiator: e.initiator,
        changes: e.changes,
        booking: type(^nil, :integer),
        customer: c.id,
        branch:
          coalesce(
            e.branch_id,
            coalesce(c.branch_id, coalesce(f.branch_id, coalesce(w.branch_id, invited.branch_id)))
          )
      }
    )
  end

  defp visit_rows(org) do
    from(e in Ritmica.Scheduling.Event,
      join: b in Ritmica.Scheduling.Booking,
      on: b.id == e.booking_id and b.organization_id == e.organization_id,
      left_join: a in Ritmica.Identity.Account,
      prefix: "public",
      on:
        a.id ==
          fragment(
            "CASE WHEN ? IS NULL THEN ? ELSE ? END",
            e.audit_initiator,
            e.actor_id,
            e.audit_actor_id
          ),
      where: e.organization_id == ^org,
      select: %{
        id: e.id,
        date: e.inserted_at,
        operation: type(^nil, :string),
        action: fragment("'visit.' || CAST(? AS text)", e.kind),
        actor: a.name,
        actor_id:
          type(
            fragment(
              "CASE WHEN ? IS NULL THEN ? ELSE ? END",
              e.audit_initiator,
              e.actor_id,
              e.audit_actor_id
            ),
            :integer
          ),
        source: "visit",
        subject_key: type(^nil, :string),
        subject: b.id,
        subject_type: type(^"booking", :string),
        initiator: coalesce(e.audit_initiator, fragment("CAST(? AS text)", e.initiative)),
        changes: e.audit_changes,
        booking: b.id,
        customer: type(^nil, :integer),
        branch: b.branch_id
      }
    )
  end

  defp filter(query, filters, cursor, source) do
    query = from(row in subquery(query), order_by: [desc: row.date, desc: row.id], limit: 51)

    query =
      Enum.reduce(filters, query, fn
        {:from, value}, q -> where(q, [row], row.date >= ^value)
        {:until, value}, q -> where(q, [row], row.date < ^value)
        {:actor, value}, q -> where(q, [row], row.actor_id == ^value)
        {:subject_type, value}, q -> where(q, [row], row.subject_type == ^value)
        {:subject_key, value}, q -> where(q, [row], row.subject_key == ^value)
        {:subject, value}, q -> where(q, [row], row.subject == ^value)
        {:action, value}, q -> where(q, [row], row.action == ^value)
        {:branch, value}, q -> where(q, [row], row.branch == ^value)
      end)

    case cursor do
      {date, ^source, id} ->
        where(query, [row], row.date < ^date or (row.date == ^date and row.id < ^id))

      {date, other, _} when source < other ->
        where(query, [row], row.date <= ^date)

      {date, _, _} ->
        where(query, [row], row.date < ^date)

      nil ->
        query
    end
  end

  def list_for_platform(actor) do
    Access.run_operator(actor, fn ->
      {:ok, Repo.all(from(event in __MODULE__, order_by: event.id))}
    end)
  end
end
