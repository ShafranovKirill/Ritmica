defmodule Ritmica.Passes do
  @moduledoc "Visit packages with an append-only balance ledger and one reservation per booking."
  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]

  alias Ritmica.{Access, Certificates, Customers, Payments, Repo}
  alias Ritmica.Catalog.Service
  alias Ritmica.Customers.Customer
  alias Ritmica.Payments.{Pass, PassEntry, PassRenewals, Refunds, Visit, Worker}
  alias Ritmica.Command
  alias Ritmica.Scheduling.{Booking, Journal}

  def issue(actor, org, key, customer_id, attrs) do
    Payments.managed(actor, org, fn member ->
      with {:ok, customer} <- Customers.scoped_customer(member, customer_id),
           {:ok, terms} <- terms(org, Map.delete(attrs, :renewed_from_id)) do
        Command.run(
          org,
          "pass.issue",
          key,
          {actor, customer_id, terms},
          fn ->
            with :ok <- Ritmica.LoyaltyScope.check_pass(org, customer.branch_id, attrs),
                 {:ok, pass} <- create(org, customer.id, actor, nil, terms),
                 do: {:ok, [pass.id]}
          end,
          &{:ok, &1}
        )
        |> case do
          {:ok, [id]} -> {:ok, Repo.get!(Pass, id)}
          error -> error
        end
      end
    end)
  end

  def apply_to_booking(actor, org, key, pass_id, booking_id) when is_integer(pass_id) do
    Access.run_in_block(
      actor,
      org,
      :finance,
      :passes_and_gift_cards,
      fn member ->
        with true <- member.role in [:owner, :admin],
             {:ok, booking} <- Journal.note_target(member, booking_id) do
          Command.run(
            org,
            "pass.apply",
            key,
            {actor, pass_id, booking_id},
            fn ->
              if booking.status == :confirmed and not booking.payment_hold and
                   not covered?(booking.id) and is_nil(Refunds.allocation(booking.id)) and
                   Certificates.credit(booking.id) == 0 do
                with :ok <- reserve(pass_id, [%{booking | actor_id: actor}]),
                     do: {:ok, [booking.id]}
              else
                {:error, :invalid_booking_state}
              end
            end,
            &{:ok, &1}
          )
        else
          false -> {:error, :forbidden}
          error -> error
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  def coverage(booking_id) do
    Repo.one(
      from(v in Visit, where: v.booking_id == ^booking_id, select: map(v, [:pass_id, :status]))
    )
  end

  def history(actor, org, pass_id) when is_integer(pass_id),
    do: read_history(actor, org, pass_id, :all)

  def history_page(actor, org, pass_id, page) when is_integer(pass_id),
    do: read_history(actor, org, pass_id, {:page, page})

  defp read_history(actor, org, pass_id, request) do
    Payments.Transaction.read_history(actor, org, fn member ->
      with {:ok, pass} <-
             Access.found(
               Repo.get_by(from(p in Pass, lock: "FOR SHARE"), organization_id: org, id: pass_id)
             ),
           {:ok, customer} <- Customers.scoped_customer(member, pass.customer_id) do
        query = from(e in PassEntry, where: e.organization_id == ^org and e.pass_id == ^pass.id)
        history = Payments.BenefitHistory.load(member, query, request)
        {:ok, Map.merge(history, %{pass: pass, selling_branch_id: customer.branch_id})}
      end
    end)
  end

  @doc false
  def terms(org, %{visits: total} = attrs) when is_integer(total) and total in 1..1000 do
    service = attrs[:service_id]
    expiry = attrs[:expires_at]
    late = Map.get(attrs, :late_restore, false)
    no_show = Map.get(attrs, :no_show_restore, false)
    renewal = attrs[:renewed_from_id]

    targets = attrs[:branch_ids]

    type_id = attrs[:benefit_type_id]

    valid_type =
      is_nil(type_id) or
        (is_integer(type_id) and
           Repo.exists?(
             from(t in Ritmica.BenefitTypes.Type,
               where: t.organization_id == ^org and t.id == ^type_id and t.kind == :pass
             )
           ))

    if valid_type and
         (is_nil(targets) or (is_list(targets) and Enum.all?(targets, &is_integer/1))) and
         is_boolean(late) and is_boolean(no_show) and
         (is_nil(renewal) or (is_integer(renewal) and renewal > 0)) and
         (is_nil(expiry) or match?(%DateTime{}, expiry)) and
         (is_nil(service) or
            (is_integer(service) and
               Repo.exists?(
                 from(s in Service,
                   where: s.organization_id == ^org and s.id == ^service
                 )
               ))) do
      {:ok,
       %{
         "visits" => total,
         "service_id" => service,
         "late_restore" => late,
         "no_show_restore" => no_show,
         "expires_at" => expiry && DateTime.to_iso8601(expiry)
       }
       |> Map.merge(if type_id, do: %{"benefit_type_id" => type_id}, else: %{})
       |> Map.merge(if targets, do: %{"branch_ids" => targets}, else: %{})
       |> Map.merge(if renewal, do: %{"renewed_from_id" => renewal}, else: %{})}
    else
      {:error, :invalid_pass_terms}
    end
  end

  def terms(_, _), do: {:error, :invalid_pass_terms}

  @doc false
  def fulfill_sale(attempt) do
    with {:ok, _} <-
           create(
             attempt.organization_id,
             attempt.customer_id,
             attempt.actor_id,
             attempt.id,
             attempt.package_terms
           ),
         do: :ok
  end

  defp create(org, customer, actor, attempt, terms) do
    expiry =
      case terms["expires_at"] do
        nil -> nil
        value -> elem(DateTime.from_iso8601(value), 1)
      end

    with {:ok, pass} <-
           Repo.insert(%Pass{
             organization_id: org,
             customer_id: customer,
             actor_id: actor,
             attempt_id: attempt,
             benefit_type_id: terms["benefit_type_id"],
             service_id: terms["service_id"],
             renewed_from_id: attempt && PassRenewals.confirmed_link(org, customer, terms),
             branch_ids: terms["branch_ids"],
             total: terms["visits"],
             available: terms["visits"],
             expires_at: expiry,
             late_restore: terms["late_restore"],
             no_show_restore: terms["no_show_restore"]
           }),
         {:ok, _} <- entry(pass, nil, actor, "issue", pass.total) do
      {:ok, pass}
    end
  end

  @doc false
  def reserve(id, [first | _] = bookings) do
    visits = Enum.sum_by(bookings, & &1.seats)

    with {:ok, pass} <- lock_pass(first.organization_id, id),
         branch <- selling_branch(pass),
         true <-
           Enum.all?(bookings, fn booking ->
             booking.terms["active_pass_only"] != true and
               (is_nil(booking.terms["payment_modes"]) or "pass" in booking.terms["payment_modes"]) and
               eligible?(pass, branch, booking)
           end),
         true <- pass.available >= visits,
         {:ok, pass} <- Repo.update(change(pass, available: pass.available - visits)) do
      Enum.reduce_while(bookings, :ok, fn booking, :ok ->
        with {:ok, visit} <-
               Repo.insert(%Visit{
                 organization_id: pass.organization_id,
                 pass_id: pass.id,
                 booking_id: booking.id,
                 status: :reserved,
                 policy: %{
                   "late_restore" => pass.late_restore && booking.terms["auto_redeem"] != true,
                   "no_show_restore" =>
                     pass.no_show_restore && booking.terms["auto_redeem"] != true
                 }
               }),
             {:ok, _} <-
               entry(pass, booking.id, booking.actor_id, "reserve:#{booking.id}", -booking.seats),
             {:ok, _} <- schedule(visit, booking) do
          {:cont, :ok}
        else
          error -> {:halt, error}
        end
      end)
    else
      false -> {:error, :pass_unavailable}
      error -> error
    end
  end

  @doc false
  def candidates(booking) do
    ids = booking.terms["pass_type_ids"] || []

    Repo.all(
      from(p in Pass,
        where: ^(ids == []) or fragment("(to_jsonb(?) ->> 'benefit_type_id')::bigint", p) in ^ids,
        join: c in Customer,
        on: c.organization_id == p.organization_id and c.id == p.customer_id,
        where:
          p.organization_id == ^booking.organization_id and
            p.customer_id in subquery(
              Customers.person_ids(booking.organization_id, booking.customer_id)
            ),
        where:
          (is_nil(p.branch_ids) and c.branch_id == ^booking.branch_id) or p.branch_ids == [] or
            ^booking.branch_id in p.branch_ids,
        where: p.available > 0 and (is_nil(p.service_id) or p.service_id == ^booking.service_id),
        where: is_nil(p.expires_at) or p.expires_at > ^booking.starts_at,
        order_by: p.id,
        limit: 100
      )
    )
  end

  @doc false
  def public_candidates(org, customer, selections) do
    visits = Enum.sum_by(selections, &Map.get(&1, :seats, 1))

    ids = Enum.map(selections, & &1.service_id)

    services =
      from(s in Service, where: s.organization_id == ^org and s.id in ^ids)
      |> Service.with_terms()
      |> Repo.all()
      |> Map.new(fn s ->
        {s.id,
         %{
           allowed:
             not s.active_pass_only and (is_nil(s.payment_modes) or "pass" in s.payment_modes),
           types: Service.allowed_pass_types(s)
         }}
      end)

    for {pass, branch, type} <-
          Repo.all(
            from(p in Pass,
              join: c in Customer,
              on: c.organization_id == p.organization_id and c.id == p.customer_id,
              where:
                p.organization_id == ^org and
                  p.customer_id in subquery(Customers.person_ids(org, customer)) and
                  p.available >= ^visits,
              order_by: p.id,
              select: {p, c.branch_id, fragment("(to_jsonb(?) ->> 'benefit_type_id')::bigint", p)}
            )
          ),
        Enum.all?(selections, fn selection ->
          policy = services[selection.service_id]

          not is_nil(policy) and policy.allowed and (policy.types == [] or type in policy.types) and
            eligible?(pass, branch, Map.put(selection, :customer_id, customer))
        end),
        do: Map.take(pass, [:id, :available, :expires_at])
  end

  defp eligible?(pass, branch, booking) do
    types = (Map.get(booking, :terms) || %{})["pass_type_ids"] || []

    (types == [] or pass.benefit_type_id in types) and
      allowed_branch?(pass, branch, booking.branch_id) and
      Customers.same_person?(pass.organization_id, pass.customer_id, booking.customer_id) and
      pass.service_id in [nil, booking.service_id] and
      (is_nil(pass.expires_at) or DateTime.compare(pass.expires_at, booking.starts_at) == :gt)
  end

  # Manual issues and paid attempts both belong to their original, branch-owned customer card.
  defp allowed_branch?(%{branch_ids: nil}, selling, booking), do: selling == booking
  defp allowed_branch?(%{branch_ids: ids}, _, booking), do: ids == [] or booking in ids

  defp selling_branch(pass) do
    Repo.one!(
      from(c in Customer,
        where: c.organization_id == ^pass.organization_id and c.id == ^pass.customer_id,
        select: c.branch_id
      )
    )
  end

  defp lock_pass(org, id) do
    Access.found(
      Repo.one(
        from(p in Pass,
          where: p.id == ^id and p.organization_id == ^org,
          select_merge: %{
            benefit_type_id: fragment("(to_jsonb(?) ->> 'benefit_type_id')::bigint", p)
          },
          lock: "FOR NO KEY UPDATE"
        )
      )
    )
  end

  defp schedule(visit, booking),
    do: Worker.enqueue(:visit, visit.id, booking.organization_id, scheduled_at: booking.ends_at)

  def covered?(booking_id), do: Repo.exists?(from(v in Visit, where: v.booking_id == ^booking_id))

  def retime_group_visit(booking) do
    case Repo.get_by(Visit, booking_id: booking.id) do
      nil ->
        :ok

      %Visit{status: :reserved} = visit ->
        with {:ok, pass} <- lock_pass(visit.organization_id, visit.pass_id),
             true <- eligible?(pass, selling_branch(pass), booking),
             {:ok, _} <- schedule(visit, booking) do
          :ok
        else
          _ -> {:error, :pass_unavailable}
        end

      _ ->
        {:error, :pass_unavailable}
    end
  end

  def move(original, replacement) do
    case Repo.get_by(Visit, booking_id: original.id) do
      nil ->
        :ok

      %Visit{status: :reserved} = visit ->
        with {:ok, pass} <- lock_pass(visit.organization_id, visit.pass_id),
             true <-
               original.seats == replacement.seats and
                 eligible?(pass, selling_branch(pass), replacement),
             {:ok, visit} <- Repo.update(change(visit, booking_id: replacement.id)),
             {:ok, _} <-
               entry(pass, replacement.id, replacement.actor_id, "move:#{replacement.id}", 0),
             {:ok, _} <- schedule(visit, replacement),
             do: :ok

      _ ->
        {:error, :pass_unavailable}
    end
    |> case do
      false -> {:error, :pass_unavailable}
      result -> result
    end
  end

  def transition(booking, status, initiative, actor) do
    case Repo.get_by(Visit, booking_id: booking.id) do
      nil ->
        :ok

      visit ->
        restore? =
          case status do
            :cancelled ->
              initiative == :studio or Refunds.timely?(booking) or visit.policy["late_restore"]

            :no_show ->
              visit.policy["no_show_restore"]

            _ ->
              false
          end

        apply_visit(visit, booking, if(restore?, do: :restored, else: :spent), actor)
    end
  end

  @doc false
  def correction_state(booking_id) do
    case Repo.get_by(Visit, booking_id: booking_id) do
      nil ->
        nil

      visit ->
        pass = Repo.get!(Pass, visit.pass_id)
        %{visit: visit, available: pass.available}
    end
  end

  @doc false
  def correct(%{visit: %Visit{status: previous} = visit}, booking, target, actor) do
    status =
      case target do
        :no_show -> if(visit.policy["no_show_restore"], do: :restored, else: :spent)
        :completed -> :spent
        :confirmed -> :reserved
      end

    if status == previous do
      :ok
    else
      delta =
        booking.seats *
          (if(status == :restored, do: 1, else: 0) - if(previous == :restored, do: 1, else: 0))

      with {:ok, pass} <- lock_pass(visit.organization_id, visit.pass_id),
           true <- delta >= 0 or allowed_branch?(pass, selling_branch(pass), booking.branch_id),
           true <- (pass.available + delta) in 0..pass.total,
           {:ok, _} <- Repo.update(change(pass, available: pass.available + delta)),
           {:ok, _} <- Repo.update(change(visit, status: status)),
           {:ok, _} <-
             entry(pass, booking.id, actor, "correction:#{booking.revision}:#{booking.id}", delta),
           {:ok, _} <- schedule_restored_visit(visit, booking, status) do
        :ok
      else
        false -> {:error, :pass_unavailable}
        error -> error
      end
    end
  end

  def correct(nil, _, _, _), do: :ok

  defp schedule_restored_visit(visit, booking, :reserved) do
    schedule(visit, booking)
  end

  defp schedule_restored_visit(_, _, _), do: {:ok, nil}

  def consume(visit_id) do
    visit = Repo.get!(Visit, visit_id)

    Payments.transact(visit.organization_id, fn ->
      visit = Repo.get!(Visit, visit_id)
      booking = Repo.get!(Booking, visit.booking_id)

      cond do
        visit.status != :reserved ->
          {:ok, :already_processed}

        DateTime.compare(DateTime.utc_now(), booking.ends_at) == :lt ->
          {:ok, :not_due}

        booking.status in [:confirmed, :completed] ->
          with :ok <- apply_visit(visit, booking, :spent, nil), do: {:ok, :spent}

        true ->
          {:ok, :obsolete}
      end
    end)
  end

  defp apply_visit(%Visit{status: :restored}, _, _, _), do: :ok
  defp apply_visit(%Visit{status: status}, _, status, _), do: :ok

  defp apply_visit(visit, booking, status, actor) do
    delta = if status == :restored, do: booking.seats, else: 0

    with {:ok, pass} <- lock_pass(visit.organization_id, visit.pass_id),
         true <- pass.available + delta <= pass.total,
         {:ok, _} <- Repo.update(change(pass, available: pass.available + delta)),
         {:ok, _} <- Repo.update(change(visit, status: status)),
         {:ok, _} <-
           entry(pass, booking.id, actor, "#{status}:#{booking.revision}:#{booking.id}", delta) do
      :ok
    else
      false -> {:error, :pass_unavailable}
      error -> error
    end
  end

  defp entry(pass, booking, actor, operation, delta) do
    Repo.insert(%PassEntry{
      organization_id: pass.organization_id,
      pass_id: pass.id,
      booking_id: booking,
      actor_id: actor,
      operation: operation,
      delta: delta
    })
  end

  def reservation(actor, org, booking_id) do
    Access.run(actor, org, :finance, fn member ->
      with {:ok, _} <- Journal.note_target(member, booking_id),
           do: Access.found(Repo.get_by(Visit, booking_id: booking_id))
    end)
  end
end
