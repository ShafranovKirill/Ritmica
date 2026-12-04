defmodule RitmicaWeb.GrowthLive do
  @moduledoc false
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, options: 1, booking_price: 2]
  alias Ritmica.{Analytics, Campaigns, Catalog, CRM, Notifications, Organizations, Workplace}
  alias RitmicaWeb.{AdminFields, OperationsLive}

  @crm [
    categories: "Категории",
    segments: "Сегменты",
    funnel: "Воронка",
    loyalty: "Лояльность",
    campaigns: "Кампании"
  ]
  @advertising [
    connections: "Подключения",
    sources: "Источники и расходы",
    conversions: "Конверсии"
  ]
  @stages [
    {"Новый", "new"},
    {"Связались", "contacted"},
    {"Записан", "booked"},
    {"Удержан", "retained"},
    {"Потерян", "lost"}
  ]
  @goals [
    {"Запись подтверждена", "confirmed"},
    {"Визит завершён", "completed"},
    {"Отмена", "cancelled"},
    {"Неявка", "no_show"}
  ]
  @channels [{"SMS", "sms"}, {"Push", "push"}]
  @criteria ~w(name branch_id category_id stage)

  def stages, do: @stages

  def crm_sections(%{role: role, enabled_blocks: blocks}) when role in [:owner, :admin] do
    if :crm in blocks,
      do: Enum.reject(@crm, &(role != :owner and elem(&1, 0) in [:loyalty, :campaigns])),
      else: []
  end

  def crm_sections(_), do: []

  def advertising_sections(%{role: :owner, enabled_blocks: blocks}) do
    if :advertising in blocks, do: @advertising, else: []
  end

  def advertising_sections(_), do: []

  def path(org, section, branch, params \\ %{}) do
    area = if Keyword.has_key?(@crm, section), do: "crm", else: "advertising"
    params = if branch, do: Map.put(params, "branch", branch), else: params
    base = "/admin/organizations/#{org}/#{area}/#{section}"
    if map_size(params) == 0, do: base, else: base <> "?" <> URI.encode_query(params)
  end

  @impl true
  def mount(_, _, socket) do
    {:ok,
     assign(socket,
       data: nil,
       error: nil,
       load_error: nil,
       notice: nil,
       draft: %{},
       preview: nil,
       key: nil,
       stages: @stages,
       goals: @goals,
       channels: @channels,
       criteria_keys: @criteria
     )}
  end

  @impl true
  def handle_params(params, _, socket) do
    params = Map.filter(params, fn {_, value} -> is_binary(value) end)

    key =
      case Ecto.UUID.cast(params["op"]) do
        {:ok, uuid} -> uuid
        _ -> Ecto.UUID.generate()
      end

    {:noreply,
     socket
     |> assign(params: params, key: key, draft: %{}, preview: nil, error: nil, notice: nil)
     |> refresh()}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket),
    do: {:noreply, socket |> assign(draft: %{}, preview: nil) |> refresh()}

  @impl true
  def handle_event(event, params, socket) do
    params = Map.filter(params, fn {_, value} -> is_binary(value) end)
    socket = refresh(socket)

    {:noreply,
     if(socket.assigns.data,
       do: command(event, params, socket.assigns.data, socket),
       else: socket
     )}
  end

  defp refresh(socket) do
    %{actor: actor, work_token: token} = socket.assigns

    with {:ok, %{account_id: ^actor}} <- Workplace.authenticate(token, "staff") do
      case load(socket.assigns) do
        {:ok, data} -> assign(socket, data: data, load_error: nil)
        {:error, reason} -> assign(socket, data: nil, preview: nil, load_error: message(reason))
      end
    else
      _ -> socket |> assign(data: nil, draft: %{}, preview: nil) |> redirect(to: "/admin/sign-in")
    end
  rescue
    DBConnection.ConnectionError ->
      assign(socket, data: nil, preview: nil, load_error: "Ошибка загрузки. Повторите запрос.")
  end

  defp load(%{actor: actor, params: params, live_action: area}) do
    org_id = id(params["org"])

    with {:ok, orgs} <- Organizations.list_for_account(actor),
         %{} = org <- Enum.find(orgs, &(&1.id == org_id)),
         sections = if(area == :crm, do: crm_sections(org), else: advertising_sections(org)),
         {section, title} <- Enum.find(sections, &(to_string(elem(&1, 0)) == params["section"])),
         {:ok, branches} <- Organizations.list_branches(actor, org.id),
         {:ok, branch} <- select_branch(branches, params["branch"]),
         {:ok, content} <- content(section, actor, org, branch, params) do
      {:ok,
       Map.merge(content, %{
         org: org,
         branch: branch,
         branches: branches,
         section: section,
         sections: sections,
         title: title
       })}
    else
      nil -> {:error, :forbidden}
      error -> error
    end
  end

  defp select_branch(branches, raw) do
    if raw do
      case Enum.find(branches, &(&1.id == id(raw))) do
        nil -> {:error, :forbidden}
        branch -> {:ok, branch}
      end
    else
      {:ok, List.first(branches)}
    end
  end

  defp content(:categories, actor, org, _, _) do
    with {:ok, categories} <- CRM.categories(actor, org.id), do: {:ok, %{categories: categories}}
  end

  defp content(:segments, actor, org, _, params) do
    with {:ok, criteria} <- criteria(params),
         {:ok, categories} <- CRM.categories(actor, org.id),
         {:ok, segments} <- CRM.segments(actor, org.id),
         {:ok, rows, filters, next} <- segment_rows(actor, org.id, segments, params, criteria) do
      {:ok,
       %{categories: categories, segments: segments, rows: rows, filters: filters, next: next}}
    end
  end

  defp content(:funnel, actor, org, branch, params) do
    filter = if branch, do: %{"branch_id" => branch.id}, else: %{}

    with {:ok, rows} <- CRM.search(actor, org.id, filter),
         {:ok, categories} <- CRM.categories(actor, org.id) do
      stage =
        Enum.find_value(@stages, "new", fn {_, key} -> if key == params["stage"], do: key end)

      {:ok,
       %{columns: Enum.group_by(rows, & &1.stage), categories: categories, mobile_stage: stage}}
    end
  end

  defp content(:loyalty, actor, org, branch, params) do
    filter = if branch, do: %{"branch_id" => branch.id}, else: %{}

    filter =
      if params["name"] not in [nil, ""],
        do: Map.put(filter, "name", params["name"]),
        else: filter

    with {:ok, rules} <- CRM.discounts(actor, org.id),
         {:ok, services} <- Catalog.list_services(actor, org.id),
         {:ok, rows} <- CRM.search(actor, org.id, filter) do
      names = Map.new(rows, &{&1.id, &1.name})

      {:ok,
       %{
         rows: rows,
         services: services,
         names: names,
         rules: Enum.filter(rules, &Map.has_key?(names, &1.customer_id))
       }}
    end
  end

  defp content(:campaigns, actor, org, _, params) do
    with {:ok, campaigns} <- Campaigns.list(actor, org.id),
         {:ok, segments} <- CRM.segments(actor, org.id),
         {:ok, result} <- campaign_result(actor, org.id, campaigns, params),
         {:ok, rules} <- Notifications.list_rules(actor, org.id) do
      channels =
        for rule <- rules, rule.event == :campaign, into: %{}, do: {rule.channel, rule.enabled}

      {:ok,
       %{campaigns: campaigns, segments: segments, result: result, campaign_channels: channels}}
    end
  end

  defp content(section, actor, org, branch, params)
       when section in [:connections, :sources, :conversions] do
    with {:ok, connections} <- Analytics.connections(actor, org.id) do
      active = Enum.find(connections, & &1.active)

      selected =
        Enum.find(connections, &(&1.id == id(params["connection"]))) || active ||
          List.first(connections)

      zone = (selected && selected.time_zone) || (branch && branch.time_zone) || "Europe/Moscow"
      today = DateTime.now!(zone) |> DateTime.to_date()
      start = params["from"] || Date.to_iso8601(Date.add(today, -29))
      stop = params["to"] || Date.to_iso8601(today)

      data = %{
        connections: connections,
        active: active,
        selected: selected,
        from: start,
        to: stop,
        zone: zone,
        report: nil,
        conversions: nil,
        imports: [],
        report_error: nil
      }

      {:ok, load_report(section, actor, org.id, data, params)}
    end
  end

  defp load_report(section, actor, org, %{selected: connection} = data, params)
       when section in [:sources, :conversions] and not is_nil(connection) do
    with {:ok, first, last} <- dates(data.from, data.to),
         {:ok, report} <- Analytics.report(actor, org, connection.id, first, last) do
      case section do
        :sources ->
          case Analytics.activity(actor, org, connection.id) do
            {:ok, activity} -> %{data | report: report, imports: activity.imports}
            {:error, reason} -> %{data | report_error: message(reason)}
          end

        :conversions ->
          case Analytics.conversions(actor, org, connection.id, first, last, id(params["before"])) do
            {:ok, rows} -> %{data | report: report, conversions: rows}
            {:error, reason} -> %{data | report_error: message(reason)}
          end
      end
    else
      {:error, reason} -> %{data | report_error: message(reason)}
    end
  end

  defp load_report(_, _, _, data, _), do: data

  defp segment_rows(actor, org, segments, %{"segment" => raw} = params, _) do
    with %{id: segment} <- Enum.find(segments, &(&1.id == id(raw))),
         {:ok, page} <- CRM.segment_members(actor, org, segment, 100, id(params["after"]) || 0) do
      {:ok, page.rows, page.filters, page.next}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp segment_rows(actor, org, _, _, filters) do
    with {:ok, rows} <- CRM.search(actor, org, filters), do: {:ok, rows, filters, nil}
  end

  defp campaign_result(_, _, _, params) when not is_map_key(params, "campaign"), do: {:ok, nil}

  defp campaign_result(actor, org, campaigns, params) do
    with %{id: campaign_id} = campaign <- Enum.find(campaigns, &(&1.id == id(params["campaign"]))),
         {:ok, page} <-
           Campaigns.results(actor, org, campaign_id, nil, 100, id(params["after"]) || 0),
         {:ok, results} <- Campaigns.results(actor, org, campaign_id) do
      {:ok, %{campaign: campaign, page: page, counts: Enum.frequencies_by(results, & &1.status)}}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp command("filters", values, %{section: section} = data, socket) do
    keys =
      case section do
        :segments -> @criteria
        :loyalty -> ["name"]
        :funnel -> ["stage"]
        section when section in [:sources, :conversions] -> ~w(connection from to)
        _ -> []
      end

    patch(socket, data, Map.take(values, keys) |> nonempty())
  end

  defp command("category", %{"name" => name}, %{section: :categories, org: org}, socket)
       when is_binary(name) do
    finish(
      socket,
      CRM.save_category(socket.assigns.actor, org.id, String.trim(name)),
      "Категория сохранена."
    )
  end

  defp command("segment", %{"segment_name" => name}, %{section: :segments} = data, socket)
       when is_binary(name) do
    finish(
      socket,
      CRM.save_segment(socket.assigns.actor, data.org.id, String.trim(name), data.filters),
      "Сегмент сохранён."
    )
  end

  defp command("stage", %{"client" => raw, "stage" => stage}, %{section: :funnel} = data, socket) do
    with true <- stage in Enum.map(@stages, &elem(&1, 1)),
         %{} = client <- Enum.find(List.flatten(Map.values(data.columns)), &(&1.id == id(raw))) do
      finish(
        socket,
        CRM.move_stage(socket.assigns.actor, data.org.id, client.id, stage),
        "Этап сохранён."
      )
    else
      _ -> fail(socket, :invalid_input)
    end
  end

  defp command("discount", values, %{section: :loyalty} = data, socket) do
    socket = assign(socket, draft: values)

    with customer when is_integer(customer) <- id(values["customer"]),
         service when is_integer(service) <- id(values["service"]),
         {percent, ""} when percent in 0..100 <- Integer.parse(values["percent"] || ""),
         {priority, ""} when priority in -1000..1000 <- Integer.parse(values["priority"] || "") do
      result =
        CRM.set_discount(
          socket.assigns.actor,
          data.org.id,
          customer,
          service,
          String.trim(values["name"] || ""),
          percent,
          priority,
          values["combinable"] == "true"
        )

      finish(socket, result, "Скидка сохранена.")
    else
      _ -> fail(socket, :invalid_input)
    end
  end

  defp command(
         "channel",
         %{"channel" => raw, "enabled" => desired},
         %{section: :campaigns} = data,
         socket
       )
       when desired in ["true", "false"] do
    case channel(raw) do
      nil ->
        fail(socket, :invalid_input)

      channel ->
        finish(
          socket,
          Notifications.configure(
            socket.assigns.actor,
            data.org.id,
            :campaign,
            channel,
            desired == "true"
          ),
          "Настройки канала сохранены."
        )
    end
  end

  defp command("preview", values, %{section: :campaigns} = data, socket) do
    socket = assign(socket, draft: values, preview: nil, notice: nil)

    with segment when is_integer(segment) <- id(values["segment"]),
         channel when channel in [:sms, :push] <- channel(values["channel"]),
         body when is_binary(body) <- values["body"],
         {:ok, preview} <-
           Campaigns.preview(socket.assigns.actor, data.org.id, segment, channel, body) do
      assign(socket,
        preview: Map.merge(preview, %{segment: segment, channel: channel, body: body}),
        error: nil
      )
    else
      {:error, reason} -> fail(socket, reason)
      _ -> fail(socket, :invalid_input)
    end
  end

  defp command("edit-campaign", _, %{section: :campaigns}, socket),
    do: assign(socket, preview: nil, error: nil)

  defp command(
         "launch",
         _,
         %{section: :campaigns} = data,
         %{assigns: %{preview: %{enabled: true} = preview}} = socket
       ) do
    case Campaigns.start(
           socket.assigns.actor,
           data.org.id,
           socket.assigns.key,
           preview.segment,
           preview.channel,
           preview.body,
           preview.fingerprint
         ) do
      {:ok, campaign} -> patch(socket, data, %{"campaign" => campaign})
      {:error, reason} -> socket |> assign(preview: nil) |> fail(reason)
    end
  end

  defp command("resume", _, %{section: :campaigns, result: %{campaign: campaign}} = data, socket) do
    finish(
      socket,
      Campaigns.resume(socket.assigns.actor, data.org.id, campaign.id),
      "Результаты будут обновлены."
    )
  end

  defp command("connection", values, %{section: :connections} = data, socket) do
    attrs = Map.take(values, ~w(counter_id direct_login secret_ref time_zone include_vat))
    socket = assign(socket, draft: Map.delete(attrs, "secret_ref"))

    finish(
      socket,
      Analytics.configure(socket.assigns.actor, data.org.id, attrs),
      "Подключение сохранено."
    )
  end

  defp command("goals", values, %{section: :connections, active: active} = data, socket)
       when not is_nil(active) do
    attrs = Map.take(values, Enum.map(@goals, &elem(&1, 1))) |> nonempty()

    if id(values["connection"]) == active.id do
      finish(
        socket,
        Analytics.save_goals(socket.assigns.actor, data.org.id, active.id, attrs),
        "Цели сохранены."
      )
    else
      fail(socket, :not_found)
    end
  end

  defp command(
         "disconnect",
         %{"connection" => raw},
         %{section: :connections, active: active} = data,
         socket
       )
       when not is_nil(active) do
    if id(raw) == active.id do
      finish(
        socket,
        Analytics.disconnect(socket.assigns.actor, data.org.id, active.id),
        "Подключение отключено."
      )
    else
      fail(socket, :not_found)
    end
  end

  defp command("import", _, %{section: :sources, selected: %{active: true}} = data, socket) do
    with {:ok, first, last} <- dates(data.from, data.to) do
      finish(
        socket,
        Analytics.import_costs(socket.assigns.actor, data.org.id, first, last, data.selected.id),
        "Запрос на загрузку расходов поставлен в очередь."
      )
    else
      {:error, reason} -> fail(socket, reason)
    end
  end

  defp command(_, _, _, socket), do: socket

  defp finish(socket, {:ok, _}, notice),
    do: socket |> assign(notice: notice, error: nil, draft: %{}) |> refresh()

  defp finish(socket, {:error, reason}, _), do: fail(socket, reason)

  defp fail(socket, reason), do: assign(socket, error: message(reason), notice: nil)
  defp patch(socket, data, query), do: push_patch(socket, to: towards(data, query))

  defp towards(data, query \\ %{}),
    do: path(data.org.id, data.section, data.branch && data.branch.id, query)

  defp criteria(params) do
    Map.take(params, @criteria)
    |> nonempty()
    |> Enum.reduce_while({:ok, %{}}, fn
      {key, raw}, {:ok, acc} when key in ["category_id", "branch_id"] ->
        if value = id(raw),
          do: {:cont, {:ok, Map.put(acc, key, value)}},
          else: {:halt, {:error, :invalid_input}}

      {key, value}, {:ok, acc} ->
        {:cont, {:ok, Map.put(acc, key, value)}}
    end)
  end

  defp nonempty(params), do: Map.reject(params, fn {_, v} -> v in [nil, ""] end)
  defp channel("sms"), do: :sms
  defp channel("push"), do: :push
  defp channel(_), do: nil

  defp dates(from, to) do
    with {:ok, first} <- Date.from_iso8601(from),
         {:ok, last} <- Date.from_iso8601(to),
         true <- Date.compare(first, last) != :gt do
      {:ok, first, last}
    else
      _ -> {:error, :invalid_period}
    end
  end

  defp conversion_visit(data, booking, params) do
    query =
      %{
        "from_conversion" => "1",
        "connection" => data.selected.id,
        "from" => data.from,
        "to" => data.to
      }
      |> Map.merge(Map.take(params, ["before"]))
      |> URI.encode_query()

    "/admin/organizations/#{data.org.id}/visits/#{booking}?" <> query
  end

  defp client_path(org, client),
    do: OperationsLive.path(org, :clients, client.branch_id, %{"client" => client.id})

  defp category(categories, id),
    do: Enum.find_value(categories, "Без категории", &(&1.id == id && &1.name))

  defp label(options, value),
    do:
      Enum.find_value(options, "—", fn {name, key} ->
        if to_string(key) == to_string(value), do: name
      end)

  defp status(nil), do: "Без отправки"
  defp status(:pending), do: "В очереди"
  defp status(:sending), do: "Отправляется"
  defp status(:accepted), do: "Принято провайдером"
  defp status(:delivered), do: "Доставлено"
  defp status(:processed), do: "Учтено"
  defp status(:complete), do: "Загружено"
  defp status(:failed), do: "Ошибка"
  defp status(:unknown), do: "Не подтверждено"
  defp status(:skipped), do: "Пропущено"
  defp status(:superseded), do: "Заменено"

  defp skip_reason("consent"), do: "Нет согласия на маркетинг"
  defp skip_reason("destination"), do: "Нет доступного адресата"
  defp skip_reason("provider"), do: "Провайдер канала недоступен"
  defp skip_reason("channel"), do: "Канал отключён"
  defp skip_reason(_), do: "—"

  defp message(:forbidden), do: "Раздел недоступен для вашей роли или выключен."
  defp message(:not_found), do: "Запись недоступна."
  defp message(:provider_not_configured), do: "Провайдер для этого канала не подключён."
  defp message(:channel_disabled), do: "Канал кампаний отключён."

  defp message(:audience_changed),
    do: "Аудитория изменилась. Проверьте её ещё раз перед запуском."

  defp message(:audience_too_large),
    do: "В сегменте больше 1000 клиентов. Уточните условия отбора."

  defp message(:import_period_too_long), do: "Выберите для импорта период до 31 дня."
  defp message(:direct_not_connected), do: "Для импорта нужно активное подключение Директа."
  defp message(:invalid_period), do: "Проверьте даты периода."

  defp message(%Ecto.Changeset{} = changeset) do
    labels = %{
      counter_id: "ID счётчика",
      goals: "Цели",
      direct_login: "Логин Директа",
      secret_ref: "Имя переменной",
      time_zone: "Часовой пояс",
      currency: "Валюта",
      include_vat: "НДС"
    }

    fields =
      changeset.errors
      |> Keyword.keys()
      |> Enum.uniq()
      |> Enum.map_join(", ", &Map.get(labels, &1, "Параметры"))

    "Проверьте поля — " <> fields <> "."
  end

  defp message(_), do: "Не удалось сохранить или загрузить данные. Проверьте введённые значения."
end
