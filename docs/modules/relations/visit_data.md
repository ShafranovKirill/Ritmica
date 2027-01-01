# Relationship directory

```mermaid
flowchart LR
  node_booking["booking"] -->|"visit_data.benefit_locations"| node_location["location"]
  node_company["company"] -->|"visit_data.busy_performers"| node_performer["performer"]
  node_company["company"] -->|"visit_data.payment_visits"| node_booking["booking"]
  node_company["company"] -->|"visit_data.receipt_visits"| node_booking["booking"]
  node_performer["performer"] -->|"visit_data.reserved_time"| node_occupancy["occupancy"]
  node_performer["performer"] -->|"visit_data.schedule_rules"| node_rule["rule"]
  node_performer["performer"] -->|"visit_data.schedule_windows"| node_window["window"]
```

## `visit_data.benefit_locations` (v1)

`booking` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/visit_data/relations.ex)

Scope `company` · Policy `visit_data` · Lifecycle `current` · Sources `direct`

- `grouped` for `benefit_locations` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visit_data.busy_performers` (v2)

`company` → `performer` · `many_to_many` · [Definition](../../../lib/ritmica/visit_data/relations.ex)

Scope `company` · Policy `visit_data` · Lifecycle `current` · Sources `direct`

- `page` for `busy_performers` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `busy_performers` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visit_data.payment_visits` (v2)

`company` → `booking` · `many_to_many` · [Definition](../../../lib/ritmica/visit_data/relations.ex)

Scope `company` · Policy `visit_data` · Lifecycle `current` · Sources `direct`

- `page` for `payment_visits` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `payment_visits` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visit_data.receipt_visits` (v2)

`company` → `booking` · `many_to_many` · [Definition](../../../lib/ritmica/visit_data/relations.ex)

Scope `company` · Policy `visit_data` · Lifecycle `current` · Sources `direct`

- `page` for `receipt_visits` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `receipt_visits` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visit_data.reserved_time` (v2)

`performer` → `occupancy` · `many_to_many` · [Definition](../../../lib/ritmica/visit_data/relations.ex)

Scope `company` · Policy `visit_data` · Lifecycle `current` · Sources `direct`

- `page` for `reserved_time` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `reserved_time` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visit_data.schedule_rules` (v1)

`performer` → `rule` · `many_to_many` · [Definition](../../../lib/ritmica/visit_data/relations.ex)

Scope `company` · Policy `visit_data` · Lifecycle `current` · Sources `direct`

- `grouped` for `schedule_rules` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `visit_data.schedule_windows` (v1)

`performer` → `window` · `many_to_many` · [Definition](../../../lib/ritmica/visit_data/relations.ex)

Scope `company` · Policy `visit_data` · Lifecycle `current` · Sources `direct`

- `grouped` for `schedule_windows` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
