defmodule Ritmica.PermanentAddressCardLiveTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2, work_conn: 3]

  alias Ritmica.{Organizations, Publication, SiteAddresses}
  alias Ritmica.SiteAddresses.PermanentCheck
  alias RitmicaWeb.PermanentAddressCard

  @endpoint RitmicaWeb.Endpoint

  defmodule Verifier do
    def verify(address), do: Process.get({__MODULE__, address.id}, :ok)
  end

  setup do
    capture_workplace_mail()
    previous = Application.get_env(:ritmica, :permanent_address_verifier)
    Application.put_env(:ritmica, :permanent_address_verifier, Verifier)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :permanent_address_verifier, previous),
        else: Application.delete_env(:ritmica, :permanent_address_verifier)
    end)

    studio = provisioned_business("permanent-card")
    %{studio: studio, address: SiteAddresses.permanent(studio.org.id)}
  end

  test "operator and owner share one active check while online booking is off", %{
    studio: s,
    address: address
  } do
    operator_conn = work_conn(s.operator, "address-operator@example.test", "operator")
    {:ok, operator, _} = live(operator_conn, "/admin/companies/#{s.org.id}")
    operator |> element(".admin-tabs a", "Сайт и запись") |> render_click()
    operator |> element("#operator-change-domain") |> render_click()
    {owner, _, _} = open_owner(s)
    operator_card = "#operator-permanent-address-#{s.org.id}"
    owner_card = "#owner-permanent-address-#{s.org.id}"

    for {view, card} <- [{operator, operator_card}, {owner, owner_card}] do
      view |> element(card <> " button", "Проверить поддомен") |> render_click()
      assert has_element?(view, card <> " [role=status]", "Проверка поддомена в очереди.")
      assert has_element?(view, "#{card}-host[value='#{address.host}'][readonly]")

      assert has_element?(
               view,
               "#{card} [data-copy-field='#{String.trim_leading(card, "#")}-host']"
             )

      assert has_element?(view, "#{card} dd", "Подключается")
      assert has_element?(view, "#{card} dd", "Запись выключена")
      refute has_element?(view, "#{card}-url")
      refute has_element?(view, "#{card} a", "Открыть форму записи")
    end

    assert [job] = all_enqueued(worker: PermanentCheck, args: %{address_id: address.id})
    assert Repo.reload!(address).check_job_id == job.id
    refute :online_booking in Repo.reload!(s.org).enabled_blocks
  end

  test "a retry preserves the prior success and renders the reason and next attempt", %{
    studio: s,
    address: address
  } do
    {owner, conn, path} = open_owner(s)
    id = "owner-permanent-address-#{s.org.id}"
    job = Repo.get!(Oban.Job, address.check_job_id)
    assert :ok = PermanentCheck.perform(%{job | attempt: 1})
    assert %DateTime{} = verified = Repo.reload!(address).verified_at

    refresh(owner, id)
    assert has_element?(owner, "##{id} dd", "Адрес готов")

    job |> Ecto.Changeset.change(state: "completed") |> Repo.update!()

    address
    |> Repo.reload!()
    |> Ecto.Changeset.change(check_requested_at: DateTime.add(DateTime.utc_now(), -300))
    |> Repo.update!()

    owner |> element("##{id} button", "Проверить поддомен") |> render_click()
    assert [retry] = all_enqueued(worker: PermanentCheck, args: %{address_id: address.id})
    refute retry.id == job.id

    Process.put({Verifier, address.id}, {:retry, :dns_pending})
    assert {:error, :dns_pending} = PermanentCheck.perform(%{retry | attempt: 1})

    next = ~U[2030-01-02 12:30:00.000000Z]

    retry
    |> Ecto.Changeset.change(state: "retryable", attempt: 1, scheduled_at: next)
    |> Repo.update!()

    assert %{verified_at: ^verified, host: host, check_reason: "dns_pending"} =
             Repo.reload!(address)

    refresh(owner, id)
    {:ok, reopened, _} = live(conn, path)

    for view <- [owner, reopened] do
      assert has_element?(view, "##{id}-host[value='#{host}']")
      assert has_element?(view, "##{id} dd", "Запись DNS ещё не найдена.")

      assert has_element?(
               view,
               "##{id} dl > div",
               "Последняя успешная проверка#{timestamp(verified)}"
             )

      assert has_element?(view, "##{id} dd", "Ожидает запуска")
      assert has_element?(view, "##{id} dd", timestamp(next))
    end
  end

  test "withdrawal hides the root booking link but keeps the verified subdomain", %{
    studio: s,
    address: address
  } do
    assert :ok = PermanentCheck.perform(%{Repo.get!(Oban.Job, address.check_job_id) | attempt: 1})
    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:online_booking])
    assert {:ok, _} = Organizations.set_catalog_public(s.operator.id, s.org.id, true)
    assert {:ok, page} = Publication.save_draft(s.owner.id, s.org.id, %{})
    assert {:ok, _} = Publication.mark_ready(s.owner.id, s.org.id, page.revision)

    assert {:ok, _} =
             Publication.publish(s.owner.id, s.org.id, page.revision, "permanent-card-root")

    {owner, _, _} = open_owner(s)
    id = "owner-permanent-address-#{s.org.id}"
    url = "https://#{address.host}/"
    assert has_element?(owner, "##{id} a[href='#{url}']", "Открыть форму записи")
    assert has_element?(owner, "##{id}-url[value='#{url}']")
    assert has_element?(owner, "##{id} [data-copy-field='#{id}-url']", "Скопировать ссылку")
    assert {:ok, _} = Publication.unpublish(s.owner.id, s.org.id)

    refresh(owner, id)
    assert has_element?(owner, "##{id}-host[value='#{address.host}']")
    assert has_element?(owner, "##{id} dd", "Адрес готов")
    assert has_element?(owner, "##{id} dd", "Черновик")
    refute has_element?(owner, "##{id}-url")
    refute has_element?(owner, "##{id} a[href='#{url}']")
  end

  test "development shows the published local URL without DNS checks", %{
    studio: s,
    address: address
  } do
    for {key, value} <- [local_site_addresses: true, public_base_url: "http://127.0.0.1:4000"] do
      previous = Application.fetch_env(:ritmica, key)
      Application.put_env(:ritmica, key, value)

      on_exit(fn ->
        case previous do
          {:ok, old} -> Application.put_env(:ritmica, key, old)
          :error -> Application.delete_env(:ritmica, key)
        end
      end)
    end

    job = Repo.get!(Oban.Job, address.check_job_id)
    assert :ok = PermanentCheck.perform(%{job | attempt: 1})
    refute Repo.reload!(address).verified_at

    assert {:error, :local_mode} =
             SiteAddresses.request_permanent_check(s.owner.id, s.org.id, :owner)

    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:online_booking])
    assert {:ok, _} = Organizations.set_catalog_public(s.operator.id, s.org.id, true)
    assert {:ok, page} = Publication.save_draft(s.owner.id, s.org.id, %{})
    assert {:ok, _} = Publication.mark_ready(s.owner.id, s.org.id, page.revision)
    assert {:ok, _} = Publication.publish(s.owner.id, s.org.id, page.revision, "local-card")

    {owner, _, _} = open_owner(s)
    id = "owner-permanent-address-#{s.org.id}"
    url = "http://127.0.0.1:4000/public/#{s.org.slug}/form"
    assert has_element?(owner, "##{id}", "в режиме разработки")
    refute has_element?(owner, "##{id}-host")
    refute has_element?(owner, "##{id} [phx-click=verify-address]")
    refute has_element?(owner, "##{id} dt", "Подключение")
    assert has_element?(owner, "##{id}-url.work-input[readonly][value='#{url}']")
    assert has_element?(owner, "##{id} a[href='#{url}']")
    assert {:ok, _} = Publication.unpublish(s.owner.id, s.org.id)
    refresh(owner, id)
    refute has_element?(owner, "##{id}-url")
  end

  defp open_owner(s) do
    conn = staff_conn(s.owner, "address-owner@example.test")
    path = "/panel/companies/#{s.org.id}/network/settings/profile"
    {:ok, view, _} = live(conn, path)
    {view, conn, path}
  end

  defp refresh(view, id) do
    Phoenix.LiveView.send_update(view.pid, PermanentAddressCard, id: id, poll: true)
    render(view)
  end

  defp timestamp(value), do: Calendar.strftime(value, "%d.%m.%Y %H:%M UTC")
end
