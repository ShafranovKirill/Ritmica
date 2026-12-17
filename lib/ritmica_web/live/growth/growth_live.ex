defmodule RitmicaWeb.GrowthLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, options: 1, booking_price: 2]
  alias Ritmica.{Campaigns, Catalog, CRM, Notifications, Organizations}
  alias RitmicaWeb.{AdminFields, OperationsLive}
  alias RitmicaWeb.OperationsLive.CustomerCard
  alias RitmicaWeb.GrowthLive.CustomerOverlay
  import RitmicaWeb.GrowthLive.Fields, only: [label: 2, message: 1, status: 1]
  alias RitmicaWeb.GrowthLive.{Advertising, CampaignComposer, CampaignRegistry, Conversions}

  embed_templates("group_editor.html")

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

  @criteria ~w(visit_state inactive_days name branch_id category_id stage tag last_visit_from last_visit_until pass_status turnover_min turnover_max currency)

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
       criteria_keys: @criteria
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
           card_feedback: OperationsLive.message(reason),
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
      {:ok, customer} -> assign(socket, customer: customer)
      {:error, reason} -> assign(socket, customer: nil, error: OperationsLive.message(reason))
    end
  rescue
    DBConnection.ConnectionError ->
      assign(socket, customer: nil, error: OperationsLive.message(:offline))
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

  defp content(:categories, actor, org, _, %{"category_id" => raw} = params) do
    search = if params["add"] == "1", do: String.trim(params["name"] || "")

    with {:ok, categories} <- CRM.category_page(actor, org.id, params["page"]),
         category when is_integer(category) <- id(raw),
         {:ok, data} <-
           CRM.category_members(
             actor,
             org.id,
             category,
             params["members_page"],
             if(search != "", do: search)
           ) do
      {:ok, Map.merge(data, %{search: search, categories: categories})}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp content(:categories, actor, org, _, params) do
    with {:ok, categories} <- CRM.category_page(actor, org.id, params["page"]),
         do: {:ok, %{categories: categories}}
  end

  defp content(:segments, actor, org, _, params) do
    with {:ok, categories} <- CRM.categories(actor, org.id),
         {:ok, segments} <- CRM.segments(actor, org.id),
         templates =
           Enum.reject(templates(org), fn t -> Enum.any?(segments, &(&1.name == t.name)) end),
         entries = segments ++ templates,
         selected = Enum.find(entries, &(to_string(&1.id) == params["segment"])),
         {:ok, rows, filters, next, total} <- segment_rows(actor, org.id, selected, params) do
      {:ok,
       %{
         categories: categories,
         segments: entries,
         selected: selected,
         rows: rows,
         total: total,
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
    CRM.bonus_balances(
      actor,
      org.id,
      branch,
      params["name"],
      id(params["after"]) || 0,
      RitmicaWeb.FilterBar.customer_order(params["sort"])
    )
  end

  defp content(:bonuses, _, _, nil, _), do: {:error, :not_found}

  defp content(:loyalty, actor, org, branch, params) do
    filter = if branch, do: %{"branch_id" => branch.id}, else: %{}

    filter =
      if params["name"] not in [nil, ""],
        do: Map.put(filter, "name", params["name"]),
        else: filter

    with {:ok, page} <- CRM.discounts(actor, org.id, filter, params["sort"], params["page"]),
         {:ok, services} <- Catalog.list_services(actor, org.id),
         {:ok, rows} <-
           if(params["new"] == "1", do: CRM.search(actor, org.id, filter), else: {:ok, []}) do
      selected = Enum.find(page.rows, fn {rule, _} -> rule.id == id(params["discount"]) end)

      with {:ok, categories} <-
             if(params["new"] == "1", do: Catalog.list_categories(actor, org.id), else: {:ok, []}) do
        items = Enum.map(services, &Map.take(&1, [:id, :name, :category_id]))

        {:ok,
         %{
           rows: rows,
           services: items,
           discounts: page,
           discount: selected,
           categories: categories
         }}
      end
    end
  end

  defp content(:campaigns, actor, org, _, params),
    do: CampaignRegistry.load(actor, org, params)

  defp content(:conversions, actor, org, branch, params),
    do: Conversions.load(actor, org, branch, params)

  defp content(section, actor, org, branch, params) when section in [:connections, :sources],
    do: Advertising.load(section, actor, org, branch, params)

  defp segment_rows(_, _, nil, %{"segment" => _}), do: {:error, :not_found}
  defp segment_rows(_, _, nil, _), do: {:ok, [], %{}, nil, nil}

  defp segment_rows(_, _, %{id: key} = segment, _) when is_binary(key),
    do: {:ok, [], segment.criteria, nil, nil}

  defp segment_rows(actor, org, segment, params) do
    with {:ok, page} <-
           CRM.segment_members(
             actor,
             org,
             segment.id,
             Ritmica.ListPage.size(),
             id(params["after"]) || 0,
             RitmicaWeb.FilterBar.customer_order(params["sort"]),
             params["name"]
           ) do
      {:ok, page.rows, page.filters, page.next, page.total}
    end
  end

  defp visit_options do
    [
      {gettext("Любые"), ""},
      {gettext("Не было посещений"), "never"},
      {gettext("Один визит"), "once"},
      {gettext("Два визита и больше"), "repeat"},
      {gettext("Есть будущая запись"), "upcoming"},
      {gettext("Нет будущей записи"), "no_upcoming"}
    ]
  end

  defp pass_options do
    [
      {gettext("Любой"), ""},
      {gettext("Действует"), "active"},
      {gettext("Закончился"), "ended"},
      {gettext("Не было"), "never"}
    ]
  end

  defp template(key, name, description, criteria) do
    %{
      id: key,
      name: name,
      description: description,
      criteria: criteria,
      enabled: false,
      calculated_at: nil
    }
  end

  defp templates(org) do
    visits = [
      template(
        "never",
        gettext("Ещё не посещали"),
        gettext("У клиента нет ни одного отмеченного посещения."),
        %{"visit_state" => "never"}
      ),
      template(
        "once",
        gettext("Были один раз"),
        gettext("Клиент пришёл на одно занятие и пока не вернулся."),
        %{"visit_state" => "once"}
      ),
      template(
        "inactive",
        gettext("Не были 30 дней и не записаны"),
        gettext("С последнего посещения прошло не менее 30 дней. Предстоящих записей нет."),
        %{"inactive_days" => 30, "visit_state" => "no_upcoming"}
      )
    ]

    if :passes_and_gift_cards in org.enabled_blocks and
         Ritmica.Permissions.available?(org, :finance) do
      [
        template(
          "ended",
          gettext("Абонемент закончился"),
          gettext("Раньше у клиента был абонемент, сейчас действующих нет."),
          %{"pass_status" => "ended"}
        ),
        template(
          "active",
          gettext("Есть абонемент, нет записи"),
          gettext("Остались доступные занятия по абонементу, но нет предстоящей записи."),
          %{"pass_status" => "active", "visit_state" => "no_upcoming"}
        )
        | visits
      ]
    else
      visits
    end
  end

  defp segment_fields(%{"turnover" => turnover} = filters) do
    filters
    |> Map.delete("turnover")
    |> Map.put("currency", turnover["currency"])
    |> Map.put("turnover_min", decimal_amount(turnover["min_minor"]))
    |> Map.put("turnover_max", decimal_amount(turnover["max_minor"]))
  end

  defp segment_fields(filters), do: filters

  defp decimal_amount(minor), do: RitmicaWeb.Values.decimal(minor)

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

    case CRM.Segments.update(socket.assigns.actor, data.org.id, id, operation) do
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

    # A rule is identified by client, service and name. Editing must keep that key.
    target =
      case {socket.assigns.params, data.discount} do
        {%{"discount" => _}, {rule, _}} ->
          if values["revision"] == to_string(rule.revision),
            do: {rule.customer_id, rule.service_id, rule.name}

        {%{"new" => "1"}, nil} ->
          {id(values["customer"]), id(values["service"]), String.trim(values["name"] || "")}

        _ ->
          nil
      end

    with {customer, service, name} when is_integer(customer) and is_integer(service) <- target,
         {percent, ""} when percent in 0..100 <- Integer.parse(values["percent"] || ""),
         {priority, ""} when priority in -1000..1000 <- Integer.parse(values["priority"] || "") do
      result =
        CRM.set_discount(
          socket.assigns.actor,
          data.org.id,
          customer,
          service,
          name,
          percent,
          priority,
          values["combinable"] == "true"
        )

      case result do
        {:ok, _} ->
          socket
          |> put_flash(:info, gettext("Скидка сохранена."))
          |> patch(data, Map.take(socket.assigns.params, ~w(name sort page)))

        {:error, reason} ->
          fail(socket, reason)
      end
    else
      nil -> assign(socket, error: gettext("Скидка изменилась. Откройте её заново."))
      {_, nil, _} -> assign(socket, error: gettext("Выберите услугу для скидки."))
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

  defp save_rules(socket, data, name, description, rules, activate) do
    actor = socket.assigns.actor
    org = data.org.id

    result =
      if data.selected && is_integer(data.selected.id) do
        CRM.Segments.update(actor, org, data.selected.id, {:edit, name, description, rules})
      else
        CRM.Segments.create(actor, org, name, description, rules, activate)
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

  defp criteria(params) do
    with {:ok, turnover} <- turnover_filter(params),
         true <-
           params["last_visit_from"] in [nil, ""] or params["last_visit_until"] in [nil, ""] or
             params["last_visit_from"] <= params["last_visit_until"] do
      criteria =
        Map.take(params, @criteria -- ~w(turnover_min turnover_max currency)) |> nonempty()

      parse_criteria(Map.merge(criteria, turnover))
    else
      false -> {:error, :invalid_period}
      error -> error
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
      {key, raw}, {:ok, acc} when key in ["category_id", "branch_id", "inactive_days"] ->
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

  defp category(categories, id),
    do: Enum.find_value(categories, gettext("Без категории"), &(&1.id == id && &1.name))

  defp skip_reason("consent"), do: gettext("Нет согласия на маркетинг")
  defp skip_reason("destination"), do: gettext("Нет доступного адресата")
  defp skip_reason("provider"), do: gettext("Провайдер канала недоступен")
  defp skip_reason("channel"), do: gettext("Канал отключён")
  defp skip_reason(_), do: "—"
end
