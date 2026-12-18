defmodule RitmicaWeb.GrowthLive do
  @moduledoc false
  import RitmicaWeb.GrowthLive.SectionData
  import RitmicaWeb.GrowthLive.SegmentForm
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, options: 1, booking_price: 2]
  alias Ritmica.{Campaigns, CRM, Notifications}
  alias RitmicaWeb.AdminFields
  alias RitmicaWeb.OperationsLive.CustomerCard
  alias RitmicaWeb.GrowthLive.CustomerOverlay
  import RitmicaWeb.GrowthLive.Fields, only: [label: 2, message: 1, status: 1]
  alias RitmicaWeb.GrowthLive.{Advertising, CampaignComposer, CampaignRegistry, Conversions}

  def crm_sections(org), do: read_crm_sections(org)
  def advertising_sections(org), do: read_advertising_sections(org)

  embed_templates("group_editor.html")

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

  def stages, do: localized_stages()
  def goals, do: localized_goals()

  def path(org, section, branch, params \\ %{}) do
    area = if Keyword.has_key?(localized_crm(), section), do: "crm", else: "network/advertising"
    params = if branch, do: Map.put(params, "branch", branch), else: params
    base = "/panel/companies/#{org}/#{area}/#{section}"
    if map_size(params) == 0, do: base, else: base <> "?" <> URI.encode_query(params)
  end

  @impl true
  def mount(_, _, socket) do
    {:ok,
     assign(socket,
       data: nil,
       customer: nil,
       card_params: %{},
       card_errors: %{},
       card_feedback: nil,
       error: nil,
       load_error: nil,
       notice: nil,
       draft: %{},
       key: nil,
       stages: localized_stages(),
       goals: localized_goals(),
       channels: CampaignComposer.channels(),
       criteria_keys: keys()
     )}
  end

  @impl true
  def handle_params(params, uri, socket) do
    params = Map.filter(params, fn {_, value} -> is_binary(value) end)
    {params, trail, card, visits} = CustomerOverlay.split(params, uri, socket.assigns.actor)

    same_source =
      socket.assigns.data != nil and socket.assigns.params == params and
        (card != %{} or socket.assigns.card_params != %{})

    key =
      case Ecto.UUID.cast(params["op"]) do
        {:ok, uuid} -> uuid
        _ -> Ecto.UUID.generate()
      end

    socket =
      assign(socket,
        params: params,
        trail: trail,
        card_params: card,
        visit_trail: visits,
        editor_id: Ecto.UUID.generate(),
        card_errors: %{},
        card_feedback: nil,
        key: key,
        draft: %{},
        error: nil,
        notice: Phoenix.Flash.get(socket.assigns.flash, :info)
      )
      |> clear_flash(:info)

    {:noreply, if(same_source, do: load_card(socket), else: refresh(socket))}
  end

  @impl true
  def handle_info({:empty_registry, %{"before" => before}, to}, socket) do
    if socket.assigns.card_params["before"] == to_string(before),
      do: {:noreply, push_patch(socket, to: to, replace: true)},
      else: {:noreply, socket}
  end

  def handle_info({:empty_registry, current, to}, socket),
    do: RitmicaWeb.Pagination.recover(socket, current, to)

  def handle_info({:customer_saved, editor, customer}, socket) do
    case socket.assigns do
      %{
        editor_id: ^editor,
        customer: %{client: %{id: ^customer} = client},
        data: data,
        params: params
      } ->
        {:noreply,
         socket
         |> refresh()
         |> push_patch(to: CustomerOverlay.path(data, params, client), replace: true)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_info(:workplace_access_changed, socket),
    do:
      {:noreply,
       socket
       |> RitmicaWeb.PageTrail.reset()
       |> assign(draft: %{}, key: Ecto.UUID.generate())
       |> refresh()}

  @impl true
  def handle_event(event, params, %{assigns: %{customer: %{client: client, org: org}}} = socket)
      when event in ["classify-customer", "save-consent"] do
    {form, notice} = CustomerCard.saved(event)

    case CustomerCard.save(event, params, socket.assigns.actor, org.id, client.id) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(card_feedback: notice, card_errors: %{}, draft: %{})
         |> push_event("editor:saved", %{id: form, reset: true})
         |> refresh()}

      {:error, reason} = error ->
        {:noreply,
         socket
         |> assign(
           card_feedback: RitmicaWeb.OperationMessages.message(reason),
           card_errors: AdminFields.errors(error),
           draft: params
         )
         |> push_event("editor:invalid", %{id: form})}
    end
  end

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

  def handle_event("discount-draft", values, %{assigns: %{data: %{section: :loyalty}}} = socket) do
    {:noreply, assign(socket, draft: values, error: nil, notice: nil)}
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
    case load(socket.assigns) do
      {:ok, data} ->
        socket
        |> assign(data: Map.put(data, :trail, socket.assigns.trail), load_error: nil)
        |> load_card()

      {:error, reason} ->
        assign(socket, data: nil, customer: nil, load_error: message(reason))
    end
  rescue
    DBConnection.ConnectionError ->
      assign(socket,
        data: nil,
        customer: nil,
        load_error: gettext("Ошибка загрузки. Повторите запрос.")
      )
  end

  defp load_card(socket) do
    %{actor: actor, data: data, card_params: card, visit_trail: trail} = socket.assigns

    case CustomerOverlay.load(actor, data, card, trail) do
      {:ok, customer} ->
        assign(socket, customer: customer)

      {:error, reason} ->
        assign(socket, customer: nil, error: RitmicaWeb.OperationMessages.message(reason))
    end
  rescue
    DBConnection.ConnectionError ->
      assign(socket, customer: nil, error: RitmicaWeb.OperationMessages.message(:offline))
  end

  defp command("filters", values, %{section: :segments, selected: %{id: id}} = data, socket) do
    query =
      nonempty(%{
        "segment" => id,
        "sort" => values["sort"],
        "name" => String.trim(values["name"] || "")
      })

    push_patch(socket, to: towards(data, query), replace: true)
  end

  defp command("enable", _, %{section: :segments, selected: %{id: key} = template} = data, socket)
       when is_binary(key) do
    save_rules(socket, data, template.name, template.description, template.criteria, true)
  end

  defp command(action, _, %{section: :segments, selected: %{id: id}} = data, socket)
       when is_integer(id) and action in ["enable", "disable", "refresh"] do
    operation = %{"enable" => :enable, "disable" => :disable, "refresh" => :refresh}[action]

    case CRM.update_segment(socket.assigns.actor, data.org.id, id, operation) do
      {:ok, _} -> patch(socket, data, %{"segment" => id})
      {:error, reason} -> fail(socket, reason)
    end
  end

  defp command("filters", values, %{section: section} = data, socket) do
    keys =
      case section do
        key when key in [:loyalty, :bonuses] -> ~w(name sort)
        :sources -> ~w(connection from to)
        :conversions -> ~w(connection from to sort)
        :campaigns -> ~w(campaign sort status page)
        _ -> []
      end

    patch(socket, data, Map.take(values, keys) |> nonempty())
  end

  defp command("category", %{"name" => name} = values, %{section: :categories} = data, socket) do
    result =
      CRM.write_category(
        socket.assigns.actor,
        data.org.id,
        data[:category] && data.category.id,
        name,
        values["description"] || ""
      )

    case result do
      {:ok, category} ->
        patch(
          socket,
          data,
          Map.put(Map.take(socket.assigns.params, ["page"]), "category_id", category.id)
        )

      {:error, %Ecto.Changeset{} = changeset} ->
        error =
          if changeset.errors[:name] && elem(changeset.errors[:name], 1)[:constraint],
            do: gettext("Категория с таким названием уже есть."),
            else: gettext("Проверьте название и описание.")

        assign(socket, draft: values, error: error)

      {:error, reason} ->
        fail(socket, reason)
    end
  end

  defp command("delete-category", _, %{section: :categories, category: category} = data, socket) do
    case CRM.delete_category(socket.assigns.actor, data.org.id, category.id) do
      {:ok, _} -> patch(socket, data, Map.take(socket.assigns.params, ["page"]))
      {:error, reason} -> fail(socket, reason)
    end
  end

  defp command(
         "find-member",
         %{"name" => name},
         %{section: :categories, category: category} = data,
         socket
       ) do
    query = %{"category_id" => category.id, "add" => "1", "name" => String.trim(name)}

    push_patch(socket,
      to: towards(data, Map.merge(Map.take(socket.assigns.params, ["page"]), query)),
      replace: true
    )
  end

  defp command(
         "membership",
         %{"id" => raw} = values,
         %{section: :categories, category: category} = data,
         socket
       ) do
    customer = id(raw)
    expected = if data.search, do: id(values["previous"]), else: category.id
    target = if data.search, do: category.id

    result =
      if Enum.any?(data.members.rows, &(&1.id == customer and &1.category_id == expected)) do
        CRM.assign_category(socket.assigns.actor, data.org.id, customer, expected, target)
      else
        {:error, :category_changed}
      end

    case result do
      {:ok, _} ->
        patch(
          socket,
          data,
          Map.put(Map.take(socket.assigns.params, ["page"]), "category_id", category.id)
        )

      {:error, :category_changed} ->
        assign(socket, error: gettext("Категория клиента изменилась. Проверьте выбор."))

      {:error, reason} ->
        fail(socket, reason)
    end
  end

  defp command(
         "segment",
         %{"segment_name" => name} = values,
         %{section: :segments} = data,
         socket
       ) do
    socket = assign(socket, draft: values)

    case criteria(values) do
      {:ok, rules} when map_size(rules) > 0 ->
        save_rules(socket, data, name, values["description"] || "", rules, false)

      _ ->
        assign(socket, error: gettext("Задайте хотя бы одно условие и проверьте значения."))
    end
  end

  defp command("discount", values, %{section: :loyalty} = data, socket) do
    socket = assign(socket, draft: values)

    case RitmicaWeb.GrowthLive.DiscountForm.save(
           socket.assigns.actor,
           socket.assigns.params,
           data,
           values
         ) do
      {:ok, _} ->
        socket
        |> put_flash(:info, gettext("Скидка сохранена."))
        |> patch(data, Map.take(socket.assigns.params, ~w(name sort page)))

      {:error, reason} ->
        fail(socket, reason)

      :stale ->
        assign(socket, error: gettext("Скидка изменилась. Откройте её заново."))

      :missing_service ->
        assign(socket, error: gettext("Выберите услугу для скидки."))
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

  defp save_rules(socket, data, name, description, rules, activate) do
    actor = socket.assigns.actor
    org = data.org.id

    result =
      if data.selected && is_integer(data.selected.id) do
        CRM.update_segment(actor, org, data.selected.id, {:edit, name, description, rules})
      else
        CRM.create_segment(actor, org, name, description, rules, activate)
      end

    with {:ok, segment} <- result do
      patch(socket, data, %{"segment" => segment.id})
    else
      {:error, %Ecto.Changeset{errors: [description: _]}} ->
        assign(socket, error: gettext("Описание не должно превышать 1000 символов."))

      {:error, %Ecto.Changeset{}} ->
        assign(socket, error: gettext("Сегмент с таким названием уже есть."))

      {:error, reason} ->
        fail(socket, reason)
    end
  end

  defp finish(socket, {:ok, _}, notice),
    do: socket |> assign(notice: notice, error: nil, draft: %{}) |> refresh()

  defp finish(socket, {:error, reason}, _), do: fail(socket, reason)

  defp fail(socket, reason), do: assign(socket, error: message(reason), notice: nil)
  defp patch(socket, data, query), do: push_patch(socket, to: towards(data, query))

  defp towards(data, query \\ %{}),
    do: path(data.org.id, data.section, data.branch && data.branch.id, query)

  defp advertising_paths(%{section: section, org: org, branch: branch}, params)
       when section in [:sources, :conversions] do
    Map.new([:sources, :conversions], fn target ->
      {target,
       path(org.id, target, branch && branch.id, Map.take(params, ~w(connection from to)))}
    end)
  end

  defp advertising_paths(_, _), do: %{}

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

  defp category(categories, id),
    do: Enum.find_value(categories, gettext("Без категории"), &(&1.id == id && &1.name))

  defp skip_reason("consent"), do: gettext("Нет согласия на маркетинг")
  defp skip_reason("destination"), do: gettext("Нет доступного адресата")
  defp skip_reason("provider"), do: gettext("Провайдер канала недоступен")
  defp skip_reason("channel"), do: gettext("Канал отключён")
  defp skip_reason(_), do: "—"
end
