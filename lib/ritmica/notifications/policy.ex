defmodule Ritmica.Notifications.Policy do
  @moduledoc false
  alias Ritmica.Access

  def manage(actor, org, fun, event \\ nil) do
    allowed = fn member ->
      if member.role == :owner or (member.role == :admin and member.manage_notifications),
        do: fun.(),
        else: {:error, :forbidden}
    end

    if event == :campaign,
      do: Access.run_in_block(actor, org, :member, :crm, allowed),
      else: Access.run(actor, org, :member, allowed)
  end
end
