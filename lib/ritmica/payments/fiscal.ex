defmodule Ritmica.Payments.Fiscal do
  @moduledoc "Fiscal intents with immutable payloads and independently reconciled outcomes."
  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]

  alias Ritmica.{Access, Repo}
  alias Ritmica.Payments.Directory.Contact, as: Customer
  alias Ritmica.Payments.{Attempt, Allocation, Receipt, Share, Store, Transaction, Jobs, YooKassa}
  alias Ritmica.VisitFacts

  def validate_settings(nil), do: {:ok, %{"mode" => "manual"}}
  def validate_settings(%{"mode" => "manual"}), do: validate_settings(nil)

  def validate_settings(%{"mode" => "provider", "vat_code" => code} = settings)
      when code in 1..12 do
    {:ok, Map.take(settings, ["mode", "vat_code"])}
  end

  def validate_settings(_), do: {:error, :invalid_fiscal_settings}

  def charge(attempt) do
    shares =
      Repo.all(
        from(s in Share,
          where: s.attempt_id == ^attempt.id and s.amount_minor > 0,
          order_by: s.booking_id
        )
      )

    rows =
      if shares == [],
        do: [{sale_name(attempt), attempt.amount_minor}],
        else: rows(shares)

    mode = payment_mode(attempt)
    kind = if mode == "full_payment", do: :settlement, else: :advance
    create(attempt, nil, nil, kind, rows, mode)
  end

  def settlement(%Attempt{kind: :cash}, _, _), do: {:ok, nil}
  def settlement(_, %Share{amount_minor: 0}, _), do: {:ok, nil}

  def settlement(attempt, share, booking) do
    case Repo.get_by(Receipt, share_id: share.id, kind: :settlement) do
      nil ->
        create(
          attempt,
          nil,
          share,
          :settlement,
          [{name(booking), share.amount_minor}],
          "full_payment"
        )

      receipt ->
        {:ok, receipt}
    end
  end

  def refund(attempt, refund) do
    shares =
      Repo.all(
        from(s in Share,
          where: s.attempt_id == ^attempt.id and s.amount_minor > 0,
          order_by: s.booking_id
        )
      )

    rows =
      if refund.share_id do
        share = Repo.get!(Share, refund.share_id)
        [{name(VisitFacts.booking!(share.booking_id)), refund.amount_minor}]
      else
        if shares == [], do: [{sale_name(attempt), refund.amount_minor}], else: rows(shares)
      end

    mode = payment_mode(attempt)
    create(attempt, refund, nil, :refund, rows, mode)
  end

  defp sale_name(%{package_terms: %{"product" => "certificate"}}), do: "Подарочный сертификат"
  defp sale_name(_), do: "Пакет посещений"

  defp payment_mode(%{package_terms: %{"product" => "certificate"}}), do: "advance"
  defp payment_mode(%{kind: :cash}), do: "full_payment"
  defp payment_mode(_), do: "full_prepayment"

  defp rows(shares),
    do: Enum.map(shares, &{name(VisitFacts.booking!(&1.booking_id)), &1.amount_minor})

  defp name(booking),
    do: booking.terms["receipt_name"] || booking.terms["service_name"] || "Запись"

  defp create(attempt, refund, share, kind, rows, mode) do
    store = attempt.store_id && Repo.get!(Store, attempt.store_id)
    settings = if store, do: store.receipt_settings, else: %{"mode" => "manual"}
    amount = Enum.sum(Enum.map(rows, &elem(&1, 1)))
    customer = Repo.get!(Customer, attempt.customer_id)

    automatic =
      settings["mode"] == "provider" and is_binary(customer.phone) and attempt.currency == "RUB" and
        length(rows) <= 80 and not mixed_certificate?(attempt)

    reference = Ecto.UUID.generate()

    payload =
      if automatic do
        type = if refund, do: "refund", else: "payment"

        link =
          if refund,
            do: %{"refund_id" => refund.external_id},
            else: %{"payment_id" => attempt.external_id}

        settlement = if kind == :settlement, do: "prepayment", else: "cashless"

        %{
          "type" => type,
          "send" => true,
          "customer" => %{"phone" => customer.phone},
          "items" =>
            Enum.map(rows, fn {description, value} ->
              %{
                "description" => String.slice(description, 0, 128),
                "quantity" => "1.000",
                "amount" => YooKassa.amount(value, "RUB"),
                "vat_code" => settings["vat_code"],
                "payment_subject" => "service",
                "payment_mode" => mode
              }
            end),
          "settlements" => [%{"type" => settlement, "amount" => YooKassa.amount(amount, "RUB")}]
        }
        |> Map.merge(link)
      else
        case attempt.package_terms do
          %{"product" => "certificate", "certificate_id" => id} ->
            %{
              "mode" => "manual",
              "currency" => attempt.currency,
              "certificate_id" => id,
              "description" => sale_name(attempt),
              "payment_mode" => mode
            }

          _ ->
            %{"mode" => "manual", "currency" => attempt.currency}
        end
      end

    with {:ok, receipt} <-
           Repo.insert(%Receipt{
             organization_id: attempt.organization_id,
             attempt_id: attempt.id,
             refund_id: refund && refund.id,
             share_id: share && share.id,
             kind: kind,
             status: if(automatic, do: :pending, else: :review),
             reference: reference,
             amount_minor: amount,
             payload: payload
           }),
         {:ok, _} <-
           if(automatic,
             do: Jobs.enqueue(:receipt, receipt.id, attempt.organization_id, []),
             else: {:ok, nil}
           ) do
      {:ok, receipt}
    end
  end

  defp mixed_certificate?(attempt) do
    Enum.any?(
      Allocation.shares(attempt),
      &(Ritmica.Payments.CertificateCredit.credit(&1.booking_id) > 0)
    )
  end

  def settle(receipt, attempt, payload) do
    Transaction.transact(attempt.organization_id, fn ->
      current = Repo.get!(Receipt, receipt.id)
      id = payload["id"]
      link_key = if current.kind == :refund, do: "refund_id", else: "payment_id"

      with true <-
             YooKassa.valid_id?(id) and current.external_id in [nil, id] and
               current.payload[link_key] == payload[link_key] and
               current.payload["type"] == payload["type"] and
               matches_items?(current, payload["items"]),
           {:ok, status} <- receipt_status(payload["status"]) do
        if current.status in [:succeeded, :canceled],
          do: {:ok, current},
          else: Repo.update(change(current, external_id: id, status: status))
      else
        _ -> {:error, :provider_mismatch}
      end
    end)
  end

  defp matches_items?(receipt, items) when is_list(items) do
    expected =
      for %{"amount" => amount, "quantity" => quantity} <- receipt.payload["items"],
          do: {amount, quantity}

    actual =
      for %{"amount" => amount, "quantity" => quantity} <- items,
          do: {amount, normalize_quantity(quantity)}

    length(items) == length(expected) and Enum.sort(actual) == Enum.sort(expected)
  end

  defp matches_items?(_, _), do: false

  defp normalize_quantity(value) when value in ["1", "1.0", "1.00", "1.000", 1], do: "1.000"
  defp normalize_quantity(value), do: value

  def register_manual(actor, org, receipt_id, external_id) when is_integer(receipt_id) do
    Transaction.managed(actor, org, fn member ->
      with true <- YooKassa.valid_id?(external_id),
           {:ok, receipt} <-
             Access.found(Repo.get_by(Receipt, organization_id: org, id: receipt_id)),
           :ok <- receipt_access(member, receipt),
           true <-
             receipt.payload["mode"] == "manual" and receipt.external_id in [nil, external_id],
           {:ok, receipt} <-
             receipt
             |> change(external_id: external_id, status: :succeeded)
             |> Ecto.Changeset.unique_constraint([:organization_id, :external_id])
             |> Repo.update(),
           {:ok, _} <- Ritmica.Audit.record(actor, org, "receipt.registered", receipt.id) do
        {:ok, %{id: receipt.id, status: receipt.status, external_id: receipt.external_id}}
      else
        false -> {:error, :invalid_receipt}
        error -> error
      end
    end)
  end

  defp receipt_access(member, receipt) do
    attempt = Repo.get!(Attempt, receipt.attempt_id)
    ids = Repo.all(from(s in Share, where: s.attempt_id == ^attempt.id, select: s.booking_id))

    with {:ok, _} <- Ritmica.Customers.scoped_customer(member, attempt.customer_id),
         true <- Enum.all?(ids, &match?({:ok, _}, VisitFacts.note_target(member, &1))) do
      :ok
    else
      _ -> {:error, :not_found}
    end
  end

  defp receipt_status("pending"), do: {:ok, :pending}
  defp receipt_status("succeeded"), do: {:ok, :succeeded}
  defp receipt_status("canceled"), do: {:ok, :canceled}
  defp receipt_status(_), do: {:error, :unknown_receipt_status}
end
