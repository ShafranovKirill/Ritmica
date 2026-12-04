defmodule RitmicaWeb.MailController do
  use Phoenix.Controller, formats: [:json]

  def report(conn, params) do
    with %{token: token, identity_id: identity}
         when is_binary(token) and byte_size(token) >= 32 and is_binary(identity) <-
           Application.get_env(:ritmica, :postbox_reports),
         ["Bearer " <> submitted] <- get_req_header(conn, "authorization"),
         true <- Plug.Crypto.secure_compare(submitted, token) do
      respond(conn, event(params, identity))
    else
      _ -> send_resp(conn, 404, "")
    end
  end

  defp event(
         %{
           "eventType" => type,
           "mail" => %{"identityId" => identity, "messageId" => provider, "headers" => headers}
         },
         identity
       )
       when type in ["Delivery", "Bounce"] and is_binary(provider) and
              byte_size(provider) in 1..128 and is_list(headers) do
    case delivery_id(headers) do
      {:ok, id} ->
        Ritmica.Mail.report_delivery(
          id,
          provider,
          if(type == "Delivery", do: "delivered", else: "failed")
        )

      :error ->
        {:ok, :ignored}
    end
  end

  defp event(_, _), do: {:ok, :ignored}

  defp delivery_id(headers) do
    Enum.find_value(headers, :error, fn
      %{"name" => name, "value" => value} when is_binary(name) and is_binary(value) ->
        if String.downcase(name, :ascii) == "message-id",
          do: Ritmica.Mail.from_message_id(value)

      _ ->
        nil
    end)
  end

  defp respond(conn, {:ok, _}), do: send_resp(conn, 204, "")
  defp respond(conn, {:error, :try_again}), do: send_resp(conn, 503, "")
end
