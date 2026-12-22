# Схемы и проекции Ritmica

[Аудит](README.md) · [ТЗ](../../../docs/specs/elixir-ecto-spec.md) · [Реестр](../../../scripts/boundaries/modules.txt)

Снимок рабочего дерева 22.12.2026. По каждой области указаны все скомпилированные модули с `__schema__/1`. Источник получен из `__schema__(:source)`, без префикса. Область относится к модулю. Право записи определяет [карта владельцев таблиц](../../modularity/02/tables.txt).

Последний столбец показывает операции через явные `Repo` и `Ritmica.Repo` в теле самого модуля, исключая вложенные модули. Прочерк означает отсутствие таких вызовов в синтаксическом дереве. Обёртки и сгенерированный код метод не раскрывает. Наличие вызова само по себе не доказывает ошибку.

## Access · 27

| Источник | Модуль | Вызовы Repo |
| --- | --- | --- |
| `accounts` | [Access.Account](../../../lib/ritmica/access/subjects.ex) | — |
| `audit_events` | [Audit](../../../lib/ritmica/audit.ex) | all, insert, one, organization_id, transact |
| `audit_events` | [Audit.Subjects.Selection](../../../lib/ritmica/audit/subjects.ex) | — |
| `benefit_types` | [Audit.Subjects.Benefit](../../../lib/ritmica/audit/subjects.ex) | — |
| `booking_events` | [Audit.Subjects.Event](../../../lib/ritmica/audit/subjects.ex) | — |
| `bookings` | [Audit.Subjects.Booking](../../../lib/ritmica/audit/subjects.ex) | — |
| `branch_spaces` | [Audit.Subjects.Space](../../../lib/ritmica/audit/subjects.ex) | — |
| `branches` | [Access.Branch](../../../lib/ritmica/access/branch.ex) | — |
| `branches` | [Audit.Subjects.Branch](../../../lib/ritmica/audit/subjects.ex) | — |
| `class_series` | [Audit.Subjects.Series](../../../lib/ritmica/audit/subjects.ex) | — |
| `class_sessions` | [Audit.Subjects.Session](../../../lib/ritmica/audit/subjects.ex) | — |
| `customers` | [Audit.Subjects.Customer](../../../lib/ritmica/audit/subjects.ex) | — |
| `data_exchange_files` | [Audit.Subjects.File](../../../lib/ritmica/audit/subjects.ex) | — |
| `memberships` | [Access.Grant](../../../lib/ritmica/access/subjects.ex) | — |
| `organizations` | [Access.Company](../../../lib/ritmica/access/company.ex) | — |
| `organizations` | [Access.Policy](../../../lib/ritmica/access/subjects.ex) | — |
| `performers` | [Access.Staff](../../../lib/ritmica/access/subjects.ex) | — |
| `performers` | [Audit.Subjects.Performer](../../../lib/ritmica/audit/subjects.ex) | — |
| `publication_versions` | [Access.Forms.Version](../../../lib/ritmica/access/form_sources.ex) | — |
| `publications` | [Access.Forms.Page](../../../lib/ritmica/access/form_sources.ex) | — |
| `service_categories` | [Audit.Subjects.Category](../../../lib/ritmica/audit/subjects.ex) | — |
| `services` | [Audit.Subjects.Service](../../../lib/ritmica/audit/subjects.ex) | — |
| `site_addresses` | [Access.Forms.Address](../../../lib/ritmica/access/form_sources.ex) | — |
| `undo_receipts` | [Undo.Receipt](../../../lib/ritmica/undo/receipt.ex) | delete, delete_all, insert, one |
| `wait_entries` | [Audit.Subjects.Entry](../../../lib/ritmica/audit/subjects.ex) | — |
| `wait_invitations` | [Audit.Subjects.Invitation](../../../lib/ritmica/audit/subjects.ex) | — |
| `workplace_sessions` | [Access.Session](../../../lib/ritmica/access/subjects.ex) | — |

