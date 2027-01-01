defmodule Ritmica.Scheduling.Occupancy do
  use Ecto.Schema
  import Ecto.Query

  alias Ritmica.Repo

  schema "performer_occupancies" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:performer_id, :id)
    field(:starts_at, :utc_datetime_usec)
    field(:ends_at, :utc_datetime_usec)
    field(:active, :boolean, default: true)
  end

  def reserve(branch, performer_id, {starts_at, ends_at}) do
    row = %{
      organization_id: branch.organization_id,
      branch_id: branch.id,
      performer_id: performer_id,
      starts_at: starts_at,
      ends_at: ends_at
    }

    case Repo.insert_all(__MODULE__, [row], on_conflict: :nothing, returning: true) do
      {1, [occupancy]} ->
        Ritmica.VisitData.Relations.rows(
          [occupancy],
          :reserved_time,
          {:performer, performer_id},
          :occupancy
        )

        {:ok, occupancy}

      {0, []} ->
        {:error, :unavailable}
    end
  end

  # Seat changes must refresh journals without changing the trainer's day.
  def unchanged(id), do: Repo.get!(__MODULE__, id) |> Map.put(:journal_only, true)

  def release(id) do
    Repo.one!(from(o in __MODULE__, where: o.id == ^id))
    |> Ecto.Changeset.change(active: false)
    |> Repo.update!()
  end
end
