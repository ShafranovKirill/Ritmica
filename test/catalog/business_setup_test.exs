defmodule Ritmica.BusinessSetupTest do
  use Ritmica.DataCase, async: true
  import Ritmica.SchedulingFixtures
  alias Ritmica.{BenefitTypes, Bookings, Catalog, Organizations, Passes, PlatformIntegrations}
  alias Ritmica.Payments.Pass
  alias Ritmica.Scheduling.Booking

  test "branch and network commands preserve typed categories, inherited policy, and photo order" do
    s = studio()
    a = s.owner.id
    org = s.org.id
    {:ok, cat} = Catalog.create_category(a, org, %{name: "Solo", format: "group"})
    {:ok, _} = Catalog.update_category(a, org, cat.id, %{format: "individual"})
    png = File.read!("priv/static/brand/exports/png/ritmica-symbol-light-128.png")
    photo = %{"data" => "data:image/png;base64," <> Base.encode64(png)}

    attrs = %{
      name: "Setup",
      category_id: cat.id,
      duration_minutes: 45,
      gallery: [photo, photo],
      booking_policy: %{"booking_step_minutes" => 10, "booking_horizon_days" => 0}
    }

    {:ok, service} = Catalog.create_service(a, org, attrs)
    assert [one, two] = service.gallery
    assert one["type"] == "image/webp"
    assert {:error, invalid} = Catalog.update_category(a, org, cat.id, %{format: "group"})
    assert invalid.errors[:format]

    assert {:error, invalid} =
             Catalog.update_service(a, org, service.id, %{
               gallery: [%{"data" => "data:video/mp4;base64,AAAA"}]
             })

    assert invalid.errors[:gallery]
    {:ok, rows} = Catalog.list_services(a, org)
    saved = Enum.find(rows, &(&1.id == service.id))
    assert saved.gallery == [one, two]

    assert %{booking_step_minutes: 10, booking_horizon_days: 0, booking_notice_minutes: 0} =
             Catalog.Service.effective_policy(s.branch, saved)

    assert {:ok, %{gallery: [^two, ^one]}} =
             Catalog.update_service(a, org, service.id, %{
               gallery: [Map.take(two, ["id"]), Map.take(one, ["id"])]
             })

    assert {:ok, %{gallery: [], photo_data: nil}} =
             Catalog.update_service(a, org, service.id, %{gallery: []})

    {:ok, branch} =
      Organizations.update_branch(a, org, s.branch.id, %{
        media: [Map.put(photo, "purpose", "directions")]
      })

    assert [%{"purpose" => "directions", "type" => "image/webp"}] = branch.media

    assert {:error, :block_disabled} =
             Catalog.update_service(a, org, service.id, %{payment_modes: ["online"]})

    assert {:error, _} =
             Catalog.update_service(account().id, org, service.id, %{gallery: [photo]})
  end

  test "hiding a branch removes public offers and rejects a pending guest selection" do
    s = studio()
    public!(s)
    trainer = performer(s)
    shift(s, trainer)

    attrs = %{
      booking_visible: false,
      map_url: "https://2gis.ru/moscow/geo/123",
      directions: "Вход со двора"
    }

    assert {:ok, %{offerings: [_]}} = Catalog.public_catalog(s.org.slug)
    {:ok, _} = Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, attrs)
    assert {:ok, %{offerings: []}} = Catalog.public_catalog(s.org.slug)
    req = selection(s, moment(s, ~T[10:00:00]), trainer)

    assert {:error, _} =
             Bookings.public_book(s.org.slug, "hidden", %{name: "Guest", phone: "+79999991234"}, [
               req
             ])

    assert {:ok, [_]} = Bookings.book(s.owner.id, s.org.id, "staff", s.customer.id, [req])
    assert {:ok, branch} = Organizations.get_branch(s.owner.id, s.org.id, s.branch.id)
    assert branch.booking_visible == false
    assert Organizations.Branch.map_provider(branch.map_url) == :two_gis

    assert {:ok, :manual_required} =
             PlatformIntegrations.resolve_address_zone(
               s.owner.id,
               s.org.id,
               "Москва",
               "Москва",
               nil
             )

    assert {:error, :stale_address} =
             PlatformIntegrations.resolve_address_zone(
               s.owner.id,
               s.org.id,
               "Москва",
               "Омск",
               nil
             )

    assert {:ok, {:manual, "Asia/Omsk"}} =
             PlatformIntegrations.resolve_address_zone(
               s.owner.id,
               s.org.id,
               "Омск",
               "Омск",
               "Asia/Omsk"
             )
  end

  test "group admission with an active pass is free and cancellation never consumes a visit" do
    s = studio()
    actor = s.owner.id
    org = s.org.id

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, org, [
        :passes_and_gift_cards,
        :group_classes,
        :reports_and_payroll
      ])

    {:ok, [type]} =
      BenefitTypes.create(
        actor,
        org,
        "type",
        %{kind: :pass, name: "Two visits", currency: "RUB"},
        %{visits: 2}
      )

    {:ok, _} =
      Catalog.update_service(actor, org, s.service.id, %{
        service_type: "group",
        capacity: 4,
        active_pass_only: true,
        pass_type_ids: [type]
      })

    trainer = performer(s)
    shift(s, trainer)
    %{sessions: [session]} = series(s, trainer, [moment(s, ~T[12:00:00])])
    requests = [%{branch_id: s.branch.id, session_id: session.id}]
    {:ok, other} = Passes.issue(actor, org, "other", s.customer.id, %{visits: 2})

    assert {:error, :pass_required} =
             Bookings.book(actor, org, "no-pass", s.customer.id, requests)

    {:ok, pass} = BenefitTypes.issue(actor, org, s.branch.id, "pass", type, s.customer.id, nil)
    assert {:ok, [id]} = Bookings.book(actor, org, "free", s.customer.id, requests)
    assert Repo.get!(Booking, id).price_minor == 0
    assert Repo.get!(Pass, pass.id).available == 2

    assert {:ok, %{totals: [%{series: "occupied", value: 1, denominator: 2}]}} =
             Ritmica.Reports.CardQuery.read(actor, org, 13, s.day, s.day)

    assert {:ok, _} = Bookings.cancel(actor, org, "cancel-free", id, "test")

    assert {:ok, %{state: :available, totals: [%{value: 0, denominator: 2}]}} =
             Ritmica.Reports.CardQuery.read(actor, org, 13, s.day, s.day)

    {:ok, _} =
      Catalog.update_service(actor, org, s.service.id, %{
        active_pass_only: false,
        payment_modes: ["pass"]
      })

    assert {:error, :pass_unavailable} =
             Bookings.book_with_pass(actor, org, "bad", s.customer.id, requests, other.id)

    assert {:ok, [paid]} =
             Bookings.book_with_pass(actor, org, "paid", s.customer.id, requests, pass.id)

    assert Repo.get!(Pass, pass.id).available == 1
    assert {:ok, _} = Bookings.cancel(actor, org, "cancel-paid", paid, "test")
    assert Repo.get!(Pass, pass.id).available == 2
  end
end
