defmodule Ritmica.SharedCustomersTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  import Ritmica.TestFixtures
  alias Ritmica.{Bookings, Customers, NetworkRecords, Notes, Organizations, Passes}
  alias Ritmica.Scheduling.Journal

  test "exact choice is read-only until booking, local operations stay separate, network counts one person" do
    s = studio("identity")
    a = s.branch.id
    east = %{s | branch: add_branch(s, "East")}
    b = east.branch.id
    c = add_branch(s, "West").id
    org = s.org.id
    u = s.owner.id
    id = s.customer.id
    trainer = performer(s)
    shift(s, trainer)
    second = performer(east, "East trainer")
    shift(east, second)
    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:payments, :passes_and_gift_cards])
    {:ok, pass} = Passes.issue(u, org, "original", id, %{visits: 3})
    policy = %{partial: true, combine: true, expires_on: nil}
    {:ok, gift} = Ritmica.Certificates.issue(u, org, "old-gift", id, 1000, "RUB", policy)
    {:ok, shared} = Passes.issue(u, org, "allowed", id, %{visits: 2, branch_ids: [a, b]})
    {:ok, _} = Notes.create_customer_note(u, org, id, "Общая заметка", "local-a")

    {:ok, _} =
      Customers.record_contact_consent(u, org, id, %{
        purpose: "marketing",
        policy_version: "1",
        granted: true
      })

    {:ok, [first]} =
      Bookings.book(u, org, "first", id, [selection(s, moment(s, ~T[10:00:00]), trainer)])

    admin = account("East admin")
    grant(s.owner, s.org, admin, :admin, [east.branch], view_contacts: true)
    assert {:error, :not_found} = Customers.get(admin.id, org, id)
    assert {:ok, []} = RitmicaWeb.CustomerPicker.search(admin.id, org, b, "Client")

    assert {:ok, [candidate]} =
             RitmicaWeb.CustomerPicker.search(admin.id, org, b, s.customer.phone)

    refute Map.has_key?(candidate, :stage)
    assert candidate.phone == nil
    search = fn branch -> Customers.search(u, org, branch, {:name, ""}) end
    assert {:ok, %{rows: []}} = search.(b)

    save = fn at ->
      Customers.with_selection(admin.id, org, b, candidate, fn local ->
        Bookings.book(admin.id, org, "east-#{at}", local, [
          selection(east, moment(east, at), second)
        ])
      end)
    end

    assert {:error, _} = save.(~T[01:00:00])
    assert {:ok, %{rows: []}} = search.(b)
    assert {:ok, [visit]} = save.(~T[10:00:00])
    assert {:ok, [^visit]} = save.(~T[10:00:00])
    assert {:ok, %{rows: [local]}} = search.(b)
    assert local.person_id == id and local.branch_id == b
    assert {:ok, %{rows: [_]}} = search.(a)
    assert {:ok, %{rows: []}} = search.(c)
    assert {:ok, [%{body: "Общая заметка"} = note]} = Notes.customer_notes(u, org, local.id)
    assert {:ok, _} = Notes.change(u, org, {:customer, local.id}, note.id, 1, {:edit, "Из Б"})
    assert {:ok, [%{body: "Из Б"}]} = Notes.customer_notes(u, org, id)
    assert {:error, :stale} = Notes.change(u, org, {:customer, id}, note.id, 1, :delete)
    assert {:ok, _} = Notes.change(u, org, {:customer, id}, note.id, 2, :delete)
    assert {:ok, []} = Notes.customer_notes(u, org, local.id)
    assert {:ok, _} = Notes.create_once(u, org, {:pass, pass.id}, "О продлении", "pass-note")
    assert {:ok, %{rows: [%{body: "О продлении"}]}} = Notes.page(u, org, {:pass, pass.id}, nil)
    assert {:ok, %{rows: []}} = Notes.page(u, org, {:certificate, gift.id}, nil)
    assert {:ok, []} = Customers.list_consents(u, org, local.id)
    assert {:ok, [%{id: ^first}]} = Journal.customer_history(u, org, id)
    assert {:ok, [%{id: ^visit}]} = Journal.customer_history(u, org, local.id)
    assert {:error, _} = Passes.apply_to_booking(u, org, "wrong-branch", pass.id, visit)

    assert {:error, :certificate_unavailable} =
             Ritmica.Certificates.redeem(u, org, "wrong-gift", gift.id, visit, 1000)

    assert {:ok, [^visit]} = Passes.apply_to_booking(u, org, "shared-pass", shared.id, visit)

    assert {:ok, %{account_branch_id: ^b}} =
             Ritmica.Certificates.issue(u, org, "new-gift", local.id, 1000, "RUB", policy)

    assert {:ok, _} =
             Customers.update(admin.id, org, local.id, %{
               phone: "+79995554433",
               name: "Shared",
               contact_email: "shared@example.test"
             })

    assert {:ok, %{name: "Shared", phone: "+79995554433", contact_email: "shared@example.test"}} =
             Customers.get(u, org, id)

    for filters <- [%{}, %{"location" => to_string(b)}, %{"customer_phone" => "+79995554433"}] do
      assert {:ok, %{total: 1, rows: [%{id: ^id, branch: "Main, East"}]}} =
               NetworkRecords.list(u, org, :customers, filters)
    end

    assert {:ok, %{total: 0}} =
             NetworkRecords.list(u, org, :customers, %{"location" => to_string(c)})

    assert {:ok, %{total: 2}} =
             NetworkRecords.list(u, org, :customer_history, %{"customer" => to_string(local.id)})

    assert {:ok, %{total: 2}} = NetworkRecords.list(u, org, :records, %{})
    assert {:ok, %{bytes: bytes}} = NetworkRecords.export(u, org, :customers, %{})
    {:ok, book} = XlsxReader.open(bytes, source: :binary)

    assert {:ok, [_, [_, _, "Main, East", "Shared", "+79995554433"]]} =
             XlsxReader.sheet(book, "Ritmica", type_conversion: false)
  end

  test "phone-free records remain distinct and restricted staff cannot probe another branch" do
    s = studio("identity-private")
    b = add_branch(s)
    limited = account()
    grant(s.owner, s.org, limited, :admin, [b], view_contacts: false)

    assert {:error, :forbidden} =
             Customers.candidates(limited.id, s.org.id, b.id, {:phone, s.customer.phone})

    for _ <- 1..2 do
      assert {:ok, %{phone: nil} = client} =
               Customers.create(s.owner.id, s.org.id, b.id, %{name: "No number"})

      assert {:ok, %{total: 0}} =
               NetworkRecords.list(s.owner.id, s.org.id, :customer_history, %{
                 "customer" => to_string(client.id)
               })
    end

    assert {:ok, %{total: 3}} = NetworkRecords.list(s.owner.id, s.org.id, :customers, %{})
  end

  test "moderation is opt-in and bounded by the target, role and revision" do
    s = studio("note-rights")
    admin = account()
    grant(s.owner, s.org, admin, :admin, [s.branch])
    org = s.org.id
    target = {:customer, s.customer.id}
    {:ok, note} = Notes.create(s.owner.id, org, target, %{body: "Original"})
    assert {:error, :forbidden} = Notes.change(admin.id, org, target, note.id, 1, :delete)

    assert {:error, :not_found} =
             Notes.change(s.owner.id, org, {:branch, s.branch.id}, note.id, 1, :delete)

    assert {:ok, _} =
             Ritmica.Identity.update_role(
               s.operator.id,
               org,
               :admin,
               %{"manage_notes" => true},
               :any
             )

    assert {:ok, _} = Notes.change(admin.id, org, target, note.id, 1, {:edit, "Updated"})

    assert {:ok, _} =
             Ritmica.Identity.update_role(
               s.operator.id,
               org,
               :admin,
               %{"write_notes" => false, "manage_notes" => true},
               :any
             )

    assert {:error, :forbidden} = Notes.change(admin.id, org, target, note.id, 2, :delete)

    assert {:ok, %{write?: false, rows: [%{body: "Updated"}]}} =
             Notes.page(admin.id, org, target, nil)
  end

  test "entry commands recheck contact rights after selection" do
    s = studio("recheck-entry")
    branch = add_branch(s, "East")
    admin = account("East manager")
    member = grant(s.owner, s.org, admin, :admin, [branch], view_contacts: true)

    assert {:ok, [candidate]} =
             RitmicaWeb.CustomerPicker.search(admin.id, s.org.id, branch.id, s.customer.phone)

    Repo.update!(Ecto.Changeset.change(member, view_contacts: false))
    ctx = %{actor: admin.id, organization: s.org, branch: branch, visit: nil}
    input = {:selected, candidate}

    assert {:error, :forbidden} =
             Bookings.save_journal_entry(ctx, input, "journal-denied", %{}, %{}, nil, nil)

    assert {:error, :forbidden} =
             Ritmica.Waitlist.add_entry(admin.id, s.org.id, branch.id, input, %{}, "queue-denied")

    refute Repo.get_by(Ritmica.Customers.Customer, branch_id: branch.id)
  end
end
