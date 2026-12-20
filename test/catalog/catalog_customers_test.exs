defmodule Ritmica.CatalogCustomersTest do
  use Ritmica.DataCase, async: true

  alias Ritmica.{Catalog, Customers, Notes, Organizations}

  setup do
    operator = operator()
    first = business(operator, "city-a")
    second = business(operator, "city-b")
    %{operator: operator, first: first, second: second}
  end

  test "service settings validate dependent fields and preserve free trial prices" do
    alias Ritmica.Catalog.Service

    settings = %{
      name: "Йога",
      category_id: 1,
      duration_minutes: 60,
      service_type: "group",
      capacity: 2,
      price_min_minor: 120_000,
      price_max_minor: 180_000,
      trial_enabled: true,
      trial_price_minor: 0,
      reminder_interval: "2m"
    }

    assert Service.changeset(%Service{}, settings).valid?

    bad =
      Map.merge(settings, %{
        price_max_minor: 100_000,
        capacity: 0,
        trial_price_minor: -1,
        reminder_interval: "13w"
      })

    changeset = Service.changeset(%Service{}, bad)

    for field <- [:price_max_minor, :capacity, :trial_price_minor, :reminder_interval] do
      assert Keyword.has_key?(changeset.errors, field)
    end

    named = struct!(Service, Map.put(settings, :public_name_en, "Yoga"))
    assert Service.changeset(named, %{public_name_en: ""}).valid?
    refute Service.changeset(named, %{name: ""}).valid?

    existing = struct!(Service, settings)
    reset = Service.changeset(existing, %{trial_enabled: false, service_type: "individual"})
    assert reset.valid?
    assert Ecto.Changeset.get_field(reset, :capacity) == nil
    assert Ecto.Changeset.get_field(reset, :trial_price_minor) == nil
  end

  test "staff overrides and inherited service terms stay distinct across price changes", %{
    first: first
  } do
    alias Ritmica.Catalog.{Offering, ServiceStaff}
    org = first.org.id
    actor = first.owner.id
    branch = first.branch.id
    {:ok, category} = Catalog.create_category(actor, org, %{name: "Уход"})

    {:ok, service} =
      Catalog.create_service(actor, org, %{
        category_id: category.id,
        name: "Массаж",
        duration_minutes: 60,
        price_min_minor: 150_000
      })

    {:ok, trainer} = Catalog.create_performer(actor, org, %{name: "Мастер"})
    {:ok, _} = Catalog.assign_performer(actor, org, branch, trainer.id)

    row = %{
      "performer_id" => trainer.id,
      "branch_id" => branch,
      "price_minor" => "",
      "duration_minutes" => "45"
    }

    assert {:error, :not_found} =
             ServiceStaff.save(actor, org, nil, service, [
               row,
               %{row | "performer_id" => 999_999_999}
             ])

    refute Repo.get_by(Offering, service_id: service.id)
    assert {:ok, _} = ServiceStaff.save(actor, org, nil, service, [row])
    offer = Repo.get_by!(Offering, service_id: service.id)

    assert {offer.price_minor, offer.duration_minutes, offer.inherits_price} ==
             {150_000, 45, true}

    {:ok, service} = Catalog.update_service(actor, org, service.id, %{price_min_minor: 160_000})
    assert Repo.reload!(offer).price_minor == 160_000

    override =
      Map.merge(row, %{
        "price_minor" => 190_000,
        "duration_minutes" => "",
        "revision" => Repo.revision(offer)
      })

    assert {:error, :not_found} = ServiceStaff.save(actor, org, branch, service, [override])
    assert {:ok, _} = ServiceStaff.save(actor, org, nil, service, [override])
    {:ok, _} = Catalog.update_service(actor, org, service.id, %{price_min_minor: 170_000})

    assert %{price_minor: 190_000, duration_minutes: nil, inherits_price: false} =
             Repo.reload!(offer)

    assert {:error, :stale_editor} = ServiceStaff.save(actor, org, nil, service, [override])
  end

  test "service photos can be replaced and removed and require a matching image type", %{
    first: first
  } do
    org = first.org.id
    actor = first.owner.id
    {:ok, category} = Catalog.create_category(actor, org, %{name: "Уход"})

    image =
      "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAACAQMAAABIeJ9nAAAAA1BMVEXVsJVImANyAAAADElEQVQI12NgYGAAAAAEAAEnNCcKAAAAAElFTkSuQmCC"

    {:ok, service} =
      Catalog.create_service(actor, org, %{
        category_id: category.id,
        name: "Массаж",
        duration_minutes: 60,
        photo_data: image
      })

    assert {:error, %Ecto.Changeset{errors: [photo_data: _]}} =
             Catalog.update_service(actor, org, service.id, %{
               photo_data: String.replace(image, "image/png", "image/webp")
             })

    assert {:ok, _} = Catalog.update_service(actor, org, service.id, %{photo_data: ""})
    assert {:ok, [%{photo_data: nil}]} = Catalog.list_services(actor, org, with_photos: true)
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

    assert {:error, :customer_exists} =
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

    assert {:error, :customer_exists} =
             Customers.create_own(guest.id, first.org.id, first.branch.id, %{
               name: "My contact",
               phone: "999 123 45 67"
             })

    assert {:ok, own} =
             Customers.create_own(guest.id, first.org.id, first.branch.id, %{
               name: "My contact",
               phone: "999 123 45 68"
             })

    refute own.id == prior.id
    assert {:ok, %{id: own_id}} = Customers.get_own(guest.id, first.org.id, own.id)
    assert own_id == own.id
    assert {:error, :not_found} = Customers.get_own(guest.id, first.org.id, prior.id)
    assert {:error, :forbidden} = Customers.get(guest.id, first.org.id, prior.id)

    admin = account()
    grant(first.owner, first.org, admin, :admin, [first.branch], view_contacts: true)
    assert {:ok, matches} = Customers.search_phone(admin.id, first.org.id, "+7 999 123 45 67")
    assert Enum.map(matches, & &1.id) == [prior.id]

    assert {:error, :customer_exists} =
             Customers.update(first.owner.id, first.org.id, own.id, %{phone: prior.phone})

    assert {:ok, %{phone: "+79991234568"}} = Customers.get(first.owner.id, first.org.id, own.id)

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
        phone: "+79129990001"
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
          "+79129990001",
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
