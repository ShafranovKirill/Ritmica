defmodule Ritmica.Reports.DashboardLayout do
  @moduledoc "Personal layout of the organization's daily dashboard."
  use Ecto.Schema
  alias Ritmica.{Access, Workplace}
  alias Ritmica.Reports.PersonalLayoutStore

  @widgets ~w(metrics statuses shortcuts branches)
  @shortcuts ~w(records customers team analytics)
  @default %{
    widgets: @widgets,
    shortcuts: ~w(records customers analytics),
    compact_widgets: ~w(statuses shortcuts)
  }

  @primary_key false
  schema "dashboard_layouts" do
    field(:account_id, :id, primary_key: true)
    field(:organization_id, :id, primary_key: true)
    field(:widgets, {:array, :string})
    field(:shortcuts, {:array, :string})
    field(:compact_widgets, {:array, :string})
  end

  def default, do: @default
  def catalog(:widgets), do: @widgets
  def catalog(:shortcuts), do: @shortcuts

  def read(actor, org) do
    scoped(actor, org, fn account ->
      PersonalLayoutStore.read(__MODULE__, [account_id: account, organization_id: org], default())
    end)
  end

  def save(actor, org, expected, layout) do
    scoped(actor, org, fn account ->
      with :ok <- validate(layout) do
        PersonalLayoutStore.save(
          __MODULE__,
          [account_id: account, organization_id: org],
          default(),
          expected,
          layout
        )
      end
    end)
  end

  defp scoped(actor, org, fun) do
    Access.run_in_block(actor, org, :manage, :reports_and_payroll, fn
      %{role: :owner} = member ->
        fun.(if member.id, do: actor, else: Workplace.audit_actor(actor))

      _ ->
        {:error, :forbidden}
    end)
  end

  defp validate(%{widgets: widgets, shortcuts: shortcuts, compact_widgets: compact} = layout)
       when is_list(widgets) and is_list(shortcuts) and is_list(compact) and map_size(layout) == 3 do
    cond do
      widgets == [] ->
        {:error, :empty_widgets}

      "shortcuts" in widgets and shortcuts == [] ->
        {:error, :empty_shortcuts}

      invalid?(widgets, @widgets) or invalid?(shortcuts, @shortcuts) or
          invalid?(compact, @widgets) ->
        {:error, :invalid_layout}

      true ->
        :ok
    end
  end

  defp validate(_), do: {:error, :invalid_layout}
  defp invalid?(items, allowed), do: items -- allowed != []
end
