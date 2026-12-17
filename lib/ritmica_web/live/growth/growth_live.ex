defmodule RitmicaWeb.GrowthLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, options: 1, booking_price: 2]
  alias Ritmica.{Campaigns, Catalog, CRM, Notifications, Organizations, Workplace}
  alias RitmicaWeb.{AdminFields, OperationsLive}
  import RitmicaWeb.GrowthLive.Fields, only: [label: 2, message: 1, status: 1]
  alias RitmicaWeb.GrowthLive.{Advertising, CampaignComposer, CampaignRegistry, Conversions}

  defp localized_crm(),
    do: [
      categories: gettext("Категории"),
      segments: gettext("Сегменты"),
      funnel: gettext("Воронка"),
      loyalty: gettext("Персональные скидки"),
      bonuses: gettext("Бонусы клиентов"),
      campaigns: gettext("Кампании")
    ]

  defp localized_advertising(),
    do: [
      connections: gettext("Подключения"),
      sources: gettext("Источники и расходы"),
      conversions: gettext("Конверсии")
    ]

  defp localized_stages(),
    do: [
      {gettext("Новый"), "new"},
      {gettext("Связались"), "contacted"},
      {gettext("Записан"), "booked"},
      {gettext("Удержан"), "retained"},
      {gettext("Потерян"), "lost"}
    ]

  defp localized_goals(),
    do: [
      {gettext("Запись подтверждена"), "confirmed"},
      {gettext("Визит завершён"), "completed"},
      {gettext("Отмена"), "cancelled"},
      {gettext("Неявка"), "no_show"}
    ]

  @criteria ~w(name branch_id category_id stage tag last_visit_from last_visit_until pass_status turnover_min turnover_max currency)

  def stages, do: localized_stages()
  def goals, do: localized_goals()

  def crm_sections(%{role: role, enabled_blocks: blocks} = org) when role in [:owner, :admin] do
    if :crm in blocks and Ritmica.Permissions.available?(org, :crm),
      do:
        Enum.reject(localized_crm(), &(role != :owner and elem(&1, 0) in [:loyalty, :campaigns])),
      else: []
  end

  def crm_sections(_), do: []

  def advertising_sections(%{role: :owner, enabled_blocks: blocks}) do
    if :advertising in blocks, do: localized_advertising(), else: []
  end

  def advertising_sections(_), do: []

  def path(org, section, branch, params \\ %{}) do
    area = if Keyword.has_key?(localized_crm(), section), do: "crm", else: "network/advertising"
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
       key: nil,
       stages: localized_stages(),
       goals: localized_goals(),
       channels: CampaignComposer.channels(),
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
     |> assign(params: params, key: key, draft: %{}, error: nil, notice: nil)
     |> refresh()}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket),
    do: {:noreply, socket |> assign(draft: %{}, key: Ecto.UUID.generate()) |> refresh()}

  @impl true
  def handle_event("filters", params, %{assigns: %{data: %{section: :funnel} = data}} = socket) do
    query =
      params
      |> Map.take(~w(name sort))
      |> Map.filter(fn {_, v} -> is_binary(v) end)
      |> Map.update("name", "", &String.trim/1)
      |> Map.put("stage", data.stage)
      |> nonempty()

    {:noreply, push_patch(socket, to: towards(data, query), replace: true)}
  end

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
        {:error, reason} -> assign(socket, data: nil, load_error: message(reason))
      end
    else
      _ -> socket |> assign(data: nil, draft: %{}) |> redirect(to: "/admin/sign-in")
    end
  rescue
    DBConnection.ConnectionError ->
      assign(socket, data: nil, load_error: gettext("Ошибка загрузки. Повторите запрос."))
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
       %{
         categories: categories,
         segments: segments,
         rows: rows,
         filters: filters,
         fields: segment_fields(filters),
         next: next
       }}
    end
  end

  defp content(:funnel, actor, org, %{id: branch}, params) do
    options = %{
      name: params["name"],
      stage: params["stage"],
      page: id(params["page"]) || 1,
      order: RitmicaWeb.FilterBar.customer_order(params["sort"])
    }

    CRM.Funnel.load(actor, org.id, branch, options)
  end

  defp content(:funnel, _, _, nil, _), do: {:error, :not_found}

  defp content(:bonuses, actor, org, %{id: branch}, params) do
    CRM.bonus_balances(actor, org.id, branch, params["name"], id(params["after"]) || 0)
  end

  defp content(:bonuses, _, _, nil, _), do: {:error, :not_found}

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
         customers: Map.new(rows, &{&1.id, &1}),
         rules: Enum.filter(rules, &Map.has_key?(names, &1.customer_id))
       }}
    end
  end

  defp content(:campaigns, actor, org, _, params),
    do: CampaignRegistry.load(actor, org, params)

  defp content(:conversions, actor, org, branch, params),
    do: Conversions.load(actor, org, branch, params)

  defp content(section, actor, org, branch, params) when section in [:connections, :sources],
    do: Advertising.load(section, actor, org, branch, params)

  defp segment_rows(actor, org, segments, %{"segment" => raw} = params, _) do
    with %{id: segment} <- Enum.find(segments, &(&1.id == id(raw))),
         {:ok, page} <-
           CRM.segment_members(
             actor,
             org,
             segment,
             100,
             id(params["after"]) || 0,
             RitmicaWeb.FilterBar.customer_order(params["sort"])
           ) do
      {:ok, page.rows, page.filters, page.next}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp segment_rows(actor, org, _, params, filters) do
    with {:ok, page} <-
           CRM.search_page(
             actor,
             org,
             filters,
             id(params["after"]) || 0,
             RitmicaWeb.FilterBar.customer_order(params["sort"])
           ),
         do: {:ok, page.rows, filters, page.next}
  end

  defp segment_fields(%{"turnover" => turnover} = filters) do
    filters
    |> Map.delete("turnover")
    |> Map.put("currency", turnover["currency"])
    |> Map.put("turnover_min", decimal_amount(turnover["min_minor"]))
    |> Map.put("turnover_max", decimal_amount(turnover["max_minor"]))
  end

  defp segment_fields(filters), do: filters

  defp decimal_amount(minor),
    do: "#{div(minor, 100)}." <> String.pad_leading(to_string(rem(minor, 100)), 2, "0")

  defp command("choose-segment", %{"segment" => raw}, %{section: :segments} = data, socket) do
    if raw == "" || Enum.any?(data.segments, &(&1.id == id(raw))) do
      query = Map.take(socket.assigns.params, ["sort"]) |> Map.put("segment", raw) |> nonempty()
      patch(socket, data, query)
    else
      socket
    end
  end

  defp command("segment-search", %{"name" => term}, %{section: :segments} = data, socket) do
    query = data.fields |> Map.take(@criteria) |> Map.put("name", term)
    query = Map.merge(query, Map.take(socket.assigns.params, ["sort"])) |> nonempty()
    push_patch(socket, to: towards(data, query), replace: true)
  end

  defp command("filters", values, %{section: :segments} = data, socket) do
    filters = Map.take(values, @criteria) |> nonempty()

    filters =
      if filters["turnover_min"] || filters["turnover_max"],
        do: filters,
        else: Map.delete(filters, "currency")

    case criteria(filters) do
      {:ok, parsed} ->
        query =
          if socket.assigns.params["segment"] && parsed == data.filters,
            do: Map.take(socket.assigns.params, ["segment"]),
            else: filters

        patch(socket, data, Map.merge(query, Map.take(values, ["sort"])) |> nonempty())

      {:error, reason} ->
        assign(socket, :error, message(reason))
    end
  end

  defp command("filters", values, %{section: section} = data, socket) do
    keys =
      case section do
        key when key in [:loyalty, :bonuses] -> ["name"]
        :sources -> ~w(connection from to)
        :conversions -> ~w(connection from to sort)
        :campaigns -> ~w(campaign sort status)
        _ -> []
      end

    patch(socket, data, Map.take(values, keys) |> nonempty())
  end

  defp command("category", %{"name" => name}, %{section: :categories, org: org}, socket)
       when is_binary(name) do
    finish(
      socket,
      CRM.save_category(socket.assigns.actor, org.id, String.trim(name)),
      gettext("Категория сохранена.")
    )
  end

  defp command("segment", %{"segment_name" => name}, %{section: :segments} = data, socket)
       when is_binary(name) do
    finish(
      socket,
      CRM.save_segment(socket.assigns.actor, data.org.id, String.trim(name), data.filters),
      gettext("Сегмент сохранён.")
    )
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

      finish(socket, result, gettext("Скидка сохранена."))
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
    case CampaignComposer.channel(raw) do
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
          gettext("Настройки канала сохранены.")
        )
    end
  end

  defp command("resume", _, %{section: :campaigns, result: %{campaign: campaign}} = data, socket) do
    finish(
      socket,
      Campaigns.resume(socket.assigns.actor, data.org.id, campaign.id),
      gettext("Результаты будут обновлены.")
    )
  end

  defp command(event, values, %{section: section} = data, socket)
       when section in [:connections, :sources] do
    case Advertising.command(event, values, data, socket.assigns.actor) do
      {:handled, result, notice, draft} -> finish(assign(socket, :draft, draft), result, notice)
      :ignore -> socket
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
    with {:ok, turnover} <- turnover_filter(params) do
      criteria =
        Map.take(params, @criteria -- ~w(turnover_min turnover_max currency)) |> nonempty()

      parse_criteria(Map.merge(criteria, turnover))
    end
  end

  defp turnover_filter(params) do
    case {params["turnover_min"], params["turnover_max"]} do
      {lo, hi} when lo in [nil, ""] and hi in [nil, ""] ->
        {:ok, %{}}

      {lo, hi} ->
        with lo when is_integer(lo) <- AdminFields.amount_minor(lo),
             hi when is_integer(hi) and hi >= lo <- AdminFields.amount_minor(hi) do
          {:ok,
           %{
             "turnover" => %{
               "currency" => params["currency"],
               "min_minor" => lo,
               "max_minor" => hi
             }
           }}
        else
          _ -> {:error, :invalid_turnover}
        end
    end
  end

  defp parse_criteria(criteria) do
    criteria
    |> Enum.reduce_while({:ok, %{}}, fn
      {key, raw}, {:ok, acc} when key in ["category_id", "branch_id"] ->
        if value = id(raw),
          do: {:cont, {:ok, Map.put(acc, key, value)}},
          else: {:halt, {:error, :invalid_input}}

      {key, value}, {:ok, acc} ->
        {:cont, {:ok, Map.put(acc, key, value)}}
    end)
  end

  defp advertising_paths(%{section: section, org: org, branch: branch}, params)
       when section in [:sources, :conversions] do
    Map.new([:sources, :conversions], fn target ->
      {target,
       path(org.id, target, branch && branch.id, Map.take(params, ~w(connection from to)))}
    end)
  end

  defp advertising_paths(_, _), do: %{}

  defp nonempty(params), do: Map.reject(params, fn {_, v} -> v in [nil, ""] end)

  defp funnel_steps(totals) do
    [
      {"all", gettext("В базе"), nil, "unbooked", gettext("Без записи")},
      {"booked", gettext("Записались"), "all", "waiting", gettext("Без визита")},
      {"visited", gettext("Пришли"), "booked", "once", gettext("Один визит")},
      {"repeat", gettext("Вернулись"), "visited", nil, nil}
    ]
    |> Enum.map(fn {key, title, previous, gap, label} ->
      %{
        key: key,
        title: title,
        count: totals[key],
        gap: gap,
        label: label,
        width: totals[key] * 100 / max(totals["all"], 1),
        conversion: conversion(totals[key], totals[previous])
      }
    end)
  end

  defp conversion(_, n) when n in [nil, 0], do: "—"

  defp conversion(n, total) do
    percent = round(n * 1000 / total)

    if rem(percent, 10) == 0,
      do: "#{div(percent, 10)}%",
      else: "#{div(percent, 10)},#{rem(percent, 10)}%"
  end

  defp funnel_path(data, params, stage, page \\ 1) do
    query = Map.take(params, ~w(name sort)) |> Map.put("stage", stage)
    towards(data, if(page > 1, do: Map.put(query, "page", page), else: query))
  end

  defp client_path(%{org: org, branch: branch, section: section}, client, params) do
    context =
      params
      |> Map.take(@criteria ++ ~w(segment after page sort campaign status))
      |> Map.new(fn {key, value} -> {"crm_" <> key, value} end)
      |> Map.put("crm_section", to_string(section))
      |> Map.put("client", client.id)

    context = if branch, do: Map.put(context, "crm_branch", branch.id), else: context
    OperationsLive.path(org.id, :clients, client.branch_id, context)
  end

  defp category(categories, id),
    do: Enum.find_value(categories, gettext("Без категории"), &(&1.id == id && &1.name))

  defp skip_reason("consent"), do: gettext("Нет согласия на маркетинг")
  defp skip_reason("destination"), do: gettext("Нет доступного адресата")
  defp skip_reason("provider"), do: gettext("Провайдер канала недоступен")
  defp skip_reason("channel"), do: gettext("Канал отключён")
  defp skip_reason(_), do: "—"
end
