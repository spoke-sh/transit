# Local server

`transit server` creates a private installation when its directory is missing, then runs it in the foreground. The same command opens an existing
installation or resumes its recorded setup. The executable includes the node,
query host, SQL gateway and Board. The server supervises them as separate
processes launched from that same executable. Board runs by default, with its
frontend assets embedded in `transit`. Add
`--no-ui` for a headless invocation. The server runs on
Linux x86_64 in a trusted single-user placement. Kubernetes/Substrate remains
the reference isolation profile. Executed recovery and capacity evidence belongs
in the [test guide](../../../tests/README.md).

## First startup and recovery

Use the same `transit server` command for every start. A missing installation directory is initialized automatically. An existing empty
directory is refused without removal; select an absent child path instead. A valid existing record
opens the same installation; an interrupted setup resumes its recorded operations
and receipts. Files, symbolic links, unrecognized directory contents, malformed
records and incompatible definitions reject without changing their contents.
Missing storage or configuration checkpoints in an existing installation never
trigger initialization. Executable fingerprints and authority rollback checks
still apply.

First startup provisions the native catalog scope and grants before activating
the direct Table owner. Table flushing, archiving and compaction start with that
owner; their configured settings remain unchanged during the initial bootstrap.

For a managed deployment that has already been provisioned, configure:

```yaml
startup:
  require_existing: true
```

This refuses a missing installation before creating data or starting
services, including when a volume is absent or the installation path is wrong.
It still permits resuming recorded incomplete setup. The equivalent environment
override is `TRANSIT_STARTUP__REQUIRE_EXISTING=true`. `SHOW startup.require_existing`
reports the active policy; reloading a changed value reports a pending restart.

Creation holds the installation lock and probes the actual parent with synthetic
files before writing credentials. It requires exclusive directory creation,
nonreplacing hard links, ordinary atomic replacement, file/directory sync and
reliable exclusive locks. It does not require `RENAME_NOREPLACE` or `O_TMPFILE`.
Use an absent child path inside a mounted volume, with a writable parent; an
existing empty directory, file, symlink or populated foreign directory is never
removed or overwritten.

Private files are assembled in a `.creating-*` sibling. A durable
`.publishing-<destination>` intent binds the current contract definition,
installation identity, destination, source and initial file sizes/digests. Exclusive
`mkdir` reserves the destination, `.transit-claim` records ownership, hard links
populate its files, and `.transit-published` commits the assembly after sync.
Readers require that commit before starting providers or native operations. The
same protocol covers SQL enrollment and application records. Initial assemblies
are bounded to 128 entries, 1 MiB of file contents, eight path components and a
256 KiB manifest; these are setup bounds, not durable data cardinality limits.

Recovery resumes only the exact recorded intent and claim. A crash after `mkdir`
but before its claim leaves ambiguous ownership: startup refuses it and retains
the evidence. Unjournaled or older `.creating-*` directories are never adopted
or automatically deleted. A committed target is never repopulated from initial
files; cleanup removes only its recorded assembly. Missing storage still fails.
The [filesystem qualification procedure](../../../tests/interfaces/installation/filesystems.md)
distinguishes local syscall regression coverage from hosted EFS acceptance.

## Logging and readiness

SQL `busy` with `HttpCapacity` is a deferred authority observation, reported at
warning level. It preserves the running listener and exact pending work while
withholding confirmed readiness until the next successful check. It is distinct
from a SQL process exit. Connection instructions appear once per listener process.

Stderr reports `creating`, `resuming` or `opening` with the installation path
as a `server.startup` event. It describes the selected startup action, not
readiness. Operational logs default to readable text:

```text
2026-10-21T12:00:00.000Z INFO [transit] server.startup creating installation location="/srv/transit"
2026-10-21T12:00:02.000Z INFO [transit] server.ready Server is ready location="/srv/transit" endpoint="http://127.0.0.1:19105"
2026-10-21T12:00:03.000Z INFO [transit] sql.status SQL listeners are accepting connections role="sql" operation="accepting"
```

At info level, `server.startup.phase.begin` names the current `operation` before
work starts; `server.startup.phase` reports its monotonic `duration_ns` and
outcome. Phases cover configuration, installation validation, storage checks,
node readiness, journal/application recovery, provisioning, the initial node
restart, worker activation, Table readiness, configuration publication, gateway,
SQL setup and local SQL readiness. UI-enabled starts also include Board phases.
Installation validation includes executable identity hashing. Node readiness
includes child startup and recovery; these supervisor timings do not separate
the child's CPU, storage I/O and scheduling costs.

At debug level, `server.startup.work` attributes executable validation,
installation/SQL journal checkpoints, native queries and submissions, and worker
spawn/registration. Authorization begin/advance/publish/abandon and capability
reads have separate labels. SQL labels distinguish administrator and account
provisioning, retained-account discovery, enrollment, initialization, activation,
trust preparation and host startup. Work can nest inside another work span;
`parent_span_id` identifies the immediate owner. Each record counts one attempted
operation, with its duration and outcome. Checkpoint timing includes serialization,
file sync, rename and directory sync; native request timing includes transport
and the server's durable processing. These child durations are included in the
parent duration. Sum only immediate children when attributing exclusive cost;
nested inclusive durations cannot be added together. The fixed labels contain
no requests, keys, account names or SQL text.
Restart reuses byte-identical derived role/launch configurations and SQL operator
profiles. Changed files still publish atomically with file and directory sync.
Accepted-operation journals and configuration generations retain their durable
checkpoint boundaries.

