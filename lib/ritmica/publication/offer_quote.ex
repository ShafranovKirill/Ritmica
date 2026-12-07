defmodule Ritmica.Publication.OfferQuote do
  @moduledoc false

  alias RitmicaWeb.Endpoint

  @salt "classic booking offer"
  @max_age 900
  @terms [
    :price_minor,
    :price_ceiling_minor,
    :currency,
    :duration_minutes,
    :buffer_before_minutes,
    :buffer_after_minutes
  ]
  @policy [:time_zone, :cancellation_notice_minutes]

  def sign(form, version, branch, offer) do
    selection = selection(branch, offer)

    Phoenix.Token.sign(
      Endpoint,
      @salt,
      {form, version, selection, Map.take(offer, @terms ++ @policy)}
    )
  end

  def validate(nil, _, _), do: {:ok, nil}

  def validate(%{form_id: form, version_id: version}, %{offer_token: token} = request, _)
      when is_binary(token) and byte_size(token) <= 2048 do
    selection = selection(request.branch_id, request)

    case Phoenix.Token.verify(Endpoint, @salt, token, max_age: @max_age) do
      {:ok, {^form, ^version, ^selection, terms}} -> {:ok, terms}
      _ -> {:error, :offer_changed}
    end
  end

  def validate(_, _, false), do: {:ok, nil}
  def validate(_, _, true), do: {:error, :offer_changed}

  def matches?(expected, offer, branch) do
    expected == Map.merge(Map.take(offer, @terms), Map.take(branch, @policy))
  end

  defp selection(branch, %{session_id: id}), do: {branch, :session, id}

  defp selection(branch, offer),
    do:
      {branch, offer.service_id, offer.performer_id,
       DateTime.to_unix(offer.starts_at, :microsecond)}
end
