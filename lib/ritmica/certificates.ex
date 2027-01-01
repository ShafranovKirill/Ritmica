defmodule Ritmica.Certificates do
  @moduledoc "Gift certificates scoped to a customer, with configurable redemption rules and a nominal ledger."
  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]

  alias Ritmica.{Access, Customers, Passes, Payments, Repo}
  alias Ritmica.Certificates.{Profile, Service}
  alias Ritmica.Certificates.Location, as: Branch
  alias Ritmica.Payments.{Certificate, CertificateEntry, Refunds}
  alias Ritmica.Command
  alias Ritmica.VisitFacts
  import Ritmica.Payments.CertificateCredit, only: [credits: 1]

  def issue(actor, org, key, customer_id, nominal, currency, attrs),
    do: create(:issue, actor, org, key, customer_id, nominal, currency, attrs)

  @doc "Records a fully paid onsite sale at face value and issues the certificate in the same transaction."
  def sell(actor, org, key, customer_id, nominal, currency, attrs),
    do: create(:sell, actor, org, key, customer_id, nominal, currency, attrs)

  defp create(operation, actor, org, key, customer_id, nominal, currency, attrs)
       when is_integer(nominal) and nominal in 1..999_999_999_999 and is_binary(currency) do
    Payments.Transaction.managed(actor, org, fn member ->
      with :ok <- authorize_issue(operation, org),
           {:ok, customer} <- Customers.scoped_customer(member, customer_id),
           true <- Regex.match?(~r/\A[A-Z]{3}\z/, currency),
           {:ok, policy} <- policy(org, attrs) do
        Command.run(
          org,
          "certificate.#{operation}",
          key,
          {actor, customer_id, nominal, currency, policy},
          fn ->
            with :ok <- sale_allowed(policy, customer.branch_id),
                 {:ok, card} <-
                   Repo.insert(%Certificate{
                     organization_id: org,
                     account_branch_id: customer.branch_id,
                     customer_id: customer_id,
                     actor_id: actor,
                     nominal_minor: nominal,
                     available_minor: nominal,
                     currency: currency,
                     policy:
                       certificate_brand(org, Map.put(policy, "issuance", to_string(operation)))
                   }),
                 {:ok, _} <- entry(card, nil, actor, "issue", nominal),
                 :ok <- record_payment(operation, card),
                 :ok <- notify_recipient(card),
                 do: {:ok, [card.id]}
          end,
          &{:ok, &1}
        )
        |> case do
          {:ok, [id]} -> {:ok, Repo.get!(Certificate, id)}
          error -> error
        end
      else
        false -> {:error, :invalid_currency}
        error -> error
      end
    end)
  end

  defp authorize_issue(:issue, _), do: :ok

  defp authorize_issue(:sell, org) do
    if Ritmica.Blocks.enabled?(org, :passes_and_gift_cards),
      do: Payments.Transaction.enabled(org),
      else: {:error, :block_disabled}
  end

  defp record_payment(:issue, _), do: :ok

  defp record_payment(:sell, card) do
    with {:ok, _} <- Payments.Attempts.record_certificate_payment(card), do: :ok
  end

  defp certificate_brand(org, policy) do
    case Repo.get(Profile, org, prefix: "public") do
      %{logo_url: logo} ->
        if Ritmica.ImageData.valid_data_url?(logo),
          do: Map.put(policy, "logo", logo),
          else: policy

      _ ->
        policy
    end
  end

  defp notify_recipient(card) do
    if Repo.exists?(
         from(p in Profile,
           where: p.organization_id == ^card.organization_id and not is_nil(p.setup_owner_id)
         )
       ) and
         Ritmica.SecretDigest.configured?() do
      case Ritmica.EmailContacts.for_booking(card) do
        %{address: address, version: version} ->
          subject = "Подарочный сертификат №#{card.id}"

          amount =
            "#{div(card.nominal_minor, 100)},#{String.pad_leading(to_string(rem(card.nominal_minor, 100)), 2, "0")} #{card.currency}"

          text = "#{subject} на сумму #{amount}."

          logo =
            if card.policy["logo"],
              do: ~s(<img alt="Логотип" src="#{card.policy["logo"]}">),
              else: ""

          guard = %{
            organization_id: card.organization_id,
            certificate_customer: card.customer_id,
            version: version
          }

          with {:ok, _} <-
                 Ritmica.Mail.enqueue(
                   "certificate",
                   "#{card.organization_id}:#{card.id}",
                   address,
                   subject,
                   text,
                   logo <> "<p>" <> text <> "</p>",
                   guard: guard,
                   expires_at: DateTime.add(DateTime.utc_now(), 24, :hour)
                 ),
               do: :ok

        _ ->
          :ok
      end
    else
      :ok
    end
  end

  def preview_policy(actor, org, attrs) do
    Payments.Transaction.managed(actor, org, fn _ -> policy(org, attrs) end)
  end

  defp sale_allowed(policy, branch) do
    if policy["branch_ids"] == [] or branch in policy["branch_ids"],
      do: :ok,
      else: {:error, :sale_unavailable}
  end

  def redeem(actor, org, key, id, booking_id, amount)
      when is_integer(id) and is_integer(amount) and amount > 0 do
    Payments.Transaction.managed(actor, org, fn member ->
      with {:ok, certificate} <-
             Access.found(Repo.get_by(Certificate, organization_id: org, id: id)),
           {:ok, booking} <- VisitFacts.note_target(member, booking_id) do
        Command.run(
          org,
          "certificate.redeem",
          key,
          {actor, id, booking_id, amount},
          fn ->
            with :ok <- eligible(certificate, booking, amount),
                 {:ok, _} <-
                   Repo.update(
                     change(certificate, available_minor: certificate.available_minor - amount)
                   ),
                 {:ok, movement} <-
                   entry(certificate, booking_id, actor, "redeem:#{booking_id}", -amount) do
              {:ok, [movement.id]}
            end
          end,
          &{:ok, &1}
        )
        |> case do
          {:ok, [id]} -> {:ok, Repo.get!(CertificateEntry, id)}
          error -> error
        end
      end
    end)
  end

  def history(actor, org, id) when is_integer(id), do: read_history(actor, org, id, :all)

  def history_page(actor, org, id, page) when is_integer(id),
    do: read_history(actor, org, id, {:page, page})

  defp read_history(actor, org, id, request) do
    Payments.Transaction.read_history(actor, org, fn member ->
      with {:ok, card} <- scoped(member, id) do
        query =
          from(e in CertificateEntry,
            where: e.organization_id == ^org and e.certificate_id == ^card.id
          )

        history = Payments.BenefitHistory.load(member, query, request)

        Ritmica.Money.Relations.rows(
          history.entries,
          :certificate_history,
          {:certificate, card.id},
          :certificate_entry
        )

        {:ok, Map.merge(history, %{certificate: card, selling_branch_id: card.account_branch_id})}
      end
    end)
  end

  @doc false
  defdelegate credit(booking_id, opts \\ []), to: Ritmica.Payments.CertificateCredit

  @doc false
  def move(original, replacement) do
    Enum.reduce_while(credits(original.id), :ok, fn {id, amount}, :ok ->
      card = Repo.get!(Certificate, id)

      if original.price_minor == replacement.price_minor and
           original.service_id == replacement.service_id and
           original.currency == replacement.currency and applies?(card, replacement) do
        with {:ok, _} <-
               entry(card, original.id, replacement.actor_id, "move_out:#{original.id}", amount),
             {:ok, _} <-
               entry(
                 card,
                 replacement.id,
                 replacement.actor_id,
                 "move_in:#{replacement.id}",
                 -amount
               ) do
          {:cont, :ok}
        else
          error -> {:halt, error}
        end
      else
        {:halt, {:error, :certificate_adjustment_required}}
      end
    end)
  end

  @doc false
  def transition(booking, status, initiative, actor) when status in [:cancelled, :no_show] do
    Enum.reduce_while(credits(booking.id), :ok, fn {id, amount}, :ok ->
      card = Repo.get!(Certificate, id)
      policy = card.policy

      restore? =
        case status do
          :cancelled ->
            case initiative do
              :studio ->
                policy["restore_studio"]

              :customer ->
                if Refunds.timely?(booking),
                  do: policy["restore_timely"],
                  else: policy["restore_late"]
            end

          :no_show ->
            policy["restore_no_show"]
        end

      with {:ok, _} <-
             if(restore?, do: restore(card, booking, actor, amount), else: {:ok, nil}) do
        {:cont, :ok}
      else
        error -> {:halt, error}
      end
    end)
  end

  def transition(_, _, _, _), do: :ok

  @doc false
  def correction_state(booking_id) do
    entries =
      Repo.all(from(e in CertificateEntry, where: e.booking_id == ^booking_id, order_by: e.id))

    entries
    |> Enum.group_by(& &1.certificate_id)
    |> Enum.sort()
    |> Enum.map(fn {id, entries} ->
      card = Repo.get!(Certificate, id)

      original =
        entries
        |> Enum.reject(&String.starts_with?(&1.operation, ["restore:", "correction:"]))
        |> Enum.map(& &1.delta_minor)
        |> Enum.sum()

      %{
        id: id,
        available: card.available_minor,
        policy: card.policy,
        original: original,
        current: Enum.sum(Enum.map(entries, & &1.delta_minor))
      }
    end)
  end

  @doc false
  def correct(states, booking, target, actor) do
    Enum.reduce_while(states, :ok, fn state, :ok ->
      desired =
        if target == :no_show and state.policy["restore_no_show"], do: 0, else: state.original

      delta = desired - state.current

      case correct_credit(state.id, booking, actor, delta) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp correct_credit(_, _, _, 0), do: :ok

  defp correct_credit(id, booking, actor, delta) do
    card = Repo.get!(Certificate, id)

    with true <- delta > 0 or applies_at_branch?(card, booking.branch_id),
         true <- (card.available_minor + delta) in 0..card.nominal_minor,
         {:ok, _} <- Repo.update(change(card, available_minor: card.available_minor + delta)),
         {:ok, _} <-
           entry(card, booking.id, actor, "correction:#{booking.revision}:#{booking.id}", delta) do
      :ok
    else
      false -> {:error, :certificate_adjustment_required}
      error -> error
    end
  end

  defp restore(card, booking, actor, amount) do
    with true <- card.available_minor + amount <= card.nominal_minor,
         {:ok, _} <- Repo.update(change(card, available_minor: card.available_minor + amount)) do
      entry(
        card,
        booking.id,
        actor || card.actor_id,
        "restore:#{booking.revision}:#{booking.id}",
        amount
      )
    else
      false -> {:error, :certificate_adjustment_required}
      error -> error
    end
  end

  defp scoped(member, id) do
    with {:ok, card} <-
           Access.found(
             Repo.get_by(from(p in Certificate, lock: "FOR SHARE"),
               organization_id: member.organization_id,
               id: id
             )
           ),
         {:ok, _} <- Access.branch(member, card.account_branch_id),
         {:ok, _} <- Customers.scoped_customer(member, card.customer_id),
         do: {:ok, card}
  end

  defp policy(org, %{expires_on: expiry, partial: partial, combine: combine} = attrs)
       when is_boolean(partial) and is_boolean(combine) do
    branches = Map.get(attrs, :branch_ids, [])
    services = Map.get(attrs, :service_ids, [])
    min = Map.get(attrs, :minimum_minor, 1)
    max = attrs[:maximum_minor]

    defaults = [
      restore_studio: true,
      restore_timely: true,
      restore_late: false,
      restore_no_show: false
    ]

    switches =
      Map.new(defaults, fn {key, default} -> {to_string(key), Map.get(attrs, key, default)} end)

    with true <- is_nil(expiry) or match?(%Date{}, expiry),
         true <- valid_ids?(branches) and valid_ids?(services),
         true <- is_integer(min) and min in 1..999_999_999_999,
         true <- is_nil(max) or (is_integer(max) and max in min..999_999_999_999),
         true <- Enum.all?(switches, fn {_, value} -> is_boolean(value) end),
         true <- accessible_ids?(from(b in Branch, where: b.organization_id == ^org), branches),
         true <- accessible_ids?(from(s in Service, where: s.organization_id == ^org), services) do
      {:ok,
       Map.merge(switches, %{
         "expires_on" => expiry && Date.to_iso8601(expiry),
         "partial" => partial,
         "combine" => combine,
         "branch_ids" => Enum.sort(branches),
         "service_ids" => Enum.sort(services),
         "minimum_minor" => min,
         "maximum_minor" => max
       })
       |> Map.merge(if attrs[:shared_catalog] == true, do: %{"shared_catalog" => true}, else: %{})}
    else
      _ -> {:error, :invalid_certificate_policy}
    end
  end

  defp policy(_, _), do: {:error, :invalid_certificate_policy}

  defp valid_ids?(ids) do
    is_list(ids) and length(ids) <= 100 and Enum.uniq(ids) == ids and
      Enum.all?(ids, &(is_integer(&1) and &1 in 1..9_223_372_036_854_775_807))
  end

  defp accessible_ids?(query, ids),
    do: Repo.aggregate(from(x in query, where: x.id in ^ids), :count) == length(ids)

  @doc false
  def candidates(booking) do
    Repo.all(
      from(c in Certificate,
        where:
          c.organization_id == ^booking.organization_id and
            c.customer_id in subquery(
              Customers.person_ids(booking.organization_id, booking.customer_id)
            ),
        where:
          c.account_branch_id == ^booking.branch_id or
            fragment("?->>'shared_catalog' = 'true'", c.policy),
        where: c.currency == ^booking.currency and c.available_minor > 0,
        order_by: c.id,
        limit: 100
      )
    )
    |> candidate_cards(booking)
    |> Ritmica.Money.Relations.rows(:certificate_candidates, {:booking, booking.id}, :certificate)
  end

  defp candidate_cards([], _), do: []

  defp candidate_cards(cards, booking) do
    # The query has already joined the customer's person and currency.
    if booking.status == :confirmed and not booking.payment_hold and
         is_nil(Refunds.allocation(booking.id)) and not Passes.covered?(booking.id) and
         credits(booking.id) == [] do
      today = branch_today(booking)

      Enum.filter(cards, fn card ->
        amount =
          min(
            card.available_minor,
            min(booking.price_minor, card.policy["maximum_minor"] || card.nominal_minor)
          )

        allowed_amount?(card, booking, amount) and applies_on?(card, booking, today)
      end)
    else
      []
    end
  end

  defp eligible(card, booking, amount) do
    valid =
      booking.status == :confirmed and not booking.payment_hold and
        Customers.same_person?(booking.organization_id, card.customer_id, booking.customer_id) and
        card.currency == booking.currency and
        is_nil(Refunds.allocation(booking.id)) and not Passes.covered?(booking.id) and
        allowed_amount?(card, booking, amount) and applies?(card, booking) and
        credits(booking.id) == []

    if valid, do: :ok, else: {:error, :certificate_unavailable}
  end

  defp allowed_amount?(card, booking, amount) do
    policy = card.policy

    amount <= booking.price_minor and amount <= card.available_minor and
      (policy["partial"] or amount == card.available_minor) and
      (policy["combine"] or amount == booking.price_minor) and
      amount >= policy["minimum_minor"] and
      amount <= (policy["maximum_minor"] || card.nominal_minor)
  end

  defp applies_at_branch?(card, branch) do
    card.account_branch_id == branch or
      (card.policy["shared_catalog"] == true and
         (card.policy["branch_ids"] == [] or branch in card.policy["branch_ids"]))
  end

  defp branch_today(booking) do
    branch = Repo.get!(Branch, booking.branch_id)
    VisitFacts.local_date(DateTime.utc_now(), branch) |> Date.to_iso8601()
  end

  defp applies?(%Certificate{} = card, booking),
    do: applies_on?(card, booking, branch_today(booking))

  defp applies?(_, _), do: false

  defp applies_on?(%Certificate{policy: policy} = card, booking, today) do
    expiry = policy["expires_on"]

    applies_at_branch?(card, booking.branch_id) and (is_nil(expiry) or today <= expiry) and
      (policy["branch_ids"] == [] or booking.branch_id in policy["branch_ids"]) and
      (policy["service_ids"] == [] or booking.service_id in policy["service_ids"])
  end

  defp entry(card, booking, actor, operation, delta) do
    Repo.insert(%CertificateEntry{
      organization_id: card.organization_id,
      certificate_id: card.id,
      booking_id: booking,
      actor_id: actor,
      operation: operation,
      delta_minor: delta
    })
  end
end
