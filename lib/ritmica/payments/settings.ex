defmodule Ritmica.Payments.Settings do
  @moduledoc false

  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, Blocks, Payments, Repo}
  alias Ritmica.Catalog.Service
  alias Ritmica.Payments.{Fiscal, Policy, Store}

  @write "FOR NO KEY UPDATE"

  def register_store(operator, org, attrs) do
    Access.run_operator(operator, fn ->
      with {:ok, _} <- Access.found(Blocks.lock_organization(org, @write)),
           {:ok, settings} <- Fiscal.validate_settings(attrs[:receipt_settings]) do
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
        |> Repo.insert()
      end
    end)
  end

  # Operator attests that the configured seller, credentials and fiscal mode passed onboarding.
  def set_store_active(operator, org, id, active) when is_boolean(active) do
    Access.run_operator(operator, fn ->
      with {:ok, _} <- Access.found(Blocks.lock_organization(org, @write)),
           {:ok, store} <- store(org, id),
           :ok <- credential_available(store, active),
           {:ok, store} <- Repo.update(change(store, active: active)),
           {:ok, _} <- Audit.record(operator, org, "payment_store.activation", id) do
        {:ok, store}
      end
    end)
  end

  defp credential_available(%{provider: "yookassa", secret_ref: ref}, true) do
    if System.get_env(ref) in [nil, ""], do: {:error, :provider_not_configured}, else: :ok
  end

  defp credential_available(%{provider: provider}, true) do
    if Map.has_key?(Application.get_env(:ritmica, :payment_adapters, %{}), provider),
      do: :ok,
      else: {:error, :provider_not_configured}
  end

  defp credential_available(_, _), do: :ok

  def public_policies(org, service_ids) do
    enabled = Payments.enabled(org) == :ok

    from(p in Policy,
      join: s in Store,
      on: s.id == p.store_id,
      where: p.organization_id == ^org and p.service_id in ^service_ids,
      order_by: p.service_id,
      select: {p, map(s, [:active, :provider, :secret_ref])}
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
  end

  def sync_service_prepayment(actor, org, service_id, false),
    do: set_prepaid(actor, org, service_id, nil)

  def sync_service_prepayment(actor, org, service_id, true) do
    case Repo.get_by(Policy, organization_id: org, service_id: service_id) do
      %Policy{} = existing ->
        {:ok, existing}

      nil ->
        case Repo.all(
               from(s in Store,
                 where: s.organization_id == ^org and s.active,
                 select: s.id,
                 limit: 2
               )
             ) do
          [store_id] -> set_prepaid(actor, org, service_id, %{store_id: store_id})
          _ -> {:error, {:invalid_field, :prepayment_required}}
        end
    end
  end

  def set_prepaid(actor, org, service_id, nil) do
    Access.run_locked(actor, org, :manage, @write, fn _ ->
      Repo.delete_all(
        from(p in Policy, where: p.organization_id == ^org and p.service_id == ^service_id)
      )

      sync_service_flag(org, service_id, false)
      {:ok, :disabled}
    end)
  end

  def set_prepaid(actor, org, service_id, %{store_id: store_id} = attrs) do
    Access.run_locked(actor, org, :manage, @write, fn _ ->
      with :ok <- Payments.enabled(org),
           {:ok, _} <- Access.found(Repo.get_by(Service, id: service_id, organization_id: org)),
           {:ok, store} <- active_store(org, store_id) do
        policy =
          Repo.get_by(Policy, organization_id: org, service_id: service_id) ||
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
        |> Repo.insert_or_update()
        |> case do
          {:ok, _} = result ->
            sync_service_flag(org, service_id, true)
            result

          error ->
            error
        end
      end
    end)
  end

  defp sync_service_flag(org, service_id, required) do
    Repo.update_all(
      from(s in Service,
        where:
          s.organization_id == ^org and s.id == ^service_id and s.prepayment_required != ^required
      ),
      set: [prepayment_required: required, updated_at: DateTime.utc_now()]
    )
  end

  def stores(actor, org, :staff) do
    Payments.managed(actor, org, fn _ ->
      with :ok <- Payments.enabled(org), do: {:ok, store_rows(org)}
    end)
  end

  def stores(actor, org, :operator) do
    Access.run_operator(actor, fn ->
      with :ok <- Payments.enabled(org), do: {:ok, store_rows(org)}
    end)
  end

  defp store_rows(org) do
    Repo.all(
      from(s in Store,
        where: s.organization_id == ^org,
        order_by: s.id,
        select: map(s, [:id, :provider, :account_ref, :mode, :active])
      )
    )
  end

  def checkout_settings(actor, org) do
    Access.run_in_block(actor, org, :manage, :payments, fn _ ->
      {:ok,
       %{
         stores: store_rows(org),
         services:
           Repo.all(from(s in Service, where: s.organization_id == ^org, order_by: s.name)),
         policies: Repo.all(from(p in Policy, where: p.organization_id == ^org))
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

  def store(org, id) when is_integer(id),
    do: Access.found(Repo.get_by(Store, organization_id: org, id: id))

  def store(_, _), do: {:error, :not_found}

  def active_store(org, id) do
    with {:ok, %Store{active: true} = store} <- store(org, id),
         do: {:ok, store},
         else: (_ -> {:error, :inactive_store})
  end

  def checkout_store(org, id) do
    with {:ok, store} <- active_store(org, id),
         :ok <- credential_available(store, true),
         do: {:ok, store}
  end
end
