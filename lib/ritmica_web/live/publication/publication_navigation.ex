defmodule RitmicaWeb.PublicationNavigation do
  @moduledoc false

  def enabled?(%{role: _} = member),
    do:
      :online_booking in member.enabled_blocks and
        Ritmica.Permissions.available?(member, :publication)

  def enabled?(%{enabled_blocks: blocks}), do: :online_booking in blocks
  def enabled?(_), do: false

  def path(org, branch \\ nil, params \\ %{}),
    do: with_query("/panel/companies/#{org}/online-booking", branch, params)

  def settings_path(org, branch, params \\ %{}),
    do: RitmicaWeb.StudioPaths.path(org, "online-booking", branch, params)

  def booking_return_params(%{"via" => "booking", "booking_source" => source} = params)
      when source in ["settings", "promotion"] do
    params
    |> Map.take(~w(booking_source booking_service booking_performer booking_day))
    |> Map.filter(fn {_, value} -> is_binary(value) and byte_size(value) <= 19 end)
  end

  def booking_return_params(_), do: %{}

  def booking_return_path(org, branch, params) do
    case booking_return_params(params) do
      %{"booking_source" => source} = context ->
        query = context |> Map.delete("booking_source") |> Map.put("booking_return", "1")

        if source == "promotion",
          do: path(org, branch, query),
          else: settings_path(org, branch, query)

      _ ->
        settings_path(org, branch)
    end
  end

  def release_path(org, branch, form),
    do: with_query("/panel/companies/#{org}/online-booking/release", branch, %{form: form})

  def resolve(actor, org, branches, params) do
    case params do
      %{"branch" => raw} ->
        {:ok, RitmicaWeb.AdminFields.id(raw)}

      %{"form" => raw} ->
        case Ritmica.Publication.location_for_form(actor, org, RitmicaWeb.AdminFields.id(raw)) do
          {:error, :choose_location} -> choose(branches)
          result -> result
        end

      _ ->
        choose(branches)
    end
  end

  defp choose([branch]), do: {:ok, branch.id}
  defp choose(_), do: {:error, :choose_location}

  def workspace_branch(branches, branch_id, page) do
    case {branch_id, page && page.content["branch_ids"]} do
      {nil, [only]} -> Enum.find(branches, &(&1.id == only))
      {nil, _} -> List.first(branches)
      {requested, _} -> Enum.find(branches, &(&1.id == requested))
    end
  end

  defp with_query(base, branch, params) do
    params = Map.reject(params, fn {_, value} -> is_nil(value) end)
    params = if branch, do: Map.put(params, :branch, branch), else: params
    if params == %{}, do: base, else: base <> "?" <> URI.encode_query(params)
  end
end
