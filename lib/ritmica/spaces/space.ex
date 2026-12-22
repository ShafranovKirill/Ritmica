defmodule Ritmica.Spaces.Space do
  use Ecto.Schema
  import Ecto.Changeset

  alias Ritmica.Catalog.Gallery
  alias Ritmica.Organizations.Branch

  @weekdays ~w(1 2 3 4 5 6 7)

  schema "branch_spaces" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:name, :string)
    field(:name_key, :string)
    field(:draft_key, :string)
    field(:color, :string)
    field(:mode, Ecto.Enum, values: [:exclusive, :shared], default: :exclusive)
    field(:capacity, :integer)
    field(:position, :integer, default: 0)
    field(:service_mode, Ecto.Enum, values: [:all, :selected], default: :all)
    field(:service_ids, {:array, :id}, virtual: true, default: [])
    field(:hours_mode, Ecto.Enum, values: [:branch, :custom], default: :branch)
    field(:weekly_hours, :map)
    field(:description, :string)
    field(:photos, {:array, :map}, default: [])
    field(:archived, :boolean, virtual: true)
    field(:archived_at, :utc_datetime_usec)
    has_many(:closures, Ritmica.Spaces.Closure)
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(space, attrs, branch) do
    space
    |> Ritmica.TextValidation.cast_text(
      attrs,
      [
        :name,
        :color,
        :mode,
        :capacity,
        :service_mode,
        :service_ids,
        :hours_mode,
        :weekly_hours,
        :description,
        :photos,
        :archived
      ],
      name: 160,
      description: 30000
    )
    |> update_change(:name, &Ritmica.TextValidation.trim/1)
    |> prepare_name()
    |> validate_required([:name, :mode, :service_mode, :hours_mode])
    |> validate_length(:name, max: 160)
    |> validate_format(:color, ~r/\A#[0-9a-fA-F]{6}\z/)
    |> validate_number(:capacity, greater_than: 0, less_than_or_equal_to: 2_147_483_647)
    |> validate_capacity()
    |> validate_hours(branch)
    |> validate_length(:description, max: 30_000)
    |> validate_photos()
    |> apply_archive()
  end

  def normalize_name(name), do: name |> String.split() |> Enum.join(" ") |> String.downcase()

  def hours_fit?(%{"enabled" => "false"}, _), do: true

  def hours_fit?(
        %{"enabled" => "true", "from" => from, "to" => to},
        %{"enabled" => "true", "from" => branch_from, "to" => branch_to}
      ) do
    Branch.valid_interval?(from, to) and branch_from <= from and to <= branch_to
  end

  def hours_fit?(_, _), do: false

  defp prepare_name(changeset) do
    case get_field(changeset, :name) do
      name when is_binary(name) ->
        if String.contains?(name, <<0>>),
          do: add_error(changeset, :name, "is invalid"),
          else: put_change(changeset, :name_key, normalize_name(name))

      _ ->
        changeset
    end
  end

  defp validate_capacity(changeset) do
    if get_field(changeset, :mode) == :shared,
      do: validate_required(changeset, :capacity),
      else: changeset
  end

  defp validate_hours(changeset, branch) do
    if get_field(changeset, :hours_mode) == :custom do
      week = get_field(changeset, :weekly_hours)
      branch_week = Branch.opening_hours(branch)

      if is_map(week) and Enum.sort(Map.keys(week)) == @weekdays and
           Enum.all?(@weekdays, &hours_fit?(week[&1], branch_week[&1])) do
        changeset
      else
        add_error(changeset, :weekly_hours, "must fit branch opening hours")
      end
    else
      changeset
    end
  end

  defp validate_photos(changeset) do
    case fetch_change(changeset, :photos) do
      {:ok, nil} -> put_change(changeset, :photos, [])
      {:ok, _} -> Gallery.prepare(changeset, :photos)
      :error -> changeset
    end
  end

  defp apply_archive(changeset) do
    case get_change(changeset, :archived) do
      true ->
        put_change(
          changeset,
          :archived_at,
          get_field(changeset, :archived_at) || DateTime.utc_now()
        )

      false ->
        put_change(changeset, :archived_at, nil)

      _ ->
        changeset
    end
  end
end
