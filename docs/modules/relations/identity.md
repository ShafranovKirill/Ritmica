# Relationship directory

```mermaid
flowchart LR
  node_account["account"] -->|"identity.account_customer"| node_customer["customer"]
  node_account["account"] -->|"identity.active_member"| node_company["company"]
  node_company["company"] -->|"identity.affected_accounts"| node_account["account"]
  node_company["company"] -->|"identity.company_memberships"| node_membership["membership"]
  node_invitation["invitation"] -->|"identity.invite_grants"| node_location["location"]
  node_membership["membership"] -->|"identity.member_grants"| node_location["location"]
  node_account["account"] -->|"identity.owned_companies"| node_company["company"]
  node_company["company"] -->|"identity.requested_locations"| node_location["location"]
  node_company["company"] -->|"identity.team_invitations"| node_invitation["invitation"]
  node_company["company"] -->|"identity.team_members"| node_membership["membership"]
```

## `identity.account_customer` (v1)

`account` → `customer` · `many_to_many` · [Definition](../../../lib/ritmica/identity/relations.ex)

Scope `company` · Policy `identity` · Lifecycle `current` · Sources `direct`

- `page` for `account_customer` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `identity.active_member` (v1)

`account` → `company` · `many_to_many` · [Definition](../../../lib/ritmica/identity/relations.ex)

Scope `company` · Policy `identity` · Lifecycle `current` · Sources `direct`

- `exists` for `active_member` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `identity.affected_accounts` (v1)

`company` → `account` · `many_to_many` · [Definition](../../../lib/ritmica/identity/relations.ex)

Scope `company` · Policy `identity` · Lifecycle `current` · Sources `direct`

- `grouped` for `affected_accounts` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `identity.company_memberships` (v1)

`company` → `membership` · `many_to_many` · [Definition](../../../lib/ritmica/identity/relations.ex)

Scope `company` · Policy `identity` · Lifecycle `current` · Sources `direct`

- `page` for `company_memberships` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `identity.invite_grants` (v1)

`invitation` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/identity/relations.ex)

Scope `company` · Policy `identity` · Lifecycle `current` · Sources `direct`

- `grouped` for `invite_grants` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `identity.member_grants` (v1)

`membership` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/identity/relations.ex)

Scope `company` · Policy `identity` · Lifecycle `current` · Sources `direct`

- `grouped` for `member_grants` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `identity.owned_companies` (v1)

`account` → `company` · `many_to_many` · [Definition](../../../lib/ritmica/identity/relations.ex)

Scope `company` · Policy `identity` · Lifecycle `current` · Sources `direct`

- `grouped` for `owned_companies` via `load_set/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `identity.requested_locations` (v1)

`company` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/identity/relations.ex)

Scope `company` · Policy `identity` · Lifecycle `current` · Sources `direct`

- `count` for `requested_locations` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `identity.team_invitations` (v1)

`company` → `invitation` · `many_to_many` · [Definition](../../../lib/ritmica/identity/relations.ex)

Scope `company` · Policy `identity` · Lifecycle `current` · Sources `direct`

- `page` for `team_invitations` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `identity.team_members` (v1)

`company` → `membership` · `many_to_many` · [Definition](../../../lib/ritmica/identity/relations.ex)

Scope `company` · Policy `identity` · Lifecycle `current` · Sources `direct`

- `page` for `team_members` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

