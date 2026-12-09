defmodule Ritmica.ShiftCancellations.Execution do
  @moduledoc false
  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]

  alias Ritmica.{Bookings, Payments, Repo}
  alias Ritmica.Payments.{ShiftCancellation, ShiftItem, Worker}

  def process(id) do
    row = Repo.get!(ShiftCancellation, id)

    if row.status == :running do
      ids =
        Repo.all(
          from(i in ShiftItem,
            where: i.cancellation_id == ^id and i.status == :pending,
            select: i.id,
            order_by: i.id,
            limit: 25
          )
        )

      result =
        Enum.reduce_while(ids, {:ok, nil}, fn item_id, _ ->
          case process_item(row, item_id) do
            {:ok, _} = ok -> {:cont, ok}
            error -> {:halt, error}
          end
        end)

      with {:ok, _} <- result, do: finish(row)
    else
      {:ok, row}
    end
  end

  defp finish(row) do
    Payments.transact(row.organization_id, fn ->
      if Repo.exists?(
           from(i in ShiftItem, where: i.cancellation_id == ^row.id and i.status == :pending)
         ) do
        Worker.enqueue(:shift, row.id, row.organization_id, [])
      else
        Repo.update(change(row, status: :done))
      end
    end)
  end

  defp process_item(row, id) do
    Payments.transact(row.organization_id, fn ->
      item = Repo.get!(ShiftItem, id)

      if item.status == :pending do
        with :ok <- Bookings.cancel_shift_item(row, item),
             do: Repo.update(change(item, status: :done))
      else
        {:ok, item}
      end
    end)
  end
end
