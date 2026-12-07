defmodule RitmicaWeb.PayrollLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext

  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1]
  import RitmicaWeb.ReportWorkspace
  alias RitmicaWeb.{AdminFields, ReportWorkspace}
  alias RitmicaWeb.PayrollLive.Calculation

  alias Ritmica.{Catalog, Payroll}

  @impl true
  def mount(_, _, socket), do: {:ok, socket}

  @impl true
  def handle_params(params, _, socket) do
    params = Map.put(params, "section", to_string(socket.assigns.live_action))
    {:noreply, socket |> assign(params: params) |> reset() |> refresh(&load/3)}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket),
    do: {:noreply, socket |> reset() |> refresh(&load/3)}

  @impl true
  def handle_event(event, params, socket),
    do: {:noreply, ReportWorkspace.event(socket, event, params, &load/3, &command/4, &reset/1)}

  defp reset(socket) do
    assign(socket,
      draft: %{},
      calculation: %Calculation{},
      error: nil,
      errors: %{}
    )
  end

  defp load(actor, %{section: :payroll_rules, org: org} = context, _) do
    case Payroll.rules(actor, org.id) do
      {:ok, rules} -> {Map.put(context, :rules, rules), nil}
      {:error, reason} -> {nil, message(reason)}
    end
  end

  defp load(actor, context, params), do: ReportWorkspace.load(actor, context, params, &content/3)

  defp content(actor, %{section: :payroll_calculation} = data, _) do
    with {:ok, performers} <-
           Ritmica.Scheduling.Journal.performers(actor, data.org.id, data.branch.id, :history),
         {:ok, rules} <- Payroll.rules(actor, data.org.id) do
      {:ok, %{performers: performers, rules: rules}}
    end
  end

  defp content(actor, %{section: :payroll_history} = data, _) do
    %{org: org, branch: branch} = data

    with {:ok, start, stop} <- dates(data.filters),
         {:ok, statements} <- Payroll.history(actor, org.id, branch.id, start, stop),
         {:ok, performers} <- Catalog.list_performers(actor, org.id, include_dismissed: true) do
      {:ok, %{statements: statements, names: Map.new(performers, &{&1.id, &1.name})}}
    end
  end

  defp command("filters", params, socket, %{section: section} = context)
       when section in [:payroll_calculation, :payroll_history],
       do: filters(params, socket, context)

  defp command(event, params, socket, %{section: :payroll_calculation} = context) do
    context = Map.put(context, :filters, socket.assigns.data.filters)

    state =
      Calculation.event(socket.assigns.calculation, event, params, socket.assigns.actor, context)

    assign(socket, calculation: state)
  end

  defp command(
         "save-rule",
         params,
         %{assigns: %{params: %{"new" => "1"}}} = socket,
         %{section: :payroll_rules, org: org} = context
       ) do
    params = text_fields(params, ~w(name starts_on ends_on description))

    case Payroll.create_rule(socket.assigns.actor, org.id, params) do
      {:ok, _} ->
        push_patch(socket, to: target(context))

      {:error, %Ecto.Changeset{}} = error ->
        assign(socket, errors: AdminFields.errors(error), draft: params)

      {:error, reason} ->
        assign(socket, error: message(reason), draft: params)
    end
  end

  defp command(_, _, socket, _), do: socket

  defp performer_name(content, id),
    do: Map.get(content.names, id, gettext("Сотрудник №%{id}", id: id))
end
