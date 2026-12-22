defmodule Ritmica.BranchPanel do
  @moduledoc "Personal quick-panel settings scoped to a branch."
  use Ecto.Schema
  import Ecto.Query

  alias Ritmica.{Access, Repo, Workplace}

  @primary_key false
  schema "branch_panel_preferences" do
    field(:account_id, :id, primary_key: true)
    field(:branch_id, :id, primary_key: true)
    field(:enabled, :boolean, default: false)
    field(:favorites, {:array, :string})
  end

  @doc false
  def journal_preferences(%Access{} = member, branch) do
    actor = member.account_id
    account = if member.id, do: actor, else: Workplace.audit_actor(actor)

    case Repo.get_by(__MODULE__, account_id: account, branch_id: branch) do
      nil -> :defaults
      row -> settings(row)
    end
  end

  def read(actor, org, branch, defaults) do
    case scoped(actor, org, branch, fn account ->
           {:ok, Repo.get_by(__MODULE__, account_id: account, branch_id: branch)}
         end) do
      {:ok, nil} -> %{enabled: false, favorites: Enum.uniq(defaults)}
      {:ok, row} -> settings(row)
      {:error, _} -> %{enabled: false, favorites: []}
    end
  end

  def update(actor, org, branch, defaults, action) do
    scoped(actor, org, branch, fn account ->
      initial = %{
        account_id: account,
        branch_id: branch,
        enabled: false,
        favorites: Enum.uniq(defaults)
      }

      # Only the first command seeds defaults. Lock the resulting row so simultaneous
      # changes from different tabs compose, including when both start with no row.
      Repo.insert_all(__MODULE__, [initial],
        on_conflict: :nothing,
        conflict_target: [:account_id, :branch_id]
      )

      current =
        Repo.one!(
          from(p in __MODULE__,
            where: p.account_id == ^account and p.branch_id == ^branch,
            lock: "FOR UPDATE"
          )
        )

      with {:ok, attrs} <- apply_action(current, action),
           {:ok, saved} <- current |> Ecto.Changeset.change(attrs) |> Repo.update() do
        {:ok, settings(saved)}
      end
    end)
  end

  defp scoped(actor, org, branch, fun) do
    Access.run(actor, org, :member, fn member ->
      with {:ok, _} <- Access.branch(member, branch) do
        # A platform operator enters with a temporary account for authorization.
        # Store their settings against the persistent account only after that check.
        account = if member.id, do: actor, else: Workplace.audit_actor(actor)
        fun.(account)
      end
    end)
  end

  defp settings(row), do: Map.take(row, [:enabled, :favorites])

  defp apply_action(_, {:enable, enabled}) when is_boolean(enabled),
    do: {:ok, %{enabled: enabled}}

  defp apply_action(row, {:favorite, key, selected})
       when is_binary(key) and byte_size(key) in 1..160 and is_boolean(selected) do
    favorites =
      if selected, do: Enum.uniq(row.favorites ++ [key]), else: List.delete(row.favorites, key)

    {:ok, %{favorites: favorites}}
  end

  defp apply_action(_, _), do: {:error, :invalid_preference}
end