`server.startup.complete` reports the attempt's total duration and outcome.
The first attempt includes configuration capture; a retry starts a new attempt
including its backoff. Phase completion spans share the attempt's trace and
parent span, so retries remain distinct. Total duration includes the phase
durations: do not add it to them. Failures and interrupted startup report failed
or canceled outcomes, including the active phase. A successful completion is
emitted at the existing `server.ready` gate, after local SQL readiness when
enabled; the earlier machine core-readiness receipt retains its existing meaning.
These are lossy diagnostics, not new readiness or durable-completion evidence.
Configuration errors before a logging policy can be loaded retain CLI diagnostics.

Set `logging.format: json` for one structured JSON event per stderr line.
`logging.level` accepts `debug`, `info` (default), `warn`, `error` and `off`.
The conventional overrides are `TRANSIT_LOGGING__FORMAT` and
`TRANSIT_LOGGING__LEVEL`. Both settings require restart; `SHOW logging.format`
and `SHOW logging.level` expose active values. The server explicitly passes
its effective policy to Transit children through `LOG_FORMAT` and `LOG_LEVEL`;
ambient `LOG_*` variables configure standalone executables, not the supervisor.
Provider tools keep their own logging conventions and bounded capture.

Startup, readiness, retries, SQL transitions and shutdown share the same bounded
logger. The supervisor's native calls emit `transit.client.request` events with
attempt duration, operation, HTTP status and the validated native refusal code
when available. Successful calls use debug level; failed attempts use warn.
These observations remain attached after node replacement and contain no request
payloads or credentials. SQL waiting for its first health check reports `starting`; loss of a
previously ready SQL service reports `unavailable`. A failed native authority
observation can report `busy` or `unavailable` with its cause even during startup;
recovery retains the same pending work and requires a fresh readiness check.
Unchanged status and connection hints are suppressed. With local SQL enabled,
`server.core_ready` announces the available core services; `server.ready` waits
for the initialized local account and SQL rendezvous so `transit console` can
connect. SQL refusal leaves the core administration path available and reports
its own failure without announcing local readiness. The SQL status file remains
the complete observed account state. Core readiness does not imply that optional SQL listeners already accept
connections; wait for `sql.status` with `operation="accepting"` or inspect the file.

On a terminal, readiness appears in stderr logs. Redirected or piped stdout
retains the JSON core ready-record stream for scripts, independently of log format
and level. Command/input errors are human-readable; operational logs use `logging.format`. Log filtering or a
failed sink can hide a readiness notice, so automation uses stdout or probes.

## Defaults and configuration

The installed local bundle runs without a configuration file. Defaults select
version 1, realm 1, an installation at `./.transit`, loopback ports 19104 and
19105 for node and gateway, application management
on 19106, and Board on 19107. Application quotas are eight applications and 32
roles. Missing or null `executables` settings select roles built into `transit`.
Copying that one executable is sufficient; startup requires no sibling programs,
executable manifest or runtime tools on `PATH`.

Explicit `executables` paths select matching standalone role binaries, resolved
relative to the configuration file. The installation records the executable
hash, role, invocation mode and shared contract definition before starting
children. Restart requires those same identities. Changing between a built-in
role and a standalone executable is an incompatible artifact change even when
the files have identical bytes.

Every start still reads and SHA-256 hashes every executable byte. The streaming
hash uses the pinned OpenSSL library's runtime CPU dispatch, including in portable
baseline builds. It retains a 64 KiB read buffer and one hash context; no timestamp,
size or cached digest substitutes for content verification. Hash failures reject
the executable through the existing configuration diagnostic.

With no `--config`, the server selects the **first existing** file:

1. `./transit.yaml`
2. `$XDG_CONFIG_HOME/transit.yaml` (default `~/.config/transit.yaml`)
3. `/etc/transit/transit.yaml`

It does not merge these files. A selected file's read or validation error stops
startup. `--config FILE` selects exactly that file and disables discovery.
`TRANSIT_CONFIG` selects an explicit file when `--config` is absent; an empty
selector rejects. An explicit missing file fails without discovery. If no
file exists, built-in defaults apply. The selected file overlays defaults:
nested mappings merge, scalars and lists replace. Partial customization is enough:

```yaml
ports:
  gateway: 10000
board:
  port: 10001
  local_data: true # Default: catalog and read-only SQL use the managed local account.
  # Optional complete override; omitted connections stay disabled.
  # workbench_file: "/private/board-workbench.json"
```

Environment values override the selected file and defaults. Names start with
`TRANSIT_`, use uppercase field names, and separate nested fields with `__`.
A single underscore stays part of the field name:

```sh
TRANSIT_PORTS__GATEWAY=10000 transit server
TRANSIT_BOARD__PORT=10001 transit server
```

These commands illustrate separate new installations; restarts must retain their
original effective values. `TRANSIT_REALM` sets `realm`, and
`TRANSIT_APPLICATIONS__MAX_ROLES` sets `applications.max_roles`. Strings and paths
are literal values; numbers, booleans, lists and objects use JSON syntax. More
specific nested variables override a whole-object variable regardless of
environment iteration order. Lists replace as a unit. Unknown settings and
invalid types reject; values are never printed. `TRANSIT_CONSOLE_CONFIG` is
reserved for the console and ignored by the server; `TRANSIT_CONFIG` selects
the server file and is not interpreted as a setting. Explicit invocation flags
such as `--no-ui` remain command-line actions, not YAML settings.
The local profile has no configurable bind host or top-level `port`; its actual
port fields are under `ports`, `applications` and `board`.

