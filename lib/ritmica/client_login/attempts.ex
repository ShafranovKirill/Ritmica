defmodule Ritmica.ClientLogin.Attempts do
  @moduledoc false
  import Ecto.Query
  import Ecto.Changeset

  alias Ritmica.{Access, Audit, Identity, OrganizationStorage, Publication, Repo}
  alias Ritmica.Channels.Tokens
  alias Ritmica.ClientLogin.{Attempt, AttemptRoute, Credential, Flow, ProviderGateway}
  alias Ritmica.Customers.Phone
  alias Ritmica.Identity.Account
  alias Ritmica.Organizations.Organization

  import Ritmica.ClientLogin.Session,
    only: [
      with_flow: 3,
      with_flow: 4,
      lock_flow: 1,
      usable?: 2,
      summary: 1,
      expired?: 1,
      expires_in: 1,
      advisory_lock: 1
    ]

  @attempt_seconds 300
  @code_tries 5

  def start(slug, token, provider, attrs) when provider in [:vk, :telegram, :call, :sms] do
    with_flow(slug, token, fn flow, org, content ->
      with :ok <- allowed(provider, content),
           :ok <- eligible(flow, provider),
           {:ok, phone} <- attempt_phone(provider, attrs),
           :ok <- rate_limit(flow, phone) do
        start_attempt(flow, org, provider, phone)
      end
    end)
    |> unwrap()
  end

  def verify(slug, token, provider, state, proof)
      when provider in [:vk, :telegram, :call, :sms] do
    # Allocation and final booking always use the current form. Provider attempts
    # remain recoverable even if publication is paused while the client is away.
    with_flow(
      slug,
      token,
      fn flow, org, _ ->
        with {:ok, attempt} <- attempt(flow, provider, state) do
          check_attempt(flow, org, attempt, proof)
        end
      end,
      :allow_paused
    )
    |> unwrap()
  end

  @doc false
  def launch(ticket) do
    with true <- Tokens.valid?(ticket),
         hash = Tokens.hash(ticket),
         {:ok, route} <- AttemptRoute.launch(hash) do
      OrganizationStorage.run(route.organization_id, fn ->
        with {:ok, attempt} <-
               Access.found(Repo.get_by(Attempt, id: route.attempt_id, launch_hash: hash)),
             {:ok, flow} <- lock_flow(attempt.flow_id),
             true <- flow.organization_id == route.organization_id,
             true <- usable?(flow, "booking"),
             {:ok, %{status: :pending} = attempt} <-
               Access.found(Repo.get_by(Attempt, id: attempt.id, launch_hash: hash)),
             false <- expired?(attempt),
             url when is_binary(url) <- attempt.provider_data["authorization_url"] do
          token = Tokens.generate()

          with {:ok, _} <-
                 Repo.update(change(attempt, launch_hash: nil, callback_hash: Tokens.hash(token))),
               :ok <- AttemptRoute.put_launch(attempt.state, nil) do
            {:ok, %{url: url, state: attempt.state, token: token}}
          end
        else
          _ -> {:error, :not_found}
        end
      end)
    else
      _ -> {:error, :not_found}
    end
  end

  @doc false
  def oauth_callback(provider, token, %{"state" => state} = proof)
      when provider in [:vk, :telegram] and is_binary(state) and byte_size(state) == 43 do
    with true <- Tokens.valid?(token),
         {:ok, route} <- AttemptRoute.callback(provider, state) do
      OrganizationStorage.run(route.organization_id, fn ->
        with {:ok, attempt} <-
               Access.found(
                 Repo.get_by(Attempt, id: route.attempt_id, state: state, provider: provider)
               ),
             {:ok, flow} <- lock_flow(attempt.flow_id),
             true <- flow.organization_id == route.organization_id,
             true <- usable?(flow, "booking"),
             {:ok, attempt} <- attempt(flow, provider, state),
             expected when is_binary(expected) <- attempt.callback_hash,
             true <- Plug.Crypto.secure_compare(expected, Tokens.hash(token)),
             {:ok, organization} <- Access.found(Repo.get(Organization, flow.organization_id)),
             {:ok, page, version} <- Ritmica.ClientLogin.Session.active_form(flow),
             :ok <- allowed(provider, version.content),
             {:ok, %{return_to: url} = result} <-
               check_attempt(flow, organization, attempt, proof) do
          alias Ritmica.Publication.PublishedForm

          path =
            Ritmica.ClientLogin.Session.branch_url(
              organization.id,
              flow.selection["public_branch"]
            ) ||
              case PublishedForm.return_to(organization.slug, version.content, url, page) do
                {:ok, path} -> path
                _ -> PublishedForm.permanent_path(organization.slug, page)
              end

          {:ok, %{result | return_to: path}}
        else
          {:ok, {:rejected, _}} = result -> result
          {:error, _} = error -> error
          _ -> {:error, :not_found}
        end
      end)
      |> unwrap()
    else
      _ -> {:error, :not_found}
    end
  end

  def oauth_callback(_, _, _), do: {:error, :not_found}

  defp allowed(:telegram, %{"telegram" => true}), do: :ok
  defp allowed(:telegram, _), do: {:error, :provider_disabled}

  defp allowed(provider, content) do
    if content[Atom.to_string(provider)] == false, do: {:error, :provider_disabled}, else: :ok
  end

  defp eligible(%Flow{contact_source: :verified}, _), do: {:error, :already_verified}

  defp eligible(%Flow{social_provider: provider}, method)
       when not is_nil(provider) and method in [:vk, :telegram],
       do: {:error, :already_verified}

  defp eligible(_, _), do: :ok

  defp attempt_phone(provider, attrs) when provider in [:call, :sms],
    do: normalize_phone(attrs["phone"])

  defp attempt_phone(_, _), do: {:ok, nil}

  defp rate_limit(flow, phone) do
    cutoff = DateTime.add(DateTime.utc_now(), -600, :second)
    recent = from(a in Attempt, where: a.inserted_at > ^cutoff)

    org_retry =
      Ritmica.EmailChallenges.organization_budget(flow.organization_id, DateTime.utc_now())

    phone_count =
      if phone do
        # Serialize the limit across concurrent flows, including across tenants.
        advisory_lock("client-login:phone:" <> phone)
        AttemptRoute.recent_phone_count(phone, cutoff)
      else
        0
      end

    if org_retry == 0 and phone_count < 4 and
         Repo.aggregate(from(a in recent, where: a.flow_id == ^flow.id), :count) < 6,
       do: :ok,
       else: {:error, :rate_limited}
  end

  defp start_attempt(flow, org, provider, phone) do
    state = Tokens.generate()
    code = if provider == :sms, do: code()
    digest = if code, do: code_digest(state, code)

    Repo.update_all(from(a in Attempt, where: a.flow_id == ^flow.id and a.status == :pending),
      set: [
        status: :superseded,
        code_digest: nil,
        launch_hash: nil,
        callback_hash: nil,
        provider_data: %{}
      ]
    )

    with {:ok, attempt} <-
           Repo.insert(%Attempt{
             flow_id: flow.id,
             provider: provider,
             state: state,
             status: :pending,
             expires_at: expires_in(@attempt_seconds),
             phone: phone,
             code_digest: digest
           }),
         {:ok, _} <- AttemptRoute.register(org.id, attempt) do
      case ProviderGateway.start(provider, org, state, phone, code) do
        {:ok, private, instructions} ->
          prepare_instructions(attempt, private, instructions)

        {:error, reason} ->
          terminal(attempt, :failed, reason)
      end
    end
  end

  defp prepare_instructions(attempt, private, %{authorization_url: url}) do
    ticket = Tokens.generate()

    with {:ok, _} <-
           Repo.update(
             change(attempt,
               launch_hash: Tokens.hash(ticket),
               provider_data: Map.put(private, "authorization_url", url)
             )
           ),
         :ok <- AttemptRoute.put_launch(attempt.state, Tokens.hash(ticket)) do
      {:ok,
       %{
         action: "redirect",
         launch_url: Publication.base_url() <> "/client-login/launch/" <> ticket,
         state: attempt.state,
         expires_at: attempt.expires_at
       }}
    end
  end

  defp prepare_instructions(attempt, private, instructions) do
    with {:ok, _} <- Repo.update(change(attempt, provider_data: private)) do
      {:ok, Map.merge(instructions, %{state: attempt.state, expires_at: attempt.expires_at})}
    end
  end

  defp attempt(flow, provider, state) when is_binary(state) and byte_size(state) == 43 do
    Access.found(Repo.get_by(Attempt, flow_id: flow.id, provider: provider, state: state))
  end

  defp attempt(_, _, _), do: {:error, :not_found}

  defp check_attempt(_, _, %Attempt{status: :expired}, _), do: {:error, :expired}

  defp check_attempt(_, _, %Attempt{status: status}, _) when status != :pending,
    do: {:error, :attempt_closed}

  defp check_attempt(flow, org, attempt, proof) do
    if expired?(attempt),
      do: terminal(attempt, :expired, :expired),
      else: verify_proof(flow, org, attempt, proof)
  end

  defp verify_proof(flow, _org, %Attempt{provider: :sms} = attempt, %{"code" => code})
       when is_binary(code) and byte_size(code) == 6 do
    if Plug.Crypto.secure_compare(attempt.code_digest, code_digest(attempt.state, code)),
      do: finish_phone(flow, attempt),
      else: bad_code(attempt)
  end

  defp verify_proof(_, _, %Attempt{provider: :sms} = attempt, _), do: bad_code(attempt)

  defp verify_proof(flow, org, %Attempt{provider: :call} = attempt, proof) do
    now = DateTime.utc_now()

    if attempt.polled_at && DateTime.diff(now, attempt.polled_at, :millisecond) < 2_000 do
      {:error, :pending}
    else
      with {:ok, attempt} <-
             Repo.update(change(attempt, polled_at: now, tries: attempt.tries + 1)) do
        case ProviderGateway.verify(:call, org, attempt.provider_data, proof) do
          {:ok, :confirmed} ->
            finish_phone(flow, attempt)

          {:error, :expired} ->
            terminal(attempt, :expired, :expired)

          {:error, reason} when reason in [:pending, :provider_unavailable] ->
            {:ok, {:rejected, reason}}

          _ ->
            terminal(attempt, :failed, :invalid_proof)
        end
      end
    end
  end

  defp verify_proof(flow, org, attempt, proof) do
    case ProviderGateway.verify(attempt.provider, org, attempt.provider_data, proof) do
      {:ok, %{subject: subject} = identity} -> finish_social(flow, attempt, subject, identity)
      {:error, :provider_unavailable} -> {:error, :provider_unavailable}
      {:error, :expired} -> terminal(attempt, :expired, :expired)
      _ -> terminal(attempt, :failed, :invalid_proof)
    end
  end

  defp bad_code(attempt) do
    tries = attempt.tries + 1
    attempt = change(attempt, tries: tries)

    if tries < @code_tries do
      with {:ok, _} <- Repo.update(attempt), do: {:ok, {:rejected, :invalid_code}}
    else
      terminal(attempt, :failed, :attempt_limit)
    end
  end

  defp finish_phone(flow, attempt) do
    with {:ok, account} <- phone_account(flow, attempt.phone) do
      finish(flow, attempt, account, attempt.phone, :verified, flow.social_provider)
    end
  end

  defp phone_account(%Flow{account_id: id}, _) when is_integer(id), do: {:ok, id}
  defp phone_account(flow, phone), do: account(flow, :phone, phone, "Клиент")

  defp finish_social(flow, attempt, subject, identity)
       when is_binary(subject) and byte_size(subject) in 1..255 do
    provider = attempt.provider

    name =
      case identity[:name] do
        name when is_binary(name) -> name |> String.trim() |> String.slice(0, 160)
        _ -> "Клиент"
      end

    with {:ok, account} <-
           account(flow, provider, subject, if(name == "", do: "Клиент", else: name)),
         true <- is_nil(flow.account_id) or flow.account_id == account do
      case normalize_phone(identity[:verified_phone]) do
        {:ok, phone} -> finish(flow, attempt, account, phone, :verified, provider)
        _ -> finish(flow, attempt, account, nil, :manual, provider)
      end
    else
      false -> {:error, :invalid_proof}
      error -> error
    end
  end

  defp finish_social(_, attempt, _, _), do: terminal(attempt, :failed, :invalid_proof)

  defp account(flow, provider, subject, name) do
    org = flow.organization_id

    advisory_lock(
      "client-login:credential:" <>
        Integer.to_string(org) <>
        ":" <>
        Atom.to_string(provider) <> ":" <> subject
    )

    case Repo.get_by(Credential, organization_id: org, provider: provider, subject: subject) do
      %Credential{account_id: id} ->
        {:ok, id}

      nil ->
        with {:ok, account} <- Identity.create_account(%{name: name}),
             {:ok, _} <-
               Repo.insert(%Credential{
                 organization_id: org,
                 provider: provider,
                 subject: subject,
                 account_id: account.id
               }) do
          {:ok, account.id}
        end
    end
  end

  defp finish(flow, attempt, account, phone, source, social) do
    with %Account{} = actor <-
           Repo.one(from(a in Account, where: a.id == ^account, lock: "FOR NO KEY UPDATE")),
         true <- is_nil(flow.account_id) or actor.client_session_version == flow.session_version,
         method = verified_method(flow, attempt, account, phone),
         {:ok, _} <-
           Repo.update(
             change(attempt,
               status: :verified,
               provider_data: %{},
               code_digest: nil,
               launch_hash: nil,
               callback_hash: nil
             )
           ),
         {:ok, flow} <-
           Repo.update(
             change(flow,
               account_id: account,
               phone: phone,
               contact_source: source,
               social_provider: social,
               session_version: actor.client_session_version,
               authenticated_at: if(method, do: DateTime.utc_now(), else: flow.authenticated_at),
               authentication_method: method || flow.authentication_method
             )
           ),
         {:ok, _} <- Audit.record(account, flow.organization_id, "identity.client_login") do
      {:ok, summary(flow)}
    else
      result when result in [nil, false] -> {:error, :not_found}
      error -> error
    end
  end

  defp verified_method(_, %Attempt{provider: provider}, _, _) when provider in [:vk, :telegram],
    do: provider

  defp verified_method(flow, _, account, phone) do
    if Repo.get_by(Credential,
         organization_id: flow.organization_id,
         provider: :phone,
         subject: phone,
         account_id: account
       ),
       do: :phone,
       else: nil
  end

  defp terminal(attempt, status, reason) do
    with {:ok, _} <-
           attempt
           |> change(
             status: status,
             provider_data: %{},
             code_digest: nil,
             launch_hash: nil,
             callback_hash: nil
           )
           |> Repo.update() do
      {:ok, {:rejected, reason}}
    end
  end

  defp normalize_phone(phone) when is_binary(phone) and byte_size(phone) <= 64 do
    if String.valid?(phone), do: Phone.normalize(phone), else: {:error, :invalid_phone}
  end

  defp normalize_phone(_), do: {:error, :invalid_phone}

  defp code do
    # Rejection sampling avoids modulo bias across the six-digit range.
    <<number::unsigned-24>> = :crypto.strong_rand_bytes(3)

    if number < 16_000_000,
      do: number |> rem(1_000_000) |> Integer.to_string() |> String.pad_leading(6, "0"),
      else: code()
  end

  defp code_digest(state, code) do
    secret = Application.fetch_env!(:ritmica, :client_code_secret)
    :crypto.mac(:hmac, :sha256, secret, state <> code)
  end

  defp unwrap({:ok, {:rejected, reason}}), do: {:error, reason}
  defp unwrap(result), do: result
end
