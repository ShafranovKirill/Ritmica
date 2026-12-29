defmodule RitmicaWeb.JournalMove do
  import RitmicaWeb.JournalMove.MoveProposal
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent
  import RitmicaWeb.WorkplaceScope, only: [authenticated?: 1, id_param: 1]

  alias Ritmica.Scheduling.JournalSync

  @impl true
  def update(assigns, socket) do
    move =
      if socket.assigns[:params] == assigns.params &&
           socket.assigns[:organization] == assigns.organization &&
           socket.assigns[:performers] == assigns.performers,
         do: socket.assigns[:move]

    {:ok, socket |> assign(assigns) |> assign(move: move)}
  end

  @impl true
  def handle_event(
        "calendar-move",
        %{"id" => raw, "starts" => wall, "staff_id" => person} = payload,
        socket
      ) do
    with true <- authenticated?(socket),
         nil <- socket.assigns.move,
         {:ok, staff} <- id_param(person),
         true <- is_binary(wall) do
      move =
        case preview_drop(socket.assigns, raw, staff, wall, payload["space_id"]) do
          {:ok, proposal} -> proposal
          {:error, error} -> %{id: raw, error: error}
        end

      {:noreply, assign(socket, move: move)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("cancel-move", _, socket), do: {:noreply, assign(socket, move: nil)}

  def handle_event("confirm-move", %{"key" => key}, socket) do
    with true <- authenticated?(socket),
         %{key: ^key} = move <- socket.assigns.move do
      %{actor: actor, organization: org} = socket.assigns

      case Ritmica.Scheduling.confirm_move(actor, org.id, move) do
        {:ok, %{id: id}} ->
          send(self(), {:journal_session_moved, id})
          {:noreply, assign(socket, move: nil)}

        {:ok, [id]} ->
          Phoenix.PubSub.broadcast(
            Ritmica.PubSub,
            JournalSync.visit_topic(org.id, move.id),
            :visit_changed
          )

          send(self(), {:journal_moved, id})
          {:noreply, assign(socket, move: nil)}

        {:error, reason} ->
          send(self(), :visit_changed)
          {:noreply, assign(socket, move: %{id: move.id, error: error(reason)})}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  def error({:space, message}), do: message

  def error({:stale, _}),
    do: gettext("Запись изменилась. Проверьте её в журнале и повторите перенос.")

  def error(:stale_selection),
    do: gettext("Занятие изменилось. Проверьте его в журнале и повторите перенос.")

  def error({:unavailable, _}), do: gettext("Это время уже занято. Выберите другой интервал.")

  def error(:payment_adjustment_required),
    do: gettext("Условия оплаты изменятся. Выберите равнозначную запись.")

  def error(:payment_pending), do: gettext("Дождитесь сверки платежа и повторите перенос.")

  def error(_),
    do: gettext("Перенос не выполнен. Проверьте доступность времени и состояние записи.")

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id}><RitmicaWeb.WorkplaceControls.dialog :if={@move} id="journal-move-confirm" data-booking={@move[:id]} class="journal-move-confirm" phx-hook="JournalMoveConfirm"
      phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")} aria-labelledby="journal-move-title">
      <h2 id="journal-move-title">{if @move[:error], do: gettext("Не удалось перенести запись"), else: gettext("Перенести запись?")}</h2>
      <%= if @move[:error] do %>
        <p role="alert">{@move.error}</p>
      <% else %>
        <p>{Enum.join(Enum.reject([@move.customer, @move.service], &(&1 in [nil, ""])), " · ")}</p>
        <dl>
          <div :for={{label, value} <- [{gettext("Было"), @move.original}, {gettext("Станет"), @move.target}]}>
            <dt>{label}</dt><dd><strong>{value.time}</strong><span>{value.performer}</span><span :if={value.room}>{value.room}</span></dd>
          </div>
        </dl>
      <% end %>
      <footer>
        <RitmicaWeb.WorkplaceControls.button id="journal-move-cancel" autofocus variant="outline" type="button" phx-target={@myself} phx-click="cancel-move">{if @move[:error], do: gettext("Закрыть"), else: gettext("Отмена")}</RitmicaWeb.WorkplaceControls.button>
        <RitmicaWeb.WorkplaceControls.button :if={!@move[:error]} variant="primary" type="button" phx-target={@myself} phx-click="confirm-move" phx-value-key={@move.key} phx-disable-with={gettext("Переносим…")}>{gettext("Перенести")}</RitmicaWeb.WorkplaceControls.button>
      </footer>
    </RitmicaWeb.WorkplaceControls.dialog></div>
    """
  end
end
