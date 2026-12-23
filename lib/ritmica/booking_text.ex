defmodule Ritmica.BookingText do
  @moduledoc "Sparse English edits alongside the existing Russian columns."
  import Ecto.Changeset

  def restore(cs, %{"translations" => %{} = previous}),
    do: put_change(cs, :translations, previous)

  def restore(cs, _), do: cs

  def cast(cs, attrs, fields) do
    input = Map.get(attrs, "translations", Map.get(attrs, :translations, %{}))
    limits = Map.new(fields, fn {key, max} -> {Atom.to_string(key), max} end)

    with %{} <- input,
         [] <- Map.keys(input) -- ["en"],
         %{} = patch <- Map.get(input, "en", %{}),
         true <- Enum.all?(patch, fn {key, value} -> valid?(value, limits[key]) end) do
      old = cs.data.translations || %{}

      ru =
        Enum.reduce(fields, old["ru"] || %{}, fn {field, _}, values ->
          if changed?(cs, field) or get_field(cs, field) != nil,
            do: Map.put(values, Atom.to_string(field), get_field(cs, field)),
            else: values
        end)

      en = Map.merge(old["en"] || %{}, Map.new(patch, fn {k, v} -> {k, String.trim(v)} end))

      {cs, en} =
        if Map.has_key?(cs.data, :public_name_en) do
          cond do
            Map.has_key?(patch, "public_name") ->
              name = en["public_name"]
              {put_change(cs, :public_name_en, if(name != "", do: name)), en}

            changed?(cs, :public_name_en) or !Map.has_key?(en, "public_name") ->
              {cs, Map.put(en, "public_name", get_field(cs, :public_name_en))}

            true ->
              {cs, en}
          end
        else
          {cs, en}
        end

      if is_nil(cs.data.translations) and input == %{},
        do: cs,
        else: put_change(cs, :translations, %{"ru" => ru, "en" => en})
    else
      _ -> add_error(cs, :translations, "is invalid")
    end
  end

  defp valid?(text, max)
       when is_binary(text) and is_integer(max) and byte_size(text) <= max * 4 do
    String.valid?(text) and Ritmica.TextValidation.optional_text?(String.trim(text), max) and
      case text do
        "tiptap:" <> json ->
          max >= 30000 and
            match?(
              {:ok, %{"type" => "doc", "content" => blocks}} when is_list(blocks),
              Jason.decode(json)
            )

        _ ->
          true
      end
  end

  defp valid?(_, _), do: false
end
