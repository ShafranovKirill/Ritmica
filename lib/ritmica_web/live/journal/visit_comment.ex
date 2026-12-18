defmodule RitmicaWeb.VisitComment do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent
  import RitmicaWeb.WorkplaceScope, only: [id_param: 1]
  alias Ritmica.Workplace

  @impl true
  def mount(socket), do: {:ok, RitmicaWeb.WorkplaceAuth.guard_events(socket)}

  @impl true
  def update(assigns, socket) do
    reset? =
      !Map.has_key?(socket.assigns, :expected) ||
        (Map.has_key?(assigns, :editor_access) &&
           socket.assigns.editor_access != assigns.editor_access)

    socket = assign(socket, assigns)
    socket = if reset?, do: reset(socket), else: socket

    socket =
      case {socket.assigns[:undo_comment], assigns[:expire_undo], socket.assigns[:visit]} do
        {%{token: token}, expired_token, _} when token == expired_token and not is_nil(token) ->
          assign(socket, undo_comment: nil)

        {%{revision: revision}, _, %{revision: current}} when revision != current ->
          assign(socket, undo_comment: nil)

        _ ->
          socket
      end

    {:ok, socket}
  end

  defp reset(socket) do
    visit = socket.assigns.visit

    assign(socket,
      expected: visit.revision,
      key: Workplace.random_token(),
      draft: visit.comment || "",
      saved_comment: visit.comment || "",
      visit_notice: nil,
      undo_comment: nil,
      field_error: nil
    )
  end

  defp refresh(%{assigns: %{visit: nil}} = socket), do: denied(socket)

  defp refresh(socket) do
    %{actor: actor, organization: org, visit: visit} = socket.assigns

    case Ritmica.Bookings.visit(actor, org.id, visit.id) do
      {:ok, current} -> assign(socket, visit: current)
      _ -> denied(socket)
    end
  end

  defp denied(socket) do
    send(self(), :workplace_access_changed)
    assign(socket, visit: nil)
  end

  @impl true
  def handle_event("validate-comment", %{"comment" => comment}, socket) when is_binary(comment) do
    if socket.assigns.visit do
      {:noreply, assign(socket, draft: comment, field_error: comment_error(comment))}
    else
      {:noreply, refresh(socket)}
    end
  end

  def handle_event("save-comment", params, socket) do
    with %{visit: %{id: id}, organization: %{id: org}, actor: actor} <- socket.assigns,
         %{"revision" => expected, "key" => key, "comment" => comment} <- params,
         true <- is_binary(comment) && is_binary(key),
         {:ok, revision} <- id_param(expected) do
      save_comment(socket, actor, org, id, revision, key, comment)
    else
      _ -> {:noreply, refresh(socket)}
    end
  end

  def handle_event("undo-comment", %{"token" => token}, socket) do
    case {socket.assigns[:undo_comment], socket.assigns.visit} do
      {
        %{
          token: ^token,
          actor: actor,
          org: org,
          id: id,
          comment: previous,
          revision: revision,
          expires_at: expires_at
        },
        %{id: id, revision: revision}
      }
      when actor == socket.assigns.actor and org == socket.assigns.organization.id ->
        if DateTime.compare(DateTime.utc_now(), expires_at) == :lt,
          do: undo_comment(socket, id, revision, previous),
          else: {:noreply, assign(socket, undo_comment: nil, visit_notice: nil)}

      _ ->
        {:noreply, assign(socket, undo_comment: nil)}
    end
  end

  def handle_event("apply-to-current", %{"comment" => comment, "revision" => compared}, socket)
      when is_binary(comment) do
    socket = refresh(socket)

    case {id_param(compared), socket.assigns.visit} do
      {{:ok, revision}, %{revision: revision, can_edit_comment: true, comment: saved}} ->
        key = Workplace.random_token()

        {:noreply,
         socket
         |> assign(
           expected: revision,
           key: key,
           draft: comment,
           saved_comment: saved || "",
           visit_notice: nil,
           field_error: comment_error(comment)
         )
         |> push_event("visit:rebase", %{key: key, revision: revision, saved: saved || ""})}

      {{:ok, _}, %{can_edit_comment: true}} ->
        {:noreply,
         assign(socket,
           visit_notice: gettext("Визит снова изменился. Сверьте актуальный комментарий.")
         )}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, refresh(socket)}

  defp save_comment(socket, actor, org, id, revision, key, comment) do
    case Ritmica.Bookings.change_comment(actor, org, id, revision, key, comment) do
      {:ok, %{"revision" => saved_revision}} ->
        previous = socket.assigns.visit
        socket = refresh(socket)

        if socket.assigns.visit do
          socket = reset(socket)

          socket =
            if saved_revision > previous.revision and previous.comment != comment and
                 socket.assigns.visit.revision == saved_revision do
              token = Workplace.random_token()
              Process.send_after(self(), {:visit_comment_undo_expired, id, token}, 30_000)

              assign(socket,
                undo_comment: %{
                  token: token,
                  actor: actor,
                  org: org,
                  id: id,
                  revision: saved_revision,
                  comment: previous.comment,
                  expires_at: DateTime.add(DateTime.utc_now(), 30, :second)
                }
              )
            else
              socket
            end

          {:noreply,
           socket
           |> assign(visit_notice: gettext("Комментарий сохранён."))
           |> push_event("visit:saved", %{
             key: key,
             next_key: socket.assigns.key,
             revision: socket.assigns.expected,
             comment: socket.assigns.draft
           })}
        else
          {:noreply, socket}
        end

      {:error, {:stale, _}} ->
        {:noreply,
         socket
         |> assign(
           expected: revision,
           key: key,
           draft: comment,
           field_error: nil,
           visit_notice: gettext("Визит изменился. Сверьте комментарии перед сохранением.")
         )
         |> refresh()
         |> push_event("visit:rejected", %{key: key})}

      {:error, error} when error in [:forbidden, :not_found] ->
        {:noreply, refresh(socket)}

      {:error, {:invalid_field, :comment}} ->
        {:noreply,
         socket
         |> assign(draft: comment, field_error: gettext("Введите не более 5000 символов."))
         |> push_event("visit:rejected", %{key: key})}

      {:error, _} ->
        {:noreply,
         socket
         |> assign(visit_notice: gettext("Не удалось сохранить комментарий. Повторите попытку."))
         |> push_event("visit:rejected", %{key: key})}
    end
  rescue
    DBConnection.ConnectionError ->
      {:noreply,
       socket
       |> assign(
         visit_notice: gettext("Нет подтверждения сохранения. Повторите запрос с тем же ключом.")
       )
       |> push_event("visit:rejected", %{key: key})}
  end

  defp undo_comment(socket, id, revision, previous) do
    %{actor: actor, organization: %{id: org}} = socket.assigns

    case Ritmica.Bookings.undo_comment(
           actor,
           org,
           id,
           revision,
           Workplace.random_token(),
           previous
         ) do
      {:ok, _} ->
        {:noreply,
         socket
         |> refresh()
         |> reset()
         |> assign(visit_notice: gettext("Изменение комментария отменено."))}

      {:error, {:stale, _}} ->
        {:noreply,
         socket
         |> refresh()
         |> assign(
           undo_comment: nil,
           visit_notice: gettext("Визит изменился. Отмена недоступна.")
         )}

      {:error, _} ->
        {:noreply,
         socket
         |> refresh()
         |> assign(
           undo_comment: nil,
           visit_notice: gettext("Не удалось отменить изменение комментария.")
         )}
    end
  end

  defp comment_error(comment) do
    if String.length(comment) > 5000, do: gettext("Введите не более 5000 символов.")
  end
end
