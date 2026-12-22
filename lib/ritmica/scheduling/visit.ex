defmodule Ritmica.Scheduling.Visit do
  @moduledoc "Staff projection and revision-checked visit commands."
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, Repo}
  alias Ritmica.Scheduling.Directory.Performer
  alias Ritmica.Scheduling.Directory.Customer
  alias Ritmica.Command
  alias Ritmica.Scheduling.{Booking, Event}

  def get(actor, org, id) when is_integer(id) do
    Access.run(actor, org, :journal, fn member ->
      with {:ok, visit} <- card(member, id),
           do: {:ok, %{visit | customer: Map.delete(visit.customer, :link_branch)}}
    end)
  end

  def get(_, _, _), do: {:error, :not_found}

  def journal_card(member, blocks, id, details) do
    with {:ok, visit} <- card(member, id) do
      client =
        if Ritmica.Permissions.available?(member, :customers), do: visit.customer.link_branch

      visit = %{visit | customer: Map.delete(visit.customer, :link_branch)}

      finance =
        details && member.role in [:owner, :admin] &&
          Ritmica.Permissions.available?(member, :finance)

      data = if finance, do: Ritmica.Payments.journal_finance(member, blocks, id)
      visit = if finance, do: visit, else: %{visit | price_minor: nil, discount: nil}
      {:ok, Map.merge(visit, %{client_branch: client, finance: data})}
    end
  end

  defp card(member, id) do
    with {booking, customer, performer, room} <- Repo.one(card_query(member, id)),
         {:ok, branch} <- Access.branch(member, booking.branch_id) do
      customer =
        if Access.contacts?(member), do: customer, else: Map.drop(customer, [:phone, :email])

      with {:ok, starts_at} <- DateTime.shift_zone(booking.starts_at, branch.time_zone),
           {:ok, ends_at} <- DateTime.shift_zone(booking.ends_at, branch.time_zone) do
        {:ok,
         %{
           id: booking.id,
           branch_id: branch.id,
           timezone: branch.time_zone,
           starts_at: starts_at,
           ends_at: ends_at,
           service: booking.terms["service_name"],
           service_id: booking.service_id,
           price_minor: booking.price_minor,
           discount: booking.terms["discount"],
           currency: booking.currency,
           session_id: booking.session_id,
           space_id: booking.space_id,
           room: room,
           buffer_before_minutes: booking.terms["buffer_before_minutes"] || 0,
           performer: performer,
           customer: customer,
           comment: booking.comment,
           editor_fields: booking.editor_fields,
           duration_minutes: DateTime.diff(booking.ends_at, booking.starts_at, :minute),
           buffer_after_minutes: booking.terms["buffer_after_minutes"] || 0,
           status: booking.status,
           payment_hold: booking.payment_hold,
           attendance: attendance(booking),
           attendance_actor_id: booking.attendance_actor_id,
           attendance_changed_at: booking.attendance_changed_at,
           revision: booking.revision,
           rescheduled_from_id: booking.rescheduled_from_id,
           rescheduled_to_id: successor(member, booking.id),
           can_edit_comment: editable?(booking)
         }}
      end
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  def change_comment(actor, org, id, revision, key, comment)
      when is_integer(id) and is_integer(revision) do
    comment = if comment == "", do: nil, else: comment

    if is_nil(comment) or valid_comment?(comment) do
      mutate(actor, org, id, revision, key, :comment_changed, comment, fn booking ->
        change(booking, comment: comment)
      end)
    else
      {:error, {:invalid_field, :comment}}
    end
  end

  def change_comment(_, _, _, _, _, _), do: {:error, :invalid_input}

  @doc "Restores a visit comment only while the saved revision is still current."
  def undo_comment(actor, org, id, revision, key, previous_comment)
      when is_integer(actor) and is_integer(org) and is_integer(id) and is_integer(revision) do
    comment = if previous_comment == "", do: nil, else: previous_comment

    if is_nil(comment) or valid_comment?(comment) do
      Ritmica.OrganizationStorage.run(org, fn ->
        with {:ok, %{"revision" => next_revision} = result} <-
               mutate(actor, org, id, revision, key, :comment_undone, comment, fn booking ->
                 change(booking, comment: comment)
               end),
             true <- next_revision == revision + 1,
             {:ok, _} <- Audit.record(actor, org, "visit.comment_undo", id) do
          {:ok, result}
        else
          false -> {:error, :undo_unavailable}
          error -> error
        end
      end)
    else
      {:error, {:invalid_field, :comment}}
    end
  end

  def undo_comment(_, _, _, _, _, _), do: {:error, :invalid_input}

  def mark_attendance(actor, org, id, revision, key, attendance)
      when is_integer(id) and is_integer(revision) and
             attendance in [:waiting, :acknowledged, :arrived] do
    mutate(actor, org, id, revision, key, :attendance_changed, attendance, fn booking ->
      now = DateTime.utc_now()

      with {:ok, branch} <-
             Access.found(Ritmica.Organizations.Directory.branch(booking.branch_id)),
           {:ok, local_now} <- DateTime.shift_zone(now, branch.time_zone),
           {:ok, local_start} <- DateTime.shift_zone(booking.starts_at, branch.time_zone),
           true <- DateTime.compare(now, booking.ends_at) == :lt,
           true <-
             attendance != :arrived or
               DateTime.to_date(local_now) == DateTime.to_date(local_start) do
        if attendance == booking.attendance do
          change(booking)
        else
          change(booking,
            attendance: attendance,
            attendance_actor_id: actor,
            attendance_changed_at: now
          )
        end
      else
        _ -> {:error, :command_unavailable}
      end
    end)
  end

  def mark_attendance(_, _, _, _, _, _), do: {:error, :invalid_input}

  defdelegate topic(org, id), to: Ritmica.Scheduling.JournalSync, as: :visit_topic

  defp mutate(actor, org, id, revision, key, operation, value, changes) do
    permission = if operation == :attendance_changed, do: :attendance, else: :visit_comment

    result =
      Access.run(actor, org, permission, fn member ->
        query = from(b in Ritmica.VisitFacts.scoped_bookings(member), where: b.id == ^id)

        with {:ok, booking} <-
               Access.found(Repo.one(from(b in query, lock: fragment("FOR UPDATE OF ?", b)))) do
          case Command.run(
                 org,
                 Atom.to_string(operation),
                 key,
                 {actor, id, revision, value},
                 fn -> apply_change(booking, actor, revision, operation, changes) end,
                 &{:ok, &1}
               ) do
            {:ok, [result]} -> {:ok, result}
            error -> error
          end
        end
      end)

    case result do
      {:ok, %{"revision" => current}} when current > revision ->
        Phoenix.PubSub.broadcast(Ritmica.PubSub, topic(org, id), :visit_changed)

      _ ->
        :ok
    end

    result
  end

  defp apply_change(booking, actor, revision, operation, changes) do
    cond do
      booking.revision != revision ->
        {:error, {:stale, result(booking)}}

      not editable?(booking) ->
        {:error, :command_unavailable}

      true ->
        case changes.(booking) do
          %Ecto.Changeset{changes: changes} when map_size(changes) == 0 ->
            {:ok, [result(booking)]}

          %Ecto.Changeset{} = changeset ->
            with {:ok, updated} <- Repo.update(changeset, log: false),
                 {:ok, _} <-
                   Event.record_edit(
                     updated,
                     actor,
                     operation,
                     edit_details(operation, booking, updated)
                   ) do
              if operation == :attendance_changed,
                do: Ritmica.Scheduling.JournalChanges.notify([updated], :status)

              {:ok, [result(updated)]}
            end

          error ->
            error
        end
    end
  end

  defp edit_details(operation, previous, current)
       when operation in [:comment_changed, :comment_undone] do
    %{"previous" => previous.comment, "current" => current.comment}
  end

  defp edit_details(:attendance_changed, previous, current) do
    %{
      "previous" => Atom.to_string(previous.attendance),
      "current" => Atom.to_string(current.attendance)
    }
  end

  defp card_query(member, id) do
    clients =
      from(c in Ritmica.Customers.scoped_customers(member),
        select: %{id: c.id, branch_id: c.branch_id}
      )

    from([b, s] in Ritmica.VisitFacts.scoped_bookings(member),
      left_join: link in subquery(clients),
      on: link.id == b.customer_id,
      left_join: space in Ritmica.Scheduling.Directory.Space,
      on:
        space.organization_id == b.organization_id and
          space.id == coalesce(b.space_id, s.space_id),
      join: c in Customer,
      on: c.id == b.customer_id and c.organization_id == b.organization_id,
      join: p in Performer,
      on: p.id == coalesce(s.performer_id, b.performer_id),
      where: b.id == ^id,
      select:
        {b,
         %{
           link_branch: link.branch_id,
           id: c.id,
           name: c.name,
           phone: c.phone,
           email: c.contact_email
         }, %{id: p.id, name: p.name, thumbnail_data: p.thumbnail_data}, space.name}
    )
  end

  defp successor(member, id) do
    Repo.one(
      from(b in Ritmica.VisitFacts.scoped_bookings(member),
        where: b.rescheduled_from_id == ^id,
        order_by: [desc: b.id],
        limit: 1,
        select: b.id
      )
    )
  end

  defp editable?(booking), do: booking.status == :confirmed and not booking.payment_hold

  defp attendance(%Booking{status: :confirmed, payment_hold: true}), do: :payment_hold
  defp attendance(%Booking{status: :confirmed, attendance: attendance}), do: attendance
  defp attendance(%Booking{status: :completed}), do: :arrived
  defp attendance(%Booking{status: status}), do: status

  defp result(booking) do
    %{
      "id" => booking.id,
      "revision" => booking.revision,
      "status" => Atom.to_string(booking.status),
      "attendance" => Atom.to_string(attendance(booking))
    }
  end

  defp valid_comment?(comment) when is_binary(comment),
    do:
      String.valid?(comment) and not String.contains?(comment, <<0>>) and
        String.length(comment) <= 5_000

  defp valid_comment?(_), do: false
end
