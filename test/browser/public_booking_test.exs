defmodule Ritmica.Browser.PublicBookingTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures

  @moduletag :browser
  @moduletag timeout: 90_000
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

    {:ok, _} = Ritmica.Publication.save_draft(s.owner.id, s.org.id, %{})
    {:ok, _} = Ritmica.TestFixtures.publish_site(s.operator, s.owner, s.org)

    {output, status} =
      System.cmd("node", ["test/browser/public_booking.mjs"], stderr_to_stdout: true)

    assert status == 0, output
  end
end
