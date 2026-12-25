defmodule Ritmica.CRMTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  import Ecto.Query

  alias Ritmica.{Bookings, Campaigns, CRM, Customers, Notifications}
  alias Ritmica.Campaigns.Recipient
  alias Ritmica.Scheduling.Booking

  defmodule DeliveryAdapter do
    def send(:sms, message) do
      Kernel.send(self(), {:campaign_sent, message})
      {:accepted, "sms-1"}
    end

    def status(:sms, _, "sms-1"), do: :delivered
  end

  test "customer projection keeps contact restrictions and a constant query count across pages" do
    s = studio("crm-projection")
    org = s.org.id
    {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, org, [:crm])
    other = add_branch(s)
    admin = account()
    grant(s.owner, s.org, admin, :admin, [s.branch], view_contacts: false)

    {:ok, _} =
      Customers.create(s.owner.id, org, other.id, %{name: "Client", phone: "+79997654321"})

    page = fn cursor ->
      {{:ok, result}, _, queries} =
        Ritmica.QueryProbe.capture(
          fn ->
            CRM.search_page(admin.id, org, %{"name" => "Client"}, cursor, :name)
          end,
          self()
        )

      assert Enum.all?(result.rows, &(is_nil(&1.phone) and is_nil(&1.contact_email)))
      {Enum.map(result.rows, & &1.id), result.next, length(queries)}
    end

    first = s.customer.id
    assert {[^first], nil, count} = page.(0)

    ids =
      for i <- 1..30 do
        {:ok, customer} =
          Customers.create(s.owner.id, org, s.branch.id, %{
            name: "Client",
            phone: "+79990000#{100 + i}"
          })

        customer.id
      end

    assert {rows, cursor, ^count} = page.(0)
    assert rows == Enum.take([first | ids], 30)
    assert cursor == List.last(rows)
    last = List.last(ids)
    assert {[^last], nil, ^count} = page.(cursor)

    assert {:error, :forbidden} =
             Customers.search(admin.id, org, s.branch.id, {:phone, s.customer.phone})
  end

  test "organization-scoped audience, withdrawn consent and recipient restart" do
    previous = Application.get_env(:ritmica, :notification_adapter)
    Application.put_env(:ritmica, :notification_adapter, DeliveryAdapter)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :notification_adapter, previous),
        else: Application.delete_env(:ritmica, :notification_adapter)
    end)

    a = studio("crm-a")
    b = studio("crm-b")

    assert {:error, :block_disabled} = CRM.search(a.owner.id, a.org.id, %{})

    for s <- [a, b],
        do: {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:crm])

    accepted = a.customer.id

    {:ok, blocked} =
      Customers.create(a.owner.id, a.org.id, a.branch.id, %{
        name: "Consultation",
        phone: "+79991234500"
      })

    for literal <- ["%", "_", "\\"] do
      assert {:ok, []} = CRM.search(a.owner.id, a.org.id, %{"name" => literal})
    end

    criteria = %{"stage" => "new"}
    {:ok, seg_a} = CRM.save_segment(a.owner.id, a.org.id, "New", criteria)
    {:ok, seg_b} = CRM.save_segment(b.owner.id, b.org.id, "New", criteria)
    assert {:ok, audience_a} = CRM.segment_members(a.owner.id, a.org.id, seg_a.id)
    assert {:ok, audience_b} = CRM.segment_members(b.owner.id, b.org.id, seg_b.id)
    assert Enum.map(audience_a, & &1.id) == [accepted, blocked.id]
    assert Enum.map(audience_b, & &1.id) == [b.customer.id]
    assert {:error, :not_found} = CRM.segment_members(a.owner.id, a.org.id, seg_b.id)

    assert {:ok, %{rows: [%{id: ^accepted}], next: ^accepted}} =
             CRM.segment_members(a.owner.id, a.org.id, seg_a.id, 1, 0)

    assert {:ok, %{rows: [%{id: id}], next: nil}} =
             CRM.segment_members(a.owner.id, a.org.id, seg_a.id, 1, accepted)

    assert id == blocked.id

    assert {:error, :invalid_filters} =
             CRM.segment_members(a.owner.id, a.org.id, seg_a.id, 101, 0)

    {:ok, category} = CRM.save_category(a.owner.id, a.org.id, "Trial")

    assert {:ok, ^accepted} =
             CRM.classify(a.owner.id, a.org.id, accepted, category.id, "contacted")

    assert {:ok, [%{id: ^accepted}]} =
             CRM.search(a.owner.id, a.org.id, %{"category_id" => category.id, "name" => "lien"})

    assert {:ok, ^accepted} = CRM.classify(a.owner.id, a.org.id, accepted, category.id, "new")

    for id <- [accepted, blocked.id] do
      assert {:ok, _} =
               Customers.record_consent(a.owner.id, a.org.id, id, %{
                 purpose: "marketing",
                 policy_version: "1",
                 granted: true
               })
    end

    assert {:error, :channel_disabled} =
             Campaigns.start(a.owner.id, a.org.id, "welcome", seg_a.id, :sms, "Welcome")

    assert {:ok, _} = Notifications.configure(a.owner.id, a.org.id, :campaign, :sms, true)
    assert {:ok, id} = Campaigns.start(a.owner.id, a.org.id, "welcome", seg_a.id, :sms, "Welcome")

    assert {:ok, ^id} =
             Campaigns.start(a.owner.id, a.org.id, "welcome", seg_a.id, :sms, "Welcome")

    assert {:ok, _} =
             Customers.record_consent(a.owner.id, a.org.id, blocked.id, %{
               purpose: "marketing",
               policy_version: "1",
               granted: false
             })

    assert {:ok, _} = CRM.save_segment(a.owner.id, a.org.id, "New", %{"stage" => "lost"})

    [active, excluded] = Repo.all(from(r in Recipient, order_by: r.customer_id))
    assert {:snooze, 60} = Campaigns.process(a.org.id, active.id)
    assert_received {:campaign_sent, %{event: :campaign, phone: "+79991234567"}}
    assert {:ok, 2} = Campaigns.resume(a.owner.id, a.org.id, id)
    assert :ok = Campaigns.process(a.org.id, active.id)
    assert :ok = Campaigns.process(a.org.id, excluded.id)
    assert :ok = Campaigns.process(a.org.id, active.id)
    refute_received {:campaign_sent, _}
    assert {:ok, 0} = Campaigns.resume(a.owner.id, a.org.id, id)

    assert {:ok, [%{status: :delivered}, %{status: :skipped}]} =
             Campaigns.results(a.owner.id, a.org.id, id)

    assert {:ok, %{rows: [%{status: :delivered}], next: nil}} =
             Campaigns.results(a.owner.id, a.org.id, id, :delivered, 10, 0)
  end

  test "customer filters use local visit dates, cash after refunds and the exact pass expiry" do
    s = studio("crm-filter")

    {:ok, _} =
      Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [
        :crm,
        :payments,
        :passes_and_gift_cards
      ])

    performer = performer(s)
    shift(s, performer)

    {:ok, [id]} =
      Bookings.book(s.owner.id, s.org.id, "book", s.customer.id, [
        selection(s, moment(s, ~T[10:00:00]), performer)
      ])

    {:ok, _} = Ritmica.Payments.charge(s.owner.id, s.org.id, "cash", [id], :cash)
    booking = Repo.get!(Booking, id)
    Repo.update!(Ecto.Changeset.change(booking, attendance: :arrived))
    search = fn filters -> CRM.search(s.owner.id, s.org.id, filters) end

    filters = %{
      "last_visit_from" => Date.to_iso8601(s.day),
      "last_visit_until" => Date.to_iso8601(s.day),
      "turnover" => %{"currency" => "RUB", "min_minor" => 150_000, "max_minor" => 150_000},
      "pass_status" => "never"
    }

    assert {:ok, id} = CRM.set_tags(s.owner.id, s.org.id, s.customer.id, ["постоянный"])
    assert {:ok, ["постоянный"]} = CRM.tags(s.owner.id, s.org.id, id)
    assert {:ok, [%{id: ^id}]} = search.(Map.put(filters, "tag", "постоянный"))
    assert {:ok, ^id} = CRM.set_tags(s.owner.id, s.org.id, id, [])
    assert {:ok, []} = search.(%{"tag" => "постоянный"})
    assert {:ok, [_]} = search.(filters)

    assert {:ok, []} =
             search.(Map.put(filters, "last_visit_until", Date.to_iso8601(Date.add(s.day, -1))))

    assert {:ok, %{total: 1, examples: [%{id: ^id}]}} =
             CRM.preview_segment(s.owner.id, s.org.id, filters)

    for {boundary, offset} <- [{"last_visit_from", 1}, {"last_visit_until", -1}] do
      outside = Map.put(filters, boundary, Date.to_iso8601(Date.add(s.day, offset)))

      assert {:ok, %{total: 0, examples: []}} =
               CRM.preview_segment(s.owner.id, s.org.id, outside)
    end

    assert {:ok, []} = search.(%{"marketing_consent" => true})
    expires = DateTime.add(DateTime.utc_now(), 60, :second)

    {:ok, _} =
      Ritmica.Passes.issue(s.owner.id, s.org.id, "pass", s.customer.id, %{
        visits: 2,
        expires_at: expires
      })

    assert {:ok, [_]} = search.(%{"pass_status" => "active"})
    assert {:ok, []} = search.(filters)

    base = from(c in Ritmica.Customers.Customer, as: :audience, where: c.id == ^s.customer.id)

    for {offset, state} <- [{-1, "active"}, {0, "ended"}, {1, "ended"}] do
      assert Repo.exists?(
               Ritmica.CRM.AudienceFilters.pass_filter(
                 base,
                 state,
                 DateTime.add(expires, offset, :microsecond)
               )
             )
    end
  end

  test "discount priority and compatibility, immutable snapshots and idempotent bonus" do
    s = studio("loyalty")
    {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:crm])
    p = performer(s)
    shift(s, p)
    ids = [s.owner.id, s.org.id, s.customer.id, s.service.id]
    assert {:ok, first} = apply(CRM, :set_discount, ids ++ ["first", 10, 30, true])
    assert {:ok, _} = apply(CRM, :set_discount, ids ++ ["exclusive", 50, 20, false])
    assert {:ok, _} = apply(CRM, :set_discount, ids ++ ["second", 20, 10, true])

    request = selection(s, moment(s, ~T[09:00:00]), p)

    assert {:ok, [id]} =
             Bookings.book(s.owner.id, s.org.id, "discounted", s.customer.id, [request])

    booking = Repo.get!(Booking, id)
    assert booking.price_minor == 108_000
    assert %{"discount" => %{"base_minor" => 150_000, "rules" => [a, b]}} = booking.terms
    assert a["id"] == first.id
    assert a["revision"] == 1
    assert b["name"] == "second"

    assert {:ok, _} = apply(CRM, :set_discount, ids ++ ["exclusive", 50, 100, false])

    assert {:ok, [new_id]} =
             Bookings.book(s.owner.id, s.org.id, "exclusive", s.customer.id, [
               selection(s, moment(s, ~T[11:00:00]), p)
             ])

    assert Repo.get!(Booking, new_id).price_minor == 75_000
    assert Repo.get!(Booking, id).terms == booking.terms

    assert {:ok, [moved]} =
             Bookings.reschedule(
               s.owner.id,
               s.org.id,
               "move-loyal",
               id,
               selection(s, moment(s, ~T[13:00:00]), p)
             )

    assert Repo.get!(Booking, moved).price_minor == 108_000

    assert {:error, :visit_not_completed} = CRM.award(s.owner.id, s.org.id, moved, 100, "Visit")

    Repo.update_all(from(b in Booking, where: b.id == ^moved),
      set: [
        starts_at: DateTime.add(DateTime.utc_now(), -3600),
        ends_at: DateTime.add(DateTime.utc_now(), -1800)
      ]
    )

    assert {:ok, _} = Bookings.complete(s.owner.id, s.org.id, "complete-loyal", moved, "visited")
    assert {:ok, entry} = CRM.award(s.owner.id, s.org.id, moved, 100, "Visit")
    assert {:ok, ^entry} = CRM.award(s.owner.id, s.org.id, moved, 100, "Visit")

    assert {:ok, %{balance: 100, entries: [^entry]}} =
             CRM.bonus_balance(s.owner.id, s.org.id, s.customer.id)

    {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [])
    assert {:error, :block_disabled} = CRM.bonus_balance(s.owner.id, s.org.id, s.customer.id)

    assert {:ok, [regular]} =
             Bookings.book(s.owner.id, s.org.id, "crm-disabled", s.customer.id, [
               selection(s, moment(s, ~T[15:00:00]), p)
             ])

    assert Repo.get!(Booking, regular).price_minor == 150_000
    assert Repo.get!(Booking, moved).price_minor == 108_000
  end
end
