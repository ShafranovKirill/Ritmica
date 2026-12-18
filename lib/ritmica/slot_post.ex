defmodule Ritmica.SlotPost do
  @moduledoc "Downloads an SVG image and post text for a selection of currently free individual slots."

  alias Ritmica.{Access, Publication}
  alias Ritmica.Scheduling.PostSlots

  @templates %{
    classic: {"#f6f3fa", "#241a31"},
    high_contrast: {"#1d1c27", "#ffffff"}
  }

  def create(actor, org, selections, template \\ :classic)

  def create(actor, org, selections, template)
      when is_list(selections) and length(selections) in 1..20 and
             is_map_key(@templates, template) do
    Access.run_locked(actor, org, :waitlist, "FOR SHARE", fn member ->
      with {:ok, organization} <-
             Access.found(Ritmica.Blocks.lock_organization(org, "FOR SHARE")),
           {:ok, slots} <- PostSlots.collect(actor, member, selections) do
        url =
          if organization.catalog_public and :online_booking in organization.enabled_blocks and
               match?({:ok, _, _}, Publication.current(org)),
             do: Publication.permanent_url(organization.slug)

        lines =
          Enum.map(slots, fn {slot, branch} ->
            local = DateTime.shift_zone!(slot.starts_at, branch.time_zone)

            Elixir.Calendar.strftime(local, "%d.%m.%Y %H:%M") <>
              " " <> slot.service_name <> " " <> slot.performer_name <> " " <> branch.name
          end)

        title = organization.name <> " — свободные окна"
        lines = Enum.uniq(lines)
        svg_lines = if url, do: lines ++ [url], else: lines

        {:ok,
         %{
           media_type: "image/svg+xml",
           filename: "ritmica-slots.svg",
           image: image(title, svg_lines, Map.fetch!(@templates, template)),
           text: Enum.join([title | svg_lines], "\n"),
           booking_url: url
         }}
      end
    end)
  end

  def create(_, _, _, _), do: {:error, :invalid_selection}

  defp image(title, lines, {background, foreground}) do
    height = 114 + 36 * length(lines)

    labels =
      lines
      |> Enum.with_index(1)
      |> Enum.map_join(fn {line, i} ->
        ~s(<text x="32" y="#{78 + 36 * i}" font-size="18">#{escaped(line)}</text>)
      end)

    ~s(<svg xmlns="http://www.w3.org/2000/svg" width="1100" height="#{height}" viewBox="0 0 1100 #{height}">) <>
      ~s(<rect width="1100" height="#{height}" rx="18" fill="#{background}"/>) <>
      ~s(<g font-family="sans-serif" fill="#{foreground}">) <>
      ~s(<text x="32" y="60" font-size="30" font-weight="bold">#{escaped(title)}</text>) <>
      labels <> "</g></svg>"
  end

  defp escaped(value) do
    value
    |> String.replace(~r/[\x00-\x08\x0b\x0c\x0e-\x1f]/u, "")
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end
end
