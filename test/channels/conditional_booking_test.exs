defmodule Ritmica.ConditionalBookingTest do
  use Ritmica.DataCase, async: false

  import Phoenix.ConnTest
  import Plug.Conn
  import Ritmica.SchedulingFixtures
  import Ritmica.TestFixtures, only: [publish_site: 3]

  alias Ritmica.{ClientLogin, Customers, Organizations, Passes, Payments, Publication, Repo}
  alias Ritmica.Customers.Consent
  alias Ritmica.Payments.{Attempt, Pass, YooKassa}
  alias Ritmica.Publication.ConditionalPaths
  alias Ritmica.Scheduling.{Booking, Event}

  @endpoint RitmicaWeb.Endpoint

  defmodule Login do
    def configured?(_, method), do: method == :call
    def start(:call, _, _, _, _), do: {:ok, %{}, %{action: "call", numbers: ["+78005550100"]}}
    def verify(:call, _, _, _), do: {:ok, :confirmed}
  end

  setup do
    old_login = Application.get_env(:ritmica, :client_login_adapter)
    old_payments = Application.get_env(:ritmica, :payment_adapters)
    Application.put_env(:ritmica, :client_login_adapter, Login)
    Application.put_env(:ritmica, :payment_adapters, %{"conditional_fixture" => YooKassa})

    on_exit(fn ->
      restore(:client_login_adapter, old_login)
      restore(:payment_adapters, old_payments)
    end)

    s = studio("conditional-booking")
    public!(s)

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [
        :online_booking,
        :group_classes,
        :passes_and_gift_cards,
        :payments
      ])

    trainer = performer(s)
    shift(s, trainer)
    shift(s, trainer, %{weekday: nil, day: Date.add(s.day, 1)})

    %{sessions: [first, second]} =
      series(
        s,
        trainer,
        [moment(s, ~T[10:00:00]), moment(s, ~T[10:00:00], Date.add(s.day, 1))],
        2
      )

    {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{})
    {:ok, _} = publish_site(s.operator, s.owner, s.org)
    %{s: s, first: first, second: second}
  end

  test "draft and published paths agree until the next edit", c do
    owner = c.s.owner.id
    org = c.s.org.id

    scenario =
      Map.merge(Ritmica.Publication.IndividualScenario.defaults(), %{
        "service_mode" => "fixed",
        "service_id" => c.first.service_id
      })

    page = draft(c, "parity", %{"kind" => "mixed"}, %{"individual" => scenario})
    f = publish(c, page)

    assert {:ok, {organization, preview, content, catalog}} =
             Publication.preview_context(owner, org, page.id, %{}, :staff)

    assert {:error, _} = Publication.preview_context(-1, org, page.id, %{}, :staff)
    assert {:ok, live} = Publication.form(f.ref, "page", nil)

    assert {:ok, draft_form} =
             Publication.preview_form(organization, preview, content, catalog, %{})

    for key <-
          ~w(locked preselection locations groups group_branch_ids passes available_login_methods prepayment)a do
      assert Map.fetch!(draft_form, key) == Map.fetch!(live, key)
    end

    assert live.catalog.offerings == catalog.offerings
    assert ConditionalPaths.kind(content) == ConditionalPaths.kind(live.content)

    for raw <- [
          %{"session_id" => c.first.id},
          %{"session_id" => c.first.id, "branch_id" => 999_999_999}
        ] do
      result = Publication.form_selection(org, catalog.offerings, content, raw)

      case Publication.form(f.ref, "page", nil, raw) do
        {:ok, form} -> assert {:ok, form.preselection} == result
        error -> assert error == result
      end
    end

    assert {:ok, _} =
             Publication.save_draft(
               owner,
               org,
               page.id,
               %{"conditional" => ConditionalPaths.defaults()},
               page.revision
             )

    assert {:ok, {_, _, changed, _}} =
             Publication.preview_context(owner, org, page.id, %{}, :staff)

    refute ConditionalPaths.group?(changed)
    assert {:ok, ^live} = Publication.form(f.ref, "page", nil)
  end

  test "mixed form publishes real sessions, keeps seats atomic and requires versioned consent",
       c do
    f =
      deploy(c, "mixed", %{"kind" => "mixed", "max_dates" => 2, "max_seats" => 3}, %{
        "consents" => [
          %{"purpose" => "booking", "version" => "2026-12", "required" => true},
          %{"purpose" => "analytics", "version" => "2026-12", "required" => false}
        ]
      })

    assert [first, second] = week(c, f)
    assert first["session_id"] == c.first.id
    assert second["remaining"] == 2

    time = DateTime.to_iso8601(c.first.starts_at)

    assert %{"data" => %{"options" => []}} =
             get(build_conn(), f.path <> "/availability", %{
               view: "time",
               branch_id: c.s.branch.id,
               date: Date.to_iso8601(c.s.day),
               week_start: Date.to_iso8601(c.s.day),
               starts_at: time
             })
             |> json_response(200)

    assert %{"error" => "consent_required"} =
             book(f, "missing-consent", [select(c, first, 2)]) |> json_response(422)

    assert %{"error" => "unavailable"} =
             book(f, "too-many", [select(c, first, 3), select(c, second, 1)], %{
               consents: %{booking: true}
             })
             |> json_response(409)

    assert Repo.aggregate(Booking, :count) == 0

    attrs = %{consents: %{booking: true}, attribution: %{utm_source: "ignored"}}

    assert %{"data" => [id]} =
             book(f, "two-seats", [select(c, first, 2)], attrs) |> json_response(200)

    assert %{"data" => [^id]} =
             book(f, "two-seats", [select(c, first, 2)], attrs) |> json_response(200)

    assert %Booking{
             seats: 2,
             price_minor: 300_000,
             terms: %{"booking_form" => %{"version_id" => version}}
           } = Repo.get!(Booking, id)

    assert version == f.version
    assert [%Consent{purpose: "booking", policy_version: "2026-12"}] = Repo.all(Consent)
    assert Repo.aggregate(Ritmica.Analytics.Attribution, :count) == 0
    assert [full, open] = week(c, f)
    assert {full["remaining"], open["remaining"]} == {0, 2}
  end

  test "account eligibility and visit balance cover every seat, with history across forms", c do
    f =
      deploy(c, "pass", %{
        "kind" => "group",
        "max_dates" => 2,
        "max_seats" => 2,
        "pass_mode" => "required"
      })

    [first, second] = week(c, f)
    [one, two] = Enum.map([first, second], &select(c, &1, 1))
    path = f.path <> "/passes/applicable"
    assert post(build_conn(), path, %{requests: [one]}).status in [401, 404]

    token = login(f, "+79021230111")
    {:ok, view} = ClientLogin.with_flow(f.ref, token, fn flow, _, _ -> {:ok, flow} end)

    {:ok, customer} =
      Customers.upsert_public_contact(view.account_id, c.s.org.id, c.s.branch.id, %{
        name: "Member",
        phone: view.phone,
        source: :verified
      })

    {:ok, %Pass{id: pass}} =
      Passes.issue(c.s.owner.id, c.s.org.id, "pass-issue", customer.id, %{
        visits: 1,
        service_id: c.s.service.id
      })

    query = fn requests ->
      build_conn()
      |> authenticated(token)
      |> post(path, %{requests: requests})
      |> json_response(200)
    end

    assert %{"data" => []} = query.([one, two])
    assert %{"data" => [%{"id" => ^pass, "available" => 1}]} = query.([one])

    assert %{"error" => "pass_unavailable"} =
             book(f, "two-dates", [one, two], %{pass_id: pass}, token) |> json_response(422)

    assert Repo.get!(Pass, pass).available == 1
    assert Repo.aggregate(Booking, :count) == 0

    assert %{"data" => [id]} =
             book(f, "one-date", [one], %{pass_id: pass}, token) |> json_response(200)

    assert Repo.get!(Pass, pass).available == 0

    history_form = deploy(c, "history", %{"kind" => "mixed"})
    same = login(history_form, "+79021230111")
    different = login(history_form, "+79021230112")
    assert %{"data" => [%{"id" => ^id, "can_reschedule" => true}]} = history(history_form, same)
    assert %{"data" => []} = history(history_form, different)

    booking = Repo.get!(Booking, id)
    policy = put_in(booking.terms, ["policy", "cancellation_notice_minutes"], 14 * 1440)
    Repo.update!(Ecto.Changeset.change(booking, terms: policy))
    assert %{"data" => [%{"id" => ^id, "can_reschedule" => false}]} = history(history_form, same)

    assert %{status: 422} =
             build_conn()
             |> authenticated(same)
             |> put_req_header("idempotency-key", "move")
             |> post(history_form.path <> "/bookings/#{id}/reschedule", %{selection: two})

    Repo.update!(Ecto.Changeset.change(Repo.get!(Booking, id), terms: booking.terms))

    assert %{"data" => [replacement]} =
             build_conn()
             |> authenticated(same)
             |> put_req_header("idempotency-key", "move-before-deadline")
             |> post(history_form.path <> "/bookings/#{id}/reschedule", %{
               selection: Map.delete(two, :offer_token)
             })
             |> json_response(200)

    assert %Booking{status: :cancelled} = Repo.get!(Booking, id)

    assert %Booking{status: :confirmed, rescheduled_from_id: ^id} =
             Repo.get!(Booking, replacement)

    assert Repo.get!(Pass, pass).available == 0

    assert %{"data" => [^replacement]} =
             build_conn()
             |> authenticated(same)
             |> put_req_header("idempotency-key", "cancel-before-deadline")
             |> post(history_form.path <> "/bookings/#{replacement}/cancel", %{
               reason: "Планы изменились"
             })
             |> json_response(200)

    assert %Booking{status: :cancelled} = Repo.get!(Booking, replacement)
    assert Repo.get!(Pass, pass).available == 1
  end

  test "Custom returns the real contact error and corrected input creates exactly one group visit",
       c do
    f = deploy(c, "group-phone-check", %{"kind" => "group"})
    [first | _] = week(c, f)
    request = select(c, first, 1)

    assert %{"error" => "invalid_input", "fields" => ["phone"]} =
             book(f, "phone-check", [request], %{phone: "+7999"}) |> json_response(422)

    assert Repo.aggregate(Booking, :count) == 0

    assert %{"data" => [id]} =
             book(f, "phone-check", [request], %{phone: "+79021556890"}) |> json_response(200)

    assert %{"data" => [^id]} =
             book(f, "phone-check", [request], %{phone: "+79021556890"}) |> json_response(200)

    assert %Booking{session_id: session} = Repo.one!(Booking)
    assert session == c.first.id
  end

  test "service-level pass requirement works on a standard form and consumes an eligible pass once",
       c do
    f = deploy(c, "auto-pass", %{"kind" => "group"})
    require_prepayment(c)

    {:ok, _} =
      Ritmica.Catalog.update_service(c.s.owner.id, c.s.org.id, c.s.service.id, %{
        pass_required: true,
        auto_redeem: true
      })

    [first | _] = week(c, f)
    request = select(c, first, 1)

    assert %{"error" => "pass_required"} =
             book(f, "guest-without-pass", [request]) |> json_response(422)

    token = login(f, "+79021230111")
    {:ok, flow} = ClientLogin.with_flow(f.ref, token, fn view, _, _ -> {:ok, view} end)

    {:ok, customer} =
      Customers.upsert_public_contact(flow.account_id, c.s.org.id, c.s.branch.id, %{
        name: "Member",
        phone: flow.phone,
        source: :verified
      })

    {:ok, pass} =
      Passes.issue(c.s.owner.id, c.s.org.id, "auto-issue", customer.id, %{
        visits: 1,
        service_id: c.s.service.id
      })

    assert %{"data" => [%{"id" => pass_id}]} =
             build_conn()
             |> authenticated(token)
             |> post(f.path <> "/passes/applicable", %{requests: [request]})
             |> json_response(200)

    assert pass_id == pass.id

    assert %{"data" => [booking_id]} =
             book(f, "with-auto-pass", [request], %{}, token) |> json_response(200)

    assert %{"data" => [^booking_id]} =
             book(f, "with-auto-pass", [request], %{}, token) |> json_response(200)

    booking = Repo.get!(Booking, booking_id)
    assert booking.terms["prepayment_required"]
    refute booking.payment_hold
    assert Passes.coverage(booking_id) == %{pass_id: pass.id, status: :reserved}
    assert Repo.get!(Pass, pass.id).available == 0
    assert Repo.aggregate(Attempt, :count) == 0

    assert {:ok, [_]} =
             Ritmica.Bookings.cancel(
               c.s.owner.id,
               c.s.org.id,
               "timely-cancel",
               booking_id,
               "Отмена"
             )

    assert Repo.get!(Pass, pass.id).available == 1
  end

  test "range requires an exact prepaid price and a trial is verified against the service", c do
    f = deploy(c, "range-trial", %{"kind" => "group"})

    require_prepayment(c)

    {:ok, _} =
      Ritmica.Catalog.update_service(c.s.owner.id, c.s.org.id, c.s.service.id, %{
        price_min_minor: 3000,
        price_max_minor: 5000,
        trial_enabled: true,
        trial_price_minor: 0,
        receipt_name: "Пробное",
        reminder_interval: "2m"
      })

    offer = Repo.get_by!(Ritmica.Catalog.Offering, service_id: c.s.service.id)
    Repo.update!(Ecto.Changeset.change(offer, price_minor: 3000, inherits_price: true))
    [first | _] = week(c, f)
    request = select(c, first, 1)
    assert first["price_ceiling_minor"] == 5000

    assert %{"error" => "offer_changed"} =
             book(f, "range-checkout", [request]) |> json_response(409)

    assert %{"error" => "offer_changed"} =
             book(f, "bad-trial", [Map.put(request, :trial_price_minor, 123)])
             |> json_response(409)

    assert %{"data" => [id]} =
             book(f, "free-trial", [Map.put(request, :trial_price_minor, 0)])
             |> json_response(200)

    assert %{
             price_minor: 0,
             currency: "RUB",
             terms: %{
               "trial_price_minor" => 0,
               "receipt_name" => "Пробное",
               "reminder_interval" => "2m"
             }
           } = Repo.get!(Booking, id)

    assert Repo.aggregate(Attempt, :count) == 0
  end

  test "group definition supplies new capacity and only sessions can be booked", c do
    {:ok, _} =
      Ritmica.Catalog.update_service(c.s.owner.id, c.s.org.id, c.s.service.id, %{
        service_type: "group",
        capacity: 7
      })

    starts = moment(c.s, ~T[14:00:00])

    {:ok, %{sessions: [created]}} =
      Ritmica.Scheduling.create_series(c.s.owner.id, c.s.org.id, c.s.branch.id, c.s.service.id, %{
        name: "Группа",
        sessions: [%{starts_at: starts, performer_id: c.first.performer_id}]
      })

    assert created.capacity == 7
    f = deploy(c, "group-capacity", %{"kind" => "mixed"})

    assert {:ok, %{slots: [], sessions: sessions}} =
             Ritmica.Scheduling.public_availability(
               c.s.org.slug,
               c.s.branch.id,
               c.s.service.id,
               c.s.day
             )

    assert Enum.any?(sessions, &(&1.session_id == created.id and &1.capacity == 7))
    session = Enum.find(week(c, f), &(&1["session_id"] == created.id))
    assert %{"data" => [id]} = book(f, "new-group", [select(c, session, 1)]) |> json_response(200)
    assert Repo.get!(Booking, id).session_id == created.id
  end

  test "repeat visit uses calendar months in local time", _ do
    ends_at = ~U[2027-01-31 13:15:00Z]

    booking = %{
      ends_at: ends_at,
      terms: %{"policy" => %{"time_zone" => "Europe/Moscow"}, "reminder_interval" => "2m"}
    }

    rule = %Ritmica.Notifications.Rule{event: :repeat_visit}

    assert DateTime.compare(
             Ritmica.Notifications.Rule.due_at(rule, booking, nil),
             ~U[2027-03-31 13:15:00Z]
           ) == :eq

    assert DateTime.compare(
             Ritmica.Notifications.Rule.due_at(
               rule,
               put_in(booking.terms["reminder_interval"], "8w"),
               nil
             ),
             ~U[2027-03-28 13:15:00Z]
           ) == :eq
  end

  test "a phone-only class can be listed with a public contact, while hidden classes stay private",
       c do
    alias Ritmica.Scheduling.Groups

    {:ok, _} =
      Groups.set_public_booking_mode(c.s.owner.id, c.s.org.id, c.s.branch.id, c.first.id, :phone)

    {:ok, _} =
      Groups.set_public_booking_mode(
        c.s.owner.id,
        c.s.org.id,
        c.s.branch.id,
        c.second.id,
        :hidden
      )

    plain = deploy(c, "plain", %{"kind" => "group"})
    assert week(c, plain) == []

    page = draft(c, "phone", %{"kind" => "group", "show_phone" => true}, %{})
    assert {:error, :booking_phone_contact_required} = ready(c, page)

    {:ok, page} =
      Publication.save_draft(
        c.s.owner.id,
        c.s.org.id,
        page.id,
        %{"theme" => %{"contacts" => "+78005550100"}},
        page.revision
      )

    phone = publish(c, page)
    assert [%{"session_id" => id, "booking_mode" => "phone"} = row] = week(c, phone)
    assert id == c.first.id

    assert %{"error" => "unavailable"} =
             book(phone, "phone-only", [select(c, row, 1)]) |> json_response(409)

    assert Repo.aggregate(Booking, :count) == 0
  end

  test "release stops on unavailable dependencies and payment waits for verified settlement", c do
    {:ok, store} =
      Payments.register_store(c.s.operator.id, c.s.org.id, %{
        provider: "conditional_fixture",
        account_ref: "987",
        mode: :test,
        secret_ref: "RITMICA_PAYMENT_SECRET_CONDITIONAL"
      })

    {:ok, _} = Payments.set_store_active(c.s.operator.id, c.s.org.id, store.id, true)

    {:ok, _} =
      Payments.set_prepaid(c.s.owner.id, c.s.org.id, c.s.service.id, %{store_id: store.id})

    {:ok, single} =
      Publication.create_form(c.s.owner.id, c.s.org.id, %{
        "type" => "classic",
        "slug" => "single",
        "name" => "Single",
        "branch_ids" => [c.s.branch.id]
      })

    individual = publish(c, single)

    page =
      draft(c, "payment", %{"kind" => "group", "max_seats" => 2}, %{
        "contact_required" => true,
        "call" => false,
        "sms" => false,
        "vk" => false,
        "email_login" => true
      })

    assert {:error, :booking_login_unavailable} = ready(c, page)

    {:ok, page} =
      Publication.save_draft(c.s.owner.id, c.s.org.id, page.id, %{"call" => true}, page.revision)

    {:ok, _} = Payments.set_store_active(c.s.operator.id, c.s.org.id, store.id, false)
    assert {:error, :booking_payment_unavailable} = ready(c, page)
    {:ok, _} = Payments.set_store_active(c.s.operator.id, c.s.org.id, store.id, true)
    f = publish(c, page)

    assert %{"data" => %{"sessions" => []}} =
             get(build_conn(), f.path <> "/availability", %{
               view: "groups",
               branch_id: c.s.branch.id
             })
             |> json_response(200)

    [first | _] = week(c, f)
    requests = [select(c, first, 2)]
    assert %{"error" => "contact_required"} = book(f, "guest", requests) |> json_response(401)
    token = login(f, "+79021230113")

    assert %{
             "data" => %{
               "status" => "pending",
               "amount_minor" => 300_000,
               "payment_reference" => ref
             }
           } =
             book(f, "hold", requests, %{}, token) |> json_response(200)

    status_path = "/payments/status/#{ref}"

    assert %{"data" => %{"status" => "pending", "booking_ids" => nil}} =
             build_conn()
             |> put_req_header("accept", "application/json")
             |> get(status_path)
             |> json_response(200)

    actor = c.s.operator.id
    org = c.s.org.id
    {:ok, plan} = Publication.plan_legacy_transition(actor, org)

    assert {:error, {:blocked, reasons}} =
             Publication.switch_booking_page(actor, org, page.id, plan.fingerprint)

    assert :review_scenario in reasons

    assert {:ok, %{version: next}} =
             Publication.switch_booking_page(actor, org, single.id, plan.fingerprint)

    for action <- [:switched, :returned] do
      if action == :returned do
        assert {:ok, _} = Publication.rollback(actor, org, single.id, individual.version, next)
      end

      assert %{"data" => %{"status" => "pending", "booking_ids" => nil}} =
               build_conn()
               |> put_req_header("accept", "application/json")
               |> get(status_path)
               |> json_response(200)

      assert Repo.get_by!(Attempt, reference: ref).amount_minor == 300_000

      assert get(build_conn(), f.path) |> json_response(200) |> get_in(["data", "version"]) ==
               f.version
    end

    assert [%Booking{payment_hold: true, seats: 2}] = Repo.all(Booking)
    assert Repo.aggregate(Event, :count) == 0
    attempt = Repo.get_by!(Attempt, reference: ref)

    assert {:ok, _} =
             Payments.settle(attempt, %{
               "id" => "conditional-fixture",
               "status" => "succeeded",
               "test" => true,
               "amount" => YooKassa.amount(attempt.amount_minor, attempt.currency),
               "recipient" => %{"account_id" => store.account_ref},
               "metadata" => %{"ritmica_attempt" => ref}
             })

    assert [%Booking{id: id, payment_hold: false, status: :confirmed}] = Repo.all(Booking)

    assert %{
             "data" => %{
               "status" => "succeeded",
               "booking_ids" => [^id],
               "visits" => [%{"id" => ^id, "seats" => 2, "performer_name" => "Trainer"}]
             }
           } =
             build_conn()
             |> put_req_header("accept", "application/json")
             |> get(status_path)
             |> json_response(200)
  end

  defp require_prepayment(c) do
    {:ok, store} =
      Payments.register_store(c.s.operator.id, c.s.org.id, %{
        provider: "conditional_fixture",
        account_ref: "987",
        mode: :test,
        secret_ref: "RITMICA_PAYMENT_SECRET_CONDITIONAL"
      })

    {:ok, _} = Payments.set_store_active(c.s.operator.id, c.s.org.id, store.id, true)

    {:ok, _} =
      Payments.Settings.sync_service_prepayment(c.s.owner.id, c.s.org.id, c.s.service.id, true)
  end

  defp draft(c, slug, settings, attrs) do
    {:ok, p} =
      Publication.create_form(c.s.owner.id, c.s.org.id, %{
        "name" => slug,
        "slug" => slug,
        "type" => "custom"
      })

    values = Map.put(attrs, "conditional", Map.merge(ConditionalPaths.defaults(), settings))
    {:ok, page} = Publication.save_draft(c.s.owner.id, c.s.org.id, p.id, values, p.revision)
    page
  end

  defp deploy(c, slug, settings, attrs \\ %{}), do: publish(c, draft(c, slug, settings, attrs))

  defp ready(c, page),
    do: Publication.mark_ready(c.s.owner.id, c.s.org.id, page.id, page.revision, nil)

  defp publish(c, page) do
    {:ok, _} = ready(c, page)

    {:ok, result} =
      Publication.publish(
        c.s.operator.id,
        c.s.org.id,
        page.id,
        page.revision,
        "conditional:#{page.slug}"
      )

    %{
      path: "/public/#{c.s.org.slug}/f/#{page.slug}",
      ref: {c.s.org.slug, {:slug, page.slug}, nil},
      version: result.version
    }
  end

  defp week(c, f) do
    assert %{"data" => %{"sessions" => sessions}} =
             get(build_conn(), f.path <> "/availability", %{
               view: "groups",
               branch_id: c.s.branch.id,
               date: Date.to_iso8601(c.s.day)
             })
             |> json_response(200)

    sessions
  end

  defp select(c, session, seats) do
    %{
      branch_id: c.s.branch.id,
      session_id: session["session_id"],
      seats: seats,
      offer_token: session["offer_token"]
    }
  end

  defp book(f, key, requests, attrs \\ %{}, token \\ nil) do
    build_conn()
    |> authenticated(token)
    |> put_req_header("idempotency-key", key)
    |> post(
      f.path <> "/bookings",
      Map.merge(%{requests: requests, name: "Client", phone: "+79021230123"}, attrs)
    )
  end

  defp authenticated(conn, nil), do: conn
  defp authenticated(conn, token), do: put_req_header(conn, "authorization", "Bearer #{token}")

  defp history(f, token),
    do: build_conn() |> authenticated(token) |> get(f.path <> "/bookings") |> json_response(200)

  defp login(f, phone) do
    {:ok, flow} = ClientLogin.begin(f.ref, %{})
    {:ok, attempt} = ClientLogin.start(f.ref, flow.token, :call, %{"phone" => phone})
    {:ok, result} = ClientLogin.verify(f.ref, flow.token, :call, attempt.state, %{})
    Map.get(result, :token, flow.token)
  end

  defp restore(key, nil), do: Application.delete_env(:ritmica, key)
  defp restore(key, value), do: Application.put_env(:ritmica, key, value)
end
