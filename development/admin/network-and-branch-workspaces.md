# Network and Branch Workspaces

Ritmica · Technical specification · 5 December 2026  
Status: ready for implementation planning. The release stages below belong to one task. The product decisions in the “Release gates” section require explicit resolution before the corresponding capability is enabled.

## 1. Outcome and delivery boundary

A studio owner opens a named network from the workplace switcher, defines services and team members once, assigns them to locations, and compares results across locations. A branch administrator opens the journal for a specific location and completes a shift using the services, staff and commercial terms available there. A business with one location follows the same model.

Use the existing organization as the network and tenancy boundary. Each branch belongs to its current organization. An account with access to several organizations selects a named network explicitly. Switching organizations rebuilds all scoped state. Provisioning a new organization and enabling licensed modules remain platform operator workflows. An owner may create a branch using the current authorized workflow.

Deliver the workspace switcher, network dashboard, branch directory, split catalog and team editors, existing loyalty type catalogs, and scoped settings first. Deliver cross-branch read views next. Stage 4 adds network customer history by normalized phone. Stage 5 is a separate implementation task for network-defined loyalty terms and point-of-sale branch enforcement. Inventory, customer deposit accounts, referral campaigns, telephony and a network online store are reference boundaries for future modules. They do not enter launch estimates or navigation until separately commissioned.

## 2. Current implementation and compatibility contract

The baseline inspected was commit 2d0b94d. Reconcile with the target branch before changing routes or schemas. The existing network entry opens organization settings. The enabled loyalty module adds certificate and pass type catalogs. The network report already aggregates authorized branches. Services, categories and performers already belong to an organization. An offering binds a branch, performer and service to duration, price and online availability. Customer records carry a branch identifier. Existing certificate and pass redemption validate customer identity. Certificate rules already support allowed branches.

Retain organization, branch, service, performer, offering, booking, customer and issued-product IDs. Public booking links, published forms, staff calendars, booking history, outstanding product balances, exports and payment callbacks must continue to resolve. Preserve the existing Russian workplace language and supported locale behavior. English is the language of this specification.

## 3. Navigation and interaction

| Entry | Destination | Conditions |
|---|---|---|
| Branches → location name | Branch journal | Show only accessible branches. Show an organization qualifier for ambiguous names. |
| Branches → Add branch | Existing branch creation in the owning organization | Explicit target organization and current management permission. On success offer entry to the new branch. |
| Networks → organization name | Network overview | Show only authorized networks, including a one-location network. With reports disabled, open the branch directory. |
| Return to branch | Last accessible branch in this organization | Preserve a valid source branch from deep links. If unavailable, offer the authorized branch picker. |
| Local feature → Manage in network | Corresponding shared editor | Provide an explicit, localized link for authorized owners. Show the effective value and its origin to local users. |
| Network record → Open in branch | Source visit, customer or branch journal | Recheck access to that branch and record before rendering details. Preserve a safe return path to the filtered list. |

Network sidebar for the first release: Overview, Branches, Services, Team, Loyalty, Settings. Group certificate types and pass types under Loyalty. Gate module-specific links and direct routes with the same entitlement. Keep the current branch journal, schedule, visits, local customers, local finance, booking configuration and operational loyalty entries under the branch. Subsequent read views add Records and Customers only when implemented. No empty menu entries for planned modules.

Use a directly addressable route for each network section under the existing organization network route. Keep the existing branch journal and product-type URLs. Existing network report links resolve to the equivalent new view with valid filters. Existing mixed settings links resolve according to the requested action, actor and branch. A branch parameter on a network route carries return context only. A missing, foreign, malformed or revoked identifier never selects another tenant implicitly. Refresh, back, forward and opening in a new tab reproduce the selected workspace. Keep filters local to the network. Clear staff, branch and customer selections when changing tenant.

The switcher must identify the active workspace by type and name, support keyboard selection and Escape, return focus to its trigger, and remain usable in the collapsed sidebar and on a 390 px viewport. Confirm before discarding a dirty edit. On an empty branch show a useful next action allowed for the current role. Distinguish zero activity, empty configuration, invalid filters, insufficient access and unavailable modules. During a save prevent accidental repeated submission. On validation failure preserve input and identify the affected field.

