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
      "public-booking",
      "booking-embed.js",
      "booking-embed.css",
      "booking-palette.css",
      "control-borders.css",
      "public-booking-en.js",
      "brand",
      "vendor"
    ]
  )

  plug(Plug.RequestId)
  plug(:canonical_workplace_prefix)
  plug(:workplace_host)
  plug(:demo_home)
  plug(Plug.Session, @work_session)
  plug(RitmicaWeb.Router)

  defp demo_home(%{method: method, path_info: []} = conn, _) when method in ["GET", "HEAD"] do
    if Application.get_env(:ritmica, :demo_home, false) and
         Ritmica.SiteAddresses.Host.canonical_host?(conn.host) do
      conn |> Phoenix.Controller.redirect(to: "/admin") |> Plug.Conn.halt()
    else
      conn
    end
  end

  defp demo_home(conn, _), do: conn

  # The router decodes each segment before matching. Reject encoded workplace
  # prefixes so routing, host restrictions and authentication choose the same area.
  defp canonical_workplace_prefix(%{path_info: [area | _]} = conn, _) do
    decoded = URI.decode(area)

    if decoded != area and decoded in ~w(admin panel operator work-live _ritmica_public_location),
      do: conn |> Plug.Conn.send_resp(404, "Not found") |> Plug.Conn.halt(),
      else: conn
  end

  defp canonical_workplace_prefix(conn, _), do: conn

  # Public links published before /panel was reserved may still use that location path.
  # On a company domain, only the public form router may process requests to it.
  defp workplace_host(%{path_info: ["panel" | rest]} = conn, _) do
    if Ritmica.SiteAddresses.Host.canonical_host?(conn.host) do
      conn
    else
      path = ["_ritmica_public_location", "panel" | rest]

      case Phoenix.Router.route_info(
             RitmicaWeb.Router,
             conn.method,
             Enum.map(path, &URI.decode/1),
             conn.host
           ) do
        %{route: "/_ritmica_public_location/" <> _} -> %{conn | path_info: path}
        _ -> conn |> Plug.Conn.send_resp(404, "Not found") |> Plug.Conn.halt()
      end
    end
  end

  defp workplace_host(%{path_info: ["_ritmica_public_location" | _]} = conn, _),
    do: conn |> Plug.Conn.send_resp(404, "Not found") |> Plug.Conn.halt()

  defp workplace_host(%{path_info: [area | _]} = conn, _)
       when area in ["admin", "operator", "work-live"] do
    if Ritmica.SiteAddresses.Host.canonical_host?(conn.host) do
      conn
    else
      conn |> Plug.Conn.send_resp(404, "Not found") |> Plug.Conn.halt()
    end
  end

  defp workplace_host(conn, _), do: conn
end
