defmodule RitmicaWeb.StudioLive.CatalogSection do
  import RitmicaWeb.StudioLive.CatalogSection.CatalogForm
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.AdminFields, only: [field: 1, options: 1, id: 1]
  import RitmicaWeb.StudioLive.Editor, only: [editor: 1, value: 3]

  alias Ritmica.Catalog
  alias RitmicaWeb.{NetworkWorkspace, StudioNavigation}
  alias RitmicaWeb.StudioLive.{AssignmentEditor, ServiceEditor}

  embed_templates("catalog_section.html")
  embed_templates("categories.html")
  embed_templates("promotions.html")

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)
  attr(:context, :map, required: true)
  def section(assigns), do: catalog_section(assigns)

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
    if StudioNavigation.network?(data.action),
      do: !item.unified,
      else:
        item.owner_branch_id == data.branch.id or
          (item.unified and Ritmica.Permissions.available?(data.org, :network_catalog))
  end

  defp editable_item(rows, key, data) do
    case service(rows, id(key)) do
      %{owner_branch_id: _} = item ->
        if editable?(item, data), do: item

      _ ->
        nil
    end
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
        if(offer, do: Ritmica.Revision.of(offer), else: :new),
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

    Catalog.Editor.offering_changeset(params, minor)
  end

  defp copy_path(data, params, service) do
    path = StudioNavigation.dialog_path(data, params, "service", service.id)
    path <> "&copy_service=1"
  end

  defp copy_data(data),
    do: Map.update!(data, :staff, &Enum.map(&1, fn row -> %{row | offer: nil} end))

  defp service_locations(data) do
    locations =
      if data.action == :network_services, do: data.working_branches, else: [data.branch]

    for branch <- locations, placement = data.card[branch.id], do: {branch, placement}
  end

  defp service_space_summary(%{org: %{mode: :master}}, _service), do: []

  defp service_space_summary(data, service) do
    branches =
      if data.action == :network_services,
        do: Map.get(data.assignments, service.id, []),
        else: [data.branch.id]

    for {branch_id, branch_name} <- data.spaces.branches,
        branch_id in branches,
        Map.get(data.spaces.options, branch_id, []) != [] do
      names =
        for space <- Map.get(data.spaces.options, branch_id, []),
            ServiceEditor.space_applies?(space, service.id),
            do: space.name

      {branch_id, branch_name, names}
    end
  end

  defp row_name(rows, id), do: Enum.find_value(rows, "—", &if(&1.id == id, do: &1.name))
  defp service(rows, id), do: Enum.find(rows, &(&1.id == id))

  defp setup_service_rows(data, %{"via" => "setup", "setup_service" => raw}) do
    target = service(data.services, id(raw))
    Enum.uniq_by(data.filtered ++ List.wrap(target), & &1.id)
  end

  defp setup_service_rows(data, _), do: data.filtered
  defp selected(values, key, fallback), do: Map.get(values, key, fallback)

  defp money(minor), do: RitmicaWeb.Values.decimal(minor, ",")

  defp price_fields(assigns) do
    ~H"""
    <.field name="price" label={gettext("Цена")} unit={RitmicaWeb.Values.currency_unit(selected(@values, "currency", if(@offering, do: @offering.currency, else: "RUB")))} inputmode="decimal" value={selected(@values, "price", @offering && money(@offering.price_minor))} error={@errors["price"] || @errors["price_minor"]} />
    <.field name="duration_minutes" label={gettext("Длительность у специалиста")} unit={gettext("мин")} placeholder={gettext("Как в услуге")} inputmode="numeric" value={selected(@values, "duration_minutes", @offering && @offering.duration_minutes)} error={@errors["duration_minutes"]} />
    <.field name="currency" label={gettext("Валюта")} value={selected(@values, "currency", if(@offering, do: @offering.currency, else: "RUB"))} error={@errors["currency"]} />
    <input :if={@online} type="hidden" name="online_editor" value="true" />
    <SaladUI.Label.label :if={@online}>
      <RitmicaWeb.WorkplaceControls.checkbox name="public" value="true" checked={if map_size(@values) > 0, do: @values["public"] == "true", else: @offering && @offering.public} />
      {gettext("Доступна онлайн")}
    </SaladUI.Label.label>
    """
  end
end
