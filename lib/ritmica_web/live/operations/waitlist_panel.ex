defmodule RitmicaWeb.WaitlistPanel do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1, options: 1]
  import RitmicaWeb.OperationsLive.DeliveryRegistry, only: [state: 1]
  alias Ritmica.{Permissions, Repo, Waitlist}
  alias RitmicaWeb.{AdminFields, CustomerPicker, JournalPaths, OperationsLive}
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
       matches: nil,
       query: "",
       selected_customer: nil,
       new_customer: nil,
       customer_errors: %{},
       customer_search_error: nil,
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
      else: {:noreply, RitmicaWeb.WorkplaceAuth.expired(socket)}
  end

  defp command("retry", _, socket), do: refresh(socket)
  defp command(_, _, %{assigns: %{data: nil}} = socket), do: refresh(socket)

  defp command("wait-sort", %{"sort" => sort}, socket)
       when sort in ["", "customer", "service", "date"] do
    params = socket.assigns.params |> Map.delete("page") |> Map.put("sort", sort)
    push_patch(socket, to: panel_path(socket.assigns, params))
  end

  defp command("change-entry", params, socket) do
    draft = Map.merge(socket.assigns.draft, entry_attrs(params))
    socket = socket |> assign(draft: draft) |> update_customer_form(params)

    if params["_target"] == ["query"] do
      search_customer(socket, params["query"])
    else
      socket
    end
  end

  defp command("customer-select", %{"id" => raw}, socket) do
    a = socket.assigns

    case Enum.find(a.matches || [], &(&1.id == AdminFields.id(raw))) do
      nil ->
        socket

      customer ->
        assign(socket,
          selected_customer: customer,
          matches: nil,
          draft: Map.put(a.draft, "customer_id", to_string(customer.id)),
          errors: Map.delete(a.errors, "customer_id")
        )
    end
  end

  defp command("customer-create", _, %{assigns: %{matches: []} = a} = socket) do
    if can_create_customer?(a.org) && CustomerPicker.searchable?(a.query) do
      assign(socket,
        new_customer: CustomerPicker.prefill(a.query),
        matches: nil,
        customer_errors: %{},
        errors: Map.delete(a.errors, "customer_id")
      )
    else
      socket
    end
  end

  defp command("customer-reset", _, socket) do
    assign(socket,
      query: "",
      matches: nil,
      new_customer: nil,
      selected_customer: nil,
      draft: Map.delete(socket.assigns.draft, "customer_id"),
      customer_errors: %{},
      customer_search_error: nil
    )
  end

  defp command("add-entry", %{"key" => key} = params, socket) when is_binary(key) do
    socket = update_customer_form(socket, params)
    attrs = Map.merge(socket.assigns.draft, entry_attrs(params))

    case add_entry(socket.assigns, attrs, key) do
      {:ok, _} ->
        socket
        |> assign(
          draft: %{},
          errors: %{},
          query: "",
          matches: nil,
          new_customer: nil,
          selected_customer: nil,
          customer_errors: %{},
          customer_search_error: nil,
          form_key: Ecto.UUID.generate(),
          notice: gettext("Запрос добавлен.")
        )
        |> push_event("editor:saved", %{id: "wait-entry-form", reset: true})
        |> refresh()

      {:error, {:customer_fields, errors}} ->
        assign(socket, draft: attrs, customer_errors: errors)

      {:error, reason} = error ->
        socket
        |> assign(
          draft: attrs,
          errors: AdminFields.errors(error),
          notice: OperationsLive.message(reason)
        )
        |> push_event("editor:invalid", %{id: "wait-entry-form"})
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
      OperationsLive.path(
        org.id,
        :waitlist,
        branch.id,
        Map.take(params, ~w(entry day q journal sort page))
      )

  defp panel_path(%{journal: journal, org: org, branch: branch}, params) do
    JournalPaths.journal_path(
      org.id,
      branch.id,
      Map.merge(journal, %{
        "waitlist" => "1",
        "wait_entry" => params["entry"],
        "wait_q" => params["q"],
        "wait_sort" => params["sort"],
        "wait_page" => params["page"]
      })
    )
  end

  defp today(branch), do: Ritmica.Scheduling.Calendar.local_date(DateTime.utc_now(), branch)

  defp entry_attrs(params),
    do: Map.take(params, ~w(customer_id service_id performer_id from_date to_date))

  defp search_customer(socket, query) when is_binary(query) do
    a = socket.assigns

    if CustomerPicker.searchable?(query) && !a.new_customer && !a.selected_customer do
      case CustomerPicker.search(a.actor, a.org.id, a.branch.id, query) do
        {:ok, matches} ->
          assign(socket, query: query, matches: matches, customer_search_error: nil)

        {:error, _} ->
          assign(socket,
            query: query,
            matches: nil,
            customer_search_error: gettext("Поиск по этим данным недоступен.")
          )
      end
    else
      assign(socket, query: query, matches: nil, customer_search_error: nil)
    end
  end

  defp search_customer(socket, _), do: socket

  defp can_create_customer?(org), do: Permissions.available?(org, :create_customer)

  defp update_customer_form(%{assigns: %{new_customer: %{} = previous}} = socket, %{
         "client" => attrs
       })
       when is_map(attrs) do
    assign(socket,
      new_customer: CustomerPicker.normalize(Map.merge(previous, attrs)),
      customer_errors: %{}
    )
  end

  defp update_customer_form(socket, _), do: socket

  defp add_entry(
         %{actor: actor, org: org, branch: branch, selected_customer: %{candidate: _} = selected},
         attrs,
         key
       ) do
    Ritmica.Customers.with_selection(actor, org.id, branch.id, selected, fn id ->
      Waitlist.add(
        actor,
        org.id,
        Map.merge(attrs, %{"customer_id" => id, "branch_id" => branch.id}),
        key
      )
    end)
  end

  defp add_entry(%{actor: actor, org: org, branch: branch, new_customer: nil}, attrs, key),
    do: Waitlist.add(actor, org.id, Map.put(attrs, "branch_id", branch.id), key)

  defp add_entry(%{actor: actor, org: org, branch: branch, new_customer: draft}, attrs, key) do
    if can_create_customer?(org) do
      Repo.transaction(fn ->
        with {:ok, customer} <-
               CustomerPicker.create_customer(actor, org.id, branch.id, draft, key),
             attrs = Map.merge(attrs, %{"branch_id" => branch.id, "customer_id" => customer.id}),
             {:ok, entry} <- Waitlist.add(actor, org.id, attrs, key) do
          entry
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    else
      {:error, :forbidden}
    end
  end
end
