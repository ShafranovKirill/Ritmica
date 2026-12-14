defmodule Ritmica.Publication.PublishedForm do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Catalog, OrganizationStorage, Repo, SiteAddresses}
  alias Ritmica.Organizations.Organization
  alias Ritmica.Publication.ConditionalPaths
  alias Ritmica.Publication.{IndividualScenario, Page, PublicCache, Version}
  alias Ritmica.Scheduling.{Scope, Session}

  def current(org, selector \\ :default_path) do
    with {:ok, _, version} <- active(org, selector),
         do: {:ok, version.id, version.content}
  end

  def active(org, selector) do
    {selector, branch_id} =
      case selector do
        {:branch, base, id} -> {base, id}
        value -> {value, nil}
      end

    query = published_versions(org)

    {selector, link} =
      case selector do
        {:link, base, key} -> {base, key}
        base -> {base, nil}
      end

    query =
      case selector do
        :default_path ->
          where(query, [p], p.default_path)

        {:id, id} ->
          where(query, [p], p.id == ^id)

        {:slug, slug} ->
          where(query, [p], p.slug == ^slug)

        :primary ->
          if is_nil(branch_id) do
            primary_id = primary_form_id(org)
            where(query, [p], p.id == ^primary_id)
          else
            query
          end
      end

    candidates =
      if branch_id && selector == :primary do
        primary_id = primary_form_id(org)

        query
        |> Repo.all()
        |> Enum.sort_by(fn {page, _} -> {page.id != primary_id, page.id} end)
      else
        List.wrap(Repo.one(query))
      end

    Enum.find_value(candidates, {:error, :not_found}, fn
      {page, version} when is_binary(link) ->
        with {:ok, content} <- IndividualScenario.scope_link(version.content, link),
             :ok <- branch_allowed(content, branch_id) do
          {:ok, page, %{version | content: branch_content(content, branch_id)}}
        else
          _ -> nil
        end

      {page, version} ->
        with :ok <- branch_allowed(version.content, branch_id) do
          {:ok, page, %{version | content: branch_content(version.content, branch_id)}}
        else
          _ -> nil
        end
    end)
  end

  defp published_versions(org) do
    from(p in Page,
      join: v in Version,
      on: p.version_id == v.id and p.id == v.form_id,
      where: p.organization_id == ^org and is_nil(p.archived_at),
      select: {struct(p, [:id, :slug, :default_path]), v}
    )
  end

  def published?(org) do
    Repo.exists?(published_versions(org))
  end

  def booking_locations(slug) do
    with {:ok, org} <- Scope.public_organization(slug) do
      OrganizationStorage.for_organization(org.id, fn context ->
        Repo.with_organization(context, fn ->
          with :ok <- Scope.allow_public(org.id),
               {:ok, catalog} <- PublicCache.catalog(org.id, org.slug) do
            primary = primary_form_id(org.id)
            paths = Map.new(SiteAddresses.branch_paths_for(org.id), &{&1.branch_id, &1.path})

            locations =
              org.id
              |> published_versions()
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

            {:ok, %{name: org.name, locations: locations}}
          end
        end)
      end)
    end
  end

  def required?(org) do
    case current(org) do
      {:ok, _, content} -> content["contact_required"]
      _ -> false
    end
  end

  def primary_form_id(organization_id) do
    route =
      Repo.one(
        from(r in "organization_routes",
          prefix: "platform",
          where: r.organization_id == ^organization_id,
          select: {r.source, r.primary_form_id}
        )
      )

    case route do
      {"studio", id} -> id
      _ -> Repo.get!(Organization, organization_id).primary_form_id
    end
  end

  def with_form(ref, callback) do
    with_version(ref, fn org, _, version ->
      callback.(org, version.id, version.content)
    end)
  end

  def with_version(ref, callback) do
    {slug, selector, origin} = reference(ref)

    with {:ok, org} <- Scope.public_organization(slug) do
      OrganizationStorage.for_organization(org.id, fn context ->
        Repo.with_organization(context, fn ->
          with :ok <- Scope.allow_public(org.id),
               {:ok, page, version} <- active(org.id, selector),
               :ok <- allow_display(version.content, "page", origin) do
            callback.(org, page, version)
          end
        end)
      end)
    end
  end

  defp branch_allowed(_, nil), do: :ok

  defp branch_allowed(content, branch_id) do
    if branch?(content, branch_id), do: :ok, else: {:error, :not_found}
  end

  defp branch_content(content, nil), do: content
  defp branch_content(content, branch_id), do: Map.put(content, "branch_ids", [branch_id])

  def reference({slug, selector, origin}), do: {slug, selector, origin}
  def reference({slug, origin}), do: {slug, :default_path, origin}
  def reference(slug), do: {slug, :default_path, nil}

  def form(ref, mode, origin, preselection \\ %{}) do
    with_version(ref, fn org, page, version ->
      content = version.content
      branch_id = branch_id(ref)
      root? = primary_selector?(ref)

      with {:ok, preselection} <- pin_branch(preselection, branch_id) do
        form_content(org, page, version, content, branch_id, root?, mode, origin, preselection)
      end
    end)
  end

  defp form_content(org, page, version, content, branch_id, root?, mode, origin, preselection) do
    with :ok <- allow_display(content, mode, origin),
         {:ok, catalog} <- catalog(org, content),
         {:ok, preselection} <- default_branch(catalog.offerings, branch_id, root?, preselection),
         {:ok, selection} <- form_selection(org.id, catalog.offerings, content, preselection) do
      configuration =
        PublicCache.configuration(version, branch_id, fn -> public_configuration(content) end)

      {:ok,
       %{
         form_id: page.id,
         form_type: content["form_type"] || "legacy",
         schema_version: version.schema_version,
         version: version.id,
         version_number: version.number,
         groups: :group_classes in org.enabled_blocks,
         group_branch_ids: ConditionalPaths.booking_branches(org, content, catalog.offerings),
         url: form_url(org, page, content, branch_id),
         content: configuration,
         catalog: catalog,
         preselection: selection,
         locked: IndividualScenario.locked(content),
         locations: IndividualScenario.locations(content, catalog.offerings),
         restricted: get_in(content, ["target_link", "mode"]) == "fixed",
         session: selected_session(org.id, selection),
         prepayment: ConditionalPaths.policies(org.id, content, catalog.offerings),
         passes: :passes_and_gift_cards in org.enabled_blocks,
         login_methods: login_methods(content),
         available_login_methods: available_login_methods(org.id, content),
         frame_ancestors: content["origins"]
       }}
    end
  end

  def public_configuration(content) do
    content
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
      base_url() <> scoped_path(org.slug, page, content)
  end

  defp form_url(org, page, content, nil),
    do: base_url() <> scoped_path(org.slug, page, content)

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

  def catalog(%Organization{} = org, content) do
    with {:ok, catalog} <- PublicCache.catalog(org.id, org.slug) do
      {:ok, catalog_for_content(org.id, %{catalog | name: org.name}, content)}
    end
  end

  def catalog(slug, content) do
    with {:ok, catalog} <- Catalog.public_catalog(slug) do
      {:ok, limit_catalog(catalog, content)}
    end
  end

  def catalog_for_content(_org, catalog, content) do
    catalog = limit_catalog(catalog, content)

    if content["form_type"] == "classic" do
      %{
        catalog
        | offerings: Enum.reject(catalog.offerings, &(&1.service[:service_type] == "group"))
      }
    else
      catalog
    end
  end

  def compact_catalog(catalog) do
    offers = catalog.offerings

    %{
      slug: catalog.slug,
      name: catalog.name,
      branches: catalog_entities(offers, :branch),
      categories: catalog_entities(offers, :category),
      services:
        catalog_entities(offers, :service)
        |> Enum.map(&Map.drop(&1, [:gallery, :public_description, :public_description_html])),
      performers:
        catalog_entities(offers, :performer) |> Enum.map(&Map.delete(&1, :public_description)),
      offers:
        Enum.map(offers, fn offer ->
          [
            offer.branch.id,
            get_in(offer, [:category, :id]),
            offer.service.id,
            offer.performer.id,
            offer.duration_minutes,
            offer.price_minor,
            offer.currency,
            Map.get(offer, :inherits_price, false)
          ]
        end)
    }
  end

  def catalog_detail(catalog, type, id, branch) do
    field = if type == "service", do: :service, else: :performer

    result =
      Enum.find_value(catalog.offerings, fn offer ->
        item = Map.fetch!(offer, field)
        if item.id == id and offer.branch.id == branch, do: item
      end)

    cond do
      field == :service && result ->
        photo =
          Repo.one(
            from(s in Ritmica.Catalog.Service, where: s.id == ^result.id, select: s.photo_data)
          )

        {:ok,
         result
         |> Map.drop([:public_description_html])
         |> Map.merge(%{
           photo_data: photo,
           description_html:
             Ritmica.Catalog.StaffDescription.html(
               result[:public_description_html] || result.public_description
             )
         })}

      field == :performer && result ->
        {:ok,
         Map.put(
           result,
           :description_html,
           Ritmica.Catalog.StaffDescription.html(result.public_description)
         )}

      true ->
        Ritmica.Access.found(result)
    end
  end

  defp catalog_entities(offers, key) do
    offers |> Enum.map(&Map.fetch!(&1, key)) |> Enum.reject(&is_nil/1) |> Enum.uniq_by(& &1.id)
  end

  def limit_catalog(catalog, content) do
    %{
      catalog
      | offerings:
          Enum.filter(catalog.offerings, fn offer ->
            branch?(content, offer.branch.id) and IndividualScenario.allows?(content, offer)
          end)
    }
  end

  def branch?(%{"branch_ids" => [_ | _] = ids}, id), do: id in ids
  def branch?(_, _), do: true

  def selection(org, offerings, raw) when is_map(raw) do
    types = %{"branch_id" => :branch, "service_id" => :service, "performer_id" => :performer}

    with {time, ids} <- Map.pop(raw, "starts_at"),
         {:ok, raw} <- cast_selection(ids, Map.keys(types) ++ ["session_id"]),
         {:ok, starts_at} <- preselection_time(raw, time),
         {:ok, match_fields} <- session_match(org, raw),
         true <- match_fields == %{} or Enum.any?(offerings, &matches?(&1, types, match_fields)) do
      {:ok, if(starts_at, do: Map.put(raw, "starts_at", starts_at), else: raw)}
    else
      _ -> {:error, :invalid_preselection}
    end
  end

  def selection(_, _, _), do: {:error, :invalid_preselection}

  def allow_display(_content, "page", nil), do: :ok

  def allow_display(content, mode, origin) when mode in ["inline", "modal", "page"] do
    if origin in content["origins"], do: :ok, else: {:error, :origin_forbidden}
  end

  def allow_display(_, _, _), do: {:error, :origin_forbidden}

  def return_to(slug, content, url, page \\ nil) do
    path = scoped_path(slug, page, content)

    cond do
      url in [nil, path, base_url() <> path] ->
        {:ok, path}

      is_binary(url) and
          (known_target_path?(url, slug, page, content) or
             SiteAddresses.known_branch_path?(slug, url)) ->
        {:ok, url}

      is_binary(url) and byte_size(url) <= 2048 and safe_url?(url) and
          origin_of(url) in content["origins"] ->
        {:ok, url}

      true ->
        {:error, :invalid_return}
    end
  end

  defp scoped_path(slug, page, %{"target_key" => key}),
    do: permanent_path(slug, page) <> "/l/" <> key

  defp scoped_path(slug, page, _), do: permanent_path(slug, page)

  defp known_target_path?(url, slug, page, content) do
    links = get_in(IndividualScenario.active(content) || %{}, ["links"]) || %{}

    Enum.any?(Map.keys(links), fn key ->
      url == scoped_path(slug, page, %{"target_key" => key})
    end)
  end

  def permanent_path(slug, page \\ nil)

  def permanent_path(slug, %Page{slug: form_slug}) when form_slug != "form",
    do: "/public/" <> slug <> "/f/" <> form_slug

  def permanent_path(slug, _), do: "/public/" <> slug <> "/form"

  def branch_path(organization_id, branch_id) do
    case SiteAddresses.branch_path(organization_id, branch_id) do
      nil -> nil
      path -> "/" <> path
    end
  end

  def permanent_url(slug, page \\ nil), do: base_url() <> permanent_path(slug, page)

  def address_url(address, %Page{slug: "form"}), do: address

  def address_url(address, %Page{slug: slug}),
    do: String.replace_suffix(address, "/form", "/f/" <> slug)

  def base_url, do: Application.get_env(:ritmica, :public_base_url, "https://ritmica.local")

  def canonical_host?(host) do
    host = String.downcase(host)
    canonical = String.downcase(URI.parse(base_url()).host || "")

    host == canonical or
      host in Application.get_env(:ritmica, :public_request_hosts, [])
  end

  def subdomain_slug(host, legacy? \\ true) when is_binary(host) do
    SiteAddresses.resolve(String.downcase(host), legacy?)
  end

  def normalize_origin(value) when is_binary(value) do
    if String.valid?(value) do
      value = String.trim(value)

      with true <- safe_url?(value),
           {:ok, %URI{path: nil, query: nil, fragment: nil}} <- URI.new(value) do
        origin_of(value)
      else
        _ -> nil
      end
    end
  end

  def normalize_origin(_), do: nil

  def origin_of(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: "https", host: host, userinfo: nil, port: port}} when is_binary(host) ->
        labels = String.split(host, ".")

        dns_name? =
          byte_size(host) <= 253 and
            Enum.all?(
              labels,
              &(byte_size(&1) <= 63 and Regex.match?(~r/\A[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\z/i, &1))
            )

        if dns_name? and (is_nil(port) or port in 1..65_535) do
          "https://" <> String.downcase(host) <> if(port in [nil, 443], do: "", else: ":#{port}")
        end

      _ ->
        nil
    end
  end

  def safe_url?(url), do: not Regex.match?(~r/[\s\\\x00-\x1f\x7f]/u, url)

  defp put_branding(%{"branding" => true} = config) do
    Map.put(config, "signature", %{
      text: "Сделано с помощью Ritmica",
      url: Application.get_env(:ritmica, :branding_url, "https://ritmica.local")
    })
  end

  defp put_branding(config), do: config

  defp login_methods(content) do
    guest = if content["contact_required"], do: [], else: ["guest"]
    telegram = if content["telegram"], do: ["telegram"], else: []
    email = if content["email_login"], do: ["email"], else: []
    guest ++ Enum.filter(~w(vk call sms), &(content[&1] != false)) ++ telegram ++ email
  end

  def available_login_methods(org, content) do
    Enum.filter(login_methods(content), fn
      "guest" -> true
      method -> Ritmica.ClientLogin.configured?(org, method)
    end)
  end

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

  defp selected_session(org, %{"session_id" => id}) do
    Repo.one(
      from(s in Session,
        join: series in Ritmica.Scheduling.Series,
        on: series.id == s.series_id and series.kind == :group,
        where: s.organization_id == ^org and s.id == ^id,
        select: map(s, [:starts_at, :branch_id, :service_id, :performer_id])
      )
    )
  end

  defp selected_session(_, _), do: nil

  defp session_match(org, %{"session_id" => id} = raw) do
    case Repo.one(
           from(s in Session,
             join: series in Ritmica.Scheduling.Series,
             on: series.id == s.series_id and series.kind == :group,
             where:
               s.organization_id == ^org and s.id == ^id and
                 is_nil(s.cancelled_at) and s.public_booking_mode == :online
           )
         ) do
      %Session{} = session ->
        fields = %{
          "branch_id" => session.branch_id,
          "service_id" => session.service_id,
          "performer_id" => session.performer_id
        }

        if Map.merge(fields, Map.delete(raw, "session_id")) == fields,
          do: {:ok, fields},
          else: {:error, :invalid_preselection}

      nil ->
        {:error, :invalid_preselection}
    end
  end

  defp session_match(_, raw), do: {:ok, raw}

  defp matches?(offer, types, fields) do
    Enum.all?(fields, fn {key, id} -> offer[Map.fetch!(types, key)].id == id end)
  end
end
