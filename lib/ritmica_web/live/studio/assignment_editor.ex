defmodule RitmicaWeb.StudioLive.AssignmentEditor do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.StudioLive.Editor, only: [editor: 1]
  import RitmicaWeb.AdminFields, only: [id: 1]

  alias Ritmica.Catalog.Assignments
  alias Ritmica.Repo
  alias Ritmica.Scheduling.Calendar
  alias RitmicaWeb.{GroupsLive, JournalPaths}

  attr(:kind, :atom, required: true)
  attr(:record, :map, required: true)
  attr(:context, :map, required: true)
  attr(:branches, :list, required: true)
  attr(:assigned, :list, required: true)

  def form(assigns) do
    ~H"""
    <details :if={@branches != []} class="admin-detail">
      <summary>{gettext("Назначения по филиалам")}</summary>
      <.assignment_fields {assigns} />
    </details>
    """
  end

  def assignment_fields(assigns) do
    ~H"""
      <.editor
        :let={{values, _errors}}
        id={"editor-#{@kind}-assignments-#{@record.id}"}
        context={@context}
        revision={Repo.revision(@record)}
        review={&review(@context, @kind, @record.id, &1, &2)}
        save={&save(@context, @kind, @record.id, &1, &2)}
        button={gettext("Проверить изменения")}
      >
        <:review_details :let={rows}>
          <p :if={rows == []} class="work-hint">{gettext("Предстоящих записей и занятий для снятия нет.")}</p>
          <p :if={rows != []}>{gettext("Предстоящие записи и занятия, требующие внимания")}</p>
          <ul :if={rows != []}>
            <li :for={row <- rows}>
              <% branch = Enum.find(@branches, &(&1.id == row.branch_id)) %>
              <.link navigate={source_path(@context.org, branch, row)} class="work-inline-link">
                {branch.name} · {local_time(row.starts_at, branch)} ·
                {if row.type == :visit, do: gettext("Визит"), else: gettext("Занятие")} №{row.id}
              </.link>
            </li>
          </ul>
          <p class="work-hint">{gettext("Подтверждение изменит доступность для новых записей. Уже созданные записи сохранятся. После повторного назначения онлайн-запись можно включить в филиале.")}</p>
        </:review_details>
        <fieldset class="admin-options">
          <legend>{gettext("Филиалы")}</legend>
          <input type="hidden" name="branch_ids[]" value="" />
          <SaladUI.Label.label :for={branch <- @branches}>
            <RitmicaWeb.WorkplaceControls.checkbox
              name="branch_ids[]"
              value={branch.id}
              checked={branch.id in selected(values, @assigned)}
            /> {branch.name}
          </SaladUI.Label.label>
        </fieldset>
      </.editor>

    """
  end

  defp review(context, kind, record, params, org),
    do:
      Assignments.preview(
        context.actor,
        org.id,
        kind,
        record,
        selected(params, []),
        params["revision"]
      )

  defp save(context, kind, record, params, org),
    do:
      Assignments.replace(
        context.actor,
        org.id,
        kind,
        record,
        selected(params, []),
        params["revision"],
        params["confirmation"]
      )

  defp selected(%{"branch_ids" => ids}, _) when is_list(ids),
    do: ids |> Enum.reject(&(&1 == "")) |> Enum.map(&id/1)

  defp selected(values, fallback),
    do: if(Map.has_key?(values, "branch_ids"), do: [nil], else: fallback)

  defp local_time(starts_at, branch) do
    starts_at
    |> DateTime.shift_zone!(branch.time_zone)
    |> Elixir.Calendar.strftime("%d.%m.%Y %H:%M")
  end

  defp source_path(org, branch, %{type: :visit, id: id, starts_at: starts_at}),
    do: JournalPaths.visit_path(org, id, %{"day" => Calendar.local_date(starts_at, branch)})

  defp source_path(org, branch, row),
    do:
      GroupsLive.session_path(org, branch.id, row.id, %{
        "day" => Calendar.local_date(row.starts_at, branch)
      })
end
