defmodule RitmicaWeb.TableLinks do
  @moduledoc false
  use Phoenix.Component
  alias RitmicaWeb.{JournalPaths, NetworkWorkspace, OperationsLive}

  attr(:kind, :atom, required: true)
  attr(:org, :map, required: true)
  attr(:branch, :integer, required: true)
  attr(:id, :any, default: nil)
  attr(:label, :string, required: true)
  attr(:params, :map, default: %{})

  def entity(assigns) do
    assigns =
      assign(assigns,
        path: path(assigns),
        staff?: assigns.kind == :staff and is_integer(assigns.id)
      )

    ~H"""
    <.link :if={@path} navigate={@path} class={["table-entity-link", @staff? && "staff-person-label"]}><.entity_label {assigns} /></.link><span :if={!@path} class={@staff? && "staff-person-label"}><.entity_label {assigns} /></span>
    """
  end

  defp entity_label(assigns) do
    ~H"""
    <RitmicaWeb.StaffAvatar.avatar :if={@staff?} name={@label} photo={RitmicaWeb.StaffAvatar.path(@org.id, @branch, @id)} />{@label}
    """
  end

  defp path(%{kind: :branch, org: org, branch: branch}) when is_integer(branch),
    do: JournalPaths.journal_path(org.id, branch, %{})

  defp path(%{id: id}) when not is_integer(id), do: nil

  defp path(%{kind: :customer, org: org, branch: branch, id: id, params: params})
       when is_integer(branch),
       do: OperationsLive.path(org.id, :clients, branch, Map.put(params, "client", id))

  defp path(%{kind: :staff, org: %{role: :owner} = org, id: id, branch: branch}),
    do: NetworkWorkspace.path(org.id, "team/#{id}", branch)

  defp path(%{kind: :staff, org: %{role: :admin} = org, id: id, branch: branch})
       when is_integer(branch),
       do: "/admin/organizations/#{org.id}/branches/#{branch}/staff/#{id}"

  defp path(%{kind: :service, org: %{role: :owner} = org, id: id, branch: branch}),
    do:
      NetworkWorkspace.path(org.id, :services, branch, %{"service" => id}) <>
        "#detail-service-#{id}"

  defp path(_), do: nil
end
