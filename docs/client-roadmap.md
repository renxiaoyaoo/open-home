# OpenHome client roadmap

This document records product direction and the prioritized remaining backlog.
The backlog states known verification limits; broader direction does not imply
that every described capability is missing from the implementation.
OpenHome should have one client whose modules share navigation, security, and
platform integrations. OpenGate is the access-control module inside that client,
not a separate client product.

OpenLock live video belongs in the native OpenHome app, where the provider's
native media SDK can own playback and lifecycle. The Web module covers device
status, capture albums, security and operation records, and temporary passwords;
it must not add an Android runtime or video gateway to obtain live playback.

OpenAuto is the read-only vehicle module. Its stable client model covers vehicle
identity, ignition state, estimated range, traction-battery and fuel levels,
recent and cumulative energy consumption, cost, mileage, load distribution, and
trend data. Provider endpoints, raw response fields, sessions, signatures, and
client compatibility values remain behind its adapter. Remote controls are not
part of the initial module.

## Module operating modes

The same module UI supports two mutually exclusive modes per upstream account.
Users choose how the account is hosted without learning two different products.

### Connect to OpenHome

The client connects to a self-hosted OpenHome service and uses the module API.
The upstream account signs in once on the service. iPhone, Web, Control Center,
widgets, and shortcuts share that server-held upstream session. The client stores
only its own per-device OpenHome credential, never the upstream credential.

This mode supports multiple clients and centralized management of multiple
accounts and all their access resources. Each activated client receives an
independently revocable device token.

### Use only on this device

The client talks directly to the configured provider and stores account
sessions in local secure storage. It requires no OpenHome service and offers the
same focused, advertisement-free OpenGate experience.

Some upstream providers allow only one active session. Local mode may therefore
invalidate the provider's official app or another device. An upstream account
must not be enabled in both modes at the same time.

## Shared client contract

Each module defines one interface for both modes and returns the same account,
resource, and operation-result models. OpenGate starts with:

```text
Native OpenHome client
        |
        v
Unified GateProvider
        |
        +-- RemoteOpenGateProvider -> OpenHome OpenGate API
        |
        +-- LocalGateProvider      -> on-device provider adapter
```

The UI must not depend directly on either the OpenHome API or provider protocol.
Both modes support authentication challenges, multiple accounts, common and all
resources, provider-authoritative common-resource selection, one-tap access with an
explicit result, temporary-code display/copy with remaining validity, and
account management.

### Current OpenGate state contract

The complete homepage selection includes the separately returned first item
and the remaining homepage items. The first item is not an immutable building
door. Classification lists overlap the homepage selection; selecting a resource
must not move it between classifications or remove it from its original list.

A save is followed by a fresh provider read. Return and display that final list,
including any replacement or normalization performed by the provider. A changed
resource other than the clicked one is not, by itself, a failed save. Feedback
must reflect whether the requested resource is actually selected afterward.
Keep the provider's returned order; arbitrary user-defined reordering is not a
verified capability. Repeating an already-satisfied selection must not write.

| Rule | Evidence and boundary |
| --- | --- |
| Homepage count is not fixed at three | Controlled save and restoration observed different valid counts. |
| A request for two can return three | Observed provider autofill in the tested account/community; do not impose an independent-toggle invariant. |
| First item can change | Observed first-slot changes and verified restoration; do not infer immutability from name or classification. |
| Maximum count | Reference-client strings mention nine; the current server maximum is not verified. Do not invent a client-side cap. |
| Replacement choice and priority | Not established; display the provider's result rather than predicting a replacement. |
| Accounts with fewer than three authorized resources | Not tested; do not enforce a universal three-resource minimum locally. |

### Resource freshness

Native modules keep only the state needed for the current mounted UI. They do
not persist resource snapshots, favorite lists, temporary handles, vehicle
positions or security feeds to disk. Real-time API requests bypass HTTP caches;
displayed temporary codes expire and cannot be copied after expiry. Connection
credentials, installation identity and user preferences remain persistent.
Request deduplication, credential refresh coordination and configuration parsing
are necessary safeguards, not independent copies of resource state.

