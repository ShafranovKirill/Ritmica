defmodule Ritmica.Payments.Queries do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Access, Certificates, Passes, Repo}

  alias Ritmica.Payments.{
    Attempt,
    Balance,
    CashEntry,
    Decision,
    Receipt,
    Refund,
    Refunds,
    Share,
    Transaction
  }

  alias Ritmica.VisitFacts

  def operation_details(actor, org, branch_id, attempt_id) when is_integer(attempt_id) do
    Access.run_in_block(actor, org, :finance, :payments, fn member ->
      with true <- member.role in [:owner, :admin] || {:error, :forbidden},
           true <-
             (attempt_id in 1..9_223_372_036_854_775_807 and
                (is_nil(branch_id) or
                   (is_integer(branch_id) and branch_id in 1..9_223_372_036_854_775_807))) ||
               {:error, :invalid_filters},
           {:ok, _} <- if(branch_id, do: Access.branch(member, branch_id), else: {:ok, nil}),
           {:ok, row} <-
             Access.found(
               Repo.one(
                 from(a in Ritmica.Registries.Finance.query(member, :payments, branch_id, nil),
                   where: a.id == ^attempt_id
                 )
               )
             ),
           {:ok, attempt} <- Access.found(Repo.get_by(Attempt, id: row.id, organization_id: org)) do
        relevant_shares =
          if attempt.released_at do
            Repo.all(from(s in Share, where: s.attempt_id == ^attempt.id, order_by: s.booking_id))
          else
            shares(attempt)
          end

        entries =
          for share <- relevant_shares,
              {:ok, booking} <- [VisitFacts.note_target(member, share.booking_id)],
              booking.branch_id == branch_id do
            paid =
              case Refunds.allocation(booking.id) do
                {current, payment} -> Balance.received(current, payment.status)
                nil -> 0
              end

            credit = Certificates.credit(booking.id)
            pass = Passes.coverage(booking.id)

            share_details(share)
            |> Map.merge(%{
              starts_at: booking.starts_at,
              service: booking.terms["service_name"],
              discount: booking.terms["discount"],
              price: booking.price_minor,
              paid: paid,
              credit: credit,
              balance: Balance.calculate(booking, paid, credit, pass && pass.status)
            })
          end

        all_shares = length(entries) == length(relevant_shares)
        checkout = if all_shares, do: view(attempt)
        entries = if all_shares, do: entries, else: Enum.map(entries, &restrict_share_details/1)

        {:ok,
         %{
           row: row,
           entries: entries,
           checkout: checkout,
           certificate_id: (attempt.package_terms || %{})["certificate_id"],
           sale_receipts:
             if(
               attempt.kind == :package or
                 (attempt.package_terms || %{})["product"] == "certificate",
               do: sale_receipts(attempt),
               else: []
             ),
           provider_id: if(all_shares, do: attempt.external_id)
         }}
      end
    end)
  end

  def operation_details(_, _, _, _), do: {:error, :not_found}

  defp sale_receipts(attempt) do
    Repo.all(
      from(r in Receipt,
        where: r.attempt_id == ^attempt.id and r.organization_id == ^attempt.organization_id,
        order_by: r.id,
        select: map(r, [:id, :status])
      )
    )
  end

  defp restrict_share_details(entry) do
    %{
      entry
      | refunds: Enum.filter(entry.refunds, &(&1.share_id == entry.share.id)),
        receipts: Enum.filter(entry.receipts, &(&1.share_id == entry.share.id)),
        checkout: %{
          entry.checkout
          | checkout_url: nil,
            status_url: nil,
            payment_reference: nil,
            amount_minor: entry.share.amount_minor,
            booking_ids: [entry.share.booking_id]
        }
    }
  end

  def visit_benefits(actor, org, booking_id) do
    result =
      Access.run_in_block(actor, org, :finance, :passes_and_gift_cards, fn member ->
        with true <- member.role in [:owner, :admin],
             {:ok, booking} <- VisitFacts.note_target(member, booking_id) do
          {:ok, {Passes.candidates(booking), Certificates.candidates(booking)}}
        else
          false -> {:error, :forbidden}
          error -> error
        end
      end)

    case result do
      {:ok, candidates} -> candidates
      _ -> {[], []}
    end
  end

  def visit_finance(actor, org, booking_id) do
    Transaction.read_history(actor, org, fn member ->
      with {:ok, booking} <- VisitFacts.note_target(member, booking_id) do
        finance_details(booking)
      end
    end)
  end

  def journal_finance(member, blocks, id) do
    money = :payments in blocks
    benefits = :passes_and_gift_cards in blocks

    with true <- money or benefits,
         {:ok, booking} <- VisitFacts.note_target(member, id),
         {:ok, data} <- finance_details(booking) do
      stores =
        if money,
          do:
            Enum.filter(Ritmica.Payments.Settings.store_rows(member.organization_id), & &1.active),
          else: []

      Map.merge(data, %{
        money: money,
        benefits: benefits,
        stores: stores,
        passes: if(benefits, do: Passes.candidates(booking), else: []),
        cards: if(benefits, do: Certificates.candidates(booking), else: []),
        refunds: money and (member.role == :owner or member.refund_payments)
      })
    else
      _ -> nil
    end
  end

  defp finance_details(booking) do
    shares = Repo.all(from(s in Share, where: s.booking_id == ^booking.id, order_by: s.id))

    entries =
      Enum.map(shares, fn share ->
        entry = share_details(share)

        multiple_bookings =
          Repo.exists?(
            from(s in Share,
              where: s.attempt_id == ^share.attempt_id and s.active and s.id != ^share.id
            )
          )

        if multiple_bookings or not share.active,
          do: restrict_share_details(entry),
          else: entry
      end)

    paid = Enum.sum(for e <- entries, do: Balance.received(e.share, e.payment.status))
    credit = Certificates.credit(booking.id)
    pass = Passes.coverage(booking.id)
    balance = Balance.calculate(booking, paid, credit, pass && pass.status)

    {:ok,
     %{
       booking: booking,
       entries: entries,
       paid: paid,
       credit: credit,
       pass: pass,
       balance: balance
     }}
  end

  def booking_details(actor, org, booking_id) do
    Transaction.read_history(actor, org, fn member ->
      with {:ok, booking} <- VisitFacts.note_target(member, booking_id) do
        shares = Repo.all(from(s in Share, where: s.booking_id == ^booking.id, order_by: s.id))
        visible = from(b in VisitFacts.scoped_bookings(member), select: b.id)

        entries =
          Enum.map(shares, fn share ->
            entry = share_details(share)

            if Repo.exists?(
                 from(s in Share,
                   where:
                     s.attempt_id == ^share.attempt_id and s.booking_id not in subquery(visible)
                 )
               ) do
              restrict_share_details(entry)
            else
              entry
            end
          end)

        {:ok, entries}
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
          select: map(r, [:id, :share_id, :kind, :status, :external_id, :amount_minor])
        )
      )

    %{
      share: share,
      payment: Map.take(attempt, [:id, :kind, :status, :currency, :store_id]),
      checkout: view(attempt),
      refundable_minor:
        if(share.active and attempt.status == :succeeded,
          do: Refunds.remaining(attempt, share),
          else: 0
        ),
      decision: Repo.get_by(Decision, share_id: share.id),
      refunds: Repo.all(refunds),
      receipts: receipts
    }
  end

  def journal(actor, org, branch_id) do
    Transaction.read_history(actor, org, fn member ->
      with {:ok, _} <- Access.branch(member, branch_id) do
        {:ok, Repo.all(cash_journal(member, branch_id))}
      end
    end)
  end

  def journal(
        actor,
        org,
        branch_id,
        %{from: from, until: until, after_id: cursor, source: source} = opts
      ) do
    Access.run_in_block(actor, org, :finance, :payments, fn member ->
      with true <- member.role in [:owner, :admin],
           {:ok, _} <- Access.branch(member, branch_id),
           :ok <- validate_journal_filters(opts) do
        direction = if opts[:direction] == :desc, do: :desc, else: :asc
        base = exclude(cash_journal(member, branch_id), :order_by)
        query = from(e in base, order_by: [{^direction, e.id}], limit: 31)

        query =
          case {direction, cursor} do
            {_, 0} -> query
            {:desc, _} -> where(query, [e], e.id < ^cursor)
            {:asc, _} -> where(query, [e], e.id > ^cursor)
          end

        query = if from, do: where(query, [e], e.inserted_at >= ^from), else: query
        query = if until, do: where(query, [e], e.inserted_at < ^until), else: query

        query =
          case source do
            :cash -> where(query, [_, a], a.kind == :cash)
            :online -> where(query, [_, a], a.kind != :cash)
            nil -> query
          end

        query =
          Enum.reduce(opts, query, fn
            {:customer_id, id}, q when is_integer(id) -> where(q, [_, a], a.customer_id == ^id)
            {:actor_id, id}, q when is_integer(id) -> where(q, [e], e.actor_id == ^id)
            {:status, status}, q when not is_nil(status) -> where(q, [_, a], a.status == ^status)
            {:refund, true}, q -> where(q, [e], not is_nil(e.refund_id))
            {:refund, false}, q -> where(q, [e], is_nil(e.refund_id))
            _, q -> q
          end)

        {rows, rest} = query |> Repo.all() |> Enum.split(30)
        page = %{rows: rows, next: if(rest != [], do: List.last(rows).id)}

        case opts[:people] do
          %{name: name, customer: customer, actor: actor} ->
            {:ok,
             Map.merge(page, %{
               customers: choices(base, :customer, name, customer),
               actors: choices(base, :actor, name, actor)
             })}

          _ ->
            {:ok, page}
        end
      else
        false -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  # Both lists use exactly the same branch and cross-location exclusions as the ledger.
  defp choices(base, role, name, selected) do
    query =
      case role do
        :customer ->
          from([e, _, c] in base,
            group_by: [c.id, c.name],
            select: %{id: c.id, name: c.name, entry: max(e.id)}
          )

        :actor ->
          from(e in base,
            join: a in Ritmica.Payments.Directory.Author,
            on: a.id == e.actor_id,
            group_by: [a.id, a.name],
            select: %{id: a.id, name: a.name, entry: max(e.id)}
          )
      end

    chosen = selected || 0
    term = String.trim(name)

    Repo.all(
      from(p in subquery(query),
        where: p.id == ^chosen or fragment("strpos(lower(?), lower(?)) > 0", p.name, ^term),
        order_by: [desc: p.id == ^chosen, asc: p.name, asc: p.id],
        limit: 51
      )
    )
  end

  defp validate_journal_filters(opts) do
    valid? =
      opts.source in [nil, :cash, :online] and
        opts[:status] in [nil, :pending, :succeeded, :canceled, :review] and
        opts[:refund] in [nil, true, false] and
        Enum.all?(
          [opts[:actor_id], opts[:customer_id]],
          &(is_nil(&1) or (is_integer(&1) and &1 > 0))
        )

    if valid?, do: :ok, else: {:error, :invalid_filters}
  end

  defp cash_journal(member, branch_id) do
    from([e, _, c] in scoped_cash_entries(member),
      where: c.branch_id == ^branch_id,
      order_by: e.id
    )
  end

  @doc false
  def scoped_cash_entries(member) do
    branches = from(b in Access.branches(member), select: b.id)

    from(e in CashEntry,
      as: :entry,
      join: a in Attempt,
      on: a.id == e.attempt_id,
      join: c in Ritmica.Payments.Directory.Customer,
      on: c.id == a.customer_id,
      where:
        e.organization_id == ^member.organization_id and c.branch_id in subquery(branches) and
          not exists(
            from(s in Share,
              as: :share,
              join: b in subquery(VisitFacts.bookings()),
              on: b.id == s.booking_id,
              where:
                s.attempt_id == parent_as(:entry).attempt_id and
                  b.branch_id not in subquery(branches)
            )
          )
    )
  end

  defdelegate shares(attempt), to: Ritmica.Payments.Allocation

  def view(attempt) do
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
