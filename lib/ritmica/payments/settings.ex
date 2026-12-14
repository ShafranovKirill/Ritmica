defmodule Ritmica.Payments.Settings do
  @moduledoc false

  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, Blocks, OrganizationStorage, Payments, Repo}
  alias Ritmica.Catalog.Service
  alias Ritmica.Payments.{Fiscal, Policy, Store, YooKassa}

  defmodule StoreRoute do
    @moduledoc false
    use Ecto.Schema

    @schema_prefix "platform"
    @primary_key false
    schema "payment_store_routes" do
      field(:organization_id, :id)
      field(:store_id, :id)
      field(:provider, :string)
      field(:account_ref, :string)
      field(:mode, Ecto.Enum, values: [:test, :live])
      field(:webhook_token, Ecto.UUID, redact: true)
    end
  end

  @write "FOR NO KEY UPDATE"

  defp manage_stores(actor, org, fun) do
    OrganizationStorage.for_account_in_block(
      actor,
      org,
      :payment_stores,
      :payments,
      fn context, _ -> fun.(OrganizationStorage.prefix(context)) end,
      @write
    )
  end

  def connect_store(actor, org, account, key, mode, receipt) do
    with {:ok, _} <- manage_stores(actor, org, fn _ -> {:ok, :authorized} end),
         true <- is_binary(account) and Regex.match?(~r/\A[0-9]{1,30}\z/, account),
         true <- mode in ["test", "live"] and is_binary(key) and byte_size(key) in 1..1024,
         {:ok, receipt} <- Fiscal.validate_settings(receipt),
         :ok <- encryption_available(),
         mode = String.to_existing_atom(mode),
         :ok <- YooKassa.verify_shop(account, key, mode) do
      manage_stores(actor, org, fn prefix ->
        identity = [organization_id: org, account_ref: account, provider: "yookassa", mode: mode]

        store =
          Repo.get_by(Store, identity, prefix: prefix) ||
            struct(Store, identity ++ [active: false, webhook_token: Ecto.UUID.generate()])

        changes =
          change(store,
            encrypted_key: YooKassa.seal_key(store, key),
            secret_ref: nil,
            receipt_settings: receipt
          )

        with {:ok, store} <-
               changes
               |> unique_constraint([:provider, :account_ref, :mode])
               |> Repo.insert_or_update(log: false, prefix: prefix),
             :ok <- bind_store(store, changes),
             {:ok, _} <-
               Audit.record(actor, org, "payment_store.connected", store.id, nil, nil,
                 prefix: prefix
               ),
             do: {:ok, store}
      end)
    else
      false -> {:error, :invalid_shop_input}
      error -> error
    end
  end

  defp encryption_available do
    if Ritmica.Mail.Crypto.configured?(), do: :ok, else: {:error, :provider_not_configured}
  end

  def register_store(operator, org, attrs) do
    with_operator_store(operator, org, fn prefix ->
      with {:ok, _} <- Access.found(Blocks.lock_organization(org, @write)),
           {:ok, settings} <- Fiscal.validate_settings(attrs[:receipt_settings]) do
        changes =
          %Store{
            organization_id: org,
            active: false,
            receipt_settings: settings,
            webhook_token: Ecto.UUID.generate()
          }
          |> cast(attrs, [:provider, :account_ref, :secret_ref, :mode])
          |> validate_required([:provider, :account_ref, :secret_ref, :mode])
          |> validate_format(:account_ref, ~r/\A[0-9]{1,30}\z/)
          |> validate_format(:secret_ref, ~r/\ARITMICA_PAYMENT_SECRET_[A-Z0-9_]{1,90}\z/)
          |> validate_format(:provider, ~r/\A[a-z][a-z0-9_]{0,30}\z/)
          |> validate_change(:provider, fn :provider, name ->
            if name == "yookassa" or
                 Map.has_key?(Application.get_env(:ritmica, :payment_adapters, %{}), name),
               do: [],
               else: [provider: "unsupported"]
          end)
          |> unique_constraint([:provider, :account_ref, :mode])

        with {:ok, store} <- Repo.insert(changes, prefix: prefix),
             :ok <- bind_store(store, changes),
             do: {:ok, store}
      end
    end)
  end

  defp bind_store(store, changes) do
    identity = Map.take(store, [:provider, :account_ref, :mode])

    route =
      Map.merge(identity, %{
        organization_id: store.organization_id,
        store_id: store.id,
        webhook_token: store.webhook_token
      })

    case Repo.insert_all(StoreRoute, [route], on_conflict: :nothing, log: false) do
      {1, _} ->
        :ok

      {0, _} ->
        case Repo.get_by(StoreRoute, identity, log: false) do
          %StoreRoute{} = existing ->
            if Map.take(existing, Map.keys(route)) == route,
              do: :ok,
              else:
                {:error,
                 add_error(changes, :account_ref, "has already been taken", constraint: :unique)}

          nil ->
            {:error, :payment_store_route_mismatch}
        end
    end
  end

  def change_store_active(actor, org, id, active) when is_boolean(active) do
    manage_stores(actor, org, fn prefix -> update_activation(actor, org, id, active, prefix) end)
  end

  def set_store_active(operator, org, id, active) when is_boolean(active) do
    with_operator_store(operator, org, fn prefix ->
      with {:ok, _} <- Access.found(Blocks.lock_organization(org, @write)),
           do: update_activation(operator, org, id, active, prefix)
    end)
  end

  defp with_operator_store(operator, org, callback) do
    Access.run_operator(operator, fn ->
      OrganizationStorage.for_organization(org, &callback.(OrganizationStorage.prefix(&1)))
    end)
  end

  defp update_activation(operator, org, id, active, prefix) do
    with {:ok, store} <- store(org, id, prefix),
         :ok <- credential_available(store, active),
         :ok <- deactivate_previous(operator, org, id, active, prefix),
         {:ok, store} <-
           store
           |> change(active: active)
           |> unique_constraint(:active, name: :payment_stores_one_active)
           |> Repo.update(),
         {:ok, _} <-
           Audit.record(operator, org, "payment_store.activation", id, nil, nil, prefix: prefix) do
      {:ok, store}
    end
  end

  defp deactivate_previous(_, _, _, false, _), do: :ok

  defp deactivate_previous(actor, org, id, true, prefix) do
    {_count, previous} =
      Repo.update_all(
        from(s in Store,
          where: s.organization_id == ^org and s.active and s.id != ^id,
          select: s.id
        ),
        [set: [active: false, updated_at: DateTime.utc_now()]],
        prefix: prefix
      )

    Repo.update_all(
      from(p in Policy, where: p.organization_id == ^org and p.store_id != ^id),
      [set: [store_id: id, updated_at: DateTime.utc_now()]],
      prefix: prefix
    )

    case previous do
      [] ->
        :ok

      [previous_id] ->
        with {:ok, _} <-
               Audit.record(actor, org, "payment_store.activation", previous_id, nil, nil,
                 prefix: prefix
               ),
             do: :ok
    end
  end

  defp credential_available(%{provider: "yookassa"} = store, true) do
    case YooKassa.secret(store) do
      {:ok, _} -> :ok
      _ -> {:error, :provider_not_configured}
    end
  end

  defp credential_available(%{provider: provider}, true) do
    if Map.has_key?(Application.get_env(:ritmica, :payment_adapters, %{}), provider),
      do: :ok,
      else: {:error, :provider_not_configured}
  end

  defp credential_available(_, _), do: :ok

  def public_policies(org, service_ids) do
    organization_id = if is_map(org), do: org.id, else: org

    case OrganizationStorage.run(organization_id, fn ->
           enabled = Payments.enabled(organization_id) == :ok

           policies =
             from(p in Policy,
               join: s in Store,
               on: s.id == p.store_id,
               where: p.organization_id == ^organization_id and p.service_id in ^service_ids,
               order_by: p.service_id,
               select:
                 {p,
                  map(s, [
                    :active,
                    :provider,
                    :secret_ref,
                    :encrypted_key,
                    :organization_id,
                    :account_ref,
                    :mode
                  ])}
             )
             |> Repo.all()
             |> Enum.map(fn {policy, store} ->
               %{
                 service_id: policy.service_id,
                 available: enabled and store.active and credential_available(store, true) == :ok,
                 late_refund_percent: policy.late_refund_percent,
                 no_show_refund_percent: policy.no_show_refund_percent
               }
             end)

           {:ok, policies}
         end) do
      {:ok, policies} -> policies
      _ -> []
    end
  end

  def sync_service_prepayment(actor, org, service_id, false),
    do: set_prepaid(actor, org, service_id, nil)

  def sync_service_prepayment(actor, org, service_id, true) do
    with_policy_storage(actor, org, fn opts ->
      case Repo.get_by(Policy, [organization_id: org, service_id: service_id], opts) do
        %Policy{} = existing ->
          {:ok, existing}

        nil ->
          case save_policy(org, service_id, %{}, opts) do
            {:error, :inactive_store} -> {:error, {:invalid_field, :prepayment_required}}
            result -> result
          end
      end
    end)
  end

  def set_prepaid(actor, org, service_id, nil) do
    with_policy_storage(actor, org, fn opts ->
      Repo.delete_all(
        from(p in Policy, where: p.organization_id == ^org and p.service_id == ^service_id),
        opts
      )

      sync_service_flag(org, service_id, false, opts)
      {:ok, :disabled}
    end)
  end

  def set_prepaid(actor, org, service_id, attrs) when is_map(attrs) do
    with_policy_storage(actor, org, &save_policy(org, service_id, attrs, &1))
  end

  defp with_policy_storage(actor, org, callback) do
    OrganizationStorage.for_account_locked(actor, org, :manage, @write, fn context, _ ->
      callback.(prefix: OrganizationStorage.prefix(context))
    end)
  end

  defp save_policy(org, service_id, attrs, opts) do
    with :ok <- Payments.enabled(org),
         {:ok, service} <-
           Access.found(
             Repo.get_by(
               Service.with_terms(from(s in Service, lock: "FOR NO KEY UPDATE")),
               [id: service_id, organization_id: org],
               opts
             )
           ),
         true <-
           Service.online_allowed?(service.payment_modes) || {:error, :online_payment_required},
         {:ok, store} <- active_store(org, Map.get(attrs, :store_id), opts[:prefix]) do
      policy =
        Repo.get_by(Policy, [organization_id: org, service_id: service_id], opts) ||
          %Policy{organization_id: org, service_id: service_id}

      policy
      |> cast(attrs, [
        :late_refund_percent,
        :no_show_refund_percent
      ])
      |> put_change(:store_id, store.id)
      |> put_new_defaults(
        late_refund_percent: 0,
        no_show_refund_percent: 0
      )
      |> validate_number(:late_refund_percent,
        greater_than_or_equal_to: 0,
        less_than_or_equal_to: 100
      )
      |> validate_number(:no_show_refund_percent,
        greater_than_or_equal_to: 0,
        less_than_or_equal_to: 100
      )
      |> Repo.insert_or_update(opts)
      |> case do
        {:ok, _} = result ->
          sync_service_flag(org, service_id, true, opts)
          result

        error ->
          error
      end
    end
  end

  defp sync_service_flag(org, service_id, required, opts) do
    Repo.update_all(
      from(s in Service,
        where:
          s.organization_id == ^org and s.id == ^service_id and s.prepayment_required != ^required
      ),
      [set: [prepayment_required: required, updated_at: DateTime.utc_now()]],
      opts
    )
  end

  def stores(actor, org, :staff) do
    Payments.managed(actor, org, fn _ ->
      with :ok <- Payments.enabled(org), do: {:ok, store_rows(org)}
    end)
  end

  def stores(actor, org, :settings) do
    manage_stores(actor, org, fn prefix ->
      {:ok,
       Repo.all(
         from(s in Store,
           where: s.organization_id == ^org,
           order_by: s.id,
           select: map(s, [:id, :provider, :account_ref, :mode, :active, :webhook_token])
         ),
         prefix: prefix
       )}
    end)
  end

  def stores(actor, org, :operator) do
    with_operator_store(actor, org, fn prefix ->
      with :ok <- Payments.enabled(org), do: {:ok, store_rows(org, prefix)}
    end)
  end

  def webhook_route(token) when is_binary(token) do
    with {:ok, token} <- Ecto.UUID.cast(token),
         %StoreRoute{} = route <- Repo.get_by(StoreRoute, webhook_token: token) do
      {:ok, route}
    else
      _ -> {:error, :not_found}
    end
  end

  def webhook_route(_), do: {:error, :not_found}

  defp store_rows(org, prefix \\ Repo.organization_prefix() || "public") do
    Repo.all(
      from(s in Store,
        where: s.organization_id == ^org,
        order_by: s.id,
        select: map(s, [:id, :provider, :account_ref, :mode, :active])
      ),
      prefix: prefix
    )
  end

  def checkout_settings(actor, org) do
    OrganizationStorage.for_account_in_block(actor, org, :manage, :payments, fn context, _ ->
      prefix = OrganizationStorage.prefix(context)

      {:ok,
       %{
         stores: store_rows(org, prefix),
         services:
           Repo.all(
             Service.with_terms(
               from(s in Service, where: s.organization_id == ^org, order_by: s.name)
             ),
             prefix: prefix
           ),
         policies: Repo.all(from(p in Policy, where: p.organization_id == ^org), prefix: prefix)
       }}
    end)
  end

  def cancellation_policies(actor, org) do
    Access.run_in_block(actor, org, :manage, :payments, fn _member ->
      {:ok,
       Repo.all(
         from(p in Policy,
           join: s in Service,
           on: s.id == p.service_id and s.organization_id == p.organization_id,
           where: p.organization_id == ^org,
           order_by: s.name,
           select: {p, s.name}
         )
       )}
    end)
  end

  def update_cancellation_policy(actor, org, policy_id, attrs, expected \\ :any) do
    Access.run_in_block(
      actor,
      org,
      :manage,
      :payments,
      fn _member ->
        with {:ok, policy} <-
               Access.found(Repo.get_by(Policy, id: policy_id, organization_id: org)),
             :ok <- Repo.check_revision(policy, expected),
             {:ok, policy} <- policy |> cancellation_changeset(attrs) |> Repo.update(),
             {:ok, _} <-
               Audit.record(actor, org, "payment.cancellation_policy_updated", policy.service_id) do
          {:ok, policy}
        end
      end,
      @write
    )
  end

  def cancellation_changeset(policy, attrs) do
    fields = [:late_refund_percent, :no_show_refund_percent]

    policy
    |> cast(attrs, fields)
    |> validate_required(fields)
    |> validate_number(:late_refund_percent,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 100
    )
    |> validate_number(:no_show_refund_percent,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 100
    )
  end

  defp put_new_defaults(changeset, defaults) do
    Enum.reduce(defaults, changeset, fn {key, value}, cs ->
      if is_nil(get_field(cs, key)), do: put_change(cs, key, value), else: cs
    end)
  end

  def set_refund_access(actor, org, membership_id, granted) when is_boolean(granted) do
    Access.run_locked(actor, org, :manage, @write, fn _ ->
      with {:ok, member} <-
             Access.found(
               Repo.get_by(Ritmica.Identity.Membership,
                 organization_id: org,
                 id: membership_id,
                 role: :admin
               )
             ),
           {:ok, member} <- Repo.update(change(member, refund_payments: granted)),
           {:ok, _} <- Audit.record(actor, org, "membership.refund_access", member.id) do
        {:ok, member}
      end
    end)
  end

  def store(org, id, prefix \\ Repo.organization_prefix() || "public")

  def store(org, id, prefix) when is_integer(id),
    do: Access.found(Repo.get_by(Store, [organization_id: org, id: id], prefix: prefix))

  def store(_, _, _), do: {:error, :not_found}

  def active_store(org, id, prefix \\ Repo.organization_prefix() || "public")

  def active_store(org, nil, prefix) do
    case Repo.get_by(Store, [organization_id: org, active: true], prefix: prefix) do
      nil -> {:error, :inactive_store}
      store -> {:ok, store}
    end
  end

  def active_store(org, id, prefix) do
    with {:ok, %Store{active: true} = store} <- store(org, id, prefix),
         do: {:ok, store},
         else: (_ -> {:error, :inactive_store})
  end

  def checkout_store(org, id, prefix \\ Repo.organization_prefix() || "public") do
    with {:ok, store} <- active_store(org, id, prefix),
         :ok <- credential_available(store, true),
         do: {:ok, store}
  end
end
