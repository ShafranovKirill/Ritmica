defmodule Ritmica.Mail.Address do
  @moduledoc false
  def parse(address) when is_binary(address) and byte_size(address) <= 1024 do
    if String.valid?(address) do
      original = String.trim(address)

      if byte_size(original) <= 254 and valid_address?(original) do
        {:ok, original, String.downcase(original, :ascii)}
      else
        {:error, :invalid_email}
      end
    else
      {:error, :invalid_email}
    end
  end

  def parse(_), do: {:error, :invalid_email}

  defp valid_address?(address) do
    case String.split(address, "@") do
      [local, domain] when byte_size(local) in 1..64 ->
        Regex.match?(
          ~r/\A[A-Za-z0-9!#$%&'*+\/=\?^_`{|}~-]+(?:\.[A-Za-z0-9!#$%&'*+\/=\?^_`{|}~-]+)*\z/,
          local
        ) and
          Regex.match?(
            ~r/\A(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\z/,
            domain
          )

      _ ->
        false
    end
  end
end
