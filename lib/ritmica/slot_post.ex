defmodule Ritmica.SlotPost do
  @moduledoc "Downloads an SVG image and post text for a selection of currently free individual slots."

  alias Ritmica.{Access, Publication, Scheduling}
  alias Ritmica.Organizations.Organization
  alias Ritmica.Scheduling.Calendar

  def create(actor, org, selections) when is_list(selections) and length(selections) in 1..20 do
    Access.run_locked(actor, org, :member, "FOR SHARE", fn member ->
      with {:ok, %Organization{} = organization} <-
             Access.found(Ritmica.Blocks.lock_organization(org, "FOR SHARE")),
           {:ok, slots} <- collect(actor, member, selections) do
        url =
          if organization.catalog_public and :online_booking in organization.enabled_blocks and
               match?({:ok, _, _}, Publication.current(org)),
             do: Publication.permanent_url(organization.slug)

        lines =
          Enum.map(slots, fn {slot, branch} ->
            local = DateTime.shift_zone!(slot.starts_at, branch.time_zone)

            Elixir.Calendar.strftime(local, "%d.%m.%Y %H:%M") <>
              " · " <> slot.service_name <> " · " <> slot.performer_name <> " · " <> branch.name
          end)

        title = organization.name <> " — свободные окна"
        lines = Enum.uniq(lines)
        svg_lines = if url, do: lines ++ [url], else: lines

        {:ok,
         %{
           media_type: "image/svg+xml",
           filename: "ritmica-slots.svg",
           image: image(title, svg_lines),
           text: Enum.join([title | svg_lines], "\n"),
           booking_url: url
         }}
      end
    end)
  end

  def create(_, _, _), do: {:error, :invalid_selection}

  defp collect(actor, member, selections) do
    Enum.reduce_while(selections, {:ok, []}, fn selection, {:ok, slots} ->
      case find_slot(actor, member, selection) do
        {:ok, slot} -> {:cont, {:ok, [slot | slots]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, slots} ->
        {:ok, Enum.sort_by(slots, fn {slot, _} -> DateTime.to_unix(slot.starts_at) end)}

      error ->
        error
    end
  end

  defp find_slot(actor, member, %{
         branch_id: branch,
         service_id: service,
         performer_id: performer,
         starts_at: %DateTime{} = time
       })
       when is_integer(performer) and is_integer(service) do
    with {:ok, branch} <- Access.branch(member, branch),
         day = Calendar.local_date(time, branch),
         {:ok, available} <-
           Scheduling.availability(
             actor,
             member.organization_id,
             branch.id,
             service,
             day,
             performer
           ),
         {:ok, slot} <-
           Access.found(
             Enum.find(available.slots, &(DateTime.compare(&1.starts_at, time) == :eq))
           ) do
      {:ok, {slot, branch}}
    end
  end

  defp find_slot(_, _, _), do: {:error, :invalid_selection}

  defp image(title, lines) do
    height = 114 + 36 * length(lines)

    labels =
      lines
      |> Enum.with_index(1)
      |> Enum.map_join(fn {line, i} ->
        ~s(<text x="32" y="#{78 + 36 * i}" font-size="18">#{escaped(line)}</text>)
      end)

    ~s(<svg xmlns="http://www.w3.org/2000/svg" width="1100" height="#{height}" viewBox="0 0 1100 #{height}">) <>
      ~s(<rect width="1100" height="#{height}" rx="18" fill="#f6f3fa"/>) <>
      ~s(<g font-family="sans-serif" fill="#241a31">) <>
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
