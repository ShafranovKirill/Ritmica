# Relationship directory

```mermaid
flowchart LR
  node_attempt["attempt"] -->|"money.allocated_bookings"| node_booking["booking"]
  node_attempt["attempt"] -->|"money.attempt_shares"| node_share["share"]
  node_location["location"] -->|"money.cash_entries"| node_cash_entry["cash_entry"]
  node_booking["booking"] -->|"money.certificate_candidates"| node_certificate["certificate"]
  node_booking["booking"] -->|"money.certificate_credits"| node_certificate["certificate"]
  node_certificate["certificate"] -->|"money.certificate_history"| node_certificate_entry["certificate_entry"]
  node_benefit_type["benefit_type"] -->|"money.dependent_services"| node_location["location"]
  node_location["location"] -->|"money.eligible_services"| node_service["service"]
  node_company["company"] -->|"money.managed_types"| node_benefit_type["benefit_type"]
  node_booking["booking"] -->|"money.pass_candidates"| node_pass["pass"]
  node_pass["pass"] -->|"money.pass_history"| node_pass_entry["pass_entry"]
  node_booking["booking"] -->|"money.pass_usage"| node_pass["pass"]
  node_company["company"] -->|"money.payment_policies"| node_policy["policy"]
  node_location["location"] -->|"money.payroll_statements"| node_statement["statement"]
  node_performer["performer"] -->|"money.performer_statements"| node_statement["statement"]
  node_attempt["attempt"] -->|"money.sale_receipts"| node_receipt["receipt"]
  node_company["company"] -->|"money.sale_types"| node_benefit_type["benefit_type"]
  node_share["share"] -->|"money.share_decisions"| node_decision["decision"]
  node_share["share"] -->|"money.share_receipts"| node_receipt["receipt"]
  node_share["share"] -->|"money.share_refunds"| node_refund["refund"]
  node_booking["booking"] -->|"money.visit_shares"| node_share["share"]
```

## `money.allocated_bookings` (v2)

`attempt` → `booking` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `history` · Sources `direct`

- `page` for `allocated_bookings` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `allocated_bookings` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.attempt_shares` (v2)

`attempt` → `share` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `history` · Sources `direct`

- `page` for `attempt_shares` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `attempt_shares` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.cash_entries` (v1)

`location` → `cash_entry` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `history` · Sources `direct`

- `grouped` for `cash_entries` via `load_set/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.certificate_candidates` (v2)

`booking` → `certificate` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `current` · Sources `direct`

- `page` for `certificate_candidates` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `certificate_candidates` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.certificate_credits` (v2)

`booking` → `certificate` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `history` · Sources `direct`

- `page` for `certificate_credits` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `certificate_credits` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.certificate_history` (v2)

`certificate` → `certificate_entry` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `history` · Sources `direct`

- `page` for `certificate_history` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `certificate_history` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.dependent_services` (v2)

`benefit_type` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `complete` · Sources `direct`

- `exists` for `dependent_services` via `read/2`, profile `owner`, archive policy `complete`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.exists` for `dependent_services` via `authorize_projection/2`, profile `owner`, archive policy `complete`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.eligible_services` (v2)

`location` → `service` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `current` · Sources `direct`

- `page` for `eligible_services` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `eligible_services` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.managed_types` (v2)

`company` → `benefit_type` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `current` · Sources `direct`

- `page` for `managed_types` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `managed_types` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.pass_candidates` (v2)

`booking` → `pass` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `current` · Sources `direct`

- `page` for `pass_candidates` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `pass_candidates` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.pass_history` (v2)

`pass` → `pass_entry` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `history` · Sources `direct`

- `page` for `pass_history` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `pass_history` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.pass_usage` (v2)

`booking` → `pass` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `history` · Sources `direct`

- `page` for `pass_usage` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `pass_usage` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.payment_policies` (v2)

`company` → `policy` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `current` · Sources `direct`

- `page` for `payment_policies` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `payment_policies` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.payroll_statements` (v2)

`location` → `statement` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `history` · Sources `direct`

- `page` for `payroll_statements` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `payroll_statements` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.performer_statements` (v1)

`performer` → `statement` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `history` · Sources `direct`

- `grouped` for `performer_statements` via `load_set/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.sale_receipts` (v2)

`attempt` → `receipt` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `history` · Sources `direct`

- `page` for `sale_receipts` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `sale_receipts` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.sale_types` (v2)

`company` → `benefit_type` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `current` · Sources `direct`

- `page` for `sale_types` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `sale_types` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.share_decisions` (v2)

`share` → `decision` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `history` · Sources `direct`

- `page` for `share_decisions` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `share_decisions` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.share_receipts` (v2)

`share` → `receipt` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `history` · Sources `direct`

- `page` for `share_receipts` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `share_receipts` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.share_refunds` (v2)

`share` → `refund` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `history` · Sources `direct`

- `page` for `share_refunds` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `share_refunds` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)

## `money.visit_shares` (v2)

`booking` → `share` · `many_to_many` · [Definition](../../../lib/ritmica/money/relations.ex)

Scope `company` · Policy `money` · Lifecycle `history` · Sources `direct`

- `page` for `visit_shares` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
- `preloaded.sequence` for `visit_shares` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/payments/money_relations_test.exs)
