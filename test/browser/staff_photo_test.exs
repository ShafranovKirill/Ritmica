defmodule Ritmica.Browser.StaffPhotoTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo

  @moduletag :browser
  @moduletag timeout: 90_000

  test "staff photo crop supports keyboard and mobile dialogs without losing form focus" do
    s = Ritmica.SchedulingFixtures.provisioned_studio("staff-photo-browser")
    person = Ritmica.SchedulingFixtures.performer(s)
    email = "staff-photo-browser@example.test"
    password = Ritmica.Workplace.random_token()
    {:ok, _} = Ritmica.Workplace.provision_staff_password(s.owner.id, s.org.id, email, password)

    actual_storage? = System.get_env("RITMICA_BROWSER_MEDIA") == "1"
    if actual_storage?, do: assert(:ok == Ritmica.Media.S3.ensure_bucket())

    {output, status} =
      System.cmd("node", ["test/browser/staff_photo.mjs"],
        stderr_to_stdout: true,
        env: [
          {"TEST_EMAIL", email},
          {"TEST_PASSWORD", password},
          {"PROFILE", "/panel/companies/#{s.org.id}/network/team/#{person.id}"}
        ]
      )

    assert status == 0, output

    if actual_storage? do
      assert [job] = all_enqueued(worker: Ritmica.Media.Worker)
      assert :ok = Ritmica.Media.Worker.perform(job)

      assert {:ok, %{active: asset, pending: nil}} =
               Ritmica.Media.status(s.owner.id, s.org.id, person.id)

      assert asset.crop["rotation"] == 90
      assert asset.variants["admin"]["bytes"] <= 30_000
      assert asset.variants["client"]["bytes"] <= 1_000_000

      for key <- [
            asset.staging_key,
            asset.source_key | Enum.map(asset.variants, fn {_, variant} -> variant["key"] end)
          ],
          is_binary(key),
          do: assert(:ok == Ritmica.Media.Storage.delete(key))
    end
  end
end
