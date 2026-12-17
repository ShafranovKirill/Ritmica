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
    field(:history_operation, :string, load_in_query: false)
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

    # Older studios can still receive audit events before the v20 generated column exists.
    opts = Keyword.put(opts, :returning, __schema__(:fields) -- [:history_operation])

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

  @doc """
  History of one entity, including changes, actor and branch, newest first by default.
  Pass an integer ID or an explicit {:key, string} and use page.next for the next page.

      Audit.history(actor, org, "class_session", session.id)
      Audit.history(actor, org, "class_series", series.id, %{action: "class_series.created"})
  """
  def history(actor, org, type, subject, filters \\ %{}, cursor \\ nil) do
    filters = Map.drop(filters, [:subject, :subject_key, :subject_type])

    case subject do
      id
      when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807 and is_binary(type) and
             type != "" ->
        overview(actor, org, Map.merge(filters, %{subject_type: type, subject: id}), cursor)

      {:key, key} when is_binary(key) and key != "" and is_binary(type) and type != "" ->
        overview(actor, org, Map.merge(filters, %{subject_type: type, subject_key: key}), cursor)

      _ ->
        {:error, :invalid_subject}
    end
  end

  @page_sizes Ritmica.ListPage.sizes()
  def page_sizes, do: @page_sizes

  def overview(actor, org, filters, before), do: read_page(actor, org, filters, before, nil)

  def schedule_history(actor, org, series_id, session_ids, cursor) do
    filters = %{schedule: {series_id, session_ids}, page_size: Ritmica.ListPage.size()}
    read_page(actor, org, filters, cursor, nil)
  end

  def registry(actor, org, filters, before, offset),
    do: read_page(actor, org, filters, before, offset)

  defp read_page(actor, org, filters, before, offset) do
    OrganizationStorage.for_account(actor, org, :manage, fn context, _ ->
      # Comment undo also emits a booking event; keep its legacy detail URL accessible.
      audit = from(e in audit_rows(org), where: e.action != "visit.comment_undo")
      visits = visit_rows(org)
      opts = [prefix: OrganizationStorage.prefix(context)]
      {requested, filters} = Map.pop(filters, :page_size)
      size = if requested in @page_sizes, do: requested, else: 50
      direction = if filters[:sort] == :oldest, do: :asc, else: :desc

      rows =
        (Repo.all(filter(audit, filters, before, "audit", direction, size), opts) ++
           visit_page(visits, filters, before, direction, size, opts))
        |> Enum.sort_by(&{DateTime.to_unix(&1.date, :microsecond), &1.source, &1.id}, direction)

      visible = Enum.take(rows, size)

      visible =
        if Map.has_key?(filters, :schedule) do
          ids = Enum.flat_map(visible, &Map.values(&1.changes["space_id"] || %{}))
          names = space_names(ids, org, opts)
          Enum.map(visible, &Map.put(&1, :space_names, names))
        else
          visible
        end

      last = List.last(visible)

      page = %{
        rows: visible,
        size: size,
        more?: length(rows) > size,
        next: if(length(rows) > size, do: {last.date, last.source, last.id})
      }

      if is_integer(offset) do
        options = Ritmica.Audit.Registry.options(context, filters, offset)

        subjects =
          options.subjects ++ Enum.map(visible, &{&1.subject_type, &1.subject, &1.subject_key})

        names = Ritmica.Audit.Registry.names(subjects, org, opts)
        {:ok, Map.merge(page, %{options: options, names: names})}
      else
        {:ok, page}
      end
    end)
  end

  def detail(actor, org, source, id) when source in ["audit", "visit"] do
    OrganizationStorage.for_account(actor, org, :manage, fn context, _ ->
      rows = if source == "audit", do: audit_rows(org), else: visit_rows(org)

      opts = [prefix: OrganizationStorage.prefix(context)]
      entry = Repo.one(from(row in subquery(rows), where: row.id == ^id), opts)

      if entry do
        subject = {entry.subject_type, entry.subject, entry.subject_key}
        names = Ritmica.Audit.Registry.names([subject], org, opts)

        detail =
          entry
          |> with_space_names(org, opts)
          |> Map.put(:subject_name, names[{entry.subject_type, entry.subject}])

        {:ok, detail}
      else
        {:ok, nil}
      end
    end)
  end

  defp with_space_names(%{changes: %{"space_id" => change}} = entry, org, opts) do
    Map.put(entry, :space_names, space_names(Map.values(change), org, opts))
  end

  defp with_space_names(entry, _org, _opts), do: entry

  defp space_names([], _, _), do: %{}

  defp space_names(values, org, opts) do
    ids = Enum.filter(values, &is_integer/1)

    Repo.all(
      from(space in Ritmica.Spaces.Space,
        where: space.organization_id == ^org and space.id in ^ids,
        select: {space.id, space.name}
      ),
      opts
    )
    |> Map.new()
  end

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
        operation: e.history_operation,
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
      on: a.id == e.history_actor_id,
      where: e.organization_id == ^org,
      select: %{
        id: e.id,
        date: e.inserted_at,
        operation: e.history_operation,
        action: fragment("'visit.' || CAST(? AS text)", e.kind),
        actor: a.name,
        actor_id: e.history_actor_id,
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

  # Only bookings can match the visit stream. Skip its joins for every other entity.
  defp visit_page(_, %{schedule: _}, _, _, _, _), do: []
  defp visit_page(_, %{subject_type: type}, _, _, _, _) when type != "booking", do: []
  defp visit_page(_, %{subject_key: _}, _, _, _, _), do: []

  defp visit_page(query, filters, before, direction, size, opts),
    do: Repo.all(filter(query, filters, before, "visit", direction, size), opts)

  defp filter(query, filters, cursor, source, direction, size) do
    query =
      from(row in subquery(query),
        order_by: [{^direction, row.date}, {^direction, row.id}],
        limit: ^(size + 1)
      )

    query =
      Enum.reduce(filters, query, fn
        {:from, value}, q ->
          where(q, [row], row.date >= ^value)

        {:until, value}, q ->
          where(q, [row], row.date < ^value)

        {:sort, _}, q ->
          q

        {:anonymous, value}, q ->
          where(q, [row], is_nil(row.actor_id) and row.initiator == ^value)

        {:branch, :none}, q ->
          where(q, [row], is_nil(row.branch))

        {:actor, value}, q ->
          where(q, [row], row.actor_id == ^value)

        {:schedule, {nil, ids}}, q ->
          where(q, [row], row.subject_type == "class_session" and row.subject in ^ids)

        {:schedule, {series, ids}}, q ->
          where(
            q,
            [row],
            (row.subject_type == "class_series" and row.subject == ^series) or
              (row.subject_type == "class_session" and row.subject in ^ids)
          )

        {:subject_type, value}, q ->
          where(q, [row], row.subject_type == ^value)

        {:subject_key, value}, q ->
          where(q, [row], row.subject_key == ^value)

        {:subject, value}, q ->
          where(q, [row], row.subject == ^value)

        {:operation, value}, q ->
          where(q, [row], row.operation == ^value)

        {:action, value}, q ->
          where(q, [row], row.action == ^value)

        {:branch, value}, q ->
          where(q, [row], row.branch == ^value)
      end)

    case cursor do
      {date, ^source, id} when direction == :asc ->
        where(
          query,
          [row],
          fragment(
            "(?, ?) > (?, ?)",
            row.date,
            row.id,
            type(^date, :utc_datetime_usec),
            type(^id, :integer)
          )
        )

      {date, other, _} when direction == :asc and source > other ->
        where(query, [row], row.date >= ^date)

      {date, _, _} when direction == :asc ->
        where(query, [row], row.date > ^date)

      {date, ^source, id} ->
        where(
          query,
          [row],
          fragment(
            "(?, ?) < (?, ?)",
            row.date,
            row.id,
            type(^date, :utc_datetime_usec),
            type(^id, :integer)
          )
        )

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
