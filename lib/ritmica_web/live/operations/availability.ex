defmodule RitmicaWeb.OperationsLive.Availability do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, options: 1]
  import RitmicaWeb.WorkplaceScope, only: [authenticated?: 1]
  alias Ritmica.{Scheduling, SlotPost, Waitlist}
  alias Ritmica.Organizations.BranchTime, as: Calendar
  alias RitmicaWeb.OperationsNavigation

  defp localized_post_templates(),
    do: [classic: gettext("Светлый"), high_contrast: gettext("Тёмный")]

  @impl true
  def mount(socket) do
    {:ok,
     assign(socket,
       purpose: "staff",
       modal: false,
       service_error: nil,
       source_filters: nil,
       filters: %{},
       draft: %{},
       notice: nil,
       slots: [],
       searched?: false,
       template: :classic,
       selection: [],
       post: nil
     )}
  end

  @impl true
  def update(%{params: params, data: data} = assigns, socket) do
    socket = assign(socket, assigns)

    socket =
      if socket.assigns.modal,
        do: assign_new(socket, :picker, fn -> service_picker(assigns) end),
        else: socket

    filters = window_filters(params)

    socket =
      case data.section do
        :windows when filters != socket.assigns.source_filters ->
          socket
          |> assign(
            filters: filters,
            source_filters: filters,
            slots: [],
            searched?: false,
            selection: [],
            post: nil,
            notice: nil
          )
          |> search_windows(filters)

        :waitlist when map_size(socket.assigns.draft) == 0 ->
          first = Enum.max([today(data.branch), data.entry.from_date], Date)
          last = data.entry.to_date
          preferred = params["day"] || assigns[:journal_day]

          day =
            case date(preferred) do
              {:ok, day} ->
                if Date.compare(day, first) != :lt and Date.compare(day, last) != :gt,
                  do: day,
                  else: first

              _ ->
                first
            end

          if Date.after?(first, last) do
            assign(socket, draft: %{"day" => Date.to_iso8601(last)})
          else
            command("find-entry-slots", %{"day" => Date.to_iso8601(day)}, socket)
          end

        _ ->
          socket
      end

    {:ok, socket}
  end

  @impl true
  def handle_event(event, params, socket) do
    if authenticated?(socket),
      do: {:noreply, command(event, params, socket)},
      else: {:noreply, RitmicaWeb.WorkplaceAuth.expired(socket)}
  end

  defp service_picker(%{actor: actor, data: data}) do
    categories =
      case Ritmica.Catalog.branch_categories(actor, data.org.id, data.branch.id) do
        {:ok, rows} -> rows
        _ -> []
      end

    category_ids = MapSet.new(categories, & &1.id)

    items =
      for service <- data.services do
        %{
          id: service.id,
          name: service.name,
          category_id:
            if(MapSet.member?(category_ids, service.category_id), do: service.category_id)
        }
      end

    %{categories: categories, items: items}
  end

  defp window_filters(%{"section" => "windows"} = params) do
    with {:ok, day} <- date(params["day"]) do
      %{"day" => day, "service" => id(params["service"]), "performer" => id(params["performer"])}
      |> Map.reject(fn {_, value} -> is_nil(value) end)
    else
      _ -> %{}
    end
  end

  defp window_filters(_), do: %{}

  defp search_windows(socket, filters) do
    draft = %{
      "day" => filters["day"],
      "service_id" => filters["service"],
      "performer_id" => filters["performer"]
    }

    case filters do
      %{"day" => day, "service" => service} ->
        find_slots(
          socket,
          socket.assigns.data,
          Date.beginning_of_week(day),
          7,
          service,
          filters["performer"] || :any,
          draft
        )

      _ ->
        assign(socket, draft: draft)
    end
  end

  defp command(
         "find-entry-slots",
         %{"day" => raw_day},
         %{assigns: %{data: %{entry: %{} = entry} = data}} = socket
       ) do
    with {:ok, day} <- date(raw_day),
         true <-
           not Date.before?(day, today(data.branch)) and not Date.before?(day, entry.from_date) and
             not Date.after?(day, entry.to_date) do
      find_slots(socket, data, day, 1, entry.service_id, entry.performer_id || :any, %{
        "day" => raw_day
      })
    else
      _ ->
        socket
        |> assign(slots: [], searched?: false, selection: [])
        |> failure({:error, :outside_period})
    end
  end

  defp command(
         "select-entry-slot",
         %{"slot" => key},
         %{assigns: %{data: %{section: :waitlist}}} = socket
       ) do
    if slot_at(socket.assigns.slots, key), do: assign(socket, selection: [key]), else: socket
  end

  defp command("window-draft", attrs, socket) do
    draft = Map.take(attrs, ~w(day service_id service_query performer_id))
    socket = assign(socket, draft: draft, service_error: nil)

    if window_filters(%{
         "section" => "windows",
         "day" => draft["day"],
         "service" => draft["service_id"],
         "performer" => draft["performer_id"]
       }) == socket.assigns.filters do
      socket
    else
      assign(socket, slots: [], selection: [], post: nil, searched?: false, notice: nil)
    end
  end

  defp command("find-windows", attrs, %{assigns: %{data: %{section: :windows} = data}} = socket) do
    socket = assign(socket, service_error: nil)

    with {:ok, day} <- date(attrs["day"]),
         service when is_integer(service) <- id(attrs["service_id"]) do
      params = %{"day" => day, "service" => service}
      performer = id(attrs["performer_id"])
      params = if performer, do: Map.put(params, "performer", performer), else: params

      if socket.assigns.modal || params == socket.assigns.filters do
        search_windows(assign(socket, filters: params), params)
      else
        params = OperationsNavigation.keep_journal(params, socket.assigns.params)

        push_patch(socket,
          to: OperationsNavigation.path(data.org.id, :windows, data.branch.id, params)
        )
      end
    else
      nil ->
        socket
        |> assign(
          service_error: gettext("Выберите услугу"),
          notice: nil,
          post: nil,
          slots: [],
          selection: [],
          searched?: false
        )
        |> push_event("editor:invalid", %{id: "window-filters"})

      _ ->
        failure(socket, {:error, :invalid_date})
    end
  end

  defp command(
         "invite-sms",
         %{"slot" => raw},
         %{assigns: %{actor: actor, data: %{entry: %{} = entry, org: org}, slots: slots}} = socket
       ) do
    case slot_at(slots, raw) do
      %{performer_id: performer, starts_at: time} ->
        case Waitlist.invite_sms(actor, org.id, entry.id, performer, time) do
          {:ok, _} ->
            send_update(socket.assigns.waitlist_target, %{})

            assign(socket, notice: gettext("SMS с приглашением ожидает отправки."))

          error ->
            slot_failure(socket, error)
        end

      nil ->
        failure(socket, {:error, :invalid_selection})
    end
  end

  defp command("select-windows", params, %{assigns: %{data: %{section: :windows}}} = socket) do
    assign(socket, selection: selected_slots(params), template: post_template(params), post: nil)
  end

  defp command(
         "create-post",
         params,
         %{
           assigns: %{
             actor: actor,
             data: %{section: :windows, org: org, branch: branch},
             slots: slots
           }
         } = socket
       ) do
    picks = selected_slots(params)
    selected = Enum.map(picks, &slot_at(slots, &1))

    if length(selected) in 1..20 and Enum.all?(selected, &is_map/1) do
      payload = Enum.map(selected, &Map.put(&1, :branch_id, branch.id))

      case SlotPost.create(actor, org.id, payload, post_template(params)) do
        {:ok, post} -> assign(socket, post: post, selection: picks, notice: nil)
        error -> slot_failure(socket, error)
      end
    else
      failure(socket, {:error, :select_windows})
    end
  end

  defp command(_, _, socket), do: socket

  defp find_slots(socket, data, day, days, service, performer, draft) do
    %{actor: actor} = socket.assigns
    %{org: org, branch: branch} = data

    result =
      Enum.reduce_while(0..(days - 1), {:ok, []}, fn offset, {:ok, found} ->
        case Scheduling.availability(
               actor,
               org.id,
               branch.id,
               service,
               Date.add(day, offset),
               performer
             ) do
          {:ok, result} -> {:cont, {:ok, [result.slots | found]}}
          error -> {:halt, error}
        end
      end)

    case result do
      {:ok, slots} ->
        assign(socket,
          slots: slots |> Enum.reverse() |> List.flatten(),
          searched?: true,
          selection: [],
          post: nil,
          draft: draft,
          notice: nil
        )

      error ->
        socket
        |> assign(slots: [], searched?: false, selection: [], post: nil)
        |> failure(error, draft)
    end
  end

  defp invitation_text(slot, entry, branch) do
    gettext(
      "Здравствуйте! На услугу «%{service}» есть свободное время %{day} в %{time}. Специалист — %{person}. Вам удобно прийти?",
      service: entry.service,
      day: RitmicaWeb.Values.local(slot.starts_at, branch.time_zone, "%d.%m.%Y"),
      time: RitmicaWeb.Values.local(slot.starts_at, branch.time_zone, "%H:%M"),
      person: slot.performer_name
    )
  end

  defp by_performer(slots) do
    slots
    |> Enum.group_by(&{&1.performer_name, &1.performer_id})
    |> Enum.sort_by(&elem(&1, 0))
  end

  defp selected_slots(params) do
    params
    |> Map.get("slots", [])
    |> List.wrap()
    |> Enum.take(21)
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
  end

  defp slot_at(slots, raw), do: Enum.find(slots, &(slot_key(&1) == raw))

  defp slot_key(slot),
    do:
      "#{slot.performer_id}:#{slot.service_id}:#{DateTime.to_unix(slot.starts_at, :microsecond)}"

  defp slot_failure(socket, {:error, reason}) when reason in [:not_found, :unavailable] do
    %{draft: draft, data: data} = socket.assigns

    refreshed =
      if data.section == :waitlist,
        do: command("find-entry-slots", draft, socket),
        else: search_windows(socket, socket.assigns.filters)

    assign(refreshed, notice: gettext("Окно уже занято или недоступно. Выберите другое время."))
  end

  defp slot_failure(socket, {:error, :forbidden} = error) do
    socket
    |> assign(slots: [], searched?: false, selection: [], post: nil)
    |> failure(error)
  end

  defp slot_failure(socket, error), do: failure(socket, error)

  defp today(branch), do: Calendar.local_date(DateTime.utc_now(), branch)

  defp suggested_day(data, filters) do
    today = today(data.branch)

    with {:ok, day} <- date(data[:journal_day]),
         true <- Date.before?(day, today),
         ^today <- filters["day"] do
      today
    else
      _ -> nil
    end
  end

  defp date(raw) when is_binary(raw) and byte_size(raw) == 10 do
    case Date.from_iso8601(raw) do
      {:ok, %{year: year}} = value when year in 1900..9998 -> value
      _ -> {:error, :invalid_date}
    end
  end

  defp date(_), do: {:error, :invalid_date}

  defp choice(raw, options),
    do: Enum.find_value(options, fn {key, _} -> if to_string(key) == raw, do: key end)

  defp post_templates, do: localized_post_templates()

  defp post_template(params),
    do: choice(params["template"], localized_post_templates()) || :classic

  defp choices(options), do: Enum.map(options, fn {key, label} -> {label, key} end)

  defp time(value, zone),
    do: RitmicaWeb.Values.local(value, zone)

  defp image_url(post), do: "data:" <> image_data(post)
  defp image_data(post), do: "#{post.media_type};base64," <> Base.encode64(post.image)

  defp failure(socket, {:error, reason}, draft \\ nil),
    do: assign(socket, notice: message(reason), draft: draft || socket.assigns.draft)

  defp message(:invalid_date), do: gettext("Проверьте дату.")
  defp message(:outside_period), do: gettext("Выберите день в пределах периода запроса.")
  defp message(:select_windows), do: gettext("Выберите от 1 до 20 окон.")
  defp message(:invalid_selection), do: gettext("Проверьте выбранные значения и диапазон дат.")

  defp message(:form_unpublished),
    do: gettext("Для приглашения требуется опубликованная форма записи.")

  defp message(:channel_unavailable), do: gettext("SMS-канал или телефон клиента недоступен.")
  defp message(:forbidden), do: gettext("Операция недоступна для вашей роли.")
  defp message(:offline), do: gettext("Не удалось загрузить данные. Повторите попытку.")
  defp message(_), do: gettext("Операцию не удалось выполнить. Повторите попытку.")
end
