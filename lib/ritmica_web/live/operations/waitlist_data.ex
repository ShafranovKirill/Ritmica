defmodule RitmicaWeb.WaitlistData do
  @moduledoc false
  import RitmicaWeb.AdminFields, only: [id: 1]
  alias Ritmica.{Catalog, Waitlist}

  def load(actor, data, params) do
    %{org: org, branch: branch} = data

    with {:ok, page} <-
           Waitlist.overview_page(
             actor,
             org.id,
             branch.id,
             params["sort"],
             params["page"],
             id(params["entry"])
           ),
         {:ok, deliveries} <-
           Waitlist.sms_deliveries(actor, org.id, branch.id, %{
             entry_ids:
               Enum.map(if(page.selected, do: [page.selected], else: page.rows), & &1.id),
             limit: Ritmica.ListPage.size()
           }),
         {:ok, catalog} <- catalog(data, actor) do
      selected = page.selected
      recipient = if selected, do: Waitlist.sms_recipient(actor, org.id, selected.id)

      {:ok,
       Map.merge(catalog, %{
         entries: page.rows,
         wait_page: page,
         entry: selected,
         recipient: recipient,
         deliveries: Map.new(Enum.reverse(deliveries), &{&1.entry_id, &1})
       })}
    end
  end

  def catalog(%{org: org, branch: branch}, actor) do
    with {:ok, services} <- Catalog.branch_services(actor, org.id, branch.id),
         {:ok, people} <- Ritmica.Scheduling.journal_performers(actor, org.id, branch.id) do
      {:ok, %{services: services, people: people}}
    end
  end
end
