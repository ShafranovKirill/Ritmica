defmodule Ritmica.Audit do
  @moduledoc "Server-generated audit events. Only identifiers and action names are stored."
  use Ecto.Schema
  import Ecto.Query

  alias Ritmica.{Access, Repo}

  schema "audit_events" do
    field(:organization_id, :id)
    field(:actor_id, :id)
    field(:branch_id, :id)
    field(:action, :string)
    field(:subject_id, :id)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  @doc false
  def record(actor_id, organization_id, action, subject_id \\ nil, branch_id \\ nil) do
    Repo.insert(%__MODULE__{
      actor_id: Ritmica.Workplace.audit_actor(actor_id),
      organization_id: organization_id,
      action: action,
      subject_id: subject_id,
      branch_id: branch_id
    })
  end

  def list_for_organization(actor, organization_id) do
    Access.run(actor, organization_id, :manage, fn _ ->
      {:ok,
       Repo.all(
         from(event in __MODULE__,
           where: event.organization_id == ^organization_id,
           order_by: event.id
         )
       )}
    end)
  end

  def overview(actor, org, filters, before) do
    Access.run(actor, org, :manage, fn _ ->
      audit = filter(audit_rows(org), filters, before, "audit")
      visits = filter(visit_rows(org), filters, before, "visit")

      rows =
        (Repo.all(audit) ++ Repo.all(visits))
        |> Enum.sort_by(&{DateTime.to_unix(&1.date, :microsecond), &1.source, &1.id}, :desc)

      {:ok, %{rows: Enum.take(rows, 50), more?: length(rows) > 50}}
    end)
  end

  def detail(actor, org, source, id) when source in ["audit", "visit"] do
    Access.run(actor, org, :manage, fn _ ->
      rows = if source == "audit", do: audit_rows(org), else: visit_rows(org)
      {:ok, Repo.one(from(row in subquery(rows), where: row.id == ^id))}
    end)
  end

  defp audit_rows(org) do
    from(e in __MODULE__,
      left_join: a in Ritmica.Identity.Account,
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
        actor: a.name,
        actor_id: e.actor_id,
        source: "audit",
        subject: e.subject_id,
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
      on: a.id == e.actor_id,
      where: e.organization_id == ^org,
      select: %{
        id: e.id,
        date: e.inserted_at,
        action: fragment("'visit.' || CAST(? AS text)", e.kind),
        actor: a.name,
        actor_id: e.actor_id,
        source: "visit",
        subject: b.id,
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
