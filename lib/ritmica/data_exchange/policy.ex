defmodule Ritmica.DataExchange.Policy do
  @moduledoc false
  alias Ritmica.{Access, Permissions}

  def authorize(actor, org, branch, kind, fun) do
    Access.run(actor, org, :exchange, fn member ->
      with :ok <- authorize_kind(member, kind),
           {:ok, selected} <- Access.branch(member, branch) do
        fun.(member, selected)
      end
    end)
  end

  def authorize_kind(member, kind) do
    with :ok <- Permissions.staff_manager(member) do
      if kind != :customers or Access.contacts?(member), do: :ok, else: {:error, :forbidden}
    end
  end
end
