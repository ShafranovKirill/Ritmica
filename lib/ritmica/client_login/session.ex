defmodule Ritmica.ClientLogin.Session do
  @moduledoc false
  import Ecto.Query
  import Ecto.Changeset

  alias Ritmica.{Access, Repo}
  alias Ritmica.Analytics.{Context, Conversions}
  alias Ritmica.Tokens
  alias Ritmica.ClientLogin.{Attempt, Flow}
  alias Ritmica.Identity.Account
  alias Ritmica.Publication.PublishedForm

  @flow_seconds 1800

  def begin(slug, attrs) do
    PublishedForm.with_version(slug, fn org, page, version ->
      content = version.content

      with {:ok, return_to, branch_id} <-
             flow_return(slug, org, content, attrs["return_to"], page),
           {:ok, catalog} <- PublishedForm.catalog(org.slug, content),
           {:ok, raw_selection} <- scope_selection(slug, Map.get(attrs, "selection", %{})),
           {:ok, selection} <-
             PublishedForm.selection(org.id, catalog.offerings, raw_selection) do
        token = Tokens.generate()

        with {:ok, flow} <-
               Repo.insert(%Flow{
                 organization_id: org.id,
                 form_id: page.id,
                 token_hash: Tokens.hash(token),
                 return_to: return_to,
                 selection:
                   if(branch_id,
                     do: Map.put(selection, "public_branch", branch_id),
                     else: selection
                   ),
                 attribution:
                   Conversions.pin_context(org.id, Context.public_context(content, attrs, nil)),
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

  def with_flow(ref, token, callback, :recovery) do
    with_version(
      ref,
      token,
      fn flow, org, _, version ->
        callback.(flow, org, version.content)
      end,
      "email_recovery"
    )
  end

  def with_flow(ref, token, callback, :active) do
    with_version(ref, token, fn flow, org, _, version ->
      callback.(flow, org, version.content)
    end)
  end

  def with_flow(ref, token, callback, :allow_paused) do
    case PublishedForm.reference(ref) do
      {slug, :default_path, nil} ->
        with {:ok, org} <- Ritmica.Scheduling.Scope.public_organization(slug) do
          Ritmica.OrganizationStorage.run(org.id, fn ->
            with {:ok, page} <-
                   Access.found(
                     Repo.get_by(Ritmica.Publication.Page,
                       organization_id: org.id,
                       default_path: true
                     )
                   ),
                 {:ok, flow} <- load(org.id, token),
                 true <- matches_form?(flow, page) do
              as_client(flow, fn -> callback.(flow, org, nil) end)
            else
              false -> {:error, :not_found}
              error -> error
            end
          end)
        end

      _ ->
        with_flow(ref, token, callback, :active)
    end
  end

  def with_version(ref, token, callback, purpose \\ "booking") do
    PublishedForm.with_version(ref, fn org, page, version ->
      with {:ok, flow} <- load(org.id, token, purpose),
           true <- matches_form?(flow, page) and matches_branch?(ref, flow) do
        as_client(flow, fn -> callback.(flow, org, page, version) end)
      else
        false -> {:error, :not_found}
        error -> error
      end
    end)
  end

  defp as_client(flow, fun),
    do:
      Ritmica.Audit.with_source(
        if(flow.account_id, do: :customer, else: :guest),
        flow.account_id,
        fun
      )

  defp matches_form?(%Flow{form_id: nil}, page), do: page.default_path
  defp matches_form?(flow, page), do: flow.form_id == page.id

  defp scope_selection(ref, selection) when is_map(selection) do
    case PublishedForm.reference(ref) do
      {_, {:branch, _base, branch}, _} ->
        case Ecto.Type.cast(:id, Map.get(selection, "branch_id", branch)) do
          {:ok, ^branch} -> {:ok, Map.put(selection, "branch_id", branch)}
          _ -> {:error, :invalid_preselection}
        end

      _ ->
        {:ok, selection}
    end
  end

  defp scope_selection(_, _), do: {:error, :invalid_preselection}

  defp matches_branch?(ref, flow) do
    case PublishedForm.reference(ref) do
      {_, {:branch, _, branch}, _} -> flow.selection["branch_id"] == branch
      _ -> true
    end
  end

  defp flow_return(ref, org, content, url, page) do
    case PublishedForm.reference(ref) do
      {_, {:branch, _, branch}, _} ->
        case branch_url(org.id, branch) do
          nil -> {:error, :invalid_return}
          return_url -> {:ok, return_url, branch}
        end

      _ ->
        with {:ok, return_url} <- PublishedForm.return_to(org.slug, content, url, page),
             do: {:ok, return_url, nil}
    end
  end

  @doc false
  def branch_url(org, branch) when is_integer(branch),
    do: Ritmica.SiteAddresses.branch_url(org, branch)

  def branch_url(_, _), do: nil

  def active_form(flow) do
    selector = if flow.form_id, do: {:id, flow.form_id}, else: :default_path
    PublishedForm.active(flow.organization_id, selector)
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
