defmodule Ritmica.WindowAccess do
  @moduledoc "Permission and schedule mode checks shared by the journal and window commands."
  alias Ritmica.Permissions

  def can_edit?(member),
    do:
      Permissions.available?(
        member,
        if(Permissions.own_only?(member), do: :edit_own_windows, else: :edit_schedule)
      )

  def calculated?(%{managed_schedule: true, mode: :pro}), do: true
  def calculated?(_), do: false

  def can_open?(member), do: can_edit?(member) and not calculated?(member)

  def can_place_groups?(member),
    do:
      member.role in [:owner, :admin] and not Permissions.own_only?(member) and
        Permissions.available?(member, :edit_groups)
end
