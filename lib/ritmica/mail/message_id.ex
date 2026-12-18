defmodule Ritmica.Mail.MessageId do
  @moduledoc false
  def message_id(id) when is_integer(id), do: signed_message_id(Integer.to_string(id))

  def message_id({org, id}) when is_integer(org) and is_integer(id),
    do: signed_message_id("org-#{org}-#{id}")

  defp signed_message_id(key) do
    signature =
      Ritmica.SecretDigest.digest("email:message-id", key)
      |> binary_part(0, 16)
      |> Base.encode16(case: :lower)

    "<" <> key <> "." <> signature <> "@mail.ritmica.pro>"
  end

  def from_message_id(value) do
    with true <- Ritmica.SecretDigest.configured?(),
         [_, key] <-
           Regex.run(
             ~r/\A<((?:org-[0-9]{1,19}-)?[0-9]{1,19})\.[a-f0-9]{32}@mail\.ritmica\.pro>\z/,
             value
           ),
         true <- Plug.Crypto.secure_compare(signed_message_id(key), value) do
      case String.split(key, "-") do
        ["org", org, id] ->
          with {:ok, org_id} <- message_id_integer(org),
               {:ok, delivery_id} <- message_id_integer(id),
               do: {:ok, {org_id, delivery_id}}

        [id] ->
          message_id_integer(id)
      end
    else
      _ -> nil
    end
  end

  defp message_id_integer(digits) do
    id = String.to_integer(digits)
    if id in 1..9_223_372_036_854_775_807, do: {:ok, id}
  end
end
