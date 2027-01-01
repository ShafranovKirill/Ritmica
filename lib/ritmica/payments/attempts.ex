defmodule Ritmica.Payments.Attempts do
  @moduledoc "Create checkout attempts, routes and durable deadlines."
  import Ecto.Query
  alias Ritmica.{PublicURL, Repo}
  alias Ritmica.Payments.{Attempt, Route, Jobs, Settings, Settlement, Allocation}

  def new_attempt(org, bookings, kind, store_id, actor, policies) do
    if kind in [:link, :cash] do
      ids = Enum.map(bookings, & &1.id)

      credits =
        Repo.all(
          from(e in Ritmica.Payments.CertificateEntry,
            where: e.booking_id in ^ids,
            group_by: [e.booking_id, e.certificate_id],
            having: sum(e.delta_minor) < 0,
            select: {e.booking_id, e.certificate_id, type(0 - sum(e.delta_minor), :integer)}
          )
        )
        |> Enum.group_by(&elem(&1, 0))

      bookings =
        Enum.map(bookings, fn b ->
          entries = Map.get(credits, b.id, [])

          Ritmica.Money.Relations.rows(
            entries,
            :certificate_credits,
            {:booking, b.id},
            :certificate,
            &elem(&1, 1)
          )

          %{b | price_minor: b.price_minor - Enum.sum_by(entries, &elem(&1, 2))}
        end)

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

    with :ok <- Ritmica.Payments.Transaction.enabled(org),
         true <-
           valid_total?(amount) and
             Enum.all?(bookings, &(&1.currency == currency)) and
             same_customers?(org, bookings, customer) and
             (kind == :cash or online_currency?(currency)),
         {:ok, store} <- charge_store(org, kind, store_id),
         :ok <- check_seller(store, policies),
         {:ok, attempt} <-
           insert_attempt(org, customer, kind, store, actor, amount, currency, nil),
         :ok <-
           Allocation.allocate(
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

  defp same_customers?(org, bookings, customer) do
    ids = bookings |> Enum.map(& &1.customer_id) |> Enum.uniq() |> List.delete(customer)

    ids == [] or
      Repo.aggregate(
        from(c in Ritmica.Customers.person_ids(org, customer), where: c.id in ^ids),
        :count
      ) == length(ids)
  end

  def online_total_valid?(amount, currency),
    do: valid_total?(amount) and online_currency?(currency)

  defp valid_total?(amount), do: amount in 1..999_999_999_999
  defp online_currency?(currency), do: currency == "RUB"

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

  def insert_attempt(org, customer, kind, store, actor, amount, currency, terms) do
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
             return_url: if(store, do: PublicURL.base_url() <> "/payments/status/" <> reference)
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

  def finish_new(%Attempt{kind: :cash} = attempt), do: Settlement.succeed(attempt)

  def finish_new(attempt) do
    with {:ok, _} <- Jobs.enqueue(:payment, attempt.id, attempt.organization_id, []),
         {:ok, _} <- enqueue_deadlines(attempt),
         do: {:ok, attempt}
  end

  defp enqueue_deadlines(%Attempt{kind: :reserve} = attempt) do
    with {:ok, _} <-
           Jobs.enqueue(:payment, attempt.id, attempt.organization_id,
             scheduled_at: attempt.expires_at
           ),
         do:
           Jobs.enqueue(:expire, attempt.id, attempt.organization_id,
             scheduled_at: attempt.release_at
           )
  end

  defp enqueue_deadlines(_), do: {:ok, :no_deadline}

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
end
