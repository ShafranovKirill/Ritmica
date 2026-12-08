defmodule RitmicaWeb.DayOverviewLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.WorkplaceScope, only: [authenticated?: 1, id_param: 1]

  alias Ritmica.{Organizations, Scheduling, Waitlist}
  alias Ritmica.Scheduling.{BranchDay, Calendar, Groups}
  alias RitmicaWeb.{GroupsLive, OperationsLive}

  require Logger

  @preview_size 6

  def available?(%{role: role}), do: role in [:owner, :admin]
  def available?(_), do: false

  def path(org, branch), do: "/admin/organizations/#{org}/branches/#{branch}/day-overview"

  @impl true
  def mount(_, _, socket), do: {:ok, assign(socket, scope: nil, blocks: %{}, tick: nil)}

  @impl true
  def handle_params(params, _, socket),
    do: {:noreply, refresh_and_schedule(assign(socket, params: params))}

  @impl true
  def handle_info(:workplace_access_changed, socket), do: {:noreply, refresh_and_schedule(socket)}

  def handle_info({:timeout, timer, :refresh_day}, %{assigns: %{tick: timer}} = socket),
    do: {:noreply, refresh_and_schedule(socket)}

  def handle_info({:timeout, _, :refresh_day}, socket), do: {:noreply, socket}

  defp refresh_and_schedule(socket, retry \\ nil) do
    if socket.assigns.tick, do: Process.cancel_timer(socket.assigns.tick)
    socket = refresh(socket, retry)

    tick =
      if connected?(socket) && is_map(socket.assigns.scope) do
        %{day: day, branch: branch} = socket.assigns.scope
        {_, midnight} = Calendar.bounds(day, branch)
        delay = DateTime.diff(midnight, DateTime.utc_now(), :millisecond) |> min(60_000) |> max(1)
        :erlang.start_timer(delay, self(), :refresh_day)
      end

    assign(socket, :tick, tick)
  end

  @impl true
  def handle_event("retry-block", %{"block" => block}, socket),
    do: {:noreply, refresh_and_schedule(socket, block)}

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp refresh(socket, retry) do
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

    [:metrics, :visits, :groups, :waitlist]
    |> Enum.filter(fn
      key when key in [:metrics, :visits] -> true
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

  defp read(key, actor, scope, now) when key in [:metrics, :visits],
    do: BranchDay.read(actor, scope.org.id, scope.branch.id, key, now)

  defp read(:groups, actor, scope, now) do
    with {:ok, groups} <- Groups.upcoming(actor, scope.org.id, scope.branch.id, scope.day, now) do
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
