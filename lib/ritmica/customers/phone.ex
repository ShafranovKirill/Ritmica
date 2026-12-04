defmodule Ritmica.Customers.Phone do
  @moduledoc false

  def normalize(phone) when is_binary(phone) do
    phone = String.replace(phone, ~r/[\s().-]/u, "")

    case phone do
      "+" <> digits -> international(digits)
      <<prefix, rest::binary-size(10)>> when prefix in [?7, ?8] -> international("7" <> rest)
      <<digits::binary-size(10)>> -> international("7" <> digits)
      _ -> {:error, :invalid_phone}
    end
  end

  def normalize(_), do: {:error, :invalid_phone}

  defp international(digits) do
    if Regex.match?(~r/\A[1-9][0-9]{7,14}\z/, digits),
      do: {:ok, "+" <> digits},
      else: {:error, :invalid_phone}
  end
end