OpenAuto follows the same split through `OpenAutoProvider`: center mode calls the
OpenHome API, while local mode keeps the provider session in device secure
storage. Both return the models in `web/lib/openauto.ts`; neither UI path may
consume provider response maps directly.

## Native iPhone direction

The first native client should target iOS because the primary journeys include
locked-screen access, Control Center, in-app temporary codes, widgets, and
Shortcuts. The main app owns authentication, resource selection, and settings.
App Intents expose only user-selected resources to Control Center, Lock Screen,
widgets, and shortcuts. Credentials stay in Keychain.

## Prioritized remaining backlog

Task numbers are their priority, from 1 to 12; there is no separate task ID.
This is the single current priority list; implementation work requires its own
applicable verification.

| Number / priority | Remaining work | Status and completion boundary |
| --- | --- | --- |
| 1 | Verify the provider's maximum common-door count, including whether it is nine. | Unverified server policy; reference-client strings mentioning nine are not in this repository and are insufficient evidence. No client-side cap; provider readback is authoritative. Verification needs one community with >=10 authorized doors and approved incremental writes with snapshot restoration (2026-12-19 assessment). |
| 2 | Verify automatic replacement selection and ordering after a common-door removal. | Replacement/autofill after removal is observed; choice, position and determinism unknown. Clients display provider readback and must not predict replacement. Verification needs approved single-removal experiments from a snapshotted baseline with exact restoration (2026-12-19 assessment). |
| 3 | Verify common-door behavior for accounts with fewer than three authorized doors. | Untested against provider; no universal minimum locally. Client robustness for 0/1/2-door payloads (incl. omitted empty classification lists) is handled locally; provider behavior needs a real <3-door account, read-only first (2026-12-19 assessment). |
| 4 | Unify iOS UI/UX across modules and unify Web UI/UX across modules. | In progress: shared notices, native resource titles/list headers, accessible gate buttons and aligned information rows are implemented. Four-module browser/simulator checks pass; a complete design/accessibility audit remains. |
| 5 | Make door-opening feedback more prominent within the unified UX, with sound and haptics. | Implemented and deployed/installed: shared prominent success/error feedback and confirmed-success audio/haptics. iOS uses a bundled latch recording and spinner without processing text. Fake opening tests and device launch/log checks pass; physical opening/acoustic confirmation is not claimed. |
| 6 | Add delivery guest access with an expiring share link, multi-door selection, aggregate entrance opening, revocation and audit logs. | Manual-link flow deployed: durable grants, owner clients, public guest page, multi-door aggregation, 1–5 configured uses per door, repeat copying of active links, selectable expiry (1–3 hours, default 1.5), configuration reuse, revocation and audit. Offline and loopback browser flows pass; no real opening performed. Manual copy-paste link is the supported path. Automatic delivery-chat sending is not currently feasible or promised: target platform unspecified, no assignment event source, permitted messaging channel, or server ingress (2026-12-19 assessment). |
| 7 | Improve system loading, API latency and state-refresh speed, especially at app launch and for OpenGate. | Measure the current path and verify improvements. Prioritize quickly available door controls, fast operations and immediate feedback; preserve authoritative state and avoid unnecessary caches. |
| 8 | Complete iOS system entry points: App Intents, Control Center, Lock Screen, widgets and Shortcuts. | Some implementation exists; audit and complete missing user journeys with selected resources and secure credentials. |
| 9 | Add vendor choice per module, multiple accounts per vendor and aggregated resources. | Not started; see the scope below. |
| 10 | Validate Full signing, Push, remote Live Activities and release-signing capabilities. | Full compilation passes; paid-team signing and capability validation await a paid Apple Developer account. |
| 11 | Complete native OpenLock live video through the provider's native media SDK. | Audit existing implementation and complete missing playback/lifecycle behavior; no Web video gateway. |
| 12 | Complete on-device provider adapters for all four modules. | Shared provider interfaces and adapter installation support exist; audit and complete actual direct-mode adapters, authentication and operations per module. |

The first usable release is: connect to OpenHome, show common access resources,
perform one-tap access, display temporary codes, and expose selected resources
through Control Center.

