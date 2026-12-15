defmodule Ritmica.BookingSeriesTest do
  use Ritmica.DataCase, async: false

  import Ritmica.SchedulingFixtures
  import Phoenix.ConnTest, only: [get: 2]
  import Phoenix.LiveViewTest
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]
  alias Ritmica.Scheduling.{Booking, BookingSeries}

  @endpoint RitmicaWeb.Endpoint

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

  test "weekly repeats skip whole weeks and include each selected day in chronological order" do
    branch = %{time_zone: "Etc/UTC"}
    request = %{starts_at: ~U[2027-03-01 11:00:00Z]}

    fields = %{
      "series_enabled" => "true",
      "series_frequency" => "week",
      "series_gap" => "1",
      "series_end" => "date",
      "series_until" => "2027-03-19",
      "series_day" => "2027-03-02",
      "series_weekdays" => ["5", "1", "3"]
    }

    assert {:ok, [^request | repeats]} = BookingSeries.requests(branch, request, fields)

    assert Enum.map(repeats, &DateTime.to_date(&1.starts_at)) ==
             [~D[2027-03-03], ~D[2027-03-05], ~D[2027-03-15], ~D[2027-03-17], ~D[2027-03-19]]

    assert {:error, :invalid_series} =
             BookingSeries.requests(branch, request, %{fields | "series_weekdays" => [""]})

    assert {:error, :invalid_series} =
             BookingSeries.requests(branch, request, %{fields | "series_weekdays" => ["8"]})

    legacy = Map.take(fields, ["series_enabled", "series_frequency"])
    assert {:ok, [^request, repeat]} = BookingSeries.requests(branch, request, legacy)
    assert DateTime.to_date(repeat.starts_at) == ~D[2027-03-08]
  end

  test "the journal switches weekly days and previews the dates that will be saved" do
    capture_workplace_mail()
    s = provisioned_studio("choose-booking-repeat-days")
    p = performer(s)
    shift(s, p)
    day = Date.beginning_of_week(s.day)

    path =
      "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/journal?new=1&day=#{day}"

    {:ok, view, _} = live(staff_conn(s.owner, "choose-repeat-days@example.test"), path)
    render_click(element(view, "#new-journal-entry-form [phx-value-panel=series]"))

    render_change(element(view, "#new-journal-entry-form"), %{
      "entry" => %{
        "series_enabled" => "true",
        "series_frequency" => "week",
        "series_count" => "2",
        "series_day" => to_string(day)
      }
    })

    assert has_element?(
             view,
             ".appointment-weekdays button[phx-value-day='1'][aria-pressed=true]"
           )

    refute has_element?(view, "[name='entry[series_client]']")
    render_click(element(view, ".appointment-weekdays button[phx-value-day='3']"))

    assert has_element?(
             view,
             ".appointment-weekdays button[phx-value-day='3'][aria-pressed=true]"
           )

    assert has_element?(
             view,
             ".appointment-series-preview",
             "Дополнительных записей с этим клиентом: 2"
           )

    assert has_element?(
             view,
             ".appointment-series-preview",
             Calendar.strftime(Date.add(day, 2), "%d.%m")
           )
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
    refute Map.has_key?(attrs, "series_weekdays")

    assert {:ok, changed} =
             BookingSeries.save_template(
               s.owner.id,
               s.org.id,
               s.branch.id,
               Map.merge(attrs, %{"series_gap" => "2", "series_weekdays" => ["5", "2"]})
             )

    assert changed.id == pattern.id
    assert changed.interval == 3
    assert {:ok, [stored]} = BookingSeries.templates(s.owner.id, s.org.id, s.branch.id)
    assert stored.weekdays == [2, 5]

    assert BookingSeries.apply_template(%{"series_template" => to_string(stored.id)}, [stored])[
             "series_weekdays"
           ] == [2, 5]

    assert {:error, _} =
             BookingSeries.save_template(s.owner.id, s.org.id, s.branch.id + 999, attrs)

    assert {:error, _} = BookingSeries.templates(s.owner.id + 999, s.org.id, s.branch.id)
  end
end
