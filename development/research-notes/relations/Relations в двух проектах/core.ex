defmodule ReadContract do
  @moduledoc "Проверка одного пакетного чтения с короткими списками без продолжения."

  @callback definition() :: %{key: {atom(), atom()}, origin: atom()}
  @callback read(term(), [term()]) :: {:ok, map()} | {:error, :not_found}

  # Описание и функция приходят из кода приложения. Входные данные не выбирают модуль.
  def batch(%{key: key, origin: origin}, key, [_ | _] = ids, read) do
    ids = Enum.uniq(ids)

    case read.(ids) do
      {:ok, pages} when is_map(pages) and map_size(pages) == length(ids) ->
        if Enum.all?(ids, &page?(Map.get(pages, &1), origin)),
          do: {:ok, pages},
          else: {:error, :bad_reply}

      {:error, :not_found} ->
        {:error, :not_found}

      _ ->
        {:error, :bad_reply}
    end
  end

  def batch(_, _, _, _), do: {:error, :bad_request}

  defp page?(%{items: items, origin: %{kind: kind}, next: nil}, kind) when is_list(items) do
    Enum.all?(items, &match?(%{target: {type, _}} when is_atom(type), &1))
  end

  defp page?(_, _), do: false
end