## Catalog · 11

| Источник | Модуль | Вызовы Repo |
| --- | --- | --- |
| `accounts` | [Catalog.Actor](../../../lib/ritmica/catalog/actor.ex) | — |
| `accounts` | [Catalog.StaffSources.Account](../../../lib/ritmica/catalog/staff_sources.ex) | — |
| `benefit_types` | [Catalog.BenefitTerms](../../../lib/ritmica/catalog/benefit_terms.ex) | — |
| `invitations` | [Catalog.StaffSources.Invitation](../../../lib/ritmica/catalog/staff_sources.ex) | — |
| `media_assets` | [Media.Asset](../../../lib/ritmica/media/asset.ex) | — |
| `memberships` | [Catalog.StaffSources.Membership](../../../lib/ritmica/catalog/staff_sources.ex) | — |
| `offerings` | [Catalog.Offering](../../../lib/ritmica/catalog/offering.ex) | — |
| `performers` | [Catalog.Performer](../../../lib/ritmica/catalog/performer.ex) | — |
| `service_categories` | [Catalog.Category](../../../lib/ritmica/catalog/category.ex) | — |
| `services` | [Catalog.Service](../../../lib/ritmica/catalog/service.ex) | all, one, organization_prefix |
| `staff_personnel` | [StaffPersonnel](../../../lib/ritmica/staff_personnel.ex) | check_revision, get_by, insert_or_update, one |

## Core · 1

| Источник | Модуль | Вызовы Repo |
| --- | --- | --- |
| `booking_commands` | [Command](../../../lib/ritmica/command.ex) | get_by!, insert_all, update_all |

## Customers · 10

| Источник | Модуль | Вызовы Repo |
| --- | --- | --- |
| `accounts` | [Customers.Sources.Account](../../../lib/ritmica/customers/sources.ex) | — |
| `bookings` | [Customers.Pricing.Booking](../../../lib/ritmica/customers/pricing_sources.ex) | — |
| `branches` | [Customers.Sources.Branch](../../../lib/ritmica/customers/sources.ex) | — |
| `client_email_credentials` | [Customers.Sources.Email](../../../lib/ritmica/customers/sources.ex) | — |
| `customer_consents` | [Customers.Consent](../../../lib/ritmica/customers/consent.ex) | — |
| `customer_discounts` | [Customers.Pricing.Discount](../../../lib/ritmica/customers/pricing_sources.ex) | — |
| `customer_email_contacts` | [Customers.Sources.Preference](../../../lib/ritmica/customers/sources.ex) | — |
| `customers` | [Customers.Customer](../../../lib/ritmica/customers/customer.ex) | — |
| `memberships` | [Customers.Sources.Membership](../../../lib/ritmica/customers/sources.ex) | — |
| `promotions` | [Customers.Pricing.Promotion](../../../lib/ritmica/customers/pricing_sources.ex) | — |

## Delivery · 25

