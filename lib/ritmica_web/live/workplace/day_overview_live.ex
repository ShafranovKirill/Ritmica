defmodule RitmicaWeb.DayOverviewLive do
  @moduledoc false
  import RitmicaWeb.DayOverviewNavigation
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.WorkplaceScope, only: [id_param: 1]

  alias Ritmica.{Organizations, Scheduling, Waitlist}
  alias Ritmica.Organizations.BranchTime, as: Calendar
  alias RitmicaWeb.{GroupNavigation, OperationsNavigation}

  require Logger

  @preview_size 6

  @impl true
  def mount(_, _, socket),
    do:
      {:ok,
       assign(socket,
         scope: nil,
         blocks: %{},
         tick: nil,
         widgets: nil,
         journal_org: nil,
         reconcile_at: nil
       )}

  @impl true
  def handle_params(params, _, socket),
    do: {:noreply, refresh_and_schedule(assign(socket, params: params, widgets: nil))}

  @impl true
  def handle_info(:workplace_access_changed, socket), do: {:noreply, refresh_and_schedule(socket)}

  def handle_info({:timeout, timer, :refresh_day}, %{assigns: %{tick: timer}} = socket),
    do:
      :telemetry.span([:ritmica, :timer], %{}, fn ->
        {{:noreply, refresh_and_schedule(socket, :clock)}, %{}}
      end)

  def handle_info({:timeout, _, :refresh_day}, socket), do: {:noreply, socket}

  def handle_info({:overview_widgets, org, branch, widgets}, socket) do
    a = socket.assigns

    if match?(%{org: %{id: ^org}, branch: %{id: ^branch}}, a.scope) do
      socket = assign(socket, widgets: widgets)

      if a.widgets && widgets -- a.widgets != [],
        do: {:noreply, refresh_and_schedule(socket, :change)},
        else: {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:journal_batch, org, _, _, changes}, socket) do
    a = socket.assigns

    if a.journal_org == org && is_map(a.scope) &&
         RitmicaWeb.JournalRelay.impact(changes, a.scope.branch, a.scope.day, 1, :all) != :none,
       do: {:noreply, refresh_and_schedule(socket, :change)},
       else: {:noreply, socket}
  end

  defp starts({:ok, %{upcoming: rows, pending: active}}) do
    [starts({:ok, rows}) | Enum.map(active, & &1.ends_at)]
    |> Enum.reject(&is_nil/1)
    |> Enum.min(DateTime, fn -> nil end)
  end

  defp starts({:ok, [row | _]}), do: row.starts_at
  defp starts(_), do: nil

  defp boundaries(blocks),
    do:
      [starts(blocks[:visits]), starts(blocks[:groups]), starts(blocks[:waitlist])]
      |> Enum.reject(&is_nil/1)

  defp due?(result, now) do
    at = starts(result)
    at && DateTime.compare(at, now) != :gt
  end

  defp timed_blocks(a, now, reason) do
    visits = due?(a.blocks[:visits], now) || a.blocks[:visits] == :error

    for {key, result} <- a.blocks, into: %{} do
      visible = !a.widgets || to_string(key) in a.widgets

      due =
        case key do
          :metrics -> visits || (a.widgets && "visits" not in a.widgets)
          :visits -> visits
          :groups -> due?(result, now)
          :waitlist -> true
        end

      if visible && (reason == :change || due),
        do: {key, load(key, a.actor, a.scope, now)},
        else: {key, result}
    end
  end

  defp refresh_and_schedule(socket, retry \\ nil) do
    if socket.assigns.tick, do: Process.cancel_timer(socket.assigns.tick)
    socket = refresh(socket, retry)

    org = if is_map(socket.assigns.scope), do: socket.assigns.scope.org.id

    socket =
      if connected?(socket),
        do:
          assign(socket,
            journal_org: RitmicaWeb.JournalRelay.switch(socket.assigns.journal_org, org)
          ),
        else: socket

    tick =
      if connected?(socket) && is_map(socket.assigns.scope) do
        %{day: day, branch: branch} = socket.assigns.scope
        {_, midnight} = Calendar.bounds(day, branch)
        now = DateTime.utc_now()

        delay =
          [midnight | boundaries(socket.assigns.blocks)]
          |> Enum.filter(&(DateTime.compare(&1, now) == :gt))
          |> Enum.map(&(DateTime.diff(&1, now, :millisecond) + 1))
          |> Enum.min(fn -> 1 end)
          |> min(60_000)
          |> max(1)

        :erlang.start_timer(delay, self(), :refresh_day)
      end

    assign(socket, :tick, tick)
  end

  @impl true
  def handle_event("retry-block", %{"block" => block}, socket),
    do: {:noreply, refresh_and_schedule(socket, block)}

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp refresh(socket, retry) do
    actor = socket.assigns.actor
    now = DateTime.utc_now()

    case scope(actor, socket.assigns.params, now) do
      {:ok, scope} ->
        a = socket.assigns

        cond do
          scope == a.scope && is_binary(retry) ->
            assign(socket, blocks: retry_block(a.blocks, retry, actor, scope, now))

          scope == a.scope && retry in [:clock, :change] &&
              DateTime.compare(now, a.reconcile_at) == :lt ->
            assign(socket, blocks: timed_blocks(a, now, retry))

          true ->
            blocks = Map.new(visible(scope.org), &{&1, load(&1, actor, scope, now)})

            assign(socket,
              scope: scope,
              blocks: blocks,
              reconcile_at: DateTime.add(now, 240 + :rand.uniform(120))
            )
        end

      {:error, _} ->
        assign(socket, scope: nil, blocks: %{})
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
    [:metrics, :visits, :groups, :waitlist]
    |> Enum.filter(fn
      key when key in [:metrics, :visits] -> true
      :groups -> GroupNavigation.enabled?(org)
      :waitlist -> OperationsNavigation.waitlist_available?(org)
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

  defp read(key, actor, scope, now) when key in [:metrics, :visits],
    do: Ritmica.Scheduling.branch_day(actor, scope.org.id, scope.branch.id, key, now)

  defp read(:groups, actor, scope, now) do
    with {:ok, groups} <-
           Ritmica.Scheduling.upcoming_groups(
             actor,
             scope.org.id,
             scope.branch.id,
             scope.day,
             now
           ) do
      {:ok, Enum.take(groups, @preview_size)}
    end
  end

  defp read(:waitlist, actor, scope, _) do
    with {:ok, entries} <- Waitlist.overview(actor, scope.org.id, scope.branch.id, scope.day) do
      collect_slots(entries, & &1.service_id, actor, scope, &match_entries/2)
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
      Map.take(slot, [:starts_at, :performer_name, :performer_id])
      |> Map.merge(Map.take(entry, [:id, :customer, :service, :service_id]))
    end
  end
end
