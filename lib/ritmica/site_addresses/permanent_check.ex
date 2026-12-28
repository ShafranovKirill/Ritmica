defmodule Ritmica.SiteAddresses.PermanentCheck do
  @moduledoc "Checks the fixed address independently of publication."
  use Oban.Worker, queue: :default, max_attempts: 6
  import Ecto.Query

  alias Ritmica.{Access, OrganizationStorage, PublicURL, Repo, Workplace}
  alias Ritmica.Access.Forms, as: PublishedForm
  alias Ritmica.Organizations.Organization
  alias Ritmica.SiteAddresses.{Address, DNSVerifier, RegRu}

  @active ~w(available scheduled executing retryable)
  @probe_path "/.well-known/ritmica-address"
  @proof_header "x-ritmica-address-proof"

  defdelegate provider_mode(), to: Address

  def enqueue_initial(actor, address) do
    if PublicURL.local?() do
      {:ok, address}
    else
      with {:ok, _} <- RegRu.enqueue(actor, address), do: enqueue(address)
    end
  end

  def summary(actor, org, scope) do
    authorized(actor, org, scope, fn ->
      local = PublicURL.local?()
      address = unless local, do: Address.permanent(org)

      with true <- local || not is_nil(address),
           %Organization{} = organization <- Repo.get(Organization, org) do
        state = unless local, do: job(address)
        booking = :online_booking in organization.enabled_blocks

        {published, link} =
          if booking and organization.catalog_public do
            publication(org, address, local)
          else
            {false, nil}
          end

        {:ok,
         %{
           address: address,
           state: state && state.state,
           next_at: if(state && state.state in ~w(retryable scheduled), do: state.scheduled_at),
           booking: booking,
           published: published,
           local: local,
           link: link
         }}
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  defp publication(org, address, local) do
    result =
      OrganizationStorage.for_organization(org, fn context ->
        Repo.with_organization(context, fn ->
          published = PublishedForm.published?(org)

          link =
            cond do
              not published -> nil
              local -> PublishedForm.local_url(org, :primary)
              address.verified_at -> "https://#{address.host}/"
              true -> nil
            end

          {:ok, {published, link}}
        end)
      end)

    case result do
      {:ok, status} -> status
      _ -> {false, nil}
    end
  end

  def request(actor, org, scope) do
    authorized(actor, org, scope, fn ->
      if PublicURL.local?(), do: {:error, :local_mode}, else: request_check(org)
    end)
  end

  defp request_check(org) do
    address =
      Repo.one(
        from(a in Address,
          where: a.organization_id == ^org and a.permanent,
          lock: "FOR UPDATE"
        )
      )

    with {:ok, address} <- Access.found(address) do
      now = DateTime.utc_now()
      current = job(address)
      limit = Application.get_env(:ritmica, :address_check_rate_seconds, 60)

      cond do
        address.check_requested_at &&
            DateTime.diff(now, address.check_requested_at) < limit ->
          if current && current.state in @active,
            do: {:ok, :already_queued},
            else: {:error, :rate_limited}

        current && current.state in @active ->
          # Only move a job whose state is still waiting. A worker may have
          # claimed it since the first read.
          waiting =
            from(j in Oban.Job,
              where: j.id == ^current.id and j.state in ~w(scheduled retryable)
            )

          with {:ok, _} <- Oban.retry_all_jobs(waiting),
               do: Repo.update(Ecto.Changeset.change(address, check_requested_at: now))

        true ->
          enqueue(address)
      end
    end
  end

  defp authorized(actor, _, :operator, fun), do: Access.run_operator(actor, fun)

  defp authorized(actor, org, :owner, fun) do
    Access.run(actor, org, :manage, fn
      %{role: :owner} -> fun.()
      _ -> {:error, :forbidden}
    end)
  end

  defp job(%{check_job_id: nil}), do: nil
  defp job(%{check_job_id: id}), do: Repo.get(Oban.Job, id, prefix: Oban.config().prefix)

  defp enqueue(address) do
    with {:ok, job} <- Oban.insert(new(%{address_id: address.id})) do
      Repo.update(
        Ecto.Changeset.change(address,
          check_job_id: job.id,
          check_attempt: 0,
          check_requested_at: DateTime.utc_now()
        )
      )
    end
  end

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}) do
    delays =
      Application.get_env(:ritmica, :address_check_retry_seconds, [60, 300, 900, 3600, 14400])

    Enum.at(delays, attempt - 1, List.last(delays))
  end

  @impl Oban.Worker
  def perform(job) do
    if PublicURL.local?(), do: :ok, else: perform_check(job)
  end

  defp perform_check(%Oban.Job{
         id: job_id,
         attempt: attempt,
         max_attempts: max,
         args: %{"address_id" => id}
       }) do
    address = Repo.get(Address, id)

    query =
      from(a in Address, where: a.id == ^id and a.permanent and a.check_job_id == ^job_id)

    {claimed, _} =
      from(a in query, where: a.check_attempt < ^attempt)
      |> Repo.update_all(set: [check_attempt: attempt])

    if claimed == 1 do
      verifier = Application.get_env(:ritmica, :permanent_address_verifier, __MODULE__)
      result = verifier.verify(address)
      {attrs, outcome} = result_attrs(result, address, attempt >= max)

      case Repo.update_all(from(a in query, where: a.check_attempt == ^attempt), set: attrs) do
        {1, _} -> outcome
        {0, _} -> :ok
      end
    else
      :ok
    end
  end

  defp result_attrs(:ok, _, _) do
    now = DateTime.utc_now()

    {[checked_at: now, verified_at: now, check_reason: nil, dns: :verified, https: :verified],
     :ok}
  end

  defp result_attrs({:retry, reason}, address, false) do
    {attrs, _} = result_attrs({:conflict, reason}, address, true)
    {attrs, {:error, reason}}
  end

  defp result_attrs({_, reason}, _, _) do
    # DNS/TLS flags remain ready after a successful check so a transient
    # monitoring failure can't remove a published address.
    {[checked_at: DateTime.utc_now(), check_reason: Atom.to_string(reason)], :ok}
  end

  def verify(address) do
    with mode when mode in [:wildcard, :individual_cname] <- provider_mode(),
         target when is_binary(target) and target != "" <-
           Application.get_env(:ritmica, :site_dns_target),
         :ok <- DNSVerifier.permanent_dns(address.host, target, mode) do
      verify_route(address)
    else
      result when is_tuple(result) -> result
      _ -> {:retry, :dns_disabled}
    end
  end

  def probe(host, nonce) when is_binary(nonce) and byte_size(nonce) == 43 do
    case Repo.get_by(Address, host: host, permanent: true) do
      nil -> :error
      address -> {:ok, proof(address, nonce)}
    end
  end

  def probe(_, _), do: :error

  defp proof(address, nonce) do
    :crypto.mac(:hmac, :sha256, address.verification_token, address.host <> ":" <> nonce)
    |> Base.url_encode64(padding: false)
  end

  defp verify_route(address) do
    nonce = Workplace.random_token()
    expected = String.to_charlist(proof(address, nonce))
    url = ~c"https://#{address.host}#{@probe_path}?nonce=#{nonce}"

    tls = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      server_name_indication: String.to_charlist(address.host),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    case :httpc.request(:get, {url, []}, [ssl: tls, timeout: 5000, autoredirect: false], []) do
      {:ok, {{_, 204, _}, headers, _}} ->
        if List.keyfind(headers, String.to_charlist(@proof_header), 0) ==
             {String.to_charlist(@proof_header), expected},
           do: :ok,
           else: {:conflict, :route_mismatch}

      {:ok, {{_, status, _}, _, _}} when status in 500..599 ->
        {:retry, :route_pending}

      {:ok, _} ->
        {:conflict, :route_mismatch}

      {:error, {:failed_connect, details}} ->
        if Enum.any?(details, &tls_error?/1),
          do: {:conflict, :tls_invalid},
          else: {:retry, :route_pending}

      {:error, _} ->
        {:retry, :route_pending}
    end
  end

  defp tls_error?({_, _, {:tls_alert, _}}), do: true
  defp tls_error?(_), do: false
end