| Источник | Модуль | Вызовы Repo |
| --- | --- | --- |
| `analytics_connections` | [Analytics.Connection](../../../lib/ritmica/growth/analytics_records.ex) | — |
| `analytics_deliveries` | [Analytics.Delivery](../../../lib/ritmica/growth/analytics_records.ex) | — |
| `audit_events` | [PlatformIntegrations.SaveEvent](../../../lib/ritmica/platform_save_event.ex) | — |
| `booking_attributions` | [Analytics.Attribution](../../../lib/ritmica/growth/analytics_records.ex) | — |
| `booking_events` | [Notifications.Sources.Event](../../../lib/ritmica/notifications/sources.ex) | — |
| `bookings` | [Notifications.Sources.Booking](../../../lib/ritmica/notifications/sources.ex) | — |
| `branches` | [Notifications.Sources.Branch](../../../lib/ritmica/notifications/sources.ex) | — |
| `client_email_credentials` | [Mail.Sources.EmailCredential](../../../lib/ritmica/mail/sources.ex) | — |
| `customer_consents` | [Notifications.Sources.Consent](../../../lib/ritmica/notifications/sources.ex) | — |
| `customer_email_contacts` | [Mail.Sources.Preference](../../../lib/ritmica/mail/sources.ex) | — |
| `customers` | [Mail.Sources.Customer](../../../lib/ritmica/mail/sources.ex) | — |
| `customers` | [Notifications.Sources.Customer](../../../lib/ritmica/notifications/sources.ex) | — |
| `direct_costs` | [Analytics.Cost](../../../lib/ritmica/growth/analytics_records.ex) | — |
| `direct_imports` | [Analytics.Import](../../../lib/ritmica/growth/analytics_records.ex) | — |
| `email_audit_events` | [EmailAudit](../../../lib/ritmica/email_audit.ex) | insert |
| `email_challenges` | [Mail.Sources.Attempt](../../../lib/ritmica/mail/sources.ex) | — |
| `invitations` | [Mail.Sources.Invitation](../../../lib/ritmica/mail/sources.ex) | — |
| `notification_deliveries` | [Mail.SystemDelivery](../../../lib/ritmica/mail.ex) | — |
| `notification_deliveries` | [Notifications.Delivery](../../../lib/ritmica/channels/notification_records.ex) | — |
| `notification_rules` | [Notifications.Rule](../../../lib/ritmica/channels/notification_records.ex) | — |
| `organizations` | [Notifications.Sources.Organization](../../../lib/ritmica/notifications/sources.ex) | — |
| `payment_attempts` | [Notifications.Sources.Attempt](../../../lib/ritmica/notifications/sources.ex) | — |
| `payment_refunds` | [Notifications.Sources.Refund](../../../lib/ritmica/notifications/sources.ex) | — |
| `platform_integrations` | [PlatformIntegrations](../../../lib/ritmica/platform_integrations.ex) | all, delete, exists?, get, insert, one, query!, update, update_all |
| `workplace_challenges` | [Mail.Sources.Challenge](../../../lib/ritmica/mail/sources.ex) | — |

## Growth · 14

| Источник | Модуль | Вызовы Repo |
| --- | --- | --- |
| `analytics_connections` | [Analytics.Facts.Connection](../../../lib/ritmica/analytics/facts.ex) | — |
| `booking_attributions` | [Analytics.Facts.Attribution](../../../lib/ritmica/analytics/facts.ex) | — |
| `booking_events` | [Analytics.Facts.Event](../../../lib/ritmica/analytics/facts.ex) | — |
| `branches` | [CRM.Sources.Branch](../../../lib/ritmica/crm/sources.ex) | — |
| `campaign_recipients` | [Campaigns.Recipient](../../../lib/ritmica/growth/crm_records.ex) | — |
| `campaigns` | [Campaigns.Campaign](../../../lib/ritmica/growth/crm_records.ex) | — |
| `customer_bonus_entries` | [CRM.BonusEntry](../../../lib/ritmica/growth/crm_records.ex) | — |
| `customer_categories` | [CRM.Category](../../../lib/ritmica/growth/crm_records.ex) | — |
| `customer_discounts` | [CRM.Discount](../../../lib/ritmica/growth/crm_records.ex) | — |
| `customer_segments` | [CRM.Segment](../../../lib/ritmica/growth/crm_records.ex) | — |
| `direct_costs` | [Analytics.Facts.Cost](../../../lib/ritmica/analytics/facts.ex) | — |
| `memberships` | [CRM.Nightly.OwnerGrant](../../../lib/ritmica/crm/owner_grant.ex) | — |
| `services` | [CRM.Sources.Service](../../../lib/ritmica/crm/sources.ex) | — |
| `visit_passes` | [CRM.Sources.Pass](../../../lib/ritmica/crm/sources.ex) | — |

