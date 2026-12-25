defmodule RitmicaWeb.StudioLive.SpaceEditor do
  @moduledoc false
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext
  import RitmicaWeb.AdminFields, only: [field: 1]
  import RitmicaWeb.Values, only: [plural: 2]
  alias RitmicaWeb.PhotoGallery

  @colors ~w(#5177a4 #498269 #aa7942 #896fa3)
  @fields ~w(name mode capacity color service_mode hours_mode description)

  def count_label(n), do: "#{n} " <> plural(n, ["пространство", "пространства", "пространств"])

  defp closure_label(closure) do
    with {:ok, first} <- local_time(closure["starts_at"]),
         {:ok, last} <- local_time(closure["ends_at"]),
         :lt <- NaiveDateTime.compare(first, last) do
      if Date.compare(first, last) == :eq do
        Calendar.strftime(first, "%d.%m.%Y, %H:%M") <> "–" <> Calendar.strftime(last, "%H:%M")
      else
        Calendar.strftime(first, "%d.%m.%Y, %H:%M") <>
          " — " <> Calendar.strftime(last, "%d.%m.%Y, %H:%M")
      end
    else
      _ -> nil
    end
  end

  defp local_time(value) when is_binary(value) and byte_size(value) == 16,
    do: local_time(value <> ":00")

  defp local_time(value) when is_binary(value), do: NaiveDateTime.from_iso8601(value)
  defp local_time(_), do: nil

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
          else: gettext("По графику локации")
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
      "revision" => Ritmica.Revision.of(s),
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
  def mount(socket) do
    {:ok,
     assign(socket,
       open: nil,
       archive: false,
       creation_key: Ecto.UUID.generate(),
       rows: nil,
       media_versions: %{},
       return_focus: nil,
       cabinet: true
     )}
  end

  @impl true
  def update(assigns, socket) do
    refreshed =
      assigns.branch && assigns.values == %{} && socket.assigns[:data] &&
        socket.assigns.data.spaces != assigns.data.spaces

    initial =
      (!refreshed && socket.assigns.rows) ||
        if(assigns.branch,
          do: Enum.map(assigns.data.spaces, &existing(&1, assigns.branch)),
          else: []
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
      {index, errors} when rows != [] ->
        row = Enum.at(rows, index) || List.first(rows)
        return_focus = if row["key"] == socket.assigns.open, do: socket.assigns.return_focus

        {:ok,
         assign(socket,
           open: row["key"],
           errors: errors,
           archive: socket.assigns.archive || row["archived"] == "true",
           return_focus: return_focus
         )}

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
            "copy_from" => gallery_id(socket.assigns.media_versions, key)
          }),
          "space-menu-#{key}"
        )

      action == "toggle" && key == socket.assigns.open ->
        focus(assign(socket, open: nil, errors: %{}), "row-#{key}")

      action in ["edit", "toggle"] ->
        return_focus = if action == "edit", do: "space-menu-#{key}", else: "row-#{key}"
        focus(assign(socket, open: key, errors: %{}, return_focus: return_focus), "name-#{key}")

      action == "cancel-edit" && key == socket.assigns.open && socket.assigns.cabinet ->
        cancel_edit(socket, row)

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

        originating_control =
          if params["origin"] == "editor",
            do: socket.assigns.return_focus,
            else: "space-menu-#{key}"

        socket
        |> replace(updated, key)
        |> assign(return_focus: originating_control)
        |> focus("closure-#{key}-#{length(row["closures"])}")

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

  defp append(socket, row, return_focus \\ "add-space"),
    do:
      focus(
        assign(socket,
          rows: socket.assigns.rows ++ [row],
          open: row["key"],
          errors: %{},
          return_focus: return_focus
        ),
        "name-#{row["key"]}"
      )

  defp cancel_edit(socket, %{"key" => key, "id" => id}) do
    case Enum.find(socket.assigns.data.spaces, &(&1.id == id)) do
      nil ->
        {:noreply, socket}

      saved ->
        current = existing(saved, socket.assigns.branch)
        versions = Map.update(socket.assigns.media_versions, key, 1, &(&1 + 1))

        socket
        |> replace(current, nil)
        |> assign(media_versions: versions)
        |> focus(socket.assigns.return_focus || "row-#{key}", true)
    end
  end

  defp cancel_edit(socket, row) do
    socket
    |> assign(rows: List.delete(socket.assigns.rows, row), open: nil, errors: %{})
    |> focus(socket.assigns.return_focus || "add-space", true)
  end

  defp gallery_id(versions, key), do: "gallery-#{media_key(versions, key)}"

  defp media_key(versions, key) do
    case versions[key] do
      nil -> key
      version -> "#{key}-#{version}"
    end
  end

  defp replace(socket, row, open) do
    rows =
      Enum.map(socket.assigns.rows, fn other ->
        if row["key"] == other["key"], do: row, else: other
      end)

    assign(socket, rows: rows, open: open, errors: %{})
  end

  defp focus(socket, id, sync \\ false),
    do: {:noreply, push_event(socket, "spaces:focus", %{id: id, sync: sync})}
end
