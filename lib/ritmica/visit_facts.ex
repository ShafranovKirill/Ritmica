defmodule Ritmica.VisitFacts do
  @moduledoc "Scoped visit snapshots and settlement steps inside an organization transaction."
  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Scheduling.{Booking, Scope, Session}

  def counted(query) do
    from(b in query,
      as: :visit,
      where:
        not b.payment_hold and
          not exists(
            from(child in Booking, where: child.rescheduled_from_id == parent_as(:visit).id)
          )
    )
  end

  # Used on counted bookings. A pending RSVP becomes an absence only when
  # staff explicitly corrected the session after it ended.
  defmacro credited(booking, now) do
    quote do
      unquote(booking).status in [:confirmed, :completed] and
        not unquote(booking).payment_hold and unquote(booking).ends_at <= unquote(now) and
        (is_nil(unquote(booking).session_id) or unquote(booking).attendance != :waiting or
           is_nil(unquote(booking).attendance_changed_at) or
           unquote(booking).attendance_changed_at < unquote(booking).ends_at)
    end
  end

  def attended(query) do
    from(b in counted(query), where: credited(b, ^DateTime.utc_now()))
  end

  @doc "Display state at read time, independent of financial completion."
  def display_status(%{payment_hold: true}), do: :payment_hold

  def display_status(%{status: status} = booking) when status in [:confirmed, :completed] do
    cond do
      DateTime.before?(DateTime.utc_now(), booking.ends_at) ->
        if booking.attendance == :acknowledged, do: :acknowledged, else: :waiting

      booking.session_id && booking.attendance == :waiting && booking.attendance_changed_at &&
          not DateTime.before?(booking.attendance_changed_at, booking.ends_at) ->
        :no_show

      status == :completed ->
        :completed

      true ->
        :arrived
    end
  end

  def display_status(%{status: status}), do: status

  def lock_for_payment(member, ids) do
    visible = from(b in scoped_bookings(member), select: b.id)

    if Enum.all?(ids, &is_integer/1) and Enum.uniq(ids) == ids do
      rows =
        Repo.all(
          from(b in Booking,
            where: b.id in ^ids and b.id in subquery(visible),
            order_by: b.id,
            lock: "FOR NO KEY UPDATE"
          )
        )

      Ritmica.VisitData.Relations.rows(
        rows,
        :payment_visits,
        {:company, member.organization_id},
        :booking
      )

      by_id = Map.new(rows, &{&1.id, &1})

      if length(rows) == length(ids),
        do: {:ok, Enum.map(ids, &Map.fetch!(by_id, &1))},
        else: {:error, :not_found}
    else
      {:error, :not_found}
    end
  end

  def completed_ids(member, branch, performer, start, stop, currency) do
    {left, _} = Ritmica.Scheduling.Calendar.bounds(start, branch)
    {_, right} = Ritmica.Scheduling.Calendar.bounds(stop, branch)

    Repo.all(
      from([b, s] in scoped_bookings(member),
        where:
          b.branch_id == ^branch.id and
            coalesce(s.performer_id, b.performer_id) == ^performer and b.status == :completed and
            b.currency == ^currency and b.starts_at >= ^left and b.starts_at < ^right,
        select: b.id
      )
    )
  end

  def booking!(id), do: Repo.get!(Booking, id)

  def campaign_visits(org),
    do:
      from(b in Booking,
        where: b.organization_id == ^org,
        select: %{id: b.id, organization_id: b.organization_id, status: b.status}
      )

  def bookings do
    from(b in Booking,
      select:
        map(b, [:id, :organization_id, :branch_id, :session_id, :payment_hold, :starts_at, :terms])
    )
  end

  defdelegate finish_hold(ids, action), to: Ritmica.Scheduling.PaymentHold, as: :finish
  defdelegate local_date(time, branch), to: Ritmica.Scheduling.Calendar

  def refund_event(booking, actor, kind, refund_id, amount)
      when kind in [:refund_started, :refund_completed],
      do:
        Ritmica.Scheduling.Event.record(
          booking,
          {:staff, actor},
          kind,
          nil,
          nil,
          refund_id,
          amount
        )

  @doc false
  def note_target(member, id, opts \\ [])

  def note_target(member, id, opts) when is_integer(id),
    do: Access.found(Repo.one(from(b in scoped_bookings(member), where: b.id == ^id), opts))

  def note_target(_, _, _), do: {:error, :not_found}

  @doc false
  def benefit_booking_branches(member, entries) do
    ids = for %{booking_id: id} <- entries, is_integer(id), do: id

    member
    |> scoped_bookings()
    |> where([b], b.id in ^ids)
    |> select([b], {b.id, b.branch_id})
    |> Repo.all()
    |> Map.new()
    |> tap(fn locations ->
      if Ritmica.RelationRead.enabled?(:v) do
        Ritmica.VisitData.Relations.dependencies(
          :benefit_locations,
          Enum.map(Map.keys(locations), &{:booking, &1}),
          :location,
          fn id -> [Map.fetch!(locations, id)] end
        )
      end
    end)
  end

  @doc false
  def scoped_bookings(%Access{} = member) do
    branches = from(b in Access.branches(member), select: b.id)

    query =
      from(b in Booking,
        left_join: s in Session,
        on: s.id == b.session_id,
        where: b.organization_id == ^member.organization_id and b.branch_id in subquery(branches)
      )

    if Ritmica.Permissions.own_only?(member) do
      performers = from(p in Scope.performers(member), select: p.id)

      from([b, s] in query,
        where: coalesce(s.performer_id, b.performer_id) in subquery(performers)
      )
    else
      query
    end
  end
end
