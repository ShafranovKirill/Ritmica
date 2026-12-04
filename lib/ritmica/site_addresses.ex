defmodule Ritmica.SiteAddresses do
  @moduledoc "Platform-managed public addresses and independently recorded verification results."
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, Organizations, Publication, Repo, Workplace}
  alias Ritmica.Organizations.Organization

  @states [:pending, :verified, :failed]

  schema "site_addresses" do
    field(:organization_id, :id)
    field(:host, :string)
    field(:kind, Ecto.Enum, values: [:subdomain, :custom])
    field(:ownership, Ecto.Enum, values: @states, default: :pending)
    field(:dns, Ecto.Enum, values: @states, default: :pending)
    field(:https, Ecto.Enum, values: @states, default: :pending)
    field(:verification_token, :string, redact: true)
    field(:verified_at, :utc_datetime_usec)
    field(:primary, :boolean, default: false)
    timestamps(type: :utc_datetime_usec)
  end

  def list(actor, org) when is_integer(org) do
    Access.run_operator(actor, fn ->
      {:ok, Repo.all(from(a in __MODULE__, where: a.organization_id == ^org, order_by: a.id))}
    end)
  end

  def claim(actor, org, kind, requested)
      when kind in [:subdomain, :custom] and is_binary(requested) do
    Access.run_operator(actor, fn ->
      with {:ok, organization} <- Organizations.lock(org),
           :ok <- online(organization),
           {:ok, host} <- host(kind, requested),
           :ok <- lock_host(host),
           :ok <- available_legacy_address(kind, requested, org) do
        case Repo.get_by(__MODULE__, host: host) do
          %__MODULE__{organization_id: ^org, kind: ^kind} = address ->
            {:ok, address}

          nil ->
            claim_new(actor, org, kind, host)

          _ ->
            {:error, :address_unavailable}
        end
      end
    end)
  end

  def claim(_, _, _, _), do: {:error, :invalid_address}

  def verify(actor, org, id) when is_integer(id) do
    with {:ok, address} <- Access.run_operator(actor, fn -> get(org, id) end),
         {:ok, states} <- check(address) do
      Access.run_operator(actor, fn ->
        with {:ok, organization} <- Organizations.lock(org),
             :ok <- online(organization),
             {:ok, current} <- get(org, id),
             true <- current.updated_at == address.updated_at,
             verified_at =
               if(Enum.all?(Map.values(states), &(&1 == :verified)), do: DateTime.utc_now()),
             {:ok, result} <-
               Repo.update(change(current, Map.put(states, :verified_at, verified_at))),
             {:ok, _} <- Audit.record(actor, org, "site_address.checked", id) do
          {:ok, result}
        else
          false -> {:error, :stale_address}
          error -> error
        end
      end)
    end
  end

  def set_primary(actor, org, id) when is_integer(id) do
    Access.run_operator(actor, fn ->
      with {:ok, organization} <- Organizations.lock(org),
           :ok <- online(organization),
           {:ok, address} <- get(org, id),
           true <- ready?(address) do
        Repo.update_all(from(a in __MODULE__, where: a.organization_id == ^org and a.primary),
          set: [primary: false]
        )

        with {:ok, address} <- Repo.update(force_change(change(address), :primary, true)),
             {:ok, _} <- Audit.record(actor, org, "site_address.primary", id) do
          {:ok, address}
        end
      else
        false -> {:error, :address_not_ready}
        error -> error
      end
    end)
  end

  def ready_url(org) do
    case Repo.get_by(__MODULE__, organization_id: org, primary: true) do
      address ->
        if ready?(address), do: {:ok, url(address)}, else: {:error, :address_not_ready}
    end
  end

  def resolve(host) do
    query =
      from(a in __MODULE__,
        join: org in Organization,
        on: a.organization_id == org.id,
        where:
          a.host == ^host and a.ownership == :verified and a.dns == :verified and
            a.https == :verified,
        select: org.slug
      )

    Access.found(Repo.one(query))
  end

  @doc false
  def reserve_legacy_slug(slug) do
    host = slug <> "." <> public_domain()
    :ok = lock_host(host)

    case Repo.get_by(__MODULE__, host: host) do
      nil ->
        :ok

      %__MODULE__{organization_id: org} ->
        if Repo.exists?(from(o in Organization, where: o.id == ^org and o.slug == ^slug)),
          do: :ok,
          else: {:error, :address_unavailable}
    end
  end

  defp lock_host(host) do
    Repo.query!(
      "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))",
      ["site-address:" <> host],
      log: false
    )

    :ok
  end

  defp claim_new(actor, org, kind, host) do
    changes = %__MODULE__{
      organization_id: org,
      kind: kind,
      host: host,
      verification_token: Workplace.random_token()
    }

    case Repo.insert(changes, on_conflict: :nothing, conflict_target: [:host]) do
      {:ok, %{id: nil}} ->
        {:error, :address_unavailable}

      {:ok, address} ->
        with {:ok, _} <- Audit.record(actor, org, "site_address.claimed", address.id),
             do: {:ok, address}

      error ->
        error
    end
  end

  defp get(org, id), do: Access.found(Repo.get_by(__MODULE__, organization_id: org, id: id))

  defp online(%Organization{enabled_blocks: blocks}) do
    if :online_booking in blocks, do: :ok, else: {:error, :block_disabled}
  end

  defp check(address) do
    case Application.get_env(:ritmica, :site_address_verifier) do
      verifier when is_atom(verifier) and not is_nil(verifier) ->
        case verifier.verify(address) do
          {:ok, %{ownership: ownership, dns: dns, https: https} = states}
          when ownership in @states and dns in @states and https in @states ->
            {:ok, Map.take(states, [:ownership, :dns, :https])}

          _ ->
            {:error, :verification_unavailable}
        end

      _ ->
        {:error, :verification_unavailable}
    end
  end

  defp ready?(%__MODULE__{ownership: :verified, dns: :verified, https: :verified}), do: true
  defp ready?(_), do: false

  defp url(address), do: "https://#{address.host}/form"

  defp host(:subdomain, name) do
    change = Organization.changeset(%Organization{}, %{name: "Address", slug: name})

    if change.valid? do
      {:ok, get_field(change, :slug) <> "." <> public_domain()}
    else
      {:error, :invalid_address}
    end
  end

  defp host(:custom, name) do
    if String.valid?(name) and byte_size(name) <= 253 do
      host = name |> String.trim() |> String.downcase(:ascii)

      if Regex.match?(
           ~r/\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?\z/,
           host
         ) and
           not reserved_host?(host) do
        {:ok, host}
      else
        {:error, :invalid_address}
      end
    else
      {:error, :invalid_address}
    end
  end

  defp reserved_host?(host) do
    domain = public_domain()

    host in [domain, URI.parse(Publication.base_url()).host] or
      String.ends_with?(host, "." <> domain)
  end

  defp available_legacy_address(:custom, _, _), do: :ok

  defp available_legacy_address(:subdomain, name, org) do
    case Repo.get_by(Organization, slug: Organization.normalize_slug(name)) do
      nil -> :ok
      %Organization{id: ^org} -> :ok
      _ -> {:error, :address_unavailable}
    end
  end

  defp public_domain do
    Application.get_env(:ritmica, :public_domain, "ritmica.local") |> String.downcase()
  end
end
