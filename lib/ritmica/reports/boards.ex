defmodule Ritmica.Reports.Boards do
  @moduledoc "Named report boards. Sharing grants access to the layout only."
  use Ecto.Schema
  import Ecto.Query
  alias Ritmica.{Access, CRM, Repo}
  alias Ritmica.Reports.Catalog

  @primary_key {:id, Ecto.UUID, autogenerate: true}
  schema "report_boards" do
    field(:organization_id, :id)
    field(:owner_id, :id)
    field(:name, :string)
    field(:revision, :integer, default: 1)
    field(:cards, {:array, :map}, default: [])
    field(:goals, {:array, :map}, default: [])
    field(:presets, :map, default: %{})
    field(:grants, :map, default: %{})
  end

  defmodule View do
    use Ecto.Schema
    @primary_key false
    schema "report_board_views" do
      field(:organization_id, :id, primary_key: true)
      field(:board_id, Ecto.UUID, primary_key: true)
      field(:account_id, :id, primary_key: true)
      field(:preset, :string)
    end
  end

  def create(actor, org, name) do
    scoped(actor, org, fn ->
      if CRM.valid_text?(name, 100),
        do:
          Repo.insert(%__MODULE__{organization_id: org, owner_id: actor, name: String.trim(name)}),
        else: {:error, :invalid_name}
    end)
  end

  def list(actor, org) do
    scoped(actor, org, fn ->
      key = to_string(actor)

      {:ok,
       Repo.all(
         from(b in __MODULE__,
           where:
             b.organization_id == ^org and
               (b.owner_id == ^actor or fragment("jsonb_exists(?, ?)", b.grants, ^key)),
           order_by: [b.name, b.id],
           select: map(b, [:id, :name, :revision])
         )
       )
       |> Ritmica.Reports.Relations.rows(:visible_boards, {:account, actor}, :report_board)}
    end)
  end

  def read(actor, org, id) do
    scoped(actor, org, fn ->
      with {:ok, board, role} <- board(actor, org, id) do
        view = Repo.get_by(View, organization_id: org, board_id: board.id, account_id: actor)
        preset = view && view.preset

        {:ok,
         %{board: board, role: role, preset: preset, filters: Map.get(board.presets, preset, %{})}}
      end
    end)
  end

  def card(actor, org, id, number, first, last, page_filters \\ %{}) do
    scoped(actor, org, fn ->
      with {:ok, view} <- read(actor, org, id),
           %{} = placement <- Enum.find(view.board.cards, &(&1["number"] == number)),
           filters = Map.get(placement, "filters", Map.merge(view.filters, page_filters)),
           {:ok, result} <-
             Ritmica.Reports.CardQuery.read(actor, org, number, first, last, filters) do
        goals = for g <- view.board.goals, g["number"] == number, do: goal_progress(g, result)
        {:ok, Map.put(result, :goals, goals)}
      else
        nil -> {:error, :not_found}
        error -> error
      end
    end)
  end

  defp goal_progress(g, result) do
    {:ok, start} = Date.from_iso8601(g["start"])
    length = %{"month" => 1, "quarter" => 3, "year" => 12}[g["period"]]
    finish = start |> Date.shift(month: length) |> Date.add(-1)
    matches = Enum.filter(result.totals, &(&1.unit == g["unit"] and &1.series == g["series"]))

    cond do
      start != result.first or finish != result.last ->
        %{goal: g, reason: :different_period}

      Map.get(g, "filters", %{}) != result.filters ->
        %{goal: g, reason: :different_filters}

      length(matches) != 1 ->
        %{goal: g, reason: :no_comparable_value}

      true ->
        [row] = matches

        value =
          if is_nil(row.denominator),
            do: row.value,
            else: if(row.denominator > 0, do: row.value / row.denominator)

        if is_nil(value),
          do: %{goal: g, reason: :empty_denominator},
          else: %{goal: g, value: value, progress: value / g["target"]}
    end
  end

  def select_preset(actor, org, id, preset) do
    scoped(actor, org, fn ->
      with {:ok, board, _} <- board(actor, org, id),
           true <- is_nil(preset) or Map.has_key?(board.presets, preset) do
        Repo.insert(%View{organization_id: org, board_id: id, account_id: actor, preset: preset},
          on_conflict: [set: [preset: preset]],
          conflict_target: [:organization_id, :board_id, :account_id]
        )
      else
        false -> {:error, :unknown_preset}
        error -> error
      end
    end)
  end

  def share(actor, org, id, revision, account, role)
      when is_integer(account) and role in [:editor, :viewer, :remove] do
    change(actor, org, id, revision, fn board, current_role ->
      with :owner <- current_role,
           true <- account != board.owner_id,
           :ok <- recipient(account, org, role) do
        key = to_string(account)

        grants =
          if role == :remove,
            do: Map.delete(board.grants, key),
            else: Map.put(board.grants, key, to_string(role))

        {:ok, %{grants: grants}}
      else
        _ -> {:error, :forbidden}
      end
    end)
  end

  defp recipient(_, _, :remove), do: :ok

  defp recipient(account, org, _) do
    with {:ok, member} <- Access.authorize(account, org, :reports), do: CRM.staff_manager(member)
  end

  def save(actor, org, id, revision, attrs) when is_map(attrs) do
    change(actor, org, id, revision, fn board, role ->
      with true <- role in [:owner, :editor],
           true <- Map.keys(attrs) -- [:name, :cards, :presets, :goals] == [],
           candidate = Map.merge(board, attrs),
           true <-
             CRM.valid_text?(candidate.name, 100) and valid_cards?(candidate.cards) and
               valid_presets?(candidate.presets) and valid_goals?(candidate.goals) do
        {:ok, attrs}
      else
        false when role == :viewer -> {:error, :forbidden}
        _ -> {:error, :invalid_layout}
      end
    end)
  end

  defp change(actor, org, id, revision, fun) do
    scoped(actor, org, fn ->
      with {:ok, board, role} <- board(actor, org, id),
           true <- revision == board.revision,
           {:ok, attrs} <- fun.(board, role) do
        board |> Ecto.Changeset.change(Map.put(attrs, :revision, revision + 1)) |> Repo.update()
      else
        false -> {:error, :stale_revision}
        error -> error
      end
    end)
  end

  defp scoped(actor, org, fun) do
    Access.run_in_block(actor, org, :reports, :reports_and_payroll, fn member ->
      with :ok <- CRM.staff_manager(member), do: fun.()
    end)
  end

  defp board(actor, org, id) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         %__MODULE__{} = board <-
           Repo.one(
             from(b in __MODULE__,
               where: b.organization_id == ^org and b.id == ^uuid,
               lock: "FOR UPDATE"
             )
           ) do
      case {board.owner_id, board.grants[to_string(actor)]} do
        {^actor, _} -> {:ok, board, :owner}
        {_, "editor"} -> {:ok, board, :editor}
        {_, "viewer"} -> {:ok, board, :viewer}
        _ -> {:error, :not_found}
      end
      |> tap(fn
        {:ok, board, _} ->
          Ritmica.Reports.Relations.rows(
            [board],
            :visible_boards,
            {:account, actor},
            :report_board
          )

        _ ->
          :ok
      end)
    else
      _ -> {:error, :not_found}
    end
  end

  defp valid_cards?(rows) when is_list(rows) and length(rows) <= 200 do
    Enum.all?(rows, fn
      %{"number" => n, "width" => w, "hidden" => h} = row ->
        Catalog.get(n) != nil and w in ~w(1/3 1/2 2/3 full) and is_boolean(h) and
          is_map(Map.get(row, "filters", %{}))

      _ ->
        false
    end) and Enum.uniq_by(rows, & &1["number"]) == rows
  end

  defp valid_cards?(_), do: false

  defp valid_presets?(presets) when is_map(presets) and map_size(presets) <= 100,
    do:
      Enum.all?(presets, fn {name, filters} -> CRM.valid_text?(name, 100) and is_map(filters) end)

  defp valid_presets?(_), do: false

  defp valid_goals?(goals) when is_list(goals) and length(goals) <= 100 do
    Enum.all?(goals, fn
      %{
        "number" => n,
        "unit" => unit,
        "series" => series,
        "period" => period,
        "start" => start,
        "target" => target
      } ->
        Catalog.get(n) != nil and CRM.valid_text?(series, 60) and CRM.valid_text?(unit, 30) and
          valid_start?(start, period) and is_number(target) and
          target > 0

      _ ->
        false
    end)
  end

  defp valid_goals?(_), do: false

  defp valid_start?(start, period) when is_binary(start) do
    case Date.from_iso8601(start) do
      {:ok, %Date{day: 1, month: m}} ->
        period == "month" or (period == "year" and m == 1) or
          (period == "quarter" and m in [1, 4, 7, 10])

      _ ->
        false
    end
  end

  defp valid_start?(_, _), do: false
end
