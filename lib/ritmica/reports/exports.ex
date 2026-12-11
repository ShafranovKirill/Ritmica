defmodule Ritmica.Reports.Exports do
  @moduledoc "Seven-day Excel snapshots with scope checks at queue, generation and download."
  use Ecto.Schema
  import Ecto.Query
  alias Ritmica.{Access, OrganizationStorage, Repo}
  alias Ritmica.DataExchange.Spreadsheet
  alias Ritmica.Reports.CardQuery
  alias Ritmica.Reports.Exports.Worker
  @primary_key {:id, Ecto.UUID, autogenerate: true}
  schema "report_exports" do
    field(:organization_id, :id)
    field(:actor_id, :id)
    field(:request, :map)
    field(:expires_at, :utc_datetime_usec)
    field(:status, Ecto.Enum, values: [:pending, :ready, :failed], default: :pending)
    field(:content, :binary, redact: true)
    field(:error, :string)
  end

  def queue(actor, org, number, first, last, filters \\ %{}) do
    Access.run_in_block(actor, org, :reports, :reports_and_payroll, fn member ->
      with {:ok, _, _, branches} <- CardQuery.authorize(member, number, first, last, filters),
           request = %{
             "number" => number,
             "first" => Date.to_iso8601(first),
             "last" => Date.to_iso8601(last),
             "filters" => Map.put(filters, "branch_ids", Enum.map(branches, & &1.id))
           },
           {:ok, file} <-
             Repo.insert(%__MODULE__{
               actor_id: actor,
               organization_id: org,
               request: request,
               expires_at: DateTime.add(DateTime.utc_now(), 7, :day)
             }),
           {:ok, _} <- Ritmica.Audit.record(actor, org, "report.export_queued", file.id),
           args = %{organization_id: org, id: file.id},
           {:ok, _} <- Oban.insert(Worker.new(Map.put(args, :action, "generate"))),
           {:ok, _} <-
             Oban.insert(
               Worker.new(Map.put(args, :action, "expire"), scheduled_at: file.expires_at)
             ) do
        {:ok, file.id}
      end
    end)
  end

  def download(actor, org, id) do
    Access.run_in_block(actor, org, :reports, :reports_and_payroll, fn member ->
      with {:ok, uuid} <- Ecto.UUID.cast(id),
           %{} = file <- Repo.get_by(__MODULE__, id: uuid, actor_id: actor, organization_id: org),
           :ok <- unexpired(file),
           {n, first, last, f} = params(file),
           {:ok, _, _, _} <- CardQuery.authorize(member, n, first, last, f) do
        case file.status do
          :ready ->
            with {:ok, _} <- Ritmica.Audit.record(actor, org, "report.export_downloaded", file.id),
                 do: {:ok, %{name: "report-#{n}.xlsx", bytes: file.content}}

          :pending ->
            {:error, :pending}

          :failed ->
            {:error, {:export_failed, file.error}}
        end
      else
        missing when missing in [nil, :error] -> {:error, :not_found}
        error -> error
      end
    end)
  end

  defp unexpired(file),
    do:
      if(DateTime.before?(DateTime.utc_now(), file.expires_at), do: :ok, else: {:error, :expired})

  defp params(%{request: r}),
    do: {r["number"], Date.from_iso8601!(r["first"]), Date.from_iso8601!(r["last"]), r["filters"]}

  def process(org, id, action) do
    OrganizationStorage.run(org, fn ->
      file =
        Repo.one(
          from(f in __MODULE__,
            where: f.id == ^id and f.organization_id == ^org,
            lock: "FOR UPDATE"
          )
        )

      cond do
        is_nil(file) ->
          {:ok, :ok}

        unexpired(file) != :ok ->
          Repo.delete!(file)
          {:ok, :ok}

        action == "expire" ->
          {:ok, {:snooze, max(1, DateTime.diff(file.expires_at, DateTime.utc_now()))}}

        file.status != :pending ->
          {:ok, :ok}

        true ->
          generate(file)
      end
    end)
    |> Ritmica.OrganizationJobs.result()
  end

  defp generate(file) do
    {n, first, last, f} = params(file)

    result =
      with %{enabled_blocks: blocks} <-
             Ritmica.Blocks.lock_organization(file.organization_id, "FOR SHARE"),
           true <- :reports_and_payroll in blocks,
           {:ok, member} <- Access.authorize(file.actor_id, file.organization_id, :reports),
           {:ok, r} <- CardQuery.read_for_member(member, n, first, last, f),
           true <- r.state in [:available, :no_history, :small_sample, :immature_cohort],
           {:ok, bytes} <- workbook(r),
           do: {:ok, bytes}

    attrs =
      case result do
        {:ok, bytes} -> %{content: bytes, status: :ready}
        false -> %{status: :failed, error: "unavailable"}
        {:error, reason} -> %{status: :failed, error: inspect(reason)}
      end

    Repo.update!(Ecto.Changeset.change(file, attrs))
    {:ok, :ok}
  end

  defp workbook(r) do
    header = [
      ["Отчёт", r.card.number, r.card.name],
      ["Период", Date.to_iso8601(r.first), Date.to_iso8601(r.last)],
      ["Состояние", to_string(r.state)],
      ["Фильтры", Jason.encode!(r.filters)],
      ["Часовые пояса", Jason.encode!(r.zones)],
      ["Применённые фильтры", Jason.encode!(r.applied_filters)],
      [
        "Предыдущий период",
        Date.to_iso8601(r.comparison.first),
        Date.to_iso8601(r.comparison.last)
      ],
      ["Обновлено", DateTime.to_iso8601(r.updated_at)],
      [
        "Раздел",
        "Показатель",
        "Единица",
        "Значение",
        "Знаменатель",
        "Филиал",
        "Дата UTC",
        "ID",
        "Примечание"
      ]
    ]

    totals =
      for {label, rows} <- [{"Итого", r.totals}, {"Предыдущий период", r.comparison.totals}],
          row <- rows,
          do: [
            label,
            row.series,
            row.unit,
            row.value,
            row.denominator,
            nil,
            nil,
            nil,
            row[:comparison_note]
          ]

    details =
      for row <- r.rows,
          do: [
            "Детализация",
            row.series,
            row.unit,
            row.value,
            row.denominator,
            row.branch_id,
            DateTime.to_iso8601(row.at),
            row.id
          ]

    breakdown =
      Enum.flat_map([{"Отчёт", r}, {"Сравнение", r.comparison}], fn {label, period} ->
        cash =
          for {currency, amount} <- period[:net_cash] || %{},
              do: [label, "Касса за вычетом возвратов", currency, amount]

        cohorts =
          for {window, count} <- period[:mature_counts] || %{},
              do: [
                label,
                "Клиенты с полным окном в днях",
                "customers",
                count,
                nil,
                nil,
                nil,
                nil,
                window
              ]

        dates =
          for %{day: day, totals: rows} <- period[:buckets] || [],
              row <- rows,
              do: [
                label,
                row.series,
                row.unit,
                row.value,
                row.denominator,
                nil,
                Date.to_iso8601(day)
              ]

        cash ++ cohorts ++ dates
      end)

    Spreadsheet.write("report.xlsx", header ++ totals ++ breakdown ++ details)
  end

  defmodule Worker do
    use Oban.Worker, queue: :analytics
    @impl true
    def perform(%Oban.Job{args: %{"id" => id, "organization_id" => org, "action" => action}})
        when action in ["generate", "expire"],
        do: Ritmica.Reports.Exports.process(org, id, action)

    def perform(_), do: {:cancel, :unsupported_job}
  end
end
