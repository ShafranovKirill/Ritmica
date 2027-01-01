# Relationship directory

```mermaid
flowchart LR
  node_category["category"] -->|"customers.category_customers"| node_customer["customer"]
  node_location["location"] -->|"customers.contact_candidates"| node_customer["customer"]
  node_customer["customer"] -->|"customers.customer_category"| node_category["category"]
  node_customer["customer"] -->|"customers.customer_consents"| node_consent["consent"]
  node_location["location"] -->|"customers.local_card"| node_customer["customer"]
  node_account["account"] -->|"customers.own_card"| node_customer["customer"]
  node_customer["customer"] -->|"customers.person_match"| node_customer["customer"]
  node_account["account"] -->|"customers.phone_matches"| node_customer["customer"]
  node_customer["customer"] -->|"customers.price_rules"| node_discount["discount"]
  node_account["account"] -->|"customers.visible_customers"| node_customer["customer"]
```

## `customers.category_customers` (v2)

`category` → `customer` · `many_to_many` · [Definition](../../../lib/ritmica/customers/relations.ex)

Scope `company` · Policy `customers` · Lifecycle `current` · Sources `direct`

- `page` for `category_customers` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.sequence` for `category_customers` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `customers.contact_candidates` (v2)

`location` → `customer` · `many_to_many` · [Definition](../../../lib/ritmica/customers/relations.ex)

Scope `company` · Policy `customers` · Lifecycle `current` · Sources `direct`

- `page` for `contact_candidates` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.sequence` for `contact_candidates` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `customers.customer_category` (v2)

`customer` → `category` · `many_to_many` · [Definition](../../../lib/ritmica/customers/relations.ex)

Scope `company` · Policy `customers` · Lifecycle `current` · Sources `direct`

- `page` for `customer_category` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.sequence` for `customer_category` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `customers.customer_consents` (v2)

`customer` → `consent` · `many_to_many` · [Definition](../../../lib/ritmica/customers/relations.ex)

Scope `company` · Policy `customers` · Lifecycle `current` · Sources `direct`

- `page` for `customer_consents` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.sequence` for `customer_consents` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `customers.local_card` (v2)

`location` → `customer` · `many_to_many` · [Definition](../../../lib/ritmica/customers/relations.ex)

Scope `company` · Policy `customers` · Lifecycle `current` · Sources `direct`

- `page` for `local_card` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.sequence` for `local_card` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `customers.own_card` (v2)

`account` → `customer` · `many_to_many` · [Definition](../../../lib/ritmica/customers/relations.ex)

Scope `company` · Policy `customers` · Lifecycle `current` · Sources `direct`

- `page` for `own_card` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.sequence` for `own_card` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `customers.person_match` (v2)

`customer` → `customer` · `many_to_many` · [Definition](../../../lib/ritmica/customers/relations.ex)

Scope `company` · Policy `customers` · Lifecycle `current` · Sources `direct`

- `exists` for `person_match` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.exists` for `person_match` via `authorize_projection/2`, profile `owner`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `customers.phone_matches` (v2)

`account` → `customer` · `many_to_many` · [Definition](../../../lib/ritmica/customers/relations.ex)

Scope `company` · Policy `customers` · Lifecycle `current` · Sources `direct`

- `page` for `phone_matches` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.sequence` for `phone_matches` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `customers.price_rules` (v2)

`customer` → `discount` · `many_to_many` · [Definition](../../../lib/ritmica/customers/relations.ex)

Scope `company` · Policy `customers` · Lifecycle `current` · Sources `direct`

- `page` for `price_rules` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.sequence` for `price_rules` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)

## `customers.visible_customers` (v2)

`account` → `customer` · `many_to_many` · [Definition](../../../lib/ritmica/customers/relations.ex)

Scope `company` · Policy `customers` · Lifecycle `current` · Sources `direct`

- `page` for `visible_customers` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
- `preloaded.sequence` for `visible_customers` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/foundation/people_relations_test.exs)
