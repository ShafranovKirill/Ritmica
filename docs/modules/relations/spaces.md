# Relationship directory

```mermaid
flowchart LR
  node_service["service"] -->|"spaces.compatible_spaces"| node_space["space"]
  node_space["space"] -->|"spaces.explicit_services"| node_service["service"]
  node_location["location"] -->|"spaces.location_spaces"| node_space["space"]
  node_space["space"] -->|"spaces.network_explicit_services"| node_service["service"]
  node_location["location"] -->|"spaces.network_spaces"| node_space["space"]
```

## `spaces.compatible_spaces` (v1)

`service` → `space` · `many_to_many` · [Definition](../../../lib/ritmica/spaces/relations.ex)

Scope `location` · Policy `edit_branch` · Lifecycle `active` · Sources `direct, rule`

- `batch` for `service_editor` via `read/2`, profile `screen`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)
- `page` for `service_editor` via `read/2`, profile `screen`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `spaces.explicit_services` (v2)

`space` → `service` · `many_to_many` · [Definition](../../../lib/ritmica/spaces/relations.ex)

Scope `location` · Policy `edit_branch` · Lifecycle `active` · Sources `direct`

- `batch` for `service_editor` via `read/2`, profile `screen`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)
- `page` for `service_editor` via `read/2`, profile `screen`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)
- `preloaded.sequence` for `service_editor` via `authorize_projection/2`, profile `sequence`, archive policy `active`, at most 0 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `spaces.location_spaces` (v1)

`location` → `space` · `many_to_many` · [Definition](../../../lib/ritmica/spaces/relations.ex)

Scope `location` · Policy `edit_branch` · Lifecycle `active` · Sources `direct`

- `batch` for `service_editor` via `read/2`, profile `screen`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)
- `page` for `service_editor` via `read/2`, profile `screen`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `spaces.network_explicit_services` (v2)

`space` → `service` · `many_to_many` · [Definition](../../../lib/ritmica/spaces/relations.ex)

Scope `network` · Policy `network_catalog` · Lifecycle `active` · Sources `direct`

- `batch` for `service_editor` via `read/2`, profile `screen`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)
- `page` for `service_editor` via `read/2`, profile `screen`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)
- `preloaded.sequence` for `service_editor` via `authorize_projection/2`, profile `sequence`, archive policy `active`, at most 0 source calls. [Denial test](../../../test/catalog/relations_test.exs)

## `spaces.network_spaces` (v1)

`location` → `space` · `many_to_many` · [Definition](../../../lib/ritmica/spaces/relations.ex)

Scope `network` · Policy `network_catalog` · Lifecycle `active` · Sources `direct`

- `batch` for `service_editor` via `read/2`, profile `screen`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)
- `page` for `service_editor` via `read/2`, profile `screen`, archive policy `active`, at most 1 source calls. [Denial test](../../../test/catalog/relations_test.exs)
