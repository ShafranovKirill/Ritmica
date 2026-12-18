defmodule Ritmica.Spaces.Closure do
  use Ecto.Schema
  import Ecto.Changeset

  alias Ritmica.Organizations.BranchTime, as: Calendar

  schema "branch_space_closures" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:space_id, :id)
    field(:starts_at, :utc_datetime_usec)
    field(:ends_at, :utc_datetime_usec)
    field(:reason, :string)
  end

  def changeset(attrs, branch) do
    params = %{
      starts_at: datetime(value(attrs, :starts_at), branch, :start),
      ends_at: datetime(value(attrs, :ends_at), branch, :end),
      reason: value(attrs, :reason)
    }

    %__MODULE__{}
    |> cast(params, [:starts_at, :ends_at, :reason])
    |> validate_required([:starts_at, :ends_at])
    |> validate_length(:reason, max: 500)
    |> validate_chronology()
  end

  defp validate_chronology(changeset) do
    with %DateTime{} = from <- get_field(changeset, :starts_at),
         %DateTime{} = to <- get_field(changeset, :ends_at),
         false <- Calendar.before?(from, to) do
      add_error(changeset, :ends_at, "must be after the start")
    else
      _ -> changeset
    end
  end

  defp datetime(%DateTime{} = timestamp, _, _), do: DateTime.shift_zone!(timestamp, "Etc/UTC")

  defp datetime(string, branch, edge) when is_binary(string) do
    case DateTime.from_iso8601(string) do
      {:ok, datetime, _} -> datetime
      _ -> local_datetime(string, branch, edge)
    end
  end

  defp datetime(_, _, _), do: nil

  defp local_datetime(string, branch, edge) do
    value = if byte_size(string) == 16, do: string <> ":00", else: string

    with {:ok, local} <- NaiveDateTime.from_iso8601(value) do
      times =
        Calendar.local_times(NaiveDateTime.to_date(local), NaiveDateTime.to_time(local), branch)

      if edge == :start, do: List.first(times), else: List.last(times)
    else
      _ -> nil
    end
  end

  defp value(attrs, key), do: Map.get(attrs, key, Map.get(attrs, Atom.to_string(key)))
end
