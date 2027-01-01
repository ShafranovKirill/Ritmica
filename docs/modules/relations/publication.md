# Relationship directory

```mermaid
flowchart LR
  node_company["company"] -->|"publication.editor_forms"| node_form["form"]
  node_form["form"] -->|"publication.editor_versions"| node_publication_version["publication_version"]
  node_form["form"] -->|"publication.form_locations"| node_location["location"]
  node_location["location"] -->|"publication.gallery_services"| node_service["service"]
  node_location["location"] -->|"publication.gallery_staff"| node_performer["performer"]
  node_form["form"] -->|"publication.live_version"| node_publication_version["publication_version"]
  node_location["location"] -->|"publication.location_services"| node_service["service"]
  node_location["location"] -->|"publication.location_staff"| node_performer["performer"]
  node_location["location"] -->|"publication.selected_classes"| node_session["session"]
  node_location["location"] -->|"publication.window_forms"| node_form["form"]
```

## `publication.editor_forms` (v2)

`company` → `form` · `many_to_many` · [Definition](../../../lib/ritmica/publication/relations.ex)

Scope `company` · Policy `publication` · Lifecycle `current` · Sources `direct`

- `page` for `editor_forms` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `editor_forms` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `publication.editor_versions` (v2)

`form` → `publication_version` · `many_to_many` · [Definition](../../../lib/ritmica/publication/relations.ex)

Scope `company` · Policy `publication` · Lifecycle `current` · Sources `direct`

- `page` for `editor_versions` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `editor_versions` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `publication.form_locations` (v2)

`form` → `location` · `many_to_many` · [Definition](../../../lib/ritmica/publication/relations.ex)

Scope `company` · Policy `publication` · Lifecycle `current` · Sources `direct`

- `page` for `form_locations` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `form_locations` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `publication.gallery_services` (v2)

`location` → `service` · `many_to_many` · [Definition](../../../lib/ritmica/publication/relations.ex)

Scope `company` · Policy `publication` · Lifecycle `current` · Sources `direct`

- `page` for `gallery_services` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `gallery_services` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `publication.gallery_staff` (v2)

`location` → `performer` · `many_to_many` · [Definition](../../../lib/ritmica/publication/relations.ex)

Scope `company` · Policy `publication` · Lifecycle `current` · Sources `direct`

- `page` for `gallery_staff` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `gallery_staff` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `publication.live_version` (v2)

`form` → `publication_version` · `many_to_many` · [Definition](../../../lib/ritmica/publication/relations.ex)

Scope `company` · Policy `publication` · Lifecycle `current` · Sources `direct`

- `page` for `live_version` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `live_version` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `publication.location_services` (v2)

`location` → `service` · `many_to_many` · [Definition](../../../lib/ritmica/publication/relations.ex)

Scope `company` · Policy `publication` · Lifecycle `current` · Sources `direct`

- `page` for `location_services` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `location_services` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `publication.location_staff` (v2)

`location` → `performer` · `many_to_many` · [Definition](../../../lib/ritmica/publication/relations.ex)

Scope `company` · Policy `publication` · Lifecycle `current` · Sources `direct`

- `page` for `location_staff` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `location_staff` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `publication.selected_classes` (v2)

`location` → `session` · `many_to_many` · [Definition](../../../lib/ritmica/publication/relations.ex)

Scope `company` · Policy `publication` · Lifecycle `current` · Sources `direct`

- `page` for `selected_classes` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `selected_classes` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)

## `publication.window_forms` (v2)

`location` → `form` · `many_to_many` · [Definition](../../../lib/ritmica/publication/relations.ex)

Scope `company` · Policy `publication` · Lifecycle `current` · Sources `direct`

- `page` for `window_forms` via `read/2`, profile `owner`, archive policy `current`, at most 1 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
- `preloaded.sequence` for `window_forms` via `authorize_projection/2`, profile `sequence`, archive policy `current`, at most 0 source calls. [Denial test](../../../test/scheduling/visit_relations_test.exs)
