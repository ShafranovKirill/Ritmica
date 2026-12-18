defmodule Ritmica.Scheduling.BookingSeries do
  @moduledoc "Local calendar recurrence rules for individual bookings and reusable branch templates."

  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Scheduling.{BookingSeriesTemplate, SeriesPlan}

  def templates(actor, org, branch_id) do
    Access.run(actor, org, :book, fn member ->
      with {:ok, _branch} <- Access.branch(member, branch_id) do
        {:ok,
         Repo.all(
           from(t in BookingSeriesTemplate,
             where: t.branch_id == ^branch_id,
             order_by: [t.name, t.id]
           )
         )}
      end
    end)
  end

  def save_template(actor, org, branch_id, form) do
    Access.run_locked(actor, org, :book, "FOR SHARE", fn member ->
      with false <- Ritmica.Permissions.own_only?(member),
           {:ok, _branch} <- Access.branch(member, branch_id),
           {:ok, template} <- template_for_edit(branch_id, form["series_template"]),
           {:ok, frequency, interval, weekdays} <- SeriesPlan.template_pattern(form) do
        template = %{template | organization_id: org, branch_id: branch_id}

        template
        |> BookingSeriesTemplate.changeset(%{
          name: form["series_name"],
          frequency: frequency,
          interval: interval,
          weekdays: weekdays
        })
        |> Repo.insert_or_update()
      else
        true -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  defp template_for_edit(_, id) when id in [nil, "", "new"], do: {:ok, %BookingSeriesTemplate{}}

  defp template_for_edit(branch_id, id) do
    with {:ok, id} <- Ecto.Type.cast(:id, id) do
      Access.found(
        Repo.one(
          from(t in BookingSeriesTemplate,
            where: t.branch_id == ^branch_id and t.id == ^id,
            lock: "FOR UPDATE"
          )
        )
      )
    else
      _ -> {:error, :not_found}
    end
  end

  defdelegate requests(branch, base, form), to: SeriesPlan
  defdelegate request_for_start(branch, base, form, start), to: SeriesPlan
  defdelegate selected_weekdays(form, first), to: SeriesPlan
  defdelegate space_field(branch, start), to: SeriesPlan
  defdelegate apply_template(form, templates), to: SeriesPlan
end
