defmodule Ritmica.ClassicAvailabilityTest do
  # Studio provisioning takes locks on shared tables while installing the schema.
  use Ritmica.DataCase, async: false

  import Ritmica.SchedulingFixtures

  alias Ritmica.{Bookings, OrganizationStorage, Organizations, Scheduling}
  alias Ritmica.Scheduling.{OnlineHours, Projection}

  test "daily Classic batches projections and returns the same ordered offers as the per-performer path" do
    s = provisioned_studio("classic-daily-batch")
    public!(s)
    first = performer(s, "Анна")
    shift(s, first)

    for {hour, minute} <- [{9, 0}, {10, 30}, {12, 0}, {13, 30}, {15, 0}, {16, 30}] do
      start = moment(s, Time.new!(hour, minute, 0))

      assert {:ok, [_]} =
               Bookings.book(s.owner.id, s.org.id, DateTime.to_iso8601(start), s.customer.id, [
                 selection(s, start, first)
               ])
    end

    assert {:ok, _} =
             OrganizationStorage.run(s.org.id, fn ->
               OnlineHours.put(s.branch, first.id, s.day, [18 * 60 + 10, 20 * 60], {480, 1200})
             end)

    {initial, single_cold} = count_selects(fn -> classic(s) end)
    assert initial == reference(s)
    assert Enum.map(initial, & &1.starts_at) == [moment(s, ~T[18:10:00])]
    {^initial, single_warm} = count_selects(fn -> classic(s) end)

    for number <- 2..6 do
      next = performer(s, "Исполнитель #{number}")
      shift(s, next)
    end

    {six, six_cold} = count_selects(fn -> classic(s) end)
    assert six == reference(s)
    {^six, six_warm} = count_selects(fn -> classic(s) end)

    night = performer(s, "Ночная смена")
    shift(s, night, %{starts_at: ~T[22:00:00], ends_at: ~T[02:00:00]})
    {seven, seven_cold} = count_selects(fn -> classic(s) end)
    assert seven == reference(s)

    assert Enum.any?(
             seven,
             &(&1.performer_id == night.id and &1.starts_at == moment(s, ~T[23:30:00]))
           )

    {^seven, seven_warm} = count_selects(fn -> classic(s) end)

    next_day = Date.add(s.day, 1)
    start = moment(s, ~T[00:00:00], next_day)

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "after-midnight", s.customer.id, [
               selection(s, start, night)
             ])

    {stale, stale_selects} = count_selects(fn -> classic(s) end)
    assert stale == reference(s)

    refute Enum.any?(
             stale,
             &(&1.performer_id == night.id and &1.starts_at == moment(s, ~T[23:30:00]))
           )

    assert classic(s, Date.add(s.day, 3)) == []

    assert single_warm > 0 and single_cold > 0

    assert single_warm == six_warm and six_warm == seven_warm
    assert single_cold == six_cold and six_cold == seven_cold and seven_cold == stale_selects
  end

  test "managed Pro keeps the same starts and constant SELECT count" do
    s = provisioned_studio("classic-managed-daily-batch")
    public!(s)

    Repo.get!(Organizations.OwnerSetup, s.org.id)
    |> Ecto.Changeset.change(setup_owner_id: s.owner.id, setup_step: :complete)
    |> Repo.update!()

    assert {:ok, _} =
             Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
               address: "Тестовая 1",
               opening_hours: %{
                 "days" => Enum.map(1..7, &to_string/1),
                 "from" => "10:00",
                 "to" => "22:00"
               }
             })

    first = performer(s, "Первый")
    rule(s, first, %{day: s.day, kind: :shift, starts_at: ~T[08:00:00], ends_at: ~T[14:00:00]})
    {initial, single} = count_selects(fn -> classic(s) end)
    assert initial == reference(s)
    assert hd(initial).starts_at == moment(s, ~T[10:15:00])

    for number <- 2..7 do
      next = performer(s, "Исполнитель #{number}")
      rule(s, next, %{day: s.day, kind: :shift, starts_at: ~T[08:00:00], ends_at: ~T[14:00:00]})
    end

    assert single > 0
    {seven, ^single} = count_selects(fn -> classic(s) end)
    assert seven == reference(s)
    assert Enum.filter(seven, &(&1.performer_id == first.id)) == initial

    assert {:ok, 0} =
             OrganizationStorage.run(s.org.id, fn -> {:ok, Repo.aggregate(Projection, :count)} end)
  end

  defp classic(s, day \\ nil) do
    assert {:ok, %{slots: slots, sessions: []}} =
             Scheduling.public_availability(
               s.org.slug,
               s.branch.id,
               s.service.id,
               day || s.day,
               :any,
               :classic
             )

    slots
  end

  defp reference(s) do
    assert {:ok, %{slots: slots}} =
             Scheduling.public_availability(s.org.slug, s.branch.id, s.service.id, s.day)

    slots
  end

  defp count_selects(fun) do
    ref = make_ref()

    :ok =
      :telemetry.attach(
        ref,
        [:ritmica, :repo, :query],
        &__MODULE__.record_select/4,
        {ref, self()}
      )

    try do
      result = fun.()
      {result, drain_selects(ref, 0)}
    after
      :telemetry.detach(ref)
    end
  end

  def record_select(_, _, %{query: query}, {ref, pid}) do
    if self() == pid and String.starts_with?(query, "SELECT"), do: send(pid, {ref, :select})
  end

  defp drain_selects(ref, count) do
    receive do
      {^ref, :select} -> drain_selects(ref, count + 1)
    after
      0 -> count
    end
  end
end
