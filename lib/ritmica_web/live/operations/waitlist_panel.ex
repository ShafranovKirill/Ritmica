defmodule RitmicaWeb.WaitlistPanel do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1, options: 1]
  import RitmicaWeb.OperationsLive.DeliveryRegistry, only: [state: 1]
  alias Ritmica.{Permissions, Waitlist}
  alias RitmicaWeb.{AdminFields, CustomerPicker, JournalPaths, OperationsNavigation}
  alias RitmicaWeb.OperationsLive.Availability

  @impl true
  def mount(socket),
    do: {:ok, assign(socket, purpose: "staff", journal: nil, notice: nil) |> reset_form()}

  defp reset_form(socket) do
    assign(socket,
      form_error: nil,
      draft: %{},
      errors: %{},
      matches: nil,
      query: "",
      selected_customer: nil,
      new_customer: nil,
      customer_errors: %{},
      customer_search_error: nil,
      form_key: Ecto.UUID.generate()
    )
  end

  @impl true
  def update(assigns, socket) do
    opening = assigns[:params]["entry"] == "new" && socket.assigns[:params]["entry"] != "new"
    socket = if opening, do: socket |> reset_form() |> assign(notice: nil), else: socket
    {:ok, socket |> assign(assigns) |> refresh()}
  end

  defp request_day(journal, branch) do
    today = today(branch)

    case journal && Date.from_iso8601(journal["day"] || "") do
      {:ok, day} -> Enum.max([today, day], Date)
      _ -> today
    end
  end

  defp period(day, day), do: Calendar.strftime(day, "%d.%m.%Y")

  defp period(first, last) do
    format = if first.year == last.year, do: "%d.%m", else: "%d.%m.%Y"
    Calendar.strftime(first, format) <> " – " <> Calendar.strftime(last, "%d.%m.%Y")
  end

  defp refresh(socket) do
    %{org: org, branch: branch, actor: actor, params: params} = socket.assigns
    scope = %{org: org, branch: branch, section: :waitlist}

    case RitmicaWeb.WaitlistData.load(actor, scope, params) do
      {:ok, details} ->
        assign(socket, data: Map.merge(scope, details))

      {:error, reason} ->
        assign(socket, data: nil, notice: RitmicaWeb.OperationMessages.message(reason))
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

    draft =
      if params["_target"] == ["from_date"] && draft["to_date"] < draft["from_date"] do
        Map.put(draft, "to_date", draft["from_date"])
      else
        draft
      end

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

  defp command("customer-create", _, %{assigns: %{matches: matches} = a} = socket)
       when is_list(matches) do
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
        |> assign(notice: gettext("Запрос добавлен."))
        |> push_event("editor:saved", %{id: "wait-entry-form", reset: true})
        |> push_patch(
          to: panel_path(socket.assigns, Map.delete(socket.assigns.params, "entry")),
          replace: true
        )

      {:error, {:customer_fields, errors}} ->
        assign(socket, draft: attrs, customer_errors: errors)

      {:error, reason} = error ->
        socket
        |> assign(
          draft: attrs,
          errors: AdminFields.errors(error),
          form_error: RitmicaWeb.OperationMessages.message(reason)
        )
        |> push_event("editor:invalid", %{id: "wait-entry-form"})
    end
  end

  defp command("close-entry", _, %{assigns: %{data: %{entry: %{id: entry}}}} = socket) do
    %{org: org, actor: actor, params: params} = socket.assigns

    case Waitlist.close(actor, org.id, entry) do
      {:ok, _} ->
        socket
        |> assign(notice: gettext("Клиент убран из листа ожидания."))
        |> push_patch(to: panel_path(socket.assigns, Map.drop(params, ["entry", "day"])))

      _ ->
        assign(socket, notice: gettext("Не удалось убрать клиента из листа ожидания."))
    end
  end

  defp command(_, _, socket), do: socket

  defp panel_path(%{journal: nil, org: org, branch: branch}, params),
    do:
      OperationsNavigation.path(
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

  defp today(branch), do: Ritmica.Organizations.BranchTime.local_date(DateTime.utc_now(), branch)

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

  defp add_entry(a, attrs, key) do
    input =
      cond do
        match?(%{candidate: _}, a.selected_customer) -> {:selected, a.selected_customer}
        is_nil(a.new_customer) -> {:existing, attrs["customer_id"]}
        can_create_customer?(a.org) -> CustomerPicker.new_input(a.new_customer)
        true -> :forbidden
      end

    Waitlist.add_entry(a.actor, a.org.id, a.branch.id, input, attrs, key)
    |> CustomerPicker.result()
  end
end