## 4. Data ownership and editing responsibilities

| Domain | Network responsibility | Branch responsibility |
|---|---|---|
| Organization and locations | Organization profile, branch directory and branch creation | Location details, time zone and local booking settings under current permissions |
| Services | Category, shared service identity and descriptive fields, distribution to branches | Performer offerings, effective price, duration, online visibility, local capacity where supported |
| Team | Shared performer profile, branch assignments, membership administration by authorized actor | Active roster, working hours, absences, replacements and sessions |
| Visits and groups | Authorized cross-branch list and aggregate reporting | Create, reschedule, cancel, complete and collect payment at the source branch |
| Customers | Organization categories and segments, permitted search across source records, read-only visit history by normalized phone | Create and serve the local customer, view permitted history and record local notes |
| Loyalty | Certificate/pass templates and terms | Sell and issue products, apply them at the selling branch, and reverse according to product terms and permissions |
| Payments and payroll | Organization payment policy and effective-dated payroll rules. Preserve operator control over store credentials and setup | Visit payments, authorized refunds, local activity and payroll inputs |
| Online booking | Display shared catalog definitions and form-level publishing scope where relevant | Availability, performers, step, horizon, minimum notice and self-cancellation deadlines |
| Future modules | Inventory master, deposit types, campaign definitions, targets per location and network sales configuration | Stock movement, deposit transactions, application of campaigns in a visit and local fulfilment |

Shared fields have one authoritative write path. Retain the current effective local prices and durations. Reusing an existing organization-level record must not create one copy per branch. A shared descriptive edit updates permitted views of the same service. Booked monetary and time snapshots retain their historical values.

**Catalog workflow.** The owner creates a category and service, selects applicable locations and configures local offerings. Assignment alone must not publish the service for online booking. A bookable offering requires an active location, service, performer, valid price and positive duration under the existing catalog rules. Preserve zero-price services where currently supported. The local editor identifies which fields come from the network and which apply to this branch/performer. Enforce the field boundary on the server. Withdrawing availability stops future sale or booking through the affected offering and preserves existing visits and their records. Expose upcoming affected visits before confirming removal. A shared base-price or price-lock feature needs explicit inheritance semantics. Until approved, continue to use offering prices as authoritative; do not silently initialize or overwrite them on a network edit.

**Team workflow.** A performer can work at two branches of the same organization using one performer ID. The owner manages profile and branch assignments. The local schedule editor can act only within an existing authorized assignment. Recheck availability across locations when making or moving a reservation. Removing an assignment prevents new bookings there and flags upcoming appointments for resolution. Keep completed work, payroll attribution and history. Treat performer records and authenticated user memberships as distinct. Assigning a performer to a location does not grant application access.

**Reporting.** Reuse the existing network report and its branch-local date boundaries, visit cohorts, allocated revenue and utilization calculation. Display selected dates, locations and units. Preserve the existing inclusive period validation of 0–365 days between endpoints. Use authorized branches as the filter universe, reject unknown selections, and distinguish an empty explicit selection from “all”. Combine underlying scheduled and occupied minutes for utilization. Do not average branch percentages. Date filters must work for branches in different time zones. Keep branch and network totals reconcilable for a single branch. Show a no-data state when a denominator is zero. Any future KPI must define its numerator, denominator, date basis and treatment of cancellations, reschedules and refunds before release.

**Customer and record overview.** The initial search returns authorized branch records with a source branch, stable ID and permitted fields. Filter records by branch, date range and supported status, paginate with a stable tie breaker, and keep filters when returning from a record. Apply scoping and contact masking on the server before counts, pagination and exports. Keep contact viewing and export privileges separate. Switching branches must never expose another customer's notes or stale details.

## 5. Permissions and server contracts

