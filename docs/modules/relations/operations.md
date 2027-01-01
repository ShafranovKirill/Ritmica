# Relationship directory

```mermaid
flowchart LR
  node_company["company"] -->|"operations.unsettled_payment"| node_attempt["attempt"]
```

## `operations.unsettled_payment` (v1)

`company` → `attempt` · `many_to_many` · [Definition](../../../lib/ritmica/operations/relations.ex)

Scope `company` · Policy `operations` · Lifecycle `current` · Sources `direct`

- `page` for `unsettled_payment` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

