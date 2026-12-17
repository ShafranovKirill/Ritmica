defmodule RitmicaWeb.WorkplaceLive.JournalFilters do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  alias RitmicaWeb.OperationsLive
  import RitmicaWeb.WorkplaceScope

  def localized_payment_options(),
    do: [
      {"unpaid", gettext("К оплате")},
      {"pending", gettext("В обработке")},
      {"paid", gettext("Оплачено / покрыто")}
    ]

  defp localized_payment_filters(),
    do: Map.new(localized_payment_options(), fn {value, _} -> {value, String.to_atom(value)} end)

  @statuses ~w(waiting acknowledged arrived completed cancelled no_show payment_hold)a
  @journal_statuses @statuses ++ [:confirmed]
  @colors ~w(status service performer space)
  def selected_day(value, today) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, %Date{year: year} = date} when year in 1900..9998 -> date
      _ -> today
    end
  end

  def selected_day(_, today), do: today

  def journal_filters(params, payments?) do
    Enum.reduce_while(
      [
        {"performer", :performer_id},
        {"staff", :performer_ids},
        {"service", :service_id},
        {"status", :display_status},
        {"payment_status", :payment_status}
      ],
      {:ok, %{}},
      fn {param, key}, {:ok, filters} ->
        case filter_value(key, params[param], payments?) do
          {:ok, nil} ->
            {:cont, {:ok, filters}}

          {:ok, {field, value}} when key == :display_status ->
            {:cont, {:ok, Map.put(filters, field, value)}}

          {:ok, value} ->
            {:cont, {:ok, Map.put(filters, key, value)}}

          error ->
            {:halt, error}
        end
      end
    )
  end

  defp filter_value(_, value, _) when value in [nil, ""], do: {:ok, nil}

  defp filter_value(field, value, _) when field in [:performer_id, :service_id],
    do: filter_result(id_param(value))

  defp filter_value(:performer_ids, value, _)
       when is_binary(value) and byte_size(value) <= 2_000 do
    ids = value |> String.split(",") |> Enum.map(&id_param/1)

    if length(ids) <= 100 && Enum.all?(ids, &match?({:ok, _}, &1)),
      do: {:ok, ids |> Enum.map(&elem(&1, 1)) |> Enum.uniq()},
      else: {:error, :invalid_filters}
  end

  defp filter_value(:display_status, value, _) do
    case Enum.find(@statuses, &(Atom.to_string(&1) == value)) do
      nil -> {:error, :invalid_filters}
      :payment_hold -> {:ok, {:payment_hold, true}}
      status when status in [:waiting, :acknowledged, :arrived] -> {:ok, {:attendance, status}}
      status -> {:ok, {:status, status}}
    end
  end

  defp filter_value(:payment_status, value, true),
    do: filter_result(Map.fetch(localized_payment_filters(), value))

  defp filter_value(:payment_status, _, false), do: {:error, :forbidden}

  defp filter_value(_, _, _), do: {:error, :invalid_filters}

  defp filter_result({:ok, value}), do: {:ok, value}
  defp filter_result(_), do: {:error, :invalid_filters}

  def selected_statuses(params) do
    case params["statuses"] || params["status"] do
      nil ->
        @journal_statuses

      value when is_binary(value) ->
        names = String.split(value, ",")
        Enum.filter(@journal_statuses, &(to_string(&1) in names))

      _ ->
        []
    end
  end

  def journal_params(assigns) do
    %{"day" => Date.to_iso8601(assigns.day), "view" => assigns.view}
    |> Map.merge(
      Map.take(
        assigns.params,
        ~w(scope mode return_view window_service window_form grouping spaces mobile_space)
      )
    )
    |> maybe_param(
      "staff",
      assigns.filters[:performer_ids] && Enum.join(assigns.filters.performer_ids, ",")
    )
    |> maybe_param(
      "scale",
      if(assigns.params["scale"] in ~w(5 10 15), do: assigns.params["scale"])
    )
    |> maybe_param(
      "statuses",
      if(is_binary(assigns.params["statuses"]), do: assigns.params["statuses"])
    )
    |> maybe_param("service", assigns.filters[:service_id])
    |> maybe_param(
      "status",
      assigns.filters[:attendance] || assigns.filters[:status] ||
        (assigns.filters[:payment_hold] && :payment_hold)
    )
    |> maybe_param(
      "color",
      if(color_mode(assigns.params["color"]) != "status", do: assigns.params["color"])
    )
    |> maybe_param("performer", assigns.filters[:performer_id])
    |> maybe_param("payment_status", assigns.filters[:payment_status])
    |> maybe_param("from_client", assigns.params["from_client"])
    |> maybe_param("from_group", assigns.params["from_group"])
    |> maybe_param("from_personal", assigns.params["from_personal"])
    |> maybe_param("series_dialog", assigns.params["series_dialog"])
    |> Map.merge(
      Map.take(
        assigns.params,
        ~w(via conversion_page_ref from_conversion conversion_branch connection from to sort before network_return customer_history_return) ++
          OperationsLive.CustomerCard.visit_keys()
      )
    )
  end

  def maybe_param(params, _, nil), do: params
  def maybe_param(params, key, value), do: Map.put(params, key, to_string(value))

  def id_param_value(value) do
    case id_param(value) do
      {:ok, id} -> id
      _ -> nil
    end
  end

  def color_mode(value) when value in @colors, do: value
  def color_mode(_), do: "status"

  def statuses, do: @journal_statuses
  def colors, do: @colors
end
