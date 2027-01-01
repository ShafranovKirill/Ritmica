defmodule Ritmica.MixProject do
  use Mix.Project

  def project do
    [
      app: :ritmica,
      version: "0.1.0",
      elixir: "~> 1.19.5",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      test_paths: ["test"],
      test_pattern: "*_test.exs",
      relations: directories() ++ relations(Mix.env()),
      deps: deps()
    ]
  end

  def application do
    [
      mod: {Ritmica.Application, []},
      extra_applications: [:logger, :crypto, :inets, :ssl, :public_key]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Freeze the 1 -> 2 migration list. Later version bumps and removals must
  # supply their own transition plans, independently of live definitions.
  @preloaded_v2 ~w(
    access.account_company access.account_location audit.audit_events audit.visit_events
    campaigns.attributed_visits campaigns.campaign_recipients campaigns.campaign_rules
    campaigns.campaigns campaigns.live_audience campaigns.locked_recipient
    campaigns.saved_audience catalog.category_services catalog.local_pass_dependency
    catalog.local_placements catalog.local_service_performers catalog.location_offerings
    catalog.performer_locations catalog.service_locations catalog.service_performers
    catalog.service_placements crm.customer_bonuses crm.discount_rules crm.segment_customers
    crm.segment_customers_by_name crm.segment_customers_newest crm.visit_bonus
    customers.category_customers customers.contact_candidates customers.customer_category
    customers.customer_consents customers.local_card customers.own_card customers.person_match
    customers.phone_matches customers.price_rules customers.visible_customers
    delivery.connection_deliveries delivery.connection_imports delivery.connections
    delivery.conversion_events delivery.deliveries delivery.delivery_booking
    delivery.delivery_event delivery.delivery_rule delivery.email_recipient
    delivery.notification_rules delivery.operator_integrations identity.account_customer
    identity.active_member identity.company_memberships identity.requested_locations
    identity.team_invitations identity.team_members money.allocated_bookings
    money.attempt_shares money.certificate_candidates money.certificate_credits
    money.certificate_history money.dependent_services money.eligible_services
    money.managed_types money.pass_candidates money.pass_history money.pass_usage
    money.payment_policies money.payroll_statements money.sale_receipts money.sale_types
    money.share_decisions money.share_receipts money.share_refunds money.visit_shares
    network.advertising network.audit network.campaigns network.certificates
    network.customer_history network.customers network.deliveries network.exchange
    network.invitations network.passes network.payments network.payroll network.receipts
    network.records network.segments network.waitlist operations.unsettled_payment
    organizations.operator_companies organizations.operator_company
    organizations.operator_locations public.calendar_owner public.client_visits
    public.preview_staff public.published_staff publication.editor_forms
    publication.editor_versions publication.form_locations publication.gallery_services
    publication.gallery_staff publication.live_version publication.location_services
    publication.location_staff publication.selected_classes publication.window_forms
    reports.export_files reports.import_files reports.nightly_locations reports.queued_imports
    reports.report_files reports.report_locations reports.visible_boards
    setup.account_companies setup.counterparty_companies setup.created_location
    setup.member_locations setup.undo_location spaces.explicit_services
    spaces.network_explicit_services visit_data.busy_performers visit_data.payment_visits
    visit_data.receipt_visits visit_data.reserved_time visits.booking_events
    visits.booking_notes visits.calendar_bookings visits.calendar_classes visits.candidates
    visits.certificate_notes visits.created_visits visits.customer_notes visits.day_staff
    visits.invitations visits.journal_bookings visits.journal_staff visits.location_notes
    visits.pass_notes visits.performer_notes visits.public_sessions visits.quoted_version
    visits.replayed_visits visits.reservations visits.series_notes visits.series_sessions
    visits.service_notes visits.session_notes visits.waiting
  )

  defp directories do
    transitions =
      Map.new(@preloaded_v2, fn key ->
        {key,
         %{
           from: 1,
           to: 2,
           plan:
             "Validate the owner selection in memory. Restart v1 cursors. See docs/specs/relix-020.md."
         }}
      end)

    for {name, owner, registry, provider} <- [
          {:access, "Access", Ritmica.Access.RelationDirectory, Ritmica.Access.Relations},
          {:identity, "Identity", Ritmica.Identity.RelationDirectory, Ritmica.Identity.Relations},
          {:setup, "Setup", Ritmica.Setup.RelationDirectory, Ritmica.Setup.Relations},
          {:organizations, "Organizations", Ritmica.Organizations.RelationDirectory,
           Ritmica.Organizations.Relations},
          {:customers, "Customers", Ritmica.Customers.RelationDirectory,
           Ritmica.Customers.Relations},
          {:publication, "Publication", Ritmica.Publication.RelationDirectory,
           Ritmica.Publication.Relations},
          {:public, "Public", Ritmica.Public.RelationDirectory, Ritmica.Public.Relations},
          {:visit_data, "VisitData", Ritmica.VisitData.RelationDirectory,
           Ritmica.VisitData.Relations},
          {:campaigns, "Growth", Ritmica.Campaigns.RelationDirectory,
           Ritmica.Campaigns.Relations},
          {:delivery, "Delivery", Ritmica.Delivery.RelationDirectory, Ritmica.Delivery.Relations},
          {:reports, "Reports", Ritmica.Reports.RelationDirectory, Ritmica.Reports.Relations},
          {:operations, "Operations", Ritmica.Operations.RelationDirectory,
           Ritmica.Operations.Relations},
          {:audit, "Access", Ritmica.Audit.RelationDirectory, Ritmica.Audit.Relations},
          {:network, "Visits", Ritmica.Network.RelationDirectory, Ritmica.Network.Relations},
          {:money, "Money", Ritmica.Money.RelationDirectory, Ritmica.Money.Relations},
          {:visits, "Visits", Ritmica.Visits.RelationDirectory, Ritmica.Visits.Relations},
          {:catalog, "Catalog", Ritmica.Catalog.RelationDirectory, Ritmica.Catalog.Relations},
          {:spaces, "Organizations", Ritmica.Spaces.RelationDirectory, Ritmica.Spaces.Relations},
          {:crm, "Growth", Ritmica.CRM.RelationDirectory, Ritmica.CRM.Relations}
        ] do
      {name,
       [
         registry: registry,
         transitions: transitions,
         modules: fn ->
           for line <- File.stream!("scripts/boundaries/modules.txt"),
               [^owner, mod | _] <- [String.split(line)],
               module = Module.concat([mod]),
               module not in [
                 Ritmica.Spaces.Relations,
                 Ritmica.Organizations.Relations,
                 Ritmica.Access.Relations,
                 Ritmica.Audit.Relations,
                 Ritmica.CRM.Relations,
                 Ritmica.Campaigns.Relations,
                 Ritmica.Visits.Relations,
                 Ritmica.Network.Relations
               ] or
                 module == provider,
               do: module
         end,
         allowed: fn mod, fun, arity ->
           mod == provider and
             ((arity == 3 and fun == :projection_before?) or
                (arity == 2 and
                   (fun in [:read, :authorize_projection] or (name == :catalog and fun == :search) or
                      (name in [
                         :audit,
                         :campaigns,
                         :catalog,
                         :access,
                         :identity,
                         :setup,
                         :money,
                         :visit_data,
                         :visits
                       ] and
                         fun == :load_set))))
         end,
         markdown: "docs/modules/relations/#{name}.md",
         manifest: "docs/modules/relations/#{name}.json"
       ]}
    end
  end

  defp relations(:test) do
    for {name, registry, provider} <- [
          {:sample, Ritmica.RelixFixture.Directory, Ritmica.RelixFixture.People},
          {:links, Ritmica.RelixFixture.Index, Ritmica.RelixFixture.Links}
        ] do
      {name,
       [
         registry: registry,
         modules: [provider],
         allowed: fn mod, fun, arity ->
           mod == provider and fun in [:read, :load_set] and arity == 2
         end,
         markdown: "_build/test/#{name}.md",
         manifest: "_build/test/#{name}.json"
       ]}
    end
  end

  defp relations(_), do: []

  defp deps do
    [
      {:relix_relations, "~> 0.2.0"},
      {:phoenix, "~> 1.8.0"},
      {:gettext, "~> 1.0"},
      {:phoenix_live_view, "~> 1.1.0"},
      {:phoenix_html, "~> 4.0"},
      {:salad_ui, "~> 0.14.9"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:bandit, "~> 1.11"},
      {:jason, "~> 1.4"},
      {:ecto_sql, "~> 3.14"},
      {:postgrex, ">= 0.22.0 and < 1.0.0"},
      {:oban, "~> 2.23"},
      {:ex_aws, "~> 2.6"},
      {:ex_aws_s3, "~> 2.6"},
      {:image, "~> 1.3.0"},
      {:tzdata, "~> 1.1"},
      {:elixlsx, "~> 0.6.0"},
      {:xlsx_reader, "~> 0.8.12"}
    ]
  end
end
