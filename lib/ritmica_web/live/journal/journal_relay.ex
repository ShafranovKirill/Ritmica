defmodule RitmicaWeb.JournalRelay do
  @moduledoc "One transactional notification listener per node. The first signal sets a fixed deadline."
  use GenServer
  alias Ritmica.Organizations.BranchTime

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  def init(_) do
    :ok = Oban.Notifier.listen(:journal_schedule)
    {:ok, %{pending: %{}, versions: %{}}}
  end

  def switch(previous, org) do
    if previous != org do
      if previous, do: Phoenix.PubSub.unsubscribe(Ritmica.PubSub, topic(previous))
      if org, do: Phoenix.PubSub.subscribe(Ritmica.PubSub, topic(org))
    end

    org
  end

  defp topic(org), do: "journal:#{org}"

  def handle_info({:notification, :journal_schedule, %{"org" => org} = scope}, state) do
    if !Map.has_key?(state.pending, org), do: Process.send_after(self(), {:flush, org}, 60)

    pending =
      Map.update(state.pending, org, [scope], fn
        :all -> :all
        list when length(list) >= 128 -> :all
        list -> [scope | list]
      end)

    {:noreply, %{state | pending: pending}}
  end

  def handle_info({:flush, org}, state) do
    {changes, pending} = Map.pop(state.pending, org)
    previous = state.versions[org]
    version = make_ref()

    Phoenix.PubSub.local_broadcast(
      Ritmica.PubSub,
      topic(org),
      {:journal_batch, org, previous, version, changes}
    )

    {:noreply, %{pending: pending, versions: Map.put(state.versions, org, version)}}
  end

  def impact(:all, _, _, _, _), do: :full

  def impact(changes, branch, first, days, people) do
    {left, _} = BranchTime.bounds(first, branch)
    {_, right} = BranchTime.bounds(Date.add(first, days - 1), branch)
    lo = DateTime.to_unix(left, :microsecond)
    hi = DateTime.to_unix(right, :microsecond)

    Enum.reduce_while(changes, :none, fn
      %{"kind" => kind, "areas" => areas}, acc when kind in ["occupancy", "status"] ->
        hit =
          Enum.any?(areas, fn [id, person, start, finish] ->
            start < hi and finish > lo and
              (id in [nil, branch.id] or
                 (kind == "occupancy" and (people == :all or MapSet.member?(people, person))))
          end)

        {:cont, if(hit, do: :occupancy, else: acc)}

      scope, acc ->
        if scope["branch"] in [nil, branch.id], do: {:halt, :full}, else: {:cont, acc}
    end)
  end
end
