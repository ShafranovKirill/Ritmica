defmodule Ritmica.PublicBooking.Starts do
  @moduledoc false

  @terms [:price_minor, :price_ceiling_minor, :currency, :duration_minutes, :prepayment_required]

  # The day reader orders by instant and performer. Keep that order for equal terms.
  def group(slots) do
    slots
    |> Enum.chunk_by(&DateTime.to_unix(&1.starts_at, :microsecond))
    |> Enum.map(fn [first | _] = options ->
      prices = Enum.map(options, & &1.price_minor)

      comparable =
        Enum.all?(options, &(&1.currency == first.currency and is_integer(&1.price_minor)))

      from =
        comparable and
          (Enum.min(prices) != Enum.max(prices) or
             Enum.any?(
               options,
               &(&1[:price_ceiling_minor] && &1.price_ceiling_minor > &1.price_minor)
             ))

      %{
        starts_at: first.starts_at,
        options: options,
        choice_required: Enum.any?(options, &(Map.take(&1, @terms) != Map.take(first, @terms))),
        price_from_minor: if(from, do: Enum.min(prices)),
        currency: if(comparable, do: first.currency)
      }
    end)
  end
end
