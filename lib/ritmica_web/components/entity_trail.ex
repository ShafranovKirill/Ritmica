defmodule RitmicaWeb.EntityTrail do
  @moduledoc "Five local parents, newest first. Only the destination loader grants access."
  alias RitmicaWeb.{AdminFields, NavigationProof, TableLinks}
  @common ~w(branch sort page tab page_ref)
  @fields %{
    customer:
      ~w(client client_branch location customer_name customer_phone size source_ref name member_status lifecycle reason stage segment current category_id members_page add campaign status after standalone q cursor before entries_page network_return network_source customer_history_return) ++
        RitmicaWeb.CustomerReturn.crm_keys() ++
        RitmicaWeb.OperationsNavigation.crm_origin_keys() ++ RitmicaWeb.JournalPaths.filter_keys(),
    product: ~w(detail history_page from until all_dates status customer after kind),
    service: ~w(service_info q category location),
    schedule:
      ~w(from series_dialog session series series_filter series_section schedule_page filters people_sort people_page dates_sort dates_page record record_kind record_tab record_focus focus_session parent_session parent_kind parent_focus show_dates) ++
        RitmicaWeb.JournalPaths.filter_keys(),
    booking:
      ~w(history_page from_client series_dialog conversion_page_ref from_group from_personal from_conversion connection conversion_branch from to before network_return customer_history_return) ++
        RitmicaWeb.JournalPaths.filter_keys()
  }

  # The old flag is meaningful only for the two editors that can replace a drawer.
  def editor_parent(%{"from_card" => "1"} = p) do
    cond do
      id = AdminFields.id(p["service"]) -> %{"service_info" => id}
      id = AdminFields.id(p["edit_branch"]) -> %{"branch_info" => id}
      true -> %{}
    end
  end

  def editor_parent(_), do: %{}

  def push(actor, org, url, params) do
    case parse(org, url) do
      nil -> %{}
      frame -> encode(actor, org, [frame | read(actor, org, params)] |> Enum.take(5))
    end
  end

  def pop(actor, org, params), do: next(actor, org, read(actor, org.id, params))

  defp next(_, _, []), do: nil

  defp next(actor, org, [{kind, path, b, q} | rest]) do
    if is_nil(b) or TableLinks.working?(org, b) do
      {kind, build(normalize_path(org.id, path), Map.merge(q, encode(actor, org.id, rest)))}
    else
      next(actor, org, rest)
    end
  end

  def attach(url, %{"via" => proof}),
    do:
      url <>
        if(String.contains?(url, "?"), do: "&", else: "?") <> URI.encode_query(%{"via" => proof})

  def attach(url, _), do: url

  def legacy(org, raw, :customer) do
    with {:customer, path, _, params} <- parse(org, raw) do
      # A legacy product may point to a client opened from a class. Rebuild only this pair.
      [_, query] = String.split(raw, "?", parts: 2)

      case legacy(org, URI.decode_query(query)["from_schedule"], :schedule) do
        nil -> build(path, params)
        schedule -> build(path, Map.put(params, "from_schedule", schedule))
      end
    else
      _ -> nil
    end
  end

  def legacy(org, raw, kind) do
    case parse(org, raw) do
      {^kind, path, _, params} -> build(path, params)
      _ -> nil
    end
  end

  defp build(path, q) when map_size(q) == 0, do: path
  defp build(path, q), do: path <> "?" <> URI.encode_query(q)

  defp read(actor, org, %{"via" => proof}) when is_binary(proof) and byte_size(proof) <= 4200 do
    case NavigationProof.open_parents(proof) do
      {:ok, {^actor, ^org, frames}} -> frames
      _ -> []
    end
  end

  defp read(_, _, _), do: []

  defp encode(_, _, []), do: %{}

  defp encode(actor, org, frames) do
    proof = NavigationProof.seal_parents(actor, org, frames)

    if byte_size(proof) <= 4200,
      do: %{"via" => proof},
      else: encode(actor, org, Enum.drop(frames, -1))
  end

  defp parse(org, url) when is_integer(org) and is_binary(url) and byte_size(url) < 8192 do
    root = "/panel/companies/#{org}/"
    url = normalize_path(org, url)

    with false <- String.contains?(url, ["#", "\r", "\n"]),
         true <- String.starts_with?(url, root),
         [path | parts] <- String.split(url, "?", parts: 2),
         q <- URI.decode_query(List.first(parts) || ""),
         true <-
           Enum.all?(q, fn {k, v} ->
             String.valid?(k) and String.valid?(v) and
               not String.contains?(v, ["\r", "\n", <<0>>])
           end),
         {kind, b} <- classify(String.split(String.replace_prefix(path, root, ""), "/"), q),
         true <- is_integer(b) or (is_nil(q["branch"]) and kind in [:service, :booking]) do
      {kind, path, b, Map.take(q, @common ++ @fields[kind])}
    else
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  defp parse(_, _), do: nil

  defp normalize_path(org, url) do
    root = "/admin/organizations/#{org}/"

    if String.starts_with?(url, root) do
      suffix = String.replace_prefix(url, root, "")
      suffix = String.replace_prefix(suffix, "branches/", "locations/")
      "/panel/companies/#{org}/" <> suffix
    else
      url
    end
  end

  defp classify(["crm", section], q)
       when section in ~w(categories segments funnel bonuses loyalty campaigns) do
    if AdminFields.id(q["client_branch"]), do: target(:customer, q["client"], q)
  end

  defp classify(["network", "customers"], q) do
    if AdminFields.id(q["client_branch"]), do: target(:customer, q["client"], q)
  end

  defp classify(["operations", "clients"], q), do: target(:customer, q["client"], q)

  defp classify(["finance", type], q) when type in ~w(passes certificates),
    do: target(:product, q["detail"], q)

  defp classify([scope, "services"], q) when scope in ~w(network settings),
    do: target(:service, q["service_info"], q)

  defp classify(["visits", id], q), do: target(:booking, id, q)

  defp classify(["locations", b, "journal"], %{"client" => client, "client_branch" => branch}) do
    if AdminFields.id(client) && AdminFields.id(branch), do: {:customer, AdminFields.id(b)}
  end

  defp classify(["locations", b, name], q) when name in ~w(groups personal-schedule journal) do
    if q["record_kind"] in [nil, "personal", "group", "visit"] and
         is_nil(q["record"]) == is_nil(q["record_kind"]) and
         Enum.all?(~w(record series session parent_session), fn k ->
           !q[k] || AdminFields.id(q[k])
         end),
       do: {:schedule, AdminFields.id(b)}
  end

  defp classify(_, _), do: nil
  defp target(kind, id, q), do: if(AdminFields.id(id), do: {kind, AdminFields.id(q["branch"])})
end
