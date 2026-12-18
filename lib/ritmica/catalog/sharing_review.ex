defmodule Ritmica.Catalog.SharingReview do
  @moduledoc "Confirm the exact set of affected locations and the reviewed record revision."
  import Ecto.Query
  alias Ritmica.Repo
  def confirm(%{id: nil}, _, _, _, _, _), do: :ok
  def confirm(_, _, _, same, same, _), do: :ok

  def confirm(old, org, branch, _previous, shared, attrs) do
    others =
      Repo.all(
        from(b in subquery(Ritmica.Organizations.Directory.branch_directory()),
          where: b.organization_id == ^org and b.id != ^branch,
          order_by: b.id,
          select: b.id
        )
      )

    token =
      :crypto.hash(
        :sha256,
        :erlang.term_to_binary(
          {org, branch, old.__struct__, old.id, old.updated_at, shared, others}
        )
      )
      |> Base.url_encode64()

    case attrs["confirmation"] || attrs[:confirmation] do
      ^token ->
        :ok

      nil ->
        {:error,
         {:scope_review, %{token: token, rows: [], count: length(others), shared: shared}}}

      _ ->
        {:error, :stale_editor}
    end
  end
end
