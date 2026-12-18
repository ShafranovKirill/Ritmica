defmodule RitmicaWeb.GroupsLive.ScheduleEditor.ScheduleSubmission do
  @moduledoc false
  alias Ritmica.Permissions
  alias RitmicaWeb.CustomerPicker

  def save_schedule_with_customers(a, service, attrs) do
    state =
      a
      |> Map.take([:actor, :org, :branch, :action, :source, :source_revision, :customers, :key])
      |> Map.put(:new_customers, Enum.map(a.new_customers, &CustomerPicker.new_input(&1.values)))
      |> Map.put(:new_customer, a.new_customer && CustomerPicker.new_input(a.new_customer))

    Ritmica.Scheduling.save_group_schedule(state, service, attrs) |> CustomerPicker.result()
  end

  def can_create_customer?(org), do: Permissions.available?(org, :create_customer)
end