## Identity · 27

| Источник | Модуль | Вызовы Repo |
| --- | --- | --- |
| `accounts` | [Identity.Account](../../../lib/ritmica/identity/account.ex) | — |
| `booking_reservations` | [Identity.Sources.BookingReservations](../../../lib/ritmica/identity/sources.ex) | — |
| `bookings` | [Identity.Sources.Booking](../../../lib/ritmica/identity/sources.ex) | — |
| `branches` | [Identity.Sources.Branch](../../../lib/ritmica/identity/sources.ex) | — |
| `class_sessions` | [Identity.Sources.Session](../../../lib/ritmica/identity/sources.ex) | — |
| `client_attempt_routes` | [ClientLogin.AttemptRoute](../../../lib/ritmica/client_login/attempt_route.ex) | aggregate, get_by, insert, update_all |
| `client_attempts` | [ClientLogin.Attempt](../../../lib/ritmica/client_login/records.ex) | — |
| `client_credentials` | [ClientLogin.Credential](../../../lib/ritmica/client_login/records.ex) | — |
| `client_email_changes` | [EmailIdentity.Replacement](../../../lib/ritmica/client_login/email_identity.ex) | — |
| `client_email_credentials` | [EmailIdentity.EmailCredential](../../../lib/ritmica/client_login/email_identity.ex) | — |
| `client_flows` | [ClientLogin.Flow](../../../lib/ritmica/client_login/records.ex) | — |
| `customer_email_contacts` | [EmailContacts.Preference](../../../lib/ritmica/email_contacts.ex) | — |
| `customers` | [EmailContacts.Customer](../../../lib/ritmica/email_contacts.ex) | — |
| `email_challenge_budget` | [EmailChallenges.Budget](../../../lib/ritmica/email_challenges.ex) | — |
| `email_challenge_failures` | [EmailChallenges.Failure](../../../lib/ritmica/email_challenges.ex) | — |
| `email_challenges` | [EmailChallenges.Attempt](../../../lib/ritmica/email_challenges.ex) | — |
| `email_contact_drafts` | [EmailContacts.Draft](../../../lib/ritmica/email_contacts.ex) | — |
| `invitations` | [Identity.Invitation](../../../lib/ritmica/identity/invitation.ex) | — |
| `memberships` | [Identity.Membership](../../../lib/ritmica/identity/membership.ex) | — |
| `notification_deliveries` | [Identity.Sources.InviteDelivery](../../../lib/ritmica/identity/sources.ex) | — |
| `organization_profiles` | [Identity.SetupStatus](../../../lib/ritmica/identity/company_roles.ex) | — |
| `organizations` | [Identity.CompanyRoles](../../../lib/ritmica/identity/company_roles.ex) | — |
| `organizations` | [Identity.Sources.Company](../../../lib/ritmica/identity/sources.ex) | — |
| `performers` | [Identity.StaffLink](../../../lib/ritmica/identity/staff_link.ex) | — |
| `workplace_challenges` | [Workplace.Challenge](../../../lib/ritmica/workplace.ex) | — |
| `workplace_credentials` | [Workplace.Credential](../../../lib/ritmica/workplace.ex) | — |
| `workplace_sessions` | [Workplace.Session](../../../lib/ritmica/workplace/session.ex) | — |

## Money · 32

