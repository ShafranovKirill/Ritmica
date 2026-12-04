defmodule Ritmica.Mail.Postbox do
  @moduledoc false

  alias Ritmica.{EmailChallenges, Mail}
  alias Ritmica.Mail.Crypto

  @host ~c"postbox.cloud.yandex.net"
  @timeout 5_000
  @from "no-reply@mail.ritmica.pro"

  def configuration do
    %{
      sender: @from,
      configured: Crypto.configured?() and not is_nil(credentials())
    }
  end

  def deliver(%{address: address} = envelope) do
    with true <- Crypto.configured?(),
         {:ok, ^address, _} <- EmailChallenges.parse(address),
         {username, password} <- credentials() do
      connect(envelope, username, password)
    else
      _ -> :unavailable
    end
  end

  defp credentials do
    case Application.get_env(:ritmica, :postbox) do
      %{username: username, password: password}
      when is_binary(username) and username != "" and is_binary(password) and password != "" ->
        {username, password}

      _ ->
        nil
    end
  end

  defp connect(envelope, username, password) do
    options = [
      :binary,
      active: false,
      packet: :line,
      packet_size: 4096,
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      server_name_indication: @host,
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)],
      versions: [:"tlsv1.3", :"tlsv1.2"]
    ]

    case :ssl.connect(@host, 465, options, @timeout) do
      {:ok, socket} ->
        try do
          submit(socket, envelope, username, password)
        after
          :ssl.close(socket)
        end

      {:error, _} ->
        :unavailable
    end
  end

  defp submit(socket, envelope, username, password) do
    credentials = Base.encode64(<<0, username::binary, 0, password::binary>>)

    with {:ok, _} <- expect(socket, 220),
         {:ok, _} <- command(socket, "EHLO mail.ritmica.pro", 250),
         {:ok, _} <- command(socket, "AUTH PLAIN " <> credentials, 235),
         {:ok, _} <- command(socket, "MAIL FROM:<" <> @from <> ">", 250),
         {:ok, _} <- command(socket, "RCPT TO:<" <> envelope.address <> ">", [250, 251]),
         {:ok, _} <- command(socket, "DATA", 354) do
      submit_body(socket, envelope)
    else
      {:error, code} when is_integer(code) and code in 400..499 -> :temporary
      {:error, _} -> :failed
    end
  end

  defp submit_body(socket, envelope) do
    with :ok <- :ssl.send(socket, [message(envelope), "\r\n.\r\n"]),
         {:ok, reply} <- expect(socket, 250) do
      {:accepted, provider_id(reply)}
    else
      {:error, code} when is_integer(code) and code in 400..499 -> :temporary
      {:error, code} when is_integer(code) and code in 500..599 -> :failed
      _ -> :unknown
    end
  end

  defp command(socket, command, expected) do
    with :ok <- :ssl.send(socket, [command, "\r\n"]), do: expect(socket, expected)
  end

  defp expect(socket, expected) do
    case reply(socket, 30) do
      {:ok, code, text} ->
        if code in List.wrap(expected), do: {:ok, text}, else: {:error, code}

      error ->
        error
    end
  end

  defp reply(_, 0), do: {:error, :invalid_response}

  defp reply(socket, remaining) do
    case :ssl.recv(socket, 0, @timeout) do
      {:ok, <<a, b, c, separator, text::binary>>}
      when a in ?0..?9 and b in ?0..?9 and c in ?0..?9 ->
        case separator do
          ?- -> reply(socket, remaining - 1)
          ?\s -> {:ok, (a - ?0) * 100 + (b - ?0) * 10 + c - ?0, text}
          _ -> {:error, :invalid_response}
        end

      _ ->
        {:error, :invalid_response}
    end
  end

  defp provider_id(text) do
    case Regex.run(~r/\A(?:Ok\s+)?([A-Za-z0-9_-]{16,128})\s*\z/i, text) do
      [_, id] -> id
      _ -> nil
    end
  end

  defp message(envelope) do
    boundary = "ritmica-" <> Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)

    [
      "From: Ritmica <",
      @from,
      ">\r\n",
      "To: <",
      envelope.address,
      ">\r\n",
      encoded_subject(envelope.subject),
      "Message-ID: ",
      Mail.message_id(envelope.id),
      "\r\n",
      :io_lib.format("Date: ~s\r\n", [:httpd_util.rfc1123_date()]),
      "MIME-Version: 1.0\r\n",
      "Content-Type: multipart/alternative; boundary=\"",
      boundary,
      "\"\r\n\r\n",
      part(boundary, "plain", envelope.text),
      part(boundary, "html", envelope.html),
      "--",
      boundary,
      "--"
    ]
  end

  defp encoded_subject(subject) do
    # Limit encoded words to RFC 2047's 75 characters without splitting UTF-8.
    words =
      subject
      |> String.codepoints()
      |> Enum.reduce({[], ""}, fn codepoint, {words, word} ->
        if byte_size(word) + byte_size(codepoint) > 42,
          do: {[word | words], codepoint},
          else: {words, word <> codepoint}
      end)
      |> then(fn {words, word} -> Enum.reverse([word | words]) end)
      |> Enum.map_join("\r\n ", &("=?UTF-8?B?" <> Base.encode64(&1) <> "?="))

    ["Subject: ", words, "\r\n"]
  end

  defp part(boundary, type, content) do
    encoded = Base.encode64(content)
    chunks = for <<line::binary-76 <- encoded>>, do: [line, "\r\n"]

    remainder =
      binary_part(encoded, div(byte_size(encoded), 76) * 76, rem(byte_size(encoded), 76))

    [
      "--",
      boundary,
      "\r\n",
      "Content-Type: text/",
      type,
      "; charset=UTF-8\r\n",
      "Content-Transfer-Encoding: base64\r\n\r\n",
      chunks,
      remainder,
      "\r\n"
    ]
  end
end
