defmodule RitmicaWeb.JournalResults do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component
  import RitmicaWeb.JournalPaths
  import RitmicaWeb.JournalComponents
  alias RitmicaWeb.DrawerPaths
  attr(:org, :map, required: true)
  attr(:pagination, :map, default: nil)
  attr(:rows, :list, required: true)
  attr(:group_rows, :list, required: true)
  attr(:reservation_rows, :list, default: [])
  attr(:filtered?, :boolean, required: true)
  attr(:view, :string, required: true)
  attr(:organization_id, :integer, required: true)
  attr(:branch_id, :integer, required: true)
  attr(:time_zone, :string, required: true)
  attr(:params, :map, required: true)

  def results(assigns) do
    assigns =
      assign(
        assigns,
        :entries,
        standalone_rows(assigns.rows, assigns.group_rows) ++
          assigns.group_rows ++ assigns.reservation_rows
      )

    ~H"""
    <SaladUI.Card.card
      class="work-card work-journal-results"
      data-has-rows={@entries != [] && "true"}
      aria-label={gettext("Визиты")}
    >
      <.collection :if={@entries != []} :let={page_rows} pagination={@pagination} org={@organization_id} branch={@branch_id} params={@params}
        id="journal-list-rows" scope={{@organization_id,@branch_id,@params}} rows={@entries}
        orders={[{"date", gettext("По дате"), &journal_time/1}, {"service", gettext("По услуге"), &journal_service/1}]}>
        <RitmicaWeb.DataTable.table class="work-table journal-entries">
          <SaladUI.Table.table_header>
            <SaladUI.Table.table_row>
              <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Начало")}</SaladUI.Table.table_head>
              <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Клиент и услуга")}</SaladUI.Table.table_head>
              <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Исполнитель")}</SaladUI.Table.table_head>
              <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Статус")}</SaladUI.Table.table_head>
              <SaladUI.Table.table_head {%{scope: "col"}}><span class="work-sr-only">{gettext("Действия")}</span></SaladUI.Table.table_head>
            </SaladUI.Table.table_row>
          </SaladUI.Table.table_header>
          <SaladUI.Table.table_body>
            <%= for row <- page_rows do %>
            <SaladUI.Table.table_row :if={Map.has_key?(row, :reservation)}>
              <SaladUI.Table.table_cell data-label={gettext("Начало")} class="work-row-time">
                {local(row.reservation.starts_at, @time_zone, if(@view == "week", do: "%d.%m %H:%M", else: "%H:%M"))}
              </SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell data-label={gettext("Клиент и услуга")}>{row.service}<span class="work-row-service">{row.room}</span></SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell data-label={gettext("Исполнитель")}>{row.trainer}</SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell data-label={gettext("Статус")}>{gettext("Резерв без клиента")}</SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell>
                <RitmicaWeb.DataTable.action :if={@org.role in [:owner, :admin]}
                  patch={journal_path(@organization_id, @branch_id, Map.merge(@params, %{"new" => "1", "reservation" => to_string(row.reservation.id)}))} icon="book-user" label={gettext("Назначить клиента")} />
              </SaladUI.Table.table_cell>
            </SaladUI.Table.table_row>
            <SaladUI.Table.table_row :if={Map.has_key?(row, :booking)}>
              <SaladUI.Table.table_cell data-label={gettext("Начало")} class="work-row-time">
                {local(
                  row.booking.starts_at,
                  @time_zone,
                  if(@view == "week", do: "%d.%m %H:%M", else: "%H:%M")
                )}
              </SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell data-label={gettext("Клиент и услуга")}>
                <strong><RitmicaWeb.TableLinks.entity kind={:customer} org={@org} branch={row.customer.branch_id} id={if row.customer.card?, do: row.customer.id} label={row.customer.name} /></strong>
                <span class="work-row-service"><RitmicaWeb.TableLinks.entity kind={:service} org={@org} branch={@branch_id} id={row.booking.service_id} label={row.booking.terms["service_name"] || "—"} /></span>
                <span :if={row.booking.room} class="work-row-service">{row.booking.room}</span>
              </SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell data-label={gettext("Исполнитель")} class="work-row-performer"><RitmicaWeb.TableLinks.entity kind={:staff} org={@org} branch={@branch_id} id={row.performer.id} label={row.performer.name} /></SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell data-label={gettext("Статус")}>
                <SaladUI.Badge.badge class="work-badge" data-status={row_status(row.booking)}>
                  {status_label(row_status(row.booking))}
                </SaladUI.Badge.badge>
              </SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell class="work-row-action">
                <RitmicaWeb.DataTable.action id={"open-visit-#{row.booking.id}"}
                  patch={visit_path(@organization_id, row.booking.id, @params)}
                  aria-label={gettext("Открыть визит: %{row_customer_name}", row_customer_name: row.customer.name)} icon="calendar-days" label={gettext("К записи")} />
              </SaladUI.Table.table_cell>
            </SaladUI.Table.table_row>
            <SaladUI.Table.table_row :if={Map.has_key?(row, :session) && !Map.has_key?(row, :booking)}>
              <SaladUI.Table.table_cell data-label={gettext("Начало")} class="work-row-time">
                {local(
                  row.session.starts_at,
                  @time_zone,
                  if(@view == "week", do: "%d.%m %H:%M", else: "%H:%M")
                )}
              </SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell data-label={gettext("Клиент и услуга")}>
                <strong><RitmicaWeb.TableLinks.entity kind={:service} org={@org} branch={@branch_id} id={row.session.service_id} label={row.service} /></strong><span class="work-row-service">{if row.series_kind == :personal, do: gettext("Персональное занятие"), else: gettext("Групповое занятие")}</span>
                <span :if={row.session.room} class="work-row-service">{row.session.room}</span>
              </SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell data-label={gettext("Исполнитель")} class="work-row-performer"><RitmicaWeb.TableLinks.entity kind={:staff} org={@org} branch={@branch_id} id={row.session.performer_id} label={row.trainer} /></SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell data-label={gettext("Статус")}><SaladUI.Badge.badge class="work-badge">{if row.series_kind == :personal && is_nil(row.session.cancelled_at), do: if(row.remaining == 1, do: gettext("Свободно"), else: gettext("Записано")), else: group_status(row)}</SaladUI.Badge.badge></SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell class="work-row-action">
                <RitmicaWeb.DataTable.action id={"open-group-#{row.session.id}"}
                  patch={DrawerPaths.path(journal_path(@organization_id, @branch_id, @params), row.series_kind, row.session.id)} icon={if row.series_kind == :personal, do: "calendar-days", else: "users-round"} label={if row.series_kind == :personal, do: gettext("Открыть занятие"), else: gettext("Участники")} />
              </SaladUI.Table.table_cell>
            </SaladUI.Table.table_row>
            <% end %>
          </SaladUI.Table.table_body>
        </RitmicaWeb.DataTable.table>
      </.collection>
      <RitmicaWeb.WorkplaceControls.empty_state announce :if={@entries == []}>
        <strong>
          {if !@filtered?,
            do:
              if(@view == "week",
                do: gettext("На эту неделю визитов нет"),
                else: gettext("На этот день визитов нет")
              ),
            else: gettext("По выбранным фильтрам визитов нет")}
        </strong>
      </RitmicaWeb.WorkplaceControls.empty_state>
    </SaladUI.Card.card>
    """
  end

  defp collection(%{pagination: nil} = assigns) do
    ~H"""
    <.live_component module={RitmicaWeb.TableCollection} id={@id} scope={@scope} rows={@rows} orders={@orders} :let={rows}>
      {render_slot(@inner_block, rows)}
    </.live_component>
    """
  end

  defp collection(assigns) do
    index =
      Map.new(assigns.rows, fn row ->
        kind = Enum.find([:booking, :session, :reservation], &Map.has_key?(row, &1))
        {{kind, row[kind].id}, row}
      end)

    assigns =
      assign(assigns, :ordered, for(key <- assigns.pagination.order, row = index[key], do: row))

    ~H"""
    <div id={@id} class="table-collection">
      <form :if={@pagination.pages > 1 || length(@rows) > 1} phx-change="journal-sort" class="table-order-form table-order-disclosure">
        <RitmicaWeb.FilterBar.sort id={@id <> "-sort"} value={@pagination.sort}
          options={[{gettext("По умолчанию"), ""} | Enum.map(@orders, fn {key, label, _} -> {label, key} end)]} />
      </form>
      {render_slot(@inner_block, @ordered)}
      <RitmicaWeb.Pagination.pages id={@id <> "-pages"} page={@pagination.number} pages={@pagination.pages}
        path={fn n -> journal_path(@org, @branch, Map.merge(@params, %{"journal_page" => to_string(n), "journal_sort" => @pagination.sort})) end} />
    </div>
    """
  end

  defp journal_time(%{reservation: r}), do: DateTime.to_unix(r.starts_at)
  defp journal_time(%{booking: b}), do: DateTime.to_unix(b.starts_at)
  defp journal_time(%{session: s}), do: DateTime.to_unix(s.starts_at)
  defp journal_service(%{booking: b}), do: String.downcase(b.terms["service_name"] || "")
  defp journal_service(%{service: name}), do: String.downcase(name || "")
end
