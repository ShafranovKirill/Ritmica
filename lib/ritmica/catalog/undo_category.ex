defmodule Ritmica.Catalog.UndoCategory do
  @moduledoc "Lock and compare the category before compensating a catalog edit."
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Catalog.Category

  def validate_result(:category, organization_id, subject_id, %Category{} = saved, prefix) do
    if saved.organization_id == organization_id and
         (is_nil(subject_id) or saved.id == subject_id) and
         (Ecto.get_meta(saved, :prefix) || "public") == prefix,
       do: :ok,
       else: {:error, :unsupported_undo}
  end

  def validate_result(_, _, _, _, _), do: {:error, :unsupported_undo}

  def snapshot(:category, organization_id, id, prefix) do
    case Repo.one(
           from(c in Category,
             where: c.id == ^id and c.organization_id == ^organization_id,
             lock: "FOR NO KEY UPDATE"
           ),
           prefix: prefix
         ) do
      nil -> {:error, :not_found}
      category -> {:ok, category_data(category)}
    end
  end

  defp category_data(category) do
    %{
      "name" => category.name,
      "translations" => category.translations,
      "position" => category.position,
      "branch_ids" => category.branch_ids,
      "owner_branch_id" => category.owner_branch_id,
      "revision" => Repo.revision(category)
    }
  end

  def compensate(receipt) do
    with {:ok, current} <- locked_snapshot(receipt),
         :ok <- same?(current, receipt.after),
         do: restore(receipt, current)
  end

  defp locked_snapshot(%{kind: "category", organization_id: org, subject_id: id} = receipt) do
    case Repo.one(
           from(c in Category,
             where: c.id == ^id and c.organization_id == ^org,
             lock: "FOR UPDATE"
           ),
           prefix: Ecto.get_meta(receipt, :prefix)
         ) do
      nil -> {:error, :undo_conflict}
      category -> {:ok, category}
    end
  end

  defp same?(%Category{} = current, expected), do: compare_data(category_data(current), expected)

  defp compare_data(actual, expected) do
    if actual == expected, do: :ok, else: {:error, :undo_conflict}
  end

  defp restore(%{kind: "category", before: nil}, %Category{} = category) do
    case Ritmica.Catalog.delete_unused_category(category) do
      {:error, reason} when reason in [:category_in_use, :category_in_form] ->
        {:error, :undo_has_dependencies}

      result ->
        result
    end
  end

  defp restore(%{kind: "category", before: before}, %Category{} = category) do
    category
    |> Category.changeset(%{name: before["name"]})
    |> Ritmica.BookingText.restore(before)
    |> Ecto.Changeset.change(
      position: before["position"],
      branch_ids: before["branch_ids"],
      owner_branch_id: before["owner_branch_id"]
    )
    |> Repo.update()
  end
end
