defmodule Ritmica.Scheduling.Availability do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Access
  alias Ritmica.Repo
  alias Ritmica.Scheduling.Calendar
  alias Ritmica.Scheduling.Journal
  alias Ritmica.Scheduling.Offers
  alias Ritmica.Scheduling.Scope
  alias Ritmica.Scheduling.Series
  alias Ritmica.Scheduling.Session

  def availability(actor, org, branch_id, service_id, %Date{} = day, performer \\ :any) do
    Access.run(actor, org, :schedule, fn membership ->
      available(membership, org, branch_id, service_id, day, performer)
    end)
  end

  def reschedule_availability(actor, org, branch_id, booking_id, %Date{} = day, performer)
      when is_integer(booking_id) do
    Access.run(actor, org, :schedule, fn member ->
      case Journal.note_target(member, booking_id) do
        {:ok, %{status: :confirmed, payment_hold: false, occupancy_id: id} = booking}
        when is_integer(id) ->
          available(member, org, branch_id, booking.service_id, day, performer, id)

        _ ->
          {:error, :unavailable}
      end
    end)
  end

  def public_availability(
        slug,
        branch_id,
        service_id,
        %Date{} = day,
        performer \\ :any,
        scope \\ :public
      )
      when scope in [:public, :classic] do
    with {:ok, org} <- Scope.public_organization(slug) do
      Ritmica.OrganizationStorage.run(org.id, fn ->
        with :ok <- Scope.allow_public(org.id) do
          available(scope, org.id, branch_id, service_id, day, performer)
        end
      end)
    end
  end

  def preview_availability(org, branch, service, %Date{} = day, performer) do
    Ritmica.OrganizationStorage.run(org, fn ->
      available(:public, org, branch, service, day, performer)
    end)
  end

  def form_day(org, branch, service, day, performer, scope, allow, channel) do
    read = fn -> available(scope, org, branch, service, day, performer, nil, allow) end

    case channel do
      :published -> read.()
      :preview -> Ritmica.OrganizationStorage.run(org, read)
    end
  end

  defp available(scope, org, branch_id, service_id, day, performer, ignored \\ nil, allow \\ nil)

  # A continuation is the last inspected local date, never a promise of availability.
  defp available(scope, org, branch_id, service, {:next, after_date}, performer, nil, allow) do
    with {:ok, branch} <- Scope.branch(scope, org, branch_id) do
      branch = Ritmica.Catalog.booking_policy(branch, service)
      now = DateTime.utc_now()
      today = Calendar.local_date(now, branch)
      first = max(0, Date.diff(after_date, today) + 1)
      last = min(first + 13, branch.booking_horizon_days)
      empty = %{date: nil, continue_after: nil, slots: [], sessions: []}

      if first > last do
        {:ok, empty}
      else
        offers =
          Offers.for_service(branch, service, performer, scope)
          |> Enum.reject(&(&1.service_type == "group"))
          |> Enum.filter(allow || fn _ -> true end)

        lock_offers(org, offers)
        dates = Date.range(Date.add(today, first), Date.add(today, last))

        case individual_slots(branch, offers, dates, now, true, first_available: true) do
          [] ->
            more = if offers != [] and last < branch.booking_horizon_days, do: dates.last
            {:ok, %{empty | continue_after: more}}

          [slot | _] = rows ->
            date = Calendar.local_date(slot.starts_at, branch)
            {:ok, %{empty | date: date, slots: rows}}
        end
      end
    end
  end

  defp available(scope, org, branch_id, service_id, day, performer, ignored, allow)
       when is_integer(service_id) and (performer == :any or is_integer(performer)) do
    with {:ok, branch} <- Scope.branch(scope, org, branch_id) do
      branch = Ritmica.Catalog.booking_policy(branch, service_id)
      now = DateTime.utc_now()

      today = Calendar.local_date(now, branch)
      starts? = match?({:starts, _}, day)
      day = if starts?, do: elem(day, 1), else: day
      last = Date.add(today, branch.booking_horizon_days)

      if Date.diff(day, today) in 0..branch.booking_horizon_days do
        offers = Offers.for_service(branch, service_id, performer, scope)
        offers = if allow, do: Enum.filter(offers, allow), else: offers

        Ritmica.Visits.Relations.rows(
          offers,
          :day_staff,
          {:service, service_id},
          :performer,
          & &1.performer_id
        )

        individual = Enum.reject(offers, &(&1.service_type == "group"))

        lock_offers(org, offers)

        result =
          individual_slots(
            branch,
            individual,
            Date.range(day, day),
            now,
            not match?(%Access{}, scope),
            day_state: if(starts?, do: day),
            ignored: ignored
          )

        if starts? do
          {slots, closed} = result
          {:ok, %{slots: slots, closed: closed, last_date: last}}
        else
          sessions =
            if scope == :classic or offers == [] or not is_nil(allow),
              do: [],
              else: sessions(branch, service_id, day, offers, now)

          {:ok, %{slots: result, sessions: sessions}}
        end
      else
        if starts?,
          do: {:ok, %{slots: [], closed: false, last_date: last}},
          else: {:ok, %{slots: [], sessions: []}}
      end
    end
  end

  defp available(_, _, _, _, _, _, _, _), do: {:error, :invalid_selection}

  defp lock_offers(_, []), do: :ok

  defp lock_offers(org, offers),
    do: Scope.lock_performers(org, Enum.map(offers, & &1.performer_id), :read)

  defp individual_slots(_, [], _, _, _, opts), do: if(opts[:day_state], do: {[], false}, else: [])

  defp individual_slots(branch, offers, dates, now, public?, opts) do
    Ritmica.Scheduling.BookingWeek.service_slots(
      branch,
      offers,
      dates,
      now,
      public?,
      [performers_locked?: true] ++ opts
    )
    |> sort_slots()
  end

  defp sort_slots({slots, closed}), do: {sort_slots(slots), closed}

  defp sort_slots(slots) do
    slots |> Enum.sort_by(&{DateTime.to_unix(&1.starts_at, :microsecond), &1.performer_id})
  end

  defp sessions(branch, service_id, day, offers, now) do
    {left, right} = Calendar.bounds(day, branch)
    by_performer = Map.new(offers, &{&1.performer_id, &1})

    query =
      from(s in Session,
        as: :session,
        where:
          s.series_id in subquery(
            from(series in Series, where: series.kind == :group, select: series.id)
          ),
        where:
          not exists(
            from(i in Ritmica.Payments.ShiftItem, where: i.session_id == parent_as(:session).id)
          ) and
            s.branch_id == ^branch.id and s.service_id == ^service_id and
            s.performer_id in ^Map.keys(by_performer) and s.starts_at >= ^left and
            s.starts_at < ^right and is_nil(s.cancelled_at) and
            s.public_booking_mode == :online
      )

    query = Session.with_seat_count(query)

    for {session, taken} <- Repo.all(query),
        Calendar.in_booking_window?(session.starts_at, branch, now) do
      Map.merge(by_performer[session.performer_id], %{
        session_id: session.id,
        series_id: session.series_id,
        starts_at: session.starts_at,
        ends_at: session.ends_at,
        duration_minutes: DateTime.diff(session.ends_at, session.starts_at, :minute),
        buffer_before_minutes: session.buffer_before_minutes,
        buffer_after_minutes: session.buffer_after_minutes,
        capacity: session.capacity,
        remaining: session.capacity - taken
      })
    end
  end
end
