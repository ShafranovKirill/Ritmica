defmodule RitmicaWeb.JournalPaths do
  @moduledoc false

  @journal_params ~w(day view journal_page journal_sort scope mode window_form window_service return_view performer staff service status statuses payment_status color scale grouping spaces mobile_space)
  @new_params ~w(waitlist wait_entry wait_q wait_sort wait_page window_post window group_schedule group_service group_series new starts finish staff_id space_id kind reservation personal_window)

  def windows_enabled?, do: Application.get_env(:ritmica, :journal_windows_ui, true)

  def filter_keys, do: @journal_params

  def journal_path(org, branch, params),
    do:
      path(
        "/panel/companies/#{org}/locations/#{branch}/journal",
        params,
        @journal_params ++ @new_params ++ setup_context(params)
      )

  def schedule_exceptions(org, branch, day, person) do
    params = %{"day" => day, "staff" => to_string(person)}

    params =
      if Ritmica.WindowAccess.calculated?(org),
        do: params,
        else: Map.put(params, "mode", "windows")

    journal_path(org.id, branch, params)
  end

  def visit_path(org, id, params),
    do:
      path(
        "/panel/companies/#{org}/visits/#{id}",
        params,
        [
          "tab",
          "history_page",
          "edit",
          "visit_action",
          "via",
          "conversion_page_ref",
          "from_client",
          "network_return",
          "customer_history_return",
          "from_group",
          "from_personal",
          "series_dialog",
          "from_conversion",
          "conversion_branch",
          "connection",
          "from",
          "to",
          "sort",
          "before" | @journal_params
        ] ++ RitmicaWeb.CustomerReturn.visit_keys()
      )

  defp path(base, params, fields) do
    query =
      params
      |> Map.take(fields)
      |> Enum.filter(fn {_, value} ->
        (is_binary(value) && value != "") || is_struct(value, Date)
      end)
      |> URI.encode_query()

    if query == "", do: base, else: base <> "?" <> query
  end

  defp setup_context(%{"via" => "setup"}), do: ["via"]
  defp setup_context(_), do: []
end
