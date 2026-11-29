# Local application installation v1

This contract defines local installation, management and worker bootstrap for
separately compiled Zig applications on Linux. Public values live in
`transit_client.Application`. The generated structural
schema and semantic validation must agree; declarations are not authority.
See the [generated schema](application-installation-v1.schema.json) and
[shared signing fixture](application-installation-v1.fixture.json).

## Placement and identities

The supervisor runs trusted local Linux processes with separately compiled Zig workers.
JSON configuration, management and bootstrap values are language neutral. Worker
adapters for other languages are unsupported. There is no shell, source
compiler, hot loader or downstream supervisor in the running neighborhood.

The realm installation pins its Transit/provider artifacts independently from
application artifacts. Each application has one stable name and declaration;
roles and resources have application-scoped names resolving to retained native
PIDs and resource IDs. Installer, worker and application caller identities remain
separate. Role contract, artifact/configuration revision, ownership generation,
application data epoch and interface revision are distinct coordinates.

A declaration has version 1, application, roles, resources, callers and optional
initialization messages. It contains at most eight roles, sixteen resources,
eight callers and sixteen initialization messages. Role order is dependency order;
unknown, duplicate or forward dependencies reject before effects. Each role names
its compatibility contract, absolute executable path and SHA-256, bounded UTF-8
opaque configuration, and named resource associations with explicit permission
masks. Only the declared writer may request resource-write permission. Associations
never imply permission independently of those grants. Each native turn still
mutates at most one resource with four mutations.

Callers may receive inspection and optional sending to exactly one declared role,
plus explicit resource inspection/read access. An inspector has no send target.
Only the trusted installer can change physical application deployment. Ordinary
application callers cannot provision principals, change grants or replace workers.
Initialization payloads are complete application-owned Station frames sent by
an authorized declared caller. Transit does not decode their domain meaning.

The application-enabled local neighborhood's dedicated courier selects all
pending recorded outputs in its realm, including self-messages and messages to
newly installed PIDs. It uses bounded public output pages and its existing native
inspection/delivery/send grants. No role gains delivery or resource authority from
being installed. The courier retains exact signed pending delivery requests across
temporary transport failures; it does not synthesize application inputs or domain
completion from physical readiness.

Names contain 1–64 ASCII letters/digits, underscore or hyphen, beginning with a
letter/digit. Paths are at most 4096 bytes; configuration is at most 8192 UTF-8
bytes per role and the complete management value has a finite encoded-byte bound.
Credentials remain file references; executable/configuration hashes are not proof
that application computation is compatible or honest.

## Board inspection extension

Declaration version 1 supports at most sixteen explicit `inspection`
entries, each naming a declared resource and metadata/read permissions (1–3).
Only bits 1 and 2 are allowed; zero, duplicates and undeclared resources reject.
These entries authorize the local manager to provision its dedicated Board
principal's resource grants once, using the same exact native operation/receipt
journal. They do not enable browser queries or operator actions. A headless
installation can defer these grants until the retained Board principal exists.
Completed grants are never reissued by worker replacement or manager restart.

The declaration always serializes `inspection` after `initialize`, including an
empty list. Its signatures and retained digests use this current definition.
Managers, declarations, worker bootstrap and caller exports are v1; previous
encodings are not accepted through a fallback decoder. Persisted installation
records require the native contract definition identifier before any provider
work can resume.

## Station service registration

The declaration always serializes `station` after `inspection`, including an
empty list. This changes canonical installation signatures and the shared current
native definition. Earlier declarations and retained records require their original
build; no missing persisted definition is defaulted to the current one.

`station` contains at most eight uniquely named services. Each has `name`, `mode`
(`observe` or `lifecycle`), a catalog `audience`, one to four `watches`,
`interval_ms` (default 100) and `request_timeout_ms` (default 2000). Both
time budgets accept 1–60000 ms. A timer watch names an exact Queue partition.
A child watch names the supervisor and child worker roles, the supervisor state
KV definition and the child control KV definition. An observer also supplies
the supervisor inbox Queue partition. All objects in that watch share its
catalog scope and branch. A lifecycle service watches one installed child PID.

The manager resolves role names after the native spawn receipts settle. Each
service gets its own retained principal. Observers receive native inspection
(16). Lifecycle services receive inspection and administration (17) scoped to
the child PID. The database policy owner grants data access separately.
Status exposes the allocated principals, read refusals and pending readiness
during initial provisioning. Workers start after the service group passes its
signed access and runner readiness checks. A subsequent access loss withdraws
readiness and persists the application failure across restart.

