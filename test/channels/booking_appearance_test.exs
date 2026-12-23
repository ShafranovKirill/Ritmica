defmodule Ritmica.BookingAppearanceTest do
  use Ritmica.DataCase, async: false
  import Plug.Conn, only: [put_req_header: 3, get_resp_header: 2]
  import Phoenix.ConnTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  alias Ritmica.Publication
  alias Ritmica.Publication.Media

  @endpoint RitmicaWeb.Endpoint

  setup do: capture_workplace_mail()

  test "branding stores canonical contact numbers and rejects incomplete Russian numbers" do
    s = studio("contact-format")
    public!(s)
    page = form(s, "contacts")

    save = fn phone, revision ->
      Publication.save_draft(
        s.owner.id,
        s.org.id,
        page.id,
        %{"theme" => %{"phone" => phone}},
        revision
      )
    end

    assert {:ok, _} = save.("8 (912) 112-21-23", 1)
    assert Repo.get!(Publication.Page, page.id).draft["theme"]["phone"] == "+79121122123"
    assert {:error, {:invalid_branding, %{"phone" => _}}} = save.("+79121122", 2)
  end

  test "photos are private until release, survive replacement and rollback, and close on withdrawal" do
    s = studio("photo-version")
    other = studio("photo-other")
    public!(s)
    public!(other)

    first = form(s, "first")
    second = form(other, "second")
    org = s.org.id
    actor = s.owner.id
    photo = photo()
    assert {:ok, old} = Media.upload(actor, org, first.id, "background", photo)
    assert {:ok, cover} = Publication.upload_cover(actor, org, first.id, photo, nil)
    assert {:ok, {^photo, frame}} = Publication.cover_original(actor, org, first.id, cover)
    assert {:ok, replacement} = Publication.upload_cover(actor, org, first.id, photo, frame)
    refute replacement == cover
    assert {:error, _} = Publication.cover_original(other.owner.id, org, first.id, cover)
    assert {:error, _} = Publication.upload_cover(actor, org, first.id, photo, %{})
    assert {:ok, {^photo, ^frame}} = Publication.cover_original(actor, org, first.id, cover)
    assert {:ok, fresh} = Media.upload(actor, org, first.id, "background", photo)

    assert {:error, :invalid_image} =
             Media.upload(actor, org, first.id, "background", <<255, 216, 255, 0>>)

    assert {:error, :unsupported_format} =
             Media.upload(actor, org, first.id, "background", "<svg/>")

    assert {:error, :too_small} =
             Media.upload(actor, org, first.id, "background", photo("320x180"))

    old_url = "/booking-media/#{s.org.slug}/#{first.id}/#{old}/480"
    fresh_url = "/booking-media/#{s.org.slug}/#{first.id}/#{fresh}/480"
    private_url = "/panel/companies/#{org}/booking-media/#{first.id}/#{old}/480"
    owner = staff_conn(s.owner, "media-owner@example.test")
    outsider = staff_conn(other.owner, "media-other@example.test")

    assert response(get(build_conn(), old_url), 404)
    assert response(get(build_conn(), private_url), 404)
    assert response(get(outsider, private_url), 404)
    assert <<"RIFF", _::32, "WEBP", _::binary>> = response(get(owner, private_url), 200)

    assert {:error, :invalid_media} =
             Publication.save_draft(other.owner.id, other.org.id, second.id, theme(old, cover), 1)

    assert {:ok, _} = Publication.save_draft(actor, org, first.id, theme(old, cover), 1)
    performer(s)
    publish_site(s.operator, s.owner, s.org)
    assert {:ok, _} = Publication.mark_ready(actor, org, first.id, 2, nil)
    assert {:ok, release} = Publication.publish(s.operator.id, org, first.id, 2, "one")

    {:ok, plan} = Publication.plan_legacy_transition(s.operator.id, org)

    assert {:error, {:blocked, [:choose_image]}} =
             Publication.switch_booking_page(s.operator.id, org, first.id, plan.fingerprint)

    assert response(get(build_conn(), old_url), 200)
    assert response(get(build_conn(), fresh_url), 404)
    assert response(get(build_conn(), String.replace(old_url, s.org.slug, other.org.slug)), 404)

    path = "/public/#{s.org.slug}/f/first"
    assert html_response(html_get(path <> "?embed=inline"), 200) =~ old_url

    assert {:ok, _} = Publication.save_draft(actor, org, first.id, theme(fresh, cover), 2)
    assert {:ok, _} = Publication.mark_ready(actor, org, first.id, 3, nil)
    assert {:ok, _} = Publication.publish(s.operator.id, org, first.id, 3, "two")
    assert html_response(html_get(path), 200) =~ fresh_url
    assert response(get(build_conn(), old_url), 404)

    assert {:ok, _} = Publication.save_draft(actor, org, first.id, theme(nil, cover), 3)
    preview = "/panel/companies/#{org}/booking-preview/#{first.id}"
    assert html_response(get(owner, preview <> "?revision=4"), 200) =~ "booking-photo-cover"
    refute get(owner, preview <> "?revision=4").resp_body =~ "booking-photo-band"
    assert html_response(get(owner, preview <> "?revision=3"), 404) =~ "актуальный черновик"
    assert html_response(get(outsider, preview), 404)
    assert get_resp_header(get(owner, preview), "cache-control") == ["no-store"]
    assert html_response(html_get(path), 200) =~ fresh_url

    assert {:ok, _} = Publication.mark_ready(actor, org, first.id, 4, nil)
    assert {:ok, _} = Publication.publish(s.operator.id, org, first.id, 4, "chosen")
    {:ok, plan} = Publication.plan_legacy_transition(s.operator.id, org)

    assert {:ok, _} =
             Publication.switch_booking_page(s.operator.id, org, first.id, plan.fingerprint)

    assert html_response(html_get(path), 200) =~ cover
    refute html_response(html_get(path), 200) =~ fresh_url
    assert {:ok, _} = Publication.rollback(s.operator.id, org, first.id, release.version)
    assert html_response(html_get(path), 200) =~ old_url
    assert {:ok, _} = Publication.unpublish(s.operator.id, org, first.id)
    assert response(get(build_conn(), old_url), 404)
  end

  test "cleanup keeps saved media and only discards expired unreferenced uploads" do
    s = studio("photo-cleanup")
    public!(s)
    page = form(s, "cleanup")
    photo = photo()
    assert {:ok, keep} = Media.upload(s.owner.id, s.org.id, page.id, "background", photo)
    assert {:ok, abandon} = Media.upload(s.owner.id, s.org.id, page.id, "background", photo)
    assert {:ok, recent} = Media.upload(s.owner.id, s.org.id, page.id, "background", photo)
    assert {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, page.id, theme(keep, nil), 1)
    old = DateTime.add(DateTime.utc_now(), -31, :day)
    Repo.update!(Ecto.Changeset.change(Repo.get!(Media, keep), attached_at: old))
    Repo.update!(Ecto.Changeset.change(Repo.get!(Media, abandon), inserted_at: old))

    Ritmica.Publication.MediaPrune.perform(%Oban.Job{})

    assert Repo.get(Media, keep)
    assert Repo.get(Media, recent)
    refute Repo.get(Media, abandon)
  end

  test "processed logo replaces an inline logo only in the released revision" do
    s = studio("logo-version")
    public!(s)
    page = form(s, "logo")
    org = s.org.id
    actor = s.owner.id
    png = System.cmd("convert", ["-size", "512x512", "xc:none", "PNG:-"]) |> elem(0)
    inline = "data:image/png;base64," <> Base.encode64(png)
    path = "/public/#{s.org.slug}/f/logo"

    assert {:ok, _} =
             Publication.save_draft(actor, org, page.id, %{"theme" => %{"logo" => inline}}, 1)

    performer(s)
    publish_site(s.operator, s.owner, s.org)
    assert {:ok, _} = Publication.mark_ready(actor, org, page.id, 2, nil)
    assert {:ok, _} = Publication.publish(s.operator.id, org, page.id, 2, "legacy-logo")
    assert html_response(html_get(path), 200) =~ inline

    assert {:error, :too_large} =
             Media.upload(
               actor,
               org,
               page.id,
               "logo",
               :binary.copy(<<0>>, Ritmica.Publication.Appearance.logo_max_bytes() + 1)
             )

    assert {:ok, _} =
             Media.upload(actor, org, page.id, "logo", photo("640x360"))

    assert {:ok, logo} = Media.upload(actor, org, page.id, "logo", png)
    private = "/panel/companies/#{org}/booking-media/#{page.id}/#{logo}/480"
    published = "/booking-media/#{s.org.slug}/#{page.id}/#{logo}/480"
    owner = staff_conn(s.owner, "logo-owner@example.test")
    assert <<"RIFF", _::32, "WEBP", _::binary>> = response(get(owner, private), 200)
    assert response(get(build_conn(), published), 404)

    content = %{
      "theme" => %{"media" => %{"logo" => Ritmica.Publication.Appearance.frames(logo, "logo")}}
    }

    assert {:ok, _} = Publication.save_draft(actor, org, page.id, content, 2)
    assert html_response(html_get(path), 200) =~ inline
    assert {:ok, _} = Publication.mark_ready(actor, org, page.id, 3, nil)
    assert {:ok, _} = Publication.publish(s.operator.id, org, page.id, 3, "processed-logo")
    assert html_response(html_get(path), 200) =~ published
    assert response(get(build_conn(), published), 200)
  end

  test "a saved overlength studio name survives unrelated edits and must meet the limit when changed" do
    s = studio("brand-legacy")
    public!(s)
    page = form(s, "brand")
    legacy = String.duplicate("Я", 101)
    record = Repo.get!(Publication.Page, page.id)
    previous = put_in(record.draft, ["theme", "name"], legacy)
    Repo.update!(Ecto.Changeset.change(record, draft: previous))

    assert {:ok, saved} =
             Publication.save_draft(
               s.owner.id,
               s.org.id,
               page.id,
               %{"theme" => %{"name" => legacy, "color" => "#F2C2F3"}},
               1
             )

    assert saved.content["theme"]["name"] == legacy

    assert {:error, {:invalid_branding, %{"name" => _}}} =
             Publication.save_draft(
               s.owner.id,
               s.org.id,
               page.id,
               %{"theme" => %{"name" => legacy <> "Я"}},
               2
             )

    assert {:ok, _} =
             Publication.save_draft(
               s.owner.id,
               s.org.id,
               page.id,
               %{
                 "theme" => %{
                   "name" => String.duplicate("Я", 100),
                   "description" => String.duplicate("я", 500)
                 }
               },
               2
             )
  end

  defp form(s, slug) do
    {:ok, form} =
      Publication.create_form(s.owner.id, s.org.id, %{
        "name" => slug,
        "slug" => slug,
        "type" => "classic",
        "branch_ids" => [s.branch.id]
      })

    form
  end

  defp theme(background, cover) do
    media =
      for {kind, id} <- [{"background", background}, {"cover", cover}], id, into: %{} do
        {kind, Ritmica.Publication.Appearance.frames(id)}
      end

    %{"theme" => %{"background_color" => "#e0e0e0", "media" => media}}
  end

  defp photo(size \\ "800x450") do
    {png, 0} = System.cmd("convert", ["-size", size, "gradient:red-blue", "png:-"])
    png
  end

  defp html_get(path), do: build_conn() |> put_req_header("accept", "text/html") |> get(path)
end
