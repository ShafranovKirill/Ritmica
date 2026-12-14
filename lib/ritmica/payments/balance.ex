defmodule Ritmica.Payments.Balance do
  @moduledoc false

  import Ecto.Query

  alias Ritmica.{Certificates, Repo}
  alias Ritmica.Payments.{Refunds, Visit}

  @payable_statuses [:confirmed, :completed]
  @covering_pass_statuses [:reserved, :spent]

  def payable_statuses, do: @payable_statuses
  def covering_pass_statuses, do: @covering_pass_statuses

  def current(%{status: status, price_minor: price}, _opts)
      when status not in @payable_statuses or price == 0,
      do: 0

  def current(booking, opts) do
    pass =
      from(v in Visit,
        where: v.booking_id == ^booking.id and v.status in @covering_pass_statuses,
        select: v.status
      )

    case Repo.one(pass, opts) do
      nil ->
        paid =
          case Refunds.allocation(booking.id, opts) do
            {share, attempt} -> received(share, attempt.status)
            nil -> 0
          end

        calculate(booking, paid, Certificates.credit(booking.id, opts), nil)

      status ->
        calculate(booking, 0, 0, status)
    end
  end

  def received(%{active: true, amount_minor: amount}, :succeeded), do: amount
  def received(_, _), do: 0

  def calculate(%{status: status}, _paid, _credit, _pass) when status not in @payable_statuses,
    do: 0

  def calculate(_booking, _paid, _credit, pass) when pass in @covering_pass_statuses, do: 0

  def calculate(booking, paid, credit, _pass), do: max(0, booking.price_minor - paid - credit)
end
