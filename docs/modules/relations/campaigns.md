# Relationship directory

```mermaid
flowchart LR
  node_campaign["campaign"] -->|"campaigns.attributed_visits"| node_booking["booking"]
  node_campaign["campaign"] -->|"campaigns.campaign_recipients"| node_recipient["recipient"]
  node_company["company"] -->|"campaigns.campaign_rules"| node_campaign["campaign"]
  node_company["company"] -->|"campaigns.campaigns"| node_campaign["campaign"]
  node_campaign["campaign"] -->|"campaigns.dispatch_customers"| node_customer["customer"]
  node_segment["segment"] -->|"campaigns.live_audience"| node_customer["customer"]
  node_company["company"] -->|"campaigns.locked_recipient"| node_recipient["recipient"]
  node_campaign["campaign"] -->|"campaigns.saved_audience"| node_customer["customer"]
```

## `campaigns.attributed_visits` (v2)

`campaign` → `booking` · `many_to_many` · [Definition](../../../lib/ritmica/campaigns/relations.ex)

Scope `company` · Policy `campaigns` · Lifecycle `history` · Sources `direct`

- `page` for `attributed_visits` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
- `preloaded.sequence` for `attributed_visits` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `campaigns.campaign_recipients` (v2)

`campaign` → `recipient` · `many_to_many` · [Definition](../../../lib/ritmica/campaigns/relations.ex)

Scope `company` · Policy `campaigns` · Lifecycle `history` · Sources `direct`

- `page` for `campaign_recipients` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
- `preloaded.sequence` for `campaign_recipients` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `campaigns.campaign_rules` (v2)

`company` → `campaign` · `many_to_many` · [Definition](../../../lib/ritmica/campaigns/relations.ex)

Scope `company` · Policy `campaigns` · Lifecycle `current` · Sources `direct`

- `page` for `campaign_rules` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
- `preloaded.sequence` for `campaign_rules` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `campaigns.campaigns` (v2)

`company` → `campaign` · `many_to_many` · [Definition](../../../lib/ritmica/campaigns/relations.ex)

Scope `company` · Policy `campaigns` · Lifecycle `current` · Sources `direct`

- `page` for `campaigns` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
- `preloaded.sequence` for `campaigns` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `campaigns.dispatch_customers` (v1)

`campaign` → `customer` · `many_to_many` · [Definition](../../../lib/ritmica/campaigns/relations.ex)

Scope `company` · Policy `campaigns` · Lifecycle `complete` · Sources `direct`

- `grouped` for `dispatch_customers` via `load_set/2`, profile `owner`, archive policy `complete`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `campaigns.live_audience` (v2)

`segment` → `customer` · `many_to_many` · [Definition](../../../lib/ritmica/campaigns/relations.ex)

Scope `company` · Policy `campaigns` · Lifecycle `current` · Sources `direct`

- `page` for `live_audience` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
- `preloaded.sequence` for `live_audience` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `campaigns.locked_recipient` (v2)

`company` → `recipient` · `many_to_many` · [Definition](../../../lib/ritmica/campaigns/relations.ex)

Scope `company` · Policy `campaigns` · Lifecycle `history` · Sources `direct`

- `page` for `locked_recipient` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
- `preloaded.sequence` for `locked_recipient` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `campaigns.saved_audience` (v2)

`campaign` → `customer` · `many_to_many` · [Definition](../../../lib/ritmica/campaigns/relations.ex)

Scope `company` · Policy `campaigns` · Lifecycle `history` · Sources `direct`

- `page` for `saved_audience` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
- `preloaded.sequence` for `saved_audience` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
