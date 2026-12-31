defmodule Ritmica.CRM.Audience do
  @moduledoc false
  import Ecto.Query
  require Ritmica.Search
  alias Ritmica.Customers
  @stages ~w(new contacted booked retained lost)
  def stages, do: @stages

  def matching_name(q, name) do
    from(c in q, where: Ritmica.Search.contains_ci(c.name, ^name))
  end

  @doc false
  def audience(member, criteria) when is_map(criteria) and not is_struct(criteria) do
    query = from(c in Customers.scoped_customers(member), as: :audience, order_by: c.id)

    Enum.reduce_while(criteria, {:ok, query}, fn
      {"name", name}, {:ok, q} ->
        if Ritmica.TextValidation.valid_text?(name, 160) do
          {:cont, {:ok, matching_name(q, name)}}
        else
          {:halt, {:error, :invalid_criteria}}
        end

      {"tag", tag}, {:ok, q} when is_binary(tag) ->
        if Ritmica.TextValidation.valid_text?(tag, 60) do
          tag = String.trim(tag)
          {:cont, {:ok, from(c in q, where: ^tag in c.tags)}}
        else
          {:halt, {:error, :invalid_criteria}}
        end

      {"lifecycle", status}, {:ok, q}
      when status in ~w(new booked first repeat regular sleeping lost) ->
        {:cont, {:ok, Ritmica.CRM.Lifecycle.filter_status(q, member, status)}}

      # A legacy condition still means the historical value in this exact card.
      {"stage", stage}, {:ok, q} when stage in @stages ->
        {:cont, {:ok, from(c in q, where: c.stage == ^stage)}}

      {"category_id", id}, {:ok, q}
      when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807 ->
        {:cont, {:ok, from(c in q, where: c.category_id == ^id)}}

      {"branch_id", id}, {:ok, q}
      when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807 ->
        {:cont, {:ok, from(c in q, where: c.branch_id == ^id)}}

      {key, value}, {:ok, q}
      when key in ~w(last_visit_from last_visit_until turnover pass_status marketing_consent visit_state inactive_days) ->
        case Ritmica.CRM.AudienceFilters.apply(q, member, key, value) do
          {:ok, filtered} -> {:cont, {:ok, filtered}}
          error -> {:halt, error}
        end

      _, _ ->
        {:halt, {:error, :invalid_criteria}}
    end)
  end

  def audience(_, _), do: {:error, :invalid_criteria}
end
