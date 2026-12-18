defmodule Ritmica.TextValidation do
  @moduledoc false
  def valid_text?(value, max) when is_binary(value),
    do:
      byte_size(value) in 1..(max * 4) and String.valid?(value) and
        String.trim(value) != "" and not String.contains?(value, <<0>>) and
        String.length(value) <= max

  def valid_text?(_, _), do: false
end
