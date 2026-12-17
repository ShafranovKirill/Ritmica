defmodule RitmicaWeb.WorkScheduleEntry do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  alias Ritmica.{Access, Catalog, Permissions, Spaces, Workplace}
  alias Ritmica.Scheduling.{Calendar, Groups}
  alias RitmicaWeb.{AdminFields, CustomerPicker, GroupsLive, WorkplaceControls}

  @impl true
  def update(assigns, socket) do
    %{entry: entry, org: org, branch: branch, actor: actor} = assigns

    socket =
      socket
      |> assign(assigns)
      |> assign_new(:key, &Workplace.random_token/0)
      |> assign_new(:errors, fn -> %{} end)
      |> assign_new(:matches, fn -> nil end)
      |> assign_new(:selected_customer, fn -> nil end)
      |> assign_new(:new_customer, fn -> nil end)
      |> assign_new(:customer_errors, fn -> %{} end)
      |> assign_new(:offers, fn -> offers(actor, org.id, branch.id) end)
      |> assign_new(:spaces, fn ->
        case Spaces.list_spaces(actor, org.id, branch.id) do
          {:ok, spaces} -> spaces
          _ -> []
        end
      end)
      |> assign_new(:categories, fn ->
        case Catalog.branch_categories(actor, org.id, branch.id) do
          {:ok, categories} -> categories
          _ -> []
        end
      end)
      |> assign_new(:values, fn ->
        %{
          "performer" => to_string(entry.person.id),
          "service" => "",
          "service_query" => "",
          "space_id" => "",
          "start" => local_time(entry.start, branch),
          "end" => local_time(entry.finish, branch),
          "immediate" => "false",
          "query" => "",
          "payment" => "later",
          "public_booking_mode" => "hidden",
          "received" => "false"
        }
      end)

    {:ok,
     assign(socket,
       can_book?:
         GroupsLive.can_schedule?(org, :personal) &&
           Permissions.available?(org, :customers) && Permissions.available?(org, :book)
     )}
  end

  @impl true
  def handle_event("change", %{"entry" => attrs}, socket) do
    a = socket.assigns
    values = normalize(a, attrs)

    case authenticate(a) do
      {:ok, _} ->
        socket =
          socket
          |> assign(values: values, errors: %{}, customer_errors: %{})
          |> update_customer_form(attrs)
          |> search_customer()

        {:noreply, socket}

      {:error, reason} ->
        {:noreply,
         assign(socket, values: values, matches: nil, errors: %{form: error_message(reason)})}
    end
  end

  def handle_event("customer-select", %{"id" => raw}, socket) do
    a = socket.assigns

    with {:ok, _} <- authenticate(a),
         true <- a.can_book? && immediate?(a.values),
         %{} = customer <- Enum.find(a.matches || [], &(&1.id == AdminFields.id(raw))) do
      {:noreply, assign(socket, selected_customer: customer, matches: nil, errors: %{})}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("customer-create", _, %{assigns: %{matches: []} = a} = socket) do
    query = a.values["query"]

    if a.can_book? && immediate?(a.values) && can_create_customer?(a.org) &&
         CustomerPicker.searchable?(query) && match?({:ok, _}, authenticate(a)) do
      {:noreply,
       assign(socket, new_customer: CustomerPicker.prefill(query), matches: nil, errors: %{})}
    else
      {:noreply, socket}
    end
  end

  def handle_event("customer-reset", _, socket) do
    values = Map.merge(socket.assigns.values, %{"query" => "", "received" => "false"})

    {:noreply,
     assign(socket,
       values: values,
       selected_customer: nil,
       new_customer: nil,
       matches: nil,
       errors: %{},
       customer_errors: %{}
     )}
  end

  def handle_event("save", %{"entry" => attrs}, socket) do
    values = normalize(socket.assigns, attrs)

    socket =
      socket
      |> assign(values: values, errors: %{}, customer_errors: %{})
      |> update_customer_form(attrs)

    result =
      with {:ok, _} <- authenticate(socket.assigns),
           do: save(socket.assigns)

    case result do
      {:ok, _} ->
        send(self(), {:work_schedule_entry_saved, immediate?(socket.assigns.values)})
        {:noreply, push_event(socket, "editor:saved", %{id: "work-schedule-entry-form"})}

      {:error, {:customer_fields, errors}} ->
        {:noreply, assign(socket, customer_errors: errors)}

      {:error, {field, message}} when is_binary(message) ->
        {:noreply, assign(socket, errors: %{field => message})}

      {:error, reason} ->
        {:noreply, assign(socket, errors: %{form: error_message(reason)})}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp save(%{values: values} = a) do
    with %{service: service} = offer <- selected_offer(a.offers, values),
         {:ok, start, finish} <- times(a, values),
         {:ok, selection} <- customer_selection(a, values),
         {:ok, payment} <- payment(a, values, offer) do
      spec = %{
        performer_id: offer.performer_id,
        space_id: AdminFields.id(values["space_id"]),
        starts_at: start,
        ends_at: finish,
        public_booking_mode:
          if(is_nil(selection) && values["public_booking_mode"] == "online",
            do: :online,
            else: :hidden
          )
      }

      save_with_customer(a, selection, service.id, spec, payment)
    else
      nil -> {:error, {:service, gettext("Выберите услугу, доступную сотруднику.")}}
      error -> error
    end
  end

  defp save_with_customer(a, %{} = picked, service, spec, payment) do
    Ritmica.Customers.with_selection(a.actor, a.org.id, a.branch.id, picked, fn customer ->
      save_with_customer(a, customer, service, spec, payment)
    end)
  end

  defp save_with_customer(a, {:new, draft}, service, spec, payment) do
    lock = if is_tuple(payment), do: "FOR NO KEY UPDATE", else: "FOR SHARE"

    Access.run_locked(a.actor, a.org.id, :edit_schedule, lock, fn _ ->
      with {:ok, customer} <-
             CustomerPicker.create_customer(a.actor, a.org.id, a.branch.id, draft, a.key) do
        save_with_customer(a, customer.id, service, spec, payment)
      end
    end)
  end

  defp save_with_customer(a, customer, service, spec, payment) do
    Groups.create_work_schedule_entry(
      a.actor,
      a.org.id,
      a.branch.id,
      service,
      spec,
      customer,
      payment,
      a.key
    )
  end

  defp authenticate(%{actor: actor, work_token: token}) do
    case RitmicaWeb.WorkplaceAuth.current(token, "staff", actor) do
      {:ok, _} -> {:ok, actor}
      _ -> {:error, :forbidden}
    end
  end

  defp times(a, values) do
    with {:ok, from} <- Time.from_iso8601(values["start"] <> ":00"),
         {:ok, to} <- Time.from_iso8601(values["end"] <> ":00"),
         [start] <- Calendar.local_times(a.entry.day, from, a.branch),
         day =
           if(to == ~T[00:00:00] and from != to, do: Date.add(a.entry.day, 1), else: a.entry.day),
         [finish] <- Calendar.local_times(day, to, a.branch),
         true <- DateTime.before?(start, finish) do
      {:ok, start, finish}
    else
      _ ->
        {:error,
         {:time, gettext("Укажите начало и конец занятия. Конец должен быть позже начала.")}}
    end
  end

  defp customer_selection(a, values) do
    cond do
      !immediate?(values) -> {:ok, nil}
      !a.can_book? -> {:error, :forbidden}
      a.selected_customer -> {:ok, a.selected_customer}
      a.new_customer && can_create_customer?(a.org) -> {:ok, {:new, a.new_customer}}
      true -> {:error, {:customer, gettext("Выберите клиента или создайте нового.")}}
    end
  end

  defp can_create_customer?(org), do: Permissions.available?(org, :create_customer)

  defp update_customer_form(%{assigns: %{new_customer: %{} = previous}} = socket, %{
         "client" => attrs
       })
       when is_map(attrs) do
    draft = CustomerPicker.normalize(Map.merge(previous, attrs))

    if draft == previous do
      socket
    else
      socket
      |> assign(new_customer: draft)
      |> update(:values, &Map.put(&1, "received", "false"))
    end
  end

  defp update_customer_form(socket, _), do: socket

  defp payment(a, values, offer) do
    cond do
      not immediate?(values) or values["payment"] == "later" ->
        {:ok, :later}

      values["payment"] != "cash" or not cash_allowed?(a.org, offer) ->
        {:error, :forbidden}

      values["received"] != "true" ->
        {:error, {:payment, gettext("Подтвердите получение указанной суммы.")}}

      true ->
        {:ok, {:cash, offer.price_minor, offer.currency}}
    end
  end

  defp cash_allowed?(org, %{price_minor: amount, service: service}) when amount > 0 do
    Permissions.available?(org, :finance) and :payments in org.enabled_blocks and
      (is_nil(service.payment_modes) or "onsite" in service.payment_modes) and
      not auto_redeem?(org, service)
  end

  defp cash_allowed?(_, _), do: false

  defp auto_redeem?(org, service) do
    service.auto_redeem == true and not service.active_pass_only and
      (is_nil(service.payment_modes) or "pass" in service.payment_modes) and
      :passes_and_gift_cards in org.enabled_blocks
  end

  defp offers(actor, org, branch) do
    with {:ok, offerings} <- Catalog.list_offerings(actor, org, branch),
         {:ok, services} <- Catalog.branch_services(actor, org, branch, with_terms: true) do
      services = Map.new(Enum.filter(services, &(&1.service_type == "individual")), &{&1.id, &1})

      for offer <- offerings, service = services[offer.service_id] do
        %{
          performer_id: offer.performer_id,
          service: service,
          price_minor: offer.price_minor,
          currency: offer.currency
        }
      end
    else
      _ -> []
    end
  end

  defp selected_offer(offers, values) do
    performer = AdminFields.id(values["performer"])
    service = AdminFields.id(values["service"])
    Enum.find(offers, &(&1.performer_id == performer and &1.service.id == service))
  end

  defp immediate?(values), do: values["immediate"] == "true"

  defp normalize(a, attrs) do
    fields =
      for {key, value} <- attrs,
          is_map_key(a.values, key) and is_binary(value),
          into: %{},
          do: {key, String.slice(value, 0, 100)}

    values = Map.merge(a.values, fields)

    changed? = fn keys -> Enum.any?(keys, &(values[&1] != a.values[&1])) end

    cond do
      changed?.(~w(service performer)) ->
        Map.merge(values, %{"payment" => "later", "received" => "false"})

      changed?.(~w(query immediate payment start end)) ->
        Map.put(values, "received", "false")

      true ->
        values
    end
  end

  defp search_customer(socket) do
    a = socket.assigns
    query = a.values["query"]

    if a.can_book? && immediate?(a.values) && !a.selected_customer && !a.new_customer &&
         CustomerPicker.searchable?(query) do
      case CustomerPicker.search(a.actor, a.org.id, a.branch.id, query) do
        {:ok, matches} ->
          assign(socket, matches: matches)

        {:error, _} ->
          assign(socket,
            matches: nil,
            errors: %{customer: gettext("Поиск по этим данным недоступен.")}
          )
      end
    else
      assign(socket, matches: nil)
    end
  end

  defp local_time(nil, _), do: ""

  defp local_time(instant, branch) do
    instant
    |> DateTime.from_unix!(:microsecond)
    |> DateTime.shift_zone!(branch.time_zone)
    |> Elixir.Calendar.strftime("%H:%M")
  end

  defp error_message(:forbidden), do: gettext("Нет доступа к этому действию.")
  defp error_message(:invalid_time), do: gettext("Выбранное время за пределами срока записи.")
  defp error_message(:pass_required), do: gettext("Для этой услуги нужен подходящий абонемент.")

  defp error_message(:price_changed),
    do: gettext("Стоимость услуги изменилась. Откройте форму заново.")

  defp error_message({:payment, _}), do: gettext("Не удалось принять оплату. Запись не создана.")

  defp error_message({:unavailable, _}),
    do: gettext("Это время недоступно. Проверьте часы филиала и пересечения.")

  defp error_message(:unavailable), do: gettext("Это время или услуга недоступны.")
  defp error_message(_), do: gettext("Не удалось создать запись. Проверьте выбранные данные.")

  defp space_row(a, %{service: service} = offer) do
    case times(a, a.values) do
      {:ok, start, finish} ->
        %{
          branch_id: a.branch.id,
          service_id: service.id,
          performer_id: offer.performer_id,
          starts_at: start,
          ends_at: finish,
          capacity: 1,
          buffer_before_minutes: service.buffer_before_minutes,
          buffer_after_minutes: service.buffer_after_minutes
        }

      _ ->
        nil
    end
  end

  defp space_row(_, _), do: nil

  @impl true
  def render(assigns) do
    performer = AdminFields.id(assigns.values["performer"])

    options =
      assigns.offers
      |> Enum.filter(&(&1.performer_id == performer))
      |> Enum.map(fn %{service: service} = offer ->
        %{
          id: service.id,
          category_id: service.category_id,
          name: service.name,
          duration: gettext("%{minutes} мин", minutes: service.duration_minutes),
          price: AdminFields.booking_price(offer.price_minor, offer.currency)
        }
      end)
      |> Enum.sort_by(& &1.name)

    offer = selected_offer(assigns.offers, assigns.values)

    assigns =
      assign(assigns,
        service_options: options,
        cash?: cash_allowed?(assigns.org, offer),
        auto_redeem?: not is_nil(offer) && auto_redeem?(assigns.org, offer.service),
        offer: offer,
        space_row: space_row(assigns, offer)
      )

    ~H"""
    <div id={@id}>
    <.form for={to_form(@values, as: :entry)} id="work-schedule-entry-form" class="schedule-entry-form" novalidate data-admin-editor data-editor-key={@key}
      phx-change="change" phx-submit="save" phx-target={@myself}>
      <div class="schedule-entry-grid schedule-entry-columns">
        <div class="schedule-entry-card" role="group" aria-label={gettext("Сотрудник и время")}>
          <AdminFields.field id="work-schedule-entry-performer" name="entry[performer]" label={gettext("Сотрудник")}
            type="select" value={@values["performer"]} options={Enum.map(@people, &{&1.name, &1.id})} required />
          <div class="schedule-entry-date">{gettext("Дата")} · {Elixir.Calendar.strftime(@entry.day, "%d.%m.%Y")}</div>
          <div class="schedule-entry-grid">
            <AdminFields.field id="work-schedule-entry-start" name="entry[start]" label={gettext("Начало")}
              type="time" value={@values["start"]} error={@errors[:time]} required />
            <AdminFields.field id="work-schedule-entry-end" name="entry[end]" label={gettext("Конец")}
              type="time" value={@values["end"]} required />
          </div>
        </div>
        <SaladUI.Card.card class="work-card schedule-entry-card schedule-editor-panel">
          <RitmicaWeb.ServicePicker.picker id="work-schedule-entry-service" name="entry[service]"
            value={@values["service"]} query_name="entry[service_query]" query={@values["service_query"]}
            categories={@categories} items={@service_options} error={@errors[:service]} />
          <RitmicaWeb.SpaceField.field :if={@offer} id="work-schedule-entry-space"
            name="entry[space_id]" value={@values["space_id"]} spaces={@spaces}
            service_id={@offer.service.id} org_id={@org.id} row={@space_row}
            error={@errors[:space]} />
        </SaladUI.Card.card>
        <SaladUI.Card.card class="work-card schedule-entry-card schedule-editor-panel">
        <label :if={@can_book?} class="schedule-entry-switch" for="work-schedule-entry-immediate">
          <WorkplaceControls.checkbox id="work-schedule-entry-immediate" role="switch" name="entry[immediate]"
            value="true" checked={immediate?(@values)} />
          {gettext("Записать клиента сразу")}
        </label>
        <AdminFields.field :if={!immediate?(@values)} id="work-schedule-entry-public" name="entry[public_booking_mode]"
          label={gettext("Доступность окна")} type="select" value={@values["public_booking_mode"]}
          options={[{gettext("Только сотрудники"), "hidden"}, {gettext("Онлайн-запись"), "online"}]} />
        <div :if={@can_book? && immediate?(@values)} class="work-stack">
          <div class="schedule-entry-card">
            <div :if={@selected_customer} class="work-stack">
              <strong>{@selected_customer.name}</strong>
              <small :if={@selected_customer.phone} class="work-hint">{@selected_customer.phone}</small>
              <SaladUI.Button.button type="button" variant="outline" class="work-button work-outline"
                phx-click="customer-reset" phx-target={@myself}>{gettext("Изменить клиента")}</SaladUI.Button.button>
            </div>
            <div :if={@new_customer} class="work-stack" id="work-schedule-entry-new-customer"
              phx-mounted={Phoenix.LiveView.JS.focus(to: "#work-schedule-entry-client-first-name")}>
              <CustomerPicker.create_fields id="work-schedule-entry-client" name="entry[client]" values={@new_customer} errors={@customer_errors} />
              <SaladUI.Button.button type="button" variant="outline" class="work-button work-outline"
                phx-click="customer-reset" phx-target={@myself}>{gettext("Вернуться к поиску")}</SaladUI.Button.button>
            </div>
            <div :if={!@selected_customer && !@new_customer} id="work-schedule-entry-customer-search"
              phx-mounted={Phoenix.LiveView.JS.focus(to: "#work-schedule-entry-lookup")}>
              <CustomerPicker.search id="work-schedule-entry-lookup" name="entry[query]" value={@values["query"]} error={@errors[:customer]} />
              <CustomerPicker.matches id="work-schedule-entry-customer" input_id="work-schedule-entry-lookup" matches={@matches} query={@values["query"]} target={@myself}
                select_event="customer-select" create_event="customer-create" can_create?={can_create_customer?(@org)} />
            </div>
          </div>
          <div class="schedule-entry-card">
            <AdminFields.field id="work-schedule-entry-payment" name="entry[payment]" label={gettext("Способ оплаты")}
              type="select" value={@values["payment"]}
              options={[{if(@auto_redeem?, do: gettext("По условиям услуги"), else: gettext("Оплатить позже")), "later"}] ++ if(@cash?, do: [{gettext("Принять наличными"), "cash"}], else: [])} />
            <p :if={@auto_redeem?} class="schedule-entry-date">{gettext("Подходящий абонемент применится автоматически.")}</p>
            <label :if={@cash? && @values["payment"] == "cash"} class="schedule-entry-switch">
              <WorkplaceControls.checkbox id="work-schedule-entry-received" name="entry[received]" value="true" checked={@values["received"] == "true"} />
              {gettext("Получено %{amount}", amount: AdminFields.booking_price(@offer.price_minor, @offer.currency))}
            </label>
            <WorkplaceControls.field_error :if={@errors[:payment]} id="work-schedule-entry-payment-error">{@errors[:payment]}</WorkplaceControls.field_error>
          </div>
        </div>
      </SaladUI.Card.card>
      </div>
      <p :if={@errors[:form]} role="alert" class="work-alert work-alert-error">{@errors[:form]}</p>
      <AdminFields.save_bar label={gettext("Сохранить")}>
        <.link patch={@close_path} replace data-group-close class="work-button work-outline">{gettext("Отменить")}</.link>
      </AdminFields.save_bar>
    </.form>
    </div>
    """
  end
end
