defmodule BoundaryPolicy do
  def load do
    # Dependencies must point to an earlier owner. A new cycle cannot be approved
    # just by adding both directions to the list of dependencies.
    owners =
      Enum.reduce(rows("owners"), %{}, fn [owner | deps], acc ->
        if Map.has_key?(acc, owner) or Enum.any?(deps, &(not Map.has_key?(acc, &1))),
          do: raise("Duplicate owner, unknown dependency or cycle at #{owner}")

        Map.put(acc, owner, deps)
      end)

    modules =
      Enum.reduce(rows("modules"), %{}, fn [owner, name, _table, exports], acc ->
        if Map.has_key?(acc, name), do: raise("Duplicate module #{name}")
        Map.fetch!(owners, owner)
        Map.put(acc, name, {owner, String.split(exports, ",")})
      end)

    if rows("exceptions") != [], do: raise("Temporary boundary exceptions are closed")

    %{owners: owners, modules: modules, exceptions: MapSet.new()}
  end

  def contracts do
    Enum.flat_map(rows("modules"), fn [_, name, table, exports] ->
      contract(Module.safe_concat([name]), table, String.split(exports, ","))
    end)
  end

  def contract(module, table, exports) do
    callable =
      for {name, arity} <- module.__info__(:functions) ++ module.__info__(:macros),
          do: "#{name}/#{arity}"

    source = if function_exported?(module, :__schema__, 1), do: module.__schema__(:source)
    errors = for op <- exports -- ["-" | callable], do: "Missing export: #{inspect(module)}.#{op}"

    if (source || "-") == table,
      do: errors,
      else: [
        "Wrong table for #{inspect(module)}: expected #{table}, found #{inspect(source)}" | errors
      ]
  end

  defp rows(name) do
    Path.join(__DIR__, name <> ".txt") |> File.stream!() |> Enum.map(&String.split/1)
  end

  # These checks can only narrow the owner and export rules below.
  defp report_links?("Ritmica.Reports.CustomerActivity", op), do: op in ~w(ref registrations/3)

  defp report_links?(reader, op),
    do:
      op in ~w(ref for_organization/1) and
        reader in ~w(Ritmica.Payments.PassLedger Ritmica.Reports.Advertising Ritmica.Reports.CardQuery Ritmica.Reports.VisitCohorts Ritmica.Reports.Audiences)

  defp revenue_reader?("Ritmica.Reports.Advertising", op), do: op == "campaign_cash/5"

  defp revenue_reader?("Ritmica.Reports.CardQuery", op),
    do:
      op in ~w(cash_by_actor/4 cash_methods/4 certificate_balances/2 products/4 with_pass_usage/1)

  defp revenue_reader?("Ritmica.Reports.BookingBalances", op), do: op == "booking_balances/2"
  defp revenue_reader?("Ritmica.Reports.Finance", op), do: op == "journal_entries/3"
  defp revenue_reader?("Ritmica.Reports.Renewals", op), do: op == "renewal_sales/5"

  defp revenue_reader?("Ritmica.Reports.VisitCohorts", op),
    do: op in ~w(cohort_cash/4 with_pass_usage/1)

  defp revenue_reader?("Ritmica.Reports.PassFacts", op),
    do: op in ~w(customer_cash/4 issues/2 pass_balances/2 pass_changes/3)

  defp revenue_reader?(_, _), do: false

  defp form_access?("Ritmica.Publication.PublishedForm", op),
    do:
      op in ~w(ref active/2 allow_display/3 allow_public/1 current/2 permanent_path/2 primary_form_id/1 public_organization/1 published?/1 published_versions/1 reference/1 required?/1 return_to/4 scoped_path/3 with_version/2)

  defp form_access?("Ritmica.Publication.IndividualScenario", op), do: op in ~w(ref scope_link/2)
  defp form_access?("Ritmica.Publication.IndividualSettings", op), do: op in ~w(ref scenario/1)
  defp form_access?("Ritmica.Publication.BookingOptions", op), do: op in ~w(ref branch?/2)

  defp form_access?("Ritmica.SiteAddresses", op),
    do: op in ~w(ref branch_path/2 branch_url/2 known_branch_path?/2)

  defp form_access?("Ritmica.SiteAddresses.PermanentCheck", op),
    do: op in ~w(ref local_url/2 published?/1)

  defp form_access?("Ritmica.Organizations.Directory", op), do: op in ~w(ref allow_public/1)

  defp form_access?("Ritmica.ClientLogin.Session", op),
    do:
      op in ~w(ref default_page/1 public_organization/1 active/2 branch_url/2 reference/1 return_to/4 with_version/2)

  defp form_access?("Ritmica.ClientLogin.Attempts", op), do: op in ~w(ref return_to/4)
  defp form_access?("Ritmica.ClientLogin", op), do: op in ~w(ref reference/1)
  defp form_access?("Ritmica.EmailIdentity", op), do: op in ~w(ref return_to/4)
  defp form_access?("Ritmica.Scheduling.BookingScope", op), do: op in ~w(ref required?/1)
  defp form_access?(_, _), do: false

  defp conversion_access?("Ritmica.Scheduling.Event", op), do: op in ~w(ref record/1)
  defp conversion_access?("Ritmica.Scheduling.BookingAllocation", op), do: op in ~w(ref capture/2)
  defp conversion_access?("Ritmica.ClientLogin.Session", op), do: op in ~w(ref pin_context/2)

  defp conversion_access?("Ritmica.Analytics", op),
    do:
      op in ~w(ref configure/3 validate_connection/3 save_goals/4 connections/2 disconnect/3 import_costs/5 activity/3 conversions/7)

  defp conversion_access?(_, _), do: false

  defp provider_operation?("Ritmica.Analytics.Yandex", op), do: op in ~w(ref get/2 post_json/3)
  defp provider_operation?("Ritmica.Channels.SMSAero", op), do: op in ~w(ref post/3 basic/2)

  defp provider_operation?("Ritmica.Payments.YooKassa", op),
    do: op in ~w(ref get/2 basic/2 post_json/3)

  defp provider_operation?("Ritmica.ClientLogin.Providers", op),
    do: op in ~w(ref get/1 basic/2 post/2 post/3)

  defp provider_operation?("Ritmica.SiteAddresses.RegRu", op), do: op in ~w(ref post/2)

  defp provider_operation?("Ritmica.PlatformIntegrations", op),
    do: op in ~w(ref post/2 post_json/3)

  defp provider_operation?(_, _), do: false

  def allowed?(_, {from, "Ecto.Adapters.SQL", _}), do: from == "Ritmica.Repo"

  def allowed?(policy, {a, b, op}) do
    {source, _} = Map.fetch!(policy.modules, a)
    {target, exports} = Map.fetch!(policy.modules, b)

    cond do
      (source == "Bootstrap" and target in ~w(Publication Web)) or
          b in ~w(Ritmica.Publication.Runtime RitmicaWeb.Runtime) ->
        a == "Ritmica.Application" and target in Map.fetch!(policy.owners, source) and
          ((b == "RitmicaWeb.Runtime" and op in ~w(ref endpoint/0 config_change/2 journal_relay/0)) or
             (b == "Ritmica.Publication.Runtime" and op in ~w(ref children/0))) and
          (op == "ref" or op in exports)

      {b, op} in [
        {"Ritmica.Access", "read_journal/3"},
        {"Ritmica.BranchPanel", "journal_preferences/2"},
        {"Ritmica.Scheduling", "journal_card/4"},
        {"Ritmica.Scheduling", "journal_period/6"}
      ] and a != "Ritmica.Organizations" ->
        false

      b == "Ritmica.Payments" and op == "journal_finance/3" and a != "Ritmica.Scheduling.Visit" ->
        false

      b == "Ritmica.Catalog" and op == "journal_catalog/2" and a != "Ritmica.Scheduling.Journal" ->
        false

      b == "Ritmica.Access" and op == "restrict_branches/2" and
          a not in ~w(Ritmica.Access Ritmica.Organizations.Directory) ->
        false

      b == "Ritmica.Organizations.Directory" and op == "scoped_branches/1" and
          a not in ~w(Ritmica.Organizations Ritmica.Organizations.BranchSetup Ritmica.Organizations.Directory) ->
        false

      b == "Ritmica.Access.Forms" and source != "Access" and not form_access?(a, op) ->
        false

      b == "Ritmica.URLOrigin" and
          a not in ~w(Ritmica.Access.Forms Ritmica.Publication.FormOrigin) ->
        false

      b == "Ritmica.BlockKeys" and
          a not in ~w(Ritmica.Blocks Ritmica.Access.Company Ritmica.Organizations.Organization) ->
        false

      b in ~w(Ritmica.ClientLogin.Session Ritmica.ClientLogin.Attempts) and source != "Identity" and
          a != "Ritmica.ClientLogin" ->
        false

      b == "Ritmica.ClientLogin.ProviderGateway" and source != "Identity" and
          a not in ~w(Ritmica.ClientLogin Ritmica.Publication.ConditionalPaths Ritmica.Publication.LoginMethods) ->
        false

      b == "Ritmica.Organizations" and op in ~w(publication_company/1 set_primary_form/2) and
          a != "Ritmica.Publication" ->
        false

      b == "Ritmica.Organizations.Directory" and
        op in ~w(lock_company/1 publication_company/1 set_primary_form/2) and
        a not in ~w(Ritmica.Organizations Ritmica.SiteAddresses) and
          not (op == "lock_company/1" and
                   a in ~w(Ritmica.Organizations.Settings Ritmica.Organizations.OwnerSetup Ritmica.SiteAddresses.Address)) ->
        false

      b == "Ritmica.Identity.OwnerGrants" and a != "Ritmica.Counterparties" ->
        false

      b == "Ritmica.OrganizationCleanup" and
          a not in ~w(Ritmica.Undo.Prune Ritmica.Publication.MediaPrune) ->
        false

      b == "Ritmica.DataExchange.Policy" and
          not (a in ~w(Ritmica.DataExchange Ritmica.DataExchange.Import Ritmica.DataExchange.ImportExecution) or
                   (a == "Ritmica.NetworkRecords" and op in ~w(ref authorize_kind/2))) ->
        false

      b == "Ritmica.DataExchange.Spreadsheet" and
          not ((a == "Ritmica.DataExchange" and op in ~w(ref workbook/3)) or
                 (a == "Ritmica.DataExchange.ImportExecution" and op in ~w(ref read_rows/2)) or
                   (a in ~w(Ritmica.NetworkRecords Ritmica.Reports.Exports) and
                      op in ~w(ref write/2))) ->
        false

      b == "Ritmica.ImageData" and a not in ~w(Ritmica.Catalog.Photo Ritmica.Certificates) ->
        false

      b == "Ritmica.Organizations.Rename" and
          a not in ~w(Ritmica.Organizations Ritmica.Organizations.UndoProfile Ritmica.Organizations.Settings Ritmica.Organizations.OwnerSetup) ->
        false

      b == "Ritmica.Undo.Receipt" and a != b and
        not (a == "Inspect.Ritmica.Undo.Receipt" and op == "__info__/1") and
          not (a == "Ritmica.Undo" or
                   (a == "Ritmica.UndoService" and op in ~w(ref issue/7 prune_expired/1))) ->
        false

      b in ~w(Ritmica.Catalog.UndoCategory Ritmica.Organizations.UndoProfile) and
          a != "Ritmica.Undo" ->
        false

      b == "Ritmica.UndoService" and
          not (a == "Ritmica.Undo" or
                   (a == "Ritmica.Catalog.ServiceChange" and op in ~w(ref run/4))) ->
        false

      b == "Ritmica.Payments.Revenue" and op == "audience_turnover/2" and
          a != "Ritmica.CRM.AudienceFilters" ->
        false

      b == "Ritmica.Identity" and op == "set_refund_access/4" and a != "Ritmica.Payments" ->
        false

      b == "Ritmica.Notifications" and op == "campaign_enabled?/2" and a != "Ritmica.Campaigns" ->
        false

      b == "Ritmica.Payments.BenefitCard" and source != "Money" and a != "Ritmica.Notes" ->
        false

      b == "Ritmica.Catalog.PassTerms" and a != "Ritmica.Passes" ->
        false

      b == "Ritmica.Customers.Pricing" and
          a not in ~w(Ritmica.CRM Ritmica.Scheduling.BookingAllocation) ->
        false

      b == "Ritmica.Catalog.SharingReview" and
          a not in ~w(Ritmica.Catalog.Shared Ritmica.Payments.ProductChanges) ->
        false

      b == "Ritmica.Access.BranchTargets" and
          a not in ~w(Ritmica.Catalog Ritmica.BenefitTypes Ritmica.Promotions) ->
        false

      b == "Ritmica.Catalog.ScheduleStaff" and source != "Catalog" and
          a != "Ritmica.Scheduling.Scope" ->
        false

      b == "Ritmica.Customers.BookingAccess" and a != "Ritmica.Scheduling.Scope" ->
        false

      b == "Ritmica.Customers" and op == "booking_link/3" and
          a != "Ritmica.Scheduling.BookingAllocation" ->
        false

      b == "Ritmica.Analytics.Conversions" and not conversion_access?(a, op) ->
        false

      b == "Ritmica.Catalog" and op in ~w(customer_performer_ids/1) and
          a not in ~w(Ritmica.Customers) ->
        false

      b == "Ritmica.Customers" and op in ~w(public_contact/2 public_errors/1) and
          a not in ~w(Ritmica.PublicBooking) ->
        false

      b == "Ritmica.Scheduling.OfferQuote" and op in ~w(sign/4) and
          a not in ~w(Ritmica.PublicBooking) ->
        false

      b == "Ritmica.Scheduling.BookingReceipt" and op in ~w(visits/2) and
          a not in ~w(Ritmica.Payments Ritmica.Scheduling.CustomerSchedule) ->
        false

      b == "Ritmica.Scheduling.CustomerSchedule" and
        op in ~w(week/4 history/4 own_selection/3 group_rows/2 all_groups?/2 service_accepts_pass?/2 receipt/2) and
          a not in ~w(Ritmica.PublicBooking) ->
        false

      b == "Ritmica.Publication" and
        op in ~w(form_reference/1 with_version/2 booking_journey/3 scenario_catalog/2) and
          a not in ~w(Ritmica.PublicBooking) ->
        false

      b == "Ritmica.ClientLogin" and op in ~w(with_version/3) and
          a not in ~w(Ritmica.PublicBooking) ->
        false

      b == "Ritmica.Notifications" and op == "refresh_reminders/2" and
          a != "Ritmica.Scheduling.BookingEditor" ->
        false

      b in ~w(Ritmica.Mail.Recipient Ritmica.Mail.Address) and source != "Delivery" and
          a not in ~w(Ritmica.EmailContacts Ritmica.EmailChallenges) ->
        false

      b == "Ritmica.Access.OperatorVisit" and
          a not in ~w(Ritmica.Workplace Ritmica.Access Ritmica.Audit Ritmica.Audit.Source) ->
        false

      b == "Ritmica.ProviderJSON" and not provider_operation?(a, op) ->
        false

      b == "Ritmica.ProviderTransport" and
          not ((a == "Ritmica.ProviderJSON" and op in ~w(ref request/2)) or
                   (a == "Ritmica.Analytics.Yandex" and op in ~w(ref raw_post/4 raw_post/5))) ->
        false

      b == "Ritmica.Channels.SMS" and source != "Delivery" and
          not ((a == "Ritmica.Workplace" and op in ~w(ref recovery_code/2)) or
                 (a == "Ritmica.ClientLogin.Providers" and
                    op in ~w(ref login_code/3 configured?/1)) or
                   (a == "Ritmica.Waitlist" and op in ~w(ref configured?/1))) ->
        false

      # Only visit commands own the lower-level visit records together with VisitData.
      source == "Visits" and target == "VisitData" ->
        true

      source == "Publication" and target == "Visits" and b != "Ritmica.Scheduling.PublicSessions" ->
        false

      b == "Ritmica.Scheduling.PublicSessions" and
        op in ~w(explain_window/7 window_forms/4 window_slots/7) and
          a != "Ritmica.Publication.Journal" ->
        false

      b == "Ritmica.Scheduling.PublicSessions" and source not in ~w(Visits Publication) ->
        false

      b == "Ritmica.Scheduling.PostSlots" and a != "Ritmica.SlotPost" ->
        false

      b == "Ritmica.Scheduling.CalendarEvents" and a != "Ritmica.CalendarFeed" ->
        false

      b == "Ritmica.Media.ImageMagick" and
          a not in ~w(Ritmica.Media.ImageHeader Ritmica.Media.ImageVariants) ->
        false

      b == "Ritmica.Media.ImageVariants" ->
        case a do
          "Ritmica.Publication.Media" ->
            op in ~w(ref process/2 framed/3 staff_thumbnail/1 gallery_photo/3)

          "Ritmica.Publication.Appearance" ->
            op in ~w(ref max_bytes/0 logo_max_bytes/0)

          "Ritmica.Catalog.Performer" ->
            op in ~w(ref staff_thumbnail/1)

          "Ritmica.Catalog.Gallery" ->
            op in ~w(ref catalog_photo/1 framed/3)

          "Ritmica.Organizations.OwnerSetup" ->
            op in ~w(ref catalog_photo/1)

          _ ->
            false
        end

      b == "Ritmica.Organizations.Directory" and op == "schedule_locations/1" and
          a != "Ritmica.Scheduling.ReportFacts" ->
        false

      b == "Ritmica.Scheduling.ReportFacts" and op in ~w(nightly_branch/2 nightly_ids/1) and
          a != "Ritmica.Reports.Nightly" ->
        false

      b in ~w(Ritmica.Scheduling.ReportFacts Ritmica.Scheduling.AttendanceFacts) and
          source not in ~w(Reports Visits) ->
        false

      b == "Ritmica.SealedPayload" and
          a not in ~w(Ritmica.Mail Ritmica.PlatformIntegrations Ritmica.StaffDocument Ritmica.EmailChallenges Ritmica.EmailIdentity Ritmica.Payments.YooKassa) ->
        false

      b == "Ritmica.SecretDigest" and op == "digest/2" and
          a not in ~w(Ritmica.SealedPayload Ritmica.Mail.MessageId Ritmica.EmailIdentity Ritmica.EmailChallenges Ritmica.Workplace) ->
        false

      b == "Ritmica.Catalog.PublicOffers" and a != "RitmicaWeb.FormController" ->
        false

      b == "Ritmica.Customers.ReportLinks" and not report_links?(a, op) ->
        false

      b in ~w(Ritmica.Payments.CashFacts Ritmica.Payments.AllocationFacts Ritmica.Payments.PassLedger) and
          (source != "Reports" or (op != "ref" and not revenue_reader?(a, op))) ->
        false

      source == target ->
        true

      b == "Ritmica.Organizations.Registry" and op == "primary_release/1" and
          a != "Ritmica.Organizations.OwnerSetup" ->
        false

      b in ~w(Ritmica.Organizations.Registry Ritmica.Organizations.Creation) and source != "Setup" ->
        false

      b == "Ritmica.Organizations.Directory" and source not in ~w(Setup Catalog Visits VisitData) ->
        false

      b == "Ritmica.Catalog" and
        op in ~w(checkout_services/2 sync_service_flag/4 online_allowed?/1) and source != "Money" ->
        false

      b == "Ritmica.Catalog.ServiceStaff" and
          a != "RitmicaWeb.StudioLive.CatalogSection.CatalogRead" ->
        false

      b == "Ritmica.Catalog.ServiceChange" and a != "Ritmica.ServiceCheckout" ->
        false

      b == "Ritmica.Payments" and source != "Visits" and
          op in ~w(allocation/1 correct/5 correction_available?/1 correction_state/1 current_balance/2 enqueue/4 funded?/1 move/2 obligations/2 payment_filter/2 process_job/2 registry_query/4 release_session_holds/2 shift_allocations/1 transition/5 visit_statuses/0 with_participant_payments/3) ->
        false

      b == "Ritmica.Payroll" and op == "registry/2" and a != "Ritmica.Registries" ->
        false

      b == "Ritmica.ReservationFacts" and source != "Catalog" ->
        false

      b == "Ritmica.Catalog" and op in ~w(inherit_branch/1 setup_step/2) and source != "Setup" ->
        false

      b == "Ritmica.Catalog" and op == "week_offers/4" and a != "Ritmica.Scheduling.BookingWeek" ->
        false

      b == "Ritmica.Catalog" and source not in ~w(Visits VisitData) and
          op in ~w(visible_performers/1 assigned?/4 booking_policy/2 booking_policy/3 booking_terms!/1 lock_performers/4 schedule_offers/5 session_defaults!/1 service_type?/2 group_capacities/2) ->
        false

      b == "Ritmica.Scheduling" and op in ~w(invalidate_branch/1 setup_step/2) and
          source != "Setup" ->
        false

      b == "Ritmica.Spaces" and op in ~w(check/3 decorate/1 report/3) and
          source not in ~w(Visits VisitData) ->
        false

      b == "Ritmica.Spaces" and op == "validate_settings/3" and source != "Catalog" ->
        false

      b == "Ritmica.Payments.Revenue" and source not in ~w(Growth Reports) ->
        false

      b == "Ritmica.Catalog.ProductScope" and
          a not in ~w(Ritmica.Catalog Ritmica.LoyaltyScope Ritmica.Promotions Ritmica.Customers.Pricing) ->
        false

      b == "Ritmica.VisitFacts" and op == "campaign_visits/1" and
          a != "Ritmica.Analytics.CampaignReport" ->
        false

      source in ~w(Growth Reports) and target in ~w(VisitData Money) and
          b not in ~w(Ritmica.VisitFacts Ritmica.Payments.Revenue Ritmica.Payments.CashFacts Ritmica.Payments.AllocationFacts Ritmica.Payments.PassLedger) ->
        false

      source in ~w(Growth Reports) and b == "Ritmica.VisitFacts" and
          op not in ~w(ref counted/1 attended/1 credited/2 scoped_bookings/1 campaign_visits/1) ->
        false

      source == "Growth" and target == "Catalog" ->
        false

      b == "Ritmica.Customers" and op == "create_guest/3" and
          a != "Ritmica.Scheduling.BookingCreation" ->
        false

      b == "Ritmica.Customers" and source != "Growth" and
          op in ~w(clear_category/2 with_marketing_consent/1 marketing_contacts/1 lock_marketing_contact/2) ->
        false

      source == "Web" and b == "Ritmica.Access" and
          op in ~w(lock_organization/1 for_account/4 for_account_locked/5 for_account_in_block/5 for_account_in_block/6 run/4 run_locked/5 run_in_block/5 run_in_block/6 run_operator/2) ->
        false

      source == "Web" and b == "Ritmica.Customers" and
          op in ~w(with_entry_customer/6 with_selection/5 create_for_entry/5) ->
        false

      source == "Web" and b == "Ritmica.Media" and
          op in ~w(active_variant/3 active_variant/4 client_photo/2) ->
        false

      source == "Web" and target == "Core" and
          b not in ~w(Ritmica.ListPage Ritmica.Gettext Ritmica.Revision) ->
        false

      target not in Map.fetch!(policy.owners, source) ->
        false

      true ->
        exports != ["-"] and (op == "ref" or op in exports)
    end
  end

  def check(policy, names, edges) do
    known = MapSet.new(Map.keys(policy.modules))
    actual = MapSet.new(names)
    errors = diff("Unknown module", actual, known) ++ diff("Missing module", known, actual)

    if errors == [] do
      violations = MapSet.new(Enum.reject(edges, &allowed?(policy, &1)))

      diff("Forbidden", violations, policy.exceptions) ++
        diff("Stale exception", policy.exceptions, violations)
    else
      errors
    end
  end

  defp diff(label, a, b) do
    for item <- MapSet.difference(a, b), do: "#{label}: #{inspect(item)}"
  end
end
