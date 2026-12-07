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
          Process.send_after(self(), :workplace_access_changed, delay)
        end

        {:cont,
         assign(socket, actor: work_session.account_id, work_token: token, purpose: purpose)}

      _ ->
        {:halt, redirect(socket, to: prefix(purpose) <> "/sign-in")}
    end
  end

  def prefix("staff"), do: "/admin"
  def prefix("operator"), do: "/operator"
end
