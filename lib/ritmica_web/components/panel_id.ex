defmodule RitmicaWeb.PanelId do
  @moduledoc false
  def id_param(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :invalid_input}
    end
  end

  def id_param(_), do: {:error, :invalid_input}
end
