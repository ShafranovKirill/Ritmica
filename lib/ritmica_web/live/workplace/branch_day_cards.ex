defmodule RitmicaWeb.BranchDayCards do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  alias RitmicaWeb.{GroupNavigation, JournalPaths, OperationsNavigation, TableLinks}

  attr(:widget, :string, required: true)
  attr(:blocks, :map, required: true)
  attr(:scope, :map, required: true)

  def card(assigns) do
    {key, id, label} =
      case assigns.widget do
        "metrics" -> {:metrics, "day-metrics", gettext("Индивидуальные визиты за сегодня")}
        "visits" -> {:visits, "day-visits", gettext("Индивидуальные визиты")}
        "groups" -> {:groups, "day-upcoming", gettext("Ближайшие занятия")}
        "waitlist" -> {:waitlist, "day-waitlist", gettext("Лист ожидания")}
      end

    assigns = assign(assigns, id: id, label: label, result: assigns.blocks[key])

    ~H"""
    <section :if={@result} id={@id} class={["branch-day-card", @widget == "metrics" && "branch-day-summary"]} aria-labelledby={@id <> "-title"}>
      <h2 id={@id <> "-title"}>{@label}</h2>
      <%= case @result do %>
        <% :error -> %>
          <p role="alert">{gettext("Не удалось загрузить данные.")}</p>
          <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" phx-click="retry-block" phx-value-block={@widget}>{gettext("Повторить")}</RitmicaWeb.WorkplaceControls.button>
        <% {:ok, rows} -> %>
          <.body kind={@widget} rows={rows} scope={@scope} />
      <% end %>
    </section>
    """
  end

  defp body(%{kind: "metrics"} = assigns) do
    ~H"""
    <dl class="branch-day-numbers">
      <div :for={{label, value} <- [
        {gettext("Всего без отмен"), @rows.total},
        {gettext("Предстоят"), @rows.upcoming},
        {gettext("Визиты засчитаны"), @rows.arrived},
        {gettext("Идут сейчас"), @rows.pending},
        {gettext("Неявки"), @rows.absent}
      ]}>
        <dt>{label}</dt><dd>{value}</dd>
      </div>
    </dl>
    """
  end

  defp body(%{kind: "visits"} = assigns) do
    ~H"""
    <p :if={@rows.pending == [] && @rows.upcoming == []} class="ritmica-empty-inline branch-day-empty">
      {gettext("Сегодня нет текущих и предстоящих визитов.")}
    </p>
    <div :for={{label, visits} <- [{gettext("Идут сейчас"), @rows.pending}, {gettext("Ближайшие визиты"), @rows.upcoming}]} :if={visits != []} class="branch-day-slice">
      <RitmicaWeb.DataTable.table class="branch-day-table">
        <caption>{label}</caption>
        <thead><tr><th scope="col">{gettext("Время")}</th><th scope="col">{gettext("Клиент")}</th><th scope="col">{gettext("Услуга")}</th><th scope="col">{gettext("Специалист")}</th></tr></thead>
        <tbody><tr :for={row <- visits}>
          <td><.link navigate={JournalPaths.visit_path(@scope.org.id, row.id, %{})} class="table-entity-link" aria-label={gettext("Открыть визит %{name} в %{time}", name: row.customer, time: clock(row.starts_at, @scope.branch))}>
            <time datetime={row.starts_at}>{clock(row.starts_at, @scope.branch)}</time></.link></td>
          <td><TableLinks.entity kind={:customer} org={@scope.org} branch={@scope.branch.id} id={if Ritmica.Permissions.available?(@scope.org, :customers), do: row.customer_id} label={row.customer} /></td>
          <td data-label={gettext("Услуга")}><TableLinks.entity kind={:service} org={@scope.org} branch={@scope.branch.id} id={row.service_id} label={row.service} /></td>
          <td data-label={gettext("Специалист")}><TableLinks.entity kind={:staff} org={@scope.org} branch={@scope.branch.id} id={row.performer_id} label={row.performer} /> <span :if={row.room} class="work-row-service">{row.room}</span></td>
        </tr></tbody>
      </RitmicaWeb.DataTable.table>
    </div>
    """
  end

  defp body(%{kind: "groups"} = assigns) do
    ~H"""
    <p :if={@rows == []} class="ritmica-empty-inline branch-day-empty">{gettext("Сегодня больше нет занятий.")}</p>
    <RitmicaWeb.DataTable.table :if={@rows != []} class="branch-day-table" aria-label={gettext("Ближайшие занятия")}>
      <thead><tr><th scope="col">{gettext("Время")}</th><th scope="col">{gettext("Занятие")}</th><th scope="col">{gettext("Тренер")}</th><th scope="col">{gettext("Занято мест")}</th></tr></thead>
      <tbody><tr :for={row <- @rows}>
        <td><time datetime={row.starts_at}>{clock(row.starts_at, @scope.branch)}</time></td>
        <td><.link navigate={GroupNavigation.session_path(@scope.org.id, @scope.branch.id, row.id, %{"day" => @scope.day, "from" => "day-overview"})} class="table-entity-link">{row.course}</.link> <span :if={row.room} class="work-row-service">{row.room}</span></td>
        <td data-label={gettext("Тренер")}><TableLinks.entity kind={:staff} org={@scope.org} branch={@scope.branch.id} id={row.trainer_id} label={row.trainer} /></td>
        <td data-label={gettext("Занято мест")}>{row.booked} / {row.capacity}</td>
      </tr></tbody>
    </RitmicaWeb.DataTable.table>
    """
  end

  defp body(%{kind: "waitlist"} = assigns) do
    ~H"""
    <p :if={@rows == []} class="ritmica-empty-inline branch-day-empty">{gettext("На сегодня нет подходящих окон для заявок.")}</p>
    <RitmicaWeb.DataTable.table :if={@rows != []} class="branch-day-table" aria-label={gettext("Лист ожидания")}>
      <thead><tr><th scope="col">{gettext("Доступное время")}</th><th scope="col">{gettext("Заявка клиента")}</th><th scope="col">{gettext("Услуга")}</th><th scope="col">{gettext("Специалист")}</th></tr></thead>
      <tbody><tr :for={row <- @rows}>
        <td><time datetime={row.starts_at}>{clock(row.starts_at, @scope.branch)}</time></td>
        <td><.link navigate={OperationsNavigation.path(@scope.org.id, :waitlist, @scope.branch.id, %{"entry" => row.id, "day" => @scope.day})} class="table-entity-link">{row.customer}</.link></td>
        <td data-label={gettext("Услуга")}><TableLinks.entity kind={:service} org={@scope.org} branch={@scope.branch.id} id={row.service_id} label={row.service} /></td><td data-label={gettext("Специалист")}><TableLinks.entity kind={:staff} org={@scope.org} branch={@scope.branch.id} id={row.performer_id} label={row.performer_name} /></td>
      </tr></tbody>
    </RitmicaWeb.DataTable.table>
    """
  end

  defp clock(time, branch),
    do: time |> DateTime.shift_zone!(branch.time_zone) |> Calendar.strftime("%H:%M")
end
