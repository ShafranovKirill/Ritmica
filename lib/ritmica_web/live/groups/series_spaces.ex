defmodule RitmicaWeb.GroupsLive.SeriesSpaces do
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext

  alias RitmicaWeb.AdminFields
  import RitmicaWeb.GroupsLive.Workspace, only: [local: 2, local: 3, upcoming?: 1, error_text: 2]

  @impl true
  def mount(socket) do
    {:ok, assign(socket, draft: %{}, reviewed: nil, error: nil, key: Ecto.UUID.generate())}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <form id={@id} data-admin-editor data-editor-key={@key} class="admin-stack" phx-submit="preview" phx-change="change" phx-target={@myself}>
      <div :for={%{session: session} <- @details.dates} :if={upcoming?(session)} class="work-card admin-card">
        <SaladUI.Label.label class="service-toggle" for={"series-space-change-#{session.id}"}>
          <RitmicaWeb.WorkplaceControls.checkbox id={"series-space-change-#{session.id}"}
            name={"dates[#{session.id}][selected]"} value="true"
            checked={get_in(@draft, [to_string(session.id), "selected"]) == "true"} />
          {local(session.starts_at, @data.branch)} – {local(session.ends_at, @data.branch, "%H:%M")}
        </SaladUI.Label.label>
        <p>{session.room}</p>
        <RitmicaWeb.SpaceField.field :if={get_in(@draft, [to_string(session.id), "selected"]) == "true"}
          id={"series-space-#{session.id}"} name={"dates[#{session.id}][space_id]"}
          value={get_in(@draft, [to_string(session.id), "space_id"]) || session.space_id}
          service_id={session.service_id} spaces={@data.spaces}
          error={@reviewed && Enum.find_value(@reviewed, &if(&1.id == session.id, do: &1.error))} />
      </div>
      <p :if={@error} role="alert" class="admin-error">{@error}</p>
      <p :if={@reviewed} role="status">{gettext("Доступных занятий: %{count} из %{total}", count: Enum.count(@reviewed, &is_nil(&1.error)), total: length(@reviewed))}</p>
      <div class="admin-actions">
        <RitmicaWeb.WorkplaceControls.button variant="outline">{gettext("Предпросмотр")}</RitmicaWeb.WorkplaceControls.button>
        <RitmicaWeb.WorkplaceControls.button :if={@reviewed && Enum.all?(@reviewed, &is_nil(&1.error))}
          type="button" phx-click="apply" phx-target={@myself} variant="primary">{gettext("Сохранить")}</RitmicaWeb.WorkplaceControls.button>
      </div>
    </form>
    """
  end

  @impl true
  def handle_event("change", params, socket),
    do:
      {:noreply, assign(socket, draft: Map.get(params, "dates", %{}), reviewed: nil, error: nil)}

  def handle_event("preview", params, socket) do
    a = socket.assigns
    draft = Map.get(params, "dates", %{})

    selected =
      for %{session: session} <- a.details.dates,
          upcoming?(session),
          %{"selected" => "true"} = fields <- [draft[to_string(session.id)]] do
        Map.put(session, :space_id, AdminFields.id(fields["space_id"]))
      end

    with true <- length(selected) in 1..104,
         {:ok, reviewed} <-
           Ritmica.Scheduling.preview_existing_spaces(
             a.actor,
             a.data.org.id,
             a.data.branch.id,
             a.data.kind,
             selected
           ) do
      socket = assign(socket, draft: draft, reviewed: reviewed, error: nil)

      if Enum.any?(reviewed, & &1.error),
        do: {:noreply, push_event(socket, "editor:invalid", %{id: a.id})},
        else: {:noreply, socket}
    else
      false ->
        {:noreply,
         assign(socket,
           draft: draft,
           reviewed: nil,
           error: gettext("Выберите от 1 до 104 будущих занятий.")
         )}

      {:error, reason} ->
        {:noreply,
         assign(socket, draft: draft, reviewed: nil, error: error_text(reason, a.data.branch))}
    end
  end

  def handle_event("apply", _, %{assigns: %{reviewed: [_ | _] = rows} = a} = socket) do
    with {:ok, _} <- RitmicaWeb.WorkplaceAuth.current(a.work_token, "staff", a.actor),
         true <- Enum.all?(rows, &is_nil(&1.error)),
         selections = Map.new(rows, &{&1.id, Map.take(&1, [:space_id, :updated_at])}),
         {:ok, _} <-
           Ritmica.Scheduling.change_session_spaces(
             a.actor,
             a.data.org.id,
             a.data.branch.id,
             a.details.series.id,
             a.data.kind,
             selections,
             a.key
           ) do
      send(
        self(),
        {:group_dates_saved, a.revision, a.details.series.id, gettext("Пространства обновлены.")}
      )

      {:noreply,
       socket
       |> assign(draft: %{}, reviewed: nil, error: nil)
       |> push_event("editor:saved", %{id: a.id})}
    else
      {:error, reason} ->
        {:noreply, assign(socket, reviewed: nil, error: error_text(reason, a.data.branch))}

      _ ->
        {:noreply, assign(socket, reviewed: nil, error: error_text(:forbidden, a.data.branch))}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}
end
