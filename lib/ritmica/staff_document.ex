defmodule Ritmica.StaffDocument do
  @moduledoc false
  use Ecto.ParameterizedType

  def init(opts), do: "ritmica:staff-document:v1:" <> Atom.to_string(Keyword.fetch!(opts, :field))
  def type(_context), do: :string
  def cast(value, _context), do: Ecto.Type.cast(:string, value)

  def dump(nil, _, _), do: {:ok, nil}

  def dump(value, _, context) when is_binary(value) do
    if Ritmica.SecretDigest.configured?(),
      do: {:ok, Base.encode64(Ritmica.SealedPayload.seal(context, value))},
      else: :error
  end

  def load(nil, _, _), do: {:ok, nil}

  def load(encoded, _, context) do
    with {:ok, encrypted} <- Base.decode64(encoded),
         {:ok, plaintext} <- Ritmica.SealedPayload.open(context, encrypted) do
      {:ok, plaintext}
    else
      _ -> :error
    end
  end
end
