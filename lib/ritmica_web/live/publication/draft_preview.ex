defmodule RitmicaWeb.PublicationLive.DraftPreview do
  @moduledoc false
  import Phoenix.Component
  import RitmicaWeb.PublicationLive.BookingDraft

  def update_live_preview(%{assigns: %{data: %{editor: true, page: page} = data}} = socket)
      when not is_nil(page) do
    %{values: current, live_action: role, actor: actor} = socket.assigns

    cond do
      current == values(data) and page.content["form_type"] in ~w(classic custom) ->
        if socket.assigns.live_preview, do: Ritmica.Publication.clear_preview()
        assign(socket, live_preview: nil, preview_error: nil)

      socket.assigns.live_preview && !changed?(socket, :values) ->
        socket

      true ->
        case content(current, data, role) do
          {:ok, content} ->
            token = Ritmica.Publication.put_preview({actor, data.org.id, page.id, role}, content)
            assign(socket, live_preview: token, preview_error: nil)

          {:error, message} ->
            assign(socket, :preview_error, message)
        end
    end
  end

  def update_live_preview(socket), do: socket
end
