defmodule RitmicaWeb.StudioLive.BranchSection do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.StudioLive.Editor, only: [editor: 1, value: 3]

  import RitmicaWeb.AdminFields, only: [field: 1]
  alias Ritmica.{Organizations, SiteAddresses}
  alias Ritmica.Organizations.LocationDetails
  alias RitmicaWeb.StudioLive.SpaceEditor

  alias RitmicaWeb.Settings
  embed_templates("branch_section.html")
  embed_templates("branch_fields.html")
  embed_templates("main_settings.html")

  attr(:data, :map, required: true)
  attr(:context, :map, required: true)
  attr(:params, :map, required: true)
  attr(:mode, :atom, required: true)
  def section(assigns), do: branch_section(assigns)

  defp contact_settings_path(%{org: org, branch: %{id: branch}}) do
    alias RitmicaWeb.{NetworkWorkspace, StudioNavigation}

    cond do
      org.mode == :pro and StudioNavigation.allowed_section?(org, "branches", :network_branches) ->
        NetworkWorkspace.path(org.id, :branches, branch, %{"edit_branch" => branch})

      StudioNavigation.allowed_section?(org, "branches", :settings) ->
        StudioNavigation.path(org.id, "branches", branch)

      true ->
        nil
    end
  end

  defp contact_settings_path(_), do: nil

  defp branch_address_inputs(assigns) do
    ~H"""
    <.live_component module={RitmicaWeb.AddressField} id={"branch-address-#{@field_key}"} name="address" map_enabled={true}
      point={@values["map_point"] || (@branch && @branch.map_point) || %{}}
      saved_preview_point={if @branch && @branch.has_map_preview, do: @branch.map_point}
      value={value(@values, @branch, "address")} error={@errors["address"]}
      token={@context.token} purpose={Map.get(@context, :purpose, "staff")} org={@context.org} />
    <.live_component module={RitmicaWeb.TimeZoneField} id={"branch-zone-#{@field_key}"}
      value={value(@values, @branch, "time_zone") || @default_zone} error={@errors["time_zone"]} />
    <RitmicaWeb.BookingTranslation.field context={@context} prefix={"branch-#{@field_key}"} values={@values}
      errors={@errors} record={@branch} field="address" label={gettext("Адрес")} max={255} />
    """
  end

  defp invalid_interval?(hours) do
    Enum.any?(hours, fn
      {_, %{"enabled" => enabled} = row} when enabled in ["true", true] ->
        not LocationDetails.valid_interval?(row["from"], row["to"])

      _ ->
        false
    end)
  end

  defp profile_container(%{mode: :settings} = assigns) do
    ~H"""
    {render_slot(@inner_block)}
    """
  end

  defp profile_container(assigns) do
    ~H"""
    <RitmicaWeb.AdminFields.create_dialog id={@id} size={@size} title={@title} initial_focus={@initial_focus} trigger={@trigger} close_path={@close_path} modal_class="studio-location-editor">
      {render_slot(@inner_block)}
    </RitmicaWeb.AdminFields.create_dialog>
    """
  end

  @profile_fields ~w(name translations address time_zone logo_data phone instagram_url vk_url telegram_url yandex_url description opening_hours booking_visible landmarks directions map_url map_point map_preview media works spaces creation_key)

  def profile_attrs(params),
    do:
      params
      |> SpaceEditor.decode()
      |> RitmicaWeb.PhotoGallery.decode("media")
      |> RitmicaWeb.PhotoGallery.decode_works()
      |> Map.take(@profile_fields)

  defp create_branch(actor, org, params),
    do: Organizations.create_branch(actor, org, profile_attrs(params))

  defp save_spaces(actor, org, branch, params) do
    attrs = %{"spaces" => Map.get(SpaceEditor.decode(params), "spaces", [])}
    Organizations.update_branch(actor, org, branch.id, attrs)
  end

  defp save_profile(actor, org, branch, current_path, params) do
    attrs = Map.drop(profile_attrs(params), ["spaces", "creation_key"])

    attrs =
      if Map.has_key?(params, "path") && params["path"] != current_path,
        do: Map.merge(attrs, %{"path" => params["path"], "previous_path" => current_path}),
        else: attrs

    Organizations.update_branch(actor, org, branch.id, attrs)
  end

  defp validate_profile(branch, params) do
    profile = Organizations.validate_branch(branch, params)

    if Map.has_key?(params, "path") do
      Enum.reduce(SiteAddresses.branch_path_changeset(params["path"]).errors, profile, fn
        {field, {message, opts}}, changeset ->
          Ecto.Changeset.add_error(changeset, field, message, opts)
      end)
    else
      profile
    end
  end

  defp branch_path(data, branch_id) do
    Enum.find(data.branch_paths, &(&1.id == branch_id)) ||
      %{id: branch_id, path: "", first_published_at: nil, currently_published: false, url: nil}
  end
end
