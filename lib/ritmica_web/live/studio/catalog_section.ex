defmodule RitmicaWeb.StudioLive.CatalogSection do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.AdminFields, only: [field: 1, options: 1, id: 1]
  import RitmicaWeb.StudioLive.Editor, only: [editor: 1, value: 3]

  alias Ritmica.{Catalog, Repo}
  alias RitmicaWeb.{NetworkWorkspace, StudioLive}
  alias StudioLive.{AssignmentEditor, ServiceEditor}
  alias Ritmica.Catalog.{Assignments, Category, Offering, Service}

  embed_templates("catalog_section.html")
  embed_templates("categories.html")
  embed_templates("promotions.html")

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)
  attr(:context, :map, required: true)
  def section(assigns), do: catalog_section(assigns)

  def load_network(actor, org, params, location) do
    with {:ok, categories} <- Catalog.list_categories(actor, org),
         {:ok, services} <- Catalog.list_services(actor, org, with_photos: true),
         {:ok, assignments} <- Assignments.list(actor, org, :service),
         {:ok, spaces} <- Catalog.service_space_options(actor, org, :network),
         {:ok, staff} <- network_staff(actor, org, params) do
      catalog = filter(services, categories, params)

      filtered =
        if location,
          do: Enum.filter(catalog.filtered, &(location.id in Map.get(assignments, &1.id, []))),
          else: catalog.filtered

      {:ok,
       Map.merge(catalog, %{
         pass_types: pass_types(actor, org, nil, params),
         assignments: assignments,
         spaces: spaces,
         staff: staff,
         filtered: filtered,
         location: location && location.id
       })}
    end
  end

  defp pass_types(actor, org, branch, params) do
    if params["add_service"] == "1" or not is_nil(params["service"]) do
      case Ritmica.BenefitTypes.list(actor, org, branch) do
        {:ok, types} -> Enum.filter(types, &(&1.kind == :pass))
        _ -> []
      end
    else
      []
    end
  end

  defp network_staff(actor, org, params) do
    if params["add_service"] == "1" or params["service"] do
      service_id = id(params["service"])

      with {:ok, branches} <- Ritmica.Organizations.list_branches(actor, org),
           {:ok, terms} <- Ritmica.Catalog.ServiceStaff.network_terms(actor, org, service_id) do
        Enum.reduce_while(branches, {:ok, []}, fn branch, {:ok, rows} ->
          case Catalog.branch_performers(actor, org, branch.id) do
            {:ok, people} ->
              {:cont,
               {:ok,
                rows ++
                  ServiceEditor.staff_rows(
                    branch,
                    people,
                    Map.get(terms, branch.id, []),
                    service_id
                  )}}

            {:error, :forbidden} ->
              {:cont, {:ok, rows}}

            error ->
              {:halt, error}
          end
        end)
      end
    else
      {:ok, []}
    end
  end

  def load_branch(_, _, nil, params) do
    {:ok,
     Map.merge(filter([], [], params), %{
       local_services: [],
       performers: [],
       offerings: [],
       spaces: %{branches: [], options: %{}}
     })}
  end

  def load_branch(actor, org, branch, params) do
    with {:ok, categories} <-
           Catalog.branch_categories(actor, org, branch.id, include_hidden: true),
         {:ok, services} <- Catalog.branch_service_definitions(actor, org, branch.id),
         {:ok, spaces} <- Catalog.service_space_options(actor, org, branch.id),
         {:ok, performers} <- Catalog.branch_performers(actor, org, branch.id),
         {:ok, offerings} <- Catalog.list_offerings(actor, org, branch.id) do
      {:ok,
       Map.merge(filter(services, categories, params), %{
         pass_types: pass_types(actor, org, branch.id, params),
         spaces: spaces,
         local_services: Enum.filter(services, &(&1.owner_branch_id == branch.id)),
         performers: performers,
         staff: ServiceEditor.staff_rows(branch, performers, offerings, id(params["service"])),
         offerings: offerings
       })}
    end
  end

  defp editable?(%Ritmica.Promotions{} = item, data) do
    if item.owner_branch_id,
      do:
        item.owner_branch_id == data.branch.id and
          Ritmica.Permissions.available?(data.org, :edit_branch),
      else:
        is_list(item.disabled_branch_ids) and
          Ritmica.Permissions.available?(data.org, :shared_promotions)
  end

  defp editable?(item, data) do
    if StudioLive.network?(data.action),
      do: !item.unified,
      else:
        item.owner_branch_id == data.branch.id or
          (item.unified and Ritmica.Permissions.available?(data.org, :network_catalog))
  end

  defp filter(services, categories, params) do
    category = id(params["category"])
    query = search(params["q"])

    filtered =
      Enum.filter(services, fn service ->
        (is_nil(category) or category == service.category_id) and
          String.contains?(String.downcase(service.name), String.downcase(query))
      end)

    %{
      categories: categories,
      services: services,
      filtered: filtered,
      category: category,
      query: query
    }
  end

  defp service_changeset(service, %{"category_id" => "new"} = params) do
    category = Category.changeset(%Category{}, %{name: params["category_name"]})
    changeset = Service.changeset(service || %Service{}, Map.delete(params, "category_id"))

    errors = Keyword.delete(changeset.errors, :category_id)
    changeset = %{changeset | errors: errors, valid?: errors == []}

    Enum.reduce(category.errors, changeset, fn {:name, {message, opts}}, acc ->
      Ecto.Changeset.add_error(acc, :category_name, message, opts)
    end)
  end

  defp service_changeset(service, params), do: Service.changeset(service || %Service{}, params)

  defp editable_item(rows, key, data) do
    case service(rows, id(key)) do
      %{owner_branch_id: _} = item ->
        if editable?(item, data), do: item

      _ ->
        nil
    end
  end

  defp save_category(actor, org, category, params, %{action: :settings, branch: branch}) do
    Catalog.save_branch_item(
      actor,
      org,
      branch.id,
      Category,
      category && category.id,
      params,
      if(category, do: params["revision"], else: :new)
    )
  end

  defp save_category(actor, org, category, params, _) do
    Catalog.save_network_category(
      actor,
      org,
      category,
      Map.take(params, ["name", "format", "color", "internal_description"]),
      Ritmica.Catalog.BranchScope.form_ids(params),
      params["revision"]
    )
  end

  defp save_service(actor, org, previous, params, data) do
    attrs = ServiceEditor.attributes(params)
    branch_id = if data.action == :settings, do: data.branch.id
    rows = ServiceEditor.staff_params(params, data.staff)

    persist = fn ->
      Repo.transact(fn ->
        with {:ok, service} <- save_definition(actor, org, previous, attrs, data, rows),
             {:ok, _} <- Ritmica.Catalog.ServiceStaff.save(actor, org, branch_id, service, rows),
             :ok <- sync_prepayment(actor, org, previous, service) do
          {:ok, service}
        end
      end)
    end

    result =
      if data.action == :network_services do
        targets = AssignmentEditor.selected_branches(attrs, data, previous)

        Assignments.service_transaction(actor, org, previous && previous.id, targets, fn ->
          maybe_service_receipt(actor, org, previous, attrs, persist)
        end)
      else
        persist.()
      end

    case result do
      {:error, {:assignment_review, preview}} -> {:review, preview}
      other -> other
    end
  end

  defp maybe_service_receipt(actor, org, previous, attrs, persist) do
    requested = Map.get(attrs, "space_ids", %{})
    service_id = previous && previous.id

    if attrs["category_id"] == "new" or
         Assignments.service_spaces_changed?(org, service_id, requested) do
      persist.()
    else
      Ritmica.Undo.run(actor, org, :service, service_id, persist)
    end
  end

  defp save_definition(actor, org, previous, attrs, %{action: :network_services} = data, rows) do
    targets = AssignmentEditor.selected_branches(attrs, data, previous)
    staff_branches = Enum.map(rows, &id(&1["branch_id"]))
    persist = fn -> persist_service(actor, org, previous, attrs, data) end

    cond do
      Enum.any?(staff_branches, &(&1 not in targets)) ->
        {:error, :invalid_selection}

      previous ->
        Assignments.edit_service(
          actor,
          org,
          previous.id,
          targets,
          staff_branches,
          attrs["revision"],
          attrs["confirmation"],
          persist,
          Map.get(attrs, "space_ids", %{})
        )

      true ->
        with {:ok, service} <- persist.() do
          Assignments.replace(
            actor,
            org,
            :service,
            service.id,
            targets,
            Repo.revision(service),
            nil,
            Map.get(attrs, "space_ids", %{})
          )
        end
    end
  end

  defp save_definition(actor, org, previous, attrs, data, rows) do
    with :ok <- Ritmica.Catalog.ServiceStaff.lock_branches(actor, org, data.branch.id, rows),
         do: persist_service(actor, org, previous, attrs, data)
  end

  defp sync_prepayment(actor, org, previous, service) do
    if service.prepayment_required != ((previous && previous.prepayment_required) || false) do
      case Ritmica.Payments.Settings.sync_service_prepayment(
             actor,
             org,
             service.id,
             service.prepayment_required
           ) do
        {:ok, _} -> :ok
        other -> other
      end
    else
      :ok
    end
  end

  defp persist_service(actor, org, service, %{"category_id" => "new"} = params, data) do
    Repo.transact(fn ->
      case save_category(
             actor,
             org,
             nil,
             %{"name" => params["category_name"], "format" => params["service_type"]},
             data
           ) do
        {:ok, category} ->
          persist_service(actor, org, service, Map.put(params, "category_id", category.id), data)

        {:error, %Ecto.Changeset{} = changeset} ->
          {:error,
           %{
             changeset
             | errors:
                 Enum.map(changeset.errors, fn {:name, error} -> {:category_name, error} end)
           }}

        error ->
          error
      end
    end)
  end

  defp persist_service(actor, org, service, params, %{action: :settings, branch: branch}) do
    Catalog.save_branch_item(
      actor,
      org,
      branch.id,
      Service,
      service && service.id,
      params,
      if(service, do: params["revision"], else: :new)
    )
  end

  defp persist_service(actor, org, service, params, _) do
    if service,
      do: Catalog.update_service(actor, org, service.id, params, params["revision"]),
      else: Catalog.create_service(actor, org, params)
  end

  defp save_shared_assignment(actor, data, item, offers, params, online, org) do
    performer = id(params["performer_id"])
    offer = offers[performer]

    with true <-
           is_integer(performer) and params["current"] == to_string(performer) and
             Enum.any?(data.performers, &(&1.id == performer)),
         true <- Map.keys(params) -- ~w(performer_id current public revision) == [] do
      Catalog.save_branch_offering(
        actor,
        org,
        data.branch.id,
        performer,
        item.id,
        %{public: params["public"] == "true", service_revision: params["revision"]},
        if(offer, do: Repo.revision(offer), else: :new),
        online
      )
    else
      false -> {:error, :invalid_selection}
    end
  end

  defp save_offering(actor, data, offering, params, online?) do
    online? = online? or params["online_editor"] == "true"

    {performer, service} =
      if offering,
        do: {offering.performer_id, offering.service_id},
        else: {id(params["performer_id"]), id(params["service_id"])}

    with {:ok, price} <- ServiceEditor.price_minor(params["price"]),
         true <- is_integer(performer) and Enum.any?(data.local_services, &(&1.id == service)) do
      attrs = %{
        currency: params["currency"],
        price_minor: price,
        duration_minutes: params["duration_minutes"],
        public: params["public"] == "true"
      }

      attrs =
        if offering && offering.inherits_price && offering.currency == params["currency"] &&
             offering.price_minor == price, do: Map.delete(attrs, :price_minor), else: attrs

      Catalog.save_branch_offering(
        actor,
        data.org.id,
        data.branch.id,
        performer,
        service,
        attrs,
        if(offering, do: params["revision"], else: :new),
        online?
      )
    else
      false -> {:error, :invalid_selection}
      error -> error
    end
  end

  defp offering_changeset(params) do
    minor =
      case ServiceEditor.price_minor(params["price"]) do
        {:ok, value} -> value
        _ -> nil
      end

    Offering.changeset(%Offering{}, Map.put(params, "price_minor", minor))
  end

  defp search(text) when is_binary(text), do: String.slice(text, 0, 160)
  defp search(_), do: ""

  defp copy_path(data, params, service) do
    path = StudioLive.dialog_path(data, params, "service", service.id)
    path <> "&copy_service=1"
  end

  defp copy_data(data),
    do: Map.update!(data, :staff, &Enum.map(&1, fn row -> %{row | offer: nil} end))

  defp service_space_summary(%{org: %{mode: :master}}, _service), do: []

  defp service_space_summary(data, service) do
    branches =
      if data.action == :network_services,
        do: Map.get(data.assignments, service.id, []),
        else: [data.branch.id]

    for {branch_id, branch_name} <- data.spaces.branches, branch_id in branches do
      names =
        for space <- Map.get(data.spaces.options, branch_id, []),
            ServiceEditor.space_applies?(space, service.id),
            do: space.name

      {branch_name, names}
    end
  end

  defp row_name(rows, id), do: Enum.find_value(rows, "—", &if(&1.id == id, do: &1.name))
  defp service(rows, id), do: Enum.find(rows, &(&1.id == id))
  defp selected(values, key, fallback), do: Map.get(values, key, fallback)

  defp money(minor),
    do: "#{div(minor, 100)},#{String.pad_leading(to_string(rem(minor, 100)), 2, "0")}"

  defp price_fields(assigns) do
    ~H"""
    <.field name="price" label={gettext("Цена")} inputmode="decimal" value={selected(@values, "price", @offering && money(@offering.price_minor))} error={@errors["price"] || @errors["price_minor"]} />
    <.field name="duration_minutes" label={gettext("Длительность у специалиста, мин")} placeholder={gettext("Как в услуге")} inputmode="numeric" value={selected(@values, "duration_minutes", @offering && @offering.duration_minutes)} error={@errors["duration_minutes"]} />
    <.field name="currency" label={gettext("Валюта")} value={selected(@values, "currency", if(@offering, do: @offering.currency, else: "RUB"))} error={@errors["currency"]} />
    <input :if={@online} type="hidden" name="online_editor" value="true" />
    <SaladUI.Label.label :if={@online}>
      <RitmicaWeb.WorkplaceControls.checkbox name="public" value="true" checked={if map_size(@values) > 0, do: @values["public"] == "true", else: @offering && @offering.public} />
      {gettext("Доступна онлайн")}
    </SaladUI.Label.label>
    """
  end
end
