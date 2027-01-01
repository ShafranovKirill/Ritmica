# Relationship directory

```mermaid
flowchart LR
  node_company["company"] -->|"network.advertising"| node_connection["connection"]
  node_company["company"] -->|"network.audit"| node_audit_event["audit_event"]
  node_company["company"] -->|"network.campaigns"| node_campaign["campaign"]
  node_company["company"] -->|"network.certificates"| node_certificate["certificate"]
  node_company["company"] -->|"network.customer_history"| node_booking["booking"]
  node_company["company"] -->|"network.customers"| node_customer["customer"]
  node_company["company"] -->|"network.deliveries"| node_delivery["delivery"]
  node_company["company"] -->|"network.exchange"| node_exchange_file["exchange_file"]
  node_company["company"] -->|"network.invitations"| node_invitation["invitation"]
  node_company["company"] -->|"network.passes"| node_pass["pass"]
  node_company["company"] -->|"network.payments"| node_attempt["attempt"]
  node_company["company"] -->|"network.payroll"| node_statement["statement"]
  node_company["company"] -->|"network.receipts"| node_receipt["receipt"]
  node_company["company"] -->|"network.records"| node_booking["booking"]
  node_company["company"] -->|"network.segments"| node_segment["segment"]
  node_company["company"] -->|"network.waitlist"| node_wait_entry["wait_entry"]
```

## `network.advertising` (v1)

`company` → `connection` · `many_to_many` · [Definition](../../../lib/ritmica/network/relations.ex)

Scope `company` · Policy `network` · Lifecycle `current` · Sources `direct`

- `page` for `advertising` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `network.audit` (v1)

`company` → `audit_event` · `many_to_many` · [Definition](../../../lib/ritmica/network/relations.ex)

Scope `company` · Policy `network` · Lifecycle `current` · Sources `direct`

- `page` for `audit` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `network.campaigns` (v1)

`company` → `campaign` · `many_to_many` · [Definition](../../../lib/ritmica/network/relations.ex)

Scope `company` · Policy `network` · Lifecycle `current` · Sources `direct`

- `page` for `campaigns` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `network.certificates` (v1)

`company` → `certificate` · `many_to_many` · [Definition](../../../lib/ritmica/network/relations.ex)

Scope `company` · Policy `network` · Lifecycle `current` · Sources `direct`

- `page` for `certificates` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `network.customer_history` (v1)

`company` → `booking` · `many_to_many` · [Definition](../../../lib/ritmica/network/relations.ex)

Scope `company` · Policy `network` · Lifecycle `current` · Sources `direct`

- `page` for `customer_history` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `network.customers` (v1)

`company` → `customer` · `many_to_many` · [Definition](../../../lib/ritmica/network/relations.ex)

Scope `company` · Policy `network` · Lifecycle `current` · Sources `direct`

- `page` for `customers` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `network.deliveries` (v1)

`company` → `delivery` · `many_to_many` · [Definition](../../../lib/ritmica/network/relations.ex)

Scope `company` · Policy `network` · Lifecycle `current` · Sources `direct`

- `page` for `deliveries` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `network.exchange` (v1)

`company` → `exchange_file` · `many_to_many` · [Definition](../../../lib/ritmica/network/relations.ex)

Scope `company` · Policy `network` · Lifecycle `current` · Sources `direct`

- `page` for `exchange` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `network.invitations` (v1)

`company` → `invitation` · `many_to_many` · [Definition](../../../lib/ritmica/network/relations.ex)

Scope `company` · Policy `network` · Lifecycle `current` · Sources `direct`

- `page` for `invitations` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `network.passes` (v1)

`company` → `pass` · `many_to_many` · [Definition](../../../lib/ritmica/network/relations.ex)

Scope `company` · Policy `network` · Lifecycle `current` · Sources `direct`

- `page` for `passes` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `network.payments` (v1)

`company` → `attempt` · `many_to_many` · [Definition](../../../lib/ritmica/network/relations.ex)

Scope `company` · Policy `network` · Lifecycle `current` · Sources `direct`

- `page` for `payments` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `network.payroll` (v1)

`company` → `statement` · `many_to_many` · [Definition](../../../lib/ritmica/network/relations.ex)

Scope `company` · Policy `network` · Lifecycle `current` · Sources `direct`

- `page` for `payroll` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `network.receipts` (v1)

`company` → `receipt` · `many_to_many` · [Definition](../../../lib/ritmica/network/relations.ex)

Scope `company` · Policy `network` · Lifecycle `current` · Sources `direct`

- `page` for `receipts` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `network.records` (v1)

`company` → `booking` · `many_to_many` · [Definition](../../../lib/ritmica/network/relations.ex)

Scope `company` · Policy `network` · Lifecycle `current` · Sources `direct`

- `page` for `records` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `network.segments` (v1)

`company` → `segment` · `many_to_many` · [Definition](../../../lib/ritmica/network/relations.ex)

Scope `company` · Policy `network` · Lifecycle `current` · Sources `direct`

- `page` for `segments` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `network.waitlist` (v1)

`company` → `wait_entry` · `many_to_many` · [Definition](../../../lib/ritmica/network/relations.ex)

Scope `company` · Policy `network` · Lifecycle `current` · Sources `direct`

- `page` for `waitlist` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

