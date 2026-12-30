//! Native authority over immutable paged catalogs and journal-published policy.
const std = @import("std");
const core = @import("root.zig");
const catalog = @import("catalog.zig");
const pages = @import("pages.zig");
const p = core.protocol;
const g = p.Growth;
const state_ops = @import("growing_state.zig");
const work_ops = @import("growing_work.zig");
const auth_ops = @import("growing_authorization.zig");
pub const Genesis = struct {
    version: u32 = g.version,
    definition: g.Definition = g.current_definition,
    realm: u64,
    root_key: [32]u8,
    authorization_limits: p.Authorization.Limits = .{},
    authorization_change_quota: core.authorization_admin.Quota = .{},
    max_clock_error_ms: ?u32 = null,
    /// Operational bound on required resources checked at one process boundary.
    /// Non-required associations and retained resources have no catalog ceiling.
    required_dependencies: u16 = 16,
    dependency_vertices: u16 = 64,
    /// Explicit realm/application opt-in for protocol journal prefix compaction.
    /// Does not authorize page, receipt, mailbox, view or value deletion.
    allow_history_trim: bool = false,
    /// Finite admission ceiling on the journal position, like the legacy
    /// profile's. Unset (default) means unlimited. Growing catalogs are
    /// unbounded by design, so unlike the legacy reserve there is no fixed
    /// array size to derive a worst-case wind-down budget from; the reserve
    /// below is an explicit configured band instead of a formula. See
    /// docs/handbook/reference/state.md.
    admission_ceiling: ?u64 = null,
    /// Extra journal positions beyond `admission_ceiling`, reserved for
    /// control/wind-down work only (see `checkCapacity`). Meaningless when
    /// `admission_ceiling` is null. Zero means no grace band: control work
    /// stops exactly at the ceiling too.
    control_reserve: u64 = 4096,
};
pub const Head = struct {
    version: u32 = g.version,
    definition: g.Definition,
    position: u64,
    genesis: [32]u8,
    catalog: catalog.Snapshot,
    authorization: core.authorization_store.Snapshot,
    authorization_next_id: u64,
    /// Required in every stored head; older definitions have no implied epoch.
    storage_epoch: u64,
    compaction: core.StorageCompact.Cursor,
    time_floor_ms: u64 = 0,
    outputs: u64 = 0,
    history_floor: u64 = 0,
    last_collection: ?u64 = null,
};
pub const Record = struct { position: u64, previous: ?pages.Reference, next: Head, request: g.Request, time: ?core.Time.Sample };
pub const Entry = union(enum) { genesis: struct { genesis: Genesis, head: Head }, operation: Record };
/// Current derived decision, never a persisted permission record.
pub const Principal = struct { grant: g.Grant, role: u64, enabled: bool, credential_epoch: u64, revision: u64, epoch: u64, sequence: u64 };
pub const Sequence = struct { sequence: u64 };
/// Host-only proof: source was read from the committed Queue under current
/// policy at this native head. It is never decoded from a client request.
pub const VerifiedEffectIntent = struct { position: u64, source: p.EffectAdmission.Source };
pub const EffectAdmission = struct { commitment: p.EffectAdmission.Commitment, effect: u64 };
pub const Receipt = struct { position: u64, digest: [32]u8 };
pub const StoredView = struct { meta: g.View, snapshot: catalog.Snapshot };
pub const StoredReadVersion = struct { meta: g.ReadVersion, snapshot: catalog.Snapshot };
pub const StoredSnapshot = struct {
    meta: g.Snapshot,
    snapshot: catalog.Snapshot,
    principal: u64,
    principal_epoch: u64,
    nonce: [16]u8,
};
pub const RetiredProcess = struct { pid: u64, lifecycle: @FieldType(g.Process, "lifecycle") };
pub const Maintenance = @import("growing_maintenance.zig");

fn genesisHash(genesis: Genesis) ![32]u8 {
    if (genesis.version != g.version or genesis.realm == 0 or genesis.realm > p.max_counter) return error.InvalidGenesis;
    _ = try p.Ed25519.PublicKey.fromBytes(genesis.root_key);
    try genesis.authorization_limits.validate();
    if (genesis.authorization_change_quota.steps == 0 or genesis.authorization_change_quota.changed_records == 0 or genesis.authorization_change_quota.steps > p.max_counter or genesis.authorization_change_quota.changed_records > p.max_counter) return error.InvalidCapacity;
    if (genesis.required_dependencies == 0 or genesis.required_dependencies > 4096) return error.InvalidCapacity;
    if (genesis.dependency_vertices == 0 or genesis.dependency_vertices > state_ops.graph_vertices) return error.InvalidCapacity;
    if (genesis.admission_ceiling) |ceiling| if (ceiling < 2 or ceiling > p.max_admission_ceiling) return error.InvalidCapacity;
    if (genesis.control_reserve > p.max_control_reserve) return error.InvalidCapacity;
    var bytes: [1024]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&bytes);
    try std.json.Stringify.value(genesis, .{}, &writer);
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update("transit.genesis.v1\x00");
    hash.update(writer.buffered());
    return hash.finalResult();
}
pub fn address(namespace: catalog.Namespace, id: u64) pages.Key {
    return catalog.key(namespace, id, 0, "") catch unreachable;
}

