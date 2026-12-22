# Диаграммы Ritmica

[Как открыть полную карту и обновить схемы](README.md)

Основные таблицы каждого раздела. Метки линий показывают ограничения внешних ключей.
Миграция `20261220000100`, схема компании v25. Генератор — `scripts/db_diagram.sh`.

## Платформа

```mermaid
erDiagram

"platform.calendar_link_routes" }o--|| "platform.organization_routes" : "FOREIGN KEY (organization_id) REFERENCES platform.organization_routes(organization_id) ON DELETE CASCADE"
"platform.client_attempt_routes" }o--|| "platform.organization_routes" : "FOREIGN KEY (organization_id) REFERENCES platform.organization_routes(organization_id) ON DELETE CASCADE"
"platform.organization_branch_paths" }o--|| "platform.organization_routes" : "FOREIGN KEY (organization_id) REFERENCES platform.organization_routes(organization_id) ON DELETE CASCADE"
"platform.organization_routes" |o--|| "public.organizations" : "FOREIGN KEY (organization_id) REFERENCES organizations(id) ON DELETE CASCADE"
"platform.payment_routes" }o--|| "platform.organization_routes" : "FOREIGN KEY (organization_id) REFERENCES platform.organization_routes(organization_id) ON DELETE CASCADE"

"platform.calendar_link_routes" {
  bigint link_id
  bigint organization_id FK
  boolean qualify_uids
  bytea token_hash
}
"platform.client_attempt_routes" {
  bigint attempt_id
  timestamp_6__without_time_zone expires_at
  timestamp_6__without_time_zone inserted_at
  bytea launch_hash
  bigint organization_id FK
  bytea phone_hash
  varchar_255_ provider
  varchar_255_ state
}
"platform.organization_branch_paths" {
  bigint branch_id
  boolean currently_published
  timestamp_with_time_zone first_published_at
  bigint organization_id FK
  varchar_63_ path
}
"platform.organization_routes" {
  xid8 created_in
  boolean lock_placeholder
  timestamp_with_time_zone migration_checked_at
  bigint organization_id FK
  bigint primary_form_id
  bigint schema_version
  text source
}
"platform.payment_routes" {
  bigint attempt_id
  bigint organization_id FK
  uuid reference
  bigint store_id
}
"public.organizations" {
  boolean catalog_public
  bigint created_by_id FK
  bytea creation_fingerprint
  varchar_255_ creation_key
  varchar_255___ enabled_blocks
  bigint id FK
  timestamp_without_time_zone inserted_at
  text mode
  varchar_255_ name
  bigint primary_form_id FK
  timestamp_without_time_zone renewal_tracking_since
  varchar_63_ requested_site_slug
  jsonb role_policies
  varchar_255_ slug
  timestamp_without_time_zone updated_at
}
```

## Компании и пространства

