defmodule RitmicaWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :ritmica

  @work_session [
    store: :cookie,
    key: "_ritmica_work",
    signing_salt: "nVxE5Cndg4Uc",
    encryption_salt: "ylP0jbFctD63",
    same_site: "Lax",
    http_only: true,
    secure: Mix.env() == :prod
  ]

  socket("/work-live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [:peer_data, session: @work_session]],
    longpoll: false
  )

  plug(Plug.Static, at: "/work-assets", from: {:phoenix, "priv/static"}, only: ["phoenix.min.js"])

  plug(Plug.Static,
    at: "/work-assets",
    from: {:phoenix_live_view, "priv/static"},
    only: ["phoenix_live_view.min.js"]
  )

  plug(Plug.Static,
    at: "/work-assets",
    from: :ritmica,
    only: [
      "workplace.js",
      "workplace.css",
      "workplace",
      "staff_profile.css",
      "work_schedule.css",
      "public-booking.css",
      "public-booking.js",
      "booking-embed.js",
      "booking-embed.css",
      "booking-palette.css",
      "public-booking-en.js",
      "brand",
      "vendor"
    ]
  )

  plug(Plug.RequestId)
  plug(:workplace_host)
  plug(:demo_home)
  plug(Plug.Session, @work_session)
  plug(RitmicaWeb.Router)

  defp demo_home(%{method: method, path_info: []} = conn, _) when method in ["GET", "HEAD"] do
    if Application.get_env(:ritmica, :demo_home, false) and
         Ritmica.Publication.PublishedForm.canonical_host?(conn.host) do
      conn |> Phoenix.Controller.redirect(to: "/admin") |> Plug.Conn.halt()
    else
      conn
    end
  end

  defp demo_home(conn, _), do: conn

  defp workplace_host(%{path_info: [area | _]} = conn, _)
       when area in ["admin", "operator", "work-live"] do
    if Ritmica.Publication.PublishedForm.canonical_host?(conn.host) do
      conn
    else
      conn |> Plug.Conn.send_resp(404, "Not found") |> Plug.Conn.halt()
    end
  end

  defp workplace_host(conn, _), do: conn
end
