defmodule Ritmica.DataExchange.Policy do
  @moduledoc false
  alias Ritmica.{Access, CRM}

  def authorize(actor, org, branch, kind, fun) do
    Access.run(actor, org, :member, fn member ->
      with :ok <- CRM.staff_manager(member),
           true <- kind != :customers or Access.contacts?(member),
           {:ok, selected} <- Access.branch(member, branch) do
        fun.(member, selected)
      else
        false -> {:error, :forbidden}
        error -> error
      end
    end)
  end
end
