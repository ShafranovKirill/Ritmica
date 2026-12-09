defmodule Ritmica.SiteAddresses do
  use Gettext, backend: Ritmica.Gettext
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

  def subdomain_host(label), do: host(:subdomain, label)

  def validate_subdomain(label) do
    with {:ok, host} <- subdomain_host(label),
         :ok <- available_legacy_address(:subdomain, label, nil),
         false <- Repo.exists?(from(a in __MODULE__, where: a.host == ^host)) do
      {:ok, host}
    else
      true -> {:error, :address_unavailable}
      error -> error
    end
  end

  @ru_letters String.graphemes("абвгдеёжзийклмнопрстуфхцчшщъыьэюя")
  @latin_letters ~w(a b v g d e yo zh z i y k l m n o p r s t u f kh ts ch sh shch - y - e yu ya)
  @transliteration Map.new(Enum.zip(@ru_letters, @latin_letters))

  def suggest_subdomain(name) do
    label =
      (name || "")
      |> String.downcase()
      |> String.normalize(:nfd)
      |> then(&Regex.replace(~r/\p{Mn}/u, &1, ""))
      |> String.graphemes()
      |> Enum.map_join(&Map.get(@transliteration, &1, &1))
      |> then(&Regex.replace(~r/[^a-z0-9]+/, &1, "-"))
      |> String.slice(0, 55)
      |> String.trim("-")

    label = if label == "", do: "studio", else: label

    Stream.iterate(1, &(&1 + 1))
    |> Enum.find_value(fn i ->
      candidate = if i == 1, do: label, else: "#{label}-#{i}"
      if match?({:ok, _}, validate_subdomain(candidate)), do: candidate
    end)
  end

  def lock_creation_hosts(slug, host) do
    [slug <> "." <> public_domain(), host]
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.each(&lock_host/1)
  end

  def reserve_permanent(actor, org, host) do
    label = String.split(host, ".", parts: 2) |> hd()

    with {:ok, ^host} <- subdomain_host(label),
         :ok <- available_legacy_address(:subdomain, label, org),
         {:ok, %{id: id} = address} when not is_nil(id) <-
           Repo.insert(
             %__MODULE__{
               organization_id: org,
               host: host,
               kind: :subdomain,
               ownership: :verified,
               permanent: true,
               primary: true,
               verification_token: Workplace.random_token()
             },
             on_conflict: :nothing,
             conflict_target: [:host]
           ),
         {:ok, _} <- Audit.record(actor, org, "site_address.claimed", address.id),
         {:ok, _} <- Ritmica.SiteAddresses.PermanentCheck.enqueue_initial(actor, address) do
      {:ok, address}
    else
      {:ok, %{id: nil}} -> {:error, :address_unavailable}
      error -> error
    end
  end

  def owner_status(actor, org) do
    Access.run_in_block(actor, org, :manage, :online_booking, fn _ ->
      {:ok,
       Repo.all(
         from(a in __MODULE__,
           where: a.organization_id == ^org,
           order_by: [desc: a.primary, asc: a.id],
           select: map(a, [:host, :primary, :ownership, :dns, :https])
         )
       )}
    end)
  end

  def list(actor, org) when is_integer(org) do
    Access.run_operator(actor, fn ->
      {:ok, Repo.all(from(a in __MODULE__, where: a.organization_id == ^org, order_by: a.id))}
    end)
  end

  def change_subdomain(actor, org, label) do
    Access.run_operator(actor, fn ->
      with {:ok, organization} <- Organizations.lock(org),
           {:ok, address} <- claim(actor, org, :subdomain, label),
           {:ok, _} <-
             Repo.update(change(organization, requested_site_slug: normalize_label(label))) do
        if ready?(address), do: set_primary(actor, org, address.id), else: {:ok, address}
      end
    end)
  end

  def claim(actor, org, kind, requested)
      when kind in [:subdomain, :custom] and is_binary(requested) do
    Access.run_operator(actor, fn ->
      with {:ok, organization} <- Organizations.lock(org),
           :ok <- allow_address_kind(org, kind),
           :ok <- online(organization),
           {:ok, host} <- host(kind, requested),
           :ok <- lock_host(host),
           :ok <- available_legacy_address(kind, requested, org) do
        case Repo.get_by(__MODULE__, host: host) do
          %__MODULE__{organization_id: ^org, kind: ^kind} = address ->
            with {:ok, _} <- Ritmica.SiteAddresses.RegRu.enqueue(actor, address),
                 do: {:ok, address}

          nil ->
            claim_new(actor, org, kind, host)

          _ ->
            {:error, :address_unavailable}
        end
      end
    end)
  end

  def claim(_, _, _, _), do: {:error, :invalid_address}

  defp allow_address_kind(org, :subdomain) do
    if permanent(org), do: {:error, :permanent_address}, else: :ok
  end

  defp allow_address_kind(_, :custom), do: :ok

  def verify(actor, org, id) when is_integer(id) do
    with {:ok, %{permanent: false} = address} <-
           Access.run_operator(actor, fn -> get(org, id) end),
         {:ok, states} <- check(address) do
      Access.run_operator(actor, fn ->
        with {:ok, organization} <- Organizations.lock(org),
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
      with {:ok, organization} <- Organizations.lock(org),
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

  def ready_url(org) do
    case Repo.get_by(__MODULE__, organization_id: org, primary: true) do
      address ->
        if ready?(address), do: {:ok, url(address)}, else: {:error, :address_not_ready}
    end
  end

  def resolve(host, legacy? \\ false) do
    query =
      from(a in __MODULE__,
        join: org in Organization,
        on: a.organization_id == org.id,
        where:
          a.host == ^host and
            ((a.ownership == :verified and a.dns == :verified and a.https == :verified) or
               (^legacy? and a.legacy_alias)),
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
             {:ok, _} <- Ritmica.SiteAddresses.RegRu.enqueue(actor, address),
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

  defp ready?(%__MODULE__{permanent: true}), do: false

  defp ready?(%__MODULE__{kind: :subdomain}),
    do: Application.get_env(:ritmica, :local_site_addresses, false)

  defp ready?(_), do: false

  defp url(address) do
    if address.kind == :subdomain && Application.get_env(:ritmica, :local_site_addresses, false) do
      "http://127.0.0.1:4000" <>
        Publication.permanent_path(Repo.get!(Organization, address.organization_id).slug)
    else
      "https://#{address.host}/form"
    end
  end

  defp host(:subdomain, name) when is_binary(name) and byte_size(name) <= 253 do
    if String.valid?(name) do
      slug = normalize_label(name)
      host = slug <> "." <> public_domain()

      cond do
        Organization.reserved_slug?(slug) or Publication.PublishedForm.canonical_host?(host) ->
          {:error, :reserved_address}

        byte_size(slug) in 1..63 and Regex.match?(~r/\A[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\z/, slug) ->
          {:ok, host}

        true ->
          {:error, :invalid_address}
      end
    else
      {:error, :invalid_address}
    end
  end

  defp host(:subdomain, _), do: {:error, :invalid_address}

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

    host == domain or Publication.PublishedForm.canonical_host?(host) or
      String.ends_with?(host, "." <> domain)
  end

  defp available_legacy_address(:custom, _, _), do: :ok

  defp available_legacy_address(:subdomain, name, org) do
    case Repo.get_by(Organization, slug: normalize_label(name)) do
      nil -> :ok
      %Organization{id: ^org} -> :ok
      _ -> {:error, :address_unavailable}
    end
  end

  defp normalize_label(value), do: value |> String.trim() |> String.downcase(:ascii)

  def public_domain do
    Application.get_env(:ritmica, :public_domain, "ritmica.local") |> String.downcase()
  end

  def error_message(:permanent_address), do: gettext("После создания изменить поддомен нельзя.")

  def error_message(:invalid_address),
    do: gettext("Используйте буквы a–z, цифры и дефис внутри имени.")

  def error_message(:reserved_address), do: gettext("Это имя используется платформой.")
  def error_message(:address_unavailable), do: gettext("Этот адрес занят. Выберите другое имя.")

  def error_message(:verification_unavailable),
    do: gettext("Проверка адреса временно недоступна.")

  def error_message(:stale_address),
    do: gettext("Основной адрес изменился. Откройте актуальные данные.")

  def error_message(:address_not_ready), do: gettext("Адрес ещё не готов.")
  def error_message(_), do: gettext("Адрес недоступен для этой операции.")

  def status_label(:verified), do: gettext("Подтверждено")
  def status_label(:failed), do: gettext("Проверка не пройдена")
  def status_label(_), do: gettext("Ожидает проверки")
end
