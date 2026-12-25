defmodule Ritmica.Scheduling.SetupAvailability do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Access, Blocks, Repo}
  alias Ritmica.Scheduling.{BookingWeek, Calendar, Occupancy, Scope, Series, Session, Window}

  @days 7

  def read(actor, org, branch_id, now \\ DateTime.utc_now()) do
    Access.run(actor, org, :schedule, fn
      %{role: :owner} = member ->
        with {:ok, branch} <- Scope.branch(member, org, branch_id) do
          today = Calendar.local_date(now, branch)
          dates = Date.range(today, Date.add(today, @days - 1))

          {groups, individual, individual_start} =
            BookingWeek.setup_options(branch, dates, now, member)

          group_enabled? = groups != [] and Blocks.enabled?(org, :group_classes)

          group_start =
            if group_enabled? and is_nil(individual_start),
              do: first_group(branch, groups, dates, now)

          {:ok,
           %{
             offer?: individual != [] or group_enabled?,
             group_only?: individual == [] and group_enabled?,
             person: (List.first(individual) || List.first(groups)) |> assigned_person(),
             today: today,
             window?:
               branch.schedule_mode == :master and has_window?(branch, individual, dates, now),
             date: slot_date(individual_start || group_start, branch),
             days: @days
           }}
        end

      _ ->
        {:error, :forbidden}
    end)
  end

  defp assigned_person({offer, _}), do: offer.performer_id
  defp assigned_person(nil), do: nil

  defp slot_date(%DateTime{} = instant, branch), do: Calendar.local_date(instant, branch)
  defp slot_date(nil, _), do: nil

  defp has_window?(branch, rows, dates, now) do
    offers =
      Enum.group_by(rows, fn {o, _} -> o.performer_id end, fn {o, _} -> o.service_id end)

    {left, _} = Calendar.bounds(dates.first, branch)
    {_, right} = Calendar.bounds(dates.last, branch)

    offers != %{} and
      Enum.any?(Window.overlapping(branch, Map.keys(offers), {left, right}), fn window ->
        window.kind in [:open, :exact] and DateTime.after?(window.ends_at, now) and
          (window.service_ids in [nil, []] or
             Enum.any?(window.service_ids, &(&1 in offers[window.performer_id])))
      end)
  end

  defp first_group(branch, offers, dates, now) do
    policies = Map.new(offers, fn {o, policy} -> {{o.service_id, o.performer_id}, policy} end)
    {_, last} = Calendar.bounds(dates.last, branch)
    {services, people} = policies |> Map.keys() |> Enum.unzip()

    query =
      from(s in Session,
        as: :session,
        join: series in Series,
        on:
          series.id == s.series_id and series.organization_id == s.organization_id and
            series.kind == :group,
        join: o in Occupancy,
        on: o.id == s.occupancy_id and o.organization_id == s.organization_id and o.active,
        where:
          s.organization_id == ^branch.organization_id and s.branch_id == ^branch.id and
            s.service_id in ^Enum.uniq(services) and s.performer_id in ^Enum.uniq(people) and
            is_nil(s.cancelled_at) and is_nil(s.attendance_closed_at) and
            s.starts_at >= ^now and s.starts_at < ^last,
        where:
          not exists(
            from(item in Ritmica.Payments.ShiftItem,
              where: item.session_id == parent_as(:session).id
            )
          )
      )

    query
    |> Session.with_seat_count()
    |> Repo.all()
    |> Enum.find_value(fn {session, taken} ->
      policy = policies[{session.service_id, session.performer_id}]

      if policy && taken < session.capacity &&
           Calendar.in_booking_window?(session.starts_at, Map.merge(branch, policy), now),
         do: session.starts_at
    end)
  end
end
