defmodule Ritmica.Repo.Migrations.AddStaffThumbnails do
  use Ecto.Migration
  import Ecto.Query

  def up do
    alter table(:performers) do
      add :thumbnail_data, :text
    end

    flush()

    # Legacy portraits that can no longer be decoded keep their original, with initials in lists.
    from(p in "performers", where: not is_nil(p.photo_data), select: {p.id, p.photo_data})
    |> repo().stream(max_rows: 50)
    |> Enum.each(fn {id, photo} ->
      case Ritmica.Publication.Media.staff_thumbnail(photo) do
        {:ok, thumbnail} ->
          repo().update_all(from(p in "performers", where: p.id == ^id),
            set: [thumbnail_data: thumbnail]
          )

        _ ->
          :ok
      end
    end)
  end

  def down do
    alter table(:performers) do
      remove :thumbnail_data
    end
  end
end
