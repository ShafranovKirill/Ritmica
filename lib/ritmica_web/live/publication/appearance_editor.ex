defmodule RitmicaWeb.PublicationLive.AppearanceEditor do
  @moduledoc false
  import Phoenix.Component
  import Phoenix.LiveView, only: [cancel_upload: 3]
  alias Ritmica.Publication.Appearance

  def edit("cancel-media", %{"kind" => name, "ref" => ref}, socket)
      when name in ~w(background cover) do
    kind = String.to_existing_atom(name)

    if Enum.any?(socket.assigns.uploads[kind].entries, &(&1.ref == ref)),
      do: cancel_upload(socket, kind, ref),
      else: socket
  end

  def edit("crop-media", %{"kind" => kind}, socket) when kind in ~w(background cover) do
    case socket.assigns.values["media"][kind] do
      nil -> socket
      settings -> assign(socket, crop: %{kind: kind, settings: settings})
    end
  end

  def edit("remove-media", %{"kind" => kind}, socket) when kind in ~w(background cover) do
    socket
    |> update(:values, fn values ->
      values = update_in(values, ["media"], &Map.delete(&1, kind))
      if kind == "background", do: Map.put(values, "background_mode", "color"), else: values
    end)
    |> assign(crop: nil)
  end

  def edit("cancel-crop", _, socket), do: assign(socket, crop: nil)

  def edit("reset-crop", _, %{assigns: %{crop: %{settings: settings} = crop}} = socket),
    do: assign(socket, crop: %{crop | settings: Appearance.frames(settings["id"], crop.kind)})

  def edit(event, %{"crop" => data}, %{assigns: %{crop: crop}} = socket)
      when event in ~w(change-crop apply-crop) and not is_nil(crop) do
    settings =
      Enum.reduce(~w(wide narrow), crop.settings, fn size, settings ->
        frame =
          Map.new([{"x", 0..100}, {"y", 0..100}, {"zoom", 100..300}], fn {axis, range} ->
            {axis, number(get_in(data, [size, axis]), range, get_in(settings, [size, axis]))}
          end)

        Map.put(settings, size, frame)
      end)
      |> then(fn settings ->
        if data["fit"] in ~w(cover contain),
          do: Map.put(settings, "fit", data["fit"]),
          else: settings
      end)
      |> Map.put("shade", number(data["shade"], 0..80, crop.settings["shade"]))

    if event == "apply-crop" do
      socket
      |> update(:values, fn values ->
        values = put_in(values, ["media", crop.kind], settings)

        if crop.kind == "background",
          do: Map.put(values, "background_mode", "photo"),
          else: values
      end)
      |> assign(crop: nil)
    else
      assign(socket, crop: %{crop | settings: settings})
    end
  end

  def edit("cancel-logo", %{"ref" => ref}, socket), do: cancel_upload(socket, :logo, ref)

  def edit("remove-logo", _, socket) do
    socket
    |> assign(logo_error: nil)
    |> update(:values, fn values ->
      values |> Map.put("logo", nil) |> update_in(["media"], &Map.delete(&1, "logo"))
    end)
  end

  def edit("reset-color", %{"key" => key}, socket) when key in ~w(button_color selection_color),
    do: update(socket, :values, &Map.put(&1, key, ""))

  def edit(_, _, socket), do: socket

  defp number(value, range, fallback) when is_binary(value) do
    case Integer.parse(value) do
      {number, ""} -> if number in range, do: number, else: fallback
      _ -> fallback
    end
  end

  defp number(_, _, fallback), do: fallback
end
