# Relationship directory

```mermaid
flowchart LR
  node_account["account"] -->|"organizations.operator_companies"| node_company["company"]
  node_account["account"] -->|"organizations.operator_company"| node_company["company"]
  node_company["company"] -->|"organizations.operator_locations"| node_location["location"]
```

## `organizations.operator_companies` (v2)

`account` → `company` · `many_to_many` · [Definition](../../../lib/ritmica/organizations/relations.ex)

Scope `company` · Policy `organizations` · Lifecycle `current` · Sources `direct`

- `page` for `operator_companies` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.sequence` for `operator_companies` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `organizations.operator_company` (v2)

`account` → `company` · `many_to_many` · [Definition](../../../lib/ritmica/organizations/relations.ex)

Scope `company` · Policy `organizations` · Lifecycle `current` · Sources `direct`

- `exists` for `operator_company` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.exists` for `operator_company` via `authorize_projection/2`, profile `owner`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `organizations.operator_locations` (v2)

`company` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/organizations/relations.ex)

Scope `company` · Policy `organizations` · Lifecycle `current` · Sources `direct`

- `page` for `operator_locations` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.sequence` for `operator_locations` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
