defmodule Ritmica.Analytics do
  @moduledoc "Advertising management and campaign performance."
  import Ecto.Query
  alias Ritmica.{Access, Repo, ReportMetrics}
  alias Ritmica.Analytics.Conversions
  alias Ritmica.Analytics.Facts.{Attribution, Connection, Event}

  defdelegate validate_connection(actor, org, attrs), to: Conversions
  defdelegate configure(actor, org, attrs), to: Conversions
  defdelegate save_goals(actor, org, id, goals), to: Conversions
  defdelegate connections(actor, org), to: Conversions
  defdelegate disconnect(actor, org, expected_id \\ nil), to: Conversions
  defdelegate import_costs(actor, org, start, stop, expected_id \\ nil), to: Conversions
  defdelegate activity(actor, org, id), to: Conversions

  defdelegate conversions(actor, org, id, start, stop, before_id, direction \\ :desc),
    to: Conversions

  def report(actor, org, connection_id, %Date{} = start, %Date{} = stop)
      when is_integer(connection_id) do
    Access.run_in_block(actor, org, :manage, :advertising, fn _ ->
      with {:ok, days} <- ReportMetrics.validate_period(start, stop),
           {:ok, connection} <-
             Access.found(Repo.get_by(Connection, organization_id: org, id: connection_id)) do
        {:ok, campaign_report(connection, days)}
      end
    end)
  end

  defp campaign_report(connection, days) do
    {left, _} = Ritmica.LocalTime.bounds(days.first, connection)
    {_, right} = Ritmica.LocalTime.bounds(days.last, connection)

    roots =
      from(a in Attribution,
        join: e in Event,
        on: e.booking_id == a.origin_booking_id and e.organization_id == a.organization_id,
        where:
          a.connection_id == ^connection.id and a.organization_id == ^connection.organization_id and
            a.booking_id == a.origin_booking_id and e.kind == :confirmed and
            e.inserted_at >= ^left and e.inserted_at < ^right,
        select: %{booking_id: a.booking_id, campaign_ref: a.campaign_ref, tags: a.tags}
      )

    rows = Ritmica.Analytics.CampaignReport.rows(connection, roots, days)

    sources =
      Repo.all(
        from(a in subquery(roots),
          group_by: [a.campaign_ref, a.tags],
          order_by: [a.campaign_ref, a.tags],
          select: %{
            campaign_id: a.campaign_ref,
            tags: a.tags,
            confirmed: count(a.booking_id, :distinct)
          }
        )
      )

    %{
      model: connection.model,
      currency: connection.currency,
      include_vat: connection.include_vat,
      time_zone: connection.time_zone,
      campaigns: rows,
      sources: sources
    }
  end
end
