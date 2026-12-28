defmodule Ritmica.Access.Forms do
  @moduledoc "Resolve the current published version, origin, branch and allowed return path."
  import Ecto.Query
  alias Ritmica.{Access, Repo, OrganizationStorage}
  alias Ritmica.Access.Company
  alias Ritmica.Access.Forms.{Page, Version, Address}

  def public_organization(slug), do: organization(slug, [:id, :slug, :name, :enabled_blocks])

  defp organization(slug, fields) when is_binary(slug) do
    query = from(c in Company, select: map(c, ^fields))
    Access.found(Repo.get_by(query, slug: slug |> String.trim() |> String.downcase()))
  end

  defp organization(_, _), do: {:error, :not_found}

  def allow_public(id) do
    case Ritmica.Blocks.lock_organization(id, "FOR SHARE") do
      %{catalog_public: true, enabled_blocks: blocks} ->
        if :online_booking in blocks, do: :ok, else: {:error, :block_disabled}

      _ ->
        {:error, :not_found}
    end
  end

  def default_page(org),
    do: Access.found(Repo.get_by(Page, organization_id: org, default_path: true))

  def scenario(%{"form_type" => "custom", "individual" => %{} = scenario}), do: scenario
  def scenario(_), do: nil

  def scope_link(content, key) do
    case get_in(scenario(content) || %{}, ["links", key]) do
      nil -> {:error, :not_found}
      link -> {:ok, Map.merge(content, %{"target_link" => link, "target_key" => key})}
    end
  end

  def branch?(%{"branch_ids" => [_ | _] = ids}, id), do: id in ids
  def branch?(_, _), do: true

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

    # Check live visibility in the same statement as the published version.
    query =
      if branch_id do
        from([p, _] in query,
          join: b in Ritmica.Access.Branch,
          on: b.organization_id == p.organization_id and b.id == ^branch_id,
          where: fragment("coalesce((to_jsonb(?) ->> 'booking_visible')::boolean,true)", b)
        )
      else
        query
      end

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
        |> restrict_exact(branch_id, primary_id, Ritmica.PublicURL.demo_form_id(org, branch_id))
      else
        List.wrap(Repo.one(query))
      end

    Enum.find_value(candidates, {:error, :not_found}, fn
      {page, version} when is_binary(link) ->
        with {:ok, content} <- scope_link(version.content, link),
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

  # A missing target on the local page must not fall through to a network link.
  defp restrict_exact(candidates, id, primary_id, binding) do
    case Enum.filter(candidates, fn {_, version} -> version.content["branch_ids"] == [id] end) do
      [] -> Enum.sort_by(candidates, fn {page, _} -> {page.id != primary_id, page.id} end)
      [exact] -> [exact]
      # An explicitly selected primary resolves a tie. Never infer one from insertion order.
      multiple -> Enum.filter(multiple, fn {page, _} -> page.id == (binding || primary_id) end)
    end
  end

  def published_versions(org) do
    from(p in Page,
      join: v in Version,
      on: p.version_id == v.id and p.id == v.form_id and p.organization_id == v.organization_id,
      where: p.organization_id == ^org and is_nil(p.archived_at),
      select: {struct(p, [:id, :slug, :default_path]), v}
    )
  end

  def published?(org) do
    Repo.exists?(published_versions(org))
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
      {"studio", id} ->
        id

      _ ->
        Repo.get!(select(Company, [c], %{primary_form_id: c.primary_form_id}), organization_id).primary_form_id
    end
  end

  def with_version(ref, callback) do
    {slug, selector, origin} = reference(ref)

    with {:ok, org} <- organization(slug, [:id, :slug, :name, :enabled_blocks, :mode]) do
      OrganizationStorage.for_organization(org.id, fn context ->
        Repo.with_organization(context, fn ->
          with :ok <- allow_public(org.id),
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
             known_branch_path?(slug, url)) ->
        {:ok, url}

      is_binary(url) and byte_size(url) <= 2048 and Ritmica.URLOrigin.safe_url?(url) and
          Ritmica.URLOrigin.origin_of(url) in content["origins"] ->
        {:ok, url}

      true ->
        {:error, :invalid_return}
    end
  end

  def scoped_path(slug, page, %{"target_key" => key}),
    do: permanent_path(slug, page) <> "/l/" <> key

  def scoped_path(slug, page, _), do: permanent_path(slug, page)

  defp known_target_path?(url, slug, page, content) do
    links = get_in(scenario(content) || %{}, ["links"]) || %{}

    Enum.any?(Map.keys(links), fn key ->
      url == scoped_path(slug, page, %{"target_key" => key})
    end)
  end

  def permanent_path(slug, page \\ nil)

  def permanent_path(slug, %{slug: form_slug}) when form_slug != "form",
    do: Ritmica.PublicURL.form_path(slug, form_slug)

  def permanent_path(slug, _), do: Ritmica.PublicURL.form_path(slug)

  def branch_path(organization_id, branch_id) do
    query =
      from(p in "organization_branch_paths",
        prefix: "platform",
        where: p.organization_id == ^organization_id and p.branch_id == ^branch_id,
        select: p.path
      )

    Repo.one(query)
  end

  def branch_url(organization_id, branch_id) do
    if Ritmica.PublicURL.local?() do
      local_url(organization_id, {:branch, :primary, branch_id})
    else
      with path when is_binary(path) <- branch_path(organization_id, branch_id),
           %Address{host: host} <-
             Repo.get_by(Address, organization_id: organization_id, permanent: true) do
        "https://#{host}/#{path}"
      end
    end
  end

  def local_url(org, :primary) do
    case primary_form_id(org) do
      nil -> local_url(org, :default_path)
      id -> local_url(org, {:id, id})
    end
  end

  def local_url(org, selector) do
    with {:ok, page, _} <- active(org, selector),
         %Company{slug: slug} <- Repo.get(Company, org) do
      base_url() <> permanent_path(slug, page)
    else
      _ -> nil
    end
  end

  def known_branch_path?(organization_slug, path)
      when is_binary(organization_slug) and is_binary(path) do
    path = String.trim_leading(path, "/")

    Repo.exists?(
      from(p in "organization_branch_paths",
        prefix: "platform",
        join: org in Company,
        on: org.id == p.organization_id,
        where: org.slug == ^organization_slug and p.path == ^path
      )
    )
  end

  defdelegate base_url(), to: Ritmica.PublicURL
end
