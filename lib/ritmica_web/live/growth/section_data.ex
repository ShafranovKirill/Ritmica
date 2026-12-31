defmodule RitmicaWeb.GrowthLive.SectionData do
  @moduledoc false
  alias RitmicaWeb.GrowthLive.{Advertising, CampaignRegistry, Conversions}
  import RitmicaWeb.GrowthLive.SegmentForm
  use Gettext, backend: Ritmica.Gettext
  import RitmicaWeb.AdminFields, only: [id: 1]
  alias Ritmica.{Catalog, CRM, Organizations}

  import RitmicaWeb.GrowthNavigation

  def load(%{actor: actor, params: params, live_action: area}) do
    org_id = id(params["org"])

    with {:ok, orgs} <- Organizations.list_for_account(actor),
         %{} = org <- Enum.find(orgs, &(&1.id == org_id)),
         {section, title} <- section_for(area, org, params),
         {:ok, branches} <- Organizations.list_branches(actor, org.id),
         {:ok, branch} <- select_branch(branches, params["branch"]),
         {:ok, content} <- content(section, actor, org, branch, params) do
      {:ok,
       Map.merge(content, %{
         org: org,
         branch: branch,
         branches: branches,
         section: section,
         title: title,
         client_list_origin:
           if(section in [:segments, :funnel],
             do: RitmicaWeb.OperationsNavigation.crm_origin_params(params),
             else: %{}
           )
       })}
    else
      nil -> {:error, :forbidden}
      error -> error
    end
  end

  defp section_for(:campaign_channels, org, _) do
    if Keyword.has_key?(read_crm_sections(org), :campaigns),
      do: {:campaign_channels, gettext("Маркетинговые рассылки")}
  end

  defp section_for(area, org, params) do
    sections = if area == :crm, do: read_crm_sections(org), else: read_advertising_sections(org)
    Enum.find(sections, &(to_string(elem(&1, 0)) == params["section"]))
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

  defp category_directory(actor, org, "", page) do
    with {:ok, categories} <- CRM.category_page(actor, org, page),
         do: {:ok, %{categories: categories, lookup: ""}}
  end

  defp category_directory(actor, org, lookup, page) do
    with {:ok, matches} <- CRM.category_search(actor, org, lookup, page),
         do: {:ok, %{matches: matches, lookup: lookup}}
  end

  defp category_detail(actor, org, %{"category_id" => raw} = params) do
    adding? = params["add"] == "1"
    name = String.trim(params["name"] || "")

    filter =
      cond do
        name == "" -> nil
        adding? -> name
        true -> {:members, name}
      end

    with {:ok, data} <- CRM.category_members(actor, org, id(raw), params["members_page"], filter) do
      {:ok, Map.merge(data, %{adding?: adding?, member_name: name})}
    end
  end

  defp category_detail(_, _, _), do: {:ok, %{}}

  defp content(:categories, actor, org, _, params) do
    lookup = String.trim(params["lookup"] || "")

    with {:ok, directory} <- category_directory(actor, org.id, lookup, params["page"]),
         {:ok, detail} <- category_detail(actor, org.id, params) do
      {:ok, Map.merge(directory, detail)}
    end
  end

  defp content(:segments, actor, org, _, params) do
    with {:ok, categories} <- CRM.categories(actor, org.id),
         {:ok, %{segments: segments, counts: counts}} <- CRM.segment_directory(actor, org.id),
         templates = templates(org),
         entries = segments ++ templates,
         selected = Enum.find(entries, &(to_string(&1.id) == params["segment"])),
         {:ok, page} <- segment_rows(actor, org.id, selected, params) do
      {:ok,
       %{
         categories: categories,
         segments: segments,
         templates: templates,
         selected: selected,
         counts: counts,
         audience: page,
         fields: segment_fields(if(selected, do: selected.criteria, else: %{}))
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

    CRM.funnel(actor, org.id, branch, options)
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
         selected = Enum.find(page.rows, fn {rule, _} -> rule.id == id(params["discount"]) end),
         creating = params["new"] == "1" and is_nil(selected),
         {:ok, services} <-
           if(creating or page.rows != [],
             do: Catalog.discount_services(actor, org.id),
             else: {:ok, []}
           ),
         {:ok, categories} <-
           if(creating, do: Catalog.list_categories(actor, org.id), else: {:ok, []}),
         {:ok, picker} <-
           if(creating,
             do: discount_page(actor, org.id, branch, filter["name"] || "", [0], nil),
             else: {:ok, %{rows: []}}
           ) do
      {:ok,
       Map.merge(picker, %{
         services: services,
         discounts: page,
         discount: selected,
         categories: categories
       })}
    end
  end

  defp content(:campaign_channels, actor, org, _, _), do: CampaignRegistry.channels(actor, org)

  defp content(:campaigns, actor, org, _, params),
    do: CampaignRegistry.load(actor, org, params)

  defp content(:conversions, actor, org, branch, params),
    do: Conversions.load(actor, org, branch, params)

  defp content(section, actor, org, branch, params) when section in [:connections, :sources],
    do: Advertising.load(section, actor, org, branch, params)

  def discount_page(actor, org, branch, name, [cursor | _] = history, selected) do
    criteria = if branch, do: %{"branch_id" => branch.id}, else: %{}
    criteria = if name == "", do: criteria, else: Map.put(criteria, "name", name)

    with {:ok, page} <- CRM.search_page(actor, org, criteria, cursor, :name),
         {:ok, rows} <- keep_selected(actor, org, branch, selected, page.rows) do
      {:ok,
       %{
         rows: Enum.map(rows, &Map.take(&1, [:id, :name])),
         customer_search: name,
         customer_history: history,
         customer_next: page.next
       }}
    end
  end

  defp keep_selected(_, _, _, nil, rows), do: {:ok, rows}

  defp keep_selected(actor, org, branch, selected, rows) do
    if Enum.any?(rows, &(&1.id == selected)) do
      {:ok, rows}
    else
      with {:ok, customer} <- Ritmica.Customers.get(actor, org, selected),
           true <- is_nil(branch) or customer.branch_id == branch.id do
        {:ok, [customer | rows]}
      else
        false -> {:error, :forbidden}
        error -> error
      end
    end
  end

  defp segment_rows(_, _, nil, %{"segment" => _}), do: {:error, :not_found}
  defp segment_rows(_, _, nil, _), do: {:ok, nil}

  defp segment_rows(actor, org, segment, params) do
    cursor = id(params["after"]) || 0
    sort = RitmicaWeb.FilterBar.customer_order(params["sort"])
    name = String.trim(params["name"] || "")

    name =
      if params["member_status"] not in [nil, ""], do: {name, params["member_status"]}, else: name

    cond do
      params["new"] in ["1", "edit"] ->
        {:ok, nil}

      params["current"] == "1" ->
        with {:ok, page} <-
               CRM.preview_segment(actor, org, {:page, segment.criteria, cursor, sort, name}) do
          {:ok, Map.put(page, :checked_at, DateTime.utc_now())}
        end

      segment.enabled ->
        CRM.segment_members(actor, org, segment.id, Ritmica.ListPage.size(), cursor, sort, name)

      true ->
        {:ok, nil}
    end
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

  def templates(org) do
    visits = [
      template(
        "never",
        gettext("Ещё не посещали"),
        gettext("У клиента пока нет засчитанных визитов."),
        %{"visit_state" => "never"}
      ),
      template(
        "once",
        gettext("Были один раз"),
        gettext("У клиента один засчитанный визит."),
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
end