```mermaid
erDiagram

"org_1.branch_space_closures" }o--|| "org_1.branch_spaces" : "FOREIGN KEY (space_id, organization_id, branch_id) REFERENCES org_1.branch_spaces(id, organization_id, branch_id) ON DELETE CASCADE"
"org_1.branch_space_services" }o--|| "org_1.branch_spaces" : "FOREIGN KEY (space_id, organization_id, branch_id) REFERENCES org_1.branch_spaces(id, organization_id, branch_id) ON DELETE CASCADE"
"org_1.branch_spaces" }o--|| "org_1.branches" : "FOREIGN KEY (branch_id, organization_id) REFERENCES org_1.branches(id, organization_id) ON DELETE CASCADE"
"org_1.branches" }o--|| "public.organizations" : "FOREIGN KEY (organization_id) REFERENCES organizations(id)"
"org_1.services" }o--o| "org_1.branches" : "FOREIGN KEY (owner_branch_id, organization_id) REFERENCES org_1.branches(id, organization_id)"
"org_1.services" }o--|| "public.organizations" : "FOREIGN KEY (organization_id) REFERENCES organizations(id)"

"org_1.branch_space_closures" {
  bigint branch_id FK
  timestamp_6__without_time_zone ends_at
  bigint id
  bigint organization_id FK
  varchar_500_ reason
  bigint space_id FK
  timestamp_6__without_time_zone starts_at
}
"org_1.branch_space_services" {
  bigint branch_id FK
  bigint organization_id FK
  bigint service_id FK
  bigint space_id FK
}
"org_1.branch_spaces" {
  text active_name_key
  timestamp_6__without_time_zone archived_at
  bigint branch_id FK
  integer capacity
  varchar_7_ color
  text description
  varchar_120_ draft_key
  varchar_6_ hours_mode
  bigint id
  timestamp_6__without_time_zone inserted_at
  varchar_9_ mode
  varchar_160_ name
  text name_key
  bigint organization_id FK
  jsonb__ photos
  integer position
  varchar_8_ service_mode
  timestamp_6__without_time_zone updated_at
  jsonb weekly_hours
}
"org_1.branches" {
  varchar_255_ address
  integer booking_horizon_days
  integer booking_notice_minutes
  integer booking_step_minutes
  boolean booking_visible
  integer cancellation_notice_minutes
  boolean default
  text description
  text directions
  bigint id
  timestamp_without_time_zone inserted_at
  text landmarks
  text logo_data
  text map_url
  jsonb media
  varchar_255_ name
  jsonb opening_hours
  bigint organization_id FK
  varchar_255_ phone
  bytea spaces_creation_fingerprint
  varchar_120_ spaces_creation_key
  varchar_255_ time_zone
  timestamp_without_time_zone updated_at
}
"org_1.services" {
  boolean active_pass_only
  boolean auto_redeem
  jsonb booking_policy
  integer buffer_after_minutes
  integer buffer_before_minutes
  integer capacity
  bigint category_id FK
  integer duration_minutes
  jsonb gallery
  bigint id
  timestamp_without_time_zone inserted_at
  varchar_255_ name
  bigint organization_id FK
  bigint owner_branch_id FK
  boolean pass_required
  text__ payment_modes
  text photo_data
  text preparation
  boolean prepayment_required
  bigint price_max_minor
  bigint price_min_minor
  text public_description
  text public_description_html
  varchar_160_ public_name
  varchar_160_ public_name_en
  varchar_160_ receipt_name
  varchar_4_ reminder_interval
  text schedule_color
  varchar_255_ service_type
  boolean trial_enabled
  bigint trial_price_minor
  boolean unified
  timestamp_without_time_zone updated_at
}
"public.organizations" {
  boolean catalog_public
  bigint created_by_id FK
  bytea creation_fingerprint
  varchar_255_ creation_key
  varchar_255___ enabled_blocks
  bigint id FK
  timestamp_without_time_zone inserted_at
  text mode
  varchar_255_ name
  bigint primary_form_id FK
  timestamp_without_time_zone renewal_tracking_since
  varchar_63_ requested_site_slug
  jsonb role_policies
  varchar_255_ slug
  timestamp_without_time_zone updated_at
}
```

## Пользователи и права

