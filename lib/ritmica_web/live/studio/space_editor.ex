defmodule RitmicaWeb.StudioLive.SpaceEditor do
  @moduledoc false
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext
  import RitmicaWeb.AdminFields, only: [field: 1]
  alias RitmicaWeb.PhotoGallery

  @colors ~w(#5177a4 #498269 #aa7942 #896fa3)
  @fields ~w(name mode capacity color service_mode hours_mode description)

  def count_label(n), do: "#{n} " <> plural(n, ["пространство", "пространства", "пространств"])

  defp plural(n, [one, few, many]) do
    cond do
      rem(n, 100) in 11..14 -> many
      rem(n, 10) == 1 -> one
      rem(n, 10) in 2..4 -> few
      true -> many
    end
  end

  defp summary(row) do
    capacity =
      case Integer.parse(to_string(row["capacity"])) do
        {n, ""} -> "#{n} " <> plural(n, ["место", "места", "мест"])
        _ -> gettext("Без лимита")
      end

    Enum.join(
      [
        if(row["mode"] == "shared", do: gettext("Совместно"), else: gettext("Целиком")),
        capacity,
        if(row["hours_mode"] == "custom",
          do: gettext("Свой график"),
          else: gettext("По графику филиала")
        )
      ],
      " · "
    )
  end

  defp ordered(map) when is_map(map),
    do: map |> Enum.sort_by(fn {i, _} -> Integer.parse(i) end) |> Enum.map(&elem(&1, 1))

  defp ordered(_), do: []

  def decode(%{"space_order" => order, "space" => rows} = params)
      when is_list(order) and is_map(rows) do
    spaces =
      for key <- order, is_map(rows[key]) do
        row = rows[key]

        row
        |> PhotoGallery.decode("photos", "space[#{key}][photos]")
        |> Map.put("draft_key", key)
        |> Map.put("closures", ordered(row["closures"]))
        |> Map.put_new("service_ids", [])
      end

    Map.put(params, "spaces", spaces)
  end

  def decode(params), do: Map.delete(params, "spaces")

  def unchanged?(params, spaces, branch) do
    rows = decode(params)["spaces"]

    is_nil(rows) ||
      (length(rows) == length(spaces) &&
         Enum.zip(rows, spaces)
         |> Enum.all?(fn {row, space} ->
           original = existing(space, branch)

           is_nil(row["photos"]) && row["id"] == to_string(space.id) &&
             Enum.all?(@fields ++ ~w(archived), &(to_string(row[&1]) == to_string(original[&1]))) &&
             row["closures"] == original["closures"] &&
             is_list(row["service_ids"]) &&
             Enum.sort(row["service_ids"]) == Enum.sort(original["service_ids"]) &&
             (row["hours_mode"] != "custom" || row["weekly_hours"] == original["weekly_hours"])
         end))
  end

  defp existing(s, branch) do
    closures =
      for c <- s.closures do
        %{
          "starts_at" => local(c.starts_at, branch),
          "ends_at" => local(c.ends_at, branch),
          "reason" => c.reason || ""
        }
      end

    fields =
      Map.new(@fields, fn field ->
        {field, to_string(Map.get(s, String.to_existing_atom(field)))}
      end)

    Map.merge(fields, %{
      "key" => "saved-#{s.id}",
      "id" => s.id,
      "revision" => Ritmica.Repo.revision(s),
      "service_ids" => Enum.map(s.service_ids, &to_string/1),
      "archived" => to_string(!is_nil(s.archived_at)),
      "weekly_hours" => s.weekly_hours,
      "photos" => s.photos || [],
      "closures" => closures
    })
  end

  defp local(dt, b),
    do: dt |> DateTime.shift_zone!(b.time_zone) |> Calendar.strftime("%Y-%m-%dT%H:%M")

  defp new_row(index) do
    %{
      "key" => Ecto.UUID.generate(),
      "name" => if(index == 0, do: gettext("Основной зал"), else: ""),
      "mode" => "exclusive",
      "color" => Enum.at(@colors, rem(index, 4)),
      "service_mode" => "all",
      "hours_mode" => "branch",
      "service_ids" => [],
      "closures" => [],
      "archived" => "false"
    }
  end

  @impl true
  def mount(socket),
    do:
      {:ok,
       assign(socket, open: nil, archive: false, creation_key: Ecto.UUID.generate(), rows: nil)}

  @impl true
  def update(assigns, socket) do
    refreshed =
      assigns.branch && assigns.values == %{} && socket.assigns[:data] &&
        socket.assigns.data.spaces != assigns.data.spaces

    initial =
      (!refreshed && socket.assigns.rows) ||
        if(assigns.branch,
          do: Enum.map(assigns.data.spaces, &existing(&1, assigns.branch)),
          else: [new_row(0)]
        )

    rows =
      for row <- initial do
        case get_in(assigns.values, ["space", row["key"]]) do
          nil ->
            row

          params ->
            row
            |> Map.merge(Map.take(params, @fields ++ ~w(query weekly_hours)))
            |> Map.put("service_ids", params["service_ids"] || [])
            |> Map.put("closures", ordered(params["closures"]))
        end
      end

    socket = socket |> assign(assigns) |> assign(rows: rows)

    case assigns.error do
      {index, errors} ->
        row = Enum.at(rows, index) || hd(rows)

        {:ok,
         assign(socket, open: row["key"], errors: errors, archive: row["archived"] == "true")}

      _ ->
        {:ok, assign(socket, errors: %{})}
    end
  end

  @impl true
  def handle_event("add", _, socket), do: append(socket, new_row(length(socket.assigns.rows)))

  def handle_event("archive-list", _, socket),
    do: {:noreply, assign(socket, archive: !socket.assigns.archive)}

  def handle_event("move", %{"source" => key, "target" => target}, socket) do
    rows = socket.assigns.rows
    from = Enum.find_index(rows, &(&1["key"] == key))
    to = Enum.find_index(rows, &(&1["key"] == target))

    if from && to do
      {row, rows} = List.pop_at(rows, from)
      {:noreply, assign(socket, rows: List.insert_at(rows, to, row))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("category", %{"_target" => ["category_toggle", key, category]}, socket) do
    handle_event("category", %{"key" => key, "category" => category}, socket)
  end

  def handle_event(action, %{"key" => key} = params, socket) do
    rows = socket.assigns.rows
    row = Enum.find(rows, &(&1["key"] == key))

    cond do
      is_nil(row) ->
        {:noreply, socket}

      action == "duplicate" ->
        base = String.slice(row["name"], 0, 144)

        name =
          Enum.find_value(Stream.iterate(1, &(&1 + 1)), fn i ->
            candidate = "#{base} (#{i})"

            unless Enum.any?(rows, &(String.downcase(&1["name"]) == String.downcase(candidate))),
              do: candidate
          end)

        append(
          socket,
          Map.merge(Map.drop(row, ~w(id revision photos)), %{
            "key" => Ecto.UUID.generate(),
            "name" => name,
            "closures" => [],
            "copy_from" => "gallery-#{key}"
          })
        )

      action == "toggle" && key == socket.assigns.open ->
        focus(assign(socket, open: nil, errors: %{}), "row-#{key}")

      action in ["edit", "toggle"] ->
        focus(assign(socket, open: key, errors: %{}), "name-#{key}")

      action == "archive" && Enum.count(rows, &(&1["archived"] == "false")) == 1 ->
        {:noreply,
         assign(socket,
           open: key,
           errors: %{"archived" => gettext("Оставьте хотя бы одно активное пространство.")}
         )}

      action == "archive" && !row["id"] ->
        focus(assign(socket, rows: List.delete(rows, row), open: nil), "add-space")

      action in ["archive", "restore"] ->
        updated = Map.put(row, "archived", to_string(action == "archive"))

        focus(
          replace(socket, updated, nil),
          if(action == "archive", do: "add-space", else: "row-#{key}")
        )

      action == "close" ->
        updated = Map.update!(row, "closures", &(&1 ++ [%{}]))
        focus(replace(socket, updated, key), "closure-#{key}-#{length(row["closures"])}")

      action == "remove" ->
        {:noreply,
         replace(
           socket,
           Map.update!(
             row,
             "closures",
             &List.delete_at(&1, RitmicaWeb.AdminFields.id(params["index"]) || 0)
           ),
           key
         )}

      action in ["clear", "category"] ->
        ids =
          for s <- Map.get(socket.assigns.data, :space_services, []),
              to_string(s.category_id) == params["category"],
              do: to_string(s.id)

        selected =
          cond do
            action == "clear" -> []
            ids -- row["service_ids"] == [] -> row["service_ids"] -- ids
            true -> Enum.uniq(ids ++ row["service_ids"])
          end

        {:noreply, replace(socket, Map.put(row, "service_ids", selected), key)}

      true ->
        {:noreply, socket}
    end
  end

  defp append(socket, row),
    do:
      focus(
        assign(socket, rows: socket.assigns.rows ++ [row], open: row["key"], errors: %{}),
        "name-#{row["key"]}"
      )

  defp replace(socket, row, open) do
    rows =
      Enum.map(socket.assigns.rows, fn other ->
        if row["key"] == other["key"], do: row, else: other
      end)

    assign(socket, rows: rows, open: open, errors: %{})
  end

  defp focus(socket, id), do: {:noreply, push_event(socket, "spaces:focus", %{id: id})}
end
