defmodule Ritmica.InputValidationTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  import Ecto.Query
  alias Ritmica.{BenefitTypes, Catalog, CRM, Customers, Organizations, Scheduling}
  alias Ritmica.Organizations.{Branch, Organization}
  alias Ritmica.Customers.Customer

  @max 9_223_372_036_854_775_807
  @bad [[], %{}, <<255>>, "x\0"]
  test "required names distinguish omission, clearing, wrong types and normalized text" do
    for module <- [
          Catalog.Category,
          Catalog.Performer,
          Organization,
          Branch,
          Scheduling.BookingSeriesTemplate,
          Ritmica.Promotions,
          Ritmica.Spaces.Space,
          Customer,
          Catalog.Service
        ],
        original <- [nil, "Before"] do
      row = struct(module, name: original)

      cast = fn attrs ->
        case row do
          %Customer{} -> Customer.changeset(row, attrs, [:name])
          %Ritmica.Spaces.Space{} -> module.changeset(row, attrs, %Branch{})
          _ -> module.changeset(row, attrs)
        end
      end

      for input <- [nil, "", "  " | @bad], do: assert(cast.(%{"name" => input}).errors[:name])
      assert Ecto.Changeset.get_field(cast.(%{}), :name) == original
      assert cast.(%{"name" => "  Новое  "}).changes.name == "Новое"
    end

    for input <- [nil, "", "  " | @bad] do
      assert Organization.changeset(%Organization{slug: "before"}, %{slug: input}).errors[:slug]
    end

    assert Customer.changeset(%Customer{}, %{name: String.duplicate("Я", 160)}, [:name]).valid?
    refute Customer.changeset(%Customer{}, %{name: String.duplicate("Я", 161)}, [:name]).valid?
  end

  defp setup_company do
    s = studio("validation")

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [:crm, :payments, :passes_and_gift_cards])

    {s, s.owner.id, s.org.id, s.branch.id}
  end

  test "invalid writes leave no rows or audit, email can be cleared" do
    {s, a, o, b} = setup_company()

    count = fn ->
      for table <- ~w(customers services audit_events customer_categories customer_segments),
          do: Repo.one(from(r in table, where: r.organization_id == ^o, select: count()))
    end

    before = count.()

    for bad <- @bad do
      assert {:error, %Ecto.Changeset{errors: errors}} = Customers.create(a, o, b, %{name: bad})
      assert errors[:name]

      assert {:error, %Ecto.Changeset{errors: errors}} =
               Catalog.create_service(a, o, %{
                 name: bad,
                 category_id: s.service.category_id,
                 duration_minutes: 30
               })

      assert errors[:name]
      assert {:error, %Ecto.Changeset{}} = CRM.write_category(a, o, nil, bad, "")

      assert {:error, %Ecto.Changeset{}} =
               CRM.create_segment(a, o, "New", bad, %{"stage" => "new"}, true)
    end

    assert before == count.()

    for value <- [nil, "", "  "] do
      assert {:ok, _} =
               Customers.update(a, o, s.customer.id, %{contact_email: " a@example.test "})

      assert Repo.reload!(s.customer).contact_email == "a@example.test"
      assert {:error, _} = Customers.update(a, o, s.customer.id, %{name: ""})
      assert {:ok, _} = Customers.update(a, o, s.customer.id, %{contact_email: value})
      row = Repo.reload!(s.customer)
      assert is_nil(row.contact_email)
      assert {row.name, row.phone} == {s.customer.name, s.customer.phone}
    end
  end

  test "CRM distinguishes upserts, explicit creation and failed edits of an active segment" do
    {_, a, o, _} = setup_company()

    for {name, description} <- [
          {" ", ""},
          {String.duplicate("я", 101), ""},
          {"A", String.duplicate("я", 1001)}
        ] do
      assert {:error, _} = CRM.write_category(a, o, nil, name, description)
      assert {:error, _} = CRM.create_segment(a, o, name, description, %{"stage" => "new"}, true)
    end

    assert {:ok, %{id: id, description: "Text"}} =
             CRM.write_category(a, o, nil, " New ", " Text ")

    assert {:ok, %{id: ^id, description: "Text"}} = CRM.save_category(a, o, "New")
    assert {:error, %Ecto.Changeset{}} = CRM.write_category(a, o, nil, " New ", "")

    assert {:ok, %{id: seg}} =
             CRM.create_segment(a, o, " A ", " Title ", %{"stage" => "new"}, true)

    assert {:ok, [_] = members} = CRM.segment_members(a, o, seg)

    for criteria <- [[], %{}, %{"tag" => "x\0"}, %{"bad" => 1}] do
      assert {:error, _} = CRM.update_segment(a, o, seg, {:edit, "B", "", criteria})
      assert {:ok, ^members} = CRM.segment_members(a, o, seg)
    end

    assert {:ok, %{id: ^seg, enabled: true}} = CRM.save_segment(a, o, " A ", %{})
  end

  test "filter types, bigint bounds, sort, foreign location and literal contact substrings" do
    {s, a, o, b} = setup_company()

    for bad <- @bad do
      assert {:error, _} = Customers.search(a, o, b, {:email, bad})
      assert {:error, _} = CRM.search(a, o, %{"tag" => bad})
      assert {:error, _} = BenefitTypes.directory_page(a, o, b, nil, nil, 1, nil, bad)
      assert {:error, _} = Organizations.operator_page(s.operator.id, bad, 1)
      assert {:error, _} = Ritmica.Counterparties.directory_page(s.operator.id, 1, %{"q" => bad})
      assert {:error, _} = Scheduling.group_schedules(a, o, b, %{search: bad}, :group, :all)
      assert {:error, _} = Scheduling.work_schedule_contact_matches(a, o, b, bad)
    end

    for cursor <- [-1, @max + 1, [], %{}] do
      assert {:error, :invalid_filters} = CRM.search_page(a, o, %{}, cursor, :id)
      assert {:error, :invalid_filters} = CRM.bonus_balances(a, o, b, nil, cursor)
      assert {:error, :invalid_filters} = CRM.segment_members(a, o, 1, 10, cursor)
      assert {:error, :invalid_filters} = CRM.segment_members(a, o, cursor)
    end

    assert {:error, _} = CRM.search_page(a, o, %{}, 0, :unknown)
    assert {:error, _} = CRM.bonus_balances(a, o, b, nil, 0, :unknown)
    assert {:error, _} = BenefitTypes.directory_page(a, o, b, nil, "unknown", 1, nil, nil)
    assert {:error, _} = Customers.search(a, o, studio("foreign-filter").branch.id, {:name, ""})
    assert {:ok, %{rows: []}} = CRM.search_page(a, o, %{}, @max, :id)
    assert {:ok, _} = Customers.update(a, o, s.customer.id, %{contact_email: "a@example.test"})
    assert {:ok, %{rows: [_]}} = Customers.search(a, o, b, {:email, "@exam"})
    assert {:ok, _} = CRM.set_tags(a, o, s.customer.id, [" Test "])
    assert {:ok, [_]} = CRM.search(a, o, %{"tag" => " Test "})
  end

  test "clearing an existing benefit type name fails before persistence" do
    {_, a, o, _} = setup_company()
    attrs = %{kind: :certificate, name: "Gift", currency: "RUB", nominal_minor: 150_000}
    terms = %{expires_on: nil, partial: false, combine: false}
    assert {:ok, [id]} = BenefitTypes.create(a, o, "gift", attrs, terms)

    for name <- [nil, "", " " | @bad] do
      assert {:error, %Ecto.Changeset{errors: errors}} =
               BenefitTypes.save(a, o, nil, "edit", %{attrs | name: name}, terms, [], id, :new)

      assert errors[:name]
    end

    assert {:ok, %{selected: %{name: "Gift"}}} =
             BenefitTypes.directory_page(a, o, nil, "certificate", nil, 1, id, "Gift")
  end