Files are at most 64 KiB. JSON files use the `.json` extension; YAML accepts block
mappings, sequences including mapping entries, plain/single-quoted strings and JSON-encoded quoted
strings or flow values. It rejects duplicate/unknown keys, anchors, aliases,
tags, merge keys and multiline scalars. Nesting is limited to 96 levels; block
entries and JSON tokens are bounded to 65,536 per parsed input. YAML flow values
use JSON syntax and may have a trailing comment. This is a data-only subset,
not a general YAML processor. `TRANSIT_` input has a combined 64 KiB limit.

Explicit relative paths resolve against the selected file, or the working
directory if no file is selected. The default installation always remains
`./.transit` in the working directory. A populated installation requires its
recorded identity and storage; startup never recreates missing retained state.
Initialization-only settings remain installation identity checks. Mutable settings
use the [configuration lifecycle](../../../docs/handbook/reference/configuration.md);
restart-required changes apply on normal startup.

A complete YAML configuration can override these defaults:

```yaml
version: 1
installation: "./local-transit"
realm: 73
gateway_allowed_hosts: []
admission_ceiling: 65536
control_reserve: 4096
ports:
  node: 19104
  gateway: 19105
executables:
  query_host: "/absolute/path/to/transit-query-host"
  board: "/absolute/path/to/transit-board"
  sql_gateway: "/absolute/path/to/transit-sql-gateway"
```

Configuration rejects unknown fields and incompatible versions; ports must be distinct and above 1023. All
listeners bind `127.0.0.1`. The parent of `installation` must exist. Connectors,
remote listeners and alternate source definitions remain unsupported.

The node is always embedded in the selected `transit` executable. The removed
`executables.node` setting rejects as an unknown field. Its role identity still
binds the embedded mode, role and executable bytes. Installed SQL listeners and
execution belong to that same node.
`executables.sql_gateway` remains part of the installation artifact identity for
standalone SQL placement and separately invoked operator controls; the server
uses the shared host inside the node for its SQL listeners.
When the physical storage owner reopens, it joins the old SQL task before
replacing the local endpoint. The supervisor reactivates a confirmed stopped
host with a new persisted account generation and recovers accepted operations.
A joined stop does not consume the SQL task's three-failure budget; a failed
activation or mismatched live owner still does. Existing sessions can disconnect
during this transition; reconnecting does not establish an uncertain write's
outcome.

Board uses the built-in role unless `executables.board` selects a standalone
binary. Optional `board` settings default to
`{"port":19107,"public_origin":"http://127.0.0.1:19107"}`. Override the port for
multiple installations; omit the origin to derive it from that port, or specify
the exact matching loopback origin. The printed `board_url` uses `127.0.0.1`;
Board also accepts `http://localhost:<board-port>` without extra configuration.
Both addresses serve the UI and API. A supplied `Origin` must match the request's
own scheme, hostname and port; crossing between the two origins rejects.
Other hostnames, ports and forwarded headers reject. The listener remains on
IPv4 loopback. All configured ports, including
optional application management, must be distinct. Startup checks occupied
listeners before effects; `--no-ui` skips only Board's listener preflight.
Version 1 defaults to application management on port 19106 and
accepts `applications: null` to omit it.

The native admission ceiling defaults to 65,536 journal positions, with 4,096
additional control positions. The selected profile accepts ceilings from 128
through 65,536 and reserves from zero through 65,536. These immutable genesis
quotas limit accepted obligations; they do not expire retained history. Restart
cannot reopen exhausted admission. Physical disk headroom must be provisioned
separately. The local adapter enforces encoded-byte allocation limits and a
control reserve; filesystem exhaustion can still reject or leave an operation
uncertain. Neither physical pressure nor reserve exhaustion authorizes data loss.

The default dependency set is the single Transit executable. Explicit standalone
overrides must use the matching build. Native state persists in `data/native/wal` and
`data/native/objects` under the installation directory through the
[local backend](../../../packages/zig/transit-backend-local/README.md). It uses
no external storage service. Native page objects are `.data` files; selecting
this backend alone does not move Table SQL onto `.tseg` storage. Source builds
supply the dependency set; executable replacement requires a coordinated
cutover. The server hashes every configured executable and itself with bounded streaming reads before provisioning; ordinary
startup requires the same artifact hashes and immutable configuration. Mutable configuration is tracked independently; executable replacement remains outside this startup mechanism.

After resolving the CLI, the complete local bundle needs no ambient tools.
The running installation uses no shell, Python, task runner, Process Compose or
source checkout. Child environments are explicit.

When the complete neighborhood is ready, redirected or piped stdout emits one JSON record naming
`installation`, optional `management_config` (a YAML file), `gateway_url`, the effective
`allowed_hosts`, `board_url` and `ui`. For example,
port 19105 reports `gateway_url: "http://127.0.0.1:19105"` and
`allowed_hosts: ["127.0.0.1:19105", "localhost:19105"]`. The URL is the native
protocol gateway; use `/health` for a readiness check.
`ui` is `"ready"` only after authorized Board atlas inspection; headless
invocations report `"disabled"` and `board_url: null`. Recovery emits a fresh
ready record after the replacement neighborhood passes its checks. Open an independent
terminal in the same working directory with the same topology configuration and
environment. The console discovers the private SQL socket from a nonsecret runtime-directory record;
the server does not generate a console configuration file:

```sh
transit console
```

The server initializes an authorized general Table catalog and creates the empty
`items(id INT64 PRIMARY KEY, value INT64)` Table through a saved catalog operation.
`.schema items` describes it. `SELECT COUNT(*) FROM items;` prints the verified
count automatically. Each `transit console` opens an independent service-owned
session. It reads no installation record or signing key and needs no recovery file. For example:

```sql
INSERT INTO items (id, value) VALUES (1, 100);
SELECT * FROM items;
UPDATE items SET value = 101 WHERE id = 1;
DELETE FROM items WHERE id = 1;
```

These writes retain the [bounded Table mutation syntax](console.md#writing-tables-and-catalogs).
SELECT opens a fresh snapshot. The console observes each submitted write until
completion or a bounded failure, reporting uncertainty when it cannot confirm
the outcome. CREATE, ALTER and DROP use the same catalog route.
The SQL service retains scoped native identities; only the fenced
catalog owner commits changes under separate current inspect/create/read/insert/
update/delete/alter/drop policies. The default-table completion marker prevents
startup from recreating a deliberately dropped Table or altering its replacement.

## Local names and SSH tunnels

The gateway accepts `127.0.0.1:<gateway-port>` and `localhost:<gateway-port>` as
HTTP Host authorities by default. Hostname comparison is case insensitive; the
port must match exactly. Both of these requests work with the example above:

```sh
curl http://127.0.0.1:19105/health
curl http://localhost:19105/health
```

An SSH tunnel forwarding the same local port preserves these authorities:

```sh
ssh -N -L 19105:127.0.0.1:19105 user@server
```

For a different local port or a developer hostname, add the exact authority to
the public server configuration, then reload it with `SELECT transit_reload_conf();`:

```json
"gateway_allowed_hosts": ["localhost:29105", "127.0.0.1:29105", "transit.local.test:19105"]
```

Then `ssh -N -L 29105:127.0.0.1:19105 user@server` supports
`curl http://localhost:29105/health`. For an existing installation whose policy
does not include the forwarded port, send its original accepted Host explicitly:
`curl -H 'Host: 127.0.0.1:19105' http://localhost:29105/health`.

The optional list adds at most eight authorities of at most 200 ASCII bytes each.
Each entry requires a DNS-style hostname, IPv4 literal or bracketed IPv6 literal,
followed by a decimal port from 1–65535 without leading zeroes. Wildcards, URLs,
userinfo, empty DNS labels, trailing dots and IPv6 zone identifiers reject.
Entries authorize exact names and ports, without suffix matching or DNS lookups.
Choose names whose resolution you control. Adding an authority does not create
a DNS entry, bind another port/interface, enable IPv6 listening or change the
console's transport policy. The gateway continues to bind IPv4 loopback only.

Unknown authorities and malformed/duplicate Host headers reject. Origin,
Authorization and forwarded-identity headers remain forbidden in this native
gateway profile; accepting a local name does not enable browser access or confer
native permissions. Application-serving Origin policies remain separate.

The same gateway policy and ready fields apply to the version 1
[application installation profile](applications.md). Its separate management
listener retains its numeric loopback authority; `gateway_allowed_hosts` applies
only to the native protocol gateway.

The list is a reloadable setting. See [configuration and settings](../../../docs/handbook/reference/configuration.md). Changed runtime binaries remain subject to artifact identity checks; private installation records are never a configuration editing surface.

## Ownership and recovery

The installation has a random identity, private credential files, artifact and
configuration hashes, accepted provisioning receipts and a monotonic observed
authority position. A sibling OS lock serializes initialization and management.
Initial files use the [explicit publication protocol](#first-startup-and-recovery)
before any provider or native operation starts. Only a matching durable publication
intent and ownership claim authorize resuming an interrupted assembly. Unjournaled
staging directories contain no accepted native work and are never adopted.

Every provisioning request is signed and fsynced before dispatch. Its exact
pending representation survives interruption. A receipt is recorded before its
position supplies a PID or resource identity. An installation-record write
failure stops management; it cannot authorize another operation from volatile
progress. Ordinary startup resolves frozen operations before preparing fresh
ones. Worker registration records contain public keys only; each physical
replacement creates its own fresh in-memory key and conditionally rotates the
recorded prior key and ownership generation. Each worker's credential and resource
grants are enrolled once, with retained receipts; restart never restores revoked
rights. Foreign resource access is granted separately from
the source's optional requester association. Activation markers are never removed.

The server first establishes the native catalog identities, then configures the
node's direct Table owner with those exact identities and a dedicated registrar.
On a new installation it restarts its node once before starting query workers or
opening SQL. The query source and requester have their own native lifetimes;
they do not accept Table mutations. The courier delivers recorded process work.

The server checks the direct catalog configuration and completion of the
original default CREATE before gateway readiness. Complete declaration bytes
are staged privately, then their exact reference is fsynced in the installation
record before admission. Recovery inspects and executes only that binding.
The completion marker prevents startup from recreating `items` after an explicit
DROP. Later readiness uses current authorized reads, without reapplying schema
creation or restoring revoked rights. SIGINT/SIGTERM stop in reverse order and join
children. Each
child starts in a distinct process group through a Linux parent-death trampoline;
the trampoline arms SIGKILL and checks the expected parent before exec. A
container supervisor may be PID 1; if that namespace init exits, Linux also
kills every remaining process in its PID namespace. Killing
the manager therefore kills its owned service processes. The next manager
preflights every listener and never adopts a process by PID number or port.

The manager checks child exits every 100 ms and observes authority every second.
An exited role withdraws the gateway and stops dependents before restarting the
same history. A temporary authority transport failure requires three consecutive
failed observations before that restart; a successful observation resets the
count. Explicit native `HttpCapacity` and `ControlCapacity` responses leave live owners in place and
retry the next bounded observation without consuming that failure count. They
do not establish readiness or completion. A denial, incompatible response or rollback fails immediately. Gateway health is a sampled
availability observation, not a query completion or ownership guarantee. One invocation permits three
restarts after the initial attempt, with 250/500/750 ms backoff. Registration has
a 10-second deadline; provider/authority/gateway readiness has 30 seconds per
role; initialized query inspection has 60 seconds. Native operations have a
two-second attempt deadline. Shutdown gives each child one second for SIGTERM,
then kills its group and joins it. These are physical lifecycle bounds, not
extensions of accepted operation lifetimes.

During initial native provisioning and saved-request recovery, unavailable
replies retry within a 30-second stage window while owned children remain alive.
The manager retains the exact signed request and resolves its receipt before
deriving another operation. Each transport attempt keeps its two-second bound;
denials, rollback, local transport denial and exited children fail the stage.
Exhausting the window retains the pending request and enters the same finite
restart policy. An unavailable reply alone does not establish process death.

Source, requester and courier idle intervals start at 100 ms and double up to
one second, resetting on activity. Idle receives wait for bounded authorized
process/output notifications, then revalidate current state. Timeouts reconcile
missed and other-node publications; unavailable waits use the bounded interval.
The shared SQL service executes interactive SELECT over native snapshots;
consoles fetch bounded logical batches.

Once genesis has been observed, recovery never enables node bootstrap or creates
a replacement authority. Missing storage markers and an authority position
below the recorded observation fail closed. Corruption, an unavailable provider
or quota pressure never triggers deletion, expiry or a reset. This observed
position is not a global latest-history oracle. Snapshot restore, distributed
ownership and live disaster recovery are outside this profile.

## Roles, credentials and bounds

| Role | Native authority / private inputs | Resident and work bounds |
| --- | --- | --- |
| Manager | Root key; provisioning and scoped caller key for initial casts | One 64 KiB installation record, one frozen request, six service children, 64 KiB streaming artifact hash buffer |
| Authority | Genesis public root key, exclusive local storage directory | 512 decoded pages per bounded request lane; ten lanes, 16 sockets, four data/two control/four wait requests; 256 KiB native body/reply, two-second HTTP deadline |
| Maintenance | Separate admin/effect/delivery grant inside the node owner | Private 512-page cache; one bounded scan/transition at a time, one-second idle interval, two-second operation deadline; immutable objects retained |
| Direct Table owner | Node-local storage and a dedicated native domain registrar; every operation checks its original caller | Separate catalog/Table partitions, bounded pages and 64 Table lock stripes; 8 MiB request/16 MiB response bounds |
| Query source | Retained PID-scoped inspect/execute/publish grant, conditional key/ownership rotation and own resource | Bounded captured-query work; its native turns do not carry direct Table row mutations |
| Requester | Retained PID-scoped inspect/execute/publish grant, conditional key/ownership rotation and own resource | Four MiB workspace, one active finite query/upload; retained history remains durable |
| Courier | Separate inspect/send/delivery grant | One bounded output page and one frozen delivery; recorded destinations remain authoritative |
| Gateway | No signing key or raw provider access | 16 sockets, four data/two control/four wait requests, six ordinary and four wait upstream clients; 8 KiB headers, 256 KiB native body/reply or 8 MiB/16 MiB direct Table body/reply; one-second header and four-second whole-request deadlines |
| Board | Separate retained realm inspection-only key and explicit resource grants; no query/operator credential | Existing [Board limits](../../transit-board/README.md#bounds-and-observations); one child, bounded 256 KiB startup response |
| Console | OS-authenticated local peer or SQL account over verified HTTPS | Its separate [console bounds](console.md); session handles, bounded batches and original operation tokens |

Each child has two independent 64 KiB in-memory log prefixes. After each prefix
fills, the drain continues and discards additional diagnostics; there is no
growing log file or stdout-dependent child progress. These logs are disposable
diagnostics, not durable receipts. Manager diagnostics contain role/error names,
not child payloads or credentials. Retention remains unlimited; query execution
budgets cap each request at 1,000 source pages, 128 segments and 1 MiB result data.
Provider heap targets are not hard RSS limits or an isolation guarantee.
Gateway transport diagnostics omit ordinary idle closes and idle expiry.
`HttpRequestDeadline` identifies expiry after request dispatch; it does not
establish whether the authority accepted the request. Preserve the exact saved
request and reconcile through the caller's recovery interface.

The gateway forwards native `/v1/query`, `/v1/command`, `/v1/blocks`, direct
`/table/v1` and `/health` routes,
preserving the signed body and upstream response status. Node and gateway permit
64 sequential exchanges per connection; clients discard connections after 200 ms
since an exchange started, and the listener bounds idle header waits to one second. Commands, health and
checked snapshot and Table control requests use
the control reserve; native authorization still decides every operation. Exact
configured Host is required, and browser Origin, Authorization and forwarded
identity headers reject. Transport failure remains uncertainty. The gateway is
a separate process without root/caller credentials in its configuration. All
roles share one OS user; this separation does not sandbox them from that user's
other files. Configure remote TLS at the deployment's ingress boundary.

The [application manager](applications.md) has a separate management listener and
explicit active-app/role quotas. Set `applications: null` for a Table-only
neighborhood. Pinned neighborhood artifacts cannot be upgraded implicitly.


## Default Board and compatibility

The current shared contract definition covers local combined Table ownership.
Earlier query-only installation records, authority histories and saved commands
are incompatible and reject before use. Retain their matching binaries and
recovery files to finish pending work. A new installation requires a deliberately
separate directory; startup never converts or resets existing state. See the
[hard-cutover policy](../../../docs/handbook/reference/versioning.md).

Open the printed `board_url`. Every caller that can reach this loopback listener
shares its configured scope; there is no viewer login. Catalog and read-only SQL
use the managed local account by default, with its existing native binding and
private SQL socket. The inspection principal and its grants remain unchanged.
Board's SQL admission rejects writes even though the local account can write;
reads still require current permission. It does not consume the console or
installer signing sequence or renew revoked grants.

Set `board.local_data: false` to keep only operational inspection by default.
`sql.native.local: false` also disables automatic data access. An explicit
`board.workbench_file` completely overrides automatic connections; omitted
connections stay disabled and failures never fall back to the local account.
See the [workbench guide](../../transit-board/docs/workbench.md#configure-data-access).
Query and operator workspaces retain their separate opt-in contracts.

```sh
transit server --config transit.yaml
# After stopping, resume headlessly, then enable Board again:
transit server --config transit.yaml --no-ui
transit server --config transit.yaml
```

For headless operation add `--no-ui`, including on first startup. The installation
still pins Board's executable/settings and creates its private seed; first UI
enablement records principal creation and the built-in source/requester resource
grants using the retained exact-operation journal. Disabling UI preserves that
seed, realm, application history, accepted work and receipts. A pending accepted
provisioning operation is reconciled even when restarting headlessly. Re-enabling
never renews a completed grant. Revoked resources disappear from Board; revoking
its principal fails UI-enabled startup until an explicit authorized policy repair.

Applications opt into resource inspection with declaration version 1 and an
explicit `inspection` list; see [application inspection](applications.md#board-inspection).
Board's growing profile uses a realm-wide process inspector with individually
filtered resources. Process metadata is shared across this trusted local realm;
resource association or installation alone does not authorize resource contents.
The manager grants declared inspection once and retains its receipts, including
when applications were installed before first UI enablement.

Board starts after the native gateway, with a 30-second readiness window and a
four-second bounded atlas attempt. Readiness checks the real Board atlas and its
current inspection identity. Ongoing one-second observations use that identity
and HTTP health without competing with viewer atlas throttling. Board exits or
upstream outages stop dependents and enter the existing three-restart budget;
invalid responses or unsafe/revoked principals fail visibly. Shutdown joins Board
and parent death kills it with the same Linux mechanism as other owned roles.
Default startup never silently falls back to headless operation.

The server accepts the current version-1 configuration and installation records.
An incompatible record, artifact or configuration hash rejects before startup.
Initialize a separately named installation with matching packaged artifacts for
a hard cutover; no in-place history conversion is provided. `--no-ui` and later
UI re-enablement use the same compatible installation and retained history.

Retain the installed local bundle for the lifetime of its installations.
The [source installation guide](../../../nix/README.md#transit-cli-packages)
explains package retention. Role identities and executable hashes identify the
selected bytes. Do not replace
individual pinned paths during ordinary restart. Runtime execution needs no
Node, Python, frontend dev server, source tree, Docker or ambient PATH lookup.

## PostgreSQL and MySQL

The matching local bundle includes the SQL gateway. Neither database listener is
enabled by default. The [local SQL guide](sql.md) explains YAML settings, explicit
local trust and one-time owner bootstrap, optional TLS, password clients, rotation
and recovery. The ready
record points to an atomically replaced SQL status file while enrollment runs;
core readiness does not imply that SQL is accepting connections. Disabling a
listener preserves accepted operations and their account recovery identities.

## Optional declarative browser listener

The `browser` configuration group places a listener in the native node. It selects
its address, exact public origin, explicit proxy trust, native connection,
namespace, private key paths and bounded capacity/TTL settings. It contains no
providers, identity bindings or publication definitions; those use typed catalog
administration. Browser key loading, catalog reconciliation and listener binding
precede the server readiness record. See [browser v1](../../../contracts/BROWSER_V1.md)
and the [runnable example](../../../examples/declarative-browser/README.md).

## External-worker composition

The `external` configuration selects a native server for applications placed by
an operator or Kubernetes/Substrate. The server owns native authority, its
maintenance work and realm-wide delivery through dedicated signed identities.
Application workers and provider controllers remain external. No separate
courier executable, deployment or credential configuration is required.

```yaml
version: 1
installation: /var/lib/transit/installation
realm: 49
ports:
  node: 8080
  gateway: 19105
sql:
  native:
    local: false
applications: null
external:
  listen: 0.0.0.0
  root_seed_file: /run/secrets/transit-root
```

Run this configuration with `transit server --no-ui --config transit.yaml` inside
its private deployment network. The gateway port is unused in this profile;
SQL listeners, local application hosting and browser serving are unavailable.
The signed native listener accepts loopback or wildcard binding. Network
admission and remote transport protection belong to the deployment boundary.
Optional Board uses its normal read-only upstream grant without local SQL.

Native local disk is the default. Configure `storage.object_storage` for an
optional immutable tier; its local WAL and recovery directory remain required.
Native storage supports an explicit
`external.table_file` containing the node's typed Table configuration, after its
catalog and registrar are provisioned through public operations. The first
accepted configuration is retained by identity; changing or removing it rejects.
Native history trimming requires explicit
`external.allow_history_trim: true` at initialization; unlimited retention remains
the default. Provider selection and genesis policy cannot change on restart.

`root_seed_file` optionally supplies the initial operator root seed. The server
copies it privately and verifies the same public identity on each restart.
Omission generates a private root. This input never adopts an existing component
installation. Preserve the complete server installation and native data volume: it holds recovery identities, frozen provisioning requests, service
credentials and receipts. Never recreate it to recover missing history.
A fresh installation accepts only genesis-only native history. Existing accepted
work requires its original installation record, even when a supplied root key
matches; first startup refuses before provisioning or restoring service grants.

The server's native `/health` becomes ready after required service provisioning,
current signed courier access and owned-process startup. It withdraws on failed
observations or child loss. Readiness does not promise an empty backlog. The
server retries transient observations within bounded budgets, joins and replaces
failed roles, and stops on terminal permission loss; completed grants are never
reissued on restart. Its courier keeps exact pending request bytes across
transport uncertainty and discovers unresolved original outputs after process
loss, preserving ordering, destinations and admission provenance.

An external-worker installation can explicitly replace its server artifact using
`startup.replace_runtime: {from: OLD_SHA256, to: NEW_SHA256}`. Both hashes refer
to executable bytes, not an image tag. Replacement requires the same current
protocol definition, provider/configuration identity and embedded role selection.
The server rechecks these pins before starting roles in each recovery cycle.
The server validates retained history and grants before recording the new runtime;
its original directory publication and accepted work remain unchanged. Missing,
foreign or reversed pins reject. A failed attempt retains the original selection
and may resume the same pinned intent. This is deployment authorization, not a
promise that arbitrary new code or stored formats are compatible. Local hosted
application profiles and explicit standalone-role overrides do not support this
replacement path. Launchers persist the two hashes with their update intent and
replace the internal roles together; application upgrades keep their own recorded
provider/activation protocol.

`external.request_timeout_ms` bounds native requests (default 2000 ms).
`external.maintenance.interval_ms` controls the delay between bounded native
maintenance steps (default 1000 ms); `checkpoint_every_records` optionally enables
checkpoint cadence when genesis permits trimming. These settings do not grant
retention or expiry rights. The source launchers preserve the native examples'
explicit policy with Table flush/archive/compaction disabled; changing that policy
requires its own captured-view and maintenance qualification.


## Station services

`transit server` hosts declared Station timer observers and lifecycle actuators as
private child processes. These use the public client and Station controller
library; the native node, SQL and storage owners do not execute Station handlers.
The server owns process startup, current-access checks, bounded restart and joined
shutdown. Station's durable wait and supervisor records remain the source of work.
See [names, waits and supervision](../../../packages/zig/transit-station/docs/services.md)
for mailbox ordering, retry limits and retirement semantics.

Local applications declare `station` services with named resources and optional
child roles in their signed [application declaration](applications.md#station-services).
External-worker installations instead set `station.file` to a JSON manifest:

```json
{
  "version": 1,
  "definition": "CURRENT_SHARED_DEFINITION",
  "realm": 49,
  "services": [
    {
      "name": "observer",
      "principal": 10,
      "seed_file": "/run/secrets/observer",
      "mode": "observe",
      "watches": [{"pid": 7, "resource": 9}]
    }
  ]
}
```

Replace `CURRENT_SHARED_DEFINITION` with the matching
[definition identifier](../../../docs/handbook/reference/versioning.md#current-native-definition).
Provision the named PIDs, resources, associations and service grants through
public operations first. Initial server bootstrap can run without a manifest;
restart with the manifest before activating workers that depend on its services.
The first authenticated manifest is frozen in the retained installation. Changing
or removing it rejects on restart. There is no live topology update, reassignment
of an accepted observer, or inference of watches from all application state.
Keep the referenced private seed files available across restarts.

Each service has a unique name and nonzero dedicated principal. An observer or
lifecycle service declares one set of native `watches` or `transactional`
data-plane targets. A private `http_exchange` service instead declares one
finite HTTP binding. Its `mode` and binding field are both named
`http_exchange`. The binding uses the admitted row key and the exact endpoint
and policy committed by the transactional caller. Startup checks current data
access. A restarted service settles an existing attempt through its original
directory entry. The service publishes its first completed pass after durable
settlement and notification. [Transactional HTTP worker](../../transit-station-http-worker/README.md#transactional-http-worker)

A private `http_outbox` or `rpc_outbox` registration supplies an actor
declaration and one route. An RPC registration also binds each credential
reference to an absolute private file path. The installed service waits on
the declared outbox for that actor's PID.
The actor's control KV records the selected source before the service ACKs the
Queue lease or releases its payload. After restart the worker can recover the
original effect and notify the actor using just the registration. Each service
handles one selection at a time. The service checks its actor, Queue and
control KV through separate read-only requests while the peer is handling a
call. Readiness can therefore advance while completed passes stay at zero.
Set its request timeout above its Queue wait, which is the smaller of the
service interval and 1,000 ms.
[Recovery and current limits](../../transit-station-http-worker/README.md#actor-outbox-activation)

A private `query_queue` service runs finite retained Table or KV-prefix SELECTs.
Supply the service’s worker connection, declared Queue partition, worker control
KV (`store`), requester upload KV (`upload`), `lease_ms` and `page_rows` (1–8)
in the `query_queue` binding. Give the worker Queue inspect, acquire, read and
settle rights, write access to its control KV and read access to uploads.
Each submitted job carries its requester’s signed source grant. The worker
checks readiness on an independent connection while it waits or writes result
pages. A restarted service resumes its recorded claim and settlement.
[Retained query caller](../../../packages/zig/transit-query-direct/README.md)

An optional `query_result_port` on this service binds a loopback listener.
The Compose launcher sets `query_result_container` to bind the container interface
and publishes the same port on host loopback. The listener still accepts only
loopback Host authorities and signed result requests.
The original requester can read a page or cancel through
`POST /query/v1/result`. The signed request identifies the exact store, upload,
job, source ordinal and cursor. Use the native policy object references saved
with the source. The service checks the current credential and original
database, schema and source rights before reading and after buffering each
page, including repeated terminal counts. Cancellation checks database
connection rights and reports the original terminal decision when it races
completion. The service holds the result-store credential. See the
[direct query package](../../../packages/zig/transit-query-direct/README.md).

To run only transactional delivery in a provider-placed installation, set
`external.delivery` to `actor_outboxes` on first startup. This profile
provisions the node and maintenance and starts the declared Station services.
It omits the native courier process and its grant. Provision the actor and its
Queue, then restart with the service manifest. Native watches require the
`native_courier` profile, which is the default. The installation identity
freezes this choice across restarts and runtime replacement.

For
native `watches`, observers require exactly inspect/send permissions (20), each
watched resource needs an explicit inspect/read grant (3) with its writer
matching `pid`, and scoped lifecycle identities also need an association from the
child to the supervisor resource. For `transactional` targets, observers require
realm inspect (or inspect/send) plus Queue `inspect`/`read`/`acquire`/`settle` on
declared `timers` Queues, Queue `inspect`/`append` on target inboxes, and KV
`inspect`/`read` on watched `supervisor_state` and `child.control` objects; they
claim visible `TimerTicket` rows via `QueueWait` and read `SUC1` and `Actor.Head`
entries by exact key instead of scanning KV pages. Lifecycle actuators require
exactly inspect/admin (17), a PID scope matching the same explicit `child` on
every watch, KV `inspect`/`read` on `supervisor_state`, and KV
`inspect`/`read`/`write` on `child.control`. Registration confers no native or
catalog rights. The server checks current access while idle without advancing
`principal_sequence` and never repairs revoked grants on restart.

A server with an existing transactional HTTP observation can register it for
finite SOURCE import using `station.source_file`. The path resolves relative
to the server configuration. Its JSON contains `definition`, the exact saved
`input`, a 32-byte `endpoint` digest, the `writer` connection,
`writer_seed_file` and `reader_seed_file`. Both credential paths must be
absolute. The first successful registration binds all six fields to the
installation. Startup checks the original digest. The embedded storage service
resumes that journal with the two configured signers and publishes the observed
phase or failure in the private installation file `source-status.json`.
See the [SOURCE contract](../../../contracts/SOURCE_V1.md#private-transactional-http-handoff).

A service watches one to four targets. `station.max_services` bounds each
external deployment group (default 32, maximum 256); each local application has
at most eight services. `interval_ms` defaults to 100, `request_timeout_ms` to
2000 (each accepts 1–60000 ms), and `lease_ms` defaults to 30000 ms for
transactional timer claims. Reads are bounded and the controller retains a bounded
observation cache and one exact pending signed request. Transport uncertainty
retries that request; after process loss, reconciliation inspects original durable
work. It does not promise exactly one observation message, an empty backlog, or
that elapsed time cancels an external effect.

External server readiness includes authenticated access and fresh status from
every declared service. A stopped, stalled or denied service withdraws readiness.
Temporary unavailability withdraws readiness while the live service retries;
admission pressure does not exhaust the failure budget or replace its sequencer.
Fresh failure heartbeats remain distinct from a stalled process. Other transport
failures have two retries before process exit and bounded server replacement.
Local application `status.services` reports each principal, mode, readiness,
completed scan passes and blocking error. These are process observations, not
proof that a timer closed or a supervisor retry completed; inspect the owning
Station records for those outcomes. Child logs remain in the server's bounded
private diagnostic capture and contain no credential export.

Observer and lifecycle credentials remain separate. For hosted local children,
a lifecycle retry waits for the server to stop and join the old worker; the
acknowledgement names this service boot and exact native or blocked `Actor.Head`
generation/failure before native `own` and conditional `Actor.Head` unblock
release the held original input to the replacement worker.
Provider-bound children retain their confirmed-stop gate (`runtime_intent`
`.stopped` followed by `binding.phase == .stopped`) through the separate
`transit-runtime-controller` before requesting restart placement and unblocking
`Actor.Head`. Substrate can reuse a cold-booted worker pod;
that pod remains fenced until placement supplies a fresh pod incarnation.
The server's Station service does not recycle provider capacity. See the
[reference runtime controller's placement requirement](../../transit-runtime-controller/README.md)
before configuring unattended retries. That provider controller is still required for
Substrate lifecycle operations.