| Actor | Network | Branch |
|---|---|---|
| Organization owner | Manage shared definitions and assignments. Read organization reports when enabled. Manage the existing organization within its grants. | Access branches of that organization. Monetary operations follow the existing payment and refund contracts. |
| Branch administrator | No network management permission by default. Allow an informational link only when its destination is authorized. | Existing capabilities in assigned locations. Editing local prices, issuing refunds, seeing contacts and exporting data each require the applicable permission. Preserve the current owner-only management boundary wherever no local permission exists. |
| Practitioner | Own schedule and assigned work according to existing rules | Access only permitted records. A shared performer profile creates no implicit customer or revenue access. |
| Platform operator | Organization provisioning, commercial entitlements and existing operator settings | Operator status alone does not grant ordinary network membership or access to client information. |

At authenticated mount, parameter changes, LiveView events, exports and domain commands, resolve actor, active membership, organization, enabled module and resource scope. Scope database reads and writes by organization and required branch. Authorize the parent when resolving child IDs. The server derives ownership from the loaded records and accepts a whitelist of editable fields per action. Reject attempts to change organization, branch ownership or protected fields through a submitted form. Recheck permissions and module state on submission after revocation or entitlement change. Use existing forbidden/not-found/disabled conventions without leaking names, counts or contacts from another tenant.

Keep reads and commands inside existing Phoenix/Ecto contexts. Network overview delegates to Reports.network; branch reporting retains Reports.branch. Split shared and branch mutation entry points where a mixed form currently updates both. A shared update requires the actor, organization, shared record ID and allowed shared fields. An offering update additionally resolves the branch and validates the performer and service assignments. Network queries return source IDs and display values, effective scope and pagination as applicable. Preserve current public endpoints and response contracts. No new public integration API is required by this task.

Detect conflicting writes to the same shared object. Return a reload-and-review state instead of overwriting newer edits. Apply multi-branch assignment changes atomically and reject foreign IDs before any write. Enforce uniqueness at the database boundary for new mappings. Record actor, organization, source branch where applicable, operation, object ID and timestamp for changes to scope, terms and balances. Reuse existing audit and transaction facilities. Exclude secrets, full contacts and free-text notes from routine logs.

## 6. Customer history and loyalty scope

Stage one keeps the existing network type editors and branch issuance/redemption flows. Product detail shows its issuer, point of sale, eligible branches, expiry, original terms, remaining balance or units, and usage history wherever these are available and permitted. An organization-wide issued-product register must identify the selling branch and actual redemption branch separately. Local users can inspect relevant terms without changing the product definition. Preserve the meaning of existing issued products when editing a type. Apply new commercial terms prospectively or create an effective-dated version when needed.

For the authorized staff history view, one normalized phone number identifies a single history within an organization. Matching numbers are sufficient, including when relatives share a booking contact. Resolve the current normalized phone from the authorized source customer card. Read only visits and source cards within the organization and permitted branches. Retain local IDs, original visit attribution, consent provenance and the visibility of notes. Manual linking, unlinking, additional phone verification and physical merges are outside this stage.

For the first loyalty release, the network owns the certificate or pass template and terms. Issuance and use are limited to the selling branch. Cross-branch debits and exceptions are outside the first release. Existing purchases retain their original terms. Verify the selling branch on the server and retain original issue, visit, actor and operation attribution.

A delegated network manager role, overlapping networks, self-service organization creation, globally locked prices, automatic identity merging, franchise settlements and new financial products each require a recorded product decision. Their absence does not block the initial workspace rollout.

## 7. Implementation and rollout

### Stage 1. Workspace navigation and network overview

Make each named network and authorized branch reachable from the switcher. Route branch entry to its journal and network entry to the existing overview, with the branch directory as the fallback when reports are disabled. Keep loyalty type catalogs reachable and preserve existing URLs and return paths.

**Acceptance:** A1–A4 and A10. Demonstrate navigation at desktop and mobile widths and reconcile the opening report against the same branches and dates before releasing it.

### Stage 2. Shared catalog, team and branch operations

Build on the two workspaces from stage 1. Move organization-owned editors and their write permissions into the network. Keep offering prices, durations, visibility and scheduling at their current local scope. Place payroll and payment policy entry points according to their existing permissions. Reuse existing identifiers and preserve public booking, checkout and history.

**Acceptance:** A5–A9. Demonstrate one shared service and one performer in two branches with different prices, then verify both branch bookings and their financial records.

### Stage 3. Network records and customer search

