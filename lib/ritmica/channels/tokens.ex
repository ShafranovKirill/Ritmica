defmodule Ritmica.Channels.Tokens do
  @moduledoc false

  def generate, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
  def hash(token), do: :crypto.hash(:sha256, token)
  def valid?(token), do: is_binary(token) and byte_size(token) == 43
end
