defmodule Ritmica.CatalogCustomersTest do
  use Ritmica.DataCase, async: true

  alias Ritmica.{Catalog, Customers, Notes, Organizations}

  setup do
    operator = operator()
    first = business(operator, "city-a")
    second = business(operator, "city-b")
    %{operator: operator, first: first, second: second}
  end

  test "one performer works in two branches at different local prices", %{
    first: first,
    second: second
  } do
    extra = add_branch(first)
    {:ok, performer} = Catalog.create_performer(first.owner.id, first.org.id, %{name: "Trainer"})
    assert performer.account_id == nil

    {:ok, _} =
      Catalog.assign_performer(first.owner.id, first.org.id, first.branch.id, performer.id)

    {:ok, category} = Catalog.create_category(first.owner.id, first.org.id, %{name: "Pilates"})

    assert {:ok, service} =
             Catalog.create_service(first.owner.id, first.org.id, %{
               category_id: category.id,
               name: "Reformer",
               duration_minutes: 60,
               buffer_before_minutes: 5,
               buffer_after_minutes: 10
             })

    assert {service.duration_minutes, service.buffer_before_minutes, service.buffer_after_minutes} ==
             {60, 5, 10}

    assert {:error, %Ecto.Changeset{errors: [performer_id: _]}} =
             Catalog.put_offering(
               first.owner.id,
               first.org.id,
               extra.id,
               performer.id,
               service.id,
               %{price_minor: 150_000}
             )

    {:ok, _} = Catalog.assign_performer(first.owner.id, first.org.id, extra.id, performer.id)

    assert {:ok, _} =
             Catalog.put_offering(
               first.owner.id,
               first.org.id,
               first.branch.id,
               performer.id,
               service.id,
               %{price_minor: 120_000}
             )

    assert {:ok, local} =
             Catalog.put_offering(
               first.owner.id,
               first.org.id,
               extra.id,
               performer.id,
               service.id,
               %{price_minor: 150_000}
             )

    assert {:ok, %{id: updated}} =
             Catalog.put_offering(
               first.owner.id,
               first.org.id,
               extra.id,
               performer.id,
               service.id,
               %{price_minor: 160_000}
             )

    assert updated == local.id

    assert {:ok, [%{price_minor: 120_000}]} =
             Catalog.list_offerings(first.owner.id, first.org.id, first.branch.id)

    assert {:ok, [%{price_minor: 160_000}]} =
             Catalog.list_offerings(first.owner.id, first.org.id, extra.id)

    {:ok, foreign_category} =
      Catalog.create_category(second.owner.id, second.org.id, %{name: "Private"})

    {:ok, foreign_service} =
      Catalog.create_service(second.owner.id, second.org.id, %{
        category_id: foreign_category.id,
        name: "Private",
        duration_minutes: 10
      })

    assert {:error, %Ecto.Changeset{errors: [service_id: _]}} =
             Catalog.put_offering(
               first.owner.id,
               first.org.id,
               first.branch.id,
               performer.id,
               foreign_service.id,
               %{price_minor: 100}
             )

    assert {:error, %Ecto.Changeset{errors: [category_id: _]}} =
             Catalog.create_service(first.owner.id, first.org.id, %{
               category_id: foreign_category.id,
               name: "Foreign",
               duration_minutes: 10
             })

    assert {:error, :not_found} =
             Catalog.assign_performer(
               first.owner.id,
               first.org.id,
               second.branch.id,
               performer.id
             )
  end

  test "manual phone matches support staff search without acquiring a customer card", %{
    operator: operator,
    first: first,
    second: second
  } do
    guest = account()
    extra = add_branch(first)

    {:ok, prior} =
      Customers.create(first.owner.id, first.org.id, first.branch.id, %{
        name: "Prior customer",
        phone: "8 (999) 123-45-67",
        account_id: guest.id,
        phone_source: :verified
      })

    {:ok, _} =
      Customers.create(first.owner.id, first.org.id, extra.id, %{
        name: "Other branch",
        phone: "+7 999 123-45-67"
      })

    {:ok, _} =
      Customers.create(second.owner.id, second.org.id, second.branch.id, %{
        name: "Other business",
        phone: "+7 999 123-45-67"
      })

    assert prior.account_id == nil
    assert prior.phone_source == :manual
    assert {:ok, _} = Organizations.set_blocks(operator.id, first.org.id, [:online_booking])

    assert {:ok, own} =
             Customers.create_own(guest.id, first.org.id, first.branch.id, %{
               name: "My contact",
               phone: "999 123 45 67"
             })

    refute own.id == prior.id
    assert {:ok, %{id: own_id}} = Customers.get_own(guest.id, first.org.id, own.id)
    assert own_id == own.id
    assert {:error, :not_found} = Customers.get_own(guest.id, first.org.id, prior.id)
    assert {:error, :forbidden} = Customers.get(guest.id, first.org.id, prior.id)

    admin = account()
    grant(first.owner, first.org, admin, :admin, [first.branch], view_contacts: true)
    assert {:ok, matches} = Customers.search_phone(admin.id, first.org.id, "+7 999 123 45 67")
    assert Enum.map(matches, & &1.id) == [prior.id, own.id]

    restricted = account()
    grant(first.owner, first.org, restricted, :admin, [first.branch])
    assert {:ok, %{phone: nil}} = Customers.get(restricted.id, first.org.id, prior.id)
    assert {:error, :forbidden} = Customers.search_phone(restricted.id, first.org.id, prior.phone)

    assert {:ok, consent} =
             Customers.record_consent(admin.id, first.org.id, prior.id, %{
               purpose: "booking",
               policy_version: "v1",
               granted: true,
               actor_id: guest.id
             })

    assert consent.actor_id == admin.id

    assert {:ok, _} =
             Customers.record_consent(admin.id, first.org.id, prior.id, %{
               purpose: "booking",
               policy_version: "v1",
               granted: false
             })

    assert {:ok, [%{granted: true}, %{granted: false}]} =
             Customers.list_consents(first.owner.id, first.org.id, prior.id)
  end

  test "only the assigned performer can access their own in-scope customers", %{first: first} do
    trainer = account()
    grant(first.owner, first.org, trainer, :performer, [first.branch], view_contacts: true)
    {:ok, performer} = Catalog.create_performer(first.owner.id, first.org.id, %{name: "Trainer"})

    {:ok, _} =
      Catalog.link_performer_account(first.owner.id, first.org.id, performer.id, trainer.id)

    {:ok, _} =
      Catalog.assign_performer(first.owner.id, first.org.id, first.branch.id, performer.id)

    {:ok, own} =
      Customers.create(first.owner.id, first.org.id, first.branch.id, %{
        name: "Assigned",
        phone: "89991234567",
        performer_id: performer.id
      })

    {:ok, unassigned} =
      Customers.create(first.owner.id, first.org.id, first.branch.id, %{
        name: "Other",
        phone: "89991234568"
      })

    assert {:ok, _} = Customers.get(trainer.id, first.org.id, own.id)
    assert {:error, :not_found} = Customers.get(trainer.id, first.org.id, unassigned.id)
    assert {:error, :not_found} = Notes.list(trainer.id, first.org.id, {:customer, unassigned.id})
  end

  test "authorized staff see notes, while the published catalog contains explicit public fields",
       %{operator: operator, first: first, second: second} do
    {:ok, performer} =
      Catalog.create_performer(first.owner.id, first.org.id, %{name: "Public trainer"})

    {:ok, _} =
      Catalog.assign_performer(first.owner.id, first.org.id, first.branch.id, performer.id)

    {:ok, category} = Catalog.create_category(first.owner.id, first.org.id, %{name: "Beauty"})

    {:ok, service} =
      Catalog.create_service(first.owner.id, first.org.id, %{
        category_id: category.id,
        name: "Massage",
        duration_minutes: 40
      })

    {:ok, hidden} =
      Catalog.create_service(first.owner.id, first.org.id, %{
        category_id: category.id,
        name: "Hidden service",
        duration_minutes: 40
      })

    {:ok, _} =
      Catalog.put_offering(
        first.owner.id,
        first.org.id,
        first.branch.id,
        performer.id,
        hidden.id,
        %{price_minor: 200}
      )

    {:ok, _} =
      Catalog.put_offering(
        first.owner.id,
        first.org.id,
        first.branch.id,
        performer.id,
        service.id,
        %{price_minor: 400, public: true}
      )

    {:ok, _} =
      Organizations.put_onboarding_card(operator.id, first.org.id, %{
        contact_name: "Closed contact",
        phone: "Secret phone"
      })

    {:ok, customer} =
      Customers.create(first.owner.id, first.org.id, first.branch.id, %{
        name: "Private client",
        phone: "+79991234567"
      })

    admin = account()
    grant(first.owner, first.org, admin, :admin, [first.branch])

    assert {:ok, note} =
             Notes.create(admin.id, first.org.id, {:customer, customer.id}, %{
               body: "Internal note",
               author_id: operator.id,
               inserted_at: ~U[2000-01-01 00:00:00Z]
             })

    assert note.author_id == admin.id
    assert note.inserted_at.year == DateTime.utc_now().year

    assert {:ok, [%{body: "Internal note"}]} =
             Notes.list(first.owner.id, first.org.id, {:customer, customer.id})

    assert {:ok, _} =
             Notes.create(first.owner.id, first.org.id, {:service, service.id}, %{
               body: "Private service note"
             })

    assert {:ok, [%{body: "Private service note"}]} =
             Notes.list(admin.id, first.org.id, {:service, service.id})

    assert {:error, :not_found} =
             Notes.list(second.owner.id, second.org.id, {:customer, customer.id})

    assert {:error, :forbidden} =
             Notes.list(second.owner.id, first.org.id, {:customer, customer.id})

    assert {:error, :block_disabled} =
             Organizations.set_catalog_public(operator.id, first.org.id, true)

    assert {:ok, _} = Organizations.set_blocks(operator.id, first.org.id, [:online_booking])
    assert {:error, :not_found} = Catalog.public_catalog(first.org.slug)
    assert {:ok, _} = Organizations.set_catalog_public(operator.id, first.org.id, true)

    response =
      :get |> Plug.Test.conn("/public/#{first.org.slug}/catalog") |> RitmicaWeb.Endpoint.call([])

    assert response.status == 200

    assert %{
             "offerings" => [
               %{"performer" => %{"name" => "Public trainer"}, "price_minor" => 400}
             ],
             "slug" => "city-a"
           } = Jason.decode!(response.resp_body)

    for secret <- [
          "Closed contact",
          "Secret phone",
          "Hidden service",
          "Private client",
          "Internal note",
          "Private service note",
          "city-b"
        ] do
      refute response.resp_body =~ secret
    end

    assert {:ok, _} = Organizations.set_blocks(operator.id, first.org.id, [])
    assert {:error, :not_found} = Catalog.public_catalog(first.org.slug)
  end
end
