defmodule Ritmica.Reports.Timeline do
  @moduledoc false
  import Ecto.Query
  @page_size Ritmica.ListPage.size()
  def direction(%{direction: :desc}), do: :desc
  def direction(_), do: :asc

  def timeline(query, filters, date_field \\ :starts_at, id_field \\ :id) do
    direction = direction(filters)
    ordered = order_by(query, ^[{direction, date_field}, {direction, id_field}])

    case {filters[:cursor], direction} do
      {{at, id}, :desc} ->
        where(
          ordered,
          [r],
          field(r, ^date_field) < ^at or
            (field(r, ^date_field) == ^at and field(r, ^id_field) < ^id)
        )

      {{at, id}, :asc} ->
        where(
          ordered,
          [r],
          field(r, ^date_field) > ^at or
            (field(r, ^date_field) == ^at and field(r, ^id_field) > ^id)
        )

      _ ->
        ordered
    end
  end

  def page(rows, cursor) do
    {visible, extra} = Enum.split(rows, @page_size)
    {visible, if(extra != [], do: cursor.(List.last(visible)))}
  end

  def page_limit, do: @page_size + 1
end
