defmodule RitmicaWeb.ScheduleDrawer do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  alias Ritmica.Scheduling.{Journal, Visit}
  alias RitmicaWeb.{AdminFields, GroupsLive, OperationsLive, VisitSheet}
  alias RitmicaWeb.GroupsLive.SessionCard

  def path(base, kind, id, extra \\ %{}) do
    uri = URI.parse(base)

    overlay = Map.merge(%{"record" => to_string(id), "record_kind" => to_string(kind)}, extra)

    original =
      Enum.reject(URI.query_decoder(uri.query || ""), fn {key, _} ->
        Map.has_key?(overlay, key)
      end)

    query = URI.encode_query(original ++ Enum.reject(overlay, fn {_, value} -> is_nil(value) end))

    URI.to_string(%{uri | query: query})
  end

  def visit_context(params),
    do: Map.take(params, ~w(record_focus parent_session parent_kind parent_focus))

  def visit_return(base, %{"parent_kind" => kind, "parent_session" => id} = params)
      when kind in ["group", "personal"],
      do: path(base, kind, id, %{"record_focus" => params["parent_focus"]})

  def visit_return(base, _), do: base

  def edit_personal_visit_path(actor, org, branch, visit, base, extra \\ %{})

  def edit_personal_visit_path(actor, org, branch, %{session_id: id} = visit, base, extra)
      when is_integer(id) do
    with true <- GroupsLive.can_schedule?(org, :personal),
         {:ok, details} <-
           Ritmica.Scheduling.Groups.session(actor, org.id, branch.id, id, :personal),
         true <- SessionCard.editable?(%{kind: :personal, org: org, details: details}) do
      path(
        base,
        :personal,
        id,
        Map.merge(extra, %{"record_edit" => "1", "record_from_visit" => visit.id})
      )
    else
      _ -> nil
    end
  end

  def edit_personal_visit_path(_, _, _, _, _, _), do: nil

  def session(actor, %{id: org}, %{id: branch}, params) do
    with kind when kind in ["group", "personal"] <- params["record_kind"],
         id when is_integer(id) <- AdminFields.id(params["record"]) do
      kind = if kind == "group", do: :group, else: :personal

      case GroupsLive.Workspace.session(actor, org, branch, id, kind, params) do
        {:ok, data} -> data
        _ -> nil
      end
    else
      _ -> nil
    end
  end

  def session(_, _, _, _), do: nil

  def visit(
        actor,
        %{id: org},
        %{id: branch},
        %{"record" => raw, "record_kind" => "visit"} = params
      ) do
    with id when is_integer(id) <- AdminFields.id(raw),
         {:ok, %{branch_id: ^branch} = visit} <- Visit.get(actor, org, id) do
      tab = if params["tab"] in ["history", "notes"], do: params["tab"], else: "details"

      history =
        case tab == "history" && Journal.booking_history(actor, org, id) do
          {:ok, rows} -> rows
          _ -> []
        end

      customer_path =
        case Ritmica.Customers.get(actor, org, visit.customer.id) do
          {:ok, customer} ->
            OperationsLive.path(org, :clients, customer.branch_id, %{
              "client" => visit.customer.id
            })

          _ ->
            nil
        end

      %{visit: visit, tab: tab, history: history, client_path: customer_path}
    else
      _ -> nil
    end
  end

  def visit(_, _, _, _), do: nil

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)
  attr(:base, :string, required: true)
  attr(:actor, :integer, required: true)
  attr(:work_token, :string, required: true)
  attr(:browser, :any, default: nil)
  attr(:ip, :any, default: nil)
  attr(:trigger, :string, default: nil)

  def session_drawer(assigns) do
    ~H"""
    <%= if @data do %>
      <% details = @data.details %>
      <% session = details.session %>
      <% id = session.id %>
      <% editing? = @params["record_edit"] == "1" && SessionCard.editable?(@data) %>
      <% focus = Map.take(@params, ["record_focus"]) %>
      <% from_schedule? = is_binary(@params["series"]) %>
      <% edit_return = if @params["record_from_visit"],
        do: path(@base, :visit, @params["record_from_visit"], visit_context(@params)),
        else: path(@base, @data.kind, id, focus) %>
      <RitmicaWeb.WorkplaceControls.dialog id="schedule-session-drawer" phx-hook="GroupSheet"
        class={["work-sheet", if(editing?, do: "schedule-session-editor", else: "schedule-record-drawer")]}
        aria-label={if editing?, do: gettext("Редактирование занятия"), else: details.service}
        data-return-focus={@trigger} data-focus-when={if editing?, do: "edit", else: "view"}>
        <.link patch={if editing?, do: edit_return, else: @base} replace data-group-close
          aria-label={gettext("Закрыть занятие")} class="ritmica-dialog-close"></.link>
        <header :if={!editing?} class="schedule-drawer-summary">
          <.link :if={from_schedule?} id="schedule-session-back" patch={@base} replace data-group-close
            class="schedule-drawer-back">
            <RitmicaWeb.JournalComponents.journal_icon name="arrow-left" />
            {gettext("К расписанию")}
          </.link>
          <p :if={!from_schedule?} class="work-context-caption">
            {if @data.kind == :group, do: gettext("Групповое занятие"), else: gettext("Персональное занятие")}
          </p>
          <h2>{details.service}</h2>
          <p class="schedule-drawer-time">
            <time datetime={DateTime.to_iso8601(session.starts_at)}>{GroupsLive.Workspace.local(session.starts_at, @data.branch, "%d.%m.%Y")}</time>
            <span>{GroupsLive.Workspace.local(session.starts_at, @data.branch, "%H:%M")}–{GroupsLive.Workspace.local(session.ends_at, @data.branch, "%H:%M")}</span>
          </p>
          <dl class="schedule-overview schedule-overview--session">
            <div><dt>{gettext("Сотрудник")}</dt><dd>{details.trainer}</dd></div>
            <div :if={session.room}><dt>{gettext("Зал / кабинет")}</dt><dd>{session.room}</dd></div>
            <div><dt>{gettext("Запись")}</dt><dd>{booking_mode_label(session.public_booking_mode)}</dd></div>
          </dl>
          <p :if={details.series.comment not in [nil, ""] && Ritmica.Permissions.available?(@data.org, :notes)} class="schedule-summary-note">{details.series.comment}</p>
          <div :if={SessionCard.editable?(@data)} class="schedule-drawer-actions">
            <.link id="schedule-edit-date" patch={path(@base, @data.kind, id, Map.put(focus, "record_edit", "1"))}
              replace class="work-button work-outline">
              <RitmicaWeb.JournalComponents.journal_icon name="pencil" />
              {gettext("Редактировать")}
            </.link>
          </div>
        </header>
        <.live_component module={SessionCard} id={"schedule-session-#{id}"}
          revision={@params["operation"] || id} data={@data} actor={@actor} work_token={@work_token}
          params={@params} browser={@browser} ip={@ip} drawer_base={@base} editing?={editing?} />
      </RitmicaWeb.WorkplaceControls.dialog>
    <% end %>
    """
  end

  defp booking_mode_label(:hidden), do: gettext("Только сотрудники")
  defp booking_mode_label(:phone), do: gettext("По телефону")
  defp booking_mode_label(:online), do: gettext("Онлайн-запись")

  attr(:data, :map, required: true)
  attr(:record, :map, required: true)
  attr(:params, :map, required: true)
  attr(:base, :string, required: true)
  attr(:actor, :integer, required: true)
  attr(:work_token, :string, required: true)
  attr(:purpose, :string, default: nil)
  attr(:trigger, :string, default: nil)
  attr(:host_hook?, :boolean, default: false)

  def visit_drawer(assigns) do
    if assigns.record do
      a = assigns
      %{org: org, branch: branch, branches: branches} = a.data
      %{visit: visit, client_path: client_path} = a.record
      performers = journal_performers(a.actor, org, branch)
      services = journal_services(a.actor, org, branch)

      context = %{
        actor: a.actor,
        work_token: a.work_token,
        purpose: a.purpose,
        visit: visit,
        organization: org,
        branch: branch,
        day: Ritmica.Scheduling.Calendar.local_date(visit.starts_at, branch),
        performers: performers,
        services: services,
        journal_params: %{},
        editor_access:
          {org, Enum.map(branches, & &1.id), Enum.map(performers, & &1.id),
           Enum.map(services, & &1.id)}
      }

      visit_context = visit_context(a.params)
      close = visit_return(a.base, visit_context)
      label = if close == a.base, do: gettext("Закрыть"), else: gettext("Вернуться к занятию")

      nav = %VisitSheet.Navigation{
        params: visit_context,
        return_to: close,
        client_path: client_path,
        external?: false,
        label: label
      }

      assigns =
        assign(a,
          context: context,
          nav: nav,
          editing?: a.params["record_edit"] == "1" && VisitSheet.editable?(visit, org)
        )

      ~H"""
      <VisitSheet.visit_sheet :if={!@editing?} visit={@record.visit} organization={@data.org}
        branch_name={@data.branch.name} context={@context} navigation={@nav} history={@record.history}
        tab={@record.tab} action={@params["visit_action"]} drawer? drawer_base={@base} trigger={@trigger}
        host_hook?={@host_hook?}
        session_edit_path={edit_personal_visit_path(@actor, @data.org, @data.branch, @record.visit, @base, @nav.params)} />
      <RitmicaWeb.WorkplaceControls.dialog :if={@editing?} id="new-booking-sheet" phx-hook={unless @host_hook?, do: "GroupSheet"}
        class="work-sheet booking-dialog appointment-dialog" aria-label={gettext("Редактирование записи")}
        data-return-focus={@trigger}>
        <.link patch={path(@base, :visit, @record.visit.id, @nav.params)} replace data-group-close data-close-visit
          aria-label={gettext("Закрыть")} class="ritmica-dialog-close appointment-close"></.link>
        <div class="booking-editor-container">
          <.live_component module={RitmicaWeb.NewJournalEntry} id="new-journal-entry"
            context={@context} initial={%{"id" => @record.visit.id}} />
        </div>
      </RitmicaWeb.WorkplaceControls.dialog>
      """
    else
      ~H""
    end
  end

  defp journal_performers(actor, org, branch) do
    case Journal.performers(actor, org.id, branch.id) do
      {:ok, rows} -> rows
      _ -> []
    end
  end

  defp journal_services(actor, org, branch) do
    result =
      if Ritmica.Permissions.available?(org, :catalog),
        do: Ritmica.Catalog.branch_services(actor, org.id, branch.id),
        else: Ritmica.Scheduling.Windows.journal_services(actor, org.id, branch.id)

    case result do
      {:ok, rows} -> rows
      _ -> []
    end
  end
end
