# Local-only browser acceptance server. Mail stays in the test directory.
defmodule Ritmica.BookingAppearanceMail do
  def deliver(%{address: address, id: id, text: text}) do
    if address == "stage3-owner@example.test" do
      path = System.fetch_env!("BOOKING_APPEARANCE_DIR")
      File.write!(Path.join(path, "owner-code"), text)
    end

    {:accepted, "booking-appearance-#{id}"}
  end
end

port = System.fetch_env!("BOOKING_HTTP_PORT")
Application.put_env(:ritmica, :mail_adapter, Ritmica.BookingAppearanceMail)
endpoint = Application.fetch_env!(:ritmica, RitmicaWeb.Endpoint)

Application.put_env(
  :ritmica,
  RitmicaWeb.Endpoint,
  Keyword.put(endpoint, :check_origin, ["http://127.0.0.1:#{port}"])
)

Code.require_file("serve.exs", __DIR__)

import Ritmica.SchedulingFixtures
import Ritmica.TestFixtures, only: [publish_site: 3]
alias Ritmica.{Catalog, Publication, Workplace}

Application.put_env(:ritmica, :site_address_verifier, Ritmica.TestSiteAddressVerifier)
dir = System.fetch_env!("BOOKING_APPEARANCE_DIR")
fixture = Path.join(dir, "fixture.json")

unless File.exists?(fixture) do
  studio = studio("booking-appearance")
  public!(studio)
  {:ok, _} = Workplace.provision_address(studio.owner.id, "stage3-owner@example.test")
  person = performer(studio, "Анна")

  {:ok, _} =
    Catalog.update_performer(studio.owner.id, studio.org.id, person.id, %{
      public_description: "Персональный тренер"
    })

  {:ok, _} =
    Catalog.update_service(studio.owner.id, studio.org.id, studio.service.id, %{
      public_description: "Занятие на реформере"
    })

  shift(studio, person)
  {:ok, _} = Publication.save_draft(studio.owner.id, studio.org.id, %{})
  {:ok, _} = publish_site(studio.operator, studio.owner, studio.org)

  {:ok, form} =
    Publication.create_form(studio.owner.id, studio.org.id, %{
      "name" => "Студия Линия",
      "slug" => "classic",
      "type" => "classic",
      "branch_ids" => [studio.branch.id]
    })

  {:ok, _} = Publication.mark_ready(studio.owner.id, studio.org.id, form.id, 1, nil)

  {:ok, _} =
    Publication.publish(studio.operator.id, studio.org.id, form.id, 1, "appearance-initial")

  File.write!(
    fixture,
    Jason.encode!(%{
      org: studio.org.id,
      operator: studio.operator.id,
      owner: studio.owner.id,
      form: form.id,
      day: studio.day,
      path: "/public/booking-appearance/f/classic"
    })
  )
end
