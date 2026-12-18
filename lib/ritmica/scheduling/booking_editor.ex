defmodule Ritmica.Scheduling.BookingEditor do
  @moduledoc "Staff commands for the individual booking editor."
  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]
  alias Ritmica.{Access, Bookings, Repo}

  alias Ritmica.Command

  alias Ritmica.Scheduling.{
    Booking,
    BookingScope,
    BookingTransition,
    Event,
    Reschedule,
    Visit
  }

  alias Ritmica.Notifications.DeliveryIntent

  @field_keys ~w(categories color visitor_name confirmation email_reminder_hours other_reminder_hours)
  @schedule_keys [:duration_minutes, :buffer_after_minutes]
  @attendance [:waiting, :acknowledged, :arrived, :no_show]

  def categories(actor, org) do
    Access.run(actor, org, :journal, fn _ ->
      {:ok,
       Repo.all(
         from(c in "booking_categories",
           where: c.organization_id == ^org,
           order_by: c.name,
           select: c.name
         )
       )}
    end)
  end

  def create_category(actor, org, name) when is_binary(name) do
    name = String.trim(name)

    Access.run(actor, org, :book, fn member ->
      cond do
        Ritmica.Permissions.own_only?(member) ->
          {:error, :forbidden}

        valid_name?(name, 100) ->
          Repo.insert_all("booking_categories", [%{organization_id: org, name: name}],
            on_conflict: :nothing
          )

          {:ok, name}

        true ->
          {:error, {:invalid_field, :category}}
      end
    end)
  end

  def create_category(_, _, _), do: {:error, {:invalid_field, :category}}

  @doc false
  def options(base, attrs) do
    options = Map.take(attrs, [:duration_minutes, :buffer_after_minutes, :editor_fields])

    options =
      if Map.has_key?(base, :service_id) do
        options |> Map.merge(Map.take(attrs, [:space_id])) |> Map.put(:admin_space_required, true)
      else
        options
      end

    with true <- map_size(options) == 0 or Map.has_key?(base, :service_id),
         true <-
           not Map.has_key?(attrs, :duration_minutes) or
             duration?(attrs[:duration_minutes]),
         true <-
           not Map.has_key?(attrs, :buffer_after_minutes) or
             minutes?(attrs[:buffer_after_minutes], 0..60),
         true <- fields_valid?(Map.get(attrs, :editor_fields, %{})) do
      {:ok, options}
    else
      _ -> {:error, :invalid_selection}
    end
  end

  def create(actor, org, key, customer_id, requests) when is_list(requests) and requests != [] do
    Access.run_locked(actor, org, :book, "FOR SHARE", fn member ->
      Command.run(
        org,
        "editor_create",
        key,
        {actor, customer_id, requests},
        fn ->
          with :ok <- validate_requests(org, requests),
               {:ok, ids} <- Bookings.book(actor, org, subkey(key, :book), customer_id, requests),
               :ok <- set_attendances(actor, org, key, ids, requests),
               do: {:ok, ids}
        end,
        &BookingScope.replay(member, org, &1)
      )
    end)
  end

  def create(_, _, _, _, _), do: {:error, :invalid_requests}

  def update(actor, org, key, id, revision, customer_id, request)
      when is_integer(id) and is_integer(revision) and is_integer(customer_id) and is_map(request) do
    Access.run_locked(actor, org, :journal, "FOR SHARE", fn member ->
      Command.run(
        org,
        "editor_update",
        key,
        {actor, id, revision, customer_id, request},
        fn ->
          with {:ok, original} <- BookingScope.lock_booking(member, org, id),
               request = keep_legacy_interval(request, original),
               :ok <- validate_requests(org, [request]),
               :ok <- BookingScope.check_revision(original, revision),
               :ok <- BookingTransition.confirm_active(original),
               true <- is_nil(original.session_id),
               :ok <- authorize_details(actor, org, original, request),
               {:ok, booking} <- update_slot(actor, org, key, original, customer_id, request),
               {:ok, booking} <- update_fields(actor, org, key, booking, request),
               :ok <- set_attendance(actor, org, key, booking, request) do
            {:ok, [booking.id]}
          else
            false -> {:error, :invalid_selection}
            error -> error
          end
        end,
        &BookingScope.replay(member, org, &1)
      )
    end)
  end

  def update(_, _, _, _, _, _, _), do: {:error, :invalid_input}

  # Service durations and buffers can predate the editor's five-minute increments.
  defp keep_legacy_interval(%{service_id: id} = request, %{service_id: id} = booking) do
    Enum.reduce(
      [duration_minutes: &duration?/1, buffer_after_minutes: &minutes?(&1, 0..60)],
      request,
      fn {key, valid?}, attrs ->
        value = attrs[key]

        if is_integer(value) and value == booking.terms[to_string(key)] and
             not valid?.(value), do: Map.delete(attrs, key), else: attrs
      end
    )
  end

  defp keep_legacy_interval(request, _), do: request

  defp authorize_details(actor, org, original, request) do
    if Map.get(request, :editor_fields, original.editor_fields) != original.editor_fields or
         Map.get(request, :comment, original.comment) != original.comment do
      with {:ok, _} <- Access.authorize(actor, org, :visit_comment), do: :ok
    else
      :ok
    end
  end

  defp update_slot(actor, org, key, booking, customer_id, request) do
    changed =
      booking.customer_id != customer_id or booking.performer_id != request.performer_id or
        booking.branch_id != request.branch_id or booking.service_id != request.service_id or
        DateTime.compare(booking.starts_at, request.starts_at) != :eq or
        Enum.any?(@schedule_keys, fn k ->
          Map.has_key?(request, k) and request[k] != booking.terms[to_string(k)]
        end)

    if changed do
      with {:ok, [id]} <-
             Reschedule.staff_edit(
               actor,
               org,
               subkey(key, :move),
               booking.id,
               booking.revision,
               request,
               customer_id
             ),
           do: {:ok, Repo.get!(Booking, id)}
    else
      update_space(actor, booking, request)
    end
  end

  defp update_space(actor, booking, %{space_id: id})
       when is_integer(id) and id != booking.space_id do
    row = %{
      branch_id: booking.branch_id,
      service_id: booking.service_id,
      space_id: id,
      starts_at: booking.starts_at,
      ends_at: booking.ends_at,
      seats: booking.seats,
      buffer_before_minutes: booking.terms["buffer_before_minutes"] || 0,
      buffer_after_minutes: booking.terms["buffer_after_minutes"] || 0
    }

    with {:ok, _} <- Access.authorize(actor, booking.organization_id, :reschedule),
         {:ok, _} <-
           Ritmica.Spaces.Availability.check(booking.organization_id, [row],
             lock: true,
             exclude_bookings: [booking.id]
           ),
         {:ok, updated} <-
           Repo.update(change(booking, space_id: id, revision: booking.revision + 1)),
         {:ok, _} <-
           Event.record_edit(updated, actor, :details_changed, %{
             "previous" => %{"space_id" => booking.space_id},
             "current" => %{"space_id" => id}
           }),
         :ok <-
           Ritmica.Scheduling.Projection.invalidate_spans([
             Repo.get!(Ritmica.Scheduling.Occupancy, booking.occupancy_id)
           ]) do
      {:ok, updated}
    end
  end

  defp update_space(_actor, booking, _request), do: {:ok, booking}

  defp update_fields(actor, org, key, booking, request) do
    comment = Map.get(request, :comment, booking.comment)
    fields = Map.get(request, :editor_fields, booking.editor_fields)

    with :ok <- change_comment(actor, org, key, booking, comment) do
      current = Repo.get!(Booking, booking.id)

      if fields == current.editor_fields do
        {:ok, current}
      else
        with {:ok, updated} <-
               Repo.update(change(current, editor_fields: fields, revision: current.revision + 1),
                 log: false
               ),
             {:ok, _} <-
               Event.record_edit(updated, actor, :details_changed, %{
                 "previous" => current.editor_fields,
                 "current" => fields
               }),
             :ok <- DeliveryIntent.refresh_reminders(current, updated),
             do: {:ok, updated}
      end
    end
  end

  defp change_comment(_, _, _, %{comment: c}, c), do: :ok

  defp change_comment(actor, org, key, b, comment) do
    with {:ok, _} <-
           Visit.change_comment(actor, org, b.id, b.revision, subkey(key, :comment), comment),
         do: :ok
  end

  defp set_attendances(actor, org, key, ids, requests) do
    Enum.zip(ids, requests)
    |> Enum.reduce_while(:ok, fn {id, request}, :ok ->
      case set_attendance(actor, org, key, Repo.get!(Booking, id), request) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp set_attendance(actor, org, key, booking, request) do
    status = Map.get(request, :attendance, booking.attendance)
    key = subkey(key, {:attendance, booking.id})

    cond do
      status == booking.attendance ->
        :ok

      status == :no_show ->
        with {:ok, _} <-
               Bookings.staff_transition(
                 actor,
                 org,
                 key,
                 booking.id,
                 booking.revision,
                 :no_show,
                 Map.get(request, :reason, "Неявка"),
                 :studio
               ),
             do: :ok

      true ->
        with {:ok, _} <-
               Visit.mark_attendance(actor, org, booking.id, booking.revision, key, status),
             do: :ok
    end
  end

  defp validate_requests(org, requests) do
    valid =
      Enum.all?(requests, fn r ->
        match?(
          %{performer_id: p, service_id: s, branch_id: b, starts_at: %DateTime{}}
          when is_integer(p) and is_integer(s) and is_integer(b),
          r
        ) and
          match?({:ok, _}, options(r, r)) and Map.get(r, :attendance, :waiting) in @attendance
      end)

    if valid do
      names =
        requests
        |> Enum.flat_map(&(get_in(&1, [:editor_fields, "categories"]) || []))
        |> Enum.uniq()

      if names == [] or
           Repo.aggregate(
             from(c in "booking_categories",
               where: c.organization_id == ^org and c.name in ^names
             ),
             :count
           ) == length(names), do: :ok, else: {:error, {:invalid_field, :category}}
    else
      {:error, :invalid_selection}
    end
  end

  defp duration?(n), do: is_integer(n) and n in 1..1440
  defp minutes?(n, range), do: is_integer(n) and n in range and rem(n, 5) == 0

  defp valid_name?(s, max),
    do:
      is_binary(s) and String.valid?(s) and String.trim(s) != "" and String.length(s) <= max and
        not String.contains?(s, <<0>>)

  defp fields_valid?(f) when is_map(f) do
    Enum.all?(Map.keys(f), &(&1 in @field_keys)) and
      (f["color"] in [nil, "", "default"] or
         (is_binary(f["color"]) and Regex.match?(~r/\A#[0-9a-fA-F]{6}\z/, f["color"]))) and
      (f["visitor_name"] in [nil, ""] or valid_name?(f["visitor_name"], 160)) and
      f["confirmation"] in [nil, true, false] and
      Enum.all?(~w(email_reminder_hours other_reminder_hours), fn k ->
        is_nil(f[k]) or (is_integer(f[k]) and f[k] in 0..720)
      end) and
      is_list(Map.get(f, "categories", [])) and
      Enum.all?(Map.get(f, "categories", []), &valid_name?(&1, 100))
  end

  defp fields_valid?(_), do: false

  defp subkey(key, action),
    do:
      :crypto.hash(:sha256, :erlang.term_to_binary({key, action})) |> Base.encode16(case: :lower)
end
