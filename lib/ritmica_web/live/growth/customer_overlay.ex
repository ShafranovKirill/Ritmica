defmodule RitmicaWeb.GrowthLive.CustomerOverlay do
  @moduledoc "An independent customer drawer over the current CRM list and its filters."
  alias RitmicaWeb.{AdminFields, GrowthLive, PageTrail}
  alias RitmicaWeb.OperationsLive.CustomerCard
  alias Ritmica.Scheduling.Journal

  @card_keys ~w(client client_branch tab before entries_page source_ref)
  @sources ~w(categories segments funnel bonuses loyalty campaigns)

  # List and visit pagination each have their own signed cursor. While a customer
  # is open, page_ref belongs to visits and source_ref belongs to the list.
  def split(%{"client" => _, "section" => section} = params, uri, actor)
      when section in @sources do
    {card, visits} = PageTrail.read(Map.take(params, ["page_ref" | @card_keys]), uri, actor)
    source = Map.drop(params, ["page_ref" | @card_keys])

    source =
      if card["source_ref"], do: Map.put(source, "page_ref", card["source_ref"]), else: source

    url =
      URI.parse(uri)
      |> Map.put(:query, URI.encode_query(Map.drop(source, ~w(org section))))
      |> URI.to_string()

    {source, trail} = PageTrail.read(source, url, actor)
    {source, trail, card, visits}
  end

  def split(params, uri, actor) do
    {params, trail} = PageTrail.read(params, uri, actor)
    {params, trail, %{}, nil}
  end

  def path(data, params, client) do
    card = %{"client" => client.id, "client_branch" => client.branch_id}
    card = if data.section == :bonuses, do: Map.put(card, "tab", "loyalty"), else: card
    url(data, params, card)
  end

  def url(data, params, card) do
    {ref, source} = Map.pop(Map.drop(params, ~w(org section branch)), "page_ref")
    query = if ref && card != %{}, do: Map.put(source, "source_ref", ref), else: source
    query = if ref && card == %{}, do: Map.put(query, "page_ref", ref), else: query

    GrowthLive.path(
      data.org.id,
      data.section,
      data.branch && data.branch.id,
      Map.merge(query, card)
    )
  end

  def load(_, _, card, _) when not is_map_key(card, "client"), do: {:ok, nil}

  def load(actor, data, card, trail) do
    with true <- Ritmica.Permissions.available?(data.org, :customers),
         %{id: branch_id} = branch <-
           Enum.find(data.branches, &(&1.id == AdminFields.id(card["client_branch"]))),
         base = %{org: data.org, branch: branch, trail: trail},
         {:ok, details} <- CustomerCard.load(base, actor, card),
         {:ok, people} <-
           if(card["tab"] == "edit",
             do: Journal.performers(actor, data.org.id, branch_id),
             else: {:ok, []}
           ) do
      {:ok, base |> Map.merge(details) |> Map.put(:people, people)}
    else
      _ -> {:error, :not_found}
    end
  end
end
