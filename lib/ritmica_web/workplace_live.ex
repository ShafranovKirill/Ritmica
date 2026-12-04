defmodule RitmicaWeb.WorkplaceLive do
  @moduledoc false
  use Phoenix.LiveView, log: false

  alias Ritmica.{CalendarFeed, Catalog, Identity, Organizations, Payments, Workplace}
  alias Ritmica.Scheduling.{Journal, Visit}
  alias RitmicaWeb.{GroupsLive, JournalMove, OperationsLive, WorkplaceLayout}

  @views %{"day" => :day, "week" => :week, "list" => :list}
  @payment_options [
    {"unpaid", "К оплате"},
    {"pending", "В обработке"},
    {"paid", "Оплачено / покрыто"}
  ]
  @payment_filters Map.new(@payment_options, fn {value, _} -> {value, String.to_atom(value)} end)
  @statuses ~w(waiting acknowledged arrived completed cancelled no_show payment_hold)a
  @journal_statuses @statuses ++ [:confirmed]
  @journal_params ~w(day view performer staff service status statuses payment_status color scale)
  @new_params ~w(new starts staff_id kind)
  @colors ~w(status service performer)

  @impl true
  def mount(_params, session, socket) do
    {:ok,
     assign(socket,
       account_name: Identity.account_name(socket.assigns.actor),
       topic: nil,
       params: %{},
       organizations: [],
       organization: nil,
       branches: [],
       branch: nil,
       invite_token: session["workplace_invite"],
       invitation: nil,
       statuses: @journal_statuses,
       filters: %{},
       performers: [],
       services: [],
       calendar_data: nil,
       feed_url: nil,
       feed_active?: false,
       feed_notice: nil,
       journal_result: nil,
       pending_result: nil,
       new_booking: nil,
       move: nil,
       rows: [],
       group_rows: [],
       day: nil,
       today: nil,
       view: "day",
       visit: nil,
       client_path: nil,
       client_return: nil,
       group_return: nil,
       history: [],
       visit_payments: [],
       tab: "details",
       error: nil,
       visit_notice: nil,
       field_error: nil,
       expected: nil,
       key: nil,
       draft: "",
       saved_comment: ""
     )}
  end

  @impl true
  def handle_params(params, _uri, socket),
    do:
      {:noreply,
       socket
       |> assign(
         params: params,
         journal_result: socket.assigns.pending_result,
         pending_result: nil
       )
       |> refresh()}

  @impl true
  def handle_event("journal-statuses", params, socket) do
    checked = List.wrap(params["statuses"])
    selected = Enum.filter(@journal_statuses, &(to_string(&1) in checked))

    encoded =
      case selected do
        [] -> "none"
        @journal_statuses -> nil
        statuses -> Enum.join(statuses, ",")
      end

    query =
      socket.assigns
      |> journal_params()
      |> Map.drop(["status", "statuses"])
      |> maybe_param("statuses", encoded)

    {:noreply,
     push_patch(socket,
       to: journal_path(socket.assigns.organization.id, socket.assigns.branch.id, query)
     )}
  end

  def handle_event(
        "journal-filters",
        params,
        %{assigns: %{branch: %{id: branch}, organization: org}} = socket
      ) do
    staff =
      params |> Map.get("staff", []) |> List.wrap() |> Enum.filter(&is_binary/1)

    view = staff_view(staff, params["view"])

    params = Map.merge(params, %{"staff" => Enum.join(staff, ","), "view" => view})

    {:noreply, push_patch(socket, to: journal_path(org.id, branch, params))}
  end

  def handle_event("calendar-booking-details", %{"id" => raw_id}, socket) do
    with {:ok, id} <- visible_calendar_booking(socket, raw_id),
         %{actor: actor, organization: org} = socket.assigns,
         {:ok, details} <- RitmicaWeb.JournalBooking.details(actor, org.id, id) do
      {:reply, Map.put(details, :ok, true), socket}
    else
      _ -> {:reply, %{ok: false, error: "Запись недоступна."}, socket}
    end
  end

  def handle_event("calendar-booking-status", %{"id" => raw_id} = params, socket) do
    with {:ok, id} <- visible_calendar_booking(socket, raw_id),
         %{actor: actor, organization: org} = socket.assigns,
         {:ok, _} <- RitmicaWeb.JournalBooking.change_status(actor, org.id, id, params) do
      {:reply, %{ok: true}, refresh(socket)}
    else
      {:error, reason} ->
        {:reply, %{ok: false, error: RitmicaWeb.JournalBooking.error_message(reason)}, socket}
    end
  end

  def handle_event("calendar-open", %{"id" => "group-" <> raw_id}, socket) do
    with true <- authenticated?(socket),
         {:ok, id} <- id_param(raw_id),
         %{organization: org, branch: branch, group_rows: groups, visit: nil} <- socket.assigns,
         true <- Enum.any?(groups, &(&1.session.id == id)) do
      {:noreply,
       push_navigate(socket,
         to: GroupsLive.from_journal(org.id, branch.id, id, journal_params(socket.assigns))
       )}
    else
      _ -> {:noreply, refresh(socket)}
    end
  end

  def handle_event("calendar-open", %{"id" => raw_id}, socket) do
    with true <- authenticated?(socket),
         {:ok, id} <- id_param(raw_id),
         %{organization: org, rows: rows, visit: nil} <- socket.assigns,
         true <- Enum.any?(rows, &(&1.booking.id == id)) do
      {:noreply, push_patch(socket, to: visit_path(org.id, id, journal_params(socket.assigns)))}
    else
      _ -> {:noreply, refresh(socket)}
    end
  end

  def handle_event("calendar-new", %{"starts" => starts, "staff_id" => performer} = slot, socket) do
    %{organization: org, branch: branch, visit: visit} = socket.assigns

    if authenticated?(socket) && org && org.role != :performer && branch && !visit &&
         is_binary(starts) && is_binary(performer) do
      params =
        Map.merge(
          journal_params(socket.assigns),
          %{"new" => "1", "starts" => starts, "staff_id" => performer, "kind" => slot["kind"]}
        )

      {:noreply, push_patch(socket, to: journal_path(org.id, branch.id, params))}
    else
      {:noreply, refresh(socket)}
    end
  end

  def handle_event(
        "calendar-move",
        %{"id" => raw_id, "starts" => starts, "staff_id" => performer},
        socket
      ) do
    with true <- authenticated?(socket),
         %{organization: %{role: role}, visit: nil, new_booking: nil, move: nil, view: view}
         when role in [:owner, :admin] and view in ["day", "week"] <- socket.assigns,
         {:ok, id} <- id_param(raw_id),
         {:ok, staff} <- id_param(performer),
         true <- is_binary(starts) do
      case JournalMove.preview(socket.assigns, id, staff, starts) do
        {:ok, move} -> {:noreply, assign(socket, move: move)}
        {:error, error} -> {:noreply, assign(socket, move: %{error: error})}
      end
    else
      _ -> {:noreply, refresh(socket)}
    end
  end

  def handle_event("cancel-move", _, socket), do: {:noreply, refresh(socket)}

  def handle_event("confirm-move", %{"key" => key}, socket) do
    with true <- authenticated?(socket),
         %{move: %{key: ^key} = move, organization: org, actor: actor} <- socket.assigns do
      case JournalMove.confirm(actor, org.id, move) do
        {:ok, [id]} ->
          Phoenix.PubSub.broadcast(Ritmica.PubSub, Visit.topic(org.id, move.id), :visit_changed)
          {:noreply, socket |> refresh() |> assign(journal_result: {:moved, id})}

        {:error, reason} ->
          {:noreply, socket |> refresh() |> assign(move: %{error: JournalMove.error(reason)})}
      end
    else
      _ -> {:noreply, refresh(socket)}
    end
  end

  def handle_event(action, _, socket) when action in ["calendar-issue", "calendar-revoke"] do
    with true <- authenticated?(socket),
         %{organization: %{role: :performer, id: org}, actor: actor} <- socket.assigns do
      case action do
        "calendar-issue" ->
          case CalendarFeed.issue(actor, org) do
            {:ok, url} ->
              {:noreply,
               assign(socket, feed_url: url, feed_active?: true, feed_notice: "Ссылка создана.")}

            {:error, _} ->
              {:noreply, assign(socket, feed_notice: "Не удалось создать ссылку.")}
          end

        "calendar-revoke" ->
          case CalendarFeed.revoke(actor, org) do
            {:ok, _} ->
              {:noreply,
               assign(socket, feed_url: nil, feed_active?: false, feed_notice: "Ссылка отозвана.")}

            {:error, _} ->
              {:noreply, assign(socket, feed_notice: "Не удалось отозвать ссылку.")}
          end
      end
    else
      _ -> {:noreply, refresh(socket)}
    end
  end

  def handle_event("validate-comment", %{"comment" => comment}, socket) when is_binary(comment) do
    if authenticated?(socket) && socket.assigns.visit do
      {:noreply, assign(socket, draft: comment, field_error: comment_error(comment))}
    else
      {:noreply, refresh(socket)}
    end
  end

  def handle_event("save-comment", params, socket) do
    with true <- authenticated?(socket),
         %{visit: %{id: id}, organization: %{id: org}, actor: actor} <- socket.assigns,
         %{"revision" => expected, "key" => key, "comment" => comment} <- params,
         true <- is_binary(comment) && is_binary(key),
         {:ok, revision} <- id_param(expected) do
      save_comment(socket, actor, org, id, revision, key, comment)
    else
      _ -> {:noreply, refresh(socket)}
    end
  end

  def handle_event("apply-to-current", %{"comment" => comment, "revision" => compared}, socket)
      when is_binary(comment) do
    socket = refresh(socket)

    case {id_param(compared), socket.assigns.visit} do
      {{:ok, revision}, %{revision: revision, can_edit_comment: true, comment: saved}} ->
        key = Workplace.random_token()

        {:noreply,
         socket
         |> assign(
           expected: revision,
           key: key,
           draft: comment,
           saved_comment: saved || "",
           visit_notice: nil,
           field_error: comment_error(comment)
         )
         |> push_event("visit:rebase", %{key: key, revision: revision, saved: saved || ""})}

      {{:ok, _}, %{can_edit_comment: true}} ->
        {:noreply,
         assign(socket, visit_notice: "Визит снова изменился. Сверьте актуальный комментарий.")}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("dismiss-journal-result", _, socket),
    do: {:noreply, assign(socket, journal_result: nil)}

  def handle_event(_, _, socket), do: {:noreply, refresh(socket)}

  @impl true
  def handle_info(message, socket) when message in [:visit_changed, :workplace_access_changed],
    do: {:noreply, refresh(socket)}

  def handle_info({:journal_created, id, day}, socket),
    do: {:noreply, return_to_saved_day(socket, day, {:booking, id})}

  def handle_info({:journal_break_saved, day}, socket),
    do: {:noreply, return_to_saved_day(socket, day, :break)}

  def handle_info({:journal_saved, id}, socket) do
    %{organization: org} = socket.assigns

    if id && org do
      {:noreply,
       push_patch(socket,
         to: visit_path(org.id, id, journal_params(socket.assigns)),
         replace: true
       )}
    else
      {:noreply, refresh(socket)}
    end
  end

  defp return_to_saved_day(socket, saved_day, result) do
    %{organization: org, branch: branch, day: anchor, view: view} = socket.assigns
    first = period_start(view, anchor)
    day = selected_day(saved_day, anchor)
    current_period = Date.range(first, Date.add(first, period_size(view) - 1))
    params = journal_params(socket.assigns)
    params = if day in current_period, do: params, else: Map.put(params, "day", day)

    socket
    |> assign(pending_result: result)
    |> push_patch(to: journal_path(org.id, branch.id, params), replace: true)
  end

  defp journal_title(:performer), do: "Мой график"
  defp journal_title(_), do: "Журнал"

  defp work_error(:access), do: "Объект недоступен. Возможно, ваши права изменились."
  defp work_error(:read), do: "Не удалось загрузить данные кабинета."
  defp work_error(:filters), do: "Проверьте фильтры журнала."

  defp save_comment(socket, actor, org, id, revision, key, comment) do
    case Visit.change_comment(actor, org, id, revision, key, comment) do
      {:ok, _} ->
        socket = socket |> assign(visit: nil) |> refresh()

        {:noreply,
         socket
         |> assign(visit_notice: "Комментарий сохранён.")
         |> push_event("visit:saved", %{
           key: key,
           next_key: socket.assigns.key,
           revision: socket.assigns.expected,
           comment: socket.assigns.draft
         })}

      {:error, {:stale, _}} ->
        {:noreply,
         socket
         |> assign(
           expected: revision,
           key: key,
           draft: comment,
           field_error: nil,
           visit_notice: "Визит изменился. Сверьте комментарии перед сохранением."
         )
         |> refresh()
         |> push_event("visit:rejected", %{key: key})}

      {:error, error} when error in [:forbidden, :not_found] ->
        {:noreply, refresh(socket)}

      {:error, {:invalid_field, :comment}} ->
        {:noreply,
         socket
         |> assign(draft: comment, field_error: "Введите не более 5000 символов.")
         |> push_event("visit:rejected", %{key: key})}

      {:error, _} ->
        {:noreply,
         socket
         |> assign(visit_notice: "Не удалось сохранить комментарий. Повторите попытку.")
         |> push_event("visit:rejected", %{key: key})}
    end
  rescue
    DBConnection.ConnectionError ->
      {:noreply,
       socket
       |> assign(visit_notice: "Нет подтверждения сохранения. Повторите запрос с тем же ключом.")
       |> push_event("visit:rejected", %{key: key})}
  end

  defp refresh(socket) do
    if authenticated?(socket) do
      with {:ok, organizations} <- Organizations.list_for_account(socket.assigns.actor) do
        socket
        |> assign(organizations: organizations, error: nil)
        |> load(socket.assigns.live_action, socket.assigns.params)
      end
    else
      socket |> clear_context() |> redirect(to: "/admin/sign-in")
    end
  rescue
    DBConnection.ConnectionError -> socket |> clear_context() |> assign(error: :read)
  end

  defp load(socket, :organizations, _) do
    socket = clear_context(socket)
    %{actor: actor, organizations: organizations, invite_token: token} = socket.assigns
    invitation = if is_binary(token), do: Identity.invitation_details(actor, token)
    socket = assign(socket, invitation: invitation)

    case {organizations, invitation} do
      {[%{role: :performer, id: org}], nil} ->
        case Organizations.list_branches(actor, org) do
          {:ok, [branch | _]} -> redirect(socket, to: journal_path(org, branch.id, %{}))
          _ -> socket
        end

      _ ->
        socket
    end
  end

  defp load(socket, :branches, %{"org" => raw_org}) do
    socket = clear_context(socket)

    with {:ok, organization, branches} <- context(socket, raw_org) do
      assign(socket, organization: organization, branches: branches)
    else
      _ -> unavailable(socket)
    end
  end

  defp load(socket, :journal, %{"org" => raw_org, "branch" => raw_branch} = params) do
    with {:ok, org, branches} <- context(socket, raw_org),
         {:ok, branch} <- branch_in(branches, raw_branch) do
      socket
      |> load_journal(org, branches, branch, params)
      |> clear_visit()
      |> assign(new_booking: new_booking(org, params), move: nil)
    else
      _ -> unavailable(socket)
    end
  end

  defp load(socket, :visit, %{"org" => raw_org, "id" => raw_id} = params) do
    actor = socket.assigns.actor

    with {:ok, org, branches} <- context(socket, raw_org),
         {:ok, id} <- id_param(raw_id),
         {:ok, visit} <- Visit.get(actor, org.id, id),
         %{} = branch <- Enum.find(branches, &(&1.id == visit.branch_id)),
         {:ok, history} <- history(params["tab"], actor, org.id, id),
         {:ok, payments} <- visit_payments(actor, org.id, id) do
      params = Map.put_new(params, "day", Date.to_iso8601(DateTime.to_date(visit.starts_at)))

      socket
      |> load_journal(org, branches, branch, params)
      |> assign(new_booking: nil, move: nil, visit_payments: payments)
      |> assign_visit(visit, history, params)
      |> assign_client_link(actor, org.id, visit.customer.id, params)
      |> assign(group_return: group_return(org, branch, visit, params))
      |> subscribe_visit(Visit.topic(org.id, id))
    else
      _ -> unavailable(socket)
    end
  end

  defp context(socket, raw_org) do
    with {:ok, org} <- id_param(raw_org),
         %{} = organization <- Enum.find(socket.assigns.organizations, &(&1.id == org)),
         {:ok, branches} <- Organizations.list_branches(socket.assigns.actor, org) do
      {:ok, organization, branches}
    else
      _ -> {:error, :forbidden}
    end
  end

  defp branch_in(branches, raw_branch) do
    with {:ok, id} <- id_param(raw_branch),
         %{} = branch <- Enum.find(branches, &(&1.id == id)) do
      {:ok, branch}
    else
      _ -> {:error, :forbidden}
    end
  end

  defp load_journal(socket, org, branches, branch, params) do
    actor = socket.assigns.actor
    today = branch.time_zone |> DateTime.now!() |> DateTime.to_date()
    day = selected_day(params["day"], today)

    selected = selected_statuses(params)
    scale = if params["scale"] in ~w(5 10 15), do: String.to_integer(params["scale"]), else: 15
    payments? = Journal.payment_filter_available?(actor, org.id)

    socket =
      assign(socket,
        organization: org,
        branches: branches,
        branch: branch,
        day: day,
        today: today,
        selected_statuses: selected,
        scale: scale,
        view: "day",
        rows: [],
        group_rows: [],
        performers: [],
        services: [],
        calendar_data: nil,
        feed_url:
          if(socket.assigns.organization && socket.assigns.organization.id == org.id,
            do: socket.assigns.feed_url
          ),
        feed_notice:
          if(socket.assigns.organization && socket.assigns.organization.id == org.id,
            do: socket.assigns.feed_notice
          )
      )

    with {:ok, filters} <- journal_filters(params, payments?),
         staff = filters[:performer_ids] || List.wrap(filters[:performer_id]),
         view = if(org.role == :performer, do: "day", else: staff_view(staff, params["view"])),
         first = period_start(view, day),
         {:ok, performers} <- journal_performers(actor, org, branch),
         {:ok, services} <- Catalog.branch_services(actor, org.id, branch.id),
         {:ok, rows} <- Journal.list(actor, org.id, branch.id, first, @views[view], filters),
         {:ok, group_rows} <- journal_groups(actor, org, branch, first, view, filters),
         rows = Enum.filter(rows, &(row_status(&1.booking) in selected)),
         group_rows = Enum.filter(group_rows, &(group_display_status(&1.session) in selected)),
         {:ok, calendar} <-
           calendar_data(actor, org, branch, first, view, filters, rows, group_rows) do
      assign(socket,
        filters: filters,
        period_start: first,
        view: view,
        rows: rows,
        group_rows: group_rows,
        performers: performers,
        services: services,
        calendar_data: calendar,
        feed_active?: org.role == :performer && CalendarFeed.active?(actor, org.id) == {:ok, true}
      )
    else
      {:error, :forbidden} -> assign(socket, filters: %{}, error: :access)
      {:error, :invalid_filters} -> assign(socket, filters: %{}, error: :filters)
      _ -> assign(socket, filters: %{}, error: :read)
    end
  end

  defp staff_view([_], _), do: "week"
  defp staff_view(_, "list"), do: "list"
  defp staff_view(_, _), do: "day"

  defp toggle_staff_path(org, branch, params, selected, id) do
    staff = if id in selected, do: List.delete(selected, id), else: selected ++ [id]
    query = params |> Map.delete("performer") |> Map.put("staff", Enum.join(staff, ","))
    journal_path(org, branch, Map.put(query, "view", staff_view(staff, nil)))
  end

  defp period_start("week", day), do: Date.beginning_of_week(day)
  defp period_start(_, day), do: day

  defp journal_performers(_actor, %{role: :performer}, _branch), do: {:ok, []}
  defp journal_performers(actor, org, branch), do: Journal.performers(actor, org.id, branch.id)

  defp assign_visit(socket, visit, history, params) do
    same_visit? = match?(%{id: id} when id == visit.id, socket.assigns.visit)
    tab = if params["tab"] in ["history", "notes"], do: params["tab"], else: "details"
    socket = assign(socket, visit: visit, history: history, tab: tab)

    if same_visit? do
      socket
    else
      assign(socket,
        expected: visit.revision,
        key: Workplace.random_token(),
        draft: visit.comment || "",
        saved_comment: visit.comment || "",
        visit_notice: nil,
        field_error: nil
      )
    end
  end

  defp visit_payments(actor, org, id) do
    if Journal.payment_filter_available?(actor, org),
      do: Payments.booking_details(actor, org, id),
      else: {:ok, []}
  end

  defp payment_label(:succeeded), do: "Получена"
  defp payment_label(:pending), do: "Ожидается"
  defp payment_label(:review), do: "На сверке"
  defp payment_label(:cancelled), do: "Отменена"
  defp payment_label(:failed), do: "Ошибка"
  defp payment_label(_), do: "Требуется проверка"

  defp history("history", actor, org, id), do: Journal.booking_history(actor, org, id)
  defp history(_, _, _, _), do: {:ok, []}

  defp authenticated?(socket) do
    %{actor: actor, purpose: purpose, work_token: token} = socket.assigns
    match?({:ok, %{account_id: ^actor}}, Workplace.authenticate(token, purpose))
  end

  defp unavailable(socket), do: socket |> clear_context() |> assign(error: :access)

  defp clear_context(socket) do
    socket
    |> clear_visit()
    |> assign(
      organization: nil,
      branches: [],
      branch: nil,
      rows: [],
      group_rows: [],
      invitation: nil,
      new_booking: nil,
      move: nil,
      calendar_data: nil,
      feed_url: nil,
      feed_notice: nil
    )
  end

  defp clear_visit(socket) do
    socket
    |> subscribe_visit(nil)
    |> assign(
      visit: nil,
      visit_payments: [],
      group_return: nil,
      history: [],
      tab: "details",
      expected: nil,
      key: nil,
      draft: "",
      saved_comment: "",
      visit_notice: nil,
      field_error: nil
    )
  end

  defp subscribe_visit(socket, topic) do
    if connected?(socket) && socket.assigns.topic != topic do
      if socket.assigns.topic,
        do: Phoenix.PubSub.unsubscribe(Ritmica.PubSub, socket.assigns.topic)

      if topic, do: Phoenix.PubSub.subscribe(Ritmica.PubSub, topic)
    end

    assign(socket, topic: topic)
  end

  defp selected_day(value, today) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, %Date{year: year} = date} when year in 1900..9998 -> date
      _ -> today
    end
  end

  defp selected_day(_, today), do: today

  defp visible_calendar_booking(socket, raw_id) do
    with true <- authenticated?(socket),
         %{organization: %{role: role}, visit: nil, rows: rows} when role in [:owner, :admin] <-
           socket.assigns,
         {:ok, id} <- id_param(raw_id),
         true <- Enum.any?(rows, &(&1.booking.id == id)) do
      {:ok, id}
    else
      _ -> {:error, :not_found}
    end
  end

  defp id_param(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :invalid_input}
    end
  end

  defp id_param(_), do: {:error, :invalid_input}

  defp comment_error(comment) do
    if String.length(comment) > 5000, do: "Введите не более 5000 символов."
  end

  defp journal_filters(params, payments?) do
    Enum.reduce_while(
      [
        {"performer", :performer_id},
        {"staff", :performer_ids},
        {"service", :service_id},
        {"status", :display_status},
        {"payment_status", :payment_status}
      ],
      {:ok, %{}},
      fn {param, key}, {:ok, filters} ->
        case filter_value(key, params[param], payments?) do
          {:ok, nil} ->
            {:cont, {:ok, filters}}

          {:ok, {field, value}} when key == :display_status ->
            {:cont, {:ok, Map.put(filters, field, value)}}

          {:ok, value} ->
            {:cont, {:ok, Map.put(filters, key, value)}}

          error ->
            {:halt, error}
        end
      end
    )
  end

  defp filter_value(_, value, _) when value in [nil, ""], do: {:ok, nil}

  defp filter_value(field, value, _) when field in [:performer_id, :service_id],
    do: filter_result(id_param(value))

  defp filter_value(:performer_ids, value, _)
       when is_binary(value) and byte_size(value) <= 2_000 do
    ids = value |> String.split(",") |> Enum.map(&id_param/1)

    if length(ids) <= 100 && Enum.all?(ids, &match?({:ok, _}, &1)),
      do: {:ok, ids |> Enum.map(&elem(&1, 1)) |> Enum.uniq()},
      else: {:error, :invalid_filters}
  end

  defp filter_value(:display_status, value, _) do
    case Enum.find(@statuses, &(Atom.to_string(&1) == value)) do
      nil -> {:error, :invalid_filters}
      :payment_hold -> {:ok, {:payment_hold, true}}
      status when status in [:waiting, :acknowledged, :arrived] -> {:ok, {:attendance, status}}
      status -> {:ok, {:status, status}}
    end
  end

  defp filter_value(:payment_status, value, true),
    do: filter_result(Map.fetch(@payment_filters, value))

  defp filter_value(:payment_status, _, false), do: {:error, :forbidden}

  defp filter_value(_, _, _), do: {:error, :invalid_filters}

  defp filter_result({:ok, value}), do: {:ok, value}
  defp filter_result(_), do: {:error, :invalid_filters}

  defp selected_statuses(params) do
    case params["statuses"] || params["status"] do
      nil ->
        @journal_statuses

      value when is_binary(value) ->
        names = String.split(value, ",")
        Enum.filter(@journal_statuses, &(to_string(&1) in names))

      _ ->
        []
    end
  end

  defp journal_params(assigns) do
    %{"day" => Date.to_iso8601(assigns.day), "view" => assigns.view}
    |> maybe_param(
      "staff",
      assigns.filters[:performer_ids] && Enum.join(assigns.filters.performer_ids, ",")
    )
    |> maybe_param(
      "scale",
      if(assigns.params["scale"] in ~w(5 10 15), do: assigns.params["scale"])
    )
    |> maybe_param(
      "statuses",
      if(is_binary(assigns.params["statuses"]), do: assigns.params["statuses"])
    )
    |> maybe_param("service", assigns.filters[:service_id])
    |> maybe_param(
      "status",
      assigns.filters[:attendance] || assigns.filters[:status] ||
        (assigns.filters[:payment_hold] && :payment_hold)
    )
    |> maybe_param(
      "color",
      if(color_mode(assigns.params["color"]) != "status", do: assigns.params["color"])
    )
    |> maybe_param("performer", assigns.filters[:performer_id])
    |> maybe_param("payment_status", assigns.filters[:payment_status])
    |> maybe_param("from_client", assigns.params["from_client"])
    |> maybe_param("from_group", assigns.params["from_group"])
  end

  defp maybe_param(params, _, nil), do: params
  defp maybe_param(params, key, value), do: Map.put(params, key, to_string(value))

  defp journal_path(org, branch, params),
    do:
      path(
        "/admin/organizations/#{org}/branches/#{branch}/journal",
        params,
        @journal_params ++ @new_params
      )

  defp visit_path(org, id, params),
    do:
      path("/admin/organizations/#{org}/visits/#{id}", params, [
        "tab",
        "from_client",
        "from_group" | @journal_params
      ])

  defp group_return(
         org,
         branch,
         %{session_id: id, starts_at: starts},
         %{"from_group" => origin} = params
       )
       when not is_nil(id) and origin in ["1", "journal"] do
    context = Map.put_new(Map.take(params, @journal_params), "day", DateTime.to_date(starts))

    if origin == "journal",
      do: GroupsLive.from_journal(org.id, branch.id, id, context),
      else: GroupsLive.session_path(org.id, branch.id, id, Map.take(context, ["day"]))
  end

  defp group_return(_, _, _, _), do: nil

  defp assign_client_link(socket, actor, org, customer_id, params) do
    case Ritmica.Customers.get(actor, org, customer_id) do
      {:ok, customer} ->
        client_path =
          OperationsLive.path(org, :clients, customer.branch_id, %{"client" => customer_id})

        return_path = if id_param(params["from_client"]) == {:ok, customer_id}, do: client_path
        assign(socket, client_path: client_path, client_return: return_path)

      _ ->
        assign(socket, client_path: nil, client_return: nil)
    end
  end

  defp path(base, params, fields) do
    query =
      params
      |> Map.take(fields)
      |> Enum.filter(fn {_, value} ->
        (is_binary(value) && value != "") || is_struct(value, Date)
      end)
      |> URI.encode_query()

    if query == "", do: base, else: base <> "?" <> query
  end

  defp new_booking(%{role: role}, %{"new" => "1"} = params) when role != :performer,
    do: %{
      "local" => params["starts"],
      "performer" => params["staff_id"],
      "kind" => params["kind"]
    }

  defp new_booking(_, _), do: nil

  defp journal_groups(actor, org, branch, day, view, filters) do
    if GroupsLive.enabled?(org) and !Map.has_key?(filters, :status) and
         !Map.has_key?(filters, :payment_status) do
      Journal.sessions(
        actor,
        org.id,
        branch.id,
        day,
        @views[view],
        Map.take(filters, [:performer_id, :performer_ids, :service_id])
      )
    else
      {:ok, []}
    end
  end

  defp calendar_data(_, %{role: :performer}, _, _, _, _, _, _), do: {:ok, nil}

  defp calendar_data(actor, org, branch, day, view, filters, rows, groups) do
    with {:ok, %{people: people, windows: windows, working_windows: working_windows}} <-
           calendar_windows(actor, org, branch, day, view, filters) do
      people =
        if view == "list",
          do: [],
          else:
            Enum.uniq_by(
              people ++
                Enum.map(rows, & &1.performer) ++
                Enum.map(groups, &%{id: &1.session.performer_id, name: &1.trainer}),
              & &1.id
            )

      now = DateTime.utc_now()
      today = now |> DateTime.shift_zone!(branch.time_zone) |> DateTime.to_date()

      {:ok,
       %{
         branch: branch.id,
         day: Date.to_iso8601(day),
         view: view,
         step: branch.booking_step_minutes,
         earliest:
           calendar_time(DateTime.add(now, branch.booking_notice_minutes, :minute), branch),
         lastDay: Date.to_iso8601(Date.add(today, branch.booking_horizon_days)),
         resources: Enum.map(people, &%{id: to_string(&1.id), title: &1.name}),
         workingWindows: Enum.map(working_windows, &calendar_window(&1, branch)),
         windows:
           Enum.map(windows, fn window ->
             Map.merge(calendar_window(window, branch), %{
               display: "background",
               backgroundColor: "var(--surface)"
             })
           end),
         events:
           Enum.map(standalone_rows(rows, groups), fn %{booking: b, customer: c, performer: p} ->
             status = row_status(b)

             %{
               id: to_string(b.id),
               resourceId: to_string(p.id),
               start: calendar_time(b.starts_at, branch),
               end: calendar_time(b.ends_at, branch),
               title: "#{c.name} · #{b.terms["service_name"]}",
               startEditable:
                 view != "list" && b.status == :confirmed && !b.payment_hold &&
                   is_nil(b.session_id),
               extendedProps: %{
                 start: calendar_time(b.starts_at, branch),
                 status: status,
                 label: status_label(status),
                 customer: c.name,
                 service: b.terms["service_name"],
                 performer: p.name,
                 performer_id: p.id,
                 service_id: b.service_id
               }
             }
           end) ++ Enum.map(groups, &group_event(&1, branch))
       }}
    end
  end

  defp standalone_rows(rows, groups) do
    session_ids = MapSet.new(groups, & &1.session.id)
    Enum.reject(rows, &MapSet.member?(session_ids, &1.booking.session_id))
  end

  defp group_display_status(session),
    do: if(session.cancelled_at, do: :cancelled, else: :confirmed)

  defp group_event(%{session: session, service: service, trainer: trainer} = row, branch) do
    status = group_display_status(session)

    %{
      id: "group-#{session.id}",
      resourceId: to_string(session.performer_id),
      start: calendar_time(session.starts_at, branch),
      end: calendar_time(session.ends_at, branch),
      title: service,
      startEditable: false,
      extendedProps: %{
        start: calendar_time(session.starts_at, branch),
        status: status,
        label: group_status(row),
        customer: service,
        service: "Групповое занятие",
        service_id: session.service_id,
        performer: trainer,
        performer_id: session.performer_id
      }
    }
  end

  defp group_status(%{session: %{cancelled_at: timestamp}}) when not is_nil(timestamp),
    do: "Отменено"

  defp group_status(%{session: session, remaining: remaining}),
    do: "#{session.capacity - remaining} / #{session.capacity} мест"

  defp calendar_window(window, branch) do
    %{
      resourceId: to_string(window.performer_id),
      start: calendar_time(window.from, branch),
      end: calendar_time(window.to, branch)
    }
  end

  defp calendar_windows(_, _, _, _, "list", _),
    do: {:ok, %{people: [], windows: [], working_windows: []}}

  defp calendar_windows(actor, org, branch, day, view, filters),
    do: Journal.free_windows(actor, org.id, branch.id, day, period_size(view), filters)

  # EventCalendar receives branch wall time on a UTC axis. The server resolves new
  # local selections against the IANA zone and offers distinct offsets at DST folds.
  defp calendar_time(datetime, branch),
    do: local(datetime, branch.time_zone, "%Y-%m-%dT%H:%M:%SZ")

  defp color_mode(value) when value in @colors, do: value
  defp color_mode(_), do: "status"

  defp controls_context(assigns) do
    Map.take(assigns, [
      :actor,
      :work_token,
      :purpose,
      :organization,
      :branch,
      :day,
      :performers,
      :services,
      :visit
    ])
  end

  defp local(time, zone, format),
    do: time |> DateTime.shift_zone!(zone) |> Calendar.strftime(format)

  @month_names ~w(января февраля марта апреля мая июня июля августа сентября октября ноября декабря)
  @weekday_names ~w(понедельник вторник среда четверг пятница суббота воскресенье)

  defp period_label("week", day) do
    first = period_start("week", day)
    last = Date.add(first, 6)
    from = if first.month == last.month, do: first.day, else: date_caption(first)
    "#{from} – #{date_caption(last)}"
  end

  defp period_label(_, day),
    do: "#{date_caption(day)}, #{Enum.at(@weekday_names, Date.day_of_week(day) - 1)}"

  defp date_caption(day), do: "#{day.day} #{Enum.at(@month_names, day.month - 1)}"

  defp compact_period_label("week", day) do
    first = period_start("week", day)
    "#{Calendar.strftime(first, "%d.%m")}–#{Calendar.strftime(Date.add(first, 6), "%d.%m")}"
  end

  defp compact_period_label(_, day), do: Calendar.strftime(day, "%d.%m")

  defp shift_path(org, branch, day, selected_staff) do
    params = %{"day" => day, "add_shift" => "1"}

    params =
      case selected_staff do
        [id] -> Map.put(params, "performer", id)
        _ -> params
      end

    RitmicaWeb.StudioLive.path(org, "schedule", branch, params)
  end

  defp journal_icon(assigns) do
    ~H"""
    <svg width="16" height="16" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <use href={"/work-assets/vendor/lucide.svg#" <> @name} />
    </svg>
    """
  end

  defp period_size("week"), do: 7
  defp period_size(_), do: 1

  defp row_status(%{payment_hold: true}), do: :payment_hold
  defp row_status(%{status: :confirmed, attendance: attendance}), do: attendance
  defp row_status(%{status: status}), do: status

  defp status_label(:waiting), do: "Ожидается"
  defp status_label(:acknowledged), do: "Подтвердил"
  defp status_label(:arrived), do: "Пришёл"
  defp status_label(:payment_hold), do: "Ожидает оплаты"
  defp status_label(:confirmed), do: "Подтверждён"
  defp status_label(:completed), do: "Завершён"
  defp status_label(:cancelled), do: "Отменён"
  defp status_label(:no_show), do: "Неявка"
  defp status_label(:rescheduled), do: "Перенесён"

  defp event_label(:attendance_corrected), do: "Результат посещения исправлен"
  defp event_label(:comment_changed), do: "Комментарий изменён"
  defp event_label(:attendance_changed), do: "Отметка посещения изменена"
  defp event_label(:confirmed), do: "Запись подтверждена"
  defp event_label(:completed), do: "Визит завершён"
  defp event_label(:cancelled), do: "Запись отменена"
  defp event_label(:no_show), do: "Неявка"
  defp event_label(:rescheduled), do: "Запись перенесена"
  defp event_label(:refund_started), do: "Возврат начат"
  defp event_label(:refund_completed), do: "Возврат выполнен"
end
