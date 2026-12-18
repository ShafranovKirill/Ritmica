defmodule Ritmica.Analytics.Worker do
  use Oban.Worker,
    queue: :analytics,
    max_attempts: 15,
    unique: [period: :infinity, states: :incomplete]

  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{OrganizationJobs, Repo}
  alias Ritmica.Analytics.{Attribution, Connection, Cost, Delivery, Import}
  alias Ritmica.Notifications.Sources.{Booking, Consent, Customer, Event}

  defp adapter, do: Application.get_env(:ritmica, :analytics_adapter, Ritmica.Analytics.Yandex)

  @impl Oban.Worker
  def timeout(_), do: :timer.seconds(35)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"version" => 1, "organization_id" => org, "delivery_id" => id}}),
    do: deliver(org, id)

  def perform(%Oban.Job{args: %{"version" => 1, "organization_id" => org, "import_id" => id}}),
    do: import_costs(org, id)

  def perform(_job), do: {:cancel, :unsupported_job}

  defp deliver(org, id) do
    OrganizationJobs.transaction(org, fn ->
      case lock_delivery(id) do
        %Delivery{status: :pending} = row ->
          save(row, :sending, :send)

        %Delivery{status: :sending} = row ->
          if DateTime.diff(DateTime.utc_now(), row.updated_at) >= 35,
            do: save(row, :unknown, :lookup),
            else: {:ok, {:snooze, 45}}

        %Delivery{status: :unknown} ->
          {:ok, :lookup}

        %Delivery{status: :accepted} ->
          {:ok, :poll}

        _ ->
          {:ok, :ok}
      end
    end)
    |> case do
      {:ok, :send} ->
        OrganizationJobs.transaction(org, fn -> send_conversion(lock_delivery(id)) end)
        |> unwrap()

      {:ok, :lookup} ->
        OrganizationJobs.transaction(org, fn -> lookup(lock_delivery(id)) end) |> unwrap()

      {:ok, :poll} ->
        OrganizationJobs.transaction(org, fn -> poll(lock_delivery(id)) end) |> unwrap()

      other ->
        unwrap(other)
    end
  end

  defp lock_delivery(id),
    do: Repo.one(from(d in Delivery, where: d.id == ^id, lock: "FOR NO KEY UPDATE"))

  defp send_conversion(%Delivery{status: :sending} = row) do
    organization = Ritmica.Blocks.lock_organization(row.organization_id, "FOR SHARE")

    connection =
      Repo.one!(
        from(c in Connection,
          where:
            c.id == ^row.connection_id and
              c.organization_id == ^row.organization_id,
          lock: "FOR SHARE"
        )
      )

    event = Repo.get_by!(Event, organization_id: row.organization_id, id: row.event_id)

    booking =
      Repo.get_by!(Booking,
        organization_id: row.organization_id,
        id: event.booking_id
      )

    if :advertising in organization.enabled_blocks && connection.active && permitted?(booking) do
      attribution =
        Repo.get_by!(Attribution,
          organization_id: row.organization_id,
          booking_id: event.booking_id
        )

      goal = connection.goals[Atom.to_string(event.kind)]

      {column, visitor} =
        if attribution.yclid,
          do: {"yclid", attribution.yclid},
          else: {"ClientID", attribution.client_id}

      conversion = %{
        column: column,
        visitor: visitor,
        goal: goal,
        timestamp: DateTime.to_unix(event.inserted_at),
        comment: comment(row)
      }

      case adapter().upload(connection, conversion) do
        {:ok, external_id} -> accept(row, external_id)
        {:error, :rejected} -> save(row, :failed, :ok)
        {:error, :not_configured} -> save(row, :failed, :ok)
        _ -> save(row, :unknown, {:snooze, 60})
      end
    else
      save(row, :skipped, :ok)
    end
  end

  defp send_conversion(_), do: {:ok, :ok}

  defp permitted?(booking) do
    org = booking.organization_id
    customer = booking.customer_id

    Repo.one!(
      from(c in Customer,
        where: c.organization_id == ^org and c.id == ^customer,
        lock: "FOR NO KEY UPDATE",
        select: c.id
      )
    )

    Repo.one(
      from(c in Consent,
        where:
          c.organization_id == ^org and c.customer_id == ^customer and c.purpose == "analytics",
        order_by: [desc: c.id],
        limit: 1,
        select: c.granted
      )
    ) == true
  end

  defp lookup(%Delivery{status: :unknown} = row) do
    connection =
      Repo.get_by!(Connection, organization_id: row.organization_id, id: row.connection_id)

    case adapter().find_upload(connection, comment(row)) do
      {:ok, external_id} -> accept(row, external_id)
      _ -> if stale?(row), do: {:ok, :ok}, else: {:ok, {:snooze, 300}}
    end
  end

  defp lookup(_), do: {:ok, :ok}

  defp poll(%Delivery{status: :accepted} = row) do
    connection =
      Repo.get_by!(Connection, organization_id: row.organization_id, id: row.connection_id)

    case adapter().status(connection, row.upload_id) do
      :processed -> save(row, :processed, :ok)
      :failed -> save(row, :failed, :ok)
      _ -> if stale?(row), do: save(row, :unknown, :ok), else: {:ok, {:snooze, 300}}
    end
  end

  defp poll(_), do: {:ok, :ok}

  defp accept(row, id) do
    with {:ok, _} <- Repo.update(change(row, upload_id: to_string(id), status: :accepted)),
         do: {:ok, {:snooze, 60}}
  end

  defp comment(row), do: "ritmica#{row.organization_id}event#{row.event_id}"
  defp stale?(row), do: DateTime.diff(DateTime.utc_now(), row.updated_at, :hour) >= 24

  defp import_costs(org, id) do
    OrganizationJobs.transaction(org, fn ->
      case Repo.get(Import, id) do
        %Import{status: :pending} = job -> sync(job)
        _ -> {:ok, :ok}
      end
    end)
    |> unwrap()
  end

  defp sync(job) do
    organization = Ritmica.Blocks.lock_organization(job.organization_id, "FOR SHARE")

    connection =
      Repo.one!(
        from(c in Connection,
          where:
            c.id == ^job.connection_id and
              c.organization_id == ^job.organization_id,
          lock: "FOR NO KEY UPDATE"
        )
      )

    job = Repo.get!(Import, job.id)

    cond do
      job.status != :pending ->
        {:ok, :ok}

      not connection.active or :advertising not in organization.enabled_blocks ->
        save(job, :superseded, :ok)

      true ->
        case adapter().costs(connection, job) do
          {:ok, rows} ->
            store_costs(job, rows)

          {:pending, seconds} when is_integer(seconds) and seconds > 0 ->
            {:ok, {:snooze, min(seconds, 3600)}}

          {:error, reason} when reason in [:rejected, :not_configured, :invalid_report] ->
            save(job, :failed, :ok)

          _ ->
            {:error, :direct_unavailable}
        end
    end
  end

  defp store_costs(job, rows) when is_list(rows) do
    unique_keys = Enum.map(rows, &{&1[:day], &1[:campaign_ref]}) |> MapSet.new()

    if MapSet.size(unique_keys) == length(rows) and Enum.all?(rows, &valid_row?(job, &1)) do
      newer =
        Repo.all(
          from(i in Import,
            where:
              i.connection_id == ^job.connection_id and
                i.organization_id == ^job.organization_id and i.status == :complete and
                i.id > ^job.id and
                i.starts_on <= ^job.ends_on and i.ends_on >= ^job.starts_on,
            select: {i.starts_on, i.ends_on}
          )
        )

      dates =
        Enum.reject(Date.range(job.starts_on, job.ends_on), fn day ->
          Enum.any?(newer, fn {from, to} -> within?(day, from, to) end)
        end)

      Repo.delete_all(
        from(c in Cost,
          where:
            c.connection_id == ^job.connection_id and
              c.organization_id == ^job.organization_id and c.day in ^dates
        )
      )

      rows
      |> Enum.filter(&(&1.day in dates))
      |> Enum.map(
        &Map.merge(
          Map.take(&1, [:day, :campaign_ref, :campaign_name, :amount_minor]),
          %{organization_id: job.organization_id, connection_id: job.connection_id}
        )
      )
      |> Enum.chunk_every(1000)
      |> Enum.each(&Repo.insert_all(Cost, &1))

      save(job, if(dates == [], do: :superseded, else: :complete), :ok)
    else
      save(job, :failed, :ok)
    end
  end

  defp store_costs(job, _), do: save(job, :failed, :ok)

  defp valid_row?(job, %{
         day: %Date{} = day,
         amount_minor: amount,
         campaign_ref: id,
         campaign_name: name
       }) do
    within?(day, job.starts_on, job.ends_on) and is_integer(amount) and
      amount in 0..9_223_372_036_854_775_807 and
      is_integer(id) and id in 1..9_223_372_036_854_775_807 and
      (is_nil(name) or Ritmica.TextValidation.valid_text?(name, 255))
  end

  defp valid_row?(_, _), do: false

  defp within?(day, from, to), do: Date.compare(day, from) != :lt and Date.compare(day, to) != :gt

  defp save(row, status, result) do
    with {:ok, _} <- Repo.update(change(row, status: status)), do: {:ok, result}
  end

  defp unwrap({:ok, result}), do: result
  defp unwrap(error), do: error
end
