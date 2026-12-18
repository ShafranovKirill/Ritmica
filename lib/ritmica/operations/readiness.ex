defmodule Ritmica.Operations.Readiness do
  @moduledoc "Application readiness."

  def status do
    sql = """
    SELECT to_regclass('public.notes') IS NOT NULL
       AND to_regclass('public.oban_jobs') IS NOT NULL
       AND to_regclass('public.availability_days') IS NOT NULL
       AND to_regclass('public.booking_events') IS NOT NULL
       AND to_regclass('public.publications') IS NOT NULL
       AND to_regclass('public.booking_media') IS NOT NULL
       AND to_regclass('public.notification_deliveries') IS NOT NULL
       AND to_regclass('public.shift_cancellation_items') IS NOT NULL
       AND to_regclass('public.payroll_statements') IS NOT NULL
       AND to_regclass('public.data_exchange_files') IS NOT NULL
       AND to_regclass('public.email_challenges') IS NOT NULL
       AND to_regclass('public.customer_email_contacts') IS NOT NULL
       AND to_regclass('public.client_email_credentials') IS NOT NULL
       AND to_regclass('public.email_delivery_transitions') IS NOT NULL
       AND to_regclass('public.booking_funnel_events') IS NOT NULL
       AND EXISTS (SELECT 1 FROM public.schema_migrations WHERE version = 20261209133000)
    """

    case Ritmica.Repo.query(sql, [], timeout: 1_000) do
      {:ok, %{rows: [[true]]}} -> :ready
      _ -> :unavailable
    end
  catch
    :exit, _ -> :unavailable
  end
end
