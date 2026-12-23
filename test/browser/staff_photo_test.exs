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

    browser_env = [
      {"TEST_EMAIL", email},
      {"TEST_PASSWORD", password},
      {"LOCATION", "/panel/companies/#{s.org.id}/settings/locations?branch=#{s.branch.id}"},
      {"PROFILE", "/panel/companies/#{s.org.id}/network/team/#{person.id}"}
    ]

    run_browser(browser_env)

    if actual_storage? do
      assert [job] = all_enqueued(worker: Ritmica.Media.Worker)
      assert :ok = Ritmica.Media.Worker.perform(job)

      assert {:ok, %{active: asset, pending: nil}} =
               Ritmica.Media.status(s.owner.id, s.org.id, person.id)

      assert asset.crop["rotation"] == 0
      assert asset.mime_type == "image/jpeg"
      assert abs(asset.crop["width"] * 200 - asset.crop["height"] * 400) < 2
      assert asset.variants["admin"]["bytes"] <= 30_000
      assert asset.variants["client"]["bytes"] <= 1_000_000

      run_browser(
        browser_env ++
          [
            {"PHOTO_MODE", "recrop"},
            {"EXPECTED_CROP", Jason.encode!(asset.crop)}
          ]
      )

      assert {:ok, %{active: %{id: active_id}, pending: pending}} =
               Ritmica.Media.status(s.owner.id, s.org.id, person.id)

      assert active_id == asset.id
      assert pending.source_key == asset.source_key
      assert pending.crop != asset.crop

      assert :ok = perform_job(Ritmica.Media.Worker, %{org: s.org.id, id: pending.id})

      assert {:ok, %{active: recropped, pending: nil}} =
               Ritmica.Media.status(s.owner.id, s.org.id, person.id)

      assert recropped.source_key == asset.source_key
      assert recropped.id == pending.id
      assert recropped.variants["admin"]["bytes"] <= 30_000
      assert recropped.variants["client"]["bytes"] <= 1_000_000

      for key <- [
            asset.staging_key,
            asset.source_key
            | Enum.map(asset.variants, fn {_, variant} -> variant["key"] end) ++
                Enum.map(recropped.variants, fn {_, variant} -> variant["key"] end)
          ],
          is_binary(key),
          do: assert(:ok == Ritmica.Media.Storage.delete(key))
    end
  end

  defp run_browser(env) do
    {output, status} =
      System.cmd("node", ["test/browser/staff_photo.mjs"], stderr_to_stdout: true, env: env)

    assert status == 0, output
  end
end