Bootstrap `services` binds names to principals. Status `services` contains
name, principal, mode, ready, completed_passes and optional error_name. A
local retry joins the old worker and its dependents. The acknowledgement binds
the service boot, native PID and generation, and the failure recorded in the
actor control KV. The lifecycle service rechecks the durable supervisor intent
and its current grants before advancing the generation. Exhaustion retains
the original Queue input and PID.

## Management authentication and recovery

Management uses a separate local endpoint and explicit private connection file.
A request names version, installation identity, realm, principal, operation and
one install, replace, status or connect command. `Signed` contains that request,
a public key, native signed identity query and an Ed25519 signature over SHA-256
of `transit.application.v1\0` followed by canonical typed JSON request bytes.
Canonical bytes use declared field order, compact JSON, explicit default/null
fields, decimal integers, UTF-8 strings and numeric arrays for fixed byte arrays.
Union values have exactly one tag field; void payloads are empty objects.
Other object-key ordering is accepted on input, then normalized by typed parsing.
The fixture is checked independently with Python SHA-256 and OpenSSL Ed25519.
The native identity query must name the same realm/principal and verify against
the same public key. The host submits it to current Transit authority before
acting; local cryptographic verification alone never establishes current rights.
The host additionally enforces installer versus application-inspector scope.

The caller freezes a signed mutation before dispatch and retains it across an
unknown response. An operation identity cannot be reused for a changed body.
Repeated installation with the same complete declaration attaches to its existing
identities; a conflicting declaration fails. Replacement names the exact prior
role revision and unchanged compatibility contract. It cannot change resources,
associations, caller grants or unrelated roles. Automatic source rebuild and
neighborhood artifact upgrades are outside this contract.

The manager persists each native signed operation before dispatch and each
accepted receipt before deriving identifiers or advancing provisioning. Private checkpoints
are bounded at 256 KiB per application; public requests/replies at 64 KiB; receipt/revision history grows on disk and is read in
bounded pages. A local accepted management intent is not a native provisioning
receipt or evidence of worker readiness. Local records never override current
native permission, process lifetime or ownership.

`create_principal` refuses existing subjects. Subsequent activations use
`rotate_worker`: a fresh key and ownership generation commit together while
preserving current resource permissions and request sequence. Root-only rotation
checks the old key, generation, PID scope and expected permission mask. It cannot
restore a revoked resource grant. Uncertain native operations retry exact bytes;
changed intent or a new signed sequence cannot resolve a lost reply.

## Worker bootstrap

The manager executes the declared artifact with `--transit-bootstrap-v1 PATH`.
The private file contains `Bootstrap`: version, application, role, contract,
revision digest, native URL/realm/principal/PID/expected generation, an activation
marker directory, named role/resource/caller/service bindings and opaque configuration.
There is no signing seed in that file. Bindings identify public references,
not access rights. The worker validates the version and bounds, generates a fresh
in-memory key and uses the existing [growing registration](../packages/zig/transit-client/docs/growing-bootstrap.md).
The manager attributes the registration to its owned child and checks every
identity before activation. The worker pins exactly the supplied generation.

Readiness describes an observed activation and host startup. Domain initialization,
committed results, migration verification, data activation, interface publication
and explicit write release need their own public evidence. A launched process,
healthy socket or configuration file cannot establish any of those outcomes.

## Failure boundaries

Bound active applications/roles, native operations per reconciliation step,
registration time, restart attempts, management requests, logs and joined shutdown.
An application role failure restarts only its required local dependency closure;
replacing one application never resets storage or regenerates unrelated roles.
The local manager tolerates at most two consecutive temporary transport failures
in its periodic authority observation. The third enters its bounded restart
path; success resets the count. Child exits and current denials do not wait for
this observation threshold. No unavailable observation grants readiness or rights.
Missing or rolled-back history, exhausted storage and unavailable dependencies
fail visibly. They never permit expiry, empty bootstrap or deletion.

Applications compose the existing migration ledger through authenticated domain
commands. They own the transform, write pause and complete target verification.
A compatible worker can resume retained migration receipts; no automatic schema
conversion or cross-resource transaction is implied by deployment replacement.
Distributed application placement, authority movement and disaster recovery are
outside this local installation profile.