```mermaid
erDiagram

"org_1.branches" }o--|| "public.organizations" : "FOREIGN KEY (organization_id) REFERENCES organizations(id)"
"org_1.membership_branches" }o--|| "org_1.branches" : "FOREIGN KEY (branch_id, organization_id) REFERENCES org_1.branches(id, organization_id)"
"org_1.membership_branches" }o--|| "public.memberships" : "FOREIGN KEY (membership_id, organization_id) REFERENCES memberships(id, organization_id)"
"org_1.membership_branches" }o--|| "public.organizations" : "FOREIGN KEY (organization_id) REFERENCES organizations(id)"
"public.invitations" }o--|| "public.accounts" : "FOREIGN KEY (account_id) REFERENCES accounts(id)"
"public.invitations" }o--|| "public.accounts" : "FOREIGN KEY (invited_by_id) REFERENCES accounts(id)"
"public.invitations" }o--|| "public.organizations" : "FOREIGN KEY (organization_id) REFERENCES organizations(id)"
"public.memberships" }o--|| "public.accounts" : "FOREIGN KEY (account_id) REFERENCES accounts(id)"
"public.memberships" }o--|| "public.organizations" : "FOREIGN KEY (organization_id) REFERENCES organizations(id)"
"public.organizations" }o--|| "public.accounts" : "FOREIGN KEY (created_by_id) REFERENCES accounts(id)"

"org_1.branches" {
  varchar_255_ address
  integer booking_horizon_days
  integer booking_notice_minutes
  integer booking_step_minutes
  boolean booking_visible
  integer cancellation_notice_minutes
  boolean default
  text description
  text directions
  bigint id
  timestamp_without_time_zone inserted_at
  text landmarks
  text logo_data
  text map_url
  jsonb media
  varchar_255_ name
  jsonb opening_hours
  bigint organization_id FK
  varchar_255_ phone
  bytea spaces_creation_fingerprint
  varchar_120_ spaces_creation_key
  varchar_255_ time_zone
  timestamp_without_time_zone updated_at
}
"org_1.membership_branches" {
  bigint branch_id FK
  bigint membership_id FK
  bigint organization_id FK
}
"public.accounts" {
  bigint client_session_version
  bigint id
  timestamp_without_time_zone inserted_at
  varchar_255_ name
  boolean operator
  timestamp_without_time_zone updated_at
}
"public.invitations" {
  timestamp_without_time_zone accepted_at
  bigint account_id FK
  boolean all_branches
  varchar_255_ custom_role
  timestamp_without_time_zone expires_at
  bigint id
  timestamp_without_time_zone inserted_at
  bigint invited_by_id FK
  bigint organization_id FK
  bigint performer_id FK
  timestamp_without_time_zone revoked_at
  varchar_255_ role
  varchar_255_ role_profile
  bigint studio_performer_id
  bytea token_hash
  timestamp_without_time_zone updated_at
  boolean view_contacts
}
"public.memberships" {
  bigint account_id FK
  boolean all_branches
  boolean cancel_in_bulk
  varchar_255_ custom_role
  timestamp_without_time_zone dismissed_at
  bigint id
  timestamp_without_time_zone inserted_at
  boolean manage_notifications
  bigint organization_id FK
  boolean refund_payments
  timestamp_without_time_zone revoked_at
  varchar_255_ role
  varchar_255_ role_profile
  timestamp_without_time_zone updated_at
  boolean view_contacts
}
"public.organizations" {
  boolean catalog_public
  bigint created_by_id FK
  bytea creation_fingerprint
  varchar_255_ creation_key
  varchar_255___ enabled_blocks
  bigint id FK
  timestamp_without_time_zone inserted_at
  text mode
  varchar_255_ name
  bigint primary_form_id FK
  timestamp_without_time_zone renewal_tracking_since
  varchar_63_ requested_site_slug
  jsonb role_policies
  varchar_255_ slug
  timestamp_without_time_zone updated_at
}
```

## Каталог

```mermaid
erDiagram

"org_1.offerings" }o--|| "org_1.performer_branches" : "FOREIGN KEY (performer_id, organization_id, branch_id) REFERENCES org_1.performer_branches(performer_id, organization_id, branch_id)"
"org_1.offerings" }o--|| "org_1.services" : "FOREIGN KEY (service_id, organization_id) REFERENCES org_1.services(id, organization_id)"
"org_1.performer_branches" }o--|| "org_1.performers" : "FOREIGN KEY (performer_id, organization_id) REFERENCES org_1.performers(id, organization_id)"
"org_1.service_branches" }o--|| "org_1.services" : "FOREIGN KEY (service_id, organization_id) REFERENCES org_1.services(id, organization_id)"
"org_1.services" }o--o| "org_1.service_categories" : "FOREIGN KEY (category_id, organization_id) REFERENCES org_1.service_categories(id, organization_id)"

"org_1.offerings" {
  bigint branch_id FK
  varchar_255_ currency
  integer duration_minutes
  bigint id
  boolean inherits_price
  timestamp_without_time_zone inserted_at
  bigint organization_id FK
  bigint performer_id FK
  bigint price_minor
  boolean public
  bigint service_id FK
  timestamp_without_time_zone updated_at
}
"org_1.performer_branches" {
  boolean active
  bigint branch_id FK
  bigint organization_id FK
  bigint performer_id FK
}
"org_1.performers" {
  bigint account_id FK
  boolean archived
  boolean dismissed
  timestamp_without_time_zone dismissed_at
  bigint id
  timestamp_without_time_zone inserted_at
  varchar_255_ name
  bigint organization_id FK
  text photo_data
  varchar_255_ position
  text public_description
  text schedule_color
  varchar_255_ specialization
  text thumbnail_data
  timestamp_without_time_zone updated_at
}
"org_1.service_branches" {
  boolean active
  bigint branch_id FK
  bigint organization_id FK
  bigint service_id FK
  boolean visible
}
"org_1.service_categories" {
  bigint__ branch_ids
  text color
  text format
  bigint id
  timestamp_without_time_zone inserted_at
  text internal_description
  varchar_255_ name
  bigint organization_id FK
  bigint owner_branch_id FK
  integer position
  boolean unified
  timestamp_without_time_zone updated_at
}
"org_1.services" {
  boolean active_pass_only
  boolean auto_redeem
  jsonb booking_policy
  integer buffer_after_minutes
  integer buffer_before_minutes
  integer capacity
  bigint category_id FK
  integer duration_minutes
  jsonb gallery
  bigint id
  timestamp_without_time_zone inserted_at
  varchar_255_ name
  bigint organization_id FK
  bigint owner_branch_id FK
  boolean pass_required
  text__ payment_modes
  text photo_data
  text preparation
  boolean prepayment_required
  bigint price_max_minor
  bigint price_min_minor
  text public_description
  text public_description_html
  varchar_160_ public_name
  varchar_160_ public_name_en
  varchar_160_ receipt_name
  varchar_4_ reminder_interval
  text schedule_color
  varchar_255_ service_type
  boolean trial_enabled
  bigint trial_price_minor
  boolean unified
  timestamp_without_time_zone updated_at
}
```

