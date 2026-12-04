defmodule RitmicaWeb.Router do
  use Phoenix.Router

  pipeline :form_api do
    plug(Plug.Parsers, parsers: [:json], json_decoder: Jason, length: 131_072)
  end

  get("/health/ready", RitmicaWeb.HealthController, :ready)
  get("/public/:slug/catalog", RitmicaWeb.CatalogController, :show)
  get("/calendar/:feed", RitmicaWeb.FormController, :calendar, log: false)
  get("/client-login/launch/:ticket", RitmicaWeb.FormController, :launch_login, log: false)

  scope "/", RitmicaWeb do
    pipe_through(:form_api)
    post("/payments/webhooks/:token", PaymentController, :webhook, log: false)
    get("/payments/status/:reference", PaymentController, :status, log: false)
    get("/client-login/:provider", FormController, :callback, log: false)
  end

  for prefix <- ["/public/:slug/form", "/form"] do
    scope prefix, RitmicaWeb do
      pipe_through(:form_api)
      get("/", FormController, :show)
      get("/availability", FormController, :availability)
      post("/login", FormController, :begin_login)
      get("/login", FormController, :login_status)
      post("/login/:provider", FormController, :start_login)
      post("/login/:provider/verify", FormController, :verify_login)
      post("/bookings", FormController, :book)
      get("/bookings", FormController, :history)
      post("/bookings/:id/cancel", FormController, :cancel)
      post("/bookings/:id/reschedule", FormController, :reschedule)
      get("/bookings/:id/repeat", FormController, :repeat)
      options("/", FormController, :preflight)
      options("/*segments", FormController, :preflight)
    end
  end
end
