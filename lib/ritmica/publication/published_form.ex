defmodule Ritmica.Publication.PublishedForm do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Catalog, Payments, Repo, SiteAddresses}
  alias Ritmica.Publication.{Page, Version}
  alias Ritmica.Scheduling.{Scope, Session}

  def current(org) do
    from(p in Page,
      join: v in Version,
      on: p.version_id == v.id and p.organization_id == v.organization_id,
      where: p.organization_id == ^org,
      select: {v.id, v.content}
    )
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      {id, content} -> {:ok, id, content}
    end
  end

  def required?(org) do
    case current(org) do
      {:ok, _, content} -> content["contact_required"]
      _ -> false
    end
  end

  def with_form({slug, origin}, callback) do
    with_form(slug, fn org, version, content ->
      with :ok <- allow_display(content, "page", origin),
           do: callback.(org, version, content)
    end)
  end

  def with_form(slug, callback) do
    Repo.transact(fn ->
      with {:ok, org} <- Scope.public_organization(slug),
           :ok <- Scope.allow_public(org.id),
           {:ok, version, content} <- current(org.id) do
        callback.(org, version, content)
      end
    end)
  end

  def form(slug, mode, origin, preselection \\ %{}) do
    with_form(slug, fn org, version, content ->
      with :ok <- allow_display(content, mode, origin),
           {:ok, catalog} <- Catalog.public_catalog(org.slug),
           {:ok, selection} <- selection(org.id, catalog.offerings, preselection) do
        configuration = Map.drop(content, ["origins", "telegram"])
        configuration = put_branding(configuration)

        {:ok,
         %{
           version: version,
           groups: :group_classes in org.enabled_blocks,
           url: permanent_url(org.slug),
           content: configuration,
           catalog: catalog,
           preselection: selection,
           session: selected_session(org.id, selection),
           prepayment:
             Payments.public_policies(org.id, Enum.map(catalog.offerings, & &1.service.id)),
           login_methods: login_methods(content),
           available_login_methods: available_login_methods(org.id, content),
           frame_ancestors: content["origins"]
         }}
      end
    end)
  end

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

  def return_to(slug, content, url) do
    path = permanent_path(slug)

    cond do
      url in [nil, path, permanent_url(slug)] ->
        {:ok, path}

      is_binary(url) and byte_size(url) <= 2048 and safe_url?(url) and
          origin_of(url) in content["origins"] ->
        {:ok, url}

      true ->
        {:error, :invalid_return}
    end
  end

  def permanent_path(slug), do: "/public/" <> slug <> "/form"

  def permanent_url(slug) do
    base_url() <> permanent_path(slug)
  end

  def base_url, do: Application.get_env(:ritmica, :public_base_url, "https://ritmica.local")

  def subdomain_slug(host) when is_binary(host) do
    root = Application.get_env(:ritmica, :public_domain, "ritmica.local") |> String.downcase()
    host = String.downcase(host)
    base = URI.parse(base_url()).host

    case SiteAddresses.resolve(host) do
      {:ok, slug} -> {:ok, slug}
      _ -> legacy_subdomain_slug(host, root, base)
    end
  end

  defp legacy_subdomain_slug(host, root, base) do
    case String.split(host, ".", parts: 2) do
      [slug, ^root] when host != base ->
        if Regex.match?(~r/\A[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\z/, slug),
          do: {:ok, slug},
          else: {:error, :not_found}

      _ ->
        {:error, :not_found}
    end
  end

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
        where: s.organization_id == ^org and s.id == ^id,
        select: map(s, [:starts_at, :branch_id, :service_id, :performer_id])
      )
    )
  end

  defp selected_session(_, _), do: nil

  defp session_match(org, %{"session_id" => id} = raw) do
    case Repo.one(
           from(s in Session,
             where:
               s.organization_id == ^org and s.id == ^id and
                 is_nil(s.cancelled_at)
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
