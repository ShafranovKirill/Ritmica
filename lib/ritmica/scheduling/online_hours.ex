defmodule Ritmica.Scheduling.OnlineHours do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Query

  alias Ritmica.Repo
  alias Ritmica.Scheduling.Calendar

  schema "online_booking_hours" do
    field(:branch_id, :id)
    field(:performer_id, :id)
    field(:day, :date)
    field(:minutes, {:array, :integer})
    field(:from_minute, :integer)
    field(:to_minute, :integer)
  end

  def get(branch, performer, day),
    do:
      Repo.get_by(__MODULE__, [branch_id: branch.id, performer_id: performer, day: day],
        prefix: Ecto.get_meta(branch, :prefix) || Repo.organization_prefix()
      )

  def configured(branch, performer, day) do
    case get(branch, performer, day) do
      nil -> nil
      entry -> entry.minutes
    end
  end

  def minutes(branch, performer, day) do
    configured(branch, performer, day) || Enum.to_list(0..1439//branch.booking_step_minutes)
  end

  def window(_, [], _), do: %{}

  def window(branch, performers, %Date.Range{first: first, last: last}) do
    Repo.all(
      from(h in __MODULE__,
        where:
          h.branch_id == ^branch.id and h.performer_id in ^performers and
            h.day >= ^first and h.day <= ^last,
        select: {{h.performer_id, h.day}, h.minutes}
      )
    )
    |> Map.new()
  end

  def allowed_start?(branch, performer, service, starts, now, windows, staff?) do
    if staff? or branch.schedule_mode != nil do
      Calendar.allowed_start?(starts, branch, now) or
        (Calendar.in_booking_window?(starts, branch, now) and
           Ritmica.Scheduling.Window.exact_start?(windows, service, starts))
    else
      public_start?(branch, performer, starts, now)
    end
  end

  def public_start?(branch, performer, starts_at, now) do
    day = Calendar.local_date(starts_at, branch)
    local = DateTime.shift_zone!(starts_at, branch.time_zone)

    case configured(branch, performer, day) do
      nil ->
        Calendar.allowed_start?(starts_at, branch, now)

      minutes ->
        Calendar.in_booking_window?(starts_at, branch, now) and
          local.second == 0 and elem(local.microsecond, 0) == 0 and
          (local.hour * 60 + local.minute) in minutes
    end
  end

  def put(branch, performer, day, minutes, {from, to}) do
    Repo.insert(
      %__MODULE__{
        branch_id: branch.id,
        performer_id: performer,
        day: day,
        minutes: minutes,
        from_minute: from,
        to_minute: to
      },
      on_conflict: {:replace, [:minutes, :from_minute, :to_minute]},
      conflict_target: [:branch_id, :performer_id, :day]
    )
  end

  def working_minutes(branch, day, rules, adjustments \\ []) do
    windows = Calendar.working(branch, day, rules, adjustments)

    candidates =
      Enum.sort(
        Enum.uniq(Enum.to_list(0..1439//5) ++ Enum.to_list(0..1439//branch.booking_step_minutes))
      )

    for minute <- candidates,
        Enum.any?(
          Calendar.local_times(day, Time.add(~T[00:00:00], minute, :minute), branch),
          fn time ->
            stamp = DateTime.to_unix(time, :microsecond)
            Enum.any?(windows, fn {from, to} -> from <= stamp and stamp < to end)
          end
        ),
        do: minute
  end
end
