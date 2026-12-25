defmodule Ritmica.Browser.PublicBookingTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures

  @moduletag :browser
  @moduletag timeout: 90_000
  test "location editor guards navigation and saves only the source branch" do
    alias Ritmica.{Publication, SiteAddresses}
    :ok = Ritmica.WorkplaceFixtures.capture_workplace_mail()
    s = studio("location-editor")
    public!(s)
    trainer = performer(s)
    shift(s, trainer, %{weekday: nil, day: s.day})
    other = add_branch(s)
    org = s.org.id
    {:ok, address} = SiteAddresses.claim(s.operator.id, org, :subdomain, s.org.slug)
    {:ok, _} = SiteAddresses.verify(s.operator.id, org, address.id)
    {:ok, _} = SiteAddresses.set_primary(s.operator.id, org, address.id)
    path = "/panel/companies/#{org}/settings/online-booking?branch=#{s.branch.id}"
    conn = Ritmica.WorkplaceFixtures.staff_conn(s.owner, "location-editor@example.test")

    cookie =
      Phoenix.ConnTest.dispatch(conn, RitmicaWeb.Endpoint, :get, path, nil).resp_cookies[
        "_ritmica_work"
      ].value

    {output, status} =
      System.cmd("node", ["test/browser/location_booking.mjs"],
        stderr_to_stdout: true,
        env: [
          {"COOKIE", cookie},
          {"EDITOR", path},
          {"OTHER", to_string(other.id)},
          {"CHECK_DAY", Date.to_iso8601(s.day)}
        ]
      )

    assert status == 0, output

    assert {:ok, %{values: %{"services" => "Курсы"}}} =
             Publication.location_page(s.owner.id, org, s.branch.id)

    assert {:ok, %{new: true}} = Publication.location_page(s.owner.id, org, other.id)
  end

  test "public booking mounts once inside the bilingual modal" do
    s = studio("browser-booking")
    public!(s)
    trainer = performer(s)
    {:ok, category} = Ritmica.Catalog.create_category(s.owner.id, s.org.id, %{name: "Sport"})

    {:ok, service} =
      Ritmica.Catalog.create_service(s.owner.id, s.org.id, %{
        name: "Yoga",
        category_id: category.id,
        duration_minutes: 30
      })

    offer(%{s | service: service}, trainer, s.branch)

    {:ok, _} =
      Ritmica.Publication.save_draft(s.owner.id, s.org.id, %{
        "bilingual" => true,
        "theme" => %{"icon_color" => "#315564"}
      })

    {:ok, _} = Ritmica.TestFixtures.publish_site(s.operator, s.owner, s.org)

    {output, status} =
      System.cmd("node", ["test/browser/public_booking.mjs"], stderr_to_stdout: true)

    assert status == 0, output
  end

  test "three individual paths save one visit per selected time and person" do
    alias Ritmica.{Publication, SiteAddresses}
    alias Ritmica.Scheduling.Booking

    :ok = Ritmica.WorkplaceFixtures.capture_workplace_mail()

    for mode <- [:pro, :master] do
      s = studio("visit-#{mode}", mode)
      public!(s)
      {:ok, address} = SiteAddresses.claim(s.operator.id, s.org.id, :subdomain, s.org.slug)
      {:ok, _} = SiteAddresses.verify(s.operator.id, s.org.id, address.id)
      {:ok, _} = SiteAddresses.set_primary(s.operator.id, s.org.id, address.id)

      photo =
        "data:image/png;base64," <>
          Base.encode64(File.read!("priv/static/brand/exports/png/ritmica-symbol-light-128.png"))

      second_photo =
        "data:image/png;base64," <>
          Base.encode64(
            File.read!("priv/static/brand/exports/png/ritmica-symbol-burgundy-128.png")
          )

      gallery =
        if mode == :pro,
          do: [
            %{"data" => photo},
            %{"data" => photo, "purpose" => "directions"},
            %{"data" => second_photo}
          ],
          else: [%{"data" => photo}]

      {:ok, _} =
        Ritmica.Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
          logo_data:
            "data:image/png;base64," <>
              Base.encode64(
                File.read!("priv/static/brand/exports/png/ritmica-wordmark-burgundy-320.png")
              ),
          media: gallery,
          phone: if(mode == :pro, do: "+79991234567"),
          instagram_url: "https://www.instagram.com/studio/",
          telegram_url: "https://t.me/studio",
          vk_url: if(mode == :pro, do: "https://vk.com/studio"),
          yandex_url: "https://yandex.ru/maps/org/studio/123/",
          address: "Secret-street",
          landmarks: "Hidden-door",
          map_point: %{
            "address" => "Secret-street",
            "lat" => 55.12345,
            "lon" => 37.12345,
            "confirmed" => true
          },
          works: %{"location" => if(mode == :master, do: [%{"data" => photo}], else: [])}
        })

      if mode == :master do
        {:ok, _} =
          Ritmica.Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
            gallery: [%{"data" => photo}]
          })
      end

      anna = performer(s, "Анна")
      shift(s, anna, %{weekday: nil, day: s.day})

      ira =
        if mode == :pro do
          person = performer(s, "Ира")
          offer(s, person, s.branch, %{price_minor: 200_000, public: true})
          shift(s, person, %{weekday: nil, day: s.day})

          {:ok, _} =
            Ritmica.Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
              works: %{to_string(anna.id) => [%{"data" => photo}, %{"data" => photo}]}
            })

          {:ok, category} =
            Ritmica.Catalog.create_category(s.owner.id, s.org.id, %{name: "Additional"})

          for n <- 1..68 do
            {:ok, item} =
              Ritmica.Catalog.create_service(s.owner.id, s.org.id, %{
                name: if(n <= 18, do: "Service #{n}", else: "Услуга #{rem(n, 25)}"),
                duration_minutes: 30,
                category_id: if(n <= 18, do: category.id)
              })

            offer(%{s | service: item}, anna, s.branch)
          end

          person
        end

      {:ok, page} =
        Publication.create_form(s.owner.id, s.org.id, %{
          "name" => "Visit",
          "slug" => "visit",
          "type" => "classic",
          "branch_ids" => [s.branch.id]
        })

      if mode == :master do
        {:ok, _} =
          Publication.save_draft(
            s.owner.id,
            s.org.id,
            page.id,
            %{
              "address_visible" => false,
              "theme" => %{"phone" => "+79990000123"},
              "consents" => [
                %{
                  "purpose" => "terms",
                  "version" => "1",
                  "text" => "Правила",
                  "required" => true
                },
                %{
                  "purpose" => "marketing",
                  "version" => "1",
                  "text" => "Реклама",
                  "required" => false
                }
              ]
            },
            1
          )
      else
        {:ok, _} =
          Publication.save_draft(s.owner.id, s.org.id, page.id, %{"bilingual" => true}, 1)
      end

      revision = 2
      {:ok, _} = Publication.mark_ready(s.owner.id, s.org.id, page.id, revision, nil)

      {:ok, _} =
        Publication.publish(s.operator.id, s.org.id, page.id, revision, "visit-#{mode}", nil)

      {:ok, plan} = Publication.plan_legacy_transition(s.operator.id, s.org.id)

      {:ok, %{version: switched}} =
        Publication.switch_booking_page(s.operator.id, s.org.id, page.id, plan.fingerprint)

      path =
        "/panel/companies/#{s.org.id}/settings/online-booking?form=#{page.id}&branch=#{s.branch.id}"

      conn = Ritmica.WorkplaceFixtures.staff_conn(s.owner, "editor-#{mode}@example.test")

      cookie =
        Phoenix.ConnTest.dispatch(conn, RitmicaWeb.Endpoint, :get, path, nil).resp_cookies[
          "_ritmica_work"
        ].value

      {output, status} =
        System.cmd("node", ["test/browser/booking_editor.mjs", to_string(mode)],
          stderr_to_stdout: true,
          env: [{"COOKIE", cookie}, {"EDITOR", path}]
        )

      assert status == 0, output

      assert {:ok, draft} = Publication.preview(s.owner.id, s.org.id, page.id)
      assert draft.revision == revision + 1
      assert Map.get(draft.content, "bilingual", false) == (mode == :pro)
      refute get_in(draft.content, ["theme", "media", "cover", "id"])

      assert {:ok, %{current: current, versions: [published, prior, original]}} =
               Publication.versions(s.owner.id, s.org.id, page.id)

      assert prior.id == switched
      refute current == switched
      refute Enum.any?(Repo.all(Booking), &(&1.branch_id == s.branch.id))
      assert published.id == current
      assert {:ok, before} = Publication.preview_version(s.owner.id, s.org.id, switched, page.id)
      refute get_in(before, ["theme", "media", "cover", "id"])

      {output, status} =
        System.cmd("node", ["test/browser/visit.mjs", to_string(mode), to_string(s.day)],
          stderr_to_stdout: true
        )

      assert status == 0, output
      assert {:ok, _} = Publication.unpublish(s.owner.id, s.org.id, page.id, current)

      assert {:ok, %{current: nil, versions: [^published, ^prior, ^original]}} =
               Publication.versions(s.owner.id, s.org.id, page.id)

      assert {:ok, %{version: ^current}} =
               Publication.rollback(s.owner.id, s.org.id, page.id, current, nil)

      assert {:ok, _} =
               Publication.rollback(s.operator.id, s.org.id, page.id, original.id, current)

      bookings = Repo.all(Booking) |> Enum.filter(&(&1.branch_id == s.branch.id))
      assert length(bookings) == if(mode == :pro, do: 2, else: 1)
      assert Enum.all?(bookings, &(&1.service_id == s.service.id and &1.status == :confirmed))
      assert Enum.any?(bookings, &(&1.performer_id == anna.id and &1.price_minor == 150_000))

      if ira,
        do:
          assert(Enum.any?(bookings, &(&1.performer_id == ira.id and &1.price_minor == 200_000)))
    end
  end
end
