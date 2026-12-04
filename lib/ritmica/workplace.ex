defmodule Ritmica.Workplace do
  @moduledoc "Staff and platform login with dedicated credentials and revocable browser sessions."

  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, EmailChallenges, Mail, Repo}
  alias Ritmica.Identity.{Account, Invitation, Membership}
  alias Ritmica.Mail.Crypto

  defmodule Credential do
    @moduledoc false
    use Ecto.Schema

    @primary_key {:account_id, :id, autogenerate: false}
    schema "workplace_credentials" do
      field(:address, :string, redact: true)
    end
  end

  defmodule Challenge do
    @moduledoc false
    use Ecto.Schema

    @primary_key {:id, :binary_id, autogenerate: false}
    schema "workplace_challenges" do
      field(:account_id, :id)
      field(:address_key, :binary, redact: true)
      field(:ip_key, :binary, redact: true)
      field(:browser_key, :binary, redact: true)
      field(:digest, :binary, redact: true)
      field(:purpose, :string)
      field(:tries, :integer, default: 0)
      field(:used_at, :utc_datetime_usec)
      field(:expires_at, :utc_datetime_usec)
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end
  end

  defmodule Session do
    @moduledoc false
    use Ecto.Schema

    @primary_key {:digest, :binary, autogenerate: false}
    schema "workplace_sessions" do
      field(:account_id, :id)
      field(:purpose, :string)
      field(:expires_at, :utc_datetime_usec)
      field(:revoked_at, :utc_datetime_usec)
    end
  end

  @purposes ~w(staff operator)
  @challenge_seconds 600
  @session_seconds 8 * 60 * 60

  @doc "Bind a known work address during trusted account provisioning."
  def provision_address(account_id, address) when is_integer(account_id) do
    with {:ok, address} <- EmailChallenges.normalize(address) do
      Repo.transact(fn ->
        with {:ok, account} <-
               Access.found(
                 Repo.one(from(a in Account, where: a.id == ^account_id, lock: "FOR UPDATE"))
               ),
             {:ok, credential} <-
               %Credential{account_id: account.id, address: address}
               |> change()
               |> unique_constraint(:address)
               |> unique_constraint(:account_id, name: :workplace_credentials_pkey)
               |> Repo.insert(),
             {:ok, _} <- Audit.record(account_id, nil, "workplace.address_provisioned") do
          {:ok, credential}
        end
      end)
    end
  end

  @doc false
  def find_or_provision(address, name) do
    with {:ok, address} <- EmailChallenges.normalize(address) do
      Repo.transact(fn ->
        Repo.query!(
          "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))",
          ["workplace:provision:" <> address],
          log: false
        )

        case Repo.get_by(Credential, address: address) do
          %Credential{account_id: account_id} ->
            {:ok, account_id}

          nil ->
            with {:ok, account} <- Ritmica.Identity.create_account(%{name: name}),
                 {:ok, _} <- provision_address(account.id, address),
                 do: {:ok, account.id}
        end
      end)
    end
  end

  def issue(address, purpose, browser, ip)
      when purpose in @purposes and is_binary(browser) and byte_size(browser) == 43 do
    issue_for(address, purpose, browser, ip, nil)
  end

  def issue(_, _, _, _), do: {:error, :invalid_input}

  defp issue_for(address, purpose, browser, ip, actor) do
    with true <- Crypto.configured?(),
         {:ok, address} <- EmailChallenges.normalize(address) do
      address_key = Crypto.digest("workplace:address", address)
      ip_key = Crypto.digest("workplace:ip", :erlang.term_to_binary(ip))
      browser_key = Crypto.digest("workplace:browser", browser)

      Repo.transact(fn ->
        for key <- Enum.sort([address_key, ip_key]) do
          Repo.query!(
            "SELECT pg_advisory_xact_lock(hashtextextended(encode($1::bytea, 'hex'), 0))",
            [key],
            log: false
          )
        end

        now = DateTime.utc_now()

        with :ok <- issuance_budget(address_key, ip_key, now) do
          issue_challenge(address, address_key, ip_key, browser_key, purpose, now, actor)
        end
      end)
    else
      false -> {:error, :email_unavailable}
      error -> error
    end
  end

  def verify(purpose, browser, id, code)
      when purpose in @purposes and is_binary(browser) and byte_size(browser) == 43 and
             is_binary(code) and byte_size(code) == 6 do
    if Crypto.configured?() do
      verify_challenge(purpose, browser, id, code)
    else
      {:error, :invalid_code}
    end
  end

  def verify(_, _, _, _), do: {:error, :invalid_code}

  @doc false
  def issue_confirmation(actor, scope, browser, ip)
      when is_integer(actor) and is_binary(browser) and byte_size(browser) == 43 do
    with true <- Crypto.configured?(),
         %Credential{address: address} <- Repo.get(Credential, actor),
         true <- eligible?(actor, "staff") do
      purpose = confirmation_purpose(actor, scope)
      issue_for(address, purpose, browser, ip, actor)
    else
      _ -> {:error, :strong_confirmation_required}
    end
  end

  def issue_confirmation(_, _, _, _), do: {:error, :invalid_input}

  @doc false
  def confirm_code(actor, scope, browser, id, code)
      when is_integer(actor) and is_binary(browser) and byte_size(browser) == 43 and
             is_binary(code) and byte_size(code) == 6 do
    if Crypto.configured?() do
      verify_challenge(confirmation_purpose(actor, scope), browser, id, code)
    else
      {:error, :invalid_code}
    end
  end

  def confirm_code(_, _, _, _, _), do: {:error, :invalid_code}

  @doc false
  def confirmed?(actor, scope, proof) when is_binary(proof) and byte_size(proof) <= 1_024 do
    purpose = confirmation_purpose(actor, scope)

    match?(
      {:ok, {^actor, ^purpose}},
      Phoenix.Token.verify(RitmicaWeb.Endpoint, "workplace operation", proof, max_age: 300)
    )
  end

  def confirmed?(_, _, _), do: false

  defp confirmation_purpose(actor, scope) do
    value = :erlang.term_to_binary({actor, scope}, [:deterministic])
    "confirm:" <> Base.url_encode64(:crypto.hash(:sha256, value), padding: false)
  end

  def authenticate(token, purpose)
      when purpose in @purposes and is_binary(token) and byte_size(token) == 43 do
    digest = session_digest(token)
    now = DateTime.utc_now()

    query =
      from(s in Session,
        where:
          s.digest == ^digest and s.purpose == ^purpose and
            is_nil(s.revoked_at) and s.expires_at > ^now
      )

    case Repo.one(query) do
      %Session{account_id: actor} = session ->
        if eligible?(actor, purpose), do: {:ok, session}, else: {:error, :unauthenticated}

      _ ->
        {:error, :unauthenticated}
    end
  end

  def authenticate(_, _), do: {:error, :unauthenticated}

  def revoke(token) when is_binary(token) and byte_size(token) == 43 do
    digest = session_digest(token)

    Repo.update_all(from(s in Session, where: s.digest == ^digest and is_nil(s.revoked_at)),
      set: [revoked_at: DateTime.utc_now()]
    )

    Phoenix.PubSub.broadcast(Ritmica.PubSub, session_topic(token), :workplace_access_changed)
  end

  def revoke(_), do: :ok

  def session_topic(token), do: "workplace:session:" <> Base.url_encode64(session_digest(token))
  def access_topic(actor), do: "workplace:access:#{actor}"
  def random_token, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  @doc false
  def invitation_recipient(invitation, token, organization) do
    case Repo.get(Credential, invitation.account_id) do
      %Credential{address: address} ->
        url =
          RitmicaWeb.Endpoint.url()
          |> URI.parse()
          |> Map.put(:path, "/admin/invite")
          |> URI.append_query(URI.encode_query(%{token: token}))
          |> URI.to_string()

        body =
          "Вас пригласили в кабинет #{organization.name}. Для принятия войдите под рабочим адресом: #{url}"

        Mail.enqueue(
          :workplace_invite,
          invitation.id,
          address,
          "Приглашение в Ritmica",
          body,
          Phoenix.HTML.Safe.to_iodata(Phoenix.HTML.html_escape(body)) |> IO.iodata_to_binary(),
          expires_at: invitation.expires_at,
          guard: %{"workplace_invitation_id" => invitation.id}
        )

      nil ->
        Ritmica.EmailIdentity.invite(invitation, token, organization)
    end
  end

  @doc false
  def invitation_current?(id) do
    now = DateTime.utc_now()

    Repo.exists?(
      from(i in Invitation,
        where:
          i.id == ^id and is_nil(i.revoked_at) and is_nil(i.accepted_at) and i.expires_at > ^now
      )
    )
  end

  def challenge_current?(id) do
    now = DateTime.utc_now()

    Repo.exists?(
      from(c in Challenge, where: c.id == ^id and is_nil(c.used_at) and c.expires_at > ^now)
    )
  end

  defp issuance_budget(address_key, ip_key, now) do
    since = DateTime.add(now, -@challenge_seconds, :second)
    cooldown = DateTime.add(now, -60, :second)
    recent = from(c in Challenge, where: c.inserted_at > ^since)

    if Repo.aggregate(from(c in recent, where: c.address_key == ^address_key), :count) >= 4 or
         Repo.aggregate(from(c in recent, where: c.ip_key == ^ip_key), :count) >= 20 or
         Repo.exists?(
           from(c in recent, where: c.address_key == ^address_key and c.inserted_at > ^cooldown)
         ) do
      {:error, :rate_limited}
    else
      :ok
    end
  end

  defp issue_challenge(address, address_key, ip_key, browser_key, purpose, now, expected_actor) do
    id = Ecto.UUID.generate()
    code = random_code()
    expires_at = DateTime.add(now, @challenge_seconds, :second)

    account_id =
      Repo.one(from(c in Credential, where: c.address == ^address, select: c.account_id))

    account_id =
      if account_id && (is_nil(expected_actor) or expected_actor == account_id) &&
           eligible?(account_id, purpose),
         do: account_id

    Repo.update_all(
      from(c in Challenge,
        where:
          c.address_key == ^address_key and
            c.browser_key == ^browser_key and c.purpose == ^purpose and is_nil(c.used_at)
      ),
      set: [used_at: now]
    )

    with {:ok, _} <-
           Repo.insert(%Challenge{
             id: id,
             account_id: account_id,
             address_key: address_key,
             ip_key: ip_key,
             browser_key: browser_key,
             digest: Crypto.digest("workplace:code:" <> id, code),
             purpose: purpose,
             expires_at: expires_at
           }),
         :ok <- send_code(account_id, id, address, code, expires_at, purpose) do
      {:ok, id}
    end
  end

  defp send_code(nil, _, _, _, _, _), do: :ok

  defp send_code(_actor, id, address, code, expires_at, purpose) do
    text =
      if String.starts_with?(purpose, "confirm:"),
        do: "Код подтверждения массовой отмены: #{code}. Код действует 10 минут.",
        else: "Ваш код входа в рабочий кабинет Ritmica: #{code}. Код действует 10 минут."

    with {:ok, _} <-
           Mail.enqueue(
             :workplace_login,
             id,
             address,
             "Рабочий вход в Ritmica",
             text,
             "<p>#{text}</p>",
             expires_at: expires_at,
             guard: %{"workplace_challenge_id" => id}
           ),
         do: :ok
  end

  defp verify_challenge(purpose, browser, id, code) do
    with {:ok, id} <- Ecto.UUID.cast(id) do
      browser_key = Crypto.digest("workplace:browser", browser)
      now = DateTime.utc_now()

      Repo.transact(fn ->
        query =
          from(c in Challenge,
            where:
              c.id == ^id and c.purpose == ^purpose and
                c.browser_key == ^browser_key and c.tries < 5 and is_nil(c.used_at) and
                c.expires_at > ^now,
            lock: "FOR UPDATE"
          )

        case Repo.one(query) do
          %Challenge{} = challenge -> check_code(challenge, code, now)
          nil -> {:ok, :invalid}
        end
      end)
      |> case do
        {:ok, :invalid} -> {:error, :invalid_code}
        result -> result
      end
    else
      :error -> {:error, :invalid_code}
    end
  end

  defp check_code(challenge, code, now) do
    digest = Crypto.digest("workplace:code:" <> challenge.id, code)

    if (Plug.Crypto.secure_compare(challenge.digest, digest) and challenge.account_id) &&
         eligible?(challenge.account_id, challenge.purpose) do
      with {:ok, _} <- Repo.update(change(challenge, used_at: now)) do
        accept_challenge(challenge, now)
      end
    else
      with {:ok, _} <- Repo.update(change(challenge, tries: challenge.tries + 1)),
           do: {:ok, :invalid}
    end
  end

  defp accept_challenge(%Challenge{purpose: "confirm:" <> _} = challenge, _) do
    {:ok,
     Phoenix.Token.sign(
       RitmicaWeb.Endpoint,
       "workplace operation",
       {challenge.account_id, challenge.purpose}
     )}
  end

  defp accept_challenge(challenge, now) do
    token = random_token()

    with {:ok, session} <-
           Repo.insert(%Session{
             digest: session_digest(token),
             account_id: challenge.account_id,
             purpose: challenge.purpose,
             expires_at: DateTime.add(now, @session_seconds, :second)
           }),
         {:ok, _} <- Audit.record(session.account_id, nil, "workplace.login"),
         :ok <- audit_staff_login(session) do
      {:ok, token}
    end
  end

  defp audit_staff_login(%{purpose: "staff", account_id: actor}) do
    with {:ok, organizations} <- Ritmica.Organizations.list_for_account(actor) do
      Enum.reduce_while(organizations, :ok, fn org, :ok ->
        case Audit.record(actor, org.id, "workplace.staff_login") do
          {:ok, _} -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
    end
  end

  defp audit_staff_login(_), do: :ok

  defp eligible?(actor, "confirm:" <> _), do: eligible?(actor, "staff")
  defp eligible?(actor, "operator"), do: Access.operator(actor) == :ok

  defp eligible?(actor, "staff") do
    now = DateTime.utc_now()

    Repo.exists?(from(m in Membership, where: m.account_id == ^actor and is_nil(m.revoked_at))) or
      Repo.exists?(
        from(i in Invitation,
          where:
            i.account_id == ^actor and
              is_nil(i.accepted_at) and is_nil(i.revoked_at) and i.expires_at > ^now
        )
      )
  end

  defp session_digest(token), do: :crypto.hash(:sha256, token)

  defp random_code do
    <<value::32>> = :crypto.strong_rand_bytes(4)

    if value < 4_294_000_000,
      do: String.pad_leading(Integer.to_string(rem(value, 1_000_000)), 6, "0"),
      else: random_code()
  end
end
