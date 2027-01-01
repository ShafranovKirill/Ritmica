defmodule Ritmica.Scheduling.BookingAllocation do
  @moduledoc false

  import Ecto.Query
  import Ritmica.Scheduling.BookingScope, only: [identity: 1]

  alias Ritmica.{Passes, Payments, Repo}

  alias Ritmica.Scheduling.{
    Booking,
    Calendar,
    Event,
    Occupancy,
    Offers,
    PersonalSlots,
    Projection,
    Session
  }

  alias Ritmica.Scheduling.OfferQuote

  def create_all(scope, customer_id, requests, context, original_id, old_spans, funding \\ :none) do
    lock_spaces(scope, requests)

    results =
      Enum.map(requests, fn request ->
        {request, create(scope, customer_id, request, context, original_id)}
      end)

    conflicts =
      for {request, {:error, :unavailable}} <- results,
          do: Map.drop(request, [:comment, :offer_token, :editor_fields, :admin_space_required])

    failure =
      Enum.find_value(results, fn
        {_, {:error, reason}} when reason != :unavailable -> {:error, reason}
        _ -> nil
      end)

    cond do
      failure ->
        failure

      conflicts != [] ->
        {:error, {:unavailable, Enum.uniq(conflicts)}}

      true ->
        {bookings, spans} =
          Enum.unzip(for {_, {:ok, booking, span}} <- results, do: {booking, span})

        Ritmica.Visits.Relations.rows(
          bookings,
          :created_visits,
          {:customer, customer_id},
          :booking
        )

        if Ritmica.RelationRead.enabled?(:v) do
          sessions = Enum.group_by(bookings, & &1.session_id, & &1.id) |> Map.delete(nil)

          Ritmica.Visits.Relations.dependencies(
            :session_participants,
            Enum.map(Map.keys(sessions), &{:session, &1}),
            :booking,
            &Map.fetch!(sessions, &1)
          )
        end

        with {:ok, held} <- fund(bookings, funding, scope, original_id),
             :ok <- record_created(bookings, held, original_id),
             :ok <- Projection.invalidate_spans(spans ++ old_spans) do
          {:ok, Enum.map(bookings, & &1.id)}
        end
    end
  end

  defp lock_spaces(%Ritmica.Access{organization_id: org}, requests) do
    branches =
      requests
      |> Enum.filter(& &1[:admin_space_required])
      |> Enum.map(& &1.branch_id)
      |> Enum.uniq()

    if branches != [] do
      Repo.all(
        from(space in Ritmica.Spaces.query(org, branches),
          order_by: space.id,
          lock: "FOR NO KEY UPDATE",
          select: space.id
        )
      )
    end
  end

  defp lock_spaces(_, _), do: :ok

  defp create(scope, customer_id, request, context, original_id) do
    service_id =
      request[:service_id] ||
        get_in(context, [:sessions, request[:session_id], Access.key(:service_id)])

    branch = Ritmica.Catalog.booking_policy(context.branches[request.branch_id], service_id, true)

    with {:ok, quoted} <-
           OfferQuote.validate(context[:booking_form], request, context[:classic] == true),
         {:ok, local} <-
           Ritmica.Customers.booking_link(branch.organization_id, customer_id, branch.id),
         customer_id = local.id,
         {:ok, terms} <-
           allocate(scope, branch, request, customer_id, Map.put(context, :quoted, quoted)),
         {:ok, terms} <- assign_space(branch, request, terms),
         {:ok, booking} <-
           insert_booking(
             scope,
             branch,
             request,
             customer_id,
             original_id,
             terms,
             context
           ),
         {:ok, _} <- Ritmica.Analytics.Conversions.capture(booking, context[:attribution]) do
      {:ok, booking, terms.occupancy}
    end
  end

  defp assign_space(_branch, _request, %{session_id: id} = terms) when is_integer(id),
    do: {:ok, terms}

  defp assign_space(branch, %{admin_space_required: true} = request, terms) do
    row =
      terms
      |> Map.take([:starts_at, :ends_at, :buffer_before_minutes, :buffer_after_minutes])
      |> Map.merge(Map.take(request, [:space_id, :service_id, :seats]))
      |> Map.put(:branch_id, branch.id)

    with {:ok, [row]} <-
           Ritmica.Spaces.check(branch.organization_id, [row], lock: true) do
      {:ok, Map.put(terms, :space_id, row.space_id)}
    end
  end

  defp assign_space(_branch, _request, terms), do: {:ok, terms}

  @doc false
  def reserve_series_slot(%Ritmica.Access{} = member, branch, %{service_id: _} = request, context) do
    with {:ok, terms} <-
           allocate(
             member,
             Ritmica.Catalog.booking_policy(branch, request.service_id, true),
             request,
             nil,
             Map.put(context, :quoted, nil)
           ) do
      assign_space(branch, request, terms)
    end
  end

  defp allocate(scope, branch, %{session_id: id} = request, customer_id, context) do
    with %Session{branch_id: branch_id, cancelled_at: nil, attendance_closed_at: nil} = session
         when branch_id == branch.id <-
           context.sessions[id],
         true <- match?(%Ritmica.Access{}, scope) or session.public_booking_mode == :online,
         [offer] <-
           Offers.for_service(branch, session.service_id, session.performer_id, scope, true),
         true <- Calendar.in_booking_window?(session.starts_at, branch, context.now),
         false <- Ritmica.ShiftCancellations.Closing.session_closing?(session.id),
         true <- seat_available?(session, customer_id, Map.get(request, :seats, 1)),
         :ok <- verify_group_terms(context.quoted, offer, session, branch) do
      {:ok,
       %{
         offer: offer,
         starts_at: session.starts_at,
         ends_at: session.ends_at,
         session_id: session.id,
         duration_minutes: DateTime.diff(session.ends_at, session.starts_at, :minute),
         buffer_before_minutes: session.buffer_before_minutes,
         buffer_after_minutes: session.buffer_after_minutes,
         performer_id: nil,
         occupancy_id: nil,
         occupancy: Occupancy.unchanged(session.occupancy_id)
       }}
    else
      {:error, :offer_changed} = error -> error
      _ -> {:error, :unavailable}
    end
  end

  defp allocate(scope, branch, request, customer_id, context) do
    if Calendar.in_booking_window?(request.starts_at, branch, context.now) do
      offer_scope = if context[:classic], do: :classic, else: scope

      offers =
        Offers.for_service(branch, request.service_id, request.performer_id, offer_scope, true)

      offers =
        Enum.reject(offers, fn offer ->
          offer.service_type == "group" or
            (offer.unified and
               Enum.any?([:duration_minutes, :buffer_after_minutes], fn key ->
                 Map.has_key?(request, key) and request[key] != offer[key]
               end))
        end)

      ids = context.performers[request]

      case personal_slot(scope, branch, request, context, offers, ids, customer_id) do
        {:ok, _} = success -> success
        {:error, :offer_changed} = error -> error
        {:error, {:space, _}} = error -> error
        _ -> regular_slot(scope, branch, request, context, offers, ids)
      end
    else
      {:error, :unavailable}
    end
  end

  defp regular_slot(scope, branch, request, context, [offer] = offers, ids)
       when not is_nil(context.quoted) do
    if OfferQuote.matches?(context.quoted, offer, branch),
      do: reserve_individual(scope, branch, request, context, offers, ids),
      else: {:error, :offer_changed}
  end

  defp regular_slot(scope, branch, request, context, offers, ids),
    do: reserve_individual(scope, branch, request, context, offers, ids)

  defp personal_slot(scope, branch, request, context, offers, ids, customer_id)
       when is_integer(customer_id) do
    Enum.reduce_while(offers, {:error, :unavailable}, fn offer, unavailable ->
      key =
        PersonalSlots.slot_key(branch.id, offer.performer_id, offer.service_id, request.starts_at)

      with true <- offer.performer_id in ids,
           %Session{} = session <- context.personal_slots[key] do
        requested_terms =
          request
          |> Map.take([:duration_minutes, :buffer_after_minutes])
          |> Enum.all?(fn {key, value} ->
            value == Map.fetch!(PersonalSlots.terms(offer, session), key)
          end)

        result =
          cond do
            not requested_terms ->
              {:error, :unavailable}

            is_integer(request[:space_id]) and request.space_id != session.space_id ->
              {:error, {:space, "Персональное занятие проходит в другом пространстве"}}

            true ->
              allocate(scope, branch, %{session_id: session.id}, customer_id, context)
          end

        case result do
          {:error, :unavailable} -> {:cont, unavailable}
          result -> {:halt, result}
        end
      else
        _ -> {:cont, unavailable}
      end
    end)
  end

  defp personal_slot(_, _, _, _, _, _, _), do: {:error, :unavailable}

  defp reserve_individual(scope, branch, request, context, offers, ids) do
    Enum.reduce_while(offers, {:error, :unavailable}, fn offer, unavailable ->
      offer = Map.merge(offer, Map.take(request, [:duration_minutes, :buffer_after_minutes]))
      ends_at = DateTime.add(request.starts_at, offer.duration_minutes, :minute)
      span = Calendar.occupied_span(request.starts_at, ends_at, offer)

      rules = Ritmica.Scheduling.Window.overlapping(branch, [offer.performer_id], span)

      with true <-
             offer.performer_id in ids and
               Ritmica.Scheduling.OnlineHours.allowed_start?(
                 branch,
                 offer.performer_id,
                 offer.service_id,
                 request.starts_at,
                 context.now,
                 rules,
                 match?(%Ritmica.Access{}, scope)
               ) and
               Ritmica.Scheduling.Window.permits?(
                 branch,
                 rules,
                 offer.service_id,
                 request.starts_at,
                 span
               ) and Ritmica.Scheduling.SeriesCommands.fits?(branch, offer.performer_id, span),
           {:ok, occupancy} <- Occupancy.reserve(branch, offer.performer_id, span) do
        {:halt,
         {:ok,
          %{
            offer: offer,
            starts_at: request.starts_at,
            ends_at: ends_at,
            session_id: nil,
            duration_minutes: offer.duration_minutes,
            buffer_before_minutes: offer.buffer_before_minutes,
            buffer_after_minutes: offer.buffer_after_minutes,
            performer_id: offer.performer_id,
            occupancy_id: occupancy.id,
            occupancy: occupancy
          }}}
      else
        _ -> {:cont, unavailable}
      end
    end)
  end

  defp verify_group_terms(nil, _, _, _), do: :ok

  defp verify_group_terms(quote, offer, session, branch) do
    terms =
      offer
      |> Map.merge(Map.take(session, [:buffer_before_minutes, :buffer_after_minutes]))
      |> Map.put(:duration_minutes, DateTime.diff(session.ends_at, session.starts_at, :minute))

    # Older quotes have no session binding and keep their original terms until expiry.
    terms =
      if Map.has_key?(quote, :personal_session_id),
        do: Map.put(terms, :personal_session_id, session.id),
        else: terms

    if OfferQuote.matches?(quote, terms, branch), do: :ok, else: {:error, :offer_changed}
  end

  def seat_available?(session, customer_id, seats \\ 1) do
    query =
      from(b in Booking,
        where: b.session_id == ^session.id and b.status in [:confirmed, :completed]
      )

    {taken, duplicate} =
      Repo.one(
        from(b in query,
          select: {coalesce(sum(b.seats), 0), filter(count(b.id), b.customer_id == ^customer_id)}
        )
      )

    taken + seats <= session.capacity and duplicate == 0
  end

  defp insert_booking(scope, branch, request, customer_id, original_id, terms, context) do
    service = Ritmica.Catalog.booking_terms!(terms.offer.service_id)

    with :ok <- validate_trial(request, service) do
      insert_visit(scope, branch, request, customer_id, original_id, terms, context, service)
    end
  end

  defp validate_trial(%{trial_price_minor: price}, %{
         trial_enabled: true,
         trial_price_minor: price
       })
       when is_integer(price), do: :ok

  defp validate_trial(%{trial_price_minor: _}, _), do: {:error, :offer_changed}
  defp validate_trial(_, _), do: :ok

  defp insert_visit(scope, branch, request, customer_id, original_id, terms, context, service) do
    form = context[:booking_form]
    {source, actor_id} = identity(scope)
    snapshot = Map.take(terms, [:duration_minutes, :buffer_before_minutes, :buffer_after_minutes])

    snapshot =
      Map.merge(snapshot, Map.take(terms.offer, [:service_name, :performer_name, :performer_id]))

    snapshot =
      snapshot
      |> Map.merge(
        Map.take(service, [
          :active_pass_only,
          :payment_modes,
          :receipt_name,
          :reminder_interval,
          :auto_redeem,
          :pass_required,
          :prepayment_required
        ])
      )
      |> Map.put(:pass_type_ids, service.pass_type_ids)
      |> Map.put(
        :prepayment_required,
        service.prepayment_required ||
          (is_list(service.payment_modes) and "online" in service.payment_modes and
             "onsite" not in service.payment_modes)
      )
      |> Map.merge(Map.take(request, [:trial_price_minor]))
      |> Map.put(
        :price_ceiling_minor,
        if(!Map.has_key?(request, :trial_price_minor), do: terms.offer.price_ceiling_minor)
      )
      |> Map.put(:policy, %{
        cancellation_notice_minutes: branch.cancellation_notice_minutes,
        booking_notice_minutes: branch.booking_notice_minutes,
        booking_step_minutes: branch.booking_step_minutes,
        booking_horizon_days: branch.booking_horizon_days,
        time_zone: branch.time_zone
      })
      |> stringify_keys()

    snapshot =
      Map.merge(
        snapshot,
        Map.new(Map.take(request, [:duration_minutes, :buffer_after_minutes]), fn {k, v} ->
          {"editor_#{k}", v}
        end)
      )

    snapshot = if form, do: Map.put(snapshot, "booking_form", form), else: snapshot

    snapshot =
      if context[:booking_journey],
        do: Map.put(snapshot, "booking_journey", context.booking_journey),
        else: snapshot

    snapshot =
      if context[:conditional_path],
        do: Map.put(snapshot, "conditional_path", true),
        else: snapshot

    {price, discount} =
      cond do
        service.active_pass_only ->
          {0, nil}

        Map.has_key?(request, :trial_price_minor) ->
          {request.trial_price_minor, nil}

        context[:classic] || (context[:conditional_path] && context[:quoted]) ->
          {terms.offer.price_minor, nil}

        true ->
          Ritmica.Customers.Pricing.price(
            branch.organization_id,
            customer_id,
            terms.offer.service_id,
            terms.offer.price_minor,
            original_id,
            terms.offer.currency,
            branch.id
          )
      end

    snapshot = if discount, do: Map.put(snapshot, "discount", discount), else: snapshot

    total = price * Map.get(request, :seats, 1)

    if total <= 9_223_372_036_854_775_807 do
      Repo.insert(%Booking{
        organization_id: branch.organization_id,
        branch_id: branch.id,
        service_id: terms.offer.service_id,
        customer_id: customer_id,
        performer_id: terms.performer_id,
        session_id: terms.session_id,
        space_id: terms[:space_id],
        occupancy_id: terms.occupancy_id,
        starts_at: terms.starts_at,
        ends_at: terms.ends_at,
        terms: snapshot,
        seats: Map.get(request, :seats, 1),
        price_minor: total,
        currency:
          if(Map.has_key?(request, :trial_price_minor), do: "RUB", else: terms.offer.currency),
        editor_fields: Map.get(request, :editor_fields, %{}),
        comment: request.comment,
        rescheduled_from_id: original_id,
        source: source,
        actor_id: actor_id
      })
    else
      {:error, :invalid_payment_total}
    end
  end

  defp fund(bookings, :none, scope, original_id) when is_integer(original_id) do
    if Enum.any?(bookings, & &1.terms["active_pass_only"]),
      do: fund(bookings, :none, scope, nil),
      else: {:ok, false}
  end

  defp fund(bookings, funding, scope, _) when funding in [:none, :public_checkout] do
    Enum.reduce_while(bookings, {:ok, []}, fn booking, {:ok, remaining} ->
      auto =
        booking.terms["auto_redeem"] && scope != :guest &&
          Ritmica.Blocks.enabled?(booking.organization_id, :passes_and_gift_cards)

      pass = auto && Enum.find(Passes.candidates(booking), &(&1.available >= booking.seats))

      cond do
        booking.terms["active_pass_only"] ->
          if scope != :guest and
               Ritmica.Blocks.enabled?(booking.organization_id, :passes_and_gift_cards) and
               Passes.candidates(booking) != [],
             do: {:cont, {:ok, remaining}},
             else: {:halt, {:error, :pass_required}}

        pass &&
            (is_nil(booking.terms["payment_modes"]) or "pass" in booking.terms["payment_modes"]) ->
          case Passes.reserve(pass.id, [booking]) do
            :ok -> {:cont, {:ok, remaining}}
            error -> {:halt, error}
          end

        booking.terms["payment_modes"] == ["pass"] ->
          {:halt, {:error, :pass_required}}

        funding == :public_checkout && booking.terms["pass_required"] ->
          {:halt, {:error, :pass_required}}

        funding == :public_checkout && booking.terms["prepayment_required"] &&
          booking.terms["price_ceiling_minor"] &&
            !Map.has_key?(booking.terms, "trial_price_minor") ->
          {:halt, {:error, :offer_changed}}

        true ->
          {:cont, {:ok, [booking | remaining]}}
      end
    end)
    |> case do
      {:ok, []} ->
        {:ok, false}

      {:ok, _} when funding == :none ->
        {:ok, false}

      {:ok, remaining} when length(remaining) == length(bookings) ->
        Payments.hold(hd(bookings).organization_id, bookings)

      {:ok, remaining} ->
        # A payment attempt owns its full booking batch. A mixed batch cannot be held safely.
        if Enum.any?(remaining, &(&1.terms["prepayment_required"] && &1.price_minor > 0)),
          do: {:error, :mixed_payment_requirements},
          else: {:ok, false}

      error ->
        error
    end
  end

  defp fund(bookings, {:pass, id}, _, _) do
    reserve = fn -> with :ok <- Passes.reserve(id, bookings), do: {:ok, false} end

    if Enum.any?(bookings, &(&1.terms["payment_modes"] || &1.terms["active_pass_only"])) do
      Ritmica.Blocks.with_enabled(hd(bookings).organization_id, :passes_and_gift_cards, reserve)
    else
      reserve.()
    end
  end

  defp record_created(bookings, true, _) do
    ids = Enum.map(bookings, & &1.id)
    Repo.update_all(from(b in Booking, where: b.id in ^ids), set: [payment_hold: true])
    :ok
  end

  defp record_created(bookings, false, related) do
    Enum.reduce_while(bookings, :ok, fn booking, :ok ->
      case Event.record(booking, {booking.source, booking.actor_id}, :confirmed, nil, related) do
        {:ok, _} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp stringify_keys(map) do
    Map.new(map, fn {k, v} ->
      {Atom.to_string(k), if(is_map(v), do: stringify_keys(v), else: v)}
    end)
  end

  def normalize_requests(requests), do: normalize_requests(requests, nil)

  def normalize_requests(requests, scope) when is_list(requests) and length(requests) in 1..104 do
    Enum.reduce_while(requests, {:ok, []}, fn request, {:ok, acc} ->
      case normalize_request(request, scope) do
        {:ok, request} -> {:cont, {:ok, [request | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
      error -> error
    end
  end

  def normalize_requests(_, _), do: {:error, :invalid_requests}

  defp normalize_request(%{branch_id: branch_id} = request, scope) when is_integer(branch_id) do
    comment = Map.get(request, :comment)

    with true <- is_nil(comment) or valid_text?(comment, 5_000),
         {:ok, selection} <- selection(request),
         {:ok, options} <- staff_options(scope, selection, request) do
      {:ok,
       selection
       |> Map.merge(options)
       |> Map.merge(Map.take(request, [:trial_price_minor]))
       |> Map.merge(%{branch_id: branch_id, comment: comment})}
    else
      _ -> {:error, :invalid_selection}
    end
  end

  defp normalize_request(_, _), do: {:error, :invalid_selection}

  defp staff_options(%Ritmica.Access{}, selection, request),
    do: Ritmica.Scheduling.EditorOptions.options(selection, request)

  defp staff_options(_, _, _), do: {:ok, %{}}

  defp selection(%{session_id: id} = attrs) when is_integer(id) do
    seats = Map.get(attrs, :seats, 1)

    if is_integer(seats) and seats in 1..100 and
         not Enum.any?(~w(service_id starts_at performer_id)a, &Map.has_key?(attrs, &1)) do
      selection = %{session_id: id}

      selection =
        if attrs[:offer_token],
          do: Map.put(selection, :offer_token, attrs.offer_token),
          else: selection

      {:ok, if(seats == 1, do: selection, else: Map.put(selection, :seats, seats))}
    else
      {:error, :invalid_selection}
    end
  end

  defp selection(%{service_id: id, starts_at: %DateTime{} = starts_at} = attrs)
       when is_integer(id) do
    performer = Map.get(attrs, :performer_id, :any)

    if performer == :any or is_integer(performer),
      do: {:ok, selection_with_quote(attrs, id, starts_at, performer)},
      else: {:error, :invalid_selection}
  end

  defp selection(_), do: {:error, :invalid_selection}

  defp selection_with_quote(attrs, id, starts, performer) do
    selection = %{service_id: id, starts_at: Calendar.utc(starts), performer_id: performer}

    case attrs[:offer_token] do
      nil -> selection
      token -> Map.put(selection, :offer_token, token)
    end
  end

  def valid_text?(text, max) when is_binary(text),
    do: String.valid?(text) and not String.contains?(text, <<0>>) and String.length(text) <= max

  def valid_text?(_, _), do: false
end
