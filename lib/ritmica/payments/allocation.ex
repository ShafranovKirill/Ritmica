defmodule Ritmica.Payments.Allocation do
  @moduledoc "Freeze each share and refund terms when creating an attempt."
  alias Ritmica.Repo
  alias Ritmica.Payments.{Attempt, Share}
  alias Ritmica.VisitFacts
  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]

  def shares(attempt) do
    Repo.all(
      from(s in Share, where: s.attempt_id == ^attempt.id and s.active, order_by: s.booking_id)
    )
    |> Ritmica.Money.Relations.rows(:attempt_shares, {:attempt, attempt.id}, :share)
  end

  def release(%Attempt{released_at: nil} = attempt, now) do
    with :ok <- VisitFacts.finish_hold(Enum.map(shares(attempt), & &1.booking_id), :release),
         {:ok, updated} <- Repo.update(change(attempt, released_at: now)) do
      Repo.update_all(from(s in Share, where: s.attempt_id == ^attempt.id), set: [active: false])
      {:ok, updated}
    end
  end

  def release(attempt, _), do: {:ok, attempt}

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

    Ritmica.Money.Relations.rows(
      rows,
      :allocated_bookings,
      {:attempt, attempt.id},
      :booking,
      & &1.booking_id
    )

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
