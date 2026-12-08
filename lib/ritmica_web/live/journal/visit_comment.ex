defmodule RitmicaWeb.VisitComment do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent
  import RitmicaWeb.WorkplaceScope, only: [authenticated?: 1, id_param: 1]
  alias Ritmica.Workplace
  alias Ritmica.Scheduling.Visit

  @impl true
  def update(assigns, socket) do
    reset? =
      !Map.has_key?(socket.assigns, :expected) ||
        socket.assigns.editor_access != assigns.editor_access

    socket = assign(socket, assigns)
    {:ok, if(reset?, do: reset(socket), else: socket)}
  end

  defp reset(socket) do
    visit = socket.assigns.visit

    assign(socket,
      expected: visit.revision,
      key: Workplace.random_token(),
      draft: visit.comment || "",
      saved_comment: visit.comment || "",
      visit_notice: nil,
      field_error: nil
    )
  end

  defp refresh(%{assigns: %{visit: nil}} = socket), do: denied(socket)

  defp refresh(socket) do
    %{actor: actor, organization: org, visit: visit} = socket.assigns

    if authenticated?(socket) do
      case Visit.get(actor, org.id, visit.id) do
        {:ok, current} -> assign(socket, visit: current)
        _ -> denied(socket)
      end
    else
      denied(socket)
    end
  end

  defp denied(socket) do
    send(self(), :workplace_access_changed)
    assign(socket, visit: nil)
  end

  @impl true
  def handle_event("validate-comment", %{"comment" => comment}, socket) when is_binary(comment) do
    if authenticated?(socket) && socket.assigns.visit do
      {:noreply, assign(socket, draft: comment, field_error: comment_error(comment))}
    else
      {:noreply, refresh(socket)}
    end
  end

  def handle_event("save-comment", params, socket) do
    with true <- authenticated?(socket),
         %{visit: %{id: id}, organization: %{id: org}, actor: actor} <- socket.assigns,
         %{"revision" => expected, "key" => key, "comment" => comment} <- params,
         true <- is_binary(comment) && is_binary(key),
         {:ok, revision} <- id_param(expected) do
      save_comment(socket, actor, org, id, revision, key, comment)
    else
      _ -> {:noreply, refresh(socket)}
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
    case Visit.change_comment(actor, org, id, revision, key, comment) do
      {:ok, _} ->
        socket = refresh(socket)

        if socket.assigns.visit do
          socket = reset(socket)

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

  defp comment_error(comment) do
    if String.length(comment) > 5000, do: gettext("Введите не более 5000 символов.")
  end
end
