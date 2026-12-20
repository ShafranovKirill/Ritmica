defmodule RitmicaWeb.EntityNotes do
  @moduledoc "Internal notes. The host provides the scoped target and authenticated staff session."
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext
  alias Ritmica.{Notes, Workplace}
  alias RitmicaWeb.AdminFields

  @impl true
  def update(assigns, socket) do
    scope = {assigns.org.id, assigns.actor, assigns.target}
    socket = assign(socket, assigns)

    socket =
      if socket.assigns[:scope] == scope do
        socket
      else
        assign(socket,
          scope: scope,
          creating: false,
          return_focus: false,
          editing: nil,
          body: "",
          key: Workplace.random_token(),
          error: nil,
          notice: nil,
          previous: [],
          cursor: nil
        )
      end

    {:ok,
     socket
     |> assign_new(:on_demand, fn -> false end)
     |> assign_new(:purpose, fn -> "staff" end)
     |> load(socket.assigns.cursor)}
  end

  defp load(socket, cursor) do
    a = socket.assigns

    case Notes.page(a.actor, a.org.id, a.target, cursor) do
      {:ok, %{rows: []}} when not is_nil(cursor) ->
        previous(socket)

      {:ok, page} ->
        socket =
          if a.editing && !(page.write? && (a.editing.author_id == a.actor || page.moderate?)),
            do: reset(socket),
            else: socket

        assign(socket, page: page, cursor: cursor, previous: if(cursor, do: a.previous, else: []))

      _ ->
        assign(socket,
          page: nil,
          editing: nil,
          body: "",
          key: Workplace.random_token(),
          error: gettext("Заметки недоступны.")
        )
    end
  end

  defp previous(%{assigns: %{previous: [cursor | rest]}} = socket),
    do: socket |> assign(previous: rest) |> load(cursor)

  defp previous(socket), do: load(socket, nil)

  @impl true
  def handle_event(event, params, socket) do
    %{actor: actor, work_token: token, purpose: purpose} = socket.assigns

    case RitmicaWeb.WorkplaceAuth.current(token, purpose || "staff", actor) do
      {:ok, _} ->
        {:noreply, dispatch(event, params, assign(socket, notice: nil, error: nil))}

      _ ->
        {:noreply,
         assign(socket,
           page: nil,
           editing: nil,
           body: "",
           key: Workplace.random_token(),
           error: gettext("Войдите в кабинет заново.")
         )}
    end
  rescue
    DBConnection.ConnectionError ->
      {:noreply, invalid(socket, gettext("Нет связи с сервером. Повторите действие."))}
  end

  defp dispatch(_, _, %{assigns: %{page: nil}} = socket), do: socket

  defp dispatch("older", _, %{assigns: %{page: %{more?: true}}} = socket),
    do:
      socket
      |> assign(previous: [socket.assigns.cursor | socket.assigns.previous])
      |> load(List.last(socket.assigns.page.rows).id)

  defp dispatch("newer", _, socket), do: previous(socket)

  defp dispatch("latest", _, socket), do: load(socket, nil)

  defp dispatch("new", _, %{assigns: %{on_demand: true, page: %{write?: true}}} = socket),
    do: assign(socket, creating: true)

  defp dispatch("cancel", _, socket), do: reset(socket)

  defp dispatch(event, %{"id" => raw}, socket) when event in ["edit", "delete"] do
    a = socket.assigns

    with %{id: id, revision: revision} = row <-
           Enum.find(a.page.rows, &(&1.id == AdminFields.id(raw))),
         true <- allowed?(a, row) do
      if event == "edit" do
        assign(socket, editing: row, body: row.body, key: Workplace.random_token())
      else
        case Notes.change(a.actor, a.org.id, a.target, id, revision, :delete) do
          {:ok, _} ->
            socket |> reset() |> assign(notice: gettext("Заметка удалена.")) |> load(a.cursor)

          error ->
            finish(socket, error, nil)
        end
      end
    else
      _ -> load(socket, nil)
    end
  end

  defp dispatch(
         "save",
         %{"body" => body, "key" => key},
         %{assigns: %{key: key, page: %{write?: true}}} = socket
       )
       when is_binary(body) do
    a = socket.assigns

    result =
      case a.editing do
        nil -> Notes.create_once(a.actor, a.org.id, a.target, body, key)
        row -> Notes.change(a.actor, a.org.id, a.target, row.id, row.revision, {:edit, body})
      end

    finish(assign(socket, body: body), result, gettext("Заметка сохранена."))
  end

  defp dispatch(_, _, socket), do: socket

  defp reset(socket) do
    socket
    |> assign(
      editing: nil,
      creating: false,
      return_focus: true,
      body: "",
      key: Workplace.random_token()
    )
    |> push_event("editor:saved", %{id: socket.assigns.form_id, focus: "textarea"})
  end

  defp finish(socket, {:ok, _}, message),
    do: socket |> reset() |> assign(notice: message) |> load(nil)

  defp finish(socket, {:error, :stale}, _),
    do:
      socket
      |> load(nil)
      |> invalid(gettext("Заметку уже изменили. Скопируйте черновик и откройте новую версию."))

  defp finish(socket, {:error, %Ecto.Changeset{}}, _),
    do: invalid(socket, gettext("Введите от 1 до 5000 символов."))

  defp finish(socket, _, _),
    do:
      socket
      |> load(nil)
      |> invalid(gettext("Не удалось изменить заметку. Проверьте доступ."))

  defp invalid(socket, message) do
    socket
    |> assign(error: message)
    |> push_event("editor:invalid", %{id: socket.assigns.form_id})
  end

  defp allowed?(a, row), do: a.page.write? && (row.author_id == a.actor || a.page.moderate?)

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id} class="entity-notes" phx-hook="EntityNotes" aria-label={gettext("Заметки")}>
      <% open? = !@on_demand || @creating || !is_nil(@editing) %>
      <p :if={@error && !(open? && @page && @page.write?)} class="admin-error" role="alert" tabindex="-1" phx-mounted={Phoenix.LiveView.JS.focus()}>{@error}</p>
      <p :if={@notice} role="status" class="work-hint">{@notice}</p>
      <%= if @page do %>
        <div :if={!open? && (@page.write? || @page.rows == [])} class="note-start">
          <p :if={@page.rows == []} class="work-hint">{gettext("Заметок пока нет.")}</p>
          <SaladUI.Button.button :if={@page.write?} id={"#{@form_id}-add"} type="button"
            variant="outline" class="work-button work-outline" phx-click="new" phx-target={@myself}
            phx-mounted={if @return_focus, do: Phoenix.LiveView.JS.focus()}>
            <RitmicaWeb.JournalComponents.journal_icon name="plus" />
            {gettext("Добавить заметку")}
          </SaladUI.Button.button>
        </div>
        <form :if={@page.write? && open?} id={@form_id} phx-submit="save" phx-target={@myself} data-admin-editor data-editor-key={@key} class="work-stack">
          <input type="hidden" name="key" value={@key}/>
          <AdminFields.field id={"#{@id}-body-#{@key}"} type="textarea" name="body" error={@error}
            label={if @editing, do: gettext("Редактирование заметки"), else: gettext("Заметка")}
            value={@body} required maxlength="5000" phx-mounted={if @editing || @creating, do: Phoenix.LiveView.JS.focus()} />
          <div class="admin-actions">
            <SaladUI.Button.button class="work-button work-primary" phx-disable-with={gettext("Сохраняем…")}>
              {if @editing || @creating, do: gettext("Сохранить"), else: gettext("Добавить заметку")}
            </SaladUI.Button.button>
            <SaladUI.Button.button :if={@editing || @creating} type="button" variant="outline" class="work-button work-outline" data-editor-exit phx-click="cancel" phx-target={@myself}>{gettext("Отмена")}</SaladUI.Button.button>
          </div>
        </form>
        <p :if={!@on_demand && @page.rows == [] && !@cursor} class="work-hint">{gettext("Заметок пока нет.")}</p>
        <article :for={row <- @page.rows} id={"#{@id}-row-#{row.id}"}>
          <header><strong>{row.author || gettext("Сотрудник")}</strong>
            <time datetime={DateTime.to_iso8601(row.inserted_at)}>{row.inserted_at |> DateTime.shift_zone!(@zone || "Etc/UTC") |> Calendar.strftime("%d.%m.%Y %H:%M")}</time>
          </header>
          <p>{row.body}</p>
          <small :if={row.revision > 1}>{gettext("Изменено")}</small>
          <div :if={!@editing && !@creating && allowed?(assigns,row)} class="admin-actions">
            <SaladUI.Button.button type="button" variant="outline" class="work-button work-outline" phx-click="edit" phx-value-id={row.id} phx-target={@myself}>{gettext("Изменить")}</SaladUI.Button.button>
            <SaladUI.Button.button type="button" variant="outline" class="work-button work-outline" phx-click="delete" phx-value-id={row.id} phx-target={@myself} data-confirm={gettext("Удалить заметку?")}>{gettext("Удалить")}</SaladUI.Button.button>
          </div>
        </article>
        <div :if={@cursor || @page.more?} class="admin-actions">
          <SaladUI.Button.button :if={@cursor} type="button" variant="outline" class="work-button work-outline" phx-click="latest" phx-target={@myself}>{gettext("К последним")}</SaladUI.Button.button>
          <SaladUI.Button.button :if={length(@previous)>1} type="button" variant="outline" class="work-button work-outline" phx-click="newer" phx-target={@myself}>{gettext("Назад")}</SaladUI.Button.button>
          <SaladUI.Button.button :if={@page.more?} type="button" variant="outline" class="work-button work-outline" phx-click="older" phx-target={@myself}>{gettext("Ранее")}</SaladUI.Button.button>
        </div>
      <% end %>
    </section>
    """
  end
end
