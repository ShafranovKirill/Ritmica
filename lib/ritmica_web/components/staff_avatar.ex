defmodule RitmicaWeb.StaffAvatar do
  @moduledoc false
  use Phoenix.Component
  alias RitmicaWeb.AdminFields

  def path(org, branch, id) when is_integer(org) and is_integer(branch) and is_integer(id),
    do: "/admin/organizations/#{org}/branches/#{branch}/staff/#{id}/avatar"

  def path(_, _, _), do: nil

  attr(:name, :string, required: true)
  attr(:photo, :string, default: nil)
  attr(:size, :atom, values: [:small, :medium, :large], default: :small)

  def avatar(assigns) do
    ~H"""
    <SaladUI.Avatar.avatar class={"staff-avatar staff-avatar-#{@size}"} aria-hidden="true">
      {AdminFields.initials(@name)}
      <img :if={@photo} src={@photo} alt="" decoding="async" loading="lazy" />
    </SaladUI.Avatar.avatar>
    """
  end
end
