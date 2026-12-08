defmodule RitmicaWeb.StudioLive.ServiceEditor do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext
  import RitmicaWeb.AdminFields, only: [field: 1, options: 1]

  embed_templates("service_fields.html")
  embed_templates("staff_table.html")

  def fields(assigns) do
    row = assigns.service || struct(Ritmica.Catalog.Service)

    vals =
      Map.merge(
        Map.new(Map.from_struct(row), fn {k, v} -> {Atom.to_string(k), v} end),
        assigns.values
      )

    network? = assigns.data.action == :network_services

    branch_ids =
      if network?,
        do:
          RitmicaWeb.StudioLive.AssignmentEditor.selected_branches(
            assigns.values,
            assigns.data,
            assigns.service
          )

    staff =
      if network?,
        do: Enum.filter(assigns.data.staff, &(&1.branch.id in branch_ids)),
        else: assigns.data.staff

    chosen =
      Enum.filter(staff, fn r ->
        selected = get_in(assigns.values, ["staff", r.key, "selected"])

        assigns.values["staff_picker"] == r.key or
          selected == "true" or (is_nil(selected) and not is_nil(r.offer))
      end)

    assigns
    |> assign(
      v: vals,
      rows: chosen,
      staff: staff,
      needs_branch: network? && branch_ids == [],
      available: staff -- chosen
    )
    |> service_fields()
  end

  def staff_rows(branch, people, offerings, service_id) do
    offers = for o <- offerings, o.service_id == service_id, into: %{}, do: {o.performer_id, o}

    Enum.map(people, fn p ->
      %{key: "#{branch.id}-#{p.id}", branch: branch, person: p, offer: offers[p.id]}
    end)
  end

  def staff_params(params, staff) do
    existing = Map.new(staff, &{&1.key, &1.offer})

    Enum.flat_map(Map.get(params, "staff", %{}), fn
      {_key, %{"selected" => "removed"} = row} ->
        [row]

      {key, %{"selected" => "true"} = row} ->
        price = if row["price"] not in ["", nil], do: minor(row["price"])

        if changed_staff?(existing[key], price, row),
          do: [Map.put(row, "price_minor", price)],
          else: []

      _ ->
        []
    end)
  end

  defp changed_staff?(nil, _, _), do: true

  defp changed_staff?(offer, price, row) do
    price != if(!offer.inherits_price, do: offer.price_minor) or
      to_string(offer.duration_minutes) != to_string(row["duration_minutes"]) or
      (is_integer(price) and Map.get(row, "currency", offer.currency) != offer.currency) or
      Map.get(row, "public", to_string(offer.public)) != to_string(offer.public)
  end

  def attributes(params) do
    params
    |> convert_duration()
    |> convert_price("price_min", "price_min_minor")
    |> convert_price("price_max", "price_max_minor")
    |> convert_price("trial_price", "trial_price_minor")
    |> range_price(params)
    |> maybe_clear(params["trial_enabled"] == "false", "trial_price_minor")
    |> maybe_clear(params["service_type"] == "individual", "capacity")
    |> description()
  end

  defp convert_duration(%{"duration_hours" => h, "duration_part" => m} = p) do
    minutes =
      with {hours, ""} <- Integer.parse(h),
           {mins, ""} <- Integer.parse(m),
           true <- hours >= 0 and mins in 0..59,
           do: hours * 60 + mins

    Map.put(p, "duration_minutes", if(is_integer(minutes), do: minutes, else: "invalid"))
  end

  defp convert_duration(p), do: p

  defp convert_price(p, form, key) do
    case Map.fetch(p, form) do
      {:ok, ""} -> Map.put(p, key, nil)
      {:ok, v} -> Map.put(p, key, minor(v))
      :error -> p
    end
  end

  defp range_price(p, %{"range_enabled" => "true"}) do
    if is_nil(p["price_max_minor"]), do: Map.put(p, "price_max_minor", "invalid"), else: p
  end

  defp range_price(p, params),
    do: maybe_clear(p, params["range_enabled"] == "false", "price_max_minor")

  defp minor(v) do
    case price_minor(v) do
      {:ok, minor} -> minor
      _ -> "invalid"
    end
  end

  defp maybe_clear(p, true, key), do: Map.put(p, key, nil)
  defp maybe_clear(p, false, _), do: p

  defp description(%{"public_description_html" => "tiptap:" <> json} = params) do
    with {:ok, %{"type" => "doc", "content" => blocks}} when is_list(blocks) <- Jason.decode(json) do
      Map.put(params, "public_description", Enum.map_join(blocks, "\n", &plain/1))
    else
      _ -> Map.put(params, "public_description", params["public_description_html"])
    end
  end

  defp description(%{"public_description_html" => text} = p),
    do: Map.put(p, "public_description", text)

  defp description(p), do: p
  defp plain(%{"text" => s}) when is_binary(s), do: s
  defp plain(%{"type" => "hardBreak"}), do: "\n"
  defp plain(%{"content" => nodes}) when is_list(nodes), do: Enum.map_join(nodes, &plain/1)
  defp plain(_), do: ""

  defp price_hint(values, service, range) do
    minimum = Map.get(values, "price_min", amount(service["price_min_minor"]))
    maximum = Map.get(values, "price_max", amount(service["price_max_minor"]))
    price = if range, do: "#{minimum}–#{maximum}", else: minimum
    price <> " ₽"
  end

  defp duration_hint(values, total) do
    minutes = convert_duration(values)["duration_minutes"] || total
    gettext("%{minutes} мин", minutes: minutes)
  end

  def price_minor(value) when is_binary(value) and byte_size(value) <= 22 do
    case Regex.run(~r/\A(\d+)(?:[.,](\d{1,2}))?\z/, String.trim(value)) do
      [_, whole, decimals] ->
        {:ok,
         String.to_integer(whole) * 100 + String.to_integer(String.pad_trailing(decimals, 2, "0"))}

      [_, whole] ->
        {:ok, String.to_integer(whole) * 100}

      _ ->
        {:error, {:invalid_field, :price}}
    end
  end

  def price_minor(_), do: {:error, {:invalid_field, :price}}

  defp amount(nil), do: ""
  defp amount(n), do: "#{div(n, 100)},#{String.pad_leading(to_string(rem(n, 100)), 2, "0")}"
  defp enabled?(v), do: v in [true, "true"]
  defp duration_options(values, unit), do: Enum.map(values, &{"#{&1} #{unit}", &1})

  defp plural(n, one, few, many) do
    cond do
      rem(n, 100) in 11..14 -> many
      rem(n, 10) == 1 -> one
      rem(n, 10) in 2..4 -> few
      true -> many
    end
  end

  defp reminder_options do
    periods =
      for(d <- 7..31, do: {d, "d", d}) ++
        for(w <- 5..20, w != 13, do: {w, "w", w * 7}) ++
        for m <- [2, 3, 4, 6, 12], do: {m, "m", m * 30}

    [
      {gettext("Не отправлять"), ""}
      | for {n, unit, _} <- Enum.sort_by(periods, &elem(&1, 2)) do
          word =
            case unit do
              "d" -> plural(n, "день", "дня", "дней")
              "w" -> plural(n, "неделя", "недели", "недель")
              "m" -> plural(n, "месяц", "месяца", "месяцев")
            end

          {"#{n} #{word} после визита", "#{n}#{unit}"}
        end
    ]
  end

  attr(:name, :string, required: true)
  attr(:label, :string, required: true)
  attr(:checked, :any, required: true)
  attr(:switch, :boolean, default: false)

  defp toggle(assigns) do
    ~H"""
    <SaladUI.Label.label class="service-toggle"><RitmicaWeb.WorkplaceControls.checkbox name={@name} value="true" checked={enabled?(@checked)} role={if @switch, do: "switch"} />{@label}</SaladUI.Label.label>
    """
  end
end
