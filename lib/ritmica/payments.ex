defmodule Ritmica.Payments do
  @moduledoc "Seller configuration, checkout, allocation and the local cash journal."
  import Ecto.Query
  import Ritmica.Payments.Queries, only: [view: 1]

  alias Ritmica.{Access, Certificates, OrganizationStorage, Passes, Repo}
  alias Ritmica.Command
  alias Ritmica.VisitFacts

  alias Ritmica.Payments.{
    Attempt,
    Attempts,
    Route,
    Policy,
    Queries,
    Share,
    Settlement,
    Settings,
    Transaction
  }

  defdelegate process_job(org, args), to: Ritmica.Payments.Processing, as: :perform_scoped
  defdelegate enqueue(kind, id, org, opts), to: Ritmica.Payments.Jobs
  def webhook_url(token), do: Ritmica.BaseURL.get() <> "/payments/webhooks/" <> token
  defdelegate webhook(token, payload), to: Ritmica.Payments.Webhook
  defdelegate record_certificate_payment(card), to: Attempts

  defdelegate registry_query(member, kind, branch, status),
    to: Ritmica.Registries.Finance,
    as: :query

  defdelegate sync_service_prepayment(actor, org, id, required), to: Settings
  defdelegate connect_store(actor, org, account, key, mode, receipt), to: Settings
  defdelegate change_store_active(actor, org, id, active), to: Settings
  defdelegate register_store(operator, org, attrs), to: Settings
  defdelegate set_store_active(operator, org, id, active), to: Settings
  defdelegate public_policies(org, service_ids), to: Settings

  @doc "Checks configured public checkout for a positive total without starting a payment."
  def public_prepayment_available?(org, service, amount, currency, modes) do
    Ritmica.Catalog.online_allowed?(modes) and
      Ritmica.Payments.Attempts.online_total_valid?(amount, currency) and
      match?([%{available: true}], public_policies(org, [service]))
  end

  defdelegate set_prepaid(actor, org, service_id, attrs), to: Settings
  defdelegate stores(actor, org, scope), to: Settings
  defdelegate checkout_settings(actor, org), to: Settings
  defdelegate cancellation_policies(actor, org), to: Settings

  defdelegate update_cancellation_policy(actor, org, policy_id, attrs, expected \\ :any),
    to: Settings

  defdelegate cancellation_changeset(policy, attrs), to: Settings
  defdelegate set_refund_access(actor, org, membership_id, granted), to: Ritmica.Identity

  @doc false
  def hold(organization_id, bookings) do
    {online, offline} =
      Enum.split_with(
        bookings,
        &Ritmica.Catalog.online_allowed?(&1.terms["payment_modes"])
      )

    cond do
      Enum.any?(offline, &(&1.terms["prepayment_required"] && &1.price_minor > 0)) ->
        {:error, :offer_changed}

      online == [] or Enum.all?(bookings, &(&1.price_minor == 0)) ->
        {:ok, false}

      length(online) == length(bookings) ->
        hold_priced(organization_id, bookings)

      true ->
        {:error, :mixed_payment_requirements}
    end
  end

  defp hold_priced(organization_id, bookings) do
    policies =
      Enum.map(
        bookings,
        &Repo.get_by(Policy, organization_id: organization_id, service_id: &1.service_id)
      )

    case Enum.uniq(Enum.map(policies, &(&1 && &1.store_id))) do
      [nil] ->
        if Enum.any?(bookings, &(&1.terms["prepayment_required"] && &1.price_minor > 0)),
          do: {:error, :inactive_store},
          else: {:ok, false}

      [id] ->
        with {:ok, _} <-
               Attempts.new_attempt(organization_id, bookings, :reserve, id, nil, policies),
             do: {:ok, true}

      _ ->
        {:error, :mixed_payment_requirements}
    end
  end

  @doc false
  def public_result(org, ids) do
    in_organization(org, fn ->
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
    end)
  end

  def status(reference) do
    with {:ok, reference} <- Ecto.UUID.cast(reference),
         {:ok, route} <- Access.found(Repo.get(Route, reference)),
         {:ok, result} <-
           in_organization(route.organization_id, fn -> status_in_store(reference) end) do
      {:ok, result}
    else
      _ -> {:error, :not_found}
    end
  end

  defp status_in_store(reference) do
    with {:ok, attempt} <-
           Access.found(
             Repo.one(from(a in Attempt, where: a.reference == ^reference and a.kind != :cash))
           ) do
      result = view(attempt)

      if attempt.kind == :reserve && result.status == :succeeded do
        visits =
          Ritmica.Scheduling.BookingReceipt.visits(attempt.organization_id, result.booking_ids)

        {:ok, Map.put(result, :visits, visits)}
      else
        {:ok, result}
      end
    end
  end

  def booking_form_context(reference) do
    with {:ok, reference} <- Ecto.UUID.cast(reference),
         %Route{} = route <- Repo.get(Route, reference),
         {:ok, context} <-
           in_organization(route.organization_id, fn ->
             booking_form_context_in_store(reference)
           end) do
      context
    else
      _ -> {nil, %{}}
    end
  end

  defp booking_form_context_in_store(reference) do
    query =
      from(a in Attempt,
        join: share in Share,
        on: share.attempt_id == a.id and share.organization_id == a.organization_id,
        join: booking in subquery(VisitFacts.bookings()),
        on: booking.id == share.booking_id and booking.organization_id == a.organization_id,
        join: page in Ritmica.Payments.Directory.Page,
        on:
          page.organization_id == a.organization_id and
            fragment("?->'booking_form'->>'form_id' = ?::text", booking.terms, page.id),
        left_join: version in Ritmica.Payments.Directory.Version,
        on:
          version.form_id == page.id and version.organization_id == a.organization_id and
            fragment("?->'booking_form'->>'version_id' = ?::text", booking.terms, version.id),
        join: org in Ritmica.Payments.Directory.Organization,
        on: org.id == a.organization_id,
        where: a.reference == ^reference and a.kind == :reserve and not is_nil(page.version_id),
        order_by: share.id,
        limit: 1,
        select: {org.slug, page.slug, version.content}
      )

    case Repo.one(query) do
      {slug, form_slug, content} ->
        {Ritmica.PublicURL.form_path(slug, form_slug), content || %{}}

      nil ->
        {nil, %{}}
    end
  end

  def charge(actor, org, key, booking_ids, kind, store_id \\ nil)
      when kind in [:cash, :link] and is_list(booking_ids) and length(booking_ids) in 1..104 do
    Transaction.managed(actor, org, fn member ->
      Command.run(
        org,
        "payment." <> Atom.to_string(kind),
        key,
        {actor, booking_ids, store_id},
        fn ->
          with {:ok, bookings} <- VisitFacts.lock_for_payment(member, booking_ids),
               true <-
                 Enum.all?(
                   bookings,
                   &(&1.status in [:confirmed, :completed] and not &1.payment_hold)
                 ),
               true <-
                 Enum.all?(bookings, fn b ->
                   modes = b.terms["payment_modes"]

                   is_nil(modes) or
                     if(kind == :cash, do: "onsite" in modes, else: "online" in modes)
                 end),
               :ok <- no_charge(bookings),
               {:ok, attempt} <-
                 Attempts.new_attempt(
                   org,
                   bookings,
                   kind,
                   store_id,
                   actor,
                   charge_policies(org, bookings)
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

          ids = Enum.map(shares(attempt), & &1.booking_id)

          with {:ok, _} <- VisitFacts.lock_for_payment(member, ids) do
            if Ritmica.RelationRead.enabled?(:m),
              do: {:ok, Queries.view(attempt, ids)},
              else: {:ok, view(attempt)}
          end

        error ->
          error
      end
    end)
  end

  def start_pass_sale(actor, org, key, customer_id, store_id, price_minor, terms)
      when is_integer(price_minor) and price_minor in 1..999_999_999_999 do
    Transaction.managed(actor, org, fn member ->
      Command.run(
        org,
        "payment.package",
        key,
        {actor, customer_id, store_id, price_minor, terms},
        fn ->
          with :ok <- enabled(org),
               {:ok, store} <- Settings.active_store(org, store_id),
               {:ok, customer} <- Ritmica.Customers.scoped_customer(member, customer_id),
               :ok <- Ritmica.LoyaltyScope.check_pass(org, customer.branch_id, terms),
               {:ok, terms} <- Passes.terms(org, terms),
               :ok <- Ritmica.Payments.PassRenewals.validate(org, customer.id, terms),
               {:ok, attempt} <-
                 Attempts.insert_attempt(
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
          with {:ok, _} <- Ritmica.Customers.scoped_customer(member, customer_id) do
            {:ok, Map.put(view(Repo.get!(Attempt, id)), :id, id)}
          end

        error ->
          error
      end
    end)
  end

  defdelegate operation_details(actor, org, branch_id, attempt_id), to: Queries
  defdelegate visit_benefits(actor, org, booking_id), to: Queries
  defdelegate journal_finance(member, blocks, id), to: Queries
  defdelegate visit_finance(actor, org, booking_id), to: Queries
  defdelegate booking_details(actor, org, booking_id), to: Queries
  defdelegate journal(actor, org, branch_id), to: Queries
  defdelegate journal(actor, org, branch_id, filters), to: Queries

  defp in_organization(organization_id, callback) do
    OrganizationStorage.for_organization(organization_id, fn context ->
      Repo.with_organization(context, fn ->
        case callback.() do
          {:ok, _} = result -> result
          {:error, _} = error -> error
          value -> {:ok, value}
        end
      end)
    end)
  end

  defdelegate settle(attempt, payload), to: Settlement
  defdelegate expire(attempt), to: Settlement
  defdelegate release(attempt, now), to: Settlement

  defdelegate cash_entry(attempt, refund), to: Transaction

  defdelegate shares(attempt), to: Queries

  defp charge_policies(org, bookings) do
    ids = Enum.map(bookings, & &1.service_id)

    policies =
      Repo.all(
        from(p in Policy,
          where: p.organization_id == ^org and p.service_id in ^ids,
          order_by: p.id
        )
      )
      |> Ritmica.Money.Relations.rows(:payment_policies, {:company, org}, :policy)
      |> Map.new(&{&1.service_id, &1})

    Enum.map(ids, &Map.get(policies, &1))
  end

  defp no_charge(bookings) do
    ids = Enum.map(bookings, & &1.id)

    if Repo.exists?(from(s in Share, where: s.booking_id in ^ids and s.active)) or
         Repo.exists?(from(v in Ritmica.Payments.Visit, where: v.booking_id in ^ids)),
       do: {:error, :already_charged},
       else: :ok
  end

  defdelegate store(org, id), to: Settings

  defdelegate enabled(org), to: Transaction

  defdelegate managed(actor, org, action, fun), to: Transaction
  defdelegate managed(actor, org, fun), to: Transaction
  defdelegate transact(org, fun), to: Transaction

  def refund_operation(actor, org, branch, attempt, booking, key, amount, reason) do
    Access.run_in_block(
      actor,
      org,
      :member,
      :payments,
      fn _ ->
        with {:ok, %{entries: entries}} <-
               operation_details(actor, org, branch, attempt),
             true <- Enum.any?(entries, &(&1.share.booking_id == booking and &1.share.active)) do
          Ritmica.Payments.Refunds.decide(
            actor,
            org,
            "#{key}:#{booking}",
            booking,
            amount,
            reason
          )
        else
          false -> {:error, :not_found}
          error -> error
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  def register_receipt(actor, org, receipt, number),
    do:
      in_workplace(actor, org, :payments, fn ->
        Ritmica.Payments.Fiscal.register_manual(actor, org, receipt, number)
      end)

  def charge_visit(actor, org, key, visit, method),
    do: in_workplace(actor, org, :payments, fn -> charge(actor, org, key, [visit], method) end)

  def redeem_visit(actor, org, key, card, visit, amount),
    do:
      in_workplace(actor, org, :passes_and_gift_cards, fn ->
        Certificates.redeem(actor, org, key, card, visit, amount)
      end)

  defp in_workplace(actor, org, block, fun),
    do: Access.run_in_block(actor, org, :member, block, fn _ -> fun.() end, "FOR NO KEY UPDATE")

  defdelegate benefit_card(actor, org, branch, type, id),
    to: Ritmica.Payments.BenefitCard,
    as: :get

  defdelegate renewal_options(actor, org, branch, customer, service),
    to: Ritmica.Payments.PassRenewals,
    as: :options

  defdelegate allocation(booking_id), to: Ritmica.Payments.Refunds
  defdelegate correct(state, booking, target, actor, reason), to: Ritmica.Payments.Refunds
  defdelegate correction_state(booking_id), to: Ritmica.Payments.Refunds
  defdelegate correction_available?(state), to: Ritmica.Payments.Refunds
  defdelegate release_session_holds(org, session_id), to: Ritmica.Payments.Refunds
  defdelegate funded?(booking_id), to: Ritmica.Payments.Refunds
  defdelegate transition(booking, status, initiative, actor, reason), to: Ritmica.Payments.Refunds
  defdelegate move(original, replacement), to: Ritmica.Payments.Refunds
  defdelegate current_balance(booking, opts), to: Ritmica.Payments.Balance, as: :current
  defdelegate payment_filter(query, status), to: Ritmica.Payments.VisitBalances

  defdelegate with_participant_payments(rows, money?, benefits?),
    to: Ritmica.Payments.VisitBalances

  defdelegate visit_statuses(), to: Ritmica.Payments.VisitBalances
  defdelegate obligations(org, ids), to: Ritmica.Payments.VisitBalances
  defdelegate shift_allocations(ids), to: Ritmica.Payments.VisitBalances
end
