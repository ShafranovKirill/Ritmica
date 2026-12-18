defmodule RitmicaWeb.StudioLive.AssignmentEditor do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.AdminFields, only: [id: 1]
  alias Ritmica.Organizations.BranchTime, as: Calendar
  alias RitmicaWeb.{GroupNavigation, JournalPaths}

  attr(:branches, :list, required: true)
  attr(:selected, :list, required: true)

  def service_branches(assigns) do
    ~H"""
    <section class="service-branch-section" aria-labelledby="service-branch-title">
      <h3 id="service-branch-title">{gettext("Локации")}</h3>
      <input type="hidden" name="branch_ids[]" value="" />
      <div class="service-branch-options">
        <SaladUI.Label.label :for={branch <- @branches} class="service-toggle">
          <RitmicaWeb.WorkplaceControls.checkbox name="branch_ids[]" value={branch.id} checked={branch.id in @selected} />
          {branch.name}
        </SaladUI.Label.label>
      </div>
    </section>
    """
  end

  def selected_branches(%{"branch_ids" => branches}, _, _) when is_list(branches),
    do: branches |> Enum.reject(&(&1 == "")) |> Enum.map(&id/1) |> Enum.uniq()

  def selected_branches(%{"branch_ids" => _}, _, _), do: [nil]

  def selected_branches(_, data, %{id: id}) do
    assigned = Map.get(data.assignments, id, [])
    for branch <- data.branches, branch.id in assigned, do: branch.id
  end

  def selected_branches(_, %{location: location}, nil) when is_integer(location), do: [location]
  def selected_branches(_, %{branches: [branch]}, nil), do: [branch.id]
  def selected_branches(_, _, _), do: []

  attr(:rows, :list, required: true)
  attr(:branches, :list, required: true)
  attr(:org, :integer, required: true)

  def withdrawal_review(assigns) do
    ~H"""
    <section class="admin-stack">
      <strong>{gettext("Подтвердите снятие услуги с выбранных локаций")}</strong>
      <p class="work-hint">{gettext("Новые записи станут недоступны. Уже созданные визиты и занятия сохранятся.")}</p>
      <p :if={@rows != []}>{gettext("Предстоящие записи и занятия, требующие внимания")}</p>
      <ul :if={@rows != []}>
        <li :for={row <- @rows}>
          <% branch = Enum.find(@branches, &(&1.id == row.branch_id)) %>
          <.link navigate={source_path(@org, branch, row)} class="work-inline-link">
            {branch.name} {local_time(row.starts_at, branch)} 
            {if row.type == :visit, do: gettext("Визит"), else: gettext("Занятие")} №{row.id}
          </.link>
        </li>
      </ul>
    </section>
    """
  end

  defp local_time(starts_at, branch) do
    starts_at
    |> DateTime.shift_zone!(branch.time_zone)
    |> Elixir.Calendar.strftime("%d.%m.%Y %H:%M")
  end

  defp source_path(org, branch, %{type: :visit, id: id, starts_at: starts_at}),
    do: JournalPaths.visit_path(org, id, %{"day" => Calendar.local_date(starts_at, branch)})

  defp source_path(org, branch, row),
    do:
      GroupNavigation.session_path(org, branch.id, row.id, %{
        "day" => Calendar.local_date(row.starts_at, branch)
      })
end
