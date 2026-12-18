defmodule Ritmica.Scheduling.Availability do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Access
  alias Ritmica.Repo
  alias Ritmica.Identity.Membership
  alias Ritmica.Scheduling.Calendar
  alias Ritmica.Scheduling.Journal
  alias Ritmica.Scheduling.OnlineHours
  alias Ritmica.Scheduling.Offers
  alias Ritmica.Scheduling.Projection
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

  defp available(scope, org, branch_id, service_id, day, performer, ignored \\ nil)

  defp available(scope, org, branch_id, service_id, day, performer, ignored)
       when is_integer(service_id) and (performer == :any or is_integer(performer)) do
    with {:ok, branch} <- Scope.branch(scope, org, branch_id) do
      branch = Ritmica.Catalog.booking_policy(branch, service_id)
      now = DateTime.utc_now()

      if Date.diff(day, Calendar.local_date(now, branch)) in 0..branch.booking_horizon_days do
        offers = Offers.for_service(branch, service_id, performer, scope)
        Scope.lock_performers(org, Enum.map(offers, & &1.performer_id), :read)

        individual = Enum.reject(offers, &(&1.service_type == "group"))

        slots =
          if is_nil(ignored) and (scope == :classic or branch.schedule_mode != nil) do
            Ritmica.Scheduling.BookingWeek.service_slots(
              branch,
              individual,
              Date.range(day, day),
              now,
              not match?(%Membership{}, scope),
              performers_locked?: true
            )
          else
            day_slots(branch, individual, day, now, ignored, scope)
          end
          |> Enum.sort_by(&{DateTime.to_unix(&1.starts_at, :microsecond), &1.performer_id})

        sessions =
          if scope == :classic, do: [], else: sessions(branch, service_id, day, offers, now)

        {:ok, %{slots: slots, sessions: sessions}}
      else
        {:ok, %{slots: [], sessions: []}}
      end
    end
  end

  defp available(_, _, _, _, _, _, _), do: {:error, :invalid_selection}

  defp day_slots(_, [], _, _, _, _), do: []

  defp day_slots(branch, offers, day, now, ignored, scope) do
    ids = Enum.uniq(Enum.map(offers, & &1.performer_id))
    {left, right} = Calendar.bounds(day, branch)

    limits =
      {DateTime.add(left, -Enum.max(Enum.map(offers, & &1.buffer_before_minutes)), :minute),
       DateTime.add(
         right,
         Enum.max(Enum.map(offers, &(&1.duration_minutes + &1.buffer_after_minutes))),
         :minute
       )}

    days =
      Date.range(
        Calendar.local_date(elem(limits, 0), branch),
        Calendar.local_date(elem(limits, 1), branch)
      )

    free =
      if ignored do
        Calendar.free_windows(branch, ids, days, ignored)
      else
        Projection.read_window(branch, ids, days, performers_locked?: true)
      end

    rules =
      Ritmica.Scheduling.Window.overlapping(branch, ids, limits)
      |> Enum.group_by(& &1.performer_id)

    staff = branch.schedule_mode != nil or match?(%Membership{}, scope)
    hours = if staff, do: %{}, else: OnlineHours.window(branch, ids, Date.range(day, day))

    Enum.flat_map(offers, fn offer ->
      id = offer.performer_id

      slots(
        branch,
        offer,
        day,
        now,
        staff,
        Map.get(rules, id, []),
        Map.get(hours, {id, day}),
        free
      )
    end)
  end

  defp slots(branch, offer, day, now, staff, rules, hours, free) do
    read = fn date -> Map.get(free, {offer.performer_id, date}, []) end
    today = read.(day)

    if today == [] do
      []
    else
      minutes = hours || 0..1439//branch.booking_step_minutes

      minutes
      |> Enum.flat_map(fn minute ->
        Calendar.local_times(day, Time.add(~T[00:00:00], minute, :minute), branch)
      end)
      |> Enum.concat(
        if staff,
          do: Ritmica.Scheduling.Window.exact_starts(rules, branch, day),
          else: []
      )
      |> Enum.uniq_by(&DateTime.to_unix(&1, :microsecond))
      |> Enum.filter(fn start ->
        if branch.schedule_mode do
          Ritmica.Scheduling.OnlineHours.allowed_start?(
            branch,
            offer.performer_id,
            offer.service_id,
            start,
            now,
            rules,
            true
          )
        else
          Calendar.in_booking_window?(start, branch, now)
        end
      end)
      |> Enum.flat_map(fn starts_at ->
        ends_at = DateTime.add(starts_at, offer.duration_minutes, :minute)
        span = Calendar.occupied_span(starts_at, ends_at, offer)

        fits =
          Calendar.fits?(branch, span, fn
            ^day -> today
            adjacent -> read.(adjacent)
          end)

        if fits and
             Ritmica.Scheduling.Window.permits?(branch, rules, offer.service_id, starts_at, span),
           do: [Map.merge(offer, %{starts_at: starts_at, ends_at: ends_at})],
           else: []
      end)
    end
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
