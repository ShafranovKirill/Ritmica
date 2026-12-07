defmodule Ritmica.Customers.Phone do
  @moduledoc false
  import Ecto.Changeset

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
