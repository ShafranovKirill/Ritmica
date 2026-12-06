defmodule Ritmica.Notifications.Policy do
  @moduledoc false
  alias Ritmica.Access

  def manage(actor, org, fun, event \\ nil) do
    with_manager(actor, org, fn _ -> fun.() end, event)
  end

  def with_manager(actor, org, fun, event \\ nil) do
    allowed = fn member ->
      if member.role == :owner or (member.role == :admin and member.manage_notifications),
        do: fun.(member),
        else: {:error, :forbidden}
    end

    if event == :campaign,
      do: Access.run_in_block(actor, org, :notifications, :crm, allowed),
      else: Access.run(actor, org, :notifications, allowed)
  end
end
