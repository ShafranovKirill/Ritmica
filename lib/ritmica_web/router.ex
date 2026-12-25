defmodule RitmicaWeb.Router do
  use Phoenix.Router
  import Phoenix.LiveView.Router

  defp workplace_language(conn, _) do
    Ritmica.Gettext.set_locale(get_session(conn, "workplace_locale"))
    conn
  end

  pipeline :form_api do
    plug(Plug.Parsers, parsers: [:json], json_decoder: Jason, length: 131_072)
  end

  pipeline :workplace_browser do
    plug(Plug.Parsers, parsers: [:urlencoded], length: 64_000)
    plug(:fetch_session)
    plug(:workplace_language)
    plug(:protect_from_forgery)
    plug(:put_secure_browser_headers)
    plug(:put_root_layout, html: {RitmicaWeb.WorkplaceLayout, :root})
  end

  scope "/panel", RitmicaWeb do
    pipe_through(:workplace_browser)
    get("/sign-in", WorkplaceController, :sign_in)
    get("/register", WorkplaceController, :recover)
    get("/password", WorkplaceController, :recover)
    post("/password", WorkplaceController, :issue, log: false)
    post("/sign-in", WorkplaceController, :login, log: false)
    post("/confirm-code", WorkplaceController, :confirm_code, log: false)
    post("/verify", WorkplaceController, :verify, log: false)
    post("/language", WorkplaceController, :language)
    post("/sign-out", WorkplaceController, :sign_out)
    get("/initial-password", WorkplaceController, :initial_password)
    post("/initial-password", WorkplaceController, :finish_initial_password, log: false)
    get("/invite", WorkplaceController, :invitation_link, log: false)
    post("/invitation", WorkplaceController, :accept_invitation, log: false)
    post("/invitation/dismiss", WorkplaceController, :dismiss_invitation)

    get(
      "/companies/:org/locations/:branch/staff/:id/avatar",
      WorkplaceController,
      :staff_avatar
    )

    get("/companies/:org/staff/:id/photos/:asset/:size", StaffPhotoController, :admin)

    get("/companies/:org/report-exports/:id", WorkplaceController, :report_download, log: false)

    get("/companies/:org/exports/:id", WorkplaceController, :download, log: false)

    get("/companies/:org/network/:kind/export", WorkplaceController, :network_export, log: false)

    get("/companies/:org/booking-preview/:form", BookingPreviewController, :show)
    get("/companies/:org/booking-preview/:form/catalog", BookingPreviewController, :catalog)

    get(
      "/companies/:org/booking-preview/:form/gallery-photo",
      BookingPreviewController,
      :gallery_photo
    )

    get(
      "/companies/:org/booking-preview/:form/map-preview",
      BookingPreviewController,
      :map_preview
    )

    get(
      "/companies/:org/booking-preview/:form/staff-photo",
      BookingPreviewController,
      :staff_photo
    )

    get(
      "/companies/:org/booking-preview/:form/availability",
      BookingPreviewController,
      :availability
    )

    get("/companies/:org/booking-media/:form/:asset/:size", BookingPreviewController, :media)

    live_session :staff, on_mount: {RitmicaWeb.WorkplaceAuth, :staff} do
      live("/", WorkplacePickerLive, :entry)
      live("/companies/:org", WorkplacePickerLive, :branches)
      live("/companies/:org/network", StudioLive, :network_entry)
      live("/companies/:org/network/overview", ReportsLive, :network_overview)
      live("/companies/:org/network/analytics/network", ReportsLive, :network_analytics)
      live("/companies/:org/network/analytics/staff", ReportsLive, :staff_analytics)
      live("/companies/:org/network/records", NetworkRecordsLive, :records)
      live("/companies/:org/network/customers", NetworkRecordsLive, :customers)
      live("/companies/:org/network/customer-history", NetworkRecordsLive, :customer_history)
      live("/companies/:org/network/locations", StudioLive, :network_branches)
      live("/companies/:org/network/settings/payments", StoresLive, :stores)
      live("/companies/:org/network/advertising/:section", GrowthLive, :advertising)
      live("/companies/:org/network/channels/site", StudioLive, :channel_site)
      live("/companies/:org/network/channels/app", StudioLive, :channel_app)
      live("/companies/:org/network/settings/profile", StudioLive, :network_profile)
      live("/companies/:org/network/settings", StudioLive, :network_settings)

      live(
        "/companies/:org/network/services/categories",
        StudioLive,
        :network_service_categories
      )

      live("/companies/:org/network/services", StudioLive, :network_services)
      live("/companies/:org/network/team", StudioLive, :network_team)
      live("/companies/:org/network/team/roles", StudioLive, :network_roles)
      live("/companies/:org/network/team/members/:member", StaffProfileLive, :network_member)
      live("/companies/:org/network/team/:performer", StaffProfileLive, :network_profile)
      live("/companies/:org/network/payments", StudioLive, :network_payments)
      live("/companies/:org/network/payroll_rules", PayrollLive, :payroll_rules)
      live("/companies/:org/network/loyalty/promotions", StudioLive, :network_promotions)
      live("/companies/:org/network/loyalty/:kind", FinanceLive, :network_catalog)
      live("/companies/:org/loyalty", LoyaltyLive, :index)
      live("/companies/:org/crm/:section", GrowthLive, :crm)
      live("/companies/:org/advertising/:section", GrowthLive, :advertising)
      live("/companies/:org/reports/payroll_calculation", PayrollLive, :payroll_calculation)
      live("/companies/:org/reports/payroll_rules", PayrollLive, :payroll_rules)
      live("/companies/:org/reports/payroll_history", PayrollLive, :payroll_history)
      live("/companies/:org/reports/:section", ReportsLive, :reports)
      live("/companies/:org/finance/:section", FinanceLive, :finance)
      live("/companies/:org/online-booking/release", LocationBookingLive, :release)
      live("/companies/:org/online-booking/availability", StudioLive, :online_availability)
      live("/companies/:org/online-booking", LocationBookingLive, :staff)
      live("/companies/:org/settings", StudioLive, :settings_index)
      live("/companies/:org/settings/online-booking", LocationBookingLive, :booking_settings)
      live("/companies/:org/settings/service", OperationsLive, :settings_service)
      live("/companies/:org/settings/notifications", OperationsLive, :notification_rules)
      live("/companies/:org/settings/campaigns", GrowthLive, :campaign_channels)
      live("/companies/:org/settings/prepayment", FinanceLive, :prepayment)
      live("/companies/:org/settings/:section", StudioLive, :settings)
      live("/companies/:org/operations/:section", OperationsLive, :operations)
      live("/companies/:org/locations/:branch/staff/:performer", StaffProfileLive, :profile)
      live("/companies/:org/locations/:branch/work-schedule", WorkScheduleLive, :work_schedule)
      live("/companies/:org/locations/:branch/groups", GroupsLive, :groups)

      live(
        "/companies/:org/locations/:branch/personal-schedule",
        GroupsLive,
        :personal_schedule
      )

      live("/companies/:org/locations/:branch/journal", WorkplaceLive, :journal)
      live("/companies/:org/locations/:branch/day-overview", DayOverviewLive, :overview)
      live("/companies/:org/visits/:id", WorkplaceLive, :visit)
    end
  end

  scope "/admin", RitmicaWeb do
    pipe_through(:workplace_browser)
    get("/sign-in", WorkplaceController, :sign_in)
    get("/register", WorkplaceController, :recover)
    get("/password", WorkplaceController, :recover)
    post("/password", WorkplaceController, :issue, log: false)
    post("/sign-in", WorkplaceController, :login, log: false)
    post("/confirm-code", WorkplaceController, :confirm_code, log: false)
    post("/verify", WorkplaceController, :verify, log: false)
    post("/language", WorkplaceController, :language)
    post("/sign-out", WorkplaceController, :sign_out)

    post("/companies/:org/enter", WorkplaceController, :enter_organization)
    post("/return", WorkplaceController, :leave_organization)

    live_session :operator, on_mount: {RitmicaWeb.WorkplaceAuth, :operator} do
      live("/", OperatorLive, :organizations)
      live("/counterparties", OperatorLive, :counterparties)
      live("/counterparties/:id", OperatorLive, :counterparty)
      live("/integrations", OperatorLive, :integrations)
      live("/drafts/:id", OperatorLive, :draft)
      live("/companies/:id", OperatorLive, :organization)
      live("/companies/:id/payment-stores", OperatorLive, :organization)
      live("/companies/:id/site", OperatorLive, :organization)
      live("/companies/:id/site/editor", OperatorLive, :organization)
    end
  end

  # Old GET links whose paths do not overlap platform administration.
  scope "/", RitmicaWeb do
    pipe_through(:workplace_browser)
    get("/operator", WorkplaceController, :legacy_admin, log: false)
    get("/operator/*path", WorkplaceController, :legacy_admin, log: false)
    get("/admin/organizations/*path", WorkplaceController, :legacy_panel, log: false)
    get("/admin/invite", WorkplaceController, :legacy_panel, log: false)
    get("/admin/initial-password", WorkplaceController, :legacy_panel, log: false)
  end

  get(
    "/booking-media/:slug/:form/:asset/:size",
    RitmicaWeb.BookingPreviewController,
    :published_media
  )

  get("/health/ready", RitmicaWeb.HealthController, :ready)
  get("/.well-known/ritmica-address", RitmicaWeb.HealthController, :address, log: false)
  get("/public/:slug/catalog", RitmicaWeb.CatalogController, :show)
  get("/public/:slug/catalog/gallery-photo", RitmicaWeb.CatalogController, :gallery_photo)
  get("/calendar/:feed", RitmicaWeb.CalendarFeedController, :calendar, log: false)
  get("/client-login/launch/:ticket", RitmicaWeb.ClientLoginController, :launch_login, log: false)

  scope "/", RitmicaWeb do
    pipe_through(:form_api)
    get("/", FormController, :show)
    get("/_ritmica_gallery_photo", FormController, :gallery_photo)
    post("/mail/postbox/events", MailController, :report, log: false)
    post("/payments/webhooks/:token", PaymentController, :webhook, log: false)
    get("/payments/status/:reference", PaymentController, :status, log: false)
    get("/client-login/:provider", ClientLoginController, :callback, log: false)
  end

  for base <- [
        "/public/:slug/form",
        "/form",
        "/public/:slug/f/:form_slug",
        "/f/:form_slug",
        "/_ritmica_public_location/:branch_path",
        "/:branch_path"
      ],
      prefix <- [base <> "/l/:booking_link", base] do
    scope prefix, RitmicaWeb do
      pipe_through(:form_api)
      get("/", FormController, :show)
      get("/catalog", FormController, :catalog)
      get("/gallery-photo", FormController, :gallery_photo)
      get("/staff-photo", StaffPhotoController, :public)
      get("/map-preview", FormController, :map_preview)
      get("/availability", FormController, :availability)
      post("/login", ClientLoginController, :begin_login)
      get("/login", ClientLoginController, :login_status)
      post("/login/email", ClientLoginController, :request_email_login, log: false)
      post("/login/email/verify", ClientLoginController, :confirm_email_login, log: false)
      get("/email", ClientLoginController, :email_profile, log: false)
      post("/email/revoke", ClientLoginController, :revoke_email, log: false)
      post("/email/methods/remove", ClientLoginController, :remove_client_method, log: false)
      get("/email/recovery", ClientLoginController, :email_recovery_profile, log: false)

      post("/email/recovery/complete", ClientLoginController, :complete_email_recovery,
        log: false
      )

      get("/contact/email", ClientContactController, :contact_email, log: false)
      post("/contact/email", ClientContactController, :request_contact_email, log: false)
      post("/contact/email/verify", ClientContactController, :confirm_contact_email, log: false)
      post("/contact/email/disable", ClientContactController, :disable_contact_email, log: false)
      post("/contact/email/account", ClientContactController, :use_account_email, log: false)
      post("/login/:provider", ClientLoginController, :start_login)
      post("/login/:provider/verify", ClientLoginController, :verify_login)
      post("/funnel", PublicBookingController, :funnel, log: false)
      post("/bookings", PublicBookingController, :book)
      get("/bookings", PublicBookingController, :history)
      post("/passes/applicable", PublicBookingController, :passes)
      post("/bookings/:id/cancel", PublicBookingController, :cancel)
      post("/bookings/:id/reschedule", PublicBookingController, :reschedule)
      get("/bookings/:id/repeat", PublicBookingController, :repeat)
      options("/", FormController, :preflight)
      options("/*segments", FormController, :preflight)
    end
  end
end
