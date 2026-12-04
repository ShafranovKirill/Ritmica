defmodule Ritmica.ShiftCancellations do
  @moduledoc "Versioned cancellation of a performer's branch workday."
  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]

  alias Ritmica.{Access, Bookings, Payments, Repo, Scheduling, Workplace}
  alias Ritmica.Identity.Membership

  alias Ritmica.Payments.{
    Attempt,
    Certificate,
    CertificateEntry,
    Refund,
    Refunds,
    Share,
    ShiftCancellation,
    ShiftItem,
    Visit,
    Worker
  }

  alias Ritmica.Scheduling.{Booking, Calendar, Scope, Session}

  def preview(actor, org, branch_id, performer_id, %Date{} = day) do
    Payments.managed(actor, org, fn member ->
      with :ok <- bulk_permission(member),
           {:ok, branch} <- Access.branch(member, branch_id),
           true <- Scope.assigned?(branch, performer_id),
           plan = plan(branch, performer_id, day),
           :ok <- allowed(member, plan),
           {:ok, cancellation} <-
             Repo.insert(%ShiftCancellation{
               organization_id: org,
               branch_id: branch_id,
               performer_id: performer_id,
               actor_id: actor,
               day: day,
               digest: digest(plan),
               summary: summary(plan),
               status: :preview,
               expires_at: DateTime.add(DateTime.utc_now(), 10, :minute)
             }) do
        {:ok, projected(cancellation, member)}
      else
        false -> {:error, :not_found}
        error -> error
      end
    end)
  end

  def preview_session(actor, org, id, reason)
      when is_integer(id) and is_binary(reason) and byte_size(reason) in 1..1_000 do
    if String.valid?(reason) and not String.contains?(reason, <<0>>) and String.trim(reason) != "" do
      Payments.managed(actor, org, fn member ->
        with :ok <- bulk_permission(member),
             {:ok, %Session{cancelled_at: nil} = session} <-
               Scheduling.note_target(member, :session, id),
             {:ok, branch} <- Access.branch(member, session.branch_id),
             false <- session_closing?(id),
             day = Calendar.local_date(session.starts_at, branch),
             plan = plan(branch, session.performer_id, day, id),
             :ok <- allowed(member, plan),
             {:ok, cancellation} <-
               Repo.insert(
                 %ShiftCancellation{
                   organization_id: org,
                   branch_id: branch.id,
                   performer_id: session.performer_id,
                   actor_id: actor,
                   day: day,
                   session_id: id,
                   reason: String.trim(reason),
                   digest: digest(plan),
                   summary: summary(plan),
                   status: :preview,
                   expires_at: DateTime.add(DateTime.utc_now(), 10, :minute)
                 },
                 log: false
               ) do
          {:ok, projected(cancellation, member)}
        else
          {:ok, %Session{}} -> {:error, :invalid_transition}
          true -> {:error, :invalid_transition}
          error -> error
        end
      end)
    else
      {:error, :invalid_reason}
    end
  end

  def preview_session(_, _, _, _), do: {:error, :invalid_reason}

  def request_code(actor, org, id, version, browser, ip) do
    with {:ok, row} <- authorized_preview(actor, org, id, version) do
      Workplace.issue_confirmation(actor, confirmation_scope(row), browser, ip)
    end
  end

  def confirm_code(actor, org, id, version, browser, challenge, code) do
    with {:ok, row} <- authorized_preview(actor, org, id, version) do
      Workplace.confirm_code(actor, confirmation_scope(row), browser, challenge, code)
    end
  end

  defp authorized_preview(actor, org, id, version) do
    Payments.managed(actor, org, fn member ->
      with :ok <- bulk_permission(member),
           {:ok, row} <-
             Access.found(Repo.get_by(ShiftCancellation, organization_id: org, id: id)),
           true <- row.actor_id == actor and row.digest == version and row.status == :preview,
           :gt <- DateTime.compare(row.expires_at, DateTime.utc_now()),
           {:ok, branch} <- Access.branch(member, row.branch_id),
           :ok <- current_session_preview(row, branch) do
        {:ok, row}
      else
        false -> {:error, :invalid_confirmation}
        order when order in [:lt, :eq] -> {:error, :stale_preview}
        error -> error
      end
    end)
  end

  defp current_session_preview(%{session_id: nil}, _branch), do: :ok

  defp current_session_preview(row, branch) do
    fresh(row, digest(plan(branch, row.performer_id, row.day, row.session_id)))
  end

  defp confirmation_scope(row), do: {:bulk_cancel, row.organization_id, row.id, row.digest}

  def confirm(actor, org, id, version, proof) when is_integer(id) and is_binary(version) do
    Payments.managed(actor, org, fn member ->
      with :ok <- bulk_permission(member),
           {:ok, row} <-
             Access.found(Repo.get_by(ShiftCancellation, organization_id: org, id: id)),
           true <- actor == row.actor_id and version == row.digest,
           {:ok, branch} <- Access.branch(member, row.branch_id) do
        case if(row.status == :preview, do: start(member, row, branch, proof), else: {:ok, row}) do
          {:ok, row} -> {:ok, projected(row, member)}
          error -> error
        end
      else
        false -> {:error, :invalid_confirmation}
        error -> error
      end
    end)
  end

  defp start(member, row, branch, proof) do
    org = row.organization_id
    actor = member.account_id
    plan = plan(branch, row.performer_id, row.day, row.session_id)
    current = digest(plan)

    with :ok <- bulk_permission(member),
         :ok <- allowed(member, plan),
         :ok <- fresh(row, current),
         :ok <- verify_proof(actor, org, row, proof),
         :ok <- close_scope(row, branch, plan),
         {:ok, row} <- Repo.update(change(row, status: :running)),
         :ok <- create_items(row, plan),
         {:ok, _} <- Worker.enqueue(:shift, row.id) do
      {:ok, row}
    end
  end

  defp close_scope(%{session_id: nil} = row, branch, _) do
    with {:ok, _} <-
           Scheduling.save_rule(row.actor_id, row.organization_id, branch.id, row.performer_id, %{
             kind: :closed,
             day: row.day
           }),
         do: :ok
  end

  defp close_scope(%{session_id: id}, _, %{sessions: [id]}) do
    if session_closing?(id), do: {:error, :stale_preview}, else: :ok
  end

  defp close_scope(_, _, _), do: {:error, :stale_preview}

  defp bulk_permission(member) do
    if Access.bulk_cancellation?(member), do: :ok, else: {:error, :forbidden}
  end

  defp fresh(row, digest) do
    if row.digest == digest and DateTime.compare(DateTime.utc_now(), row.expires_at) == :lt,
      do: :ok,
      else: {:error, :stale_preview}
  end

  # The staff identity layer supplies the separately approved proof mechanism.
  defp verify_proof(actor, org, row, proof) do
    case Application.get_env(:ritmica, :shift_confirmation_verifier) do
      verifier when is_function(verifier, 4) ->
        if verifier.(actor, org, {row.id, row.digest}, proof) == :ok,
          do: :ok,
          else: {:error, :invalid_confirmation}

      _ ->
        if Workplace.confirmed?(actor, confirmation_scope(row), proof),
          do: :ok,
          else: {:error, :strong_confirmation_required}
    end
  end

  def progress(actor, org, id) do
    Payments.managed(actor, org, fn member ->
      with :ok <- bulk_permission(member),
           {:ok, row} <-
             Access.found(Repo.get_by(ShiftCancellation, organization_id: org, id: id)),
           true <- member.role == :owner or member.account_id == row.actor_id,
           {:ok, _} <- Access.branch(member, row.branch_id) do
        {:ok,
         %{
           cancellation: projected(row, member),
           obligations:
             visible_obligations(
               member,
               obligations(row.organization_id, row.summary["bookings"])
             ),
           items:
             Repo.all(from(i in ShiftItem, where: i.cancellation_id == ^row.id, order_by: i.id))
         }}
      else
        false -> {:error, :not_found}
        error -> error
      end
    end)
  end

  def session_operation(actor, org, session) do
    Access.run(actor, org, :member, fn member ->
      with :ok <- bulk_permission(member),
           {:ok, _} <- Scheduling.note_target(member, :session, session) do
        query =
          from(row in ShiftCancellation,
            where:
              row.organization_id == ^org and row.session_id == ^session and
                row.status in [:running, :done],
            order_by: [desc: row.id],
            limit: 1,
            select: row.id
          )

        query =
          if member.role == :owner,
            do: query,
            else: from(row in query, where: row.actor_id == ^actor)

        {:ok, Repo.one(query)}
      end
    end)
  end

  def session_closing?(id), do: Repo.exists?(from(i in ShiftItem, where: i.session_id == ^id))

  def process(id) do
    row = Repo.get!(ShiftCancellation, id)

    if row.status == :running do
      ids =
        Repo.all(
          from(i in ShiftItem,
            where: i.cancellation_id == ^id and i.status == :pending,
            select: i.id,
            order_by: i.id,
            limit: 25
          )
        )

      result =
        Enum.reduce_while(ids, {:ok, nil}, fn item_id, _ ->
          case process_item(row, item_id) do
            {:ok, _} = ok -> {:cont, ok}
            error -> {:halt, error}
          end
        end)

      with {:ok, _} <- result, do: finish(row)
    else
      {:ok, row}
    end
  end

  defp finish(row) do
    Payments.transact(row.organization_id, fn ->
      if Repo.exists?(
           from(i in ShiftItem, where: i.cancellation_id == ^row.id and i.status == :pending)
         ) do
        Worker.enqueue(:shift, row.id)
      else
        Repo.update(change(row, status: :done))
      end
    end)
  end

  defp process_item(row, id) do
    Payments.transact(row.organization_id, fn ->
      item = Repo.get!(ShiftItem, id)

      if item.status == :pending do
        with :ok <- Bookings.cancel_shift_item(row, item),
             do: Repo.update(change(item, status: :done))
      else
        {:ok, item}
      end
    end)
  end

  defp projected(row, member) do
    if member.role == :owner or member.refund_payments do
      row
    else
      %{row | summary: Map.drop(row.summary, ["obligations", "amounts"])}
    end
  end

  defp visible_obligations(member, obligations) do
    if member.role == :owner or member.refund_payments, do: obligations, else: %{}
  end

  defp plan(branch, performer, day, only_session \\ nil) do
    {left, right} = Calendar.bounds(day, branch)

    session_rows =
      from(s in Session,
        where:
          s.branch_id == ^branch.id and
            s.performer_id == ^performer and s.starts_at < ^right and s.ends_at > ^left and
            is_nil(s.cancelled_at),
        order_by: s.id,
        select: {s.id, s.updated_at}
      )
      |> then(fn query ->
        if only_session, do: where(query, [s], s.id == ^only_session), else: query
      end)
      |> Repo.all()

    sessions = Enum.map(session_rows, &elem(&1, 0))

    bookings =
      from(b in Booking,
        where: b.branch_id == ^branch.id and b.status == :confirmed,
        order_by: b.id
      )
      |> then(fn query ->
        if only_session do
          where(query, [b], b.session_id in ^sessions)
        else
          where(
            query,
            [b],
            b.session_id in ^sessions or
              (b.performer_id == ^performer and b.starts_at < ^right and b.ends_at > ^left)
          )
        end
      end)
      |> Repo.all()

    allocations =
      Enum.flat_map(bookings, fn booking ->
        case Refunds.allocation(booking.id) do
          nil -> []
          {share, attempt} -> [{booking.id, share, attempt, Refunds.remaining(attempt, share)}]
        end
      end)

    linked_ids =
      for {_, _, %{kind: :reserve, status: status, id: id}, _} <- allocations,
          status in [:pending, :review],
          do: id

    linked =
      Repo.all(
        from(s in Share,
          join: b in Booking,
          on: b.id == s.booking_id,
          where: s.active and s.attempt_id in ^linked_ids and b.payment_hold,
          select: {b.id, b.branch_id},
          order_by: b.id
        )
      )

    obligations = obligations(branch.organization_id, Enum.map(bookings, & &1.id))

    %{
      sessions: sessions,
      session_version: if(only_session, do: List.first(session_rows)),
      bookings: bookings,
      allocations: allocations,
      linked: linked,
      obligations: obligations
    }
  end

  defp allowed(%Membership{} = member, plan) do
    branches = plan.linked |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

    if Enum.all?(branches, &match?({:ok, _}, Access.branch(member, &1))),
      do: :ok,
      else: {:error, :cross_branch_reservation}
  end

  defp digest(plan) do
    bookings = Enum.map(plan.bookings, &{&1.id, &1.updated_at, &1.payment_hold})

    allocations =
      Enum.map(plan.allocations, fn {booking, share, attempt, amount} ->
        {booking, share.id, attempt.id, attempt.status, amount}
      end)

    snapshot = {plan.sessions, bookings, allocations, plan.linked, plan.obligations}
    snapshot = if plan.session_version, do: {snapshot, plan.session_version}, else: snapshot

    snapshot
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.url_encode64(padding: false)
  end

  defp summary(plan) do
    totals =
      Enum.reduce(plan.allocations, %{}, fn {_, _, attempt, amount}, totals ->
        state = to_string(attempt.status)

        update_in(
          totals,
          [Elixir.Access.key(state, %{}), Elixir.Access.key(attempt.currency, 0)],
          &(&1 + amount)
        )
      end)

    %{
      "visit_count" => Enum.count(plan.bookings, &is_nil(&1.session_id)),
      "participant_count" => Enum.count(plan.bookings, &(not is_nil(&1.session_id))),
      "pending_payment_count" =>
        plan.allocations
        |> Enum.filter(fn {_, _, attempt, _} -> attempt.status in [:pending, :review] end)
        |> Enum.uniq_by(fn {_, _, attempt, _} -> attempt.id end)
        |> length(),
      "bookings" => Enum.map(plan.bookings, & &1.id),
      "sessions" => plan.sessions,
      "linked_holds" => Enum.map(plan.linked, &elem(&1, 0)),
      "amounts" => totals,
      "obligations" => plan.obligations
    }
  end

  defp obligations(org, ids) do
    payments =
      Repo.all(
        from(s in Share,
          join: a in Attempt,
          on: a.id == s.attempt_id,
          left_join: r in Refund,
          on: r.share_id == s.id or (r.attempt_id == a.id and is_nil(r.share_id)),
          where: s.organization_id == ^org and s.booking_id in ^ids,
          order_by: [s.booking_id, s.id, r.id],
          select:
            {s.booking_id, s.amount_minor, a.currency, a.status, r.id, r.amount_minor, r.status}
        )
      )

    visits =
      Repo.all(
        from(v in Visit,
          where: v.organization_id == ^org and v.booking_id in ^ids,
          order_by: v.booking_id,
          select: {v.booking_id, v.status}
        )
      )

    certificates =
      Repo.all(
        from(e in CertificateEntry,
          join: c in Certificate,
          on: c.id == e.certificate_id and c.organization_id == e.organization_id,
          where: e.organization_id == ^org and e.booking_id in ^ids,
          group_by: [e.booking_id, e.certificate_id, c.currency],
          order_by: [e.booking_id, e.certificate_id],
          select: %{
            "booking_id" => e.booking_id,
            "currency" => c.currency,
            "credit_minor" => type(0 - sum(e.delta_minor), :integer),
            "restored_minor" =>
              type(
                coalesce(sum(e.delta_minor) |> filter(like(e.operation, "restore:%")), 0),
                :integer
              )
          }
        )
      )

    result = %{
      "payments" =>
        Enum.map(payments, fn {booking, amount, currency, status, refund, refund_amount,
                               refund_status} ->
          %{
            "booking_id" => booking,
            "amount_minor" => amount,
            "currency" => currency,
            "payment" => to_string(status),
            "refund_id" => refund,
            "refund_minor" => refund_amount,
            "refund" => refund_status && to_string(refund_status)
          }
        end),
      "visits" =>
        Enum.map(visits, fn {booking, status} ->
          %{"booking_id" => booking, "status" => to_string(status)}
        end)
    }

    if certificates == [], do: result, else: Map.put(result, "certificates", certificates)
  end

  defp create_items(row, plan) do
    now = DateTime.utc_now()

    attrs = %{
      organization_id: row.organization_id,
      cancellation_id: row.id,
      status: :pending,
      inserted_at: now,
      updated_at: now
    }

    sessions = Enum.map(plan.sessions, &Map.put(attrs, :session_id, &1))
    bookings = for b <- plan.bookings, is_nil(b.session_id), do: Map.put(attrs, :booking_id, b.id)
    Repo.insert_all(ShiftItem, sessions)
    Repo.insert_all(ShiftItem, bookings)
    :ok
  end
end
