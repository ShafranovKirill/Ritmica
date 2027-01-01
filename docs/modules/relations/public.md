# Relationship directory

```mermaid
flowchart LR
  node_calendar_link["calendar_link"] -->|"public.calendar_owner"| node_account["account"]
  node_customer["customer"] -->|"public.client_visits"| node_booking["booking"]
  node_service["service"] -->|"public.preview_staff"| node_performer["performer"]
  node_service["service"] -->|"public.published_staff"| node_performer["performer"]
```

## `public.calendar_owner` (v2)

`calendar_link` → `account` · `many_to_many` · [Definition](../../../lib/ritmica/public/relations.ex)

Scope `company` · Policy `public` · Lifecycle `current` · Sources `direct`

- `page` for `calendar_owner` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `calendar_owner` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `public.client_visits` (v2)

`customer` → `booking` · `many_to_many` · [Definition](../../../lib/ritmica/public/relations.ex)

Scope `company` · Policy `public` · Lifecycle `current` · Sources `direct`

- `page` for `client_visits` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `client_visits` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `public.preview_staff` (v2)

`service` → `performer` · `many_to_many` · [Definition](../../../lib/ritmica/public/relations.ex)

Scope `company` · Policy `public` · Lifecycle `current` · Sources `direct`

- `page` for `preview_staff` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `preview_staff` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `public.published_staff` (v2)

`service` → `performer` · `many_to_many` · [Definition](../../../lib/ritmica/public/relations.ex)

Scope `company` · Policy `public` · Lifecycle `current` · Sources `direct`

- `page` for `published_staff` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `published_staff` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
