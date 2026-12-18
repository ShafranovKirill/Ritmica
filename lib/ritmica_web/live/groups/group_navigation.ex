defmodule RitmicaWeb.GroupNavigation do
  @moduledoc false

  @journal_params RitmicaWeb.JournalPaths.filter_keys()

  def enabled?(%{enabled_blocks: blocks} = org),
    do: :group_classes in blocks and Ritmica.Permissions.available?(org, :groups)

  def enabled?(_), do: false

  def manager?(%{role: role}), do: role in [:owner, :admin]
  def manager?(_), do: false

  def pro_schedule?(org), do: Ritmica.WindowAccess.calculated?(org)

  def can_schedule?(org),
    do:
      pro_schedule?(org) && enabled?(org) &&
        Ritmica.WindowAccess.can_place_groups?(org)

  def personal?(org),
    do: pro_schedule?(org) && Ritmica.Permissions.available?(org, :journal)

  def available?(org, :personal), do: personal?(org)
  def available?(org, :group), do: enabled?(org)

  def can_schedule?(org, :personal),
    do: personal?(org) && manager?(org) && Ritmica.Permissions.available?(org, :edit_schedule)

  def can_schedule?(org, :group), do: can_schedule?(org)

  def can_create_schedule?(org, kind), do: can_schedule?(org, kind)

  def path(org, branch, params \\ %{}, kind \\ :group) do
    suffix = if kind == :personal, do: "personal-schedule", else: "groups"
    base = "/panel/companies/#{org}/locations/#{branch}/#{suffix}"
    if map_size(params) == 0, do: base, else: base <> "?" <> URI.encode_query(params)
  end

  def schedule_path(data, params \\ %{}),
    do: path(data.org.id, data.branch.id, schedule_params(data, params), data.kind)

  defp schedule_params(data, params) do
    Map.merge(Map.get(data, :schedule_context, %{}), with_page(data, params))
  end

  defp with_page(%{schedule_page: %{page: n}, day: day}, %{"day" => day} = params)
       when n > 1, do: Map.put_new(params, "schedule_page", n)

  defp with_page(_, params), do: params

  def drawer_base(data, params) do
    schedule_path(
      data,
      Map.merge(
        %{"day" => data.day},
        Map.take(
          params,
          ~w(series series_filter dates_sort dates_page schedule source focus_session show_dates)
        )
      )
    )
  end

  def series_path(data, id, params \\ %{}) do
    schedule_path(data, Map.merge(%{"day" => data.day, "series" => id}, params))
  end

  def windows_path(data) do
    params = %{"mode" => "windows", "window" => "1", "kind" => "group", "day" => data.day}

    params =
      case data do
        %{page: :series, details: %{series: s}} ->
          Map.merge(params, %{
            "group_service" => to_string(s.service_id),
            "group_series" => to_string(s.id)
          })

        _ ->
          params
      end

    RitmicaWeb.JournalPaths.journal_path(data.org.id, data.branch.id, params)
  end

  def session_path(org, branch, session, params \\ %{}, kind \\ :group),
    do: path(org, branch, Map.put(params, "session", session), kind)

  def session_path_for(data, session, params \\ %{}),
    do: session_path(data.org.id, data.branch.id, session, params, data.kind)

  def from_journal(org, branch, session, params, kind \\ :group),
    do:
      session_path(
        org,
        branch,
        session,
        Map.put(Map.take(params, @journal_params), "from", "journal"),
        kind
      )

  def journal_path(data, params) do
    "/panel/companies/#{data.org.id}/locations/#{data.branch.id}/journal?" <>
      URI.encode_query(Map.take(params, @journal_params))
  end
end