end

defmodule Ritmica.CRMCreationRaceTest do
  use ExUnit.Case, async: false
  import Ritmica.TestFixtures
  import Ritmica.IndependentConnections
  import Ecto.Query
  alias Ritmica.{CRM, Organizations, Repo}

  test "concurrent normalized saves have one category and one segment" do
    {operator, s} =
      unboxed(fn ->
        op = operator()
        s = business(op, "crm-race")
        {:ok, _} = Organizations.set_blocks(op.id, s.org.id, [:crm])
        {op, s}
      end)

    org = s.org.id

    on_exit(fn ->
      unboxed(fn ->
        for table <-
              ~w(customer_segments customer_categories audit_events invitation_branches membership_branches invitations memberships branches) do
          Repo.delete_all(from(r in table, where: r.organization_id == ^org))
        end

        Repo.delete_all(
          from(r in "organization_routes", prefix: "platform", where: r.organization_id == ^org)
        )

        Enum.each([s.org, s.owner, operator], &Repo.delete!/1)
      end)
    end)

    for create <- [
          &CRM.save_category(s.owner.id, org, &1),
          &CRM.save_segment(s.owner.id, org, &1, %{})
        ] do
      assert [{:ok, %{id: id}}, {:ok, %{id: id}}] = race([" X ", "X"], create)
    end
  end
end
