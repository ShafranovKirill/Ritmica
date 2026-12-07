defmodule Ritmica.BookingSeriesTest do
  use Ritmica.DataCase, async: false

  import Ritmica.SchedulingFixtures
  alias Ritmica.Scheduling.{Booking, BookingSeries}

  test "a bad repeat rolls back the initial booking, with the conflicting date reported" do
    s = studio("individual-series")
    staff = performer(s)
    shift(s, staff)

    request = selection(s, moment(s, ~T[10:00:00]), staff)
    params = %{"series_enabled" => "true", "series_count" => "1"}

    assert {:ok, [^request, repeat] = requests} =
             BookingSeries.requests(s.branch, request, params)

    assert repeat.starts_at == moment(s, ~T[10:00:00], Date.add(s.day, 1))

    assert {:error, {:unavailable, [%{starts_at: dt}]}} =
             Ritmica.Bookings.book(s.owner.id, s.org.id, "series", s.customer.id, requests)

    assert dt == repeat.starts_at
    refute Repo.exists?(Booking)

    shift(s, staff, %{weekday: Date.day_of_week(Date.add(s.day, 1))})

    assert {:ok, [_, _] = ids} =
             Ritmica.Bookings.book(s.owner.id, s.org.id, "series", s.customer.id, requests)

    assert {:ok, ^ids} =
             Ritmica.Bookings.book(s.owner.id, s.org.id, "series", s.customer.id, requests)
  end

  test "monthly patterns stay anchored across short months and support an inclusive end date" do
    branch = %{time_zone: "Etc/UTC"}
    request = %{starts_at: ~U[2027-01-31 13:15:00Z], note: "keep me"}

    attrs = %{
      "series_enabled" => "true",
      "series_frequency" => "month",
      "series_end" => "date",
      "series_until" => "2027-03-31"
    }

    assert {:ok, [^request, feb, mar]} = BookingSeries.requests(branch, request, attrs)
    assert DateTime.compare(feb.starts_at, ~U[2027-02-28 13:15:00Z]) == :eq
    assert DateTime.compare(mar.starts_at, ~U[2027-03-31 13:15:00Z]) == :eq
    assert mar.note == request.note
    assert {:ok, [^request]} = BookingSeries.requests(branch, request, %{})

    assert {:error, :invalid_series} =
             BookingSeries.requests(branch, request, %{attrs | "series_until" => "2040-01-01"})
  end

  test "patterns resolve wall-clock times in the branch zone and reject daylight savings gaps" do
    branch = %{time_zone: "America/New_York"}
    request = %{starts_at: ~U[2027-03-13 07:30:00Z]}

    assert {:error, {:ambiguous_or_missing_local_time, [~D[2027-03-14]]}} =
             BookingSeries.requests(branch, request, %{"series_enabled" => true})
  end

  test "only authorized branch templates can be loaded and updated" do
    s = studio("template-scope")
    form = %{"series_frequency" => "week", "series_gap" => "1", "series_name" => "Йога"}
    assert {:ok, pattern} = BookingSeries.save_template(s.owner.id, s.org.id, s.branch.id, form)
    assert {:ok, [loaded]} = BookingSeries.templates(s.owner.id, s.org.id, s.branch.id)
    assert pattern.id == loaded.id
    attrs = BookingSeries.apply_template(%{"series_template" => to_string(loaded.id)}, [loaded])
    assert attrs["series_name"] == "Йога"
    assert attrs["series_frequency"] == "week"
    assert attrs["series_gap"] == "1"

    assert {:ok, changed} =
             BookingSeries.save_template(
               s.owner.id,
               s.org.id,
               s.branch.id,
               Map.put(attrs, "series_gap", "2")
             )

    assert changed.id == pattern.id
    assert changed.interval == 3

    assert {:error, _} =
             BookingSeries.save_template(s.owner.id, s.org.id, s.branch.id + 999, attrs)

    assert {:error, _} = BookingSeries.templates(s.owner.id + 999, s.org.id, s.branch.id)
  end
end
