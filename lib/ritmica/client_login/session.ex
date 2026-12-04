defmodule Ritmica.ClientLogin.Session do
  @moduledoc false
  import Ecto.Query
  import Ecto.Changeset

  alias Ritmica.{Access, Analytics, Catalog, Publication, Repo}
  alias Ritmica.Channels.Tokens
  alias Ritmica.ClientLogin.{Attempt, Flow}
  alias Ritmica.Identity.Account

  @flow_seconds 1800

  def begin(slug, attrs) do
    Publication.with_form(slug, fn org, _version, content ->
      with {:ok, return_to} <- Publication.return_to(org.slug, content, attrs["return_to"]),
           {:ok, catalog} <- Catalog.public_catalog(org.slug),
           {:ok, selection} <-
             Publication.selection(org.id, catalog.offerings, Map.get(attrs, "selection", %{})) do
        token = Tokens.generate()

        with {:ok, flow} <-
               Repo.insert(%Flow{
                 organization_id: org.id,
                 token_hash: Tokens.hash(token),
                 return_to: return_to,
                 selection: selection,
                 attribution:
                   Analytics.pin_context(org.id, Analytics.public_context(content, attrs, nil)),
                 expires_at: expires_in(@flow_seconds)
               }) do
          {:ok, Map.put(summary(flow), :token, token)}
        end
      end
    end)
  end

  def status(slug, token) do
    with_flow(slug, token, fn flow, _, _ -> {:ok, summary(flow)} end)
  end

  def with_flow(slug, token, callback, mode \\ :active)

  def with_flow(slug, token, callback, :recovery) do
    Publication.with_form(slug, fn org, _, content ->
      with {:ok, flow} <- load(org.id, token, "email_recovery"), do: callback.(flow, org, content)
    end)
  end

  def with_flow(slug, token, callback, :active) do
    Publication.with_form(slug, fn org, _, content ->
      with {:ok, flow} <- load(org.id, token), do: callback.(flow, org, content)
    end)
  end

  def with_flow({slug, nil}, token, callback, :allow_paused),
    do: with_flow(slug, token, callback, :allow_paused)

  def with_flow({_, _} = form, token, callback, :allow_paused),
    do: with_flow(form, token, callback, :active)

  def with_flow(slug, token, callback, :allow_paused) do
    Repo.transact(fn ->
      with {:ok, org} <- Ritmica.Scheduling.Scope.public_organization(slug),
           {:ok, flow} <- load(org.id, token) do
        callback.(flow, org, nil)
      end
    end)
  end

  def lock_flow(id) do
    Access.found(Repo.one(from(f in Flow, where: f.id == ^id, lock: "FOR NO KEY UPDATE")))
  end

  defp load(org, token, purpose \\ "booking") do
    if Tokens.valid?(token) do
      token_hash = Tokens.hash(token)

      case Repo.one(
             from(f in Flow,
               where:
                 f.organization_id == ^org and f.token_hash == ^token_hash and
                   f.purpose == ^purpose,
               lock: "FOR NO KEY UPDATE"
             )
           ) do
        nil ->
          {:error, :not_found}

        flow ->
          cond do
            expired?(flow) -> {:error, :expired}
            not current_session?(flow) -> {:error, :not_found}
            true -> {:ok, flow}
          end
      end
    else
      {:error, :not_found}
    end
  end

  def usable?(flow, purpose) do
    flow.purpose == purpose and not expired?(flow) and current_session?(flow)
  end

  defp current_session?(%Flow{account_id: nil}), do: true

  defp current_session?(flow) do
    Repo.one(
      from(a in Account, where: a.id == ^flow.account_id, select: a.client_session_version)
    ) == flow.session_version
  end

  @doc false
  def rotate_client_session(flow, %Account{} = account, purpose, method \\ :email) do
    token = Tokens.generate()
    preserve_phone = flow.account_id == account.id

    with {:ok, flow} <-
           Repo.update(
             change(flow,
               account_id: account.id,
               session_version: account.client_session_version,
               token_hash: Tokens.hash(token),
               return_to: flow.return_to,
               purpose: purpose,
               authenticated_at:
                 if(method == :email, do: DateTime.utc_now(), else: flow.authenticated_at),
               authentication_method: method,
               expires_at: expires_in(@flow_seconds),
               phone: if(preserve_phone, do: flow.phone),
               contact_source: if(preserve_phone, do: flow.contact_source),
               social_provider: if(preserve_phone, do: flow.social_provider)
             )
           ) do
      Repo.update_all(from(a in Attempt, where: a.flow_id == ^flow.id and a.status == :pending),
        set: [
          status: :superseded,
          provider_data: %{},
          code_digest: nil,
          launch_hash: nil,
          callback_hash: nil
        ]
      )

      {:ok, Map.put(summary(flow), :token, token)}
    end
  end

  def summary(flow) do
    %{
      authenticated: not is_nil(flow.account_id),
      contact_verified: flow.contact_source == :verified,
      provider: flow.social_provider || (flow.authentication_method == :email && :email) || nil,
      selection: flow.selection,
      return_to: flow.return_to
    }
  end

  def expires_in(seconds), do: DateTime.add(DateTime.utc_now(), seconds, :second)
  def expired?(record), do: DateTime.compare(record.expires_at, DateTime.utc_now()) != :gt

  def advisory_lock(key) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [key], log: false)
  end
end