Use the authorized network context to add filtered, paginated views of visits and branch customer records. Show the source location, respect contact and export permissions, and support opening the original record and returning to the filtered list. The registers continue to expose individual source records after stage 4 adds the history view.

**Acceptance:** A11–A12. Show that similar records from two branches remain distinguishable and that a restricted user cannot discover protected contacts through search, counts, exports or direct links.

### Stage 4. Network customer history by phone

Add a history link to each visible phone in the network Customers register. Show visits from all accessible branches by default and allow filtering by one branch. Display the source branch for each visit and preserve navigation to the original visit and back to the filtered history. Keep the source cards, IDs, local entries, consents and existing permissions.

**Acceptance:** A13. Use two branch customer records with the same normalized phone and different names. Verify both appear by default, each branch works independently, original cards and visits remain available, and a same-phone record in another organization and a limited role cannot contribute to or access this history.

### Stage 5. Network loyalty terms and selling-branch enforcement

Implement separately. The network defines the certificate or pass template and terms. Issuance and use take place at the branch of sale. Verify applicable controls on the server, historic attribution, idempotent retries and bounded reversals.

**Acceptance:** A14–A15. Reproduce concurrent redemption at the selling branch, retry and reversal, and rehearsal of any required migration. Reconcile existing balances and obligations before release.

Inventory current counts and links by organization and branch before schema changes. Establish a baseline for public offerings, scheduled visits, issued product balances and report totals. Start with route/editor changes on existing records. If schema changes become necessary, introduce additive columns or mapping tables, scope foreign keys to tenant relationships, backfill in resumable batches with conflict reporting, compare counts and totals, then enable reads and writes. Unresolved collisions remain attributable to their original records. Add indexes for actual organization/branch/date or identity lookups and inspect query plans on a representative multi-branch fixture. Paginate lists server-side and avoid per-row detail queries. Capture query counts and timings before and after the change on the same dataset.

Roll out first to a demo organization with two locations. Verify branch booking, checkout, refunds, product usage and authorization on the deployed version. Track rejected scope checks, unexpected redirects, failed writes, report latency and reconciliation differences. Before release, document how to restore the previous routes or disable each new feature. Rollback must preserve accepted bookings, money movements and audit history. Reconcile affected operations before re-enabling a disabled feature. Avoid destructive migration rollback on live financial data.

## 8. Acceptance and verification

Use two organizations. Organization A has branches A1 and A2 in different time zones, one shared service, one shared performer, two local customers with the same phone number and one issued product. Organization B has a similar service name. Include an owner, a single-branch administrator, a practitioner, a revoked membership and an organization with reporting disabled. Exercise at least one one-branch organization.

| ID | Scenario | Required outcome |
|---|---|---|
| A1 | Owner switches between network, A1 and A2, reloads and uses Back | Correct title, menu and landing page each time. Network return opens the permitted source branch. |
| A2 | Owner enters with reports disabled, one branch, or no available data | Directory fallback or valid empty state, with no broken or hidden dependency. |
| A3 | Administrator uses a network deep link, foreign branch filter or submitted network write | Existing authorization error, no disclosure or mutation. Switching tenant clears prior results. |
| A4 | Desktop, collapsed sidebar and mobile keyboard interaction | Current workspace is announced, focus returns correctly, the journal remains reachable, old links resolve safely. |
| A5 | Owner renames a shared service. A1 changes one permitted offering field | Shared name appears at both branches. A2's price, duration and visibility remain unchanged. Past visit totals remain unchanged. |
| A6 | Owner withdraws a service or performer from A1 | New availability disappears only where withdrawn. Existing bookings and history remain addressable. Conflicting upcoming work is surfaced. |
| A7 | Same performer is scheduled concurrently at both branches | Cross-branch time conflict is rejected. Separate non-overlapping assignments remain valid. |
| A8 | A stale editor saves after another edit, membership revocation or module disablement | Conflict or authorization response. No lost update or unauthorized partial write. |
| A9 | Existing public form, payment callback, payroll history and checkout run after the change | Existing links, IDs, financial attribution, effective rules and local booking constraints continue to work. |
| A10 | Owner filters report by one branch, both branches and branch-local day boundaries | Totals reconcile with existing calculations. Invalid filters are rejected. Zero activity renders correctly. |
| A11 | Owner searches records across branches and opens a visit | Each row identifies its source, pagination is stable, the correct source record opens and filters survive return. |
| A12 | Limited staff search, export or open a direct customer URL | Counts, rows, contacts and exports enforce all applicable grants. The customer register preserves each original row. |
| A13 | Open history for a phone shared by two branch customers, with another matching phone in a different organization | Both local visits appear with source branches. Each filter and return works. Foreign visits and limited roles are excluded. Original visits, customer IDs and consents remain traceable. |
| A14 | Final pass unit is redeemed concurrently at the selling branch, retried and reversed. Attempt redemption from another branch. | One debit at the selling branch, deterministic retry, bounded reversal and auditable branch attribution. Redemption at another branch is denied. |
| A15 | Migration stops mid-batch, resumes and the feature is rolled back | Stable IDs, conserved balances, zero duplicate entries and reconciled historic sales. Earlier functionality remains operational. |

