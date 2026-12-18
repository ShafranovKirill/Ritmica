defmodule Ritmica.Publication.PublishReviewed do
  @moduledoc false

  alias Ritmica.Repo

  def run(
        %{
          form_id: id,
          revision: revision,
          version_id: version,
          primary_form_id: primary,
          address: address
        },
        mark_ready,
        publish
      )
      when is_integer(id) and is_integer(revision) do
    Repo.transact(fn ->
      with {:ok, _} <- mark_ready.(id, revision) do
        publish.(id, revision, {:reviewed, version, primary, address})
      end
    end)
  end

  def run(_, _, _), do: {:error, :publication_not_ready}
end
