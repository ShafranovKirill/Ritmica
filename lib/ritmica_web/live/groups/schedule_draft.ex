defmodule RitmicaWeb.GroupsLive.ScheduleEditor.ScheduleDraft do
  alias RitmicaWeb.CustomerPicker
  import RitmicaWeb.GroupsLive.ScheduleEditor.Recurrence
  @moduledoc false
  import Phoenix.Component
  import RitmicaWeb.AdminFields, only: [id: 1]

  def update_draft(socket, params, options \\ []) do
    a = socket.assigns
    fields = ~w(service first last comment query allow_extension public_booking_mode)
    fields = if a.partial_edit?, do: fields -- ["service", "comment"], else: fields
    fields = if options[:search?], do: ["customer_query" | fields], else: fields

    draft =
      params
      |> Map.take(fields)
      |> Enum.filter(fn {_, value} -> is_binary(value) and byte_size(value) <= 4_000 end)
      |> then(&Map.merge(a.draft, Map.new(&1)))

    fields =
      case params["rows"] do
        %{"1" => values} when is_map(values) -> values
        _ -> %{}
      end

    row =
      for {field, value} <- fields,
          field in ~w(trainer start end capacity space_id),
          is_binary(value),
          byte_size(value) <= 640,
          into: a.row,
          do: {field, value}

    row =
      cond do
        a.partial_edit? && a.source[:template] ->
          a.row

        draft["service"] && draft["service"] != a.draft["service"] ->
          row
          |> Map.put("capacity", capacity(a.catalog, draft["service"]))
          |> Map.put("end", suggested_end(a.catalog, draft, row) || "")

        params["_target"] in [["rows", "1", "start"], ["rows", "1", "trainer"]] ->
          Map.put(row, "end", suggested_end(a.catalog, draft, row) || row["end"])

        true ->
          row
      end

    row = select_space(row, a.spaces, draft["service"])

    days =
      case params["weekdays"] do
        values when is_list(values) ->
          Enum.filter(1..7, &(to_string(&1) in values))

        _ ->
          a.selected_days
      end

    # When a period is reduced to one date, align the weekday with that date.
    days =
      with true <- draft["first"] == draft["last"],
           true <- draft["first"] != a.draft["first"] or draft["last"] != a.draft["last"],
           {:ok, date} <- Date.from_iso8601(draft["first"]) do
        [Date.day_of_week(date)]
      else
        _ -> days
      end

    socket
    |> assign(draft: draft, row: row, selected_days: days, error: nil, conflict_dates: [])
    |> update_customer_form(params)
  end

  def select_space(row, spaces, service) do
    Map.put(
      row,
      "space_id",
      RitmicaWeb.SpaceField.form_value(spaces, service, row["space_id"])
    )
  end

  def capacity(catalog, value) do
    service = chosen_service(catalog, %{"service" => value})
    to_string((service && service.capacity) || 1)
  end

  def chosen_service(nil, _), do: nil

  def chosen_service(catalog, %{"service" => value}),
    do: Enum.find(catalog.services, &(&1.id == id(value)))

  def suggested_end(catalog, draft, row) do
    with %{id: service, duration_minutes: duration} <- chosen_service(catalog, draft),
         {:ok, start} <- parse_time(row["start"]) do
      offer =
        Enum.find(
          catalog.offers,
          &(&1.service_id == service && &1.performer_id == id(row["trainer"]))
        )

      Elixir.Calendar.strftime(
        Time.add(start, (offer && offer.duration_minutes) || duration, :minute),
        "%H:%M"
      )
    else
      _ -> nil
    end
  end

  def update_customer_form(%{assigns: %{new_customer: %{} = previous}} = socket, %{
        "client" => attrs
      })
      when is_map(attrs) do
    assign(socket,
      new_customer: CustomerPicker.normalize(Map.merge(previous, attrs)),
      customer_errors: %{}
    )
  end

  def update_customer_form(socket, _), do: socket
end
