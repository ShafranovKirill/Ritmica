# Relationship directory

```mermaid
flowchart LR
  node_company["company"] -->|"crm.company_segments"| node_segment["segment"]
  node_segment["segment"] -->|"crm.segment_customers"| node_customer["customer"]
  node_segment["segment"] -->|"crm.segment_customers_by_name"| node_customer["customer"]
  node_segment["segment"] -->|"crm.segment_customers_newest"| node_customer["customer"]
```

## `crm.company_segments` (v1)

`company` → `segment` · `one_to_many` · [Definition](../../../lib/ritmica/crm/relations.ex)

Scope `company` · Policy `crm` · Lifecycle `visible` · Sources `direct`

- `page` for `segment_directory` via `read/2`, profile `screen`, archive policy `visible`, at most 1 source calls. [Denial test](../../../test/growth/relations_test.exs)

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

