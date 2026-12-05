defmodule RitmicaWeb.DayOverviewLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.WorkplaceScope, only: [authenticated?: 1, id_param: 1]

  alias Ritmica.{Catalog, Notifications, Organizations, Scheduling, Waitlist}
  alias Ritmica.Scheduling.{Calendar, Groups}
  alias RitmicaWeb.{GroupsLive, OperationsLive}
  alias RitmicaWeb.OperationsLive.DeliveryRegistry

  require Logger

  @preview_size 6

  def available?(%{role: role}), do: role in [:owner, :admin]
  def available?(_), do: false

  def path(org, branch), do: "/admin/organizations/#{org}/branches/#{branch}/day-overview"

  @impl true
  def mount(_, _, socket), do: {:ok, assign(socket, scope: nil, blocks: %{})}

  @impl true
  def handle_params(params, _, socket), do: {:noreply, refresh(assign(socket, params: params))}

  @impl true
  def handle_info(:workplace_access_changed, socket), do: {:noreply, refresh(socket)}

  @impl true
  def handle_event("retry-block", %{"block" => block}, socket),
    do: {:noreply, refresh(socket, block)}

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp refresh(socket, retry \\ nil) do
    if authenticated?(socket) do
      actor = socket.assigns.actor
      now = DateTime.utc_now()

      case scope(actor, socket.assigns.params, now) do
        {:ok, scope} ->
          blocks =
            if retry && scope == socket.assigns.scope do
              retry_block(socket.assigns.blocks, retry, actor, scope, now)
            else
              Map.new(visible(scope.org), &{&1, load(&1, actor, scope, now)})
            end

          assign(socket, scope: scope, blocks: blocks)

        {:error, _} ->
          assign(socket, scope: nil, blocks: %{})
      end
    else
      redirect(socket, to: "/admin/sign-in")
    end
  rescue
    DBConnection.ConnectionError -> assign(socket, scope: :offline, blocks: %{})
  end

  defp retry_block(blocks, retry, actor, scope, now) do
    case Enum.find(blocks, fn {block, result} ->
           to_string(block) == retry and result == :error
         end) do
      {block, :error} -> Map.put(blocks, block, load(block, actor, scope, now))
      nil -> blocks
    end
  end

  defp scope(actor, params, now) do
    with {:ok, org_id} <- id_param(params["org"]),
         {:ok, branch_id} <- id_param(params["branch"]),
         {:ok, orgs} <- Organizations.list_for_account(actor),
         %{} = org <- Enum.find(orgs, &(&1.id == org_id && available?(&1))),
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         %{} = branch <- Enum.find(branches, &(&1.id == branch_id)) do
      {:ok,
       %{org: org, branch: branch, branches: branches, day: Calendar.local_date(now, branch)}}
    else
      _ -> {:error, :forbidden}
    end
  end

  defp visible(org) do
    sections = OperationsLive.sections(org)

    [:groups, :windows, :waitlist, :notifications]
    |> Enum.filter(fn
      :groups -> GroupsLive.enabled?(org)
      section -> Keyword.has_key?(sections, section)
    end)
  end

  defp load(block, actor, scope, now) do
    case read(block, actor, scope, now) do
      {:ok, _} = result -> result
      {:error, reason} when reason in [:forbidden, :block_disabled] -> nil
      {:error, reason} when is_atom(reason) -> block_error(block, reason)
      {:error, _} -> block_error(block, :unavailable)
    end
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] ->
      block_error(block, error.__struct__)
  end

  defp block_error(block, reason) do
    Logger.warning("Day overview block could not load", block: block, reason: reason)
    :error
  end

  defp read(:groups, actor, scope, now) do
    with {:ok, groups} <- Groups.upcoming(actor, scope.org.id, scope.branch.id, scope.day, now) do
      seats =
        Enum.filter(groups, fn group ->
          group.booked < group.capacity and not group.closing? and
            Calendar.in_booking_window?(group.starts_at, scope.branch, now)
        end)

      {:ok, %{upcoming: Enum.take(groups, @preview_size), seats: Enum.take(seats, @preview_size)}}
    end
  end

  defp read(:windows, actor, scope, _) do
    with {:ok, services} <- Catalog.branch_services(actor, scope.org.id, scope.branch.id) do
      collect_slots(services, & &1.id, actor, scope, fn _, slots -> Enum.take(slots, 1) end)
    end
  end

  defp read(:waitlist, actor, scope, _) do
    with {:ok, entries} <- Waitlist.overview(actor, scope.org.id, scope.branch.id, scope.day) do
      collect_slots(entries, & &1.service_id, actor, scope, &match_entries/2)
    end
  end

  defp read(:notifications, actor, %{org: org, branch: branch, day: day}, _) do
    {from, until} = Calendar.bounds(day, branch)
    filters = %{branch: branch.id, from: from, until: until, limit: @preview_size}

    with {:ok, deliveries} <- Notifications.delivery_overview(actor, org.id, filters),
         {:ok, invitations} <- Waitlist.sms_deliveries(actor, org.id, branch.id, filters) do
      rows =
        Enum.map(deliveries, &Map.put(&1, :source, "delivery")) ++
          Enum.map(invitations, &Map.merge(&1, %{source: "wait", event: :waitlist}))

      {:ok,
       rows
       |> Enum.sort_by(&{DateTime.to_unix(&1.date, :microsecond), &1.id}, :desc)
       |> Enum.take(@preview_size)}
    end
  end

  defp collect_slots(items, service_id, actor, scope, match_slots) do
    items
    |> Enum.group_by(service_id)
    |> Enum.reduce_while({:ok, []}, fn {service, matching}, {:ok, rows} ->
      case Scheduling.availability(actor, scope.org.id, scope.branch.id, service, scope.day) do
        {:ok, %{slots: slots}} -> {:cont, {:ok, match_slots.(matching, slots) ++ rows}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, rows} ->
        {:ok,
         rows
         |> Enum.sort_by(
           &{DateTime.to_unix(&1.starts_at, :microsecond), &1.service_id, Map.get(&1, :id)}
         )
         |> Enum.take(@preview_size)}

      error ->
        error
    end
  end

  defp match_entries(entries, slots) do
    by_performer =
      Enum.reduce(slots, %{}, &Map.put_new(&2, &1.performer_id, &1))

    for entry <- entries,
        slot =
          if(entry.performer_id, do: by_performer[entry.performer_id], else: List.first(slots)),
        slot do
      Map.take(slot, [:starts_at, :performer_name])
      |> Map.merge(Map.take(entry, [:id, :customer, :service, :service_id]))
    end
  end

  defp group_path(scope, group),
    do:
      GroupsLive.session_path(scope.org.id, scope.branch.id, group.id, %{
        "day" => scope.day,
        "from" => "day-overview"
      })

  defp operation_path(scope, section, params \\ %{}),
    do: OperationsLive.path(scope.org.id, section, scope.branch.id, params)

  defp local_time(time, branch),
    do: time |> DateTime.shift_zone!(branch.time_zone) |> Elixir.Calendar.strftime("%H:%M")

  defp group_rows({:ok, rows}, key), do: {:ok, Map.fetch!(rows, key)}
  defp group_rows(result, _), do: result

  attr(:id, :string, required: true)
  attr(:title, :string, required: true)
  attr(:block, :string, required: true)
  attr(:result, :any, required: true)
  attr(:empty, :string, required: true)
  slot(:action)
  slot(:rows, required: true)

  defp panel(assigns) do
    ~H"""
    <SaladUI.Card.card :if={@result} id={@id} class="work-card admin-card day-overview-panel" aria-labelledby={@id <> "-title"} role="region">
      <header>
        <h2 id={@id <> "-title"}>{@title}</h2>
        {render_slot(@action)}
      </header>
      <%= case @result do %>
        <% :error -> %>
          <div class="day-overview-error">
            <p role="alert">{gettext("Не удалось загрузить данные.")}</p>
            <SaladUI.Button.button type="button" class="work-button work-outline" phx-click="retry-block" phx-value-block={@block}>{gettext("Повторить")}</SaladUI.Button.button>
          </div>
        <% {:ok, []} -> %>
          <p class="work-hint">{@empty}</p>
        <% {:ok, rows} -> %>
          <ul class="day-overview-list">{render_slot(@rows, rows)}</ul>
      <% end %>
    </SaladUI.Card.card>
    """
  end
end
