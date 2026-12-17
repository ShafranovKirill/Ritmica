defmodule Ritmica.PublicBooking do
  @moduledoc "Published-form commands using the same booking engine as the staff journal."

  import Ecto.Query, only: [from: 2]

  alias Ritmica.{
    Access,
    Analytics,
    Bookings,
    ClientLogin,
    EmailContacts,
    Publication,
    Catalog,
    Repo,
    Scheduling,
    Waitlist
  }

  alias Ritmica.ClientLogin.Session

  alias Ritmica.Publication.{
    ConditionalPaths,
    IndividualScenario,
    LegacyTransition,
    OfferQuote,
    PublishedForm
  }

  alias Ritmica.Organizations.Branch
  alias Ritmica.Customers.Customer
  alias Ritmica.Scheduling.{Booking, BookingWeek, Calendar, Journal}
  alias Ritmica.Scheduling.Session, as: ClassSession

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
                   Repo.get_by(Ritmica.Organizations.Branch,
                     id: slot["branch_id"],
                     organization_id: org.id
                   )
                 ),
               day = Ritmica.Scheduling.Calendar.local_date(slot["starts_at"], branch),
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

  def availability(form, filters) when is_map(filters) do
    with {:ok, scoped} <- pin_requested_branch(form, filters),
         do: availability_in_form(form, scoped)
  end

  def availability(_, _), do: {:error, :invalid_selection}

  defp pin_requested_branch(form, filters) do
    case PublishedForm.reference(form) do
      {_, {:branch, _, branch}, _} ->
        case Ecto.Type.cast(:id, Map.get(filters, "branch_id", branch)) do
          {:ok, ^branch} -> {:ok, Map.put(filters, "branch_id", Integer.to_string(branch))}
          _ -> {:error, :invalid_selection}
        end

      _ ->
        {:ok, filters}
    end
  end

  defp availability_in_form(slug, %{"view" => "groups"} = filters) do
    PublishedForm.with_version(slug, fn org, page, version ->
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
    end)
  end

  defp availability_in_form(slug, %{"view" => view} = filters)
       when view in ["week", "time", "matches", "nearby"] do
    PublishedForm.with_version(slug, fn org, page, version ->
      with true <- ConditionalPaths.individual?(version.content),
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
                     offer,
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
    end)
  end

  defp availability_in_form(slug, %{"date" => date} = filters) when is_binary(date) do
    Publication.with_form(slug, fn org, _, content ->
      previous_api = LegacyTransition.previous_api?(content)

      with {:ok, id} <- id(filters["branch_id"]),
           {:ok, service} <- id(filters["service_id"]),
           {:ok, performer} <- performer(filters["performer_id"]),
           {:ok, date} <- Date.from_iso8601(date),
           true <-
             PublishedForm.branch?(content, id) and
               (previous_api or content["form_type"] != "custom" or
                  ConditionalPaths.individual?(content)) do
        scope = if content["form_type"] == "classic", do: :classic, else: :public

        with {:ok, result} <-
               Scheduling.public_availability(org.slug, id, service, date, performer, scope) do
          if IndividualScenario.active(content) && !previous_api do
            with {:ok, pairs} <- allowed_pairs(org.id, org.slug, content, id, filters) do
              {:ok,
               %{
                 result
                 | slots:
                     Enum.filter(result.slots, &MapSet.member?(pairs, {service, &1.performer_id})),
                   sessions: []
               }}
            end
          else
            {:ok, result}
          end
        end
      else
        false -> {:error, :not_found}
        _ -> {:error, :invalid_selection}
      end
    end)
  end

  defp availability_in_form(_, _), do: {:error, :invalid_selection}

  defp read_week(org, slug, content, %{"view" => view} = filters) do
    classic = content["form_type"] == "classic"
    individual = IndividualScenario.active(content)

    with true <- (classic and view in ["week", "time"]) or not is_nil(individual),
         {:ok, branch} <- id(filters["branch_id"]),
         true <- PublishedForm.branch?(content, branch),
         {:ok, service} <-
           if(classic, do: id(filters["service_id"]), else: optional_id(filters["service_id"])),
         {:ok, person} <- performer(filters["performer_id"]),
         {:ok, week} <- optional_date(filters["week_start"]),
         {:ok, day} <- optional_date(filters["date"]),
         {:ok, time} <- option_time(view, day, filters["starts_at"]) do
      if classic do
        BookingWeek.read(org, branch, service, person, week, day, time)
      else
        with {:ok, pairs} <- allowed_pairs(org, slug, content, branch, filters) do
          if view == "nearby" do
            if individual["format"] == "menu" and individual["nearby"],
              do: BookingWeek.nearby(org, branch, pairs),
              else: {:error, :invalid_selection}
          else
            BookingWeek.read_scoped(org, branch, service, person, week, day, time, :public, pairs)
          end
        end
      end
    else
      false -> {:error, :not_found}
      _ -> {:error, :invalid_selection}
    end
  end

  defp allowed_pairs(org, slug, content, branch, filters) do
    scenario = IndividualScenario.active(content)
    excluded = IndividualScenario.any_exclusions(scenario, branch)

    with {:ok, catalog} <- scenario_catalog(org, slug),
         {:ok, service} <- optional_id(filters["service_id"]),
         {:ok, person} <- performer(filters["performer_id"]) do
      {:ok,
       for(
         offer <- PublishedForm.limit_catalog(catalog, content).offerings,
         offer.branch.id == branch,
         is_nil(service) or offer.service.id == service,
         person == :any or offer.performer.id == person,
         filters["performer_id"] != "any" or offer.performer.id not in excluded,
         into: MapSet.new(),
         do: {offer.service.id, offer.performer.id}
       )}
    end
  end

  defp scenario_catalog(org, nil), do: Catalog.preview_catalog(org)
  defp scenario_catalog(org, slug), do: Ritmica.Publication.PublicCache.catalog(org, slug)

  def preview_availability(org, content, %{"view" => "groups"} = filters),
    do: group_week(org, nil, content, filters)

  def preview_availability(org, content, %{"view" => view} = filters)
      when view in ["week", "time", "matches", "nearby"] do
    with {:ok, result} <- read_week(org, nil, content, filters) do
      case view do
        "time" -> {:ok, %{options: result}}
        "matches" -> {:ok, %{options: matching_ids(result)}}
        _ -> {:ok, result}
      end
    end
  end

  def preview_availability(org, content, filters) do
    with {:ok, branch} <- id(filters["branch_id"]),
         true <- PublishedForm.branch?(content, branch),
         {:ok, service} <- id(filters["service_id"]),
         {:ok, person} <- performer(filters["performer_id"]),
         {:ok, date} <- optional_date(filters["date"]),
         %Date{} <- date do
      Scheduling.preview_availability(org, branch, service, date, person)
    else
      _ -> {:error, :invalid_selection}
    end
  end

  defp group_week(org, slug, content, filters) do
    with true <- ConditionalPaths.group?(content),
         {:ok, branch_id} <- id(filters["branch_id"]),
         true <- PublishedForm.branch?(content, branch_id),
         {:ok, branch} <- Access.found(Repo.get_by(Branch, organization_id: org, id: branch_id)),
         {:ok, first} <- optional_date(filters["date"]),
         {:ok, catalog} <- scenario_catalog(org, slug) do
      now = DateTime.utc_now()
      today = Calendar.local_date(now, branch)
      first = first || today
      last = Date.add(first, 6)
      max_date = Date.add(today, branch.booking_horizon_days)
      offers = ConditionalPaths.group_offers(content, catalog.offerings, branch_id)

      sessions =
        if Date.compare(first, max_date) == :gt or Date.compare(last, today) == :lt,
          do: [],
          else:
            ConditionalPaths.session_rows(
              org,
              branch,
              first,
              last,
              offers,
              now,
              ConditionalPaths.settings(content)["show_phone"]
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
               booking_type(
                 booking_content,
                 requests,
                 pass_id,
                 service_accepts_pass?(org.id, requests)
               ),
             {:ok, _} <- group_selections(org, booking_content, requests),
             :ok <- individual_requests(org, booking_content, requests),
             :ok <- required_fields(content, requests, slug, token),
             {:ok, contact} <- contact(flow, content, attrs),
             conditional_path =
               booking_content["form_type"] == "custom" and is_map(booking_content["conditional"]),
             answers = Map.get(attrs, "consents", %{}),
             tracking =
               Analytics.public_context(
                 content,
                 IndividualScenario.campaign(content, attrs),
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
                 booking_form: %{form_id: page.id, version_id: version.id},
                 legacy_form: page.slug == "form",
                 classic: booking_content["form_type"] == "classic",
                 conditional_path: conditional_path
               }),
             contact = Map.put(contact, :email_contact_flow_id, flow && flow.id),
             contact =
               Map.put(
                 contact,
                 :booking_journey,
                 Ritmica.Publication.Funnel.booking_journey(attrs, page, version)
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
            {:ok, {:receipt, ids, Ritmica.Publication.BookingReceipt.visits(org.id, ids)}}
          else
            {:ok, ids}
          end
        end
      end)
    end
  end

  def passes(slug, token, attrs) do
    with {:ok, items} <- requests(attrs["requests"]) do
      own(
        slug,
        token,
        fn _, org, customer, content ->
          booking_content = booking_api_content(content, items)

          with required = service_accepts_pass?(org.id, items),
               true <- required or ConditionalPaths.pass_mode(content) != "standard",
               true <- :passes_and_gift_cards in org.enabled_blocks,
               :ok <- branches_allowed(content, items),
               :ok <- booking_type(booking_content, items, :lookup, required),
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
        case Journal.own_history(scope, org.id, customer.id) do
          {:ok, rows} ->
            if is_list(content["branch_ids"]) and length(content["branch_ids"]) == 1 do
              {:ok, Enum.filter(rows, &(&1.branch_id == hd(content["branch_ids"])))}
            else
              {:ok, rows}
            end

          error ->
            error
        end
      end,
      allow_empty: true
    )
  end

  def cancel(slug, token, key, booking, reason) do
    with {:ok, booking} <- id(booking) do
      own(slug, token, fn scope, org, customer, content ->
        with %Booking{branch_id: branch_id} <-
               Repo.one(
                 from(b in Booking,
                   where:
                     b.organization_id == ^org.id and b.id == ^booking and
                       b.customer_id in subquery(
                         Ritmica.Customers.person_ids(org.id, customer.id)
                       )
                 )
               ),
             true <- PublishedForm.branch?(content, branch_id) do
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
        with %Booking{branch_id: source_branch} <-
               Repo.one(
                 from(b in Booking,
                   where:
                     b.organization_id == ^org.id and b.id == ^booking and
                       b.customer_id in subquery(
                         Ritmica.Customers.person_ids(org.id, customer.id)
                       )
                 )
               ),
             true <- PublishedForm.branch?(content, source_branch),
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
               Access.found(
                 Repo.one(
                   from(b in Booking,
                     where:
                       b.organization_id == ^org.id and b.id == ^booking and
                         b.customer_id in subquery(
                           Ritmica.Customers.person_ids(org.id, customer.id)
                         )
                   )
                 )
               ),
             {:ok, catalog} <- PublishedForm.catalog(org, content) do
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
        case Repo.get_by(Customer, organization_id: org.id, account_id: flow.account_id) do
          nil -> if opts[:allow_empty], do: {:ok, []}, else: {:error, :not_found}
          customer -> fun.({:customer, flow.account_id}, org, customer, content)
        end
      else
        {:error, :contact_required}
      end
    end)
  end

  defp with_context(slug, nil, fun) do
    PublishedForm.with_version(slug, fn org, page, version -> fun.(nil, org, page, version) end)
  end

  defp with_context(slug, token, fun), do: Session.with_version(slug, token, fun)

  defp booking_field_errors(
         {:error, %Ecto.Changeset{data: %Customer{}, errors: errors}},
         %{"form_type" => form_type}
       )
       when form_type in ["classic", "custom"] do
    {:error, {:invalid_fields, Keyword.keys(errors)}}
  end

  defp booking_field_errors(result, _), do: result

  defp booking_api_content(content, requests) do
    if LegacyTransition.previous_api?(content) and Enum.all?(requests, &is_nil(&1[:offer_token])),
      do: Map.delete(content, "form_type"),
      else: content
  end

  defp service_accepts_pass?(org, requests) do
    import Ecto.Query
    sessions = for %{session_id: id} <- requests, do: id
    services = for %{service_id: id} <- requests, do: id

    session_services =
      from(s in ClassSession,
        where: s.organization_id == ^org and s.id in ^sessions,
        select: s.service_id
      )

    Repo.exists?(
      from(s in Ritmica.Catalog.Service,
        where:
          s.organization_id == ^org and
            (s.pass_required or
               fragment(
                 "coalesce(to_jsonb(?) -> 'payment_modes' @> '[\"pass\"]'::jsonb,false)",
                 s
               )) and
            (s.id in ^services or s.id in subquery(session_services))
      )
    )
  end

  defp booking_type(%{"form_type" => "classic"}, [%{performer_id: id}], pass, required)
       when is_integer(id) and (is_nil(pass) or required),
       do: :ok

  defp booking_type(%{"form_type" => "classic"}, _, _, _), do: {:error, :invalid_selection}

  defp booking_type(%{"form_type" => "custom"} = content, requests, pass, required) do
    mode = ConditionalPaths.pass_mode(content)

    cond do
      mode == "required" and is_nil(pass) ->
        {:error, :pass_required}

      mode == "standard" and not required and not is_nil(pass) ->
        {:error, :invalid_selection}

      Enum.all?(requests, &Map.has_key?(&1, :session_id)) and ConditionalPaths.group?(content) ->
        :ok

      ConditionalPaths.individual?(content) ->
        case requests do
          [%{performer_id: person, offer_token: token}] when is_integer(person) ->
            if is_binary(token) or is_nil(content["target_key"]),
              do: :ok,
              else: {:error, :offer_changed}

          _ ->
            {:error, :invalid_selection}
        end

      true ->
        {:error, :invalid_selection}
    end
  end

  defp booking_type(_, items, _, _) do
    if Enum.any?(items, &Map.has_key?(&1, :seats)), do: {:error, :invalid_selection}, else: :ok
  end

  defp group_selections(org, %{"form_type" => "custom"} = content, [%{session_id: _} | _] = items) do
    settings = ConditionalPaths.settings(content)
    ids = Enum.map(items, & &1.session_id)

    with true <- :group_classes in org.enabled_blocks,
         true <- length(items) <= settings["max_dates"] and length(ids) == length(Enum.uniq(ids)),
         {:ok, catalog} <- scenario_catalog(org.id, org.slug) do
      import Ecto.Query

      sessions =
        Repo.all(
          from(s in ClassSession,
            join: series in Ritmica.Scheduling.Series,
            on: series.id == s.series_id and series.kind == :group,
            where: s.organization_id == ^org.id and s.id in ^ids
          )
        )

      by_id = Map.new(sessions, &{&1.id, &1})

      valid =
        Enum.all?(items, fn item ->
          with %ClassSession{branch_id: branch} = session when branch == item.branch_id <-
                 by_id[item.session_id] do
            Map.get(item, :seats, 1) <= settings["max_seats"] and
              Enum.any?(
                ConditionalPaths.group_offers(content, catalog.offerings, branch),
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
    import Ecto.Query
    ids = items |> Enum.map(& &1[:session_id]) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    if ids == [] do
      {:ok, items}
    else
      count =
        Repo.aggregate(
          from(s in ClassSession,
            join: series in Ritmica.Scheduling.Series,
            on: series.id == s.series_id and series.kind == :group,
            where: s.organization_id == ^org.id and s.id in ^ids
          ),
          :count
        )

      if count == length(ids), do: {:ok, items}, else: {:error, :invalid_selection}
    end
  end

  defp valid_reschedule(org, %{"form_type" => "custom"} = content, [%{session_id: _}] = items) do
    with true <- ConditionalPaths.group?(content),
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
    if IndividualScenario.active(content) && Enum.any?(requests, &Map.has_key?(&1, :service_id)) do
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
    if Enum.all?(requests, &PublishedForm.branch?(content, &1.branch_id)),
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
end
