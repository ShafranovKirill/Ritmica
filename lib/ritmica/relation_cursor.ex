defmodule Ritmica.RelationCursor do
  @moduledoc """
  Opaque continuation for Relix. Owners must rebuild :cursor_scope from
  current server-side grants on every call and authorize the actual read.
  Include the active route and visibility constraints in :permissions.
  """
  @behaviour Relix.Relations.Cursor

  @salt "ritmica.relations.cursor.v1"
  @ttl 900

  @impl true
  def encode(ctx, binding, %{binding: binding} = position) do
    with {:ok, scope} <- scope(ctx), {:ok, key} <- secret() do
      {:ok, Phoenix.Token.encrypt(key, @salt, {scope, position}, max_age: @ttl)}
    end
  end

  def encode(_, _, _), do: :error

  @impl true
  def decode(ctx, binding, token) when is_binary(token) do
    with {:ok, scope} <- scope(ctx),
         {:ok, key} <- secret(),
         {:ok, {^scope, %{binding: ^binding} = position}} <-
           Phoenix.Token.decrypt(key, @salt, token, max_age: @ttl) do
      {:ok, position}
    else
      {:error, :unavailable} = error -> error
      _ -> :error
    end
  end

  def decode(_, _, _), do: :error

  defp scope(%{cursor_scope: %{actor: a, permissions: p, company: c, channel: ch} = scope})
       when not is_nil(a) and not is_nil(p) and not is_nil(c) and not is_nil(ch),
       do: {:ok, scope}

  defp scope(_), do: :error

  defp secret do
    case Application.get_env(:ritmica, :relation_cursor_secret) do
      key when is_binary(key) and byte_size(key) >= 32 -> {:ok, key}
      _ -> {:error, :unavailable}
    end
  end
end
