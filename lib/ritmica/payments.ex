defmodule Ritmica.Payments do
  @moduledoc "Seller configuration, checkout, allocation and the local cash journal."
  import Ecto.Query
  import Ecto.Changeset

  alias Ritmica.{Access, Audit, Blocks, Bookings, Certificates, Passes, Publication, Repo}
  alias Ritmica.Catalog.Service
  alias Ritmica.Scheduling.{Booking, Command, Journal}

  alias Ritmica.Payments.{
    Refund,
    Attempt,
    CashEntry,
    Decision,
    Fiscal,
    Inbox,
    Policy,
    Provider,
    Receipt,
    Refunds,
    Share,
    Store,
    Worker,
    YooKassa
  }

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

  defp credential_available(%Store{provider: "yookassa", secret_ref: ref}, true) do
    if System.get_env(ref) in [nil, ""], do: {:error, :provider_not_configured}, else: :ok
  end

  defp credential_available(_, _), do: :ok

  def public_policies(org, service_ids) do
    enabled = enabled(org) == :ok

    Repo.all(
      from(p in Policy,
        join: s in Store,
        on: s.id == p.store_id,
        where: p.organization_id == ^org and p.service_id in ^service_ids,
        order_by: p.service_id,
        select: %{
          service_id: p.service_id,
          available: s.active and ^enabled,
          late_refund_percent: p.late_refund_percent,
          no_show_refund_percent: p.no_show_refund_percent
        }
      )
    )
  end

  def set_prepaid(actor, org, service_id, nil) do
    Access.run_locked(actor, org, :manage, @write, fn _ ->
      Repo.delete_all(
        from(p in Policy, where: p.organization_id == ^org and p.service_id == ^service_id)
      )

      {:ok, :disabled}
    end)
  end

  def set_prepaid(actor, org, service_id, %{store_id: store_id} = attrs) do
    Access.run_locked(actor, org, :manage, @write, fn _ ->
      with :ok <- enabled(org),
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
      end
    end)
  end

  def cancellation_policies(actor, org) do
    Access.run_in_block(actor, org, :manage, :payments, fn _member, _org ->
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

  def update_cancellation_policy(actor, org, policy_id, attrs) do
    Access.run_in_block(
      actor,
      org,
      :manage,
      :payments,
      fn _member, _org ->
        with {:ok, policy} <-
               Access.found(Repo.get_by(Policy, id: policy_id, organization_id: org)),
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

  @doc false
  def hold(organization_id, bookings) do
    if Enum.all?(bookings, &(&1.price_minor == 0)),
      do: {:ok, false},
      else: hold_priced(organization_id, bookings)
  end

  defp hold_priced(organization_id, bookings) do
    policies =
      Enum.map(
        bookings,
        &Repo.get_by(Policy, organization_id: organization_id, service_id: &1.service_id)
      )

    case Enum.uniq(Enum.map(policies, &(&1 && &1.store_id))) do
      [nil] ->
        {:ok, false}

      [id] ->
        with {:ok, _} <- new_attempt(organization_id, bookings, :reserve, id, nil, policies),
             do: {:ok, true}

      _ ->
        {:error, :mixed_payment_requirements}
    end
  end

  @doc false
  def public_result(org, ids) do
    query =
      from(s in Share,
        join: a in Attempt,
        on: a.id == s.attempt_id,
        where: s.organization_id == ^org and s.booking_id == ^hd(ids) and a.kind == :reserve,
        order_by: a.id,
        limit: 1,
        select: a
      )

    case Repo.one(query) do
      nil -> {:ok, ids}
      attempt -> {:ok, view(attempt)}
    end
  end

  def status(reference) do
    with {:ok, reference} <- Ecto.UUID.cast(reference),
         {:ok, attempt} <-
           Access.found(
             Repo.one(
               from(a in Attempt,
                 where: a.reference == ^reference and a.kind != :cash
               )
             )
           ) do
      {:ok, view(attempt)}
    else
      _ -> {:error, :not_found}
    end
  end

  def charge(actor, org, key, booking_ids, kind, store_id \\ nil)
      when kind in [:cash, :link] and is_list(booking_ids) and length(booking_ids) in 1..104 do
    managed(actor, org, fn member ->
      Command.run(
        org,
        "payment." <> Atom.to_string(kind),
        key,
        {actor, booking_ids, store_id},
        fn ->
          with {:ok, bookings} <- scoped_bookings(member, booking_ids),
               true <-
                 Enum.all?(
                   bookings,
                   &(&1.status in [:confirmed, :completed] and not &1.payment_hold)
                 ),
               :ok <- no_charge(bookings),
               {:ok, attempt} <-
                 new_attempt(
                   org,
                   bookings,
                   kind,
                   store_id,
                   actor,
                   Enum.map(
                     bookings,
                     &Repo.get_by(Policy, organization_id: org, service_id: &1.service_id)
                   )
                 ) do
            {:ok, [attempt.id]}
          else
            false -> {:error, :invalid_booking_state}
            error -> error
          end
        end,
        &{:ok, &1}
      )
      |> case do
        {:ok, [id]} ->
          attempt = Repo.get!(Attempt, id)

          with {:ok, _} <- scoped_bookings(member, Enum.map(shares(attempt), & &1.booking_id)),
               do: {:ok, view(attempt)}

        error ->
          error
      end
    end)
  end

  def start_pass_sale(actor, org, key, customer_id, store_id, price_minor, terms)
      when is_integer(price_minor) and price_minor in 1..999_999_999_999 do
    managed(actor, org, fn member ->
      Command.run(
        org,
        "payment.package",
        key,
        {actor, customer_id, store_id, price_minor, terms},
        fn ->
          with :ok <- enabled(org),
               {:ok, store} <- active_store(org, store_id),
               {:ok, customer} <- Ritmica.Customers.scoped_customer(member, customer_id),
               {:ok, terms} <- Passes.terms(org, terms),
               {:ok, attempt} <-
                 insert_attempt(
                   org,
                   customer.id,
                   :package,
                   store,
                   actor,
                   price_minor,
                   "RUB",
                   terms
                 ) do
            {:ok, [attempt.id]}
          end
        end,
        &{:ok, &1}
      )
      |> case do
        {:ok, [id]} ->
          with {:ok, _} <- Ritmica.Customers.scoped_customer(member, customer_id),
               do: {:ok, view(Repo.get!(Attempt, id))}

        error ->
          error
      end
    end)
  end

  def booking_details(actor, org, booking_id) do
    managed(actor, org, fn member ->
      with {:ok, booking} <- Journal.note_target(member, booking_id) do
        shares = Repo.all(from(s in Share, where: s.booking_id == ^booking.id, order_by: s.id))
        {:ok, Enum.map(shares, &share_details/1)}
      end
    end)
  end

  defp share_details(share) do
    attempt = Repo.get!(Attempt, share.attempt_id)

    refunds =
      from(r in Refund,
        where: r.share_id == ^share.id or (r.attempt_id == ^attempt.id and is_nil(r.share_id)),
        order_by: r.id
      )

    refund_ids = from(r in refunds, select: r.id)

    receipts =
      Repo.all(
        from(r in Receipt,
          where:
            r.attempt_id == ^attempt.id and
              (r.share_id == ^share.id or
                 r.refund_id in subquery(refund_ids) or
                 (is_nil(r.share_id) and is_nil(r.refund_id))),
          order_by: r.id,
          select: map(r, [:id, :kind, :status, :external_id, :amount_minor])
        )
      )

    %{
      share: share,
      payment: Map.take(attempt, [:id, :kind, :status, :currency, :store_id]),
      decision: Repo.get_by(Decision, share_id: share.id),
      refunds: Repo.all(refunds),
      receipts: receipts
    }
  end

  def journal(actor, org, branch_id) do
    managed(actor, org, fn member ->
      with {:ok, _} <- Access.branch(member, branch_id) do
        branches = from(b in Access.branches(member), select: b.id)

        {:ok,
         Repo.all(
           from(e in CashEntry,
             as: :entry,
             join: a in Attempt,
             on: a.id == e.attempt_id,
             join: c in Ritmica.Customers.Customer,
             on: c.id == a.customer_id,
             where:
               e.organization_id == ^org and c.branch_id == ^branch_id and
                 not exists(
                   from(s in Share,
                     as: :share,
                     join: b in Booking,
                     on: b.id == s.booking_id,
                     where:
                       s.attempt_id == parent_as(:entry).attempt_id and
                         b.branch_id not in subquery(branches)
                   )
                 ),
             order_by: e.id
           )
         )}
      end
    end)
  end

  def webhook(token, payload) do
    Repo.transact(fn ->
      with {:ok, token} <- Ecto.UUID.cast(token),
           {:ok, store} <- Access.found(Repo.get_by(Store, webhook_token: token)),
           {:ok, event} <- Provider.adapter(store).event(payload) do
        now = DateTime.utc_now()

        row =
          Map.merge(event, %{
            store_id: store.id,
            organization_id: store.organization_id,
            inserted_at: now,
            updated_at: now
          })

        case Repo.insert_all(Inbox, [row], on_conflict: :nothing, returning: [:id]) do
          {1, [inbox]} -> Worker.enqueue(:inbox, inbox.id)
          {0, []} -> {:ok, :duplicate}
        end
      end
    end)
  end

  @doc false
  def settle(attempt, payload) do
    transact(attempt.organization_id, fn ->
      current = Repo.get!(Attempt, attempt.id)
      with :ok <- verify_payment(current, payload), do: reconcile_payment(current, payload)
    end)
  end

  defp verify_payment(attempt, payload) do
    store = Repo.get!(Store, attempt.store_id)
    external = payload["id"]

    if YooKassa.valid_id?(external) and attempt.external_id in [nil, external] and
         payload["status"] in ["pending", "waiting_for_capture", "succeeded", "canceled"] and
         payload["test"] == (store.mode == :test) and
         get_in(payload, ["recipient", "account_id"]) == store.account_ref and
         get_in(payload, ["metadata", "ritmica_attempt"]) == attempt.reference and
         YooKassa.matches_amount?(payload["amount"], attempt.amount_minor, attempt.currency),
       do: :ok,
       else: {:error, :provider_mismatch}
  end

  defp reconcile_payment(%Attempt{status: status} = attempt, _)
       when status in [:succeeded, :canceled],
       do: {:ok, attempt}

  defp reconcile_payment(attempt, payload) do
    now = DateTime.utc_now()
    deadline_passed = attempt.release_at && DateTime.compare(now, attempt.release_at) != :lt
    booking_started = attempt.kind == :reserve and any_started?(attempt, now)
    release? = deadline_passed || booking_started || payload["status"] == "canceled"

    with {:ok, attempt} <- if(release?, do: release(attempt, now), else: {:ok, attempt}),
         {:ok, attempt} <-
           Repo.update(
             change(attempt,
               external_id: payload["id"],
               checkout_url: checkout_url(payload, attempt.checkout_url)
             )
           ) do
      case payload["status"] do
        "succeeded" -> succeed(attempt)
        "canceled" -> Repo.update(change(attempt, status: :canceled))
        _ -> {:ok, attempt}
      end
    end
  end

  defp checkout_url(payload, existing) do
    case get_in(payload, ["confirmation", "confirmation_url"]) do
      url when is_binary(url) ->
        case URI.parse(url) do
          %URI{scheme: "https", host: host, userinfo: nil} when is_binary(host) -> url
          _ -> existing
        end

      _ ->
        existing
    end
  end

  def expire(attempt) do
    transact(attempt.organization_id, fn ->
      current = Repo.get!(Attempt, attempt.id)
      now = DateTime.utc_now()

      if (current.status in [:pending, :review] and current.release_at) &&
           DateTime.compare(now, current.release_at) != :lt,
         do: release(current, now),
         else: {:ok, current}
    end)
  end

  @doc false
  def release(%Attempt{released_at: nil} = attempt, now) do
    with :ok <- Bookings.finish_payment_hold(shares(attempt), :release),
         {:ok, updated} <- Repo.update(change(attempt, released_at: now)) do
      Repo.update_all(from(s in Share, where: s.attempt_id == ^attempt.id), set: [active: false])
      {:ok, updated}
    end
  end

  def release(attempt, _), do: {:ok, attempt}

  defp succeed(attempt) do
    with {:ok, attempt} <- Repo.update(change(attempt, status: :succeeded)),
         {:ok, _} <- cash_entry(attempt, nil),
         {:ok, _} <- Fiscal.charge(attempt),
         :ok <- fulfill(attempt) do
      {:ok, attempt}
    end
  end

  defp fulfill(%Attempt{released_at: at} = attempt) when not is_nil(at) do
    with {:ok, _} <- Refunds.late(attempt), do: :ok
  end

  defp fulfill(%Attempt{kind: :reserve} = attempt),
    do: Bookings.finish_payment_hold(shares(attempt), :confirm)

  defp fulfill(%Attempt{kind: :package} = attempt), do: Passes.fulfill_sale(attempt)
  defp fulfill(attempt), do: Refunds.settle_cancelled_link(attempt)

  defp any_started?(attempt, now) do
    Repo.exists?(
      from(s in Share,
        join: b in Booking,
        on: b.id == s.booking_id,
        where: s.attempt_id == ^attempt.id and b.starts_at <= ^now
      )
    )
  end

  defp new_attempt(org, bookings, kind, store_id, actor, policies) do
    if kind in [:link, :cash] do
      bookings =
        Enum.map(bookings, &%{&1 | price_minor: &1.price_minor - Certificates.credit(&1.id)})

      persist_attempt(org, bookings, kind, store_id, actor, policies)
    else
      persist_attempt(org, bookings, kind, store_id, actor, policies)
    end
  end

  defp persist_attempt(org, bookings, kind, store_id, actor, policies) do
    amount = Enum.sum(Enum.map(bookings, & &1.price_minor))
    currency = hd(bookings).currency
    customer = hd(bookings).customer_id
    positive = Enum.filter(Enum.zip(bookings, policies), fn {b, _} -> b.price_minor > 0 end)

    with :ok <- enabled(org),
         true <-
           amount in 1..999_999_999_999 and
             Enum.all?(bookings, &(&1.currency == currency and &1.customer_id == customer)) and
             (kind == :cash or currency == "RUB"),
         {:ok, store} <- charge_store(org, kind, store_id),
         :ok <- check_seller(store, policies),
         {:ok, attempt} <-
           insert_attempt(org, customer, kind, store, actor, amount, currency, nil),
         :ok <-
           allocate(
             attempt,
             if(kind == :reserve, do: Enum.zip(bookings, policies), else: positive)
           ),
         {:ok, attempt} <- finish_new(attempt) do
      {:ok, attempt}
    else
      false -> {:error, :invalid_payment_total}
      error -> error
    end
  end

  defp insert_attempt(org, customer, kind, store, actor, amount, currency, terms) do
    now = DateTime.utc_now()
    reference = Ecto.UUID.generate()
    expires = if kind == :reserve, do: DateTime.add(now, 10, :minute)
    release = if expires, do: DateTime.add(expires, 5, :minute)

    Repo.insert(%Attempt{
      organization_id: org,
      store_id: store && store.id,
      customer_id: customer,
      actor_id: actor,
      kind: kind,
      status: :pending,
      reference: reference,
      amount_minor: amount,
      currency: currency,
      package_terms: terms,
      expires_at: expires,
      release_at: release,
      return_url: if(store, do: Publication.base_url() <> "/payments/status/" <> reference)
    })
  end

  defp allocate(attempt, pairs) do
    now = DateTime.utc_now()

    rows =
      Enum.map(pairs, fn {booking, policy} ->
        %{
          organization_id: attempt.organization_id,
          attempt_id: attempt.id,
          booking_id: booking.id,
          amount_minor: booking.price_minor,
          policy: policy_snapshot(policy),
          active: true,
          inserted_at: now,
          updated_at: now
        }
      end)

    Repo.insert_all(Share, rows)
    :ok
  end

  defp policy_snapshot(nil), do: %{"late_refund_percent" => 0, "no_show_refund_percent" => 0}

  defp policy_snapshot(policy),
    do: %{
      "late_refund_percent" => policy.late_refund_percent,
      "no_show_refund_percent" => policy.no_show_refund_percent
    }

  defp finish_new(%Attempt{kind: :cash} = attempt), do: succeed(attempt)

  defp finish_new(attempt) do
    with {:ok, _} <- Worker.enqueue(:payment, attempt.id),
         {:ok, _} <- enqueue_deadlines(attempt),
         do: {:ok, attempt}
  end

  defp enqueue_deadlines(%Attempt{kind: :reserve} = attempt) do
    with {:ok, _} <- Worker.enqueue(:payment, attempt.id, scheduled_at: attempt.expires_at),
         do: Worker.enqueue(:expire, attempt.id, scheduled_at: attempt.release_at)
  end

  defp enqueue_deadlines(_), do: {:ok, :no_deadline}

  def cash_entry(attempt, refund) do
    amount = if refund, do: refund.amount_minor, else: attempt.amount_minor

    Repo.insert(%CashEntry{
      organization_id: attempt.organization_id,
      attempt_id: attempt.id,
      refund_id: refund && refund.id,
      actor_id: (refund && refund.actor_id) || attempt.actor_id,
      kind: if(refund, do: :refund, else: :charge),
      amount_minor: amount,
      currency: attempt.currency,
      reference: if(refund, do: refund.reference, else: attempt.reference)
    })
  end

  def shares(attempt) do
    Repo.all(
      from(s in Share, where: s.attempt_id == ^attempt.id and s.active, order_by: s.booking_id)
    )
  end

  defp no_charge(bookings) do
    ids = Enum.map(bookings, & &1.id)

    if Repo.exists?(from(s in Share, where: s.booking_id in ^ids and s.active)) or
         Enum.any?(ids, &Passes.covered?/1),
       do: {:error, :already_charged},
       else: :ok
  end

  defp check_seller(nil, _), do: :ok

  defp check_seller(store, policies) do
    if Enum.all?(policies, &(is_nil(&1) or &1.store_id == store.id)),
      do: :ok,
      else: {:error, :mixed_payment_requirements}
  end

  defp charge_store(_, :cash, nil), do: {:ok, nil}
  defp charge_store(org, kind, id) when kind in [:reserve, :link], do: active_store(org, id)
  defp charge_store(_, _, _), do: {:error, :invalid_store}

  def store(org, id) when is_integer(id),
    do: Access.found(Repo.get_by(Store, organization_id: org, id: id))

  def store(_, _), do: {:error, :not_found}

  defp active_store(org, id) do
    with {:ok, %Store{active: true} = store} <- store(org, id),
         do: {:ok, store},
         else: (_ -> {:error, :inactive_store})
  end

  def enabled(org) do
    case Blocks.lock_organization(org, "FOR SHARE") do
      %{enabled_blocks: blocks} ->
        if :payments in blocks, do: :ok, else: {:error, :block_disabled}

      nil ->
        {:error, :not_found}
    end
  end

  def managed(actor, org, fun) do
    Access.run_locked(actor, org, :member, @write, fn member ->
      if member.role in [:owner, :admin], do: fun.(member), else: {:error, :forbidden}
    end)
  end

  def transact(org, fun) do
    Repo.transact(fn ->
      with {:ok, _} <- Access.found(Blocks.lock_organization(org, @write)), do: fun.()
    end)
  end

  defp scoped_bookings(member, ids) do
    bookings = Enum.map(ids, &Journal.note_target(member, &1))

    if Enum.uniq(ids) == ids and Enum.all?(bookings, &match?({:ok, %Booking{}}, &1)),
      do: {:ok, Enum.map(bookings, &elem(&1, 1))},
      else: {:error, :not_found}
  end

  defp view(attempt) do
    now = DateTime.utc_now()
    expired = attempt.expires_at && DateTime.compare(now, attempt.expires_at) != :lt

    status =
      cond do
        attempt.status == :succeeded and attempt.released_at -> :refund_due
        attempt.status == :pending and attempt.released_at -> :released
        attempt.status == :pending and expired -> :reconciling
        true -> attempt.status
      end

    %{
      payment_reference: attempt.reference,
      status: status,
      expires_at: attempt.expires_at,
      release_at: attempt.release_at,
      amount_minor: attempt.amount_minor,
      currency: attempt.currency,
      checkout_url: if(status == :pending, do: attempt.checkout_url),
      status_url: if(attempt.kind != :cash, do: attempt.return_url),
      booking_ids: if(status == :succeeded, do: Enum.map(shares(attempt), & &1.booking_id)),
      refund_status: late_refund_status(attempt)
    }
  end

  defp late_refund_status(%Attempt{status: :succeeded, released_at: released_at} = attempt)
       when not is_nil(released_at) do
    refund = Repo.get_by(Refund, attempt_id: attempt.id, operation: "late")
    refund && refund.status
  end

  defp late_refund_status(_), do: nil
end
