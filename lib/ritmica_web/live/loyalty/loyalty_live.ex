defmodule RitmicaWeb.LoyaltyLive do
  use Phoenix.LiveView, log: false
  use Gettext, backend: Ritmica.Gettext

  alias Ritmica.Organizations
  alias RitmicaWeb.{FinanceLive, GrowthLive, OperationsLive, WorkplaceScope}

  def available?(%{role: role, enabled_blocks: blocks}) do
    role in [:owner, :admin] and Enum.any?(blocks, &(&1 in [:crm, :passes_and_gift_cards]))
  end

  def path(org, nil), do: "/admin/organizations/#{org}/loyalty"
  def path(org, branch), do: path(org, nil) <> "?branch=#{branch}"

  attr(:title, :string, required: true)
  attr(:description, :string, required: true)
  attr(:primary_path, :string, required: true)
  attr(:primary_label, :string, required: true)
  attr(:secondary_path, :string, default: nil)
  attr(:secondary_label, :string, default: nil)

  defp tool_card(assigns) do
    ~H"""
    <article class="loyalty-card">
      <div>
        <h2>{@title}</h2>
        <p>{@description}</p>
      </div>
      <div class="loyalty-actions">
        <.link class="work-button loyalty-primary" navigate={@primary_path}>{@primary_label}</.link>
        <.link :if={@secondary_path} class="loyalty-secondary" navigate={@secondary_path}>{@secondary_label}</.link>
      </div>
    </article>
    """
  end

  attr(:org, :map, required: true)
  attr(:branch, :any, required: true)

  def navigation(assigns) do
    ~H"""
    <nav class="admin-actions" aria-label={gettext("Лояльность")}>
      <.link class="work-button work-outline" navigate={path(@org.id, @branch)}>← {gettext("К программе лояльности")}</.link>
    </nav>
    """
  end

  @impl true
  def handle_params(params, _, socket), do: {:noreply, refresh(assign(socket, :params, params))}

  @impl true
  def handle_info(:workplace_access_changed, socket), do: {:noreply, refresh(socket)}

  defp refresh(socket) do
    %{actor: actor, params: params} = socket.assigns

    with true <- WorkplaceScope.authenticated?(socket),
         {:ok, org_id} <- WorkplaceScope.id_param(params["org"]),
         {:ok, orgs} <- Organizations.list_for_account(actor),
         %{} = org <- Enum.find(orgs, &(&1.id == org_id and available?(&1))),
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         %{} = branch <-
           if(params["branch"],
             do: Enum.find(branches, &(to_string(&1.id) == params["branch"])),
             else: List.first(branches)
           ) do
      assign(socket, org: org, branch: branch, branches: branches)
    else
      false -> redirect(socket, to: "/admin/sign-in")
      _ -> push_navigate(socket, to: "/admin")
    end
  end
end
