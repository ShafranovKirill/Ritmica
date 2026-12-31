[{ReadContract, _}] = Code.compile_file("core.ex", __DIR__)
ExUnit.start()

defmodule Museum do
  @behaviour ReadContract

  @impl true
  def definition, do: %{key: {:museum, :exhibits}, origin: :direct}

  @impl true
  def read(%{rooms: rooms, access: access}, ids) do
    if Enum.all?(ids, &(Map.has_key?(rooms, &1) and MapSet.member?(access, &1))) do
      pages =
        Map.new(ids, fn id ->
          items = for {object, :public} <- rooms[id], do: %{target: {:exhibit, object}}
          {id, %{items: items, origin: %{kind: :direct}, next: nil}}
        end)

      {:ok, pages}
    else
      {:error, :not_found}
    end
  end
end

defmodule Weather do
  @behaviour ReadContract

  @impl true
  def definition, do: %{key: {:weather, :hot_days}, origin: :rule}

  @impl true
  def read({region, threshold, readings}, ids) do
    by_station = Enum.group_by(readings, &elem(&1, 0))

    if Enum.all?(ids, &(match?({^region, _}, &1) and Map.has_key?(by_station, &1))) do
      pages =
        Map.new(ids, fn id ->
          items =
            for {_, day, temp} <- by_station[id], temp > threshold, do: %{target: {:day, day}}

          {id, %{items: items, origin: %{kind: :rule}, next: nil}}
        end)

      {:ok, pages}
    else
      {:error, :not_found}
    end
  end
end

defmodule ProofTest do
  use ExUnit.Case

  @museum %{rooms: %{1 => [{9, :public}], 2 => [], 3 => []}, access: MapSet.new([1, 2])}
  @a {"west", "a"}
  @b {"west", "b"}
  @c {"east", "c"}
  @weather {"west", 30, [{@a, "Mon", 31}, {@a, "Tue", 27}, {@b, "Fri", 30}, {@c, "Sun", 35}]}

  defp exhibits(ctx, ids) do
    ReadContract.batch(Museum.definition(), {:museum, :exhibits}, ids, &Museum.read(ctx, &1))
  end

  defp hot_days(ids) do
    ReadContract.batch(
      Weather.definition(),
      {:weather, :hot_days},
      ids,
      &Weather.read(@weather, &1)
    )
  end

  defp check(pages) do
    ReadContract.batch(Museum.definition(), {:museum, :exhibits}, [1, 2], fn _ -> {:ok, pages} end)
  end

  test "один контракт сохраняет разные ключи, ответы и происхождение пустоты" do
    for {read, first, second, target, kind} <- [
          {&exhibits(@museum, &1), 1, 2, {:exhibit, 9}, :direct},
          {&hot_days/1, @a, @b, {:day, "Mon"}, :rule}
        ] do
      assert {:ok, pages} = read.([first, second, first])
      assert pages[first] == %{items: [%{target: target}], origin: %{kind: kind}, next: nil}
      assert pages[second] == %{items: [], origin: %{kind: kind}, next: nil}
      assert {:ok, %{^first => page}} = read.([first])
      assert pages[first] == page
    end
  end

  test "закрытый и отсутствующий источник одинаково отклоняют весь пакет" do
    assert exhibits(@museum, [1, 3]) == {:error, :not_found}
    assert exhibits(@museum, [1, 4]) == {:error, :not_found}
    assert hot_days([@a, @c]) == {:error, :not_found}
    assert hot_days([@a, {"west", "d"}]) == {:error, :not_found}
  end

  test "добавление скрытого экспоната не меняет ни одного поля" do
    hidden = put_in(@museum, [:rooms, 2], [{17, :private}])
    assert exhibits(hidden, [1, 2]) == exhibits(@museum, [1, 2])
  end

  test "встречное направление нельзя вывести из прямого" do
    result = ReadContract.batch(Museum.definition(), {:museum, :rooms}, [9], fn _ -> flunk() end)
    assert result == {:error, :bad_request}
  end

  test "пропуск, лишний ключ и подмена ключа при той же длине" do
    {:ok, pages} = exhibits(@museum, [1, 2])
    extra = Map.put(pages, 3, pages[2])

    for broken <- [Map.delete(pages, 2), extra, Map.delete(extra, 2)] do
      assert check(broken) == {:error, :bad_reply}
    end
  end

  test "даже у пустой страницы должен быть заявленный источник" do
    {:ok, pages} = exhibits(@museum, [1, 2])
    assert check(put_in(pages, [2, :origin, :kind], :rule)) == {:error, :bad_reply}
    assert check(update_in(pages, [2], &Map.delete(&1, :origin))) == {:error, :bad_reply}
  end

  test "валидатор пропускает ложный ответ, эталон владельца выявляет его" do
    {:ok, pages} = exhibits(@museum, [1, 2])
    false_positive = put_in(pages, [2, :items], [%{target: {:exhibit, 9}}])
    assert check(false_positive) == {:ok, false_positive}
    expected = for {object, :public} <- @museum.rooms[2], do: %{target: {:exhibit, object}}
    assert pages[2].items == expected
    refute false_positive[2].items == expected
  end
end