| Источник | Модуль | Вызовы Repo |
| --- | --- | --- |
| `accounts` | [Payments.Directory.Author](../../../lib/ritmica/payments/directory.ex) | — |
| `benefit_types` | [BenefitTypes.Type](../../../lib/ritmica/payments/benefit_type.ex) | — |
| `branches` | [Certificates.Location](../../../lib/ritmica/payments/certificate_sources.ex) | — |
| `branches` | [Payments.ProductChanges.Branch](../../../lib/ritmica/payments/product_sources.ex) | — |
| `cash_entries` | [Payments.CashEntry](../../../lib/ritmica/payments/records.ex) | — |
| `certificate_entries` | [Payments.CertificateEntry](../../../lib/ritmica/payments/records.ex) | — |
| `customers` | [Payments.Directory.Contact](../../../lib/ritmica/payments/directory.ex) | — |
| `customers` | [Payments.Directory.Customer](../../../lib/ritmica/payments/directory.ex) | — |
| `gift_certificates` | [Payments.Certificate](../../../lib/ritmica/payments/records.ex) | — |
| `organization_profiles` | [Certificates.Profile](../../../lib/ritmica/payments/certificate_sources.ex) | — |
| `organizations` | [Payments.Directory.Organization](../../../lib/ritmica/payments/directory.ex) | — |
| `pass_entries` | [Payments.PassEntry](../../../lib/ritmica/payments/records.ex) | — |
| `pass_visits` | [Payments.Visit](../../../lib/ritmica/payments/records.ex) | — |
| `payment_attempts` | [Payments.Attempt](../../../lib/ritmica/payments/records.ex) | — |
| `payment_decisions` | [Payments.Decision](../../../lib/ritmica/payments/records.ex) | — |
| `payment_inbox` | [Payments.Inbox](../../../lib/ritmica/payments/records.ex) | — |
| `payment_policies` | [Payments.Policy](../../../lib/ritmica/payments/records.ex) | — |
| `payment_receipts` | [Payments.Receipt](../../../lib/ritmica/payments/records.ex) | — |
| `payment_refunds` | [Payments.Refund](../../../lib/ritmica/payments/records.ex) | — |
| `payment_routes` | [Payments.Route](../../../lib/ritmica/payments/records.ex) | — |
| `payment_shares` | [Payments.Share](../../../lib/ritmica/payments/records.ex) | — |
| `payment_store_routes` | [Payments.Settings.StoreRoute](../../../lib/ritmica/payments/settings.ex) | — |
| `payment_stores` | [Payments.Store](../../../lib/ritmica/payments/records.ex) | — |
| `payroll_rules` | [Payroll.Rule](../../../lib/ritmica/payroll/rule.ex) | get_by, insert |
| `payroll_statements` | [Payroll](../../../lib/ritmica/payroll.ex) | all, get, get_by, insert, one |
| `performers` | [Payroll.Performer](../../../lib/ritmica/payments/payroll_performer.ex) | — |
| `promotions` | [Promotions](../../../lib/ritmica/promotions.ex) | all, check_revision, get_by, insert_or_update |
| `publication_versions` | [Payments.Directory.Version](../../../lib/ritmica/payments/directory.ex) | — |
| `publications` | [Payments.Directory.Page](../../../lib/ritmica/payments/directory.ex) | — |
| `services` | [Certificates.Service](../../../lib/ritmica/payments/certificate_sources.ex) | — |
| `services` | [Payments.ProductChanges.Service](../../../lib/ritmica/payments/product_sources.ex) | — |
| `visit_passes` | [Payments.Pass](../../../lib/ritmica/payments/records.ex) | — |

## Operations · 6

| Источник | Модуль | Вызовы Repo |
| --- | --- | --- |
| `analytics_deliveries` | [Operations.Delivery](../../../lib/ritmica/operations/advertising.ex) | — |
| `campaign_recipients` | [Operations.Recipient](../../../lib/ritmica/operations/status_sources.ex) | — |
| `direct_imports` | [Operations.Import](../../../lib/ritmica/operations/advertising.ex) | — |
| `payment_attempts` | [Operations.Attempt](../../../lib/ritmica/operations/status_sources.ex) | — |
| `payment_receipts` | [Operations.Receipt](../../../lib/ritmica/operations/status_sources.ex) | — |
| `payment_refunds` | [Operations.Refund](../../../lib/ritmica/operations/status_sources.ex) | — |

## Organizations · 14

