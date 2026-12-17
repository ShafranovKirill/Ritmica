defmodule RitmicaWeb.GroupsLive.ScheduleEditor.ScheduleSubmission do
  @moduledoc false
  alias Ritmica.Customers
  alias Ritmica.Permissions
  alias RitmicaWeb.CustomerPicker
  alias Ritmica.Scheduling.Groups

  def save_schedule_with_customers(a, service, attrs) do
    resolve_selected(a, a.customers, [], fn ids ->
      save_drafts(a, service, %{attrs | customers: ids})
    end)
  end

  defp resolve_selected(_, [], ids, fun), do: fun.(Enum.reverse(ids))

  defp resolve_selected(a, [picked | rest], ids, fun) do
    Customers.with_selection(a.actor, a.org.id, a.branch.id, picked, fn id ->
      resolve_selected(a, rest, [id | ids], fun)
    end)
  end

  defp save_drafts(%{new_customers: [], new_customer: nil} = a, service, attrs),
    do: save_schedule(a, service, attrs)

  defp save_drafts(a, service, attrs) do
    if can_create_customer?(a.org) do
      drafts = Enum.map(a.new_customers, & &1.values) ++ List.wrap(a.new_customer)

      Groups.with_new_customers(attrs, fn -> create_customers(a, drafts) end, fn complete ->
        save_schedule(a, service, complete)
      end)
    else
      {:error, :forbidden}
    end
  end

  defp create_customers(a, drafts) do
    drafts
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {draft, index}, {:ok, ids} ->
      case CustomerPicker.create_customer(
             a.actor,
             a.org.id,
             a.branch.id,
             draft,
             "#{a.key}-#{index}"
           ) do
        {:ok, customer} -> {:cont, {:ok, [customer.id | ids]}}
        error -> {:halt, error}
      end
    end)
  end

  defp save_schedule(%{action: "edit", source: source} = a, service, attrs),
    do:
      Groups.edit(
        a.actor,
        a.org.id,
        a.branch.id,
        source.series.id,
        service,
        attrs,
        a.source_revision,
        a.key
      )

  defp save_schedule(a, service, attrs),
    do: Groups.create(a.actor, a.org.id, a.branch.id, service, attrs, a.key)

  def can_create_customer?(org), do: Permissions.available?(org, :create_customer)
end
