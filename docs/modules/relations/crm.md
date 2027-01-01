# Relationship directory

```mermaid
flowchart LR
  node_company["company"] -->|"crm.company_segments"| node_segment["segment"]
  node_customer["customer"] -->|"crm.customer_bonuses"| node_bonus_entry["bonus_entry"]
  node_company["company"] -->|"crm.discount_rules"| node_discount["discount"]
  node_segment["segment"] -->|"crm.segment_customers"| node_customer["customer"]
  node_segment["segment"] -->|"crm.segment_customers_by_name"| node_customer["customer"]
  node_segment["segment"] -->|"crm.segment_customers_newest"| node_customer["customer"]
  node_booking["booking"] -->|"crm.visit_bonus"| node_bonus_entry["bonus_entry"]
```

## `crm.company_segments` (v1)

`company` → `segment` · `one_to_many` · [Definition](../../../lib/ritmica/crm/relations.ex)

Scope `company` · Policy `crm` · Lifecycle `visible` · Sources `direct`

- `page` for `segment_directory` via `read/2`, profile `screen`, archive policy `visible`, at most 1 source calls. [Denial test](../../../test/growth/relations_test.exs)

## `crm.customer_bonuses` (v1)

`customer` → `bonus_entry` · `one_to_many` · [Definition](../../../lib/ritmica/crm/relations.ex)

Scope `company` · Policy `crm` · Lifecycle `visible` · Sources `direct`

- `page` for `customer_bonuses` via `read/2`, profile `screen`, archive policy `visible`, at most 1 source calls. [Denial test](../../../test/growth/relations_test.exs)

## `crm.discount_rules` (v1)

`company` → `discount` · `one_to_many` · [Definition](../../../lib/ritmica/crm/relations.ex)

Scope `company` · Policy `crm` · Lifecycle `visible` · Sources `direct`

- `page` for `discount_rules` via `read/2`, profile `screen`, archive policy `visible`, at most 1 source calls. [Denial test](../../../test/growth/relations_test.exs)

## `crm.segment_customers` (v1)

`segment` → `customer` · `many_to_many` · [Definition](../../../lib/ritmica/crm/relations.ex)

Scope `company` · Policy `crm` · Lifecycle `enabled` · Sources `rule, snapshot`

- `count` for `segment_members` via `read/2`, profile `screen`, archive policy `enabled`, at most 1 source calls. [Denial test](../../../test/growth/relations_test.exs)
- `page` for `segment_members` via `read/2`, profile `screen`, archive policy `enabled`, at most 1 source calls. [Denial test](../../../test/growth/relations_test.exs)

## `crm.segment_customers_by_name` (v1)

`segment` → `customer` · `many_to_many` · [Definition](../../../lib/ritmica/crm/relations.ex)

Scope `company` · Policy `crm` · Lifecycle `enabled` · Sources `rule, snapshot`

- `count` for `segment_members` via `read/2`, profile `screen`, archive policy `enabled`, at most 1 source calls. [Denial test](../../../test/growth/relations_test.exs)
- `page` for `segment_members` via `read/2`, profile `screen`, archive policy `enabled`, at most 1 source calls. [Denial test](../../../test/growth/relations_test.exs)

## `crm.segment_customers_newest` (v1)

`segment` → `customer` · `many_to_many` · [Definition](../../../lib/ritmica/crm/relations.ex)

Scope `company` · Policy `crm` · Lifecycle `enabled` · Sources `rule, snapshot`

- `count` for `segment_members` via `read/2`, profile `screen`, archive policy `enabled`, at most 1 source calls. [Denial test](../../../test/growth/relations_test.exs)
- `page` for `segment_members` via `read/2`, profile `screen`, archive policy `enabled`, at most 1 source calls. [Denial test](../../../test/growth/relations_test.exs)

## `crm.visit_bonus` (v1)

`booking` → `bonus_entry` · `one_to_many` · [Definition](../../../lib/ritmica/crm/relations.ex)

Scope `company` · Policy `crm` · Lifecycle `visible` · Sources `direct`

- `page` for `visit_bonus` via `read/2`, profile `screen`, archive policy `visible`, at most 1 source calls. [Denial test](../../../test/growth/relations_test.exs)

