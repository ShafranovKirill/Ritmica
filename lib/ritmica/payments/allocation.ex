defmodule Ritmica.Payments.Allocation do
  @moduledoc "Freeze each share and refund terms when creating an attempt."
  alias Ritmica.Repo
  alias Ritmica.Payments.Share

  def allocate(attempt, pairs) do
    now = DateTime.utc_now()

    rows =
      Enum.map(pairs, fn {booking, policy} ->
        %{
          organization_id: attempt.organization_id,
          attempt_id: attempt.id,
          booking_id: booking.id,
          amount_minor: booking.price_minor,
          policy: policy_snapshot(policy),
          active: true,
          inserted_at: now,
          updated_at: now
        }
      end)

    Repo.insert_all(Share, rows)
    :ok
  end

  defp policy_snapshot(nil), do: %{"late_refund_percent" => 0, "no_show_refund_percent" => 0}

  defp policy_snapshot(policy),
    do: %{
      "late_refund_percent" => policy.late_refund_percent,
      "no_show_refund_percent" => policy.no_show_refund_percent
    }
end
