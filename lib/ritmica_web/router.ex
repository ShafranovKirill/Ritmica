defmodule RitmicaWeb.Router do
  use Phoenix.Router
  import Phoenix.LiveView.Router

  pipeline :form_api do
    plug(Plug.Parsers, parsers: [:json], json_decoder: Jason, length: 131_072)
  end

  pipeline :workplace_browser do
    plug(Plug.Parsers, parsers: [:urlencoded], length: 64_000)
    plug(:fetch_session)
    plug(:protect_from_forgery)
    plug(:put_secure_browser_headers)
    plug(:put_root_layout, html: {RitmicaWeb.WorkplaceLayout, :root})
  end

  scope "/admin", RitmicaWeb do
    pipe_through(:workplace_browser)
    get("/sign-in", WorkplaceController, :sign_in)
    post("/sign-in", WorkplaceController, :issue, log: false)
    post("/verify", WorkplaceController, :verify, log: false)
    post("/sign-out", WorkplaceController, :sign_out)
    get("/invite", WorkplaceController, :invitation_link, log: false)
    post("/invitation", WorkplaceController, :accept_invitation, log: false)
    post("/invitation/dismiss", WorkplaceController, :dismiss_invitation)
    get("/organizations/:org/exports/:id", WorkplaceController, :download, log: false)

    live_session :staff, on_mount: {RitmicaWeb.WorkplaceAuth, :staff} do
      live("/", WorkplacePickerLive, :organizations)
      live("/organizations/:org", WorkplacePickerLive, :branches)
      live("/organizations/:org/crm/:section", GrowthLive, :crm)
      live("/organizations/:org/advertising/:section", GrowthLive, :advertising)
      live("/organizations/:org/reports/payroll_calculation", PayrollLive, :payroll_calculation)
      live("/organizations/:org/reports/payroll_rules", PayrollLive, :payroll_rules)
      live("/organizations/:org/reports/payroll_history", PayrollLive, :payroll_history)
      live("/organizations/:org/reports/:section", ReportsLive, :reports)
      live("/organizations/:org/finance/:section", FinanceLive, :finance)
      live("/organizations/:org/online-booking", PublicationLive, :staff)
      live("/organizations/:org/settings/:section", StudioLive, :settings)
      live("/organizations/:org/operations/:section", OperationsLive, :operations)
      live("/organizations/:org/branches/:branch/staff/:performer", StaffProfileLive, :profile)
      live("/organizations/:org/branches/:branch/work-schedule", WorkScheduleLive, :work_schedule)
      live("/organizations/:org/branches/:branch/groups", GroupsLive, :groups)
      live("/organizations/:org/branches/:branch/journal", WorkplaceLive, :journal)
      live("/organizations/:org/visits/:id", WorkplaceLive, :visit)
    end
  end

  scope "/operator", RitmicaWeb do
    pipe_through(:workplace_browser)
    get("/sign-in", WorkplaceController, :sign_in)
    post("/sign-in", WorkplaceController, :issue, log: false)
    post("/verify", WorkplaceController, :verify, log: false)
    post("/sign-out", WorkplaceController, :sign_out)

    live_session :operator, on_mount: {RitmicaWeb.WorkplaceAuth, :operator} do
      live("/", OperatorLive, :organizations)
      live("/drafts/:id", OperatorLive, :draft)
      live("/organizations/:id", OperatorLive, :organization)
      live("/organizations/:org/payment-stores", FinanceLive, :stores)
      live("/organizations/:id/site", OperatorLive, :site)
      live("/organizations/:org/site/editor", PublicationLive, :operator)
    end
  end

  get("/health/ready", RitmicaWeb.HealthController, :ready)
  get("/public/:slug/catalog", RitmicaWeb.CatalogController, :show)
  get("/calendar/:feed", RitmicaWeb.FormController, :calendar, log: false)
  get("/client-login/launch/:ticket", RitmicaWeb.FormController, :launch_login, log: false)

  scope "/", RitmicaWeb do
    pipe_through(:form_api)
    post("/mail/postbox/events", MailController, :report, log: false)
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
      post("/login/email", FormController, :request_email_login, log: false)
      post("/login/email/verify", FormController, :confirm_email_login, log: false)
      get("/email", FormController, :email_profile, log: false)
      post("/email/revoke", FormController, :revoke_email, log: false)
      post("/email/methods/remove", FormController, :remove_client_method, log: false)
      get("/email/recovery", FormController, :email_recovery_profile, log: false)
      post("/email/recovery/complete", FormController, :complete_email_recovery, log: false)
      get("/contact/email", FormController, :contact_email, log: false)
      post("/contact/email", FormController, :request_contact_email, log: false)
      post("/contact/email/verify", FormController, :confirm_contact_email, log: false)
      post("/contact/email/disable", FormController, :disable_contact_email, log: false)
      post("/contact/email/account", FormController, :use_account_email, log: false)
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
