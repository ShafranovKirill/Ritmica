defmodule Ritmica.Reports.BranchOverviewLayout do
  @moduledoc false
  use Ecto.Schema
  alias Ritmica.{Access, Workplace}
  alias Ritmica.Reports.PersonalLayoutStore

  alias Ritmica.Reports.LayoutOptions

  @primary_key false
  schema "branch_overview_layouts" do
    field(:account_id, :id, primary_key: true)
    field(:organization_id, :id, primary_key: true)
    field(:branch_id, :id, primary_key: true)
    field(:widgets, {:array, :string})
  end

  def default, do: %{widgets: LayoutOptions.catalog(:branch)}

  def read(actor, org, branch) do
    scoped(actor, org, branch, &PersonalLayoutStore.read(__MODULE__, &1, default()))
  end

  def save(actor, org, branch, expected, layout) do
    scoped(actor, org, branch, fn key ->
      case layout do
        %{widgets: []} ->
          {:error, :empty_widgets}

        %{widgets: widgets} when is_list(widgets) and map_size(layout) == 1 ->
          if widgets -- LayoutOptions.catalog(:branch) == [],
            do: PersonalLayoutStore.save(__MODULE__, key, default(), expected, layout),
            else: {:error, :invalid_layout}

        _ ->
          {:error, :invalid_layout}
      end
    end)
  end

  defp scoped(actor, org, branch, fun) do
    Access.run(actor, org, :member, fn member ->
      with true <- member.role in [:owner, :admin],
           {:ok, _} <- Access.branch(member, branch) do
        account = if member.id, do: actor, else: Workplace.audit_actor(actor)
        fun.(account_id: account, organization_id: org, branch_id: branch)
      else
        false -> {:error, :forbidden}
        error -> error
      end
    end)
  end
end
