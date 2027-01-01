defmodule Ritmica.PublicBooking do
  @moduledoc "Published-form commands using the same booking engine as the staff journal."

  alias Ritmica.{
    Access,
    Analytics.Context,
    Bookings,
    ClientLogin,
    EmailContacts,
    Payments,
    Publication,
    Catalog,
    Repo,
    Scheduling,
    Waitlist
  }

  alias Ritmica.Publication.{
    BookingFlow,
    BookingOptions,
    IndividualSettings
  }

  alias Ritmica.PublicBooking.Branch

  alias Ritmica.LocalTime, as: Calendar
  alias Ritmica.Scheduling.{CustomerSchedule, OfferQuote}

  def form(slug, mode, origin, preselection, invitation) do
    case invitation do
      nil ->
        Publication.form(slug, mode, origin, preselection)

      token ->
        Publication.with_form(slug, fn org, _, _ ->
          with {:ok, slot} <- Waitlist.resolve(org.id, token),
               filters = Map.delete(slot, "starts_at"),
               {:ok, form} <- Publication.form(slug, mode, origin, filters),
               true <-
                 Enum.any?(form.catalog.offerings, fn offer ->
                   offer.branch.id == slot["branch_id"] and
                     offer.service.id == slot["service_id"] and
                     offer.performer.id == slot["performer_id"]
                 end),
               {:ok, branch} <-
                 Access.found(
                   Repo.get_by(Branch,
                     id: slot["branch_id"],
                     organization_id: org.id
                   )
                 ),
               day = Ritmica.LocalTime.local_date(slot["starts_at"], branch),
               {:ok, availability} <-
                 Scheduling.public_availability(
                   org.slug,
                   branch.id,
                   slot["service_id"],
                   day,
                   slot["performer_id"]
                 ) do
            available =
              Enum.any?(
                availability.slots,
                &(DateTime.compare(&1.starts_at, slot["starts_at"]) == :eq)
              )

            {:ok, Map.put(form, :invitation, Map.put(slot, "available", available))}
          else
            false -> {:error, :invalid_preselection}
            error -> error
          end
        end)
    end
  end

  @type page_selector :: :default_path | :primary | {:id, pos_integer()} | {:slug, String.t()}
  @type linked_page :: page_selector() | {:link, page_selector(), String.t()}
  @type form_ref ::
          String.t()
          | {String.t(), String.t() | nil}
          | {String.t(), linked_page() | {:branch, linked_page(), pos_integer()},
             String.t() | nil}
  @type week_result :: %{
          today: Date.t(),
          last_date: Date.t(),
          week_start: Date.t(),
          date: Date.t(),
          days: [%{date: Date.t(), available: boolean(), selectable: boolean()}],
          times: [%{starts_at: DateTime.t(), count: pos_integer()}]
        }
  @type group_result :: %{today: Date.t(), max_date: Date.t(), first: Date.t(), sessions: [map()]}
  @type choices :: %{
          form_version: pos_integer(),
          options: [
            %{
              required(:service_id) => pos_integer(),
              required(:performer_id) => pos_integer(),
              optional(atom()) => term()
            }
          ]
        }
  @type availability_result ::
          Scheduling.day_result()
          | %{starts: [map()], form_version: pos_integer()}
          | week_result()
          | group_result()
          | choices()
          | %{optional(pos_integer()) => [DateTime.t()]}

  @doc "Lists public service and performer pairs at the authorized location."
  def check_options(actor, org, branch) do
    check_read(actor, org, branch, fn _, _, _, _, offers ->
      pairs =
        for %{service: service, performer: performer} <- offers do
          %{
            service_id: service.id,
            service: service.name,
            performer_id: performer.id,
            performer: performer.name
          }
        end

      {:ok, Enum.uniq_by(pairs, &{&1.service_id, &1.performer_id})}
    end)
  end

  @doc "Checks one pair on one local date. Does not reserve time or initiate payment."
  def check_time(actor, org, branch, service, performer, %Date{} = date)
      when is_integer(service) and is_integer(performer) do
    check_read(actor, org, branch, fn company, location, ref, content, offers ->
      if offer = Enum.find(offers, &(&1.service.id == service and &1.performer.id == performer)) do
        filters = %{
          "view" => "starts",
          "date" => to_string(date),
          "service_id" => service,
          "performer_id" => performer
        }

        case published_day(ref, company.id, content, filters) do
          {:ok, %{slots: []}} ->
            {:error, :no_time}

          {:ok, %{slots: slots}} ->
            first = Enum.min_by(slots, &DateTime.to_unix(&1.starts_at, :microsecond))
            local = DateTime.shift_zone!(first.starts_at, location.time_zone)

            {:ok,
             %{
               time: Elixir.Calendar.strftime(local, "%H:%M"),
               payment: check_payment(company.id, content, offer.service, first)
             }}

          {:error, _} ->
            {:error, :unavailable}
        end
      else
        {:error, :no_pair}
      end
    end)
  end

  def check_time(_, _, _, _, _, _), do: {:error, :unavailable}

  defp check_read(actor, org, branch, read) do
    case Publication.with_location_booking_check(actor, org, branch, read) do
      {:ok, _} = success ->
        success

      {:error, reason}
      when reason in [:forbidden, :block_disabled, :not_visible, :no_pair, :no_time] ->
        {:error, reason}

      {:error, _} ->
        {:error, :unavailable}
    end
  end

  defp check_payment(org, content, service, slot) do
    pass_only =
      service.active_pass_only || service.pass_required || service.payment_modes == ["pass"] ||
        BookingOptions.pass_mode(content) == "required"

    cond do
      pass_only ->
        :unverified

      slot.prepayment_required && slot.price_ceiling_minor ->
        :unverified

      slot.prepayment_required && slot.price_minor > 0 ->
        if Payments.public_prepayment_available?(
             org,
             service.id,
             slot.price_minor,
             slot.currency,
             service.payment_modes
           ),
           do: :available,
           else: :unverified

      true ->
        :none
    end
  end

  @doc """
  Reads a published form for its origin and pinned branch. With date, branch_id
  and service_id, returns a local day. Omitted performer_id and "any" both apply
  automatic assignment exclusions for the day. View starts groups exact instants without reserving them. Views week, groups, nearby, matches
  and time have their own results. Only time and groups sign offers here.
  This read neither books nor guarantees a repeatable snapshot across requests.
  """
  @spec availability(form_ref(), %{optional(String.t()) => String.t() | integer() | nil}) ::
          {:ok, availability_result()}
          | {:error, Scheduling.public_error() | :origin_forbidden}
  def availability(form, filters) when is_map(filters) do
    with {:ok, scoped} <- pin_requested_branch(form, filters),
         do: availability_in_form(form, scoped)
  end

  def availability(_, _), do: {:error, :invalid_selection}

  defp pin_requested_branch(form, filters) do
    case Publication.form_reference(form) do
      {_, {:branch, _, branch}, _} ->
        case Ecto.Type.cast(:id, Map.get(filters, "branch_id", branch)) do
          {:ok, ^branch} -> {:ok, Map.put(filters, "branch_id", Integer.to_string(branch))}
          _ -> {:error, :invalid_selection}
        end

      _ ->
        {:ok, filters}
    end
  end

  @doc "Resolve response origins and catalog options from the same authorized form version."
  def published_options(form, filters) do
    Publication.with_version(
      form,
      {:catalog_read,
       fn org, page, version ->
         result =
           with {:ok, scoped} <- pin_requested_branch(form, filters),
                do: options(org, page, version, scoped)

         {:ok, {version.content["origins"], result}}
       end}
    )
  end

  defp availability_in_form(form, %{"view" => view} = filters)
       when view in ["starts", "groups", "week", "time", "matches", "nearby"] do
    with {:ok, {_, result}} <- published_options(form, filters), do: result
  end

  defp availability_in_form(slug, %{"date" => date} = filters) when is_binary(date) do
    Publication.with_form(slug, fn org, _, content ->
      day(org.id, content, filters, :published)
    end)
  end

  defp availability_in_form(_, _), do: {:error, :invalid_selection}

  defp options(org, _page, version, %{"view" => "starts"} = filters) do
    with {:ok, result} <- starts(org.id, version.content, filters, :published),
         do: {:ok, Map.put(result, :form_version, version.id)}
  end

  defp options(org, page, version, %{"view" => "groups"} = filters) do
    with true <- :group_classes in org.enabled_blocks do
      with {:ok, week} <- group_week(org.id, org.slug, version.content, filters) do
        branch = filters["branch_id"]
        {:ok, branch} = id(branch)

        sessions =
          Enum.map(week.sessions, fn row ->
            Map.put(row, :offer_token, OfferQuote.sign(page.id, version.id, branch, row))
          end)

        {:ok, %{week | sessions: sessions}}
      end
    else
      false -> {:error, :not_found}
    end
  end

  defp options(org, page, version, %{"view" => view} = filters)
       when view in ["week", "time", "matches", "nearby"] do
    with true <- BookingOptions.individual?(version.content),
         {:ok, result} <- read_week(org.id, org.slug, version.content, filters) do
      case view do
        view when view in ["week", "nearby"] ->
          {:ok, result}

        "matches" ->
          {:ok, %{form_version: version.id, options: matching_ids(result)}}

        "time" ->
          {:ok, branch} = id(filters["branch_id"])

          {:ok,
           %{
             form_version: version.id,
             options:
               Enum.map(result, fn offer ->
                 Map.put(
                   Map.delete(offer, :personal_session_id),
                   :offer_token,
                   OfferQuote.sign(page.id, version.id, branch, offer)
                 )
               end)
           }}
      end
    else
      false -> {:error, :not_found}
      error -> error
    end
  end

  defp options(_, _, _, _), do: {:error, :invalid_selection}

  @doc "Read inside the resolved form transaction, preserving route preselection."
  def published_day(form, org, content, filters) do
    with {:ok, scoped} <- pin_requested_branch(form, filters),
         do: day(org, content, scoped, :published)
  end

  defp starts(org, content, filters, channel) do
    with true <- BookingOptions.individual?(content),
         {:ok, result} <- day(org, content, filters, channel) do
      {:ok,
       result
       |> Map.take([:date, :continue_after, :closed, :last_date])
       |> Map.put(:starts, Ritmica.PublicBooking.Starts.group(result.slots))}
    else
      false -> {:error, :not_found}
      error -> error
    end
  end

  defp day(org, content, filters, channel) do
    previous = BookingOptions.previous_api?(content)

    with {:ok, branch} <- id(filters["branch_id"]),
         {:ok, service} <- id(filters["service_id"]),
         {:ok, person} <- performer(filters["performer_id"]),
         {:ok, %Date{} = date} <- optional_date(filters["date"]),
         true <-
           BookingOptions.branch?(content, branch) and
             (previous or content["form_type"] != "custom" or BookingOptions.individual?(content)) do
      scope = if content["form_type"] == "classic", do: :classic, else: :public

      allow =
        if !previous && IndividualSettings.active(content) do
          excluded =
            if person == :any,
              do: BookingOptions.any_exclusions(IndividualSettings.active(content), branch),
              else: []

          fn offer ->
            offer.performer_id not in excluded and offer.service_type != "group" and
              BookingOptions.allows?(content, %{
                branch: %{id: branch},
                performer: %{id: offer.performer_id},
                service: %{id: service},
                category: %{id: offer.category_id}
              })
          end
        end

      case filters["search"] do
        nil ->
          day = if filters["view"] == "starts", do: {:starts, date}, else: date

          Scheduling.form_day(org, branch, service, day, person, scope, allow, channel)
          |> day_staff(service, channel)

        "next" ->
          Scheduling.form_day(org, branch, service, {:next, date}, person, scope, allow, channel)
          |> day_staff(service, channel)

        _ ->
          {:error, :invalid_selection}
      end
    else
      false -> {:error, :not_found}
      _ -> {:error, :invalid_selection}
    end
  end

  defp day_staff({:ok, %{slots: slots}} = result, service, channel) do
    if Ritmica.RelationRead.enabled?(:v) do
      key = if channel == :published, do: :published_staff, else: :preview_staff

      Ritmica.Public.Relations.rows(
        Enum.uniq_by(slots, & &1.performer_id),
        key,
        {:service, service},
        :performer,
        & &1.performer_id
      )
    end

    result
  end

  defp day_staff(result, _, _), do: result

  defp read_week(org, slug, content, %{"view" => view} = filters) do
    classic = content["form_type"] == "classic"
    individual = IndividualSettings.active(content)

    with true <- (classic and view in ["week", "time"]) or not is_nil(individual),
         {:ok, branch} <- id(filters["branch_id"]),
         true <- BookingOptions.branch?(content, branch),
         {:ok, service} <-
           if(classic, do: id(filters["service_id"]), else: optional_id(filters["service_id"])),
         {:ok, person} <- performer(filters["performer_id"]),
         {:ok, week} <- optional_date(filters["week_start"]),
         {:ok, day} <- optional_date(filters["date"]),
         {:ok, time} <- option_time(view, day, filters["starts_at"]) do
      if classic do
        CustomerSchedule.week(org, branch, {service, person, week, day, time}, :classic)
      else
        with {:ok, pairs} <- allowed_pairs(org, slug, content, branch, filters) do
          if view == "nearby" do
            if individual["format"] == "menu" and individual["nearby"],
              do: CustomerSchedule.week(org, branch, nil, {:nearby, pairs}),
              else: {:error, :invalid_selection}
          else
            CustomerSchedule.week(
              org,
              branch,
              {service, person, week, day, time},
              {:individual, pairs}
            )
          end
        end
      end
    else
      false -> {:error, :not_found}
      _ -> {:error, :invalid_selection}
    end
  end

  defp allowed_pairs(org, slug, content, branch, filters) do
    scenario = IndividualSettings.active(content)

    excluded =
      if filters["performer_id"] in [nil, "any"],
        do: BookingOptions.any_exclusions(scenario, branch),
        else: []

    with {:ok, catalog} <- scenario_catalog(org, slug),
         {:ok, service} <- optional_id(filters["service_id"]),
         {:ok, person} <- performer(filters["performer_id"]) do
      {:ok,
       for(
         offer <- BookingOptions.limit_catalog(catalog, content).offerings,
         offer.branch.id == branch,
         is_nil(service) or offer.service.id == service,
         person == :any or offer.performer.id == person,
         offer.performer.id not in excluded,
         into: MapSet.new(),
         do: {offer.service.id, offer.performer.id}
       )}
    end
  end

  defp scenario_catalog(org, nil), do: Catalog.preview_catalog(org)
  defp scenario_catalog(org, slug), do: Publication.scenario_catalog(org, slug)

  def preview_availability(org, content, %{"view" => "starts"} = filters),
    do: starts(org, content, filters, :preview)

  def preview_availability(org, content, %{"view" => "groups"} = filters),
    do: group_week(org, nil, content, filters)

  def preview_availability(org, content, %{"view" => view} = filters)
      when view in ["week", "time", "matches", "nearby"] do
    with {:ok, result} <- read_week(org, nil, content, filters) do
      case view do
        "time" -> {:ok, %{options: Enum.map(result, &Map.delete(&1, :personal_session_id))}}
        "matches" -> {:ok, %{options: matching_ids(result)}}
        _ -> {:ok, result}
      end
    end
  end

  def preview_availability(org, content, filters), do: day(org, content, filters, :preview)

  defp group_week(org, slug, content, filters) do
    with true <- BookingOptions.group?(content),
         {:ok, branch_id} <- id(filters["branch_id"]),
         true <- BookingOptions.branch?(content, branch_id),
         {:ok, branch} <- Access.found(Repo.get_by(Branch, organization_id: org, id: branch_id)),
         {:ok, first} <- optional_date(filters["date"]),
         {:ok, catalog} <- scenario_catalog(org, slug) do
      now = DateTime.utc_now()
      today = Calendar.local_date(now, branch)
      first = first || today
      last = Date.add(first, 6)
      max_date = Date.add(today, branch.booking_horizon_days)
      offers = BookingOptions.group_offers(content, catalog.offerings, branch_id)

      sessions =
        if Date.compare(first, max_date) == :gt or Date.compare(last, today) == :lt,
          do: [],
          else:
            Publication.session_rows(
              org,
              branch,
              first,
              last,
              offers,
              now,
              BookingOptions.settings(content)["show_phone"]
            )

      {:ok, %{sessions: sessions, today: today, max_date: max_date, first: first}}
    else
      false -> {:error, :not_found}
      _ -> {:error, :invalid_selection}
    end
  end

  defp matching_ids(options), do: Enum.map(options, &Map.take(&1, [:service_id, :performer_id]))

  defp optional_date(nil), do: {:ok, nil}
  defp optional_date(date) when is_binary(date), do: Date.from_iso8601(date)
  defp optional_date(_), do: {:error, :invalid_selection}

  defp option_time(view, _, nil) when view in ["week", "nearby"], do: {:ok, nil}

  defp option_time(view, %Date{}, starts)
       when view in ["time", "matches"] and is_binary(starts) do
    with {:ok, datetime, _} <- DateTime.from_iso8601(starts), do: {:ok, datetime}
  end

  defp option_time(_, _, _), do: {:error, :invalid_selection}

  def book(slug, token, key, attrs, receipt? \\ false) when is_map(attrs) do
    with {:ok, requests} <- requests(attrs["requests"]),
         {:ok, pass_id} <- optional_id(attrs["pass_id"]) do
      with_context(slug, token, fn flow, org, page, version ->
        content = version.content
        booking_content = booking_api_content(content, requests)

        with :ok <- branches_allowed(content, requests),
             :ok <-
               BookingFlow.booking_type(
                 booking_content,
                 requests,
                 pass_id,
                 CustomerSchedule.service_accepts_pass?(org.id, requests)
               ),
             {:ok, _} <- group_selections(org, booking_content, requests),
             :ok <- individual_requests(org, booking_content, requests),
             :ok <- required_fields(content, requests, slug, token),
             {:ok, contact} <- contact(flow, content, attrs),
             conditional_path =
               booking_content["form_type"] == "custom" and is_map(booking_content["conditional"]),
             answers = Map.get(attrs, "consents", %{}),
             tracking =
               Context.public_context(
                 content,
                 campaign(content, attrs),
                 if(!conditional_path or (is_map(answers) and answers["analytics"] == true),
                   do: flow && flow.attribution
                 )
               ),
             answers =
               if(tracking && is_map(answers),
                 do: Map.put_new(answers, "analytics", true),
                 else: answers
               ),
             {:ok, consents} <- consents(content, answers),
             contact =
               Map.merge(contact, %{
                 consents: consents,
                 booking_form: booking_form(page, version),
                 legacy_form: page.slug == "form",
                 classic: booking_content["form_type"] == "classic",
                 conditional_path: conditional_path
               }),
             contact = Map.put(contact, :email_contact_flow_id, flow && flow.id),
             contact =
               Map.put(
                 contact,
                 :booking_journey,
                 Publication.booking_journey(attrs, page, version)
               ),
             contact = if(tracking, do: Map.put(contact, :attribution, tracking), else: contact),
             {:ok, ids} <-
               book_contact(
                 flow,
                 org,
                 key,
                 contact,
                 requests,
                 pass_id
               )
               |> booking_field_errors(content) do
          if receipt? && is_list(ids) do
            {:ok, CustomerSchedule.receipt(org.id, ids)}
          else
            {:ok, ids}
          end
        end
      end)
    end
  end

  defp booking_form(page, version) do
    form = %{form_id: page.id, version_id: version.id}

    if version.content["address_visible"] == false,
      do: Map.put(form, :address_visible, false),
      else: form
  end

  def passes(slug, token, attrs) do
    with {:ok, items} <- requests(attrs["requests"]) do
      own(
        slug,
        token,
        fn _, org, customer, content ->
          booking_content = booking_api_content(content, items)

          with required = CustomerSchedule.service_accepts_pass?(org.id, items),
               true <- required or BookingOptions.pass_mode(content) != "standard",
               true <- :passes_and_gift_cards in org.enabled_blocks,
               :ok <- branches_allowed(content, items),
               :ok <- BookingFlow.booking_type(booking_content, items, :lookup, required),
               :ok <- individual_requests(org, booking_content, items),
               {:ok, selections} <- group_selections(org, booking_content, items) do
            {:ok, Ritmica.Passes.public_candidates(org.id, customer.id, selections)}
          else
            false -> {:error, :not_found}
            error -> error
          end
        end,
        allow_empty: true
      )
    end
  end

  def history(slug, token) do
    own(
      slug,
      token,
      fn scope, org, customer, content ->
        with {:ok, rows} <-
               CustomerSchedule.history(scope, org.id, customer.id, content["branch_ids"]) do
          {:ok,
           Ritmica.Public.Relations.rows(rows, :client_visits, {:customer, customer.id}, :booking)}
        end
      end,
      allow_empty: true
    )
  end

  def cancel(slug, token, key, booking, reason) do
    with {:ok, booking} <- id(booking) do
      own(slug, token, fn scope, org, customer, content ->
        with %{branch_id: branch_id} <-
               CustomerSchedule.own_selection(org.id, customer.id, booking),
             true <- BookingOptions.branch?(content, branch_id) do
          Bookings.cancel_own(scope, org.id, key, booking, reason)
        else
          _ -> {:error, :not_found}
        end
      end)
    end
  end

  def reschedule(slug, token, key, booking, attrs) do
    with {:ok, booking} <- id(booking),
         {:ok, request} <- request(attrs) do
      own(slug, token, fn scope, org, customer, content ->
        with %{branch_id: source_branch} <-
               CustomerSchedule.own_selection(org.id, customer.id, booking),
             true <- BookingOptions.branch?(content, source_branch),
             :ok <- branches_allowed(content, [request]),
             :ok <- valid_reschedule(org, booking_api_content(content, [request]), [request]) do
          Bookings.reschedule_own(scope, org.id, key, booking, request)
        else
          _ -> {:error, :not_found}
        end
      end)
    end
  end

  def repeat(slug, token, booking) do
    with {:ok, booking} <- id(booking) do
      own(slug, token, fn _, org, customer, content ->
        with {:ok, visit} <-
               Access.found(CustomerSchedule.own_selection(org.id, customer.id, booking)),
             {:ok, catalog} <- Publication.published_catalog(org, content) do
          Publication.selection(org.id, catalog.offerings, %{
            "branch_id" => visit.branch_id,
            "service_id" => visit.service_id
          })
        end
      end)
    end
  end

  defp own(slug, token, fun, opts \\ []) do
    ClientLogin.with_flow(slug, token, fn flow, org, content ->
      if flow.authentication_method == :email or authorized?(flow, content) do
        case Ritmica.Customers.public_contact(org.id, flow.account_id) do
          nil -> if opts[:allow_empty], do: {:ok, []}, else: {:error, :not_found}
          customer -> fun.({:customer, flow.account_id}, org, customer, content)
        end
      else
        {:error, :contact_required}
      end
    end)
  end

  defp with_context(slug, nil, fun) do
    Publication.with_version(slug, fn org, page, version -> fun.(nil, org, page, version) end)
  end

  defp with_context(slug, token, fun), do: ClientLogin.with_version(slug, token, fun)

  defp booking_field_errors({:error, :customer_exists}, %{"guest_only" => true}),
    do: {:error, {:invalid_fields, [:phone]}}

  defp booking_field_errors(result, %{"form_type" => kind}) when kind in ["classic", "custom"],
    do: Ritmica.Customers.public_errors(result)

  defp booking_field_errors(result, _), do: result

  defp booking_api_content(content, requests) do
    if BookingOptions.previous_api?(content) and Enum.all?(requests, &is_nil(&1[:offer_token])),
      do: Map.delete(content, "form_type"),
      else: content
  end

  defp group_selections(org, %{"form_type" => "custom"} = content, [%{session_id: _} | _] = items) do
    settings = BookingOptions.settings(content)
    ids = Enum.map(items, & &1.session_id)

    with true <- :group_classes in org.enabled_blocks,
         true <- length(items) <= settings["max_dates"] and length(ids) == length(Enum.uniq(ids)),
         {:ok, catalog} <- scenario_catalog(org.id, org.slug) do
      sessions = CustomerSchedule.group_rows(org.id, ids)
      by_id = Map.new(sessions, &{&1.id, &1})

      valid =
        Enum.all?(items, fn item ->
          with %{branch_id: branch} = session when branch == item.branch_id <-
                 by_id[item.session_id] do
            Map.get(item, :seats, 1) <= settings["max_seats"] and
              Enum.any?(
                BookingOptions.group_offers(content, catalog.offerings, branch),
                fn offer ->
                  offer.service.id == session.service_id and
                    offer.performer.id == session.performer_id
                end
              )
          else
            _ -> false
          end
        end)

      if valid and
           length(Enum.uniq_by(sessions, &{&1.branch_id, &1.service_id, &1.performer_id})) == 1 do
        {:ok,
         Enum.map(items, fn item ->
           session = by_id[item.session_id]
           Map.merge(item, Map.take(session, [:service_id, :starts_at]))
         end)}
      else
        {:error, :invalid_selection}
      end
    else
      false -> {:error, :invalid_selection}
      error -> error
    end
  end

  defp group_selections(org, _, items) do
    ids = items |> Enum.map(& &1[:session_id]) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    if ids == [] or CustomerSchedule.all_groups?(org.id, ids),
      do: {:ok, items},
      else: {:error, :invalid_selection}
  end

  defp valid_reschedule(org, %{"form_type" => "custom"} = content, [%{session_id: _}] = items) do
    with true <- BookingOptions.group?(content),
         {:ok, _} <- group_selections(org, content, items) do
      :ok
    else
      false -> {:error, :not_found}
      error -> error
    end
  end

  defp valid_reschedule(org, content, items) do
    with {:ok, _} <- group_selections(org, content, items),
         do: individual_requests(org, content, items)
  end

  defp individual_requests(org, content, requests) do
    if IndividualSettings.active(content) && Enum.any?(requests, &Map.has_key?(&1, :service_id)) do
      Enum.reduce_while(requests, :ok, fn
        %{branch_id: branch, service_id: service, performer_id: person}, :ok ->
          filters = %{"service_id" => service, "performer_id" => person}

          case allowed_pairs(org.id, org.slug, content, branch, filters) do
            {:ok, pairs} ->
              if MapSet.member?(pairs, {service, person}),
                do: {:cont, :ok},
                else: {:halt, {:error, :not_found}}

            error ->
              {:halt, error}
          end

        _, :ok ->
          {:halt, {:error, :invalid_selection}}
      end)
    else
      :ok
    end
  end

  defp branches_allowed(content, requests) do
    if Enum.all?(requests, &BookingOptions.branch?(content, &1.branch_id)),
      do: :ok,
      else: {:error, :not_found}
  end

  defp required_fields(content, requests, slug, token) do
    required = for %{"key" => key, "required" => true} <- content["fields"], do: key

    with :ok <- required_comment(required, requests) do
      if "email" in required do
        case EmailContacts.status(slug, token) do
          {:ok, %{enabled: true}} -> :ok
          _ -> {:error, :email_required}
        end
      else
        :ok
      end
    end
  end

  defp required_comment(required, requests) do
    if "comment" in required and
         Enum.any?(requests, fn item ->
           not is_binary(item.comment) or not String.valid?(item.comment) or
             String.trim(item.comment) == ""
         end),
       do: {:error, :comment_required},
       else: :ok
  end

  defp contact(flow, content, attrs) do
    name = attrs["name"]

    cond do
      flow && authorized?(flow, content) && flow.contact_source == :verified ->
        {:ok, %{name: name, phone: flow.phone, source: :verified}}

      flow && authorized?(flow, content) ->
        {:ok, %{name: name, phone: attrs["phone"], source: :manual}}

      content["contact_required"] or (flow && flow.account_id) ->
        {:error, :contact_required}

      true ->
        {:ok, %{name: name, phone: attrs["phone"], source: :manual}}
    end
  end

  defp authorized?(%{account_id: account} = flow, content) when is_integer(account) do
    allowed = flow.social_provider != :telegram or content["telegram"]

    allowed and
      (flow.contact_source == :verified or flow.social_provider == :vk or
         not content["contact_required"])
  end

  defp authorized?(_, _), do: false

  defp book_contact(%{account_id: actor}, org, key, contact, requests, pass_id)
       when is_integer(actor) do
    Bookings.public_for_account(actor, org.id, key, contact, requests, pass_id)
  end

  defp book_contact(_, org, key, contact, requests, nil) do
    Bookings.book_published_guest(org.id, key, contact, requests)
  end

  defp book_contact(_, _, _, _, _, _), do: {:error, :contact_required}

  defp optional_id(nil), do: {:ok, nil}
  defp optional_id(value), do: id(value)

  defp consents(content, answers) when is_map(answers) do
    definitions = content["consents"]

    if Map.keys(answers) -- Enum.map(definitions, & &1["purpose"]) == [] and
         Enum.all?(definitions, fn definition ->
           case Map.fetch(answers, definition["purpose"]) do
             {:ok, true} -> true
             {:ok, false} -> not definition["required"]
             :error -> not definition["required"]
             _ -> false
           end
         end) do
      {:ok,
       for(
         definition <- definitions,
         Map.has_key?(answers, definition["purpose"]),
         do: %{
           purpose: definition["purpose"],
           policy_version: definition["version"],
           granted: answers[definition["purpose"]]
         }
       )}
    else
      {:error, :consent_required}
    end
  end

  defp consents(_, _), do: {:error, :consent_required}

  defp requests(items) when is_list(items) and length(items) in 1..100 do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, acc} ->
      case request(item) do
        {:ok, selection} -> {:cont, {:ok, [selection | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, items} -> {:ok, Enum.reverse(items)}
      error -> error
    end
  end

  defp requests(_), do: {:error, :invalid_selection}

  defp request(%{"session_id" => session, "branch_id" => branch} = item) do
    with {:ok, session} <- id(session),
         {:ok, branch} <- id(branch),
         seats when is_integer(seats) and seats in 1..100 <- Map.get(item, "seats", 1),
         {:ok, token} <- offer_token(item["offer_token"]) do
      request = %{session_id: session, branch_id: branch, comment: item["comment"]}
      request = Map.merge(request, trial(item))
      request = if token, do: Map.put(request, :offer_token, token), else: request
      {:ok, if(seats == 1, do: request, else: Map.put(request, :seats, seats))}
    else
      _ -> {:error, :invalid_selection}
    end
  end

  defp request(%{"branch_id" => branch, "service_id" => service, "starts_at" => starts} = item)
       when is_binary(starts) do
    with {:ok, offer_token} <- offer_token(item["offer_token"]),
         {:ok, branch} <- id(branch),
         {:ok, service} <- id(service),
         {:ok, performer} <- performer(item["performer_id"]),
         {:ok, starts, _} <- DateTime.from_iso8601(starts) do
      {:ok,
       %{
         branch_id: branch,
         service_id: service,
         performer_id: performer,
         starts_at: starts,
         comment: item["comment"],
         offer_token: offer_token
       }
       |> Map.merge(trial(item))}
    else
      _ -> {:error, :invalid_selection}
    end
  end

  defp request(_), do: {:error, :invalid_selection}
  defp trial(%{"trial_price_minor" => price}), do: %{trial_price_minor: price}
  defp trial(_), do: %{}
  defp offer_token(nil), do: {:ok, nil}
  defp offer_token(token) when is_binary(token) and byte_size(token) <= 2048, do: {:ok, token}
  defp offer_token(_), do: {:error, :invalid_selection}

  defp performer(value) when value in [nil, "any"], do: {:ok, :any}
  defp performer(value), do: id(value)

  defp id(value) do
    case Ecto.Type.cast(:id, value) do
      {:ok, id} when is_integer(id) and id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :invalid_selection}
    end
  end

  defp campaign(content, attrs) do
    case {get_in(content, ["target_link", "campaign"]), attrs["attribution"]} do
      {campaign, attribution}
      when is_binary(campaign) and (is_nil(attribution) or is_map(attribution)) ->
        default = Map.get(attribution || %{}, "utm_campaign")

        if is_binary(default) and Regex.match?(~r/\A[A-Za-z0-9_.-]{1,80}\z/, default) do
          attrs
        else
          Map.put(attrs, "attribution", Map.put(attribution || %{}, "utm_campaign", campaign))
        end

      _ ->
        attrs
    end
  end
end
