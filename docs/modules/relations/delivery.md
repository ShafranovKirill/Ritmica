# Relationship directory

```mermaid
flowchart LR
  node_connection["connection"] -->|"delivery.connection_deliveries"| node_conversion_delivery["conversion_delivery"]
  node_connection["connection"] -->|"delivery.connection_imports"| node_cost_import["cost_import"]
  node_company["company"] -->|"delivery.connections"| node_connection["connection"]
  node_connection["connection"] -->|"delivery.conversion_events"| node_event["event"]
  node_company["company"] -->|"delivery.deliveries"| node_delivery["delivery"]
  node_delivery["delivery"] -->|"delivery.delivery_booking"| node_booking["booking"]
  node_delivery["delivery"] -->|"delivery.delivery_event"| node_event["event"]
  node_delivery["delivery"] -->|"delivery.delivery_rule"| node_notification_rule["notification_rule"]
  node_company["company"] -->|"delivery.email_recipient"| node_customer["customer"]
  node_company["company"] -->|"delivery.notification_rules"| node_notification_rule["notification_rule"]
  node_account["account"] -->|"delivery.operator_integrations"| node_integration["integration"]
```

## `delivery.connection_deliveries` (v1)

`connection` → `conversion_delivery` · `many_to_many` · [Definition](../../../lib/ritmica/delivery/relations.ex)

Scope `company` · Policy `delivery` · Lifecycle `history` · Sources `direct`

- `page` for `connection_deliveries` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `delivery.connection_imports` (v1)

`connection` → `cost_import` · `many_to_many` · [Definition](../../../lib/ritmica/delivery/relations.ex)

Scope `company` · Policy `delivery` · Lifecycle `history` · Sources `direct`

- `page` for `connection_imports` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `delivery.connections` (v1)

`company` → `connection` · `many_to_many` · [Definition](../../../lib/ritmica/delivery/relations.ex)

Scope `company` · Policy `delivery` · Lifecycle `current` · Sources `direct`

- `page` for `connections` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `delivery.conversion_events` (v1)

`connection` → `event` · `many_to_many` · [Definition](../../../lib/ritmica/delivery/relations.ex)

Scope `company` · Policy `delivery` · Lifecycle `history` · Sources `direct`

- `page` for `conversion_events` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `delivery.deliveries` (v1)

`company` → `delivery` · `many_to_many` · [Definition](../../../lib/ritmica/delivery/relations.ex)

Scope `company` · Policy `delivery` · Lifecycle `history` · Sources `direct`

- `page` for `deliveries` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `delivery.delivery_booking` (v1)

`delivery` → `booking` · `many_to_many` · [Definition](../../../lib/ritmica/delivery/relations.ex)

Scope `company` · Policy `delivery` · Lifecycle `current` · Sources `direct`

- `page` for `delivery_booking` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `delivery.delivery_event` (v1)

`delivery` → `event` · `many_to_many` · [Definition](../../../lib/ritmica/delivery/relations.ex)

Scope `company` · Policy `delivery` · Lifecycle `history` · Sources `direct`

- `page` for `delivery_event` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `delivery.delivery_rule` (v1)

`delivery` → `notification_rule` · `many_to_many` · [Definition](../../../lib/ritmica/delivery/relations.ex)

Scope `company` · Policy `delivery` · Lifecycle `current` · Sources `direct`

- `page` for `delivery_rule` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `delivery.email_recipient` (v1)

`company` → `customer` · `many_to_many` · [Definition](../../../lib/ritmica/delivery/relations.ex)

Scope `company` · Policy `delivery` · Lifecycle `current` · Sources `direct`

- `page` for `email_recipient` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `delivery.notification_rules` (v1)

`company` → `notification_rule` · `many_to_many` · [Definition](../../../lib/ritmica/delivery/relations.ex)

Scope `company` · Policy `delivery` · Lifecycle `current` · Sources `direct`

- `page` for `notification_rules` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `delivery.operator_integrations` (v1)

`account` → `integration` · `many_to_many` · [Definition](../../../lib/ritmica/delivery/relations.ex)

Scope `platform` · Policy `delivery` · Lifecycle `current` · Sources `direct`

- `page` for `operator_integrations` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

