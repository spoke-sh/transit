# Versioning and hard cutovers

Before Transit 1.0, every Transit-owned protocol has one supported definition,
named **v1**. Breaking changes replace that definition in a hard cutover. There
is no concurrent support for older definitions, deprecation window, fallback
decoder or compatibility route. This keeps implementation, verification and
documentation focused on the same current behavior.

## Scope

The policy covers native commands and HTTP envelopes, state and query contracts,
Station messages, serving and reactive bindings, installation/bootstrap schemas,
configuration formats, saved-operation formats and language-neutral ABIs.
Transit-owned version fields, signature domains, routes, file names and generated
declarations must agree with their owning v1 contract.

Upstream standards keep their own identifiers: HTTP/2, OpenAPI, AsyncAPI, Arrow,
Flight, ADBC and provider formats are not renumbered. Package and release versions
identify software artifacts. Application schema revisions, resource revisions,
ownership generations, sequence numbers and permission epochs retain their
domain meanings; they are not protocol generations.

## Software releases

Transit-owned runtime, library, SDK and chart packages share one release version.
The repository's `VERSION` file is the source of truth; the current baseline is
`0.0.1`. Package-manager manifests and exact internal dependency pins mirror it.
Upstream dependencies retain their own versions. This version identifies the
software release set; the current-v1 definition remains the compatibility gate.

`transit --version` reports the release version, full Git commit and CLI contract:

```text
Transit 0.0.1 (git 0123456789abcdef0123456789abcdef01234567; CLI contract 1)
```

A `-dirty` suffix on the commit indicates tracked modifications or untracked
source at build configuration time. Source archives without Git report `unknown`
unless the builder supplies provenance. These fields are compiled into the
executable: running the command needs neither Git nor the source checkout.
They identify source; they are not cryptographic attestations.

Build tooling accepts `-Dsource-revision=<full-sha>` (or `<full-sha>-dirty`) for
source archives and isolated builders. Nix passes its flake revision because its
filtered source excludes `.git`. Missing Nix provenance remains `unknown`.
Explicit metadata is a builder assertion, not independent verification.

