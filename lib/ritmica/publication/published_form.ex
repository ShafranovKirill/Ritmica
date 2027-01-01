defmodule Ritmica.Publication.PublishedForm do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Catalog, OrganizationStorage, Repo, SiteAddresses}
  alias Ritmica.Access.Forms
  alias Ritmica.Publication.ConditionalPaths
  alias Ritmica.Publication.{IndividualScenario, PublicCache}
  alias Ritmica.Scheduling.PublicSessions
  alias Ritmica.Publication.BookingFlow
  defdelegate limit_catalog(catalog, content), to: Ritmica.Publication.BookingOptions
  defdelegate branch?(content, id), to: Ritmica.Publication.BookingOptions
  def catalog_for_content(_org, catalog, content), do: BookingFlow.catalog(catalog, content)

  defdelegate current(org, selector \\ :default_path), to: Forms
  defdelegate active(org, selector), to: Forms
  defdelegate published?(org), to: Forms
  defdelegate required?(org), to: Forms
  defdelegate primary_form_id(org), to: Forms

  def with_version(ref, {:catalog_read, callback}),
    do: PublicCache.read(fn -> with_version(ref, callback) end)

  def with_version(ref, callback) do
    Forms.with_version(ref, fn org, page, version ->
      Ritmica.Publication.Relations.rows(
        [version],
        :live_version,
        {:form, page.id},
        :publication_version
      )

      callback.(org, page, version)
    end)
  end

  defdelegate reference(ref), to: Forms
  defdelegate allow_display(content, mode, origin), to: Forms
  defdelegate return_to(slug, content, url, page \\ nil), to: Forms
  defdelegate permanent_path(slug, page \\ nil), to: Forms

  # The legacy catalog can exist before a form is published. It has no
  # page selector, so respect every live restriction for the same branch.
  def legacy_catalog(slug, read \\ fn _, catalog -> {:ok, catalog} end) do
    with {:ok, org} <- Forms.public_organization(slug) do
      OrganizationStorage.for_organization(org.id, fn context ->
        Repo.with_organization(context, fn ->
          with :ok <- Forms.allow_public(org.id),
               {:ok, catalog} <- PublicCache.catalog(org.id, org.slug) do
            hidden =
              for {_, version} <- Repo.all(Forms.published_versions(org.id)),
                  version.content["address_visible"] == false,
                  do: version.content

            offers =
              for offer <- catalog.offerings do
                if not Ritmica.Publication.BookingOptions.has_address?(offer.branch) or
                     Enum.any?(hidden, &branch?(&1, offer.branch.id)),
                   do: Ritmica.Publication.BookingOptions.hide_address(offer),
                   else: offer
              end

            read.(org, %{catalog | offerings: offers})
          end
        end)
      end)
    end
  end

  # A closed page exposes only its own public contact fields. No form,
  # booking token or alternative location is returned by this read.
  def unavailable_location(slug, path) do
    with {:ok, org} <- Forms.public_organization(slug),
         {:ok, %{branch_id: id}} <- SiteAddresses.resolve_branch_path(org.id, path) do
      OrganizationStorage.for_organization(org.id, fn context ->
        Repo.with_organization(context, fn ->
          with :ok <- Forms.allow_public(org.id),
               [{_, version}] <-
                 Forms.published_versions(org.id)
                 |> where(
                   [_, v],
                   fragment("?->'branch_ids' = jsonb_build_array(?::bigint)", v.content, ^id)
                 )
                 |> limit(2)
                 |> Repo.all(),
               true <- version.content["booking_page"],
               {:ok, %{offerings: []} = empty} <- catalog(org, version.content) do
            card =
              Ritmica.Organizations.booking_location(org.id, id, false)
              |> Map.take([:name, :phone, :address, :booking_visible, :translations])
              |> Map.put(:booking_english, empty[:booking_english])

            {:ok,
             if(version.content["address_visible"] == false,
               do: %{card | address: nil},
               else: card
             )}
          else
            _ -> {:error, :not_found}
          end
        end)
      end)
    end
  end

  def booking_locations(slug), do: PublicCache.read(fn -> locations(slug) end)

  defp locations(slug) do
    with {:ok, org} <- Forms.public_organization(slug) do
      OrganizationStorage.for_organization(org.id, fn context ->
        Repo.with_organization(context, fn ->
          with :ok <- Forms.allow_public(org.id),
               {:ok, catalog} <- PublicCache.catalog(org.id, org.slug) do
            primary = primary_form_id(org.id)
            paths = Map.new(SiteAddresses.branch_paths_for(org.id), &{&1.branch_id, &1.path})

            locations =
              org.id
              |> Forms.published_versions()
              |> order_by([p], asc: p.id)
              |> Repo.all()
              |> Enum.flat_map(fn {page, version} ->
                for %{branch: branch} <-
                      catalog_for_content(org.id, catalog, version.content).offerings,
                    path = paths[branch.id] do
                  %{branch: branch, path: "/" <> path, primary?: page.id == primary}
                end
              end)
              |> Enum.sort_by(&{not &1.primary?, &1.branch.name, &1.branch.id})
              |> Enum.uniq_by(& &1.branch.id)

            {:ok,
             %{
               name: org.name,
               translations: catalog[:translations],
               booking_english: catalog[:booking_english],
               locations: locations
             }}
          end
        end)
      end)
    end
  end

  def with_form(ref, callback) do
    with_version(ref, fn org, _, version ->
      callback.(org, version.id, version.content)
    end)
  end

  def form(ref, mode, origin, preselection \\ %{}) do
    with_version(
      ref,
      {:catalog_read,
       fn org, page, version ->
         content = version.content
         branch_id = branch_id(ref)
         root? = primary_selector?(ref)

         with {:ok, preselection} <- pin_branch(preselection, branch_id) do
           form_content(org, page, version, content, branch_id, root?, mode, origin, preselection)
         end
       end}
    )
  end

  defp form_content(org, page, version, content, branch_id, root?, mode, origin, preselection) do
    with :ok <- allow_display(content, mode, origin),
         {:ok, catalog} <- catalog(org, content),
         {:ok, preselection} <- default_branch(catalog.offerings, branch_id, root?, preselection),
         {:ok, selection} <- form_selection(org.id, catalog.offerings, content, preselection) do
      configuration =
        PublicCache.configuration(version, branch_id, fn -> public_configuration(content) end)

      form = form_state(org, page.id, content, catalog, selection, configuration, version.id)

      {:ok,
       Map.merge(form, %{
         business_mode: org.mode,
         schema_version: version.schema_version,
         version_number: version.number,
         url: form_url(org, page, content, branch_id),
         session: PublicSessions.selected_session(org.id, selection),
         login_methods: Ritmica.Publication.LoginMethods.login_methods(content),
         frame_ancestors: content["origins"]
       })}
    end
  end

  def preview_form(org, page, content, catalog, raw) do
    with {:ok, selection} <- form_selection(org.id, catalog.offerings, content, raw) do
      {:ok,
       form_state(
         org,
         page.id,
         content,
         catalog,
         selection,
         public_configuration(content),
         page.revision
       )
       |> Map.put(:business_mode, org.mode)}
    end
  end

  defp form_state(org, id, content, catalog, selection, configuration, version) do
    %{
      form_id: id,
      form_type: content["form_type"] || "legacy",
      version: version,
      groups: :group_classes in org.enabled_blocks,
      group_branch_ids: ConditionalPaths.booking_branches(org, content, catalog.offerings),
      content: scoped_configuration(configuration, catalog.offerings),
      catalog: catalog,
      preselection: selection,
      locked: IndividualScenario.locked(content),
      locations:
        IndividualScenario.locations(content, location_offers(org.mode, catalog.offerings)),
      restricted: get_in(content, ["target_link", "mode"]) == "fixed",
      prepayment: ConditionalPaths.policies(org.id, content, catalog.offerings),
      passes: :passes_and_gift_cards in org.enabled_blocks,
      available_login_methods: available_login_methods(org.id, content)
    }
  end

  defp location_offers(:master, offers),
    do: Enum.filter(offers, &Ritmica.Publication.BookingOptions.has_address?(&1.branch))

  defp location_offers(_, offers), do: offers

  # Version configuration is cached, live assignments are not part of its key.
  defp scoped_configuration(%{"individual" => scenario} = config, offers) do
    by_branch = Enum.group_by(offers, &to_string(&1.branch.id), & &1.performer.id)
    visible = MapSet.new(offers, & &1.performer.id)

    exclusions =
      for {key, ids} <- scenario["excluded_any_by_branch"] || %{},
          staff = by_branch[key],
          into: %{} do
        {key, Enum.filter(ids, &(&1 in staff))}
      end

    scenario =
      scenario
      |> Map.put("excluded_any_by_branch", exclusions)
      |> Map.put(
        "excluded_any_ids",
        Enum.filter(scenario["excluded_any_ids"] || [], &MapSet.member?(visible, &1))
      )

    Map.put(config, "individual", scenario)
  end

  defp scoped_configuration(config, _), do: config

  def public_configuration(content) do
    content
    |> Map.put("terminology", Map.take(content["theme"] || %{}, ~w(performers services)))
    |> put_in(["theme", "button_ink"], Ritmica.Publication.Branding.ink(content["theme"] || %{}))
    |> Map.drop(~w(origins telegram legacy_booking_api))
    |> IndividualScenario.public_content()
    |> put_branding()
  end

  defp branch_id({_, {:branch, _, id}, _}), do: id
  defp branch_id(_), do: nil

  defp primary_selector?({_, :primary, _}), do: true
  defp primary_selector?({_, {:branch, :primary, _}, _}), do: true
  defp primary_selector?(_), do: false

  defp form_url(org, page, content, branch_id) when is_integer(branch_id) do
    SiteAddresses.branch_url(org.id, branch_id) ||
      base_url() <> Forms.scoped_path(org.slug, page, content)
  end

  defp form_url(org, page, content, nil),
    do: base_url() <> Forms.scoped_path(org.slug, page, content)

  defp pin_branch(raw, nil), do: {:ok, raw}

  defp pin_branch(raw, branch_id) when is_map(raw) do
    case Map.get(raw, "branch_id") do
      nil ->
        {:ok, Map.put(raw, "branch_id", branch_id)}

      value ->
        case Ecto.Type.cast(:id, value) do
          {:ok, ^branch_id} -> {:ok, Map.put(raw, "branch_id", branch_id)}
          _ -> {:error, :invalid_preselection}
        end
    end
  end

  defp pin_branch(_, _), do: {:error, :invalid_preselection}

  defp default_branch(offerings, nil, true, selection) do
    case offerings |> Enum.map(& &1.branch.id) |> Enum.uniq() do
      [id] -> {:ok, Map.put_new(selection, "branch_id", id)}
      _ -> {:ok, selection}
    end
  end

  defp default_branch(_, _, _, selection), do: {:ok, selection}

  def form_selection(org, offerings, %{"form_type" => "classic"} = content, raw) do
    if Map.has_key?(raw, "session_id") do
      {:error, :invalid_preselection}
    else
      defaults =
        case content["paths"] do
          ["preselected" | _] ->
            (get_in(content, ["blocks", "booking"]) || %{})
            |> Map.take(~w(service_id performer_id))
            |> Map.filter(fn {_, value} -> not is_nil(value) end)

          _ ->
            %{}
        end

      case selection(org, offerings, Map.merge(defaults, raw)) do
        {:error, :invalid_preselection} when map_size(defaults) > 0 ->
          selection(org, offerings, raw)

        result ->
          result
      end
    end
  end

  def form_selection(
        org,
        offerings,
        %{"form_type" => "custom"} = content,
        %{"session_id" => _} = raw
      ) do
    if ConditionalPaths.group?(content),
      do: selection(org, offerings, Map.merge(raw, IndividualScenario.locked(content))),
      else: {:error, :invalid_preselection}
  end

  def form_selection(org, offerings, content, raw) do
    if IndividualScenario.active(content) do
      case selection(org, offerings, IndividualScenario.preselection(content, raw)) do
        {:error, :invalid_preselection} when map_size(raw) > 0 ->
          selection(org, offerings, Map.merge(raw, IndividualScenario.locked(content)))

        result ->
          result
      end
    else
      selection(org, offerings, raw)
    end
  end

  def catalog(%{id: _, slug: _, name: _} = org, content) do
    with {:ok, catalog} <- PublicCache.catalog(org.id, org.slug) do
      {:ok, catalog_for_content(org.id, %{catalog | name: org.name}, content)}
    end
  end

  def catalog(slug, content) do
    with {:ok, catalog} <- Catalog.public_catalog(slug) do
      {:ok, limit_catalog(catalog, content)}
    end
  end

  def selection(org, offerings, raw) when is_map(raw) do
    with {time, ids} <- Map.pop(raw, "starts_at"),
         {:ok, raw} <- cast_selection(ids, BookingFlow.keys()),
         {:ok, starts_at} <- preselection_time(raw, time),
         :ok <- BookingFlow.check(offerings, raw, session_fields(org, raw)) do
      case raw do
        %{"branch_id" => branch, "session_id" => session} ->
          Ritmica.Publication.Relations.rows(
            [%{id: session}],
            :selected_classes,
            {:location, branch},
            :session
          )

        %{"branch_id" => branch, "service_id" => service} ->
          Ritmica.Publication.Relations.rows(
            [%{id: service}],
            :location_services,
            {:location, branch},
            :service
          )

        _ ->
          :ok
      end

      {:ok, if(starts_at, do: Map.put(raw, "starts_at", starts_at), else: raw)}
    else
      _ -> {:error, :invalid_preselection}
    end
  end

  def selection(_, _, _), do: {:error, :invalid_preselection}

  def branch_path(organization_id, branch_id) do
    case SiteAddresses.branch_path(organization_id, branch_id) do
      nil -> nil
      path -> "/" <> path
    end
  end

  def permanent_url(slug, page \\ nil), do: base_url() <> permanent_path(slug, page)

  def address_url(address, %{slug: "form"}), do: address

  def address_url(address, %{slug: slug}),
    do: String.replace_suffix(address, "/form", "/f/" <> slug)

  defdelegate base_url(), to: Ritmica.PublicURL

  defp put_branding(%{"branding" => true} = config) do
    Map.put(config, "signature", %{
      text: "В партнерстве с Ritmica",
      url: Application.get_env(:ritmica, :branding_url, "https://ritmica.local")
    })
  end

  defp put_branding(config), do: config

  defdelegate available_login_methods(org, content), to: Ritmica.Publication.LoginMethods

  defp preselection_time(_, nil), do: {:ok, nil}

  defp preselection_time(%{"branch_id" => _, "service_id" => _} = ids, time)
       when is_binary(time) do
    with false <- Map.has_key?(ids, "session_id"),
         {:ok, time, _} <- DateTime.from_iso8601(time) do
      {:ok, DateTime.to_iso8601(time)}
    end
  end

  defp preselection_time(_, _), do: {:error, :invalid_preselection}

  defp cast_selection(raw, keys) do
    if Map.keys(raw) -- keys == [] do
      Enum.reduce_while(raw, {:ok, %{}}, fn {key, value}, {:ok, fields} ->
        case Ecto.Type.cast(:id, value) do
          {:ok, id} when id > 0 and id <= 9_223_372_036_854_775_807 and is_integer(id) ->
            {:cont, {:ok, Map.put(fields, key, id)}}

          _ ->
            {:halt, {:error, :invalid_preselection}}
        end
      end)
    else
      {:error, :invalid_preselection}
    end
  end

  defp session_fields(org, %{"session_id" => id}), do: PublicSessions.online(org, id)
  defp session_fields(_, _), do: nil
end