## Task 9 scope: vendor choice per module

Not started. Follow the priority list above when scheduling implementation.

The four modules (access, lock, living, and vehicle) need room for more than
one upstream vendor:

- Sign-in lets the user pick a brand. Each brand uses its own adapter and interface.
- One brand can hold several accounts. The module aggregates those accounts.
- The adapter that already ships is one brand, not the module itself.
- Brand and vendor names stay out of public code, docs, and identifiers. The
  public tree must not publish another company's marks. A vendor id can be an
  opaque value supplied outside this repository.

## Task 6 scope: delivery guest access

Let an owner prepare and share temporary access after a courier is assigned,
so the courier can open the authorized doors on arrival without waiting for
the owner to send a short-lived password at that moment.

- Select multiple authorized doors; do not restrict a grant to two doors.
- Each selected door permits 1–5 configured successful opening requests
  (default 2), tracked independently. Exhausting one door must not consume another door's allowance.
- The owner selects 1–3 hours in half-hour steps, defaulting to 1.5 hours.
  Each record supports one-tap regeneration with the same doors, entrance
  grouping and duration; new links get independent expiry and quotas.
  The owner can revoke it early;
  all exhausted allowances also leave it unusable for further openings.
- A single explicit "Open entrance gates" action asks the backend to open all
  entrance gates selected for that grant which still have an allowance. Return
  per-door outcomes and remaining allowances; do not report partial success as
  complete success. Other selected doors, including unit doors, remain available
  through their authorized actions.
- Opening or previewing the link must not open doors or consume allowances.
  Enforce expiry, revocation and per-door limits on the server. Scope the guest
  token to this grant without disclosing owner or provider credentials.
- Prevent concurrent clicks or request retries from exceeding each configured
  limit. Define timeout/unknown-outcome accounting before implementation; do
  not automatically repeat successful opens when a batch partly fails. Provider
  acceptance is not proof that the physical door opened.
- Keep owner-visible audit logs for creation, revocation and opening attempts,
  including timestamps, grant/door references, per-door results and allowance
  changes. Never log raw share tokens, passwords or provider credentials. This
  scoped audit requirement supplements the existing ordinary-open behavior;
  it is not a resource cache.
- Start with manually sharing the link in the courier conversation. Investigate
  assisted sharing and automatic sending after courier assignment separately;
  platform event access and permission to message the correct conversation are
  unverified, so automatic sending is not a promised capability.

### Implementation and validation boundaries

Owner clients manage grants at `/api/v1/guest-grants`; guest readers and explicit
open actions use `/api/v1/guest-access`. The self-contained visitor page lives
under `/api/v1/guest-access/visit` on the configured non-interactive API origin.
Share secrets stay in the URL fragment so a reload keeps the same access;
subsequent requests use a bearer header with credentials omitted. They are not
included in preview requests, referrers, owner list responses or audit events.

Grant targets are encrypted, durable authorization data with a server-enforced
selectable lifetime, not a resource cache. Each opening first reserves an allowance and
records its attempt in one atomic SQL statement. Successful, pending and unknown
outcomes consume quota; an explicit provider rejection releases that attempt's
reservation. Requests with an already-seen per-door operation key never dispatch
again. A pending attempt becomes visibly uncertain after one minute without
releasing its allowance. Revocation prevents new dispatches; an operation already
sent to the provider cannot be recalled. Audit history survives grant expiry.

Local validation uses fake accounts and a loopback provider. It does not prove
physical opening, delivery-platform messaging support or the unverified provider
favorite rules in tasks 1–3. No controlled favorite mutations or physical door
openings have been performed in this implementation pass.

## Shared presentation contract

- Native modules use system navigation, semantic colors, Dynamic Type and
  grouped resource lists. The resource name heads its group, and the provider's
  timestamp is the final row of its status list. An unavailable provider time is
  shown as unknown, never replaced with the time OpenHome fetched it.
- Web modules retain the warm neutral surfaces and module accents. Shared
  notices use the same semantic icons and success/error/info colors across all
  four modules. Door-opening feedback is a prominent variant of that component,
  rather than a separate notification design. Errors remain readable longer
  than routine informational feedback.