| Источник | Модуль | Вызовы Repo |
| --- | --- | --- |
| `booking_reservations` | [ReservationFacts.BookingReservations](../../../lib/ritmica/reservation_facts.ex) | — |
| `bookings` | [ReservationFacts.Booking](../../../lib/ritmica/reservation_facts.ex) | — |
| `branch_panel_preferences` | [BranchPanel](../../../lib/ritmica/branch_panel.ex) | get_by, insert_all, one!, update |
| `branch_space_closures` | [Spaces.Closure](../../../lib/ritmica/spaces/closure.ex) | — |
| `branch_space_services` | [Spaces.Service](../../../lib/ritmica/spaces/service.ex) | — |
| `branch_spaces` | [Spaces.Space](../../../lib/ritmica/spaces/space.ex) | — |
| `branches` | [Organizations.Branch](../../../lib/ritmica/organizations/branch.ex) | — |
| `class_sessions` | [ReservationFacts.Session](../../../lib/ritmica/reservation_facts.ex) | — |
| `memberships` | [Organizations.RegistrySources.Owner](../../../lib/ritmica/organizations/registry_sources.ex) | — |
| `organizations` | [Organizations.Organization](../../../lib/ritmica/organizations/organization.ex) | — |
| `performer_occupancies` | [ReservationFacts.Occupancy](../../../lib/ritmica/reservation_facts.ex) | — |
| `publication_versions` | [Organizations.RegistrySources.Version](../../../lib/ritmica/organizations/registry_sources.ex) | — |
| `publications` | [Organizations.RegistrySources.Page](../../../lib/ritmica/organizations/registry_sources.ex) | — |
| `site_addresses` | [SiteAddresses.Address](../../../lib/ritmica/site_addresses/address.ex) | get!, get_by, one, update, update_all |

## Public · 2

| Источник | Модуль | Вызовы Repo |
| --- | --- | --- |
| `branches` | [PublicBooking.Branch](../../../lib/ritmica/public_booking_branch.ex) | — |
| `calendar_links` | [CalendarFeed.Link](../../../lib/ritmica/calendar_feed.ex) | — |

## Publication · 7

| Источник | Модуль | Вызовы Repo |
| --- | --- | --- |
| `booking_events` | [Publication.Sources.Event](../../../lib/ritmica/publication/visit_sources.ex) | — |
| `booking_funnel_events` | [Publication.Funnel.Entry](../../../lib/ritmica/publication/funnel.ex) | — |
| `booking_media` | [Publication.Media](../../../lib/ritmica/publication/media.ex) | exists?, insert, one, update_all |
| `bookings` | [Publication.Sources.Booking](../../../lib/ritmica/publication/visit_sources.ex) | — |
| `branches` | [Publication.Sources.Branch](../../../lib/ritmica/publication/visit_sources.ex) | — |
| `publication_versions` | [Publication.Version](../../../lib/ritmica/publication/records.ex) | — |
| `publications` | [Publication.Page](../../../lib/ritmica/publication/records.ex) | — |

## Reports · 14

