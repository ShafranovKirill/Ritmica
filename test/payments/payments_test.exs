defmodule Ritmica.PaymentsTest do
  use Ritmica.DataCase, async: false

  import Ecto.Query
  import Ritmica.SchedulingFixtures
  import Plug.Test

  alias Ritmica.{
    BenefitTypes,
    Bookings,
    Certificates,
    Customers,
    Organizations,
    Passes,
    Payments,
    Publication,
    Registries,
    Repo,
    ShiftCancellations,
    SiteAddresses
  }

  alias Ritmica.Payments.{
    Attempt,
    CashEntry,
    CertificateEntry,
    Decision,
    Fiscal,
    Inbox,
    Policy,
    Pass,
    Receipt,
    Route,
    Refund,
    Refunds,
    Share,
    Store,
    Visit,
    Worker,
    YooKassa
  }

  alias Ritmica.Scheduling.{Booking, Event, Journal, Occupancy, Projection}

  defmodule Provider do
    @behaviour Ritmica.Payments.Provider
    def create(kind, store, key, payload),
      do: Process.get(:provider).({:create, kind, store, key, payload})

    def fetch(kind, store, id), do: Process.get(:provider).({:fetch, kind, store, id})
    def event(body), do: YooKassa.event(body)
  end

  setup do
    original = Application.get_env(:ritmica, :payment_adapters)
    Application.put_env(:ritmica, :payment_adapters, %{"fixture" => Provider})

    on_exit(fn ->
      if original do
        Application.put_env(:ritmica, :payment_adapters, original)
      else
        Application.delete_env(:ritmica, :payment_adapters)
      end
    end)

    s = studio("payment-studio")
    public!(s)
    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:online_booking, :payments])
    trainer = performer(s)
    shift(s, trainer)
    {:ok, store} = register(s)
    %{s: s, trainer: trainer, store: store}
  end

  test "payroll reads completed visits and payment facts without changing the manual base", %{
    s: s,
    trainer: trainer
  } do
    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll, :payments])

    [id] = staff_book(s, trainer, "work", ~T[10:00:00])
    {:ok, _} = Payments.charge(s.owner.id, s.org.id, "work-paid", [id], :cash)
    move_time(id)
    {:ok, _} = Bookings.complete(s.owner.id, s.org.id, "done", id, "served")
    day = Ritmica.Scheduling.Calendar.local_date(Repo.get!(Booking, id).starts_at, s.branch)

    record = fn ->
      Ritmica.Payroll.record(
        s.owner.id,
        s.org.id,
        s.branch.id,
        trainer.id,
        day,
        day,
        7000,
        "RUB",
        []
      )
    end

    assert {:ok,
            %{
              id: statement,
              total_minor: 7000,
              current_activity: %{completed: 1, paid_minor: 150_000}
            }} = record.()

    assert {:ok, %{id: ^statement}} = record.()
    assert Repo.aggregate(CashEntry, :count) == 1
  end

  test "missing checkout store rolls service changes back" do
    s = studio("missing-checkout")
    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:payments])

    attrs = %{
      "name" => "Changed",
      "prepayment_required" => true,
      "payment_modes" => ["online"],
      "revision" => Repo.revision(s.service)
    }

    assert {:error, {:invalid_field, :prepayment_required}} =
             Ritmica.ServiceCheckout.save_service(
               s.owner.id,
               s.org.id,
               s.service,
               attrs,
               %{targets: [], staff_branches: []},
               []
             )

    current = Repo.get!(Ritmica.Catalog.Service, s.service.id)
    assert current.name == s.service.name
    refute current.prepayment_required
    refute Repo.get_by(Policy, organization_id: s.org.id, service_id: s.service.id)
  end

  test "mandatory prepayment rejects onsite-only settings in either order",
       %{s: s, store: store} = ctx do
    update = fn modes ->
      Ritmica.Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{payment_modes: modes})
    end

    {:ok, _} = update.(["onsite"])
    {:ok, _} = Payments.set_store_active(s.operator.id, s.org.id, store.id, true)

    assert {:error, :online_payment_required} =
             Payments.set_prepaid(s.owner.id, s.org.id, s.service.id, %{store_id: store.id})

    refute Repo.exists?(Policy)
    refute Repo.get!(Ritmica.Catalog.Service, s.service.id).prepayment_required

    assert {:error, %Ecto.Changeset{}} =
             Ritmica.Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
               prepayment_required: true
             })

    {:ok, _} = update.(["online"])
    activate(ctx)
    assert {:error, %Ecto.Changeset{}} = update.(["onsite"])

    assert {:ok,
            %{services: [%{payment_modes: ["online"], prepayment_required: true}], policies: [_]}} =
             Payments.checkout_settings(s.owner.id, s.org.id)
  end

  test "repeated public checkout fails closed for legacy onsite, holds online and allows zero balance",
       %{s: s, trainer: p} = ctx do
    activate(ctx)
    {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{"form_type" => nil})
    {:ok, _} = Ritmica.TestFixtures.publish_site(s.operator, s.owner, s.org)
    {1, _} = Repo.update_all(Ritmica.Catalog.Service, set: [payment_modes: ["onsite"]])

    post_twice = fn key, time ->
      body =
        Jason.encode!(%{
          name: "Guest",
          phone: "+799912300#{time.hour}",
          requests: [selection(s, moment(s, time), p)]
        })

      [first, second] =
        for _ <- 1..2 do
          r =
            conn(:post, "/public/#{s.org.slug}/form/bookings", body)
            |> Plug.Conn.put_req_header("content-type", "application/json")
            |> Plug.Conn.put_req_header("idempotency-key", key)
            |> RitmicaWeb.Endpoint.call([])

          {r.status, Jason.decode!(r.resp_body)}
        end

      assert first == second
      first
    end

    assert {409, %{"error" => "offer_changed"}} = post_twice.("legacy-onsite", ~T[10:00:00])
    for schema <- [Booking, Event, Attempt, CashEntry], do: refute(Repo.exists?(schema))
    offer(s, p, s.branch, %{price_minor: 0, public: true})
    assert {200, %{"data" => [free]}} = post_twice.("free-visit", ~T[10:00:00])
    refute Repo.get!(Booking, free).payment_hold
    refute Repo.exists?(Attempt)
    assert Repo.aggregate(Event, :count) == 1
    offer(s, p, s.branch, %{price_minor: 150_000, public: true})

    {:ok, _} =
      Ritmica.Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
        payment_modes: ["online"]
      })

    assert {200, %{"data" => %{"status" => "pending"}}} =
             post_twice.("online-visit", ~T[12:00:00])

    assert Repo.aggregate(Attempt, :count) == 1
    assert Repo.aggregate(Booking, :count) == 2
    assert Repo.get_by!(Booking, starts_at: moment(s, ~T[12:00:00])).payment_hold
    assert Repo.aggregate(Event, :count) == 1
  end

  test "payment callbacks resolve colliding local IDs to the originating studio" do
    first = schema_payment_studio("payment-schema-first")
    second = schema_payment_studio("payment-schema-second")

    assert first.branch.id == second.branch.id
    assert first.service.id == second.service.id
    assert first.customer.id == second.customer.id

    first_trainer = performer(first)
    second_trainer = performer(second)
    offer(second, second_trainer, second.branch, %{price_minor: 270_000, public: true})
    shift(first, first_trainer)
    shift(second, second_trainer)

    {:ok, first_store} = register(first, "551")
    {:ok, second_store} = register(second, "552")
    activate(%{s: first, store: first_store})
    activate(%{s: second, store: second_store})
    assert first_store.id == second_store.id
    assert Repo.get!(Store, first_store.id, prefix: "org_#{first.org.id}").active

    assert Repo.get_by!(
             Policy,
             [organization_id: first.org.id, service_id: first.service.id],
             prefix: "org_#{first.org.id}"
           ).store_id == first_store.id

    first_checkout = checkout_on_branch(first, first_trainer)
    second_checkout = checkout_on_branch(second, second_trainer)

    first_attempt = get_attempt(first_checkout, "org_#{first.org.id}")
    second_attempt = get_attempt(second_checkout, "org_#{second.org.id}")
    assert first_attempt.id == second_attempt.id
    assert first_attempt.store_id == second_attempt.store_id
    refute first_attempt.reference == second_attempt.reference

    assert {:ok, %{status: :pending, amount_minor: 150_000}} =
             Payments.status(first_attempt.reference)

    assert {:ok, %{status: :pending, amount_minor: 270_000}} =
             Payments.status(second_attempt.reference)

    first_payload = success(first_attempt, first_store)
    second_payload = success(second_attempt, second_store)
    first_external_id = "pay-#{first_attempt.id}"
    second_external_id = "pay-#{second_attempt.id}"

    Process.put(:provider, fn
      {:fetch, :payment, %{account_ref: "551"}, ^first_external_id} ->
        {:ok, first_payload}

      {:fetch, :payment, %{account_ref: "552"}, ^second_external_id} ->
        {:ok, second_payload}

      {:create, :refund, %{account_ref: "551", id: store_id}, _, data} ->
        assert store_id == first_store.id

        {:ok,
         %{
           "id" => "refund-original-store",
           "payment_id" => data["payment_id"],
           "status" => "succeeded",
           "amount" => data["amount"],
           "metadata" => data["metadata"]
         }}
    end)

    assert {:ok, _} = Payments.webhook(first_store.webhook_token, event(first_payload))
    assert {:ok, :duplicate} = Payments.webhook(first_store.webhook_token, event(first_payload))
    assert {:ok, _} = Payments.webhook(second_store.webhook_token, event(second_payload))

    first_inbox = Repo.get_by!(Inbox, organization_id: first.org.id, store_id: first_store.id)
    second_inbox = Repo.get_by!(Inbox, organization_id: second.org.id, store_id: second_store.id)
    assert first_inbox.external_id == second_inbox.external_id

    first_job =
      Enum.find(
        queued_jobs("inbox", first_inbox.id),
        &(&1.args["organization_id"] == first.org.id)
      )

    second_job =
      Enum.find(
        queued_jobs("inbox", second_inbox.id),
        &(&1.args["organization_id"] == second.org.id)
      )

    assert :ok = Worker.perform(first_job)
    assert :ok = Worker.perform(second_job)

    assert {:ok, %{status: :succeeded, amount_minor: 150_000, booking_ids: [booking_id]}} =
             Payments.status(first_attempt.reference)

    assert {:ok, %{status: :succeeded, amount_minor: 270_000, booking_ids: [second_booking_id]}} =
             Payments.status(second_attempt.reference)

    assert booking_id == second_booking_id

    for {studio, amount} <- [{first, 150_000}, {second, 270_000}] do
      assert {:ok, [%{booking: booking}]} =
               Journal.list(studio.owner.id, studio.org.id, studio.branch.id, studio.day, :list)

      assert booking.organization_id == studio.org.id
      assert booking.id == booking_id
      assert booking.price_minor == amount
    end

    {:ok, replacement} = register(first, "553")

    assert {:ok, _} =
             Payments.set_store_active(first.operator.id, first.org.id, replacement.id, true)

    assert %Attempt{store_id: original_store_id} =
             Repo.get!(Attempt, first_attempt.id, prefix: "org_#{first.org.id}")

    assert original_store_id == first_store.id

    assert {:ok, refund} =
             Ritmica.Payments.Refunds.decide(
               first.owner.id,
               first.org.id,
               "partial-refund-original-store",
               booking_id,
               10_000,
               "partial refund"
             )

    [refund_job] = queued_jobs("refund", refund.id)
    assert :ok = Worker.perform(refund_job)

    assert Repo.get!(Ritmica.Payments.Refund, refund.id, prefix: "org_#{first.org.id}").status ==
             :succeeded
  end

  test "a closed location cannot start a payment from an earlier quote",
       %{s: s, trainer: trainer} = ctx do
    activate(ctx)
    {page, ref, attrs} = location_checkout(s, trainer)

    {:ok, _} =
      Publication.save_location_page(s.owner.id, s.org.id, s.branch.id, page.stamp, %{
        "visible" => "false"
      })

    assert {:error, :not_found} = Ritmica.PublicBooking.book(ref, nil, "closed-prepaid", attrs)
    assert Repo.aggregate(Booking, :count) == 0
    assert Repo.aggregate(Attempt, :count) == 0
    assert Repo.aggregate("booking_reservations", :count) == 0
  end

  test "location guest retries one hold and receives only the verified paid visit",
       %{s: s, trainer: trainer, store: store} = ctx do
    activate(ctx)
    {original, ref, attrs} = location_checkout(s, trainer)

    save = fn page, values ->
      Publication.save_location_page(s.owner.id, s.org.id, s.branch.id, page.stamp, values)
    end

    submit = fn -> Ritmica.PublicBooking.book(ref, nil, "guest-prepaid", attrs) end
    assert {:ok, %{status: :pending, payment_reference: reference} = checkout} = submit.()
    assert {:ok, ^checkout} = submit.()
    assert [%Booking{id: id, payment_hold: true}] = Repo.all(Booking)
    assert Repo.aggregate(Event, :count) == 0

    snapshot = fn ->
      {Repo.all(Booking), Repo.all(Attempt), Repo.all(Event),
       Repo.all(Ritmica.Scheduling.BookingReservations), Repo.all(Occupancy)}
    end

    pending = snapshot.()
    assert {:ok, changed} = save.(original, %{"services" => "Курсы"})
    assert changed.revision > original.revision
    assert {:error, :stale} = save.(original, original.values)
    assert pending == snapshot.()
    assert {:ok, ^checkout} = Payments.status(reference)
    payload = success(get_attempt(checkout), store)
    Process.put(:provider, fn {:fetch, :payment, _, _} -> {:ok, payload} end)
    assert webhook(store.webhook_token, payload).status == 200
    assert :ok = job(:inbox, Repo.one!(Inbox).id)

    assert {:ok, %{status: :succeeded, booking_ids: [^id], visits: [_]}} =
             Payments.status(reference)

    paid = snapshot.()
    assert {:ok, restored} = save.(changed, original.values)
    assert restored.values == original.values
    assert restored.form == original.form
    assert restored.url == original.url
    assert restored.revision > changed.revision
    assert paid == snapshot.()

    assert {:ok, %{status: :succeeded, booking_ids: [^id]}} = submit.()

    assert [%Booking{id: ^id, status: :confirmed, payment_hold: false, attendance: :waiting}] =
             Repo.all(Booking)

    assert Repo.aggregate(Attempt, :count) == 1
  end

  test "Classic and Custom require a payment hold for a quoted visit with mandatory prepayment",
       %{s: s, trainer: trainer} = ctx do
    activate(ctx)
    {:ok, primary} = Publication.save_draft(s.owner.id, s.org.id, %{"form_type" => "classic"})
    {:ok, _} = Ritmica.TestFixtures.publish_site(s.operator, s.owner, s.org)

    {:ok, custom} =
      Publication.create_form(s.owner.id, s.org.id, %{
        "name" => "Custom",
        "slug" => "custom",
        "type" => "custom"
      })

    {:ok, _} = Publication.mark_ready(s.owner.id, s.org.id, custom.id, 1, nil)
    {:ok, _} = Publication.publish(s.operator.id, s.org.id, custom.id, 1, "custom-payment", nil)
    assert primary.id != custom.id

    for {path, type, time} <- [
          {"/form", "classic", ~T[10:00:00]},
          {"/f/custom", "custom", ~T[12:00:00]}
        ] do
      base = "/public/#{s.org.slug}" <> path

      query =
        URI.encode_query(%{
          view: "time",
          branch_id: s.branch.id,
          service_id: s.service.id,
          performer_id: trainer.id,
          date: to_string(s.day),
          week_start: to_string(s.day),
          starts_at: DateTime.to_iso8601(moment(s, time))
        })

      %{"data" => %{"options" => [%{"offer_token" => quote}]}} =
        conn(:get, base <> "/availability?" <> query)
        |> RitmicaWeb.Endpoint.call([])
        |> Phoenix.ConnTest.json_response(200)

      payload = %{
        name: "Guest",
        phone: "+799912300#{time.hour}",
        requests: [Map.put(selection(s, moment(s, time), trainer), :offer_token, quote)]
      }

      post = fn ->
        conn(:post, base <> "/bookings", Jason.encode!(payload))
        |> Plug.Conn.put_req_header("content-type", "application/json")
        |> Plug.Conn.put_req_header("idempotency-key", type)
        |> RitmicaWeb.Endpoint.call([])
        |> Phoenix.ConnTest.json_response(200)
      end

      assert %{"data" => %{"status" => "pending", "payment_reference" => reference}} = post.()
      assert %{"data" => %{"status" => "pending", "payment_reference" => ^reference}} = post.()

      assert %Booking{payment_hold: true, terms: %{"prepayment_required" => true}} =
               Repo.get_by!(Booking, starts_at: moment(s, time))
    end

    assert Repo.aggregate(Booking, :count) == 2
    assert Repo.aggregate(Attempt, :count) == 2
    assert Repo.aggregate(Event, :count) == 0
  end

  test "replacing the active store keeps old webhooks and partial refunds on the original store",
       %{s: s, trainer: trainer, store: first} = ctx do
    activate(ctx)
    [original, sibling, next] = class_requests(s, trainer)
    assert {:ok, checkout} = public(s, "before-store-replacement", [original, sibling])
    original_attempt = get_attempt(checkout)
    assert original_attempt.store_id == first.id

    assert {:ok, replacement} = register(s, "145")
    assert {:ok, _} = Payments.change_store_active(s.owner.id, s.org.id, replacement.id, true)
    assert [%Store{id: active_id}] = Repo.all(from(store in Store, where: store.active))
    assert active_id == replacement.id
    refute Repo.reload!(first).active
    assert [%Policy{store_id: ^active_id}] = Repo.all(Policy)

    assert {:error, changeset} =
             first
             |> Ecto.Changeset.change(active: true)
             |> Ecto.Changeset.unique_constraint(:active, name: :payment_stores_one_active)
             |> Repo.update(mode: :savepoint)

    assert Keyword.has_key?(changeset.errors, :active)
    assert {:ok, checkout} = public(s, "after-store-replacement", [next], "+79999991235")
    assert get_attempt(checkout).store_id == replacement.id

    old_token = first.webhook_token
    payload = success(original_attempt, first)

    Process.put(:provider, fn
      {:fetch, :payment, %{webhook_token: ^old_token}, _external} -> {:ok, payload}
    end)

    assert webhook(old_token, payload).status == 200
    assert :ok = job(:inbox, Repo.one!(Inbox).id)
    assert %{status: :succeeded, store_id: original_store_id} = Repo.reload!(original_attempt)
    assert original_store_id == first.id

    [canceled, remaining] = Payments.shares(original_attempt)

    assert {:ok, [_]} =
             Bookings.cancel(
               s.owner.id,
               s.org.id,
               "cancel-after-store-change",
               canceled.booking_id,
               "studio"
             )

    refund = Repo.one!(Refund)
    assert refund.amount_minor == canceled.amount_minor
    assert Repo.get!(Booking, remaining.booking_id).status == :confirmed

    Process.put(:provider, fn
      {:create, :refund, %{id: ^original_store_id}, key, data} ->
        assert key == refund.reference
        assert data["amount"] == YooKassa.amount(canceled.amount_minor, "RUB")

        {:ok,
         %{
           "id" => "refund-after-store-change",
           "payment_id" => data["payment_id"],
           "status" => "succeeded",
           "amount" => data["amount"],
           "metadata" => data["metadata"]
         }}
    end)

    assert :ok = job(:refund, refund.id)
    assert Repo.reload!(refund).status == :succeeded
  end

  test "inactive admission, exact shares, webhook before create response, wrong store and amount, block disable",
       ctx do
    %{s: s, trainer: trainer, store: store} = ctx

    assert {:error, :inactive_store} =
             Payments.set_prepaid(s.owner.id, s.org.id, s.service.id, %{store_id: store.id})

    activate(ctx)
    requests = class_requests(s, trainer)
    assert {:ok, checkout} = public(s, "three", requests)
    assert checkout.status == :pending
    assert {:ok, ^checkout} = public(s, "three", requests)
    attempt = get_attempt(checkout)

    assert %Route{
             organization_id: organization_id,
             attempt_id: attempt_id,
             store_id: store_id
           } = Repo.get!(Route, attempt.reference)

    assert organization_id == s.org.id
    assert attempt_id == attempt.id
    assert store_id == store.id
    shares = Payments.shares(attempt)
    assert length(shares) == 3
    assert Enum.sum(Enum.map(shares, & &1.amount_minor)) == attempt.amount_minor
    assert Enum.all?(shares, &Repo.get!(Booking, &1.booking_id).payment_hold)
    assert Repo.aggregate(Event, :count) == 0

    payload = success(attempt, store)

    assert {:error, :provider_mismatch} =
             Payments.settle(attempt, put_in(payload["recipient"]["account_id"], "999"))

    assert {:error, :provider_mismatch} =
             Payments.settle(attempt, put_in(payload["amount"]["value"], "0.01"))

    assert {:error, :provider_mismatch} =
             Payments.settle(attempt, Map.put(payload, "test", false))

    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:online_booking])

    assert {:error, :block_disabled} =
             public(
               s,
               "new-payment",
               [selection(s, moment(s, ~T[16:00:00]), trainer)],
               "+79999991235"
             )

    Process.put(:provider, fn
      {:create, :payment, _, key, data} ->
        assert key == attempt.reference
        assert data["amount"] == payload["amount"]
        assert webhook(store.webhook_token, payload).status == 200
        assert [inbox_job] = queued_jobs("inbox", Repo.one!(Inbox).id)
        assert :ok = Worker.perform(inbox_job)
        {:ok, Map.put(payload, "status", "pending")}

      {:fetch, :payment, _, id} ->
        assert id == payload["id"]
        {:ok, payload}
    end)

    assert [payment_job, retry_job] = queued_jobs("payment", attempt.id)
    assert :ok = Worker.perform(payment_job)
    assert webhook(store.webhook_token, payload).status == 200
    assert [inbox_job] = queued_jobs("inbox", Repo.one!(Inbox).id)
    assert :ok = Worker.perform(inbox_job)
    assert :ok = Worker.perform(retry_job)
    assert {:ok, %{status: :succeeded}} = Payments.status(checkout.payment_reference)
    assert Repo.aggregate(CashEntry, :count) == 1
    assert Repo.aggregate(Receipt, :count) == 1
    assert Repo.aggregate(Event, :count) == 3
    assert Enum.all?(shares, &(not Repo.get!(Booking, &1.booking_id).payment_hold))
  end

  test "failed confirmation rolls back the payment and every hold before retry", ctx do
    %{s: s, trainer: trainer, store: store} = ctx
    activate(ctx)
    assert {:ok, checkout} = public(s, "hold-confirmation-rollback", class_requests(s, trainer))
    attempt = get_attempt(checkout)
    last = attempt |> Payments.shares() |> Enum.max_by(& &1.booking_id)

    Repo.query!("""
    CREATE FUNCTION test_hold_confirmation_failure() RETURNS trigger LANGUAGE plpgsql AS
    $$ BEGIN RAISE EXCEPTION 'fixture confirmation failed' USING ERRCODE = '55P03'; END; $$
    """)

    Repo.query!("""
    CREATE TRIGGER test_hold_confirmation_failure BEFORE INSERT ON booking_events
    FOR EACH ROW WHEN (NEW.booking_id = #{last.booking_id})
    EXECUTE FUNCTION test_hold_confirmation_failure()
    """)

    assert_raise Postgrex.Error, ~r/fixture confirmation failed/, fn ->
      Payments.settle(attempt, success(attempt, store))
    end

    assert %{status: :pending, external_id: nil} = Repo.reload!(attempt)
    assert Enum.all?(Payments.shares(attempt), &Repo.get!(Booking, &1.booking_id).payment_hold)
    for schema <- [Event, CashEntry, Receipt], do: refute(Repo.exists?(schema))

    Repo.query!("DROP TRIGGER test_hold_confirmation_failure ON booking_events")

    assert {:ok, %{status: :succeeded}} = Payments.settle(attempt, success(attempt, store))
    assert {:ok, %{status: :succeeded}} = Payments.settle(attempt, success(attempt, store))
    assert Repo.aggregate(Event, :count) == 3
    assert Repo.aggregate(CashEntry, :count) == 1
    assert Repo.aggregate(Receipt, :count) == 1

    assert Enum.all?(
             Payments.shares(attempt),
             &(not Repo.get!(Booking, &1.booking_id).payment_hold)
           )
  end

  test "published final step creates a hold and deadlines release the last seat with one late refund",
       ctx do
    %{s: s, trainer: trainer, store: store} = ctx
    activate(ctx)
    {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{"form_type" => nil})
    {:ok, _} = Ritmica.TestFixtures.publish_site(s.operator, s.owner, s.org)
    form = conn(:get, "/public/#{s.org.slug}/form") |> RitmicaWeb.Endpoint.call([])
    assert form.status == 200

    assert %{"data" => %{"prepayment" => [%{"available" => true, "service_id" => service_id}]}} =
             Jason.decode!(form.resp_body)

    assert service_id == s.service.id

    [selection | _] = class_requests(s, trainer)
    body = %{name: "Guest", phone: "+79999991234", requests: [selection]} |> Jason.encode!()

    conn =
      conn(:post, "/public/#{s.org.slug}/form/bookings", body)
      |> Plug.Conn.put_req_header("content-type", "application/json")
      |> Plug.Conn.put_req_header("idempotency-key", "held")
      |> RitmicaWeb.Endpoint.call([])

    assert conn.status == 200
    %{"data" => %{"payment_reference" => reference}} = Jason.decode!(conn.resp_body)
    attempt = Repo.get_by!(Attempt, reference: reference)
    assert [expiry_job] = queued_jobs("expire", attempt.id)
    assert DateTime.compare(expiry_job.scheduled_at, attempt.release_at) == :eq
    assert DateTime.diff(attempt.release_at, attempt.expires_at) == 300

    assert DateTime.diff(attempt.expires_at, attempt.inserted_at) == 599 or
             DateTime.diff(attempt.expires_at, attempt.inserted_at) == 600

    assert {:error, {:unavailable, _}} =
             Bookings.book(s.owner.id, s.org.id, "while-held", s.customer.id, [selection])

    Process.put(:provider, fn {:create, :payment, _, _, _} -> {:error, :provider_unavailable} end)
    assert {:snooze, 30} = job(:payment, attempt.id)
    now = DateTime.utc_now()
    update_times(attempt, DateTime.add(now, -1), DateTime.add(now, 270))
    assert {:ok, %{status: :reconciling}} = Payments.status(reference)
    assert {:snooze, 30} = job(:payment, attempt.id)

    assert {:error, {:unavailable, _}} =
             Bookings.book(s.owner.id, s.org.id, "still-held", s.customer.id, [selection])

    projection =
      Repo.get_by(Projection, organization_id: s.org.id, performer_id: trainer.id, day: s.day) ||
        Repo.insert!(%Projection{
          organization_id: s.org.id,
          branch_id: s.branch.id,
          performer_id: trainer.id,
          day: s.day
        })

    [%Share{booking_id: held}] = Payments.shares(attempt)
    update_times(attempt, DateTime.add(now, -302), DateTime.add(now, -2))
    assert :ok = Worker.perform(expiry_job)
    assert :ok = Worker.perform(expiry_job)
    assert Repo.reload!(projection).revision == projection.revision
    assert %{status: :cancelled, payment_hold: false} = Repo.get!(Booking, held)
    refute Repo.exists?(from(e in Event, where: e.booking_id == ^held))
    released = Repo.get!(Attempt, attempt.id)
    assert released.released_at

    assert {:ok, %{rows: [row]}} =
             Registries.list(s.owner.id, s.org.id, :payments, %{
               branch_id: s.branch.id,
               status: released.status
             })

    assert {row.id, row.amount_minor} == {attempt.id, attempt.amount_minor}

    other_branch = add_branch(s)

    assert {:ok, %{rows: []}} =
             Registries.list(s.owner.id, s.org.id, :payments, %{branch_id: other_branch.id})

    assert {:ok, [next]} =
             Bookings.book(s.owner.id, s.org.id, "after-release", s.customer.id, [selection])

    payload = success(attempt, store)
    assert {:ok, _} = Payments.settle(attempt, payload)
    assert {:ok, _} = Payments.settle(attempt, payload)
    assert [%{id: refund_id, amount_minor: amount, operation: "late"}] = Repo.all(Refund)
    assert amount == attempt.amount_minor
    assert [_] = queued_jobs("refund", refund_id)
    assert Repo.aggregate(CashEntry, :count) == 1
    assert Repo.aggregate(Receipt, :count) == 1
    assert Repo.get!(Booking, next).status == :confirmed
    assert Repo.reload!(projection).revision == projection.revision
    assert {:ok, %{status: :refund_due}} = Payments.status(reference)

    assert {:ok,
            %{row: %{released_at: %DateTime{}}, entries: [%{refunds: [%{operation: "late"}]}]}} =
             Payments.operation_details(s.owner.id, s.org.id, s.branch.id, attempt.id)

    html =
      conn(:get, "/payments/status/#{reference}")
      |> Plug.Conn.put_req_header("accept", "text/html")
      |> RitmicaWeb.Endpoint.call([])

    assert html.status == 200
    assert html.resp_body =~ "Поздняя оплата отправлена на возврат"
  end

  test "studio cancels one of three, retries refund and reconciles fiscal receipts after block and store disabled",
       ctx do
    %{s: s, trainer: trainer, store: store} = ctx
    {:ok, fiscal_store} = register(s, "124", %{"mode" => "provider", "vat_code" => 1})
    activate(%{ctx | store: fiscal_store})
    {:ok, checkout} = public(s, "paid-batch", class_requests(s, trainer))
    attempt = get_attempt(checkout)
    {:ok, _} = Payments.settle(attempt, success(attempt, fiscal_store))
    [first | others] = Payments.shares(attempt)
    {:ok, _} = Payments.set_store_active(s.operator.id, s.org.id, fiscal_store.id, false)
    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:online_booking])

    assert {:ok, [_]} =
             Bookings.cancel(s.owner.id, s.org.id, "studio-cancel", first.booking_id, "studio")

    assert {:ok, [_]} =
             Bookings.cancel(s.owner.id, s.org.id, "studio-cancel", first.booking_id, "studio")

    assert %{amount_minor: amount} = refund = Repo.one!(Refund)
    assert amount == first.amount_minor
    assert Enum.all?(others, &(Repo.get!(Booking, &1.booking_id).status == :confirmed))
    assert is_nil(Repo.one(from(a in Attempt, where: a.store_id == ^store.id)))

    Process.put(:provider, fn
      {:create, :refund, source, key, data} ->
        assert source.id == fiscal_store.id
        assert refund.reference == key
        assert data["amount"] == YooKassa.amount(amount, "RUB")

        refund_payload = %{
          "id" => "refund-1",
          "payment_id" => data["payment_id"],
          "status" => "succeeded",
          "amount" => data["amount"],
          "metadata" => data["metadata"]
        }

        assert {:ok, _} =
                 Payments.webhook(
                   source.webhook_token,
                   %{
                     "type" => "notification",
                     "event" => "refund.succeeded",
                     "object" => refund_payload
                   }
                 )

        assert :ok = job(:inbox, Repo.get_by!(Inbox, kind: :refund).id)
        {:ok, Map.put(refund_payload, "status", "pending")}

      {:fetch, :refund, _, "refund-1"} ->
        {:ok,
         %{
           "id" => "refund-1",
           "payment_id" => "pay-#{attempt.id}",
           "status" => "succeeded",
           "amount" => YooKassa.amount(amount, "RUB"),
           "metadata" => %{"ritmica_refund" => refund.reference}
         }}

      {:create, :receipt, source, _, data} ->
        assert source.id == fiscal_store.id
        link = Map.take(data, ["payment_id", "refund_id", "type", "items"])
        {:ok, Map.merge(link, %{"id" => "receipt-" <> data["type"], "status" => "succeeded"})}
    end)

    assert [refund_job] = queued_jobs("refund", refund.id)
    assert :ok = Worker.perform(refund_job)
    assert :ok = Worker.perform(refund_job)

    assert [{:charge, attempt.amount_minor}, {:refund, amount}] ==
             Repo.all(from(e in CashEntry, order_by: e.id, select: {e.kind, e.amount_minor}))

    assert amount < attempt.amount_minor
    receipts = Repo.all(Receipt)
    assert Enum.sort(Enum.map(receipts, & &1.kind)) == [:advance, :refund]

    Enum.each(receipts, fn receipt ->
      assert [receipt_job] = queued_jobs("receipt", receipt.id)
      assert :ok = Worker.perform(receipt_job)
      assert :ok = Worker.perform(receipt_job)
    end)

    assert Enum.all?(Repo.all(Receipt), &(&1.status == :succeeded))

    assert {:ok, [%{refunds: [%{status: :succeeded}], receipts: [_, _]}]} =
             Payments.booking_details(s.owner.id, s.org.id, first.booking_id)
  end

  test "journal move preserves a paid visit on conflict and replays its replacement once", %{
    s: s,
    trainer: trainer
  } do
    [id] = staff_book(s, trainer, "paid-source", ~T[10:00:00])
    [_] = staff_book(s, trainer, "occupied", ~T[12:00:00])
    assert {:ok, attempt} = Payments.charge(s.owner.id, s.org.id, "paid", [id], :cash)
    original = Repo.get!(Booking, id)
    before = Refunds.allocation(id)

    confirm = fn time, key ->
      Ritmica.Scheduling.ConfirmMove.confirm(s.owner.id, s.org.id, %{
        id: id,
        revision: original.revision,
        key: key,
        request: selection(s, moment(s, time), trainer)
      })
    end

    assert {:error, {:unavailable, _}} = confirm.(~T[12:00:00], "busy")
    assert Repo.reload!(original) == original
    assert Refunds.allocation(id) == before
    assert {:ok, [replacement]} = confirm.(~T[14:00:00], "move")
    assert {:ok, [^replacement]} = confirm.(~T[14:00:00], "move")
    assert Repo.aggregate(Booking, :count) == 3
    assert {share, payment} = Refunds.allocation(replacement)
    assert payment.id == elem(before, 1).id
    assert payment.amount_minor == attempt.amount_minor
    assert share.amount_minor == elem(before, 0).amount_minor
    assert Repo.aggregate(CashEntry, :count) == 1
  end

  test "no-show money requires a branch grant and cash ledger records the actor", ctx do
    %{s: s, trainer: trainer} = ctx
    [id] = staff_book(s, trainer, "cash", ~T[10:00:00])

    assert {:ok, %{status: :succeeded}} =
             Payments.charge(s.owner.id, s.org.id, "taken", [id], :cash)

    assert {:ok, [%{kind: :charge, actor_id: actor}]} =
             Payments.journal(s.owner.id, s.org.id, s.branch.id)

    assert actor == s.owner.id
    receipt = Repo.one!(Receipt)

    assert {:ok, %{status: :succeeded}} =
             Fiscal.register_manual(s.owner.id, s.org.id, receipt.id, "fiscal-1")

    admin = account("administrator")
    membership = grant(s.owner, s.org, admin, :admin, [s.branch])
    move_time(id)
    assert {:ok, [^id]} = Bookings.no_show(admin.id, s.org.id, "absent", id, "no-show")
    assert %Decision{initiative: :no_show, status: :review} = Repo.one!(Decision)

    assert {:error, :forbidden_or_invalid_reason} =
             Refunds.decide(admin.id, s.org.id, "review", id, 5_000, "decision")

    assert {:ok, _} = Payments.set_refund_access(s.owner.id, s.org.id, membership.id, true)
    assert {:ok, decision} = Refunds.decide(admin.id, s.org.id, "review", id, 5_000, "decision")
    assert {:ok, ^decision} = Refunds.decide(admin.id, s.org.id, "review", id, 5_000, "decision")
    assert %Refund{amount_minor: 5_000, status: :succeeded} = Repo.one!(Refund)

    opts = %{
      from: nil,
      until: nil,
      after_id: 0,
      source: :cash,
      customer_id: s.customer.id,
      status: :succeeded
    }

    journal = fn filter ->
      Payments.journal(s.owner.id, s.org.id, s.branch.id, Map.merge(opts, filter))
    end

    assert {:ok, %{rows: [%{kind: :refund, amount_minor: 5_000}]}} = journal.(%{refund: true})
    assert {:ok, %{rows: [%{kind: :charge}]}} = journal.(%{refund: false, actor_id: actor})
    assert {:ok, %{rows: []}} = journal.(%{source: :online})
    assert {:ok, %{rows: []}} = journal.(%{customer_id: s.customer.id + 1})
    assert {:error, :invalid_filters} = journal.(%{status: :unknown})
    assert Repo.aggregate(Receipt, :count) == 2
  end

  test "paid transfer is atomic and preserves allocation; standalone checkout link can be reconciled",
       ctx do
    %{s: s, trainer: trainer, store: store} = ctx
    activate(ctx)
    [id] = staff_book(s, trainer, "existing", ~T[10:00:00])

    assert {:ok, checkout} =
             Payments.charge(s.owner.id, s.org.id, "invoice", [id], :link, store.id)

    attempt = get_attempt(checkout)

    Process.put(:provider, fn {:create, :payment, _, _, _} ->
      payload =
        success(attempt, store)
        |> Map.put("status", "pending")
        |> Map.put("confirmation", %{
          "confirmation_url" => "https://checkout.example.test/session"
        })

      {:ok, payload}
    end)

    assert {:snooze, 20} = job(:payment, attempt.id)

    assert {:ok, %{checkout_url: "https://checkout.example.test/session"}} =
             Payments.status(attempt.reference)

    {:ok, _} = Payments.settle(attempt, success(attempt, store))
    replacement = selection(s, moment(s, ~T[14:00:00]), trainer)
    assert {:ok, [new_id]} = Bookings.reschedule(s.owner.id, s.org.id, "move", id, replacement)
    assert [%Share{booking_id: ^new_id}] = Payments.shares(attempt)
    assert {:ok, %{rows: [row]}} = Registries.list(s.owner.id, s.org.id, :payments)
    assert {row.id, row.amount_minor} == {attempt.id, attempt.amount_minor}

    assert Repo.get!(Booking, id).status == :cancelled
    assert Repo.aggregate(Refund, :count) == 0
  end

  test "versioned shift closure rejects stale preview and resumes individual and group items",
       ctx do
    %{s: s, trainer: trainer} = ctx
    on_exit(fn -> Application.delete_env(:ritmica, :shift_confirmation_verifier) end)

    {:ok, preview} =
      ShiftCancellations.preview(s.owner.id, s.org.id, s.branch.id, trainer.id, s.day)

    [id] = staff_book(s, trainer, "fresh-booking", ~T[09:00:00])
    [first | _] = class_requests(s, trainer)
    {:ok, [group]} = Bookings.book(s.owner.id, s.org.id, "group", s.customer.id, [first])
    {:ok, _} = Payments.charge(s.owner.id, s.org.id, "cash", [id], :cash)

    assert {:error, :stale_preview} =
             ShiftCancellations.confirm(s.owner.id, s.org.id, preview.id, preview.digest, nil)

    {:ok, preview} =
      ShiftCancellations.preview(s.owner.id, s.org.id, s.branch.id, trainer.id, s.day)

    assert {:error, :strong_confirmation_required} =
             ShiftCancellations.confirm(s.owner.id, s.org.id, preview.id, preview.digest, "proof")

    Application.put_env(:ritmica, :shift_confirmation_verifier, fn actor,
                                                                   org,
                                                                   {revision, digest},
                                                                   proof ->
      assert {actor, org, revision, digest, proof} ==
               {s.owner.id, s.org.id, preview.id, preview.digest, "proof"}

      :ok
    end)

    assert {:ok, %{status: :running}} =
             ShiftCancellations.confirm(s.owner.id, s.org.id, preview.id, preview.digest, "proof")

    assert {:error, {:unavailable, _}} =
             Bookings.book(s.owner.id, s.org.id, "new", s.customer.id, [first])

    assert :ok = job(:shift, preview.id)
    assert :ok = job(:shift, preview.id)

    assert {:ok, %{cancellation: %{status: :done}, items: items}} =
             ShiftCancellations.progress(s.owner.id, s.org.id, preview.id)

    assert length(items) == 4
    assert Enum.all?(items, &(&1.status == :done))
    assert Repo.get!(Booking, group).status == :cancelled
    assert Repo.get!(Booking, id).status == :cancelled
    assert Repo.aggregate(Refund, :count) == 1
  end

  test "shift cancellation releases an individual payment hold and invalidates its slot once",
       ctx do
    %{s: s, trainer: trainer} = ctx
    activate(ctx)

    assert {:ok, checkout} =
             public(s, "hold-before-shift-cancellation", [
               selection(s, moment(s, ~T[10:00:00]), trainer)
             ])

    attempt = get_attempt(checkout)
    [%Share{booking_id: booking_id}] = Payments.shares(attempt)
    assert %{payment_hold: true, occupancy_id: occupancy_id} = Repo.get!(Booking, booking_id)
    assert Repo.get!(Occupancy, occupancy_id).active

    previous = Application.get_env(:ritmica, :shift_confirmation_verifier)
    Application.put_env(:ritmica, :shift_confirmation_verifier, fn _, _, _, "proof" -> :ok end)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :shift_confirmation_verifier, previous),
        else: Application.delete_env(:ritmica, :shift_confirmation_verifier)
    end)

    assert {:ok, preview} =
             ShiftCancellations.preview(s.owner.id, s.org.id, s.branch.id, trainer.id, s.day)

    assert {:ok, %{status: :running}} =
             ShiftCancellations.confirm(s.owner.id, s.org.id, preview.id, preview.digest, "proof")

    projection =
      Repo.get_by(Projection, organization_id: s.org.id, performer_id: trainer.id, day: s.day) ||
        Repo.insert!(%Projection{
          organization_id: s.org.id,
          branch_id: s.branch.id,
          performer_id: trainer.id,
          day: s.day
        })

    assert [job] = queued_jobs("shift", preview.id)
    assert job.args == %{"kind" => "shift", "id" => preview.id, "organization_id" => s.org.id}

    assert {:cancel, :unsupported_job} =
             Worker.perform(%{job | args: Map.delete(job.args, "organization_id")})

    assert Repo.get!(Booking, booking_id).payment_hold

    assert :ok = Worker.perform(job)
    assert %{status: :cancelled, payment_hold: false} = Repo.get!(Booking, booking_id)
    refute Repo.get!(Occupancy, occupancy_id).active
    assert %{released_at: %DateTime{} = released_at} = Repo.reload!(attempt)
    assert [] == Payments.shares(attempt)
    refute Repo.exists?(from(e in Event, where: e.booking_id == ^booking_id))

    expected_revision = projection.revision + 1
    assert Repo.reload!(projection).revision == expected_revision

    assert :ok = Worker.perform(job)
    assert Repo.reload!(attempt).released_at == released_at
    assert Repo.reload!(projection).revision == expected_revision
    assert %{status: :cancelled, payment_hold: false} = Repo.get!(Booking, booking_id)
  end

  test "report uses a three-month expiry baseline and identifies a second pass purchase", ctx do
    %{s: s, store: store} = ctx
    activate(ctx)

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [
        :payments,
        :passes_and_gift_cards,
        :reports_and_payroll
      ])

    today = Ritmica.Scheduling.Calendar.local_date(DateTime.utc_now(), s.branch)
    month = Date.beginning_of_month(today)
    prior_month = Date.shift(month, month: -1)
    old_issue = moment(s, ~T[10:00:00], Date.add(prior_month, -2))
    old_expiry = moment(s, ~T[10:00:00], Date.add(prior_month, 8))
    future = moment(s, ~T[10:00:00], Date.add(today, 3))

    [old, _new] =
      for {key, expiry} <- [{"first", old_expiry}, {"again", future}] do
        {:ok, checkout} =
          Payments.start_pass_sale(s.owner.id, s.org.id, key, s.customer.id, store.id, 100_000, %{
            visits: 4,
            expires_at: expiry
          })

        attempt = get_attempt(checkout)
        {:ok, _} = Payments.settle(attempt, success(attempt, store))
        Repo.get_by!(Pass, attempt_id: attempt.id)
      end

    Repo.update!(Ecto.Changeset.change(old, inserted_at: old_issue, available: 2))
    entry = Repo.get_by!(Ritmica.Payments.PassEntry, pass_id: old.id, operation: "issue")
    Repo.update!(Ecto.Changeset.change(entry, inserted_at: old_issue))

    Repo.insert!(%Ritmica.Payments.PassEntry{
      organization_id: s.org.id,
      pass_id: old.id,
      actor_id: s.owner.id,
      operation: "test_consumption",
      delta: -2,
      inserted_at: DateTime.add(old_expiry, -1, :day)
    })

    assert {:ok, %{totals: totals}} =
             Ritmica.Reports.CardQuery.read(s.owner.id, s.org.id, 43, today, Date.add(today, 4))

    assert Enum.any?(totals, &(&1.series == "at_risk" and &1.value == 100_000))
    assert Enum.any?(totals, &(&1.series == "estimated_expiry" and &1.value == 50_000))

    assert {:ok, %{totals: totals}} =
             Ritmica.Reports.CardQuery.read(s.owner.id, s.org.id, 45, today, today)

    assert Enum.any?(
             totals,
             &(&1.series == "repeat_purchase" and &1.value == 1 and &1.denominator == 1)
           )
  end

  test "a sold pass reserves once, carries across transfer and restores after late no-show",
       ctx do
    %{s: s, trainer: trainer, store: store} = ctx
    activate(ctx)

    assert {:ok, checkout} =
             Payments.start_pass_sale(
               s.owner.id,
               s.org.id,
               "pass-sale",
               s.customer.id,
               store.id,
               100_000,
               %{visits: 1, no_show_restore: true}
             )

    attempt = get_attempt(checkout)
    assert {:ok, _} = Payments.settle(attempt, success(attempt, store))
    assert {:ok, _} = Payments.settle(attempt, success(attempt, store))
    assert %Pass{attempt_id: attempt_id, available: 1} = pass = Repo.one!(Pass)
    assert attempt_id == attempt.id
    assert checkout.id == attempt.id

    assert {:ok,
            %{
              row: %{kind: :package, amount_minor: 100_000},
              sale_receipts: [%{id: receipt_id}],
              entries: []
            }} =
             Payments.operation_details(s.owner.id, s.org.id, s.branch.id, attempt.id)

    other_branch = add_branch(s)
    admin = account("Other branch administrator")
    grant(s.owner, s.org, admin, :admin, [other_branch])

    assert {:error, :not_found} =
             Payments.operation_details(admin.id, s.org.id, other_branch.id, attempt.id)

    assert {:ok, %{rows: [%{id: ^receipt_id}]}} =
             Registries.list(s.owner.id, s.org.id, :receipts, %{branch_id: s.branch.id})

    request = selection(s, moment(s, ~T[10:00:00]), trainer)
    other = selection(s, moment(s, ~T[11:00:00]), trainer)

    assert {:ok, [id]} =
             Bookings.book_with_pass(
               s.owner.id,
               s.org.id,
               "visit",
               s.customer.id,
               [request],
               pass.id
             )

    assert Repo.aggregate(Attempt, :count) == 1
    refute Repo.get!(Booking, id).payment_hold

    assert {:error, :pass_unavailable} =
             Bookings.book_with_pass(
               s.owner.id,
               s.org.id,
               "extra",
               s.customer.id,
               [other],
               pass.id
             )

    assert {:ok, [new_id]} = Bookings.reschedule(s.owner.id, s.org.id, "move-visit", id, other)
    assert %Visit{booking_id: ^new_id, status: :reserved} = visit = Repo.one!(Visit)
    move_time(new_id)
    assert :ok = job(:visit, visit.id)
    assert :ok = job(:visit, visit.id)
    assert Repo.get!(Pass, pass.id).available == 0

    assert {:ok, [^new_id]} =
             Bookings.no_show(s.owner.id, s.org.id, "absent-late", new_id, "no-show")

    assert {:ok, %{pass: %{available: 1}, entries: entries}} =
             Passes.history(s.owner.id, s.org.id, pass.id)

    assert Enum.count(entries, &String.starts_with?(&1.operation, "spent:")) == 1
    assert Enum.sum(Enum.map(entries, & &1.delta)) == 1

    revision = Repo.get!(Booking, new_id).revision
    actor = s.owner.id
    org = s.org.id

    assert {:ok, %{token: token}} =
             Bookings.preview_correction(actor, org, new_id, revision, :completed)

    assert {:ok, result} =
             Bookings.correct(
               actor,
               org,
               new_id,
               revision,
               :completed,
               "Attended",
               "pass-fix",
               token
             )

    assert {:ok, ^result} =
             Bookings.correct(
               actor,
               org,
               new_id,
               revision,
               :completed,
               "Attended",
               "pass-fix",
               token
             )

    assert {:ok, %{pass: %{available: 0}, entries: entries}} = Passes.history(actor, org, pass.id)
    assert Enum.count(entries, &String.starts_with?(&1.operation, "correction:")) == 1
    assert %Visit{booking_id: ^new_id, status: :spent} = Repo.one!(Visit)
  end

  test "configurable certificate ledger tracks restricted partial spend, cash remainder and cancellation",
       ctx do
    %{s: s, trainer: trainer} = ctx
    [id] = staff_book(s, trainer, "gift", ~T[10:00:00])

    assert {:ok, card} =
             Certificates.issue(s.owner.id, s.org.id, "issue", s.customer.id, 200_000, "RUB", %{
               expires_on: s.day,
               branch_ids: [s.branch.id],
               service_ids: [s.service.id],
               partial: true,
               combine: true,
               maximum_minor: 100_000
             })

    assert {:error, :certificate_unavailable} =
             Certificates.redeem(s.owner.id, s.org.id, "too-much", card.id, id, 110_000)

    assert {:ok, movement} =
             Certificates.redeem(s.owner.id, s.org.id, "redeem", card.id, id, 70_000)

    assert {:ok, ^movement} =
             Certificates.redeem(s.owner.id, s.org.id, "redeem", card.id, id, 70_000)

    assert {:ok, %{amount_minor: 80_000}} =
             Payments.charge(s.owner.id, s.org.id, "adjusted-cash", [id], :cash)

    assert {:ok, %{certificate: %{available_minor: 130_000}, entries: entries}} =
             Certificates.history(s.owner.id, s.org.id, card.id)

    assert Enum.sum(Enum.map(entries, & &1.delta_minor)) == 130_000

    other = studio("other-certificate-studio")
    assert {:error, :not_found} = Certificates.history(other.owner.id, other.org.id, card.id)
    assert {:ok, [^id]} = Bookings.cancel(s.owner.id, s.org.id, "studio-gift", id, "studio")

    assert {:ok, %{certificate: %{available_minor: 200_000}}} =
             Certificates.history(s.owner.id, s.org.id, card.id)
  end

  test "partial legacy sales retain redemption limits and balances",
       %{s: s, trainer: trainer, store: store} = ctx do
    activate(ctx)
    a = s.owner.id
    o = s.org.id
    b = s.branch.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:passes_and_gift_cards, :payments])
    east = add_branch(s)
    attrs = %{kind: :pass, name: "Legacy pass", price_minor: 100_000, currency: "RUB"}

    {:ok, [p]} =
      BenefitTypes.save(
        a,
        o,
        nil,
        "pt",
        attrs,
        %{visits: 3, no_show_restore: true},
        [b],
        nil,
        :new
      )

    # Simulate the v16 reader before switching the two templates to exclusions.
    Repo.update_all(from(t in BenefitTypes.Type, where: t.id == ^p),
      set: [disabled_branch_ids: nil]
    )

    {:ok, checkout} = BenefitTypes.issue(a, o, b, "sale", p, s.customer.id, store.id)
    attempt = get_attempt(checkout)
    {:ok, _} = Payments.settle(attempt, success(attempt, store))
    pass = Repo.one!(Pass)
    attrs = %{kind: :certificate, name: "Legacy card", nominal_minor: 200_000, currency: "RUB"}

    {:ok, [c]} =
      BenefitTypes.save(
        a,
        o,
        nil,
        "ct",
        attrs,
        %{expires_on: nil, partial: true, combine: true},
        [b],
        nil,
        :new
      )

    Repo.update_all(from(t in BenefitTypes.Type, where: t.id == ^c),
      set: [disabled_branch_ids: nil]
    )

    {:ok, card} = BenefitTypes.issue(a, o, b, "gift-sale", c, s.customer.id, :cash)
    [visit] = staff_book(s, trainer, "gift", ~T[10:00:00])
    {:ok, m} = Certificates.redeem(a, o, "use", card.id, visit, 70_000)
    req = [selection(s, moment(s, ~T[11:00:00]), trainer)]
    {:ok, [v]} = Bookings.book_with_pass(a, o, "pass", s.customer.id, req, pass.id)
    assert %{available: 2, branch_ids: [^b], no_show_restore: true} = Repo.get!(Pass, pass.id)

    assert %{available_minor: 130_000, policy: %{"branch_ids" => [^b], "partial" => true}} =
             Repo.get!(card.__struct__, card.id)

    for id <- [p, c] do
      Repo.update_all(from(t in BenefitTypes.Type, where: t.id == ^id),
        set: [disabled_branch_ids: [east.id]]
      )

      assert {:ok, _} = Ritmica.LoyaltyScope.visibility(a, o, b, BenefitTypes.Type, id, false)
      assert {:error, :not_found} = BenefitTypes.issue(a, o, b, "stale", id, s.customer.id, nil)
    end

    assert {:ok, ^m} = Certificates.redeem(a, o, "use", card.id, visit, 70_000)
    assert {:ok, [^v]} = Bookings.book_with_pass(a, o, "pass", s.customer.id, req, pass.id)
    [second] = staff_book(s, trainer, "second", ~T[13:00:00])
    assert {:ok, _} = Certificates.redeem(a, o, "after", card.id, second, 50_000)
    second_req = [selection(s, moment(s, ~T[14:00:00]), trainer)]

    assert {:ok, [second_pass]} =
             Bookings.book_with_pass(a, o, "after-pass", s.customer.id, second_req, pass.id)

    assert Repo.get!(Pass, pass.id).available == 1
    assert Repo.get!(card.__struct__, card.id).available_minor == 80_000
    {:ok, _} = Bookings.cancel(a, o, "restore-card", second, "studio")
    {:ok, _} = Bookings.cancel(a, o, "restore-pass", second_pass, "studio")
    other = %{s | branch: east}
    t = performer(other)
    shift(other, t)
    wrong = [selection(other, moment(other, ~T[12:00:00]), t)]

    assert {:error, :pass_unavailable} =
             Bookings.book_with_pass(a, o, "wrong", s.customer.id, wrong, pass.id)

    {:ok, [foreign]} = Bookings.book(a, o, "other", s.customer.id, wrong)

    assert {:error, :certificate_unavailable} =
             Certificates.redeem(a, o, "deny", card.id, foreign, 50_000)

    {:ok, _} = Bookings.cancel(a, o, "undo-gift", visit, "studio")
    {:ok, _} = Bookings.cancel(a, o, "undo-pass", v, "studio")
    assert Repo.get!(Pass, pass.id).available == 3
    assert Repo.get!(card.__struct__, card.id).available_minor == 200_000
  end

  test "explicit catalog coverage allows benefits from the original customer card in another branch",
       %{s: s} do
    actor = s.owner.id
    org = s.org.id
    assert {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:passes_and_gift_cards])

    assert {:ok, east} =
             Organizations.create_branch(actor, org, %{name: "East", time_zone: "Europe/Moscow"})

    east_studio = %{s | branch: east}
    trainer = performer(east_studio)
    shift(east_studio, trainer)

    benefits = [
      {%{kind: :pass, name: "All branches", currency: "RUB"}, %{visits: 1}, []},
      {%{kind: :certificate, name: "Selected branches", currency: "RUB", nominal_minor: 150_000},
       %{expires_on: nil, partial: false, combine: false}, [s.branch.id, east.id]}
    ]

    [pass, card] =
      for {attrs, terms, branches} <- benefits do
        assert {:ok, [type]} =
                 BenefitTypes.save(actor, org, nil, attrs.name, attrs, terms, branches, nil, :new)

        assert {:ok, issued} =
                 BenefitTypes.issue(actor, org, s.branch.id, attrs.name, type, s.customer.id, nil)

        issued
      end

    assert {:ok, [booking]} =
             Bookings.book(actor, org, "east-visit", s.customer.id, [
               selection(east_studio, moment(east_studio, ~T[10:00:00]), trainer)
             ])

    assert {[%{id: pass_id}], [%{id: card_id}]} = Payments.visit_benefits(actor, org, booking)
    assert pass_id == pass.id and card_id == card.id
    assert {:ok, _} = Certificates.redeem(actor, org, "redeem", card.id, booking, 150_000)
  end

  test "network templates issue only in the customer branch and confer no cross-branch coverage",
       %{s: s, trainer: trainer} do
    actor = s.owner.id
    org = s.org.id
    assert {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:passes_and_gift_cards])

    assert {:ok, east} =
             Organizations.create_branch(actor, org, %{
               name: "East",
               time_zone: "Asia/Yekaterinburg"
             })

    east_studio = %{s | branch: east}
    east_trainer = performer(east_studio, "East trainer")
    shift(east_studio, east_trainer)

    assert {:ok, east_customer} =
             Customers.create(actor, org, east.id, %{name: "Other client", phone: "+79991234568"})

    admin = Ritmica.TestFixtures.account("East admin")
    Ritmica.TestFixtures.grant(s.owner, s.org, admin, :admin, [east])

    attrs = %{kind: :certificate, name: "Gift", currency: "RUB", nominal_minor: 150_000}
    terms = %{expires_on: nil, partial: false, combine: false}
    assert {:error, :forbidden} = BenefitTypes.create(admin.id, org, "no-template", attrs, terms)
    assert {:ok, [type]} = BenefitTypes.create(actor, org, "template", attrs, terms)

    assert {:error, :not_found} =
             BenefitTypes.issue(actor, org, east.id, "wrong-branch", type, s.customer.id, nil)

    assert {:error, :not_found} =
             BenefitTypes.issue(
               admin.id,
               org,
               s.branch.id,
               "out-of-scope",
               type,
               s.customer.id,
               nil
             )

    assert {:ok, card} =
             BenefitTypes.issue(actor, org, s.branch.id, "gift", type, s.customer.id, nil)

    assert {:ok, ^card} =
             BenefitTypes.issue(actor, org, s.branch.id, "gift", type, s.customer.id, nil)

    assert card.account_branch_id == s.branch.id
    assert card.policy["branch_ids"] == []

    assert {:ok, pass} = Passes.issue(actor, org, "pass", s.customer.id, %{visits: 1})
    east_request = selection(east_studio, moment(east_studio, ~T[10:00:00]), east_trainer)
    east_other = selection(east_studio, moment(east_studio, ~T[12:00:00]), east_trainer)
    west_request = selection(s, moment(s, ~T[10:00:00]), trainer)

    assert {:ok, [same_card]} =
             Bookings.book(actor, org, "east-visit", s.customer.id, [east_request])

    assert {:ok, [other_card]} =
             Bookings.book(actor, org, "east-relative", east_customer.id, [east_other])

    assert {:ok, [local]} =
             Bookings.book(actor, org, "local-visit", s.customer.id, [west_request])

    for id <- [same_card, other_card] do
      assert {[], []} = Payments.visit_benefits(actor, org, id)

      assert {:error, :certificate_unavailable} =
               Certificates.redeem(actor, org, "foreign", card.id, id, 150_000)

      assert {:error, :pass_unavailable} =
               Passes.apply_to_booking(actor, org, "foreign", pass.id, id)
    end

    assert {[%{id: pass_id}], [%{id: cert_id}]} = Payments.visit_benefits(actor, org, local)
    assert pass_id == pass.id and cert_id == card.id

    east_visit = Repo.get!(Booking, same_card)
    local_visit = Repo.get!(Booking, local)
    assert [] == Passes.public_candidates(org, s.customer.id, [east_visit])
    assert [] == Passes.public_candidates(org, s.customer.id, [local_visit, east_visit])
    assert [%{id: ^pass_id}] = Passes.public_candidates(org, s.customer.id, [local_visit])

    assert {:ok, debit} = Certificates.redeem(actor, org, "local-debit", card.id, local, 150_000)
    assert debit.booking_id == local and debit.actor_id == actor
    assert {:ok, ^debit} = Certificates.redeem(actor, org, "local-debit", card.id, local, 150_000)

    transfer = selection(east_studio, moment(east_studio, ~T[14:00:00]), east_trainer)

    assert {:error, :certificate_adjustment_required} =
             Bookings.reschedule(actor, org, "move-covered-east", local, transfer)

    assert %Booking{status: :confirmed} = Repo.get!(Booking, local)

    assert {:ok, [^local]} = Bookings.cancel(actor, org, "gift-reversal", local, "studio")
    assert {:ok, [^local]} = Bookings.cancel(actor, org, "gift-reversal", local, "studio")

    assert {:ok, %{certificate: card_after, entries: entries, booking_branches: branches}} =
             Certificates.history(actor, org, card.id)

    assert card_after.available_minor == card.nominal_minor
    assert card_after.policy == card.policy
    assert Enum.map(entries, & &1.delta_minor) == [150_000, -150_000, 150_000]
    assert branches == %{local => s.branch.id}

    # A debit accepted by the old branch policy still reverses against its original visit.
    Repo.update!(Ecto.Changeset.change(card_after, available_minor: 0))

    old_debit =
      Repo.insert!(%CertificateEntry{
        organization_id: org,
        certificate_id: card.id,
        booking_id: same_card,
        actor_id: actor,
        operation: "redeem:#{same_card}",
        delta_minor: -150_000
      })

    assert {:ok, [^same_card]} =
             Bookings.cancel(actor, org, "old-debit-reversal", same_card, "studio")

    assert {:ok, [^same_card]} =
             Bookings.cancel(actor, org, "old-debit-reversal", same_card, "studio")

    assert {:ok,
            %{
              certificate: %{available_minor: 150_000},
              entries: legacy,
              booking_branches: branches
            }} =
             Certificates.history(actor, org, card.id)

    assert [^old_debit, %{booking_id: ^same_card, delta_minor: 150_000}] = Enum.take(legacy, -2)
    assert branches == %{local => s.branch.id, same_card => east.id}

    assert {:ok, [restricted]} =
             BenefitTypes.create(
               actor,
               org,
               "restricted",
               attrs,
               Map.put(terms, :branch_ids, [s.branch.id, east.id])
             )

    assert {:ok, %{account_branch_id: branch}} =
             BenefitTypes.issue(
               admin.id,
               org,
               east.id,
               "east-issue",
               restricted,
               east_customer.id,
               nil
             )

    assert branch == east.id
  end

  test "a paid no-show correction preserves a completed refund", %{s: s, trainer: trainer} do
    [id] = staff_book(s, trainer, "correction-cash", ~T[10:00:00])
    org = s.org.id
    actor = s.owner.id
    assert {:ok, _} = Payments.charge(actor, org, "correction-charge", [id], :cash)
    move_time(id)
    assert {:ok, [^id]} = Bookings.no_show(actor, org, "correction-absence", id, "Absent")
    assert {:ok, _} = Refunds.decide(actor, org, "correction-refund", id, 5_000, "Cash returned")
    assert %Refund{id: refund, status: :succeeded} = Repo.one!(Refund)
    revision = Repo.get!(Booking, id).revision

    assert {:ok, %{token: token, financial: %{discrepancy_minor: 5_000}}} =
             Bookings.preview_correction(actor, org, id, revision, :completed)

    topic = Ritmica.Scheduling.Visit.topic(org, id)
    :ok = Phoenix.PubSub.subscribe(Ritmica.PubSub, topic)

    assert {:ok, %{"status" => "completed"} = result} =
             Bookings.correct(
               actor,
               org,
               id,
               revision,
               :completed,
               "Arrival verified",
               "correct-cash",
               token
             )

    assert_receive :visit_changed

    assert {:ok, ^result} =
             Bookings.correct(
               actor,
               org,
               id,
               revision,
               :completed,
               "Arrival verified",
               "correct-cash",
               token
             )

    refute_received :visit_changed

    assert [%Refund{id: ^refund, status: :succeeded}] = Repo.all(Refund)
    assert [%Attempt{kind: :cash}] = Repo.all(Attempt)
    assert %Decision{status: :superseded} = Repo.one!(Decision)
    assert Repo.aggregate(from(e in Event, where: e.kind == :attendance_corrected), :count) == 1
  end

  test "an unresolved provider refund blocks visit correction", ctx do
    %{s: s, trainer: trainer, store: store} = ctx
    activate(ctx)

    assert {:ok, ready} =
             public(s, "correct-remote", [selection(s, moment(s, ~T[10:00:00]), trainer)])

    attempt = get_attempt(ready)
    assert {:ok, _} = Payments.settle(attempt, success(attempt, store))
    [share] = Payments.shares(attempt)
    id = share.booking_id
    actor = s.owner.id
    org = s.org.id
    move_time(id)
    assert {:ok, [^id]} = Bookings.no_show(actor, org, "external-absence", id, "Absent")

    assert {:ok, _} =
             Refunds.decide(actor, org, "correction-pending", id, 5_000, "Provider refund")

    assert %Refund{status: :pending} = Repo.one!(Refund)
    revision = Repo.get!(Booking, id).revision

    assert {:error, :reconciliation_required} =
             Bookings.preview_correction(actor, org, id, revision, :completed)

    assert %Booking{status: :no_show} = Repo.get!(Booking, id)
  end

  test "an already spent certificate cannot be debited again when correcting a no-show", %{
    s: s,
    trainer: trainer
  } do
    org = s.org.id
    actor = s.owner.id
    assert {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:passes_and_gift_cards])
    [first] = staff_book(s, trainer, "first-certificate-visit", ~T[10:00:00])
    [second] = staff_book(s, trainer, "second-certificate-visit", ~T[12:00:00])

    assert {:ok, card} =
             Certificates.issue(
               actor,
               org,
               "correction-certificate",
               s.customer.id,
               150_000,
               "RUB",
               %{expires_on: nil, partial: true, combine: true, restore_no_show: true}
             )

    assert {:ok, _} = Certificates.redeem(actor, org, "redeem-first", card.id, first, 150_000)
    move_time(first)
    assert {:ok, [^first]} = Bookings.no_show(actor, org, "certificate-absence", first, "Absent")
    assert {:ok, _} = Certificates.redeem(actor, org, "redeem-second", card.id, second, 150_000)
    revision = Repo.get!(Booking, first).revision

    assert {:ok, %{token: token}} =
             Bookings.preview_correction(actor, org, first, revision, :completed)

    assert {:error, :certificate_adjustment_required} =
             Bookings.correct(
               actor,
               org,
               first,
               revision,
               :completed,
               "Arrival verified",
               "certificate-correction",
               token
             )

    assert %Booking{status: :no_show, revision: ^revision} = Repo.get!(Booking, first)

    assert {:ok, %{certificate: %{available_minor: 0}}} =
             Certificates.history(actor, org, card.id)
  end

  defp register(s, id \\ "123", fiscal \\ nil) do
    Payments.register_store(s.operator.id, s.org.id, %{
      provider: "fixture",
      account_ref: id,
      mode: :test,
      secret_ref: "RITMICA_PAYMENT_SECRET_TEST",
      receipt_settings: fiscal
    })
  end

  defp schema_payment_studio(slug) do
    legacy = studio(slug)

    assert Ritmica.OrganizationSchemaFixture.create_current(legacy.org.id) ==
             {:ok, Ritmica.OrganizationMigrator.target()}

    {:ok, branch} =
      Organizations.create_branch(legacy.owner.id, legacy.org.id, %{
        name: "Studio branch",
        time_zone: "Europe/Moscow"
      })

    {:ok, category} =
      Ritmica.Catalog.create_category(legacy.owner.id, legacy.org.id, %{name: "Movement"})

    {:ok, service} =
      Ritmica.Catalog.create_service(legacy.owner.id, legacy.org.id, %{
        name: "Pilates",
        category_id: category.id,
        duration_minutes: 30,
        buffer_before_minutes: 15,
        buffer_after_minutes: 15
      })

    {:ok, customer} =
      Customers.create(legacy.owner.id, legacy.org.id, branch.id, %{
        name: "Local client",
        phone: "+79991234568"
      })

    day = Date.add(Ritmica.Scheduling.Calendar.local_date(DateTime.utc_now(), branch), 7)
    studio = %{legacy | branch: branch, service: service, customer: customer, day: day}

    assert {:ok, _} =
             Organizations.set_blocks(studio.operator.id, studio.org.id, [
               :online_booking,
               :payments
             ])

    assert {:ok, _} = Organizations.set_catalog_public(studio.operator.id, studio.org.id, true)
    studio
  end

  defp checkout_on_branch(studio, trainer) do
    assert {:ok, _} =
             Publication.save_draft(studio.owner.id, studio.org.id, %{
               "form_type" => nil,
               "branch_ids" => [studio.branch.id]
             })

    assert {:ok, _} =
             Ritmica.TestFixtures.publish_site(studio.operator, studio.owner, studio.org)

    host = studio.org.slug <> "." <> SiteAddresses.public_domain()
    path = SiteAddresses.branch_path(studio.org.id, studio.branch.id)
    branch_id = studio.branch.id

    assert %{"data" => %{"preselection" => %{"branch_id" => ^branch_id}}} =
             conn(:get, "/#{path}")
             |> Map.put(:host, host)
             |> RitmicaWeb.Endpoint.call([])
             |> Phoenix.ConnTest.json_response(200)

    request =
      conn(:post, "/#{path}/bookings", %{
        "name" => "Guest",
        "phone" => "+79999991234",
        "requests" => [
          %{
            "branch_id" => branch_id,
            "service_id" => studio.service.id,
            "performer_id" => trainer.id,
            "starts_at" => DateTime.to_iso8601(moment(studio, ~T[10:00:00]))
          }
        ]
      })
      |> Map.put(:host, host)
      |> Plug.Conn.put_req_header("idempotency-key", "same-checkout-key")

    assert %{"data" => %{"status" => "pending", "payment_reference" => reference}} =
             response =
             request |> RitmicaWeb.Endpoint.call([]) |> Phoenix.ConnTest.json_response(200)

    assert response ==
             request |> RitmicaWeb.Endpoint.call([]) |> Phoenix.ConnTest.json_response(200)

    %{payment_reference: reference}
  end

  defp activate(%{s: s, store: store}) do
    assert {:ok, _} = Payments.set_store_active(s.operator.id, s.org.id, store.id, true)

    assert {:ok, _} =
             Payments.set_prepaid(s.owner.id, s.org.id, s.service.id, %{store_id: store.id})
  end

  defp class_requests(s, trainer) do
    dates = Enum.map([~T[10:00:00], ~T[12:00:00], ~T[14:00:00]], &moment(s, &1))
    %{sessions: sessions} = series(s, trainer, dates, 1)
    Enum.map(sessions, &%{branch_id: s.branch.id, session_id: &1.id})
  end

  defp public(s, key, requests, phone \\ "+79999991234"),
    do: Bookings.public_book(s.org.slug, key, %{name: "Guest", phone: phone}, requests)

  defp get_attempt(checkout, prefix \\ "public"),
    do: Repo.get_by!(Attempt, [reference: checkout.payment_reference], prefix: prefix)

  defp job(kind, id) do
    [job | _] = queued_jobs(Atom.to_string(kind), id)
    Worker.perform(job)
  end

  defp queued_jobs(kind, id) do
    Repo.all(
      from(j in Oban.Job,
        where:
          j.worker == "Ritmica.Payments.Worker" and j.queue == "payments" and
            fragment("?->>'kind' = ? AND ?->>'id' = ?", j.args, ^kind, j.args, ^to_string(id)),
        order_by: j.id
      )
    )
  end

  defp webhook(token, payload) do
    conn(:post, "/payments/webhooks/#{token}", Jason.encode!(event(payload)))
    |> Plug.Conn.put_req_header("content-type", "application/json")
    |> RitmicaWeb.Endpoint.call([])
  end

  defp event(data),
    do: %{"type" => "notification", "event" => "payment.succeeded", "object" => data}

  defp success(attempt, store) do
    %{
      "id" => "pay-#{attempt.id}",
      "status" => "succeeded",
      "test" => true,
      "amount" => YooKassa.amount(attempt.amount_minor, attempt.currency),
      "recipient" => %{"account_id" => store.account_ref},
      "metadata" => %{"ritmica_attempt" => attempt.reference}
    }
  end

  defp staff_book(s, trainer, key, time) do
    {:ok, result} =
      Bookings.book(s.owner.id, s.org.id, key, s.customer.id, [
        selection(s, moment(s, time), trainer)
      ])

    result
  end

  defp update_times(attempt, expires, release) do
    Repo.update!(Ecto.Changeset.change(attempt, expires_at: expires, release_at: release))
  end

  defp move_time(booking) do
    now = DateTime.utc_now()

    Repo.update_all(from(b in Booking, where: b.id == ^booking),
      set: [starts_at: DateTime.add(now, -90, :minute), ends_at: DateTime.add(now, -60, :minute)]
    )
  end
end
