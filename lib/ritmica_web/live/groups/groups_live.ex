defmodule RitmicaWeb.GroupsLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [id: 1]
  import __MODULE__.Workspace, only: [refresh: 1, parse_day: 1]

  alias __MODULE__.{SeriesDates, SessionCard, TrainerReplacement, WeeklyList}

  @journal_params RitmicaWeb.JournalPaths.filter_keys()

  def enabled?(%{enabled_blocks: blocks} = org),
    do: :group_classes in blocks and Ritmica.Permissions.available?(org, :groups)

  def enabled?(_), do: false

  def manager?(%{role: role}), do: role in [:owner, :admin]
  def manager?(_), do: false

  def path(org, branch, params \\ %{}) do
    base = "/admin/organizations/#{org}/branches/#{branch}/groups"
    if map_size(params) == 0, do: base, else: base <> "?" <> URI.encode_query(params)
  end

  def windows_path(data) do
    params = %{"mode" => "windows", "window" => "1", "kind" => "group", "day" => data.day}

    params =
      case data do
        %{page: :series, details: %{series: s}} ->
          Map.merge(params, %{
            "group_service" => to_string(s.service_id),
            "group_series" => to_string(s.id)
          })

        _ ->
          params
      end

    RitmicaWeb.JournalPaths.journal_path(data.org.id, data.branch.id, params)
  end

  def session_path(org, branch, session, params \\ %{}),
    do: path(org, branch, Map.put(params, "session", session))

  def from_journal(org, branch, session, params),
    do:
      session_path(
        org,
        branch,
        session,
        Map.put(Map.take(params, @journal_params), "from", "journal")
      )

  def journal_path(data, params) do
    "/admin/organizations/#{data.org.id}/branches/#{data.branch.id}/journal?" <>
      URI.encode_query(Map.take(params, @journal_params))
  end

  defp session_return(data, %{"from" => "day-overview"}) do
    RitmicaWeb.DayOverviewLive.path(data.org.id, data.branch.id)
  end

  defp session_return(data, params) do
    if params["from"] == "journal" or not manager?(data.org), do: journal_path(data, params)
  end

  attr(:sheet, :boolean, required: true)
  attr(:session, :boolean, default: false)
  attr(:focus, :string, default: nil)
  slot(:inner_block, required: true)

  defp group_frame(assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.dialog :if={@sheet} id="group-sheet" class={["work-sheet", @session && "group-session-modal"]} open phx-hook="GroupSheet"
      phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}
      data-return-focus={@focus} aria-labelledby="group-title">
      <div class="work-sheet-body admin-stack">{render_slot(@inner_block)}</div>
    </RitmicaWeb.WorkplaceControls.dialog>
    <div :if={!@sheet} class="admin-stack">{render_slot(@inner_block)}</div>
    """
  end

  defp focus_after_close(%{page: :create}), do: "group-create"

  defp focus_after_close(%{page: :session, details: details}),
    do: "group-session-#{details.session.id}"

  defp focus_after_close(_), do: nil

  @impl true
  def mount(_, session, socket) do
    peer = if connected?(socket), do: get_connect_info(socket, :peer_data)

    {:ok,
     assign(socket,
       browser: session["workplace_browser"],
       ip: peer && peer.address,
       data: nil,
       params: %{},
       notice: nil,
       next_notice: nil,
       revision: 0
     )}
  end

  @impl true
  def handle_params(params, _, socket) do
    socket =
      socket
      |> assign(
        params: params,
        notice: socket.assigns.next_notice,
        next_notice: nil,
        revision: socket.assigns.revision + 1
      )
      |> refresh()

    case socket.assigns.data do
      %{page: :create} = data ->
        if RitmicaWeb.JournalPaths.windows_enabled?(),
          do: {:noreply, push_navigate(socket, to: windows_path(data), replace: true)},
          else: {:noreply, socket}

      _ ->
        {:noreply, socket}
    end
  end

  @impl true
  def handle_info(:workplace_access_changed, socket) do
    {:noreply, socket |> update(:revision, &(&1 + 1)) |> refresh()}
  end

  def handle_info(
        {:group_dates_saved, revision, series, notice},
        %{assigns: %{data: data, revision: revision}} = socket
      )
      when not is_nil(data) do
    {:noreply,
     socket
     |> assign(next_notice: notice)
     |> push_patch(
       to: path(data.org.id, data.branch.id, %{"series" => series, "day" => data.day}),
       replace: true
     )}
  end

  def handle_info({:group_dates_saved, _, _, _}, socket), do: {:noreply, socket}

  def handle_info(
        {:group_trainer_replaced, revision},
        %{assigns: %{revision: revision}} = socket
      ),
      do: {:noreply, refresh(socket)}

  def handle_info({:group_trainer_replaced, _}, socket), do: {:noreply, socket}

  @impl true
  def handle_event(event, params, socket) do
    socket = refresh(socket)

    if socket.assigns.data,
      do: {:noreply, command(event, params, socket)},
      else: {:noreply, socket}
  rescue
    DBConnection.ConnectionError ->
      {:noreply,
       assign(socket, notice: gettext("Связь с сервером прервалась. Повторите действие."))}
  end

  defp command("period", params, %{assigns: %{data: %{page: :list} = data}} = socket) do
    branch = Enum.find(data.branches, &(&1.id == id(params["branch"]))) || data.branch

    push_patch(socket,
      to: path(data.org.id, branch.id, %{"day" => parse_day(params["day"]) || data.day})
    )
  end

  defp command(_, _, socket), do: socket
end
