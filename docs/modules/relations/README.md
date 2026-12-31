# Связи Ritmica

- [catalog](catalog.md) · [JSON](catalog.json)
- [spaces](spaces.md) · [JSON](spaces.json)
- [crm](crm.md) · [JSON](crm.json)

```mermaid
flowchart LR
  node_category["category"] -->|"catalog.category_assignments"| node_service_assignment["service_assignment"]
  node_category["category"] -->|"catalog.category_locations"| node_location["location"]
  node_category["category"] -->|"catalog.category_services"| node_service["service"]
  node_service["service"] -->|"catalog.local_placements"| node_location["location"]
  node_service["service"] -->|"catalog.local_service_performers"| node_performer["performer"]
  node_location["location"] -->|"catalog.location_offerings"| node_offering["offering"]
  node_location["location"] -->|"catalog.location_performers"| node_performer["performer"]
  node_location["location"] -->|"catalog.location_services"| node_service["service"]
  node_company["company"] -->|"catalog.performer_assignments"| node_performer_assignment["performer_assignment"]
  node_performer["performer"] -->|"catalog.performer_locations"| node_location["location"]
  node_company["company"] -->|"catalog.service_assignments"| node_service_assignment["service_assignment"]
  node_service["service"] -->|"catalog.service_locations"| node_location["location"]
  node_service["service"] -->|"catalog.service_performers"| node_performer["performer"]
  node_service["service"] -->|"catalog.service_placements"| node_location["location"]
  node_service["service"] -->|"spaces.compatible_spaces"| node_space["space"]
  node_space["space"] -->|"spaces.explicit_services"| node_service["service"]
  node_location["location"] -->|"spaces.location_spaces"| node_space["space"]
  node_space["space"] -->|"spaces.network_explicit_services"| node_service["service"]
  node_location["location"] -->|"spaces.network_spaces"| node_space["space"]
  node_company["company"] -->|"crm.company_segments"| node_segment["segment"]
  node_segment["segment"] -->|"crm.segment_customers"| node_customer["customer"]
  node_segment["segment"] -->|"crm.segment_customers_by_name"| node_customer["customer"]
  node_segment["segment"] -->|"crm.segment_customers_newest"| node_customer["customer"]
```
