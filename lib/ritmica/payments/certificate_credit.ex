defmodule Ritmica.Payments.CertificateCredit do
  @moduledoc "Outstanding certificate credit grouped by card for one booking."
  import Ecto.Query
  alias Ritmica.Payments.CertificateEntry
  alias Ritmica.Repo

  def credit(booking_id, opts \\ []) do
    Enum.sum(for {_, amount} <- credits(booking_id, opts), do: amount)
  end

  def credits(booking_id, opts \\ []) do
    Repo.all(
      from(e in CertificateEntry,
        where: e.booking_id == ^booking_id,
        group_by: e.certificate_id,
        having: sum(e.delta_minor) < 0,
        select: {e.certificate_id, type(0 - sum(e.delta_minor), :integer)}
      ),
      opts
    )
    |> Ritmica.Money.Relations.rows(
      :certificate_credits,
      {:booking, booking_id},
      :certificate,
      &elem(&1, 0)
    )
  end
end
