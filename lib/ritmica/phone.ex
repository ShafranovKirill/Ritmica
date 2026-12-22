defmodule Ritmica.Phone do
  @moduledoc false
  import Ecto.Changeset

  def normalize(phone) when is_binary(phone) do
    phone = if String.valid?(phone), do: String.replace(phone, ~r/[\s().-]/u, ""), else: ""

    case phone do
      "+" <> digits -> international(digits)
      <<prefix, rest::binary-size(10)>> when prefix in [?7, ?8] -> international("7" <> rest)
      <<digits::binary-size(10)>> -> international("7" <> digits)
      _ -> {:error, :invalid_phone}
    end
  end

  def normalize(_), do: {:error, :invalid_phone}

  def search_patterns(search) do
    if Regex.match?(~r/\A[0-9+().\s-]+\z/u, search) do
      digits = String.replace(search, ~r/[^0-9]/, "")

      case normalize(search) do
        {:ok, "+" <> canonical} ->
          case digits do
            <<prefix, rest::binary-size(9)>> when prefix in [?7, ?8] ->
              if String.starts_with?(search, "+"),
                do: ["%#{canonical}%"],
                else: ["%#{canonical}%", "7#{rest}%"]

            _ ->
              ["%#{canonical}%"]
          end

        {:error, _} ->
          case {String.starts_with?(search, "+"), digits} do
            {_, ""} -> []
            {false, "8" <> rest} when byte_size(rest) in 1..9 -> ["%#{digits}%", "7#{rest}%"]
            {_, digits} -> ["%#{digits}%"]
          end
      end
    else
      []
    end
  end

  def normalize_change(changeset, field \\ :phone) do
    case fetch_change(changeset, field) do
      {:ok, value} when value in [nil, "", "+7"] ->
        put_change(changeset, field, nil)

      {:ok, value} ->
        case normalize(value) do
          {:ok, phone} ->
            put_change(changeset, field, phone)

          {:error, :invalid_phone} ->
            add_error(changeset, field, "must be a valid contact number")
        end

      :error ->
        changeset
    end
  end

  # Drafts can retain incomplete input while the author is filling them out.
  def normalize_draft(%{"phone" => value} = data) do
    case normalize(value) do
      {:ok, phone} -> Map.put(data, "phone", phone)
      {:error, _} when value == "+7" -> Map.put(data, "phone", "")
      {:error, _} -> data
    end
  end

  def normalize_draft(data), do: data

  defp international("7" <> _ = digits) when byte_size(digits) != 11, do: {:error, :invalid_phone}

  defp international(digits) do
    if Regex.match?(~r/\A[1-9][0-9]{7,14}\z/, digits),
      do: {:ok, "+" <> digits},
      else: {:error, :invalid_phone}
  end
end
