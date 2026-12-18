defmodule Ritmica.Publication.ContactLinks do
  @moduledoc false
  @contacts ~w(phone website email)
  def keys, do: @contacts

  def contact_links(theme) do
    for key <- @contacts, value = theme[key], href = contact_href(key, value), do: {value, href}
  end

  def phone_href(value) do
    case Ritmica.Phone.normalize(value) do
      {:ok, number} -> "tel:" <> number
      {:error, _} -> nil
    end
  end

  def contact_href("phone", value), do: phone_href(value)

  def contact_href("website", value) when is_binary(value) and byte_size(value) <= 2_048 do
    with true <- Ritmica.Publication.FormOrigin.safe_url?(value),
         {:ok, %URI{scheme: "https", host: host, userinfo: nil}} when host not in [nil, ""] <-
           URI.new(value) do
      value
    else
      _ -> nil
    end
  end

  def contact_href("email", value) when is_binary(value) and byte_size(value) <= 254 do
    if Regex.match?(~r/\A[\w.!#$%&'*+\/=^_\x60{|}~-]+@[\w-]+(?:\.[\w-]+)+\z/u, value) do
      "mailto:" <> URI.encode(value, &(URI.char_unreserved?(&1) or &1 == ?@))
    end
  end

  def contact_href(_, _), do: nil
end
