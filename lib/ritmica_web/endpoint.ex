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
      "brand",
      "vendor"
    ]
  )

  plug(Plug.RequestId)
  plug(Plug.Session, @work_session)
  plug(RitmicaWeb.Router)
end