Follow repository CI policy: formatting, warnings-as-errors compilation, relevant PostgreSQL and ExUnit suites, LiveView navigation and authorization tests, full CI and release image build. Exercise concurrent balances using independent transactions. Verify mobile and desktop through normal workplace entry points. Attach the implementation commit, CI run, role/branch fixture, local and network comparisons, browser evidence and migration/rollback results to this task folder. Mark each stage complete only when its acceptance cases pass. Record conditional stages explicitly as pending or deferred.

## 9. Engineering references

- [Workplace routes](https://github.com/ShafranovKirill/Ritmica/blob/2d0b94d/lib/ritmica_web/router.ex) and [sidebar](https://github.com/ShafranovKirill/Ritmica/blob/2d0b94d/lib/ritmica_web/components/workplace_sidebar.ex)
- [Authorization and module checks](https://github.com/ShafranovKirill/Ritmica/blob/2d0b94d/lib/ritmica/access.ex) and [network reporting](https://github.com/ShafranovKirill/Ritmica/blob/2d0b94d/lib/ritmica/reports.ex)
- [Catalog editor](https://github.com/ShafranovKirill/Ritmica/blob/2d0b94d/lib/ritmica_web/live/studio/catalog_section.ex), [team editor](https://github.com/ShafranovKirill/Ritmica/blob/2d0b94d/lib/ritmica_web/live/studio/team_section.ex) and [offerings](https://github.com/ShafranovKirill/Ritmica/blob/2d0b94d/lib/ritmica/catalog/offering.ex)
- [Customer records](https://github.com/ShafranovKirill/Ritmica/blob/2d0b94d/lib/ritmica/customers.ex), [certificates](https://github.com/ShafranovKirill/Ritmica/blob/2d0b94d/lib/ritmica/certificates.ex) and [passes](https://github.com/ShafranovKirill/Ritmica/blob/2d0b94d/lib/ritmica/passes.ex)
- [Backend requirements](https://github.com/ShafranovKirill/Ritmica/blob/2d0b94d/docs/backend-spec.md) and [CI requirements](https://github.com/ShafranovKirill/Ritmica/blob/2d0b94d/docs/ci.md)
- YCLIENTS references: [network membership](https://support.yclients.ru/49-50-427--sozdanie-seti/), [shared services](https://support.yclients.ru/49-51-429--nastrojka-setevyh-kategorij-i-uslug/), [network user permissions](https://support.yclients.ru/437), [pass types](https://support.yclients.ru/58-62-764--tipy-abonementov/) and [customer deposits](https://support.yclients.ru/441).

## 10. Stage 4 verification · 6 December 2026

A13 passed on PostgreSQL 17.11 and in Chromium at widths of 1440 px and 390 px. The persistent demo used two customer cards with different names and the same normalized number. The network history returned visits 28 and 29 for branches 1 and 2. The same number in organization 2 returned visit 30 in its own workspace. Direct links with a foreign customer or branch ID and a branch administrator's request were denied. A membership revocation cleared results from an open LiveView. Default and individual branch filters, the original visits and their History tabs, the return to the selected branch, the return to the customer search, and original customer IDs and consents passed.

Formatting, locked dependencies, strict test compilation, the six-group CI matrix and all 193 ExUnit tests passed. The production release image `sha256:79443a555edecf9c9bcc58bccec00b6466efff0166aa7bc3f7891b9c6a09ebd8` was built from commit `9e4115de33b20b06ae82e0801f1a995abbaac678` and returned the two expected visits from PostgreSQL with HTTP disabled. The running demo was restarted with `./scripts/demo.sh` and `/health/ready` returned HTTP 200. Stage 4 changes no schema or stored identities. Rolling back the application uses the same database. The remote GitHub Actions run is pending. Stage 5 is tracked separately with the selling-branch rule above.

## 11. Stage 5 verification · 6 December 2026

Implemented in `572f784454adf0239ac200863b1375a875ad45b1` on `codex/network-workspaces-stage-5`, based on Stage 4 commit `9e4115de33b20b06ae82e0801f1a995abbaac678`.

An owner defines pass and certificate terms in the network catalog. Staff issue products from those terms for a customer of the current branch. Certificates carry the original issuing branch on the certificate. Manual and paid passes derive the selling branch from the original branch-owned customer card referenced by the issue and payment attempt. That card's branch is set at creation and is outside the customer update contract. Visit history by normalized phone grants no loyalty eligibility. The server checks the branch for staff and public reservation, certificate redemption, rescheduling with coverage, and any correction that would debit the balance again. Product history shows the issuing branch and the actual visit branch for permitted visits.

Previously, a certificate with an empty branch list could be redeemed at any branch of the organization, and a pass had no branch eligibility check. Existing issued terms and movements remain stored as recorded. Previously accepted coverage can settle or reverse against its original visit under the original rules. A reversal restores at most the amount held against that visit and respects the original product limit.

| Criterion | Result | Evidence |
| --- | --- | --- |
| A14 | Passed on PostgreSQL 17.11 | Two independent connections competed for the final pass unit. Exactly one booking and debit succeeded. The winning request returned the same booking on retry. A studio cancellation restored the unit once and rejected a second cancellation under a new key. A certificate was issued and debited locally, replayed and restored. An earlier cross-branch certificate debit reversed against its original visit. Cross-branch use was denied for both products, including a visit attached to the same customer card and a separate customer card with the same phone. An administrator could issue from a network template in their assigned branch. |
| A15 | Passed for application rollback | Schema and data migrations were unnecessary. All 41 migration versions matched before and after. PostgreSQL row checksums matched for the original certificate, pass, movements and templates. The original balances were 8 units and 500,000 minor currency units. All demo product balances matched their movement sums, with zero duplicate operations. The Stage 4 and Stage 5 production releases, run with HTTP disabled on the same database, returned identical IDs, balances and movement IDs for the original products and those issued in Stage 5. |

Chromium verified network template creation, issue from the branch journal, local reservation and certificate credit, and the absence of both coverage options for another branch's visit for the same customer card. The demo used products 2 and visits 31–33 in branches 1 and 2. The pass details at 1440 px and certificate details at 390 px displayed the issuing branch and actual visit branch. The single demo was restarted via `./scripts/demo.sh` with the persistent `ritmica_demo` database. `/health/ready` returned HTTP 200.

Locked dependencies, formatting, warnings-as-errors compilation, migration and repeat, all six CI groups, and 194 ExUnit tests passed locally. The production image is `sha256:9a1049b349ad689721ec7d319c3e90a4b93b756c41be26a2c432d094f567b0b0` for the implementation commit above. GitHub Actions remains pending. The Space connector showed no accessible Ritmica Space, the signed-in Chrome surface was unavailable, and the browser fallback received HTTP 403 on the existing task folder. This section holds the English verification record locally.

[Task folder](https://chatgpt.com/space/d/libdir_fde3_d-6b145485b6888191a628bcefe7eae078_e87ea45b5cec8191a76c4f52965be3ca?tab=all) · [Payment tests](../../test/payments/payments_test.exs) · [Independent transactions](../../test/payments/concurrency_test.exs) · Local CI log (`tmp/network-stage5-ci.log`, локальный артефакт проверки) · Rollback rehearsal (`tmp/network-stage5-rollback.log`, локальный артефакт проверки)
