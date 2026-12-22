defmodule RitmicaWeb.OperatorLive.RegistryData do
  @moduledoc false
  import RitmicaWeb.OperatorLive.DraftForm
  import RitmicaWeb.OperatorLive.RegistryPaths
  alias Ritmica.{Counterparties, Identity, Organizations, SiteAddresses}

  alias RitmicaWeb.AdminFields

  def load(actor, :integrations, _) do
    with {:ok, states} <- Ritmica.PlatformIntegrations.connection_states(actor),
         do: {:ok, %{states: states}}
  end

  def load(actor, :organizations, params) do
    with {:ok, page} <- Organizations.operator_page(actor, params["q"], params["page"]),
         {:ok, parties} <-
           if(params["owner_setup"] == "1", do: Counterparties.directory(actor), else: {:ok, []}),
         do: {:ok, %{orgs: page.rows, page: page, parties: parties}}
  end

  def load(actor, :counterparties, params) do
    filters = Map.take(params, ~w(q organization))

    with {:ok, page} <- Counterparties.directory_page(actor, params["page"], filters),
         {:ok, orgs} <- Counterparties.organization_options(actor) do
      {:ok,
       %{
         parties: page.rows,
         page: page,
         filter_orgs: orgs,
         filters: counterparty_filters(params),
         values: %{"owner_kind" => "individual"}
       }}
    end
  end

  def load(actor, :counterparty, %{"id" => raw} = params) do
    with {:ok, id} <- id_param(raw),
         {:ok, party} <- Counterparties.lookup(actor, id),
         {:ok, directory} <- load(actor, :counterparties, params) do
      values =
        Counterparties.profile_values(party.profile)

      tab = counterparty_tab(params)

      {:ok,
       Map.merge(directory, %{
         party: party,
         tab: tab,
         editing: tab != "organizations" && params["edit"] == "1",
         orgs: unassigned(directory.filter_orgs, party.organizations),
         values: Map.put(values, "name", party.name)
       })}
    end
  end

  def load(actor, :draft, %{"id" => id}) do
    with {:ok, id} <- id_param(id),
         {:ok, draft} <- Ritmica.Organizations.onboarding(actor, id),
         do: {:ok, %{draft: draft, values: initial_draft_values(draft)}}
  end

  def load(actor, :organization, %{"id" => raw} = params) do
    with id when is_integer(id) <- AdminFields.id(raw),
         {:ok, org} <- Organizations.get_for_operator(actor, id),
         {:ok, organizations} <- Organizations.list_for_operator(actor),
         {:ok, settings} <- Ritmica.Organizations.owner_details(actor, id),
         {:ok, parties} <-
           if(params["tab"] in ["owners", "add_owner"],
             do: Counterparties.directory(actor),
             else: {:ok, []}
           ),
         {:ok, [summary]} <- Organizations.operator_registry(actor, id),
         {:ok, page} <-
           Organizations.branch_page(actor, id, params["page"], AdminFields.id(params["branch"])),
         {:ok, invite} <- Identity.owner_invitation(actor, id),
         {:ok, addresses} <- SiteAddresses.list(actor, id) do
      card =
        case Organizations.get_onboarding_card(actor, id) do
          {:ok, card} -> card
          {:error, :not_found} -> nil
        end

      values =
        Map.new(localized_contact_fields(), fn {key, _, _} ->
          {key, card && Map.fetch!(card, String.to_existing_atom(key))}
        end)

      owner_setup? = !summary.owner_access && !match?(%{accepted: true}, invite)
      requested_tab = organization_tab(params)

      tab =
        if org.mode == :master && requested_tab in ["branches", "new_branch"],
          do: "profile",
          else: requested_tab

      primary = Enum.find(addresses, & &1.primary)

      permanent = Enum.find(addresses, & &1.permanent)

      target =
        Enum.find(
          addresses,
          &(&1.host == "#{org.requested_site_slug}.#{SiteAddresses.public_domain()}")
        )

      address = target || primary || List.last(addresses)

      {:ok,
       %{
         organization: org,
         organizations: Enum.sort_by(organizations, &{String.downcase(&1.name), &1.id}),
         editing: tab == "profile" && params["edit"] == "1",
         summary: summary,
         settings: settings,
         parties: unassigned(parties, settings.owners),
         address: address,
         primary: primary,
         permanent: permanent,
         branches: page.rows,
         page: page,
         branch: page.selected,
         invitation: invite,
         owner_setup?: owner_setup?,
         values: Map.put(values, "name", org.name),
         card: card,
         card_revision: if(card, do: Ritmica.Revision.of(card), else: "new"),
         tab: if(tab == "access" && !owner_setup?, do: "owners", else: tab)
       }}
    else
      _ -> {:error, :not_found}
    end
  end

  defp unassigned(rows, assigned) do
    ids = MapSet.new(assigned, & &1.id)
    Enum.reject(rows, &MapSet.member?(ids, &1.id))
  end
end
