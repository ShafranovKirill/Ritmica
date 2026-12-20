defmodule Ritmica.ChannelsTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo
  import Phoenix.ConnTest
  import Plug.Conn
  import Ecto.Query
  import Ritmica.SchedulingFixtures

  alias Ritmica.{
    Bookings,
    CalendarFeed,
    Catalog,
    ClientLogin,
    Customers,
    Identity,
    Notifications,
    Organizations,
    Publication,
    PublicBooking,
    Scheduling,
    SlotPost,
    Waitlist
  }

  alias Ritmica.ClientLogin.{Attempt, Flow}
  alias Ritmica.Customers.{Consent, Customer}
  alias Ritmica.Notifications.{Delivery, Worker}
  alias Ritmica.Scheduling.{Booking, Journal, Occupancy}

  @endpoint RitmicaWeb.Endpoint
  @origin "https://site.example"
  @phone "+79991234568"

  defmodule LoginAdapter do
    @behaviour Ritmica.ClientLogin.Providers

    @impl true
    def start(:call, _, _state, phone, _) do
      {:ok, %{"id" => "ref:" <> phone}, %{action: "call", numbers: ["+78001234567"]}}
    end

    def start(:sms, _, state, _, code) do
      send(self(), {:code, state, code})
      {:ok, %{"id" => "sms-1"}, %{action: "enter_code"}}
    end

    def start(provider, _, state, _, _) do
      {:ok, %{"state" => state},
       %{authorization_url: "https://login.example/" <> Atom.to_string(provider)}}
    end

    @impl true
    def verify(:call, _, %{"id" => "ref:" <> _}, _), do: {:ok, :confirmed}

    def verify(provider, _, %{"state" => state}, %{"code" => "fixture", "state" => state}) do
      {:ok,
       %{
         subject: Atom.to_string(provider) <> "-fixture",
         name: "External user",
         verified_phone: nil
       }}
    end

    def verify(_, _, _, _), do: {:error, :invalid_proof}
  end

  defmodule DeliveryAdapter do
    @behaviour Ritmica.Notifications

    @impl true
    def send(:push, _), do: :unavailable

    def send(:sms, message) do
      if pid = Process.get(:stop_before_send) do
        Kernel.send(pid, {:stopped_before_send, message.event})
        exit(:stopped_before_send)
      end

      Kernel.send(self(), {:delivery, message})

      case Process.get(:delivery_result, :delivered) do
        :delivered ->
          {:delivered, "message-1"}

        :accepted ->
          {:accepted, "message-1"}

        :uncertain ->
          {:unknown, "message-1"}

        :lost_response ->
          Kernel.send(self(), {:provider_accepted, "message-1"})
          exit(:lost_response)

        :unknown ->
          {:unknown, nil}
      end
    end

    @impl true
    def status(:sms, _, "message-1"), do: :delivered
  end

  setup do
    old_login = Application.get_env(:ritmica, :client_login_adapter)
    old_delivery = Application.get_env(:ritmica, :notification_adapter)
    Application.put_env(:ritmica, :client_login_adapter, LoginAdapter)
    Application.put_env(:ritmica, :notification_adapter, DeliveryAdapter)

    on_exit(fn ->
      restore_env(:client_login_adapter, old_login)
      restore_env(:notification_adapter, old_delivery)
    end)

    :ok
  end

  test "versioned form isolates subdomains, validates embedding and rolls back at the same URL" do
    main = studio("main-studio")
    other = studio("other-studio")
    trainer = performer(main)
    secondary = performer(other, "Secondary")
    public!(main)
    public!(other)

    assert {:ok, _} =
             Publication.save_draft(main.operator.id, main.org.id, %{"origins" => [@origin]})

    assert {:ok, %{content: %{"origins" => [@origin]}}} =
             Publication.preview(main.owner.id, main.org.id)

    assert {:error, :forbidden} = Publication.preview(other.owner.id, main.org.id)
    assert response(get(site("main-studio.ritmica.local"), "/form"), 404)

    assert {:ok, first} = Ritmica.TestFixtures.publish_site(main.operator, main.owner, main.org)
    publish(other)
    first_id = first.version
    first_url = first.url

    main_form = get(site("main-studio.ritmica.local"), "/form") |> json_response(200)
    other_form = get(site("other-studio.ritmica.local"), "/form") |> json_response(200)
    assert get_in(main_form, ["data", "catalog", "slug"]) == "main-studio"
    assert get_in(other_form, ["data", "catalog", "slug"]) == "other-studio"
    assert [%{"performer" => %{"id" => id}}] = get_in(main_form, ["data", "catalog", "offerings"])
    assert id == trainer.id

    assert response(get(site("main-studio.ritmica.local"), "/public/other-studio/form"), 404)

    assert response(
             get(site("main-studio.ritmica.local"), "/form?performer_id=#{secondary.id}"),
             422
           )

    embedded = site("main-studio.ritmica.local") |> put_req_header("origin", @origin)
    embedded = get(embedded, "/form?mode=inline")
    assert get_in(json_response(embedded, 200), ["data", "version"]) == first_id
    assert get_resp_header(embedded, "access-control-allow-origin") == [@origin]

    assert get_resp_header(embedded, "content-security-policy") == [
             "frame-ancestors 'self' " <> @origin
           ]

    external = site("main-studio.ritmica.local") |> put_req_header("origin", @origin <> ".evil")
    assert response(get(external, "/form?mode=modal"), 403)

    assert {:ok, _} =
             Publication.save_draft(main.owner.id, main.org.id, %{
               "theme" => %{"accent" => "#f09"}
             })

    assert {:ok, %{content: %{"theme" => %{}}}} = Publication.form(main.org.slug, "page", nil)
    assert {:ok, second} = Ritmica.TestFixtures.publish_site(main.operator, main.owner, main.org)
    assert second.url == first_url and second.version != first_id

    assert {:ok, %{version: ^first_id, url: ^first_url}} =
             Publication.rollback(main.operator.id, main.org.id, first_id)

    assert {:ok, %{content: %{"theme" => %{}}}} = Publication.form(main.org.slug, "page", nil)
    assert {:error, :not_found} = Publication.rollback(other.operator.id, other.org.id, first_id)
  end

  test "OAuth callback requires a separately launched browser, is one-time, and VK manual phone never claims an existing card" do
    s = studio("vk-studio")
    trainer = performer(s)
    shift(s, trainer)
    public!(s)
    publish(s, %{"contact_required" => true, "origins" => [@origin]})
    starts = moment(s, ~T[10:00:00])
    attrs = request(s, trainer, starts)

    assert {:error, :contact_required} =
             Bookings.public_book(s.org.slug, "bypass", %{name: "Guest", phone: @phone}, [
               selection(s, starts, trainer)
             ])

    assert {:error, :invalid_return} =
             ClientLogin.begin(s.org.slug, %{"return_to" => @origin <> ".evil"})

    assert {:ok, flow} =
             ClientLogin.begin(s.org.slug, %{
               "return_to" => @origin <> "/schedule",
               "selection" => %{"performer_id" => trainer.id}
             })

    assert {:ok, %{launch_url: launch, state: state}} =
             ClientLogin.start(s.org.slug, flow.token, :vk, %{})

    callback = "/client-login/vk?" <> URI.encode_query(%{state: state, code: "fixture"})
    assert response(get(site("ritmica.local"), callback), 404)
    launch = get(site("ritmica.local"), URI.parse(launch).path)
    assert redirected_to(launch) == "https://login.example/vk"
    assert [cookie] = Map.keys(launch.resp_cookies)
    assert launch.resp_cookies[cookie].http_only
    assert launch.resp_cookies[cookie].secure
    assert response(get(site("ritmica.local"), launch.request_path), 404)

    wrong = site("ritmica.local") |> put_req_cookie(cookie, flow.token)
    assert response(get(wrong, callback), 404)
    browser = site("ritmica.local") |> put_req_cookie(cookie, launch.resp_cookies[cookie].value)
    completed = get(browser, callback)
    assert redirected_to(completed) == @origin <> "/schedule"
    assert_private(completed)
    replay = get(browser, callback)
    assert response(replay, 404)
    assert_private(replay)

    assert {:ok, %{contact_verified: false, selection: %{"performer_id" => id}}} =
             ClientLogin.status(s.org.slug, flow.token)

    assert id == trainer.id
    assert {:ok, []} = PublicBooking.history(s.org.slug, flow.token)

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "preexisting", s.customer.id, [
               selection(s, moment(s, ~T[13:00:00]), trainer)
             ])

    assert {:ok, []} = PublicBooking.history(s.org.slug, flow.token)

    assert {:ok, [booked]} = PublicBooking.book(s.org.slug, flow.token, "vk-book", attrs)
    visit = Repo.get!(Booking, booked)
    refute visit.customer_id == s.customer.id

    assert %Customer{phone_source: :manual, phone: @phone} =
             Repo.get!(Customer, visit.customer_id)

    other_phone = "+79992344321"
    assert {:ok, other} = ClientLogin.begin(s.org.slug, %{})

    assert {:ok, call} =
             ClientLogin.start(s.org.slug, other.token, :call, %{"phone" => other_phone})

    assert {:ok, %{contact_verified: true}} =
             ClientLogin.verify(s.org.slug, other.token, :call, call.state, %{})

    other_attrs =
      s
      |> request(trainer, moment(s, ~T[12:00:00]))
      |> Map.put("phone", other_phone)

    assert {:ok, [other_visit]} =
             PublicBooking.book(s.org.slug, other.token, "call-book", other_attrs)

    path = Publication.permanent_path(s.org.slug) <> "/bookings"

    for {token, visit} <- [{flow.token, booked}, {other.token, other_visit}] do
      history =
        site("ritmica.local")
        |> put_req_header("authorization", "Bearer " <> token)
        |> get(path)

      assert %{"data" => [%{"id" => ^visit}]} = json_response(history, 200)
      assert_private(history)
    end

    forbidden =
      site("ritmica.local")
      |> put_req_header("authorization", "Bearer " <> other.token)
      |> put_req_header("idempotency-key", "cancel-other")
      |> post(path <> "/#{booked}/cancel", %{"reason" => "wrong client"})

    assert %{"error" => "not_found"} = json_response(forbidden, 404)
    assert_private(forbidden)
    assert Repo.reload!(visit).status == :confirmed
  end

  test "Telegram without verified phone requires fallback, old call attempt closes, retries and expiry are enforced" do
    s = studio("telegram-studio")
    trainer = performer(s)
    shift(s, trainer)
    public!(s)
    publish(s, %{"telegram" => true, "contact_required" => true})
    phone = "+79996543210"
    {:ok, flow} = ClientLogin.begin(s.org.slug, %{})
    {:ok, other} = ClientLogin.begin(s.org.slug, %{})
    {:ok, social} = ClientLogin.start(s.org.slug, flow.token, :telegram, %{})

    assert {:error, :not_found} =
             ClientLogin.verify(s.org.slug, other.token, :telegram, social.state, %{
               "state" => social.state,
               "code" => "fixture"
             })

    assert {:ok, %{authenticated: true, contact_verified: false}} =
             ClientLogin.verify(s.org.slug, flow.token, :telegram, social.state, %{
               "state" => social.state,
               "code" => "fixture"
             })

    starts = moment(s, ~T[10:00:00])
    attrs = request(s, trainer, starts)

    assert {:error, :contact_required} =
             PublicBooking.book(s.org.slug, flow.token, "telegram-book", attrs)

    assert {:ok, call} = ClientLogin.start(s.org.slug, flow.token, :call, %{"phone" => phone})
    assert {:ok, sms} = ClientLogin.start(s.org.slug, flow.token, :sms, %{"phone" => phone})
    assert_receive {:code, state, code}
    assert state == sms.state

    assert {:error, :attempt_closed} =
             ClientLogin.verify(s.org.slug, flow.token, :call, call.state, %{})

    assert {:error, :invalid_code} =
             ClientLogin.verify(s.org.slug, flow.token, :sms, sms.state, %{"code" => "xxxxxx"})

    assert {:ok, %{contact_verified: true}} =
             ClientLogin.verify(s.org.slug, flow.token, :sms, sms.state, %{"code" => code})

    assert {:error, :attempt_closed} =
             ClientLogin.verify(s.org.slug, flow.token, :sms, sms.state, %{"code" => code})

    assert {:ok, [staff_id]} =
             Bookings.book(s.owner.id, s.org.id, "staff-wins", s.customer.id, [
               selection(s, starts, trainer)
             ])

    assert {:error, {:unavailable, [_]}} =
             PublicBooking.book(s.org.slug, flow.token, "telegram-book", attrs)

    assert Repo.aggregate(Booking, :count) == 1
    assert Repo.get!(Booking, staff_id).status == :confirmed

    {:ok, expired} = ClientLogin.start(s.org.slug, other.token, :call, %{"phone" => phone})

    Repo.update_all(from(a in Attempt, where: a.state == ^expired.state),
      set: [expires_at: DateTime.add(DateTime.utc_now(), -1)]
    )

    expired_response =
      site("ritmica.local")
      |> put_req_header("authorization", "Bearer " <> other.token)
      |> post(Publication.permanent_path(s.org.slug) <> "/login/call/verify", %{
        "state" => expired.state
      })

    assert %{"error" => "expired"} = json_response(expired_response, 410)
    assert_private(expired_response)

    assert {:ok, last} = ClientLogin.start(s.org.slug, other.token, :sms, %{"phone" => phone})

    for _ <- 1..4 do
      assert {:error, :invalid_code} =
               ClientLogin.verify(s.org.slug, other.token, :sms, last.state, %{})
    end

    assert {:error, :attempt_limit} =
             ClientLogin.verify(s.org.slug, other.token, :sms, last.state, %{})

    assert {:error, :rate_limited} =
             ClientLogin.start(s.org.slug, other.token, :sms, %{"phone" => phone})

    Repo.update_all(from(f in Flow, where: f.organization_id == ^s.org.id),
      set: [expires_at: DateTime.add(DateTime.utc_now(), -1)]
    )

    assert {:error, :expired} = ClientLogin.status(s.org.slug, other.token)
  end

  test "guest books over HTTP, gives versioned consent, and notification plus journal agree" do
    s = studio("guest-studio")
    trainer = performer(s)
    shift(s, trainer)
    public!(s)

    publish(s, %{"consents" => [%{"purpose" => "booking", "version" => "v1", "required" => true}]})

    assert {:ok, _} = Notifications.configure(s.owner.id, s.org.id, :confirmed, :sms, true)
    starts = moment(s, ~T[11:00:00])
    attrs = request(s, trainer, starts)
    path = "/public/guest-studio/form/bookings"

    http = fn attrs ->
      site("ritmica.local") |> put_req_header("idempotency-key", "http-book") |> post(path, attrs)
    end

    assert %{"error" => "consent_required"} = json_response(http.(attrs), 422)
    attrs = Map.put(attrs, "consents", %{"booking" => true})
    assert %{"data" => [id]} = json_response(http.(attrs), 200)
    assert %{"data" => [^id]} = json_response(http.(attrs), 200)
    consent = Repo.one!(Consent)
    assert consent.policy_version == "v1" and consent.granted and is_nil(consent.actor_id)

    assert {:ok, [%{booking: %{id: ^id}}]} =
             Journal.list(s.owner.id, s.org.id, s.branch.id, s.day, :day)

    assert [job] = all_enqueued(worker: Worker)
    assert :ok = Worker.perform(job)
    assert_receive {:delivery, %{event: :confirmed, starts_at: time, phone: @phone}}
    assert DateTime.compare(time, starts) == :eq
    assert :ok = Worker.perform(job)
    refute_receive {:delivery, _}, 20
    assert Repo.one!(Delivery).status == :delivered
  end

  test "calendar keeps UID across two transfers and reflects cancellation, scope and revocation" do
    s = studio("calendar-studio")
    Ritmica.SchedulingFixtures.shared_space!(s, 6)
    trainer = performer(s)
    outsider = performer(s, "Other")
    shift(s, trainer)
    shift(s, outsider)
    employee = account("Trainer login")
    grant(s.owner, s.org, employee, :performer, [s.branch])

    assert {:ok, _} =
             Catalog.link_performer_account(s.owner.id, s.org.id, trainer.id, employee.id)

    at = fn time, p -> selection(s, moment(s, time), p) end

    assert {:ok, [first]} =
             Bookings.book(s.owner.id, s.org.id, "cal1", s.customer.id, [
               at.(~T[10:00:00], trainer)
             ])

    assert {:ok, [private]} =
             Bookings.book(s.owner.id, s.org.id, "cal2", s.customer.id, [
               at.(~T[10:00:00], outsider)
             ])

    assert {:ok, url} = CalendarFeed.issue(employee.id, s.org.id)
    path = URI.parse(url).path
    assert content = response(get(site("ritmica.local"), path), 200)
    assert content =~ "UID:booking-#{first}@ritmica"
    refute content =~ "UID:booking-#{private}@ritmica"
    refute content =~ s.customer.phone
    refute content =~ s.customer.name

    assert {:ok, [next]} =
             Bookings.reschedule(
               s.owner.id,
               s.org.id,
               "cal-next",
               first,
               at.(~T[12:00:00], trainer)
             )

    assert {:ok, [last]} =
             Bookings.reschedule(
               s.owner.id,
               s.org.id,
               "cal-last",
               next,
               at.(~T[14:00:00], trainer)
             )

    again = response(get(site("ritmica.local"), path), 200)
    assert again =~ "UID:booking-#{first}@ritmica"
    assert again =~ "SEQUENCE:2"
    assert again =~ Calendar.strftime(moment(s, ~T[14:00:00]), "%Y%m%dT%H%M%SZ")
    assert length(:binary.matches(again, "BEGIN:VEVENT")) == 1

    assert {:ok, [^last]} =
             Bookings.cancel(s.owner.id, s.org.id, "cal-cancel", last, "Client request")

    refute response(get(site("ritmica.local"), path), 200) =~ "BEGIN:VEVENT"
    assert {:ok, _} = CalendarFeed.revoke(employee.id, s.org.id)
    assert response(get(site("ritmica.local"), path), 404)
    assert {:ok, refreshed} = CalendarFeed.issue(employee.id, s.org.id)
    assert {:ok, _} = Identity.revoke_member(s.owner.id, s.org.id, employee.id)
    assert response(get(site("ritmica.local"), URI.parse(refreshed).path), 404)
  end

  test "rescheduling suppresses both kinds of old reminder and group cancellation has one outcome per participant" do
    s = studio("notice-studio")
    trainer = performer(s)
    shift(s, trainer)
    public!(s)
    publish(s)

    for event <- [:confirmed, :reminder, :rescheduled, :cancelled] do
      assert {:ok, _} = Notifications.configure(s.owner.id, s.org.id, event, :sms, true)
    end

    at = fn time -> selection(s, moment(s, time), trainer) end

    assert {:ok, [first]} =
             Bookings.book(s.owner.id, s.org.id, "notice1", s.customer.id, [at.(~T[10:00:00])])

    assert {:ok, [next]} =
             Bookings.reschedule(s.owner.id, s.org.id, "notice2", first, at.(~T[11:30:00]))

    assert {:ok, [last]} =
             Bookings.reschedule(s.owner.id, s.org.id, "notice3", next, at.(~T[13:00:00]))

    assert {:ok, [^last]} =
             Bookings.cancel(s.owner.id, s.org.id, "notice4", last, "Client request")

    [session] = series(s, trainer, [moment(s, ~T[15:00:00])]).sessions
    preselection = %{"session_id" => session.id}

    assert {:ok, %{preselection: ^preselection}} =
             Publication.form(s.org.slug, "page", nil, preselection)

    assert {:error, :invalid_preselection} =
             Publication.form(
               s.org.slug,
               "page",
               nil,
               Map.put(preselection, "performer_id", trainer.id + 1000)
             )

    second = %{name: "Second", phone: "+79993456789"}

    assert {:ok, [p1]} =
             Bookings.book(s.owner.id, s.org.id, "p1", s.customer.id, [
               %{branch_id: s.branch.id, session_id: session.id}
             ])

    assert {:ok, [p2]} =
             Bookings.public_book(s.org.slug, "p2", second, [
               %{branch_id: s.branch.id, session_id: session.id}
             ])

    assert {:error, :strong_confirmation_required} =
             Bookings.cancel_session(s.owner.id, s.org.id, "sess-cancel", session.id, "Closed")

    alias Ritmica.ShiftCancellations

    assert {:ok, preview} =
             ShiftCancellations.preview_session(s.owner.id, s.org.id, session.id, "Closed")

    assert preview.summary["bookings"] == [p1, p2]
    scope = {:bulk_cancel, s.org.id, preview.id, preview.digest}
    hash = :crypto.hash(:sha256, :erlang.term_to_binary({s.owner.id, scope}, [:deterministic]))
    purpose = "confirm:" <> Base.url_encode64(hash, padding: false)
    proof = Phoenix.Token.sign(RitmicaWeb.Endpoint, "workplace operation", {s.owner.id, purpose})

    assert {:ok, %{id: operation_id}} =
             ShiftCancellations.confirm(s.owner.id, s.org.id, preview.id, preview.digest, proof)

    assert {:ok, %{id: ^operation_id}} =
             ShiftCancellations.confirm(s.owner.id, s.org.id, preview.id, preview.digest, proof)

    assert {:ok, _} = ShiftCancellations.process(operation_id)

    assert {:error, {:unavailable, [_]}} =
             Bookings.public_book(s.org.slug, "p3", %{second | phone: "+79993456780"}, [
               %{branch_id: s.branch.id, session_id: session.id}
             ])

    assert Repo.get!(Occupancy, session.occupancy_id).active == false

    assert {:error, :invalid_preselection} =
             Publication.form(s.org.slug, "page", nil, preselection)

    for job <- all_enqueued(worker: Worker), do: assert(:ok = Worker.perform(job))
    original_phone = s.customer.phone
    assert_receive {:delivery, %{event: :cancelled, phone: ^original_phone}}
    assert_receive {:delivery, %{event: :cancelled, phone: ^original_phone}}
    assert_receive {:delivery, %{event: :cancelled, phone: "+79993456789"}}
    refute_receive {:delivery, _}, 20
  end

  test "completing a visit schedules one repeat invitation at the service interval" do
    s = studio("repeat-visit")
    trainer = performer(s)
    shift(s, trainer)

    {:ok, _} =
      Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{reminder_interval: "7d"})

    {:ok, rule} = Notifications.configure(s.owner.id, s.org.id, :repeat_visit, :sms, true)

    {:ok, [id]} =
      Bookings.book(s.owner.id, s.org.id, "book-repeat", s.customer.id, [
        selection(s, moment(s, ~T[10:00:00]), trainer)
      ])

    refute Repo.get_by(Delivery, rule_id: rule.id)
    past = DateTime.utc_now() |> DateTime.add(-2, :hour)
    ending = DateTime.add(past, 30, :minute)

    Repo.update_all(from(b in Booking, where: b.id == ^id),
      set: [starts_at: past, ends_at: ending]
    )

    for _ <- 1..2 do
      assert {:ok, [^id]} =
               Bookings.complete(s.owner.id, s.org.id, "attend-repeat", id, "attended")
    end

    delivery = Repo.get_by!(Delivery, rule_id: rule.id)
    assert delivery.status == :pending
    assert DateTime.compare(delivery.due_at, DateTime.add(ending, 7, :day)) == :eq
    assert_enqueued(worker: Worker, args: %{delivery_id: delivery.id})
  end

  test "delivery uses push availability, keeps uncertain sends separate and reconciles known IDs without resending" do
    s = studio("delivery-studio")
    trainer = performer(s)
    shift(s, trainer)

    for channel <- [:push, :sms] do
      assert {:ok, _} = Notifications.configure(s.owner.id, s.org.id, :confirmed, channel, true)
    end

    for {time, mode} <- [
          {~T[10:00:00], :unknown},
          {~T[12:00:00], :accepted},
          {~T[14:00:00], :uncertain}
        ] do
      Process.put(:delivery_result, mode)
      before = all_enqueued(worker: Worker)

      assert {:ok, [_]} =
               Bookings.book(s.owner.id, s.org.id, Atom.to_string(mode), s.customer.id, [
                 selection(s, moment(s, time), trainer)
               ])

      [push, sms] =
        (all_enqueued(worker: Worker) -- before) |> Enum.sort_by(& &1.args["delivery_id"])

      assert {:snooze, 30} = Worker.perform(sms)
      assert :ok = Worker.perform(push)

      if mode == :unknown do
        assert :ok = Worker.perform(sms)
        assert Repo.get!(Delivery, sms.args["delivery_id"]).status == :unknown
      else
        assert {:snooze, 60} = Worker.perform(sms)

        assert Repo.get!(Delivery, sms.args["delivery_id"]).status ==
                 if(mode == :accepted, do: :accepted, else: :unknown)
      end

      assert_receive {:delivery, _}
      assert :ok = Worker.perform(sms)

      if mode != :unknown,
        do: assert(Repo.get!(Delivery, sms.args["delivery_id"]).status == :delivered)

      refute_receive {:delivery, _}, 20
    end
  end

  test "a lost receipt after provider acceptance cannot trigger a second SMS" do
    s = studio("lost-receipt")
    trainer = performer(s)
    shift(s, trainer)
    assert {:ok, _} = Notifications.configure(s.owner.id, s.org.id, :confirmed, :sms, true)

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "interrupted", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), trainer)
             ])

    assert [job] = all_enqueued(worker: Worker)
    Process.put(:delivery_result, :lost_response)
    assert catch_exit(Worker.perform(job)) == :lost_response
    assert_receive {:delivery, _}
    assert_receive {:provider_accepted, "message-1"}
    delivery = Repo.get!(Delivery, job.args["delivery_id"])
    assert delivery.status == :sending

    Repo.update!(
      Ecto.Changeset.change(delivery, updated_at: DateTime.add(DateTime.utc_now(), -31))
    )

    Process.delete(:delivery_result)
    assert :ok = Worker.perform(job)
    assert :ok = Worker.perform(job)
    assert %{status: :unknown, provider_id: nil} = Repo.reload!(delivery)
    refute_received {:delivery, _}
  end

  test "notification interrupted after claim recovers without a duplicate send" do
    s = studio("interrupted-notification")
    trainer = performer(s)
    shift(s, trainer)
    assert {:ok, _} = Notifications.configure(s.owner.id, s.org.id, :confirmed, :sms, true)

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "interrupted", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), trainer)
             ])

    assert [job] = all_enqueued(worker: Worker)
    assert %{failure: 1} = interrupt_before_send(:confirmed)
    assert %{attempt: 1, state: "retryable"} = Repo.reload!(job)
    delivery = Repo.get!(Delivery, job.args["delivery_id"])
    assert delivery.status == :sending

    assert %{snoozed: 1} = Oban.drain_queue(queue: :notifications, with_scheduled: true)
    assert %{state: "scheduled"} = Repo.reload!(job)

    Repo.update!(
      Ecto.Changeset.change(delivery, updated_at: DateTime.add(DateTime.utc_now(), -31))
    )

    assert %{success: 1} = Oban.drain_queue(queue: :notifications, with_scheduled: true)
    assert %{state: "completed"} = Repo.reload!(job)
    assert %{status: :unknown, provider_id: nil} = Repo.reload!(delivery)
    refute_enqueued(worker: Worker)
    refute_received {:delivery, _}
  end

  test "waitlist worker interrupted after claim keeps one invitation and does not send again" do
    s = studio("interrupted-waitlist")
    trainer = performer(s)
    shift(s, trainer)
    public!(s)
    publish(s)

    previous = Application.get_env(:ritmica, :channel_providers)

    Application.put_env(:ritmica, :channel_providers, %{
      s.org.id => %{sms: %{login: "fixture", api_key: "fixture", sign: "test"}}
    })

    on_exit(fn -> restore_env(:channel_providers, previous) end)

    assert {:ok, entry} =
             Waitlist.add(s.owner.id, s.org.id, %{
               branch_id: s.branch.id,
               service_id: s.service.id,
               customer_id: s.customer.id,
               from_date: s.day,
               to_date: s.day
             })

    assert {:ok, invitation_id} =
             Waitlist.invite_sms(
               s.owner.id,
               s.org.id,
               entry.id,
               trainer.id,
               moment(s, ~T[10:00:00])
             )

    assert [job] = all_enqueued(worker: Waitlist.SMSWorker)
    assert %{discard: 1} = interrupt_before_send(:waitlist)
    assert %{attempt: 1, state: "discarded"} = Repo.reload!(job)

    assert %{delivery_status: "unknown", provider_id: nil} =
             Repo.get!(Waitlist.Invitation, invitation_id)

    assert :ok = Waitlist.SMSWorker.perform(%{job | attempt: 2})

    assert {:ok, ^invitation_id} =
             Waitlist.invite_sms(
               s.owner.id,
               s.org.id,
               entry.id,
               trainer.id,
               moment(s, ~T[10:00:00])
             )

    assert [%Waitlist.Invitation{id: ^invitation_id, delivery_status: "unknown"}] =
             Repo.all(Waitlist.Invitation)

    refute_enqueued(worker: Waitlist.SMSWorker)
    assert %{state: "discarded"} = Repo.reload!(job)
    refute_received {:delivery, _}
  end

  defp interrupt_before_send(event) do
    probe = self()

    {pid, monitor} =
      spawn_monitor(fn ->
        Process.put(:stop_before_send, probe)

        send(
          probe,
          {:interrupted_queue_result,
           Oban.drain_queue(queue: :notifications, with_scheduled: true)}
        )
      end)

    assert_receive {:stopped_before_send, ^event}
    assert_receive {:interrupted_queue_result, result}
    assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}
    result
  end

  test "staff can export slots without a public link and invite two queue entries without holding time" do
    s = studio("queue-studio")
    trainer = performer(s)
    shift(s, trainer)
    public!(s)
    publish(s)
    starts = moment(s, ~T[10:00:00])
    staff_selection = selection(s, starts, trainer)
    assert {:ok, image} = SlotPost.create(s.owner.id, s.org.id, [staff_selection])
    assert image.image =~ "<svg" and image.text =~ image.booking_url

    other = studio("wrong-queue-studio")
    params = %{branch_id: s.branch.id, service_id: s.service.id, from_date: s.day, to_date: s.day}

    assert {:error, :not_found} =
             Waitlist.add(s.owner.id, s.org.id, Map.put(params, :customer_id, other.customer.id))

    assert {:ok, entry} =
             Waitlist.add(s.owner.id, s.org.id, Map.put(params, :customer_id, s.customer.id))

    assert {:ok, second} =
             Customers.create(s.owner.id, s.org.id, s.branch.id, %{
               name: "Second",
               phone: "+79992222222"
             })

    assert {:ok, second} =
             Waitlist.add(s.owner.id, s.org.id, Map.put(params, :customer_id, second.id))

    assert {:ok, [^entry, ^second]} =
             Waitlist.candidates(
               s.owner.id,
               s.org.id,
               s.branch.id,
               s.service.id,
               trainer.id,
               starts
             )

    for item <- [entry, second] do
      assert {:ok, link} = Waitlist.invite(s.owner.id, s.org.id, item.id, trainer.id, starts)
      url = URI.parse(link)

      assert %{"data" => %{"invitation" => %{"starts_at" => start}}} =
               get(site("ritmica.local"), url.path <> "?" <> url.query) |> json_response(200)

      assert {:ok, time, _} = DateTime.from_iso8601(start)
      assert DateTime.compare(time, starts) == :eq
    end

    assert Repo.aggregate(Booking, :count) == 0
    assert Repo.aggregate(Occupancy, :count) == 0

    assert {:ok, %{slots: [_ | _]}} =
             Scheduling.public_availability(
               s.org.slug,
               s.branch.id,
               s.service.id,
               s.day,
               trainer.id
             )

    assert {:ok, _} = PublicBooking.book(s.org.slug, nil, "invite1", request(s, trainer, starts))

    assert {:error, {:unavailable, [_]}} =
             PublicBooking.book(
               s.org.slug,
               nil,
               "invite2",
               Map.put(request(s, trainer, starts), "phone", "+79991234569")
             )

    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [])

    assert {:ok, offline} =
             SlotPost.create(s.owner.id, s.org.id, [
               selection(s, moment(s, ~T[15:00:00]), trainer)
             ])

    assert offline.booking_url == nil
    refute offline.text =~ "/form"
    refute offline.image =~ "/form"
  end

  test "administrator needs an explicit grant to manage delivery settings" do
    s = studio("permission-studio")
    admin = account("Notification admin")
    grant(s.owner, s.org, admin, :admin, [s.branch])

    assert {:error, :forbidden} =
             Notifications.configure(admin.id, s.org.id, :confirmed, :sms, true)

    assert {:ok, _} =
             Ritmica.Identity.delegate_notifications(s.owner.id, s.org.id, admin.id, true)

    assert {:ok, _} = Notifications.configure(admin.id, s.org.id, :confirmed, :sms, true)

    assert {:ok, _} =
             Ritmica.Identity.delegate_notifications(s.owner.id, s.org.id, admin.id, false)

    assert {:error, :forbidden} = Notifications.list_rules(admin.id, s.org.id)
  end

  defp publish(studio, content \\ %{}) do
    assert {:ok, _} =
             Publication.save_draft(
               studio.operator.id,
               studio.org.id,
               Map.put_new(content, "form_type", nil)
             )

    assert {:ok, _} = Ritmica.TestFixtures.publish_site(studio.operator, studio.owner, studio.org)
  end

  defp request(studio, performer, starts_at) do
    %{
      "name" => "Web guest",
      "phone" => @phone,
      "requests" => [
        %{
          "branch_id" => studio.branch.id,
          "service_id" => studio.service.id,
          "performer_id" => performer.id,
          "starts_at" => DateTime.to_iso8601(starts_at)
        }
      ]
    }
  end

  defp assert_private(conn) do
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert get_resp_header(conn, "referrer-policy") == ["no-referrer"]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
  end

  defp site(host), do: %{build_conn() | host: host, scheme: :https, port: 443}

  defp restore_env(key, nil), do: Application.delete_env(:ritmica, key)
  defp restore_env(key, value), do: Application.put_env(:ritmica, key, value)
end
