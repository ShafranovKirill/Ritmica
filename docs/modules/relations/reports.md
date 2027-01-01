# Relationship directory

```mermaid
flowchart LR
  node_account["account"] -->|"reports.export_files"| node_exchange_file["exchange_file"]
  node_account["account"] -->|"reports.import_files"| node_exchange_file["exchange_file"]
  node_company["company"] -->|"reports.nightly_locations"| node_location["location"]
  node_company["company"] -->|"reports.queued_imports"| node_exchange_file["exchange_file"]
  node_account["account"] -->|"reports.report_files"| node_report_file["report_file"]
  node_company["company"] -->|"reports.report_locations"| node_location["location"]
  node_account["account"] -->|"reports.visible_boards"| node_report_board["report_board"]
```

## `reports.export_files` (v2)

`account` → `exchange_file` · `many_to_many` · [Definition](../../../lib/ritmica/reports/relations.ex)

Scope `company` · Policy `reports` · Lifecycle `history` · Sources `direct`

- `page` for `export_files` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
- `preloaded.sequence` for `export_files` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `reports.import_files` (v2)

`account` → `exchange_file` · `many_to_many` · [Definition](../../../lib/ritmica/reports/relations.ex)

Scope `company` · Policy `reports` · Lifecycle `history` · Sources `direct`

- `page` for `import_files` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
- `preloaded.sequence` for `import_files` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `reports.nightly_locations` (v2)

`company` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/reports/relations.ex)

Scope `company` · Policy `reports` · Lifecycle `current` · Sources `direct`

- `page` for `nightly_locations` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
- `preloaded.sequence` for `nightly_locations` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `reports.queued_imports` (v2)

`company` → `exchange_file` · `many_to_many` · [Definition](../../../lib/ritmica/reports/relations.ex)

Scope `company` · Policy `reports` · Lifecycle `history` · Sources `direct`

- `page` for `queued_imports` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
- `preloaded.sequence` for `queued_imports` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `reports.report_files` (v2)

`account` → `report_file` · `many_to_many` · [Definition](../../../lib/ritmica/reports/relations.ex)

Scope `company` · Policy `reports` · Lifecycle `history` · Sources `direct`

- `page` for `report_files` via `read/2`, profile `owner`, archive policy `history`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
- `preloaded.sequence` for `report_files` via `authorize_projection/2`, profile `sequence`, archive policy `history`, at most 0 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `reports.report_locations` (v2)

`company` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/reports/relations.ex)

Scope `company` · Policy `reports` · Lifecycle `current` · Sources `direct`

- `page` for `report_locations` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
- `preloaded.sequence` for `report_locations` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/growth/service_relations_test.exs)

## `reports.visible_boards` (v2)

`account` → `report_board` · `many_to_many` · [Definition](../../../lib/ritmica/reports/relations.ex)

Scope `company` · Policy `reports` · Lifecycle `current` · Sources `direct`

- `page` for `visible_boards` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
- `preloaded.sequence` for `visible_boards` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/growth/service_relations_test.exs)