| Источник | Модуль | Вызовы Repo |
| --- | --- | --- |
| `analytics_connections` | [Reports.Advertising.Connection](../../../lib/ritmica/reports/advertising_sources.ex) | — |
| `booking_attributions` | [Reports.Advertising.Attribution](../../../lib/ritmica/reports/advertising_sources.ex) | — |
| `branch_overview_layouts` | [Reports.BranchOverviewLayout](../../../lib/ritmica/reports/branch_overview_layout.ex) | — |
| `branch_spaces` | [DataExchange.Space](../../../lib/ritmica/data_exchange/space.ex) | — |
| `dashboard_layouts` | [Reports.DashboardLayout](../../../lib/ritmica/reports/dashboard_layout.ex) | — |
| `data_exchange_files` | [DataExchange.Record](../../../lib/ritmica/data_exchange/record.ex) | — |
| `direct_costs` | [Reports.Advertising.Cost](../../../lib/ritmica/reports/advertising_sources.ex) | — |
| `direct_imports` | [Reports.Advertising.Import](../../../lib/ritmica/reports/advertising_sources.ex) | — |
| `organizations` | [Reports.Directory.Organization](../../../lib/ritmica/reports/directory.ex) | — |
| `performers` | [Reports.Directory.Performer](../../../lib/ritmica/reports/directory.ex) | — |
| `report_board_views` | [Reports.Boards.View](../../../lib/ritmica/reports/boards.ex) | — |
| `report_boards` | [Reports.Boards](../../../lib/ritmica/reports/boards.ex) | all, get_by, insert, one, update |
| `report_exports` | [Reports.Exports](../../../lib/ritmica/reports/exports.ex) | delete!, get_by, insert, one, update!, update_all |
| `services` | [Reports.Directory.Service](../../../lib/ritmica/reports/directory.ex) | — |

## Setup · 12

| Источник | Модуль | Вызовы Repo |
| --- | --- | --- |
| `accounts` | [Organizations.SetupSources.Account](../../../lib/ritmica/organizations/setup_sources.ex) | — |
| `counterparties` | [Counterparties](../../../lib/ritmica/counterparties.ex) | all, get, insert, update |
| `memberships` | [Organizations.SetupSources.Membership](../../../lib/ritmica/organizations/setup_sources.ex) | — |
| `onboarding_cards` | [Organizations.OnboardingCard](../../../lib/ritmica/organizations/onboarding_card.ex) | — |
| `onboarding_drafts` | [Organizations.Onboarding](../../../lib/ritmica/organizations/onboarding.ex) | all, get_by, insert, one, update |
| `organization_profiles` | [Organizations.OwnerLinks](../../../lib/ritmica/organizations/owner_links.ex) | all, get!, update |
| `organization_profiles` | [Organizations.OwnerSetup](../../../lib/ritmica/organizations/owner_setup.ex) | all, get, one, one!, update, update_all |
| `organizations` | [Organizations.SetupSources.Company](../../../lib/ritmica/organizations/setup_company.ex) | — |
| `payment_attempts` | [Organizations.SetupSources.Attempt](../../../lib/ritmica/organizations/setup_sources.ex) | — |
| `payment_receipts` | [Organizations.SetupSources.Receipt](../../../lib/ritmica/organizations/setup_sources.ex) | — |
| `payment_refunds` | [Organizations.SetupSources.Refund](../../../lib/ritmica/organizations/setup_sources.ex) | — |
| `workplace_credentials` | [Organizations.SetupSources.Credential](../../../lib/ritmica/organizations/setup_sources.ex) | — |

## VisitData · 12

| Источник | Модуль | Вызовы Repo |
| --- | --- | --- |
| `availability_days` | [Scheduling.Projection](../../../lib/ritmica/scheduling/projection.ex) | all, get_by, get_by!, insert_all, query!, update_all |
| `booking_events` | [Scheduling.Event](../../../lib/ritmica/scheduling/event.ex) | insert, update_all |
| `bookings` | [Scheduling.Booking](../../../lib/ritmica/scheduling/booking.ex) | — |
| `branch_spaces` | [Scheduling.Directory.Space](../../../lib/ritmica/scheduling/directory.ex) | — |
| `branches` | [Scheduling.BookingReceipt.Branch](../../../lib/ritmica/scheduling/receipt_sources.ex) | — |
| `class_sessions` | [Scheduling.Session](../../../lib/ritmica/scheduling/session.ex) | all |
| `journal_windows` | [Scheduling.Window](../../../lib/ritmica/scheduling/window.ex) | all, query! |
| `online_booking_hours` | [Scheduling.OnlineHours](../../../lib/ritmica/scheduling/online_hours.ex) | all, get_by, insert, organization_prefix |
| `performer_occupancies` | [Scheduling.Occupancy](../../../lib/ritmica/scheduling/occupancy.ex) | insert_all, one!, update! |
| `performers` | [Scheduling.BookingReceipt.Performer](../../../lib/ritmica/scheduling/receipt_sources.ex) | — |
| `schedule_rules` | [Scheduling.Rule](../../../lib/ritmica/scheduling/rule.ex) | — |
| `services` | [Scheduling.BookingReceipt.Service](../../../lib/ritmica/scheduling/receipt_sources.ex) | — |

