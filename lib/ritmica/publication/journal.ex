defmodule Ritmica.Publication.Journal do
  @moduledoc "Published form choices and eligible offer pairs for the staff journal."
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Scheduling.PublicSessions

  def window_forms(actor, org, branch) do
    PublicSessions.window_forms(actor, org, branch, fn -> forms(org, branch) end)
  end

  def window_slots(actor, org, branch, service, people, dates, form) do
    PublicSessions.window_slots(
      actor,
      org,
      branch,
      service,
      people,
      dates,
      selection(form, branch)
    )
  end

  def explain_window(actor, org, branch, person, service, start, form) do
    PublicSessions.explain_window(
      actor,
      org,
      branch,
      person,
      service,
      start,
      selection(form, branch)
    )
  end

  defp forms(org, branch_id) do
    Repo.all(
      from(p in Ritmica.Publication.Page,
        join: v in Ritmica.Publication.Version,
        on: p.version_id == v.id and p.id == v.form_id,
        where: p.organization_id == ^org and is_nil(p.archived_at),
        order_by: p.id,
        select: {p.name, p.id, v.content}
      )
    )
    |> Enum.filter(fn {_, _, content} ->
      Ritmica.Publication.PublishedForm.branch?(content, branch_id)
    end)
    |> Ritmica.Publication.Relations.rows(
      :window_forms,
      {:location, branch_id},
      :form,
      &elem(&1, 1)
    )
    |> Enum.map(fn {name, id, _} -> {name, id} end)
  end

  defp selection(nil, _branch), do: nil
  defp selection(form, branch), do: fn company -> published_pairs(company, branch, form) end

  defp published_pairs(company, branch, form) do
    alias Ritmica.Publication.PublishedForm

    with {:ok, _, version} <- PublishedForm.active(company.id, {:branch, {:id, form}, branch}),
         true <- Ritmica.Publication.ConditionalPaths.individual?(version.content),
         {:ok, catalog} <-
           PublishedForm.catalog(
             company,
             version.content
           ) do
      for o <- catalog.offerings,
          o.branch.id == branch and
            Ritmica.Publication.IndividualScenario.allows?(version.content, o),
          into: MapSet.new(),
          do: {o.service.id, o.performer.id}
    else
      _ -> MapSet.new()
    end
  end
end
