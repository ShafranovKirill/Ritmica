defmodule RitmicaWeb.WorkplaceLive do
  @moduledoc false
  use Phoenix.LiveView, log: false

  alias Ritmica.{Organizations, Workplace}
  alias Ritmica.Scheduling.{Journal, Visit}
  alias RitmicaWeb.WorkplaceAuth

  @views %{"day" => :day, "week" => :week, "list" => :list}

  @payment_options [
    {"unpaid", "К оплате"},
    {"pending", "В обработке"},
    {"paid", "Оплачено / покрыто"}
  ]
  @payment_filters Map.new(@payment_options, fn {value, _label} ->
                     {value, String.to_atom(value)}
                   end)

  @impl true
  def mount(_params, session, socket) do
    {:ok,
     assign(socket,
       topic: nil,
       payment_options: @payment_options,
       data: nil,
       params: %{},
       visit: nil,
       notice: nil,
       expected: nil,
       key: nil,
       draft: nil,
       pending_invite?: is_binary(session["workplace_invite"])
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, socket |> assign(params: params, notice: nil) |> refresh()}
  end

  @impl true
  def handle_event("save-comment", params, socket) do
    case {authenticated?(socket), socket.assigns} do
      {true, %{live_action: :visit, visit: %{id: id}, org: org, actor: actor}} ->
        with %{"revision" => expected, "key" => key, "comment" => comment} <- params,
             {:ok, revision} <- id_param(expected) do
          save_comment(socket, actor, org, id, revision, key, comment)
        else
          _ -> {:noreply, assign(socket, notice: "Проверьте поля формы.")}
        end

      _ ->
        {:noreply, refresh(socket)}
    end
  end

  def handle_event("apply-to-current", %{"comment" => comment}, socket) do
    socket = refresh(socket)

    case socket.assigns.visit do
      %{revision: revision} ->
        {:noreply,
         socket
         |> assign(expected: revision, key: Workplace.random_token(), draft: comment, notice: nil)
         |> push_event("visit:rebase", %{})}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, refresh(socket)}

  @impl true
  def handle_info(message, socket) when message in [:visit_changed, :workplace_access_changed],
    do: {:noreply, refresh(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <header>
      <a href={WorkplaceAuth.prefix(@purpose)}>Ritmica</a>
      <form method="post" action={WorkplaceAuth.prefix(@purpose) <> "/sign-out"}>
        <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
        <button>Выйти</button>
      </form>
    </header>
    <main>
      <p :if={@notice} role="status">{@notice}</p>

      <section :if={@live_action == :organizations && @data}>
        <h1>Организации</h1>
        <ul>
          <li :for={org <- @data}>
            <.link navigate={"/admin/organizations/#{org.id}"}>{org.name}</.link>
          </li>
        </ul>
        <form method="post" action="/admin/invitation">
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <input :if={@pending_invite?} type="hidden" name="invite" value="" />
          <label :if={!@pending_invite?}>Токен приглашения <input name="invite" required /></label>
          <button>Принять приглашение</button>
        </form>
      </section>

      <section :if={@live_action == :operator && @data}>
        <h1>Подключения</h1>
        <ul><li :for={org <- @data}>{org.name}</li></ul>
      </section>

      <section :if={@live_action == :branches && @data}>
        <h1>Филиалы</h1>
        <ul>
          <li :for={branch <- @data}>
            <.link navigate={journal_path(@org, branch.id, %{})}>{branch.name}</.link>
          </li>
        </ul>
      </section>

      <section :if={@live_action == :journal && @data}>
        <h1>Журнал</h1>
        <nav aria-label="Вид журнала">
          <.link :for={{name, label} <- [{"day", "День"}, {"week", "Неделя"}, {"list", "Список"}]}
            patch={journal_path(@org, @branch.id, Map.put(@params, "view", name))}>{label}</.link>
        </nav>
        <form method="get" action={journal_path(@org, @branch.id, %{})}>
          <input type="hidden" name="view" value={@view} />
          <label>Дата <input type="date" name="day" value={Date.to_iso8601(@day)} required /></label>
          <label :if={@payment_filter_available?}>
            Оплата
            <select name="payment_status">
              <option value="">Все</option>
              <option :for={{value, label} <- @payment_options} value={value}
                selected={@params["payment_status"] == value}>{label}</option>
            </select>
          </label>
          <button>Показать</button>
        </form>
        <ul>
          <li :for={row <- @data}>
            <.link navigate={visit_path(@org, row.booking.id, Map.merge(@params, %{"day" => Date.to_iso8601(@day), "view" => @view}))}>
              {local_time(row.booking.starts_at, @branch.time_zone)} · {row.customer.name} · {row.performer.name}
            </.link>
          </li>
        </ul>
      </section>

      <section :if={@live_action == :visit && @visit}>
        <h1>Визит</h1>
        <p>{@visit.customer.name} · {@visit.service} · {@visit.performer.name}</p>
        <p>{Calendar.strftime(@visit.starts_at, "%d.%m.%Y %H:%M")} · {@visit.timezone}</p>
        <.link navigate={journal_path(@org, @visit.branch_id, @params)}>Вернуться в журнал</.link>
        <nav aria-label="Карточка визита">
          <.link patch={visit_path(@org, @visit.id, Map.delete(@params, "tab"))}>Визит</.link>
          <.link patch={visit_path(@org, @visit.id, Map.put(@params, "tab", "history"))}>История</.link>
        </nav>
        <div hidden={@params["tab"] == "history"}>
          <form :if={@visit.can_edit_comment} id={"visit-comment-#{@visit.id}"}
            data-draft={"ritmica/work/#{@actor}/#{@org}/#{@visit.id}"}
            phx-hook="CommentDraft" phx-submit="save-comment">
            <input type="hidden" name="revision" value={@expected} />
            <input type="hidden" name="key" value={@key} />
            <label>Комментарий <textarea name="comment" maxlength="5000">{@draft}</textarea></label>
            <p :if={@expected != @visit.revision}>Текущий комментарий: {@visit.comment}</p>
            <button type="submit">Сохранить</button>
            <button :if={@expected != @visit.revision} type="button" data-rebase-comment>Применить к актуальной версии</button>
          </form>
          <p :if={!@visit.can_edit_comment}>{@visit.comment}</p>
        </div>
        <ul :if={@params["tab"] == "history" && @data}>
          <li :for={event <- @data}>
            {local_time(event.inserted_at, @visit.timezone)} · {event_label(event.kind)}
          </li>
        </ul>
      </section>
    </main>
    """
  end

  defp save_comment(socket, actor, org, id, revision, key, comment) do
    case Visit.change_comment(actor, org, id, revision, key, comment) do
      {:ok, _} ->
        socket = socket |> assign(visit: nil, notice: "Комментарий сохранён.") |> refresh()

        {:noreply,
         push_event(socket, "visit:saved", %{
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
           notice: "Визит изменился. Проверьте актуальную версию."
         )
         |> refresh()}

      {:error, error} when error in [:forbidden, :not_found] ->
        {:noreply, unavailable(socket)}

      {:error, _} ->
        {:noreply, assign(socket, notice: "Комментарий не сохранён. Проверьте данные визита.")}
    end
  end

  defp refresh(socket) do
    if authenticated?(socket) do
      load(socket, socket.assigns.live_action, socket.assigns.params)
    else
      socket
      |> unavailable()
      |> redirect(to: WorkplaceAuth.prefix(socket.assigns.purpose) <> "/sign-in")
    end
  end

  defp load(socket, :organizations, _) do
    {:ok, organizations} = Organizations.list_for_account(socket.assigns.actor)

    case {organizations, socket.assigns.pending_invite?} do
      {[%{role: :performer, id: org}], false} ->
        case Organizations.list_branches(socket.assigns.actor, org) do
          {:ok, [branch | _]} -> push_navigate(socket, to: journal_path(org, branch.id, %{}))
          _ -> assign(socket, data: organizations)
        end

      _ ->
        assign(socket, data: organizations)
    end
  end

  defp load(socket, :operator, _) do
    case Organizations.list_for_operator(socket.assigns.actor) do
      {:ok, organizations} -> assign(socket, data: organizations)
      _ -> unavailable(socket)
    end
  end

  defp load(socket, :branches, %{"org" => raw_org}) do
    with {:ok, org} <- id_param(raw_org),
         {:ok, branches} <- Organizations.list_branches(socket.assigns.actor, org) do
      assign(socket, org: org, data: branches)
    else
      _ -> unavailable(socket)
    end
  end

  defp load(socket, :journal, %{"org" => raw_org, "branch" => raw_branch} = params) do
    view = if Map.has_key?(@views, params["view"]), do: params["view"], else: "day"

    with {:ok, org} <- id_param(raw_org),
         {:ok, branch_id} <- id_param(raw_branch),
         {:ok, branch} <- Organizations.get_branch(socket.assigns.actor, org, branch_id),
         {:ok, now} <- DateTime.now(branch.time_zone),
         day = selected_day(params["day"], now),
         {:ok, filters} <- journal_filters(params["payment_status"]),
         {:ok, rows} <-
           Journal.list(socket.assigns.actor, org, branch_id, day, @views[view], filters) do
      assign(socket,
        org: org,
        branch: branch,
        day: day,
        view: view,
        data: rows,
        payment_filter_available?: Journal.payment_filter_available?(socket.assigns.actor, org)
      )
    else
      _ -> unavailable(socket)
    end
  end

  defp load(socket, :visit, %{"org" => raw_org, "id" => raw_id} = params) do
    actor = socket.assigns.actor

    with {:ok, org} <- id_param(raw_org),
         {:ok, id} <- id_param(raw_id),
         {:ok, visit} <- Visit.get(actor, org, id),
         {:ok, history} <- history(params["tab"], actor, org, id) do
      same_visit? = match?(%{id: ^id}, socket.assigns.visit)

      socket
      |> subscribe_visit(Visit.topic(org, id))
      |> assign(org: org, visit: visit, data: history)
      |> then(fn socket ->
        if same_visit?,
          do: socket,
          else:
            assign(socket,
              expected: visit.revision,
              key: Workplace.random_token(),
              draft: visit.comment
            )
      end)
    else
      _ -> unavailable(socket)
    end
  end

  defp history("history", actor, org, id), do: Journal.booking_history(actor, org, id)
  defp history(_, _, _, _), do: {:ok, nil}

  defp authenticated?(socket) do
    %{actor: actor, purpose: purpose, work_token: token} = socket.assigns
    match?({:ok, %{account_id: ^actor}}, Workplace.authenticate(token, purpose))
  end

  defp unavailable(socket) do
    socket
    |> subscribe_visit(nil)
    |> assign(
      visit: nil,
      data: nil,
      draft: nil,
      expected: nil,
      key: nil,
      notice: "Объект недоступен."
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

  defp selected_day(value, now) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, %Date{year: year} = date} when year in 1900..9998 -> date
      _ -> DateTime.to_date(now)
    end
  end

  defp selected_day(_, now), do: DateTime.to_date(now)

  defp id_param(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :invalid_input}
    end
  end

  defp id_param(_), do: {:error, :invalid_input}

  defp journal_filters(value) when value in [nil, ""], do: {:ok, %{}}

  defp journal_filters(value) do
    case Map.fetch(@payment_filters, value) do
      {:ok, status} -> {:ok, %{payment_status: status}}
      :error -> {:error, :invalid_filters}
    end
  end

  defp journal_path(org, branch, params),
    do:
      path(
        "/admin/organizations/#{org}/branches/#{branch}/journal",
        params,
        ~w(day view payment_status)
      )

  defp visit_path(org, id, params),
    do: path("/admin/organizations/#{org}/visits/#{id}", params, ~w(day view tab payment_status))

  defp path(base, params, fields) do
    case URI.encode_query(Map.take(params, fields)) do
      "" -> base
      query -> base <> "?" <> query
    end
  end

  defp local_time(time, zone) do
    time |> DateTime.shift_zone!(zone) |> Calendar.strftime("%d.%m.%Y %H:%M")
  end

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
