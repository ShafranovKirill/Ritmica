defmodule Ritmica.Payments do
  @moduledoc "Seller configuration, checkout, allocation and the local cash journal."
  import Ecto.Query
  import Ritmica.Payments.Queries, only: [view: 1]

  alias Ritmica.{Access, Blocks, Certificates, OrganizationStorage, Passes, Publication, Repo}
  alias Ritmica.Command
  alias Ritmica.Scheduling.{Booking, Journal}

  alias Ritmica.Payments.{
    Attempt,
    Inbox,
    Route,
    Policy,
    Provider,
    Queries,
    Share,
    Worker,
    Settlement,
    Settings,
    Transaction
  }

  defdelegate connect_store(actor, org, account, key, mode, receipt), to: Settings
  defdelegate change_store_active(actor, org, id, active), to: Settings
  defdelegate register_store(operator, org, attrs), to: Settings
  defdelegate set_store_active(operator, org, id, active), to: Settings
  defdelegate public_policies(org, service_ids), to: Settings
  defdelegate set_prepaid(actor, org, service_id, attrs), to: Settings
  defdelegate stores(actor, org, scope), to: Settings
  defdelegate checkout_settings(actor, org), to: Settings
  defdelegate cancellation_policies(actor, org), to: Settings

  defdelegate update_cancellation_policy(actor, org, policy_id, attrs, expected \\ :any),
    to: Settings

  defdelegate cancellation_changeset(policy, attrs), to: Settings
  defdelegate set_refund_access(actor, org, membership_id, granted), to: Settings

  @doc false
  def hold(organization_id, bookings) do
    {online, offline} =
      Enum.split_with(
        bookings,
        &Ritmica.Catalog.Service.online_allowed?(&1.terms["payment_modes"])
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
        with {:ok, _} <- new_attempt(organization_id, bookings, :reserve, id, nil, policies),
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
          Ritmica.Publication.BookingReceipt.visits(attempt.organization_id, result.booking_ids)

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
        join: booking in Ritmica.Scheduling.Booking,
        on: booking.id == share.booking_id and booking.organization_id == a.organization_id,
        join: page in Ritmica.Publication.Page,
        on:
          page.organization_id == a.organization_id and
            fragment("?->'booking_form'->>'form_id' = ?::text", booking.terms, page.id),
        left_join: version in Ritmica.Publication.Version,
        on:
          version.form_id == page.id and version.organization_id == a.organization_id and
            fragment("?->'booking_form'->>'version_id' = ?::text", booking.terms, version.id),
        join: org in Ritmica.Organizations.Organization,
        on: org.id == a.organization_id,
        where: a.reference == ^reference and a.kind == :reserve and not is_nil(page.version_id),
        order_by: share.id,
        limit: 1,
        select: {org.slug, page, version.content}
      )

    case Repo.one(query) do
      {slug, page, content} ->
        {Ritmica.Publication.PublishedForm.permanent_path(slug, page), content || %{}}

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
          with {:ok, bookings} <- scoped_bookings(member, booking_ids),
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
  defdelegate visit_finance(actor, org, booking_id), to: Queries
  defdelegate booking_details(actor, org, booking_id), to: Queries
  defdelegate journal(actor, org, branch_id), to: Queries
  defdelegate journal(actor, org, branch_id, filters), to: Queries

  def webhook(token, payload) do
    with {:ok, route} <- Settings.webhook_route(token),
         {:ok, event} <- Provider.adapter(route).event(payload) do
      Repo.transact(fn ->
        now = DateTime.utc_now()

        row =
          Map.merge(event, %{
            store_id: route.store_id,
            organization_id: route.organization_id,
            inserted_at: now,
            updated_at: now
          })

        case Repo.insert_all(Inbox, [row], on_conflict: :nothing, returning: [:id]) do
          {1, [inbox]} -> Worker.enqueue(:inbox, inbox.id, route.organization_id, [])
          {0, []} -> {:ok, :duplicate}
        end
      end)
    end
  end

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
             Enum.all?(
               bookings,
               &(&1.currency == currency and
                   Ritmica.Customers.same_person?(org, &1.customer_id, customer))
             ) and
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

  @doc false
  def record_certificate_payment(%Ritmica.Payments.Certificate{id: id, organization_id: org}) do
    with true <- Repo.in_transaction?() and Repo.organization_id() == org,
         %{policy: %{"issuance" => "sell"}} = card <-
           Repo.one(
             from(c in Ritmica.Payments.Certificate,
               where: c.id == ^id and c.organization_id == ^org,
               lock: "FOR UPDATE"
             )
           ) do
      existing =
        Repo.one(
          from(a in Attempt,
            where:
              a.organization_id == ^org and a.kind == :cash and
                fragment(
                  "? @> ?",
                  a.package_terms,
                  type(^%{"certificate_id" => id, "product" => "certificate"}, :map)
                )
          )
        )

      if existing, do: {:ok, existing}, else: insert_certificate_payment(card)
    else
      _ -> {:error, :invalid_certificate_sale}
    end
  end

  defp insert_certificate_payment(card) do
    terms = %{
      "product" => "certificate",
      "certificate_id" => card.id,
      "branch_id" => card.account_branch_id
    }

    with {:ok, attempt} <-
           insert_attempt(
             card.organization_id,
             card.customer_id,
             :cash,
             nil,
             card.actor_id,
             card.nominal_minor,
             card.currency,
             terms
           ),
         do: Settlement.succeed(attempt)
  end

  defp insert_attempt(org, customer, kind, store, actor, amount, currency, terms) do
    now = DateTime.utc_now()
    reference = Ecto.UUID.generate()
    expires = if kind == :reserve, do: DateTime.add(now, 10, :minute)
    release = if expires, do: DateTime.add(expires, 5, :minute)

    with {:ok, attempt} <-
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
           }),
         {:ok, _route} <-
           Repo.insert(%Route{
             reference: reference,
             organization_id: org,
             attempt_id: attempt.id,
             store_id: store && store.id
           }) do
      {:ok, attempt}
    end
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

  defp finish_new(%Attempt{kind: :cash} = attempt), do: Settlement.succeed(attempt)

  defp finish_new(attempt) do
    with {:ok, _} <- Worker.enqueue(:payment, attempt.id, attempt.organization_id, []),
         {:ok, _} <- enqueue_deadlines(attempt),
         do: {:ok, attempt}
  end

  defp enqueue_deadlines(%Attempt{kind: :reserve} = attempt) do
    with {:ok, _} <-
           Worker.enqueue(:payment, attempt.id, attempt.organization_id,
             scheduled_at: attempt.expires_at
           ),
         do:
           Worker.enqueue(:expire, attempt.id, attempt.organization_id,
             scheduled_at: attempt.release_at
           )
  end

  defp enqueue_deadlines(_), do: {:ok, :no_deadline}

  defdelegate cash_entry(attempt, refund), to: Transaction

  defdelegate shares(attempt), to: Queries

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

  defp charge_store(org, :reserve, id), do: Settings.checkout_store(org, id)
  defp charge_store(org, :link, id), do: Settings.active_store(org, id)

  defp charge_store(_, _, _), do: {:error, :invalid_store}

  defdelegate store(org, id), to: Settings

  def enabled(org) do
    case Blocks.lock_organization(org, "FOR SHARE") do
      %{enabled_blocks: blocks} ->
        if :payments in blocks, do: :ok, else: {:error, :block_disabled}

      nil ->
        {:error, :not_found}
    end
  end

  defdelegate managed(actor, org, action, fun), to: Transaction
  defdelegate managed(actor, org, fun), to: Transaction
  defdelegate transact(org, fun), to: Transaction

  defp scoped_bookings(member, ids) do
    bookings = Enum.map(ids, &Journal.note_target(member, &1))

    if Enum.uniq(ids) == ids and Enum.all?(bookings, &match?({:ok, %Booking{}}, &1)),
      do: {:ok, Enum.map(bookings, &elem(&1, 1))},
      else: {:error, :not_found}
  end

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
end
