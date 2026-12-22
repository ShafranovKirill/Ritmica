defmodule RitmicaWeb.WorkplaceLive.JournalData do
  @moduledoc false
  import Phoenix.LiveView, only: [connected?: 1]
  import RitmicaWeb.WorkplaceLive.JournalFilters
  import RitmicaWeb.JournalComponents
  import Phoenix.Component
  import RitmicaWeb.WorkplaceScope
  import RitmicaWeb.WorkplaceLive.JournalDay
  alias Ritmica.Organizations
  alias Ritmica.Scheduling.JournalSync
  alias RitmicaWeb.{GrowthNavigation, GroupNavigation, JournalPaths, OperationsNavigation}

  def load(socket, :journal, %{"org" => raw_org, "branch" => raw_branch} = params) do
    with {:ok, org, branches} <- journal_context(socket, raw_org),
         {:ok, selected} <- branch_in(branches, raw_branch),
         {:ok, branch} <- Organizations.get_branch(socket.assigns.actor, org.id, selected.id) do
      socket
      |> load_journal(org, branches, branch, params)
      |> clear_visit()
      |> assign(
        session_drawer:
          RitmicaWeb.ScheduleDrawer.session(socket.assigns.actor, org, branch, params)
      )
      |> assign(
        visit_drawer: RitmicaWeb.ScheduleDrawer.visit(socket.assigns.actor, org, branch, params)
      )
      |> assign(new_booking: new_booking(org, params, socket.assigns.actor, branch))
    else
      {:error, :staff_profile_required} ->
        socket |> clear_context() |> assign(error: :staff_profile_required)

      _ ->
        unavailable(socket)
    end
  end

  def load(socket, :visit, %{"org" => raw_org, "id" => raw_id} = params) do
    actor = socket.assigns.actor

    with {:ok, org, branches} <- journal_context(socket, raw_org),
         {:ok, id} <- id_param(raw_id),
         {:ok, visit} <- Ritmica.Bookings.visit(actor, org.id, id),
         {:ok, branch} <- Organizations.get_branch(actor, org.id, visit.branch_id),
         {:ok, history} <- history(params, actor, org.id, id) do
      params = Map.put_new(params, "day", Date.to_iso8601(DateTime.to_date(visit.starts_at)))

      socket
      |> load_journal(org, branches, branch, params)
      |> assign(new_booking: nil, session_drawer: nil, visit_drawer: nil)
      |> assign_visit(visit, history, params)
      |> assign_client_link(actor, org.id, visit.customer.id, params)
      |> assign(
        group_return: group_return(org, branch, visit, params),
        conversion_return: conversion_return(org, params)
      )
      |> subscribe_visit(JournalSync.visit_topic(org.id, id))
    else
      {:error, :staff_profile_required} ->
        socket |> clear_context() |> assign(error: :staff_profile_required)

      _ ->
        unavailable(socket)
    end
  end

  def journal_context(socket, raw_org) do
    case context(socket, raw_org) do
      {:ok, org, []} = result ->
        if Ritmica.Permissions.own_only?(org), do: {:error, :staff_profile_required}, else: result

      result ->
        result
    end
  end

  def branch_in(branches, raw_branch) do
    with {:ok, id} <- id_param(raw_branch),
         %{} = branch <- Enum.find(branches, &(&1.id == id)) do
      {:ok, branch}
    else
      _ -> {:error, :forbidden}
    end
  end

  def assign_visit(socket, visit, history, params) do
    tab = RitmicaWeb.TableLinks.tab(:booking, params["tab"])
    assign(socket, visit: visit, history: history, tab: tab)
  end

  def history(%{"tab" => "history"} = params, actor, org, id),
    do: Ritmica.Scheduling.booking_history(actor, org, id, {:page, params["history_page"]})

  def history(_, _, _, _), do: {:ok, []}

  def unavailable(socket), do: socket |> clear_context() |> assign(error: :access)

  def clear_context(socket) do
    socket
    |> clear_visit()
    |> assign(
      session_drawer: nil,
      visit_drawer: nil,
      organization: nil,
      branches: [],
      branch: nil,
      performers: [],
      services: [],
      journal_result: nil,
      rows: [],
      group_rows: [],
      reservation_rows: [],
      new_booking: nil,
      calendar_data: nil,
      feed_url: nil,
      feed_notice: nil
    )
  end

  def clear_visit(socket) do
    socket
    |> subscribe_visit(nil)
    |> assign(
      visit: nil,
      group_return: nil,
      conversion_return: nil,
      history: [],
      tab: "details"
    )
  end

  def subscribe_visit(socket, topic) do
    if connected?(socket) && socket.assigns.topic != topic do
      if socket.assigns.topic,
        do: Phoenix.PubSub.unsubscribe(Ritmica.PubSub, socket.assigns.topic)

      if topic, do: Phoenix.PubSub.subscribe(Ritmica.PubSub, topic)
    end

    assign(socket, topic: topic)
  end

  defp conversion_return(org, %{"from_conversion" => "1"} = params) do
    if GrowthNavigation.advertising_sections(org) != [] do
      filters =
        Map.take(params, ~w(connection from to sort before))
        |> maybe_param("page_ref", params["conversion_page_ref"])

      GrowthNavigation.path(
        org.id,
        :conversions,
        id_param_value(params["conversion_branch"]),
        filters
      )
    end
  end

  defp conversion_return(_, _), do: nil

  defp group_return(
         org,
         branch,
         %{session_id: id, starts_at: starts},
         %{"from_group" => origin} = params
       )
       when not is_nil(id) and origin in ["1", "journal", "day-overview"] do
    context =
      Map.put_new(Map.take(params, JournalPaths.filter_keys()), "day", DateTime.to_date(starts))

    case origin do
      "journal" ->
        GroupNavigation.from_journal(
          org.id,
          branch.id,
          id,
          context,
          if(params["from_personal"] == "1", do: :personal, else: :group)
        )

      "day-overview" ->
        GroupNavigation.session_path(org.id, branch.id, id, %{
          "day" => context["day"],
          "from" => origin
        })

      "1" ->
        personal? = params["from_personal"] == "1"
        keys = if personal?, do: ["day", "series_dialog"], else: ["day"]

        GroupNavigation.session_path(
          org.id,
          branch.id,
          id,
          params |> Map.merge(context) |> Map.take(keys),
          if(personal?, do: :personal, else: :group)
        )
    end
  end

  defp group_return(_, _, _, _), do: nil

  def assign_client_link(socket, actor, org, customer_id, params) do
    case Ritmica.Customers.get(actor, org, customer_id) do
      {:ok, customer} ->
        client_path =
          OperationsNavigation.path(org, :clients, customer.branch_id, %{
            "client" => customer_id,
            "standalone" => "1"
          })

        return_path =
          if id_param(params["from_client"]) == {:ok, customer_id} do
            OperationsNavigation.path(
              org,
              :clients,
              customer.branch_id,
              RitmicaWeb.OperationsLive.CustomerCard.return_params(params, customer_id)
            )
          end

        assign(socket,
          client_path: client_path,
          client_branch: customer.branch_id,
          client_return: return_path
        )

      _ ->
        assign(socket, client_path: nil, client_branch: nil, client_return: nil)
    end
  end

  def new_booking(%{role: role} = org, %{"new" => "1", "reservation" => raw_id}, actor, branch)
      when role in [:owner, :admin] do
    with {:ok, id} <- id_param(raw_id),
         {:ok, row} <- Ritmica.Bookings.reservation(actor, org.id, branch.id, id) do
      %{
        "reservation_id" => row.id,
        "space_id" => row.space_id && to_string(row.space_id),
        "local" => local(row.starts_at, branch.time_zone, "%Y-%m-%dT%H:%M"),
        "performer" => to_string(row.performer_id),
        "service" => to_string(row.service_id),
        "duration" => to_string(DateTime.diff(row.ends_at, row.starts_at, :minute)),
        "buffer" => to_string(row.buffer_after_minutes)
      }
    else
      _ -> nil
    end
  end

  def new_booking(%{role: role} = org, %{"new" => "1", "personal_window" => raw}, actor, branch)
      when role in [:owner, :admin] do
    with true <- Ritmica.Permissions.available?(org, :book),
         {:ok, id} <- id_param(raw),
         {:ok,
          %{
            remaining: 1,
            can_book?: true,
            closing?: false,
            session: %{cancelled_at: nil, attendance_closed_at: nil} = row
          }} <-
           Ritmica.Scheduling.session(actor, org.id, branch.id, id, :personal) do
      %{
        "space_id" => row.space_id && to_string(row.space_id),
        "room" => row.room,
        "local" => local(row.starts_at, branch.time_zone, "%Y-%m-%dT%H:%M"),
        "performer" => to_string(row.performer_id),
        "service" => to_string(row.service_id),
        "duration" => to_string(DateTime.diff(row.ends_at, row.starts_at, :minute)),
        "buffer" => to_string(row.buffer_after_minutes)
      }
    else
      _ -> nil
    end
  end

  def new_booking(org, %{"new" => "1"} = params, _, _) do
    action = if params["kind"] == "break", do: :edit_schedule, else: :book

    if Ritmica.Permissions.available?(org, action) do
      %{
        "local" => params["starts"],
        "performer" => params["staff_id"],
        "space_id" => params["space_id"],
        "kind" => params["kind"]
      }
    end
  end

  def new_booking(_, _, _, _), do: nil
end
