defmodule RitmicaWeb.NetworkWorkspace do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  alias RitmicaWeb.{JournalPaths, WorkplaceScope}

  def reports?(%{role: :owner, enabled_blocks: blocks}), do: :reports_and_payroll in blocks
  def reports?(_), do: false

  def loyalty?(%{role: :owner, enabled_blocks: blocks}), do: :passes_and_gift_cards in blocks
  def loyalty?(_), do: false

  def landing(org, branch),
    do: path(org.id, if(reports?(org), do: :overview, else: :branches), branch)

  def path(org, section, branch, params \\ %{}) do
    base = "/admin/organizations/#{org}/network/#{section}"
    query = if branch, do: Map.put(params, "branch", branch), else: params
    if query == %{}, do: base, else: base <> "?" <> Plug.Conn.Query.encode(query)
  end

  def source(branches, raw) do
    with {:ok, id} <- WorkplaceScope.id_param(raw) do
      Enum.find(branches, &(&1.id == id))
    else
      _ -> nil
    end
  end

  def return_context(%{id: id}, _), do: id
  def return_context(nil, %{"branch" => _}), do: "unavailable"
  def return_context(nil, _), do: nil

  attr(:org, :map, required: true)
  attr(:branch, :any, required: true)
  attr(:remember, :boolean, required: true)

  def return_link(assigns) do
    ~H"""
    <.link :if={@branch} navigate={JournalPaths.journal_path(@org.id, @branch.id, %{})} class="work-button work-outline">
      {gettext("В филиал · %{name}", name: @branch.name)}
    </.link>
    <.link :if={!@branch} navigate={"/admin/organizations/#{@org.id}"} class="work-button work-outline"
      data-workspace-return={if @remember, do: @org.id}
      data-picker-path={"/admin/organizations/#{@org.id}"}
      data-picker-label={gettext("Выбрать филиал")}
      data-return-label={gettext("В филиал · %{name}", name: "{branch}")}>
      {gettext("Выбрать филиал")}
    </.link>
    """
  end
end
