defmodule RitmicaWeb.WorkplaceAuth do
  @moduledoc false
  import Phoenix.Component
  import Phoenix.LiveView

  alias Ritmica.Workplace

  def on_mount(kind, _params, session, socket) do
    Ritmica.Gettext.set_locale(session["workplace_locale"])
    purpose = Atom.to_string(kind)
    token = session["workplace_#{purpose}"]

    case Workplace.authenticate(token, purpose) do
      {:ok, work_session} ->
        if connected?(socket) do
          Phoenix.PubSub.subscribe(Ritmica.PubSub, Workplace.session_topic(token))

          Phoenix.PubSub.subscribe(
            Ritmica.PubSub,
            Workplace.access_topic(work_session.account_id)
          )

          if work_session.operator_digest do
            Phoenix.PubSub.subscribe(
              Ritmica.PubSub,
              "workplace:session:" <> Base.url_encode64(work_session.operator_digest)
            )
          end

          delay = max(0, DateTime.diff(work_session.expires_at, DateTime.utc_now(), :millisecond))
          Process.send_after(self(), :workplace_access_changed, delay + 1)
        end

        {:cont,
         socket
         |> assign(actor: work_session.account_id, work_token: token, purpose: purpose)
         |> guard_page()
         |> watch_blocks(kind)}

      _ ->
        {:halt, redirect(socket, to: prefix(purpose) <> "/sign-in")}
    end
  end

  def current(token, purpose, actor) do
    case Workplace.authenticate(token, purpose) do
      {:ok, %{account_id: ^actor}} -> {:ok, actor}
      _ -> {:error, :unauthenticated}
    end
  end

  def authenticated?(%{assigns: %{work_token: token, actor: actor} = a}),
    do: match?({:ok, _}, current(token, a[:purpose] || "staff", actor))

  # The initial handle_params immediately follows on_mount in the same process.
  # Component events have their own boundary and must authenticate independently.
  defp guard_page(socket) do
    socket
    |> assign(:initial_work_params, true)
    |> attach_hook(:work_session, :handle_params, fn
      _, _, %{assigns: %{initial_work_params: true}} = socket ->
        {:cont, assign(socket, :initial_work_params, false)}

      _, _, socket ->
        guard_session(socket)
    end)
    |> guard_events()
    |> attach_hook(:work_session, :handle_async, fn _, _, socket -> guard_session(socket) end)
    |> attach_hook(:work_session, :handle_info, fn _, socket -> guard_session(socket) end)
  end

  def guard_events(socket) do
    attach_hook(socket, :work_session, :handle_event, fn _, _, socket -> guard_session(socket) end)
  end

  defp guard_session(socket) do
    if authenticated?(socket), do: {:cont, socket}, else: {:halt, expired(socket)}
  end

  def expired(socket) do
    socket
    |> push_event("workplace:expired", %{})
    |> redirect(to: prefix(socket.assigns[:purpose] || "staff") <> "/sign-in")
  end

  defp watch_blocks(socket, :staff) do
    if connected?(socket),
      do: attach_hook(socket, :work_blocks, :handle_params, &switch_topic/3),
      else: socket
  end

  defp watch_blocks(socket, :operator), do: socket

  defp switch_topic(params, _, socket) do
    previous = socket.assigns[:work_blocks_topic]

    raw = if socket.view == RitmicaWeb.SiteLive, do: params["id"], else: params["org"]

    topic =
      case RitmicaWeb.WorkplaceScope.id_param(raw) do
        {:ok, id} -> Workplace.blocks_topic(id)
        _ -> nil
      end

    if topic != previous do
      if previous, do: Phoenix.PubSub.unsubscribe(Ritmica.PubSub, previous)
      if topic, do: Phoenix.PubSub.subscribe(Ritmica.PubSub, topic)
    end

    {:cont, assign(socket, :work_blocks_topic, topic)}
  end

  def prefix("staff"), do: "/admin"
  def prefix("operator"), do: "/operator"
end
