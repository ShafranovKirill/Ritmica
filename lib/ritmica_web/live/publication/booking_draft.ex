defmodule RitmicaWeb.PublicationLive.BookingDraft do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext

  def localized_fields(),
    do: [
      {"name", gettext("Имя")},
      {"phone", gettext("Телефон")},
      {"email", "Email"},
      {"comment", gettext("Комментарий")}
    ]

  def localized_scenarios(),
    do: [
      {"service_first", gettext("Пошаговый"), gettext("Услуга, специалист, затем дата и время")},
      {"performer_first", gettext("Сначала специалист"),
       gettext("Специалист, услуга, затем дата и время")},
      {"time_first", gettext("Сначала дата"),
       gettext("Дата, услуга и специалист, затем свободное время")},
      {"preselected", gettext("С предвыбором"), gettext("Услуга или специалист уже выбраны")},
      {"free_order", gettext("Свободный порядок"), gettext("Посетитель сам выбирает порядок")},
      {"group_schedule", gettext("Расписание групп"),
       gettext("Занятия и свободные места по датам")}
    ]

  alias Ritmica.ClientLogin
  alias Ritmica.Publication
  alias Ritmica.Workplace
  alias Ritmica.Publication.BookingOptions
  alias Ritmica.Publication.IndividualSettings
  alias Ritmica.Publication.DraftUpgrade
  alias RitmicaWeb.PublicPage
  import RitmicaWeb.AdminFields, only: [id: 1]

  def values(data) do
    content = Map.merge(Publication.defaults(), (data.page && data.page.content) || %{})

    content =
      if data.page,
        do: DraftUpgrade.convert(content),
        else: Map.put(content, "form_type", "classic")

    theme = content["theme"]
    paths = content["paths"]

    Map.merge(
      Map.take(content, ~w(branding call sms vk telegram email_login)),
      %{
        "form_type" => content["form_type"],
        "bilingual" => content["bilingual"] == true,
        "locale" => content["locale"] || "ru",
        "analytics_enabled" => content["analytics_enabled"] == true,
        "metrica_enabled" => content["metrica_enabled"] != false,
        "branch_ids" => Enum.map(content["branch_ids"] || [], &to_string/1),
        "individual" => scenario_values(content),
        "conditional" => BookingOptions.settings(content),
        "scenario" =>
          Enum.find(paths, &(&1 in Enum.map(localized_scenarios(), fn {key, _, _} -> key end))) ||
            "service_first",
        "groups" => data.groups && "group_schedule" in paths,
        "mode" => if(content["contact_required"], do: "verified", else: "guest"),
        "name" => theme["name"] || "",
        "description" => theme["description"] || "",
        "contacts" => theme["contacts"] || "",
        "phone" => theme["phone"] || "",
        "website" => theme["website"] || "",
        "email" => theme["email"] || "",
        "performers" => theme["performers"] || "Специалисты",
        "services" => theme["services"] || "Услуги",
        "icon_color" => theme["icon_color"] || "",
        "gradient_color" => theme["gradient_color"] || "",
        "button_color" => theme["button_color"] || "",
        "selection_color" => theme["selection_color"] || "",
        "show_services" => is_map(content["blocks"]["services"]),
        "show_team" => is_map(content["blocks"]["team"]),
        "services_scope" => block_scope(content, "services"),
        "team_scope" => block_scope(content, "team"),
        "color" => PublicPage.color(theme["color"]),
        "logo" => theme["logo"],
        "media" => theme["media"] || %{},
        "background_mode" =>
          theme["background_mode"] ||
            if(get_in(theme, ["media", "background"]), do: "photo", else: "color"),
        "background_color" => theme["background_color"] || "",
        "palette" => theme["palette"] || "light",
        "service" => to_string(get_in(content, ["blocks", "booking", "service_id"])),
        "performer" => to_string(get_in(content, ["blocks", "booking", "performer_id"])),
        "specific" => get_in(content, ["blocks", "booking", "specific"]) == true,
        "fields" =>
          Map.new(
            content["fields"],
            &{&1["key"], %{"visible" => true, "required" => &1["required"] == true}}
          ),
        "consents" => content["consents"],
        "origins" => Enum.join(content["origins"], "\n")
      }
    )
    |> normalize_values()
  end

  def submitted_values(socket, values) do
    values
    |> without_unused()
    |> Map.merge(Map.take(socket.assigns.values, ~w(logo media)))
    |> then(fn submitted ->
      Enum.reduce(
        ~w(phone website email performers services gradient_color icon_color button_color selection_color),
        submitted,
        fn key, acc ->
          Map.put_new(acc, key, socket.assigns.values[key])
        end
      )
    end)
    |> Map.put_new("scenario", socket.assigns.values["scenario"])
    |> Map.put_new("locale", socket.assigns.values["locale"])
    |> Map.put_new("analytics_enabled", socket.assigns.values["analytics_enabled"])
    |> Map.put_new("metrica_enabled", socket.assigns.values["metrica_enabled"])
    |> Map.put_new("form_type", socket.assigns.values["form_type"])
    |> Map.put_new("branch_ids", socket.assigns.values["branch_ids"])
    |> Map.put_new("individual", socket.assigns.values["individual"])
    |> Map.put_new("conditional", socket.assigns.values["conditional"])
    |> Map.put_new("origins", socket.assigns.values["origins"])
    |> Map.put_new("branding", socket.assigns.values["branding"])
    |> normalize_values()
  end

  # LiveView adds these markers to phx-change for fields the editor has not touched.
  defp without_unused(%{} = values) do
    Map.new(values, fn {key, value} -> {key, without_unused(value)} end)
    |> Map.reject(fn {key, _} -> String.starts_with?(key, "_unused_") end)
  end

  defp without_unused(value), do: value

  def normalize_values(values) do
    consents =
      case values["consents"] do
        rows when is_map(rows) ->
          rows |> Enum.sort_by(fn {index, _} -> id(index) || 0 end) |> Enum.map(&elem(&1, 1))

        rows when is_list(rows) ->
          rows

        _ ->
          []
      end

    values
    |> Map.update("individual", scenario_values(%{}), &normalize_scenario_values/1)
    |> Map.put("consents", Enum.map(consents, &Map.put(&1, "required", checked?(&1["required"]))))
    |> Map.update("fields", %{}, fn fields ->
      Map.new(fields, fn {key, field} ->
        {key,
         %{"visible" => checked?(field["visible"]), "required" => checked?(field["required"])}}
      end)
    end)
    |> then(fn values ->
      Enum.reduce(
        ~w(branding bilingual call sms vk telegram email_login groups specific show_services show_team analytics_enabled metrica_enabled),
        values,
        fn key, acc ->
          Map.put(acc, key, checked?(acc[key]))
        end
      )
    end)
  end

  def content(values, data, _role) do
    form_type = values["form_type"]

    previous =
      (data.page && data.page.content) ||
        Map.put(Publication.defaults(), "paths", ["service_first"])

    verified = values["mode"] == "verified"

    methods =
      values
      |> Map.take(~w(call sms vk telegram email_login))
      |> Map.put("contact_required", verified)

    available = Publication.available_login_methods(data.org.id, methods)

    individual =
      case scenario_settings(values["individual"]) do
        :invalid when form_type == "classic" -> previous["individual"]
        scenario -> scenario
      end

    conditional =
      values["conditional"]
      |> Map.update("max_dates", nil, &conditional_limit/1)
      |> Map.update("max_seats", nil, &conditional_limit/1)
      |> Map.update("show_phone", false, &checked?/1)
      |> Map.update("pass_shop_url", nil, fn
        value when value in [nil, ""] -> nil
        value -> String.trim(value)
      end)

    cond do
      form_type not in ~w(classic custom) ->
        {:error, gettext("Выберите классическую или настраиваемую форму.")}

      form_type == "custom" && !BookingOptions.valid?(conditional) ->
        {:error, gettext("Проверьте вид записи, лимиты мест и дат и HTTPS-ссылку на витрину.")}

      individual == :invalid ->
        {:error,
         gettext(
           "Проверьте подписи шагов, координаты и целевые ссылки. У каждой ссылки нужен уникальный путь и хотя бы один предвыбор."
         )}

      verified && Enum.all?(available, &(&1 in ~w(guest email))) ->
        {:error,
         gettext(
           "Для обязательного подтверждения включите доступный звонок, SMS, VK ID или Telegram Login."
         )}

      get_in(values, ["fields", "email", "visible"]) &&
        get_in(values, ["fields", "email", "required"]) &&
          !ClientLogin.configured?(data.org.id, "email") ->
        {:error, gettext("Чтобы запрашивать почту при записи, настройте отправку писем.")}

      (values["analytics_enabled"] ||
         (values["metrica_enabled"] && previous["metrica_enabled"] == false)) &&
          !Enum.any?(values["consents"], &(&1["purpose"] == "analytics" && !&1["required"])) ->
        {:error, gettext("Добавьте добровольное согласие, чтобы включить аналитику.")}

      Enum.any?(
        values["consents"],
        &(String.trim(&1["text"] || "") == "" || !valid_consent_url?(&1["url"]))
      ) ->
        {:error, gettext("Для каждого согласия нужен текст и, при наличии ссылки, HTTPS-адрес.")}

      true ->
        origins =
          String.split(values["origins"] || "", ~r/\s+/, trim: true) |> Enum.uniq()

        blocks =
          layout_blocks(
            previous["blocks"],
            get_in(previous, ["blocks", "booking"]) || %{},
            values,
            data
          )

        theme =
          Map.merge(
            previous["theme"],
            Map.take(
              values,
              ~w(name description contacts phone website email color performers services gradient_color icon_color button_color selection_color logo media background_color background_mode palette)
            )
          )

        {:ok,
         Map.merge(methods, %{
           "form_type" => form_type,
           "branch_ids" => form_ids(values["branch_ids"]),
           "bilingual" => values["bilingual"],
           "locale" => values["locale"],
           "analytics_enabled" => values["analytics_enabled"],
           "metrica_enabled" => values["metrica_enabled"],
           "conditional" =>
             if(form_type == "custom", do: conditional, else: previous["conditional"]),
           "individual" => individual,
           "paths" => previous["paths"],
           "theme" => theme,
           "blocks" => blocks,
           "fields" => contact_fields(values),
           "consents" => consents(values["consents"], previous["consents"]),
           "branding" => values["branding"],
           "origins" => origins
         })}
    end
  end

  defp conditional_limit(value) when is_integer(value), do: value
  defp conditional_limit(value), do: id(value)

  def step_position(order, _, %{"target" => target}), do: Enum.find_index(order, &(&1 == target))
  def step_position(_, source, %{"direction" => "up"}), do: source - 1
  def step_position(_, source, %{"direction" => "down"}), do: source + 1
  def step_position(_, _, _), do: nil

  def scenario_values(content) do
    case content["individual"] do
      %{} = scenario ->
        Map.update!(scenario, "links", fn links ->
          links |> Enum.sort() |> Enum.map(fn {key, link} -> Map.put(link, "key", key) end)
        end)

      _ ->
        defaults = Map.put(IndividualSettings.defaults(), "links", [])

        case List.first(content["paths"] || []) do
          "performer_first" ->
            Map.merge(defaults, %{"format" => "steps", "order" => ~w(performer service time)})

          "time_first" ->
            Map.merge(defaults, %{"format" => "steps", "order" => ~w(time service performer)})

          "service_first" when not is_map_key(content, "form_type") ->
            Map.put(defaults, "format", "steps")

          _ ->
            defaults
        end
    end
  end

  defp normalize_scenario_values(values) do
    values
    |> Map.update("links", [], fn
      links when is_map(links) ->
        links |> Enum.sort_by(fn {index, _} -> id(index) || 0 end) |> Enum.map(&elem(&1, 1))

      links when is_list(links) ->
        links
    end)
    |> Map.put("nearby", checked?(values["nearby"]))
  end

  defp scenario_settings(values) do
    links =
      Enum.map(values["links"], fn link ->
        attributes =
          for key <- ~w(branch_id service_id performer_id),
              value = id(link[key]),
              into: %{},
              do: {key, value}

        campaign = String.trim(link["campaign"] || "")

        attributes =
          if campaign == "", do: attributes, else: Map.put(attributes, "campaign", campaign)

        {String.trim(link["key"] || ""), Map.put(attributes, "mode", link["mode"])}
      end)

    locations =
      for {branch, %{"lat" => lat, "lon" => lon}} <- values["branch_locations"] || %{},
          lat not in ["", nil] or lon not in ["", nil],
          into: %{} do
        {branch, %{"lat" => coordinate(lat), "lon" => coordinate(lon)}}
      end

    normalized =
      values
      |> Map.put("links", Map.new(links))
      |> Map.put("branch_locations", locations)
      |> Map.put_new("branch_view", "list")
      |> Map.put("category_ids", form_ids(values["category_ids"]))
      |> Map.put("excluded_any_ids", form_ids(values["excluded_any_ids"]))
      |> Map.put(
        "excluded_any_by_branch",
        for(
          {branch, raw} <- values["excluded_any_by_branch"] || %{},
          ids = form_ids(raw),
          ids != [],
          into: %{},
          do: {branch, ids}
        )
      )
      |> Map.put("service_id", id(values["service_id"]))
      |> Map.put("performer_id", id(values["performer_id"]))

    if map_size(normalized["links"]) == length(links) and IndividualSettings.valid?(normalized),
      do: normalized,
      else: :invalid
  end

  defp coordinate(value) when is_number(value), do: value

  defp coordinate(value) when is_binary(value) do
    case Float.parse(String.replace(String.trim(value), ",", ".")) do
      {number, ""} -> number
      _ -> nil
    end
  end

  defp coordinate(_), do: nil

  defp form_ids(values),
    do: values |> List.wrap() |> Enum.map(&id/1) |> Enum.reject(&is_nil/1) |> Enum.uniq()

  def block_scope(content, key) do
    case get_in(content, ["blocks", key, "ids"]) do
      ids when is_list(ids) -> Enum.map(ids, &to_string/1)
      _ -> []
    end
  end

  def layout_blocks(previous, booking, values, data) do
    selections = [{"services", data.services}, {"team", data.performers}]

    Enum.reduce(selections, Map.put(previous, "booking", booking), fn {key, options}, blocks ->
      chosen =
        for {_, id} <- options,
            is_integer(id),
            to_string(id) in List.wrap(values[key <> "_scope"]),
            do: id

      if values["show_" <> key],
        do: Map.put(blocks, key, Map.put(Map.get(blocks, key, %{}), "ids", chosen)),
        else: Map.delete(blocks, key)
    end)
  end

  def contact_fields(values) do
    for {key, _} <- localized_fields(),
        key in ~w(name phone) || get_in(values, ["fields", key, "visible"]) do
      %{
        "key" => key,
        "required" => key in ~w(name phone) || get_in(values, ["fields", key, "required"])
      }
    end
  end

  def consents(rows, previous) do
    Enum.map(rows, fn row ->
      original = Enum.find(previous, &(&1["purpose"] == row["purpose"]))

      purpose =
        cond do
          original -> original["purpose"]
          row["purpose"] in ~w(analytics marketing) -> row["purpose"]
          true -> "agreement-" <> Workplace.random_token()
        end

      row = if purpose in ~w(analytics marketing), do: Map.put(row, "required", false), else: row
      current = Map.merge(Map.take(row, ~w(text url required)), %{"purpose" => purpose})

      version =
        if original && Map.take(original, Map.keys(current)) == current,
          do: original["version"],
          else: Workplace.random_token()

      Map.put(current, "version", version)
    end)
  end

  defp valid_consent_url?(url) when url in ["", nil], do: true
  defp valid_consent_url?(url), do: not is_nil(Publication.origin_of(url))

  def checked?(value), do: value in [true, "true"]
end
