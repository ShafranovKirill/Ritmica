# Relationship directory

```mermaid
flowchart LR
  node_booking["booking"] -->|"visits.booking_customers"| node_customer["customer"]
  node_booking["booking"] -->|"visits.booking_events"| node_event["event"]
  node_booking["booking"] -->|"visits.booking_notes"| node_note["note"]
  node_booking["booking"] -->|"visits.booking_services"| node_service["service"]
  node_booking["booking"] -->|"visits.booking_sessions"| node_session["session"]
  node_booking["booking"] -->|"visits.booking_spaces"| node_space["space"]
  node_booking["booking"] -->|"visits.booking_staff"| node_performer["performer"]
  node_account["account"] -->|"visits.calendar_bookings"| node_booking["booking"]
  node_account["account"] -->|"visits.calendar_classes"| node_session["session"]
  node_location["location"] -->|"visits.candidate_staff"| node_performer["performer"]
  node_service["service"] -->|"visits.candidates"| node_wait_entry["wait_entry"]
  node_certificate["certificate"] -->|"visits.certificate_notes"| node_note["note"]
  node_customer["customer"] -->|"visits.created_visits"| node_booking["booking"]
  node_customer["customer"] -->|"visits.customer_notes"| node_note["note"]
  node_service["service"] -->|"visits.day_staff"| node_performer["performer"]
  node_company["company"] -->|"visits.invitations"| node_wait_invitation["wait_invitation"]
  node_account["account"] -->|"visits.journal_bookings"| node_booking["booking"]
  node_location["location"] -->|"visits.journal_staff"| node_performer["performer"]
  node_location["location"] -->|"visits.location_notes"| node_note["note"]
  node_company["company"] -->|"visits.locked_classes"| node_session["session"]
  node_series["series"] -->|"visits.locked_sessions"| node_session["session"]
  node_pass["pass"] -->|"visits.pass_notes"| node_note["note"]
  node_performer["performer"] -->|"visits.performer_notes"| node_note["note"]
  node_location["location"] -->|"visits.public_sessions"| node_session["session"]
  node_form["form"] -->|"visits.quoted_version"| node_publication_version["publication_version"]
  node_account["account"] -->|"visits.replayed_visits"| node_booking["booking"]
  node_location["location"] -->|"visits.reservations"| node_reservation["reservation"]
  node_series["series"] -->|"visits.series_notes"| node_note["note"]
  node_series["series"] -->|"visits.series_sessions"| node_session["session"]
  node_service["service"] -->|"visits.service_notes"| node_note["note"]
  node_session["session"] -->|"visits.session_notes"| node_note["note"]
  node_session["session"] -->|"visits.session_participants"| node_booking["booking"]
  node_performer["performer"] -->|"visits.shift_sessions"| node_session["session"]
  node_performer["performer"] -->|"visits.shift_visits"| node_booking["booking"]
  node_location["location"] -->|"visits.waiting"| node_wait_entry["wait_entry"]
```

## `visits.booking_customers` (v1)

`booking` → `customer` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `grouped` for `booking_customers` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.booking_events` (v1)

`booking` → `event` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `booking_events` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.booking_notes` (v1)

`booking` → `note` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `booking_notes` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.booking_services` (v1)

`booking` → `service` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `grouped` for `booking_services` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.booking_sessions` (v1)

`booking` → `session` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `grouped` for `booking_sessions` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.booking_spaces` (v1)

`booking` → `space` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `grouped` for `booking_spaces` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.booking_staff` (v1)

`booking` → `performer` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `grouped` for `booking_staff` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.calendar_bookings` (v1)

`account` → `booking` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `calendar_bookings` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.calendar_classes` (v1)

`account` → `session` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `calendar_classes` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.candidate_staff` (v1)

`location` → `performer` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `grouped` for `candidate_staff` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.candidates` (v1)

`service` → `wait_entry` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `candidates` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.certificate_notes` (v1)

`certificate` → `note` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `certificate_notes` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.created_visits` (v1)

`customer` → `booking` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `created_visits` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.customer_notes` (v1)

`customer` → `note` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `customer_notes` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.day_staff` (v1)

`service` → `performer` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `day_staff` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.invitations` (v1)

`company` → `wait_invitation` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `invitations` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.journal_bookings` (v1)

`account` → `booking` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `journal_bookings` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.journal_staff` (v1)

`location` → `performer` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `journal_staff` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.location_notes` (v1)

`location` → `note` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `location_notes` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.locked_classes` (v1)

`company` → `session` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `grouped` for `locked_classes` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.locked_sessions` (v1)

`series` → `session` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `grouped` for `locked_sessions` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.pass_notes` (v1)

`pass` → `note` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `pass_notes` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.performer_notes` (v1)

`performer` → `note` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `performer_notes` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.public_sessions` (v1)

`location` → `session` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `public_sessions` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.quoted_version` (v1)

`form` → `publication_version` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `quoted_version` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.replayed_visits` (v1)

`account` → `booking` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `replayed_visits` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.reservations` (v1)

`location` → `reservation` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `reservations` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.series_notes` (v1)

`series` → `note` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `series_notes` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.series_sessions` (v1)

`series` → `session` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `series_sessions` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.service_notes` (v1)

`service` → `note` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `service_notes` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.session_notes` (v1)

`session` → `note` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `session_notes` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.session_participants` (v1)

`session` → `booking` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `grouped` for `session_participants` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.shift_sessions` (v1)

`performer` → `session` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `grouped` for `shift_sessions` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.shift_visits` (v1)

`performer` → `booking` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `grouped` for `shift_visits` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visits.waiting` (v1)

`location` → `wait_entry` · `many_to_many` · [Definition](../../../lib/ritmica/visits/relations.ex)

Scope `company` · Policy `visits` · Lifecycle `current` · Sources `direct`

- `page` for `waiting` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

