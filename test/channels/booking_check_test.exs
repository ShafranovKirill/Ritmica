defmodule Ritmica.BookingCheckTest do
  use Ritmica.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.ConnTest, only: [get: 2]
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  require Phoenix.LiveView

  @endpoint RitmicaWeb.Endpoint

  alias Ritmica.{
    Bookings,
    Catalog,
    Identity,
    Organizations,
    Payments,
    Publication,
    PublicBooking,
    QueryProbe,
    SiteAddresses
  }

  alias Ritmica.Payments.Attempt
  alias Ritmica.Scheduling.Booking

  setup do
    :ok = capture_workplace_mail()
    s = studio("staff-booking-check")
    public!(s)
    trainer = performer(s)

    shift(s, trainer, %{weekday: nil, day: s.day, starts_at: ~T[10:00:00], ends_at: ~T[11:00:00]})

    %{s: s, trainer: trainer, actor: s.owner.id, org: s.org.id, branch: s.branch.id}
  end

  test "development links to the published location form by path", c do
    publish_location(c)
    Application.put_env(:ritmica, :local_site_addresses, true)
    on_exit(fn -> Application.delete_env(:ritmica, :local_site_addresses) end)
    assert {:ok, %{url: url, reason: nil}} = Publication.location_page(c.actor, c.org, c.branch)
    assert String.starts_with?(url, Ritmica.PublicURL.base_url() <> "/public/#{c.s.org.slug}/f/")
    assert {:ok, %{time: "10:15"}} = check(c)
  end

  test "uses the published day for one pair and does not create a visit", c do
    publish_location(c)

    assert {:ok, [%{service_id: service, service: "Pilates", performer_id: trainer}]} =
             PublicBooking.check_options(c.actor, c.org, c.branch)

    form = {c.s.org.slug, {:branch, :primary, c.branch}, nil}

    assert {:ok, %{starts: [_]}} =
             PublicBooking.availability(form, %{
               "view" => "starts",
               "service_id" => service,
               "performer_id" => trainer,
               "date" => to_string(c.s.day)
             })

    assert service == c.s.service.id
    assert trainer == c.trainer.id

    {result, _, queries} =
      QueryProbe.capture(fn -> check(c) end, self())

    assert result == {:ok, %{time: "10:15", payment: :none}}
    assert Enum.count(queries, &(QueryProbe.source(&1) == "offerings")) == 1
    refute Enum.any?(queries, &Regex.match?(~r/^(INSERT|UPDATE|DELETE)/i, &1.sql))
    assert Repo.aggregate(Booking, :count) == 0
    assert Repo.aggregate(Attempt, :count) == 0

    view = booking_view(c)
    open_check(view)
    submit_check(view, selection_params(c))
    assert_ready(view)
    assert %{payment: :none} = check_result(view)
  end

  test "checks the live store for required prepayment without creating an attempt", c do
    publish_location(c)

    previous = Application.get_env(:ritmica, :payment_adapters)

    Application.put_env(:ritmica, :payment_adapters, %{
      "booking_check_fixture" => Payments.YooKassa
    })

    on_exit(fn ->
      if previous do
        Application.put_env(:ritmica, :payment_adapters, previous)
      else
        Application.delete_env(:ritmica, :payment_adapters)
      end
    end)

    operator = c.s.operator.id
    assert {:ok, _} = Organizations.set_blocks(operator, c.org, [:online_booking, :payments])

    assert {:ok, store} =
             Payments.register_store(operator, c.org, %{
               provider: "booking_check_fixture",
               account_ref: "54281360",
               mode: :test,
               secret_ref: "RITMICA_PAYMENT_SECRET_BOOKING_CHECK"
             })

    assert {:ok, _} = Payments.set_store_active(operator, c.org, store.id, true)
    assert {:ok, _} = Payments.set_prepaid(c.actor, c.org, c.s.service.id, %{store_id: store.id})
    assert {:ok, %{time: "10:15", payment: :available}} = check(c)

    view = booking_view(c)
    open_check(view)
    submit_check(view, selection_params(c))
    assert_ready(view)
    assert %{payment: :available} = check_result(view)

    # Current writes prohibit this combination. Historical services can still have it.
    service = from(s in Catalog.Service, where: s.id == ^c.s.service.id)
    assert {1, _} = Repo.update_all(service, set: [payment_modes: ["onsite"]])
    assert_unverified(view, c)

    assert {1, _} =
             Repo.update_all(service, set: [payment_modes: ["pass"], prepayment_required: false])

    assert_unverified(view, c)

    assert {1, _} =
             Repo.update_all(service, set: [payment_modes: ["onsite"], pass_required: true])

    assert_unverified(view, c)

    assert {1, _} =
             Repo.update_all(service,
               set: [
                 payment_modes: nil,
                 pass_required: false,
                 prepayment_required: true,
                 price_min_minor: 150_000,
                 price_max_minor: 180_000
               ]
             )

    offer(c.s, c.trainer, c.s.branch, %{price_minor: 150_000, inherits_price: true, public: true})
    assert_unverified(view, c)

    assert {1, _} = Repo.update_all(service, set: [price_max_minor: nil])
    assert {:ok, _} = Payments.set_store_active(operator, c.org, store.id, false)
    assert_unverified(view, c)
    assert Repo.aggregate(Booking, :count) == 0
    assert Repo.aggregate(Attempt, :count) == 0
  end

  test "distinguishes a busy date from a missing public pair", c do
    publish_location(c)
    assert {:ok, %{time: "10:15"}} = check(c)

    assert {:ok, [_]} =
             Bookings.book(c.actor, c.org, "check-busy", c.s.customer.id, [
               selection(c.s, moment(c.s, ~T[10:15:00]), c.trainer)
             ])

    assert {:error, :no_time} = check(c)
    assert {:ok, [_]} = PublicBooking.check_options(c.actor, c.org, c.branch)

    assert {:ok, _} =
             Catalog.update_service(c.actor, c.org, c.s.service.id, %{booking_visible: false})

    assert {:error, :no_pair} = check(c)
    assert {:ok, []} = PublicBooking.check_options(c.actor, c.org, c.branch)
    assert Repo.aggregate(Booking, :count) == 1
  end

  test "rechecks current visibility and does not accept a draft or an unconfirmed address", c do
    {:ok, _address} = SiteAddresses.claim(c.s.operator.id, c.org, :subdomain, c.s.org.slug)
    {:ok, pending} = Publication.location_page(c.actor, c.org, c.branch)
    assert pending.visible
    assert is_nil(pending.url)
    assert {:error, :unavailable} = check(c)
    assert {:error, :unavailable} = PublicBooking.check_options(c.actor, c.org, c.branch)

    publish_location(c)
    assert {:ok, %{time: "10:15"}} = check(c)
    {:ok, page} = Publication.location_page(c.actor, c.org, c.branch)
    hidden = Map.put(page.values, "visible", "false")

    assert {:ok, %{visible: false}} =
             Publication.save_location_page(c.actor, c.org, c.branch, page.stamp, hidden)

    assert {:error, :not_visible} = check(c)

    assert {:ok, _} = Organizations.set_blocks(c.s.operator.id, c.org, [])
    assert {:error, :block_disabled} = check(c)
  end

  test "checks the current location grant before reading offers or time", c do
    publish_location(c)
    other = add_branch(c.s)
    staff = account("Administrator")
    grant(c.s.owner, c.s.org, staff, :admin, [c.s.branch])

    assert {:ok, %{time: "10:15"}} = check(%{c | actor: staff.id})
    assert {:error, :forbidden} = check(%{c | actor: staff.id, branch: other.id})
    assert {:error, :forbidden} = PublicBooking.check_options(staff.id, c.org, other.id)

    assert {:ok, _} = Identity.revoke_member(c.actor, c.org, staff.id)
    assert {:error, :forbidden} = check(%{c | actor: staff.id})
    assert {:error, :forbidden} = PublicBooking.check_options(staff.id, c.org, c.branch)
  end

  test "discards a delayed result when the selected performer changes", c do
    second = performer(c.s, "Second trainer")
    publish_location(c)
    view = booking_view(c)
    previous = selection_params(c)
    open_check(view)
    change_check(view, previous)
    pending = defer_result(view)

    current = Map.put(previous, "performer", to_string(second.id))
    change_check(view, current)
    reply_to_check(view, pending)

    assert live_check(view).selection.performer == second.id
    refute has_element?(view, "#booking-check-answer")
    refute has_element?(view, "#booking-readiness")

    assert has_element?(
             view,
             "#booking-status-and-link #booking-check-trigger",
             "Проверить время"
           )

    submit_check(view, current)
    assert has_element?(view, "#booking-check-answer h3", "На эту дату времени нет")
  end

  test "discards a delayed result and an old form submission after the location changes", c do
    second = add_branch(c.s)
    offer(c.s, c.trainer, second)
    publish_location(c)
    publish_location(%{c | branch: second.id})

    view = booking_view(c)
    open_check(view)
    previous = check_payload(view, selection_params(c))
    pending = defer_result(view)

    render_patch(view, settings_path(c.org, second.id))
    open_check(view)
    reply_to_check(view, pending)
    render_submit(view, "booking-check-submit", previous)

    assert :sys.get_state(view.pid).socket.assigns.branch.id == second.id
    refute has_element?(view, "#booking-check-answer")
    assert is_nil(live_check(view).task)
    submit_check(view, selection_params(c))
    assert has_element?(view, "#booking-check-answer h3", "На эту дату времени нет")
  end

  test "checks access again before showing a completed result", c do
    publish_location(c)
    staff = account("Administrator")
    grant(c.s.owner, c.s.org, staff, :admin, [c.s.branch])

    # Keep the staff session valid after access to the checked company is revoked.
    other = business(c.s.operator, "booking-check-other-company")
    grant(other.owner, other.org, staff, :admin, [other.branch])

    {:ok, view, _} =
      live(
        staff_conn(staff, "check-revoked@example.test"),
        "/panel/companies/#{c.org}/online-booking?branch=#{c.branch}"
      )

    open_check(view)
    pending = defer_result(view)

    # Keep the existing tab until completion to exercise the permission check in that callback.
    :sys.replace_state(view.pid, fn state ->
      Phoenix.PubSub.unsubscribe(Ritmica.PubSub, Ritmica.Workplace.access_topic(staff.id))
      state
    end)

    assert {:ok, _} = Identity.revoke_member(c.actor, c.org, staff.id)
    html = reply_to_check(view, pending)
    assert html =~ "Нет доступа к странице."
    refute has_element?(view, "#booking-readiness-title")
    refute has_element?(view, "#publication-link")
  end

  test "shows missing pair after exclusion and opens the authorized catalog route", c do
    publish_location(c)
    view = booking_view(c)
    open_check(view)

    assert {:ok, _} =
             Catalog.update_service(c.actor, c.org, c.s.service.id, %{booking_visible: false})

    submit_check(view, selection_params(c))
    assert has_element?(view, "#booking-check-answer h3", "Нет услуг с доступным исполнителем")
    assert has_element?(view, "#booking-check-answer a[href*='service_info=#{c.s.service.id}']")
    refute has_element?(view, "#booking-check-answer a", "Открыть ссылку")
  end

  test "checks saved visibility until the editor saves its change", c do
    publish_location(c)
    view = booking_view(c)
    attrs = %{"settings" => %{"visible" => "false"}}
    render_change(view, "change", attrs)

    assert has_element?(view, "#location-navigation[data-unsaved=true]")
    assert has_element?(view, "#location-visible[aria-checked=false]")

    open_check(view)
    submit_check(view, selection_params(c))
    assert_ready(view)
    assert {:ok, %{visible: true}} = Publication.location_page(c.actor, c.org, c.branch)

    view |> element("#booking-check-dialog [data-group-close]") |> render_click()
    render_submit(view, "save", attrs)

    assert has_element?(
             view,
             "#booking-readiness-title",
             "Страницу можно открыть, записаться нельзя"
           )

    assert has_element?(view, "#publication-link")
    refute has_element?(view, "#booking-check-trigger")
  end

  test "a visibility change during a check preserves the unsaved editor values", c do
    publish_location(c)
    view = booking_view(c)
    render_change(view, "change", %{"settings" => %{"services" => "Курсы"}})
    assert has_element?(view, "#location-navigation[data-unsaved=true]")
    open_check(view)
    change_check(view, selection_params(c))
    pending = defer_result(view)

    {:ok, page} = Publication.location_page(c.actor, c.org, c.branch)
    hidden = Map.put(page.values, "visible", "false")

    assert {:ok, %{visible: false}} =
             Publication.save_location_page(c.actor, c.org, c.branch, page.stamp, hidden)

    reply_to_check(view, pending)

    assert has_element?(
             view,
             "#booking-readiness-title",
             "Страницу можно открыть, записаться нельзя"
           )

    refute has_element?(view, "#booking-check-answer")
    assert has_element?(view, "#location-navigation[data-unsaved=true]")
    assert :sys.get_state(view.pid).socket.assigns.values["services"] == "Курсы"
  end

  defp booking_view(c) do
    {:ok, view, _} =
      live(
        staff_conn(c.s.owner, "check-owner@example.test"),
        settings_path(c.org, c.branch)
      )

    view
  end

  defp settings_path(org, branch),
    do: "/panel/companies/#{org}/settings/online-booking?branch=#{branch}"

  defp open_check(view), do: view |> element("#booking-check-trigger") |> render_click()

  defp selection_params(c),
    do: %{
      "service" => to_string(c.s.service.id),
      "performer" => to_string(c.trainer.id),
      "day" => Date.to_iso8601(c.s.day)
    }

  defp change_check(view, params),
    do: render_change(view, "booking-check-change", check_payload(view, params))

  defp submit_check(view, params) do
    render_submit(view, "booking-check-submit", check_payload(view, params))
    render_async(view, 2_000)
  end

  defp check_payload(view, params),
    do: %{"check_id" => to_string(live_check(view).id), "check" => params}

  defp live_check(view), do: :sys.get_state(view.pid).socket.assigns.check

  defp check_result(view) do
    {:ok, result} = live_check(view).result
    result
  end

  defp assert_ready(view) do
    assert has_element?(view, "#booking-readiness-title", "Запись доступна")
    assert has_element?(view, "#booking-check-answer h3", "Запись доступна")
    assert has_element?(view, "#booking-check-answer", "10:15")
    assert has_element?(view, "#booking-check-answer a", "Открыть ссылку")
  end

  defp assert_unverified(view, c) do
    assert {:ok, %{time: "10:15", payment: :unverified}} = check(c)
    submit_check(view, selection_params(c))

    assert has_element?(
             view,
             "#booking-check-answer h3",
             "Время найдено, условия оплаты не подтверждены"
           )

    refute has_element?(view, "#booking-check-answer a", "Открыть ссылку")
  end

  defp defer_result(view) do
    test = self()
    tag = make_ref()

    # Hold a completed day read before delivery, without sleeping or holding the sandbox connection.
    :sys.replace_state(view.pid, fn state ->
      task = {:booking_time, make_ref()}
      check = %{state.socket.assigns.check | task: task}

      socket =
        state.socket
        |> Phoenix.Component.assign(:check, check)
        |> Phoenix.LiveView.start_async(task, fn ->
          send(test, {:pending_booking_check, tag, self()})

          receive do
            {^tag, reply} -> reply
          after
            5_000 -> {:error, :unavailable}
          end
        end)

      %{state | socket: socket}
    end)

    assert_receive {:pending_booking_check, ^tag, task}, 2_000
    {task, tag}
  end

  defp reply_to_check(view, {task, tag}) do
    send(task, {tag, {:ok, %{time: "10:15", payment: :none}}})
    render_async(view, 2_000)
  end

  defp publish_location(c) do
    operator = c.s.operator.id
    {:ok, address} = SiteAddresses.claim(operator, c.org, :subdomain, c.s.org.slug)
    {:ok, _} = SiteAddresses.verify(operator, c.org, address.id)
    {:ok, _} = SiteAddresses.set_primary(operator, c.org, address.id)
    {:ok, initial} = Publication.location_page(c.actor, c.org, c.branch)

    assert {:ok, %{visible: true}} =
             Publication.save_location_page(
               c.actor,
               c.org,
               c.branch,
               initial.stamp,
               initial.values
             )
  end

  defp check(c),
    do: PublicBooking.check_time(c.actor, c.org, c.branch, c.s.service.id, c.trainer.id, c.s.day)
end
