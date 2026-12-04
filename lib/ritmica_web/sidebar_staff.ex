defmodule RitmicaWeb.SidebarStaff do
  use Phoenix.LiveComponent
  alias Ritmica.{Scheduling, Workplace}
  alias Ritmica.Scheduling.{Calendar, Journal}

  @months ~w(Январь Февраль Март Апрель Май Июнь Июль Август Сентябрь Октябрь Ноябрь Декабрь)

  @impl true
  def mount(socket), do: {:ok, assign(socket, person: nil, notice: nil, error: nil)}

  @impl true
  def update(assigns, socket) do
    people =
      case assigns.performers do
        nil ->
          case Journal.performers(assigns.actor, assigns.org, assigns.branch.id) do
            {:ok, list} -> list
            _ -> []
          end

        list ->
          list
      end

    {:ok, socket |> assign(assigns) |> assign(:people, people)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class={["work-nav-group", @active && "is-active"]}>
      <details open={@active} id={@id} phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}>
        <summary class="work-nav-item" data-tooltip="Сотрудники" aria-label="Сотрудники">
          <.icon name="users-round" /><span class="work-nav-label">Сотрудники</span><.icon name="chevron-down" />
        </summary>
        <div class="work-nav-children">
          <span :if={@people == []} class="work-hint">Нет сотрудников</span>
          <div :for={person <- @people} class="sidebar-person">
            <.link navigate={week_path(@journal, person.id, @day)}>{person.name}</.link>
            <button type="button" class="sidebar-person-more" id={"staff-more-#{person.id}"}
              popovertarget={"staff-actions-#{person.id}"} aria-label={"Действия · " <> person.name}>
              <svg width="18" height="18" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">
                <circle cx="5" cy="12" r="1.8" /><circle cx="12" cy="12" r="1.8" /><circle cx="19" cy="12" r="1.8" />
              </svg>
            </button>
            <div class="sidebar-person-actions" id={"staff-actions-#{person.id}"} popover="auto"
              role="group" aria-label={"Действия · " <> person.name}>
              <.link navigate={"/admin/organizations/#{@org}/branches/#{@branch.id}/work-schedule?staff=#{person.id}"}>Открыть график</.link>
              <.link navigate={"/admin/organizations/#{@org}/branches/#{@branch.id}/staff/#{person.id}"}>Карточка сотрудника</.link>
              <button type="button" id={"workdays-#{person.id}"} popovertarget={"staff-actions-#{person.id}"} popovertargetaction="hide"
                phx-click="open" phx-target={@myself} phx-value-id={person.id}>Добавить рабочие дни</button>
            </div>
          </div>
        </div>
      </details>
      <p :if={@notice} role="status" class="work-hint">{@notice}</p>
      <dialog :if={@person} open id="workdays-dialog" phx-hook="GroupSheet" class="work-card journal-sale-dialog workdays-dialog"
        aria-labelledby="workdays-title" data-return-focus={"staff-more-#{@person.id}"}>
        <div class="sale-heading">
          <h2 id="workdays-title">Добавить рабочие дни</h2>
          <button type="button" data-group-close aria-label="Закрыть" class="journal-control journal-icon-control" phx-click="close" phx-target={@myself}>×</button>
        </div>
        <strong>{@person.name}</strong>
        <div class="workdays-month">
          <button type="button" aria-label="Предыдущий месяц" phx-click="month" phx-value-by="-1" phx-target={@myself}>‹</button>
          <span>{month_name(@month)} {@month.year}</span>
          <button type="button" aria-label="Следующий месяц" phx-click="month" phx-value-by="1" phx-target={@myself}>›</button>
        </div>
        <div class="workdays-grid">
          <small :for={label <- ~w(Пн Вт Ср Чт Пт Сб Вс)}>{label}</small>
          <button :for={date <- Date.range(@month, Date.end_of_month(@month))} type="button"
            data-tooltip={if Enum.any?(Calendar.effective_rules(@rules, date), &(&1.kind == :shift)), do: "Есть рабочие часы"}
            style={if date.day == 1, do: "grid-column-start:#{Date.day_of_week(date)}"}
            aria-label={Date.to_iso8601(date)} aria-pressed={to_string(MapSet.member?(@selected, date))}
            disabled={!Calendar.workday_available?(@rules, date)} phx-click="day" phx-value-date={date} phx-target={@myself}>{date.day}</button>
        </div>
        <form phx-submit="save" phx-target={@myself} class="work-stack">
          <div class="workdays-hours">
            <label class="work-field">Начало<input type="time" name="starts" value="09:00" required /></label>
            <label class="work-field">Окончание<input type="time" name="ends" value="18:00" required /></label>
          </div>
          <p :if={@error} role="alert" class="work-alert work-alert-error">{@error}</p>
          <button class="work-button work-primary" disabled={MapSet.size(@selected) == 0} phx-disable-with="Сохраняем…">
            Сохранить{if MapSet.size(@selected) > 0, do: " · #{MapSet.size(@selected)}"}
          </button>
        </form>
      </dialog>
    </div>
    """
  end

  defp icon(assigns) do
    ~H"""
    <svg class="work-nav-icon" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.7" aria-hidden="true">
      <use href={"/work-assets/vendor/lucide.svg#" <> @name} />
    </svg>
    """
  end

  defp week_path(journal, id, day) do
    uri = URI.parse(journal)

    params =
      URI.decode_query(uri.query || "")
      |> Map.delete("performer")
      |> Map.merge(%{"staff" => id, "day" => day, "view" => "week"})

    URI.to_string(%{uri | query: URI.encode_query(params)})
  end

  defp month_name(month), do: Enum.at(@months, month.month - 1)

  @impl true
  def handle_event("open", %{"id" => id}, socket) do
    a = socket.assigns

    with %{id: pid} = person <- Enum.find(a.people, &(to_string(&1.id) == id)),
         {:ok, rules} <- Scheduling.list_rules(a.actor, a.org, a.branch.id, pid) do
      {:noreply,
       assign(socket,
         person: person,
         rules: rules,
         month: Date.beginning_of_month(a.day),
         selected: MapSet.new(),
         error: nil,
         notice: nil
       )}
    else
      _ -> {:noreply, assign(socket, notice: "Не удалось открыть график сотрудника.")}
    end
  end

  def handle_event("close", _, socket), do: {:noreply, assign(socket, person: nil)}

  def handle_event("month", %{"by" => by}, socket) when by in ["1", "-1"] do
    {:noreply,
     assign(socket, :month, Date.shift(socket.assigns.month, month: String.to_integer(by)))}
  end

  def handle_event("day", %{"date" => value}, socket) do
    with {:ok, day} <- Date.from_iso8601(value),
         true <- Calendar.workday_available?(socket.assigns.rules, day) do
      days = socket.assigns.selected

      {:noreply,
       assign(
         socket,
         :selected,
         if(MapSet.member?(days, day), do: MapSet.delete(days, day), else: MapSet.put(days, day))
       )}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("save", %{"starts" => starts, "ends" => ends}, socket) do
    a = socket.assigns
    actor = a.actor

    with %{id: pid} <- a.person,
         {:ok, %{account_id: ^actor}} <- Workplace.authenticate(a.work_token, "staff"),
         {:ok, from} <- Time.from_iso8601(starts <> ":00"),
         {:ok, to} <- Time.from_iso8601(ends <> ":00"),
         :lt <- Time.compare(from, to),
         {:ok, _} <-
           Scheduling.add_workdays(
             actor,
             a.org,
             a.branch.id,
             pid,
             MapSet.to_list(a.selected),
             from,
             to
           ) do
      day = Enum.min(a.selected, Date)
      {:noreply, push_navigate(socket, to: week_path(a.journal, pid, day))}
    else
      order when order in [:eq, :gt] ->
        {:noreply, assign(socket, error: "Окончание должно быть позже начала.")}

      _ ->
        {:noreply,
         assign(socket, error: "Не удалось добавить дни. Проверьте даты и доступ к расписанию.")}
    end
  end
end
