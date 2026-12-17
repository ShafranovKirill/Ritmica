defmodule RitmicaWeb.GroupsLive.ScheduleEditor.ScheduleDraft do
  alias RitmicaWeb.CustomerPicker
  import RitmicaWeb.GroupsLive.ScheduleEditor.Recurrence
  @max_occurrences RitmicaWeb.GroupsLive.ScheduleEditor.Recurrence.limit()
  @moduledoc false
  import Phoenix.Component
  import RitmicaWeb.AdminFields, only: [id: 1]

  def update_draft(socket, params, options \\ []) do
    a = socket.assigns
    fields = ~w(service first comment query allow_extension public_booking_mode)
    fields = if a.repeat?, do: ["last" | fields], else: fields
    fields = if options[:search?], do: ["customer_query" | fields], else: fields

    draft =
      params
      |> Map.take(fields)
      |> Enum.filter(fn {_, value} -> is_binary(value) and byte_size(value) <= 4_000 end)
      |> then(&Map.merge(a.draft, Map.new(&1)))

    allowed = ~w(kind trainer start end capacity space_id)

    row_params = if is_map(params["rows"]), do: params["rows"], else: %{}

    rows =
      Enum.reduce(a.rows, %{}, fn {key, row}, acc ->
        fields = if is_map(row_params[key]), do: row_params[key], else: %{}

        values =
          for {field, value} <- fields,
              field in allowed,
              is_binary(value),
              byte_size(value) <= 640,
              into: %{},
              do: {field, value}

        row = Map.merge(row, values)

        row =
          if draft["service"] && draft["service"] != a.draft["service"] do
            row
            |> Map.put("capacity", capacity(a.catalog, draft["service"]))
            |> Map.put("end", suggested_end(a.catalog, draft, row) || "")
          else
            case {params["_target"], row["kind"]} do
              {["rows", ^key, field], "session"} when field in ["start", "trainer"] ->
                Map.put(row, "end", suggested_end(a.catalog, draft, row) || row["end"])

              _ ->
                row
            end
          end

        Map.put(acc, key, row)
      end)

    {rows, weekday} = move_single_day_rows(a, draft, rows)

    overrides =
      case params["space_overrides"] do
        values when is_map(values) and map_size(values) <= @max_occurrences ->
          Map.new(values, fn {key, value} -> {key, id(value)} end)

        _ ->
          a.space_overrides
      end

    socket
    |> assign(
      draft: draft,
      rows: rows,
      weekday: weekday,
      space_overrides: overrides,
      space_reviewed?: false
    )
    |> update_customer_form(params)
  end

  defp move_single_day_rows(a, draft, rows) do
    with false <- a.repeat?,
         true <- draft["first"] != a.draft["first"],
         {:ok, date} <- Date.from_iso8601(draft["first"]) do
      weekday = Date.day_of_week(date)
      {remap_day(rows, a.weekday, weekday), weekday}
    else
      _ -> {rows, a.weekday}
    end
  end

  def remap_day(rows, source, target) do
    Map.new(ordered_rows(rows, source), fn {key, row} ->
      {key, Map.put(row, "weekday", target)}
    end)
  end

  def occurrence_draft(a) do
    if a.repeat? do
      a
    else
      %{
        a
        | draft: Map.put(a.draft, "last", a.draft["first"]),
          rows: Map.new(ordered_rows(a.rows, a.weekday))
      }
    end
  end

  def ordered_rows(rows, weekday) do
    rows
    |> Enum.filter(fn {_, row} -> row["weekday"] == weekday end)
    |> Enum.sort_by(fn {key, _} -> id(key) end)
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
