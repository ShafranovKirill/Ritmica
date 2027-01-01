# Relationship directory

```mermaid
flowchart LR
  node_category["category"] -->|"catalog.category_assignments"| node_service_assignment["service_assignment"]
  node_category["category"] -->|"catalog.category_locations"| node_location["location"]
  node_category["category"] -->|"catalog.category_services"| node_service["service"]
  node_service["service"] -->|"catalog.local_pass_dependency"| node_company["company"]
  node_service["service"] -->|"catalog.local_placements"| node_location["location"]
  node_service["service"] -->|"catalog.local_service_performers"| node_performer["performer"]
  node_location["location"] -->|"catalog.location_offerings"| node_offering["offering"]
  node_location["location"] -->|"catalog.location_performers"| node_performer["performer"]
  node_location["location"] -->|"catalog.location_services"| node_service["service"]
  node_company["company"] -->|"catalog.performer_assignments"| node_performer_assignment["performer_assignment"]
  node_performer["performer"] -->|"catalog.performer_locations"| node_location["location"]
  node_service["service"] -->|"catalog.selectable_pass_types"| node_benefit_type["benefit_type"]
  node_company["company"] -->|"catalog.service_assignments"| node_service_assignment["service_assignment"]
  node_service["service"] -->|"catalog.service_locations"| node_location["location"]
  node_service["service"] -->|"catalog.service_pass_types"| node_benefit_type["benefit_type"]
  node_service["service"] -->|"catalog.service_performers"| node_performer["performer"]
  node_service["service"] -->|"catalog.service_placements"| node_location["location"]
```

## `catalog.category_assignments` (v1)

`category` → `service_assignment` · `many_to_many` · [Definition](../../../lib/ritmica/catalog/relations.ex)

Scope `network` · Policy `network_catalog` · Lifecycle `active` · Sources `direct`

- `grouped` for `category_assignments` via `load_set/2`, profile `network`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `catalog.category_locations` (v1)

`category` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/catalog/relations.ex)

Scope `network` · Policy `network_catalog` · Lifecycle `active` · Sources `direct`

- `grouped` for `category_locations` via `load_set/2`, profile `network`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `catalog.category_services` (v1)

`category` → `service` · `many_to_many` · [Definition](../../../lib/ritmica/catalog/relations.ex)

Scope `network` · Policy `network_catalog` · Lifecycle `active` · Sources `direct`

- `count` for `category_services` via `read/2`, profile `network`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `catalog.local_pass_dependency` (v1)

`service` → `company` · `many_to_many` · [Definition](../../../lib/ritmica/catalog/relations.ex)

Scope `network` · Policy `network_catalog` · Lifecycle `complete` · Sources `direct`

- `exists` for `local_pass_dependency` via `read/2`, profile `network`, archive policy `complete`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `catalog.local_placements` (v1)

`service` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/catalog/relations.ex)

Scope `location` · Policy `catalog` · Lifecycle `active` · Sources `direct`

- `page` for `local_placements` via `read/2`, profile `screen`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `catalog.local_service_performers` (v1)

`service` → `performer` · `many_to_many` · [Definition](../../../lib/ritmica/catalog/relations.ex)

Scope `location` · Policy `catalog` · Lifecycle `active` · Sources `direct`

- `page` for `local_service_performers` via `read/2`, profile `screen`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `catalog.location_offerings` (v1)

`location` → `offering` · `many_to_many` · [Definition](../../../lib/ritmica/catalog/relations.ex)

Scope `location` · Policy `catalog` · Lifecycle `active` · Sources `direct`

- `page` for `location_offerings` via `read/2`, profile `screen`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `catalog.location_performers` (v1)

`location` → `performer` · `many_to_many` · [Definition](../../../lib/ritmica/catalog/relations.ex)

Scope `location` · Policy `catalog` · Lifecycle `staff` · Sources `direct`

- `page` for `location_performers` via `read/2`, profile `screen`, archive policy `staff`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `catalog.location_services` (v1)

`location` → `service` · `many_to_many` · [Definition](../../../lib/ritmica/catalog/relations.ex)

Scope `location` · Policy `branch_settings` · Lifecycle `active` · Sources `direct`

- `page` for `location_services` via `read/2`, profile `screen`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `catalog.performer_assignments` (v1)

`company` → `performer_assignment` · `many_to_many` · [Definition](../../../lib/ritmica/catalog/relations.ex)

Scope `network` · Policy `manage` · Lifecycle `active` · Sources `direct`

- `grouped` for `performer_assignments` via `load_set/2`, profile `network`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `catalog.performer_locations` (v1)

`performer` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/catalog/relations.ex)

Scope `network` · Policy `manage` · Lifecycle `active` · Sources `direct`

- `exists` for `performer_locations` via `read/2`, profile `network`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)
- `grouped` for `performer_locations` via `load_set/2`, profile `network`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `catalog.selectable_pass_types` (v1)

`service` → `benefit_type` · `many_to_many` · [Definition](../../../lib/ritmica/catalog/relations.ex)

Scope `network` · Policy `network_catalog` · Lifecycle `active` · Sources `direct`

- `grouped` for `selectable_pass_types` via `load_set/2`, profile `network`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `catalog.service_assignments` (v1)

`company` → `service_assignment` · `many_to_many` · [Definition](../../../lib/ritmica/catalog/relations.ex)

Scope `network` · Policy `network_catalog` · Lifecycle `active` · Sources `direct`

- `grouped` for `service_assignments` via `load_set/2`, profile `network`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `catalog.service_locations` (v1)

`service` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/catalog/relations.ex)

Scope `network` · Policy `network_catalog` · Lifecycle `active` · Sources `direct`

- `exists` for `service_locations` via `read/2`, profile `network`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)
- `grouped` for `service_locations` via `load_set/2`, profile `network`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `catalog.service_pass_types` (v1)

`service` → `benefit_type` · `many_to_many` · [Definition](../../../lib/ritmica/catalog/relations.ex)

Scope `network` · Policy `network_catalog` · Lifecycle `active` · Sources `direct`

- `grouped` for `service_pass_types` via `load_set/2`, profile `screen`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `catalog.service_performers` (v1)

`service` → `performer` · `many_to_many` · [Definition](../../../lib/ritmica/catalog/relations.ex)

Scope `network` · Policy `network_catalog` · Lifecycle `active` · Sources `direct`

- `page` for `service_performers` via `read/2`, profile `screen`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `catalog.service_placements` (v1)

`service` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/catalog/relations.ex)

Scope `network` · Policy `network_catalog` · Lifecycle `active` · Sources `direct`

- `page` for `service_placements` via `read/2`, profile `screen`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