## Расписание

```mermaid
erDiagram

"org_1.bookings" }o--o| "org_1.bookings" : "FOREIGN KEY (rescheduled_from_id, organization_id) REFERENCES org_1.bookings(id, organization_id)"
"org_1.bookings" }o--o| "org_1.branch_spaces" : "FOREIGN KEY (space_id, organization_id, branch_id) REFERENCES org_1.branch_spaces(id, organization_id, branch_id)"
"org_1.bookings" }o--o| "org_1.class_sessions" : "FOREIGN KEY (session_id, organization_id, branch_id, service_id) REFERENCES org_1.class_sessions(id, organization_id, branch_id, service_id)"
"org_1.bookings" }o--|| "org_1.customers" : "FOREIGN KEY (customer_id, organization_id) REFERENCES org_1.customers(id, organization_id)"
"org_1.bookings" }o--o| "org_1.performer_occupancies" : "FOREIGN KEY (occupancy_id, organization_id) REFERENCES org_1.performer_occupancies(id, organization_id)"
"org_1.class_sessions" }o--o| "org_1.branch_spaces" : "FOREIGN KEY (space_id, organization_id, branch_id) REFERENCES org_1.branch_spaces(id, organization_id, branch_id)"
"org_1.class_sessions" }o--|| "org_1.class_series" : "FOREIGN KEY (series_id, organization_id, branch_id, service_id) REFERENCES org_1.class_series(id, organization_id, branch_id, service_id)"
"org_1.class_sessions" }o--|| "org_1.performer_occupancies" : "FOREIGN KEY (occupancy_id, organization_id) REFERENCES org_1.performer_occupancies(id, organization_id)"
"org_1.customers" }o--|| "org_1.customers" : "FOREIGN KEY (organization_id, person_id) REFERENCES org_1.customers(organization_id, id)"

"org_1.bookings" {
  bigint actor_id FK
  varchar_255_ attendance
  bigint attendance_actor_id FK
  timestamp_without_time_zone attendance_changed_at
  bigint branch_id FK
  text comment
  varchar_255_ currency
  bigint customer_id FK
  jsonb editor_fields
  timestamp_without_time_zone ends_at
  bigint id
  timestamp_without_time_zone inserted_at
  bigint occupancy_id FK
  bigint organization_id FK
  boolean payment_hold
  bigint performer_id FK
  bigint price_minor
  bigint rescheduled_from_id FK
  bigint revision
  integer seats
  bigint service_id FK
  bigint session_id FK
  varchar_255_ source
  bigint space_id FK
  timestamp_without_time_zone starts_at
  varchar_255_ status
  jsonb terms
  timestamp_without_time_zone updated_at
}
"org_1.branch_spaces" {
  text active_name_key
  timestamp_6__without_time_zone archived_at
  bigint branch_id FK
  integer capacity
  varchar_7_ color
  text description
  varchar_120_ draft_key
  varchar_6_ hours_mode
  bigint id
  timestamp_6__without_time_zone inserted_at
  varchar_9_ mode
  varchar_160_ name
  text name_key
  bigint organization_id FK
  jsonb__ photos
  integer position
  varchar_8_ service_mode
  timestamp_6__without_time_zone updated_at
  jsonb weekly_hours
}
"org_1.class_series" {
  bigint branch_id FK
  text comment
  bigint id
  timestamp_without_time_zone inserted_at
  text kind
  varchar_255_ name
  bigint organization_id FK
  bigint service_id FK
  timestamp_without_time_zone updated_at
}
"org_1.class_sessions" {
  integer attendance_capacity
  timestamp_without_time_zone attendance_closed_at
  bigint branch_id FK
  integer buffer_after_minutes
  integer buffer_before_minutes
  timestamp_without_time_zone cancelled_at
  integer capacity
  timestamp_without_time_zone ends_at
  bigint id
  timestamp_without_time_zone inserted_at
  bigint occupancy_id FK
  bigint organization_id FK
  bigint performer_id FK
  varchar_255_ public_booking_mode
  bigint series_id FK
  bigint service_id FK
  bigint space_id FK
  timestamp_without_time_zone starts_at
  timestamp_without_time_zone updated_at
}
"org_1.customers" {
  bigint account_id FK
  bigint branch_id FK
  bigint category_id FK
  varchar_255_ contact_email
  bigint id
  timestamp_without_time_zone inserted_at
  varchar_255_ name
  bigint organization_id FK
  bigint performer_id FK
  bigint person_id FK
  varchar_255_ phone
  varchar_255_ phone_source
  varchar_255_ stage
  text__ tags
  timestamp_without_time_zone updated_at
}
"org_1.performer_occupancies" {
  boolean active
  bigint branch_id FK
  timestamp_without_time_zone ends_at
  bigint id
  bigint organization_id FK
  bigint performer_id FK
  timestamp_without_time_zone starts_at
}
```

