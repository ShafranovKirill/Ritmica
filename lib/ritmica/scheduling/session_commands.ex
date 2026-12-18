defmodule Ritmica.Scheduling.SessionCommands do
  @moduledoc false
  alias Ritmica.{Access, Bookings, Customers, ShiftCancellations}
  alias Ritmica.Scheduling.{Groups, Visit}

  def save_with_customer(a, %{} = picked, service, spec, payment) do
    Ritmica.Customers.with_selection(a.actor, a.org.id, a.branch.id, picked, fn customer ->
      save_with_customer(a, customer, service, spec, payment)
    end)
  end

  def save_with_customer(a, {:new, draft}, service, spec, payment) do
    lock = if is_tuple(payment), do: "FOR NO KEY UPDATE", else: "FOR SHARE"

    Access.run_locked(a.actor, a.org.id, :edit_schedule, lock, fn _ ->
      with {:ok, customer} <-
             Ritmica.Customers.create_for_entry(a.actor, a.org.id, a.branch.id, draft, a.key) do
        save_with_customer(a, customer.id, service, spec, payment)
      end
    end)
  end

  def save_with_customer(a, customer, service, spec, payment) do
    Groups.create_work_schedule_entry(
      a.actor,
      a.org.id,
      a.branch.id,
      service,
      spec,
      customer,
      payment,
      a.key
    )
  end

  def save_schedule_with_customers(a, service, attrs) do
    resolve_selected(a, a.customers, [], fn ids ->
      save_drafts(a, service, %{attrs | customers: ids})
    end)
  end

  defp resolve_selected(_, [], ids, fun), do: fun.(Enum.reverse(ids))

  defp resolve_selected(a, [picked | rest], ids, fun) do
    Customers.with_selection(a.actor, a.org.id, a.branch.id, picked, fn id ->
      resolve_selected(a, rest, [id | ids], fun)
    end)
  end

  defp save_drafts(%{new_customers: [], new_customer: nil} = a, service, attrs),
    do: save_schedule(a, service, attrs)

  defp save_drafts(a, service, attrs) do
    if Ritmica.Permissions.available?(a.org, :create_customer) do
      drafts = a.new_customers ++ List.wrap(a.new_customer)

      Groups.with_new_customers(attrs, fn -> create_customers(a, drafts) end, fn complete ->
        save_schedule(a, service, complete)
      end)
    else
      {:error, :forbidden}
    end
  end

  defp create_customers(a, drafts) do
    drafts
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {draft, index}, {:ok, ids} ->
      case Customers.create_for_entry(
             a.actor,
             a.org.id,
             a.branch.id,
             draft,
             "#{a.key}-#{index}"
           ) do
        {:ok, customer} -> {:cont, {:ok, [customer.id | ids]}}
        error -> {:halt, error}
      end
    end)
  end

  defp save_schedule(%{action: "edit", source: source} = a, service, attrs),
    do:
      Groups.edit(
        a.actor,
        a.org.id,
        a.branch.id,
        source.series.id,
        service,
        attrs,
        a.source_revision,
        a.key
      )

  defp save_schedule(a, service, attrs),
    do: Groups.create(a.actor, a.org.id, a.branch.id, service, attrs, a.key)

  def book_participant(actor, org, kind, key, request, input) do
    lock = if match?({:selected, _}, input), do: "FOR SHARE", else: "FOR NO KEY UPDATE"

    run(actor, org, kind, lock, fn _ ->
      Customers.with_entry_customer(actor, org, request.branch_id, input, key, fn id ->
        Bookings.book(actor, org, key, id, [request])
      end)
    end)
  end

  def cancel_participant(actor, org, kind, id, rev, reason),
    do:
      run(actor, org, kind, "FOR SHARE", fn _ ->
        Bookings.staff_transition(
          actor,
          org,
          "class:cancel:#{actor}:#{id}:#{rev}",
          id,
          rev,
          :cancelled,
          reason,
          :studio
        )
      end)

  def participant_attendance(actor, org, kind, id, rev, attendance),
    do:
      run(actor, org, kind, "FOR SHARE", fn _ ->
        Visit.mark_attendance(
          actor,
          org,
          id,
          rev,
          "class:#{actor}:#{id}:#{rev}:#{attendance}",
          attendance
        )
      end)

  def preview_cancellation(actor, org, kind, id, reason),
    do:
      run(actor, org, kind, "FOR NO KEY UPDATE", fn _ ->
        ShiftCancellations.preview_session(actor, org, id, reason)
      end)

  def confirm_cancellation(actor, org, kind, id, digest, proof),
    do:
      run(actor, org, kind, "FOR NO KEY UPDATE", fn _ ->
        ShiftCancellations.confirm(actor, org, id, digest, proof)
      end)

  defp run(actor, org, :personal, lock, fun),
    do: Access.run_locked(actor, org, :journal, lock, fun)

  defp run(actor, org, _, lock, fun),
    do: Access.run_in_block(actor, org, :member, :group_classes, fun, lock)
end
