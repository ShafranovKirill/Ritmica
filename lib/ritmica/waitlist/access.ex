defmodule Ritmica.Waitlist.Access do
  @moduledoc false
  alias Ritmica.Access

  def manage(actor, org, fun) do
    Access.run_locked(actor, org, :waitlist, "FOR SHARE", fn member ->
      if member.role in [:owner, :admin], do: fun.(member), else: {:error, :forbidden}
    end)
  end
end