## Клиенты и CRM

```mermaid
erDiagram

"org_1.customer_consents" }o--|| "org_1.customers" : "FOREIGN KEY (customer_id, organization_id) REFERENCES org_1.customers(id, organization_id)"
"org_1.customer_discounts" }o--|| "org_1.customers" : "FOREIGN KEY (customer_id, organization_id) REFERENCES org_1.customers(id, organization_id)"
"org_1.customers" }o--o| "org_1.customer_categories" : "FOREIGN KEY (category_id, organization_id) REFERENCES org_1.customer_categories(id, organization_id)"
"org_1.customers" }o--|| "org_1.customers" : "FOREIGN KEY (organization_id, person_id) REFERENCES org_1.customers(organization_id, id)"
"org_1.segment_members" }o--|| "org_1.customer_segments" : "FOREIGN KEY (organization_id, segment_id) REFERENCES org_1.customer_segments(organization_id, id) ON DELETE CASCADE"
"org_1.segment_members" }o--|| "org_1.customers" : "FOREIGN KEY (organization_id, customer_id) REFERENCES org_1.customers(organization_id, id) ON DELETE CASCADE"

"org_1.customer_categories" {
  text description
  bigint id
  varchar_255_ name
  bigint organization_id FK
}
"org_1.customer_consents" {
  bigint actor_id FK
  bigint customer_id FK
  boolean granted
  bigint id
  timestamp_without_time_zone inserted_at
  bigint organization_id FK
  varchar_255_ policy_version
  varchar_255_ purpose
}
"org_1.customer_discounts" {
  boolean combinable
  bigint customer_id FK
  bigint id
  varchar_255_ name
  bigint organization_id FK
  integer percent
  integer priority
  integer revision
  bigint service_id FK
}
"org_1.customer_segments" {
  timestamp_without_time_zone calculated_at
  jsonb criteria
  text description
  boolean enabled
  bigint id
  varchar_255_ name
  bigint organization_id FK
}
"org_1.customers" {
  bigint account_id FK
  bigint branch_id FK
  bigint category_id FK
  varchar_255_ contact_email
  bigint id
  timestamp_without_time_zone inserted_at
  varchar_255_ name
  bigint organization_id FK
  bigint performer_id FK
  bigint person_id FK
  varchar_255_ phone
  varchar_255_ phone_source
  varchar_255_ stage
  text__ tags
  timestamp_without_time_zone updated_at
}
"org_1.segment_members" {
  bigint customer_id FK
  bigint organization_id FK
  bigint segment_id FK
}
```

