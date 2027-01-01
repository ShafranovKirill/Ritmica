# Relationship directory

```mermaid
flowchart LR
  node_account["account"] -->|"setup.account_companies"| node_company["company"]
  node_company["company"] -->|"setup.active_owners"| node_account["account"]
  node_account["account"] -->|"setup.counterparty_companies"| node_company["company"]
  node_company["company"] -->|"setup.created_location"| node_location["location"]
  node_account["account"] -->|"setup.member_locations"| node_location["location"]
  node_account["account"] -->|"setup.undo_location"| node_location["location"]
```

## `setup.account_companies` (v2)

`account` → `company` · `many_to_many` · [Definition](../../../lib/ritmica/setup/relations.ex)

Scope `company` · Policy `setup` · Lifecycle `current` · Sources `direct`

- `page` for `account_companies` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.sequence` for `account_companies` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `setup.active_owners` (v1)

`company` → `account` · `many_to_many` · [Definition](../../../lib/ritmica/setup/relations.ex)

Scope `company` · Policy `setup` · Lifecycle `current` · Sources `direct`

- `grouped` for `active_owners` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `setup.counterparty_companies` (v2)

`account` → `company` · `many_to_many` · [Definition](../../../lib/ritmica/setup/relations.ex)

Scope `company` · Policy `setup` · Lifecycle `current` · Sources `direct`

- `page` for `counterparty_companies` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.sequence` for `counterparty_companies` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `setup.created_location` (v2)

`company` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/setup/relations.ex)

Scope `company` · Policy `setup` · Lifecycle `current` · Sources `direct`

- `exists` for `created_location` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.exists` for `created_location` via `authorize_projection/2`, profile `owner`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `setup.member_locations` (v2)

`account` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/setup/relations.ex)

Scope `company` · Policy `setup` · Lifecycle `current` · Sources `direct`

- `page` for `member_locations` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.sequence` for `member_locations` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `setup.undo_location` (v2)

`account` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/setup/relations.ex)

Scope `company` · Policy `setup` · Lifecycle `current` · Sources `direct`

- `exists` for `undo_location` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.exists` for `undo_location` via `authorize_projection/2`, profile `owner`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
