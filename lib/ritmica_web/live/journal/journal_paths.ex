defmodule RitmicaWeb.JournalPaths do
  @moduledoc false

  @journal_params ~w(day view performer staff service status statuses payment_status color scale)
  @new_params ~w(new starts staff_id kind reservation)

  def filter_keys, do: @journal_params

  def journal_path(org, branch, params),
    do:
      path(
        "/admin/organizations/#{org}/branches/#{branch}/journal",
        params,
        @journal_params ++ @new_params
      )

  def visit_path(org, id, params),
    do:
      path(
        "/admin/organizations/#{org}/visits/#{id}",
        params,
        [
          "tab",
          "edit",
          "from_client",
          "network_return",
          "customer_history_return",
          "from_group",
          "from_conversion",
          "conversion_branch",
          "connection",
          "from",
          "to",
          "sort",
          "before" | @journal_params
        ] ++ RitmicaWeb.OperationsLive.CustomerCard.visit_keys()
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
end
