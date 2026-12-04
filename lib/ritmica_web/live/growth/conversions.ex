defmodule RitmicaWeb.GrowthLive.Conversions do
  @moduledoc false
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
           Analytics.conversions(actor, org, connection.id, first, last, id(params["before"])) do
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
    <section class="work-card admin-card admin-stack">
      <div class="growth-heading">
        <h2>События визитов</h2>
        <button type="button" phx-click="refresh" class="work-button work-outline">Обновить</button>
      </div>
      <dl :if={@data.report.campaigns != []} class="growth-metrics">
        <div><dt>Записи кампаний</dt><dd>{Enum.sum_by(@data.report.campaigns, & &1.confirmed)}</dd></div>
        <div><dt>Посещения</dt><dd>{Enum.sum_by(@data.report.campaigns, & &1.attended)}</dd></div>
        <% costs = Enum.flat_map(@data.report.campaigns, &List.wrap(&1.spend_minor)) %>
        <div><dt>Загруженные расходы</dt><dd>{if costs == [], do: "Нет данных", else: booking_price(Enum.sum(costs), @data.report.currency)}</dd></div>
      </dl>
      <p :if={@data.conversions.rows == []} class="work-empty">За выбранный период событий нет.</p>
      <div :if={@data.conversions.rows != []} class="growth-table">
        <table>
          <thead><tr><th>Событие</th><th>Дата</th><th>Источник</th><th>Состояние</th><th>Запись</th></tr></thead>
          <tbody>
            <tr :for={row <- @data.conversions.rows}>
              <td>{label(@goals, row.kind)}</td><td>{row.date |> DateTime.shift_zone!(@data.zone) |> Calendar.strftime("%d.%m.%Y %H:%M")}</td>
              <td>{row.tags["utm_source"] || row.campaign_id || "—"}</td>
              <td><SaladUI.Badge.badge class="work-badge">{status(row.status)}</SaladUI.Badge.badge></td>
              <td><.link navigate={conversion_visit(@data, row.booking_id, @params)} class="work-inline-link">Визит №{row.booking_id}</.link></td>
            </tr>
          </tbody>
        </table>
      </div>
      <.link :if={@data.conversions.next} patch={RitmicaWeb.GrowthLive.path(@data.org.id, :conversions, @data.branch && @data.branch.id, %{"connection" => @data.selected.id, "from" => @data.from,
        "to" => @data.to, "before" => @data.conversions.next})} class="work-inline-link">Следующая страница</.link>
    </section>
    """
  end

  defp conversion_visit(data, booking, params) do
    query =
      %{
        "from_conversion" => "1",
        "connection" => to_string(data.selected.id),
        "from" => data.from,
        "to" => data.to,
        "conversion_branch" => params["branch"],
        "before" => params["before"]
      }

    JournalPaths.visit_path(data.org.id, booking, query)
  end
end
