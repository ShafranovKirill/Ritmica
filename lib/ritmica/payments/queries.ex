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
          if Ritmica.RelationRead.enabled?(:m) do
            operation_entries(member, branch_id, attempt, relevant_shares)
          else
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
          end

        all_shares = length(entries) == length(relevant_shares)

        checkout =
          cond do
            not all_shares ->
              nil

            Ritmica.RelationRead.enabled?(:m) ->
              view(attempt, Enum.map(relevant_shares, & &1.booking_id))

            true ->
              view(attempt)
          end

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
    |> Ritmica.Money.Relations.rows(:sale_receipts, {:attempt, attempt.id}, :receipt)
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
      if Ritmica.RelationRead.enabled?(:m) do
        visit_entries(booking, shares, :single)
      else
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
      end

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
          if Ritmica.RelationRead.enabled?(:m) do
            visit_entries(booking, shares, visible)
          else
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
          end

        {:ok, entries}
      end
    end)
  end

  defp operation_entries(_, _, _, []), do: []

  defp operation_entries(member, branch, attempt, shares) do
    if attempt.released_at do
      Ritmica.Money.Relations.rows(shares, :attempt_shares, {:attempt, attempt.id}, :share)
    end

    alias Ritmica.Payments.{CertificateEntry, Visit}
    ids = Enum.map(shares, & &1.booking_id)

    bookings =
      Repo.all(from(b in VisitFacts.scoped_bookings(member), where: b.id in ^ids))
      |> Map.new(&{&1.id, &1})

    visible = Enum.filter(shares, &match?(%{branch_id: ^branch}, bookings[&1.booking_id]))
    ids = Enum.map(visible, & &1.booking_id)

    payments =
      Repo.all(
        from(s in Share,
          join: a in Attempt,
          on: a.id == s.attempt_id,
          where: s.active and s.booking_id in ^ids,
          select: {s.booking_id, s, a.status}
        )
      )
      |> Map.new(fn {id, s, status} -> {id, Balance.received(s, status)} end)

    credits =
      Repo.all(
        from(e in CertificateEntry,
          where: e.booking_id in ^ids,
          group_by: [e.booking_id, e.certificate_id],
          having: sum(e.delta_minor) < 0,
          select: {e.booking_id, type(0 - sum(e.delta_minor), :integer)}
        )
      )
      |> Enum.reduce(%{}, fn {id, value}, acc -> Map.update(acc, id, value, &(&1 + value)) end)

    passes =
      Repo.all(from(v in Visit, where: v.booking_id in ^ids, select: {v.booking_id, v.status}))
      |> Map.new()

    details(visible, %{attempt.id => attempt}, Enum.filter(shares, & &1.active))
    |> Enum.map(fn entry ->
      id = entry.share.booking_id
      booking = Map.fetch!(bookings, id)
      paid = Map.get(payments, id, 0)
      credit = Map.get(credits, id, 0)

      Map.merge(entry, %{
        starts_at: booking.starts_at,
        service: booking.terms["service_name"],
        discount: booking.terms["discount"],
        price: booking.price_minor,
        paid: paid,
        credit: credit,
        balance: Balance.calculate(booking, paid, credit, passes[id])
      })
    end)
  end

  defp visit_entries(_, [], _), do: []

  defp visit_entries(booking, shares, scope) do
    Ritmica.Money.Relations.rows(shares, :visit_shares, {:booking, booking.id}, :share)
    ids = Enum.map(shares, & &1.attempt_id)
    attempts = Repo.all(from(a in Attempt, where: a.id in ^ids)) |> Map.new(&{&1.id, &1})
    all = Repo.all(from(s in Share, where: s.attempt_id in ^ids, order_by: s.booking_id))
    active = Enum.filter(all, & &1.active)

    restricted =
      case scope do
        :single ->
          for {id, n} <- Enum.frequencies_by(active, & &1.attempt_id),
              n > 1,
              into: MapSet.new(),
              do: id

        visible ->
          Repo.all(
            from(s in Share,
              where: s.attempt_id in ^ids and s.booking_id not in subquery(visible),
              select: s.attempt_id,
              distinct: true
            )
          )
          |> MapSet.new()
      end

    for entry <- details(shares, attempts, active) do
      if (scope == :single and not entry.share.active) or
           MapSet.member?(restricted, entry.share.attempt_id),
         do: restrict_share_details(entry),
         else: entry
    end
  end

  defp details([], _, _), do: []

  defp details(shares, attempts, active) do
    alias Ritmica.Money.Relations
    ids = Map.keys(attempts)
    share_ids = Enum.map(shares, & &1.id)
    by_attempt = Enum.group_by(active, & &1.attempt_id, & &1.booking_id)

    refunds =
      Repo.all(from(r in Refund, where: r.attempt_id in ^ids, order_by: r.id))
      |> Enum.group_by(& &1.attempt_id)

    receipts =
      Repo.all(
        from(r in Receipt,
          where: r.attempt_id in ^ids,
          order_by: r.id,
          select:
            map(r, [
              :id,
              :attempt_id,
              :share_id,
              :refund_id,
              :kind,
              :status,
              :external_id,
              :amount_minor
            ])
        )
      )
      |> Enum.group_by(& &1.attempt_id)

    decisions =
      Repo.all(from(d in Decision, where: d.share_id in ^share_ids))
      |> Map.new(&{&1.share_id, &1})

    for share <- shares do
      id = share.attempt_id
      attempt = Map.fetch!(attempts, id)
      all = Map.get(refunds, id, [])

      related =
        Enum.filter(all, &(is_nil(&1.share_id) or &1.share_id == share.id))
        |> Relations.rows(:share_refunds, {:share, share.id}, :refund)

      refund_ids = MapSet.new(related, & &1.id)

      documents =
        for r <- Map.get(receipts, id, []),
            r.share_id == share.id or MapSet.member?(refund_ids, r.refund_id) or
              (is_nil(r.share_id) and is_nil(r.refund_id)),
            do: Map.drop(r, [:attempt_id, :refund_id])

      Relations.rows(documents, :share_receipts, {:share, share.id}, :receipt)
      decision = decisions[share.id]
      Relations.rows(List.wrap(decision), :share_decisions, {:share, share.id}, :decision)
      reserved = Enum.reject(all, &(&1.status == :canceled))
      available = attempt.amount_minor - Enum.sum_by(reserved, & &1.amount_minor)

      remaining =
        share.amount_minor -
          Enum.sum(for r <- reserved, r.share_id == share.id, do: r.amount_minor)

      late = Enum.find(all, &(&1.operation == "late"))

      status =
        if attempt.status == :succeeded and not is_nil(attempt.released_at) and not is_nil(late),
          do: late.status

      %{
        share: share,
        payment: Map.take(attempt, [:id, :kind, :status, :currency, :store_id]),
        checkout: checkout(attempt, Map.get(by_attempt, id, []), status),
        refundable_minor:
          if(share.active and attempt.status == :succeeded,
            do: max(0, min(remaining, available)),
            else: 0
          ),
        decision: decision,
        refunds: related,
        receipts: documents
      }
    end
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
        {:ok, Ritmica.Money.Relations.cash(Repo.all(cash_journal(member, branch_id)), branch_id)}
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
        Ritmica.Money.Relations.cash(rows, branch_id)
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
    ids =
      if attempt.status == :succeeded and is_nil(attempt.released_at),
        do: Enum.map(shares(attempt), & &1.booking_id)

    view(attempt, ids)
  end

  def view(attempt, ids), do: checkout(attempt, ids, late_refund_status(attempt))

  defp checkout(attempt, ids, refund_status) do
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
      booking_ids: if(status == :succeeded, do: ids),
      refund_status: refund_status
    }
  end

  defp late_refund_status(%Attempt{status: :succeeded, released_at: released_at} = attempt)
       when not is_nil(released_at) do
    refund = Repo.get_by(Refund, attempt_id: attempt.id, operation: "late")
    refund && refund.status
  end

  defp late_refund_status(_), do: nil
end
