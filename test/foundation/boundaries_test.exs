Code.require_file("../../scripts/boundaries/policy.exs", __DIR__)

defmodule Ritmica.BoundariesTest do
  use ExUnit.Case, async: true

  setup_all do
    policy = BoundaryPolicy.load()
    %{policy: %{policy | exceptions: MapSet.new()}, names: Map.keys(policy.modules)}
  end

  test "new cross-owner operations, imports, callbacks and cycles fail", %{
    policy: p,
    names: names
  } do
    for edges <- [
          [{"Ritmica.Bookings", "Ritmica.Customers", "create_guest/3"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Catalog.ServiceChange", "save/7"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Catalog.ServiceStaff", "network_terms/3"}],
          [
            {"Ritmica.Organizations.Settings", "Ritmica.Organizations.Directory",
             "set_primary_form/2"}
          ],
          [
            {"Ritmica.Scheduling.BookingCreation", "Ritmica.Payments.CertificateCredit",
             "credits/2"}
          ],
          [{"Ritmica.Application", "RitmicaWeb.Endpoint", "url/0"}],
          [{"Ritmica.Application", "Ritmica.Publication.PublicCache", "ref"}],
          [{"Ritmica.Application", "Ritmica.Publication", "ref"}],
          [{"Ritmica.Measurements", "RitmicaWeb.Runtime", "endpoint/0"}],
          [{"Ritmica.Access", "Ritmica.Organizations.Branch", "ref"}],
          [{"Ritmica.Catalog", "Ritmica.Access", "restrict_branches/2"}],
          [{"Ritmica.Scheduling.BookingScope", "Ritmica.Access.Forms", "active/2"}],
          [{"Ritmica.ClientLogin", "Ritmica.Access.Forms", "default_page/1"}],
          [{"Ritmica.SiteAddresses", "Ritmica.Access.Forms", "with_version/2"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.ClientLogin.Session", "begin/3"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Organizations", "set_primary_form/2"}],
          [{"Ritmica.Organizations.OwnerSetup", "Ritmica.Identity.OwnerGrants", "grant/2"}],
          [{"Ritmica.NetworkRecords", "Ritmica.DataExchange.Spreadsheet", "read_rows/2"}],
          [{"Ritmica.NetworkRecords", "Ritmica.DataExchange.Policy", "authorize/5"}],
          [{"Ritmica.NetworkRecords", "Ritmica.OrganizationCleanup", "run/3"}],
          [{"Ritmica.Catalog.ServiceChange", "Ritmica.UndoService", "compensate/1"}],
          [{"Ritmica.UndoService", "Ritmica.Undo.Receipt", "consume/4"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Organizations.UndoProfile", "compensate/1"}],
          [{"Ritmica.CRM", "Ritmica.Payments.Revenue", "audience_turnover/2"}],
          [{"Ritmica.Bookings", "Ritmica.Payments.BenefitCard", "note_target/3"}],
          [{"Ritmica.Notes", "Ritmica.Payments.BenefitCard", "scoped/3"}],
          [{"Ritmica.Notes", "Ritmica.Identity", "set_refund_access/4"}],
          [{"Ritmica.CRM", "Ritmica.Notifications", "campaign_enabled?/2"}],
          [{"Ritmica.Operations", "Ritmica.Payments.Attempt", "ref"}],
          [{"Ritmica.Bookings", "Ritmica.Customers.Pricing", "price/7"}],
          [{"Ritmica.Payments", "Ritmica.Catalog.SharingReview", "confirm/6"}],
          [{"Ritmica.Payments", "Ritmica.Access.BranchTargets", "targets/3"}],
          [{"Ritmica.CRM", "Ritmica.Catalog.ProductScope", "available/2"}],
          [{"Ritmica.Catalog", "Ritmica.BenefitTypes.Type", "ref"}],
          [{"Ritmica.Bookings", "Ritmica.Catalog.ScheduleStaff", "lock_performers/4"}],
          [{"Ritmica.Bookings", "Ritmica.Customers.BookingAccess", "customer/3"}],
          [{"Ritmica.Bookings", "Ritmica.Customers", "booking_link/3"}],
          [{"Ritmica.Reports.Staff", "Ritmica.Catalog.Performer", "ref"}],
          [{"Ritmica.Scheduling.Event", "Ritmica.Analytics.Conversions", "configure/3"}],
          [{"Ritmica.ClientLogin.Session", "Ritmica.Analytics.Conversions", "record/1"}],
          [{"Ritmica.Analytics", "Ritmica.Analytics.Connection", "ref"}],
          [{"Ritmica.Reports.Advertising", "Ritmica.Analytics.Connection", "ref"}],
          [{"Ritmica.Analytics.Worker", "Ritmica.Scheduling.Booking", "ref"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.ClientLogin", "with_version/3"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Publication", "form_reference/1"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Scheduling.CustomerSchedule", "week/4"}],
          [{"Ritmica.Payments.Queries", "Ritmica.Scheduling.BookingReceipt", "visits/2"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Scheduling.OfferQuote", "sign/4"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Customers", "public_contact/2"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Catalog", "customer_performer_ids/1"}],
          [{"Ritmica.Organizations", "Ritmica.Organizations.Registry", "primary_release/1"}],
          [{"Ritmica.Workplace", "Ritmica.Organizations", "list_for_account/1"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Notifications", "refresh_reminders/2"}],
          [{"Ritmica.Notifications.DeliveryAttempt", "Ritmica.Scheduling.Booking", "ref"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Mail.Recipient", "for_booking/1"}],
          [{"Ritmica.Mail", "Ritmica.SecretDigest", "digest/2"}],
          [{"Ritmica.Mail", "Ritmica.Workplace", "invitation_current?/1"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Access.OperatorVisit", "operator_visit/1"}],
          [{"Ritmica.Identity", "Ritmica.Access.OperatorVisit", "audit_actor/1"}],
          [{"Ritmica.Audit", "Ritmica.Workplace", "audit_actor/1"}],
          [{"Ritmica.Audit.Registry", "Ritmica.Scheduling.Booking", "ref"}],
          [{"Ritmica.Analytics.Yandex", "Ritmica.ProviderTransport", "request/2"}],
          [{"Ritmica.Payments.YooKassa", "Ritmica.ProviderTransport", "raw_post/4"}],
          [{"Ritmica.Waitlist", "Ritmica.Channels.SMS", "login_code/3"}],
          [{"Ritmica.ClientLogin.Providers", "Ritmica.Channels.SMSAero", "send/3"}],
          [{"Ritmica.Catalog", "Ritmica.ProviderJSON", "get/1"}],
          [{"Ritmica.Reports.Advertising", "Ritmica.Payments.CashFacts", "journal_entries/3"}],
          [{"Ritmica.Reports.CardQuery", "Ritmica.Payments.CashEntry", "ref"}],
          [
            {"Ritmica.Reports.CustomerActivity", "Ritmica.Customers.ReportLinks",
             "for_organization/1"}
          ],
          [{"RitmicaWeb.PublicPage", "Ritmica.Catalog.PublicOffers", "catalog_detail/4"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Customers", "create_guest/3"}],
          [{"RitmicaWeb.GrowthLive", "Ritmica.Customers", "marketing_contacts/1"}],
          [{"RitmicaWeb.FinanceLive", "Ritmica.Payments.Revenue", "grouped_visits/1"}],
          [{"Ritmica.CRM", "Ritmica.VisitFacts", "lock_for_payment/2"}],
          [{"Ritmica.CRM", "Ritmica.Catalog", "create_service/3"}],
          [{"RitmicaWeb.SiteLive.SiteReview", "Ritmica.Repo", "transact/1"}],
          [{"RitmicaWeb.SiteLive.SiteReview", "Ritmica.Publication.PublishReviewed", "run/3"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Repo", "one/1"}],
          [{"RitmicaWeb.NewJournalEntry", "Ritmica.Repo", "transaction/1"}],
          [{"RitmicaWeb.WaitlistPanel", "Ritmica.Customers", "with_selection/5"}],
          [{"RitmicaWeb.WaitlistPanel", "Ritmica.Access", "run_locked/5"}],
          [{"RitmicaWeb.WaitlistPanel", "Ritmica.Access", "for_account/4"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Repo", "revision/1"}],
          [{"Ritmica.Command", "Ritmica.Scheduling", "ref"}],
          [{"RitmicaWeb.StaffPhotoController", "Ritmica.Media", "active_variant/4"}],
          [{"RitmicaWeb.BookingPreviewController", "Ritmica.Repo", "get/2"}],
          [{"RitmicaWeb.NewJournalEntry", "Ritmica.Scheduling.BookingEditor", "create/5"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Organizations.Directory", "company!/1"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Catalog", "schedule_offers/5"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Catalog", "week_offers/4"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Scheduling.ReportFacts", "visits/2"}],
          [{"Ritmica.Reports", "Ritmica.Scheduling.ReportFacts", "nightly_ids/1"}],
          [{"Ritmica.Reports", "Ritmica.Scheduling.Booking", "ref"}],
          [{"RitmicaWeb.OperatorLive", "Ritmica.Scheduling.AttendanceFacts", "attended/3"}],
          [{"Ritmica.Scheduling", "Ritmica.Catalog.Service", "apply_policy/2"}],
          [{"Ritmica.Catalog", "Ritmica.Scheduling.Scope", "performers/1"}],
          [{"Ritmica.Organizations.Directory", "Ritmica.Scheduling", "invalidate_branch/1"}],
          [{"Ritmica.Catalog", "Ritmica.Scheduling.Scope", "import"}],
          [{"Ritmica.Publication", "RitmicaWeb.Endpoint", "url/0"}],
          [
            {"Ritmica.Publication", "Ritmica.Catalog", "preview_catalog/1"},
            {"Ritmica.Catalog", "Ritmica.Publication", "base_url/0"}
          ]
        ] do
      assert ["Forbidden:" <> _] = BoundaryPolicy.check(p, names, edges)
    end
  end

  test "the registry must match compiled tables and callable exports" do
    assert [] == BoundaryPolicy.contract(Ritmica.Audit, "audit_events", ["detail/4"])
    assert [_, _] = BoundaryPolicy.contract(Ritmica.Audit, "wrong", ["detail/99"])
  end

  test "facade and internal calls pass", %{policy: p, names: names} do
    assert [] ==
             BoundaryPolicy.check(p, names, [
               {"RitmicaWeb.NewJournalEntry", "Ritmica.Bookings", "save_journal_entry/7"},
               {"RitmicaWeb.WaitlistPanel", "Ritmica.Waitlist", "add_entry/6"},
               {"RitmicaWeb.StaffPhotoController", "Ritmica.Catalog", "staff_photo_variant/5"},
               {"RitmicaWeb.BookingPreviewController", "Ritmica.Publication",
                "preview_context/5"},
               {"RitmicaWeb.OperatorLive", "Ritmica.Publication", "publish/6"},
               {"RitmicaWeb.SiteLive.SiteReview", "Ritmica.Publication", "publish_reviewed/4"},
               {"Ritmica.Publication", "Ritmica.Publication.PublishedForm", "catalog/2"}
             ])
  end

  test "exceptions match exactly and expire with the edge", %{policy: p, names: names} do
    revision = {"RitmicaWeb.OperatorLive", "Ritmica.Repo", "revision/1"}
    p = %{p | exceptions: MapSet.new([revision])}
    assert [] == BoundaryPolicy.check(p, names, [revision])
    assert ["Stale exception:" <> _] = BoundaryPolicy.check(p, names, [])

    assert ["Forbidden:" <> _] =
             BoundaryPolicy.check(p, names, [revision, put_elem(revision, 2, "one/1")])

    assert ["Unknown module:" <> _] = BoundaryPolicy.check(p, ["NewWorker" | names], [revision])
  end
end

defmodule Ritmica.TableOwnersTest do
  use Ritmica.DataCase, async: true

  test "every platform and public table has exactly one known owner" do
    owners = Map.keys(BoundaryPolicy.load().owners) ++ ["Oban", "Ecto"]

    registered =
      for line <- File.stream!("development/modularity/02/tables.txt") do
        [owner, table] = String.split(line)
        assert owner in owners
        table
      end

    actual =
      Repo.query!("""
      SELECT schemaname || '.' || tablename FROM pg_tables
      WHERE schemaname IN ('public', 'platform')
      """).rows

    assert Enum.sort(registered) == Enum.sort(List.flatten(actual))
  end
end
