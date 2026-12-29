defmodule RitmicaWeb.GrowthLive.Conversions do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.AdminFields, only: [id: 1, booking_price: 2]
  import RitmicaWeb.GrowthLive.Fields, only: [label: 2, message: 1, status: 1]
  alias Ritmica.Analytics
  alias RitmicaWeb.JournalPaths
  alias RitmicaWeb.GrowthLive.Advertising

  def load(actor, org, branch, params) do
    with {:ok, data} <- Advertising.selection(actor, org, branch, params) do
      {:ok, read(actor, org.id, data, params)}
    end
  end

  defp read(actor, org, %{selected: connection} = data, params) when not is_nil(connection) do
    with {:ok, first, last} <- Advertising.dates(data.from, data.to),
         {:ok, report} <- Analytics.report(actor, org, connection.id, first, last),
         {:ok, rows} <-
           Analytics.conversions(
             actor,
             org,
             connection.id,
             first,
             last,
             id(params["before"]),
             if(params["sort"] == "oldest", do: :asc, else: :desc)
           ) do
      Map.merge(data, %{report: report, conversions: rows})
    else
      {:error, reason} -> %{data | report_error: message(reason)}
    end
  end

  defp read(_, _, data, _), do: data

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)
  attr(:goals, :list, required: true)

  def results(assigns) do
    ~H"""
    <SaladUI.Card.card class="work-card admin-card admin-stack">
      <div class="growth-heading">
        <h2>{gettext("События визитов")}</h2>
        <RitmicaWeb.WorkplaceControls.button type="button" phx-click="refresh" variant="outline">{gettext("Обновить")}</RitmicaWeb.WorkplaceControls.button>
      </div>
      <dl :if={@data.report.campaigns != []} class="growth-metrics">
        <div><dt>{gettext("Записи кампаний")}</dt><dd>{Enum.sum_by(@data.report.campaigns, & &1.confirmed)}</dd></div>
        <div><dt>{gettext("Посещения")}</dt><dd>{Enum.sum_by(@data.report.campaigns, & &1.attended)}</dd></div>
        <% costs = Enum.flat_map(@data.report.campaigns, &List.wrap(&1.spend_minor)) %>
        <div><dt>{gettext("Загруженные расходы")}</dt><dd>{if costs == [], do: gettext("Нет данных"), else: booking_price(Enum.sum(costs), @data.report.currency)}</dd></div>
      </dl>
      <RitmicaWeb.WorkplaceControls.empty_state :if={@data.conversions.rows == []}>{gettext("За выбранный период событий нет.")}</RitmicaWeb.WorkplaceControls.empty_state>
      <div :if={@data.conversions.rows != []} class="growth-table">
        <RitmicaWeb.DataTable.table>
          <SaladUI.Table.table_header><SaladUI.Table.table_row><SaladUI.Table.table_head>{gettext("Событие")}</SaladUI.Table.table_head><SaladUI.Table.table_head>{gettext("Дата")}</SaladUI.Table.table_head><SaladUI.Table.table_head>{gettext("Источник")}</SaladUI.Table.table_head><SaladUI.Table.table_head>{gettext("Состояние")}</SaladUI.Table.table_head><SaladUI.Table.table_head>{gettext("Запись")}</SaladUI.Table.table_head></SaladUI.Table.table_row></SaladUI.Table.table_header>
          <SaladUI.Table.table_body>
            <SaladUI.Table.table_row :for={row <- @data.conversions.rows}>
              <SaladUI.Table.table_cell data-label={gettext("Событие")}>{label(@goals, row.kind)}</SaladUI.Table.table_cell><SaladUI.Table.table_cell data-label={gettext("Дата")}>{row.date |> DateTime.shift_zone!(@data.zone) |> Calendar.strftime("%d.%m.%Y %H:%M")}</SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell data-label={gettext("Источник")}>{row.tags["utm_source"] || row.campaign_id || "—"}</SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell data-label={gettext("Состояние")}><SaladUI.Badge.badge class="work-badge">{status(row.status)}</SaladUI.Badge.badge></SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell data-label={gettext("Запись")}><.link navigate={conversion_visit(@data, row.booking_id, @params)} class="work-inline-link">{gettext("Визит №")}{row.booking_id}</.link></SaladUI.Table.table_cell>
            </SaladUI.Table.table_row>
          </SaladUI.Table.table_body>
        </RitmicaWeb.DataTable.table>
      </div>
      <.live_component module={RitmicaWeb.Pagination} id="conversion-pages" trail={@data.trail} empty={@data.conversions.rows == []}
        first={RitmicaWeb.GrowthNavigation.path(@data.org.id, :conversions, @data.branch && @data.branch.id,
          %{"connection" => @data.selected.id, "from" => @data.from, "to" => @data.to, "sort" => @params["sort"] || ""})}
        current={Map.take(@params, ~w(before))} next={@data.conversions.next && %{"before" => @data.conversions.next}} />
    </SaladUI.Card.card>
    """
  end

  defp conversion_visit(data, booking, params) do
    query =
      %{
        "from_conversion" => "1",
        "conversion_page_ref" => params["page_ref"],
        "connection" => to_string(data.selected.id),
        "from" => data.from,
        "to" => data.to,
        "conversion_branch" => params["branch"],
        "before" => params["before"],
        "sort" => params["sort"]
      }

    JournalPaths.visit_path(data.org.id, booking, query)
  end
end
