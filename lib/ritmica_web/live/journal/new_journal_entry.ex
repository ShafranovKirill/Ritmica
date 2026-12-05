defmodule RitmicaWeb.NewJournalEntry do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent
  import RitmicaWeb.AdminFields, only: [booking_price: 2]
  import RitmicaWeb.JournalEntryFields
  alias Ritmica.{Bookings, Catalog, Customers, Scheduling, Workplace}

  @impl true
  def update(assigns, socket) do
    reset? =
      !Map.has_key?(socket.assigns, :context) || socket.assigns.initial != assigns.initial ||
        socket.assigns.context.branch.id != assigns.context.branch.id

    socket = assign(socket, assigns)
    mode = if assigns.initial["kind"] == "break", do: "break", else: "book"
    {:ok, if(reset?, do: reset(socket, mode), else: socket)}
  end

  @impl true
  def handle_event(event, params, socket) do
    context = socket.assigns.context

    case Workplace.authenticate(context.work_token, context.purpose) do
      {:ok, %{account_id: actor}} when actor == context.actor ->
        {:noreply, dispatch(event, params, socket)}

      _ ->
        send(self(), :workplace_access_changed)
        {:noreply, socket}
    end
  rescue
    DBConnection.ConnectionError ->
      {:noreply,
       assign(socket,
         error: gettext("Ответ сервера потерян. Повторите отправку с теми же данными.")
       )}
  end

  defp dispatch("action", %{"mode" => mode}, socket) when mode in ["book", "break"] do
    if mode == socket.assigns.mode, do: socket, else: reset(socket, mode)
  end

  defp dispatch("edit", %{"entry" => attrs}, socket) when is_map(attrs) do
    socket |> assign(form: attrs, error: nil) |> load_choices()
  end

  defp dispatch("save", %{"entry" => attrs, "key" => key, "operation" => mode}, socket)
       when mode in ["book", "break"] and is_map(attrs) and is_binary(key) do
    ctx = socket.assigns.context

    case execute(mode, attrs, ctx, key) do
      {:ok, id, _} ->
        message =
          if mode == "book",
            do: {:journal_created, id, attrs["day"]},
            else: {:journal_break_saved, attrs["day"]}

        send(self(), message)
        push_event(socket, "journal:entry-result", %{key: key})

      {:error, reason} ->
        socket
        |> assign(mode: mode, form: attrs, error: error_message(reason, ctx.branch))
        |> load_choices()
        |> push_event("journal:entry-result", %{key: key})
    end
  end

  defp dispatch(
         "create-customer",
         %{"customer" => attrs, "customer_key" => key},
         %{assigns: %{mode: "book", adding_customer: true, customer_key: key}} = socket
       )
       when is_map(attrs) do
    %{context: ctx, form: form} = socket.assigns
    attrs = Map.take(attrs, ["name", "phone"])

    attrs =
      case positive_id(form["performer"]) do
        {:ok, id} -> Map.put(attrs, "performer_id", id)
        _ -> attrs
      end

    case Customers.create(ctx.actor, ctx.organization.id, ctx.branch.id, attrs, key) do
      {:ok, customer} ->
        assign(socket,
          adding_customer: false,
          selected_customer: customer,
          form: Map.put(form, "customer", to_string(customer.id)),
          customer_error: nil
        )

      {:error, reason} ->
        assign(socket, customer_error: error_message(reason, ctx.branch))
    end
  end

  defp dispatch("new-customer", _, %{assigns: %{mode: "book"}} = socket),
    do:
      assign(socket,
        adding_customer: true,
        customer_error: nil,
        customer_key: Workplace.random_token()
      )

  defp dispatch("existing-customer", _, %{assigns: %{mode: "book"}} = socket),
    do: assign(socket, adding_customer: false, customer_error: nil)

  defp dispatch(_, _, socket), do: socket

  defp reset(socket, mode) do
    %{context: ctx, initial: initial} = socket.assigns
    {day, starts} = parse_local(initial["local"], ctx.day)

    form = %{
      "day" => Date.to_iso8601(day),
      "time" => Elixir.Calendar.strftime(starts, "%H:%M"),
      "end" => Elixir.Calendar.strftime(Time.add(starts, 30, :minute), "%H:%M"),
      "performer" => initial["performer"] || default_id(people(ctx))
    }

    socket
    |> assign(
      mode: mode,
      form: form,
      key: Workplace.random_token(),
      error: nil,
      slots: [],
      customers: [],
      selected_customer: nil,
      adding_customer: false,
      customer_key: nil,
      offerings: if(mode == "book", do: offerings(ctx), else: []),
      customer_error: nil,
      choice_error: nil
    )
    |> load_choices()
  end

  defp load_choices(%{assigns: %{mode: mode, context: ctx, form: form}} = socket)
       when mode == "book" do
    slots =
      with {:ok, day} <- date(form["day"]),
           {:ok, staff} <- positive_id(form["performer"]),
           {:ok, service} <- service_id(ctx, form),
           {:ok, %{slots: slots}} <- available_slots(ctx, day, staff, service) do
        slots
      else
        _ -> []
      end

    selected =
      Enum.find([socket.assigns.selected_customer | socket.assigns.customers], fn
        nil -> false
        client -> to_string(client.id) == form["customer"]
      end)

    customers = search_customers(ctx, form["query"] || "")

    case customers do
      {:ok, rows} ->
        assign(socket,
          slots: slots,
          customers: rows,
          selected_customer: selected,
          choice_error: nil
        )

      {:error, _} ->
        assign(socket,
          slots: slots,
          customers: [],
          choice_error: gettext("Не удалось загрузить клиентов.")
        )
    end
  end

  defp load_choices(socket), do: socket

  defp offerings(ctx) do
    case Catalog.list_offerings(ctx.actor, ctx.organization.id, ctx.branch.id) do
      {:ok, rows} -> rows
      _ -> []
    end
  end

  defp service_matches?(service, query) do
    String.contains?(String.downcase(service.name), String.downcase(String.trim(query || "")))
  end

  defp booking_services(assigns) do
    services = Map.new(assigns.context.services, &{&1.id, &1})
    staff = assigns.form["performer"]

    assigns.offerings
    |> Enum.filter(&(staff in [nil, ""] || to_string(&1.performer_id) == staff))
    |> Enum.uniq_by(& &1.service_id)
    |> Enum.flat_map(fn offer ->
      case services[offer.service_id] do
        nil -> []
        service -> [{service, offer}]
      end
    end)
    |> Enum.sort_by(fn {service, _} -> service.name end)
  end

  defp available_slots(ctx, day, staff, service),
    do:
      Scheduling.availability(ctx.actor, ctx.organization.id, ctx.branch.id, service, day, staff)

  defp search_customers(ctx, value) when is_binary(value) do
    phone? = contact_access?(ctx.organization) && Regex.match?(~r/^\+?[0-9][0-9 ().-]*$/u, value)
    criteria = if phone?, do: {:phone, value}, else: {:name, value}

    case Customers.search(ctx.actor, ctx.organization.id, ctx.branch.id, criteria) do
      {:ok, %{rows: rows}} -> {:ok, rows}
      {:error, :invalid_phone} -> {:ok, []}
      error -> error
    end
  end

  defp search_customers(_, _), do: {:error, :invalid_input}

  defp contact_access?(org), do: org.role == :owner || org.view_contacts

  defp execute("book", form, ctx, key) when ctx.organization.role != :performer do
    with {:ok, customer} <- positive_id(form["customer"]),
         {:ok, request} <- request(ctx, form) do
      booking_result(Bookings.book(ctx.actor, ctx.organization.id, key, customer, [request]))
    end
  end

  defp execute("break", form, ctx, key) when ctx.organization.role != :performer do
    with {:ok, day} <- date(form["day"]),
         {:ok, starts} <- time(form["time"]),
         {:ok, ends} <- time(form["end"]),
         {:ok, staff} <- positive_id(form["performer"]),
         {:ok, [_]} <-
           Scheduling.add_break(
             ctx.actor,
             ctx.organization.id,
             ctx.branch.id,
             staff,
             day,
             starts,
             ends,
             key
           ) do
      {:ok, nil, gettext("Перерыв добавлен. Интервал закрыт для записи.")}
    end
  end

  defp booking_result({:ok, [id]}), do: {:ok, id, nil}
  defp booking_result(error), do: error

  defp submit_label("break"), do: gettext("Добавить перерыв")
  defp submit_label("book"), do: gettext("Создать запись")
end
