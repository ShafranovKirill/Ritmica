# Use a dedicated migrated database and a loopback TLS proxy.
defmodule Ritmica.BookingReleaseMail do
  def deliver(%{address: address, id: id, text: text}) do
    if address in ["stage4-owner@example.test", "stage4-operator@example.test"] do
      dir = System.fetch_env!("BOOKING_RELEASE_DIR")
      File.write!(Path.join(dir, address), text)
    end

    {:accepted, "booking-release-#{id}"}
  end
end

import Ritmica.SchedulingFixtures
alias Ritmica.{Catalog, Organizations, Publication, SiteAddresses, Workplace}
alias Ritmica.Publication.Media

dir = System.fetch_env!("BOOKING_RELEASE_DIR")
base = "https://platform.booking.test"
dns_port = System.get_env("BOOKING_DNS_PORT", "4153") |> String.to_integer()

:ok = :public_key.cacerts_load(String.to_charlist(Path.join(dir, "ca.pem")))
:ok = :inet_db.set_resolv_conf(~c"")
:ok = :inet_db.res_option(:nameservers, [{{127, 0, 0, 1}, dns_port}])
Application.put_env(:ritmica, :site_dns_target, "localhost")
Application.put_env(:ritmica, :site_address_verifier, SiteAddresses.DNSVerifier)
Application.put_env(:ritmica, :public_base_url, base)
Application.put_env(:ritmica, :public_domain, "booking.test")
Application.put_env(:ritmica, :mail_adapter, Ritmica.BookingReleaseMail)

endpoint = Application.fetch_env!(:ritmica, RitmicaWeb.Endpoint)

Application.put_env(
  :ritmica,
  RitmicaWeb.Endpoint,
  Keyword.merge(endpoint,
    check_origin: [base],
    url: [host: "platform.booking.test", scheme: "https", port: 443]
  )
)

Code.require_file("serve.exs", __DIR__)

fixture_file = Path.join(dir, "release-fixture.json")

unless File.exists?(fixture_file) do
  line = studio("line")
  other = studio("other")
  org = line.org.id
  actor = line.operator.id
  owner = line.owner.id
  origins = ["https://embed.partner.test"]

  if System.get_env("BOOKING_RELEASE_CHANNELS") == "1" do
    {:ok, _} =
      Catalog.update_service(owner, org, line.service.id, %{public_name_en: "Reformer session"})
  end

  {:ok, _} = Workplace.provision_address(owner, "stage4-owner@example.test")
  {:ok, _} = Workplace.provision_address(actor, "stage4-operator@example.test")

  for {studio, address} <- [{line, "Арбат, 12"}, {other, "Сокол, 8"}] do
    public!(studio)

    {:ok, _} =
      Organizations.update_branch(studio.owner.id, studio.org.id, studio.branch.id, %{
        address: address
      })

    trainer = performer(studio, if(studio == line, do: "Анна", else: "Ира"))
    shift(studio, trainer)

    {:ok, _} = SiteAddresses.request_subdomain(studio.owner.id, studio.org.id, studio.org.slug)

    {:ok, host} =
      SiteAddresses.claim(studio.operator.id, studio.org.id, :subdomain, studio.org.slug)

    {:ok, %{ownership: :verified, dns: :verified, https: :verified}} =
      SiteAddresses.verify(studio.operator.id, studio.org.id, host.id)

    {:ok, _} = SiteAddresses.set_primary(studio.operator.id, studio.org.id, host.id)

    {:ok, page} =
      Publication.save_draft(studio.operator.id, studio.org.id, %{
        "origins" => origins,
        "theme" => %{"name" => "Исходная форма " <> studio.org.slug}
      })

    {:ok, _} = Publication.mark_ready(studio.owner.id, studio.org.id, page.id, page.revision, nil)

    {:ok, _} =
      Publication.publish(studio.operator.id, studio.org.id, page.id, page.revision, "legacy")
  end

  {:error, :address_unavailable} =
    SiteAddresses.claim(other.operator.id, other.org.id, :subdomain, "LINE")

  {:ok, moved} = SiteAddresses.claim(actor, org, :subdomain, "moved")
  {:error, :address_not_ready} = SiteAddresses.set_primary(actor, org, moved.id)

  {:ok, %{ownership: :verified, dns: :verified, https: :verified}} =
    SiteAddresses.verify(actor, org, moved.id)

  forms =
    for slug <- ["classic", "classes"], into: %{} do
      {:ok, form} =
        Publication.create_form(owner, org, %{"name" => slug, "slug" => slug, "type" => "classic"})

      versions = if slug == "classic", do: ["A", "B"], else: ["Занятия"]

      {releases, revision} =
        Enum.map_reduce(versions, form.revision, fn name, revision ->
          theme = %{"name" => name}

          theme =
            if slug == "classic" do
              source = Path.join(dir, "background-#{String.downcase(name)}.jpg")
              {:ok, id} = Media.upload(owner, org, form.id, "background", File.read!(source))

              Map.merge(theme, %{
                "background_mode" => "photo",
                "media" => %{"background" => Media.frames(id)}
              })
            else
              theme
            end

          channels =
            if System.get_env("BOOKING_RELEASE_CHANNELS") == "1" and slug == "classic" do
              %{
                "analytics_enabled" => true,
                "consents" => [
                  %{
                    "purpose" => "analytics",
                    "required" => false,
                    "version" => "test",
                    "text" => "Статистика"
                  }
                ]
              }
            else
              %{}
            end

          {:ok, draft} =
            Publication.save_draft(
              actor,
              org,
              form.id,
              Map.merge(channels, %{"theme" => theme, "origins" => origins}),
              revision
            )

          {:ok, _} = Publication.mark_ready(owner, org, form.id, draft.revision, nil)
          {:ok, release} = Publication.publish(actor, org, form.id, draft.revision, slug <> name)
          {{name, release.version}, draft.revision}
        end)

      {:ok, draft} =
        Publication.save_draft(
          owner,
          org,
          form.id,
          %{"theme" => %{"name" => "Рабочий черновик"}},
          revision
        )

      {slug, %{id: form.id, versions: Map.new(releases), draft: draft.revision}}
    end

  {:ok, _} = Publication.set_primary(actor, org, forms["classic"].id)
  {:ok, other_page} = Publication.preview(other.owner.id, other.org.id)

  {:ok, private_asset} =
    Media.upload(
      other.owner.id,
      other.org.id,
      other_page.id,
      "background",
      File.read!(Path.join(dir, "background-a.jpg"))
    )

  File.write!(
    fixture_file,
    Jason.encode!(%{
      organization: org,
      forms: forms,
      day: line.day,
      branch: line.branch.id,
      moved: moved.id,
      other_branch: other.branch.id,
      private_asset: "/booking-media/other/#{other_page.id}/#{private_asset}/480"
    })
  )
end