## Финансы

```mermaid
erDiagram

"org_1.pass_entries" }o--|| "org_1.visit_passes" : "FOREIGN KEY (pass_id, organization_id) REFERENCES org_1.visit_passes(id, organization_id)"
"org_1.payment_attempts" }o--o| "org_1.payment_stores" : "FOREIGN KEY (store_id, organization_id) REFERENCES org_1.payment_stores(id, organization_id)"
"org_1.payment_receipts" }o--|| "org_1.payment_attempts" : "FOREIGN KEY (attempt_id, organization_id) REFERENCES org_1.payment_attempts(id, organization_id)"
"org_1.payment_receipts" }o--o| "org_1.payment_refunds" : "FOREIGN KEY (refund_id, organization_id) REFERENCES org_1.payment_refunds(id, organization_id)"
"org_1.payment_refunds" }o--|| "org_1.payment_attempts" : "FOREIGN KEY (attempt_id, organization_id) REFERENCES org_1.payment_attempts(id, organization_id)"
"org_1.visit_passes" }o--o| "org_1.benefit_types" : "FOREIGN KEY (organization_id, benefit_type_id, benefit_kind) REFERENCES org_1.benefit_types(organization_id, id, kind)"
"org_1.visit_passes" }o--o| "org_1.payment_attempts" : "FOREIGN KEY (attempt_id, organization_id) REFERENCES org_1.payment_attempts(id, organization_id)"
"org_1.visit_passes" }o--o| "org_1.visit_passes" : "FOREIGN KEY (renewed_from_id, organization_id) REFERENCES org_1.visit_passes(id, organization_id)"

"org_1.benefit_types" {
  bigint__ branch_ids
  text currency
  bigint__ disabled_branch_ids
  bigint id
  timestamp_without_time_zone inserted_at
  text kind
  text name
  bigint nominal_minor
  bigint organization_id FK
  bigint owner_branch_id FK
  bigint price_minor
  jsonb terms
  timestamp_without_time_zone updated_at
}
"org_1.pass_entries" {
  bigint actor_id FK
  bigint booking_id FK
  bigint delta
  bigint id
  timestamp_without_time_zone inserted_at
  varchar_255_ operation
  bigint organization_id FK
  bigint pass_id FK
  timestamp_without_time_zone updated_at
}
"org_1.payment_attempts" {
  bigint actor_id FK
  bigint amount_minor
  text checkout_url
  varchar_255_ currency
  bigint customer_id FK
  timestamp_without_time_zone dispatched_at
  timestamp_without_time_zone expires_at
  varchar_255_ external_id
  bigint id
  timestamp_without_time_zone inserted_at
  varchar_255_ kind
  bigint organization_id FK
  jsonb package_terms
  uuid reference
  timestamp_without_time_zone release_at
  timestamp_without_time_zone released_at
  varchar_255_ return_url
  varchar_255_ status
  bigint store_id FK
  timestamp_without_time_zone updated_at
}
"org_1.payment_receipts" {
  bigint amount_minor
  bigint attempt_id FK
  timestamp_without_time_zone dispatched_at
  varchar_255_ external_id
  bigint id
  timestamp_without_time_zone inserted_at
  varchar_255_ kind
  bigint organization_id FK
  jsonb payload
  uuid reference
  bigint refund_id FK
  bigint share_id FK
  varchar_255_ status
  timestamp_without_time_zone updated_at
}
"org_1.payment_refunds" {
  bigint actor_id FK
  bigint amount_minor
  bigint attempt_id FK
  timestamp_without_time_zone dispatched_at
  varchar_255_ external_id
  bigint id
  timestamp_without_time_zone inserted_at
  varchar_255_ operation
  bigint organization_id FK
  varchar_255_ reason
  uuid reference
  bigint share_id FK
  varchar_255_ status
  timestamp_without_time_zone updated_at
}
"org_1.payment_stores" {
  varchar_255_ account_ref
  boolean active
  bytea encrypted_key
  bigint id
  timestamp_without_time_zone inserted_at
  varchar_255_ mode
  bigint organization_id FK
  varchar_255_ provider
  jsonb receipt_settings
  text secret_ref
  timestamp_without_time_zone updated_at
  uuid webhook_token
}
"org_1.visit_passes" {
  bigint actor_id FK
  bigint attempt_id FK
  bigint available
  varchar benefit_kind FK
  bigint benefit_type_id FK
  bigint__ branch_ids
  bigint customer_id FK
  timestamp_without_time_zone expires_at
  bigint id
  timestamp_without_time_zone inserted_at
  boolean late_restore
  boolean no_show_restore
  bigint organization_id FK
  bigint renewed_from_id FK
  bigint service_id FK
  bigint total
  timestamp_without_time_zone updated_at
}
```

