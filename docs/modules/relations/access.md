# Relationship directory

```mermaid
flowchart LR
  node_account["account"] -->|"access.account_company"| node_company["company"]
  node_account["account"] -->|"access.account_location"| node_location["location"]
  node_account["account"] -->|"access.allowed_locations"| node_location["location"]
```

## `access.account_company` (v2)

`account` → `company` · `many_to_many` · [Definition](../../../lib/ritmica/access/relations.ex)

Scope `company` · Policy `access` · Lifecycle `current` · Sources `direct`

- `exists` for `account_company` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.exists` for `account_company` via `authorize_projection/2`, profile `owner`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `access.account_location` (v2)

`account` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/access/relations.ex)

Scope `company` · Policy `access` · Lifecycle `current` · Sources `direct`

- `exists` for `account_location` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.exists` for `account_location` via `authorize_projection/2`, profile `owner`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `access.allowed_locations` (v1)

`account` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/access/relations.ex)

Scope `company` · Policy `access` · Lifecycle `current` · Sources `direct`

- `grouped` for `allowed_locations` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
