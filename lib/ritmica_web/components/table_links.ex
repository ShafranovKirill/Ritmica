defmodule RitmicaWeb.TableLinks do
  @moduledoc false
  use Phoenix.Component
  alias RitmicaWeb.{JournalPaths, NetworkWorkspace, OperationsNavigation}

  # Summary rows may belong to a branch outside the working assignment.
  def working?(%{working_branches: branches}, id), do: Enum.any?(branches, &(&1.id == id))
  def working?(_, _), do: true

  def journal?(org, id), do: working?(org, id) and Ritmica.Permissions.available?(org, :journal)

  attr(:kind, :atom, required: true)
  attr(:org, :map, required: true)
  attr(:branch, :integer, required: true)
  attr(:id, :any, default: nil)
  attr(:label, :string, required: true)
  attr(:params, :map, default: %{})
  attr(:patch, :string, default: nil)
  attr(:link_id, :string, default: nil)

  def entity(assigns) do
    kind = if assigns.kind == :staff, do: :performer, else: assigns.kind
    target = if kind == :branch, do: assigns.branch, else: assigns.id
    url = link(assigns.org, assigns.branch, kind, target, assigns.params)

    assigns =
      assign(assigns,
        path: url,
        staff?: kind == :performer and is_binary(url)
      )

    ~H"""
    <.link :if={@path} patch={@patch} navigate={unless @patch, do: @path} id={@link_id} replace={!!@patch} aria-haspopup={if @patch, do: "dialog"} class={["table-entity-link", @staff? && "staff-person-label"]}><.entity_label {assigns} /></.link><span :if={!@path} class={@staff? && "staff-person-label"}><.entity_label {assigns} /></span>
    """
  end

  defp entity_label(assigns) do
    ~H"""
    <RitmicaWeb.StaffAvatar.avatar :if={@staff?} name={@label} photo={RitmicaWeb.StaffAvatar.path(@org.id, @branch, @id)} />{@label}
    """
  end

  # Capabilities describe presentation only. The scoped loaders decide which are available.
  def types do
    %{
      customer: {"Клиент", ~w(visits notes products contacts loyalty), [:edit]},
      booking: {"Визит", ~w(details notes history), [:edit, :comment, :payment]},
      session: {"Занятие", ~w(details notes history), [:edit, :attendance, :cancel]},
      series:
        {"Расписание", ~w(dates notes history settings spaces add replace),
         [:edit, :add, :replace]},
      service: {"Услуга", ~w(info notes), [:edit, :copy]},
      branch: {"Локация", ~w(info notes), [:edit]},
      performer:
        {"Сотрудник", ~w(info notes personnel visits services schedule), [:edit, :dismiss]},
      pass: {"Абонемент", ~w(info notes history), []},
      certificate: {"Сертификат", ~w(info notes history), []}
    }
  end

  def tab(type, requested) do
    {_, tabs, _} = Map.fetch!(types(), type)
    if requested in tabs, do: requested, else: hd(tabs)
  end

  def link(org, branch, kind, id, params \\ %{}) do
    if is_integer(branch) and branch > 0 and is_integer(id) and id > 0 and
         working?(org, branch) and Map.has_key?(types(), kind) do
      route(org, branch, kind, id, params)
    end
  end

  defp route(org, b, :customer, id, p) do
    if Ritmica.Permissions.available?(org, :customers),
      do:
        OperationsNavigation.path(
          org.id,
          :clients,
          b,
          Map.merge(p, %{"client" => id, "standalone" => "1"})
        )
  end

  defp route(org, b, :booking, id, p) do
    if journal?(org, b), do: JournalPaths.visit_path(org.id, id, p)
  end

  defp route(org, b, type, id, p) when type in [:pass, :certificate] do
    if :passes_and_gift_cards in org.enabled_blocks and
         Ritmica.Permissions.available?(org, :finance) do
      RitmicaWeb.FinanceNavigation.path(
        org.id,
        if(type == :pass, do: :passes, else: :certificates),
        b,
        Map.put(p, "detail", id)
      )
    end
  end

  defp route(org, b, type, id, p) when type in [:session, :series] do
    kind = if p["record_kind"] == "personal", do: :personal, else: :group

    if RitmicaWeb.GroupNavigation.available?(org, kind) do
      params =
        if type == :session, do: %{"record" => id, "record_kind" => kind}, else: %{"series" => id}

      RitmicaWeb.GroupNavigation.path(
        org.id,
        b,
        Map.merge(Map.take(p, ~w(day series schedule_page)), params),
        kind
      )
    end
  end

  defp route(%{role: :owner} = org, b, :performer, id, p),
    do: NetworkWorkspace.path(org.id, "team/#{id}", b, Map.take(p, ["via"]))

  defp route(%{role: :admin} = org, b, :performer, id, p) do
    base = "/panel/companies/#{org.id}/locations/#{b}/staff/#{id}"
    if p["via"], do: base <> "?" <> URI.encode_query(Map.take(p, ["via"])), else: base
  end

  defp route(%{role: :owner} = org, b, :service, id, p),
    do:
      NetworkWorkspace.path(
        org.id,
        :services,
        b,
        %{"service_info" => id} |> Map.merge(Map.take(p, ["via"]))
      ) <> "#detail-service-#{id}"

  defp route(%{role: :owner} = org, b, :branch, b, _),
    do: NetworkWorkspace.path(org.id, :branches, b, %{"branch_info" => b})

  defp route(_, _, _, _, _), do: nil
end
