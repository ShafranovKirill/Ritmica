defmodule RitmicaWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :ritmica

  plug(Plug.RequestId)
  plug(RitmicaWeb.Router)
end