## Visits · 26

| Источник | Модуль | Вызовы Repo |
| --- | --- | --- |
| `accounts` | [Scheduling.Directory.Author](../../../lib/ritmica/scheduling/author.ex) | — |
| `analytics_connections` | [Registries.Growth.Connection](../../../lib/ritmica/registries/connection.ex) | — |
| `audit_events` | [Registries.Sources.Audit](../../../lib/ritmica/registries/sources.ex) | — |
| `booking_reservations` | [Scheduling.BookingReservations](../../../lib/ritmica/scheduling/booking_reservations.ex) | all, get_by, insert!, one, update |
| `booking_series_templates` | [Scheduling.BookingSeriesTemplate](../../../lib/ritmica/scheduling/booking_series_template.ex) | — |
| `campaigns` | [Registries.Growth.Campaign](../../../lib/ritmica/registries/growth_sources.ex) | — |
| `class_series` | [Scheduling.Series](../../../lib/ritmica/scheduling/series.ex) | — |
| `customer_segments` | [Registries.Growth.Segment](../../../lib/ritmica/registries/growth_sources.ex) | — |
| `customers` | [Scheduling.Directory.Customer](../../../lib/ritmica/scheduling/directory.ex) | — |
| `data_exchange_files` | [Registries.Sources.DataExchange](../../../lib/ritmica/registries/sources.ex) | — |
| `invitations` | [Registries.Invitation](../../../lib/ritmica/registries/growth_sources.ex) | — |
| `memberships` | [Scheduling.StaffSearch.Membership](../../../lib/ritmica/scheduling/staff_search.ex) | — |
| `notes` | [Notes.Note](../../../lib/ritmica/notes/note.ex) | — |
| `notification_deliveries` | [Registries.Sources.Delivery](../../../lib/ritmica/registries/sources.ex) | — |
| `notification_rules` | [Registries.Sources.Rule](../../../lib/ritmica/registries/sources.ex) | — |
| `performers` | [Scheduling.Directory.Performer](../../../lib/ritmica/scheduling/directory.ex) | — |
| `publication_versions` | [Waitlist.InvitationForm.Version](../../../lib/ritmica/waitlist/invitation_form.ex) | — |
| `publications` | [Waitlist.InvitationForm](../../../lib/ritmica/waitlist/invitation_form.ex) | exists? |
| `service_categories` | [Scheduling.Directory.Category](../../../lib/ritmica/scheduling/directory.ex) | — |
| `services` | [Scheduling.CustomerSchedule.Service](../../../lib/ritmica/scheduling/customer_schedule/service.ex) | — |
| `services` | [Scheduling.Directory.Service](../../../lib/ritmica/scheduling/directory.ex) | — |
| `shift_cancellation_items` | [Payments.ShiftItem](../../../lib/ritmica/payments/records.ex) | — |
| `shift_cancellations` | [Payments.ShiftCancellation](../../../lib/ritmica/payments/records.ex) | — |
| `wait_entries` | [Waitlist.Entry](../../../lib/ritmica/waitlist/entry.ex) | — |
| `wait_invitations` | [Waitlist.Invitation](../../../lib/ritmica/waitlist.ex) | — |
| `workplace_credentials` | [Scheduling.StaffSearch.Credential](../../../lib/ritmica/scheduling/staff_search.ex) | — |
