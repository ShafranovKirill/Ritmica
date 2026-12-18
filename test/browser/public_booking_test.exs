defmodule Ritmica.Browser.PublicBookingTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures

  @moduletag :browser
  @moduletag timeout: 90_000
  test "public booking mounts once inside the bilingual modal" do
    s = studio("browser-booking")
    public!(s)
    performer(s)
    {:ok, _} = Ritmica.Publication.save_draft(s.owner.id, s.org.id, %{})
    {:ok, _} = Ritmica.TestFixtures.publish_site(s.operator, s.owner, s.org)

    {output, status} =
      System.cmd("node", ["test/browser/public_booking.mjs"], stderr_to_stdout: true)

    assert status == 0, output
  end
end
