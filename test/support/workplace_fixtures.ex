defmodule Ritmica.WorkplaceFixtures do
  use Oban.Testing, repo: Ritmica.Repo
  import ExUnit.Assertions
  import Ecto.Query, only: [from: 2]
  import ExUnit.Callbacks, only: [on_exit: 1]
  import Phoenix.ConnTest, only: [build_conn: 0]

  alias Ritmica.{Mail, Workplace}

  defmodule Adapter do
    def deliver(envelope) do
      send(self(), {:work_mail, envelope})
      {:accepted, "workplace-test"}
    end
  end

  def capture_workplace_mail do
    previous = Application.get_env(:ritmica, :mail_adapter)
    Application.put_env(:ritmica, :mail_adapter, Adapter)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :mail_adapter, previous),
        else: Application.delete_env(:ritmica, :mail_adapter)
    end)

    :ok
  end

  def staff_conn(account, email, extra_session \\ %{}) do
    work_conn(account, email, "staff", extra_session)
  end

  def operator_visit_conn(studio, email) do
    conn = work_conn(studio.operator, email, "operator")
    parent = Plug.Conn.get_session(conn, "workplace_operator")
    {:ok, visit} = Workplace.enter_organization(parent, studio.org.id)
    Plug.Conn.put_session(conn, "workplace_staff", visit)
  end

  def work_conn(account, email, purpose, extra_session \\ %{}) do
    assert {:ok, _} = Workplace.provision_address(account.id, email)
    browser = Workplace.random_token()
    assert {:ok, challenge} = Workplace.issue(email, purpose, browser, {127, 0, 0, 1})

    job =
      Enum.find(all_enqueued(worker: Mail.Worker), fn job ->
        delivery = Ritmica.Repo.get!(Ritmica.Mail.SystemDelivery, job.args["delivery_id"])
        delivery.system_purpose == "workplace_login" && delivery.system_key == challenge
      end)

    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{address: ^email, text: body}}
    [code] = Regex.run(~r/\b\d{6}\b/, body)
    assert {:ok, token} = Workplace.verify(purpose, browser, challenge, code)

    session =
      extra_session
      |> Map.put("workplace_#{purpose}", token)
      |> Map.put("workplace_browser", browser)

    Plug.Test.init_test_session(build_conn(), session)
  end

  def age_workplace_challenges(actor) do
    age = DateTime.add(DateTime.utc_now(), -61, :second)

    Ritmica.Repo.update_all(from(c in Workplace.Challenge, where: c.account_id == ^actor),
      set: [inserted_at: age]
    )
  end

  def shift_code(email) do
    job =
      Enum.find(all_enqueued(worker: Mail.Worker), fn job ->
        delivery = Ritmica.Repo.get!(Ritmica.Mail.SystemDelivery, job.args["delivery_id"])
        delivery.status == "pending"
      end)

    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{address: ^email, text: text}}
    assert text =~ "Код подтверждения массовой отмены"
    [code] = Regex.run(~r/\b\d{6}\b/, text)
    code
  end
end
