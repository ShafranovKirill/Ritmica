defmodule RitmicaWeb.SpaceCalendar do
  @moduledoc false
  alias Ritmica.{Access, OrganizationStorage, Repo, Spaces}
  alias Ritmica.Scheduling.Calendar, as: Schedule
  alias Ritmica.Spaces.Availability

  def load(actor, org, branch, day, params, windows) do
    mode = !windows && params["grouping"] == "spaces" && org.role in [:owner, :admin]

    OrganizationStorage.for_account(actor, org.id, :journal, fn context, member ->
      with {:ok, _} <-
             Access.branch(member, branch.id, prefix: OrganizationStorage.prefix(context)) do
        Repo.with_organization(context, fn ->
          {left, right} = Schedule.bounds(day, branch)
          spaces = Spaces.settings(org.id, branch.id, availability: true, include_archived: true)

          ids =
            if is_binary(params["spaces"]) && !windows,
              do: String.split(params["spaces"], ","),
              else: []

          selected = for s <- spaces, to_string(s.id) in ids, do: s.id

          spans =
            if mode, do: Availability.reservations(org.id, [branch.id], left, right), else: []

          {:ok,
           %{
             spaces: spaces,
             selected: selected,
             mode: mode,
             mobile: params["mobile_space"],
             spans: spans,
             left: left,
             right: right
           }}
        end)
      end
    end)
  end

  def filter(rows, %{selected: []}), do: rows

  def filter(rows, %{selected: ids}) do
    Enum.filter(rows, fn
      %{booking: b} -> b.space && b.space.id in ids
      %{session: s} -> s.space_id in ids
      %{reservation: r} -> r.space_id in ids
    end)
  end

  def project(nil, _, _), do: nil

  def project(data, state, branch) do
    colors = Map.new(state.spaces, &{&1.id, &1.color})

    events =
      Enum.map(data.events, fn event ->
        props = event.extendedProps
        put_in(event, [:extendedProps, :spaceColor], colors[props.space_id])
      end)

    if state.mode do
      by_space(%{data | events: events}, state, branch)
    else
      Map.merge(data, %{events: events, spacesMode: false})
    end
  end

  defp by_space(data, state, branch) do
    events =
      Enum.map(data.events, fn e ->
        id = e.extendedProps.space_id || "none"
        %{e | resourceId: to_string(id), extendedProps: Map.put(e.extendedProps, :end, e.end)}
      end)

    used = MapSet.new(events, & &1.resourceId)

    spaces =
      for s <- state.spaces,
          state.selected == [] or s.id in state.selected,
          is_nil(s.archived_at) or to_string(s.id) in used,
          do: s

    resources =
      for s <- spaces do
        %{
          id: to_string(s.id),
          title: s.name,
          extendedProps: %{
            mode: s.mode,
            capacity: s.capacity,
            color: s.color,
            archived: !is_nil(s.archived_at)
          }
        }
      end

    resources =
      if "none" in used,
        do: resources ++ [%{id: "none", title: "Не указано", extendedProps: %{archived: true}}],
        else: resources

    mobile = Enum.find(resources, &(&1.id == state.mobile)) || List.first(resources)

    closures =
      for s <- spaces,
          c <- s.closures,
          DateTime.before?(c.starts_at, state.right),
          DateTime.after?(c.ends_at, state.left) do
        span(s.id, c.starts_at, c.ends_at, branch, %{
          label: Enum.join(["Закрыто" | List.wrap(c.reason)], " · ")
        })
      end

    rows = Enum.group_by(state.spans, & &1.space_id)

    loads =
      for s <- spaces, {a, b, n} <- segments(Map.get(rows, s.id, [])) do
        span(
          s.id,
          a,
          b,
          branch,
          if(s.mode == :shared,
            do: %{used: n, capacity: s.capacity},
            else: %{used: 1, capacity: 1}
          )
        )
      end

    Map.merge(data, %{
      events: events,
      spacesMode: true,
      resources: resources,
      mobileSpaceId: mobile && mobile.id,
      spaceClosures: closures,
      spaceLoads: loads,
      windows: [],
      workingWindows: [],
      breaks: [],
      manualWindows: []
    })
  end

  defp span(id, a, b, branch, props) do
    time = fn dt ->
      Calendar.strftime(DateTime.shift_zone!(dt, branch.time_zone), "%Y-%m-%dT%H:%M:%SZ")
    end

    Map.merge(props, %{resourceId: to_string(id), start: time.(a), end: time.(b)})
  end

  # Sum simultaneous changes before emitting the next half-open interval.
  def segments(rows) do
    rows
    |> Enum.flat_map(fn r -> [{r.left, r.seats}, {r.right, -r.seats}] end)
    |> Enum.group_by(fn {dt, _} -> DateTime.to_unix(dt, :microsecond) end)
    |> Enum.sort()
    |> Enum.map_reduce(0, fn {_, changes}, n ->
      next = Enum.reduce(changes, n, fn {_, delta}, acc -> acc + delta end)
      {{elem(hd(changes), 0), next}, next}
    end)
    |> elem(0)
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.flat_map(fn
      [{a, n}, {b, _}] when n > 0 -> [{a, b, n}]
      _ -> []
    end)
  end
end
