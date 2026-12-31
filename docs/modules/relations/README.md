# Связи Ritmica

- [access](access.md) · [JSON](access.json)
- [identity](identity.md) · [JSON](identity.json)
- [setup](setup.md) · [JSON](setup.json)
- [organizations](organizations.md) · [JSON](organizations.json)
- [customers](customers.md) · [JSON](customers.json)
- [catalog](catalog.md) · [JSON](catalog.json)
- [spaces](spaces.md) · [JSON](spaces.json)
- [crm](crm.md) · [JSON](crm.json)

```mermaid
flowchart LR
  node_account["account"] -->|"access.account_company"| node_company["company"]
  node_account["account"] -->|"access.account_location"| node_location["location"]
  node_account["account"] -->|"access.allowed_locations"| node_location["location"]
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
  node_account["account"] -->|"setup.account_companies"| node_company["company"]
  node_company["company"] -->|"setup.active_owners"| node_account["account"]
  node_company["company"] -->|"setup.created_location"| node_location["location"]
  node_account["account"] -->|"setup.member_locations"| node_location["location"]
  node_account["account"] -->|"setup.undo_location"| node_location["location"]
  node_account["account"] -->|"organizations.operator_companies"| node_company["company"]
  node_account["account"] -->|"organizations.operator_company"| node_company["company"]
  node_company["company"] -->|"organizations.operator_locations"| node_location["location"]
  node_category["category"] -->|"customers.category_customers"| node_customer["customer"]
  node_location["location"] -->|"customers.contact_candidates"| node_customer["customer"]
  node_customer["customer"] -->|"customers.customer_category"| node_category["category"]
  node_customer["customer"] -->|"customers.customer_consents"| node_consent["consent"]
  node_location["location"] -->|"customers.local_card"| node_customer["customer"]
  node_account["account"] -->|"customers.own_card"| node_customer["customer"]
  node_customer["customer"] -->|"customers.person_match"| node_customer["customer"]
  node_account["account"] -->|"customers.phone_matches"| node_customer["customer"]
  node_account["account"] -->|"customers.visible_customers"| node_customer["customer"]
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
