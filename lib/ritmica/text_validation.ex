defmodule Ritmica.TextValidation do
  @moduledoc false

  def trim(nil), do: nil
  def trim(text), do: String.trim(text)

  defp safe?(value, max),
    do:
      is_binary(value) and byte_size(value) <= max * 4 and String.valid?(value) and
        not String.contains?(value, <<0>>)

  def valid_text?(value, max),
    do: safe?(value, max) and String.trim(value) != "" and String.length(value) <= max

  def optional_text?(value, max), do: value in [nil, ""] or valid_text?(value, max)

  # Ecto checks blank strings during cast. Bound raw input before this step.
  # Each changeset checks character length after its own normalization.
  def cast_text(record, attrs, fields, limits) do
    {params, errors} =
      Enum.reduce(limits, {attrs, []}, fn {field, max}, {params, errors} ->
        key = if Map.has_key?(params, field), do: field, else: Atom.to_string(field)
        value = Map.get(params, key)

        if field in fields and not is_nil(value) and not safe?(value, max) do
          {Map.delete(params, key), [field | errors]}
        else
          {params, errors}
        end
      end)

    changeset = Ecto.Changeset.cast(record, params, fields)
    Enum.reduce(errors, changeset, &Ecto.Changeset.add_error(&2, &1, "is invalid"))
  end
end
