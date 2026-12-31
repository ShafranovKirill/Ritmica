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
  import RitmicaWeb.GrowthLive.Fields, only: [label: 2, message: 1, status: 1, skip_reason: 1]

  alias RitmicaWeb.GrowthLive.{
    Advertising,
    CampaignComposer,
    CampaignRegistry,
    Conversions,
    SegmentForm
  }

  import RitmicaWeb.GrowthNavigation

  embed_templates("group_editor.html")
  embed_templates("segment_preview.html")
  embed_templates("segment_members.html")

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
       segment_preview: nil,
       connection_errors: nil,
       segment_errors: %{},
       key: nil,
       campaign_return: nil,
       stages: stages(),
       goals: goals(),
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
        connection_errors: nil,
        segment_preview: if(same_source, do: socket.assigns.segment_preview),
        segment_errors: %{},
        error: nil,
        notice: Phoenix.Flash.get(socket.assigns.flash, :info)
      )
      |> clear_flash(:info)

    socket = if same_source, do: load_card(socket), else: refresh(socket)
    saved = socket.assigns.campaign_return
    data = socket.assigns.data

    keep =
      saved && data && data.org.role == :owner && data.org.id == saved.org &&
        (data.branch && data.branch.id) == saved.branch && key == saved.key &&
        (data.section in [:segments, :campaign_channels] ||
           (data.section == :campaigns && params["new"] == "1"))

    {:noreply, if(keep, do: socket, else: assign(socket, campaign_return: nil))}
  end

  @impl true
  def handle_info({:campaign_detour, saved, to}, socket) do
    if socket.assigns.key == saved.key && socket.assigns.data &&
         socket.assigns.data.section == :campaigns do
      {:noreply, socket |> assign(campaign_return: saved) |> push_patch(to: to)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:campaign_closed, component, to}, socket) do
    %{data: data, key: key, params: params} = socket.assigns

    if data && data.section == :campaigns && params["new"] == "1" &&
         CampaignComposer.identity(data, key, params) == component do
      {:noreply, push_patch(socket, to: to, replace: true)}
    else
      {:noreply, socket}
    end
  end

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
       |> assign(
         connection_errors: nil,
         draft: %{},
         segment_preview: nil,
         segment_errors: %{},
         key: Ecto.UUID.generate()
       )
       |> refresh()}

  @impl true
  def handle_event(event, params, %{assigns: %{customer: %{client: _}}} = socket)
      when event in ["classify-customer", "save-consent"] do
    CustomerCard.submit(socket, event, params, &refresh/1)
  end

  def handle_event(
        "category-lookup",
        %{"lookup" => name},
        %{assigns: %{data: %{section: :categories} = data}} = socket
      )
      when is_binary(name) do
    query = nonempty(%{"lookup" => String.trim(name)})
    {:noreply, push_patch(socket, to: towards(data, query), replace: true)}
  end

  def handle_event(
        "find-member",
        %{"name" => name},
        %{assigns: %{data: %{section: :categories, category: _} = data}} = socket
      )
      when is_binary(name) do
    query =
      socket.assigns.params
      |> Map.take(~w(lookup page category_id add hit))
      |> Map.put("name", String.trim(name))
      |> nonempty()

    {:noreply, push_patch(socket, to: towards(data, query), replace: true)}
  end

  def handle_event(
        "filters",
        params,
        %{assigns: %{data: %{section: :segments, selected: %{}} = data}} = socket
      ) do
    query =
      socket.assigns.params
      |> Map.take(~w(segment current))
      |> Map.merge(Map.take(text_values(params), ~w(name member_status sort)))
      |> Map.update("name", "", &String.trim/1)
      |> nonempty()

    {:noreply, push_patch(socket, to: towards(data, query), replace: true)}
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

  def handle_event(
        "discount-page",
        %{"direction" => direction},
        %{assigns: %{data: %{section: :loyalty, customer_history: history} = data}} = socket
      ) do
    cursors =
      case {direction, history, data.customer_next} do
        {"next", _, next} when is_integer(next) -> [next | history]
        {"back", [_, previous | rest], _} -> [previous | rest]
        _ -> history
      end

    {:noreply, change_discount_page(socket, data.customer_search, cursors)}
  end

  def handle_event(
        "discount-draft",
        %{"customer_search" => name} = values,
        %{assigns: %{data: %{section: :loyalty, customer_search: old}}} = socket
      )
      when is_binary(name) and name != old do
    socket = assign(socket, draft: values)
    name = String.trim(name)
    {:noreply, if(name == old, do: socket, else: change_discount_page(socket, name, [0]))}
  end

  def handle_event("discount-draft", values, %{assigns: %{data: %{section: :loyalty}}} = socket) do
    {:noreply, assign(socket, draft: values, error: nil, notice: nil)}
  end

  def handle_event(
        "connection-edit",
        values,
        %{assigns: %{data: %{section: :connections}}} = socket
      ) do
    draft = Map.take(text_values(values), ~w(counter_id direct_login time_zone include_vat))
    {:noreply, assign(socket, draft: draft, connection_errors: nil, error: nil, notice: nil)}
  end

  def handle_event("segment-draft", params, socket) do
    if SegmentForm.editor?(socket.assigns.data, socket.assigns.params) do
      {:noreply, assign(socket, draft: text_values(params), error: nil, segment_errors: %{})}
    else
      {:noreply, socket}
    end
  end

  def handle_event(
        "close-campaign",
        _,
        %{assigns: %{data: %{section: :campaigns}, key: key}} = socket
      ) do
    send_update(CampaignComposer,
      id: CampaignComposer.identity(socket.assigns.data, key, socket.assigns.params),
      close: true
    )

    {:noreply, socket}
  end

  def handle_event(event, params, socket) do
    params = text_values(params)
    socket = refresh(socket)

    {:noreply,
     if(socket.assigns.data,
       do: command(event, params, socket.assigns.data, socket),
       else: socket
     )}
  end

  defp text_values(params), do: Map.filter(params, fn {_, value} -> is_binary(value) end)

  defp change_discount_page(socket, name, cursors) do
    %{data: data, actor: actor, draft: draft} = socket.assigns

    case discount_page(actor, data.org.id, data.branch, name, cursors, id(draft["customer"])) do
      {:ok, page} -> assign(socket, data: Map.merge(data, page), error: nil)
      {:error, reason} -> assign(socket, error: message(reason))
    end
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

  defp command("enable", _, %{section: :segments, selected: %{id: key} = template} = data, socket)
       when is_binary(key) do
    save_rules(socket, data, template.name, template.description, template.criteria, true)
  end

  defp command("preview-segment", _, %{section: :segments} = data, socket) do
    %{actor: actor, params: params, draft: draft} = socket.assigns

    if SegmentForm.editor?(data, params) do
      case criteria(Map.merge(data.fields, draft), data.categories) do
        {:ok, rules} when map_size(rules) > 0 ->
          case CRM.preview_segment(actor, data.org.id, rules) do
            {:ok, result} ->
              assign(socket,
                segment_preview: %{criteria: rules, result: result},
                error: nil,
                segment_errors: %{}
              )

            {:error, reason} ->
              socket |> assign(segment_preview: nil) |> segment_failure(reason)
          end

        validation ->
          segment_failure(socket, validation)
      end
    else
      socket
    end
  end

  defp command(action, _, %{section: :segments, selected: %{id: id}} = data, socket)
       when is_integer(id) and action in ["enable", "disable", "refresh"] do
    operation = %{"enable" => :enable, "disable" => :disable, "refresh" => :refresh}[action]

    case CRM.update_segment(socket.assigns.actor, data.org.id, id, operation) do
      {:ok, _} ->
        query = Map.take(socket.assigns.params, ~w(segment name member_status sort))
        patch(socket, data, if(action == "disable", do: %{"segment" => id}, else: query))

      {:error, reason} ->
        fail(socket, reason)
    end
  end

  defp command("filters", _, %{section: :campaign_channels}, socket), do: socket

  defp command("filters", values, %{section: section} = data, socket) do
    keys =
      case section do
        key when key in [:loyalty, :bonuses] -> ~w(name sort)
        :sources -> ~w(connection from to)
        :conversions -> ~w(connection from to sort)
        :campaigns -> ~w(campaign sort status reason page)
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
          Map.put(
            Map.take(socket.assigns.params, ~w(page lookup hit)),
            "category_id",
            category.id
          )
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
      {:ok, _} -> patch(socket, data, Map.take(socket.assigns.params, ~w(page lookup)))
      {:error, reason} -> fail(socket, reason)
    end
  end

  defp command(
         "membership",
         %{"id" => raw} = values,
         %{section: :categories, category: category} = data,
         socket
       ) do
    customer = id(raw)
    expected = if data.adding?, do: id(values["previous"]), else: category.id
    target = if data.adding?, do: category.id

    result =
      if Enum.any?(data.members.rows, &(&1.id == customer and &1.category_id == expected)) do
        CRM.assign_category(socket.assigns.actor, data.org.id, customer, expected, target)
      else
        {:error, :category_changed}
      end

    case result do
      {:ok, _} ->
        keys =
          if data.adding?,
            do: ~w(page lookup hit category_id),
            else: ~w(page lookup hit category_id name members_page)

        patch(socket, data, Map.take(socket.assigns.params, keys))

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
    if SegmentForm.editor?(data, socket.assigns.params) do
      socket = assign(socket, draft: values)

      case criteria(Map.merge(Map.take(data.fields, ["stage"]), values), data.categories) do
        {:ok, rules} when map_size(rules) > 0 ->
          save_rules(socket, data, name, values["description"] || "", rules, false)

        validation ->
          segment_failure(socket, validation)
      end
    else
      socket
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
         %{section: :campaign_channels} = data,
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

  defp command(
         "toggle-rule",
         %{"id" => raw, "enabled" => state},
         %{section: :campaigns} = data,
         socket
       )
       when state in ["true", "false"] do
    case Enum.find(data.rules, &(&1.id == id(raw))) do
      nil ->
        fail(socket, :not_found)

      rule ->
        finish(
          socket,
          Campaigns.toggle(socket.assigns.actor, data.org.id, rule.id, state == "true"),
          if(state == "true",
            do: gettext("Сценарий включён."),
            else: gettext("Сценарий выключен.")
          )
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

  defp command(
         "connection",
         %{"intent" => "check"} = values,
         %{section: :connections} = data,
         socket
       ) do
    attrs = Map.take(values, ~w(counter_id direct_login secret_ref time_zone include_vat))

    case Ritmica.Analytics.validate_connection(socket.assigns.actor, data.org.id, attrs) do
      {:ok, fields} ->
        socket =
          assign(socket,
            connection_errors: fields,
            error: nil,
            notice: nil,
            draft: Map.delete(attrs, "secret_ref")
          )

        if fields == [],
          do: socket,
          else: push_event(socket, "editor:invalid", %{id: "growth-connection"})

      {:error, reason} ->
        fail(socket, reason)
    end
  end

  defp command(event, values, %{section: section} = data, socket)
       when section in [:connections, :sources] do
    socket = assign(socket, connection_errors: nil)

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
      socket =
        if SegmentForm.editor?(data, socket.assigns.params),
          do: push_event(socket, "editor:saved", %{id: "growth-segment"}),
          else: socket

      if saved = socket.assigns.campaign_return do
        push_patch(socket, to: CampaignComposer.return_path(saved, segment.id))
      else
        patch(socket, data, %{"segment" => segment.id})
      end
    else
      {:error, %Ecto.Changeset{errors: errors}} ->
        {field, message} =
          cond do
            errors[:name] && elem(errors[:name], 1)[:constraint] ->
              {"segment_name", gettext("Сегмент с таким названием уже есть.")}

            errors[:name] ->
              {"segment_name", gettext("Введите название длиной до 100 символов.")}

            errors[:description] ->
              {"description", gettext("Описание не должно превышать 1000 символов.")}

            true ->
              {nil, gettext("Проверьте название и описание.")}
          end

        if SegmentForm.editor?(data, socket.assigns.params),
          do: segment_error(socket, field, message),
          else: assign(socket, error: message)

      {:error, reason} ->
        if SegmentForm.editor?(data, socket.assigns.params),
          do: segment_failure(socket, reason),
          else: fail(socket, reason)
    end
  end

  defp segment_failure(socket, result) do
    {field, message} =
      case result do
        {:error, :missing_category} ->
          {"category_id", gettext("Выберите доступную категорию или уберите условие.")}

        {:error, :never_with_date} ->
          {"visit_state",
           gettext(
             "У клиентов без посещений нет даты последнего визита. Уберите ограничения по дате и дням."
           )}

        {:error, :invalid_period} ->
          {"last_visit_until", gettext("Конец периода должен быть не раньше начала.")}

        {:error, {:invalid_date, field}} ->
          {field, gettext("Укажите дату в календаре.")}

        {:error, :invalid_turnover} ->
          {"turnover_min",
           gettext("Укажите обе суммы. Верхняя граница должна быть не меньше нижней.")}

        {:error, {:invalid_field, field}} ->
          {field, gettext("Проверьте значение.")}

        :forbidden ->
          {nil, gettext("Одно из условий недоступно для вашей роли.")}

        _ ->
          {nil, gettext("Задайте хотя бы одно условие и проверьте значения.")}
      end

    segment_error(socket, field, message)
  end

  defp segment_error(socket, field, message) do
    socket
    |> assign(
      error: if(!field, do: message),
      segment_errors: if(field, do: %{field => message}, else: %{})
    )
    |> push_event("editor:invalid", %{id: "growth-segment"})
  end

  defp finish(socket, {:ok, _}, notice),
    do: socket |> assign(notice: notice, error: nil, draft: %{}) |> refresh()

  defp finish(socket, {:error, reason}, _), do: fail(socket, reason)

  defp fail(socket, reason), do: assign(socket, error: message(reason), notice: nil)
  defp patch(socket, data, query), do: push_patch(socket, to: towards(data, query))

  defp towards(data, query \\ %{}),
    do:
      path(
        data.org.id,
        data.section,
        data.branch && data.branch.id,
        Map.merge(data[:client_list_origin] || %{}, query)
      )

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
      {"all", gettext("В базе"), gettext("Локация указана в карточке клиента."), "unbooked",
       gettext("Без записи")},
      {"booked", gettext("Записались"), gettext("Есть хотя бы одна запись без отмены."),
       "waiting", gettext("Без визита")},
      {"visited", gettext("Посетили"), gettext("Засчитан хотя бы один визит."), "once",
       gettext("Один визит")},
      {"repeat", gettext("Вернулись"), gettext("Засчитано два визита или больше."), nil, nil}
    ]
    |> Enum.map_reduce(nil, fn {key, title, basis, gap, label}, previous ->
      count = totals[key]

      step = %{
        key: key,
        title: title,
        basis: basis,
        count: count,
        gap: gap,
        label: label,
        width: count * 100 / max(totals["all"], 1),
        comparison: funnel_comparison(count, previous)
      }

      {step, {title, count}}
    end)
    |> elem(0)
  end

  defp funnel_comparison(_, nil), do: gettext("Начальный этап")

  defp funnel_comparison(_, {previous, 0}) do
    gettext("На этапе «%{step}» — 0. Доля не рассчитывается.", step: previous)
  end

  defp funnel_comparison(count, {previous, total}) do
    gettext("%{percent} от «%{step}» (%{count})",
      percent: conversion(count, total),
      step: previous,
      count: total
    )
  end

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
end
