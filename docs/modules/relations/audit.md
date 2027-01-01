# Relationship directory

```mermaid
flowchart LR
  node_company["company"] -->|"audit.audit_events"| node_audit_event["audit_event"]
  node_company["company"] -->|"audit.organization_events"| node_audit_event["audit_event"]
  node_company["company"] -->|"audit.visit_events"| node_event["event"]
```

## `audit.audit_events` (v2)

`company` → `audit_event` · `many_to_many` · [Definition](../../../lib/ritmica/audit/relations.ex)

Scope `company` · Policy `audit` · Lifecycle `history` · Sources `direct`

- `page` for `audit_events` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
- `preloaded.sequence` for `audit_events` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `audit.organization_events` (v1)

`company` → `audit_event` · `many_to_many` · [Definition](../../../lib/ritmica/audit/relations.ex)

Scope `company` · Policy `audit` · Lifecycle `history` · Sources `direct`

- `grouped` for `organization_events` via `load_set/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `audit.visit_events` (v2)

`company` → `event` · `many_to_many` · [Definition](../../../lib/ritmica/audit/relations.ex)

Scope `company` · Policy `audit` · Lifecycle `history` · Sources `direct`

- `page` for `visit_events` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
- `preloaded.sequence` for `visit_events` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
