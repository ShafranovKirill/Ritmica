defmodule RitmicaWeb.WaitlistPanel do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1, options: 1]
  import RitmicaWeb.OperationsLive.DeliveryRegistry, only: [state: 1]
  alias Ritmica.Waitlist
  alias RitmicaWeb.{AdminFields, JournalPaths, OperationsLive}
  alias RitmicaWeb.OperationsLive.Availability

  @impl true
  def mount(socket) do
    {:ok,
     assign(socket,
       purpose: "staff",
       journal: nil,
       notice: nil,
       draft: %{},
       errors: %{},
       form_key: Ecto.UUID.generate()
     )}
  end

  @impl true
  def update(assigns, socket), do: {:ok, socket |> assign(assigns) |> refresh()}

  defp refresh(socket) do
    %{org: org, branch: branch, actor: actor, params: params} = socket.assigns
    scope = %{org: org, branch: branch, section: :waitlist}

    case OperationsLive.waitlist_data(actor, scope, params) do
      {:ok, details} ->
        assign(socket, data: Map.merge(scope, details))

      {:error, reason} ->
        assign(socket, data: nil, notice: OperationsLive.message(reason))
    end
  end

  @impl true
  def handle_event(event, params, socket) do
    if RitmicaWeb.WorkplaceScope.authenticated?(socket),
      do: {:noreply, command(event, params, socket)},
      else: {:noreply, redirect(socket, to: "/admin/sign-in")}
  end

  defp command("retry", _, socket), do: refresh(socket)
  defp command(_, _, %{assigns: %{data: nil}} = socket), do: refresh(socket)

  defp command("search", %{"query" => term}, socket)
       when is_binary(term) and byte_size(term) <= 640 do
    if String.valid?(term) and not String.contains?(term, <<0>>) do
      params = Map.put(socket.assigns.params, "q", String.trim(term))
      push_patch(socket, to: panel_path(socket.assigns, params), replace: true)
    else
      socket
    end
  end

  defp command("add-entry", params, socket) do
    %{actor: actor, org: org, branch: branch} = socket.assigns
    attrs = Map.take(params, ~w(customer_id service_id performer_id from_date to_date))

    case Waitlist.add(actor, org.id, Map.put(attrs, "branch_id", branch.id), params["key"]) do
      {:ok, _} ->
        socket
        |> assign(
          draft: %{},
          errors: %{},
          form_key: Ecto.UUID.generate(),
          notice: gettext("Запрос добавлен.")
        )
        |> push_event("admin:saved", %{id: "wait-entry-form", reset: true})
        |> refresh()

      {:error, reason} = error ->
        socket
        |> assign(
          draft: attrs,
          errors: AdminFields.errors(error),
          notice: OperationsLive.message(reason)
        )
        |> push_event("admin:invalid", %{id: "wait-entry-form"})
    end
  end

  defp command("close-entry", _, %{assigns: %{data: %{entry: %{id: entry}}}} = socket) do
    %{org: org, actor: actor, params: params} = socket.assigns

    case Waitlist.close(actor, org.id, entry) do
      {:ok, _} ->
        socket
        |> assign(notice: gettext("Запрос закрыт."))
        |> push_patch(to: panel_path(socket.assigns, Map.drop(params, ["entry", "day"])))

      _ ->
        assign(socket, notice: gettext("Не удалось закрыть запрос."))
    end
  end

  defp command(_, _, socket), do: socket

  defp panel_path(%{journal: nil, org: org, branch: branch}, params),
    do:
      OperationsLive.path(org.id, :waitlist, branch.id, Map.take(params, ~w(entry day q journal)))

  defp panel_path(%{journal: journal, org: org, branch: branch}, params) do
    JournalPaths.journal_path(
      org.id,
      branch.id,
      Map.merge(journal, %{
        "waitlist" => "1",
        "wait_entry" => params["entry"],
        "wait_q" => params["q"]
      })
    )
  end

  defp today(branch), do: Ritmica.Scheduling.Calendar.local_date(DateTime.utc_now(), branch)

  defp customer_options(rows) do
    Enum.map(rows, fn client ->
      label = if client.phone, do: client.name <> " " <> client.phone, else: client.name
      {label, client.id}
    end)
  end
end
