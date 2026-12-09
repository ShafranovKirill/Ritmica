defmodule Ritmica.EmailChallenges.Attempt do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: false}
  schema "email_challenges" do
    field(:flow_id, :id)
    field(:organization_id, :id)
    field(:account_id, :id)
    field(:purpose, :string)
    field(:address_key, :binary, redact: true)
    field(:ip_key, :binary, redact: true)
    field(:address_payload, :binary, redact: true)
    field(:digest, :binary, redact: true)
    field(:context, :map, redact: true)
    field(:deliverable, :boolean)
    field(:status, :string)
    field(:tries, :integer, default: 0)
    field(:expires_at, :utc_datetime_usec)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end

defmodule Ritmica.EmailChallenges.Failure do
  @moduledoc false
  use Ecto.Schema

  @schema_prefix "public"
  schema "email_challenge_failures" do
    field(:address_key, :binary, redact: true)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end

defmodule Ritmica.EmailChallenges do
  @moduledoc "Browser-bound email challenges with transactionally enforced issuance and verification budgets."

  import Ecto.Query
  import Ecto.Changeset

  alias Ritmica.{EmailAudit, Mail, OrganizationJobs, Repo}
  alias Ritmica.Identity.Account
  alias Ritmica.EmailChallenges.{Attempt, Failure}
  alias Ritmica.ClientLogin.Attempt, as: ProviderAttempt
  alias Ritmica.ClientLogin.Flow
  alias Ritmica.Mail.Crypto

  defmodule Budget do
    @moduledoc false
    use Ecto.Schema
    @schema_prefix "platform"
    @primary_key {:id, :binary_id, autogenerate: false}
    schema "email_challenge_budget" do
      field(:address_key, :binary, redact: true)
      field(:ip_key, :binary, redact: true)
      field(:inserted_at, :utc_datetime_usec)
    end
  end

  @window 600
  @cooldown 60
  @purpose_text %{
    "service_contact" =>
      {"Подтвердите адрес в Ritmica", "Подтверждение адреса для сервисных писем"},
    "email_register" => {"Подтвердите адрес в Ritmica", "Подтверждение регистрации"},
    "email_link" => {"Подтвердите адрес в Ritmica", "Добавление адреса входа"},
    "email_login" => {"Ваш код входа в Ritmica", "Вход в Ritmica"},
    "email_recover" => {"Восстановление доступа к Ritmica", "Восстановление доступа"},
    "email_change_old" => {"Подтвердите адрес в Ritmica", "Подтверждение смены адреса входа"},
    "email_change_new" => {"Подтвердите адрес в Ritmica", "Подтверждение нового адреса входа"}
  }

  def normalize(address) do
    with {:ok, _, normalized} <- parse(address), do: {:ok, normalized}
  end

  def parse(address) when is_binary(address) and byte_size(address) <= 1024 do
    if String.valid?(address) do
      original = String.trim(address)

      if byte_size(original) <= 254 and valid_address?(original) do
        {:ok, original, String.downcase(original, :ascii)}
      else
        {:error, :invalid_email}
      end
    else
      {:error, :invalid_email}
    end
  end

  def parse(_), do: {:error, :invalid_email}

  defp valid_address?(address) do
    case String.split(address, "@") do
      [local, domain] when byte_size(local) in 1..64 ->
        Regex.match?(
          ~r/\A[A-Za-z0-9!#$%&'*+\/=\?^_`{|}~-]+(?:\.[A-Za-z0-9!#$%&'*+\/=\?^_`{|}~-]+)*\z/,
          local
        ) and
          Regex.match?(
            ~r/\A(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\z/,
            domain
          )

      _ ->
        false
    end
  end

  def issue(scope, purpose, address, ip, deliverable, context \\ %{})
      when is_map_key(@purpose_text, purpose) and is_boolean(deliverable) do
    with true <- Crypto.configured?(),
         {:ok, original, normalized} <- parse(address) do
      address_key = Crypto.digest("email:address", normalized)
      ip_key = Crypto.digest("email:ip", :erlang.term_to_binary(ip))

      Repo.transact(fn ->
        lock_keys([
          {:address, address_key},
          {:ip, ip_key},
          {:flow, scope.flow_id},
          {:org, scope.organization_id}
        ])

        now = DateTime.utc_now()

        with :ok <- issue_budget(scope, purpose, address_key, ip_key, now),
             {:ok, attempt} <-
               create_attempt(
                 scope,
                 purpose,
                 original,
                 address_key,
                 ip_key,
                 deliverable,
                 context,
                 now
               ) do
          {:ok, %{id: attempt.id, retry_after: @cooldown}}
        end
      end)
    else
      false -> {:error, :email_unavailable}
      error -> error
    end
  end

  @doc false
  def audit_rate_limit({:error, {:rate_limited, _}} = result, form, token, purpose) do
    Ritmica.ClientLogin.with_flow(form, token, fn flow, _, _ ->
      EmailAudit.record(flow.account_id, flow.organization_id, nil, purpose, "rate_limited")
    end)

    result
  end

  def audit_rate_limit(result, _, _, _), do: result

  @doc false
  def organization_budget(org, now) do
    key = "client-login:organization:" <> Integer.to_string(org)
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [key], log: false)
    since = DateTime.add(now, -60, :second)

    provider_attempts =
      from(a in ProviderAttempt,
        join: f in Flow,
        on: f.id == a.flow_id,
        where: f.organization_id == ^org and a.inserted_at > ^since,
        select: %{inserted_at: a.inserted_at}
      )

    all_attempts =
      from(a in Attempt,
        where: a.organization_id == ^org and a.inserted_at > ^since,
        select: %{inserted_at: a.inserted_at},
        union_all: ^provider_attempts
      )

    remaining(from(a in subquery(all_attempts)), 30, 60, now)
  end

  defp issue_budget(scope, purpose, address, ip, now) do
    earliest = DateTime.add(now, -@window, :second)
    recent = from(a in Attempt, where: a.inserted_at > ^earliest)
    shared = from(a in Budget, where: a.inserted_at > ^earliest)

    limits = [
      {from(a in shared, where: a.address_key == ^address), 4, @window},
      {from(a in recent, where: a.flow_id == ^scope.flow_id), 6, @window},
      {from(a in shared, where: a.ip_key == ^ip), 20, @window},
      {from(a in recent, where: a.flow_id == ^scope.flow_id and a.purpose == ^purpose), 1,
       @cooldown}
    ]

    seconds =
      Enum.map(limits, fn {query, count, window} -> remaining(query, count, window, now) end)

    case Enum.max([organization_budget(scope.organization_id, now) | seconds]) do
      0 -> :ok
      retry_after -> {:error, {:rate_limited, retry_after}}
    end
  end

  defp remaining(query, count, seconds, now) do
    since = DateTime.add(now, -seconds, :second)

    case Repo.one(
           from(a in query,
             where: a.inserted_at > ^since,
             order_by: [desc: a.inserted_at],
             offset: ^(count - 1),
             limit: 1,
             select: a.inserted_at
           )
         ) do
      nil -> 0
      boundary -> max(1, DateTime.diff(boundary, since, :second) + 1)
    end
  end

  defp create_attempt(scope, purpose, address, address_key, ip_key, deliverable, context, now) do
    id = Ecto.UUID.generate()
    code = random_code()
    expires = DateTime.add(now, @window, :second)

    supersede(
      from(a in Attempt, where: a.flow_id == ^scope.flow_id and a.purpose == ^purpose),
      "superseded"
    )

    {subject, label} = Map.fetch!(@purpose_text, purpose)

    body =
      label <>
        ". Код " <>
        code <>
        " действует 10 минут. Введите его на исходном экране. Если вы не запрашивали код, проигнорируйте письмо."

    with {:ok, attempt} <-
           Repo.insert(%Attempt{
             id: id,
             flow_id: scope.flow_id,
             organization_id: scope.organization_id,
             account_id: scope.account_id,
             purpose: purpose,
             address_key: address_key,
             ip_key: ip_key,
             address_payload: Crypto.seal("challenge:" <> id, address),
             digest: Crypto.digest("code:" <> id, code),
             context: context,
             deliverable: deliverable,
             status: "pending",
             expires_at: expires,
             inserted_at: now
           }),
         {:ok, _} <-
           Repo.insert(%Budget{
             id: id,
             address_key: attempt.address_key,
             ip_key: attempt.ip_key,
             inserted_at: now
           }),
         {:ok, _} <-
           Mail.enqueue("challenge", id, address, subject, body, "<p>" <> body <> "</p>",
             expires_at: expires
           ),
         {:ok, _} <- audit(attempt, "requested"),
         {:ok, _} <-
           Oban.insert(
             __MODULE__.Expiry.new(
               OrganizationJobs.args(attempt.organization_id, :attempt_id, id),
               scheduled_at: expires
             )
           ) do
      {:ok, attempt}
    end
  end

  def verify(scope, purpose, id, code, callback) do
    with true <- Crypto.configured?(),
         {:ok, uuid} <- Ecto.UUID.cast(id) do
      Repo.transact(fn ->
        query =
          from(a in Attempt,
            where:
              a.id == ^uuid and a.flow_id == ^scope.flow_id and
                a.organization_id == ^scope.organization_id and a.purpose == ^purpose
          )

        case Repo.one(query) do
          %Attempt{account_id: account, address_key: address, context: context}
          when account == scope.account_id ->
            lock_account(scope.account_id || context["target_account_id"])
            lock_keys([{:address, address}])
            attempt = Repo.one(from(a in query, lock: "FOR UPDATE"))
            confirm(attempt, code, callback)

          _ ->
            invalid_code()
        end
      end)
    else
      _ -> invalid_code()
    end
  end

  defp lock_account(account_id) when is_integer(account_id) do
    Repo.one(from(a in Account, where: a.id == ^account_id, lock: "FOR NO KEY UPDATE"))
  end

  defp lock_account(_), do: :ok

  defp confirm(%Attempt{status: "pending"} = attempt, code, callback) do
    now = DateTime.utc_now()
    failures = failure_count(attempt.address_key, now)
    valid = valid_code?(attempt, code)

    cond do
      DateTime.compare(attempt.expires_at, now) != :gt ->
        finish(attempt, "expired")
        invalid_code()

      failures >= 10 ->
        invalid_code()

      attempt.deliverable and valid ->
        with {:ok, original} <- Crypto.open("challenge:" <> attempt.id, attempt.address_payload),
             {:ok, address} <- normalize(original),
             {:ok, result} <-
               callback.(%{
                 address: address,
                 original_address: original,
                 id: attempt.id,
                 context: attempt.context
               }),
             :ok <- finish(attempt, "verified") do
          {:ok, result}
        end

      true ->
        Repo.insert!(%Failure{address_key: attempt.address_key})
        {1, _} = Repo.update_all(from(a in Attempt, where: a.id == ^attempt.id), inc: [tries: 1])

        if attempt.tries + 1 >= 5, do: finish(attempt, "failed"), else: audit(attempt, "invalid")
        invalid_code()
    end
  end

  defp confirm(_, _, _), do: invalid_code()

  defp failure_count(address, now) do
    since = DateTime.add(now, -@window, :second)

    Repo.aggregate(
      from(f in Failure, where: f.address_key == ^address and f.inserted_at > ^since),
      :count
    )
  end

  defp valid_code?(%{digest: digest} = attempt, code)
       when is_binary(digest) and is_binary(code) and byte_size(code) == 6 do
    Plug.Crypto.secure_compare(attempt.digest, Crypto.digest("code:" <> attempt.id, code))
  end

  defp valid_code?(_, _), do: false

  defp finish(attempt, status) do
    Repo.update!(change(attempt, status: status, address_payload: nil, digest: nil))
    Mail.cancel_challenges([attempt.id])
    audit(attempt, status)
    :ok
  end

  defp invalid_code, do: {:ok, {:rejected, :invalid_code}}

  def cancel(scope, purpose) do
    supersede(
      from(a in Attempt,
        where:
          a.flow_id == ^scope.flow_id and a.organization_id == ^scope.organization_id and
            a.purpose == ^purpose
      ),
      "revoked"
    )
  end

  def revoke(account_id) when is_integer(account_id) do
    supersede(
      from(a in Attempt,
        where:
          a.account_id == ^account_id or
            fragment("?->>'target_account_id' = ?", a.context, ^Integer.to_string(account_id))
      ),
      "revoked"
    )

    :ok
  end

  def current?(id) do
    now = DateTime.utc_now()

    Repo.exists?(
      from(a in Attempt,
        where: a.id == ^id and a.status == "pending" and a.deliverable and a.expires_at > ^now
      )
    )
  end

  def expire(id) do
    case Repo.get(Attempt, id, prefix: "public") do
      %{organization_id: org} -> expire(org, id)
      nil -> :ok
    end
  end

  def expire(org, id) do
    OrganizationJobs.transaction(org, fn -> {:ok, expire_attempt(id)} end)
    |> OrganizationJobs.result()
  end

  defp expire_attempt(id) do
    now = DateTime.utc_now()
    supersede(from(a in Attempt, where: a.id == ^id and a.expires_at <= ^now), "expired")

    # Failures are used only for the sliding verification window.
    cutoff = DateTime.add(now, -1, :day)
    Repo.delete_all(from(f in Failure, where: f.inserted_at < ^cutoff))
    Repo.delete_all(from(b in Budget, where: b.inserted_at < ^cutoff))
    :ok
  end

  defp supersede(query, status) do
    {_, attempts} =
      Repo.update_all(
        from(a in query, where: a.status == "pending", select: a.id),
        set: [status: status, address_payload: nil, digest: nil]
      )

    Mail.cancel_challenges(attempts)
  end

  defp random_code do
    <<value::unsigned-32>> = :crypto.strong_rand_bytes(4)

    if value < 4_294_000_000,
      do: value |> rem(1_000_000) |> Integer.to_string() |> String.pad_leading(6, "0"),
      else: random_code()
  end

  defp lock_keys(keys) do
    keys
    |> Enum.map(&:erlang.phash2(&1, 2_147_483_647))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.each(fn key ->
      Repo.query!("SELECT pg_advisory_xact_lock($1::bigint)", [key])
    end)
  end

  defp audit(attempt, status),
    do:
      EmailAudit.record(
        attempt.account_id,
        attempt.organization_id,
        attempt.id,
        attempt.purpose,
        status
      )

  defmodule Expiry do
    use Oban.Worker, queue: :notifications, max_attempts: 4

    @impl Oban.Worker
    def perform(%Oban.Job{args: %{"version" => 1, "organization_id" => org, "attempt_id" => id}}),
      do: Ritmica.EmailChallenges.expire(org, id)

    def perform(%Oban.Job{args: %{"attempt_id" => id}}), do: Ritmica.EmailChallenges.expire(id)
  end
end
