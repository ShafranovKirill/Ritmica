defmodule RitmicaWeb.StudioLive.ServiceEditor do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext
  import RitmicaWeb.AdminFields, only: [field: 1, options: 1]
  alias RitmicaWeb.StudioLive.AssignmentEditor

  embed_templates("service_fields.html")
  embed_templates("staff_table.html")

  def fields(assigns) do
    row = assigns.service || struct(Ritmica.Catalog.Service)

    vals =
      Map.merge(
        Map.new(Map.from_struct(row), fn {k, v} -> {Atom.to_string(k), v} end),
        assigns.values
      )

    vals =
      if assigns[:copy] && !Map.has_key?(assigns.values, "name"),
        do:
          Map.update!(vals, "name", &gettext("%{name} — копия", name: String.slice(&1, 0, 152))),
        else: vals

    network? = assigns.data.action == :network_services

    branch_ids =
      if network?,
        do: AssignmentEditor.selected_branches(assigns.values, assigns.data, assigns.service),
        else: [assigns.data.branch.id]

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
      branch_ids: branch_ids,
      needs_branch: network? && branch_ids == [],
      available: staff -- chosen
    )
    |> service_fields()
  end

  def space_applies?(space, service_id),
    do: space.all_services or service_id in space.service_ids

  defp space_selection(assigns) do
    branch_id = to_string(assigns.branch_id)
    options = Map.get(assigns.spaces, assigns.branch_id, [])

    assigned =
      for space <- options, space_applies?(space, assigns.service_id), do: to_string(space.id)

    selected =
      case assigns.values do
        %{"space_ids" => %{^branch_id => ids}} when is_list(ids) -> Enum.reject(ids, &(&1 == ""))
        _ -> assigned
      end

    assigns =
      assign(assigns,
        name: "space_ids[#{branch_id}][]",
        options: options,
        selected: selected,
        hint_id: assigns.id <> "-hint",
        summary_only: not assigns.editable or (length(options) == 1 and selected != [])
      )

    ~H"""
    <fieldset id={@id} class="admin-stack" tabindex="-1" aria-describedby={@hint_id}
      aria-invalid={if @error, do: "true"}>
      <legend>{gettext("Пространства")} · {@branch_name}</legend>
      <input :if={@editable && @options != []} type="hidden" name={@name} value="" />
      <%= if @summary_only do %>
        <p :for={space <- @options} :if={to_string(space.id) in @selected}>
          <input :if={@editable} type="hidden" name={@name} value={space.id} />
          {space.name}
        </p>
      <% else %>
        <div :if={@options != []} class="service-branch-options">
          <SaladUI.Label.label :for={space <- @options} class="service-toggle">
            <RitmicaWeb.WorkplaceControls.checkbox id={"#{@id}-#{space.id}"} name={@name}
              value={space.id} checked={to_string(space.id) in @selected}
              aria-describedby={@hint_id} aria-invalid={if @error, do: "true"} />
            {space.name}
          </SaladUI.Label.label>
        </div>
      <% end %>
      <div id={@hint_id}>
        <p :if={@selected == []} class="work-hint">
          {gettext("Для проведения занятия выберите пространство")}
        </p>
        <p :if={@editable and !@summary_only and Enum.any?(@options, & &1.all_services)}
          class="work-hint">
          {gettext("Если снять отметку у пространства с режимом «Все услуги», оно перейдёт в режим «Только выбранные» и сохранит остальные услуги филиала.")}
        </p>
      </div>
    </fieldset>
    """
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
    |> RitmicaWeb.PhotoGallery.decode("gallery")
    |> booking_policy()
    |> collection_fields()
    |> selected_spaces()
    |> convert_duration()
    |> convert_price("price_min", "price_min_minor")
    |> convert_price("price_max", "price_max_minor")
    |> convert_price("trial_price", "trial_price_minor")
    |> range_price(params)
    |> maybe_clear(params["trial_enabled"] == "false", "trial_price_minor")
    |> maybe_clear(params["service_type"] == "individual", "capacity")
    |> description()
  end

  defp selected_spaces(%{"space_ids" => selections} = params) when is_map(selections) do
    Map.put(
      params,
      "space_ids",
      Map.new(selections, fn
        {branch, ids} when is_list(ids) -> {branch, Enum.reject(ids, &(&1 == ""))}
        pair -> pair
      end)
    )
  end

  defp selected_spaces(params), do: params

  defp collection_fields(params) do
    Enum.reduce(["payment_modes", "pass_type_ids"], params, fn key, acc ->
      case acc[key] do
        values when is_list(values) -> Map.put(acc, key, Enum.reject(values, &(&1 == "")))
        _ -> acc
      end
    end)
  end

  defp booking_policy(%{"booking_policy" => policy} = params) when is_map(policy) do
    policy =
      for {key, value} <- policy, value != "", into: %{} do
        case is_binary(value) && Integer.parse(value) do
          {number, ""} -> {key, number}
          _ -> {key, :invalid}
        end
      end

    Map.put(params, "booking_policy", policy)
  end

  defp booking_policy(params), do: params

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

  @online_fields ~w(preparation schedule_color gallery public_name public_name_en public_description public_description_html payment_modes active_pass_only pass_type_ids prepayment_required pass_required)
  @extra_fields ~w(receipt_name reminder_interval auto_redeem)
  defp section_error?("main", errors),
    do: map_size(Map.drop(errors, @online_fields ++ @extra_fields)) > 0

  defp section_error?("online", errors), do: Enum.any?(@online_fields, &errors[&1])
  defp section_error?("extra", errors), do: Enum.any?(@extra_fields, &errors[&1])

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
