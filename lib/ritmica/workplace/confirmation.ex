defmodule Ritmica.Workplace.Confirmation do
  @moduledoc false
  @doc false
  def confirmed?(actor, scope, proof) when is_binary(proof) and byte_size(proof) <= 1_024 do
    purpose = purpose(actor, scope)

    match?(
      {:ok, {^actor, ^purpose}},
      Ritmica.Signing.verify("workplace operation", proof, max_age: 300)
    )
  end

  def confirmed?(_, _, _), do: false

  def purpose(actor, scope) do
    value = :erlang.term_to_binary({actor, scope}, [:deterministic])
    "confirm:" <> Base.url_encode64(:crypto.hash(:sha256, value), padding: false)
  end
end
