defmodule Ritmica.Publication.BookingCatalog do
  @moduledoc "Read-only destinations within one resolved public form."
  alias Ritmica.Publication.{BookingOptions, IndividualScenario}
  @size 12

  def profile_allowed?(mode, content), do: mode == :pro and BookingOptions.individual?(content)

  def resolve(catalog, content, mode, params) do
    profile_allowed? = profile_allowed?(mode, content)
    view = params["view"]
    published = catalog.offerings
    branches = Enum.uniq_by(published, & &1.branch.id)

    with true <- BookingOptions.individual?(content),
         [%{branch: branch}] <- branches,
         true <- Map.get(params, "branch_id", to_string(branch.id)) == to_string(branch.id),
         true <- view in ~w(catalog service profile gallery book),
         true <- is_binary(Map.get(params, "q", "")),
         false <- Enum.any?(~w(id work_id session_id), &Map.has_key?(params, &1)),
         {offset, ""} when offset >= 0 <- offset(params["offset"]),
         {:ok, person} <- lookup(published, :performer, params["performer_id"]),
         true <- view != "profile" or (profile_allowed? and person != nil),
         true <- mode != :master or length(Enum.uniq_by(published, & &1.performer.id)) == 1 do
      offers = Enum.reject(published, &(&1.service.service_type == "group"))

      if Ritmica.RelationRead.enabled?(:v) do
        Ritmica.Publication.Relations.rows(
          Enum.uniq_by(offers, & &1.service.id),
          :location_services,
          {:location, branch.id},
          :service,
          & &1.service.id
        )

        Ritmica.Publication.Relations.rows(
          Enum.uniq_by(offers, & &1.performer.id),
          :location_staff,
          {:location, branch.id},
          :performer,
          & &1.performer.id
        )
      end

      scoped = Enum.filter(offers, &(is_nil(person) or &1.performer.id == person.id))
      scenario = IndividualScenario.active(content) || %{}
      excluded = IndividualScenario.any_exclusions(scenario, branch.id)

      any =
        mode == :pro and is_nil(person) and
          scenario["performer_mode"] not in ["fixed", "hide_any"] and
          is_nil(IndividualScenario.locked(content)["performer_id"])

      context = %{
        person: person,
        excluded: excluded,
        any: any,
        from_price:
          mode == :pro and is_nil(person) and
            is_nil(IndividualScenario.locked(content)["performer_id"])
      }

      with {:ok, service} <- lookup(scoped, :service, params["service_id"]),
           true <- view != "service" or service != nil,
           true <- view != "book" or service != nil or person != nil,
           true <- view not in ["catalog", "gallery"] or service == nil do
        selected =
          if service, do: Enum.filter(scoped, &(&1.service.id == service.id)), else: scoped

        detail = if service, do: service_card(selected, context, true)

        changed =
          service != nil and Map.has_key?(params, "terms") and params["terms"] != detail.terms

        staff =
          if mode == :pro,
            do: profiles(selected, context, service),
            else: []

        profile = if person && mode == :pro, do: Enum.find(staff, &(&1.id == person.id))

        destination =
          cond do
            scoped == [] and person != nil -> "unavailable"
            changed -> "confirm_terms"
            view != "book" -> view
            is_nil(service) -> "choose_service"
            mode == :master or person != nil or detail.any_allowed -> "calendar"
            true -> "choose_performer"
          end

        page =
          if view in ["catalog", "profile"] or (view == "book" and is_nil(service)),
            do: page(scoped, context, params, offset)

        works =
          if catalog[:organization_id] && scoped != [] && view in ~w(catalog gallery profile) do
            if person && profile_allowed? do
              Ritmica.Catalog.public_works(catalog.organization_id, scoped, to_string(person.id))
            else
              service_works(scoped, context)
            end
          else
            []
          end

        {:ok,
         %{
           card:
             if(view == "catalog" && scoped != [] && catalog[:organization_id],
               do: booking_card(catalog.organization_id, offers, content)
             ),
           view: view,
           destination: destination,
           branch:
             Map.take(branch, [
               :id,
               :name,
               :address,
               :map_point,
               :has_map_preview,
               :media,
               :directions,
               :landmarks,
               :map_url,
               :description
             ]),
           business_mode: mode,
           master_description:
             if(mode == :master and view == "catalog",
               do: hd(published).performer[:public_description]
             ),
           profile: profile,
           service: detail,
           catalog: page,
           performer_id:
             if(mode == :master, do: hd(published).performer.id, else: person && person.id),
           performers: staff,
           performer_count: length(staff),
           works: works,
           work_count: length(works)
         }}
      else
        _ -> {:error, :not_found}
      end
    else
      _ -> {:error, :not_found}
    end
  end

  defp service_works(offers, context) do
    groups = Enum.group_by(offers, & &1.service.id)

    for %{service: service} <- Enum.uniq_by(offers, & &1.service.id),
        service.gallery != [],
        card = service_card(groups[service.id], context, true),
        photo <- service.gallery do
      %{
        id: "#{service.id}:#{photo["id"]}",
        photo_id: photo["id"],
        service: Map.take(card, [:id, :name, :terms, :conditions])
      }
    end
  end

  defp offset(nil), do: {0, ""}
  defp offset(value) when is_binary(value), do: Integer.parse(value)
  defp offset(_), do: :error

  defp lookup(_, _, nil), do: {:ok, nil}

  defp lookup(offers, key, id) do
    Enum.find_value(offers, :error, fn offer ->
      item = Map.fetch!(offer, key)
      if to_string(item.id) == id, do: {:ok, item}
    end)
  end

  defp profiles(offers, context, service) do
    by_id = Enum.group_by(offers, & &1.performer.id)

    for %{performer: person} <- Enum.uniq_by(offers, & &1.performer.id),
        is_nil(context.person) or context.person.id == person.id do
      matches = Map.get(by_id, person.id, [])

      person
      |> Map.take([:id, :name, :photo_available, :public_description])
      |> Map.merge(%{
        bookable: matches != [],
        any_allowed: context.any and matches != [] and person.id not in context.excluded,
        terms: if(service, do: fingerprint(matches)),
        conditions: if(service, do: conditions(matches, false))
      })
    end
  end

  defp category(%{category: nil}), do: %{id: "none", name: "Без категории"}
  defp category(offer), do: offer.category

  defp page(offers, context, params, offset) do
    groups = Enum.group_by(offers, & &1.service.id)
    ordered = Enum.uniq_by(offers, & &1.service.id)
    categories = ordered |> Enum.map(&category/1) |> Enum.uniq_by(& &1.id)
    q = String.downcase(String.trim(params["q"] || ""))

    matches =
      for offer <- ordered,
          params["category_id"] in [nil, "", to_string(category(offer).id)],
          String.contains?(String.downcase(name(offer.service)), q) or
            String.contains?(String.downcase(Map.get(offer.service, :public_name_en) || ""), q),
          do: offer

    items =
      for offer <- Enum.slice(matches, offset, @size),
          do: service_card(groups[offer.service.id], context, false)

    %{
      total: length(ordered),
      matched: length(matches),
      categories: categories,
      items: items,
      offset: offset,
      remaining: max(0, length(matches) - offset - length(items))
    }
  end

  defp name(service), do: service.public_name || service.name

  defp service_card([first | _] = offers, context, detail?) do
    item = first.service

    card = %{
      id: item.id,
      name: name(item),
      terms: fingerprint(offers),
      category: category(first),
      conditions: conditions(offers, context.from_price),
      any_allowed: context.any and Enum.any?(offers, &(&1.performer.id not in context.excluded)),
      gallery:
        if(detail?,
          do: item.gallery,
          else: Enum.take(item.gallery, 1)
        )
    }

    if detail? do
      Map.merge(card, %{
        public_description: item.public_description,
        public_description_html: item.public_description_html
      })
    else
      card
    end
  end

  # A change marker for navigation only. Booking still requires a fresh signed offer.
  defp fingerprint(offers) do
    offers
    |> Enum.map(
      &{&1.branch.id, &1.service.id, &1.performer.id, &1.price_minor, &1.currency,
       &1.duration_minutes}
    )
    |> Enum.sort()
    |> :erlang.term_to_binary()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.url_encode64(padding: false)
  end

  defp conditions(offers, from?) do
    {short, long} = Enum.min_max(Enum.map(offers, & &1.duration_minutes))

    prices =
      offers
      |> Enum.group_by(& &1.currency, & &1.price_minor)
      |> Enum.map(fn {currency, values} ->
        min = values |> Enum.reject(&is_nil/1) |> Enum.min(fn -> nil end)

        %{
          currency: currency,
          price_minor: min,
          kind:
            cond do
              is_nil(min) -> "unknown"
              min == 0 -> "free"
              from? -> "from"
              true -> "exact"
            end
        }
      end)

    %{prices: prices, min_minutes: short, max_minutes: long}
  end

  defp booking_card(org, [%{branch: branch} | _] = offers, content) do
    case Ritmica.Catalog.booking_card(org, offers) do
      %{phone: phone, has_logo: has_logo, has_location_logo: has_location_logo, links: links} ->
        %{
          links:
            links
            |> Map.put(:yandex, yandex_link(content, branch, links.yandex))
            |> Map.reject(fn {_, url} -> is_nil(url) end),
          phone: phone && Ritmica.Publication.ContactLinks.phone_href(phone),
          has_location_logo: has_location_logo,
          has_logo: has_logo == true
        }

      _ ->
        nil
    end
  end

  defp yandex_link(%{"address_visible" => false}, _, _), do: nil

  defp yandex_link(_, branch, url) do
    if BookingOptions.has_address?(branch) do
      fallback = branch[:map_url]

      url ||
        if(Ritmica.Organizations.LocationDetails.map_provider(fallback) == :yandex, do: fallback)
    end
  end
end