## Публичная запись

```mermaid
erDiagram

"org_1.booking_funnel_events" }o--|| "org_1.publication_versions" : "FOREIGN KEY (version_id) REFERENCES org_1.publication_versions(id) ON DELETE CASCADE"
"org_1.booking_funnel_events" }o--|| "org_1.publications" : "FOREIGN KEY (form_id) REFERENCES org_1.publications(id) ON DELETE CASCADE"
"org_1.booking_media" }o--|| "org_1.publications" : "FOREIGN KEY (form_id) REFERENCES org_1.publications(id) ON DELETE CASCADE"
"org_1.publication_versions" }o--|| "org_1.publications" : "FOREIGN KEY (form_id, organization_id) REFERENCES org_1.publications(id, organization_id)"
"org_1.publications" }o--o| "org_1.publication_versions" : "FOREIGN KEY (organization_id, id, version_id) REFERENCES org_1.publication_versions(organization_id, form_id, id)"
"org_1.publications" }o--o| "org_1.publication_versions" : "FOREIGN KEY (version_id, organization_id) REFERENCES org_1.publication_versions(id, organization_id)"

"org_1.booking_funnel_events" {
  bigint form_id FK
  timestamp_without_time_zone inserted_at
  uuid journey
  varchar_255_ link_key
  varchar_255_ source
  varchar_255_ step
  bigint version_id FK
}
"org_1.booking_media" {
  timestamp_without_time_zone attached_at
  bytea band
  bigint form_id FK
  uuid id
  timestamp_without_time_zone inserted_at
  varchar_255_ kind
  bytea large
  bytea medium
  bytea original
  bytea small
}
"org_1.branches" {
  varchar_255_ address
  integer booking_horizon_days
  integer booking_notice_minutes
  integer booking_step_minutes
  boolean booking_visible
  integer cancellation_notice_minutes
  boolean default
  text description
  text directions
  bigint id
  timestamp_without_time_zone inserted_at
  text landmarks
  text logo_data
  text map_url
  jsonb media
  varchar_255_ name
  jsonb opening_hours
  bigint organization_id FK
  varchar_255_ phone
  bytea spaces_creation_fingerprint
  varchar_120_ spaces_creation_key
  varchar_255_ time_zone
  timestamp_without_time_zone updated_at
}
"org_1.publication_versions" {
  jsonb content
  bigint draft_revision
  bigint form_id FK
  bigint id
  timestamp_without_time_zone inserted_at
  bigint number
  bigint organization_id FK
  bigint release_actor_id FK
  varchar_255_ release_key
  text release_url
  integer schema_version
}
"org_1.publications" {
  timestamp_6__without_time_zone archived_at
  jsonb draft
  timestamp_without_time_zone draft_at
  bigint draft_by FK
  bigint id FK
  boolean legacy
  varchar_120_ name
  bigint organization_id FK
  timestamp_without_time_zone ready_at
  bigint ready_by FK
  text ready_reason
  bigint ready_revision
  varchar_255_ ready_source
  bigint revision
  integer schema_version
  varchar_63_ slug
  bigint version_id FK
}
```
