defmodule Ritmica.SiteAddresses.Address do
  @moduledoc "Address verification and promotion under the organization lock."
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query
  alias Ritmica.{Access, Audit, Repo}
  alias Ritmica.Organizations.Organization

  def provider_mode, do: Application.get_env(:ritmica, :permanent_address_mode, :disabled)

  @states [:pending, :verified, :failed]
  @schema_prefix "public"

  schema "site_addresses" do
    field(:organization_id, :id)
    field(:host, :string)
    field(:kind, Ecto.Enum, values: [:subdomain, :custom])
    field(:ownership, Ecto.Enum, values: @states, default: :pending)
    field(:dns, Ecto.Enum, values: @states, default: :pending)
    field(:https, Ecto.Enum, values: @states, default: :pending)
    field(:verification_token, :string, redact: true)
    field(:verified_at, :utc_datetime_usec)
    field(:permanent, :boolean, default: false)
    field(:check_job_id, :integer)
    field(:check_attempt, :integer, default: 0)
    field(:check_requested_at, :utc_datetime_usec)
    field(:checked_at, :utc_datetime_usec)
    field(:check_reason, :string)
    field(:primary, :boolean, default: false)
    field(:legacy_alias, :boolean, default: false)
    timestamps(type: :utc_datetime_usec)
  end

  def permanent(org), do: Repo.get_by(__MODULE__, organization_id: org, permanent: true)

  def verify(actor, org, id) when is_integer(id) do
    with {:ok, %{permanent: false} = address} <-
           Access.run_operator(actor, fn -> get(org, id) end),
         {:ok, states} <- check(address) do
      Access.run_operator(actor, fn ->
        with {:ok, organization} <- Ritmica.Organizations.Directory.lock_company(org),
             :ok <- online(organization),
             {:ok, current} <- get(org, id),
             true <- current.updated_at == address.updated_at,
             verified_at =
               if(Enum.all?(Map.values(states), &(&1 == :verified)), do: DateTime.utc_now()),
             {:ok, result} <-
               Repo.update(
                 change(
                   current,
                   Map.merge(states, %{verified_at: verified_at, legacy_alias: false})
                 )
               ),
             {:ok, _} <- Audit.record(actor, org, "site_address.checked", id) do
          {:ok, result}
        else
          false -> {:error, :stale_address}
          error -> error
        end
      end)
    else
      {:ok, _} -> {:error, :permanent_address}
      error -> error
    end
  end

  def set_primary(actor, org, id, expected \\ :any) when is_integer(id) do
    Access.run_operator(actor, fn ->
      with {:ok, organization} <- Ritmica.Organizations.Directory.lock_company(org),
           :ok <- online(organization),
           {:ok, address} <- get(org, id),
           true <- ready?(address),
           :ok <- expected_primary(org, expected) do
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

  defp expected_primary(org, {:requested, host}) do
    case Repo.get!(Organization, org).requested_site_slug do
      nil -> expected_primary(org, nil)
      label -> if label <> "." <> public_domain() == host, do: :ok, else: {:error, :stale_address}
    end
  end

  defp expected_primary(_, :any), do: :ok

  defp expected_primary(org, expected) do
    current =
      Repo.one(
        from(a in __MODULE__, where: a.organization_id == ^org and a.primary, select: a.id)
      )

    if current == expected, do: :ok, else: {:error, :stale_address}
  end

  defp get(org, id), do: Access.found(Repo.get_by(__MODULE__, organization_id: org, id: id))

  def online(%Organization{enabled_blocks: blocks}) do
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

  def ready?(%__MODULE__{ownership: :verified, dns: :verified, https: :verified}), do: true

  def ready?(%__MODULE__{permanent: true}), do: false

  def ready?(%__MODULE__{kind: :subdomain}),
    do: Application.get_env(:ritmica, :local_site_addresses, false)

  def ready?(_), do: false

  def public_domain do
    Application.get_env(:ritmica, :public_domain, "ritmica.local") |> String.downcase()
  end
end
