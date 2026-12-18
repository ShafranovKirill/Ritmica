defmodule Ritmica.Scheduling.EditorOptions do
  @field_keys ~w(categories color visitor_name confirmation email_reminder_hours other_reminder_hours)
  def options(base, attrs) do
    options = Map.take(attrs, [:duration_minutes, :buffer_after_minutes, :editor_fields])

    options =
      if Map.has_key?(base, :service_id) do
        options |> Map.merge(Map.take(attrs, [:space_id])) |> Map.put(:admin_space_required, true)
      else
        options
      end

    with true <- map_size(options) == 0 or Map.has_key?(base, :service_id),
         true <-
           not Map.has_key?(attrs, :duration_minutes) or
             duration?(attrs[:duration_minutes]),
         true <-
           not Map.has_key?(attrs, :buffer_after_minutes) or
             minutes?(attrs[:buffer_after_minutes], 0..60),
         true <- fields_valid?(Map.get(attrs, :editor_fields, %{})) do
      {:ok, options}
    else
      _ -> {:error, :invalid_selection}
    end
  end

  def duration?(n), do: is_integer(n) and n in 1..1440
  def minutes?(n, range), do: is_integer(n) and n in range and rem(n, 5) == 0

  def valid_name?(s, max),
    do:
      is_binary(s) and String.valid?(s) and String.trim(s) != "" and String.length(s) <= max and
        not String.contains?(s, <<0>>)

  defp fields_valid?(f) when is_map(f) do
    Enum.all?(Map.keys(f), &(&1 in @field_keys)) and
      (f["color"] in [nil, "", "default"] or
         (is_binary(f["color"]) and Regex.match?(~r/\A#[0-9a-fA-F]{6}\z/, f["color"]))) and
      (f["visitor_name"] in [nil, ""] or valid_name?(f["visitor_name"], 160)) and
      f["confirmation"] in [nil, true, false] and
      Enum.all?(~w(email_reminder_hours other_reminder_hours), fn k ->
        is_nil(f[k]) or (is_integer(f[k]) and f[k] in 0..720)
      end) and
      is_list(Map.get(f, "categories", [])) and
      Enum.all?(Map.get(f, "categories", []), &valid_name?(&1, 100))
  end

  defp fields_valid?(_), do: false
end