- Controls use semantic buttons and labels, visible keyboard focus and at least
  44-point/pixel primary touch targets. Modal flows contain keyboard focus and
  provide a clear completion/cancel action. Loading, empty data, stale/failed
  reads and authentication failures must remain distinguishable.
- Sound/haptics supplement visible outcomes. They must not change or hide a
  provider result, and success audio must never play merely because a request
  was sent. Respect reduced motion and native semantic appearance.

## Delivery and UI verification checkpoint

The interrupted work was resumed on `feature/gate-delivery-ux`. Product commit
`6c82f57` was pushed with a clean tree before the existing Cloudflare deployment
was updated; migration `0012_delivery_guest_access.sql` applied successfully.
No deployment identity, endpoint or secret was changed or copied into source.
The iOS Free build was installed wirelessly on the selected phone, launched and
checked through a short attached console session without observed crash markers.

- Web: 79 tests pass, lint passes, Node and Worker builds pass. Real browser
  checks with loopback-only fake doors cover owner selection/creation, guest
  multi-entrance opening, independent quota exhaustion, revocation and audit.
  The guest narrow layout has no horizontal overflow; four modules switch
  correctly with no observed console warnings/errors in the exercised path.
- iOS: the signed simulator integration test passes the success/failure,
  delivery and four-module flow. Resource headings use a single semantic title
  component and the gate uses native inset-grouped sections like other modules.
  Light and dark gate screenshots and the lock title were inspected.
- Online: the public guest page renders and the owner guest-grants route
  responds with its expected device-authorization error without credentials,
  replacing the previous missing-route response. The owner Web origin retains
  its existing identity-proxy login boundary. Its authenticated production
  session and real opening were not exercised; the phone mirror was locked.
- Tasks 1 and 3 still lack authorized boundary samples; task 2 still lacks
  evidence for replacement choice/ordering. Full paid-team signing and
  automatic delivery-chat sending remain unverified. These limits are not
  resolved by the current deployment.

### Selectable validity and configuration reuse

Owner Web and iOS provide a stepped 1–3 hour slider (30-minute steps, default
1.5 hours). Creating a link keeps the form selection; every persisted grant also
provides one-tap regeneration for a later visit, including expired/revoked
records. The server revalidates every selected door, copies entrance grouping
and duration, and issues a new secret with fresh expiry and the configured uses per door.
Existing links retain their own state; no local resource cache or template table
is added. Tests cover all five durations, invalid intervals, independent tokens,
revoked-template reuse and refusal when a selected door is no longer available.
The signed simulator flow covers duration selection and one-tap regeneration;
loopback browser checks cover bounds, defaults, retained selections and reuse.

### Temporary gate experience

The product name is “临时门禁”. Creation, the copy-link result and saved records
are separate screens. Each door gets a 1–5 use control, default 2. Only the
server's formal entrance classification offers “加入大门一起开”; unit/building
doors remain independent. Records label expiry and remaining/allowed uses,
provide active-link copying and regeneration, and reveal activity in a plain
DisclosureGroup/details section. System sharing is omitted.

The visitor page is titled “开门” and shows only door names on large buttons,
with concise outcome messages below all controls so opening never shifts them. Its API projection omits expiry, quotas and
grouped door identities,
not merely their rendered labels. Link secrets remain encrypted for repeated
owner copying; no plaintext secret is stored in a resource cache or owner list.

In iOS, gate, dryer and lock actions are distinct native styled buttons outside
information lists. Vehicle measurements use the same resource title,
semantic panels and spacing; settings retain native forms. Shared semantic notices sit outside action rows;
reduced-motion
settings suppress the dryer clock blink and visitor spinner animation. Native
navigation, sheets, disclosure and steppers provide standard interaction.

Dryer Live Activity synchronization now runs at the app foreground level rather
than depending on visiting the dryer page. It recovers existing activities and
immediately dismisses completed ones, with compact estimated finish/progress.
Free cannot observe external changes while closed; Full push-to-start remains
outstanding and requires paid capability validation. The dryer's unavailable
update timestamp is omitted on both clients.