Release tags have the exact form `vMAJOR.MINOR.PATCH`, matching `VERSION` at that
commit. CI rejects mismatched tags, package version drift and dirty tag builds.
Stable releases use three-part versions. Nightly distribution derives
`<VERSION>-nightly.YYYYMMDD.g<12-character-sha>` from a clean source revision.
Its immutable tag is `nightly-YYYYMMDD-g<12-character-sha>`; the full SHA and
contract definition remain in every artifact manifest. The release identity also
records package-native versions: Python uses `<VERSION>.devYYYYMMDD+g<sha>`,
Ruby uses `<VERSION>.nightly.YYYYMMDD.g<sha>`, and Zig uses
`<VERSION>-dev.g<sha>` to fit its 32-byte manifest limit. Zig's archive name and
release manifest retain the full nightly identity, including its date. The other
SDK packages use the SemVer prerelease. Exact internal pins and embedded loader expectations
follow that mapping in isolated packaging inputs. The source manifests retain
`VERSION`; nightly packaging does not commit daily version changes. Use patch
increments for compatible corrections and minor increments for additions or
incompatible pre-1.0 changes. A release increment never replaces a required
contract-definition cutover. Contributor steps live in the
[build guide](../../../build/README.md#changing-the-release-version).

## Compatibility between builds

The v1 label names the current contract; it does not promise that two pre-1.0
builds interoperate. Deploy clients, SDKs, workers and services from a matching
source revision or an explicitly verified release set. Their compatibility checks
must distinguish incompatible contract definitions even when both are called v1.
Do not infer compatibility from a shared version number or successful JSON parsing.

A cutover updates all affected producers and consumers together. Mixed old/new
deployments and rolling upgrades across an incompatible definition are unsupported.
Reject incompatible peers and artifacts before mutation, disclosure or external
dispatch. Canonical bytes, signing fixtures and generated schemas change with
their implementation owners.

## Durable data and pending operations

A hard cutover does not authorize deletion or reinterpretation of accepted work.
Old histories, checkpoints, saved signed requests, cursors and installation
records require an explicit compatibility decision. Never re-sign an uncertain
operation as a new request, reset its sequence, replay an effect or restore
authority from an older snapshot to make an upgrade succeed.

If a format is incompatible, refuse to open it. Preserve the original data and
recovery material. Operators resolve pending work with its matching build and
choose an explicitly supported offline conversion or a separately initialized
installation. A converter requires its own contract and proof; the policy does
not supply one or permit automatic reset. Starting a fresh installation is an
explicit operator action, not an upgrade fallback.

## Completing a cutover

Remove superseded code, public exports, routes, configuration switches, schemas,
fixtures and tests that exist only to support the old definition. Move required
consumers to the current implementation. Preserve regression coverage for
authority, fencing, exact retry, recovery, bounded memory and current permissions;
add rejection cases for incompatible inputs and stored data.

Current guides, exact contracts, examples, generated descriptions and site
navigation document only the supported definition. Git history and dated internal
reviews preserve earlier designs and proof results. Historical passing results
do not qualify the replacement; record newly executed evidence with the cutover.

## Current native definition

The current shared definition is
`1619884454d8908ff5221b0d8df09e8ff654dcdfda1c2cc369e1ac34adb53292`.
Workspace bundles admit KV and Table sources. Document revision sources use
signed direct partition reads. A requester can sign a registered SELECT over a Table, KV prefix or Document
revision and recover the original Queue append from its saved publication. A single-revision Document read can bind its
acquisition to an observed head.
SQL result observations carry the original revision receipt. Retained result
heads record the execution failure on the original signed input
basis, including an invalid list expansion. Retained Document jobs bind the list path and field selectors. Relative cursors authenticate the selected map assignment on the original revision.
Query admission records each source's policy objects before acquiring its pin.
The KV hold response binds its eligibility observation to those objects.
This definition binds each local installation to its original database audience
and independently retained scope resource. The installation journal must carry
both database receipts before it can publish a direct catalog.

The installation records the maintenance and optional process delivery grant
receipts. Registered finite queries retain ordered source commitments and
bound relational operands under this same definition.

Named Documents use the partitioned collection catalog,
including their DDL originals, grant registration, partition genesis and data
receipts. Earlier writer-backed catalog records and initialization markers
require the executable that accepted them.


The native Station host and its callers exchange this definition before working with
a scoped behavior. The public C interface uses the signed catalog handle for each
behavior. A port with a missing or foreign definition rejects work before dispatch.

This revision binds native Document row statements, transaction read observations,
SQL read recovery slots, the Document row representation, durable key index,
retained collection schema and direct application revision guards. It binds ordered Document query selectors to the fields of the sealed row schema.
For registered SQL capture, it binds typed operands to a saved Fuze plan,
the Table or Document source grant, and the original pin and enqueue identities.
Retained result status uses a distinct signed action and preserves terminal rejection evidence.
It binds three-way merges to their retained inputs and preserves
checkpoint, replica and mutation identity when reading an earlier revision.
It also binds causal list and text edits, the immutable sequence index,
and signed nested continuations to the accepted Document revision. It covers
the registered SOURCE original and its installed importer, alongside Station's
transactional Document participant, activation, and input claim.
Earlier saved requests, cursors, result envelopes and stores require their
matching runtime for recovery.

The catalog authorization profile requires a distinct native Document domain
for tree inspection, reading, mutation and checkpointing. A saved installation
with an earlier definition needs its matching runtime to recover accepted work.

This definition includes bounded atomic row collections, loop continuation frames
and cumulative read counters. Earlier application declarations and saved
continuations require their original build; no default collection state or
implicit conversion is supplied. See the [bounded iteration contract](../../../contracts/APPLICATION_PROGRAM_V1.md#bounded-many-row-reads-and-iteration).

It also includes committed Queue effect admission, its permanent native
source mapping, signed lookup and current-authorized installed verification.
Transactional effect observations do not deliver legacy native mailbox inputs.
Earlier native histories, stored requests and generated clients require their
matching build; no decoder upgrade or data reset is implied.

It also binds optional authority-fenced `Transaction.Origin` provenance
on execution-guarded transactional Stream and Queue batch evidence (`LOGEVID1`)
and row read surfaces (`DirectQueue.Row` and `DirectStream.Row`), while keeping
direct non-transactional appends and unguarded transactions explicitly null. It
also binds multi-schema ordered `ApplicationProgram` declarations and
`ApplicationBinding` resource descriptors (optional `schema` qualification on
programs, instructions, controls and cross-schema dependencies, plus typed
`UUID`/`TIMESTAMP`/binary program literals) together with multi-schema
`transit_table_basis_v1` migration bases (`schemas` and per-table `schema`
bindings), the native storage owner, optional immutable object tier, required
nullable tier observations and removal of Ursula configuration. Retired remote
generations retain permanent empty envelopes that fence delayed PUTs.
Retained
WAL, allocation inventories, upload progress and namespace identities remain
mandatory; a bucket alone cannot restore accepted work. This is a hard cutover
without automatic data conversion. It also binds the server-owned node, with no standalone node override
or basename dispatch, alongside server-owned Station declarations, signed
installation fields, bootstrap principal bindings and service status. Node
artifact hashes still bind the role, embedded mode and executable bytes. Earlier
installations and saved requests require their matching build; this cutover does
not convert retained histories or reassign accepted observer identities.

The application foundation combines typed KV fields, capability values, native
browser bindings, ordered program and original-effect records, composed request
fences, current connector indexes, optional immutable transaction deadlines and
native execution conditions with aggregate storage admission. Guarded original
transactions support current-authority recovery by a replacement principal.
All matching callers, generated bindings and
signing fixtures use this definition. Earlier definitions reject before opening
retained state or admitting work; there is no fallback decoder or automatic
conversion. A nullable transaction deadline is mandatory in the current wire
shape, and missing persisted fields do not acquire current defaults.

These components do not enable complete SQL application installation or the
declared browser journey; see the [application interfaces](applications.md).

Owned SOURCE capture staging adds mandatory capture ownership to saved Catalog
progress. Missing ownership fields and earlier definitions reject; old accepted
work must be resolved with its matching build. The cutover does not reset data
or enable SOURCE activation.
It binds dedicated CONNECTION/SOURCE declarations, mandatory distinct native
authority domains, Catalog connector entries and paged writer ownership,
immutable source artifacts, original control receipts and typed SQL connector
completion. SQL database bindings also commit the explicitly configured source
executor. Earlier installations and saved requests reject before interpretation;
new fields never acquire inferred defaults in stored Catalog records.
It binds typed relational scalar programs, grouping and ordering keys, checked
decimal aggregation, post-aggregation sort progress and ascending DATAFLOW
revision page links. Earlier plans, checkpoints and result records require a
hard cutover; their bytes are never interpreted using the replacement semantics.
It binds explicit binary Stream assignment/progress descriptors, authenticated
grouped SQL completion intervals and recorded native group/offset/read/MAC
refusals.
It requires a mandatory nullable `staged` field in client-token progress and
binds the `CPR1` owned-progress envelope and signed `client_progress.advance`
operation. Reservation precedes byte creation; readiness replaces the current
record, and collection preserves current/candidate references at its cut.
Older progress cannot acquire inferred ownership through a default field.
It also binds an explicit nullable parent head in immutable Table branch creation,
independent retained-pin copying and accepted fork ancestry, as well as
non-delegated current snapshot pin capture under an explicit Table
interpretation and multi-row `DFP1` managed Table result pages (`sequence`,
`first_ordinal`, `previous` and bounded `rows`) with per-page batched output
staging. It also binds immutable-branch discovery and the persisted `retiring`/`retired`
lifecycle, preserving successful creation receipts while closing read access
and releasing retention. The earlier shared definition rejects before saved
requests or stored progress are interpreted; no implicit conversion is supplied.
It also includes original Queue-renewal result selections, bounded descriptor
pages and one-row completion evidence across native, SQL and caller boundaries.
The frozen settlement projection admits only a receipt handle.
It requires the catalog's paged transaction-record inventory and the `TXR1`
owned result envelope. Managed pages/manifests bind their original transaction;
earlier catalog roots and saved result formats reject without inferred ownership
or a compatibility fallback. Closed aborts retain their identity evidence while
physical candidate cleanup becomes eligible.

It adds canonical range/multirange and unboxed vector values, their logical
Arrow layouts, and mandatory neutral column semantics. Schema/layout identities
bind decimal rounding, vector metrics, actual pinned TZif artifacts and reserved
spatial metadata. Old logical definitions and the former type-error kind IDs
reject at their enclosing definition boundary. It binds historical catalog acquisition and release progress, immutable catalog
selectors, and catalog-aware read fingerprints and SQL observation provenance.
It persists CHECK and staged foreign-key integrity, exact parent definitions,
column dependency indices and original-operation cleanup progress, including the
`finalizing` DDL observation. It also admits CP037 PAD SPACE and CP1047 NO PAD as distinct Table collations across
schemas, SQL, query plans and language bindings. The Table schema definition is
`transit.table.schema.v1.2026-11-01.spatial-reference`; earlier schemas and shared definitions
reject before execution. Existing CP037 NO PAD comparison is unchanged.

Catalog roots also require the accepted interpretation index. Historical
directories and acquisition progress count metadata definitions separately from
Table pins; retained views, graph mappings and foreign decoders bind exact
artifacts and dependencies. Earlier roots and host descriptions cannot synthesize
those fields. Retained branch records use `TBR1`, separate from browser `BRC1`;
the former shared record tag is rejected under this definition.

It also includes managed Table computation declarations and controls, offline
Document Profiles and compact string execution. Managed dependency records have
a distinct tag from Table constraints and versioned catalog interpretations.
Both former branch definitions reject before stored work is interpreted.

It also binds direct KV, mixed state/log transactions and frozen Stream/Queue
declaration intents together with retained Table branches and installed worker
rotation. Catalog roots require branch identity, name and retention-owner
directories; typed branch operations share the original client-token decision
owner. Installation records require per-worker enrollment receipts and the last
accepted public key. Restart conditionally rotates that key and ownership
without re-granting permissions. Earlier installations cannot synthesize these
fields and reject before starting authority.

The current definition also requires explicit causal/ordered layout and node/part
counts in persisted logical Document descriptors. Earlier descriptors cannot
default to either layout. Ordered requests, raw parts, tree metadata and retained
cursors share the current definition; no old data is silently converted or reset.

This definition also integrates managed-computation operation identities, logical
Document storage, and compact string results. Managed computations and database
workloads have distinct SQL operation tags; a saved identifier from an earlier
build cannot be reinterpreted as the other operation kind.

Completed managed Table revisions retain a manifest, original transaction cut,
schema and immutable result pages. Guarded result records enforce current source,
output and control reads in the catalog, including direct raw reads. Earlier
revision-key contents and unguarded result formats reject under this definition;
no historical manifest or read authority is inferred. These formats use the same
current definition as retained catalogs and the current column semantics.

Frozen workload projections include binary Queue lease receipts. Queue ACK
retains the original exact lease, while its preparation metadata can describe a
later declaration of the same stable object. This control-only binding differs
from the exact-interpretation rule for appends, consumption and acquisition.
The current definition replaces both the stored projection-field vocabulary and
saved control-request validation together; earlier saved bodies and receipts
cannot acquire these semantics implicitly.

Stream/Queue workload outcomes include partition-owned terminal closures with a
mandatory original binding, recorded position and cancellation/refusal reason.
Native cancellation, mutation, wait and lookup share that identity. Earlier
receipt shapes and stored definitions reject before execution; no missing
closure field or old success-only profile is inferred. Generated consumers and
independent signing fixtures use the same current definition.

Caller tokens can also select a mandatory complete workload reference: its exact
source declaration, canonical native binding and account-scoped saved body.
Settlement verifies the original partition-owned terminal outcome through the
normal recovery and current-authorization gates. Catalog storage traversal roots
accepted workload bodies and source declarations. These stored token and graph
variants require the same current definition; no older artifact gains them by
default.

Saved workload bodies require an explicit nullable projection. A present plan
binds the exact native operation, ordered column/metadata layout and frozen
schema, including semantic descriptors. Missing projection fields in earlier
bodies reject rather than acquiring an inferred result shape.

SQL result codecs include original workload observation and terminal coverage
shapes. The binary result header requires an explicit workload-evidence byte
length; ordinary results encode zero. Workload terminals carry their original
intent and exact native position separately from output row count. The
replacement definition rejects earlier frame layouts before interpretation.
SQL operation messages also distinguish workload command completion from retained
rows and carry original native receipt/closure evidence. The session service can
inspect/recover these tokens and open their frozen projections. SQL append,
positional consumption, routed claim, ACK/NACK and renewal admission use these
shared workload operations. Missing native evidence cannot establish a terminal
workload operation.

The signed direct service also exposes original workload result opening and
paging. Mandatory references bind the frozen intent, accepted selection and
delivery limits; positions retain the same original append, consume, claim or
renewal.
These messages never repeat a mutation or implicitly release its retained read
dependency. Earlier result definitions reject rather than acquiring inferred
selection or completion fields.

Transaction references also require an explicit purpose. Protected exhausted-Queue
transfers retain their original paired request and use the ordinary workspace,
decision and cleanup owner. Catalog roots require permanent source-binding and
pending-recovery directories. Earlier roots and transaction references reject;
missing purpose or directories never default to ordinary work or empty indexes.

Caller-token records now carry an explicit log-declaration reference and its
account-scoped immutable body. The saved body requires the current definition;
schema, policy, limits and original operation cannot be reconstructed from a
current name. Shared statement commands distinguish Stream/Queue declarations,
and terminal projections verify their original kind and namespace. Older token
records and result definitions are rejected rather than reinterpreted.
Log partition records and recovery baselines require explicit logical-change,
transaction-pin and preparation-reference fields. Immutable transaction sources
bind the exact old root and original begin identity; earlier log roots cannot
acquire these fields from current defaults. Log preparations now bind exact
predecessor/successor roots and action directories; commit/abort records resolve
only an actual shared decision. Earlier root and preparation formats reject.
The public catalog accepts explicit Stream/Queue partition read dependencies
and private append/offset/ACK statements under the common-cut and original-decision
lifecycle. Workspace and savepoint records require their log action directory;
pending and completed statements distinguish state and log work. Permanent log
operation reservations bind the complete frozen request. Earlier builds that
cannot interpret that accepted work reject under the replaced definition.

Queue items and lease observations require explicit nullable `blocked_after_ms`;
blocked items retain the accepted exhaustion time without a current-clock default.
Transaction log work adds paired terminal-transfer actions and source receipts.
The source and destination share one statement and common decision; source
terminalization cannot be replayed as a standalone operation. Permanent log
reservations require an operation-specific observation digest, including the
destination append's identity. Earlier workspaces, operation reservations and
Queue formats reject under this definition rather than acquiring these semantics.

Catalog intents require an explicit Table/KV kind. Named KV uses database-owned
partitions, typed direct requests and KV policy; the native resource declaration
and initialization marker accept Document only. Earlier named KV artifacts,
requests and marker kinds are rejected, without adoption or fallback decoding.
Native private Station state retains its own resource contract. Typed transaction
staging now accepts KV batches and KV reads require a nullable private-workspace
field. Earlier stored intents and responses reject under this definition.

Transaction selection, kind-specific guards, prepared evidence and paged
directory keys now bind logical owner partitions. Stream/Queue actions share one
preparation per partition. Storage components implement their preparation and
resolution; public transaction execution accepts Table/KV mutations and
Stream/Queue append, offset and ACK work with their retained read dependencies.
Browser placement, retained configuration and typed request resources remain
definition-bound. Earlier
checkpoints, signed requests and histories reject rather than being silently
extended or interpreted with new defaults. Preserve old storage and resolve
accepted work with its matching build. This change provides no in-place import
of an earlier definition. Replacements of the same current definition retain
sessions, declarations and one-use claims when their storage and keys persist.


Client-token receipts require an explicit nullable coordination partition.
Transaction begin acceptance reserves that partition in the same Catalog record
as its original token. Earlier receipts cannot acquire a default owner; they
reject under the replaced shared definition. Preserve their histories and resolve
uncertain work with the matching build before choosing a fresh installation.

The current catalog root requires a durable client-token directory and its
accepted-binding count. The shared definition changes with this stored layout;
earlier catalog roots, installations, saved requests and generated bindings
reject without synthesizing an empty directory. Preserve old data and resolve
pending operations with the matching build before an explicitly chosen fresh
installation. No automatic conversion is provided.

The shared definition binds local WAL directory and partition metadata, every
WAL frame, segment footer, deletion vector and Table manifest. It also binds
keyless segment ordering by stable row identity. Table acceptance roots require
exact immutable declarations, separate row-schema fingerprints, retirement and
monotonic segment identities. Name revisions cannot substitute for row-schema
revisions. Earlier roots missing these fields reject without a default or reset. Readers reject missing or
foreign artifact definitions before interpretation. The local disk owner rejects its earlier unmarked layout and missing
or foreign definitions. It does not convert old logs. Preserve them with their
matching build before an explicitly chosen fresh installation or a separately
qualified converter. The default local installation uses the native local owner;
backend selection does not establish compatibility with an earlier definition.

The current definition uses Transit domains for immutable payload locations and
Substrate resource/workload identities. It requires matching node, client, SDK,
controller and launcher builds. Older installations and saved operations reject
before their stored identities can be reinterpreted. Finish uncertain work with
its matching build before choosing a fresh installation; no automatic data reset
or migration is performed.

The native service, authority, shared client and Station use the paged v1
implementation. Native command and query routes are `/v1/command` and `/v1/query`.
The [native reference](native.md) and [service contract](../../../contracts/SERVICE_V1.md)
identify their owning specifications. Retained artifacts from incompatible
builds require the recovery procedure above.

The native contract carries an opaque `definition` identifier in canonical
signed requests and queries, query responses, persisted authority heads and
saved-operation envelopes. Local installation records and the launchers'
installation, candidate and selected-artifact records also require it. The
current identifier is exported as `x-transit.definition` in the
[generated schema](../../../contracts/transit-v1.schema.json), from the shared
protocol type. Unsupported identifiers reject; stored heads and saved requests
without one reject before use. Signed bytes from an older definition cannot
authenticate as the current definition.

Generated ABI contracts carry the same identifier. Native SDK loaders compare
it through the ABI definition-check export; port adapters validate the required
definition in their capability response. A missing export or incompatible
capability response fails loading. Replace the identifier whenever an
incompatible wire, ABI or stored framework definition changes, including changes
that retain the same fields but alter their meaning. It is a compatibility token,
not an automatically computed source hash or a substitute for verification.

Authorization operation records retain the original admission public key and
canonical request digest. Recovery requires both fields; records from earlier
definitions cannot acquire admission identity from the current credential.

The current definition separates browser control records (`BRC1`) from retained
Table branch records (`TBR1`). The earlier shared tag made the branch record
protection reject browser declaration/session writes. Generic branch record
access remains refused; the correction does not weaken that policy. Definitions
`82d06193f789b53ed2a0c6bf391f8870f4a0b7a5c954ecfb616e11f33de48efc`
and `04cd820c132773e6cd69e1d4174f1dff012f8e0f286a82dc35512327a252c6d6`
are rejected. Preserve their installations and matching binaries for recovery;
no offline conversion or reinterpretation of old branch records is supplied.

The current definition includes direct Table acceptance, immutable schema and
metadata identities, CREATE/ALTER/DROP lifecycle, exact typed DML recovery,
compact immutable index nodes and saved direct intents. It binds retained query
sources to independent Table cuts and native computation progress. General
catalog callers use the direct owner; the former actor-backed catalog service,
query-host catalog role and mediation schema are removed. Private Station Table
helpers keep their separate native-turn semantics.

Matching node, worker, CLI and SDK builds are required. Earlier actor-backed
catalogs, saved commands and retained query bundles are incompatible. No automatic
converter, fallback decoder or installation reset is supplied. Recover earlier
pending work with its matching build before an explicit cutover.

This definition also requires explicit directory publication intents, claims and
commit records for installation, SQL enrollment and applications. Earlier records
and unjournaled staging directories are not adopted. The local configuration
checkpoint includes the startup policy registry. Installations from before this
definition are rejected; automatic first startup applies only to absent paths
and never converts retained history. Existing empty directories are refused.
Keep existing installations with their matching artifacts, or deliberately select
a separate new installation directory.

Station query delivery includes authenticated typed terminal failures, distinct
from complete or partial Arrow results. The native handler input ABI includes
that failure value. Earlier handler libraries and port contracts reject at
loading or capability validation; application callback compatibility is not
established by sharing a language-level class name.

Finite query plans retain their own mandatory plan-definition identifier, owned
output names, Boolean programs and value-count progress. Publication identity
includes domain, namespace and record ID. These unchanged contracts remain part
of the current shared definition; an identifier does not bypass any of their
individual validation, recovery or authorization checks.

The current definition also requires typed assistance coverage and context status
in SQL session replies and shared query assistance. Matching console, service and
query-client builds are required. Missing fields or an earlier definition reject;
a short candidate list alone never establishes complete matching coverage.

The current Table definition uses the paged acceptance owner. The standalone
row-delta memtable, catalog composition and materializing segment scan are
removed, including the `TRDL` payload interpretation. This is a shared-definition
cutover: earlier WAL directories, frames, stored artifacts and callers reject,
including those produced by the earlier paged owner. Their original bytes remain
intact. Finish pending work with its matching build; no converter or automatic
installation reset is supplied.

## Current artifact inventory

The current definition covers the following stored and caller interpretation.
Each owner still validates its own framing, digests, identities and permissions;
matching the shared definition alone is insufficient.

| Artifact family | Current interpretation and owning contract |
| --- | --- |
| Native requests, authority and caller ABI | Signed command/query envelopes, saved requests, admission identity, authority heads, generated ABI declarations and port capabilities retain one matching definition. See the [native contract](../../../contracts/TRANSIT_V1.md) and [caller boundary](callers.md#language-neutral-boundary). |
| Local WAL, objects and native recovery | Directory/owner markers, WAL frames, object envelopes and native page/block references bind the shared definition. The accepted native WAL root includes policy, resource state, input progress, outputs and effect/retry evidence. See the [storage contract](../../../contracts/TRANSIT_STORAGE_V1.md#native-authority-on-local-storage). |
| Table storage and interpretation | Acceptance records, immutable declarations, row-schema fingerprints, index nodes, `.tseg`/`.tdel` objects and manifests bind exact interpretation. Logical types, physical codecs and collations remain distinct. See the [Table schema](../../../contracts/TABLE_SCHEMA_V1.md) and [storage formats](../../../contracts/TRANSIT_STORAGE_V1.md). |
| Direct operations and catalog lifecycle | Frozen intents, operation claims, DDL reservations, partition initialization and dependency records retain exact object/definition identities and accepted outcomes. See the [direct Table](../../../contracts/DIRECT_TABLE_V1.md) and [declarative catalog](../../../contracts/DECLARATIVE_CATALOG_V1.md) contracts. |
| Retained sources and logical history | Durable Table pins, accepted WAL frontiers, independent source vectors and saved history-reader positions preserve their original basis across restart. See [snapshot coverage](../../../contracts/DATA_LIFECYCLE_V1.md) and [retained reads](../../../contracts/DIRECT_TABLE_V1.md#retained-reads-and-binary-payloads). |
| Computation and result records | Saved direct sources, native progress, captured/maintained results, exchange records and named attribution use the current owners and exact source/result evidence. See the [relational](../../../contracts/RELATIONAL_V1.md), [exchange](../../../contracts/RELATIONAL_EXCHANGE_V1.md) and [named computation](../../../contracts/NAMED_RELATIONAL_V1.md) contracts. |
| SQL and reactive callers | Saved commands, preparation/recovery, binary result columns and completion evidence, result references, assistance coverage and Follow controls require matching service and caller contracts. Native SQL result bodies use TSR1 framing; JSON result batches reject. See [SQL sessions](../../../contracts/SQL_SESSION_V1.md) and [reactive clients](../../../contracts/REACTIVE_CLIENT_V1.md). |
| Installation and deployment | Local installation/configuration checkpoints, startup policy, selected artifacts and launcher records reject incompatible retained installations. See [installation](../../../contracts/APPLICATION_INSTALLATION_V1.md). |
| Logical values and Arrow layouts | Existing logical descriptors and Arrow metadata keep their own mandatory identifiers and validation. The direct-owner cutover does not redefine upstream Arrow IPC or add a general encoded-array layout. See [logical Arrow](../../../contracts/FUZE_ARROW_V1.md) and [Arrow interfaces](arrow.md). |

Cross-Table transaction decisions and catalog-consistent snapshot acquisition,
additional native checkpoint representations, general changefeed consumer formats
and new encoded-array layouts require their own definition review before use.
They are not admitted merely because a current artifact contains an identity or
position field. An incompatible extension replaces the shared definition and
its affected owning formats, consumers and fixtures together.

The current cutover also requires Stream settlement progress as either an
exhausted cursor or two authenticated interval boundaries. Native requests,
stored outcomes and transaction actions retain that proof. Workload page
requests require a per-page row budget; SQL workload observations require an
explicit nullable logical limit. Partial native coverage can complete SQL output
only at that frozen limit. Older cursor-only settlement records and missing
budget/limit fields reject; no compatibility value is inferred.