/// Journal owns conditional append and record coordinates. PageStore owns
/// immutable data/cache lifetime. Both are privileged capabilities, never given
/// to handlers. Prepare stages; commit alone publishes the candidate head.
pub fn Engine(comptime Journal: type, comptime PageStore: type) type {
    return struct {
        const Self = @This();
        const Catalog = catalog.Catalog(PageStore);
        const PrincipalEntry = struct { position: u64, catalog: catalog.Snapshot, authorization: core.authorization_store.Snapshot, value: Principal };
        journal: *Journal,
        page_store: *PageStore,
        genesis: Genesis,
        head: Head,
        record_cache: catalog.RecordCache = .{},
        authorization_cache: catalog.RecordCache = .{},
        authorization_scans: catalog.ControlScanCache = .{},
        lifetime_scans: catalog.ControlScanCache = .{},
        authorization_proofs: auth_ops.ProofCache = .{},
        /// Pure principal projections at one exact immutable native head. This
        /// never caches an operation's requirements, resource lifetime or fence.
        principals: [4]?PrincipalEntry = @splat(null),
        principal_slot: usize = 0,
        principal_hits: u64 = 0,
        principal_misses: u64 = 0,
        clock: ?core.Time.Source = null,
        /// Inject a fresh secure epoch at service startup. Volatile read pins
        /// cannot survive restart or replace retained durable read versions.
        snapshot_epoch: ?[16]u8 = null,
        snapshot_serial: u64 = 0,
        snapshot_time_floor_ms: u64 = 0,
        snapshots: [g.snapshot_capacity]?StoredSnapshot = @splat(null),
        /// A host may lend one exclusively reserved slot while immutable I/O
        /// runs outside its registry lock. The host enforces aggregate quotas.
        snapshot_slots: ?[]?StoredSnapshot = null,
        /// Borrowed only during this request-owned preparation; never persisted.
        block_body: ?*const p.Blocks.Body = null,
        block_output: ?*p.Blocks.Body = null,
        pub fn snapshotSlots(self: *Self) []?StoredSnapshot {
            return self.snapshot_slots orelse &self.snapshots;
        }

        pub fn bootstrap(journal: *Journal, page_store: *PageStore, genesis: Genesis) !Self {
            const fingerprint = try genesisHash(genesis);
            if (try journal.tail() == 0) {
                if (@hasDecl(PageStore, "begin")) try page_store.begin(1, true);
                defer if (@hasDecl(PageStore, "discard")) page_store.discard();
                var candidate = try Catalog.open(page_store, .{});
                try candidate.put(address(.principal, 0), Sequence{ .sequence = 0 });
                const policy_root = try auth_ops.bootstrap(page_store, genesis.root_key);
                const head: Head = .{ .storage_epoch = 1, .compaction = .{}, .definition = g.current_definition, .position = 1, .genesis = fingerprint, .catalog = candidate.snapshot, .authorization = policy_root, .authorization_next_id = policy_root.next_id };
                if (@hasDecl(PageStore, "finish")) try page_store.finish();
                const entry: Entry = .{ .genesis = .{ .genesis = genesis, .head = head } };
                _ = if (@hasDecl(Journal, "appendControlled")) try journal.appendControlled(0, entry, true) else try journal.append(0, entry);
            }
            return open(journal, page_store, genesis);
        }
        pub fn open(journal: *Journal, page_store: *PageStore, genesis: Genesis) !Self {
            var self: Self = .{ .journal = journal, .page_store = page_store, .genesis = genesis, .head = .{ .storage_epoch = 1, .compaction = .{}, .definition = g.current_definition, .position = 0, .genesis = try genesisHash(genesis), .catalog = .{}, .authorization = .{ .catalog = .{}, .revision = 0, .next_id = 1 }, .authorization_next_id = 1 } };
            try self.refresh();
            const root = try self.principal(0);
            if (!std.mem.eql(u8, &root.grant.public_key, &genesis.root_key)) return error.GenesisMismatch;
            return self;
        }
        pub fn refresh(self: *Self) !void {
            const tail = try self.journal.tail();
            if (tail == 0 or tail < self.head.position) return error.InvalidHistory;
            if (tail == self.head.position) return;
            const entry = (try self.journal.read(tail - 1)) orelse return error.IncompleteHistory;
            const next: Head = switch (entry) {
                .genesis => |value| blk: {
                    if (tail != 1 or !std.mem.eql(u8, &try genesisHash(value.genesis), &self.head.genesis)) return error.GenesisMismatch;
                    break :blk value.head;
                },
                .operation => |record| blk: {
                    if (record.position != tail - 1) return error.InvalidPosition;
                    if (record.request.version != g.version or record.request.realm != self.genesis.realm) return error.WrongProtocolRealm;
                    if (record.previous == null) return error.InvalidHistory;
                    if (self.head.position == record.position and !std.meta.eql(self.head.catalog.root, record.previous)) return error.InvalidHistory;
                    break :blk record.next;
                },
            };
            if (next.version != g.version or next.position != tail or next.position > p.max_counter) return error.InvalidPosition;
            if (next.storage_epoch == 0 or next.storage_epoch > p.max_counter or next.storage_epoch < self.head.storage_epoch) return error.InvalidHistory;
            if (next.history_floor >= next.position or next.history_floor < self.head.history_floor) return error.InvalidHistory;
            if (!std.mem.eql(u8, &next.genesis, &self.head.genesis)) return error.GenesisMismatch;
            try next.catalog.validate();
            try next.authorization.validate();
            if (next.authorization_next_id < next.authorization.next_id or next.authorization_next_id < self.head.authorization_next_id or next.authorization_next_id >= p.Authorization.public_role) return error.InvalidHistory;
            if (next.authorization.revision >= next.position or next.authorization.revision < self.head.authorization.revision) return error.InvalidHistory;
            if (next.catalog.records == 0 or next.authorization.catalog.records == 0) return error.InvalidHistory;
            // A persisted root must include its own publication's sequence and
            // receipt. Detect a wrong/partial root rather than trust a position
            // field that merely claims the proposal became visible.
            if (entry == .operation) {
                const record = entry.operation;
                var proposed = try Catalog.open(self.page_store, next.catalog);
                const caller = (try proposed.get(Sequence, address(.principal, record.request.principal))) orelse return error.InvalidHistory;
                const receipt = (try proposed.get(Receipt, try catalog.key(.receipt, record.request.principal, record.request.sequence, ""))) orelse return error.MissingReceipt;
                if (caller.sequence != record.request.sequence or receipt.position != record.position or !std.mem.eql(u8, &receipt.digest, &try g.digest(record.request))) return error.InvalidHistory;
            }
            // The trusted journal's published head is the materialization root.
            // Recovery reads pages on demand; it never stages or runs handlers.
            self.head = next;
        }
        pub fn state(self: *Self) !Catalog {
            var result = try Catalog.open(self.page_store, self.head.catalog);
            result.record_cache = &self.record_cache;
            result.control_scan_cache = &self.lifetime_scans;
            return result;
        }
        pub fn principal(self: *Self, id: u64) !Principal {
            for (self.principals) |slot| if (slot) |known| {
                if (known.position == self.head.position and known.value.grant.subject == id and
                    std.meta.eql(known.catalog, self.head.catalog) and std.meta.eql(known.authorization, self.head.authorization))
                {
                    self.principal_hits +|= 1;
                    return known.value;
                }
            };
            self.principal_misses +|= 1;
            const value = try auth_ops.principal(self, id);
            self.principals[self.principal_slot] = .{ .position = self.head.position, .catalog = self.head.catalog, .authorization = self.head.authorization, .value = value };
            self.principal_slot = (self.principal_slot + 1) % self.principals.len;
            return value;
        }
        pub fn authorization(self: *Self) !core.authorization_store.Store(PageStore) {
            var store = try core.authorization_store.Store(PageStore).open(self.page_store, self.head.authorization);
            store.catalog.record_cache = &self.authorization_cache;
            store.catalog.control_scan_cache = &self.authorization_scans;
            store.next_id = self.head.authorization_next_id;
            return store;
        }
        /// Domain services bind the subject context to their complete request.
        /// This authenticates and checks current generic requirements without
        /// introducing a domain-specific command or another permission store.
        /// The enclosing storage owner must fence publication against changes
        /// to this authority after the check.
        pub fn authorizeDomain(self: *Self, guard: p.Authorization.Guard, audience: u64) !p.Authorization.Verified {
            try self.refresh();
            return auth_ops.guard(self, guard, audience);
        }
        /// Authenticate a domain's separately signed executor without granting
        /// that executor the original caller's object privileges. The domain
        /// still binds the proof's context and checks its explicit delegation.
        /// Its storage owner holds the same native fence for both identities.
        pub fn authenticateDomain(self: *Self, subject: p.Authorization.Subject, audience: u64) !p.Authorization.Verified {
            try self.refresh();
            return auth_ops.authenticate(self, subject, audience);
        }
        /// Lifetime/dependency usability is separate from a role's permissions.
        /// The caller first establishes current authority and holds its fence.
        pub fn requireResourceLifetime(self: *Self, resource: u64) !void {
            const sample = if (self.clock) |clock| try clock.sample() else null;
            try state_ops.usable(self, try state_ops.resource(self, resource), sample);
        }
        /// The domain authenticates its complete request and holds native
        /// authority exclusion through publication/disclosure. This method does
        /// not acquire another lock or derive execution rights from data rows.
        /// Recovery can only inspect, abort or finish an existing decision.
        pub fn requireTransactionExecution(self: *Self, condition: p.Transaction.Execution, subject: p.Authorization.Subject, recovery: bool) !void {
            try condition.validate();
            if (condition.realm != self.genesis.realm) return error.WrongProtocolRealm;
            const caller = try self.principal(subject.principal());
            const selected: ?u64 = if (subject == .signed) subject.signed.claim.role else null;
            if (recovery and try auth_ops.selectedNativeHas(self, caller, selected, condition.pid, .admin)) return;
            if (!try auth_ops.selectedNativeHas(self, caller, selected, condition.pid, .execute)) return error.Forbidden;
            const current = try self.process(condition.pid);
            const sample = if (self.clock) |clock| try clock.sample() else null;
            try self.executable(current, sample, false);
            if (current.owner != subject.principal()) return error.StaleGeneration;
            if (recovery) {
                if (!try auth_ops.selectedNativeHas(self, caller, selected, condition.pid, .inspect)) return error.Forbidden;
                return;
            }
            if (condition.principal != subject.principal() or current.generation != condition.generation or
                current.code != condition.code or !std.meta.eql(condition.workload, if (current.binding) |binding| @as(?[32]u8, binding.workload) else null))
                return error.StaleGeneration;
        }
        pub fn process(self: *Self, pid: u64) !g.Process {
            var current = try self.state();
            if (try current.get(g.Process, address(.process, pid))) |value| return value;
            if (try current.get(RetiredProcess, address(.retired_process, pid)) != null) return error.RetiredProcess;
            return error.UnknownProcess;
        }
        pub fn query(self: *Self, signed: g.SignedQuery) !g.Response {
            return @import("growing_read.zig").read(self, signed);
        }
        pub fn queryBlocks(self: *Self, signed: g.SignedQuery, hooks: anytype, body: *p.Blocks.Body) !g.Response {
            body.* = .{};
            errdefer body.* = .{};
            if (signed.query.kind != .block_entries and signed.query.kind != .snapshot_read) return error.InvalidRead;
            if (signed.query.kind == .block_entries and signed.query.kind.block_entries.keys[0] == null) return error.InvalidRead;
            self.block_output = body;
            defer self.block_output = null;
            return self.queryWithSnapshots(signed, hooks);
        }
        pub fn queryWithSnapshots(self: *Self, signed: g.SignedQuery, hooks: anytype) !g.Response {
            return @import("growing_read.zig").withSnapshots(self, signed, hooks);
        }
        /// Privileged maintenance must reestablish current realm-wide admin
        /// authority before using the storage adapter. This publishes nothing.
        pub fn authorizeMaintenance(self: *Self, signed: g.SignedRequest) !void {
            if (signed.request.command != .checkpoint and signed.request.command != .storage_fence) return error.Forbidden;
            try self.refresh();
            _ = try self.authenticate(signed);
        }
        /// Physical payload I/O uses the same current native privileges and PID
        /// restriction as its declaration. The physical owner fences this check
        /// through publication/disclosure; a declaration alone grants no access.
        pub fn authorizePayload(self: *Self, operation: p.NativePayload.Operation, proof: p.Authorization.Proof) !g.Payload {
            try operation.subject(proof);
            _ = try self.authenticateDomain(.{ .signed = proof }, operation.payload.pid);
            const subject = try self.principal(proof.claim.principal);
            const needed: p.Permission = if (operation.kind == .read) .inspect else .publish;
            if (!try auth_ops.selectedNativeHas(self, subject, proof.claim.role, operation.payload.pid, needed)) return error.Forbidden;
            const value = try @import("growing_payload.zig").get(self, operation.payload);
            if (operation.kind != .read and value.publisher != proof.claim.principal) return error.Forbidden;
            if (operation.content) |content| {
                if (content.bytes != value.bytes or !std.mem.eql(u8, &content.sha256, &value.sha256)) return error.InvalidPayload;
            }
            return value;
        }
        /// Recheck the exact authorized deletion publication while the local
        /// physical owner holds its native authority fence. This accepts no work.
        pub fn authorizePayloadRetirement(self: *Self, signed: g.SignedRequest) !void {
            if (signed.request.command != .payload_deleted) return error.Forbidden;
            try self.refresh();
            _ = try self.authenticate(signed);
        }
        /// Recheck native disclosure rights while the installed direct owner
        /// holds its current authority fence. This accepts no new work.
        pub fn authorizeEffectAdmissionRead(self: *Self, signed: g.SignedRequest) !void {
            if (signed.request.command != .admit_effect) return error.InvalidEffectSource;
            try self.refresh();
            const caller = try self.authenticate(signed);
            if (!try auth_ops.nativeHas(self, caller, signed.request.command.admit_effect.pid, .inspect)) return error.Forbidden;
        }
        pub fn validateTime(self: *Self, now: core.Time.Sample) !void {
            const bound = self.genesis.max_clock_error_ms orelse return error.UnsupportedDeadline;
            if (now.error_ms > bound or now.unix_ms > p.max_counter) return error.UntrustedTime;
            if (now.unix_ms < self.head.time_floor_ms) return error.ClockRollback;
        }
        fn authenticate(self: *Self, signed: g.SignedRequest) !Principal {
            try g.validate(signed.request);
            if (signed.request.realm != self.genesis.realm) return error.WrongProtocolRealm;
            const principal_value = try self.principal(signed.request.principal);
            const public = try p.Ed25519.PublicKey.fromBytes(principal_value.grant.public_key);
            try p.Ed25519.Signature.fromBytes(signed.signature).verify(&try g.digest(signed.request), public);
            try self.authorize(principal_value, signed.request.command);
            return principal_value;
        }
        fn authorize(self: *Self, principal_value: Principal, command: g.Command) !void {
            if (!principal_value.enabled) return error.Forbidden;
            if (command == .authorization) return;
            const needed: p.Permission = switch (command) {
                .spawn, .create => .spawn,
                .send => .send,
                .begin_turn, .turn, .turn_with_versions, .open_view, .close_view, .admit_effect => .execute,
                .deliver => .delivery,
                .declare_payload, .payload_ready => .publish,
                .dispatch, .observe, .close_effect => .effect,
                else => .admin,
            };
            const pid: ?u64 = switch (command) {
                inline .own, .rotate_worker, .retry, .send, .begin_turn, .turn, .associate, .open_view, .close_view, .admit_effect, .dispatch, .observe, .close_effect, .cancel_effect, .runtime_intent, .runtime_observe, .runtime_upgrade, .activate, .declare_payload, .payload_ready, .retire_payload, .payload_deleted, .collect, .initialize, .@"suspend", .@"resume" => |c| c.pid,
                .turn_with_versions => |command_value| command_value.turn.pid,
                .deliver => |id| (try work_ops.output(self, id)).destination,
                .create_resource => |c| c.writer,
                .terminate, .expire, .expire_suspension => |id| id,
                else => null,
            };
            if (principal_value.grant.pid) |scope| if (pid != scope) return error.Forbidden;
            const permitted = if (command == .send)
                try auth_ops.selectedNativeHas(self, principal_value, command.send.role, pid, needed)
            else
                try auth_ops.nativeHas(self, principal_value, pid, needed);
            if (!permitted) return error.Forbidden;
            if (command == .admit_effect and !try auth_ops.nativeHas(self, principal_value, pid, .effect)) return error.Forbidden;
        }
        fn duplicate(self: *Self, request: g.Request, principal_value: Principal) !?u64 {
            if (request.sequence > principal_value.sequence) {
                if (request.sequence != principal_value.sequence + 1) return error.SequenceGap;
                return null;
            }
            var current = try self.state();
            const receipt = (try current.get(Receipt, try catalog.key(.receipt, request.principal, request.sequence, ""))) orelse return error.MissingReceipt;
            if (!std.mem.eql(u8, &receipt.digest, &try g.digest(request))) return error.ConflictingRetry;
            try state_ops.authorizeReceipt(self, request);
            return receipt.position;
        }
        pub const Prepared = struct { record: Record, storage_control: bool };
        pub fn prepare(self: *Self, signed: g.SignedRequest) !Prepared {
            return self.prepareWithBlocks(signed, null);
        }
        pub fn prepareWithBlocks(self: *Self, signed: g.SignedRequest, body: ?*const p.Blocks.Body) !Prepared {
            self.block_body = body;
            defer self.block_body = null;
            try self.refresh();
            const principal_value = try self.authenticate(signed);
            if (try self.duplicate(signed.request, principal_value) != null) return error.AlreadyCommitted;
            return self.prepareCurrent(signed.request, null);
        }
        /// Closing admission is resource backpressure, never expiry or permission
        /// to discard work. Defaults stay unlimited. Legacy derives its reserve
        /// from fixed catalog array sizes; growing catalogs have none, so the
        /// reserve is `genesis.control_reserve`, an explicit reviewed band
        /// rather than a computed worst case. Commands that only resolve
        /// existing obligations (revocation, retry, termination, expiry,
        /// closing a view/effect/resource, delivery, observation, checkpoint,
        /// reassigning ownership, and a turn that admits no new output/effect)
        /// remain admissible past the ceiling; commands that grow the journal
        /// with new obligations do not, until the reserve is exhausted too.
        fn checkCapacity(self: *Self, command: g.Command) !void {
            const ceiling = self.genesis.admission_ceiling orelse return;
            if (self.head.position < ceiling) return;
            if (self.head.position >= ceiling + self.genesis.control_reserve) return error.ControlCapacity;
            if (!try self.controlCommand(command)) return error.AdmissionClosed;
        }
        pub fn controlCommand(self: *Self, command: g.Command) !bool {
            return switch (command) {
                .authorization => |value| try auth_ops.controlCommand(self, value),
                .revoke, .retry, .terminate, .expire, .own, .rotate_worker, .begin_turn, .close_view, .retire_resource, .expire_resource, .reclaim_resource, .deliver, .observe, .close_effect, .cancel_effect, .checkpoint, .storage_fence, .payload_ready, .retire_payload, .payload_deleted, .collect => true,
                .grant_resource => |value| value.permissions == 0,
                .turn => |turn| control: {
                    if (turn.effect != null) break :control false;
                    for (turn.outputs) |output| if (output != null) break :control false;
                    break :control true;
                },
                .turn_with_versions => |value| try self.controlCommand(.{ .turn = value.turn }),
                .runtime_intent => |value| value.desired == .stopped,
                .runtime_observe, .@"suspend", .expire_suspension => true,
                else => false,
            };
        }
        /// Authentication, permission and retry validation must have completed
        /// at this head. Publication CAS rejects every intervening transition.
        fn prepareCurrent(self: *Self, request: g.Request, verified: ?VerifiedEffectIntent) !Prepared {
            if (request.command == .admit_effect) {
                const proof = verified orelse return error.UnverifiedEffectIntent;
                if (proof.position != self.head.position) return error.Conflict;
                if (!std.meta.eql(proof.source, request.command.admit_effect.source)) return error.InvalidEffectSource;
            }
            if (self.head.position >= p.max_counter) return error.InvalidPosition;
            try self.checkCapacity(request.command);
            const descriptors = g.blockMutations(request.command);
            if (descriptors[0] != null) {
                const empty: p.Blocks.Body = .{};
                p.Blocks.verify(descriptors, self.block_body orelse &empty) catch return error.InvalidBlockBody;
            } else if (self.block_body != null) return error.InvalidBlockBody;
            var storage_control = try self.controlCommand(request.command);
            for (descriptors) |slot| if (slot) |mutation| if (mutation.value != null) {
                storage_control = false;
            };
            if (@hasDecl(PageStore, "begin")) try self.page_store.begin(self.head.storage_epoch + @as(u64, if (request.command == .storage_fence) 1 else 0), storage_control);
            defer if (@hasDecl(PageStore, "discard")) self.page_store.discard();
            var candidate = try self.state();
            var pending: catalog.Candidate = .{};
            switch (request.command) {
                .grant, .create_principal, .send, .open_view, .close_view, .turn, .turn_with_versions, .deliver => candidate.pending = &pending,
                else => {},
            }
            var next = self.head;
            const needs_time = switch (request.command) {
                .authorization, .grant, .create_principal, .revoke, .terminate, .close_view, .grant_resource, .retire_resource, .checkpoint, .storage_compact, .runtime_observe, .payload_ready, .retire_payload, .payload_deleted, .collect => false,
                .reclaim_resource => |id| ((try state_ops.resource(self, id)).history_ms orelse 0) > 0,
                .runtime_intent => |c| c.desired == .running,
                .close_effect => |c| c.reason == .deadline,
                .deliver => |id| (try self.process((try work_ops.output(self, id)).source)).lifecycle == .running,
                .cancel_effect => |c| (try self.process(c.pid)).lifecycle == .running,
                .expire => |id| needs: {
                    work_ops.expired(self, try self.process(id), null) catch |err| switch (err) {
                        error.ClockUnavailable => break :needs true,
                        else => return err,
                    };
                    break :needs false;
                },
                .spawn => |c| c.work_before_ms != null,
                .create => |c| c.process.work_before_ms != null,
                else => true,
            };
            const sample = if (needs_time) (if (self.clock) |clock| try clock.sample() else null) else null;
            if (sample) |now| {
                try self.validateTime(now);
                next.time_floor_ms = now.unix_ms;
            }
            // Delivery contributes six keys at most and does not change the
            // caller record. Its final mutation can include both retry records.
            var mutations: [core.pages.mutation_batch]core.pages.Mutation = undefined;
            const count: usize = if (request.command == .deliver)
                try work_ops.prepareDelivery(self, &candidate, request, sample, mutations[0..6])
            else count: {
                try self.apply(&candidate, &next, request, sample);
                break :count 0;
            };
            // Grant changes may target this caller only when the root's own
            // identity is unchanged; administrative root replacement is invalid.
            var principal_value = (try candidate.get(Sequence, address(.principal, request.principal))) orelse return error.InvalidHistory;
            principal_value.sequence = request.sequence;
            mutations[count] = try catalog.putMutation(address(.principal, request.principal), principal_value);
            mutations[count + 1] = try catalog.putMutation(try catalog.key(.receipt, request.principal, request.sequence, ""), Receipt{ .position = self.head.position, .digest = try g.digest(request) });
            try candidate.mutate(mutations[0 .. count + 2]);
            try candidate.flush();
            next.catalog = candidate.snapshot;
            next.position += 1;
            if (@hasDecl(PageStore, "finish")) try self.page_store.finish();
            return .{ .storage_control = storage_control, .record = .{ .position = self.head.position, .previous = self.head.catalog.root, .next = next, .request = request, .time = sample } };
        }
        pub fn commit(self: *Self, prepared: Prepared) !u64 {
            const accepted = if (@hasDecl(Journal, "appendControlled"))
                try self.journal.appendControlled(prepared.record.position, .{ .operation = prepared.record }, prepared.storage_control)
            else
                try self.journal.append(prepared.record.position, .{ .operation = prepared.record });
            if (!accepted) return error.Conflict;
            self.head = prepared.record.next;
            return prepared.record.position;
        }
        pub fn submit(self: *Self, signed: g.SignedRequest) !u64 {
            return self.submitWithBlocks(signed, null);
        }
        pub fn submitWithBlocks(self: *Self, signed: g.SignedRequest, body: ?*const p.Blocks.Body) !u64 {
            return self.submitVerified(signed, body, null, {});
        }
        /// Same authority path with caller-owned, infallible stage boundaries.
        /// No observer participates in authentication or determines a result.
        pub fn submitObserved(self: *Self, signed: g.SignedRequest, body: ?*const p.Blocks.Body, observer: anytype) !u64 {
            return self.submitVerified(signed, body, null, observer);
        }
        /// Trusted service composition only. The service must verify the exact
        /// committed Queue row under current read/acquire policy before calling.
        /// No proof is carried over the native command transport.
        pub fn admitCommittedEffect(self: *Self, signed: g.SignedRequest, verified: VerifiedEffectIntent) !u64 {
            if (signed.request.command != .admit_effect) return error.InvalidEffectSource;
            return self.submitVerified(signed, null, verified, {});
        }
        fn submitVerified(self: *Self, signed: g.SignedRequest, body: ?*const p.Blocks.Body, verified: ?VerifiedEffectIntent, observer: anytype) !u64 {
            // A local journal may sequence complete submissions before private
            // staging. This is scheduling, never authority: explicit prepared
            // candidates still require the same conditional append, and every
            // queued submission refreshes and authenticates after admission.
            if (@hasDecl(Journal, "beginSubmission")) try self.journal.beginSubmission();
            defer if (@hasDecl(Journal, "beginSubmission")) self.journal.endSubmission();
            self.block_body = body;
            defer self.block_body = null;
            if (@TypeOf(observer) != void) observer.step(.refresh);
            try self.refresh();
            if (@TypeOf(observer) != void) observer.step(.authenticate);
            const principal_value = try self.authenticate(signed);
            if (@TypeOf(observer) != void) observer.step(.lookup);
            if (try self.duplicate(signed.request, principal_value)) |receipt| return receipt;
            if (@TypeOf(observer) != void) observer.step(.prepare);
            const prepared = try self.prepareCurrent(signed.request, verified);
            if (@TypeOf(observer) != void) observer.step(.append);
            return self.commit(prepared);
        }
        /// Privileged host projection. Public callers use the signed query;
        /// installed admission returns it only after current command admission.
        pub fn effectAdmission(self: *Self, pid: u64, key: [32]u8) !?g.Effect {
            var current = try self.state();
            const original = try current.get(EffectAdmission, try catalog.key(.effect_admission, pid, 0, &key)) orelse return null;
            const value = work_ops.effect(self, original.effect) catch |err| switch (err) {
                error.UnknownEffect => return error.EffectCollected,
                else => return err,
            };
            if (value.pid != pid or value.source == null or !std.meta.eql(value.source.?, original.commitment)) return error.InvalidHistory;
            return value;
        }
        pub fn before(self: *Self, sample: ?core.Time.Sample, deadline: u64) !void {
            _ = self.genesis.max_clock_error_ms orelse return error.UnsupportedDeadline;
            const now = sample orelse return error.ClockUnavailable;
            try now.before(deadline);
        }
        pub fn executable(self: *Self, process_value: g.Process, sample: ?core.Time.Sample, settlement: bool) !void {
            if (process_value.lifecycle != .running) return error.RetiredProcess;
            if (process_value.failure != null) return error.BlockedProcess;
            if (process_value.control) |control| if (control.phase != .ready) return error.InvalidLifecycle;
            try self.admissible(process_value, sample, settlement);
            if (process_value.control != null) try @import("growing_lifecycle.zig").required(self, process_value, sample);
        }
        pub fn provisionable(self: *Self, process_value: g.Process, sample: ?core.Time.Sample) !void {
            if (process_value.lifecycle != .running) return error.RetiredProcess;
            if (process_value.failure != null) return error.BlockedProcess;
            try self.admissible(process_value, sample, false);
        }
        /// A handler failure blocks execution, not the durable mailbox. New
        /// external admission still obeys work lifetime and required state.
        fn admissible(self: *Self, process_value: g.Process, sample: ?core.Time.Sample, settlement: bool) !void {
            if (process_value.lifecycle != .running) return error.RetiredProcess;
            if (process_value.control) |control| if (control.phase == .suspended) try self.before(sample, control.resume_before_ms.?);
            if (process_value.work_before_ms) |cutoff| try self.before(sample, if (settlement and process_value.turn_permit != null) process_value.settle_before_ms.? else cutoff);
            try state_ops.dependencies(self, process_value.pid, sample);
        }
        fn apply(self: *Self, candidate: *Catalog, next: *Head, request: g.Request, sample: ?core.Time.Sample) !void {
            const position = self.head.position;
            switch (request.command) {
                .authorization => try auth_ops.apply(self, candidate, next, request),
                .grant, .create_principal => |grant| {
                    _ = grant;
                    try auth_ops.nativeGrant(self, candidate, next, request);
                },
                .revoke => try auth_ops.nativeRevoke(self, next, request),
                .declare_payload, .payload_ready, .retire_payload, .payload_deleted => try @import("growing_payload.zig").apply(self, candidate, request, sample),
                .spawn => |create| {
                    if ((create.work_before_ms == null) != (create.settle_before_ms == null)) return error.InvalidLifetime;
                    if (create.work_before_ms) |cutoff| {
                        if (create.settle_before_ms.? <= cutoff) return error.InvalidLifetime;
                        try self.before(sample, cutoff);
                    }
                    try candidate.put(address(.process, position), g.Process{ .pid = position, .allow_collection = create.allow_collection, .code = create.code, .work_before_ms = create.work_before_ms, .settle_before_ms = create.settle_before_ms });
                    try auth_ops.object(self, next, .{ .kind = .process, .id = position }, p.all_permissions);
                },
                .own => |own| {
                    var process_value = try self.process(own.pid);
                    if (process_value.binding != null) return error.RuntimeActivationRequired;
                    try self.executable(process_value, sample, true);
                    if (process_value.generation != own.expected_generation) return error.StaleGeneration;
                    const worker = try self.principal(own.worker);
                    if (!try auth_ops.nativeHas(self, worker, own.pid, .execute)) return error.Forbidden;
                    if (worker.grant.pid) |scope| if (scope != own.pid) return error.Forbidden;
                    process_value.generation += 1;
                    process_value.owner = own.worker;
                    try candidate.put(address(.process, own.pid), process_value);
                },
                .rotate_worker => |rotation| {
                    if (request.principal != 0 or rotation.worker == 0) return error.Forbidden;
                    var process_value = try self.process(rotation.pid);
                    if (process_value.binding != null) return error.RuntimeActivationRequired;
                    try self.executable(process_value, sample, true);
                    if (process_value.generation != rotation.expected_generation) return error.StaleGeneration;
                    const worker = try self.principal(rotation.worker);
                    const required = p.permission(.inspect) | p.permission(.execute);
                    if (worker.grant.pid != rotation.pid or worker.grant.permissions != rotation.expected_permissions or
                        worker.grant.permissions & required != required or
                        !std.mem.eql(u8, &worker.grant.public_key, &rotation.expected_public_key) or
                        std.mem.eql(u8, &rotation.expected_public_key, &rotation.public_key)) return error.Forbidden;
                    _ = try p.Ed25519.PublicKey.fromBytes(rotation.public_key);
                    // Preserve both epoch (resource policy) and signed sequence.
                    // A key rotation cannot restore a revoked resource grant.
                    process_value.generation += 1;
                    process_value.owner = rotation.worker;
                    try auth_ops.rotate(self, next, rotation.worker, rotation.public_key);
                    try candidate.put(address(.process, rotation.pid), process_value);
                },
                .send => |send| {
                    var process_value = try self.process(send.pid);
                    try self.admissible(process_value, sample, false);
                    process_value.admitted += 1;
                    const input: g.Input = .{ .position = position, .ordinal = process_value.admitted, .value = send.value, .origin = .{ .external = .{ .principal = request.principal, .policy_revision = (try self.principal(request.principal)).revision } } };
                    const caller = try self.principal(request.principal);
                    const claim: p.Authorization.Claim = .{ .definition = g.current_definition, .realm = request.realm, .principal = request.principal, .credential_epoch = caller.credential_epoch, .role = (try auth_ops.actor(self, request.principal, send.role)).role, .audience = send.pid, .context = try p.Authorization.inputContext(send.value) };
                    try candidate.mutate(&.{
                        try catalog.putMutation(try catalog.key(.mailbox, send.pid, input.ordinal, ""), input),
                        try catalog.putMutation(address(.process, send.pid), process_value),
                        try catalog.putMutation(try catalog.key(.authorization_origin, send.pid, input.position, ""), claim),
                    });
                },
                .retry => |command| {
                    var process_value = try self.process(command.pid);
                    if (process_value.lifecycle != .running) return error.RetiredProcess;
                    if (process_value.generation != command.expected_generation) return error.StaleGeneration;
                    if (process_value.failure == null or process_value.failure != command.failure_input) return error.InvalidFailure;
                    _ = try state_ops.nextInput(self, process_value, command.failure_input);
                    process_value.failure = null;
                    // Validate current work lifetime/dependencies after clearing
                    // only the candidate's block. No accepted input is skipped.
                    try self.executable(process_value, sample, false);
                    try @import("growing_lifecycle.zig").restartBinding(&process_value, position);
                    try @import("growing_lifecycle.zig").fence(&process_value);
                    try candidate.put(address(.process, command.pid), process_value);
                },
                .terminate, .expire => |pid| {
                    var process_value = try self.process(pid);
                    if (process_value.lifecycle != .running) return error.RetiredProcess;
                    if (request.command == .expire) try work_ops.expired(self, process_value, sample);
                    process_value.lifecycle = if (request.command == .expire) .expired else .terminated;
                    process_value.cancelled = process_value.admitted - process_value.consumed;
                    process_value.owner = null;
                    process_value.turn_permit = null;
                    try candidate.put(address(.process, pid), process_value);
                    try state_ops.retireIndexes(candidate, pid);
                },
                .create_resource, .grant_resource, .associate, .open_view, .close_view, .retire_resource, .expire_resource, .reclaim_resource, .begin_turn, .turn, .turn_with_versions => try state_ops.apply(self, candidate, next, request, sample),
                .deliver => unreachable, // Prepared with its retry records above.
                .admit_effect, .dispatch, .observe, .close_effect, .cancel_effect => try work_ops.apply(self, candidate, request, sample),
                .runtime_intent, .runtime_observe, .runtime_upgrade, .activate => try @import("growing_runtime.zig").apply(self, candidate, next, request, sample),
                .create, .initialize, .@"suspend", .@"resume", .expire_suspension => {
                    try @import("growing_lifecycle.zig").apply(self, candidate, request, sample);
                    if (request.command == .create) try auth_ops.object(self, next, .{ .kind = .process, .id = position }, p.all_permissions);
                },
                .collect => |command| {
                    try @import("growing_collection.zig").apply(self, candidate, next, command);
                    next.last_collection = position;
                },
                .storage_compact => try core.StorageCompact.step(self, candidate, next),
                .storage_fence => {
                    const now = sample orelse return error.ClockUnavailable;
                    try self.validateTime(now);
                    if (next.storage_epoch == p.max_counter) return error.InvalidPosition;
                    next.storage_epoch += 1;
                    next.compaction = .{};
                },
                .checkpoint => {
                    if (!self.genesis.allow_history_trim) return error.RetentionNotEnabled;
                    // This publication is itself a complete root checkpoint.
                    // Keep it (or a newer complete head) in the journal so
                    // recovery never guesses a root from provider discovery.
                    next.history_floor = position;
                },
            }
        }
    };
}
