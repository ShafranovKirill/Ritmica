defmodule Ritmica.WorkplaceTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures

  alias Ritmica.{Identity, Mail, Workplace}

  @endpoint RitmicaWeb.Endpoint

  defmodule Adapter do
    def deliver(envelope) do
      send(self(), {:work_mail, envelope})
      {:accepted, "workplace-test"}
    end
  end

  setup do
    previous = Application.get_env(:ritmica, :mail_adapter)
    Application.put_env(:ritmica, :mail_adapter, Adapter)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :mail_adapter, previous),
        else: Application.delete_env(:ritmica, :mail_adapter)
    end)
  end

  test "work code is bound to the browser and purpose, and logout revokes the token" do
    s = studio("work-account")
    email = "owner@example.test"
    assert {:ok, _} = Workplace.provision_address(s.owner.id, email)
    browser = Workplace.random_token()

    assert {:ok, id} = Workplace.issue(email, "staff", browser, {127, 0, 0, 1})
    assert [job] = all_enqueued(worker: Mail.Worker)
    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{address: ^email, text: text}}

    [code] = Regex.run(~r/\b\d{6}\b/, text)
    assert {:error, :invalid_code} = Workplace.verify("staff", Workplace.random_token(), id, code)
    assert {:error, :invalid_code} = Workplace.verify("operator", browser, id, code)
    assert {:ok, token} = Workplace.verify("staff", browser, id, code)
    assert {:error, :invalid_code} = Workplace.verify("staff", browser, id, code)
    assert {:error, :unauthenticated} = Workplace.authenticate(token, "operator")
    assert {:ok, %{account_id: account}} = Workplace.authenticate(token, "staff")
    assert account == s.owner.id
    assert :ok = Workplace.revoke(token)
    assert {:error, :unauthenticated} = Workplace.authenticate(token, "staff")
  end

  test "a bulk operation code is tied to its actor and the preview digest" do
    s = studio("bulk-step-up")
    trainer = performer(s)
    shift(s, trainer)

    admin = account("Administrator")
    member = grant(s.owner, s.org, admin, :admin, [s.branch])
    assert {:ok, _} = Workplace.provision_address(admin.id, "bulk@example.test")

    alias Ritmica.ShiftCancellations
    actor = admin.id
    org = s.org.id

    assert {:error, :forbidden} =
             ShiftCancellations.preview(actor, org, s.branch.id, trainer.id, s.day)

    assert {:ok, _} = Identity.set_bulk_cancellation_access(s.owner.id, org, member.id, true)
    assert {:ok, preview} = ShiftCancellations.preview(actor, org, s.branch.id, trainer.id, s.day)
    browser = Workplace.random_token()

    assert {:ok, challenge} =
             ShiftCancellations.request_code(
               actor,
               org,
               preview.id,
               preview.digest,
               browser,
               {127, 0, 0, 1}
             )

    assert [job] = all_enqueued(worker: Mail.Worker)
    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{text: body}}
    [code] = Regex.run(~r/\b\d{6}\b/, body)

    assert {:error, :invalid_confirmation} =
             ShiftCancellations.confirm_code(
               actor,
               org,
               preview.id,
               "another-version",
               browser,
               challenge,
               code
             )

    assert {:ok, proof} =
             ShiftCancellations.confirm_code(
               actor,
               org,
               preview.id,
               preview.digest,
               browser,
               challenge,
               code
             )

    assert {:ok, _} = Identity.set_bulk_cancellation_access(s.owner.id, org, member.id, false)

    assert {:error, :forbidden} =
             ShiftCancellations.confirm(actor, org, preview.id, preview.digest, proof)
  end

  test "guest is redirected and an open visit loses access after revocation" do
    studio = studio("work-live")
    trainer = performer(studio)
    shift(studio, trainer)

    assert {:ok, [id]} =
             Ritmica.Bookings.book(studio.owner.id, studio.org.id, "live", studio.customer.id, [
               selection(studio, moment(studio, ~T[10:00:00]), trainer)
             ])

    org = studio.org.id
    path = "/admin/organizations/#{org}/visits/#{id}"
    assert redirected_to(get(build_conn(), path)) == "/admin/sign-in"

    admin = account("Desk")
    grant(studio.owner, studio.org, admin, :admin, [studio.branch])
    assert {:ok, _} = Workplace.provision_address(admin.id, "desk@example.test")
    browser = Workplace.random_token()

    assert {:ok, challenge} =
             Workplace.issue("desk@example.test", "staff", browser, {127, 0, 0, 1})

    assert [job] = all_enqueued(worker: Mail.Worker)
    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{text: body}}
    [code] = Regex.run(~r/\b\d{6}\b/, body)
    assert {:ok, token} = Workplace.verify("staff", browser, challenge, code)

    conn = Plug.Test.init_test_session(build_conn(), %{"workplace_staff" => token})
    assert {:ok, view, html} = live(conn, path)
    assert html =~ "Комментарий"

    assert view
           |> form("form#visit-comment-#{id}", %{"comment" => "Сохранено в LiveView"})
           |> render_submit() =~ "Комментарий сохранён"

    assert_push_event(view, "visit:saved", %{
      key: first_key,
      next_key: next_key,
      revision: revision
    })

    refute first_key == next_key

    assert render_submit(view, "save-comment", %{
             "revision" => Integer.to_string(revision),
             "key" => next_key,
             "comment" => "Уточнение"
           }) =~ "Комментарий сохранён"

    assert {:ok, %{comment: "Уточнение", revision: latest}} =
             Ritmica.Scheduling.Visit.get(admin.id, org, id)

    assert latest == revision + 1

    assert {:ok, _} = Identity.revoke_member(studio.owner.id, org, admin.id)
    assert_redirect(view, "/admin/sign-in")
  end
end
