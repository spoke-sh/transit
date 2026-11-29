//! Direct catalog lifecycle. The control log admits exact work and reserves
//! names; only the Table acceptance log publishes its definition and row state.
//! Callers serialize this owner's directory and DDL methods. Data scans and row
//! writes use separately acquired Table owners and never publish a catalog root.
const std = @import("std");
const c = @import("root.zig");
const p = c.protocol;
const d = p.DataLifecycle;
const a = c.TableAuthority;
const s = c.storage;
const r = @import("DirectCatalogRecords.zig");
const Store = @import("DirectCatalogStore.zig");
const IntentStore = @import("DirectCatalogIntent.zig");
const N = c.DirectNamespace;
const Dependency = c.DirectDependency;
const Resource = c.DirectResource;
const L = c.DirectLog;
const DocumentTree = c.DirectDocumentTree;
const P = s.TablePartition;
const pages = s.TreeStore.pages;
const Self = @This();
const ProtectedTransactionOwner = struct { key: [32]u8, plan: c.DirectRecord.Reference };

pub const Routing = @import("DirectTableRouting.zig");
pub const Configuration = r.Configuration;
pub const RecoveryState = Store.RecoveryState;
pub const Request = r.Request;
pub const Intent = r.Intent;
pub const Properties = r.Properties;
pub const Options = struct {
    resident_pages: usize = 16,
    /// All resident request owners share the current fenced routing coverage.
    routing: ?*Routing.Coverage = null,
    routing_gate: ?Routing.Gate = null,
    index_work_bytes: usize = 64 * 1024 * 1024,
    /// Durable token capacity, independent of the bounded resident page cache.
    /// Exhaustion refuses new bindings; it never forgets accepted identities.
    client_token_quota: u64 = 1_000_000,
    source_operation_quota: u64 = 1_000_000,
    source_byte_quota: u64 = 64 * 1024 * 1024 * 1024,
    /// Maximum sources in one newly admitted historical selection.
    history_selection_limit: u64 = 1_000_000,
    transaction_limits: p.Transaction.Limits = c.DirectTransaction.default_limits,
    transaction_account_limits: c.DirectClientToken.TransactionReservations = .defaults,
    /// Same bounded log owner profiles used by the embedding data service.
    logs: c.DirectTransactionLog.Options = .{},
    table: P.Options = .{},
    /// Optional same-storage-owner hint, serialized by the embedding host.
    /// No request allocations, permission or retained read are cached here.
    table_recovery: ?*?P.RecoveryState = null,
    /// Optional disposable prefix array indexed by `object % len`, used when
    /// the caller holds exclusive directory access across all Table stripes.
    table_recoveries: ?[]?P.RecoveryState = null,
    stream_recovery: ?*?s.StreamPartition.RecoveryState = null,
    stream_recoveries: ?[]?s.StreamPartition.RecoveryState = null,
    queue_recovery: ?*?s.QueuePartition.RecoveryState = null,
    queue_recoveries: ?[]?s.QueuePartition.RecoveryState = null,
    /// Optional bounded live-owner slot. The host serializes borrowing, binds
    /// its provider/allocator lifetime and destroys it before storage replacement.
    table_owner: ?*?CachedTable = null,
    /// Optional additional live-owner slots within the same serialized workspace.
    table_owners: ?[]?CachedTable = null,
};

pub const CachedTable = struct {
    seed: s.TableDeclaration.Stored,
    namespace: u64 = 0,
    name: ?a.Name = null,
    table: P,
};

/// The service implements these callbacks using the existing native authority.
/// make_guard returns an independently owned context in the supplied request
/// allocator; later callbacks must not overwrite an earlier guard's identity.
/// Its optional final argument is an additional acceptance prerequisite. The
/// provider checks it with the primary guard under the same authority fence.
/// Observation and cancellation retain primary rights without requiring new
/// acceptance rights from the original prerequisite subject.
pub const Policy = struct {
    context: *anyopaque,
    subject: p.Authorization.Subject,
    effective_role: ?u64 = null,
    make_guard: *const fn (*anyopaque, std.mem.Allocator, p.Authorization.Guard, ?p.Authorization.Guard) anyerror!P.Guard,
    registered: *const fn (*anyopaque, a.Kind, u64) anyerror!?p.Authorization.Object,
    native_resource: ?Resource.Native = null,
    /// Called only inside make_guard's held native authority fence. Each
    /// capability retains its own context through policy wrappers.
    execution: ?struct {
        context: *anyopaque,
        verify: *const fn (*anyopaque, p.Transaction.Execution, bool) anyerror!void,
    } = null,
};
pub const View = struct {
    table: P,
    properties: Properties,
    document: ?c.fuze.DocumentDdl.Policy,
    recovery_state: ?*?P.RecoveryState = null,
    owner_slot: ?*?CachedTable = null,
    seed: ?s.TableDeclaration.Stored = null,
    pub fn deinit(self: *View) void {
        if (self.recovery_state) |slot| {
            if (self.table.recoveryState()) |known| {
                if (slot.* == null or slot.*.?.root.partition != known.root.partition or
                    slot.*.?.root.next_lsn <= known.root.next_lsn) slot.* = known;
            } else |_| slot.* = null;
        }
        if (self.owner_slot) |slot| {
            if (self.table.recoveryState()) |_| {
                if (slot.*) |*previous| previous.table.deinit();
                slot.* = .{ .seed = self.seed.?, .namespace = self.properties.namespace, .name = self.properties.name, .table = self.table };
            } else |_| self.table.deinit();
        } else self.table.deinit();
        self.* = undefined;
    }
};
pub const Current = struct {
    view: View,
    authority: c.DirectReadAuthority,
    page: ?P.CurrentPage,
    pub fn deinit(self: *Current) void {
        if (self.page) |*page| page.deinit();
        self.view.deinit();
        self.* = undefined;
    }
};
pub const CurrentRead = struct {
    current: Current,
    selection: union(enum) { key: ?P.OwnedRow, rows: P.RowPage },
    pub fn deinit(self: *CurrentRead) void {
        switch (self.selection) {
            .key => |*maybe| if (maybe.*) |*row| row.deinit(),
            .rows => |*page| page.deinit(),
        }
        self.current.deinit();
        self.* = undefined;
    }
};
/// Owned retained interpretation and its current native authorization objects,
/// resolved through one acquired Table owner. This is not a retention pin.
pub const SnapshotRead = struct {
    definition: P.SnapshotDefinition,
    authority: c.DirectReadAuthority,
    pub fn deinit(self: *SnapshotRead) void {
        self.definition.deinit();
        self.* = undefined;
    }
};
pub const HistoryRead = struct {
    definition: P.HistoryDefinition,
    authority: c.DirectReadAuthority,
    pub fn deinit(self: *HistoryRead) void {
        self.definition.deinit();
        self.* = undefined;
    }
};
pub const Observation = union(enum) {
    not_observed,
    admitted: r.Operation,
    committed: P.Evidence,
    finalizing: struct { evidence: P.Evidence, operation: r.Operation },
    rejected: r.Operation,
    cancelled: r.Operation,
};
pub const Listed = struct { interpretation: d.Definition, namespace: u64, name: a.Name, position: d.Position, changed_lsn: u64 };
pub const Preview = struct {
    pub const Basis = struct { interpretation: s.TableDeclaration.Stored, position: d.Position, changed_lsn: u64, row_count: u64 };
    binding: d.Binding,
    directory_position: d.Position,
    current: ?Basis,
    reason: r.Reason,
    work: ?c.fuze.TableEvolution.Work = null,
    rebuild_key: bool = false,
    schema_fingerprint: ?[32]u8 = null,
};
pub const RowPreview = struct {
    binding: d.Binding,
    directory_position: d.Position,
    current: Preview.Basis,
    reason: enum { none, stale_definition, stale_data, object_conflict },
};
pub const Page = struct {
    entries: [pages.page_entries]?Listed = @splat(null),
    next: ?pages.Key = null,
    directory_position: d.Position,
    consistency: enum { independent } = .independent,
};

allocator: std.mem.Allocator,
store: Store,
data_log: s.TransitLog.Log,
data_objects: s.TransitObjectStore.ObjectStore,
local_routes: Routing.Coverage = .{},
route_index: ?s.TreeStore = null,
options: Options,
/// Borrowed only during one signed read dispatch; never retained between calls.
transaction_read: ?c.DirectTransactionRead.Context = null,
/// Borrowed only during the enclosing trusted host dispatch.
log_environment: ?*const c.DirectTransactionLog.Environment = null,
document_secret: ?*const [32]u8 = null,
/// Borrowed only during the protected owner call, never cached authority.
queue_transfer_owner: ?ProtectedTransactionOwner = null,
capture_owner: ?ProtectedTransactionOwner = null,
/// Failure injection after the Table acceptance and before its caller reply.
lose_table_reply: bool = false,
/// Failure injection after the original coordination acceptance.
lose_transaction_reply: bool = false,
verified_records: [8]?c.DirectRecord.Reference = @splat(null),
verified_record_next: usize = 0,
verified_dml_intents: [8]?c.DirectTableIntent.Reference = @splat(null),
verified_dml_intent_next: usize = 0,
verified_data_bindings: [8]?d.Binding = @splat(null),
verified_data_binding_next: usize = 0,
verified_stream_bindings: [8]?c.DirectStreamMutation.Binding = @splat(null),
verified_stream_binding_next: usize = 0,
verified_queue_bindings: [8]?c.DirectQueueMutation.Binding = @splat(null),
verified_queue_binding_next: usize = 0,
verified_workload_intents: [8]?VerifiedWorkloadIntent = @splat(null),
verified_workload_intent_next: usize = 0,

pub const VerifiedWorkloadIntent = struct {
    reference: c.DirectWorkloadIntent.Reference,
    work: union(enum) {
        stream: p.LogWorkload.StreamRequest,
        queue: p.LogWorkload.QueueRequest,
    },
};

pub fn init(allocator: std.mem.Allocator, configuration: Configuration, control_log: s.TransitLog.Log, control_objects: s.TransitObjectStore.ObjectStore, data_log: s.TransitLog.Log, data_objects: s.TransitObjectStore.ObjectStore, options: Options) !Self {
    var catalog: Self = undefined;
    try catalog.initInPlace(allocator, configuration, control_log, control_objects, data_log, data_objects, options);
    return catalog;
}
pub fn initInPlace(self: *Self, allocator: std.mem.Allocator, configuration: Configuration, control_log: s.TransitLog.Log, control_objects: s.TransitObjectStore.ObjectStore, data_log: s.TransitLog.Log, data_objects: s.TransitObjectStore.ObjectStore, options: Options) !void {
    if (options.index_work_bytes == 0 or options.client_token_quota == 0) return error.InvalidStorageBudget;
    self.* = .{ .allocator = allocator, .store = try Store.init(allocator, configuration, control_log, control_objects, options.resident_pages), .data_log = data_log, .data_objects = data_objects, .options = options };
}
pub fn deinit(self: *Self) void {
    if (self.route_index) |*index| index.deinit();
    self.store.deinit();
    self.* = undefined;
}
pub fn recover(self: *Self) !void {
    self.local_routes = .{};
    self.verified_records = @splat(null);
    self.verified_dml_intents = @splat(null);
    self.verified_data_bindings = @splat(null);
    self.verified_stream_bindings = @splat(null);
    self.verified_queue_bindings = @splat(null);
    self.verified_workload_intents = @splat(null);
    try self.store.recover();
}

pub fn rememberVerifiedRecord(self: *Self, reference: c.DirectRecord.Reference) void {
    for (self.verified_records) |slot| if (slot) |known| {
        if (std.meta.eql(known, reference)) return;
    };
    self.verified_records[self.verified_record_next] = reference;
    self.verified_record_next = (self.verified_record_next + 1) % self.verified_records.len;
}
fn verifyDirectRecord(self: *Self, allocator: std.mem.Allocator, reference: c.DirectRecord.Reference) !void {
    for (self.verified_records) |slot| if (slot) |known| {
        if (std.meta.eql(known, reference)) {
            var name: [96]u8 = undefined;
            const path = try c.DirectRecord.key(reference, &name);
            const metadata = try self.data_objects.head(path) orelse return error.DirectRecordMissing;
            if (metadata.size != reference.content.bytes or !std.mem.eql(u8, &metadata.sha256, &reference.content.sha256)) return error.InvalidDirectRecord;
            return;
        }
    };
    try c.DirectRecord.verify(allocator, self.data_objects, reference);
    self.rememberVerifiedRecord(reference);
}
pub fn rememberVerifiedDataBinding(self: *Self, binding: d.Binding) void {
    for (self.verified_data_bindings) |slot| if (slot) |known| {
        if (std.meta.eql(known, binding)) return;
    };
    self.verified_data_bindings[self.verified_data_binding_next] = binding;
    self.verified_data_binding_next = (self.verified_data_binding_next + 1) % self.verified_data_bindings.len;
}
pub fn rememberVerifiedDmlIntent(self: *Self, reference: c.DirectTableIntent.Reference) void {
    for (self.verified_dml_intents) |slot| if (slot) |known| {
        if (std.meta.eql(known, reference)) {
            self.rememberVerifiedDataBinding(reference.binding);
            return;
        }
    };
    self.verified_dml_intents[self.verified_dml_intent_next] = reference;
    self.verified_dml_intent_next = (self.verified_dml_intent_next + 1) % self.verified_dml_intents.len;
    self.rememberVerifiedDataBinding(reference.binding);
}
fn isVerifiedDmlIntent(self: *Self, reference: c.DirectTableIntent.Reference) !bool {
    for (self.verified_dml_intents) |slot| if (slot) |known| {
        if (std.meta.eql(known, reference)) {
            var name: [96]u8 = undefined;
            const path = try c.DirectTableIntentStore.key(reference, &name);
            const metadata = try self.data_objects.head(path) orelse return false;
            return metadata.size == reference.content.bytes and std.mem.eql(u8, &metadata.sha256, &reference.content.sha256);
        }
    };
    return false;
}
fn claimDataBinding(self: *Self, binding: d.Binding) !void {
    for (self.verified_data_bindings) |slot| if (slot) |known| {
        if (std.meta.eql(known.identity, binding.identity)) {
            var name: [96]u8 = undefined;
            const object_key = try c.OperationBinding.key(binding.identity, &name);
            if (try self.data_objects.head(object_key)) |metadata| {
                var buf: [c.OperationBinding.max_bytes]u8 = undefined;
                const expected = try c.OperationBinding.encodeData(known, &buf);
                if (metadata.size == expected.bytes.len and std.mem.eql(u8, &metadata.sha256, &expected.sha256)) {
                    try known.requireSame(binding);
                    return;
                }
            }
            break;
        }
    };
    try c.OperationBinding.claim(self.allocator, self.data_objects, binding);
    self.rememberVerifiedDataBinding(binding);
}
pub fn rememberVerifiedStreamBinding(self: *Self, binding: c.DirectStreamMutation.Binding) void {
    for (self.verified_stream_bindings) |slot| if (slot) |known| {
        if (std.meta.eql(known, binding)) return;
    };
    self.verified_stream_bindings[self.verified_stream_binding_next] = binding;
    self.verified_stream_binding_next = (self.verified_stream_binding_next + 1) % self.verified_stream_bindings.len;
}
pub fn claimStreamBinding(self: *Self, allocator: std.mem.Allocator, objects: s.TransitObjectStore.ObjectStore, binding: c.DirectStreamMutation.Binding) !void {
    for (self.verified_stream_bindings) |slot| if (slot) |known| {
        if (std.meta.eql(known.operation, binding.operation)) {
            var name: [96]u8 = undefined;
            const object_key = try c.OperationBinding.key(binding.operation, &name);
            if (try objects.head(object_key)) |metadata| {
                var buf: [c.OperationBinding.max_bytes]u8 = undefined;
                const expected = try c.OperationBinding.encodeStream(known, &buf);
                if (metadata.size == expected.bytes.len and std.mem.eql(u8, &metadata.sha256, &expected.sha256)) {
                    try known.requireSame(binding);
                    return;
                }
            }
            break;
        }
    };
    try c.OperationBinding.claimStream(allocator, objects, binding);
    self.rememberVerifiedStreamBinding(binding);
}
pub fn verifyStreamBinding(self: *Self, allocator: std.mem.Allocator, objects: s.TransitObjectStore.ObjectStore, binding: c.DirectStreamMutation.Binding) !void {
    for (self.verified_stream_bindings) |slot| if (slot) |known| {
        if (std.meta.eql(known.operation, binding.operation)) {
            var name: [96]u8 = undefined;
            const object_key = try c.OperationBinding.key(binding.operation, &name);
            if (try objects.head(object_key)) |metadata| {
                var buf: [c.OperationBinding.max_bytes]u8 = undefined;
                const expected = try c.OperationBinding.encodeStream(known, &buf);
                if (metadata.size == expected.bytes.len and std.mem.eql(u8, &metadata.sha256, &expected.sha256)) {
                    try known.requireSame(binding);
                    return;
                }
            }
            break;
        }
    };
    if (try c.OperationBinding.lookupStream(allocator, objects, binding.operation)) |known| {
        try known.requireSame(binding);
        self.rememberVerifiedStreamBinding(known);
    }
}
pub fn rememberVerifiedQueueBinding(self: *Self, binding: c.DirectQueueMutation.Binding) void {
    for (self.verified_queue_bindings) |slot| if (slot) |known| {
        if (std.meta.eql(known, binding)) return;
    };
    self.verified_queue_bindings[self.verified_queue_binding_next] = binding;
    self.verified_queue_binding_next = (self.verified_queue_binding_next + 1) % self.verified_queue_bindings.len;
}
pub fn claimQueueBinding(self: *Self, allocator: std.mem.Allocator, objects: s.TransitObjectStore.ObjectStore, binding: c.DirectQueueMutation.Binding) !void {
    for (self.verified_queue_bindings) |slot| if (slot) |known| {
        if (std.meta.eql(known.operation, binding.operation)) {
            var name: [96]u8 = undefined;
            const object_key = try c.OperationBinding.key(binding.operation, &name);
            if (try objects.head(object_key)) |metadata| {
                var buf: [c.OperationBinding.max_bytes]u8 = undefined;
                const expected = try c.OperationBinding.encodeQueue(known, &buf);
                if (metadata.size == expected.bytes.len and std.mem.eql(u8, &metadata.sha256, &expected.sha256)) {
                    try known.requireSame(binding);
                    return;
                }
            }
            break;
        }
    };
    try c.OperationBinding.claimQueue(allocator, objects, binding);
    self.rememberVerifiedQueueBinding(binding);
}
pub fn verifyQueueBinding(self: *Self, allocator: std.mem.Allocator, objects: s.TransitObjectStore.ObjectStore, binding: c.DirectQueueMutation.Binding) !void {
    for (self.verified_queue_bindings) |slot| if (slot) |known| {
        if (std.meta.eql(known.operation, binding.operation)) {
            var name: [96]u8 = undefined;
            const object_key = try c.OperationBinding.key(binding.operation, &name);
            if (try objects.head(object_key)) |metadata| {
                var buf: [c.OperationBinding.max_bytes]u8 = undefined;
                const expected = try c.OperationBinding.encodeQueue(known, &buf);
                if (metadata.size == expected.bytes.len and std.mem.eql(u8, &metadata.sha256, &expected.sha256)) {
                    try known.requireSame(binding);
                    return;
                }
            }
            break;
        }
    };
    if (try c.OperationBinding.lookupQueue(allocator, objects, binding.operation)) |known| {
        try known.requireSame(binding);
        self.rememberVerifiedQueueBinding(known);
    }
}
pub fn rememberVerifiedWorkloadIntent(self: *Self, entry_value: VerifiedWorkloadIntent) void {
    for (self.verified_workload_intents) |slot| if (slot) |known| {
        if (std.meta.eql(known.reference, entry_value.reference)) return;
    };
    self.verified_workload_intents[self.verified_workload_intent_next] = entry_value;
    self.verified_workload_intent_next = (self.verified_workload_intent_next + 1) % self.verified_workload_intents.len;
    self.rememberVerifiedRecord(entry_value.reference.record);
}
pub fn verifiedWorkloadWork(self: *Self, allocator: std.mem.Allocator, reference: c.DirectWorkloadIntent.Reference) !c.DirectWorkloadIntent.Work {
    try reference.validate();
    for (self.verified_workload_intents) |slot| if (slot) |known| {
        if (std.meta.eql(known.reference, reference)) {
            var name: [96]u8 = undefined;
            const path = try c.DirectRecord.key(reference.record, &name);
            if (try self.data_objects.head(path)) |metadata| {
                if (metadata.size == reference.record.content.bytes and std.mem.eql(u8, &metadata.sha256, &reference.record.content.sha256)) {
                    return switch (known.work) {
                        .stream => |v| .{ .stream = .{ .work = v, .payload = null } },
                        .queue => |v| .{ .queue = .{ .work = v, .payload = null } },
                    };
                }
            }
            break;
        }
    };
    var intent = try c.DirectWorkloadIntent.load(allocator, self.data_objects, reference);
    defer intent.deinit();
    const work = intent.parsed.value.work;
    self.rememberVerifiedWorkloadIntent(.{
        .reference = reference,
        .work = switch (work) {
            .stream => |v| .{ .stream = v.work },
            .queue => |v| .{ .queue = v.work },
        },
    });
    return switch (work) {
        .stream => |v| .{ .stream = .{ .work = v.work, .payload = null } },
        .queue => |v| .{ .queue = .{ .work = v.work, .payload = null } },
    };
}
pub fn loadWorkloadIntent(self: *Self, allocator: std.mem.Allocator, reference: c.DirectWorkloadIntent.Reference) !c.DirectWorkloadIntent {
    try reference.validate();
    for (self.verified_workload_intents) |slot| if (slot) |known| {
        if (std.meta.eql(known.reference, reference)) {
            return c.DirectWorkloadIntent.loadVerified(allocator, self.data_objects, reference);
        }
    };
    const intent = try c.DirectWorkloadIntent.load(allocator, self.data_objects, reference);
    self.rememberVerifiedWorkloadIntent(.{
        .reference = reference,
        .work = switch (intent.parsed.value.work) {
            .stream => |v| .{ .stream = v.work },
            .queue => |v| .{ .queue = v.work },
        },
    });
    return intent;
}

/// Reuse only a prefix validated by this same live owner and immutable log.
/// A new owner starts with recover(); current policy is always checked separately.
pub fn recoverSince(self: *Self, prior: RecoveryState) !void {
    try self.store.recoverSince(prior);
}

pub fn recoveryState(self: *Self) !RecoveryState {
    return self.store.recoveryState();
}

/// Disposable physical-work hints, never a retained read or permission. The
/// pass boundary prevents continual high-ID creation from starving older Tables.
/// Each step observes the current directory; additions behind it wait one pass.
pub const MaintenanceCursor = struct { after: ?u64 = null, through: ?u64 = null };
pub const MaintenanceSelection = struct { object: ?u64, pass_complete: bool };

/// Internal operator traversal, not application metadata disclosure. The host
/// supplies a current native maintenance guard and holds its directory lock.
/// Inspect one entry per step, including unregistered and named native objects.
/// No Table owner or list proportional to durable cardinality remains resident.
pub fn maintenanceNext(self: *Self, cursor: *MaintenanceCursor, guard_value: P.Guard) !MaintenanceSelection {
    try check(guard_value);
    try self.store.refresh();
    if (cursor.after) |after| if (cursor.through == null or after > cursor.through.?) return error.InvalidMaintenanceCursor;
    var next = cursor.*;
    if (next.through == null) {
        if (try self.store.tree().lastEntry(self.store.root.objects)) |last| {
            const value = try r.fromValue(r.Entry, self.allocator, last.value);
            try self.validateEntry(value, last.key);
            next.through = value.object;
        }
    }
    var selected: ?u64 = null;
    var complete = true;
    if (self.store.root.initialized and next.through != null) {
        const page = try self.store.tree().scan(self.store.root.objects, if (next.after) |after| try r.idKey(after) else null);
        if (page.entries[0]) |item| {
            const value = try r.fromValue(r.Entry, self.allocator, item.value);
            try self.validateEntry(value, item.key);
            if (value.object <= next.through.?) {
                next.after = value.object;
                complete = value.object == next.through.?;
                if (value.resource == null and value.seed != null) selected = value.object;
            }
        }
    }
    try check(guard_value);
    cursor.* = if (complete) .{} else next;
    return .{ .object = selected, .pass_complete = complete };
}

/// A host holds exclusive routing ownership until the whole pass completes.
/// The Catalog cursor includes retired and renamed physical Tables. Every call
/// verifies at most one selected link and keeps no collection of old tokens.
pub const ClientRecoveryCursor = struct {
    objects: MaintenanceCursor = .{},
    active: ?struct { object: u64, link: s.TablePartitionRecord.ClientLink, last_object: bool } = null,
};
pub const ClientRecoveryStep = struct {
    directory: ?s.TableClientRoutes.Root = null,
    accepted: ?struct { original: s.TablePartitionRecord.ClientOriginal, binding: d.Binding, position: d.Position, content: d.Content },
    complete: bool,
};
pub fn recoverClientStep(self: *Self, cursor: *ClientRecoveryCursor, through_id: u64, guard_value: P.Guard) !ClientRecoveryStep {
    var next = cursor.*;
    try check(guard_value);
    var complete = false;
    var result: ClientRecoveryStep = .{ .accepted = null, .complete = false };
    if (next.active == null) {
        const selection = try self.maintenanceNext(&next.objects, guard_value);
        complete = selection.pass_complete;
        if (selection.object) |object| {
            var view = (try self.openPhysical(self.allocator, object, guard_value, .client_evidence)) orelse return error.InvalidDirectCatalogEntry;
            defer view.deinit();
            result.directory = view.table.root.client_routes;
            if (view.table.root.client_head) |head| {
                if (view.table.root.kind != .table) return error.InvalidTableClientOriginal;
                if (head.operation_id > through_id) {
                    next.active = .{ .object = object, .link = head, .last_object = complete };
                    complete = false;
                }
            }
        }
    } else {
        const current = next.active.?;
        var view = (try self.openPhysical(self.allocator, current.object, guard_value, .client_evidence)) orelse return error.InvalidDirectCatalogEntry;
        defer view.deinit();
        const evidence = try view.table.readClientLink(current.link);
        const decision = evidence.client.?;
        result.accepted = .{ .original = decision.original, .binding = evidence.binding(), .position = evidence.position, .content = current.link.evidence };
        if (decision.previous) |prior| {
            if (prior.operation_id > through_id) next.active.?.link = prior else next.active = null;
        } else next.active = null;
        complete = next.active == null and current.last_object;
    }
    try check(guard_value);
    result.complete = complete;
    cursor.* = next;
    return result;
}

pub fn routeTree(self: *Self) !pages.Tree(s.TreeStore) {
    if (self.route_index == null) self.route_index = try s.TreeStore.init(self.allocator, self.data_objects, self.options.resident_pages);
    return .{ .store = &self.route_index.? };
}

/// Warm the derived token directory before a host dispatches an operation.
/// The ordinary lookup still verifies its writer epoch and accepted evidence.
pub fn prepareClientRoutes(self: *Self, allocator: std.mem.Allocator, policy: Policy, writer_epoch: u64) !bool {
    const coverage = self.options.routing orelse return true;
    const gate = self.options.routing_gate orelse return error.InvalidRoutingOwner;
    try gate.mutex.lock(gate.io);
    const ready = coverage.phase == .complete and coverage.epoch == writer_epoch and self.store.root.routed_count <= coverage.seen;
    gate.mutex.unlock(gate.io);
    if (ready) return true;
    try self.requireInitialized();
    const current = try self.guard(allocator, policy, null, null, .database);
    _ = self.ensureRoutes(current) catch |err| switch (err) {
        error.ClientRoutingRecovering => return false,
        else => return err,
    };
    return true;
}

fn ensureRoutes(self: *Self, guard_value: P.Guard) !*Routing.Coverage {
    const coverage = self.options.routing orelse &self.local_routes;
    const gate = self.options.routing_gate;
    if (gate) |lock| try lock.mutex.lock(lock.io);
    defer if (gate) |lock| lock.mutex.unlock(lock.io);
    if (!try coverage.advance(self, guard_value, 64)) return error.ClientRoutingRecovering;
    // A shared reader holds the directory lock through disclosure. Take the
    // verified snapshot here so another reader can restart epoch verification.
    if (gate != null and gate.?.shared_reader) {
        self.local_routes = coverage.*;
        return &self.local_routes;
    }
    return coverage;
}

fn validateEntry(self: *Self, value: r.Entry, key: pages.Key) !void {
    try value.validate(self.config());
    if (!std.meta.eql(key, try r.idKey(value.object)) or value.partition >= self.store.root.next_partition or (value.resource orelse 0) >= self.store.root.next_lsn or (value.log orelse 0) >= self.store.root.next_lsn or (value.document orelse 0) >= self.store.root.next_lsn or (value.descriptor orelse 0) >= self.store.root.next_lsn or (if (value.connector) |connector| connector.at else 0) >= self.store.root.next_lsn) return error.InvalidDirectCatalogEntry;
}

/// The caller takes the selected Table's lock after directory discovery and
/// retains both locks through the physical unit. Revalidate the current entry;
/// the cursor contains no borrowed schema, stale owner, or authorization.
pub fn maintenanceOpen(self: *Self, allocator: std.mem.Allocator, object: u64, guard_value: P.Guard) !?View {
    return self.openPhysical(allocator, object, guard_value, .maintenance);
}

fn openPhysical(self: *Self, allocator: std.mem.Allocator, object: u64, guard_value: P.Guard, usage: enum { maintenance, client_evidence }) !?View {
    try check(guard_value);
    try self.requireInitialized();
    const target = try self.entry(object) orelse {
        try check(guard_value);
        return null;
    };
    if (target.resource != null or target.seed == null) {
        try check(guard_value);
        return null;
    }
    // Token routing reads only accepted TEVID links. A prepared partition
    // retains those links in its published root. Reopen under transaction
    // control to verify them without resolving or reading provisional data.
    var view = self.open(allocator, target, false) catch |err| switch (err) {
        error.TransactionPrepared => if (usage == .client_evidence)
            try self.openTransaction(allocator, target, false, true)
        else
            return err,
        else => return err,
    };
    errdefer view.deinit();
    try check(guard_value);
    return view;
}

fn namedRecord(self: *Self, object: u64) !?Resource.Operation {
    const target = try self.entry(object) orelse return null;
    const at = target.resource orelse return null;
    const value = try self.store.resourceRecord(at);
    if (value.binding.object.object != object) return error.InvalidDirectCatalogEntry;
    return value;
}

fn logRecord(self: *Self, object: u64) !?L.Operation {
    return self.partitionRecord(L, object);
}
fn partitionRecord(self: *Self, comptime Domain: type, object: u64) !?Domain.Operation {
    const target = try self.entry(object) orelse return null;
    const value = try self.store.partitionRecord(Domain, @field(target, Domain.record_field) orelse return null);
    if (value.binding.target.object != object or value.first_partition != target.partition) return error.InvalidDirectCatalogEntry;
    return value;
}

/// Bounded operator traversal. A pass freezes its highest object ID and visits
/// one partition of one complete declaration of the selected log kind per step. These disposable
/// hints retain no authorization, schema allocations or partition owners.
pub const LogMaintenanceCursor = struct {
    objects: MaintenanceCursor = .{},
    pending: ?struct { object: u64, ordinal: u32 } = null,
};
pub const LogMaintenanceTarget = struct { object: u64, ordinal: u32 };
pub const LogMaintenanceSelection = struct { target: ?LogMaintenanceTarget, pass_complete: bool };

pub fn logMaintenanceNext(self: *Self, kind: p.StreamQueueDeclaration.Kind, cursor: *LogMaintenanceCursor, guard_value: P.Guard) !LogMaintenanceSelection {
    try check(guard_value);
    try self.store.refresh();
    var next = cursor.*;
    if (next.objects.after) |after| if (next.objects.through == null or after > next.objects.through.?) return error.InvalidMaintenanceCursor;
    if (next.pending) |active| {
        if (next.objects.through == null or active.object > next.objects.through.? or
            active.object <= (next.objects.after orelse 0) or active.ordinal == 0)
            return error.InvalidMaintenanceCursor;
    }
    if (next.objects.through == null) {
        if (try self.store.tree().lastEntry(self.store.root.objects)) |last| {
            const value = try r.fromValue(r.Entry, self.allocator, last.value);
            try self.validateEntry(value, last.key);
            next.objects.through = value.object;
        }
    }
    var object: ?u64 = if (next.pending) |active| active.object else null;
    if (object == null and self.store.root.initialized and next.objects.through != null) {
        const page = try self.store.tree().scan(self.store.root.objects, if (next.objects.after) |after| try r.idKey(after) else null);
        if (page.entries[0]) |item| {
            const value = try r.fromValue(r.Entry, self.allocator, item.value);
            try self.validateEntry(value, item.key);
            if (value.object <= next.objects.through.?) object = value.object;
        }
    }
    var target: ?LogMaintenanceTarget = null;
    var complete = true;
    if (object) |id| {
        const ordinal = if (next.pending) |active| active.ordinal else 0;
        next.pending = null;
        next.objects.after = id;
        complete = id == next.objects.through.?;
        if (try self.logRecord(id)) |known| {
            if (known.phase == .complete and known.kind == kind) {
                const definition = known.resulting.?;
                if (ordinal >= definition.count()) return error.InvalidMaintenanceCursor;
                target = .{ .object = id, .ordinal = ordinal };
                if (ordinal + 1 < definition.count()) {
                    next.pending = .{ .object = id, .ordinal = ordinal + 1 };
                    next.objects.after = cursor.objects.after;
                    complete = false;
                }
            }
        }
    }
    try check(guard_value);
    cursor.* = if (complete) .{} else next;
    return .{ .target = target, .pass_complete = complete };
}

/// Revalidate under the host's directory and object locks. The returned owned
/// scalar definition can select storage work; only the current guard can
/// authorize it. Retired declarations remain eligible for recovery and closure.
pub fn logMaintenanceDefinition(self: *Self, kind: p.StreamQueueDeclaration.Kind, target: LogMaintenanceTarget, guard_value: P.Guard) !?L.Definition {
    try check(guard_value);
    try self.store.refresh();
    const known = try self.logRecord(target.object);
    const definition = if (known != null and known.?.phase == .complete and known.?.kind == kind) known.?.resulting else null;
    if (definition) |value| _ = try value.partition(target.ordinal);
    try check(guard_value);
    return definition;
}

fn logGuard(self: *Self, allocator: std.mem.Allocator, request: L.Request, policy: Policy, write: bool, acceptance: bool) !P.Guard {
    return self.partitionGuard(L, allocator, request, policy, write, acceptance);
}
fn partitionGuard(self: *Self, comptime Domain: type, allocator: std.mem.Allocator, request: Domain.Request, policy: Policy, write: bool, acceptance: bool) !P.Guard {
    if (request.binding.identity.principal != policy.subject.principal()) return error.CatalogDenied;
    const known = try self.partitionRecord(Domain, request.binding.target.object);
    if (known) |value| if (value.kind != request.intent.kind) return error.CatalogKindMismatch;
    const definition = if (known) |value| value.resulting else null;
    const namespace = try self.authorizationSchema(if (definition) |value| value.properties.namespace else request.intent.namespace);
    // Verify the same database and schema registrations as every other direct
    // object; the log target then selects its own immutable native domain.
    _ = try self.requirements(policy, namespace, null, .schema);
    var target: ?a.Table = null;
    if (definition) |value| {
        target = value.properties.target(request.binding.target.object);
    } else if (try policy.registered(policy.context, Domain.authorityKind(request.intent.kind), request.binding.target.object)) |native| {
        try a.validateObject(self.config().authority, self.config().scope, Domain.authorityKind(request.intent.kind), request.binding.target.object, a.reference(namespace.authorization), native);
        target = .{ .id = request.binding.target.object, .schema = namespace.id, .authorization = native.reference.id };
    }
    if (target) |value| try self.verifiedObject(policy, Domain.authorityKind(request.intent.kind), value.id, value.authorization, a.reference(namespace.authorization));
    const access: Domain.Authority.Access = if (request.binding.action == .create and (write or definition == null)) .create else if (write) .administer else .inspect;
    var required = try Domain.Authority.requirements(self.config().authority, policy.subject, namespace, target, access);
    if (access == .create) {
        required.selectable = request.intent.action.create.owner;
        if (target) |value| required.requirements[2] = .{ .object = a.reference(value.authorization), .access = .ownership };
    }
    if (Domain == L and acceptance and (request.intent.action == .create or request.intent.action == .alter)) {
        const configuration = if (request.intent.action == .create) request.intent.action.create.configuration else request.intent.action.alter.configuration;
        if (configuration.policy == .queue) if (configuration.policy.queue.dead_letter) |destination| {
            const found = try self.dependencySource(destination.object, policy, c.LogAuthority.inspect | c.LogAuthority.append);
            required = try required.merge(found.requirements);
        };
    }
    return policy.make_guard(policy.context, allocator, required, if (acceptance) request.binding.prerequisite else null);
}

fn partitionReason(self: *Self, comptime Domain: type, request: Domain.Request, current: P.Guard) !Domain.Reason {
    const binding = request.binding;
    const intent = request.intent;
    if (try self.namespacePending(intent.namespace) != null) return .object_conflict;
    _ = try self.schema(intent.namespace);
    if (binding.action == .create) {
        if (try self.entry(binding.target.object) != null) return .object_conflict;
        if (!try self.available(intent.namespace, intent.name, binding.target.object, current)) return .name_conflict;
        return .none;
    }
    const known = try self.partitionRecord(Domain, binding.target.object) orelse return .object_conflict;
    if (known.phase != .complete or known.resulting.?.stored.retired or try self.pending(binding.target.object, current)) return .object_conflict;
    const value = known.resulting.?;
    if (!std.meta.eql(value.stored.declaration.interpretation, binding.expected_definition.?) or value.properties.namespace != intent.namespace or !std.meta.eql(value.properties.name, intent.name)) return .stale_definition;
    if (binding.action == .drop and try self.hasDependents(binding.target.object)) return .dependency;
    if (binding.action == .rename and !try self.available(intent.namespace, intent.action.rename, binding.target.object, current)) return .name_conflict;
    if (binding.action == .alter) try value.stored.declaration.configuration.requireEvolution(intent.action.alter.configuration);
    return .none;
}

/// Validate typed policies against the exact schema before any identity or
/// partition reservation. DLQ publication joins the dependency/transaction owner.
fn validatePartitionRequest(self: *Self, comptime Domain: type, request: Domain.Request) !void {
    try request.validate(self.allocator, self.config());
    if (request.intent.action == .alter) {
        const current = try self.partitionRecord(Domain, request.binding.target.object) orelse return error.CatalogKindMismatch;
        if (current.resulting) |value| {
            var stored = try Domain.Declaration.load(self.allocator, self.data_objects, value.stored);
            defer stored.deinit();
            var next = stored.definition;
            if (Domain == DocumentTree) {
                if (request.intent.action.alter.schema) |schema_| {
                    if (schema_.revision != try std.math.add(u64, next.schema.revision, 1)) return error.UnsupportedDocumentSchemaChange;
                    try s.DocumentDeclaration.requireRepresentationEvolution(next.configuration.representation, next.schema, schema_);
                    next.schema = schema_;
                }
            }
            next.configuration = request.intent.action.alter.configuration;
            next.limits = request.intent.action.alter.limits;
            try next.validate();
            try stored.definition.configuration.requireEvolution(next.configuration);
        }
    }
    if (Domain != L) return;
    const configuration = switch (request.intent.action) {
        .create => |value| value.configuration,
        .alter => |value| value.configuration,
        else => return,
    };
    if (configuration.policy == .queue) if (configuration.policy.queue.dead_letter) |destination| {
        const target = try self.partitionRecord(Domain, destination.object.object) orelse return error.InvalidQueueDestination;
        if (target.phase != .complete or target.kind != .queue or target.resulting.?.stored.retired or
            !std.meta.eql(target.resulting.?.stored.declaration.interpretation, destination)) return error.QueueDestinationChanged;
        var destination_schema = try Domain.Declaration.load(self.allocator, self.data_objects, target.resulting.?.stored);
        defer destination_schema.deinit();
        var source_schema: ?Domain.Declaration.Owned = null;
        defer if (source_schema) |*value| value.deinit();
        const expected = if (request.intent.action == .create) request.intent.action.create.schema else blk: {
            const source = (try self.partitionRecord(Domain, request.binding.target.object)).?.resulting.?;
            source_schema = try Domain.Declaration.load(self.allocator, self.data_objects, source.stored);
            break :blk source_schema.?.definition.schema;
        };
        var actual = destination_schema.definition.schema;
        actual.object = expected.object;
        actual.revision = expected.revision;
        if (!std.mem.eql(u8, &try expected.fingerprint(), &try actual.fingerprint())) return error.QueueDestinationSchemaMismatch;
    };
}

pub fn previewLog(self: *Self, request: L.Request, policy: Policy) !L.Preview {
    return self.previewPartition(L, request, policy);
}
pub fn previewDocumentTree(self: *Self, request: DocumentTree.Request, policy: Policy) !DocumentTree.Preview {
    return self.previewPartition(DocumentTree, request, policy);
}
pub fn previewPartition(self: *Self, comptime Domain: type, request: Domain.Request, policy: Policy) !Domain.Preview {
    try self.requireInitialized();
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();
    try request.validate(arena.allocator(), self.config());
    const current = try self.partitionGuard(Domain, arena.allocator(), request, policy, true, true);
    try check(current);
    try self.validatePartitionRequest(Domain, request);
    if (try c.OperationBinding.lookup(self.allocator, self.store.objects, request.binding.identity)) |known| try known.requireSame(request.binding);
    const known = try self.partitionRecord(Domain, request.binding.target.object);
    const result: Domain.Preview = .{ .binding = request.binding, .position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn }, .current = if (known) |value| value.resulting else null, .reason = try self.partitionReason(Domain, request, current) };
    try check(current);
    return result;
}

fn recordPartition(self: *Self, comptime Domain: type, input: Domain.Operation, previous: ?Domain.Operation, current: P.Guard) !Domain.Operation {
    var index_batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &index_batch);
    defer self.store.index.end();
    var next = self.store.root;
    var operation = input;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    operation.position = .{ .partition = self.config().partition, .next_lsn = next.next_lsn };
    try operation.validate();
    const id = try r.idKey(operation.binding.target.object);
    if (operation.phase == .admitted and operation.binding.action == .create) {
        if (operation.first_partition != next.next_partition) return Domain.Operation.invalid_operation;
        next.next_partition = try std.math.add(u64, next.next_partition, operation.partition_count);
        var namespace = try self.schema(operation.namespace);
        namespace.revision = try std.math.add(u64, namespace.revision, 1);
        next.schemas = try self.store.tree().put(next.schemas, try r.idKey(namespace.id), try r.pageValue(namespace));
    }
    const updates_object = if (operation.binding.action == .create) operation.phase == .admitted or previous != null else operation.phase == .complete;
    if (updates_object) {
        const target = r.Entry.partitioned(Domain.record_field, operation.binding.target.object, operation.first_partition, self.store.root.next_lsn);
        next.objects = try self.store.tree().put(next.objects, id, try r.pageValue(target));
    }
    if (operation.phase == .admitted and (operation.binding.action == .create or operation.binding.action == .rename)) {
        const name: r.Name = .{ .namespace = operation.namespace, .name = operation.name, .object = operation.binding.target.object, .reservation = operation.binding.identity };
        next.names = try self.store.tree().put(next.names, try r.nameKey(name.namespace, name.name), try r.pageValue(name));
    }
    if (operation.pending()) {
        next.pending = try self.store.tree().put(next.pending, id, try r.pageValue(operation.binding.identity));
    } else if (previous != null) next.pending = try self.store.tree().remove(next.pending, id);
    if (Domain == L and operation.phase == .complete) if (try operation.resulting.?.deadLetterEdge()) |edge| {
        const value = try r.pageValue(edge);
        next.dependents = try self.store.tree().put(next.dependents, try edge.forwardKey(), value);
        next.dependencies = try self.store.tree().put(next.dependencies, try edge.reverseKey(), value);
    };
    try self.store.receiptIdentity(&next, operation.binding.identity);
    try self.store.publish(next, @unionInit(@FieldType(r.Record, "action"), Domain.record_field, operation), current);
    return operation;
}

pub fn admitLog(self: *Self, request: L.Request, policy: Policy) !L.Operation {
    return self.admitPartition(L, request, policy);
}
pub fn admitDocumentTree(self: *Self, request: DocumentTree.Request, policy: Policy) !DocumentTree.Operation {
    return self.admitPartition(DocumentTree, request, policy);
}
pub fn admitPartition(self: *Self, comptime Domain: type, request: Domain.Request, policy: Policy) !Domain.Operation {
    try self.requireInitialized();
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();
    try request.validate(arena.allocator(), self.config());
    const current = try self.partitionGuard(Domain, arena.allocator(), request, policy, true, true);
    try check(current);
    if (try c.OperationBinding.lookup(self.allocator, self.store.objects, request.binding.identity)) |known| try known.requireSame(request.binding);
    if (try self.store.partitionOperation(Domain, request.binding)) |previous| {
        try check(current);
        return previous;
    }
    try self.validatePartitionRequest(Domain, request);
    const reason = try self.partitionReason(Domain, request, current);
    var operation: Domain.Operation = .{ .binding = request.binding, .intent = try Domain.IntentStore.stage(self.allocator, self.store.objects, self.config(), request), .kind = request.intent.kind, .namespace = request.intent.namespace, .name = if (request.intent.action == .rename) request.intent.action.rename else request.intent.name, .owner = if (request.intent.action == .create) request.intent.action.create.owner else null, .position = .{ .partition = self.config().partition, .next_lsn = 1 }, .phase = if (reason == .none) .admitted else .rejected, .reason = reason, .first_partition = 0, .partition_count = 0, .initialized = 0, .resulting = null };
    if (reason == .none) {
        if (request.intent.action == .create) {
            operation.first_partition = self.store.root.next_partition;
            operation.partition_count = request.intent.action.create.configuration.partitioning.count;
        } else {
            const known = (try self.partitionRecord(Domain, request.binding.target.object)).?.resulting.?;
            operation.first_partition = known.first_partition;
            operation.partition_count = known.count();
        }
    }
    try operation.validate();
    try c.OperationBinding.claim(self.allocator, self.store.objects, request.binding);
    return self.recordPartition(Domain, operation, null, current);
}

fn partitionRequest(self: *Self, comptime Domain: type, binding: d.Binding) !?Domain.IntentStore.Owned {
    if (try c.OperationBinding.lookup(self.allocator, self.store.objects, binding.identity)) |known| try known.requireSame(binding);
    const operation = try self.store.partitionOperation(Domain, binding) orelse return null;
    var request = try Domain.IntentStore.load(self.allocator, self.store.objects, self.config(), operation.intent);
    errdefer request.deinit();
    try request.value.binding.requireSame(binding);
    return request;
}

pub fn logRegistration(self: *Self, binding: d.Binding, policy: Policy) !?Registration {
    return self.partitionRegistration(L, binding, policy);
}
pub fn documentTreeRegistration(self: *Self, binding: d.Binding, policy: Policy) !?Registration {
    return self.partitionRegistration(DocumentTree, binding, policy);
}
pub fn partitionRegistration(self: *Self, comptime Domain: type, binding: d.Binding, policy: Policy) !?Registration {
    const status_value = try self.partitionOperation(Domain, binding, .inspect, policy);
    if (status_value != .operation or !status_value.operation.pending() or binding.action != .create) return null;
    const operation = status_value.operation;
    var request = (try self.partitionRequest(Domain, binding)).?;
    defer request.deinit();
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();
    const guard_value = try self.partitionGuard(Domain, arena.allocator(), request.value, policy, true, true);
    const fence = try guard_value.acquire(guard_value.context);
    defer guard_value.release(guard_value.context);
    if (try policy.registered(policy.context, Domain.authorityKind(operation.kind), binding.target.object) != null) return null;
    const namespace = try self.schema(operation.namespace);
    return .{ .action = .{ .domain = self.config().authority.domain(Domain.authorityKind(operation.kind)), .owner = operation.owner.?, .schema = a.reference(namespace.authorization), .binding = try a.binding(self.config().scope, Domain.authorityKind(operation.kind), binding.target.object) }, .authorization_revision = fence.policy_epoch - 1 };
}

fn preparePartitionDefinition(self: *Self, comptime Domain: type, request: Domain.Request, operation: Domain.Operation, policy: Policy) !Domain.Definition {
    if (request.intent.action == .create) {
        const namespace = try self.schema(operation.namespace);
        const native = try policy.registered(policy.context, Domain.authorityKind(operation.kind), request.binding.target.object) orelse return error.CatalogRegistrationRequired;
        try a.validateObject(self.config().authority, self.config().scope, Domain.authorityKind(operation.kind), request.binding.target.object, a.reference(namespace.authorization), native);
        if (native.owner != operation.owner.?) return error.CatalogIdentityConflict;
        const properties: Properties = .{ .namespace = operation.namespace, .authorization = native.reference.id, .name = operation.name };
        var bytes: [Domain.Declaration.max_properties_bytes]u8 = undefined;
        const proposed = request.intent.action.create;
        var candidate_value = try Domain.Declaration.prepare(self.allocator, .{ .object = request.binding.target, .revision = 1, .schema = proposed.schema, .configuration = proposed.configuration, .limits = proposed.limits, .properties = try properties.encode(&bytes) });
        defer candidate_value.deinit();
        const stored = try Domain.Declaration.stage(self.data_objects, &candidate_value);
        return .{ .stored = stored, .seed = stored, .properties = properties, .initialization = request.binding.identity, .first_partition = operation.first_partition };
    }
    const known = (try self.partitionRecord(Domain, request.binding.target.object) orelse return Domain.Operation.invalid_operation).resulting.?;
    if (!std.meta.eql(known.stored.declaration.interpretation, request.binding.expected_definition.?)) return error.DataIdentityConflict;
    var previous_declaration = try Domain.Declaration.load(self.allocator, self.data_objects, known.stored);
    defer previous_declaration.deinit();
    var result = known;
    var next = previous_declaration.definition;
    next.revision = try std.math.add(u64, next.revision, 1);
    switch (request.intent.action) {
        .create => unreachable,
        .rename => |name| result.properties.name = name,
        .drop => next.retired = true,
        .alter => |value| {
            try next.configuration.requireEvolution(value.configuration);
            if (Domain == DocumentTree) {
                if (value.schema) |schema_| {
                    if (schema_.revision != try std.math.add(u64, next.schema.revision, 1)) return error.UnsupportedDocumentSchemaChange;
                    try s.DocumentDeclaration.requireRepresentationEvolution(next.configuration.representation, next.schema, schema_);
                    next.schema = schema_;
                }
            }
            next.configuration = value.configuration;
            next.limits = value.limits;
        },
    }
    var bytes: [Domain.Declaration.max_properties_bytes]u8 = undefined;
    next.properties = try result.properties.encode(&bytes);
    var candidate_value = try Domain.Declaration.prepare(self.allocator, next);
    defer candidate_value.deinit();
    result.stored = try Domain.Declaration.stage(self.data_objects, &candidate_value);
    try known.stored.declaration.requireSuccessor(result.stored.declaration);
    return result;
}

/// One execute initializes at most one partition, with verified readback before
/// recording progress. Lost replies recover the same allocation and genesis.
pub fn logOperation(self: *Self, binding: d.Binding, command: L.Command, policy: Policy) !L.Observation {
    return self.partitionOperation(L, binding, command, policy);
}
pub fn documentTreeOperation(self: *Self, binding: d.Binding, command: DocumentTree.Command, policy: Policy) !DocumentTree.Observation {
    return self.partitionOperation(DocumentTree, binding, command, policy);
}
pub fn partitionOperation(self: *Self, comptime Domain: type, binding: d.Binding, command: Domain.Command, policy: Policy) !Domain.Observation {
    if (command == .admit) return Domain.request_required;
    try self.requireInitialized();
    try binding.validate();
    if (binding.identity.principal != policy.subject.principal()) return error.CatalogDenied;
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();
    const initial = try self.guard(arena.allocator(), policy, null, null, .database);
    try check(initial);
    var request = (try self.partitionRequest(Domain, binding)) orelse {
        try check(initial);
        return .not_observed;
    };
    defer request.deinit();
    const previous = (try self.store.partitionOperation(Domain, binding)).?;
    const current = try self.partitionGuard(Domain, arena.allocator(), request.value, policy, command != .inspect and previous.pending(), command == .execute and previous.pending());
    try check(current);
    if (!previous.pending() or command == .inspect) {
        try check(current);
        return .{ .operation = previous };
    }
    var next = previous;
    if (command == .cancel) {
        if (Domain == DocumentTree and binding.action == .create) {
            if (next.initialized != 0 or try self.data_log.tail(next.first_partition) != 0) return error.DocumentInitializationRequiresSettlement;
        }
        next.phase = .cancelled;
    } else {
        try self.validatePartitionRequest(Domain, request.value);
        if (binding.action == .drop and try self.hasDependents(binding.target.object)) {
            next.phase = .rejected;
            next.reason = .dependency;
        } else {
            if (next.resulting == null) next.resulting = try self.preparePartitionDefinition(Domain, request.value, next, policy);
            if (binding.action == .create) {
                _ = try Domain.Initialization.initialize(self.allocator, self.data_log, self.data_objects, try next.resulting.?.genesis(next.initialized), current);
                next.initialized += 1;
                next.phase = if (next.initialized == next.partition_count) .complete else .initializing;
            } else next.phase = .complete;
        }
    }
    return .{ .operation = try self.recordPartition(Domain, next, previous, current) };
}

fn inspectLogDefinition(self: *Self, allocator: std.mem.Allocator, definition: L.Definition, policy: Policy) !p.Authorization.Guard {
    return self.inspectPartitionDefinition(L, allocator, definition, policy);
}
fn inspectPartitionDefinition(self: *Self, comptime Domain: type, allocator: std.mem.Allocator, definition: Domain.Definition, policy: Policy) !p.Authorization.Guard {
    try definition.validate();
    const namespace = try self.authorizationSchema(definition.properties.namespace);
    _ = try self.requirements(policy, namespace, null, .schema);
    try self.verifiedObject(policy, Domain.authorityKind(definition.kind()), definition.stored.declaration.interpretation.object.object, definition.properties.authorization, a.reference(namespace.authorization));
    const requirements_value = try Domain.Authority.requirements(self.config().authority, policy.subject, namespace, definition.properties.target(definition.stored.declaration.interpretation.object.object), .inspect);
    try check(try policy.make_guard(policy.context, allocator, requirements_value, null));
    var loaded = try Domain.Declaration.load(allocator, self.data_objects, definition.stored);
    defer loaded.deinit();
    if (!std.meta.eql(definition.properties, try Properties.decode(allocator, loaded.definition.properties))) return Domain.Definition.invalid_definition;
    return requirements_value;
}

pub fn resolveLog(self: *Self, namespace_id: u64, name: a.Name, policy: Policy) !?L.Definition {
    return self.resolvePartition(L, namespace_id, name, policy);
}
pub fn resolveDocumentTree(self: *Self, namespace_id: u64, name: a.Name, policy: Policy) !?DocumentTree.Definition {
    return self.resolvePartition(DocumentTree, namespace_id, name, policy);
}
pub fn resolvePartition(self: *Self, comptime Domain: type, namespace_id: u64, name: a.Name, policy: Policy) !?Domain.Definition {
    if (self.transaction_read) |context| return self.resolveTransactionPartition(Domain, context, namespace_id, name, policy);
    try self.requireInitialized();
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();
    const namespace = try self.schema(namespace_id);
    var required = try self.requirements(policy, namespace, null, .schema);
    try check(try policy.make_guard(policy.context, arena.allocator(), required, null));
    var result: ?Domain.Definition = null;
    if (try self.candidate(namespace_id, name)) |candidate_name| {
        if (try self.partitionRecord(Domain, candidate_name.object)) |known| {
            if (known.phase == .complete and !known.resulting.?.stored.retired) {
                const value = known.resulting.?;
                if (value.properties.namespace == namespace_id and std.meta.eql(value.properties.name, name)) {
                    required = try required.merge(try self.inspectPartitionDefinition(Domain, arena.allocator(), value, policy));
                    result = value;
                }
            }
        }
    }
    try check(try policy.make_guard(policy.context, arena.allocator(), required, null));
    return result;
}

fn resolveTransactionPartition(self: *Self, comptime Domain: type, context: c.DirectTransactionRead.Context, namespace_id: u64, name: a.Name, policy: Policy) !?Domain.Definition {
    const head = try self.transactionReadHead(context, policy);
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();
    const namespace = try self.schema(namespace_id);
    var required = try self.requirements(policy, namespace, null, .schema);
    try check(try policy.make_guard(policy.context, arena.allocator(), required, null));
    const position = head.acquired.cut.begin.catalog;
    var frames = try self.store.log.read(self.allocator, position.partition, position.next_lsn - 1, 1);
    defer frames.deinit();
    if (frames.frames.len != 1) return error.CatalogHistoryMissing;
    const frozen = try Store.decodeFrame(self.allocator, frames.frames[0], position.partition, position.next_lsn - 1);
    var result: ?Domain.Definition = null;
    if (try self.store.tree().get(frozen.root.names, try r.nameKey(namespace_id, name))) |raw_name| {
        const proposed = try r.fromValue(r.Name, self.allocator, raw_name);
        if (proposed.namespace != namespace_id or !std.meta.eql(proposed.name, name)) return error.CatalogNameHashCollision;
        if (try self.store.tree().get(frozen.root.objects, try r.idKey(proposed.object))) |raw_entry| {
            const target = try r.fromValue(r.Entry, self.allocator, raw_entry);
            try target.validate(self.config());
            if (@field(target, Domain.record_field)) |log_lsn| {
                const known = try self.store.partitionRecord(Domain, log_lsn);
                if (known.binding.target.object != proposed.object or known.first_partition != target.partition) return error.InvalidDirectCatalogEntry;
                if (known.phase == .complete and !known.resulting.?.stored.retired) {
                    const value = known.resulting.?;
                    if (value.properties.namespace == namespace_id and std.meta.eql(value.properties.name, name)) {
                        required = try required.merge(try self.inspectPartitionDefinition(Domain, arena.allocator(), value, policy));
                        result = value;
                    }
                }
            }
        }
    }
    try check(try policy.make_guard(policy.context, arena.allocator(), required, null));
    return result;
}

pub fn listLogs(self: *Self, namespace_id: u64, after: ?pages.Key, policy: Policy) !L.Page {
    return self.listPartitions(L, namespace_id, after, policy);
}
pub fn listDocumentTrees(self: *Self, namespace_id: u64, after: ?pages.Key, policy: Policy) !DocumentTree.Page {
    return self.listPartitions(DocumentTree, namespace_id, after, policy);
}
pub fn listPartitions(self: *Self, comptime Domain: type, namespace_id: u64, after: ?pages.Key, policy: Policy) !Domain.Page {
    try self.requireInitialized();
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();
    const namespace = try self.schema(namespace_id);
    var required = try self.requirements(policy, namespace, null, .schema);
    try check(try policy.make_guard(policy.context, arena.allocator(), required, null));
    const batch = try self.store.tree().scan(self.store.root.objects, after);
    var result: Domain.Page = .{ .next = batch.next, .position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn } };
    var count: usize = 0;
    for (batch.entries) |slot| if (slot) |item| {
        const target = try r.fromValue(r.Entry, self.allocator, item.value);
        try target.validate(self.config());
        if (!std.meta.eql(item.key, try r.idKey(target.object))) return error.InvalidDirectCatalogEntry;
        const known = try self.store.partitionRecord(Domain, @field(target, Domain.record_field) orelse continue);
        if (known.binding.target.object != target.object) return error.InvalidDirectCatalogEntry;
        if (known.phase != .complete or known.resulting.?.stored.retired) continue;
        const value = known.resulting.?;
        if (value.properties.namespace != namespace_id) continue;
        const checked = self.inspectPartitionDefinition(Domain, arena.allocator(), value, policy) catch |err| switch (err) {
            error.CatalogDenied, error.AccessDenied, error.Forbidden => continue,
            else => return err,
        };
        required = try required.merge(checked);
        result.entries[count] = value;
        count += 1;
    };
    try check(try policy.make_guard(policy.context, arena.allocator(), required, null));
    return result;
}

/// Discover only this caller's accepted pending log declarations. A scanned
/// shared-directory page remains bounded even when every entry is filtered.
pub fn pendingLogs(self: *Self, namespace_id: u64, after: ?pages.Key, policy: Policy) !L.PendingPage {
    return self.pendingPartitions(L, namespace_id, after, policy);
}
pub fn pendingDocumentTrees(self: *Self, namespace_id: u64, after: ?pages.Key, policy: Policy) !DocumentTree.PendingPage {
    return self.pendingPartitions(DocumentTree, namespace_id, after, policy);
}
pub fn pendingPartitions(self: *Self, comptime Domain: type, namespace_id: u64, after: ?pages.Key, policy: Policy) !Domain.PendingPage {
    try self.requireInitialized();
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();
    const initial = try self.guard(arena.allocator(), policy, try self.schema(namespace_id), null, .schema);
    try check(initial);
    const batch = try self.store.tree().scan(self.store.root.pending, after);
    var result: Domain.PendingPage = .{ .next = batch.next, .position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn } };
    var guards: [pages.page_entries]?P.Guard = @splat(null);
    var count: usize = 0;
    for (batch.entries) |slot| if (slot) |item| {
        if (item.key.len != 8) return error.InvalidDirectCatalogEntry;
        const identity = try r.fromValue(d.Operation, self.allocator, item.value);
        if (identity.principal != policy.subject.principal()) continue;
        const object = std.mem.readInt(u64, item.key.data[0..8], .big);
        const target = try self.entry(object) orelse return error.InvalidDirectCatalogEntry;
        if (@field(target, Domain.record_field) == null) continue;
        const binding = try c.OperationBinding.lookup(self.allocator, self.store.objects, identity) orelse return Domain.Operation.invalid_operation;
        const operation = try self.store.partitionOperation(Domain, binding) orelse return Domain.Operation.invalid_operation;
        if (operation.binding.target.object != object or !operation.pending()) return Domain.Operation.invalid_operation;
        if (operation.namespace != namespace_id) continue;
        var request = (try self.partitionRequest(Domain, binding)).?;
        defer request.deinit();
        const current = try self.partitionGuard(Domain, arena.allocator(), request.value, policy, false, false);
        check(current) catch |err| switch (err) {
            error.CatalogDenied, error.AccessDenied, error.Forbidden => continue,
            else => return err,
        };
        guards[count] = current;
        result.entries[count] = operation;
        count += 1;
    };
    try check(initial);
    for (guards) |slot| if (slot) |current| try check(current);
    return result;
}

/// Open schema bytes for a currently observed descriptor under the same native
/// metadata rights. The caller owns this allocation and must recheck its request
/// guard after buffering any response derived from it.
pub fn logDefinition(self: *Self, allocator: std.mem.Allocator, definition: L.Definition, policy: Policy) !s.LogDeclaration.Owned {
    return self.partitionDefinition(L, allocator, definition, policy);
}
pub fn partitionDefinition(self: *Self, comptime Domain: type, allocator: std.mem.Allocator, definition: Domain.Definition, policy: Policy) !Domain.Declaration.Owned {
    try self.requireInitialized();
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();
    const required = try self.inspectPartitionDefinition(Domain, arena.allocator(), definition, policy);
    const selected = if (self.transaction_read) |context|
        try self.resolveTransactionPartition(Domain, context, definition.properties.namespace, definition.properties.name, policy)
    else selected: {
        const known = try self.partitionRecord(Domain, definition.stored.declaration.interpretation.object.object) orelse return Domain.Definition.invalid_definition;
        break :selected if (known.phase == .complete) known.resulting else null;
    };
    if (!std.meta.eql(selected, @as(?Domain.Definition, definition))) return Domain.definition_conflict;
    var result = try Domain.Declaration.load(allocator, self.data_objects, definition.stored);
    errdefer result.deinit();
    try check(try policy.make_guard(policy.context, arena.allocator(), required, null));
    return result;
}

pub const LogAuthorization = struct { definition: L.Definition, guard: P.Guard, requirements: p.Authorization.Guard };
/// Resolve stable identity under current native rights, independently of the
/// original request's definition. Storage checks that frozen definition for new
/// acceptance; old outcomes and retained reads remain observable after ALTER
/// or DROP. The caller holds the directory/partition locks through disclosure.
/// Guard context belongs to scratch and must never enter a cached owner.
pub fn logAuthorization(self: *Self, scratch: std.mem.Allocator, kind: p.StreamQueueDeclaration.Kind, target: p.StreamQueue.Partition, access: c.LogAuthority.Access, policy: Policy) !LogAuthorization {
    try self.requireInitialized();
    try target.validate();
    if (access == .create or !std.meta.eql(target.interpretation.object.scope, self.config().scope) or target.interpretation.object.branch != self.config().branch) return error.CatalogDenied;
    const known = try self.logRecord(target.interpretation.object.object) orelse return error.LogDeclarationConflict;
    if (known.phase != .complete) return error.LogDeclarationConflict;
    const definition = known.resulting.?;
    if (definition.kind() != kind) return error.CatalogKindMismatch;
    _ = try definition.partition(target.partition);
    const namespace = try self.authorizationSchema(definition.properties.namespace);
    _ = try self.requirements(policy, namespace, null, .schema);
    try self.verifiedObject(policy, switch (kind) {
        .stream => .stream,
        .queue => .queue,
    }, target.interpretation.object.object, definition.properties.authorization, a.reference(namespace.authorization));
    const required = try c.LogAuthority.requirements(self.config().authority, policy.subject, namespace, definition.properties.target(target.interpretation.object.object), access);
    const current = try policy.make_guard(policy.context, scratch, required, null);
    try check(current);
    return .{ .definition = definition, .guard = current, .requirements = required };
}

pub const DocumentAuthorization = struct { definition: DocumentTree.Definition, guard: P.Guard, requirements: p.Authorization.Guard };

/// Resolve native rights for the stable object before disclosing a head,
/// an original receipt, or a pin created under an earlier definition.
pub fn documentAuthorization(self: *Self, scratch: std.mem.Allocator, target: p.DocumentOperation.Partition, access: c.DocumentAuthority.Access, policy: Policy) !DocumentAuthorization {
    try self.requireInitialized();
    try target.validate();
    const object = target.interpretation.object;
    if (access == .create or !std.meta.eql(object.scope, self.config().scope) or object.branch != self.config().branch) return error.CatalogDenied;
    const known = try self.partitionRecord(DocumentTree, object.object) orelse return error.DocumentDeclarationConflict;
    if (known.phase != .complete) return error.DocumentDeclarationConflict;
    const definition = known.resulting.?;
    _ = try definition.partition(target.partition);
    const namespace = try self.authorizationSchema(definition.properties.namespace);
    const required = try self.documentRequirements(policy, namespace, definition.properties.target(object.object), access);
    const fence = try policy.make_guard(policy.context, scratch, required, null);
    try check(fence);
    return .{ .definition = definition, .guard = fence, .requirements = required };
}

fn documentRequirements(self: *Self, policy: Policy, namespace: a.Schema, target: ?a.Table, access: c.DocumentAuthority.Access) !p.Authorization.Guard {
    _ = try self.requirements(policy, namespace, null, .schema);
    if (target) |value| try self.verifiedObject(policy, .document, value.id, value.authorization, a.reference(namespace.authorization));
    return c.DocumentAuthority.requirements(self.config().authority, policy.subject, namespace, target, access);
}

fn resourceRequirements(self: *Self, policy: Policy, binding: Resource.Binding, value: ?Resource.Definition, write: bool) !p.Authorization.Guard {
    const namespace = try self.authorizationSchema(if (value) |known| known.namespace else if (binding.action == .create) binding.action.create.namespace else return error.CatalogDenied);
    const target: ?a.Table = if (value) |known| .{ .id = known.object.object, .schema = known.namespace, .authorization = known.authorization } else null;
    const access: c.DocumentAuthority.Access = if (binding.action == .create and (write or value == null)) .create else if (write) .administer else .inspect;
    var required = try self.documentRequirements(policy, namespace, target, access);
    if (binding.action == .create and (write or value == null)) required.selectable = binding.action.create.owner;
    return required;
}

fn resourceReason(self: *Self, binding: Resource.Binding, current: P.Guard) !Resource.Reason {
    if (binding.action == .create) {
        const proposed = binding.action.create;
        if (try self.namespacePending(proposed.namespace) != null or try self.entry(binding.object.object) != null) return .object_conflict;
        _ = try self.schema(proposed.namespace);
        if (!try self.available(proposed.namespace, proposed.name, binding.object.object, current)) return .name_conflict;
        return .none;
    }
    const known = try self.namedRecord(binding.object.object) orelse return .object_conflict;
    if (known.phase != .complete or known.retired) return .object_conflict;
    const value = known.resulting.?;
    if (try self.namespacePending(value.namespace) != null or try self.pending(binding.object.object, current)) return .object_conflict;
    if (!std.meta.eql(binding.expected.?, try value.interpretation(self.allocator))) return .stale_definition;
    if (binding.action == .drop and try self.hasDependents(binding.object.object)) return .dependency;
    if (binding.action == .rename and !try self.available(value.namespace, binding.action.rename, binding.object.object, current)) return .name_conflict;
    return .none;
}

fn recordResource(self: *Self, operation_input: Resource.Operation, previous: ?Resource.Operation, current: P.Guard) !Resource.Operation {
    var index_batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &index_batch);
    defer self.store.index.end();
    var next = self.store.root;
    var operation = operation_input;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    operation.position = .{ .partition = self.config().partition, .next_lsn = next.next_lsn };
    try operation.validate();
    const binding = operation.binding;
    const id = try r.idKey(binding.object.object);
    const updates_object = if (binding.action == .create) operation.phase == .admitted or previous != null else operation.phase == .complete;
    if (updates_object) {
        const target: r.Entry = .{ .object = binding.object.object, .partition = 0, .seed = null, .resource = self.store.root.next_lsn, .log = null, .document = null, .descriptor = null, .connector = null };
        next.objects = try self.store.tree().put(next.objects, id, try r.pageValue(target));
    }
    if (operation.phase == .admitted and binding.action != .drop) {
        const namespace = if (binding.action == .create) binding.action.create.namespace else operation.resulting.?.namespace;
        const name = if (binding.action == .create) binding.action.create.name else binding.action.rename;
        const candidate_name: r.Name = .{ .namespace = namespace, .name = name, .object = binding.object.object, .reservation = binding.identity() };
        next.names = try self.store.tree().put(next.names, try r.nameKey(namespace, name), try r.pageValue(candidate_name));
    }
    if (operation.pending()) {
        next.pending = try self.store.tree().put(next.pending, id, try r.pageValue(binding.identity()));
    } else if (previous != null) next.pending = try self.store.tree().remove(next.pending, id);
    if (operation.phase == .prepared) {
        next.native_allocations = try self.store.tree().put(next.native_allocations, try r.principalKey(binding.connection.principal), try r.pageValue(binding.identity()));
    } else if (previous != null and previous.?.phase == .prepared) {
        next.native_allocations = try self.store.tree().remove(next.native_allocations, try r.principalKey(binding.connection.principal));
    }
    try self.store.receiptIdentity(&next, binding.identity());
    try self.store.publish(next, .{ .resource = operation }, current);
    return operation;
}

/// Admission and metadata control share the Table directory and native role
/// authority. They do not allocate, initialize, retire or delete native data.
pub fn previewResource(self: *Self, binding: Resource.Binding, policy: Policy) !Resource.Preview {
    try self.requireInitialized();
    try binding.validate();
    if (!binding.connection.matches(self.config()) or binding.connection.principal != policy.subject.principal()) return error.CatalogDenied;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const known = try self.namedRecord(binding.object.object);
    const value = if (known) |operation| operation.resulting else null;
    const required = try self.resourceRequirements(policy, binding, value, true);
    const current = try policy.make_guard(policy.context, arena.allocator(), required, null);
    try check(current);
    if (try c.OperationBinding.lookupResource(self.allocator, self.store.objects, binding.identity())) |claimed| try binding.requireSame(claimed);
    const result: Resource.Preview = .{ .binding = binding, .position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn }, .current = value, .reason = try self.resourceReason(binding, current) };
    try check(current);
    return result;
}

pub fn resourceOperation(self: *Self, binding: Resource.Binding, command: Resource.Command, policy: Policy) !Resource.Observation {
    try self.requireInitialized();
    try binding.validate();
    if (!binding.connection.matches(self.config()) or binding.connection.principal != policy.subject.principal()) return error.CatalogDenied;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const known = try self.namedRecord(binding.object.object);
    const definition = if (known) |value| value.resulting else null;
    const required = try self.resourceRequirements(policy, binding, definition, command != .inspect);
    const current = try policy.make_guard(policy.context, arena.allocator(), required, null);
    try check(current);
    if (try c.OperationBinding.lookupResource(self.allocator, self.store.objects, binding.identity())) |claimed| try binding.requireSame(claimed);
    const previous = try self.store.resourceOperation(binding);
    if (command == .inspect or (previous != null and !previous.?.pending())) {
        try check(current);
        return if (previous) |value| .{ .operation = value } else .not_observed;
    }
    if (command == .execute and previous == null) return error.NamedResourceNotAdmitted;
    if (command == .admit and previous != null) {
        try check(current);
        return .{ .operation = previous.? };
    }
    var operation = previous orelse Resource.Operation{ .binding = binding, .position = .{ .partition = self.config().partition, .next_lsn = 1 }, .phase = .admitted, .reason = .none, .allocation = null, .resulting = if (binding.action == .create) null else definition, .retired = false };
    var publication_guard = current;
    switch (command) {
        .inspect => unreachable,
        .admit => {
            operation.reason = try self.resourceReason(binding, current);
            if (operation.reason != .none) operation.phase = .rejected;
        },
        .cancel => {
            // The service first reconciles an accepted native allocation, even
            // if its reply was lost before the catalog recorded the resource.
            if (binding.action == .create and operation.allocation != null and operation.resulting == null) {
                const native = policy.native_resource orelse return error.NamedResourceNativeUnavailable;
                const allocation_id = native.allocation(native.context, binding, operation.allocation.?) catch |err| if (err == error.ConflictingRetry) null else return err;
                if (allocation_id != null) return error.NamedResourceAllocationUnreconciled;
            }
            operation.phase = .cancelled;
        },
        .execute => if (binding.action == .create) {
            if (operation.phase != .allocated) return .{ .operation = operation };
            const native = policy.native_resource orelse return error.NamedResourceNativeUnavailable;
            const value = operation.resulting.?;
            var native_required = required;
            const metadata: p.Authorization.Guard = .{ .subject = policy.subject, .requirements = blk: {
                var requirements_value: [p.Authorization.max_requirements]?p.Authorization.Requirement = @splat(null);
                requirements_value[0] = .{ .object = .{ .kind = .resource, .id = value.resource }, .privileges = p.State.permission(.inspect) | p.State.permission(.read) };
                break :blk requirements_value;
            } };
            native_required = try native_required.merge(metadata);
            publication_guard = try native.make_guard(native.context, arena.allocator(), native_required, .{ .binding = binding, .allocation = operation.allocation.?, .resource = value.resource, .initialization = try value.initialization(self.allocator) });
            try check(publication_guard);
            operation.phase = .complete;
        } else {
            if (binding.action == .drop and try self.hasDependents(binding.object.object)) {
                operation.phase = .rejected;
                operation.reason = .dependency;
            } else {
                var result = operation.resulting.?;
                result.revision = try std.math.add(u64, result.revision, 1);
                if (binding.action == .rename) result.name = binding.action.rename;
                operation.resulting = result;
                operation.retired = binding.action == .drop;
                operation.phase = .complete;
            }
        },
    }
    try c.OperationBinding.claimResource(self.allocator, self.store.objects, binding);
    return .{ .operation = try self.recordResource(operation, previous, publication_guard) };
}

/// A recorded allocation is partial progress, including when the resource has
/// since retired. The provider checks its original receipt under the same fence
/// as catalog publication; a caller-supplied numeric ID cannot pass this step.
pub fn attachResource(self: *Self, binding: Resource.Binding, resource: u64, policy: Policy) !Resource.Observation {
    const observed = try self.resourceOperation(binding, .inspect, policy);
    if (observed != .operation or observed.operation.phase != .prepared or binding.action != .create) return observed;
    try c.Model.nativeId(resource);
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const proposed = binding.action.create;
    const namespace = try self.schema(proposed.namespace);
    const registration_value = try policy.registered(policy.context, .document, binding.object.object) orelse return error.CatalogRegistrationRequired;
    try a.validateObject(self.config().authority, self.config().scope, .document, binding.object.object, a.reference(namespace.authorization), registration_value);
    if (registration_value.owner != proposed.owner) return error.CatalogIdentityConflict;
    const result: Resource.Definition = .{ .object = binding.object, .revision = 1, .namespace = proposed.namespace, .name = proposed.name, .authorization = registration_value.reference.id, .resource = resource, .allocating_principal = binding.connection.principal, .allocation = observed.operation.allocation.?, .creation = proposed };
    var required = try self.resourceRequirements(policy, binding, result, true);
    var native_required: p.Authorization.Guard = .{ .subject = policy.subject, .requirements = @splat(null) };
    native_required.requirements[0] = .{ .object = .{ .kind = .resource, .id = resource }, .privileges = p.State.permission(.inspect) };
    required = try required.merge(native_required);
    const native = policy.native_resource orelse return error.NamedResourceNativeUnavailable;
    const current = try native.make_guard(native.context, arena.allocator(), required, .{ .binding = binding, .allocation = observed.operation.allocation.?, .resource = resource, .initialization = null });
    try check(current);
    var operation = observed.operation;
    operation.phase = .allocated;
    operation.resulting = result;
    return .{ .operation = try self.recordResource(operation, observed.operation, current) };
}

pub fn resourceRegistration(self: *Self, binding: Resource.Binding, policy: Policy) !?Registration {
    const observed = try self.resourceOperation(binding, .inspect, policy);
    if (observed != .operation or observed.operation.phase != .admitted or binding.action != .create) return null;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const required = try self.resourceRequirements(policy, binding, null, true);
    const current = try policy.make_guard(policy.context, arena.allocator(), required, null);
    const namespace = try self.schema(binding.action.create.namespace);
    const registered_value = try policy.registered(policy.context, .document, binding.object.object);
    const fence = try current.acquire(current.context);
    defer current.release(current.context);
    if (registered_value != null) return null;
    return .{ .action = .{ .domain = self.config().authority.document_domain, .owner = binding.action.create.owner, .schema = a.reference(namespace.authorization), .binding = try a.binding(self.config().scope, .document, binding.object.object) }, .authorization_revision = fence.policy_epoch - 1 };
}

/// Rechecked before the service accepts the frozen signed native request. The
/// native authority separately enforces the caller's ADMIN right on its writer.
pub fn resourceAllocation(self: *Self, binding: Resource.Binding, policy: Policy) !?p.Growth.Request {
    const observed = try self.resourceOperation(binding, .inspect, policy);
    if (observed != .operation or observed.operation.phase != .prepared or binding.action != .create) return null;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const required = try self.resourceAllocationRequirements(binding, policy);
    try check(try policy.make_guard(policy.context, arena.allocator(), required, null));
    return try binding.allocation(observed.operation.allocation.?);
}

fn resourceAllocationRequirements(self: *Self, binding: Resource.Binding, policy: Policy) !p.Authorization.Guard {
    const namespace = try self.schema(binding.action.create.namespace);
    const registered_value = try policy.registered(policy.context, .document, binding.object.object) orelse return error.CatalogRegistrationRequired;
    try a.validateObject(self.config().authority, self.config().scope, .document, binding.object.object, a.reference(namespace.authorization), registered_value);
    if (registered_value.owner != binding.action.create.owner) return error.CatalogIdentityConflict;
    var required = try self.resourceRequirements(policy, binding, null, true);
    var native_required: p.Authorization.Guard = .{ .subject = policy.subject, .requirements = @splat(null) };
    native_required.requirements[0] = .{ .object = .{ .kind = .process, .id = binding.action.create.writer }, .privileges = p.permission(.admin) };
    required = try required.merge(native_required);
    return required;
}

pub fn prepareResourceAllocation(self: *Self, binding: Resource.Binding, policy: Policy) !Resource.Observation {
    const observed = try self.resourceOperation(binding, .inspect, policy);
    if (observed != .operation or observed.operation.phase != .admitted or binding.action != .create) return observed;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const required = try self.resourceAllocationRequirements(binding, policy);
    try check(try policy.make_guard(policy.context, arena.allocator(), required, null));
    // The native sequence belongs to the original caller. Only one declaration
    // in this catalog may hold its next allocation at a time. Other native
    // commands can still race; the native receipt/CAS remains authoritative.
    if (try self.store.tree().get(self.store.root.native_allocations, try r.principalKey(binding.connection.principal)) != null) return error.NativeAllocationBusy;
    const native = policy.native_resource orelse return error.NamedResourceNativeUnavailable;
    const allocation = try native.prepare(native.context, binding);
    const current = try native.make_guard(native.context, arena.allocator(), required, .{ .binding = binding, .allocation = allocation, .resource = null, .initialization = null });
    try check(current);
    var operation = observed.operation;
    operation.allocation = allocation;
    operation.phase = .prepared;
    return .{ .operation = try self.recordResource(operation, observed.operation, current) };
}

pub const ResourceView = struct { definition: Resource.Definition, interpretation: d.Definition, position: d.Position };
pub fn resolveResource(self: *Self, namespace_id: u64, name: a.Name, policy: Policy) !?ResourceView {
    try self.requireInitialized();
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const namespace = try self.schema(namespace_id);
    const initial = try self.guard(arena.allocator(), policy, namespace, null, .schema);
    try check(initial);
    const candidate_name = try self.candidate(namespace_id, name) orelse {
        try check(initial);
        return null;
    };
    const known = try self.namedRecord(candidate_name.object) orelse {
        try check(initial);
        return null;
    };
    if (known.phase != .complete or known.retired) {
        try check(initial);
        return null;
    }
    const value = known.resulting.?;
    if (value.namespace != namespace_id or !std.meta.eql(value.name, name)) {
        try check(initial);
        return null;
    }
    const required = try self.documentRequirements(policy, namespace, .{ .id = value.object.object, .schema = namespace_id, .authorization = value.authorization }, .inspect);
    const interpretation = try value.interpretation(self.allocator);
    try check(try policy.make_guard(policy.context, arena.allocator(), required, null));
    return .{ .definition = value, .interpretation = interpretation, .position = known.position };
}

pub const ResourcePage = struct { entries: [pages.page_entries]?ResourceView = @splat(null), next: ?pages.Key, position: d.Position };
/// One bounded page of catalog metadata. Every accepted definition retains its
/// publication evidence; this read does not certify current native data access
/// or resource lifetime. Empty filtered pages still advance their continuation.
pub fn listResources(self: *Self, namespace_id: u64, after: ?pages.Key, policy: Policy) !ResourcePage {
    try self.requireInitialized();
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const namespace = try self.schema(namespace_id);
    var combined = try self.requirements(policy, namespace, null, .schema);
    try check(try policy.make_guard(policy.context, arena.allocator(), combined, null));
    const batch = try self.store.tree().scan(self.store.root.objects, after);
    var result: ResourcePage = .{ .next = batch.next, .position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn } };
    var count: usize = 0;
    for (batch.entries) |slot| if (slot) |item| {
        const target = try r.fromValue(r.Entry, self.allocator, item.value);
        try target.validate(self.config());
        if (!std.meta.eql(item.key, try r.idKey(target.object))) return error.InvalidDirectCatalogEntry;
        const at = target.resource orelse continue;
        const known = try self.store.resourceRecord(at);
        if (known.binding.object.object != target.object) return error.InvalidDirectCatalogEntry;
        if (known.phase != .complete or known.retired) continue;
        const value = known.resulting.?;
        if (value.namespace != namespace_id) continue;
        const required = try self.documentRequirements(policy, namespace, .{ .id = target.object, .schema = namespace_id, .authorization = value.authorization }, .inspect);
        check(try policy.make_guard(policy.context, arena.allocator(), required, null)) catch |err| {
            if (err == error.CatalogDenied or err == error.Forbidden) continue;
            return err;
        };
        combined = try combined.merge(required);
        result.entries[count] = .{ .definition = value, .interpretation = try value.interpretation(self.allocator), .position = known.position };
        count += 1;
    };
    try check(try policy.make_guard(policy.context, arena.allocator(), combined, null));
    return result;
}

fn config(self: *Self) Configuration {
    return self.store.root.configuration;
}
fn requireInitialized(self: *Self) !void {
    try self.store.refresh();
    if (!self.store.root.initialized) return error.CatalogNotInitialized;
}

fn verifiedObject(self: *Self, policy: Policy, kind: a.Kind, id: u64, native: u64, parent: ?p.Authorization.ObjectRef) !void {
    const object = try policy.registered(policy.context, kind, id) orelse return error.CatalogRegistrationRequired;
    try a.validateObject(self.config().authority, self.config().scope, kind, id, parent, object);
    if (object.reference.id != native) return error.CatalogIdentityConflict;
}

fn requirements(self: *Self, policy: Policy, namespace: ?a.Schema, target: ?a.Table, access: a.Access) !p.Authorization.Guard {
    const profile = self.config().authority;
    try policy.subject.validate();
    if (policy.subject.audience() != self.config().audience) return error.CatalogDenied;
    try self.verifiedObject(policy, .database, 0, profile.database, null);
    if (namespace) |value| try self.verifiedObject(policy, .schema, value.id, value.authorization, a.reference(profile.database));
    if (target) |value| try self.verifiedObject(policy, .table, value.id, value.authorization, a.reference((namespace orelse return error.InvalidCatalogConfiguration).authorization));
    var requested = try a.guard(policy.subject, profile, namespace, target, access);
    // CREATE must still own the explicitly registered target at publication;
    // namespace CREATE alone cannot adopt another role's registered identity.
    if (access == .create_table) if (target) |value| {
        requested.requirements[2] = .{ .object = a.reference(value.authorization), .access = .ownership };
    };
    return requested;
}

fn guard(self: *Self, allocator: std.mem.Allocator, policy: Policy, namespace: ?a.Schema, target: ?a.Table, access: a.Access) !P.Guard {
    return policy.make_guard(policy.context, allocator, try self.requirements(policy, namespace, target, access), null);
}

fn kvRequirements(self: *Self, policy: Policy, namespace: a.Schema, target: ?a.Table, access: c.KVAuthority.Access) !p.Authorization.Guard {
    _ = try self.requirements(policy, namespace, null, .schema);
    if (target) |value| try self.verifiedObject(policy, .kv, value.id, value.authorization, a.reference(namespace.authorization));
    var requested = try c.KVAuthority.requirements(self.config().authority, policy.subject, namespace, target, access);
    if (access == .create) if (target) |value| {
        requested.requirements[2] = .{ .object = a.reference(value.authorization), .access = .ownership };
    };
    return requested;
}

fn check(current: P.Guard) !void {
    _ = try current.acquire(current.context);
    current.release(current.context);
}

fn schema(self: *Self, id: u64) !a.Schema {
    const result = try self.storedSchema(id) orelse return error.CatalogNamespaceMissing;
    if (result.retired) return error.CatalogNamespaceMissing;
    return result;
}
fn storedSchema(self: *Self, id: u64) !?a.Schema {
    const value = try self.store.tree().get(self.store.root.schemas, try r.idKey(id)) orelse return null;
    const result = try r.fromValue(a.Schema, self.allocator, value);
    try result.validate();
    if (result.id != id or !std.meta.eql(result.scope, self.config().scope)) return error.InvalidDirectCatalogEntry;
    return result;
}
// Logical retirement removes admission/name visibility, not the original
// native permission object protecting retained Table data and receipts.
fn authorizationSchema(self: *Self, id: u64) !a.Schema {
    var result = try self.storedSchema(id) orelse return error.CatalogNamespaceMissing;
    result.retired = false;
    return result;
}

/// Current namespace metadata under CONNECT/USAGE. This creates no definition
/// or operation, and its native reference grants no rights by itself.
pub fn inspectNamespace(self: *Self, id: u64, policy: Policy) !?a.Schema {
    try self.requireInitialized();
    try c.Model.nativeId(id);
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const database = try self.guard(arena.allocator(), policy, null, null, .database);
    try check(database);
    const found = self.schema(id) catch |err| switch (err) {
        error.CatalogNamespaceMissing => {
            try check(database);
            return null;
        },
        else => return err,
    };
    try check(try self.guard(arena.allocator(), policy, found, null, .schema));
    return found;
}

pub const AccessRequest = struct {
    namespace: ?u64,
    target: ?d.Definition,
    access: a.Access,
    pub fn validate(self: AccessRequest, scope: d.Scope, branch: u64) !void {
        const database_only = self.access == .database or self.access == .create_schema;
        const table_required = !database_only and self.access != .schema and self.access != .create_table;
        if (database_only != (self.namespace == null) or table_required != (self.target != null)) return error.InvalidTableAccessRequest;
        if (self.namespace) |id| try c.Model.nativeId(id);
        if (self.target) |target| {
            try target.validate();
            if (!std.meta.eql(target.object.scope, scope) or target.object.branch != branch) return error.CatalogDenied;
        }
    }
};

/// Preparation checks exact current interpretation and action-specific rights
/// without admission, native provisioning, a read pin or raw resource access.
pub fn checkAccess(self: *Self, request: AccessRequest, policy: Policy) !void {
    try self.requireInitialized();
    try request.validate(self.config().scope, self.config().branch);
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const namespace_value = if (request.namespace) |id| try self.schema(id) else null;
    const initial = try self.guard(arena.allocator(), policy, namespace_value, null, if (namespace_value != null) .schema else .database);
    try check(initial);
    var view: ?View = null;
    defer if (view) |*value| value.deinit();
    if (request.target) |expected| {
        const target_entry = try self.entry(expected.object.object) orelse return error.CatalogDenied;
        if (target_entry.log != null) {
            if (self.transaction_read != null) return error.UnsupportedLogTransaction;
            const log_access: c.LogAuthority.Access = switch (request.access) {
                .inspect => .inspect,
                .read => .read,
                else => return error.CatalogDenied,
            };
            const current = try self.logAuthorization(arena.allocator(), .stream, .{ .definition = p.Growth.current_definition, .interpretation = expected, .partition = 0 }, log_access, policy);
            if (current.definition.stored.retired or current.definition.properties.namespace != request.namespace.?) return error.CatalogDenied;
            if (!std.meta.eql(expected, current.definition.stored.declaration.interpretation)) return error.CatalogDefinitionChanged;
            try check(current.guard);
            return;
        }
        if (target_entry.seed == null) return error.CatalogDenied;
        view = try self.open(self.allocator, target_entry, false);
        if (view.?.table.root.next_lsn == 0 or view.?.table.root.retired or view.?.properties.namespace != request.namespace.?) return error.CatalogDenied;
        const required = try self.guard(arena.allocator(), policy, namespace_value, view.?.properties.target(expected.object.object), request.access);
        try check(required);
        if (self.transaction_read) |context| {
            const read = try self.guard(arena.allocator(), policy, namespace_value, view.?.properties.target(expected.object.object), .read);
            try self.overlayTransactionRead(&view.?, context, read, policy);
        }
        if (!std.meta.eql(expected, view.?.table.root.interpretation)) return error.TableDefinitionChanged;
        try check(required);
    } else try check(try self.guard(arena.allocator(), policy, namespace_value, null, request.access));
}

/// Check an already observed public read basis without a pin, admission or
/// receipt. The host excludes all publication across the enclosing check_set;
/// its authenticated owner rechecks the accumulated current requirements.
pub fn checkCurrentState(self: *Self, scratch: std.mem.Allocator, expected: c.DirectTableProtocol.CurrentState, policy: Policy) !void {
    try self.requireInitialized();
    if (self.transaction_read != null) return error.UnsupportedTransactionRead;
    try expected.validate(self.config().scope, self.config().branch);
    const namespace = try self.schema(expected.namespace);
    try check(try self.guard(scratch, policy, namespace, null, .schema));
    const object = expected.guard.source.interpretation.object;
    const target = try self.entry(object.object) orelse return error.CatalogDenied;
    if (target.seed == null) return error.CatalogDenied;
    // Use the public owner so unresolved transaction publication and recovery
    // barriers are preserved; transactionView is only for transaction control.
    var view = try self.open(scratch, target, false);
    defer view.deinit();
    if (view.properties.namespace != expected.namespace) return error.CatalogDenied;
    const current = try self.transactionStateGuard(scratch, &view, .read, null, policy);
    try check(current);
    if (view.table.root.retired or view.table.root.next_lsn == 0) return error.TableDefinitionChanged;
    if ((expected.kind == .kv) != (view.table.root.kind == .kv)) return error.CatalogKindMismatch;
    try expected.guard.requireUnchanged(transactionTableGuard(view.table.root));
    try check(current);
}

/// Observe one exact current definition and optionally its first bounded row
/// page. This is read-only and carries no durable retention or continuation.
/// The service serializes the target Table while this observation is copied.
pub fn observe(self: *Self, allocator: std.mem.Allocator, namespace_id: u64, expected: d.Definition, limits: ?P.ReadLimits, policy: Policy) !Current {
    try self.requireInitialized();
    try (AccessRequest{ .namespace = namespace_id, .target = expected, .access = .read }).validate(self.config().scope, self.config().branch);
    if (limits) |value| try value.validate();
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const namespace_value = try self.schema(namespace_id);
    try check(try self.guard(arena.allocator(), policy, namespace_value, null, .schema));
    const target = try self.entry(expected.object.object) orelse return error.CatalogDenied;
    if (target.seed == null) return error.CatalogDenied;
    var view = try self.open(allocator, target, false);
    errdefer view.deinit();
    if (view.properties.namespace != namespace_id) return error.CatalogDenied;
    const current = try self.guard(arena.allocator(), policy, namespace_value, view.properties.target(expected.object.object), .read);
    try check(current);
    if (view.table.root.retired or view.table.root.next_lsn == 0) return error.TableDefinitionChanged;
    if (!std.meta.eql(expected, view.table.root.interpretation)) return error.TableDefinitionChanged;
    var page: ?P.CurrentPage = if (limits) |value| try view.table.observeRows(allocator, value, current) else null;
    errdefer if (page) |*value| value.deinit();
    const authority: c.DirectReadAuthority = .{ .database = self.config().authority.database, .schema = namespace_value.authorization, .table = view.properties.authorization };
    try authority.validate();
    try check(current);
    return .{ .view = view, .authority = authority, .page = page };
}

/// Optimistic point/suffix reads share current observation's exact definition
/// and authority checks, with a logical-change fence on all row disclosure.
pub fn readCurrent(self: *Self, allocator: std.mem.Allocator, request: c.DirectTableProtocol.CurrentRead, policy: Policy) !CurrentRead {
    var current = try self.observe(allocator, request.namespace, request.interpretation, null, policy);
    errdefer current.deinit();
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const required = try self.guard(arena.allocator(), policy, try self.schema(request.namespace), current.view.properties.target(request.interpretation.object.object), .read);
    const selection: @FieldType(CurrentRead, "selection") = switch (request.selection) {
        .key => |binary| blk: {
            const key = try binary.decode(allocator, c.fuze.Collation.max_sort_key_bytes);
            defer allocator.free(key);
            if (key.len == 0) return error.InvalidTableKey;
            break :blk .{ .key = try current.view.table.readCurrent(allocator, request.expected, key, required) };
        },
        .rows => |value| .{ .rows = try current.view.table.scanCurrent(allocator, request.expected, value.after, value.limits, required) },
    };
    return .{ .current = current, .selection = selection };
}

/// Current action rights for frozen operation work, including a retired target.
/// Unlike preparation, this does not demand a current definition: admission and
/// recovery preserve the original expectation and its eventual recorded result.
pub fn checkOperation(self: *Self, binding: d.Binding, namespace_id: u64, policy: Policy) !void {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    try check(try self.operationGuard(arena.allocator(), binding, namespace_id, policy));
}
fn operationGuard(self: *Self, allocator: std.mem.Allocator, binding: d.Binding, namespace_id: u64, policy: Policy) !P.Guard {
    return self.operationGuardWithRowState(allocator, binding, namespace_id, policy, null);
}
fn operationGuardWithRowState(self: *Self, allocator: std.mem.Allocator, binding: d.Binding, namespace_id: u64, policy: Policy, row_state: ?*?P.OperationState) !P.Guard {
    try self.requireInitialized();
    try self.original(policy, binding);
    try c.Model.nativeId(namespace_id);
    const namespace_value = self.authorizationSchema(namespace_id) catch |err| {
        try check(try self.guard(allocator, policy, null, null, .database));
        return err;
    };
    // Every Table guard includes CONNECT and USAGE. Resolve once on the
    // successful path. Gate lookup failures before exposing their reason.
    return self.targetOperationGuard(allocator, binding, namespace_value, policy, row_state) catch |err| {
        try check(try self.guard(allocator, policy, null, null, .database));
        try check(try self.guard(allocator, policy, namespace_value, null, .schema));
        return err;
    };
}
fn targetOperationGuard(self: *Self, allocator: std.mem.Allocator, binding: d.Binding, namespace_value: a.Schema, policy: Policy, row_state: ?*?P.OperationState) !P.Guard {
    const namespace_id = namespace_value.id;
    if (binding.action == .create) {
        const native = try policy.registered(policy.context, .table, binding.target.object);
        const target: ?a.Table = if (native) |value| .{ .id = binding.target.object, .schema = namespace_id, .authorization = value.reference.id } else null;
        return self.guard(allocator, policy, namespace_value, target, .create_table);
    }
    const target_entry = try self.entry(binding.target.object) orelse return error.CatalogDenied;
    if (target_entry.seed == null) return error.CatalogDenied;
    var view = try self.open(self.allocator, target_entry, false);
    defer view.deinit();
    if (view.properties.namespace != namespace_id or view.table.root.next_lsn == 0) return error.CatalogDenied;
    const access: a.Access = switch (binding.action) {
        .insert => .insert,
        .update => .update,
        .delete, .truncate => .delete,
        .alter, .rename => .alter,
        .drop => .drop,
        .create => unreachable,
    };
    const guard_value = try self.guard(allocator, policy, namespace_value, view.properties.target(binding.target.object), access);
    if (row_state) |slot| {
        if (view.table.root.kind == .table and (binding.action == .insert or binding.action == .update or binding.action == .delete or binding.action == .truncate)) {
            slot.* = try view.table.operationState(binding, guard_value);
        }
    }
    return guard_value;
}

/// Inspect one published managed computation without borrowing the publisher's
/// authority. Generic token/record/transaction reads remain publisher-scoped.
pub fn inspectManaged(self: *Self, output: std.mem.Allocator, request: c.ManagedInspection.Request, policy: Policy) !c.ManagedInspection.Result {
    const M = c.ManagedTableRecords;
    try self.requireInitialized();
    if (self.transaction_read != null) return error.UnsupportedTransactionRead;
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = 8 * 1024 * 1024 };
    var arena: std.heap.ArenaAllocator = .init(memory.allocator());
    defer arena.deinit();
    const scratch = arena.allocator();
    try check(try self.guard(scratch, policy, null, null, .database));
    try check(try self.guard(scratch, policy, try self.schema(request.namespace), null, .schema));
    const candidate_name = try self.candidate(request.namespace, request.name) orelse return error.ManagedTableNotFound;
    // Name reservation identifies publication provenance, never read authority.
    var resolved = try self.resolveKV(scratch, request.namespace, request.name, policy) orelse return error.ManagedTableNotFound;
    const object = resolved.table.root.interpretation.object;
    resolved.deinit();
    var control = try self.kvAccess(scratch, object, .read, false, null, policy);
    defer control.view.deinit();
    var kv: s.KVPartition = .{ .storage = control.view.table };
    defer control.view.table = kv.storage;
    var publisher: c.DirectTableProtocol.Connection = .{ .scope = self.config().scope, .branch = self.config().branch, .audience = self.config().audience, .principal = candidate_name.reservation.principal, .role = null };
    const publication = try self.store.clientTokenIdentity(M.nameKey(publisher, request.namespace, request.name)) orelse return error.ManagedTableInitializationPending;
    if (publication.pending or publication.cancel or publication.receipt.binding.intent != .external) return error.ManagedTableInitializationPending;
    publisher = publication.receipt.binding.key.connection;
    const reference = publication.receipt.binding.intent.external.record;
    if (reference.format != c.DirectOwnedRecord.format or reference.content.bytes > c.DirectRecord.max_bytes or !std.meta.eql(reference.scope.connection, publisher)) return error.InvalidManagedTableRecord;
    const declaration_bytes = try c.DirectRecord.load(scratch, self.data_objects, reference);
    if (publication.original == null or publication.original.?.phase != .retained) return error.InvalidManagedTableRecord;
    const owned_state = (try p.Json.parseFromSlice(c.DirectOwnedRecord.Envelope, scratch, declaration_bytes)).value;
    try owned_state.validate(reference);
    try owned_state.key.requireSame(publication.receipt.binding.key);
    if (owned_state.format != M.declaration_format) return error.InvalidManagedTableRecord;
    const parsed = try p.Json.parseFromSlice(M.Declaration, scratch, try owned_state.bytes.decode(scratch, M.max_definition_bytes));
    const declared = parsed.value;
    try declared.validate();
    if (!std.meta.eql(declared.connection, publisher) or !std.meta.eql(declared.object, object) or declared.namespace != request.namespace or !std.meta.eql(declared.name, request.name)) return error.DataflowIdentityConflict;
    const interpretation = try declared.interpretation(scratch);
    if (!std.mem.eql(u8, &publication.receipt.binding.fingerprint, &interpretation.digest)) return error.DataflowIdentityConflict;
    if (request.expected) |expected| if (!std.meta.eql(expected, interpretation)) return error.DataflowIdentityConflict;
    // Full source/output/control read conjunction, independent of publication,
    // execution privileges, and declaration token ownership.
    var source = try self.readAccess(scratch, declared.source.interpretation.interpretation.object, policy, false);
    defer source.view.deinit();
    var destination = try self.readAccess(scratch, declared.output.interpretation.interpretation.object, policy, false);
    defer destination.view.deinit();
    if (!std.meta.eql(source.view.table.root.declared(), declared.source.interpretation) or
        !std.meta.eql(destination.view.table.root.declared(), declared.output.interpretation)) return error.TableDefinitionChanged;
    var result: c.ManagedInspection.Result = .{ .declaration = declared, .interpretation = interpretation, .observation = null, .completed = null };
    var revision = request.revision;
    if (revision == null) {
        const head = try managedKV(M.Head, scratch, &kv, M.head_key, control.current);
        try head.validate();
        if (!std.mem.eql(u8, &head.declaration, &interpretation.digest)) return error.DataflowIdentityConflict;
        result.observation = .{ .head = head, .storage = kv.storage.root.interpretation, .position = .{ .partition = kv.storage.root.partition, .next_lsn = kv.storage.root.next_lsn }, .completion = null };
        if (head.revision != 0) revision = head.revision;
    }
    if (revision) |number| {
        const key = try M.revisionKey(number);
        const root = try managedKV(c.DirectRecord.Reference, scratch, &kv, &key, control.current);
        try root.validate();
        if (root.format != c.DirectTransactionRecord.format or root.content.bytes > c.ManagedInspection.max_bytes or !std.meta.eql(root.scope.connection, publisher)) return error.InvalidManagedTableRecord;
        const bytes = try c.DirectRecord.load(scratch, self.data_objects, root);
        const envelope = (try p.Json.parseFromSlice(TransactionRecord.Envelope, scratch, bytes)).value;
        try envelope.validate(root);
        if (envelope.format != M.revision_format) return error.InvalidManagedTableRecord;
        const progress = try self.store.clientTokenState(envelope.transaction) orelse return error.ClientOperationMissing;
        if (progress.receipt.binding.intent != .transaction or progress.receipt.binding.intent.transaction.begin.objects.count != 3) return error.InvalidManagedTableRecord;
        const directory = try self.transactionRecords(envelope.transaction);
        const owned = try TransactionRecord.entry(scratch, &self.store.index, directory, root.content) orelse return error.InvalidTransactionRecord;
        if (!owned.ready) return error.TransactionRecordPending;
        const guarded = (try p.Json.parseFromSlice(c.DirectRecord.Guarded, scratch, try envelope.payload.decode(scratch, c.ManagedInspection.max_bytes))).value;
        try guarded.validate(publisher);
        const required = [_]d.Object{ declared.source.interpretation.interpretation.object, declared.output.interpretation.interpretation.object, declared.object };
        if (guarded.objects.len != required.len) return error.InvalidManagedTableRecord;
        for (guarded.objects, required) |actual, wanted| if (!std.meta.eql(actual, wanted)) return error.InvalidManagedTableRecord;
        const saved = (try p.Json.parseFromSlice(M.Revision, scratch, try guarded.payload.decode(scratch, c.ManagedInspection.max_bytes))).value;
        try envelope.transaction.requireSame(saved.transaction);
        try reference.requireSame(saved.declaration);
        if (saved.metadata.revision != number) return error.DataflowIdentityConflict;
        // The common transaction owner verifies its real decision journal. No
        // supplied committed tag, participant position or head can replace it.
        const completion = try self.inspectAcceptedTransaction(scratch, progress, policy);
        if (completion.observation != .decided or completion.cut == null or !std.meta.eql(completion.cut.?, saved.metadata.cut)) return error.IncompleteDataflowCoverage;
        result.completed = .{ .manifest = root, .revision = saved, .decision = completion.observation.decided };
        if (result.observation) |*observed| observed.completion = completion.observation.decided;
    }
    try result.validate(scratch, request);
    // Copy out of reusable scratch before the final current-policy checks.
    const encoded = try p.Json.valueAllocBounded(scratch, result, c.ManagedInspection.max_bytes);
    const owned = try p.Json.parseFromSliceOwned(c.ManagedInspection.Result, output, encoded);
    errdefer owned.deinit();
    try check(source.current);
    try check(destination.current);
    try check(control.current);
    return owned.value;
}

fn managedKV(comptime T: type, allocator: std.mem.Allocator, kv: *s.KVPartition, key: []const u8, guard_value: P.Guard) !T {
    var row = try kv.get(allocator, key, guard_value) orelse return error.DataflowRevisionNotFound;
    defer row.deinit();
    const cell = row.cell();
    if (cell != .value or cell.value != .atom or cell.value.atom != .bytes or cell.value.atom.bytes.len > c.ManagedTableRecords.max_definition_bytes) return error.InvalidManagedTableRecord;
    return (try p.Json.parseFromSliceOwned(T, allocator, cell.value.atom.bytes)).value;
}

pub fn directRecord(self: *Self, allocator: std.mem.Allocator, request: c.DirectRecord.Request, policy: Policy) !c.DirectRecord.Result {
    try self.requireInitialized();
    try request.validate();
    const scope = request.scope();
    if (!scope.connection.matches(self.config()) or scope.connection.principal != policy.subject.principal()) return error.CatalogDenied;
    const current = try self.guard(allocator, policy, null, null, .database);
    try check(current);
    if (request == .stage_transaction) return self.stageTransactionRecord(allocator, request.stage_transaction, policy, current);
    const format = switch (request) {
        inline .stage, .read => |value| value.format,
        .stage_transaction => unreachable,
    };
    // The cut is server-owned evidence. Generic caller records only check
    // CONNECT and cannot bypass its complete current Table disclosure checks.
    if (format == c.DirectSourceCapture.format or format == c.DirectSourceCapture.manifest_format or format == c.DirectSourcePublication.format) return error.SourceCaptureOperationRequired;
    if (format == c.DirectDocumentSource.format) return error.DocumentSourceOperationRequired;
    if (format == c.DirectHistory.format) return error.HistoricalOperationRequired;
    if (format == c.DirectBranch.format) return error.BranchOperationRequired;
    if (format == c.DirectQueueTransferPlan.format) return error.TransactionOperationRequired;
    if (format == c.DirectTransaction.Acquired.format or c.DirectTransactionWorkspace.reserved(format)) return error.TransactionOperationRequired;
    var disclosure: ?P.Guard = null;
    const result: c.DirectRecord.Result = switch (request) {
        .stage_transaction => unreachable,
        .stage => |value| blk: {
            if (value.format == c.DirectTransactionRecord.format) return error.TransactionOperationRequired;
            if (value.format == c.DirectProgressRecord.format or value.format == c.DirectOwnedRecord.format) return error.InvalidDirectRecord;
            const bytes = try value.bytes.decode(allocator, c.DirectRecord.max_bytes);
            defer allocator.free(bytes);
            if (value.format & c.DirectRecord.guarded_bit != 0) {
                // Staging only saves caller-provided bytes. It grants no right
                // to read this envelope or any of its referenced objects.
                const parsed = try p.Json.parseFromSlice(c.DirectRecord.Guarded, allocator, bytes);
                defer parsed.deinit();
                try parsed.value.validate(scope.connection);
            }
            try check(current);
            const stored_ref = try c.DirectRecord.store(self.data_objects, scope, value.format, bytes);
            self.rememberVerifiedRecord(stored_ref);
            break :blk .{ .reference = stored_ref, .bytes = null };
        },
        .read => |value| blk: {
            const bytes = try c.DirectRecord.load(allocator, self.data_objects, value);
            defer allocator.free(bytes);
            if (value.format == c.DirectOwnedRecord.format) {
                const envelope = try p.Json.parseFromSlice(c.DirectOwnedRecord.Envelope, allocator, bytes);
                defer envelope.deinit();
                try envelope.value.validate(value);
                const state = (try self.clientProgress(.{ .inspect = envelope.value.key }, policy)).state orelse return error.ClientOperationMissing;
                const owned_state = state.original orelse return error.InvalidOwnedRecord;
                if (owned_state.phase == .reserved) return error.OwnedRecordPending;
                if (owned_state.phase == .closed) return error.OwnedRecordClosed;
                try value.requireSame(state.receipt.binding.intent.external.record);
                if (envelope.value.format & c.DirectRecord.guarded_bit != 0) {
                    const payload = try envelope.value.bytes.decode(allocator, c.DirectRecord.max_bytes);
                    defer allocator.free(payload);
                    disclosure = try self.recordReadGuard(allocator, scope.connection, payload, policy);
                }
            } else if (value.format == c.DirectProgressRecord.format) {
                const envelope = try p.Json.parseFromSlice(c.DirectProgressRecord.Envelope, allocator, bytes);
                defer envelope.deinit();
                try envelope.value.validate(value);
                const state = (try self.clientProgress(.{ .inspect = envelope.value.advance.key }, policy)).state orelse return error.ClientOperationMissing;
                if (!std.meta.eql(state.record, @as(?c.DirectRecord.Reference, value))) return error.ClientOperationConflict;
                if (envelope.value.advance.format & c.DirectRecord.guarded_bit != 0) {
                    const payload = try envelope.value.advance.bytes.decode(allocator, c.DirectRecord.max_bytes);
                    defer allocator.free(payload);
                    disclosure = try self.recordReadGuard(allocator, scope.connection, payload, policy);
                }
            } else if (value.format == c.DirectTransactionRecord.format) {
                const envelope = try p.Json.parseFromSlice(c.DirectTransactionRecord.Envelope, allocator, bytes);
                defer envelope.deinit();
                try envelope.value.validate(value);
                try self.requireTransactionRecord(allocator, envelope.value.transaction, value, policy);
                const payload = try envelope.value.payload.decode(allocator, c.DirectRecord.max_bytes);
                defer allocator.free(payload);
                disclosure = try self.recordReadGuard(allocator, scope.connection, payload, policy);
            } else if (value.format & c.DirectRecord.guarded_bit != 0) disclosure = try self.recordReadGuard(allocator, scope.connection, bytes, policy);
            break :blk .{ .reference = value, .bytes = try c.DirectTableProtocol.Binary.encode(allocator, bytes) };
        },
    };
    if (disclosure) |required| try check(required);
    try check(current);
    return result;
}

const TransactionRecord = c.DirectTransactionRecord;

fn transactionRecords(self: *Self, key: c.DirectClientToken.Key) !TransactionRecord.Directory {
    return TransactionRecord.directory(self.allocator, &self.store.index, self.store.root.transaction_records, key);
}

fn requireTransactionRecord(self: *Self, allocator: std.mem.Allocator, key: c.DirectClientToken.Key, reference: c.DirectRecord.Reference, policy: Policy) !void {
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    try key.requireSame(progress.receipt.binding.key);
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    const records = try self.transactionRecords(key);
    const owned = try TransactionRecord.entry(allocator, &self.store.index, records, reference.content) orelse return error.InvalidTransactionRecord;
    if (!owned.ready) return error.TransactionRecordPending;
    if (progress.record) |saved| if (saved.format == TransactionControl.format) {
        const control = try TransactionControl.load(allocator, self.data_objects, progress);
        if (control.decision) |decision| if (decision.outcome == .aborted) return error.TransactionRecordClosed;
    };
}

/// Serialized with transaction freeze and storage collection by the host.
/// Inventory admission never changes the transaction's retained read revision.
fn stageTransactionRecord(self: *Self, allocator: std.mem.Allocator, request: TransactionRecord.Request, policy: Policy, current: P.Guard) !c.DirectRecord.Result {
    TransactionRecord.diagnostics.add("stage_calls", 1);
    errdefer TransactionRecord.diagnostics.add("stage_failures", 1);
    const key = request.transaction;
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    try key.requireSame(progress.receipt.binding.key);
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    try self.requireTransactionMutation(progress.receipt);
    const payload = try request.bytes.decode(allocator, c.DirectRecord.max_bytes);
    defer allocator.free(payload);
    const guarded = try p.Json.parseFromSlice(c.DirectRecord.Guarded, allocator, payload);
    defer guarded.deinit();
    try guarded.value.validate(key.connection);
    const bytes = try TransactionRecord.encode(allocator, key, request.format, payload);
    defer allocator.free(bytes);
    const reference = try c.DirectRecord.reference(key.scope(), TransactionRecord.format, bytes);
    var directory = try self.transactionRecords(key);
    const known = try TransactionRecord.entry(allocator, &self.store.index, directory, reference.content);
    // Once frozen, even an exact retry cannot create bytes. A ready committed
    // record can still return its original reference, subject to current rights.
    if (progress.record != null and progress.record.?.format == TransactionControl.format) {
        const control = try TransactionControl.load(allocator, self.data_objects, progress);
        if (control.decision) |decision| if (decision.outcome == .aborted) return error.TransactionRecordClosed;
        if (known == null or !known.?.ready) return error.TransactionFrozen;
        const retained = try c.DirectRecord.load(allocator, self.data_objects, reference);
        defer allocator.free(retained);
        try check(current);
        TransactionRecord.diagnostics.add("reused_returns", 1);
        return .{ .reference = reference, .bytes = null };
    }
    const head = try TransactionWorkspace.recover(allocator, self.data_objects, progress);
    if (head.acquired.cut.begin.mode == .read_only) return error.ReadOnlyTransaction;
    if (known == null) {
        directory.count = try std.math.add(u64, directory.count, 1);
        directory.pending = try std.math.add(u64, directory.pending, 1);
        directory.bytes = try std.math.add(u64, directory.bytes, try std.math.add(u64, bytes.len, TransactionRecord.metadata_charge));
        if (try std.math.add(u64, head.charged_bytes, directory.bytes) > head.acquired.cut.begin.limits.workspace_bytes) return error.TransactionWorkspaceLimit;
        try self.publishTransactionRecord(key, &directory, .{ .content = reference.content, .ready = false }, current);
        TransactionRecord.diagnostics.add("reservation_logical_bytes", bytes.len + TransactionRecord.metadata_charge);
    } else if (known.?.ready) {
        // Do not silently recreate a lost accepted object.
        const retained = try c.DirectRecord.load(allocator, self.data_objects, reference);
        defer allocator.free(retained);
        try check(current);
        TransactionRecord.diagnostics.add("reused_returns", 1);
        return .{ .reference = reference, .bytes = null };
    }
    try check(current);
    try reference.requireSame(try c.DirectRecord.store(self.data_objects, key.scope(), TransactionRecord.format, bytes));
    TransactionRecord.diagnostics.add("stored_bytes", bytes.len);
    directory.pending = try std.math.sub(u64, directory.pending, 1);
    try self.publishTransactionRecord(key, &directory, .{ .content = reference.content, .ready = true }, current);
    try check(current);
    return .{ .reference = reference, .bytes = null };
}

fn publishTransactionRecord(self: *Self, key: c.DirectClientToken.Key, directory: *TransactionRecord.Directory, owned: TransactionRecord.Entry, current: P.Guard) !void {
    if (owned.ready) TransactionRecord.diagnostics.add("readiness_attempts", 1) else TransactionRecord.diagnostics.add("reservation_attempts", 1);
    var next = self.store.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    var batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &batch);
    defer self.store.index.end();
    directory.entries = try self.store.tree().put(directory.entries, try TransactionRecord.entryKey(owned.content), try r.pageValue(owned));
    try directory.validate();
    next.transaction_records = try self.store.tree().put(next.transaction_records, try TransactionRecord.ownerKey(key), try r.pageValue(directory.*));
    try self.store.publish(next, .{ .transaction_record = .{ .transaction = key, .entry = owned } }, current);
    if (owned.ready) TransactionRecord.diagnostics.add("readiness_returns", 1) else TransactionRecord.diagnostics.add("reservation_returns", 1);
}

/// Read policy belongs to the storage owner, including raw record reads. A
/// caller cannot strip the envelope: format and content are in the object key.
fn recordReadGuard(self: *Self, allocator: std.mem.Allocator, connection: c.DirectTableProtocol.Connection, bytes: []const u8, policy: Policy) !P.Guard {
    const parsed = try p.Json.parseFromSlice(c.DirectRecord.Guarded, allocator, bytes);
    defer parsed.deinit();
    try parsed.value.validate(connection);
    var required = try self.requirements(policy, null, null, .database);
    for (parsed.value.objects) |object| {
        const target = try self.entry(object.object) orelse return error.CatalogDenied;
        const privileges: u64 = if (target.connector != null) c.SourceAuthority.inspect else if (target.log != null) c.LogAuthority.read else if (target.resource != null or target.document != null) a.select else if (target.seed) |seed| switch (seed.kind) {
            .table => a.select,
            .kv => c.KVAuthority.read,
        } else return error.CatalogKindMismatch;
        const found = try self.dependencySource(object, policy, privileges);
        required = try required.merge(found.requirements);
        if (!found.live) return error.CatalogDenied;
    }
    const current = try policy.make_guard(policy.context, allocator, required, null);
    try check(current);
    return current;
}

fn intentGuard(self: *Self, allocator: std.mem.Allocator, reference: c.DirectIntent.Reference, policy: Policy) !P.Guard {
    return self.intentGuardWithRowState(allocator, reference, policy, null);
}
fn intentGuardWithRowState(self: *Self, allocator: std.mem.Allocator, reference: c.DirectIntent.Reference, policy: Policy, row_state: ?*?P.OperationState) !P.Guard {
    try reference.validate();
    return switch (reference) {
        .history => self.guard(allocator, policy, null, null, .database),
        .branch => |value| self.branchGuard(allocator, value, policy, false),
        .transaction, .transaction_call => self.guard(allocator, policy, null, null, .database),
        .external => self.guard(allocator, policy, null, null, .database),
        .table => |value| self.operationGuardWithRowState(allocator, value.binding, value.namespace, policy, row_state),
        .kv => |value| blk: {
            if (value.kind == .ddl) {
                var intent = try c.DirectKVIntent.load(allocator, self.data_objects, value);
                defer intent.deinit();
                const request = try intent.parsed.value.work.ddl.request(allocator);
                var existing: ?View = null;
                defer if (existing) |*view| view.deinit();
                if (try self.entry(request.binding.target.object)) |target| if (target.seed != null) {
                    existing = try self.open(self.allocator, target, false);
                };
                break :blk try self.requestGuard(allocator, policy, request, if (existing) |*view| view else null, false);
            }
            try self.original(policy, value.binding);
            var selected = try self.kvAccess(allocator, value.binding.target, .write, false, value.binding.prerequisite, policy);
            defer selected.view.deinit();
            break :blk selected.current;
        },
        .log => |value| blk: {
            var intent = try c.DirectLogIntent.load(allocator, self.data_objects, value);
            defer intent.deinit();
            const request = try intent.parsed.value.work.request(allocator);
            break :blk try self.logGuard(allocator, request, policy, true, true);
        },
        .workload => |value| blk: {
            const work = try self.verifiedWorkloadWork(allocator, value);
            const authorized = try self.logAuthorization(allocator, if (work == .stream) .stream else .queue, work.target(), work.access(), policy);
            break :blk authorized.guard;
        },
        .namespace_change => |value| self.namespaceGuard(allocator, value.binding, policy),
        .document_rows => |value| (try self.documentAuthorization(allocator, value.request.basis.source.target, .merge, policy)).guard,
        .document => |value| blk: {
            var intent = try c.DirectDocumentIntent.load(allocator, self.data_objects, value);
            defer intent.deinit();
            const request = try intent.parsed.value.declaration.request(allocator);
            break :blk try self.partitionGuard(DocumentTree, allocator, request, policy, true, true);
        },
        .name_assertion, .kv_name_assertion, .document_name_assertion => |value| policy.make_guard(policy.context, allocator, try self.assertionRequirements(allocator, value, policy), null),
    };
}

/// Atomically selects the first complete direct intent for a caller token.
/// This neither admits nor executes that intent. Even an exact retry rechecks
/// the original target's current rights before disclosing its reference.
pub fn requireClientLease(self: *Self, lease: c.DirectClientToken.Lease, policy: Policy) !void {
    try self.requireInitialized();
    try lease.validate(lease.key.connection);
    if (lease.key.connection.principal != policy.subject.principal()) return error.CatalogDenied;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const current = try self.guard(arena.allocator(), policy, null, null, .database);
    try check(current);
    const state = (try self.store.clientTokenState(lease.key)) orelse return error.StaleClientLease;
    if (!std.meta.eql(state.revision, lease.revision)) return error.StaleClientLease;
    if (lease.additional) |additional| {
        const nested = (try self.store.clientTokenState(additional.key)) orelse return error.StaleClientLease;
        if (!std.meta.eql(nested.revision, additional.revision)) return error.StaleClientLease;
    }
    try check(current);
}

fn clientCharge(self: *Self, directory: ?s.TableClientRoutes.Root, binding: c.DirectClientToken.Binding) !c.DirectClientToken.Usage {
    const routed_count = if (directory) |root| root.count else 0;
    if (try std.math.add(u64, routed_count, self.store.root.client_token_count) >= self.options.client_token_quota) return error.ClientTokenCapacity;
    var combined = (try self.store.clientUsage(self.store.root, binding.key)) orelse c.DirectClientToken.Usage.initial(binding.budget.limits);
    if (directory) |root| {
        const account = try c.DirectClientToken.usageKey(binding.key);
        if (try s.TableClientRoutes.usage(try self.routeTree(), root, account.data[0..32].*)) |charge| {
            if (!std.meta.eql(combined.limits, charge.limits)) return error.ClientBudgetConflict;
            combined.bytes = try std.math.add(u64, combined.bytes, charge.bytes);
            combined.operations = try std.math.add(u64, combined.operations, charge.operations);
        }
    }
    return combined;
}
fn nextClientId(self: *Self, directory: ?s.TableClientRoutes.Root) !u64 {
    const count = try std.math.add(u64, self.store.root.client_token_count, if (directory) |root| root.count else 0);
    return std.math.add(u64, count, 2);
}

pub fn clientToken(self: *Self, request: c.DirectClientToken.Request, policy: Policy) !?c.DirectClientToken.Receipt {
    return self.clientTokenSelected(request, policy, false, .none);
}
fn clientTokenSelected(self: *Self, request: c.DirectClientToken.Request, policy: Policy, server_selection: bool, reservation: union(enum) { none, original, capture: struct { descriptor: c.DirectSourceCapture.Descriptor, guard: P.Guard }, source: struct { descriptor: c.DirectDocumentSource.Descriptor, guard: P.Guard } }) !?c.DirectClientToken.Receipt {
    try self.requireInitialized();
    try request.validate();
    const key = request.key();
    if (!key.connection.matches(self.config()) or key.connection.principal != policy.subject.principal()) return error.CatalogDenied;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const database = try self.guard(arena.allocator(), policy, null, null, .database);
    try check(database);
    const routes = try self.ensureRoutes(database);
    if (try Routing.find(self, routes.latest, key)) |state| {
        const receipt = state.receipt;
        const current = try self.intentGuard(arena.allocator(), receipt.binding.intent, policy);
        try check(current);
        if (request == .bind) try receipt.binding.retry(request.bind);
        if (reservation != .none) return error.ClientTokenConflict;
        return receipt;
    }
    if (try self.store.clientToken(key)) |receipt| {
        if ((try self.store.clientTokenState(key)).?.capture != null and reservation != .capture) return error.SourceCaptureOperationRequired;
        if ((try self.store.clientTokenState(key)).?.source != null and reservation != .source) return error.DocumentSourceOperationRequired;
        if (request == .bind) try self.requireTransactionMutation(receipt);
        const reference = receipt.binding.intent;
        const current = try self.intentGuard(arena.allocator(), reference, policy);
        try check(current);
        if (request == .bind) try receipt.binding.retry(request.bind);
        try check(current);
        return receipt;
    }
    if (request == .lookup) {
        try check(database);
        return null;
    }
    const binding = request.bind;
    const reference = binding.intent;
    if (reference == .transaction) try self.requireTransactionPurpose(key, reference.transaction);
    const admitted_guard = if (reservation == .capture) reservation.capture.guard else if (reservation == .source) reservation.source.guard else if (reference == .branch) try self.branchGuard(arena.allocator(), reference.branch, policy, true) else try self.intentGuard(arena.allocator(), reference, policy);
    const current = try executionGuard(arena.allocator(), policy, admitted_guard, if (reference == .transaction) reference.transaction.begin.execution else null, false);
    try check(current);
    const usage = try self.clientCharge(routes.latest, binding);
    const coordination: ?u64 = if (reference == .transaction) self.store.root.next_partition else null;
    const receipt: c.DirectClientToken.Receipt = .{ .binding = binding, .operation_id = try self.nextClientId(routes.latest), .position = .{ .partition = self.config().partition, .next_lsn = try std.math.add(u64, self.store.root.next_lsn, 1) }, .coordination = coordination };
    try receipt.validate();
    const reserved = try usage.transition(null, c.DirectClientToken.Progress.initial(receipt));
    if (reference == .transaction) try reserved.transactions.requireWithin(self.options.transaction_account_limits);
    var index_batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(if (reservation == .capture) c.DirectSourceCapture.index_bytes else if (reservation == .source) c.DirectDocumentSource.index_bytes else self.options.index_work_bytes, &index_batch);
    defer self.store.index.end();
    // A token claims the complete original identity before accepting its
    // reference; this is independent of data admission and execution.
    switch (reference) {
        .history => |value| {
            try self.prepareHistoryAdmission(value, policy);
            try c.OperationBinding.claimHistoryInTree(self.allocator, &self.store.index, value, key);
        },
        .branch => |value| {
            try self.prepareBranchAdmission(value, policy);
            try c.OperationBinding.claimBranchInTree(self.allocator, &self.store.index, value);
        },
        .transaction => |value| {
            if (value.begin.catalog.partition != self.config().partition or value.begin.catalog.next_lsn > self.store.root.next_lsn) return error.TransactionCatalogChanged;
            if (value.begin.catalog.next_lsn != self.store.root.next_lsn) {
                // Only the protected owner can finish its already persisted
                // reservation. Ordinary callers still require the current cut.
                if (value.purpose != .queue_transfer or self.queue_transfer_owner == null) return error.TransactionCatalogChanged;
                const saved = try c.OperationBinding.lookupTransaction(self.allocator, self.store.objects, value.identity()) orelse return error.TransactionCatalogChanged;
                if (!std.meta.eql(saved.reference, value) or !std.mem.eql(u8, &saved.token, &try key.digest())) return error.TransactionIdentityConflict;
            }
            try c.DirectTransaction.inspectSelection(self.allocator, self.data_objects, value, self.options, server_selection);
            try check(current);
            try c.OperationBinding.claimTransactionInTree(self.allocator, &self.store.index, value, try key.digest());
        },
        .transaction_call => |value| {
            if (try self.store.clientToken(value.key())) |transaction| try self.requireTransactionMutation(transaction);
            if (value.work == .statement) {
                const request_value = value.work.statement.request;
                var intent = try s.TableDmlIntent.load(self.allocator, self.data_objects, request_value.intent);
                defer intent.deinit();
                try request_value.binding.requireSame(intent.request.binding);
            }
            try c.OperationBinding.claimTransactionCallInTree(self.allocator, &self.store.index, value);
        },
        .external => |value| {
            if (value.record.format == c.DirectOwnedRecord.format) {
                if (reservation == .none) return error.OwnedRecordOperationRequired;
            } else {
                try self.verifyDirectRecord(arena.allocator(), value.record);
            }
            try check(current);
            try c.OperationBinding.claimExternalInTree(self.allocator, &self.store.index, value);
        },
        .table => |table| {
            if (try self.isVerifiedDmlIntent(table)) {
                try check(current);
                try self.claimDataBinding(table.binding);
            } else {
                var intent = try c.DirectTableIntentStore.load(arena.allocator(), self.data_objects, table);
                defer intent.deinit();
                if (intent.parsed.value.work == .ddl) _ = try self.preview(try intent.parsed.value.work.ddl.native(arena.allocator(), self.config()), policy);
                try check(current);
                if (intent.parsed.value.work == .ddl) {
                    try c.OperationBinding.claimInTree(self.allocator, &self.store.index, table.binding);
                } else {
                    try self.claimDataBinding(table.binding);
                    self.rememberVerifiedDmlIntent(table);
                }
            }
        },
        .name_assertion, .kv_name_assertion, .document_name_assertion => |value| try c.OperationBinding.claimAssertionInTree(self.allocator, &self.store.index, value),
        .document_rows => |value| {
            const target = value.request.basis.source.target;
            const authorized = try self.documentAuthorization(arena.allocator(), target, .merge, policy);
            const stored = authorized.definition.stored;
            if (stored.retired or !std.meta.eql(stored.declaration.interpretation, target.interpretation) or stored.declaration.configuration.representation != .sql_row or authorized.definition.properties.namespace != value.namespace) return error.CatalogDefinitionChanged;
            var declared = try s.DocumentDeclaration.load(arena.allocator(), self.data_objects, stored);
            defer declared.deinit();
            const bytes = try c.DirectRecord.load(arena.allocator(), self.data_objects, value.record);
            var bound = try c.fuze.TableDmlCodec.decode(arena.allocator(), declared.definition.schema, bytes);
            defer bound.deinit();
            if (std.meta.activeTag(bound.plan.action) != value.request.kind or !std.mem.eql(u8, authorized.definition.properties.name.slice(), bound.plan.name)) return error.InvalidDocumentStatement;
            try check(current);
            try c.OperationBinding.claimDocumentRowsInTree(self.allocator, &self.store.index, value.request);
        },
        .document => |document| {
            var intent = try c.DirectDocumentIntent.load(arena.allocator(), self.data_objects, document);
            defer intent.deinit();
            _ = try self.previewDocumentTree(try intent.parsed.value.declaration.request(arena.allocator()), policy);
            try check(current);
            try c.OperationBinding.claimInTree(self.allocator, &self.store.index, document.binding);
        },
        .kv => |kv| {
            var intent = try c.DirectKVIntent.load(arena.allocator(), self.data_objects, kv);
            defer intent.deinit();
            if (intent.parsed.value.work == .ddl) {
                _ = try self.preview(try intent.parsed.value.work.ddl.request(arena.allocator()), policy);
                try check(current);
                try c.OperationBinding.claimInTree(self.allocator, &self.store.index, kv.binding);
            } else {
                try check(current);
                try self.claimDataBinding(kv.binding);
            }
        },
        .log => |value| {
            var intent = try c.DirectLogIntent.load(self.allocator, self.data_objects, value);
            defer intent.deinit();
            _ = try self.previewLog(try intent.parsed.value.work.request(arena.allocator()), policy);
            try check(current);
            try c.OperationBinding.claimInTree(self.allocator, &self.store.index, value.binding);
        },
        .workload => |value| {
            // The frozen body was verified by intentGuard. Native mutation and
            // cancellation routes consult this same global identity owner.
            try check(current);
            switch (value.binding) {
                .stream => |original_binding| try self.claimStreamBinding(self.allocator, self.data_objects, original_binding),
                .queue => |original_binding| try self.claimQueueBinding(self.allocator, self.data_objects, original_binding),
            }
        },
        .namespace_change => |value| try c.OperationBinding.claimNamespaceInTree(self.allocator, &self.store.index, value.binding),
    }
    var next = self.store.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    next.client_token_count = try std.math.add(u64, next.client_token_count, 1);
    next.routed_count = if (routes.latest) |root| root.count else 0;
    if (coordination != null) next.next_partition = try std.math.add(u64, next.next_partition, 1);
    var state = c.DirectClientToken.Progress.initial(receipt);
    if (reservation == .capture) state.capture = c.DirectSourceCapture.State.initial(reservation.capture.descriptor);
    if (reservation == .source) state.source = c.DirectDocumentSource.State.initial(reservation.source.descriptor);
    try state.validate();
    try self.store.clientIndices(&next, state);
    try self.store.publish(next, .{ .client_token = state }, current);
    try check(current);
    return receipt;
}

/// Paged recovery metadata never substitutes for the operation owner's result.
/// CAS updates and immutable payloads preserve exact retries across lost replies.
pub fn clientProgress(self: *Self, request: c.DirectClientToken.ProgressRequest, policy: Policy) !c.DirectClientToken.ProgressResult {
    return self.clientProgressWithWorkloads(request, policy, null);
}
/// Workload completion uses the host's normal partition owner and its bounded
/// recovery gates. Caller records, pending flags and missing receipts cannot
/// establish a terminal operation outcome.
pub fn clientProgressWithWorkloads(self: *Self, request: c.DirectClientToken.ProgressRequest, policy: Policy, workloads: ?c.DirectWorkloadIntent.Reader) !c.DirectClientToken.ProgressResult {
    try self.requireInitialized();
    try request.validate();
    const scope = request.scope();
    if (!scope.connection.matches(self.config()) or scope.connection.principal != policy.subject.principal()) return error.CatalogDenied;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const database = try self.guard(arena.allocator(), policy, null, null, .database);
    try check(database);
    const routes = try self.ensureRoutes(database);
    if (request == .commit_table) return .{ .table_commit = try self.commitClientTable(arena.allocator(), request.commit_table, routes, policy) };
    if (request == .stage_original) return .{ .state = try self.stageOriginal(arena.allocator(), request.stage_original, policy) };
    if (request == .list) {
        var page = try self.store.clientPage(request.list);
        if (routes.latest) |root| page = try Routing.page(self, root, request.list, page);
        var visible: usize = 0;
        for (page.entries) |slot| {
            const state = slot orelse break;
            if (state.capture != null or state.source != null) continue;
            try check(try self.intentGuard(arena.allocator(), state.receipt.binding.intent, policy));
            page.entries[visible] = state;
            visible += 1;
        }
        @memset(page.entries[visible..], null);
        try check(database);
        return .{ .page = page };
    }
    const routed = switch (request) {
        .inspect => |key| try Routing.find(self, routes.latest, key),
        .operation => |value| try Routing.operation(self, routes.latest, value.scope, value.id),
        inline .update, .advance, .retain_original, .attach_original, .close_original => |value| try Routing.find(self, routes.latest, value.key),
        .commit_table, .stage_original, .list => unreachable,
    };
    if (routed) |settled| {
        try check(try self.intentGuard(arena.allocator(), settled.receipt.binding.intent, policy));
        if (request.mutation()) {
            if (request != .update or request.update.pending or request.update.cancel or request.update.record != null or
                !std.meta.eql(request.update.expected, settled.revision)) return error.ClientOperationConflict;
        }
        return .{ .state = settled };
    }
    var state = (switch (request) {
        .inspect => |key| try self.store.clientTokenState(key),
        .operation => |value| try self.store.clientOperation(value.scope, value.id),
        inline .update, .advance, .retain_original, .attach_original, .close_original => |value| try self.store.clientTokenState(value.key),
        .commit_table, .stage_original, .list => unreachable,
    }) orelse {
        if (request.mutation()) return error.ClientOperationMissing;
        try check(database);
        return .{ .state = null };
    };
    if (state.capture != null) return error.SourceCaptureOperationRequired;
    if (state.source != null) return error.DocumentSourceOperationRequired;
    var observed_row_state: ?P.OperationState = null;
    const current = try self.intentGuardWithRowState(arena.allocator(), state.receipt.binding.intent, policy, if (request == .update and !request.update.pending) &observed_row_state else null);
    if (observed_row_state == null) try check(current);
    if (request == .retain_original or request == .attach_original or request == .close_original)
        return .{ .state = try self.originalControl(arena.allocator(), state, request, policy, current) };
    if (state.original) |owned_state| if (request.mutation() and owned_state.phase != .retained and owned_state.phase != .attached and !(owned_state.phase == .closed and request == .advance)) return error.OwnedRecordOperationRequired;
    if (request == .advance) return .{ .state = try self.advanceProgress(arena.allocator(), state, request.advance, current) };
    if (request != .update) return .{ .state = state };
    // Transaction workspace, cancellation and settlement belong to the
    // transaction owner. Generic client bookkeeping cannot replace that state
    // or manufacture a cancellation request while the original attempt lives.
    if (state.receipt.binding.intent == .history) return error.HistoricalOperationRequired;
    if (state.receipt.binding.intent == .branch) return error.BranchOperationRequired;
    if (state.receipt.binding.intent == .transaction or state.receipt.binding.intent == .transaction_call) return error.TransactionOperationRequired;
    const value = request.update;
    if (state.original) |owned_state| if (owned_state.phase == .attached) return error.OwnedRecordOperationRequired;
    if (value.record) |reference| if (reference.format == c.DirectProgressRecord.format or reference.format == c.DirectOwnedRecord.format) return error.InvalidDirectRecord;
    if (state.staged == null and state.pending == value.pending and state.cancel == value.cancel and std.meta.eql(state.record, value.record)) return .{ .state = state };
    if (!std.meta.eql(state.revision, value.expected)) return error.ClientOperationConflict;
    if ((!state.pending and value.pending) or (state.cancel and !value.cancel)) return error.ClientOperationConflict;
    if (!value.pending) {
        if (observed_row_state) |row_state| {
            switch (row_state) {
                .not_observed, .admitted => return error.ClientOperationPending,
                else => {},
            }
        } else try self.requireClientTerminal(state.receipt.binding.intent, policy, workloads);
    }
    if (value.record) |reference| {
        try self.verifyDirectRecord(arena.allocator(), reference);
    }
    state.pending = value.pending;
    state.cancel = value.cancel;
    state.record = value.record;
    state.staged = null;
    return .{ .state = try self.publishProgress(state, current) };
}

fn stageOriginal(self: *Self, allocator: std.mem.Allocator, request: c.DirectOwnedRecord.Stage, policy: Policy) anyerror!c.DirectClientToken.Progress {
    if (request.format == c.DirectSourceCapture.format or request.format == c.DirectSourceCapture.manifest_format or request.format == c.DirectSourcePublication.format) return error.SourceCaptureOperationRequired;
    if (request.format == c.DirectDocumentSource.format) return error.DocumentSourceOperationRequired;
    const bytes = try request.encode(allocator);
    defer allocator.free(bytes);
    // Validate budget before acceptance; the durable token reserves capacity and
    // the proposed reference before putImmutable can create any bytes.
    if (bytes.len + 512 > request.binding.budget.bytes) return error.ClientTokenBudget;
    const receipt = (try self.clientTokenSelected(.{ .bind = request.binding }, policy, false, .original)).?;
    if (!std.meta.eql(receipt.binding, request.binding)) return error.ClientTokenConflict;
    var state = (try self.store.clientTokenState(request.binding.key)).?;
    const owned_state = state.original orelse return error.InvalidOwnedRecord;
    if (owned_state.phase == .closed) return state;
    const reference = receipt.binding.intent.external.record;
    const current = try self.intentGuard(allocator, receipt.binding.intent, policy);
    try check(current);
    if (owned_state.phase != .reserved) {
        const retained = try c.DirectRecord.load(allocator, self.data_objects, reference);
        defer allocator.free(retained);
        try check(current);
        return state;
    }
    try reference.requireSame(try c.DirectRecord.store(self.data_objects, reference.scope, reference.format, bytes));
    state.original.?.phase = .ready;
    return self.publishProgress(state, current);
}

fn originalControl(self: *Self, allocator: std.mem.Allocator, previous: c.DirectClientToken.Progress, request: c.DirectClientToken.ProgressRequest, policy: Policy, current: P.Guard) anyerror!c.DirectClientToken.Progress {
    var state = previous;
    const owned_state = state.original orelse return error.InvalidOwnedRecord;
    const expected = switch (request) {
        inline .retain_original, .attach_original, .close_original => |value| value.expected,
        else => unreachable,
    };
    if (request == .close_original and owned_state.phase == .closed) return state;
    if (owned_state.phase == .closed) return error.OwnedRecordClosed;
    if (request == .retain_original and owned_state.phase == .retained) return state;
    if (request == .attach_original) {
        const value = request.attach_original;
        try value.mutation.validate(allocator);
        if (owned_state.attachment) |binding| try binding.requireSame(value.mutation.binding);
        if (owned_state.phase == .attached) return state;
        if (owned_state.phase != .ready and owned_state.phase != .attaching) return error.OwnedRecordPending;
        if (owned_state.phase == .ready) {
            if (!std.meta.eql(state.revision, expected)) return error.ClientOperationConflict;
            // This permanent operation claim rejects ordinary KV calls, including
            // retries after closure. Only this serialized Catalog owner can run it.
            try c.OperationBinding.claimOwned(allocator, self.data_objects, .{ .binding = value.mutation.binding, .owner = value.key });
            state.original = .{ .phase = .attaching, .attachment = value.mutation.binding };
            state = try self.publishProgress(state, current);
        }
        const result = try c.DirectKV.applyOwned(allocator, allocator, self, .{ .mutate = value.mutation }, policy, value.key);
        defer result.deinit(allocator);
        if (result.operation == null) return error.OwnedRecordPending;
        state.original.?.phase = .attached;
        return self.publishProgress(state, current);
    }
    if (!std.meta.eql(state.revision, expected)) return error.ClientOperationConflict;
    if (request == .retain_original) {
        if (owned_state.phase != .ready) return error.OwnedRecordPending;
        state.original.?.phase = .retained;
    } else {
        if (owned_state.phase == .retained) return error.OwnedRecordRetained;
        if (owned_state.phase == .attaching) {
            // An observation failure, denial or uncertain receipt never closes.
            // Under the exclusive Catalog owner a missing receipt is fenceable:
            // subsequent attach sees closed and the ordinary KV route rejects it.
            const result = try c.DirectKV.applyOwned(allocator, allocator, self, .{ .operation = owned_state.attachment.? }, policy, state.receipt.binding.key);
            defer result.deinit(allocator);
            if (result.operation != null) return error.OwnedRecordAttached;
        }
        if (owned_state.phase == .attached and (state.pending or state.record == null or state.record.?.format != c.DirectProgressRecord.format or state.staged != null)) return error.OwnedRecordAttached;
        state.original.?.phase = .closed;
        state.cancel = state.cancel or state.pending;
        state.pending = false;
    }
    return self.publishProgress(state, current);
}

fn advanceProgress(self: *Self, allocator: std.mem.Allocator, previous: c.DirectClientToken.Progress, value: c.DirectProgressRecord.Advance, current: P.Guard) !c.DirectClientToken.Progress {
    if (previous.receipt.binding.intent != .external) return error.InvalidDirectRecord;
    try value.key.requireSame(previous.receipt.binding.key);
    const bytes = try c.DirectProgressRecord.encode(allocator, value);
    defer allocator.free(bytes);
    if (bytes.len > previous.receipt.binding.budget.bytes) return error.ClientTokenBudget;
    const reference = try c.DirectRecord.reference(value.key.scope(), c.DirectProgressRecord.format, bytes);
    // A successful retry observes accepted bytes. It must never recreate them.
    if (previous.staged == null and previous.pending == value.pending and previous.cancel == value.cancel and
        std.meta.eql(previous.record, @as(?c.DirectRecord.Reference, reference)))
    {
        const retained = try c.DirectRecord.load(allocator, self.data_objects, reference);
        defer allocator.free(retained);
        try check(current);
        return previous;
    }
    if (!previous.pending or (previous.cancel and !value.cancel)) return error.ClientOperationConflict;
    const original_bytes = if (previous.original) |owned_state| (if (owned_state.phase == .closed) 0 else previous.receipt.binding.intent.external.record.content.bytes) else 0;
    const retained_bytes = if (previous.record) |retained| (if (retained.format == c.DirectProgressRecord.format) retained.content.bytes else 0) else 0;
    if (try std.math.add(u64, bytes.len + 512 + original_bytes, retained_bytes) > previous.receipt.binding.budget.bytes) return error.ClientTokenBudget;
    var state = previous;
    const reservation = c.DirectProgressRecord.Pending.init(value, reference);
    if (!std.meta.eql(state.staged, @as(?c.DirectProgressRecord.Pending, reservation))) {
        if (!std.meta.eql(state.revision, value.expected)) return error.ClientOperationConflict;
        state.staged = reservation;
        // Registration precedes physical creation, including on lost replies.
        // The previous current record remains readable until readiness publishes.
        state = try self.publishProgress(state, current);
    }
    try check(current);
    try reference.requireSame(try c.DirectRecord.store(self.data_objects, value.key.scope(), c.DirectProgressRecord.format, bytes));
    state.record = reference;
    state.staged = null;
    state.pending = value.pending;
    state.cancel = value.cancel;
    return self.publishProgress(state, current);
}

fn publishProgress(self: *Self, value: c.DirectClientToken.Progress, current: P.Guard) !c.DirectClientToken.Progress {
    var index_batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &index_batch);
    defer self.store.index.end();
    var state = value;
    var next = self.store.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    state.revision = .{ .partition = self.config().partition, .next_lsn = next.next_lsn };
    try state.validate();
    try self.store.clientIndices(&next, state);
    try self.store.publish(next, .{ .client_token = state }, current);
    try check(current);
    return state;
}
const Source = c.DirectDocumentSource;

fn sourceGuard(self: *Self, allocator: std.mem.Allocator, scope: c.DirectRecord.Scope, target: ?p.DocumentOperation.Target, access: Source.Access, policy: Policy, authority: Source.Authority) !P.Guard {
    try self.requireInitialized();
    try scope.validate();
    if (!scope.connection.matches(self.config()) or scope.connection.principal != policy.subject.principal()) return error.CatalogDenied;
    if (target) |value| {
        try value.validate();
        try scope.connection.object(value.partition.interpretation.object);
    }
    const current = try authority.make_guard(authority.context, allocator, try self.requirements(policy, null, null, .database), target, access);
    try check(current);
    return current;
}

const Capture = c.DirectSourceCapture;

fn captureGuard(self: *Self, allocator: std.mem.Allocator, scope: c.DirectRecord.Scope, evidence: ?p.SourceCapture.Evidence, policy: Policy, authority: Capture.Authority) !P.Guard {
    try self.requireInitialized();
    try scope.validate();
    if (!scope.connection.matches(self.config()) or scope.connection.principal != policy.subject.principal()) return error.CatalogDenied;
    if (evidence) |value| {
        try value.validate();
        const target: p.StreamQueue.Partition = .{ .definition = p.Growth.current_definition, .interpretation = value.destination, .partition = 0 };
        const destination = try self.logAuthorization(allocator, .stream, target, .append, policy);
        const guard_value = try authority.make_guard(authority.context, allocator, destination.requirements, value);
        try check(guard_value);
        return guard_value;
    }
    return self.guard(allocator, policy, null, null, .database);
}

fn finishCaptureSeal(self: *Self, prior: c.DirectClientToken.Progress, current: P.Guard) !Capture.Observation {
    const capture = prior.capture.?;
    if (capture.phase != .sealing) return error.InvalidSourceCaptureState;
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const manifest: Capture.Manifest = .{ .definition = p.Growth.current_definition, .candidate = try capture.descriptor.key.digest(), .evidence = capture.descriptor.evidence, .inventory = capture.root };
    const bytes = try manifest.encode(scratch.allocator());
    const reference: c.DirectRecord.Reference = .{ .scope = capture.descriptor.key.scope(), .format = Capture.manifest_format, .content = capture.manifest.? };
    try reference.requireSame(try c.DirectRecord.reference(reference.scope, reference.format, bytes));
    {
        _ = try current.acquire(current.context);
        defer current.release(current.context);
        try reference.requireSame(try c.DirectRecord.store(self.data_objects, reference.scope, reference.format, bytes));
    }
    var state = prior;
    state.capture.?.phase = .verified;
    return Capture.Observation.from(try self.publishCapture(state, current, null));
}

/// Publication is serialized with original reservation, chunk put and closure.
/// Existing allocation epochs protect private pages from earlier collector cuts.
fn publishCapture(self: *Self, value: c.DirectClientToken.Progress, current: P.Guard, chunk: ?Capture.storage.Chunk) !c.DirectClientToken.Progress {
    var batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(Capture.index_bytes, &batch);
    defer self.store.index.end();
    var state = value;
    if (chunk) |ready| {
        const source = if (state.capture) |*source| source else return error.InvalidSourceCapture;
        source.root = try self.store.tree().put(source.root, try ready.indexKey(), try ready.value());
        source.ready_bytes = try std.math.add(u64, ready.offset, ready.content.bytes);
        source.staged = null;
    }
    var next = self.store.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    state.revision = .{ .partition = self.config().partition, .next_lsn = next.next_lsn };
    try state.validate();
    try self.store.clientIndices(&next, state);
    try self.store.publish(next, .{ .client_token = state }, current);
    try check(current);
    return state;
}

pub fn captureReserve(self: *Self, descriptor: Capture.Descriptor, policy: Policy, authority: Capture.Authority) !Capture.Observation {
    try descriptor.validate();
    try authority.verify_original(authority.context, descriptor.evidence);
    const declaration = try self.connectorCurrent(descriptor.evidence.poll.source.object.object) orelse return error.InvalidSourceCapture;
    if (declaration.dropped or declaration.declaration.kind != .source or !std.meta.eql(declaration.declaration.interpretation, descriptor.evidence.poll.source)) return error.InvalidSourceCapture;
    const declaration_bytes = try c.SourceDeclaration.load(self.allocator, self.data_objects, declaration.declaration);
    defer declaration_bytes.deinit();
    try descriptor.evidence.requireSource(declaration_bytes.value.payload.source.definition(declaration.declaration.interpretation));
    const destination = (try self.logRecord(descriptor.evidence.destination.object.object)) orelse return error.LogDeclarationConflict;
    if (destination.phase != .complete or destination.resulting.?.stored.retired or
        destination.resulting.?.properties.namespace != descriptor.namespace or
        !std.meta.eql(destination.resulting.?.stored.declaration.interpretation, descriptor.evidence.destination)) return error.LogDeclarationConflict;
    try authority.admission.acquire();
    defer authority.admission.release();
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const allocator = scratch.allocator();
    const current = try self.captureGuard(allocator, descriptor.key.scope(), descriptor.evidence, policy, authority);
    const binding = try descriptor.binding(allocator);
    const receipt = (try self.clientTokenSelected(.{ .bind = binding }, policy, false, .{ .capture = .{ .descriptor = descriptor, .guard = current } })).?;
    if (!std.meta.eql(receipt.binding, binding)) return error.ClientTokenConflict;
    var state = (try self.store.clientTokenState(descriptor.key)).?;
    const source = state.capture orelse return error.SourceCaptureOperationRequired;
    if (!std.meta.eql(source.descriptor, descriptor)) return error.ClientTokenConflict;
    try check(current);
    if (source.phase == .closed) return Capture.Observation.from(state);
    const reference = receipt.binding.intent.external.record;
    if (state.original.?.phase == .reserved) {
        const bytes = try descriptor.encode(allocator);
        const fence = try current.acquire(current.context);
        _ = fence;
        defer current.release(current.context);
        try reference.requireSame(try c.DirectRecord.store(self.data_objects, reference.scope, reference.format, bytes));
    } else {
        const bytes = try c.DirectRecord.load(allocator, self.data_objects, reference);
        allocator.free(bytes);
        try check(current);
        return Capture.Observation.from(state);
    }
    state.original.?.phase = .ready;
    state = try self.publishCapture(state, current, null);
    return Capture.Observation.from(state);
}

fn captureState(self: *Self, key: c.DirectClientToken.Key) !c.DirectClientToken.Progress {
    const state = (try self.store.clientTokenState(key)) orelse return error.ClientOperationMissing;
    if (state.capture == null) return error.SourceCaptureOperationRequired;
    return state;
}

pub fn captureInspect(self: *Self, lookup: Capture.Lookup, policy: Policy, authority: Capture.Authority) !?Capture.Observation {
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const current = try self.captureGuard(scratch.allocator(), lookup.scope(), null, policy, authority);
    const state = (switch (lookup) {
        .key => |key| try self.store.clientTokenState(key),
        .operation => |value| blk: {
            if (value.id < 2) return error.InvalidClientToken;
            break :blk try self.store.clientOperation(value.scope, value.id);
        },
    }) orelse {
        try check(current);
        return null;
    };
    const source = state.capture orelse return error.SourceCaptureOperationRequired;
    const target = try self.captureGuard(scratch.allocator(), lookup.scope(), source.descriptor.evidence, policy, authority);
    const result = try Capture.Observation.from(state);
    try check(target);
    try check(current);
    return result;
}

pub fn captureUpload(self: *Self, request: Capture.Upload, policy: Policy, authority: Capture.Authority) !Capture.Observation {
    try request.control.validate();
    try authority.admission.acquire();
    defer authority.admission.release();
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    _ = try self.captureGuard(scratch.allocator(), request.control.key.scope(), null, policy, authority);
    var state = try self.captureState(request.control.key);
    const current = try self.captureGuard(scratch.allocator(), request.control.key.scope(), state.capture.?.descriptor.evidence, policy, authority);
    if (state.capture.?.phase == .closed) return error.OwnedRecordClosed;
    if (state.original.?.phase != .ready) return error.OwnedRecordPending;
    const chunk = request.chunk;
    try chunk.validate(state.capture.?.descriptor.evidence.body.bytes);
    if (request.bytes.len != chunk.content.bytes) return error.InvalidSourceCaptureChunk;
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(request.bytes, &digest, .{});
    if (!std.mem.eql(u8, &digest, &chunk.content.sha256)) return error.InvalidSourceCaptureChunk;
    const owner = try request.control.key.digest();
    if (chunk.offset < state.capture.?.ready_bytes) {
        try state.capture.?.charge(chunk.content.bytes + Capture.publication_bytes, pages.max_height + 1, Capture.publication_bytes);
        state = try self.publishCapture(state, current, null);
        const ready = try Capture.storage.lookup(&self.store.index, state.capture.?.root, chunk.offset, state.capture.?.descriptor.evidence.body.bytes);
        if (!std.meta.eql(ready, chunk)) return error.ClientOperationConflict;
        var buffer: [Capture.storage.chunk_bytes]u8 = undefined;
        _ = try Capture.storage.read(self.data_objects, owner, chunk, &buffer);
        try check(current);
        return Capture.Observation.from(state);
    }
    if (state.capture.?.phase != .uploading or chunk.offset != state.capture.?.ready_bytes) return error.InvalidSourceCaptureChunk;
    if (state.capture.?.staged) |pending_chunk| {
        if (!std.meta.eql(pending_chunk, chunk)) return error.ClientOperationConflict;
        // Retrying an interrupted physical write spends work again, while the
        // original reservation continues to cover the chunk and readiness.
        try state.capture.?.charge(chunk.content.bytes + Capture.publication_bytes, pages.max_height + 1, Capture.publication_bytes);
        state = try self.publishCapture(state, current, null);
    } else {
        if (!std.meta.eql(request.control.expected, state.revision)) return error.ClientOperationConflict;
        try state.capture.?.charge(chunk.content.bytes + 2 * Capture.publication_bytes, 2 * (pages.max_height + 1), chunk.content.bytes + 2 * Capture.publication_bytes);
        state.capture.?.staged = chunk;
        state = try self.publishCapture(state, current, null);
    }
    {
        _ = try current.acquire(current.context);
        defer current.release(current.context);
        try Capture.storage.put(self.data_objects, owner, chunk, request.bytes);
    }
    state = try self.publishCapture(state, current, chunk);
    return Capture.Observation.from(state);
}

/// Complete chunks are copied into caller-owned memory. On error no buffered
/// bytes may escape the current-authority disclosure check.
/// Published provenance survives payload expiry and requires only current
/// destination disclosure rights. A copied descriptor keeps its original row.
pub fn capturePublication(self: *Self, reference: p.SourceCapture.Reference, policy: Policy) !c.DirectSourceRead.Publication {
    try reference.validate();
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const target: p.StreamQueue.Partition = .{ .definition = p.Growth.current_definition, .interpretation = reference.destination, .partition = 0 };
    const current = try self.logAuthorization(scratch.allocator(), .stream, target, .read, policy);
    const state = (try self.store.clientTokenDigest(reference.candidate)) orelse return error.SourceCaptureNotPublished;
    const capture = state.capture orelse return error.SourceCaptureNotPublished;
    const plan = capture.publication orelse return error.SourceCaptureNotPublished;
    if (!std.meta.eql(plan.reference, reference)) return error.SourceCaptureNotPublished;
    const result: c.DirectSourceRead.Publication = if (capture.phase == .published) .{
        .reference = reference,
        .evidence = capture.descriptor.evidence,
        .decision = capture.outcome.?.decision,
        .append = capture.outcome.?.append.?,
    } else blk: {
        if (capture.phase != .publishing) return error.SourceCaptureNotPublished;
        const progress = (try self.store.clientTokenIdentity(plan.key)) orelse return error.SourceCapturePublicationPending;
        try plan.requireReceipt(progress.receipt);
        if (progress.record == null or progress.record.?.format != c.DirectTransactionControl.format) return error.SourceCapturePublicationPending;
        const control = try c.DirectTransactionControl.load(scratch.allocator(), self.data_objects, progress);
        const decision = control.decision orelse return error.SourceCapturePublicationPending;
        if (decision.outcome != .committed) return error.SourceCaptureNotPublished;
        var view = try self.transactionLogView(current.definition, 0, current.guard);
        defer view.deinit();
        const accepted = (try view.owner.stream.operation(plan.append, current.guard)) orelse return error.SourceCapturePublicationPending;
        if (accepted.outcome != .append) return error.InvalidSourcePublication;
        break :blk .{ .reference = reference, .evidence = capture.descriptor.evidence, .decision = decision, .append = accepted.outcome.append };
    };
    try result.validate();
    try check(current.guard);
    return result;
}

pub fn captureRead(self: *Self, key: c.DirectClientToken.Key, offset: u64, output: []u8, policy: Policy, authority: Capture.Authority) ![]const u8 {
    errdefer @memset(output, 0);
    try authority.admission.acquire();
    defer authority.admission.release();
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    _ = try self.captureGuard(scratch.allocator(), key.scope(), null, policy, authority);
    var state = try self.captureState(key);
    const source = state.capture.?;
    const current = try self.captureGuard(scratch.allocator(), key.scope(), source.descriptor.evidence, policy, authority);
    if (source.phase == .closed) return error.OwnedRecordClosed;
    if (source.phase == .published or source.phase == .aborted) return error.SourceCapturePublicationRequired;
    if (offset >= source.ready_bytes or offset % Capture.storage.chunk_bytes != 0) return error.SourceCaptureMissing;
    const bytes: u64 = @min(Capture.storage.chunk_bytes, source.ready_bytes - offset);
    if (output.len < bytes) return error.BufferTooSmall;
    try state.capture.?.charge(bytes + Capture.publication_bytes, pages.max_height + 1, Capture.publication_bytes);
    state = try self.publishCapture(state, current, null);
    const chunk = try Capture.storage.lookup(&self.store.index, state.capture.?.root, offset, source.descriptor.evidence.body.bytes);
    const result = try Capture.storage.read(self.data_objects, try key.digest(), chunk, output);
    try check(current);
    return result;
}

pub fn captureVerify(self: *Self, verifier: *Capture.Verifier, budget: Capture.StepBudget, policy: Policy, authority: Capture.Authority) !Capture.Observation {
    try budget.validate();
    if (!verifier.held or verifier.admission != authority.admission) return error.InvalidSourceCapture;
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    _ = try self.captureGuard(scratch.allocator(), verifier.key.scope(), null, policy, authority);
    var state = try self.captureState(verifier.key);
    const source = state.capture.?;
    const current = try self.captureGuard(scratch.allocator(), verifier.key.scope(), source.descriptor.evidence, policy, authority);
    if (source.phase == .closed) return error.OwnedRecordClosed;
    if (source.phase == .sealing) {
        try authority.verify_original(authority.context, source.descriptor.evidence);
        const result = try self.finishCaptureSeal(state, current);
        verifier.done = true;
        return result;
    }
    if (source.phase != .uploading) {
        verifier.done = true;
        return Capture.Observation.from(state);
    }
    if (source.ready_bytes != source.descriptor.evidence.body.bytes or source.staged != null) return error.OwnedRecordPending;
    if (verifier.offset > source.ready_bytes or (verifier.root != null and !std.meta.eql(verifier.root, source.root))) return error.InvalidSourceCapture;
    const max_chunks = budget.pages / (pages.max_height + 1);
    var count: u64 = 0;
    var byte_count: u64 = 0;
    while (count < max_chunks and verifier.offset + byte_count < source.ready_bytes) : (count += 1) {
        const next = @min(Capture.storage.chunk_bytes, source.ready_bytes - verifier.offset - byte_count);
        if (next > budget.bytes - byte_count) break;
        byte_count += next;
    }
    if (count == 0 and source.descriptor.evidence.body.bytes != 0) return error.SourceCaptureWorkLimit;
    try state.capture.?.charge(byte_count + 2 * Capture.publication_bytes, count * (pages.max_height + 1), 2 * Capture.publication_bytes);
    state = try self.publishCapture(state, current, null);
    var hash = verifier.hash;
    var offset = verifier.offset;
    const owner = try verifier.key.digest();
    for (0..@intCast(count)) |_| {
        const chunk = try Capture.storage.lookup(&self.store.index, source.root, offset, source.descriptor.evidence.body.bytes);
        hash.update(try Capture.storage.read(self.data_objects, owner, chunk, &verifier.buffer));
        offset += chunk.content.bytes;
    }
    try check(current);
    if (offset == source.ready_bytes) {
        const observed = hash.finalResult();
        state.capture.?.observed = observed;
        if (std.mem.eql(u8, &observed, &source.descriptor.evidence.body.sha256)) {
            try authority.verify_original(authority.context, source.descriptor.evidence);
            const manifest: Capture.Manifest = .{ .definition = p.Growth.current_definition, .candidate = owner, .evidence = source.descriptor.evidence, .inventory = source.root };
            const bytes = try manifest.encode(scratch.allocator());
            const reference = try c.DirectRecord.reference(verifier.key.scope(), Capture.manifest_format, bytes);
            state.capture.?.manifest = reference.content;
            state.capture.?.phase = .sealing;
            state = try self.publishCapture(state, current, null);
            const result = try self.finishCaptureSeal(state, current);
            verifier.done = true;
            return result;
        }
        state.capture.?.phase = .failed;
        state = try self.publishCapture(state, current, null);
        verifier.done = true;
    }
    verifier.hash = hash;
    verifier.offset = offset;
    verifier.root = source.root;
    return Capture.Observation.from(state);
}

const CapturePolicy = struct {
    original: Policy,
    authority: Capture.Authority,
    evidence: p.SourceCapture.Evidence,
    destination: p.Authorization.Guard,
    fn policy(self: *@This()) Policy {
        var result = self.original;
        result.context = self;
        result.make_guard = make;
        result.registered = registered;
        return result;
    }
    fn make(raw: *anyopaque, allocator: std.mem.Allocator, request: p.Authorization.Guard, prerequisite: ?p.Authorization.Guard) !P.Guard {
        const self: *@This() = @ptrCast(@alignCast(raw));
        var required = try request.merge(self.destination);
        if (prerequisite) |value| required = try required.merge(value);
        return self.authority.make_guard(self.authority.context, allocator, required, self.evidence);
    }
    fn registered(raw: *anyopaque, kind: a.Kind, id: u64) !?p.Authorization.Object {
        const self: *@This() = @ptrCast(@alignCast(raw));
        return self.original.registered(self.original.context, kind, id);
    }
};

/// The trusted host serializes database publication/collection for this call.
/// Save the exact plan before either transaction admission or output staging.
pub fn capturePublish(self: *Self, plan: c.DirectSourcePublication, policy: Policy, authority: Capture.Authority) !Capture.Observation {
    try plan.validate();
    if (self.capture_owner != null or self.queue_transfer_owner != null) return error.TransactionOperationRequired;
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    _ = try self.captureGuard(scratch.allocator(), plan.candidate.scope(), null, policy, authority);
    var state = try self.captureState(plan.candidate);
    try plan.requireCandidate(state.capture.?);
    const current = try self.captureGuard(scratch.allocator(), plan.candidate.scope(), state.capture.?.descriptor.evidence, policy, authority);
    if (state.capture.?.publication) |accepted| {
        if (!std.meta.eql(accepted, plan)) return error.ClientTokenConflict;
        if (state.capture.?.phase != .publishing) return Capture.Observation.from(state);
    } else {
        if (state.capture.?.phase != .verified) return error.OwnedRecordPending;
        try authority.verify_original(authority.context, state.capture.?.descriptor.evidence);
        try state.capture.?.charge(2 * Capture.publication_bytes, 2 * (pages.max_height + 1), 2 * Capture.publication_bytes);
        state.capture.?.publication = plan;
        state.capture.?.phase = .publishing;
        state = try self.publishCapture(state, current, null);
    }
    const authorization = try self.logAuthorization(scratch.allocator(), .stream, state.capture.?.descriptor.target(), .append, policy);
    var checked: CapturePolicy = .{ .original = policy, .authority = authority, .evidence = state.capture.?.descriptor.evidence, .destination = authorization.requirements };
    const publication_policy = checked.policy();
    const reference = try plan.stored();
    self.capture_owner = .{ .key = try plan.key.digest(), .plan = reference };
    defer self.capture_owner = null;
    if (try self.store.clientToken(plan.key)) |receipt| {
        try plan.requireReceipt(receipt);
        try c.DirectRecord.verify(scratch.allocator(), self.data_objects, reference);
        try check(current);
        return Capture.Observation.from(state);
    }
    const manifest = try Capture.Manifest.load(scratch.allocator(), self.data_objects, plan.reference);
    if (!std.meta.eql(manifest.evidence, state.capture.?.descriptor.evidence) or !std.meta.eql(manifest.inventory, state.capture.?.root)) return error.InvalidSourcePublication;
    var declaration = try s.LogDeclaration.resolve(scratch.allocator(), self.data_objects, plan.reference.destination);
    defer declaration.deinit();
    var buffer: [c.fuze.TableRow.max_bytes]u8 = undefined;
    const payload = try plan.envelope(scratch.allocator(), manifest.evidence, &declaration, &buffer);
    const work: c.DirectTransactionLogWork.Work = .{ .append = plan.work(payload) };
    try c.DirectTransactionLogWork.stagePayload(self.data_objects, work, payload);
    try reference.requireSame(try plan.store(self.data_objects));
    const reserved = try c.OperationBinding.lookupTransaction(scratch.allocator(), self.data_objects, plan.operation);
    var targets: [1]p.Transaction.Target = undefined;
    const receipt = if (reserved) |saved| blk: {
        if (saved.reference.purpose != .source_capture or !std.meta.eql(saved.reference.purpose.source_capture, reference) or
            !std.mem.eql(u8, &saved.token, &try plan.key.digest())) return error.TransactionIdentityConflict;
        break :blk (try self.clientTokenSelected(.{ .bind = .{ .key = plan.key, .fingerprint = try plan.digest(), .budget = plan.budget, .intent = .{ .transaction = saved.reference } } }, publication_policy, true, .none)).?;
    } else try self.beginTransaction(try plan.begin(&targets), publication_policy);
    try plan.requireReceipt(receipt);
    try check(current);
    return Capture.Observation.from(state);
}

/// One bounded original transaction step. Unknown decisions retain both owners;
/// only complete common cleanup transfers or releases the private graph.
pub fn captureAdvance(self: *Self, key: c.DirectClientToken.Key, command: c.DirectTransactionControl.Command, steps: u16, policy: Policy, authority: Capture.Authority) !Capture.Observation {
    if (steps == 0 or steps > 256 or self.capture_owner != null or self.queue_transfer_owner != null) return error.InvalidTransactionWork;
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    _ = try self.captureGuard(scratch.allocator(), key.scope(), null, policy, authority);
    var state = try self.captureState(key);
    const source = state.capture.?;
    const plan = source.publication orelse return error.SourceCapturePublicationRequired;
    const current = try self.captureGuard(scratch.allocator(), key.scope(), source.descriptor.evidence, policy, authority);
    if (source.phase != .publishing) return Capture.Observation.from(state);
    if (try self.store.clientToken(plan.key) == null) {
        // Before any common transaction reservation, the serialized capture
        // owner can fence its frozen plan permanently. A saved transaction
        // binding is uncertain accepted work and must take the normal path.
        if (command == .abort and try c.OperationBinding.lookupTransaction(scratch.allocator(), self.data_objects, plan.operation) == null) {
            state.capture.?.phase = .closed;
            state.original.?.phase = .closed;
            state.pending = false;
            state.cancel = true;
            return Capture.Observation.from(try self.publishCapture(state, current, null));
        }
        return self.capturePublish(plan, policy, authority);
    }
    const authorization = try self.logAuthorization(scratch.allocator(), .stream, source.descriptor.target(), .append, policy);
    var checked: CapturePolicy = .{ .original = policy, .authority = authority, .evidence = source.descriptor.evidence, .destination = authorization.requirements };
    const publication_policy = checked.policy();
    self.capture_owner = .{ .key = try plan.key.digest(), .plan = try plan.stored() };
    defer self.capture_owner = null;
    const progress = (try self.store.clientTokenState(plan.key)).?;
    try plan.requireReceipt(progress.receipt);
    const observed = try self.inspectTransaction(plan.key, publication_policy);
    const settled = if (command == .abort or observed.attempt != null)
        try self.settleTransaction(plan.key, plan.settlement, command, steps, publication_policy)
    else blk: {
        if (progress.record == null) {
            _ = try self.acquireTransaction(plan.key, publication_policy);
            return Capture.Observation.from(state);
        }
        const head = try TransactionWorkspace.recover(scratch.allocator(), self.data_objects, progress);
        const manifest = try Capture.Manifest.load(scratch.allocator(), self.data_objects, plan.reference);
        var declaration = try s.LogDeclaration.resolve(scratch.allocator(), self.data_objects, plan.reference.destination);
        defer declaration.deinit();
        var buffer: [c.fuze.TableRow.max_bytes]u8 = undefined;
        const payload = try plan.envelope(scratch.allocator(), manifest.evidence, &declaration, &buffer);
        const work: c.DirectTransactionLogWork.Work = .{ .append = plan.work(payload) };
        if (head.last_control != 0 or head.tables != null or head.savepoints != null or head.last_statement > 1) return error.InvalidSourcePublication;
        if (head.pending) |pending_work| {
            if (pending_work != .log or pending_work.log.statement.sequence != 1 or !std.meta.eql(pending_work.log.work, work)) return error.InvalidSourcePublication;
            _ = try self.executeTransactionLog(plan.key, pending_work.log, publication_policy);
            return Capture.Observation.from(state);
        }
        if (head.last_statement == 0) {
            const request = try self.stageTransactionLog(plan.key, head.revision, 1, work, payload, publication_policy);
            _ = try self.admitTransactionLog(plan.key, request, publication_policy);
            return Capture.Observation.from(state);
        }
        var index = try s.TreeStore.init(scratch.allocator(), self.data_objects, self.options.resident_pages);
        defer index.deinit();
        const completed = try TransactionWorkspace.get(TransactionWorkspace.StatementCompletion, scratch.allocator(), &index, head.statements, 1, plan.key.scope(), TransactionWorkspace.statement_format) orelse return error.InvalidSourcePublication;
        try completed.validate();
        if (completed != .log or !std.meta.eql(completed.log.request.work, work)) return error.InvalidSourcePublication;
        break :blk try self.settleTransaction(plan.key, plan.settlement, if (completed.log.outcome == .provisional) .commit else .abort, steps, publication_policy);
    };
    if (settled.cleanup_complete) {
        const decision = settled.observation.decided;
        var receipt: ?p.StreamQueue.AppendReceipt = null;
        if (decision.outcome == .committed) {
            var view = try self.transactionLogView(authorization.definition, 0, current);
            defer view.deinit();
            const accepted = (try view.owner.stream.operation(plan.append, current)) orelse return error.InvalidSourcePublication;
            if (accepted.outcome != .append) return error.InvalidSourcePublication;
            receipt = accepted.outcome.append;
            if (decision.attempt.last_statement != 1 or decision.attempt.writes != 1) return error.InvalidSourcePublication;
        }
        state.capture.?.phase = if (decision.outcome == .committed) .published else .aborted;
        state.capture.?.outcome = .{ .decision = decision, .append = receipt };
        state.pending = false;
        state = try self.publishCapture(state, current, null);
    }
    try check(current);
    return Capture.Observation.from(state);
}

pub fn captureClose(self: *Self, control: Capture.Control, policy: Policy, authority: Capture.Authority) !Capture.Observation {
    try control.validate();
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    _ = try self.captureGuard(scratch.allocator(), control.key.scope(), null, policy, authority);
    var state = try self.captureState(control.key);
    const current = try self.captureGuard(scratch.allocator(), control.key.scope(), state.capture.?.descriptor.evidence, policy, authority);
    if (state.capture.?.phase == .publishing or state.capture.?.phase == .published) return error.SourceCapturePublicationRequired;
    if (state.capture.?.phase == .closed) return Capture.Observation.from(state);
    if (!std.meta.eql(control.expected, state.revision)) return error.ClientOperationConflict;
    state.capture.?.phase = .closed;
    state.capture.?.staged = null;
    state.original.?.phase = .closed;
    state.pending = false;
    state.cancel = true;
    state = try self.publishCapture(state, current, null);
    return Capture.Observation.from(state);
}

/// Publication is serialized with original reservation, chunk put and closure.
/// Existing allocation epochs protect private pages from earlier collector cuts.
fn publishSource(self: *Self, value: c.DirectClientToken.Progress, current: P.Guard, chunk: ?Source.storage.Chunk) !c.DirectClientToken.Progress {
    var batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(Source.index_bytes, &batch);
    defer self.store.index.end();
    var state = value;
    if (chunk) |ready| {
        const source = if (state.source) |*source| source else return error.InvalidDocumentSource;
        source.root = try self.store.tree().put(source.root, try ready.indexKey(), try ready.value());
        source.ready_bytes = try std.math.add(u64, ready.offset, ready.content.bytes);
        source.staged = null;
    }
    var next = self.store.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    state.revision = .{ .partition = self.config().partition, .next_lsn = next.next_lsn };
    try state.validate();
    try self.store.clientIndices(&next, state);
    try self.store.publish(next, .{ .client_token = state }, current);
    try check(current);
    return state;
}

pub fn documentSourceReserve(self: *Self, descriptor: Source.Descriptor, policy: Policy, authority: Source.Authority) !Source.Observation {
    try descriptor.validate();
    try authority.admission.acquire();
    defer authority.admission.release();
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const allocator = scratch.allocator();
    const current = try self.sourceGuard(allocator, descriptor.key.scope(), descriptor.target, .mutate, policy, authority);
    const binding = try descriptor.binding(allocator);
    const receipt = (try self.clientTokenSelected(.{ .bind = binding }, policy, false, .{ .source = .{ .descriptor = descriptor, .guard = current } })).?;
    if (!std.meta.eql(receipt.binding, binding)) return error.ClientTokenConflict;
    var state = (try self.store.clientTokenState(descriptor.key)).?;
    const source = state.source orelse return error.DocumentSourceOperationRequired;
    if (!std.meta.eql(source.descriptor, descriptor)) return error.ClientTokenConflict;
    try check(current);
    if (source.phase == .closed) return Source.Observation.from(state);
    const reference = receipt.binding.intent.external.record;
    if (state.original.?.phase == .reserved) {
        const bytes = try descriptor.encode(allocator);
        const fence = try current.acquire(current.context);
        _ = fence;
        defer current.release(current.context);
        try reference.requireSame(try c.DirectRecord.store(self.data_objects, reference.scope, reference.format, bytes));
    } else {
        const bytes = try c.DirectRecord.load(allocator, self.data_objects, reference);
        allocator.free(bytes);
        try check(current);
        return Source.Observation.from(state);
    }
    state.original.?.phase = .ready;
    state = try self.publishSource(state, current, null);
    return Source.Observation.from(state);
}

fn sourceState(self: *Self, key: c.DirectClientToken.Key) !c.DirectClientToken.Progress {
    const state = (try self.store.clientTokenState(key)) orelse return error.ClientOperationMissing;
    if (state.source == null) return error.DocumentSourceOperationRequired;
    return state;
}

pub fn documentSourceInspect(self: *Self, lookup: Source.Lookup, policy: Policy, authority: Source.Authority) !?Source.Observation {
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const current = try self.sourceGuard(scratch.allocator(), lookup.scope(), null, .inspect, policy, authority);
    const state = (switch (lookup) {
        .key => |key| try self.store.clientTokenState(key),
        .operation => |value| blk: {
            if (value.id < 2) return error.InvalidClientToken;
            break :blk try self.store.clientOperation(value.scope, value.id);
        },
    }) orelse {
        try check(current);
        return null;
    };
    const source = state.source orelse return error.DocumentSourceOperationRequired;
    const target = try self.sourceGuard(scratch.allocator(), lookup.scope(), source.descriptor.target, .inspect, policy, authority);
    const result = try Source.Observation.from(state);
    try check(target);
    try check(current);
    return result;
}

pub fn documentSourceUpload(self: *Self, request: Source.Upload, policy: Policy, authority: Source.Authority) !Source.Observation {
    try request.control.validate();
    try authority.admission.acquire();
    defer authority.admission.release();
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    _ = try self.sourceGuard(scratch.allocator(), request.control.key.scope(), null, .mutate, policy, authority);
    var state = try self.sourceState(request.control.key);
    const current = try self.sourceGuard(scratch.allocator(), request.control.key.scope(), state.source.?.descriptor.target, .mutate, policy, authority);
    if (state.source.?.phase == .closed) return error.OwnedRecordClosed;
    if (state.original.?.phase != .ready) return error.OwnedRecordPending;
    const chunk = request.chunk;
    try chunk.validate(state.source.?.descriptor.source.bytes);
    if (request.bytes.len != chunk.content.bytes) return error.InvalidDocumentSourceChunk;
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(request.bytes, &digest, .{});
    if (!std.mem.eql(u8, &digest, &chunk.content.sha256)) return error.InvalidDocumentSourceChunk;
    const owner = try request.control.key.digest();
    if (chunk.offset < state.source.?.ready_bytes) {
        try state.source.?.charge(chunk.content.bytes + Source.publication_bytes, pages.max_height + 1, Source.publication_bytes);
        state = try self.publishSource(state, current, null);
        const ready = try Source.storage.lookup(&self.store.index, state.source.?.root, chunk.offset, state.source.?.descriptor.source.bytes);
        if (!std.meta.eql(ready, chunk)) return error.ClientOperationConflict;
        var buffer: [Source.storage.chunk_bytes]u8 = undefined;
        _ = try Source.storage.read(self.data_objects, owner, chunk, &buffer);
        try check(current);
        return Source.Observation.from(state);
    }
    if (state.source.?.phase != .uploading or chunk.offset != state.source.?.ready_bytes) return error.InvalidDocumentSourceChunk;
    if (state.source.?.staged) |pending_chunk| {
        if (!std.meta.eql(pending_chunk, chunk)) return error.ClientOperationConflict;
        // Retrying an interrupted physical write spends work again, while the
        // original reservation continues to cover the chunk and readiness.
        try state.source.?.charge(chunk.content.bytes + Source.publication_bytes, pages.max_height + 1, Source.publication_bytes);
        state = try self.publishSource(state, current, null);
    } else {
        if (!std.meta.eql(request.control.expected, state.revision)) return error.ClientOperationConflict;
        try state.source.?.charge(chunk.content.bytes + 2 * Source.publication_bytes, 2 * (pages.max_height + 1), chunk.content.bytes + 2 * Source.publication_bytes);
        state.source.?.staged = chunk;
        state = try self.publishSource(state, current, null);
    }
    {
        _ = try current.acquire(current.context);
        defer current.release(current.context);
        try Source.storage.put(self.data_objects, owner, chunk, request.bytes);
    }
    state = try self.publishSource(state, current, chunk);
    return Source.Observation.from(state);
}

/// Complete chunks are copied into caller-owned memory. On error no buffered
/// bytes may escape the current-authority disclosure check.
pub fn documentSourceRead(self: *Self, key: c.DirectClientToken.Key, offset: u64, output: []u8, policy: Policy, authority: Source.Authority) ![]const u8 {
    var reader = try DocumentSourceReader.init(self, key, policy, authority);
    defer reader.deinit();
    return reader.read(offset, output);
}

pub const DocumentSourceReader = struct {
    catalog: *Self,
    key: c.DirectClientToken.Key,
    policy: Policy,
    authority: Source.Authority,

    pub fn init(catalog: *Self, key: c.DirectClientToken.Key, policy: Policy, authority: Source.Authority) !DocumentSourceReader {
        try authority.admission.acquire();
        return .{ .catalog = catalog, .key = key, .policy = policy, .authority = authority };
    }
    pub fn deinit(reader: *DocumentSourceReader) void {
        reader.authority.admission.release();
    }
    /// A crash may leave private immutable pages behind. Charge the complete
    /// construction attempt before creating any pages, including on retry.
    pub fn reserveBuild(reader: *DocumentSourceReader, bytes: u64) !void {
        const self = reader.catalog;
        var scratch: std.heap.ArenaAllocator = .init(self.allocator);
        defer scratch.deinit();
        _ = try self.sourceGuard(scratch.allocator(), reader.key.scope(), null, .mutate, reader.policy, reader.authority);
        var state = try self.sourceState(reader.key);
        const source = &state.source.?;
        const current = try self.sourceGuard(scratch.allocator(), reader.key.scope(), source.descriptor.target, .mutate, reader.policy, reader.authority);
        if (source.phase != .verified) return error.IncompleteDocumentFrame;
        try source.charge(try std.math.add(u64, bytes, Source.publication_bytes), 0, Source.publication_bytes);
        _ = try self.publishSource(state, current, null);
    }
    pub fn read(reader: *DocumentSourceReader, offset: u64, output: []u8) ![]const u8 {
        return reader.catalog.readSourceWindow(reader.key, offset, output, reader.policy, reader.authority);
    }
};

fn readSourceWindow(self: *Self, key: c.DirectClientToken.Key, offset: u64, output: []u8, policy: Policy, authority: Source.Authority) ![]const u8 {
    errdefer @memset(output, 0);
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    _ = try self.sourceGuard(scratch.allocator(), key.scope(), null, .read, policy, authority);
    var state = try self.sourceState(key);
    const source = state.source.?;
    const current = try self.sourceGuard(scratch.allocator(), key.scope(), source.descriptor.target, .read, policy, authority);
    if (source.phase == .closed) return error.OwnedRecordClosed;
    if (offset >= source.ready_bytes or offset % Source.storage.chunk_bytes != 0) return error.DocumentSourceMissing;
    const bytes: u64 = @min(Source.storage.chunk_bytes, source.ready_bytes - offset);
    if (output.len < bytes) return error.BufferTooSmall;
    try state.source.?.charge(bytes + Source.publication_bytes, pages.max_height + 1, Source.publication_bytes);
    state = try self.publishSource(state, current, null);
    const chunk = try Source.storage.lookup(&self.store.index, state.source.?.root, offset, source.descriptor.source.bytes);
    const result = try Source.storage.read(self.data_objects, try key.digest(), chunk, output);
    try check(current);
    return result;
}

/// Reconcile a repeated verification request before charging another step.
/// The hash itself remains exclusively in the storage owner's admitted verifier.
pub fn documentSourceVerificationBasis(self: *Self, control: Source.Control, policy: Policy, authority: Source.Authority) !Source.Observation {
    try control.validate();
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    _ = try self.sourceGuard(scratch.allocator(), control.key.scope(), null, .mutate, policy, authority);
    const state = try self.sourceState(control.key);
    const source = state.source.?;
    const current = try self.sourceGuard(scratch.allocator(), control.key.scope(), source.descriptor.target, .mutate, policy, authority);
    if (source.phase == .closed) return error.OwnedRecordClosed;
    if (source.phase == .uploading and (source.ready_bytes != source.descriptor.source.bytes or source.staged != null)) return error.OwnedRecordPending;
    try check(current);
    return Source.Observation.from(state);
}

pub fn documentSourceVerify(self: *Self, verifier: *Source.Verifier, budget: Source.StepBudget, policy: Policy, authority: Source.Authority) !Source.Observation {
    try budget.validate();
    if (!verifier.held or verifier.admission != authority.admission) return error.InvalidDocumentSource;
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    _ = try self.sourceGuard(scratch.allocator(), verifier.key.scope(), null, .mutate, policy, authority);
    var state = try self.sourceState(verifier.key);
    const source = state.source.?;
    const current = try self.sourceGuard(scratch.allocator(), verifier.key.scope(), source.descriptor.target, .mutate, policy, authority);
    if (source.phase == .closed) return error.OwnedRecordClosed;
    if (source.phase != .uploading) {
        verifier.done = true;
        return Source.Observation.from(state);
    }
    if (source.ready_bytes != source.descriptor.source.bytes or source.staged != null) return error.OwnedRecordPending;
    if (verifier.offset > source.ready_bytes or (verifier.root != null and !std.meta.eql(verifier.root, source.root))) return error.InvalidDocumentSource;
    const max_chunks = budget.pages / (pages.max_height + 1);
    var count: u64 = 0;
    var byte_count: u64 = 0;
    while (count < max_chunks and verifier.offset + byte_count < source.ready_bytes) : (count += 1) {
        const next = @min(Source.storage.chunk_bytes, source.ready_bytes - verifier.offset - byte_count);
        if (next > budget.bytes - byte_count) break;
        byte_count += next;
    }
    if (count == 0) return error.DocumentSourceWorkLimit;
    try state.source.?.charge(byte_count + 2 * Source.publication_bytes, count * (pages.max_height + 1), 2 * Source.publication_bytes);
    state = try self.publishSource(state, current, null);
    var hash = verifier.hash;
    var offset = verifier.offset;
    const owner = try verifier.key.digest();
    for (0..@intCast(count)) |_| {
        const chunk = try Source.storage.lookup(&self.store.index, source.root, offset, source.descriptor.source.bytes);
        hash.update(try Source.storage.read(self.data_objects, owner, chunk, &verifier.buffer));
        offset += chunk.content.bytes;
    }
    try check(current);
    if (offset == source.ready_bytes) {
        const observed = hash.finalResult();
        state.source.?.observed = observed;
        state.source.?.phase = if (std.mem.eql(u8, &observed, &source.descriptor.source.sha256)) .verified else .failed;
        state = try self.publishSource(state, current, null);
        verifier.done = true;
    }
    verifier.hash = hash;
    verifier.offset = offset;
    verifier.root = source.root;
    return Source.Observation.from(state);
}

pub fn documentSourceClose(self: *Self, control: Source.Control, policy: Policy, authority: Source.Authority) !Source.Observation {
    try control.validate();
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    _ = try self.sourceGuard(scratch.allocator(), control.key.scope(), null, .mutate, policy, authority);
    var state = try self.sourceState(control.key);
    const current = try self.sourceGuard(scratch.allocator(), control.key.scope(), state.source.?.descriptor.target, .mutate, policy, authority);
    if (state.source.?.phase == .closed) return Source.Observation.from(state);
    if (!std.meta.eql(control.expected, state.revision)) return error.ClientOperationConflict;
    state.source.?.phase = .closed;
    state.source.?.staged = null;
    state.original.?.phase = .closed;
    state.pending = false;
    state.cancel = true;
    state = try self.publishSource(state, current, null);
    return Source.Observation.from(state);
}

pub fn captureList(self: *Self, selection: Capture.Selection, cursor: ?Capture.Cursor, policy: Policy, authority: Capture.Authority) !Capture.Page {
    try selection.validate();
    if (cursor) |value| if (!std.meta.eql(selection, value.selection) or value.after < 2) return error.InvalidSourceCaptureCursor;
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const current = try self.captureGuard(scratch.allocator(), selection.scope, null, policy, authority);
    var result: Capture.Page = .{};
    var after = if (cursor) |value| @as(?u64, value.after) else null;
    var count: usize = 0;
    var guards: [8]?P.Guard = @splat(null);
    while (result.examined < 32) {
        const page = try self.store.clientPage(.{ .scope = selection.scope, .after = after, .pending = selection.pending });
        for (page.entries, 0..) |slot, i| {
            const state = slot orelse break;
            result.examined += 1;
            after = state.id();
            if (state.capture) |source| {
                {
                    guards[count] = try self.captureGuard(scratch.allocator(), selection.scope, source.descriptor.evidence, policy, authority);
                    result.entries[count] = try Capture.Observation.from(state);
                    count += 1;
                }
            }
            if (count == result.entries.len or result.examined == 32) {
                if ((i + 1 < page.entries.len and page.entries[i + 1] != null) or page.next != null)
                    result.next = .{ .selection = selection, .after = after.? };
                break;
            }
        }
        if (count == result.entries.len or result.examined == 32 or page.next == null) break;
        after = page.next;
    }
    for (guards) |guard_value| if (guard_value) |value| try check(value);
    try check(current);
    return result;
}

pub fn documentSourceList(self: *Self, selection: Source.Selection, cursor: ?Source.Cursor, policy: Policy, authority: Source.Authority) !Source.Page {
    try selection.validate();
    if (cursor) |value| if (!std.meta.eql(selection, value.selection) or value.after < 2) return error.InvalidDocumentSourceCursor;
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const current = try self.sourceGuard(scratch.allocator(), selection.scope, selection.target, .inspect, policy, authority);
    var result: Source.Page = .{};
    var after = if (cursor) |value| @as(?u64, value.after) else null;
    var count: usize = 0;
    var guards: [8]?P.Guard = @splat(null);
    while (result.examined < 32) {
        const page = try self.store.clientPage(.{ .scope = selection.scope, .after = after, .pending = selection.pending });
        for (page.entries, 0..) |slot, i| {
            const state = slot orelse break;
            result.examined += 1;
            after = state.id();
            if (state.source) |source| {
                if (selection.target == null or std.meta.eql(selection.target.?, source.descriptor.target)) {
                    guards[count] = try self.sourceGuard(scratch.allocator(), selection.scope, source.descriptor.target, .inspect, policy, authority);
                    result.entries[count] = try Source.Entry.from(state);
                    count += 1;
                }
            }
            if (count == result.entries.len or result.examined == 32) {
                if ((i + 1 < page.entries.len and page.entries[i + 1] != null) or page.next != null)
                    result.next = .{ .selection = selection, .after = after.? };
                break;
            }
        }
        if (count == result.entries.len or result.examined == 32 or page.next == null) break;
        after = page.next;
    }
    for (guards) |guard_value| if (guard_value) |value| try check(value);
    try check(current);
    return result;
}

fn requireClientTerminal(self: *Self, reference: c.DirectIntent.Reference, policy: Policy, workloads: ?c.DirectWorkloadIntent.Reader) anyerror!void {
    switch (reference) {
        .history => return error.HistoricalOperationRequired,
        .branch => return error.BranchOperationRequired,
        .transaction => return error.ClientOperationPending,
        .transaction_call => return error.TransactionOperationRequired,
        // External owners interpret their own progress. No external completion
        // or authorization is inferred from removing a recovery index entry.
        .external => {},
        .table => |value| switch (value.binding.action) {
            .create, .alter, .rename, .drop => switch (try self.status(value.binding, policy)) {
                .not_observed, .admitted, .finalizing => return error.ClientOperationPending,
                else => {},
            },
            .insert, .update, .delete, .truncate => switch (try self.rowStatus(value.binding, policy)) {
                .not_observed, .admitted => return error.ClientOperationPending,
                else => {},
            },
        },
        .name_assertion, .kv_name_assertion, .document_name_assertion => |value| if (try self.assertName(value, .inspect, policy) == .not_observed) return error.ClientOperationPending,
        .document_rows => |value| {
            var scratch = std.heap.ArenaAllocator.init(self.allocator);
            defer scratch.deinit();
            const target = value.request.basis.source.target;
            const current = try self.documentAuthorization(scratch.allocator(), target, .merge, policy);
            var owner = try self.transactionDocumentView(current.definition, target.partition, current.guard);
            defer owner.deinit();
            const outcome = try owner.originalOutcome(value.request.operation, current.guard) orelse return error.ClientOperationPending;
            try (c.DirectDocumentData.Work{ .rows = value.request }).requireOutcome(outcome);
        },
        .document => |value| switch (try self.documentTreeOperation(value.binding, .inspect, policy)) {
            .not_observed => return error.ClientOperationPending,
            .operation => |operation| if (operation.pending()) return error.ClientOperationPending,
        },
        .kv => |value| if (value.kind == .ddl) switch (try self.status(value.binding, policy)) {
            .not_observed, .admitted, .finalizing => return error.ClientOperationPending,
            else => {},
        },
        .log => |value| switch (try self.logOperation(value.binding, .inspect, policy)) {
            .not_observed => return error.ClientOperationPending,
            .operation => |operation| if (operation.pending()) return error.ClientOperationPending,
        },
        .workload => |value| {
            const reader = workloads orelse return error.WorkloadServiceUnavailable;
            try reader.requireTerminal(self.allocator, self, policy, value);
        },
        .namespace_change => |value| switch (try self.namespaceOperation(value.binding, .inspect, policy)) {
            .not_observed => return error.ClientOperationPending,
            .operation => |operation| if (operation.phase == .admitted) return error.ClientOperationPending,
        },
    }
}

const CutFence = struct {
    underlying: P.Guard,
    epoch: *?P.Guard.Fence,

    fn guard(self: *CutFence) P.Guard {
        return .{ .context = self, .acquire = acquire, .release = release };
    }
    fn acquire(context: *anyopaque) !P.Guard.Fence {
        const self: *CutFence = @ptrCast(@alignCast(context));
        const fence = try self.underlying.acquire(self.underlying.context);
        errdefer self.underlying.release(self.underlying.context);
        if (self.epoch.*) |accepted_fence| {
            if (!std.meta.eql(accepted_fence, fence)) return error.TransactionAuthorityChanged;
        } else self.epoch.* = fence;
        return fence;
    }
    fn release(context: *anyopaque) void {
        const self: *CutFence = @ptrCast(@alignCast(context));
        self.underlying.release(self.underlying.context);
    }
};

fn transactionTableGuard(root: P.Root) p.Transaction.StateGuard {
    return .{ .source = .{ .interpretation = root.interpretation, .accepted = .{ .partition = root.partition, .next_lsn = root.next_lsn } }, .changed_lsn = root.changed_lsn };
}

fn transactionWriteAccess(action: @FieldType(d.Binding, "action")) !a.Access {
    return switch (action) {
        .insert => .insert,
        .update => .update,
        .delete, .truncate => .delete,
        else => error.InvalidTransactionWorkspace,
    };
}

fn transactionStateGuard(self: *Self, allocator: std.mem.Allocator, view: *const View, access: a.Access, prerequisite: ?p.Authorization.Guard, policy: Policy) !P.Guard {
    const namespace = try self.authorizationSchema(view.properties.namespace);
    const target = view.properties.target(view.table.root.interpretation.object.object);
    const required = if (view.table.root.kind == .kv)
        try self.kvRequirements(policy, namespace, target, switch (access) {
            .read => .read,
            .insert => .write,
            else => return error.InvalidKVOperation,
        })
    else
        try self.requirements(policy, namespace, target, access);
    return policy.make_guard(policy.context, allocator, required, prerequisite);
}

fn transactionSnapshotAccess(self: *Self, allocator: std.mem.Allocator, object: d.Object, owner: d.Operation, policy: Policy) !SnapshotAccess {
    try owner.validate();
    if (!std.meta.eql(owner.scope, object.scope) or owner.principal != policy.subject.principal()) return error.CatalogDenied;
    var view = try self.transactionView(object);
    errdefer view.deinit();
    const current = try self.transactionStateGuard(allocator, &view, .read, null, policy);
    try check(current);
    if (view.table.root.next_lsn == 0) return error.CatalogRegistrationRequired;
    return .{ .view = view, .current = current };
}

/// The host must exclude all catalog/Table publication throughout this call,
/// including transaction decisions. Individual policy guards need not nest:
/// their epochs must agree with the guard held through the final catalog append.
/// A crash can leave original pins but cannot publish a partial common cut.
pub fn acquireTransaction(self: *Self, key: c.DirectClientToken.Key, original_policy: Policy) !c.DirectTransaction.Acquired {
    var checked: TransactionPolicy = .{ .original = original_policy };
    const policy = checked.policy();
    try self.requireInitialized();
    try key.validate();
    if (!key.connection.matches(self.config()) or key.connection.principal != policy.subject.principal()) return error.CatalogDenied;
    const state = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    if (state.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    try self.requireTransactionMutation(state.receipt);
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(state.receipt.binding.intent.transaction.begin.limits.resident_bytes) };
    const parent = self.allocator;
    const retained = self.options.table_owner;
    // Transaction Table owners belong to this temporary budget. Borrowing a
    // resident owner would bypass it; retaining a new one would outlive it.
    self.options.table_owner = null;
    self.allocator = memory.allocator();
    defer {
        self.allocator = parent;
        self.options.table_owner = retained;
        std.debug.assert(memory.used == 0);
    }
    return self.acquireTransactionBounded(state, original_policy, checked.epoch) catch |err| {
        return if (err == error.OutOfMemory and memory.exhausted) error.TransactionMemoryLimit else err;
    };
}

fn acquireTransactionBounded(self: *Self, admitted: c.DirectClientToken.Progress, policy: Policy, lookup_epoch: ?P.Guard.Fence) !c.DirectTransaction.Acquired {
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    var epoch = lookup_epoch;
    var state = admitted;
    const begin = state.receipt.binding.intent.transaction.begin;
    var selected = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .participants, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
    defer selected.deinit();
    try selected.restore(begin.objects);
    var sources = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .sources, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
    defer sources.deinit();
    const previous = if (state.record != null) try c.DirectTransaction.Acquired.load(self.allocator, self.data_objects, state) else null;
    if (previous) |acquired| try sources.restore(acquired.cut.sources);
    var catalog_basis = try c.DirectHistoryDirectory.init(self.allocator, self.data_objects, begin.identity.begin, self.config().branch, .retained, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
    defer catalog_basis.deinit();
    if (previous) |acquired| if (acquired.catalog) |catalog| try catalog_basis.restore(catalog);
    var count: u64 = 0;
    var after: ?s.TransactionDirectory.Cursor = null;
    while (true) {
        const page = try selected.page(after);
        for (page.entries) |slot| if (slot) |entry_value| {
            _ = scratch.reset(.retain_capacity);
            const participant = entry_value.participant;
            if (participant != .state) {
                switch (participant) {
                    .log => try self.acquireTransactionLog(&sources, begin, participant, previous != null, policy, &epoch, scratch.allocator()),
                    .document => try self.acquireTransactionDocument(&sources, begin, participant, previous != null, policy, &epoch, scratch.allocator()),
                    .state => unreachable,
                }
                count = try std.math.add(u64, count, 1);
                if (count > begin.objects.count) return error.InvalidTransactionDirectory;
                continue;
            }
            try participant.requireLocalState(begin);
            if (participant.state.access != .read) return error.InvalidTransactionBegin;
            const expected = participant.state.guard.source;
            var access = try self.transactionSnapshotAccess(scratch.allocator(), expected.interpretation.object, begin.identity.begin, policy);
            defer access.view.deinit();
            if (!std.meta.eql(entry_value.target(), s.TableTransaction.target(access.view.table.root))) return error.TransactionIdentityConflict;
            var checked: CutFence = .{ .underlying = access.current, .epoch = &epoch };
            const guard_value = checked.guard();
            const pin_state = try access.view.table.pinState(begin.identity.begin, guard_value);
            const pin = if (pin_state.handle) |retained| blk: {
                if (pin_state.released) return error.TableSnapshotReleased;
                break :blk retained;
            } else blk: {
                if (previous != null) return error.TableSnapshotNotPinned;
                if (access.view.table.root.retired or !std.meta.eql(expected.interpretation, access.view.table.root.interpretation) or expected.accepted.partition != access.view.table.root.partition) return error.TransactionConflict;
                access.view.table.lose_reply = self.lose_table_reply;
                break :blk try access.view.table.pin(begin.identity.begin, pin_state.position, guard_value);
            };
            var frozen = try access.view.table.inspectSnapshot(self.allocator, pin, guard_value);
            defer frozen.deinit();
            const basis = transactionTableGuard(frozen.root);
            if (!std.meta.eql(expected.interpretation, basis.source.interpretation) or expected.accepted.partition != basis.source.accepted.partition) return error.TransactionConflict;
            if (previous == null) {
                // Pins recovered after a lost acquisition reply are not moved
                // forward. All old logical/definition bases must still agree.
                if (access.view.table.root.retired) return error.TransactionConflict;
                try basis.requireUnchanged(transactionTableGuard(access.view.table.root));
                try sources.put(.{ .source = .{ .guard = .{ .state = .{ .kind = participant.state.kind, .basis = basis } }, .pin = pin } });
                if (frozen.root.kind == .table) {
                    const namespace = try self.schema(access.view.properties.namespace);
                    try catalog_basis.put(.{ .namespace = namespace, .properties = access.view.properties, .declaration = frozen.root.declared(), .source = .{ .interpretation = basis.source.interpretation, .manifest = null, .checkpoint_lsn = 0, .accepted = basis.source.accepted }, .catalog = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn }, .pin = pin });
                }
            } else {
                const source = (try sources.get(entry_value.target()) orelse return error.IncompleteTransactionCut).source;
                if (!std.meta.eql((try source.guard.requirePagedState()), basis) or !std.meta.eql(source.pin, pin)) return error.InvalidTransactionCut;
            }
            count = try std.math.add(u64, count, 1);
            if (count > begin.objects.count) return error.InvalidTransactionDirectory;
        };
        after = page.next orelse break;
    }
    if (count != begin.objects.count or sources.root.count != count) return error.IncompleteTransactionCut;
    _ = scratch.reset(.retain_capacity);
    var publication: CutFence = .{ .underlying = try self.guard(scratch.allocator(), policy, null, null, .database), .epoch = &epoch };
    if (previous) |acquired| {
        try check(publication.guard());
        return acquired;
    }
    if (!state.pending or state.cancel) return error.InvalidTransactionCut;
    var index_batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &index_batch);
    defer self.store.index.end();
    var next = self.store.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    state.revision = .{ .partition = self.config().partition, .next_lsn = next.next_lsn };
    const acquired: c.DirectTransaction.Acquired = .{ .definition = p.Growth.current_definition, .cut = .{ .begin = begin, .sources = try sources.seal(), .acquired = state.revision }, .coordination = state.receipt.coordination.?, .catalog = if (catalog_basis.root.count == 0) null else try catalog_basis.seal() };
    state.record = try acquired.stage(self.data_objects, state.receipt);
    try state.validate();
    try self.store.clientIndices(&next, state);
    try self.store.publish(next, .{ .client_token = state }, publication.guard());
    try check(publication.guard());
    return acquired;
}

fn transactionLogAdmission(self: *Self, scratch: std.mem.Allocator, kind: p.StreamQueueDeclaration.Kind, target: p.StreamQueue.Partition, mode: p.Transaction.Mode, policy: Policy) !LogAuthorization {
    if (self.capture_owner != null) return self.logAuthorization(scratch, kind, target, .append, policy);
    if (mode == .read_only) return self.logAuthorization(scratch, kind, target, .read, policy);
    for ([_]c.LogAuthority.Access{ .read, .append }) |candidate_access| {
        const authorized = self.logAuthorization(scratch, kind, target, candidate_access, policy) catch |err| switch (err) {
            error.CatalogDenied, error.AccessDenied, error.Forbidden => continue,
            else => return err,
        };
        return authorized;
    }
    return self.logAuthorization(scratch, kind, target, .settle, policy);
}

fn transactionDocumentDefinition(self: *Self, object: d.Object) !DocumentTree.Definition {
    if (!std.meta.eql(object.scope, self.config().scope) or object.branch != self.config().branch) return error.CatalogDenied;
    const known = try self.partitionRecord(DocumentTree, object.object) orelse return error.DocumentDeclarationConflict;
    if (known.phase != .complete) return error.DocumentDeclarationConflict;
    return known.resulting.?;
}

fn transactionDocumentView(self: *Self, definition: DocumentTree.Definition, ordinal: u32, guard_value: P.Guard) !s.DocumentPartition {
    const secret = self.document_secret orelse return error.InvalidDocumentReadSecret;
    var owner = try s.DocumentPartition.open(self.allocator, self.data_log, self.data_objects, try definition.genesis(ordinal), guard_value, .{
        .read_secret = secret.*,
        .resident_pages = self.options.resident_pages,
        .index_work_bytes = self.options.index_work_bytes,
    });
    errdefer owner.deinit();
    while (!owner.ready) _ = try owner.recoverStep(guard_value, 64);
    if (owner.root.transaction != null) {
        if (!std.meta.eql(owner.root.declared, definition.stored)) return error.TransactionPrepared;
    } else try owner.adoptDeclaration(definition.stored, guard_value);
    return owner;
}

fn acquireTransactionDocument(self: *Self, sources: *s.TransactionDirectory, begin: p.Transaction.Begin, participant: p.Transaction.Participant, acquired: bool, policy: Policy, epoch: *?P.Guard.Fence, scratch: std.mem.Allocator) !void {
    try participant.validate(begin.identity);
    if (participant.document.actions != null) return error.InvalidTransactionBegin;
    const expected = participant.document.guard.source;
    const authorized = try self.documentAuthorization(scratch, expected.target, .read, policy);
    var checked: CutFence = .{ .underlying = authorized.guard, .epoch = epoch };
    const current = checked.guard();
    var view = try self.transactionDocumentView(authorized.definition, expected.target.partition, current);
    defer view.deinit();
    const prior = try view.transactionPinState(begin.identity.begin, current);
    const pin = if (prior.handle) |handle| blk: {
        if (prior.released) return error.DocumentTransactionSourceReleased;
        break :blk handle;
    } else blk: {
        if (acquired) return error.DocumentTransactionSourceMissing;
        const live = try view.transactionGuard(current);
        if (!std.meta.eql(live.source.target, expected.target) or live.source.observed.partition != expected.observed.partition) return error.TransactionConflict;
        break :blk try view.pinTransaction(begin.identity, live.source.observed, current);
    };
    const frozen = try view.inspectTransactionPin(pin, current);
    if (!std.meta.eql(frozen.identity, begin.identity) or !std.meta.eql(frozen.guard.source.target, expected.target) or frozen.guard.source.observed.partition != expected.observed.partition) return error.TransactionConflict;
    if (!acquired) {
        if (view.root.declared.retired) return error.TransactionConflict;
        try frozen.guard.requireUnchanged(try view.transactionGuard(current));
        try sources.put(.{ .source = .{ .guard = .{ .document = frozen.guard }, .pin = pin } });
    } else {
        const source = (try sources.get(participant.guard().target()) orelse return error.IncompleteTransactionCut).source;
        if (source.guard != .document or !std.meta.eql(source.guard.document, frozen.guard) or !std.meta.eql(source.pin, pin)) return error.InvalidTransactionCut;
    }
}

fn acquireTransactionLog(self: *Self, sources: *s.TransactionDirectory, begin: p.Transaction.Begin, participant: p.Transaction.Participant, acquired: bool, policy: Policy, epoch: *?P.Guard.Fence, scratch: std.mem.Allocator) !void {
    try participant.validate(begin.identity);
    if (participant.log.actions != null) return error.InvalidTransactionBegin;
    const expected = participant.log.guard;
    const authorized = try self.transactionLogAdmission(scratch, switch (expected.kind) {
        .stream => .stream,
        .queue => .queue,
    }, expected.source.target, begin.mode, policy);
    var checked: CutFence = .{ .underlying = authorized.guard, .epoch = epoch };
    const guard_value = checked.guard();
    var view = try self.transactionLogView(authorized.definition, expected.source.target.partition, guard_value);
    defer view.deinit();
    const current = view.root();
    const pin_state = try view.pinState(begin.identity.begin, guard_value);
    const pin = if (pin_state.handle) |retained| blk: {
        if (pin_state.released) return error.LogTransactionSourceReleased;
        break :blk retained;
    } else blk: {
        if (acquired) return error.LogTransactionSourceNotPinned;
        if (!std.meta.eql(expected.source.target, (try view.basis()).source.target) or expected.source.accepted.partition != current.initialization.partition) return error.TransactionConflict;
        break :blk try view.pin(begin.identity, pin_state.position, guard_value);
    };
    const frozen = try view.inspect(pin, guard_value);
    const basis = try frozen.guard();
    if (!std.meta.eql(frozen.identity, begin.identity) or expected.kind != basis.kind or !std.meta.eql(expected.source.target, basis.source.target) or expected.source.accepted.partition != basis.source.accepted.partition) return error.TransactionConflict;
    if (!acquired) {
        // A partial acquisition retries its original pins only while all logical
        // frontiers still agree. A published cut may outlive later changes.
        try basis.requireUnchanged(try view.basis());
        try sources.put(.{ .source = .{ .guard = .{ .log = basis }, .pin = pin } });
    } else {
        const source = (try sources.get(participant.guard().target()) orelse return error.IncompleteTransactionCut).source;
        if (source.guard != .log or !std.meta.eql(source.guard.log, basis) or !std.meta.eql(source.pin, pin)) return error.InvalidTransactionCut;
    }
}

fn executionGuard(allocator: std.mem.Allocator, policy: Policy, underlying: P.Guard, condition: ?p.Transaction.Execution, recovery: bool) !P.Guard {
    const value = condition orelse return underlying;
    const native = policy.execution orelse return error.UnsupportedTransactionExecution;
    const Held = struct {
        underlying: P.Guard,
        native: @TypeOf(native),
        condition: p.Transaction.Execution,
        recovery: bool,
        fn acquire(raw: *anyopaque) !P.Guard.Fence {
            const self: *@This() = @ptrCast(@alignCast(raw));
            const fence = try self.underlying.acquire(self.underlying.context);
            errdefer self.underlying.release(self.underlying.context);
            try self.native.verify(self.native.context, self.condition, self.recovery);
            return fence;
        }
        fn release(raw: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.underlying.release(self.underlying.context);
        }
    };
    const held = try allocator.create(Held);
    held.* = .{ .underlying = underlying, .native = native, .condition = value, .recovery = recovery };
    return .{ .context = held, .acquire = Held.acquire, .release = Held.release };
}

const TransactionPolicy = struct {
    original: Policy,
    condition: ?p.Transaction.Execution = null,
    recovery: bool = false,
    epoch: ?P.Guard.Fence = null,
    fn policy(self: *@This()) Policy {
        return .{ .context = self, .subject = self.original.subject, .make_guard = make, .registered = registered, .native_resource = self.original.native_resource, .execution = self.original.execution };
    }
    fn make(raw: *anyopaque, allocator: std.mem.Allocator, request: p.Authorization.Guard, prerequisite: ?p.Authorization.Guard) !P.Guard {
        const self: *@This() = @ptrCast(@alignCast(raw));
        const fence = try allocator.create(CutFence);
        fence.* = .{ .underlying = try executionGuard(allocator, self.original, try self.original.make_guard(self.original.context, allocator, request, prerequisite), self.condition, self.recovery), .epoch = &self.epoch };
        return fence.guard();
    }
    fn registered(raw: *anyopaque, kind: a.Kind, id: u64) !?p.Authorization.Object {
        const self: *@This() = @ptrCast(@alignCast(raw));
        return self.original.registered(self.original.context, kind, id);
    }
};

/// Server-owned discovery freezes either exact selected IDs or the complete
/// currently SELECT-authorized catalog Table set. The host excludes all database
/// publication until admission completes; current-policy epochs must agree.
pub fn beginTransaction(self: *Self, request: c.DirectTransactionRequest.Begin, original_policy: Policy) !c.DirectClientToken.Receipt {
    var checked: TransactionPolicy = .{ .original = original_policy };
    const policy = checked.policy();
    try request.validate();
    if (try self.clientToken(.{ .lookup = request.key }, policy)) |receipt| {
        try self.requireTransactionMutation(receipt);
        if (receipt.binding.intent != .transaction or !std.mem.eql(u8, &receipt.binding.fingerprint, &request.fingerprint)) return error.ClientTokenConflict;
        if (!std.meta.eql(receipt.binding.intent.transaction.begin.deadline, request.deadline) or
            !std.meta.eql(receipt.binding.intent.transaction.begin.execution, request.execution)) return error.ClientTokenConflict;
        return receipt;
    }
    try c.DirectTransaction.requireLimits(request.limits, self.options.transaction_limits);
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(request.limits.resident_bytes) };
    const parent = self.allocator;
    const retained = self.options.table_owner;
    self.options.table_owner = null;
    self.allocator = memory.allocator();
    defer {
        self.allocator = parent;
        self.options.table_owner = retained;
        std.debug.assert(memory.used == 0);
    }
    checked.condition = request.execution;
    return self.beginTransactionBounded(request, policy) catch |err| return if (err == error.OutOfMemory and memory.exhausted) error.TransactionMemoryLimit else err;
}

fn beginTransactionBounded(self: *Self, request: c.DirectTransactionRequest.Begin, policy: Policy) !c.DirectClientToken.Receipt {
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    try check(try self.guard(scratch.allocator(), policy, try self.schema(request.namespace), null, .schema));
    const identity: p.Transaction.Identity = .{ .begin = request.operation, .branch = request.key.connection.branch };
    var selected = try s.TransactionDirectory.init(self.allocator, self.data_objects, identity, .participants, request.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
    defer selected.deinit();
    switch (request.selection) {
        .explicit_objects => |objects| for (objects) |object| {
            _ = scratch.reset(.retain_capacity);
            switch (object.kind) {
                .table, .kv => {
                    const target = try self.entry(object.object.object) orelse return error.CatalogDenied;
                    if (target.resource != null or target.document != null or target.log != null) return error.UnsupportedTransactionParticipant;
                    if (target.seed) |seed| if ((seed.kind == .kv) != (object.kind == .kv)) return error.CatalogKindMismatch;
                    if (!try self.selectTransactionTable(&selected, target, policy, scratch.allocator(), false)) return error.CatalogDenied;
                },
                .stream, .queue => {
                    const known = try self.logRecord(object.object.object) orelse return error.CatalogDenied;
                    if (known.phase != .complete) return error.LogDeclarationConflict;
                    const definition = known.resulting.?;
                    const authorization = try self.transactionLogAdmission(scratch.allocator(), if (object.kind == .stream) .stream else .queue, .{ .definition = p.Growth.current_definition, .interpretation = definition.stored.declaration.interpretation, .partition = object.partition.? }, request.mode, policy);
                    var view = try self.transactionLogView(authorization.definition, object.partition.?, authorization.guard);
                    defer view.deinit();
                    try selected.put(.{ .participant = .{ .log = .{ .guard = try view.basis(), .actions = null } } });
                },
                .document => {
                    const definition = try self.transactionDocumentDefinition(object.object);
                    try self.selectTransactionDocument(&selected, definition, object.partition.?, policy, scratch.allocator());
                },
            }
        },
        .authorized_catalog_objects => {
            var cursor: ?pages.Key = null;
            while (true) {
                const page = try self.store.tree().scan(self.store.root.objects, cursor);
                for (page.entries) |slot| if (slot) |item| {
                    _ = scratch.reset(.retain_capacity);
                    const target = try r.fromValue(r.Entry, self.allocator, item.value);
                    try target.validate(self.config());
                    if (!std.meta.eql(item.key, try r.idKey(target.object))) return error.InvalidDirectCatalogEntry;
                    if (target.resource != null) continue;
                    if (target.document != null) {
                        const known = try self.partitionRecord(DocumentTree, target.object) orelse continue;
                        if (known.phase != .complete) continue;
                        const definition = known.resulting.?;
                        if (!definition.stored.retired) for (0..definition.count()) |ordinal| {
                            self.selectTransactionDocument(&selected, definition, @intCast(ordinal), policy, scratch.allocator()) catch |err| switch (err) {
                                error.CatalogDenied, error.AccessDenied, error.Forbidden => break,
                                else => return err,
                            };
                        };
                        continue;
                    }
                    if (target.log != null) {
                        try self.selectTransactionLog(&selected, target, request.mode, policy, scratch.allocator());
                        continue;
                    }
                    _ = try self.selectTransactionTable(&selected, target, policy, scratch.allocator(), true);
                };
                cursor = page.next orelse break;
            }
        },
    }
    const begin: p.Transaction.Begin = .{ .definition = p.Growth.current_definition, .identity = identity, .mode = request.mode, .selection = if (request.selection == .explicit_objects) .explicit_objects else .authorized_catalog_objects, .objects = try selected.seal(), .catalog = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn }, .limits = request.limits, .deadline = request.deadline, .execution = request.execution };
    const binding: c.DirectClientToken.Binding = .{ .key = request.key, .fingerprint = request.fingerprint, .budget = request.budget, .intent = .{ .transaction = .{ .connection = request.key.connection, .namespace = request.namespace, .begin = begin, .purpose = if (self.queue_transfer_owner) |value| .{ .queue_transfer = value.plan } else if (self.capture_owner) |value| .{ .source_capture = value.plan } else .interactive } } };
    return (try self.clientTokenSelected(.{ .bind = binding }, policy, true, .none)).?;
}

fn selectTransactionTable(self: *Self, selected: *s.TransactionDirectory, target: r.Entry, policy: Policy, scratch: std.mem.Allocator, filter: bool) !bool {
    if (target.seed == null) return false;
    var view = try self.openTransaction(self.allocator, target, false, true);
    defer view.deinit();
    if (view.table.root.next_lsn == 0 or view.table.root.retired) return false;
    const current = self.transactionStateGuard(scratch, &view, .read, null, policy) catch |err| {
        if (filter and (err == error.CatalogDenied or err == error.AccessDenied or err == error.Forbidden)) return false;
        return err;
    };
    check(current) catch |err| {
        if (filter and (err == error.CatalogDenied or err == error.AccessDenied or err == error.Forbidden)) return false;
        return err;
    };
    if (view.table.root.transaction != null) return error.TransactionPrepared;
    try selected.put(.{ .participant = .{ .state = .{ .kind = if (view.table.root.kind == .kv) .kv else .table, .access = .read, .guard = transactionTableGuard(view.table.root) } } });
    return true;
}

fn selectTransactionDocument(self: *Self, selected: *s.TransactionDirectory, definition: DocumentTree.Definition, ordinal: u32, policy: Policy, scratch: std.mem.Allocator) !void {
    const target: p.DocumentOperation.Partition = .{ .definition = p.Growth.current_definition, .interpretation = definition.stored.declaration.interpretation, .partition = ordinal };
    const authorized = try self.documentAuthorization(scratch, target, .read, policy);
    if (definition.stored.retired) return error.TransactionConflict;
    var view = try self.transactionDocumentView(authorized.definition, ordinal, authorized.guard);
    defer view.deinit();
    try selected.put(.{ .participant = .{ .document = .{ .actions = null, .guard = try view.transactionGuard(authorized.guard) } } });
}

fn selectTransactionLog(self: *Self, selected: *s.TransactionDirectory, target: r.Entry, mode: p.Transaction.Mode, policy: Policy, scratch: std.mem.Allocator) !void {
    if (mode == .read_only) return;
    const known = try self.logRecord(target.object) orelse return;
    if (known.phase != .complete) return;
    const definition = known.resulting.?;
    if (definition.stored.retired) return;
    const kind = definition.kind();
    const count = definition.stored.declaration.configuration.partitioning.count;
    for (0..count) |ordinal| {
        const partition: u32 = @intCast(ordinal);
        const authorization = self.transactionLogAdmission(scratch, kind, .{ .definition = p.Growth.current_definition, .interpretation = definition.stored.declaration.interpretation, .partition = partition }, mode, policy) catch |err| switch (err) {
            error.CatalogDenied, error.AccessDenied, error.Forbidden => continue,
            else => return err,
        };
        var view = try self.transactionLogView(authorization.definition, partition, authorization.guard);
        defer view.deinit();
        if (view.root().transaction != null) return error.TransactionPrepared;
        try selected.put(.{ .participant = .{ .log = .{ .guard = try view.basis(), .actions = null } } });
    }
}

fn requireTransactionPurpose(self: *Self, key: c.DirectClientToken.Key, reference: c.DirectTransaction.Reference) !void {
    const selected = switch (reference.purpose) {
        .interactive => return,
        .queue_transfer => self.queue_transfer_owner,
        .source_capture => self.capture_owner,
    } orelse return error.TransactionOperationRequired;
    const plan = switch (reference.purpose) {
        .interactive => unreachable,
        inline else => |value| value,
    };
    if (!std.mem.eql(u8, &selected.key, &try key.digest()) or !std.meta.eql(selected.plan, plan)) return error.TransactionOperationRequired;
}
fn requireTransactionMutation(self: *Self, receipt: c.DirectClientToken.Receipt) !void {
    if (receipt.binding.intent == .transaction) try self.requireTransactionPurpose(receipt.binding.key, receipt.binding.intent.transaction);
}

/// Admit one original exhausted-item transfer as a protected standard
/// transaction. The host holds exclusive database publication access, including
/// physical collection, throughout payload staging and catalog acceptance.
pub fn admitQueueTransfer(self: *Self, plan: c.DirectQueueTransferPlan, original_policy: Policy) !c.DirectClientToken.Receipt {
    try plan.validate();
    try c.DirectTransaction.requireLimits(plan.limits, self.options.transaction_limits);
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(plan.limits.resident_bytes) };
    const parent = self.allocator;
    self.allocator = memory.allocator();
    defer {
        self.allocator = parent;
        std.debug.assert(memory.used == 0);
    }
    return self.admitQueueTransferBounded(plan, original_policy) catch |err| return if (err == error.OutOfMemory and memory.exhausted) error.TransactionMemoryLimit else err;
}

fn admitQueueTransferBounded(self: *Self, plan: c.DirectQueueTransferPlan, original_policy: Policy) !c.DirectClientToken.Receipt {
    try self.requireInitialized();
    if (self.queue_transfer_owner != null) return error.TransactionOperationRequired;
    if (!plan.key.connection.matches(self.config()) or plan.key.connection.principal != original_policy.subject.principal()) return error.CatalogDenied;
    var checked: TransactionPolicy = .{ .original = original_policy };
    const policy = checked.policy();
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    try check(try self.guard(scratch.allocator(), policy, null, null, .database));
    if (try self.store.queueTransferSource(try plan.sourceKey())) |bound| {
        const accepted = try c.DirectQueueTransferPlan.fromReceipt(self.allocator, self.data_objects, bound.receipt);
        try plan.key.requireSame(accepted.key);
        if (!std.meta.eql(plan, accepted)) return error.ClientTokenConflict;
        return (try self.clientToken(.{ .lookup = plan.key }, policy)).?;
    }
    if (try self.store.clientToken(plan.key) != null) return error.ClientTokenConflict;
    const reserved = try c.OperationBinding.lookupTransaction(self.allocator, self.store.objects, plan.operation);
    if (reserved) |saved| {
        if (saved.reference.purpose != .queue_transfer or !std.mem.eql(u8, &saved.token, &try plan.key.digest())) return error.TransactionIdentityConflict;
        const frozen = try c.DirectQueueTransferPlan.load(self.allocator, self.data_objects, saved.reference.purpose.queue_transfer);
        if (!std.meta.eql(frozen, plan)) return error.ClientTokenConflict;
    }
    const source = try self.logAuthorization(scratch.allocator(), .queue, plan.transfer.target(), .administer, policy);
    const source_read = try self.logAuthorization(scratch.allocator(), .queue, plan.transfer.target(), .read, policy);
    const destination = try self.logAuthorization(scratch.allocator(), .queue, plan.transfer.destination.target, .append, policy);
    const destination_read = try self.logAuthorization(scratch.allocator(), .queue, plan.transfer.destination.target, .read, policy);
    try check(source.guard);
    try check(source_read.guard);
    try check(destination.guard);
    try check(destination_read.guard);
    const work: TransactionLogWork.Work = .{ .queue_transfer = plan.transfer };
    // Exact source reconstruction proves the blocked tuple, recorded destination
    // and payload. A client-provided hash cannot reserve an unverified source.
    const bytes = try self.allocator.alloc(u8, @intCast(plan.transfer.destination.payload.bytes));
    defer self.allocator.free(bytes);
    const payload_length = materialize: {
        var view = try self.transactionLogView(source.definition, plan.transfer.target().partition, source_read.guard);
        defer view.deinit();
        const materialized = try view.owner.queue.deadLetterWork(source.definition.stored, .{
            .source = plan.transfer.source.exhausted,
            .destination = plan.transfer.destination.target.interpretation,
        }, plan.transfer.operation, plan.transfer.destination.target, plan.transfer.destination.operation, bytes, source_read.guard);
        if (!std.meta.eql(materialized.request, plan.transfer)) return error.InvalidTransactionTransfer;
        break :materialize materialized.payload.len;
    };
    {
        var target = try self.transactionLogView(destination.definition, plan.transfer.destination.target.partition, destination_read.guard);
        defer target.deinit();
        try target.validatePayload(work, bytes[0..payload_length]);
    }
    try TransactionLogWork.stagePayload(self.data_objects, work, bytes[0..payload_length]);
    const reference = try plan.store(self.data_objects);
    self.queue_transfer_owner = .{ .key = try plan.key.digest(), .plan = reference };
    defer self.queue_transfer_owner = null;
    var targets: [2]p.Transaction.Target = undefined;
    const receipt = if (reserved) |saved|
        (try self.clientTokenSelected(.{ .bind = .{ .key = plan.key, .fingerprint = try plan.digest(), .budget = plan.budget, .intent = .{ .transaction = saved.reference } } }, policy, true, .none)).?
    else
        try self.beginTransaction(try plan.begin(&targets), policy);
    try plan.requireReceipt(receipt);
    return receipt;
}

/// Recover the original statement and settlement in finite transaction units.
/// No fresh operation, destination, lease, handler or decision is selected here.
pub fn advanceQueueTransfer(self: *Self, key: c.DirectClientToken.Key, steps: u16, policy: Policy) !TransactionControl.Status {
    if (steps == 0 or steps > 256 or self.queue_transfer_owner != null) return error.InvalidTransactionWork;
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    const plan = try c.DirectQueueTransferPlan.fromReceipt(self.allocator, self.data_objects, progress.receipt);
    self.queue_transfer_owner = .{ .key = try key.digest(), .plan = progress.receipt.binding.intent.transaction.purpose.queue_transfer };
    defer self.queue_transfer_owner = null;
    const observed = try self.inspectTransaction(key, policy);
    if (observed.attempt) |attempt| {
        if (!std.meta.eql(attempt.operation, plan.settlement)) return error.TransactionIdentityConflict;
        return self.settleTransaction(key, plan.settlement, .commit, steps, policy);
    }
    if (progress.record == null) {
        _ = try self.acquireTransaction(key, policy);
        return self.inspectTransaction(key, policy);
    }
    const head = try TransactionWorkspace.recover(self.allocator, self.data_objects, progress);
    try plan.requireWorkspace(head);
    const work: TransactionLogWork.Work = .{ .queue_transfer = plan.transfer };
    if (head.pending) |saved| {
        if (saved != .log or !std.meta.eql(saved.log.work, work) or saved.log.statement.sequence != 1) return error.InvalidTransactionWorkspace;
        _ = try self.executeTransactionLog(key, saved.log, policy);
        return self.inspectTransaction(key, policy);
    }
    if (head.last_statement == 0) {
        const payload = (try TransactionLogWork.loadPayload(self.allocator, self.data_objects, work)).?;
        defer self.allocator.free(payload);
        const request = try self.stageTransactionLog(key, head.revision, 1, work, payload, policy);
        // The shared workspace publishes this exact request before evaluation.
        _ = try self.admitTransactionLog(key, request, policy);
        return self.inspectTransaction(key, policy);
    }
    var index = try s.TreeStore.init(self.allocator, self.data_objects, self.options.resident_pages);
    defer index.deinit();
    const completed = try TransactionWorkspace.get(TransactionWorkspace.StatementCompletion, self.allocator, &index, head.statements, 1, key.scope(), TransactionWorkspace.statement_format) orelse return error.InvalidTransactionWorkspace;
    try completed.validate();
    if (completed != .log or !std.meta.eql(completed.log.request.work, work)) return error.InvalidTransactionWorkspace;
    return self.settleTransaction(key, plan.settlement, if (completed.log.outcome == .provisional) .commit else .abort, steps, policy);
}

/// An explicit abort uses the frozen settlement identity. If a common commit
/// already won, this request can only finish that decision's cleanup.
pub fn abortQueueTransfer(self: *Self, key: c.DirectClientToken.Key, steps: u16, policy: Policy) !TransactionControl.Status {
    if (steps == 0 or steps > 256 or self.queue_transfer_owner != null) return error.InvalidTransactionWork;
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    const plan = try c.DirectQueueTransferPlan.fromReceipt(self.allocator, self.data_objects, progress.receipt);
    self.queue_transfer_owner = .{ .key = try key.digest(), .plan = progress.receipt.binding.intent.transaction.purpose.queue_transfer };
    defer self.queue_transfer_owner = null;
    return self.settleTransaction(key, plan.settlement, .abort, steps, policy);
}

const TransactionWorkspace = c.DirectTransactionWorkspace;
const TransactionStateWork = union(enum) { table: c.DirectTableIntent.Work, kv: c.DirectKV.Mutation };

/// Stage exact native DML for a private statement. Staging creates no admission,
/// consumes no sequence and grants no permission to publish Table data.
pub fn stageTransactionStatement(self: *Self, key: c.DirectClientToken.Key, basis: p.DataLifecycle.Position, sequence: u64, work: c.DirectTableIntent.Work, policy: Policy) !c.DirectTransactionWorkspace.Request {
    return self.stageTransactionStateWork(key, basis, sequence, .{ .table = work }, policy);
}

pub fn stageTransactionKV(self: *Self, key: c.DirectClientToken.Key, basis: d.Position, sequence: u64, work: c.DirectKV.Mutation, policy: Policy) !TransactionWorkspace.Request {
    return self.stageTransactionStateWork(key, basis, sequence, .{ .kv = work }, policy);
}

fn stageTransactionStateWork(self: *Self, key: c.DirectClientToken.Key, basis: d.Position, sequence: u64, work: TransactionStateWork, policy: Policy) !TransactionWorkspace.Request {
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    try self.requireTransactionMutation(progress.receipt);
    const head = try TransactionWorkspace.recover(self.allocator, self.data_objects, progress);
    if (head.acquired.cut.begin.mode == .read_only) return error.ReadOnlyTransaction;
    if ((work == .table and work.table == .ddl) or sequence == 0 or sequence > head.acquired.cut.begin.limits.statements) return error.InvalidTransactionWork;
    if (head.pending_control != null) return error.TransactionControlPending;
    if (head.pending != null) return error.TransactionStatementPending;
    if (sequence != head.last_statement + 1) return error.TransactionStatementConflict;
    if (!std.meta.eql(basis, head.revision)) return error.TransactionReadChanged;
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(head.acquired.cut.begin.limits.resident_bytes) };
    const parent = self.allocator;
    const retained = self.options.table_owner;
    self.options.table_owner = null;
    self.allocator = memory.allocator();
    defer {
        self.allocator = parent;
        self.options.table_owner = retained;
        std.debug.assert(memory.used == 0);
    }
    return self.stageTransactionStatementBounded(progress, head, sequence, work, policy) catch |err| return if (err == error.OutOfMemory and memory.exhausted) error.TransactionMemoryLimit else err;
}

fn stageTransactionStatementBounded(self: *Self, progress: c.DirectClientToken.Progress, head: TransactionWorkspace.Head, sequence: u64, work: TransactionStateWork, policy: Policy) !TransactionWorkspace.Request {
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    const binding = switch (work) {
        .table => |value| value.binding(),
        .kv => |value| value.binding,
    };
    try progress.receipt.binding.key.connection.binding(binding);
    const state = try self.transactionTableStateBounded(progress, binding.target, policy);
    if ((state.root.kind == .kv) != (work == .kv)) return error.CatalogKindMismatch;
    var declaration = try s.TableDeclaration.load(scratch.allocator(), self.data_objects, state.root.declared());
    defer declaration.deinit();
    const native: s.TableDmlIntent.Request = switch (work) {
        .table => |value| switch (value) {
            .ddl => unreachable,
            inline .rows, .statement => |v| try v.native(scratch.allocator()),
        },
        .kv => |value| blk: {
            try value.validate(scratch.allocator());
            const spec = (try s.KVDeclaration.fromPhysical(declaration.definition)).spec;
            const changes = try value.decodeChanges(scratch.allocator(), spec);
            break :blk .{ .binding = binding, .interpretation = state.root.declared(), .changes = try s.KVPartition.lower(scratch.allocator(), declaration.schema.schema, binding, changes), .ingestion = .bulk };
        },
    };
    if (native.ingestion != .bulk) return error.InvalidTransactionWorkspace;
    if (!std.meta.eql(native.interpretation, state.root.declared())) return error.TableDefinitionChanged;
    var view = try self.transactionView(binding.target);
    defer view.deinit();
    try self.original(policy, binding);
    const current = try self.transactionStateGuard(scratch.allocator(), &view, try transactionWriteAccess(binding.action), binding.prerequisite, policy);
    try check(current);
    var staging: TransactionWorkspace.Staging = .{ .underlying = self.data_objects, .used = head.charged_bytes, .limit = head.acquired.cut.begin.limits.workspace_bytes };
    const result: TransactionWorkspace.Request = .{ .basis = head.revision, .statement = .{ .transaction = head.acquired.cut.begin.identity, .sequence = sequence, .intent = native.binding.intent }, .binding = native.binding, .intent = try s.TableDmlIntent.stage(scratch.allocator(), staging.objects(), native) };
    try result.validate();
    try check(current);
    return result;
}

/// The embedding host excludes all database publication for the entire call.
/// This freezes the original statement before private evaluation. A returned
/// null means the statement remains pending, never rejected or committed.
pub fn admitTransactionStatement(self: *Self, key: c.DirectClientToken.Key, request: TransactionWorkspace.Request, policy: Policy) !?s.TableWorkspace.Outcome {
    return self.transactionStatementWork(key, request, policy, false);
}

/// Resume exactly the admitted statement, or return its original provisional
/// outcome. Neither path appends Table data or decides the transaction.
pub fn executeTransactionStatement(self: *Self, key: c.DirectClientToken.Key, request: TransactionWorkspace.Request, policy: Policy) !s.TableWorkspace.Outcome {
    if (try self.transactionStatementWork(key, request, policy, false)) |outcome| return outcome;
    return (try self.transactionStatementWork(key, request, policy, true)).?;
}

fn transactionStatementWork(self: *Self, key: c.DirectClientToken.Key, request: TransactionWorkspace.Request, policy: Policy, evaluate: bool) !?s.TableWorkspace.Outcome {
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    try self.requireTransactionMutation(progress.receipt);
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(progress.receipt.binding.intent.transaction.begin.limits.resident_bytes) };
    const parent = self.allocator;
    const retained = self.options.table_owner;
    // Transaction Table owners belong to this temporary budget. Borrowing a
    // resident owner would bypass it; retaining a new one would outlive it.
    self.options.table_owner = null;
    self.allocator = memory.allocator();
    defer {
        self.allocator = parent;
        self.options.table_owner = retained;
        std.debug.assert(memory.used == 0);
    }
    return self.transactionStatementBounded(progress, request, policy, evaluate) catch |err|
        return if (err == error.OutOfMemory and memory.exhausted) error.TransactionMemoryLimit else err;
}

fn transactionStatementBounded(self: *Self, progress: c.DirectClientToken.Progress, request: TransactionWorkspace.Request, policy: Policy, evaluate: bool) !?s.TableWorkspace.Outcome {
    var head = try TransactionWorkspace.recover(self.allocator, self.data_objects, progress);
    const begin = head.acquired.cut.begin;
    try request.validate();
    if (!std.meta.eql(request.statement.transaction, begin.identity)) return error.TransactionIdentityConflict;
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    var access = try self.transactionSnapshotAccess(scratch.allocator(), request.binding.target, begin.identity.begin, policy);
    defer access.view.deinit();
    var epoch: ?P.Guard.Fence = null;
    var read_fence: CutFence = .{ .underlying = access.current, .epoch = &epoch };
    try check(read_fence.guard());
    try self.original(policy, request.binding);
    var write_fence: CutFence = .{ .underlying = try self.transactionStateGuard(scratch.allocator(), &access.view, try transactionWriteAccess(request.binding.action), request.binding.prerequisite, policy), .epoch = &epoch };
    try check(write_fence.guard());
    // Scope and live original pins are checked before returning an old result.
    var sources = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .sources, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
    defer sources.deinit();
    try sources.restore(head.acquired.cut.sources);
    const source = (try sources.get(s.TableTransaction.target(access.view.table.root)) orelse return error.TransactionObjectNotSelected).source;
    var frozen = try access.view.table.inspectSnapshot(self.allocator, source.pin, read_fence.guard());
    defer frozen.deinit();
    if (!std.meta.eql((try source.guard.requirePagedState()), transactionTableGuard(frozen.root))) return error.InvalidTransactionCut;
    var staging: TransactionWorkspace.Staging = .{ .underlying = self.data_objects, .used = head.charged_bytes, .limit = begin.limits.workspace_bytes };
    var index = try s.TreeStore.init(self.allocator, staging.objects(), self.options.resident_pages);
    defer index.deinit();
    const record_scope = progress.receipt.binding.key.scope();
    if (try TransactionWorkspace.get(TransactionWorkspace.StatementCompletion, self.allocator, &index, head.statements, request.statement.sequence, record_scope, TransactionWorkspace.statement_format)) |stored| {
        try stored.validate();
        if (stored != .state) return error.TransactionStatementConflict;
        const completed = stored.state;
        if (!std.meta.eql(request, completed.request)) return error.TransactionStatementConflict;
        try check(read_fence.guard());
        try check(write_fence.guard());
        return completed.outcome;
    }
    if (begin.mode == .read_only) return error.ReadOnlyTransaction;
    if (request.statement.sequence > begin.limits.statements) return error.TransactionStatementLimit;
    if (head.pending_control != null) return error.TransactionControlPending;
    if (head.pending) |pending_statement| {
        if (pending_statement != .state or !std.meta.eql(pending_statement.state, request)) return error.TransactionStatementPending;
        if (!evaluate) return null;
    } else {
        if (evaluate or request.statement.sequence != head.last_statement + 1) return error.TransactionStatementConflict;
        if (!std.meta.eql(request.basis, head.revision)) return error.TransactionReadChanged;
    }
    var intent = try s.TableDmlIntent.load(self.allocator, self.data_objects, request.intent);
    defer intent.deinit();
    try request.binding.requireSame(intent.request.binding);
    if (intent.request.ingestion != .bulk or !std.meta.eql(intent.request.interpretation, frozen.root.declared())) return error.InvalidTransactionWorkspace;
    // A durable claim prevents this private operation from later being admitted
    // as autocommit, including when the following catalog reply is lost.
    if (!evaluate) {
        staging.used = try std.math.add(u64, staging.used, request.intent.bytes);
        if (staging.used > staging.limit) return error.TransactionWorkspaceLimit;
        try c.OperationBinding.claimTransactionStatement(self.allocator, self.data_objects, request);
        head.pending = .{ .state = request };
        head.last_statement = request.statement.sequence;
        try self.publishTransactionWorkspace(progress, &head, &staging, write_fence.guard());
        try check(read_fence.guard());
        return null;
    }
    const previous = try TransactionWorkspace.get(s.TableWorkspace.State, self.allocator, &index, head.tables, request.binding.target.object, record_scope, TransactionWorkspace.table_format);
    access.view.table.objects = staging.objects();
    var evaluator = try s.TableWorkspace.init(self.allocator, &access.view.table, begin, source.pin, previous, read_fence.guard());
    defer evaluator.deinit();
    const outcome = try evaluator.execute(request.statement, intent.request, write_fence.guard());
    const next_table = evaluator.state();
    try next_table.validate();
    const table_record = try TransactionWorkspace.stage(staging.objects(), record_scope, TransactionWorkspace.table_format, next_table);
    head.tables = try TransactionWorkspace.put(&index, head.tables, request.binding.target.object, table_record, self.options.index_work_bytes);
    const completed: TransactionWorkspace.StatementCompletion = .{ .state = .{ .request = request, .outcome = outcome } };
    try completed.validate();
    const result_record = try TransactionWorkspace.stage(staging.objects(), record_scope, TransactionWorkspace.statement_format, completed);
    head.statements = try TransactionWorkspace.put(&index, head.statements, request.statement.sequence, result_record, self.options.index_work_bytes);
    head.pending = null;
    try check(read_fence.guard());
    try self.publishTransactionWorkspace(progress, &head, &staging, write_fence.guard());
    try check(read_fence.guard());
    return outcome;
}

const DocumentWork = c.DirectTransactionDocumentWork;
const DocumentStatementCommand = enum { inspect, admit, execute };

fn selectedDocumentSource(self: *Self, head: TransactionWorkspace.Head, target: p.DocumentOperation.Partition) !@FieldType(s.TransactionDirectory.Entry, "source") {
    const begin = head.acquired.cut.begin;
    var sources = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .sources, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
    defer sources.deinit();
    try sources.restore(head.acquired.cut.sources);
    const source = (try sources.get(.{ .object = target.interpretation.object, .kind = .document, .partition = target.partition }) orelse return error.TransactionObjectNotSelected).source;
    if (source.guard != .document or !std.meta.eql(source.guard.document.source.target, target)) return error.InvalidTransactionRead;
    return source;
}

pub fn stageTransactionDocument(self: *Self, key: c.DirectClientToken.Key, basis: d.Position, sequence: u64, work: s.DocumentTransaction.Change, payload: ?[]const u8, policy: Policy) !DocumentWork.Request {
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    try self.requireTransactionMutation(progress.receipt);
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(progress.receipt.binding.intent.transaction.begin.limits.resident_bytes) };
    const parent = self.allocator;
    self.allocator = memory.allocator();
    defer {
        self.allocator = parent;
        std.debug.assert(memory.used == 0);
    }
    return self.stageDocumentBounded(progress, basis, sequence, work, payload, policy) catch |err| return if (err == error.OutOfMemory and memory.exhausted) error.TransactionMemoryLimit else err;
}

fn stageDocumentBounded(self: *Self, progress: c.DirectClientToken.Progress, basis: d.Position, sequence: u64, work: s.DocumentTransaction.Change, payload: ?[]const u8, policy: Policy) !DocumentWork.Request {
    const head = try TransactionWorkspace.recover(self.allocator, self.data_objects, progress);
    const begin = head.acquired.cut.begin;
    if (begin.mode == .read_only) return error.ReadOnlyTransaction;
    if (sequence == 0 or sequence > begin.limits.statements) return error.TransactionStatementLimit;
    if (head.pending_control != null) return error.TransactionControlPending;
    if (head.pending != null) return error.TransactionStatementPending;
    if (sequence != head.last_statement + 1) return error.TransactionStatementConflict;
    if (!std.meta.eql(basis, head.revision)) return error.TransactionReadChanged;
    const target = work.partition();
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    const read = try self.documentAuthorization(scratch.allocator(), target, .read, policy);
    const write = try self.documentAuthorization(scratch.allocator(), target, .mutate, policy);
    const source = try self.selectedDocumentSource(head, target);
    const request: DocumentWork.Request = .{ .statement = .{ .transaction = begin.identity, .sequence = sequence, .intent = try work.digest() }, .basis = basis, .guard = source.guard.document, .work = work };
    try request.validate();
    var staging: TransactionWorkspace.Staging = .{ .underlying = self.data_objects, .used = head.charged_bytes, .limit = begin.limits.workspace_bytes };
    if ((work.content() != null) != (payload != null)) return error.InvalidTransactionWork;
    try DocumentWork.stagePayload(staging.objects(), work, payload orelse "");
    try check(read.guard);
    try check(write.guard);
    return request;
}

pub fn executeTransactionDocument(self: *Self, key: c.DirectClientToken.Key, request: DocumentWork.Request, policy: Policy) !DocumentWork.Outcome {
    if (try self.transactionDocumentStatement(key, request, .admit, policy)) |result| return result;
    return (try self.transactionDocumentStatement(key, request, .execute, policy)).?;
}

pub fn transactionDocumentStatement(self: *Self, key: c.DirectClientToken.Key, request: DocumentWork.Request, command: DocumentStatementCommand, policy: Policy) !?DocumentWork.Outcome {
    try request.validate();
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    if (command != .inspect) try self.requireTransactionMutation(progress.receipt);
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(progress.receipt.binding.intent.transaction.begin.limits.resident_bytes) };
    const parent = self.allocator;
    self.allocator = memory.allocator();
    defer {
        self.allocator = parent;
        std.debug.assert(memory.used == 0);
    }
    return self.documentStatementBounded(progress, request, command, policy) catch |err| return if (err == error.OutOfMemory and memory.exhausted) error.TransactionMemoryLimit else err;
}

fn documentStatementBounded(self: *Self, progress: c.DirectClientToken.Progress, request: DocumentWork.Request, command: DocumentStatementCommand, policy: Policy) !?DocumentWork.Outcome {
    var head = if (command == .inspect) try self.transactionObservationHead(progress) orelse return null else try TransactionWorkspace.recover(self.allocator, self.data_objects, progress);
    const begin = head.acquired.cut.begin;
    if (!std.meta.eql(request.statement.transaction, begin.identity)) return error.TransactionIdentityConflict;
    const target = request.work.partition();
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    const write = try self.documentAuthorization(scratch.allocator(), target, .mutate, policy);
    const read = try self.documentAuthorization(scratch.allocator(), target, .read, policy);
    var epoch: ?P.Guard.Fence = null;
    var read_fence: CutFence = .{ .underlying = read.guard, .epoch = &epoch };
    var write_fence: CutFence = .{ .underlying = write.guard, .epoch = &epoch };
    try check(read_fence.guard());
    try check(write_fence.guard());

    var staging: TransactionWorkspace.Staging = .{ .underlying = self.data_objects, .used = head.charged_bytes, .limit = begin.limits.workspace_bytes };
    var index = try s.TreeStore.init(self.allocator, staging.objects(), self.options.resident_pages);
    defer index.deinit();
    const scope_value = progress.receipt.binding.key.scope();
    if (try TransactionWorkspace.get(TransactionWorkspace.StatementCompletion, self.allocator, &index, head.statements, request.statement.sequence, scope_value, TransactionWorkspace.statement_format)) |stored| {
        try stored.validate();
        if (stored != .document or !std.meta.eql(stored.document.request, request)) return error.TransactionStatementConflict;
        try check(read_fence.guard());
        try check(write_fence.guard());
        return stored.document.outcome;
    }
    if (command == .inspect) return null;
    if (begin.mode == .read_only) return error.ReadOnlyTransaction;
    if (request.statement.sequence > begin.limits.statements) return error.TransactionStatementLimit;
    if (head.pending_control != null) return error.TransactionControlPending;
    if (head.pending) |pending_work| {
        if (pending_work != .document or !std.meta.eql(pending_work.document, request)) return error.TransactionStatementPending;
        if (command == .admit) return null;
    } else {
        if (command == .execute or request.statement.sequence != head.last_statement + 1) return error.TransactionStatementConflict;
        if (!std.meta.eql(request.basis, head.revision)) return error.TransactionReadChanged;
    }
    const source = try self.selectedDocumentSource(head, target);
    if (!std.meta.eql(source.guard.document, request.guard)) return error.InvalidTransactionCut;
    const payload = try DocumentWork.loadPayload(self.allocator, self.data_objects, request.work);
    defer self.allocator.free(payload);
    if (command == .admit) {
        const charged = try std.math.add(u64, staging.used, payload.len);
        if (charged > staging.limit) return error.TransactionWorkspaceLimit;
        staging.used = charged;
        {
            _ = try write_fence.guard().acquire(write_fence.guard().context);
            defer write_fence.guard().release(write_fence.guard().context);
            try c.OperationBinding.claimDocumentStatement(self.allocator, self.data_objects, request);
        }
        head.pending = .{ .document = request };
        head.last_statement = request.statement.sequence;
        try self.publishTransactionWorkspace(progress, &head, &staging, write_fence.guard());
        return null;
    }
    const objects = self.data_objects;
    self.data_objects = staging.objects();
    defer self.data_objects = objects;
    const result = try self.evaluateDocumentWork(begin, &head, &index, request, source, read.definition, read_fence.guard(), write_fence.guard(), payload);
    const completed: TransactionWorkspace.StatementCompletion = .{ .document = .{ .request = request, .outcome = result } };
    try completed.validate();
    const saved = try TransactionWorkspace.stage(staging.objects(), scope_value, TransactionWorkspace.statement_format, completed);
    head.statements = try TransactionWorkspace.put(&index, head.statements, request.statement.sequence, saved, self.options.index_work_bytes);
    head.pending = null;
    try check(read_fence.guard());
    try self.publishTransactionWorkspace(progress, &head, &staging, write_fence.guard());
    try check(read_fence.guard());
    return result;
}

fn evaluateDocumentWork(self: *Self, begin: p.Transaction.Begin, head: *TransactionWorkspace.Head, index: *s.TreeStore, request: DocumentWork.Request, source: TransactionLogSource, definition: DocumentTree.Definition, read_guard: P.Guard, write_guard: P.Guard, payload: []const u8) !DocumentWork.Outcome {
    var private = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .participants, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
    defer private.deinit();
    if (head.logs) |directory| try private.restore(directory);
    const previous = if (try private.get(source.guard.target())) |item| item.participant.document.actions else null;
    const actions = s.DocumentTransactionActions;
    const root = if (previous) |directory| try actions.load(self.data_objects, begin.identity, directory) else null;
    return evaluated: {
        var view = try self.transactionDocumentView(definition, request.work.partition().partition, read_guard);
        defer view.deinit();
        const changed = view.evaluateTransaction(begin, source.pin, if (root) |r1| r1.workspace else null, request.statement, request.work, payload, write_guard) catch |err| {
            const reason: @FieldType(@FieldType(DocumentWork.Outcome, "rejected"), "reason") = switch (err) {
                error.DocumentNotFound, error.DocumentDeleted, error.DocumentDeletionConflict, error.DocumentEpochFenced, error.DocumentMutationConflict, error.DocumentOperationConflict, error.DocumentReplicaConflict, error.DocumentRevisionConflict, error.DocumentReplicaFenced, error.DocumentReplicaSequenceGap, error.DuplicatePrimaryKey, error.TransactionConflict => .conflict,
                error.DocumentMutationLimitExceeded, error.DocumentConflictCapacity, error.DocumentPathCapacity, error.DocumentCandidateTooLarge, error.DocumentEvaluationBudget, error.DocumentStatementScanLimit => .limit,
                error.DocumentDependencyMissing, error.DocumentWrongDependency, error.DocumentTypeError, error.InvalidDocumentEncoding, error.InvalidDocumentLineage, error.InvalidOrderedChange, error.InvalidLogicalOperation, error.InvalidDocumentStatement, error.InvalidDocumentRow => .invalid_change,
                else => return err,
            };
            break :evaluated .{ .rejected = .{ .statement = request.statement, .reason = reason } };
        };
        const next = try actions.append(index, root, changed.workspace, .{ .statement = request.statement, .change = request.work, .outcome = changed.outcome }, self.options.index_work_bytes);
        try private.advanceActions(.{ .document = .{ .guard = request.guard, .actions = next } }, previous, next);
        head.logs = try private.seal();
        break :evaluated .{ .provisional = changed.outcome };
    };
}

const TransactionLogWork = c.DirectTransactionLogWork;

const TransactionTransferAccess = struct {
    definition: L.Definition,
    read: CutFence,
    write: CutFence,
    fn checkCurrent(self: *@This()) !void {
        try check(self.read.guard());
        try check(self.write.guard());
    }
};
fn transactionTransferAccess(self: *Self, scratch: std.mem.Allocator, work: TransactionLogWork.Work, policy: Policy, epoch: *?P.Guard.Fence) !?TransactionTransferAccess {
    if (work != .queue_transfer) return null;
    const target = work.queue_transfer.destination.target;
    const read = try self.logAuthorization(scratch, .queue, target, .read, policy);
    const write = try self.logAuthorization(scratch, .queue, target, .append, policy);
    var result: TransactionTransferAccess = .{ .definition = read.definition, .read = .{ .underlying = read.guard, .epoch = epoch }, .write = .{ .underlying = write.guard, .epoch = epoch } };
    try result.checkCurrent();
    return result;
}
fn transactionTransferSource(sources: *s.TransactionDirectory, work: TransactionLogWork.Work) !@FieldType(s.TransactionDirectory.Entry, "source") {
    const target = work.queue_transfer.destination.target;
    const source = (try sources.get(.{ .object = target.interpretation.object, .kind = .queue, .partition = target.partition }) orelse return error.TransactionObjectNotSelected).source;
    if (source.guard != .log) return error.InvalidTransactionCut;
    try target.requireSame(source.guard.log.source.target);
    return source;
}
const TransactionLogSource = @FieldType(s.TransactionDirectory.Entry, "source");
const TransactionLogSources = struct { source: TransactionLogSource, destination: ?TransactionLogSource };
fn transactionLogSources(self: *Self, begin: p.Transaction.Begin, reference: p.Transaction.Directory, work: TransactionLogWork.Work) !TransactionLogSources {
    var sources = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .sources, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
    defer sources.deinit();
    try sources.restore(reference);
    const target: p.Transaction.Target = .{ .object = work.target().interpretation.object, .kind = if (work.kind() == .stream) .stream else .queue, .partition = work.target().partition };
    const source = (try sources.get(target) orelse return error.TransactionObjectNotSelected).source;
    if (source.guard != .log) return error.InvalidTransactionCut;
    try work.target().requireSame(source.guard.log.source.target);
    // These fixed descriptors own no directory memory. Release its cache before
    // a temporary partition performs recovery or private evaluation.
    return .{ .source = source, .destination = if (work == .queue_transfer) try transactionTransferSource(&sources, work) else null };
}
fn validateTransactionTransfer(self: *Self, source: TransactionLogSource, access: *TransactionTransferAccess, work: TransactionLogWork.Work, payload: ?[]const u8, unchanged: bool) !void {
    var destination = try self.transactionLogView(access.definition, work.queue_transfer.destination.target.partition, access.read.guard());
    defer destination.deinit();
    const frozen = try destination.inspect(source.pin, access.read.guard());
    if (!std.meta.eql(try frozen.guard(), source.guard.log)) return error.InvalidTransactionCut;
    const current = try destination.basis();
    if (unchanged) try source.guard.log.requireUnchanged(current);
    try destination.validatePayload(work, payload);
    try access.checkCurrent();
}

fn authenticateTransactionLog(self: *Self, work: TransactionLogWork.Work) !void {
    if (work == .append and work.append.capture != null) {
        const owner_value = self.capture_owner orelse return error.SourceCaptureOperationRequired;
        const plan = try c.DirectSourcePublication.load(self.allocator, self.data_objects, owner_value.plan);
        if (!std.meta.eql(work.append.capture.?.reference, plan.reference) or
            !std.meta.eql(work.append.operation, plan.append) or
            !std.meta.eql(work.append.capture.?.transaction.begin, plan.operation)) return error.InvalidSourcePublication;
    }
    if (work == .stream_offset) {
        const environment = self.log_environment orelse return error.InvalidStreamReadAuthority;
        const authority = environment.authority orelse return error.InvalidStreamReadAuthority;
        try authority.verifyProgress(work.stream_offset.progress);
    }
}

/// Stage an exact payload and source basis without accepting a statement or
/// reserving a public offset. The caller keeps this request for uncertain retry.
pub fn stageTransactionLog(self: *Self, key: c.DirectClientToken.Key, basis: d.Position, sequence: u64, work: TransactionLogWork.Work, payload: ?[]const u8, policy: Policy) !TransactionLogWork.Request {
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    try self.requireTransactionMutation(progress.receipt);
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(progress.receipt.binding.intent.transaction.begin.limits.resident_bytes) };
    const parent = self.allocator;
    self.allocator = memory.allocator();
    defer {
        self.allocator = parent;
        std.debug.assert(memory.used == 0);
    }
    return self.stageTransactionLogBounded(progress, basis, sequence, work, payload, policy) catch |err| return if (err == error.OutOfMemory and memory.exhausted) error.TransactionMemoryLimit else err;
}

fn stageTransactionLogBounded(self: *Self, progress: c.DirectClientToken.Progress, basis: d.Position, sequence: u64, work: TransactionLogWork.Work, payload: ?[]const u8, policy: Policy) !TransactionLogWork.Request {
    if (work == .append and work.append.capture != null and self.capture_owner == null) return error.SourceCaptureOperationRequired;
    try work.validate();
    try self.authenticateTransactionLog(work);
    const head = try TransactionWorkspace.recover(self.allocator, self.data_objects, progress);
    const begin = head.acquired.cut.begin;
    if (begin.mode == .read_only) return error.ReadOnlyTransaction;
    if (sequence == 0 or sequence > begin.limits.statements) return error.TransactionStatementLimit;
    if (head.pending_control != null) return error.TransactionControlPending;
    if (head.pending != null) return error.TransactionStatementPending;
    if (sequence != head.last_statement + 1) return error.TransactionStatementConflict;
    if (!std.meta.eql(basis, head.revision)) return error.TransactionReadChanged;
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    const write = try self.logAuthorization(scratch.allocator(), work.kind(), work.target(), work.access(), policy);
    const read = if (work == .queue_transfer) try self.logAuthorization(scratch.allocator(), work.kind(), work.target(), .read, policy) else write;
    var epoch: ?P.Guard.Fence = null;
    var read_fence: CutFence = .{ .underlying = read.guard, .epoch = &epoch };
    var write_fence: CutFence = .{ .underlying = write.guard, .epoch = &epoch };
    try check(read_fence.guard());
    try check(write_fence.guard());
    const selected = try self.transactionLogSources(begin, head.acquired.cut.sources, work);
    const source = selected.source;
    var transfer_access = try self.transactionTransferAccess(scratch.allocator(), work, policy, &epoch);
    const request: TransactionLogWork.Request = .{ .statement = .{ .transaction = begin.identity, .sequence = sequence, .intent = try work.digest() }, .basis = basis, .guard = source.guard.log, .work = work };
    try request.validate();
    var staging: TransactionWorkspace.Staging = .{ .underlying = self.data_objects, .used = head.charged_bytes, .limit = begin.limits.workspace_bytes };
    {
        var view = try self.transactionLogView(read.definition, work.target().partition, read_fence.guard());
        defer view.deinit();
        const frozen = try view.inspect(source.pin, read_fence.guard());
        if (!std.meta.eql(try frozen.guard(), source.guard.log)) return error.InvalidTransactionCut;
        // Defer serializable cut advancement to statement evaluation so concurrent
        // log appends record a typed `.rejected = .conflict` outcome instead of a
        // retriable wire conflict before evaluation can run.
        _ = try view.basis();
        if (work == .queue_transfer) try view.validateTransferPayload(work.queue_transfer, read_fence.guard()) else try view.validatePayload(work, payload);
    }
    if (transfer_access) |*access| try self.validateTransactionTransfer(selected.destination.?, access, work, payload, false);
    try TransactionLogWork.stagePayload(staging.objects(), work, payload);
    try check(read_fence.guard());
    try check(write_fence.guard());
    if (transfer_access) |*access| try access.checkCurrent();
    return request;
}

pub fn admitTransactionLog(self: *Self, key: c.DirectClientToken.Key, request: TransactionLogWork.Request, policy: Policy) !?TransactionLogWork.Outcome {
    return self.transactionLogStatement(key, request, policy, false);
}

pub fn executeTransactionLog(self: *Self, key: c.DirectClientToken.Key, request: TransactionLogWork.Request, policy: Policy) !TransactionLogWork.Outcome {
    if (try self.transactionLogStatement(key, request, policy, false)) |outcome| return outcome;
    return (try self.transactionLogStatement(key, request, policy, true)).?;
}

fn transactionLogStatement(self: *Self, key: c.DirectClientToken.Key, request: TransactionLogWork.Request, policy: Policy, evaluate: bool) !?TransactionLogWork.Outcome {
    try request.validate();
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    try self.requireTransactionMutation(progress.receipt);
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(progress.receipt.binding.intent.transaction.begin.limits.resident_bytes) };
    const parent = self.allocator;
    self.allocator = memory.allocator();
    defer {
        self.allocator = parent;
        std.debug.assert(memory.used == 0);
    }
    return self.transactionLogStatementBounded(progress, request, policy, evaluate) catch |err| return if (err == error.OutOfMemory and memory.exhausted) error.TransactionMemoryLimit else err;
}

fn transactionLogStatementBounded(self: *Self, progress: c.DirectClientToken.Progress, request: TransactionLogWork.Request, policy: Policy, evaluate: bool) !?TransactionLogWork.Outcome {
    var head = try TransactionWorkspace.recover(self.allocator, self.data_objects, progress);
    const begin = head.acquired.cut.begin;
    if (!std.meta.eql(request.statement.transaction, begin.identity)) return error.TransactionIdentityConflict;
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    const write = try self.logAuthorization(scratch.allocator(), request.work.kind(), request.work.target(), request.work.access(), policy);
    const read = if (request.work == .queue_transfer) try self.logAuthorization(scratch.allocator(), request.work.kind(), request.work.target(), .read, policy) else write;
    var epoch: ?P.Guard.Fence = null;
    var read_fence: CutFence = .{ .underlying = read.guard, .epoch = &epoch };
    var write_fence: CutFence = .{ .underlying = write.guard, .epoch = &epoch };
    try check(read_fence.guard());
    try check(write_fence.guard());
    var transfer_access = try self.transactionTransferAccess(scratch.allocator(), request.work, policy, &epoch);
    var staging: TransactionWorkspace.Staging = .{ .underlying = self.data_objects, .used = head.charged_bytes, .limit = begin.limits.workspace_bytes };
    var index = try s.TreeStore.init(self.allocator, staging.objects(), self.options.resident_pages);
    defer index.deinit();
    const scope_value = progress.receipt.binding.key.scope();
    // A completed private result is original evidence even if the current
    // public frontier has since advanced. Disclosure still needs current rights.
    if (try TransactionWorkspace.get(TransactionWorkspace.StatementCompletion, self.allocator, &index, head.statements, request.statement.sequence, scope_value, TransactionWorkspace.statement_format)) |stored| {
        try stored.validate();
        if (stored != .log or !std.meta.eql(request, stored.log.request)) return error.TransactionStatementConflict;
        try check(read_fence.guard());
        try check(write_fence.guard());
        if (transfer_access) |*access| try access.checkCurrent();
        return stored.log.outcome;
    }
    if (begin.mode == .read_only) return error.ReadOnlyTransaction;
    if (request.statement.sequence > begin.limits.statements) return error.TransactionStatementLimit;
    if (head.pending_control != null) return error.TransactionControlPending;
    if (head.pending) |pending_statement| {
        if (pending_statement != .log or !std.meta.eql(pending_statement.log, request)) return error.TransactionStatementPending;
        if (!evaluate) return null;
    } else {
        if (evaluate or request.statement.sequence != head.last_statement + 1) return error.TransactionStatementConflict;
        if (!std.meta.eql(request.basis, head.revision)) return error.TransactionReadChanged;
    }
    const selected = try self.transactionLogSources(begin, head.acquired.cut.sources, request.work);
    const target = (p.Transaction.Guard{ .log = request.guard }).target();
    const source = selected.source;
    if (source.guard != .log or !std.meta.eql(source.guard.log, request.guard)) return error.InvalidTransactionCut;
    // Every private owner write, including regenerated indexes and segments,
    // belongs to the same conservative workspace byte account.
    const objects = self.data_objects;
    self.data_objects = staging.objects();
    defer self.data_objects = objects;
    const payload = try TransactionLogWork.loadPayload(self.allocator, self.data_objects, request.work);
    defer if (payload) |bytes| self.allocator.free(bytes);
    if (!evaluate) {
        try self.authenticateTransactionLog(request.work);
        {
            var view = try self.transactionLogView(read.definition, target.partition.?, read_fence.guard());
            defer view.deinit();
            const frozen = try view.inspect(source.pin, read_fence.guard());
            if (!std.meta.eql(try frozen.guard(), request.guard)) return error.InvalidTransactionCut;
            _ = try view.basis();
            if (request.work == .queue_transfer) try view.validateTransferPayload(request.work.queue_transfer, read_fence.guard()) else try view.validatePayload(request.work, payload);
        }
        if (transfer_access) |*access| try self.validateTransactionTransfer(selected.destination.?, access, request.work, payload, false);
        staging.used = try std.math.add(u64, staging.used, if (payload) |bytes| bytes.len else 0);
        if (staging.used > staging.limit) return error.TransactionWorkspaceLimit;
        try c.OperationBinding.claimTransactionLogStatement(self.allocator, self.data_objects, request);
        head.pending = .{ .log = request };
        head.last_statement = request.statement.sequence;
        try self.publishTransactionWorkspace(progress, &head, &staging, write_fence.guard());
        try check(read_fence.guard());
        if (transfer_access) |*access| try access.checkCurrent();
        return null;
    }
    const prior = references: {
        var logs = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .participants, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
        defer logs.deinit();
        if (head.logs) |directory| try logs.restore(directory);
        const source_previous = if (try logs.get(target)) |item| item.participant.log.actions else null;
        const destination_previous: ?p.Transaction.Directory = if (selected.destination) |destination_source| blk: {
            break :blk if (try logs.get(destination_source.guard.target())) |item| item.participant.log.actions else null;
        } else null;
        break :references .{ .source = source_previous, .destination = destination_previous };
    };
    const previous = prior.source;
    const directory = sealed: {
        var actions = try s.LogTransactionActions.init(self.allocator, self.data_objects, begin.identity, request.guard, begin.limits.statements, begin.limits.workspace_bytes, self.options.resident_pages, self.options.index_work_bytes);
        defer actions.deinit();
        if (previous) |value| try actions.restore(value);
        const action_entry = request.work.entry(request.statement);
        if (action_entry.offset_progress) |issued| try actions.putOffset(action_entry.work, issued) else try actions.put(action_entry.work, if (request.work == .queue_transfer) null else payload);
        break :sealed try actions.seal();
    };
    var destination: ?TransactionTransferAdvance = null;
    const outcome: TransactionLogWork.Outcome = evaluated: {
        destination = self.evaluateTransactionLogStatement(read.definition, selected, prior.destination, &transfer_access, request, begin, directory, payload, write_fence.guard()) catch |err| {
            const reason: TransactionLogWork.Outcome.Reason = switch (err) {
                error.TransactionConflict => .conflict,
                error.QueueLeaseExpired => .lease_expired,
                error.QueueLeaseFenced => .lease_fenced,
                error.LogProducerConflict => .producer_conflict,
                error.LogOffsetConflict, error.LogGroupFenced => .offset_conflict,
                else => return err,
            };
            break :evaluated .{ .rejected = .{ .statement = request.statement, .reason = reason } };
        };
        break :evaluated .{ .provisional = .{ .statement = request.statement, .proposed = TransactionLogWork.Summary.proposed(request.work) } };
    };
    if (outcome == .provisional) {
        var logs = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .participants, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
        defer logs.deinit();
        if (head.logs) |value| try logs.restore(value);
        try logs.advanceLog(request.guard, previous, directory);
        if (destination) |next| try logs.advanceLog(next.guard, next.previous, next.directory);
        head.logs = try logs.seal();
    }
    const completed: TransactionWorkspace.StatementCompletion = .{ .log = .{ .request = request, .outcome = outcome } };
    try completed.validate();
    const result_record = try TransactionWorkspace.stage(staging.objects(), scope_value, TransactionWorkspace.statement_format, completed);
    head.statements = try TransactionWorkspace.put(&index, head.statements, request.statement.sequence, result_record, self.options.index_work_bytes);
    head.pending = null;
    try check(read_fence.guard());
    if (transfer_access) |*access| try access.checkCurrent();
    try self.publishTransactionWorkspace(progress, &head, &staging, write_fence.guard());
    try check(read_fence.guard());
    if (transfer_access) |*access| try access.checkCurrent();
    return outcome;
}

const TransactionTransferAdvance = struct { guard: p.Transaction.LogGuard, previous: ?p.Transaction.Directory, directory: p.Transaction.Directory };
fn evaluateTransactionLogStatement(self: *Self, definition: L.Definition, selected: TransactionLogSources, destination_previous: ?p.Transaction.Directory, transfer_access: *?TransactionTransferAccess, request: TransactionLogWork.Request, begin: p.Transaction.Begin, directory: p.Transaction.Directory, payload: ?[]const u8, guard_value: P.Guard) !?TransactionTransferAdvance {
    const environment = if (self.log_environment) |value| value.* else c.DirectTransactionLog.Environment{};
    const limits = TransactionLogWork.evaluationLimits(begin, request.statement.sequence);
    const origin = try begin.origin();
    {
        const target = (p.Transaction.Guard{ .log = request.guard }).target();
        const source = selected.source;
        var view = try self.transactionLogView(definition, target.partition.?, guard_value);
        defer view.deinit();
        view.clock(environment.clock);
        _ = try view.evaluate(source.pin, directory, limits, origin, environment.authority, guard_value);
    }
    if (transfer_access.*) |*access| {
        const source = selected.destination.?;
        const target = source.guard.target();
        const next = destination_actions: {
            var actions = try s.LogTransactionActions.init(self.allocator, self.data_objects, begin.identity, source.guard.log, begin.limits.statements, begin.limits.workspace_bytes, self.options.resident_pages, self.options.index_work_bytes);
            defer actions.deinit();
            if (destination_previous) |prior| try actions.restore(prior);
            try actions.put(request.work.destinationEntry(request.statement).?.work, payload);
            break :destination_actions try actions.seal();
        };
        var destination = try self.transactionLogView(access.definition, target.partition.?, access.read.guard());
        defer destination.deinit();
        destination.clock(environment.clock);
        _ = try destination.evaluate(source.pin, next, limits, origin, environment.authority, access.write.guard());
        try access.checkCurrent();
        return .{ .directory = next, .previous = destination_previous, .guard = source.guard.log };
    }
    return null;
}

/// Stage up to `max_batch` consecutive private statements against one observed
/// workspace basis without committing intermediate catalog WAL publications.
pub fn stageTransactionBatch(self: *Self, key: c.DirectClientToken.Key, basis: d.Position, sequence: u64, items: []const c.DirectTransactionRequest.BatchWrite, policy: Policy, out: *c.DirectTransactionRequest.StagedBatch) !void {
    try (c.DirectTransactionRequest.StageBatch{ .key = key, .basis = basis, .sequence = sequence, .items = items }).validate();
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    try self.requireTransactionMutation(progress.receipt);
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(progress.receipt.binding.intent.transaction.begin.limits.resident_bytes) };
    const parent = self.allocator;
    const retained = self.options.table_owner;
    self.options.table_owner = null;
    self.allocator = memory.allocator();
    defer {
        self.allocator = parent;
        self.options.table_owner = retained;
        std.debug.assert(memory.used == 0);
    }
    return self.stageTransactionBatchBounded(progress, basis, sequence, items, policy, out) catch |err|
        return if (err == error.OutOfMemory and memory.exhausted) error.TransactionMemoryLimit else err;
}

fn stageTransactionBatchBounded(self: *Self, progress: c.DirectClientToken.Progress, basis: d.Position, sequence: u64, items: []const c.DirectTransactionRequest.BatchWrite, policy: Policy, out: *c.DirectTransactionRequest.StagedBatch) !void {
    const head = try TransactionWorkspace.recover(self.allocator, self.data_objects, progress);
    const begin = head.acquired.cut.begin;
    if (begin.mode == .read_only) return error.ReadOnlyTransaction;
    if (try std.math.add(u64, sequence, items.len - 1) > begin.limits.statements) return error.TransactionStatementLimit;
    if (head.pending_control != null) return error.TransactionControlPending;
    if (head.pending != null) return error.TransactionStatementPending;
    if (sequence != head.last_statement + 1) return error.TransactionStatementConflict;
    if (!std.meta.eql(basis, head.revision)) return error.TransactionReadChanged;
    for (items) |item| {
        if (std.meta.eql(item.operation(), begin.identity.begin)) return error.TransactionIdentityConflict;
        if (item.destinationOperation()) |dest| if (std.meta.eql(dest, begin.identity.begin)) return error.TransactionIdentityConflict;
    }
    var staging: TransactionWorkspace.Staging = .{ .underlying = self.data_objects, .used = head.charged_bytes, .limit = begin.limits.workspace_bytes };
    var epoch: ?P.Guard.Fence = null;
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    var staged: c.DirectTransactionRequest.StagedBatch = .{ .count = @intCast(items.len) };
    for (items, 0..) |item, idx| {
        _ = scratch.reset(.retain_capacity);
        const seq = sequence + idx;
        switch (item) {
            .table, .kv => {
                const work: TransactionStateWork = if (item == .table) .{ .table = item.table } else .{ .kv = item.kv };
                const binding = switch (work) {
                    .table => |value| value.binding(),
                    .kv => |value| value.binding,
                };
                try progress.receipt.binding.key.connection.binding(binding);
                const state = try self.transactionTableStateBounded(progress, binding.target, policy);
                if ((state.root.kind == .kv) != (work == .kv)) return error.CatalogKindMismatch;
                var declaration = try s.TableDeclaration.load(scratch.allocator(), self.data_objects, state.root.declared());
                defer declaration.deinit();
                const native: s.TableDmlIntent.Request = switch (work) {
                    .table => |value| switch (value) {
                        .ddl => unreachable,
                        inline .rows, .statement => |v| try v.native(scratch.allocator()),
                    },
                    .kv => |value| blk: {
                        try value.validate(scratch.allocator());
                        const spec = (try s.KVDeclaration.fromPhysical(declaration.definition)).spec;
                        const changes = try value.decodeChanges(scratch.allocator(), spec);
                        break :blk .{ .binding = binding, .interpretation = state.root.declared(), .changes = try s.KVPartition.lower(scratch.allocator(), declaration.schema.schema, binding, changes), .ingestion = .bulk };
                    },
                };
                if (native.ingestion != .bulk) return error.InvalidTransactionWorkspace;
                if (!std.meta.eql(native.interpretation, state.root.declared())) return error.TableDefinitionChanged;
                var view = try self.transactionView(binding.target);
                defer view.deinit();
                try self.original(policy, binding);
                var write_fence: CutFence = .{ .underlying = try self.transactionStateGuard(scratch.allocator(), &view, try transactionWriteAccess(binding.action), binding.prerequisite, policy), .epoch = &epoch };
                try check(write_fence.guard());
                const result: TransactionWorkspace.Request = .{ .basis = head.revision, .statement = .{ .transaction = begin.identity, .sequence = seq, .intent = native.binding.intent }, .binding = native.binding, .intent = try s.TableDmlIntent.stage(scratch.allocator(), staging.objects(), native) };
                try result.validate();
                try check(write_fence.guard());
                staged.entries[idx] = .{ .state = result };
            },
            .document => |item_work| {
                const work = item_work.work;
                const target = work.partition();
                const read = try self.documentAuthorization(scratch.allocator(), target, .read, policy);
                const write = try self.documentAuthorization(scratch.allocator(), target, .mutate, policy);
                var read_fence: CutFence = .{ .underlying = read.guard, .epoch = &epoch };
                var write_fence: CutFence = .{ .underlying = write.guard, .epoch = &epoch };
                try check(read_fence.guard());
                try check(write_fence.guard());
                const source = try self.selectedDocumentSource(head, target);
                const request: DocumentWork.Request = .{ .statement = .{ .transaction = begin.identity, .sequence = seq, .intent = try work.digest() }, .basis = basis, .guard = source.guard.document, .work = work };
                try request.validate();
                const payload = if (item_work.payload) |encoded| try encoded.decode(scratch.allocator(), c.DirectTableProtocol.max_work_bytes) else "";
                try DocumentWork.stagePayload(staging.objects(), work, payload);
                try check(read_fence.guard());
                try check(write_fence.guard());
                staged.entries[idx] = .{ .document = request };
            },
            .log => |log_item| {
                const work = log_item.work;
                if (work == .append and work.append.capture != null and self.capture_owner == null) return error.SourceCaptureOperationRequired;
                try work.validate();
                try self.authenticateTransactionLog(work);
                const payload = if (log_item.payload) |encoded| try encoded.decode(scratch.allocator(), s.LogTransactionActions.max_payload_bytes) else null;
                const write = try self.logAuthorization(scratch.allocator(), work.kind(), work.target(), work.access(), policy);
                const read = if (work == .queue_transfer) try self.logAuthorization(scratch.allocator(), work.kind(), work.target(), .read, policy) else write;
                var read_fence: CutFence = .{ .underlying = read.guard, .epoch = &epoch };
                var write_fence: CutFence = .{ .underlying = write.guard, .epoch = &epoch };
                try check(read_fence.guard());
                try check(write_fence.guard());
                const selected = try self.transactionLogSources(begin, head.acquired.cut.sources, work);
                const source = selected.source;
                var transfer_access = try self.transactionTransferAccess(scratch.allocator(), work, policy, &epoch);
                const request: TransactionLogWork.Request = .{ .statement = .{ .transaction = begin.identity, .sequence = seq, .intent = try work.digest() }, .basis = basis, .guard = source.guard.log, .work = work };
                try request.validate();
                {
                    var view = try self.transactionLogView(read.definition, work.target().partition, read_fence.guard());
                    defer view.deinit();
                    const frozen = try view.inspect(source.pin, read_fence.guard());
                    if (!std.meta.eql(try frozen.guard(), source.guard.log)) return error.InvalidTransactionCut;
                    _ = try view.basis();
                    if (work == .queue_transfer) try view.validateTransferPayload(work.queue_transfer, read_fence.guard()) else try view.validatePayload(work, payload);
                }
                if (transfer_access) |*access| try self.validateTransactionTransfer(selected.destination.?, access, work, payload, false);
                try TransactionLogWork.stagePayload(staging.objects(), work, payload);
                try check(read_fence.guard());
                try check(write_fence.guard());
                if (transfer_access) |*access| try access.checkCurrent();
                staged.entries[idx] = .{ .log = request };
            },
        }
    }
    out.* = staged;
}

fn recordBatchCompletion(summary: *c.DirectTransactionRequest.BatchSummary, stored: TransactionWorkspace.StatementCompletion) !bool {
    summary.evaluated_count += 1;
    switch (stored) {
        .document => |completed| {
            summary.last_sequence = completed.request.statement.sequence;
            switch (completed.outcome) {
                .provisional => |provisional| {
                    summary.provisional_count += 1;
                    switch (provisional.result) {
                        .edit => summary.document_changes += 1,
                        .rows => |rows| {
                            summary.document_changes = try std.math.add(u64, summary.document_changes, rows.changed);
                            summary.rows_matched = try std.math.add(u64, summary.rows_matched, rows.matched);
                            summary.rows_affected = try std.math.add(u64, summary.rows_affected, rows.changed);
                        },
                    }
                    return true;
                },
                .rejected => |rejected| {
                    summary.rejection = .{ .statement = rejected.statement, .reason = .{ .document = rejected.reason } };
                    return false;
                },
            }
        },
        .state => |completed| {
            summary.last_sequence = completed.request.statement.sequence;
            switch (completed.outcome) {
                .provisional => |provisional| {
                    summary.provisional_count += 1;
                    summary.rows_matched = try std.math.add(u64, summary.rows_matched, provisional.matched);
                    summary.rows_affected = try std.math.add(u64, summary.rows_affected, provisional.affected);
                    return true;
                },
                .rejected => |rejected| {
                    summary.rejection = .{ .statement = rejected.statement, .reason = .{ .state = rejected.reason } };
                    return false;
                },
            }
        },
        .log => |completed| {
            summary.last_sequence = completed.request.statement.sequence;
            switch (completed.outcome) {
                .provisional => |provisional| {
                    summary.provisional_count += 1;
                    switch (provisional.proposed) {
                        .append => |append| summary.log_appended_rows = try std.math.add(u64, summary.log_appended_rows, append.rows),
                        .stream_offset => summary.log_advanced_offsets = try std.math.add(u64, summary.log_advanced_offsets, 1),
                        .queue_ack => summary.log_settled_acks = try std.math.add(u64, summary.log_settled_acks, 1),
                        .queue_transfer => summary.log_transfers = try std.math.add(u64, summary.log_transfers, 1),
                    }
                    return true;
                },
                .rejected => |rejected| {
                    summary.rejection = .{ .statement = rejected.statement, .reason = .{ .log = rejected.reason } };
                    return false;
                },
            }
        },
    }
}

/// Evaluate up to `max_batch` consecutive staged statements in memory and
/// commit the resulting private workspace head in one catalog WAL publication.
/// Stops at the first typed statement rejection while preserving earlier
/// provisional workspace updates in the batch.
pub fn executeTransactionBatch(self: *Self, key: c.DirectClientToken.Key, items: []const TransactionWorkspace.StatementWork, policy: Policy) !c.DirectTransactionRequest.BatchSummary {
    try (c.DirectTransactionRequest.ExecuteBatch{ .key = key, .items = items }).validate();
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    try self.requireTransactionMutation(progress.receipt);
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(progress.receipt.binding.intent.transaction.begin.limits.resident_bytes) };
    const parent = self.allocator;
    const retained = self.options.table_owner;
    self.options.table_owner = null;
    self.allocator = memory.allocator();
    defer {
        self.allocator = parent;
        self.options.table_owner = retained;
        std.debug.assert(memory.used == 0);
    }
    return self.executeTransactionBatchBounded(progress, items, policy) catch |err|
        return if (err == error.OutOfMemory and memory.exhausted) error.TransactionMemoryLimit else err;
}

fn executeTransactionBatchBounded(self: *Self, progress: c.DirectClientToken.Progress, items: []const TransactionWorkspace.StatementWork, policy: Policy) !c.DirectTransactionRequest.BatchSummary {
    var head = try TransactionWorkspace.recover(self.allocator, self.data_objects, progress);
    const begin = head.acquired.cut.begin;
    const first_sequence = items[0].statement().sequence;
    if (!std.meta.eql(items[0].statement().transaction, begin.identity)) return error.TransactionIdentityConflict;
    var guards_arena = std.heap.ArenaAllocator.init(self.allocator);
    defer guards_arena.deinit();
    var item_scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer item_scratch.deinit();
    var epoch: ?P.Guard.Fence = null;
    var db_fence: CutFence = .{ .underlying = try self.guard(guards_arena.allocator(), policy, null, null, .database), .epoch = &epoch };
    try check(db_fence.guard());

    const PreparedStateItem = struct {
        source: @FieldType(s.TransactionDirectory.Entry, "source"),
        interpretation: s.TableDeclaration.Stored,
        read: CutFence,
        write: CutFence,
    };
    const PreparedLogItem = struct {
        definition: L.Definition,
        selected: TransactionLogSources,
        read: CutFence,
        write: CutFence,
        transfer: ?TransactionTransferAccess,
    };
    const PreparedDocumentItem = struct { source: TransactionLogSource, definition: DocumentTree.Definition, read: CutFence, write: CutFence };
    const PreparedItem = union(enum) { state: PreparedStateItem, log: PreparedLogItem, document: PreparedDocumentItem };
    var prepared: [c.DirectTransactionRequest.max_batch]PreparedItem = undefined;
    {
        var sources = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .sources, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
        defer sources.deinit();
        try sources.restore(head.acquired.cut.sources);
        for (items, 0..) |item, idx| {
            _ = item_scratch.reset(.retain_capacity);
            switch (item) {
                .state => |request| {
                    var access = try self.transactionSnapshotAccess(guards_arena.allocator(), request.binding.target, begin.identity.begin, policy);
                    defer access.view.deinit();
                    var read_fence: CutFence = .{ .underlying = access.current, .epoch = &epoch };
                    try check(read_fence.guard());
                    try self.original(policy, request.binding);
                    var write_fence: CutFence = .{ .underlying = try self.transactionStateGuard(guards_arena.allocator(), &access.view, try transactionWriteAccess(request.binding.action), request.binding.prerequisite, policy), .epoch = &epoch };
                    try check(write_fence.guard());
                    const source = (try sources.get(s.TableTransaction.target(access.view.table.root)) orelse return error.TransactionObjectNotSelected).source;
                    var frozen = try access.view.table.inspectSnapshot(self.allocator, source.pin, read_fence.guard());
                    defer frozen.deinit();
                    if (!std.meta.eql((try source.guard.requirePagedState()), transactionTableGuard(frozen.root))) return error.InvalidTransactionCut;
                    prepared[idx] = .{ .state = .{ .source = source, .interpretation = frozen.root.declared(), .read = read_fence, .write = write_fence } };
                },
                .document => |request| {
                    const target = request.work.partition();
                    const read = try self.documentAuthorization(guards_arena.allocator(), target, .read, policy);
                    const write = try self.documentAuthorization(guards_arena.allocator(), target, .mutate, policy);
                    var read_fence: CutFence = .{ .underlying = read.guard, .epoch = &epoch };
                    var write_fence: CutFence = .{ .underlying = write.guard, .epoch = &epoch };
                    try check(read_fence.guard());
                    try check(write_fence.guard());
                    const source = (try sources.get((p.Transaction.Guard{ .document = request.guard }).target()) orelse return error.TransactionObjectNotSelected).source;
                    if (source.guard != .document or !std.meta.eql(source.guard.document, request.guard)) return error.InvalidTransactionCut;
                    prepared[idx] = .{ .document = .{ .definition = read.definition, .source = source, .read = read_fence, .write = write_fence } };
                },
                .log => |request| {
                    const write = try self.logAuthorization(guards_arena.allocator(), request.work.kind(), request.work.target(), request.work.access(), policy);
                    const read = if (request.work == .queue_transfer) try self.logAuthorization(guards_arena.allocator(), request.work.kind(), request.work.target(), .read, policy) else write;
                    var read_fence: CutFence = .{ .underlying = read.guard, .epoch = &epoch };
                    var write_fence: CutFence = .{ .underlying = write.guard, .epoch = &epoch };
                    try check(read_fence.guard());
                    try check(write_fence.guard());
                    const transfer_access = try self.transactionTransferAccess(guards_arena.allocator(), request.work, policy, &epoch);
                    const target: p.Transaction.Target = .{ .object = request.work.target().interpretation.object, .kind = if (request.work.kind() == .stream) .stream else .queue, .partition = request.work.target().partition };
                    const source = (try sources.get(target) orelse return error.TransactionObjectNotSelected).source;
                    if (source.guard != .log or !std.meta.eql(source.guard.log, request.guard)) return error.InvalidTransactionCut;
                    const destination = if (request.work == .queue_transfer) try transactionTransferSource(&sources, request.work) else null;
                    prepared[idx] = .{ .log = .{ .definition = read.definition, .selected = .{ .source = source, .destination = destination }, .read = read_fence, .write = write_fence, .transfer = transfer_access } };
                },
            }
        }
    }

    var staging: TransactionWorkspace.Staging = .{ .underlying = self.data_objects, .used = head.charged_bytes, .limit = begin.limits.workspace_bytes };
    var index = try s.TreeStore.init(self.allocator, staging.objects(), self.options.resident_pages);
    defer index.deinit();
    const record_scope = progress.receipt.binding.key.scope();
    var summary: c.DirectTransactionRequest.BatchSummary = .{
        .first_sequence = first_sequence,
        .last_sequence = first_sequence,
        .evaluated_count = 0,
        .provisional_count = 0,
        .rows_matched = 0,
        .rows_affected = 0,
        .log_appended_rows = 0,
        .log_settled_acks = 0,
        .log_advanced_offsets = 0,
        .log_transfers = 0,
        .rejection = null,
    };

    if (try TransactionWorkspace.get(TransactionWorkspace.StatementCompletion, self.allocator, &index, head.statements, first_sequence, record_scope, TransactionWorkspace.statement_format)) |first_stored| {
        for (items, 0..) |item, idx| {
            const stored = if (idx == 0) first_stored else (try TransactionWorkspace.get(TransactionWorkspace.StatementCompletion, self.allocator, &index, head.statements, first_sequence + idx, record_scope, TransactionWorkspace.statement_format) orelse return error.TransactionStatementConflict);
            try stored.validate();
            if (!std.meta.eql(stored.request(), item)) return error.TransactionStatementConflict;
            if (!try recordBatchCompletion(&summary, stored)) break;
        }
        for (prepared[0..items.len]) |*prepared_item| switch (prepared_item.*) {
            inline .state, .document => |*state_item| {
                try check(state_item.read.guard());
                try check(state_item.write.guard());
            },
            .log => |*log_item| {
                try check(log_item.read.guard());
                try check(log_item.write.guard());
                if (log_item.transfer) |*access| try access.checkCurrent();
            },
        };
        try check(db_fence.guard());
        try summary.validate();
        return summary;
    }

    if (begin.mode == .read_only) return error.ReadOnlyTransaction;
    if (try std.math.add(u64, first_sequence, items.len - 1) > begin.limits.statements) return error.TransactionStatementLimit;
    if (head.pending_control != null) return error.TransactionControlPending;
    if (head.pending != null) return error.TransactionStatementPending;
    if (first_sequence != head.last_statement + 1) return error.TransactionStatementConflict;
    const first_basis = switch (items[0]) {
        inline else => |value| value.basis,
    };
    if (!std.meta.eql(first_basis, head.revision)) return error.TransactionReadChanged;

    const original_objects = self.data_objects;
    defer self.data_objects = original_objects;
    for (items, prepared[0..items.len]) |item, *prepared_item| {
        _ = item_scratch.reset(.retain_capacity);
        switch (item) {
            .state => |request| {
                self.data_objects = original_objects;
                const state_item = &prepared_item.state;
                var intent = try s.TableDmlIntent.load(self.allocator, self.data_objects, request.intent);
                defer intent.deinit();
                try request.binding.requireSame(intent.request.binding);
                if (intent.request.ingestion != .bulk or !std.meta.eql(intent.request.interpretation, state_item.interpretation))
                    return error.InvalidTransactionWorkspace;
                staging.used = try std.math.add(u64, staging.used, request.intent.bytes);
                if (staging.used > staging.limit) return error.TransactionWorkspaceLimit;
                try c.OperationBinding.claimTransactionStatement(self.allocator, self.data_objects, request);
                var view = try self.transactionView(request.binding.target);
                defer view.deinit();
                const previous = try TransactionWorkspace.get(s.TableWorkspace.State, self.allocator, &index, head.tables, request.binding.target.object, record_scope, TransactionWorkspace.table_format);
                view.table.objects = staging.objects();
                var evaluator = try s.TableWorkspace.init(self.allocator, &view.table, begin, state_item.source.pin, previous, state_item.read.guard());
                defer evaluator.deinit();
                const outcome = try evaluator.execute(request.statement, intent.request, state_item.write.guard());
                const next_table = evaluator.state();
                try next_table.validate();
                const table_record = try TransactionWorkspace.stage(staging.objects(), record_scope, TransactionWorkspace.table_format, next_table);
                head.tables = try TransactionWorkspace.put(&index, head.tables, request.binding.target.object, table_record, self.options.index_work_bytes);
                const completed: TransactionWorkspace.StatementCompletion = .{ .state = .{ .request = request, .outcome = outcome } };
                try completed.validate();
                const result_record = try TransactionWorkspace.stage(staging.objects(), record_scope, TransactionWorkspace.statement_format, completed);
                head.statements = try TransactionWorkspace.put(&index, head.statements, request.statement.sequence, result_record, self.options.index_work_bytes);
                head.last_statement = request.statement.sequence;
                try check(state_item.read.guard());
                try check(state_item.write.guard());
                if (!try recordBatchCompletion(&summary, completed)) break;
            },
            .document => |request| {
                const doc = &prepared_item.document;
                self.data_objects = staging.objects();
                const payload = try DocumentWork.loadPayload(self.allocator, self.data_objects, request.work);
                defer self.allocator.free(payload);
                staging.used = try std.math.add(u64, staging.used, payload.len);
                if (staging.used > staging.limit) return error.TransactionWorkspaceLimit;
                {
                    const fence = doc.write.guard();
                    _ = try fence.acquire(fence.context);
                    defer fence.release(fence.context);
                    try c.OperationBinding.claimDocumentStatement(self.allocator, self.data_objects, request);
                }
                const outcome = try self.evaluateDocumentWork(begin, &head, &index, request, doc.source, doc.definition, doc.read.guard(), doc.write.guard(), payload);
                const completed: TransactionWorkspace.StatementCompletion = .{ .document = .{ .request = request, .outcome = outcome } };
                try completed.validate();
                const result_record = try TransactionWorkspace.stage(staging.objects(), record_scope, TransactionWorkspace.statement_format, completed);
                head.statements = try TransactionWorkspace.put(&index, head.statements, request.statement.sequence, result_record, self.options.index_work_bytes);
                head.last_statement = request.statement.sequence;
                try check(doc.read.guard());
                try check(doc.write.guard());
                if (!try recordBatchCompletion(&summary, completed)) break;
            },
            .log => |request| {
                const log_item = &prepared_item.log;
                self.data_objects = staging.objects();
                const payload = try TransactionLogWork.loadPayload(self.allocator, self.data_objects, request.work);
                defer if (payload) |bytes| self.allocator.free(bytes);
                const target = (p.Transaction.Guard{ .log = request.guard }).target();
                try self.authenticateTransactionLog(request.work);
                {
                    var view = try self.transactionLogView(log_item.definition, target.partition.?, log_item.read.guard());
                    defer view.deinit();
                    const frozen = try view.inspect(log_item.selected.source.pin, log_item.read.guard());
                    if (!std.meta.eql(try frozen.guard(), request.guard)) return error.InvalidTransactionCut;
                    _ = try view.basis();
                    if (request.work == .queue_transfer) try view.validateTransferPayload(request.work.queue_transfer, log_item.read.guard()) else try view.validatePayload(request.work, payload);
                }
                if (log_item.transfer) |*access| try self.validateTransactionTransfer(log_item.selected.destination.?, access, request.work, payload, false);
                staging.used = try std.math.add(u64, staging.used, if (payload) |bytes| bytes.len else 0);
                if (staging.used > staging.limit) return error.TransactionWorkspaceLimit;
                // OperationBinding claims go to the underlying data_objects store, just
                // like admitTransactionLog (which already redirected self.data_objects
                // to staging.objects(), metering immutable reservation bytes too!).
                try c.OperationBinding.claimTransactionLogStatement(self.allocator, self.data_objects, request);
                const prior = references: {
                    var logs = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .participants, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
                    defer logs.deinit();
                    if (head.logs) |directory| try logs.restore(directory);
                    const source_previous = if (try logs.get(target)) |found| found.participant.log.actions else null;
                    const destination_previous: ?p.Transaction.Directory = if (log_item.selected.destination) |destination_source| blk: {
                        break :blk if (try logs.get(destination_source.guard.target())) |found| found.participant.log.actions else null;
                    } else null;
                    break :references .{ .source = source_previous, .destination = destination_previous };
                };
                const previous = prior.source;
                const directory = sealed: {
                    var actions = try s.LogTransactionActions.init(self.allocator, self.data_objects, begin.identity, request.guard, begin.limits.statements, begin.limits.workspace_bytes, self.options.resident_pages, self.options.index_work_bytes);
                    defer actions.deinit();
                    if (previous) |value| try actions.restore(value);
                    const action_entry = request.work.entry(request.statement);
                    if (action_entry.offset_progress) |issued| try actions.putOffset(action_entry.work, issued) else try actions.put(action_entry.work, if (request.work == .queue_transfer) null else payload);
                    break :sealed try actions.seal();
                };
                var destination: ?TransactionTransferAdvance = null;
                const outcome: TransactionLogWork.Outcome = evaluated: {
                    destination = self.evaluateTransactionLogStatement(log_item.definition, log_item.selected, prior.destination, &log_item.transfer, request, begin, directory, payload, log_item.write.guard()) catch |err| {
                        const reason: TransactionLogWork.Outcome.Reason = switch (err) {
                            error.TransactionConflict => .conflict,
                            error.QueueLeaseExpired => .lease_expired,
                            error.QueueLeaseFenced => .lease_fenced,
                            error.LogProducerConflict => .producer_conflict,
                            error.LogOffsetConflict, error.LogGroupFenced => .offset_conflict,
                            else => return err,
                        };
                        break :evaluated .{ .rejected = .{ .statement = request.statement, .reason = reason } };
                    };
                    break :evaluated .{ .provisional = .{ .statement = request.statement, .proposed = TransactionLogWork.Summary.proposed(request.work) } };
                };
                if (outcome == .provisional) {
                    var logs = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .participants, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
                    defer logs.deinit();
                    if (head.logs) |value| try logs.restore(value);
                    try logs.advanceLog(request.guard, previous, directory);
                    if (destination) |next| try logs.advanceLog(next.guard, next.previous, next.directory);
                    head.logs = try logs.seal();
                }
                const completed: TransactionWorkspace.StatementCompletion = .{ .log = .{ .request = request, .outcome = outcome } };
                try completed.validate();
                const result_record = try TransactionWorkspace.stage(staging.objects(), record_scope, TransactionWorkspace.statement_format, completed);
                head.statements = try TransactionWorkspace.put(&index, head.statements, request.statement.sequence, result_record, self.options.index_work_bytes);
                head.last_statement = request.statement.sequence;
                try check(log_item.read.guard());
                try check(log_item.write.guard());
                if (log_item.transfer) |*access| try access.checkCurrent();
                if (!try recordBatchCompletion(&summary, completed)) break;
            },
        }
    }
    self.data_objects = original_objects;
    head.pending = null;
    for (prepared[0..items.len]) |*prepared_item| switch (prepared_item.*) {
        inline .state, .document => |*state_item| {
            try check(state_item.read.guard());
            try check(state_item.write.guard());
        },
        .log => |*log_item| {
            try check(log_item.read.guard());
            try check(log_item.write.guard());
            if (log_item.transfer) |*access| try access.checkCurrent();
        },
    };
    try self.publishTransactionWorkspace(progress, &head, &staging, db_fence.guard());
    try check(db_fence.guard());
    try summary.validate();
    return summary;
}

pub fn publishTransactionWorkspace(self: *Self, prior: c.DirectClientToken.Progress, head: *TransactionWorkspace.Head, staging: *TransactionWorkspace.Staging, current: P.Guard) !void {
    // Reserve the fixed metadata ceiling before staging. This conservative
    // charge includes header growth without a self-referential byte count.
    const charge = try std.math.add(u64, staging.used, TransactionWorkspace.max_bytes);
    const records = try self.transactionRecords(prior.receipt.binding.key);
    if (try std.math.add(u64, charge, records.bytes) > staging.limit) return error.TransactionWorkspaceLimit;
    var progress = prior;
    var next = self.store.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    progress.revision = .{ .partition = self.config().partition, .next_lsn = next.next_lsn };
    head.revision = progress.revision;
    head.charged_bytes = charge;
    try head.validate(progress);
    progress.record = try TransactionWorkspace.stage(staging.objects(), prior.receipt.binding.key.scope(), TransactionWorkspace.head_format, head.*);
    var index_batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &index_batch);
    defer self.store.index.end();
    try self.store.clientIndices(&next, progress);
    try self.store.publish(next, .{ .client_token = progress }, current);
    try check(current);
}

/// Caller-command recovery never substitutes a new native operation after an
/// uncertain response. The catalog retains definitive precondition refusals too.
pub fn transactionCall(self: *Self, key: c.DirectClientToken.Key, steps: u16, control: bool, request_cancel: bool, policy: Policy) anyerror!?c.DirectTransactionCall.Result {
    if (steps == 0 or steps > 256) return error.InvalidTransactionWork;
    var progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    if (progress.receipt.binding.intent != .transaction_call) return error.TransactionOperationRequired;
    const call = progress.receipt.binding.intent.transaction_call;
    if (control != (call.work == .settle)) return error.InvalidTransactionWork;
    if (try self.transactionCallOutcome(key, policy)) |result| {
        if (!progress.pending) return result;
    }
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const current = try self.guard(arena.allocator(), policy, null, null, .database);
    try check(current);
    if (request_cancel and !progress.cancel) {
        progress.cancel = true;
        try self.publishTransactionCall(&progress, null, current);
    }
    const result = self.executeTransactionCall(call, steps, policy) catch |err| {
        const reason = c.DirectTransactionCall.refusal(err) orelse return err;
        const rejected: c.DirectTransactionCall.Result = .{ .rejected = reason };
        try self.publishTransactionCall(&progress, rejected, current);
        return rejected;
    };
    if (result) |value| {
        if (value != .settled or value.settled.cleanup_complete) try self.publishTransactionCall(&progress, value, current);
    }
    return result;
}

pub fn transactionCallOutcome(self: *Self, key: c.DirectClientToken.Key, policy: Policy) anyerror!?c.DirectTransactionCall.Result {
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    if (progress.receipt.binding.intent != .transaction_call) return error.TransactionOperationRequired;
    const call = progress.receipt.binding.intent.transaction_call;
    if (progress.record) |reference| {
        const stored = try TransactionWorkspace.load(c.DirectTransactionCall.Stored, self.allocator, self.data_objects, reference, key.scope(), c.DirectTransactionCall.format);
        try stored.validate();
        if (!std.meta.eql(stored.call, call)) return error.TransactionIdentityConflict;
        if (stored.result == .rejected) return stored.result;
    }
    return self.observeTransactionCall(call, policy);
}

pub fn isPermanentCommitInvalidation(err: anyerror) bool {
    return switch (err) {
        error.TransactionConflict,
        error.LogDeclarationConflict,
        error.QueueLeaseExpired,
        error.QueueLeaseFenced,
        error.LogOffsetConflict,
        error.LogGroupFenced,
        error.LogProducerConflict,
        error.LogRetentionWindowElapsed,
        error.TransactionDeadlineElapsed,
        => true,
        else => false,
    };
}

fn observeTransactionCall(self: *Self, call: c.DirectTransactionCall, policy: Policy) anyerror!?c.DirectTransactionCall.Result {
    switch (call.work) {
        .begin => |work| {
            if (try self.clientToken(.{ .lookup = work.key }, policy) == null) return null;
            const observed = try self.inspectTransaction(work.key, policy);
            return if (observed.cut) |cut| .{ .begun = cut } else null;
        },
        .statement => |work| return if (try self.transactionStatementOutcome(work.key, work.request, policy)) |outcome| .{ .statement = outcome } else null,
        .document_statement => |work| return if (try self.transactionDocumentStatement(work.key, work.request, .inspect, policy)) |outcome| .{ .document_statement = outcome } else null,
        .log_statement => |work| return if (try self.transactionLogOutcome(work.key, work.request, policy)) |outcome| .{ .log_statement = outcome } else null,
        .savepoint => |work| {
            const outcome = try self.transactionSavepointOutcome(work.key, work.request, policy) orelse return null;
            return if (outcome.completed != null) .{ .savepoint = outcome } else null;
        },
        .settle => |work| {
            const observed = try self.inspectTransaction(work.key, policy);
            if (observed.attempt) |attempt| if (!std.meta.eql(attempt.operation, work.operation)) return error.TransactionIdentityConflict;
            return if (observed.observation == .decided) .{ .settled = observed } else null;
        },
    }
}

fn executeTransactionCall(self: *Self, call: c.DirectTransactionCall, steps: u16, policy: Policy) anyerror!?c.DirectTransactionCall.Result {
    if (call.work != .settle) if (try self.observeTransactionCall(call, policy)) |result| return result;
    switch (call.work) {
        .begin => |work| {
            _ = try self.beginTransaction(try call.beginRequest(), policy);
            return .{ .begun = (try self.acquireTransaction(work.key, policy)).cut };
        },
        .statement => |work| return .{ .statement = try self.executeTransactionStatement(work.key, work.request, policy) },
        .document_statement => |work| return .{ .document_statement = try self.executeTransactionDocument(work.key, work.request, policy) },
        .log_statement => |work| return .{ .log_statement = try self.executeTransactionLog(work.key, work.request, policy) },
        .savepoint => |work| {
            const result = try self.transactionSavepoint(work.key, work.request, steps, policy);
            return if (result.completed != null) .{ .savepoint = result } else null;
        },
        .settle => |work| {
            const result = self.settleTransaction(work.key, work.operation, work.command, steps, policy) catch |err| retry: {
                // An invalidated serializable commit cannot publish. Record the
                // abort through the same original attempt, never as new work.
                if (work.command != .commit or !isPermanentCommitInvalidation(err)) return err;
                break :retry try self.settleTransaction(work.key, work.operation, .abort, steps, policy);
            };
            return if (result.observation == .decided) .{ .settled = result } else null;
        },
    }
}

fn publishTransactionCall(self: *Self, progress: *c.DirectClientToken.Progress, result: ?c.DirectTransactionCall.Result, current: P.Guard) !void {
    var next = self.store.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    progress.revision = .{ .partition = self.config().partition, .next_lsn = next.next_lsn };
    if (result) |value| {
        try value.requireCall(progress.receipt.binding.intent.transaction_call);
        progress.pending = value == .settled and !value.settled.cleanup_complete;
        progress.record = try TransactionWorkspace.stage(self.data_objects, progress.receipt.binding.key.scope(), c.DirectTransactionCall.format, c.DirectTransactionCall.Stored{ .definition = p.Growth.current_definition, .call = progress.receipt.binding.intent.transaction_call, .result = value });
    }
    var index_batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &index_batch);
    defer self.store.index.end();
    try self.store.clientIndices(&next, progress.*);
    try self.store.publish(next, .{ .client_token = progress.* }, current);
    try check(current);
}

/// Observe a statement without admitting or evaluating it. Original provisional
/// evidence remains inspectable after the transaction has released its pins.
pub fn transactionStatementOutcome(self: *Self, key: c.DirectClientToken.Key, request: TransactionWorkspace.Request, policy: Policy) anyerror!?s.TableWorkspace.Outcome {
    try request.validate();
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    if (!std.meta.eql(request.statement.transaction, progress.receipt.binding.intent.transaction.begin.identity)) return error.TransactionIdentityConflict;
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(progress.receipt.binding.intent.transaction.begin.limits.resident_bytes) };
    const parent = self.allocator;
    const retained = self.options.table_owner;
    self.allocator = memory.allocator();
    self.options.table_owner = null;
    defer {
        self.allocator = parent;
        self.options.table_owner = retained;
        std.debug.assert(memory.used == 0);
    }
    const head = try self.transactionObservationHead(progress) orelse return null;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var view = try self.transactionView(request.binding.target);
    defer view.deinit();
    const read = try self.transactionStateGuard(arena.allocator(), &view, .read, null, policy);
    const write = try self.transactionStateGuard(arena.allocator(), &view, try transactionWriteAccess(request.binding.action), request.binding.prerequisite, policy);
    try check(read);
    try check(write);
    var index = try s.TreeStore.init(self.allocator, self.data_objects, self.options.resident_pages);
    defer index.deinit();
    const stored = try TransactionWorkspace.get(TransactionWorkspace.StatementCompletion, self.allocator, &index, head.statements, request.statement.sequence, key.scope(), TransactionWorkspace.statement_format) orelse return null;
    try stored.validate();
    if (stored != .state) return error.TransactionStatementConflict;
    const completed = stored.state;
    if (!std.meta.eql(completed.request, request)) return error.TransactionStatementConflict;
    try check(read);
    try check(write);
    return completed.outcome;
}

pub fn transactionLogOutcome(self: *Self, key: c.DirectClientToken.Key, request: TransactionLogWork.Request, policy: Policy) !?TransactionLogWork.Outcome {
    try request.validate();
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    if (!std.meta.eql(request.statement.transaction, progress.receipt.binding.intent.transaction.begin.identity)) return error.TransactionIdentityConflict;
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(progress.receipt.binding.intent.transaction.begin.limits.resident_bytes) };
    const parent = self.allocator;
    self.allocator = memory.allocator();
    defer {
        self.allocator = parent;
        std.debug.assert(memory.used == 0);
    }
    return self.transactionLogOutcomeBounded(progress, request, policy) catch |err| return if (err == error.OutOfMemory and memory.exhausted) error.TransactionMemoryLimit else err;
}

fn transactionLogOutcomeBounded(self: *Self, progress: c.DirectClientToken.Progress, request: TransactionLogWork.Request, policy: Policy) !?TransactionLogWork.Outcome {
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    const write = try self.logAuthorization(scratch.allocator(), request.work.kind(), request.work.target(), request.work.access(), policy);
    const read = if (request.work == .queue_transfer) try self.logAuthorization(scratch.allocator(), request.work.kind(), request.work.target(), .read, policy) else write;
    var epoch: ?P.Guard.Fence = null;
    var read_fence: CutFence = .{ .underlying = read.guard, .epoch = &epoch };
    var write_fence: CutFence = .{ .underlying = write.guard, .epoch = &epoch };
    try check(read_fence.guard());
    try check(write_fence.guard());
    var transfer_access = try self.transactionTransferAccess(scratch.allocator(), request.work, policy, &epoch);
    var outcome: ?TransactionLogWork.Outcome = null;
    if (try self.transactionObservationHead(progress)) |head| {
        var index = try s.TreeStore.init(self.allocator, self.data_objects, self.options.resident_pages);
        defer index.deinit();
        if (try TransactionWorkspace.get(TransactionWorkspace.StatementCompletion, self.allocator, &index, head.statements, request.statement.sequence, progress.receipt.binding.key.scope(), TransactionWorkspace.statement_format)) |stored| {
            try stored.validate();
            if (stored != .log or !std.meta.eql(stored.log.request, request)) return error.TransactionStatementConflict;
            outcome = stored.log.outcome;
        }
    }
    try check(read_fence.guard());
    try check(write_fence.guard());
    if (transfer_access) |*access| try access.checkCurrent();
    return outcome;
}

pub fn transactionSavepointOutcome(self: *Self, key: c.DirectClientToken.Key, request: c.DirectTransactionSavepoint.Request, policy: Policy) anyerror!?c.DirectTransactionSavepoint.Result {
    try request.validate();
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    if (!std.meta.eql(request.transaction, progress.receipt.binding.intent.transaction.begin.identity)) return error.TransactionIdentityConflict;
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(progress.receipt.binding.intent.transaction.begin.limits.resident_bytes) };
    const parent = self.allocator;
    const retained = self.options.table_owner;
    self.allocator = memory.allocator();
    self.options.table_owner = null;
    defer {
        self.allocator = parent;
        self.options.table_owner = retained;
        std.debug.assert(memory.used == 0);
    }
    const head = try self.transactionObservationHead(progress) orelse return null;
    var index = try s.TreeStore.init(self.allocator, self.data_objects, self.options.resident_pages);
    defer index.deinit();
    if (try TransactionWorkspace.get(c.DirectTransactionSavepoint.Result, self.allocator, &index, head.controls, request.sequence, key.scope(), c.DirectTransactionSavepoint.result_format)) |result| {
        try result.validate();
        if (!std.meta.eql(result.request, request)) return error.TransactionControlConflict;
        return result;
    }
    if (head.pending_control) |control_pending| if (std.meta.eql(control_pending.result.request, request)) return control_pending.result;
    return null;
}

fn transactionObservationHead(self: *Self, progress: c.DirectClientToken.Progress) !?TransactionWorkspace.Head {
    if (progress.record == null) return null;
    if (progress.record.?.format == TransactionControl.format) return (try TransactionControl.load(self.allocator, self.data_objects, progress)).workspace;
    return try TransactionWorkspace.recover(self.allocator, self.data_objects, progress);
}

/// Named private-root controls retain exact accepted identities across retries.
pub fn transactionSavepoint(self: *Self, key: c.DirectClientToken.Key, request: c.DirectTransactionSavepoint.Request, steps: u16, policy: Policy) anyerror!c.DirectTransactionSavepoint.Result {
    if (steps == 0 or steps > 256) return error.InvalidTransactionWork;
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    try self.requireTransactionMutation(progress.receipt);
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(progress.receipt.binding.intent.transaction.begin.limits.resident_bytes) };
    const parent = self.allocator;
    const retained = self.options.table_owner;
    self.allocator = memory.allocator();
    self.options.table_owner = null;
    defer {
        self.allocator = parent;
        self.options.table_owner = retained;
        std.debug.assert(memory.used == 0);
    }
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    var epoch: ?P.Guard.Fence = null;
    var fence: CutFence = .{ .underlying = try self.guard(scratch.allocator(), policy, null, null, .database), .epoch = &epoch };
    try check(fence.guard());
    const result = c.DirectTransactionSavepoint.apply(self, progress, request, steps, policy, fence.guard()) catch |err| return if (err == error.OutOfMemory and memory.exhausted) error.TransactionMemoryLimit else err;
    try check(fence.guard());
    return result;
}

/// Return the current accepted private root under current SELECT permission.
/// It is evaluation state, never an accepted Table recovery checkpoint.
pub fn transactionTableState(self: *Self, key: c.DirectClientToken.Key, object: d.Object, policy: Policy) !s.TableWorkspace.State {
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(progress.receipt.binding.intent.transaction.begin.limits.resident_bytes) };
    const parent = self.allocator;
    const retained = self.options.table_owner;
    // Transaction Table owners belong to this temporary budget. Borrowing a
    // resident owner would bypass it; retaining a new one would outlive it.
    self.options.table_owner = null;
    self.allocator = memory.allocator();
    defer {
        self.allocator = parent;
        self.options.table_owner = retained;
        std.debug.assert(memory.used == 0);
    }
    return self.transactionTableStateBounded(progress, object, policy) catch |err|
        return if (err == error.OutOfMemory and memory.exhausted) error.TransactionMemoryLimit else err;
}

fn transactionTableStateBounded(self: *Self, progress: c.DirectClientToken.Progress, object: d.Object, policy: Policy) !s.TableWorkspace.State {
    const head = try TransactionWorkspace.recover(self.allocator, self.data_objects, progress);
    const begin = head.acquired.cut.begin;
    try begin.identity.requireObject(object);
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    var access = try self.transactionSnapshotAccess(scratch.allocator(), object, begin.identity.begin, policy);
    defer access.view.deinit();
    var sources = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .sources, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
    defer sources.deinit();
    try sources.restore(head.acquired.cut.sources);
    const source = (try sources.get(s.TableTransaction.target(access.view.table.root)) orelse return error.TransactionObjectNotSelected).source;
    var index = try s.TreeStore.init(self.allocator, self.data_objects, self.options.resident_pages);
    defer index.deinit();
    const previous = try TransactionWorkspace.get(s.TableWorkspace.State, self.allocator, &index, head.tables, object.object, progress.receipt.binding.key.scope(), TransactionWorkspace.table_format);
    var evaluator = try s.TableWorkspace.init(self.allocator, &access.view.table, begin, source.pin, previous, access.current);
    defer evaluator.deinit();
    try check(access.current);
    return evaluator.state();
}

/// Validate the active revision before opening any private cursor or metadata.
pub fn transactionReadHead(self: *Self, context: c.DirectTransactionRead.Context, policy: Policy) anyerror!TransactionWorkspace.Head {
    try context.validate();
    const progress = (try self.clientProgress(.{ .inspect = context.key }, policy)).state orelse return error.ClientOperationMissing;
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    if (!std.meta.eql(progress.revision, context.revision)) return error.TransactionReadChanged;
    const head = try TransactionWorkspace.recover(self.allocator, self.data_objects, progress);
    if (head.pending_control != null) return error.TransactionControlPending;
    if (head.pending != null) return error.TransactionStatementPending;
    return head;
}

pub fn documentReadView(self: *Self, head: TransactionWorkspace.Head, target: p.DocumentOperation.Partition, policy: Policy) !p.Transaction.DocumentReadView {
    const begin = head.acquired.cut.begin;
    var guards = std.heap.ArenaAllocator.init(self.allocator);
    defer guards.deinit();
    const authorized = try self.documentAuthorization(guards.allocator(), target, .read, policy);
    const source = try self.selectedDocumentSource(head, target);
    var owner = try self.transactionDocumentView(authorized.definition, target.partition, authorized.guard);
    defer owner.deinit();
    const frozen = try owner.inspectTransactionPin(source.pin, authorized.guard);
    if (!std.meta.eql(frozen.identity, begin.identity) or !std.meta.eql(frozen.guard, source.guard.document)) return error.InvalidTransactionCut;
    const actions = if (head.logs) |directory| blk: {
        var private = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .participants, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
        defer private.deinit();
        try private.restore(directory);
        const item = try private.get(source.guard.target()) orelse break :blk null;
        if (item.participant != .document) return error.InvalidTransactionWorkspace;
        break :blk item.participant.document.actions;
    } else null;
    try check(authorized.guard);
    const view: p.Transaction.DocumentReadView = .{ .cut = head.acquired.cut, .revision = head.revision, .last_statement = head.last_statement, .source = source.guard.document, .pin = source.pin, .actions = actions };
    try view.validate();
    return view;
}

pub fn readTransactionDocument(self: *Self, output: std.mem.Allocator, head: TransactionWorkspace.Head, request: s.DocumentTransaction.Read, policy: Policy) !s.DocumentTransaction.ReadResult {
    const target = request.partition();
    const begin = head.acquired.cut.begin;
    const object = target.interpretation.object;
    try begin.identity.requireObject(object);
    var guards = std.heap.ArenaAllocator.init(self.allocator);
    defer guards.deinit();
    const authorized = try self.documentAuthorization(guards.allocator(), target, .read, policy);
    const source = try self.selectedDocumentSource(head, target);
    var owner = try self.transactionDocumentView(authorized.definition, target.partition, authorized.guard);
    defer owner.deinit();
    const frozen = try owner.inspectTransactionPin(source.pin, authorized.guard);
    if (!std.meta.eql(frozen.identity, begin.identity) or !std.meta.eql(frozen.guard, source.guard.document)) return error.InvalidTransactionCut;
    if (head.logs) |directory| {
        var private = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .participants, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
        defer private.deinit();
        try private.restore(directory);
        if (try private.get(source.guard.target())) |item| {
            if (item.participant != .document) return error.InvalidTransactionWorkspace;
            const root = try s.DocumentTransactionActions.load(self.data_objects, begin.identity, item.participant.document.actions orelse return error.InvalidTransactionWorkspace);
            return owner.readTransaction(output, frozen, source.pin, root.workspace, request, authorized.guard);
        }
    }
    return owner.readTransaction(output, frozen, source.pin, null, request, authorized.guard);
}

fn overlayTransactionRead(self: *Self, view: *View, context: c.DirectTransactionRead.Context, current: P.Guard, policy: Policy) !void {
    const head = try self.transactionReadHead(context, policy);
    const begin = head.acquired.cut.begin;
    const object = view.table.root.interpretation.object;
    try begin.identity.requireObject(object);
    var sources = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .sources, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
    defer sources.deinit();
    try sources.restore(head.acquired.cut.sources);
    const source = (try sources.get(s.TableTransaction.target(view.table.root)) orelse return error.TransactionObjectNotSelected).source;
    var frozen = try view.table.inspectSnapshot(self.allocator, source.pin, current);
    defer frozen.deinit();
    if (!std.meta.eql(transactionTableGuard(frozen.root), (try source.guard.requirePagedState()))) return error.InvalidTransactionCut;
    var index = try s.TreeStore.init(self.allocator, self.data_objects, self.options.resident_pages);
    defer index.deinit();
    const prior = try TransactionWorkspace.get(s.TableWorkspace.State, self.allocator, &index, head.tables, object.object, context.key.scope(), TransactionWorkspace.table_format);
    var evaluator = try s.TableWorkspace.init(self.allocator, &view.table, begin, source.pin, prior, current);
    defer evaluator.deinit();
    const state = evaluator.state();
    const observation = try c.DirectTransactionRead.view(context, head, (try source.guard.requirePagedState()), state);
    var declaration = try s.TableDeclaration.load(self.allocator, self.data_objects, state.root.declared());
    defer declaration.deinit();
    var options = self.options.table;
    options.control = null;
    options.kind = state.root.kind;
    var table = try P.init(self.allocator, state.root.partition, declaration.definition, self.data_log, self.data_objects, options);
    errdefer table.deinit();
    table.workspace = true;
    table.workspace_read = observation;
    table.root = state.root;
    table.recovery_required = false;
    const properties = try Properties.decode(self.allocator, declaration.definition.properties);
    try check(current);
    // Private roots and their temporary allocator must never enter an ordinary
    // Table owner cache or a public recovery hint.
    view.table.deinit();
    view.* = .{ .table = table, .properties = properties, .document = properties.document };
}

fn resolveTransactionRead(self: *Self, allocator: std.mem.Allocator, context: c.DirectTransactionRead.Context, namespace_id: u64, name: a.Name, kind: s.TableDeclaration.Kind, policy: Policy) !?View {
    _ = allocator;
    const head = try self.transactionReadHead(context, policy);
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    const initial = try self.guard(scratch.allocator(), policy, try self.schema(namespace_id), null, .schema);
    try check(initial);
    const position = head.acquired.cut.begin.catalog;
    var frames = try self.store.log.read(self.allocator, position.partition, position.next_lsn - 1, 1);
    defer frames.deinit();
    if (frames.frames.len != 1) return error.CatalogHistoryMissing;
    const frozen = try Store.decodeFrame(self.allocator, frames.frames[0], position.partition, position.next_lsn - 1);
    const value = try self.store.tree().get(frozen.root.names, try r.nameKey(namespace_id, name)) orelse return null;
    const proposed = try r.fromValue(r.Name, self.allocator, value);
    if (proposed.namespace != namespace_id or !std.meta.eql(proposed.name, name)) return error.CatalogNameHashCollision;
    const entry_raw = try self.store.tree().get(frozen.root.objects, try r.idKey(proposed.object)) orelse return error.InvalidDirectCatalogName;
    const target = try r.fromValue(r.Entry, self.allocator, entry_raw);
    try target.validate(self.config());
    if (target.seed == null or target.seed.?.kind != kind) {
        try check(initial);
        return null;
    }
    const object: d.Object = .{ .scope = self.config().scope, .branch = self.config().branch, .object = proposed.object };
    if (kind == .kv) {
        var access = try self.kvAccess(scratch.allocator(), object, .read, false, null, policy);
        errdefer access.view.deinit();
        if (access.view.properties.namespace != namespace_id or !std.meta.eql(access.view.properties.name, name)) return error.InvalidTransactionRead;
        try check(access.current);
        return access.view;
    }
    var access = try self.readAccess(scratch.allocator(), object, policy, false);
    errdefer access.view.deinit();
    if (access.view.properties.namespace != namespace_id or !std.meta.eql(access.view.properties.name, name)) return error.InvalidTransactionRead;
    try check(access.current);
    return access.view;
}

const TransactionControl = c.DirectTransactionControl;

/// Resume accepted work only. An idle active transaction stays active; no new
/// statement, commit attempt or abort is chosen by maintenance.
pub fn resumeTransaction(self: *Self, key: c.DirectClientToken.Key, steps: u16, policy: Policy) !TransactionControl.Status {
    if (steps == 0 or steps > 256) return error.InvalidTransactionWork;
    const observed = try self.inspectTransaction(key, policy);
    if (observed.attempt) |attempt| return self.settleTransaction(key, attempt.operation, .commit, steps, policy);
    if (!observed.pending_statement and !observed.pending_control) return observed;
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    const head = try TransactionWorkspace.recover(self.allocator, self.data_objects, progress);
    if (head.pending_control) |control_pending| {
        _ = try self.transactionSavepoint(key, control_pending.result.request, steps, policy);
    } else switch (head.pending orelse return error.InvalidTransactionWorkspace) {
        .state => |request| _ = try self.executeTransactionStatement(key, request, policy),
        .document => |request| _ = try self.transactionDocumentStatement(key, request, .execute, policy),
        .log => |request| _ = try self.executeTransactionLog(key, request, policy),
    }
    return self.inspectTransaction(key, policy);
}

/// Inspect original transaction knowledge without acquiring a cut or deciding.
/// The host serializes database publication while this method observes owners.
pub fn inspectTransaction(self: *Self, key: c.DirectClientToken.Key, policy: Policy) !TransactionControl.Status {
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    return self.inspectAcceptedTransaction(self.allocator, progress, policy);
}

fn inspectAcceptedTransaction(self: *Self, allocator: std.mem.Allocator, progress: c.DirectClientToken.Progress, policy: Policy) !TransactionControl.Status {
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    const begin = progress.receipt.binding.intent.transaction.begin;
    var result: TransactionControl.Status = .{ .revision = progress.revision, .begin = begin, .acquired = false, .cut = null, .last_statement = 0, .pending_statement = false, .last_control = 0, .pending_control = false, .savepoints = 0, .attempt = null, .observation = .not_observed, .cleanup_complete = false };
    const reference = progress.record orelse return result;
    if (reference.format != TransactionControl.format) {
        const head = try TransactionWorkspace.recover(allocator, self.data_objects, progress);
        result.acquired = true;
        result.cut = head.acquired.cut;
        result.last_statement = head.last_statement;
        result.pending_statement = head.pending != null;
        result.last_control = head.last_control;
        result.pending_control = head.pending_control != null;
        result.savepoints = head.savepoint_count;
        return result;
    }
    const control = try TransactionControl.load(allocator, self.data_objects, progress);
    result.acquired = control.workspace != null;
    result.cut = if (control.workspace) |head| head.acquired.cut else null;
    result.last_statement = control.binding.attempt.last_statement;
    if (control.workspace) |head| result.last_control = head.last_control;
    result.attempt = control.binding.attempt;
    result.cleanup_complete = control.cleanup_complete;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    var journal = try s.TransactionDecisionLog.init(allocator, self.data_log, self.data_objects, progress.receipt.coordination.?, control.binding);
    try journal.recover();
    result.observation = try journal.observe(try self.guard(arena.allocator(), policy, null, null, .database));
    if (control.decision) |known| {
        if (result.observation != .decided or !std.meta.eql(known, result.observation.decided)) return error.InvalidTransactionControl;
    }
    return result;
}

/// Resume the original attempt in bounded participant preparation/cleanup units.
/// The embedding host excludes ALL database publication throughout the call.
/// This exclusion plus one unchanged policy/writer epoch closes validation to
/// decision races without retaining one in-memory guard per participant.
/// Abort requests race through the same journal; they cannot undo a commit.
pub fn recoverTransaction(self: *Self, request: c.DirectTransactionRequest.Recover, original_policy: Policy) !?c.DirectTransactionRequest.Recovery {
    try request.validate();
    if (!request.key.connection.matches(self.config())) return error.CatalogIdentityConflict;
    var checked: TransactionPolicy = .{ .original = original_policy, .condition = request.execution, .recovery = true };
    const policy = checked.policy();
    var guards = std.heap.ArenaAllocator.init(self.allocator);
    defer guards.deinit();
    const current = try self.guard(guards.allocator(), policy, null, null, .database);
    try check(current);
    try self.store.refresh();
    const progress = try self.store.clientTokenState(request.key) orelse {
        try check(current);
        return null;
    };
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    const reference = progress.receipt.binding.intent.transaction;
    if (reference.purpose != .interactive or !std.meta.eql(reference.begin.execution, @as(?p.Transaction.Execution, request.execution)))
        return error.TransactionIdentityConflict;
    if (request.work == .settle) {
        var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(reference.begin.limits.resident_bytes) };
        const parent = self.allocator;
        const retained = self.options.table_owner;
        self.options.table_owner = null;
        self.allocator = memory.allocator();
        defer {
            self.allocator = parent;
            self.options.table_owner = retained;
            std.debug.assert(memory.used == 0);
        }
        const work = request.work.settle;
        self.settleTransactionBounded(progress, work.operation, .abort, work.steps, policy) catch |err|
            return if (err == error.OutOfMemory and memory.exhausted) error.TransactionMemoryLimit else err;
    }
    const latest = try self.store.clientTokenState(request.key) orelse return error.ClientOperationMissing;
    const observed = try self.inspectAcceptedTransaction(self.allocator, latest, policy);
    var input: ?c.DirectQueue.Receipt = null;
    if (request.close_input and observed.cleanup_complete) {
        const environment = self.log_environment orelse return error.LogTimeUnavailable;
        input = try c.DirectQueue.closeExecutionInput(guards.allocator(), self, environment.clock, request.execution, policy);
    }
    try check(current);
    return .{ .status = observed, .input = input };
}

pub fn settleTransaction(self: *Self, key: c.DirectClientToken.Key, operation: d.Operation, command: TransactionControl.Command, steps: u16, policy: Policy) !TransactionControl.Status {
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return error.ClientOperationMissing;
    if (progress.receipt.binding.intent != .transaction) return error.TransactionOperationRequired;
    try self.requireTransactionMutation(progress.receipt);
    if (steps == 0) return error.InvalidTransactionWork;
    var memory: c.fuze.MemoryBudget = .{ .parent = self.allocator, .limit = @intCast(progress.receipt.binding.intent.transaction.begin.limits.resident_bytes) };
    const parent = self.allocator;
    const retained = self.options.table_owner;
    self.options.table_owner = null;
    self.allocator = memory.allocator();
    defer {
        self.allocator = parent;
        self.options.table_owner = retained;
        std.debug.assert(memory.used == 0);
    }
    self.settleTransactionBounded(progress, operation, command, steps, policy) catch |err| return if (err == error.OutOfMemory and memory.exhausted) error.TransactionMemoryLimit else err;
    return self.inspectTransaction(key, policy);
}

fn transactionView(self: *Self, object: d.Object) !View {
    if (!std.meta.eql(object.scope, self.config().scope) or object.branch != self.config().branch) return error.CatalogDenied;
    const target = try self.entry(object.object) orelse return error.CatalogDenied;
    return self.openTransaction(self.allocator, target, false, true);
}

fn transactionLogView(self: *Self, definition: L.Definition, ordinal: u32, guard_value: P.Guard) !c.DirectTransactionLog {
    return c.DirectTransactionLog.open(self.allocator, self, definition, ordinal, guard_value, self.options.logs);
}

pub fn streamRecoverySlot(self: *const Self, object: u64) ?*?s.StreamPartition.RecoveryState {
    if (self.options.stream_recovery) |slot| return slot;
    if (self.options.stream_recoveries) |slots| return &slots[@intCast(object % slots.len)];
    return null;
}

pub fn queueRecoverySlot(self: *const Self, object: u64) ?*?s.QueuePartition.RecoveryState {
    if (self.options.queue_recovery) |slot| return slot;
    if (self.options.queue_recoveries) |slots| return &slots[@intCast(object % slots.len)];
    return null;
}

fn publishTransactionControl(self: *Self, progress: *c.DirectClientToken.Progress, control: *TransactionControl.State, guard_value: P.Guard) !void {
    var next = self.store.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    progress.revision = .{ .partition = self.config().partition, .next_lsn = next.next_lsn };
    progress.pending = !control.cleanup_complete;
    control.revision = progress.revision;
    try control.validate(progress.*);
    progress.record = try TransactionWorkspace.stage(self.data_objects, progress.receipt.binding.key.scope(), TransactionControl.format, control.*);
    var index_batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &index_batch);
    defer self.store.index.end();
    try self.store.clientIndices(&next, progress.*);
    try self.store.publish(next, .{ .client_token = progress.* }, guard_value);
    try check(guard_value);
}

fn freezeTransaction(self: *Self, progress: *c.DirectClientToken.Progress, operation: d.Operation, command: TransactionControl.Command, guard_value: P.Guard) !TransactionControl.State {
    if (progress.record != null and progress.record.?.format == TransactionControl.format) {
        const control = try TransactionControl.load(self.allocator, self.data_objects, progress.*);
        if (!std.meta.eql(control.binding.attempt.operation, operation)) return error.TransactionIdentityConflict;
        return control;
    }
    const begin = progress.receipt.binding.intent.transaction.begin;
    const head = if (progress.record != null) try TransactionWorkspace.recover(self.allocator, self.data_objects, progress.*) else null;
    if (command == .commit) {
        if ((try self.transactionRecords(progress.receipt.binding.key)).pending != 0) return error.TransactionRecordPending;
        if (head == null) return error.TransactionCutNotAcquired;
        if (head.?.pending_control != null) return error.TransactionControlPending;
        if (head.?.pending != null) return error.TransactionStatementPending;
    }
    var selected = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, if (head != null) .sources else .participants, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
    defer selected.deinit();
    try selected.restore(if (head) |value| value.acquired.cut.sources else begin.objects);
    var participants = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .participants, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
    defer participants.deinit();
    var private_logs = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .participants, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
    defer private_logs.deinit();
    if (head) |value| if (value.logs) |directory| try private_logs.restore(directory);
    var index = try s.TreeStore.init(self.allocator, self.data_objects, self.options.resident_pages);
    defer index.deinit();
    var after: ?s.TransactionDirectory.Cursor = null;
    while (true) {
        const page = try selected.page(after);
        for (page.entries) |slot| if (slot) |entry_value| {
            const selected_guard = if (head != null) entry_value.source.guard else entry_value.participant.guard();
            if (selected_guard == .document) {
                const private = try private_logs.get(entry_value.target());
                if (private) |v| if (v.participant != .document or !std.meta.eql(v.participant.document.guard, selected_guard.document)) return error.InvalidTransactionWorkspace;
                try participants.put(.{ .participant = .{ .document = .{ .guard = selected_guard.document, .actions = if (private) |v| v.participant.document.actions else null } } });
                continue;
            }
            if (selected_guard == .log) {
                const private = try private_logs.get(entry_value.target());
                if (private) |value| if (value.participant != .log or !std.meta.eql(value.participant.log.guard, selected_guard.log)) return error.InvalidTransactionWorkspace;
                try participants.put(.{ .participant = .{ .log = .{ .guard = selected_guard.log, .actions = if (private) |value| value.participant.log.actions else null } } });
                continue;
            }
            const guard_basis = try selected_guard.requirePagedState();
            const private = if (head) |value| try TransactionWorkspace.get(s.TableWorkspace.State, self.allocator, &index, value.tables, entry_value.object().object, progress.receipt.binding.key.scope(), TransactionWorkspace.table_format) else null;
            try participants.put(.{ .participant = .{ .state = .{ .kind = selected_guard.state.kind, .guard = guard_basis, .access = if (private != null) .write else .read } } });
        };
        after = page.next orelse break;
    }
    const binding: s.TransactionDecisionLog.Binding = .{ .begin = begin, .attempt = .{
        .definition = p.Growth.current_definition,
        .transaction = begin.identity,
        .operation = operation,
        .cut = if (head) |value| (try value.acquired.stage(self.data_objects, progress.receipt)).content else begin.objects.content,
        .workspace = if (progress.record) |reference| reference.content else begin.objects.content,
        .participants = try participants.seal(),
        .writes = participants.root.writes,
        .last_statement = if (head) |value| value.last_statement else 0,
    } };
    try binding.validate();
    try check(guard_value);
    try c.OperationBinding.claimTransactionAttempt(self.allocator, self.data_objects, binding);
    var control: TransactionControl.State = .{ .definition = p.Growth.current_definition, .revision = progress.revision, .binding = binding, .abort_requested = command == .abort, .workspace = head, .preparations = null, .prepared_after = null, .preparation_complete = false, .decision = null, .cleanup_after = null, .cleanup_complete = false };
    try self.publishTransactionControl(progress, &control, guard_value);
    return control;
}

fn settleTransactionBounded(self: *Self, admitted: c.DirectClientToken.Progress, operation: d.Operation, command: TransactionControl.Command, steps: u16, policy: Policy) !void {
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    var epoch: ?P.Guard.Fence = null;
    // The publication guard lives outside the per-participant scratch arena.
    var guards = std.heap.ArenaAllocator.init(self.allocator);
    defer guards.deinit();
    var publication: CutFence = .{ .underlying = try self.guard(guards.allocator(), policy, null, null, .database), .epoch = &epoch };
    const guard_value = publication.guard();
    try check(guard_value);
    var progress = admitted;
    var control = try self.freezeTransaction(&progress, operation, command, guard_value);
    if (control.cleanup_complete) return;
    const begin = control.binding.begin;
    var journal = try s.TransactionDecisionLog.init(self.allocator, self.data_log, self.data_objects, progress.receipt.coordination.?, control.binding);
    try journal.recover();
    journal.lose_reply = self.lose_transaction_reply;
    try journal.freeze(guard_value);
    var participants = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .participants, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
    defer participants.deinit();
    try participants.restore(control.binding.attempt.participants);
    var remaining = steps;
    if (journal.decision == null and (command == .abort or control.abort_requested)) {
        if (!control.abort_requested) {
            control.abort_requested = true;
            try self.publishTransactionControl(&progress, &control, guard_value);
        }
        control.decision = try journal.abort(guard_value);
        try self.publishTransactionControl(&progress, &control, guard_value);
    }
    if (journal.decision == null) {
        if (control.workspace == null) return error.TransactionCutNotAcquired;
        if (control.workspace.?.pending != null) return error.TransactionStatementPending;
        var preparations = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .preparations, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
        defer preparations.deinit();
        if (control.preparations) |directory| try preparations.restore(directory);
        var index = try s.TreeStore.init(self.allocator, self.data_objects, self.options.resident_pages);
        defer index.deinit();
        var sources = try s.TransactionDirectory.init(self.allocator, self.data_objects, begin.identity, .sources, begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
        defer sources.deinit();
        try sources.restore(control.workspace.?.acquired.cut.sources);
        while (!control.preparation_complete and remaining != 0) {
            const page = try participants.page(control.prepared_after);
            var complete = true;
            for (page.entries) |slot| if (slot) |entry_value| {
                if (remaining == 0) {
                    complete = false;
                    break;
                }
                _ = scratch.reset(.retain_capacity);
                if (entry_value.participant == .document) {
                    const dependency = entry_value.participant.document;
                    const target = dependency.guard.source.target;
                    const authorized = try self.documentAuthorization(scratch.allocator(), target, .read, policy);
                    var fence: CutFence = .{ .underlying = authorized.guard, .epoch = &epoch };
                    var view = try self.transactionDocumentView(authorized.definition, target.partition, fence.guard());
                    defer view.deinit();
                    if (dependency.actions) |actions| {
                        const write = try self.documentAuthorization(scratch.allocator(), target, .mutate, policy);
                        var write_fence: CutFence = .{ .underlying = write.guard, .epoch = &epoch };
                        const selected = try self.selectedDocumentSource(control.workspace orelse return error.InvalidTransactionWorkspace, target);
                        if (!std.meta.eql(selected.guard.document, dependency.guard)) return error.InvalidTransactionCut;
                        const prepared = try view.prepareTransaction(control.binding, progress.receipt.coordination.?, dependency.guard, selected.pin, actions, write_fence.guard());
                        try preparations.put(.{ .prepared = prepared });
                    } else if (begin.mode != .read_only) try dependency.guard.requireUnchanged(try view.transactionGuard(fence.guard()));
                    control.prepared_after = entry_value.cursor();
                    remaining -= 1;
                    continue;
                }
                if (entry_value.participant == .log) {
                    const participant = entry_value.participant.log;
                    const authorized = try self.transactionLogAdmission(scratch.allocator(), switch (participant.guard.kind) {
                        .stream => .stream,
                        .queue => .queue,
                    }, participant.guard.source.target, begin.mode, policy);
                    var read: CutFence = .{ .underlying = authorized.guard, .epoch = &epoch };
                    var view = try self.transactionLogView(authorized.definition, participant.guard.source.target.partition, read.guard());
                    defer view.deinit();
                    if (participant.actions) |actions| {
                        const source = (try sources.get(entry_value.target()) orelse return error.InvalidTransactionCut).source;
                        if (source.guard != .log or !std.meta.eql(source.guard.log, participant.guard)) return error.InvalidTransactionCut;
                        const environment = if (self.log_environment) |value| value.* else c.DirectTransactionLog.Environment{};
                        view.clock(environment.clock);
                        const prepared = try view.prepare(control.binding, progress.receipt.coordination.?, participant.guard, source.pin, actions, TransactionLogWork.evaluationLimits(begin, control.binding.attempt.last_statement), environment.authority, read.guard());
                        try preparations.put(.{ .prepared = prepared });
                    } else if (begin.mode != .read_only) try participant.guard.requireUnchanged(try view.basis());
                    control.prepared_after = entry_value.cursor();
                    remaining -= 1;
                    continue;
                }
                const participant = entry_value.participant.state;
                var view = try self.transactionView(entry_value.object());
                defer view.deinit();
                if (!std.meta.eql(entry_value.target(), s.TableTransaction.target(view.table.root))) return error.TransactionIdentityConflict;
                var read: CutFence = .{ .underlying = try self.transactionStateGuard(scratch.allocator(), &view, .read, null, policy), .epoch = &epoch };
                try check(read.guard());
                if (participant.access == .write) {
                    const private = try TransactionWorkspace.get(s.TableWorkspace.State, self.allocator, &index, control.workspace.?.tables, entry_value.object().object, progress.receipt.binding.key.scope(), TransactionWorkspace.table_format) orelse return error.InvalidTransactionControl;
                    view.table.lose_reply = self.lose_table_reply;
                    const prepared = try view.table.prepareTransaction(control.binding, progress.receipt.coordination.?, participant.guard, private, read.guard());
                    try preparations.put(.{ .prepared = prepared });
                } else if (begin.mode != .read_only) {
                    if (view.table.root.transaction != null) return error.TransactionConflict;
                    try participant.guard.requireUnchanged(transactionTableGuard(view.table.root));
                }
                control.prepared_after = entry_value.cursor();
                remaining -= 1;
            };
            if (complete and page.next == null) control.preparation_complete = true;
            control.preparations = try preparations.seal();
            try self.publishTransactionControl(&progress, &control, guard_value);
        }
        if (!control.preparation_complete) return;
        // Recheck every original statement's current operation privilege. The
        // aggregate receipt must not introduce an unrelated UPDATE requirement.
        try self.authorizeTransactionStatements(control, progress.receipt.binding.key.scope(), policy, &epoch, &scratch, &index);
        var verification: TransactionVerification = .{ .catalog = self, .binding = control.binding, .epoch = &epoch, .policy = policy };
        control.decision = try journal.commit(control.preparations.?, .{ .context = &verification, .participant = TransactionVerification.participant, .prepared = TransactionVerification.prepared, .before_decision = TransactionVerification.beforeDecision }, guard_value);
        try self.publishTransactionControl(&progress, &control, guard_value);
    }
    if (control.decision == null) {
        control.decision = journal.decision orelse return error.InvalidTransactionControl;
        try self.publishTransactionControl(&progress, &control, guard_value);
    }
    while (!control.cleanup_complete and remaining != 0) {
        if (try self.store.historyTransferPending(begin.identity.begin)) return;
        const page = try participants.page(control.cleanup_after);
        var complete = true;
        for (page.entries) |slot| if (slot) |entry_value| {
            if (remaining == 0) {
                complete = false;
                break;
            }
            if (entry_value.participant == .document) {
                const target = entry_value.participant.document.guard.source.target;
                const definition = try self.transactionDocumentDefinition(target.interpretation.object);
                var view = try self.transactionDocumentView(definition, target.partition, guard_value);
                defer view.deinit();
                if (view.root.transaction) |handle| {
                    const preparation = try s.DocumentTransaction.loadPreparation(self.data_objects, handle);
                    try preparation.binding.requireSame(control.binding);
                    const decision = try view.resolveTransaction(guard_value) orelse return error.InvalidTransactionControl;
                    if (!std.meta.eql(decision, control.decision.?)) return error.InvalidTransactionControl;
                }
                const pin = try view.transactionPinState(begin.identity.begin, guard_value);
                if (pin.handle) |handle| if (!pin.released) try view.releaseTransactionPin(handle, guard_value);
                control.cleanup_after = entry_value.cursor();
                remaining -= 1;
                continue;
            }
            if (entry_value.participant == .log) {
                const selected = entry_value.participant.log.guard;
                const known = try self.logRecord(entry_value.object().object) orelse return error.LogDeclarationConflict;
                if (known.phase != .complete) return error.LogDeclarationConflict;
                var view = try self.transactionLogView(known.resulting.?, selected.source.target.partition, guard_value);
                defer view.deinit();
                if (view.root().transaction) |reference| {
                    const prepared = try s.LogTransaction.loadPreparation(self.data_objects, reference);
                    if (!std.meta.eql(prepared.binding, control.binding)) return error.TransactionPrepared;
                    const resolved = (try view.resolve(guard_value)) orelse return error.InvalidTransactionControl;
                    if (!std.meta.eql(resolved, control.decision.?)) return error.InvalidTransactionControl;
                }
                // Cleanup uses the common control authority; it neither reads
                // payloads nor resolves a different transaction's barrier.
                const pinned = try view.pinState(begin.identity.begin, guard_value);
                if (pinned.handle) |handle| if (!pinned.released) try view.release(handle, guard_value);
                control.cleanup_after = entry_value.cursor();
                remaining -= 1;
                continue;
            }
            var view = try self.transactionView(entry_value.object());
            defer view.deinit();
            view.table.lose_reply = self.lose_table_reply;
            if (view.table.root.transaction) |reference| {
                const prepared = try s.TableTransaction.load(self.allocator, self.data_objects, reference);
                // Another transaction's barrier is not ours to resolve. It may
                // temporarily defer release of this transaction's old pin.
                if (!std.meta.eql(prepared.binding, control.binding)) return error.TransactionPrepared;
                const resolved = (try view.table.resolveTransaction(guard_value)) orelse return error.InvalidTransactionControl;
                if (!std.meta.eql(resolved, control.decision.?)) return error.InvalidTransactionControl;
            }
            const pinned = try view.table.pinState(begin.identity.begin, guard_value);
            if (pinned.handle) |handle| if (!pinned.released) try view.table.releaseSnapshot(handle, guard_value);
            control.cleanup_after = entry_value.cursor();
            remaining -= 1;
        };
        if (complete and page.next == null) control.cleanup_complete = true;
        try self.publishTransactionControl(&progress, &control, guard_value);
    }
}

fn authorizeTransactionStatements(self: *Self, control: TransactionControl.State, scope_value: c.DirectRecord.Scope, policy: Policy, epoch: *?P.Guard.Fence, scratch: *std.heap.ArenaAllocator, index: *s.TreeStore) !void {
    const head = control.workspace orelse return error.InvalidTransactionControl;
    var selected = try s.TransactionDirectory.init(self.allocator, self.data_objects, control.binding.begin.identity, .participants, control.binding.begin.limits.participants, self.options.resident_pages, self.options.index_work_bytes);
    defer selected.deinit();
    try selected.restore(control.binding.attempt.participants);
    var after: ?s.TransactionDirectory.Cursor = null;
    while (true) {
        const page = try selected.page(after);
        for (page.entries) |slot| if (slot) |entry_value| {
            _ = scratch.reset(.retain_capacity);
            if (entry_value.participant == .document) {
                const dependency = entry_value.participant.document;
                const authorized = try self.documentAuthorization(scratch.allocator(), dependency.guard.source.target, .read, policy);
                var read: CutFence = .{ .underlying = authorized.guard, .epoch = epoch };
                try check(read.guard());
                continue;
            }
            if (entry_value.participant == .log) {
                const dependency = entry_value.participant.log;
                const authorized = try self.transactionLogAdmission(scratch.allocator(), switch (dependency.guard.kind) {
                    .stream => .stream,
                    .queue => .queue,
                }, dependency.guard.source.target, control.binding.begin.mode, policy);
                var read: CutFence = .{ .underlying = authorized.guard, .epoch = epoch };
                try check(read.guard());
                continue;
            }
            var view = try self.transactionView(entry_value.object());
            defer view.deinit();
            if (!std.meta.eql(entry_value.target(), s.TableTransaction.target(view.table.root))) return error.TransactionIdentityConflict;
            var read: CutFence = .{ .underlying = try self.transactionStateGuard(scratch.allocator(), &view, .read, null, policy), .epoch = epoch };
            try check(read.guard());
        };
        after = page.next orelse break;
    }
    var tree: pages.Tree(s.TreeStore) = .{ .store = index };
    var cursor: ?pages.Key = null;
    while (true) {
        const page = try tree.scan(head.statements, cursor);
        for (page.entries) |slot| if (slot) |entry_value| {
            _ = scratch.reset(.retain_capacity);
            const stored = try TransactionWorkspace.load(TransactionWorkspace.StatementCompletion, self.allocator, self.data_objects, try TransactionWorkspace.referenceOf(entry_value.value, scope_value, TransactionWorkspace.statement_format), scope_value, TransactionWorkspace.statement_format);
            try stored.validate();
            if (stored == .document) {
                const authorized = try self.documentAuthorization(scratch.allocator(), stored.document.request.guard.source.target, .mutate, policy);
                var fence: CutFence = .{ .underlying = authorized.guard, .epoch = epoch };
                try check(fence.guard());
                continue;
            }
            if (stored == .log) {
                const work = stored.log.request.work;
                const authorized = try self.logAuthorization(scratch.allocator(), work.kind(), work.target(), work.access(), policy);
                var write: CutFence = .{ .underlying = authorized.guard, .epoch = epoch };
                try check(write.guard());
                var transfer_access = try self.transactionTransferAccess(scratch.allocator(), work, policy, epoch);
                if (transfer_access) |*access| try access.checkCurrent();
                continue;
            }
            const completed = stored.state;
            var view = try self.transactionView(completed.request.binding.target);
            defer view.deinit();
            try self.original(policy, completed.request.binding);
            const permission: a.Access = switch (completed.request.binding.action) {
                .insert => .insert,
                .update => .update,
                .delete, .truncate => .delete,
                else => return error.InvalidTransactionWorkspace,
            };
            var write: CutFence = .{ .underlying = try self.transactionStateGuard(scratch.allocator(), &view, permission, completed.request.binding.prerequisite, policy), .epoch = epoch };
            try check(write.guard());
        };
        cursor = page.next orelse break;
    }
}

const TransactionVerification = struct {
    policy: Policy,
    catalog: *Self,
    binding: s.TransactionDecisionLog.Binding,
    epoch: *?P.Guard.Fence,
    floor_ms: ?u64 = null,
    lease_expires_ms: ?u64 = null,
    append_expires_ms: ?u64 = null,
    transfer_not_before_ms: ?u64 = null,
    clock_required: bool = false,
    // Journal callbacks execute only while the common publication guard is held.
    // Reusing that fence avoids recursively entering the service policy lock.
    fn held(raw: *anyopaque) !P.Guard.Fence {
        const self: *@This() = @ptrCast(@alignCast(raw));
        return self.epoch.* orelse error.TransactionAuthorityChanged;
    }
    fn releaseHeld(_: *anyopaque) void {}
    fn participant(raw: *anyopaque, value: p.Transaction.Participant) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        if (value == .document) {
            try value.validate(self.binding.begin.identity);
            const target = value.document.guard.source.target;
            const definition = try self.catalog.transactionDocumentDefinition(target.interpretation.object);
            const current: P.Guard = .{ .context = self, .acquire = held, .release = releaseHeld };
            var view = try self.catalog.transactionDocumentView(definition, target.partition, current);
            defer view.deinit();
            if (value.document.actions) |actions| {
                const handle = view.root.transaction orelse return error.TransactionPreparationMissing;
                const prepared_doc = try s.DocumentTransaction.loadPreparation(self.catalog.data_objects, handle);
                try self.binding.requireSame(prepared_doc.binding);
                if (!std.meta.eql(actions, prepared_doc.actions) or !std.meta.eql(value.document.guard, prepared_doc.guard) or
                    !std.meta.eql(try prepared_doc.preparedPosition(), view.root.position()) or definition.stored.retired or !std.meta.eql(definition.stored, prepared_doc.predecessor.declared)) return error.TransactionConflict;
                return;
            }
            const pin = try view.transactionPinState(self.binding.begin.identity.begin, current);
            const source = try view.inspectTransactionPin(pin.handle orelse return error.DocumentTransactionSourceMissing, current);
            if (!std.meta.eql(value.document.guard, source.guard)) return error.InvalidTransactionCut;
            if (self.binding.begin.mode != .read_only) try source.guard.requireUnchanged(try view.transactionGuard(current));
            return;
        }
        if (value == .log) {
            try value.validate(self.binding.begin.identity);
            const expected = value.log.guard;
            const known = try self.catalog.logRecord(expected.source.target.interpretation.object.object) orelse return error.LogDeclarationConflict;
            if (known.phase != .complete) return error.LogDeclarationConflict;
            const guard_value: P.Guard = .{ .context = self, .acquire = held, .release = releaseHeld };
            var view = try self.catalog.transactionLogView(known.resulting.?, expected.source.target.partition, guard_value);
            defer view.deinit();
            if (value.log.actions) |actions| {
                const reference = view.root().transaction orelse return error.TransactionPreparationMissing;
                const preparation = try s.LogTransaction.loadPreparation(self.catalog.data_objects, reference);
                try self.binding.requireSame(preparation.binding);
                if (!std.meta.eql(preparation.guard, expected) or !std.meta.eql(preparation.actions, actions) or
                    !std.meta.eql(known.resulting.?.stored, preparation.predecessor.declared)) return error.TransactionConflict;
            } else if (self.binding.begin.mode != .read_only) try expected.requireUnchanged(try view.basis());
            return;
        }
        try value.requireLocalState(self.binding.begin);
        var view = try self.catalog.transactionView(value.state.guard.source.interpretation.object);
        defer view.deinit();
        if (!std.meta.eql(value.guard().target(), s.TableTransaction.target(view.table.root))) return error.TransactionIdentityConflict;
        if (self.binding.begin.mode == .read_only) return;
        if (view.table.root.retired) return error.TransactionConflict;
        try value.state.guard.requireUnchanged(transactionTableGuard(view.table.root));
        if (value.state.access == .read and view.table.root.transaction != null) return error.TransactionConflict;
        if (value.state.access == .write and view.table.root.transaction == null) return error.TransactionPreparationMissing;
    }
    fn prepared(raw: *anyopaque, value: p.Transaction.Prepared) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        if (value.predecessor == .document) {
            const definition = try self.catalog.transactionDocumentDefinition(value.target.object);
            const current: P.Guard = .{ .context = self, .acquire = held, .release = releaseHeld };
            var view = try self.catalog.transactionDocumentView(definition, value.target.partition.?, current);
            defer view.deinit();
            const handle = view.root.transaction orelse return error.TransactionPreparationMissing;
            const prepared_doc = try s.DocumentTransaction.loadPreparation(self.catalog.data_objects, handle);
            try self.binding.requireSame(prepared_doc.binding);
            if (!std.meta.eql(value, try prepared_doc.prepared(handle)) or !std.meta.eql(value.position, view.root.position())) return error.InvalidTransactionPreparation;
            try c.DirectTransactionGraph.verifyDocument(self.catalog.allocator, self.catalog.data_objects, self.catalog.data_log, handle);
            return;
        }
        if (value.predecessor == .log) {
            const known = try self.catalog.logRecord(value.target.object.object) orelse return error.LogDeclarationConflict;
            if (known.phase != .complete) return error.LogDeclarationConflict;
            const guard_value: P.Guard = .{ .context = self, .acquire = held, .release = releaseHeld };
            var view = try self.catalog.transactionLogView(known.resulting.?, value.target.partition.?, guard_value);
            defer view.deinit();
            const environment = if (self.catalog.log_environment) |capabilities| capabilities.* else c.DirectTransactionLog.Environment{};
            view.clock(environment.clock);
            const checked = try view.verifyPrepared(value, guard_value);
            const preparation = try s.LogTransaction.loadPreparation(self.catalog.data_objects, checked.reference);
            try self.binding.requireSame(preparation.binding);
            try c.DirectTransactionGraph.verifyLog(self.catalog.allocator, self.catalog.data_objects, self.catalog.data_log, preparation);
            if (checked.floor_ms) |floor| self.floor_ms = @max(self.floor_ms orelse 0, floor);
            if (checked.lease_expires_ms) |expires| self.lease_expires_ms = @min(self.lease_expires_ms orelse std.math.maxInt(u64), expires);
            if (checked.append_expires_ms) |expires| self.append_expires_ms = @min(self.append_expires_ms orelse std.math.maxInt(u64), expires);
            if (checked.transfer_not_before_ms) |after| self.transfer_not_before_ms = @max(self.transfer_not_before_ms orelse 0, after);
            self.clock_required = self.clock_required or value.predecessor.log.kind == .queue;
            return;
        }
        _ = try value.predecessor.requirePagedState();
        var view = try self.catalog.transactionView(value.target.object);
        defer view.deinit();
        const reference = view.table.root.transaction orelse return error.TransactionPreparationMissing;
        const preparation = try s.TableTransaction.load(self.catalog.allocator, self.catalog.data_objects, reference);
        try self.binding.requireSame(preparation.binding);
        if (!std.meta.eql(value, try preparation.prepared(reference)) or value.position.next_lsn != view.table.root.next_lsn) return error.InvalidTransactionPreparation;
        try s.TableTransaction.verifyWorkspace(self.catalog.allocator, &view.table.index, view.table.log, preparation.workspace.root, view.table.root.archive);
    }
    fn beforeDecision(raw: *anyopaque) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        if (self.binding.begin.execution) |condition| {
            const native = self.policy.execution orelse return error.UnsupportedTransactionExecution;
            try native.verify(native.context, condition, false);
        }
        const deadline = self.binding.begin.deadline;
        if (deadline == null and !self.clock_required and self.floor_ms == null and self.lease_expires_ms == null and self.append_expires_ms == null and self.transfer_not_before_ms == null) return;
        const environment = self.catalog.log_environment orelse return error.LogTimeUnavailable;
        const floor = if (deadline) |limit| @max(self.floor_ms orelse 0, limit.floor_ms) else self.floor_ms;
        const now = (try s.LogTime.bounds(environment.clock, floor, true)).?;
        if (deadline) |limit| if (now.latest_ms >= limit.expires_ms) return error.TransactionDeadlineElapsed;
        if (self.lease_expires_ms) |expires| {
            if (now.earliest_ms >= expires) return error.QueueLeaseExpired;
            if (now.latest_ms >= expires) return error.QueueTimeUnavailable;
        }
        if (self.append_expires_ms) |expires| if (now.latest_ms >= expires) return error.LogRetentionWindowElapsed;
        if (self.transfer_not_before_ms) |after| if (now.earliest_ms < after) return error.QueueTimeUnavailable;
    }
};

pub fn initialize(self: *Self, policy: Policy) !void {
    try self.store.refresh();
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const initial: a.Schema = .{ .scope = self.config().scope, .id = self.config().authority.initial_schema, .authorization = self.config().authority.initial_schema_authority, .name = self.config().initial_schema_name, .revision = 1 };
    const current = try self.guard(arena.allocator(), policy, initial, null, .create_schema);
    try check(current);
    if (self.store.root.initialized) return;
    var index_batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &index_batch);
    defer self.store.index.end();
    var next = self.store.root;
    next.initialized = true;
    next.next_lsn = 1;
    next.schemas = try self.store.tree().put(null, try r.idKey(initial.id), try r.pageValue(initial));
    next.schema_names = try self.store.tree().put(null, try pages.Key.init(&r.hash(initial.name.slice())), try r.pageValue(N.Name{ .namespace = initial.id, .name = initial.name }));
    try self.store.publish(next, .initialize, current);
}

fn entry(self: *Self, object: u64) !?r.Entry {
    const value = try self.store.tree().get(self.store.root.objects, try r.idKey(object)) orelse return null;
    const result = try r.fromValue(r.Entry, self.allocator, value);
    try self.validateEntry(result, try r.idKey(object));
    return result;
}

fn open(self: *Self, allocator: std.mem.Allocator, target: r.Entry, control: bool) !View {
    return self.openTransaction(allocator, target, control, false);
}

fn openTransaction(self: *Self, allocator: std.mem.Allocator, target: r.Entry, control: bool, transaction_control: bool) !View {
    if (target.resource != null or target.document != null or target.log != null) return error.CatalogKindMismatch;
    const resident = if (transaction_control or self.transaction_read != null) null else self.options.table_owner;
    const original_seed = target.seed orelse return error.CatalogRegistrationRequired;
    const recovery_slot: ?*?P.RecoveryState = if (self.options.table_recovery) |slot|
        slot
    else if (self.options.table_recoveries) |slots|
        &slots[@intCast(target.object % slots.len)]
    else
        null;
    const prior = if (recovery_slot) |value| value.* else null;
    var target_slot: ?*?CachedTable = resident;
    if (resident) |primary_slot| {
        const match_slot: ?*?CachedTable = blk: {
            if (primary_slot.*) |cached| {
                if (cached.table.root.partition == target.partition and std.meta.eql(cached.seed, original_seed))
                    break :blk primary_slot;
            }
            if (self.options.table_owners) |extra| {
                for (extra) |*slot| if (slot.*) |cached| {
                    if (cached.table.root.partition == target.partition and std.meta.eql(cached.seed, original_seed))
                        break :blk slot;
                };
            }
            break :blk null;
        };
        if (match_slot) |slot| {
            const cached = slot.*.?;
            slot.* = null;
            if (recovery_slot) |value| value.* = null;
            var table = cached.table;
            errdefer table.deinit();
            table.log = if (control) self.store.log else self.data_log;
            table.objects = if (control) self.store.objects else self.data_objects;
            table.index.store = table.objects;
            try table.refreshSince(prior);
            const properties = try Properties.decode(allocator, table.declaration.definition.properties);
            return .{ .table = table, .properties = properties, .document = properties.document, .recovery_state = recovery_slot, .owner_slot = slot, .seed = original_seed };
        }
        if (primary_slot.* != null) {
            if (self.options.table_owners) |extra| {
                for (extra) |*slot| {
                    if (slot.* == null) {
                        target_slot = slot;
                        break;
                    }
                }
            }
        }
        if (target_slot) |slot| if (slot.*) |*evicted| {
            evicted.table.deinit();
            slot.* = null;
        };
    }
    if (recovery_slot) |value| value.* = null;
    var seed = try s.TableDeclaration.load(allocator, self.data_objects, target.seed orelse return error.CatalogRegistrationRequired);
    defer seed.deinit();
    var options = self.options.table;
    options.control = .{ .log = self.store.log, .objects = self.store.objects };
    options.transaction_control = transaction_control;
    options.kind = seed.definition.kind;
    var table = try P.init(if (target_slot != null) self.allocator else allocator, target.partition, seed.definition, if (control) self.store.log else self.data_log, if (control) self.store.objects else self.data_objects, options);

    errdefer table.deinit();
    if (prior != null and prior.?.root.partition == target.partition and
        std.meta.eql(prior.?.root.interpretation.object, seed.definition.object))
        try table.recoverSince(prior.?)
    else
        try table.recover();
    const properties = try Properties.decode(allocator, table.declaration.definition.properties);
    return .{ .table = table, .properties = properties, .document = properties.document, .recovery_state = recovery_slot, .owner_slot = target_slot, .seed = original_seed };
}

fn candidate(self: *Self, namespace: u64, name: a.Name) !?r.Name {
    const value = try self.store.tree().get(self.store.root.names, try r.nameKey(namespace, name)) orelse return null;
    const result = try r.fromValue(r.Name, self.allocator, value);
    try result.validate(self.config());
    if (result.namespace != namespace or !std.meta.eql(result.name, name)) return error.CatalogNameHashCollision;
    return result;
}

/// A name candidate alone is not a published object. The returned owner has an
/// exact observed Table root; it is not a catalog-wide consistent snapshot.
pub fn resolve(self: *Self, allocator: std.mem.Allocator, namespace_id: u64, name: a.Name, policy: Policy) !?View {
    return self.resolveState(allocator, namespace_id, name, .table, policy);
}
pub fn resolveDocument(self: *Self, allocator: std.mem.Allocator, namespace_id: u64, name: a.Name, policy: Policy) !?View {
    var view = try self.resolveState(allocator, namespace_id, name, .table, policy) orelse return null;
    if (view.document == null) {
        view.deinit();
        return null;
    }
    return view;
}
pub fn resolveKV(self: *Self, allocator: std.mem.Allocator, namespace_id: u64, name: a.Name, policy: Policy) !?View {
    return self.resolveState(allocator, namespace_id, name, .kv, policy);
}
fn resolveState(self: *Self, allocator: std.mem.Allocator, namespace_id: u64, name: a.Name, kind: s.TableDeclaration.Kind, policy: Policy) !?View {
    if (self.transaction_read) |context| {
        return self.resolveTransactionRead(allocator, context, namespace_id, name, kind, policy);
    }
    try self.requireInitialized();
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const namespace = try self.schema(namespace_id);
    const initial = try self.guard(arena.allocator(), policy, namespace, null, .schema);
    try check(initial);
    const proposed = try self.candidate(namespace_id, name) orelse {
        try check(initial);
        return null;
    };
    const target = try self.entry(proposed.object) orelse return error.InvalidDirectCatalogName;
    if (target.seed == null or target.seed.?.kind != kind) {
        try check(initial);
        return null;
    }
    var view = try self.open(allocator, target, false);
    errdefer view.deinit();
    if (view.table.root.next_lsn == 0 or view.table.root.retired or view.properties.namespace != namespace_id or !std.meta.eql(view.properties.name, name)) {
        view.deinit();
        try check(initial);
        return null;
    }
    const required = if (kind == .table) try self.requirements(policy, namespace, view.properties.target(target.object), .inspect) else try self.kvRequirements(policy, namespace, view.properties.target(target.object), .inspect);
    try check(try policy.make_guard(policy.context, arena.allocator(), required, null));
    return view;
}

/// A bounded directory page with independently observed Table versions. Empty
/// filtered pages can have a continuation. Recheck every included object in one
/// native guard before returning any of the page's metadata to its caller.
pub fn list(self: *Self, namespace_id: u64, after: ?pages.Key, policy: Policy) !Page {
    return self.listState(namespace_id, after, .table, false, policy);
}
pub fn listDocuments(self: *Self, namespace_id: u64, after: ?pages.Key, policy: Policy) !Page {
    return self.listState(namespace_id, after, .table, true, policy);
}
pub fn listKV(self: *Self, namespace_id: u64, after: ?pages.Key, policy: Policy) !Page {
    return self.listState(namespace_id, after, .kv, false, policy);
}
fn listState(self: *Self, namespace_id: u64, after: ?pages.Key, kind: s.TableDeclaration.Kind, document_only: bool, policy: Policy) !Page {
    try self.requireInitialized();
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const namespace = try self.schema(namespace_id);
    var combined = try self.requirements(policy, namespace, null, .schema);
    try check(try policy.make_guard(policy.context, arena.allocator(), combined, null));
    const batch = try self.store.tree().scan(self.store.root.objects, after);
    var result: Page = .{ .next = batch.next, .directory_position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn } };
    var count: usize = 0;
    for (batch.entries) |slot| if (slot) |item| {
        const target = try r.fromValue(r.Entry, self.allocator, item.value);
        try target.validate(self.config());
        if (!std.meta.eql(item.key, try r.idKey(target.object))) return error.InvalidDirectCatalogEntry;
        if (target.seed == null or target.seed.?.kind != kind) continue;
        var view = try self.open(self.allocator, target, false);
        defer view.deinit();
        if (view.table.root.next_lsn == 0 or view.table.root.retired or view.properties.namespace != namespace_id) continue;
        if (kind == .table and (view.document != null) != document_only) continue;
        const required = if (kind == .table) try self.requirements(policy, namespace, view.properties.target(target.object), .inspect) else try self.kvRequirements(policy, namespace, view.properties.target(target.object), .inspect);
        check(try policy.make_guard(policy.context, arena.allocator(), required, null)) catch |err| {
            if (err == error.CatalogDenied or err == error.Forbidden) continue;
            return err;
        };
        combined = try combined.merge(required);
        result.entries[count] = .{ .interpretation = view.table.root.interpretation, .namespace = namespace_id, .name = view.properties.name, .position = .{ .partition = target.partition, .next_lsn = view.table.root.next_lsn }, .changed_lsn = view.table.root.changed_lsn };
        count += 1;
    };
    try check(try policy.make_guard(policy.context, arena.allocator(), combined, null));
    return result;
}

pub const NamespacePage = struct { entries: [8]?a.Schema = @splat(null), next: ?pages.Key = null, directory_position: d.Position };
/// Directory traversal filters current USAGE rights, including empty pages.
pub fn listNamespaces(self: *Self, after: ?pages.Key, policy: Policy) !NamespacePage {
    try self.requireInitialized();
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var combined = try self.requirements(policy, null, null, .database);
    try check(try policy.make_guard(policy.context, arena.allocator(), combined, null));
    const batch = try self.store.tree().scan(self.store.root.schemas, after);
    var result: NamespacePage = .{ .next = batch.next, .directory_position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn } };
    var count: usize = 0;
    for (batch.entries) |slot| if (slot) |item| {
        const namespace_value = try r.fromValue(a.Schema, self.allocator, item.value);
        try namespace_value.validate();
        if (!std.meta.eql(item.key, try r.idKey(namespace_value.id)) or !std.meta.eql(namespace_value.scope, self.config().scope)) return error.InvalidDirectCatalogEntry;
        if (namespace_value.retired) continue;
        const required = try self.requirements(policy, namespace_value, null, .schema);
        check(try policy.make_guard(policy.context, arena.allocator(), required, null)) catch |err| {
            if (err == error.CatalogDenied or err == error.Forbidden) continue;
            return err;
        };
        combined = try combined.merge(required);
        result.entries[count] = namespace_value;
        count += 1;
    };
    try check(try policy.make_guard(policy.context, arena.allocator(), combined, null));
    return result;
}

fn namespacePending(self: *Self, id: u64) !?d.Operation {
    const value = try self.store.tree().get(self.store.root.namespace_pending, try r.idKey(id)) orelse return null;
    return try r.fromValue(d.Operation, self.allocator, value);
}
fn namespaceGuard(self: *Self, allocator: std.mem.Allocator, binding: N.Binding, policy: Policy) !P.Guard {
    try binding.validate();
    if (!binding.connection.matches(self.config()) or binding.connection.principal != policy.subject.principal()) return error.CatalogDenied;
    var required = try self.requirements(policy, null, null, if (binding.action == .create) .create_schema else .database);
    if (binding.action == .create) {
        required.selectable = binding.action.create.owner;
    } else {
        const expected = binding.expected.?;
        try self.verifiedObject(policy, .schema, expected.id, expected.authorization, a.reference(self.config().authority.database));
        required.requirements[1] = .{ .object = a.reference(expected.authorization), .access = .ownership };
    }
    return policy.make_guard(policy.context, allocator, required, null);
}
fn namespaceNameAvailable(self: *Self, id: u64, name: a.Name) !bool {
    const encoded = try self.store.tree().get(self.store.root.schema_names, try pages.Key.init(&r.hash(name.slice()))) orelse return true;
    const reserved = try r.fromValue(N.Name, self.allocator, encoded);
    if (!std.meta.eql(reserved.name, name)) return error.CatalogIdentityConflict;
    if (try self.storedSchema(reserved.namespace)) |found| {
        if (!found.retired and std.meta.eql(found.name, name)) return found.id == id;
    }
    if (try self.namespacePending(reserved.namespace)) |identity| {
        const binding = try c.OperationBinding.lookupNamespace(self.allocator, self.store.objects, identity) orelse return error.InvalidDirectCatalogOperation;
        if (std.meta.eql(binding.proposedName(), name)) return reserved.namespace == id;
    }
    return true;
}
fn namespaceReason(self: *Self, binding: N.Binding) !N.Reason {
    if (try self.namespacePending(binding.namespace) != null) return .object_conflict;
    const found = try self.storedSchema(binding.namespace);
    if (binding.action == .create) {
        if (found != null or try self.store.tree().get(self.store.root.namespace_claims, try r.idKey(binding.namespace)) != null) return .object_conflict;
    } else {
        if (found == null or found.?.retired) return .object_conflict;
        if (!std.meta.eql(found, binding.expected)) return .stale_definition;
    }
    if (binding.action != .drop and !try self.namespaceNameAvailable(binding.namespace, binding.proposedName())) return .name_conflict;
    return .none;
}
/// Checks identity, current authority and name conflicts without provisioning
/// or reserving anything. DROP dependency traversal belongs to bounded execution.
pub fn previewNamespace(self: *Self, binding: N.Binding, policy: Policy) !N.Preview {
    try self.requireInitialized();
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const current = try self.namespaceGuard(arena.allocator(), binding, policy);
    try check(current);
    if (try c.OperationBinding.lookupNamespace(self.allocator, self.store.objects, binding.identity())) |known| try binding.requireSame(known);
    const result: N.Preview = .{ .binding = binding, .position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn }, .current = try self.storedSchema(binding.namespace), .reason = try self.namespaceReason(binding) };
    try check(current);
    return result;
}
fn recordNamespace(self: *Self, candidate_root: r.Root, proposed: N.Operation, current: P.Guard) !N.Operation {
    var next = candidate_root;
    next.next_lsn = try std.math.add(u64, self.store.root.next_lsn, 1);
    var operation = proposed;
    operation.position = .{ .partition = self.config().partition, .next_lsn = next.next_lsn };
    if (operation.phase != .admitted) {
        operation.after = null;
        if (try self.namespacePending(operation.binding.namespace)) |pending_identity| {
            if (std.meta.eql(pending_identity, operation.binding.identity())) next.namespace_pending = try self.store.tree().remove(next.namespace_pending, try r.idKey(operation.binding.namespace));
        }
    }
    try self.store.receiptIdentity(&next, operation.binding.identity());
    try self.store.publish(next, .{ .namespace = operation }, current);
    return operation;
}
/// CREATE has separate native provisioning and catalog publication. DROP scans
/// one directory page per execution while fencing new DDL in that namespace.
/// Repeating inspect/execute never chooses another identity, name or revision.
pub fn namespaceOperation(self: *Self, binding: N.Binding, command: N.Command, policy: Policy) !N.Observation {
    try self.requireInitialized();
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const current = try self.namespaceGuard(arena.allocator(), binding, policy);
    try check(current);
    if (try c.OperationBinding.lookupNamespace(self.allocator, self.store.objects, binding.identity())) |known| try binding.requireSame(known);
    const previous = try self.store.namespaceOperation(binding);
    if (command == .inspect or (previous != null and previous.?.phase != .admitted) or (command == .admit and previous != null)) {
        try check(current);
        return if (previous) |value| .{ .operation = value } else .not_observed;
    }
    if (command == .execute and previous == null) return .not_observed;
    var index_batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &index_batch);
    defer self.store.index.end();
    try c.OperationBinding.claimNamespaceInTree(self.allocator, &self.store.index, binding);
    var next = self.store.root;
    var operation: N.Operation = previous orelse .{ .binding = binding, .position = .{ .partition = self.config().partition, .next_lsn = 1 }, .phase = .admitted, .reason = .none, .after = null, .resulting = null };
    if (command == .cancel) {
        operation.phase = .cancelled;
    } else if (command == .admit) {
        operation.reason = try self.namespaceReason(binding);
        if (operation.reason != .none) {
            operation.phase = .rejected;
        } else {
            const id = try r.idKey(binding.namespace);
            next.namespace_pending = try self.store.tree().put(next.namespace_pending, id, try r.pageValue(binding.identity()));
            if (binding.action == .create) next.namespace_claims = try self.store.tree().put(next.namespace_claims, id, try r.pageValue(binding.identity()));
            if (binding.action != .drop) {
                const name: N.Name = .{ .namespace = binding.namespace, .name = binding.proposedName() };
                next.schema_names = try self.store.tree().put(next.schema_names, try pages.Key.init(&r.hash(name.name.slice())), try r.pageValue(name));
            }
        }
    } else {
        const pending_identity = try self.namespacePending(binding.namespace) orelse return error.InvalidDirectCatalogOperation;
        if (!std.meta.eql(pending_identity, binding.identity())) return error.InvalidDirectCatalogOperation;
        var resulting: a.Schema = undefined;
        if (binding.action == .create) {
            const native = try policy.registered(policy.context, .schema, binding.namespace) orelse return error.CatalogRegistrationRequired;
            try a.validateObject(self.config().authority, self.config().scope, .schema, binding.namespace, a.reference(self.config().authority.database), native);
            if (native.owner != binding.action.create.owner) return error.CatalogIdentityConflict;
            resulting = .{ .scope = self.config().scope, .id = binding.namespace, .authorization = native.reference.id, .name = binding.action.create.name, .revision = 1 };
        } else {
            resulting = try self.storedSchema(binding.namespace) orelse return error.InvalidDirectCatalogOperation;
            if (!std.meta.eql(resulting, binding.expected.?)) return error.InvalidDirectCatalogOperation;
            if (binding.action == .drop) {
                const scanned = try self.namespaceDependencies(binding.namespace, operation.after, current);
                if (scanned.blocked) {
                    operation.phase = .rejected;
                    operation.reason = .dependency;
                    return .{ .operation = try self.recordNamespace(next, operation, current) };
                }
                if (scanned.after) |after| {
                    operation.after = after;
                    return .{ .operation = try self.recordNamespace(next, operation, current) };
                }
                resulting.retired = true;
            } else resulting.name = binding.action.rename;
            resulting.revision = try std.math.add(u64, resulting.revision, 1);
        }
        operation.phase = .applied;
        operation.resulting = resulting;
        next.schemas = try self.store.tree().put(next.schemas, try r.idKey(resulting.id), try r.pageValue(resulting));
    }
    return .{ .operation = try self.recordNamespace(next, operation, current) };
}
fn namespaceDependencies(self: *Self, namespace_id: u64, after: ?u64, current: P.Guard) !struct { blocked: bool, after: ?u64 } {
    const batch = try self.store.tree().scan(self.store.root.objects, if (after) |id| try r.idKey(id) else null);
    for (batch.entries) |slot| if (slot) |item| {
        const target = try r.fromValue(r.Entry, self.allocator, item.value);
        try target.validate(self.config());
        if (!std.meta.eql(item.key, try r.idKey(target.object))) return error.InvalidDirectCatalogEntry;
        if (target.connector) |at| {
            const known = try self.store.connectorRecord(at.at);
            if (known.namespace == namespace_id and (known.pending() or (if (known.resulting orelse known.previous) |state| !state.dropped else false))) return .{ .blocked = true, .after = null };
            continue;
        }
        if (target.descriptor) |at| {
            const named = try self.store.descriptorRecord(at);
            const stored = named.resulting orelse return error.InvalidCatalogDescriptor;
            if (!stored.retired and stored.properties.namespace == namespace_id) return .{ .blocked = true, .after = null };
            continue;
        }
        if (target.document) |at| {
            const known = try self.store.partitionRecord(DocumentTree, at);
            if (known.namespace == namespace_id and (known.pending() or (known.phase == .complete and !known.resulting.?.stored.retired))) return .{ .blocked = true, .after = null };
            continue;
        }
        if (target.log) |at| {
            const named = try self.store.logRecord(at);
            if (named.namespace == namespace_id and (named.pending() or (named.phase == .complete and !named.resulting.?.stored.retired))) return .{ .blocked = true, .after = null };
            continue;
        }
        if (target.resource) |at| {
            const named = try self.store.resourceRecord(at);
            const named_namespace = if (named.resulting) |value| value.namespace else named.binding.action.create.namespace;
            if (named_namespace == namespace_id and (named.pending() or (named.phase == .complete and !named.retired))) return .{ .blocked = true, .after = null };
            continue;
        }
        if (target.seed != null) {
            var view = try self.open(self.allocator, target, true);
            defer view.deinit();
            if (view.properties.namespace == namespace_id and view.table.root.next_lsn != 0 and !view.table.root.retired) return .{ .blocked = true, .after = null };
        }
        if (try self.pending(target.object, current)) {
            const value = (try self.store.tree().get(self.store.root.pending, item.key)).?;
            const identity = try r.fromValue(d.Operation, self.allocator, value);
            const binding = try c.OperationBinding.lookup(self.allocator, self.store.objects, identity) orelse return error.InvalidDirectCatalogOperation;
            var request = (try self.loadRequest(binding)) orelse return error.InvalidDirectCatalogOperation;
            defer request.deinit();
            if (request.value.intent.namespace == namespace_id) return .{ .blocked = true, .after = null };
        }
    };
    const cursor = if (batch.next) |key| blk: {
        if (key.len != 8) return error.InvalidCatalogCursor;
        break :blk std.mem.readInt(u64, key.data[0..8], .big);
    } else null;
    return .{ .blocked = false, .after = cursor };
}
pub fn namespaceRegistration(self: *Self, binding: N.Binding, policy: Policy) !?Registration {
    const observation = try self.namespaceOperation(binding, .inspect, policy);
    if (observation != .operation or observation.operation.phase != .admitted or binding.action != .create) return null;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const current = try self.namespaceGuard(arena.allocator(), binding, policy);
    const native = try policy.registered(policy.context, .schema, binding.namespace);
    const fence = try current.acquire(current.context);
    defer current.release(current.context);
    if (native != null) return null;
    if (fence.policy_epoch == 0) return error.InvalidPartitionLease;
    return .{ .action = .{ .domain = self.config().authority.schema_domain, .owner = binding.action.create.owner, .schema = a.reference(self.config().authority.database), .binding = try a.binding(self.config().scope, .schema, binding.namespace) }, .authorization_revision = fence.policy_epoch - 1 };
}

/// Common current rights and original identity checks for conditional names.
fn assertionRequirements(self: *Self, allocator: std.mem.Allocator, binding: c.NameAssertion.Binding, policy: Policy) !p.Authorization.Guard {
    try self.requireInitialized();
    try binding.validate();
    if (!binding.connection.matches(self.config()) or binding.connection.principal != policy.subject.principal()) return error.CatalogDenied;
    const namespace = try self.schema(binding.namespace);
    var required = try self.requirements(policy, namespace, null, if (binding.action == .create_if_not_exists) .create_table else .schema);
    try check(try policy.make_guard(policy.context, allocator, required, null));
    if (binding.expected) |expected| {
        const allocated = try self.entry(expected.object.object) orelse return error.CatalogDenied;
        if (allocated.document) |at| {
            const known = try self.store.partitionRecord(DocumentTree, at);
            const value = known.resulting orelse return error.CatalogDenied;
            if (value.properties.namespace != binding.namespace or !std.meta.eql(value.stored.declaration.interpretation.object, expected.object)) return error.CatalogDenied;
            required = try required.merge(try self.inspectPartitionDefinition(DocumentTree, allocator, value, policy));
        } else {
            if (allocated.seed == null) return error.CatalogDenied;
            var original_view = try self.open(self.allocator, allocated, true);
            defer original_view.deinit();
            if (original_view.properties.namespace != binding.namespace or original_view.table.root.next_lsn == 0) return error.CatalogDenied;
            required = try required.merge(if (original_view.table.root.kind == .kv)
                try self.kvRequirements(policy, namespace, original_view.properties.target(allocated.object), .inspect)
            else
                try self.requirements(policy, namespace, original_view.properties.target(allocated.object), .inspect));
        }
        try check(try policy.make_guard(policy.context, allocator, required, null));
    }
    if (try c.OperationBinding.lookupAssertion(self.allocator, self.store.objects, binding.identity())) |known| try binding.requireSame(known);
    return required;
}

fn assertionCondition(self: *Self, allocator: std.mem.Allocator, binding: c.NameAssertion.Binding, required: *p.Authorization.Guard, policy: Policy) !c.NameAssertion.Preview {
    var current = try self.resolve(self.allocator, binding.namespace, binding.name, policy);
    if (current == null) current = try self.resolveKV(self.allocator, binding.namespace, binding.name, policy);
    defer if (current) |*view| view.deinit();
    var result: c.NameAssertion.Preview = .{ .binding = binding, .position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn }, .current = null, .matches = false };
    if (current) |view| {
        required.* = try required.merge(if (view.table.root.kind == .kv)
            try self.kvRequirements(policy, try self.schema(binding.namespace), view.properties.target(view.table.root.interpretation.object.object), .inspect)
        else
            try self.requirements(policy, try self.schema(binding.namespace), view.properties.target(view.table.root.interpretation.object.object), .inspect));
        result.current = view.table.root.interpretation;
    } else if (try self.resolveDocumentTree(binding.namespace, binding.name, policy)) |value| {
        required.* = try required.merge(try self.inspectPartitionDefinition(DocumentTree, allocator, value, policy));
        result.current = value.stored.declaration.interpretation;
    }
    result.matches = if (binding.expected) |expected|
        result.current != null and std.meta.eql(expected, result.current.?)
    else
        result.current == null and try self.available(binding.namespace, binding.name, 0, try policy.make_guard(policy.context, allocator, required.*, null));
    try check(try policy.make_guard(policy.context, allocator, required.*, null));
    return result;
}

/// Observe the current condition without claiming an operation or recording an
/// outcome. A matching preview is not an accepted conditional declaration.
pub fn previewName(self: *Self, binding: c.NameAssertion.Binding, policy: Policy) !c.NameAssertion.Preview {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var required = try self.assertionRequirements(arena.allocator(), binding, policy);
    return self.assertionCondition(arena.allocator(), binding, &required, policy);
}

/// Accept a conditional name outcome under the directory lock without a Table
/// mutation. Inspection and retries recheck the original caller's current rights.
pub fn assertName(self: *Self, binding: c.NameAssertion.Binding, command: c.NameAssertion.Command, policy: Policy) !c.NameAssertion.Observation {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var required = try self.assertionRequirements(arena.allocator(), binding, policy);
    if (try self.store.assertion(binding)) |outcome| {
        try check(try policy.make_guard(policy.context, arena.allocator(), required, null));
        return .{ .outcome = outcome };
    }
    if (command == .inspect) {
        try check(try policy.make_guard(policy.context, arena.allocator(), required, null));
        return .not_observed;
    }
    const matches = command == .accept and (try self.assertionCondition(arena.allocator(), binding, &required, policy)).matches;
    const current_guard = try policy.make_guard(policy.context, arena.allocator(), required, null);
    try check(current_guard);
    var index_batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &index_batch);
    defer self.store.index.end();
    try c.OperationBinding.claimAssertionInTree(self.allocator, &self.store.index, binding);
    var next = self.store.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    const outcome: c.NameAssertion.Outcome = .{ .binding = binding, .position = .{ .partition = self.config().partition, .next_lsn = next.next_lsn }, .state = if (command == .cancel) .cancelled else if (matches) .unchanged else .rejected, .reason = if (command == .accept and !matches) .condition_changed else .none };
    try self.store.receiptIdentity(&next, binding.identity());
    try self.store.publish(next, .{ .assertion = outcome }, current_guard);
    return .{ .outcome = outcome };
}

fn original(self: *Self, policy: Policy, binding: d.Binding) !void {
    try binding.validate();
    if (policy.subject.principal() != binding.identity.principal or !std.meta.eql(binding.identity.scope, self.config().scope) or binding.target.branch != self.config().branch) return error.CatalogDenied;
}

fn requestGuard(self: *Self, allocator: std.mem.Allocator, policy: Policy, request: Request, view: ?*View, acceptance: bool) !P.Guard {
    const namespace = if (acceptance) try self.schema(request.intent.namespace) else try self.authorizationSchema(request.intent.namespace);
    if (view) |value| if (value.table.root.kind != request.intent.kind) return error.CatalogKindMismatch;
    const target: ?a.Table = if (view) |value| value.properties.target(request.binding.target.object) else if (request.intent.action == .create) target: {
        const native = try policy.registered(policy.context, request.intent.authorityKind(), request.binding.target.object) orelse break :target null;
        break :target .{ .id = request.binding.target.object, .schema = namespace.id, .authorization = native.reference.id };
    } else return error.CatalogObjectMissing;
    const access: a.Access = switch (request.intent.action) {
        .create => .create_table,
        .alter, .rename => .alter,
        .drop => .drop,
    };
    var requested = if (request.intent.kind == .table)
        try self.requirements(policy, namespace, target, access)
    else
        try self.kvRequirements(policy, namespace, target, if (request.intent.action == .create) .create else .administer);
    if (acceptance) requested = try self.foreignRequirements(policy, request, view, requested);
    if (request.intent.action == .create and request.intent.native_binding != null) {
        // Canonical native state is a namespace trust binding. Ordinary CREATE
        // permission cannot reserve its identity before the operator installs it.
        requested.requirements[1] = .{ .object = a.reference(namespace.authorization), .access = .ownership };
    }
    if (request.intent.action == .create) requested.selectable = request.intent.action.create.owner;
    return policy.make_guard(policy.context, allocator, requested, if (acceptance) request.binding.prerequisite else null);
}

fn pending(self: *Self, object: u64, current: P.Guard) !bool {
    return self.pendingWithView(object, null, current);
}

fn pendingWithView(self: *Self, object: u64, existing: ?*View, current: P.Guard) !bool {
    const value = try self.store.tree().get(self.store.root.pending, try r.idKey(object)) orelse return false;
    const operation = try r.fromValue(d.Operation, self.allocator, value);
    const target = try self.entry(object) orelse return error.InvalidDirectCatalogOperation;
    if (target.connector) |at| {
        const known = try self.store.connectorRecord(at.at);
        if (!std.meta.eql(known.binding.identity, operation)) return error.InvalidSourceDeclaration;
        return known.pending();
    }
    inline for (.{ L, DocumentTree }) |Domain| if (@field(target, Domain.record_field) != null) {
        const binding = try c.OperationBinding.lookup(self.allocator, self.store.objects, operation) orelse return error.InvalidDirectCatalogOperation;
        return (try self.store.partitionOperation(Domain, binding) orelse return error.InvalidDirectCatalogOperation).pending();
    };
    if (target.resource != null) {
        const binding = try c.OperationBinding.lookupResource(self.allocator, self.store.objects, operation) orelse return error.InvalidDirectCatalogOperation;
        return (try self.store.resourceOperation(binding) orelse return error.InvalidDirectCatalogOperation).pending();
    }
    const binding = try c.OperationBinding.lookup(self.allocator, self.store.objects, operation) orelse return error.InvalidDirectCatalogOperation;
    const observed = try self.store.operation(binding) orelse return error.InvalidDirectCatalogOperation;
    if (!observed.pending()) return false;
    if (observed.requires_settlement) return true;
    if (target.seed == null) return true;
    if (existing) |view| if (view.table.root.partition == target.partition) {
        return (try view.table.observeEvidence(binding, current)) == null;
    };
    var view = try self.open(self.allocator, target, false);
    defer view.deinit();
    return (try view.table.observeEvidence(binding, current)) == null;
}

fn available(self: *Self, namespace: u64, name: a.Name, object: u64, current: P.Guard) !bool {
    const proposed = try self.candidate(namespace, name) orelse return true;
    const target = try self.entry(proposed.object) orelse return error.InvalidDirectCatalogName;
    if (target.connector) |at| {
        const known = try self.store.connectorRecord(at.at);
        if (known.pending()) return proposed.object == object;
        if (known.resulting orelse known.previous) |state| return state.dropped or proposed.object == object;
        return true;
    }
    if (target.descriptor) |at| {
        const named = try self.store.descriptorRecord(at);
        const stored = named.resulting orelse return error.InvalidCatalogDescriptor;
        return stored.retired or stored.properties.namespace != namespace or !std.meta.eql(stored.properties.name, name) or proposed.object == object;
    }
    inline for (.{ L, DocumentTree }) |Domain| if (@field(target, Domain.record_field)) |at| {
        const named = try self.store.partitionRecord(Domain, at);
        if (named.phase == .complete and !named.resulting.?.stored.retired) {
            const value = named.resulting.?;
            if (value.properties.namespace == namespace and std.meta.eql(value.properties.name, name)) return proposed.object == object;
        }
        const binding = try c.OperationBinding.lookup(self.allocator, self.store.objects, proposed.reservation) orelse return error.InvalidDirectCatalogOperation;
        return !(try self.store.partitionOperation(Domain, binding) orelse return error.InvalidDirectCatalogOperation).pending();
    };
    if (target.resource) |at| {
        const named = try self.store.resourceRecord(at);
        if (named.phase == .complete and !named.retired) {
            const value = named.resulting.?;
            if (value.namespace == namespace and std.meta.eql(value.name, name)) return proposed.object == object;
        }
        const binding = try c.OperationBinding.lookupResource(self.allocator, self.store.objects, proposed.reservation) orelse return error.InvalidDirectCatalogOperation;
        return !(try self.store.resourceOperation(binding) orelse return error.InvalidDirectCatalogOperation).pending();
    }
    var view: ?View = null;
    defer if (view) |*value| value.deinit();
    if (target.seed != null) {
        view = try self.open(self.allocator, target, false);
        if (view.?.table.root.next_lsn != 0 and !view.?.table.root.retired and view.?.properties.namespace == namespace and std.meta.eql(view.?.properties.name, name)) return proposed.object == object;
    }
    const binding = try c.OperationBinding.lookup(self.allocator, self.store.objects, proposed.reservation) orelse return error.InvalidDirectCatalogOperation;
    const observed = try self.store.operation(binding) orelse return error.InvalidDirectCatalogOperation;
    if (!observed.pending()) return true;
    if (view) |*value| return (try value.table.observeEvidence(binding, current)) != null;
    return false;
}

fn record(self: *Self, next_input: r.Root, operation: r.Operation, current: P.Guard) !void {
    var next = next_input;
    next.next_lsn = try std.math.add(u64, self.store.root.next_lsn, 1);
    try self.store.receipt(&next, operation.binding);
    try self.store.publish(next, .{ .operation = operation }, current);
}

/// The index names an existing declaration; it stores no browser state or
/// permission. A cancelled/rejected reservation may be replaced. An initialized
/// authority, including a retired one, keeps its identity permanently.
fn bindingAvailable(self: *Self, namespace: u64, kind: c.fuze.NativeBinding.Kind, object: u64) !bool {
    const encoded = try self.store.tree().get(self.store.root.native_bindings, try r.nameKey(namespace, try .init(kind.name()))) orelse return true;
    const selected = try r.fromValue(r.Name, self.allocator, encoded);
    try selected.validate(self.config());
    if (selected.object == object) return true;
    const target = try self.entry(selected.object) orelse return error.InvalidDirectCatalogEntry;
    if (target.seed) |_| {
        var view = try self.open(self.allocator, target, false);
        defer view.deinit();
        if (view.table.root.next_lsn != 0) return false;
    }
    const binding = try c.OperationBinding.lookup(self.allocator, self.store.objects, selected.reservation) orelse return error.InvalidDirectCatalogOperation;
    const observed = try self.store.operation(binding) orelse return error.InvalidDirectCatalogOperation;
    return observed.phase == .cancelled or observed.phase == .rejected;
}

pub fn resolveNativeBinding(self: *Self, allocator: std.mem.Allocator, namespace: u64, kind: c.fuze.NativeBinding.Kind, policy: Policy) !?View {
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    if (self.transaction_read != null) return error.UnsupportedTransactionRead;
    try check(try self.guard(scratch.allocator(), policy, try self.schema(namespace), null, .schema));
    const encoded = try self.store.tree().get(self.store.root.native_bindings, try r.nameKey(namespace, try .init(kind.name()))) orelse return null;
    const selected = try r.fromValue(r.Name, allocator, encoded);
    try selected.validate(self.config());
    const target = try self.entry(selected.object) orelse return error.InvalidDirectCatalogEntry;
    if (target.seed == null) return null;
    var view = try self.open(allocator, target, false);
    errdefer view.deinit();
    if (view.table.root.next_lsn == 0 or view.table.root.retired) {
        view.deinit();
        return null;
    }
    if (view.properties.namespace != namespace or view.properties.native_binding != kind) return error.InvalidDirectCatalogEntry;
    try c.NativeBindingSchema.validate(kind, view.table.declaration.schema.schema, view.table.root.kind == .kv);
    const required = if (kind.isKV()) try self.kvRequirements(policy, try self.authorizationSchema(namespace), view.properties.target(target.object), .inspect) else try self.requirements(policy, try self.authorizationSchema(namespace), view.properties.target(target.object), .inspect);
    const current = try policy.make_guard(policy.context, scratch.allocator(), required, null);
    try check(current);
    return view;
}

fn admissionReason(self: *Self, request: Request, known: bool, existing: ?*View, current: P.Guard) !r.Reason {
    if (try self.namespacePending(request.intent.namespace) != null) return .object_conflict;
    const object = request.binding.target.object;
    if (request.intent.action == .create) {
        if (known) return .object_conflict;
        if (request.intent.native_binding) |kind| if (!try self.bindingAvailable(request.intent.namespace, kind, object)) return .name_conflict;
    } else if (existing) |view| {
        if (view.table.root.next_lsn == 0 or view.table.root.retired or view.properties.namespace != request.intent.namespace or !std.meta.eql(view.properties.name, request.intent.name) or (view.document != null) != (request.intent.document != null)) return .object_conflict;
        if (!std.meta.eql(request.binding.expected_definition, @as(?d.Definition, view.table.root.interpretation))) return .stale_definition;
        if (request.intent.action != .alter and !std.meta.eql(view.document, request.intent.document)) return .constraint;
        if (view.document) |doc| if (doc.profile != request.intent.document.?.profile) return .constraint;
        if (request.binding.expected_data) |expected| {
            if (!expected.unchangedAt(.{ .partition = view.table.root.partition, .next_lsn = view.table.root.next_lsn }, view.table.root.changed_lsn)) return .stale_data;
        }
        if (view.table.root.pending != null or try self.pendingWithView(object, view, current)) return .object_conflict;
        // A native binding's schema/constraint meaning is fixed. Renames keep
        // the same binding and retirement leaves it unavailable to readers.
        if (view.properties.native_binding != null and request.intent.action == .alter) return .constraint;
        if ((request.intent.action == .drop and try self.hasDependents(object)) or try self.altersReferencedColumn(request)) return .dependency;
    } else return .object_conflict;
    const proposed_name = if (request.intent.action == .rename) request.intent.action.rename else request.intent.name;
    if ((request.intent.action == .create or request.intent.action == .rename) and !try self.available(request.intent.namespace, proposed_name, object, current)) return .name_conflict;
    return .none;
}

/// Checks a proposal against current policy and independently observed directory
/// and Table state. No claim, intent, reservation, native registration or write
/// is made. Row constraints and publication are still checked during execution.
pub fn preview(self: *Self, request: Request, policy: Policy) !Preview {
    try self.requireInitialized();
    try self.original(policy, request.binding);
    try request.validate(self.allocator, self.config());
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var existing: ?View = null;
    defer if (existing) |*view| view.deinit();
    const known = try self.entry(request.binding.target.object);
    if (known) |target| if (target.seed != null) {
        existing = try self.open(self.allocator, target, false);
    };
    const view: ?*View = if (existing) |*value| value else null;
    const current = try self.requestGuard(arena.allocator(), policy, request, view, true);
    try check(current);
    if (try c.OperationBinding.lookup(self.allocator, self.store.objects, request.binding.identity)) |claimed| try request.binding.requireSame(claimed);
    var result: Preview = .{
        .binding = request.binding,
        .directory_position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn },
        .current = if (view) |value| if (value.table.root.next_lsn != 0) .{ .interpretation = value.table.root.declared(), .position = .{ .partition = value.table.root.partition, .next_lsn = value.table.root.next_lsn }, .changed_lsn = value.table.root.changed_lsn, .row_count = value.table.root.live_rows } else null else null,
        .reason = try self.admissionReason(request, known != null, view, current),
    };
    if (result.reason == .none) {
        result.work = .metadata;
        switch (request.intent.action) {
            .create => |value| result.schema_fingerprint = try value.schema.fingerprint(),
            .rename, .drop => result.schema_fingerprint = view.?.table.root.schema_fingerprint,
            .alter => |change| {
                var columns: [c.fuze.TableSchema.max_columns]c.fuze.TableSchema.Column = undefined;
                const transition = try c.fuze.TableEvolution.apply(view.?.table.declaration.schema.schema, change, &columns);
                result.work = transition.work;
                result.rebuild_key = transition.rebuild_key;
                result.schema_fingerprint = try transition.after.fingerprint();
            },
        }
    }
    try check(current);
    return result;
}

/// Admission preserves the complete exact intent and name reservation. It does
/// not execute the Table mutation. Repeating it never resolves a replacement.
pub fn admit(self: *Self, request: Request, policy: Policy) !r.Operation {
    try self.requireInitialized();
    try self.original(policy, request.binding);
    try request.validate(self.allocator, self.config());
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var existing: ?View = null;
    defer if (existing) |*value| value.deinit();
    const known = try self.entry(request.binding.target.object);
    if (known) |target| if (target.seed != null) {
        existing = try self.open(self.allocator, target, false);
    };
    const current = try self.requestGuard(arena.allocator(), policy, request, if (existing) |*value| value else null, true);
    try check(current);
    if (try self.store.operation(request.binding)) |observed| {
        try c.OperationBinding.claim(self.allocator, self.store.objects, request.binding);
        try check(current);
        return observed;
    }
    const object = request.binding.target.object;
    const reason = try self.admissionReason(request, known != null, if (existing) |*view| view else null, current);
    const proposed_name = if (request.intent.action == .rename) request.intent.action.rename else request.intent.name;
    var index_batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &index_batch);
    defer self.store.index.end();
    try c.OperationBinding.claimInTree(self.allocator, &self.store.index, request.binding);
    const content = try IntentStore.stageInTree(self.allocator, &self.store.index, self.config(), request);
    var operation: r.Operation = .{ .binding = request.binding, .intent = content, .phase = .admitted, .reason = .none, .requires_settlement = request.intent.action != .rename and
        (proposedIntegrity(request, if (existing) |*value| value else null).foreign_keys.len != 0 or if (existing) |value| value.table.declaration.schema.schema.integrity.foreign_keys.len != 0 else false) };
    var next = self.store.root;
    if (reason != .none) {
        operation.phase = .rejected;
        operation.reason = reason;
    } else {
        if (request.intent.action == .create) {
            const target: r.Entry = .{ .object = object, .partition = next.next_partition, .seed = null, .resource = null, .log = null, .document = null, .descriptor = null, .connector = null };
            next.next_partition = try std.math.add(u64, next.next_partition, 1);
            next.objects = try self.store.tree().put(next.objects, try r.idKey(object), try r.pageValue(target));
            if (request.intent.native_binding) |kind| {
                const selected: r.Name = .{ .namespace = request.intent.namespace, .name = request.intent.name, .object = object, .reservation = request.binding.identity };
                next.native_bindings = try self.store.tree().put(next.native_bindings, try r.nameKey(selected.namespace, try .init(kind.name())), try r.pageValue(selected));
            }
        }
        if (request.intent.action == .create or request.intent.action == .rename) {
            const name: r.Name = .{ .namespace = request.intent.namespace, .name = proposed_name, .object = object, .reservation = request.binding.identity };
            next.names = try self.store.tree().put(next.names, try r.nameKey(name.namespace, name.name), try r.pageValue(name));
        }
        next.pending = try self.store.tree().put(next.pending, try r.idKey(object), try r.pageValue(request.binding.identity));
    }
    // Binding-index recovery validates the exact original declaration. Flush
    // its private immutable intent before that validation; only record() below
    // publishes the index, reservation and operation together.
    if (reason == .none and request.intent.native_binding != null) try self.store.index.flush();
    try self.record(next, operation, current);
    return operation;
}

fn loadRequest(self: *Self, binding: d.Binding) !?IntentStore.Owned {
    const operation = try self.store.operation(binding) orelse return null;
    var request = try IntentStore.load(self.allocator, self.store.objects, self.config(), operation.intent);
    errdefer request.deinit();
    try binding.requireSame(request.value.binding);
    return request;
}

/// Observes evidence only. It does not resume private staging, provision native
/// identities, publish a name or settle pending work as a side effect.
pub fn status(self: *Self, binding: d.Binding, policy: Policy) !Observation {
    try self.requireInitialized();
    try self.original(policy, binding);
    const operation = try self.store.operation(binding) orelse {
        // An unknown operation still requires current database access.
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        try check(try self.guard(arena.allocator(), policy, null, null, .database));
        return .not_observed;
    };
    var request = (try self.loadRequest(binding)).?;
    defer request.deinit();
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var view: ?View = null;
    defer if (view) |*value| value.deinit();
    if (try self.entry(binding.target.object)) |target| if (target.seed != null) {
        view = try self.open(self.allocator, target, false);
    };
    const current = try self.requestGuard(arena.allocator(), policy, request.value, if (view) |*value| value else null, false);
    try check(current);
    if (view) |*value| if (try value.table.observeEvidence(binding, current)) |accepted| {
        if (operation.requires_settlement and operation.phase != .settled) return .{ .finalizing = .{ .evidence = accepted, .operation = operation } };
        return .{ .committed = accepted };
    };
    return switch (operation.phase) {
        .admitted, .ready => .{ .admitted = operation },
        .rejected => .{ .rejected = operation },
        .cancelled => .{ .cancelled = operation },
        .settled => error.InvalidDirectCatalogCompletion,
    };
}

pub const Registration = struct {
    action: @FieldType(p.Authorization.Action, "register_object"),
    /// A registrar must bind its native BEGIN to this checked policy revision.
    /// Native candidate publication also checks that unchanged policy basis.
    authorization_revision: u64,
};

/// Inspect the native work required by an already admitted CREATE. This does
/// not register anything or make the Table visible. The service's registrar
/// uses the existing signed native administration/recovery operations.
pub fn registration(self: *Self, binding: d.Binding, policy: Policy) !?Registration {
    const observed = try self.status(binding, policy);
    if (observed != .admitted or binding.action != .create) return null;
    var request = (try self.loadRequest(binding)).?;
    defer request.deinit();
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const current = try self.requestGuard(arena.allocator(), policy, request.value, null, true);
    const namespace = try self.schema(request.value.intent.namespace);
    const native = try policy.registered(policy.context, request.value.intent.authorityKind(), binding.target.object);
    const fence = try current.acquire(current.context);
    defer current.release(current.context);
    if (native != null) return null;
    if (fence.policy_epoch == 0) return error.InvalidPartitionLease;
    return .{ .action = .{
        .domain = self.config().authority.domain(request.value.intent.authorityKind()),
        .owner = request.value.intent.action.create.owner,
        .schema = a.reference(namespace.authorization),
        .binding = try a.binding(self.config().scope, request.value.intent.authorityKind(), binding.target.object),
    }, .authorization_revision = fence.policy_epoch - 1 };
}

/// Attach a verified native registration to the original reserved object and
/// partition. The complete user intent stays unchanged. A lost reply recovers
/// this ready phase; only a subsequent Table acceptance publishes the name.
pub fn attachRegistration(self: *Self, binding: d.Binding, policy: Policy) !Observation {
    const observed = try self.status(binding, policy);
    if (observed != .admitted or binding.action != .create or observed.admitted.phase == .ready) return observed;
    var request = (try self.loadRequest(binding)).?;
    defer request.deinit();
    var target = try self.entry(binding.target.object) orelse return error.InvalidDirectCatalogOperation;
    if (target.seed != null) return error.InvalidDirectCatalogTransition;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const current = try self.requestGuard(arena.allocator(), policy, request.value, null, true);
    try check(current);
    const namespace = try self.schema(request.value.intent.namespace);
    const native = try policy.registered(policy.context, request.value.intent.authorityKind(), binding.target.object) orelse return error.CatalogRegistrationRequired;
    try a.validateObject(self.config().authority, self.config().scope, request.value.intent.authorityKind(), binding.target.object, a.reference(namespace.authorization), native);
    if (native.owner != request.value.intent.action.create.owner) return error.CatalogIdentityConflict;
    const properties: Properties = .{ .document = request.value.intent.document, .native_binding = request.value.intent.native_binding, .namespace = namespace.id, .authorization = native.reference.id, .name = request.value.intent.name };
    var bytes: [s.TableDeclaration.max_properties_bytes]u8 = undefined;
    var declaration = try s.TableDeclaration.prepare(self.allocator, .{ .kind = request.value.intent.kind, .object = binding.target, .revision = 1, .schema = request.value.intent.action.create.schema, .properties = try properties.encode(&bytes) });
    defer declaration.deinit();
    target.seed = try s.TableDeclaration.stage(self.store.objects, &declaration);
    var index_batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &index_batch);
    defer self.store.index.end();
    var next = self.store.root;
    next.objects = try self.store.tree().put(next.objects, try r.idKey(target.object), try r.pageValue(target));
    var ready = observed.admitted;
    ready.phase = .ready;
    try self.record(next, ready, current);
    return .{ .admitted = ready };
}

pub fn perform(self: *Self, binding: d.Binding, policy: Policy) !Observation {
    const observed = try self.status(binding, policy);
    if (observed != .admitted) return observed;
    if (binding.action == .create and observed.admitted.phase == .admitted) _ = try self.attachRegistration(binding, policy);
    var request = (try self.loadRequest(binding)).?;
    defer request.deinit();
    const target = try self.entry(binding.target.object) orelse return error.InvalidDirectCatalogOperation;
    // Metadata-only lifecycle actions can use the control reserve. ALTER stages
    // row segments against data quota but accepts its small root through control.
    var view = try self.open(self.allocator, target, binding.action != .alter);
    defer view.deinit();
    if (binding.action == .alter) view.table.log = self.store.log;
    defer if (binding.action == .alter) {
        view.table.log = self.data_log;
    };
    view.table.lose_reply = self.lose_table_reply;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const current = try self.requestGuard(arena.allocator(), policy, request.value, &view, true);
    const operation = (try self.store.operation(binding)).?;
    if (operation.closing) |close| {
        try self.terminal(operation, close.phase, close.reason, current);
        return self.status(binding, policy);
    }
    if ((binding.action == .drop and try self.hasDependents(binding.target.object)) or try self.altersReferencedColumn(request.value)) {
        try self.terminal(operation, .rejected, .dependency, current);
        return self.status(binding, policy);
    }
    const advanced = self.protectForeignColumn(request.value, &view, policy, current) catch |err| {
        switch (err) {
            error.ForeignKeyTargetChanged, error.ForeignKeyTargetMismatch, error.ForeignKeyTargetNotUniqueKey, error.IncompatibleForeignKeyColumnType => {
                try self.terminal(operation, .rejected, .dependency, current);
                return self.status(binding, policy);
            },
            else => return err,
        }
    };
    if (advanced) return self.status(binding, policy);
    var properties = view.properties;
    properties.document = request.value.intent.document;
    if (request.value.intent.action == .rename) properties.name = request.value.intent.action.rename;
    var bytes: [s.TableDeclaration.max_properties_bytes]u8 = undefined;
    const encoded = try properties.encode(&bytes);
    const outcome = switch (request.value.intent.action) {
        .create => view.table.apply(binding, &.{}, .point, current),
        .rename => view.table.changeDefinition(binding, .{ .rename = encoded }, current),
        .alter => |change| view.table.changeDefinition(binding, .{ .alter = .{ .change = change, .properties = encoded } }, current),
        .drop => view.table.changeDefinition(binding, .{ .drop = encoded }, current),
    } catch |err| {
        // Never turn an uncertain append or unavailable storage into rejection.
        if (view.table.recovery_required) return err;
        const reason: r.Reason = switch (err) {
            error.TableDefinitionChanged => .stale_definition,
            error.TableDataChanged => .stale_data,
            error.DuplicatePrimaryKey, error.MissingRequiredField, error.NullNotAllowed, error.Overflow, error.TableRetired => .constraint,
            error.IbmHfpUnderflow, error.IbmHfpOverflow, error.UnrepresentableEbcdic037, error.UnrepresentableEbcdic1047 => .constraint,
            error.CheckConstraintViolation, error.ColumnReferencedByCheckConstraint, error.ColumnReferencedByForeignKey, error.ForeignKeySetNullRequiresNullableColumn => .constraint,
            error.OnlinePhasedRewriteRequired => .rewrite_required,
            error.TableStatementScanLimit, error.TableBuildBudget => .work_limit,
            else => return err,
        };
        try self.terminal(operation, .rejected, reason, current);
        return self.status(binding, policy);
    };
    // No catalog publication is needed for visibility or the accepted result.
    // A later explicit settlement only removes the pending-work directory entry.
    const evidence: P.Evidence = .{ .binding = binding, .resulting = view.table.root.declared(), .outcome = outcome, .transaction = null };
    if (operation.requires_settlement) return .{ .finalizing = .{ .evidence = evidence, .operation = operation } };
    return .{ .committed = evidence };
}

// FK registrations belong to the original DDL operation, never to separately
// allocated client tokens. A bounded step protects one referenced ColumnId.
fn proposedIntegrity(request: Request, view: ?*View) c.fuze.TableConstraints.Integrity {
    return switch (request.intent.action) {
        .create => |value| value.schema.integrity,
        .alter => |change| if (change == .integrity) change.integrity.integrity else view.?.table.declaration.schema.schema.integrity,
        .rename => view.?.table.declaration.schema.schema.integrity,
        .drop => .{},
    };
}
fn newForeignKey(request: Request, view: ?*View, id: u32) bool {
    if (request.intent.action == .create) return true;
    for (view.?.table.declaration.schema.schema.integrity.foreign_keys) |fk| if (fk.id == id) return false;
    return true;
}
fn hasColumnDependents(self: *Self, object: u64, column: u64) !bool {
    var prefix: [17]u8 = undefined;
    std.mem.writeInt(u64, prefix[0..8], object, .big);
    prefix[8] = 1;
    std.mem.writeInt(u64, prefix[9..17], column, .big);
    const page = try self.store.tree().scan(self.store.root.dependents, try pages.Key.init(&prefix));
    const first = page.entries[0] orelse return false;
    if (!std.mem.startsWith(u8, first.key.slice(), &prefix)) return false;
    const edge = try r.fromValue(Dependency.Edge, self.allocator, first.value);
    try edge.validate();
    if (!std.meta.eql(first.key, try edge.forwardKey()) or edge.foreign_key.?.column != column) return error.InvalidCatalogDependency;
    return true;
}
fn altersReferencedColumn(self: *Self, request: Request) !bool {
    if (request.intent.action != .alter) return false;
    const column: u64 = switch (request.intent.action.alter) {
        .drop => |id| id,
        .type => |value| value.column,
        .physical => |value| value.column,
        else => return false,
    };
    return self.hasColumnDependents(request.binding.target.object, column);
}
fn foreignRequirements(self: *Self, policy: Policy, request: Request, view: ?*View, requested: p.Authorization.Guard) !p.Authorization.Guard {
    var out = requested;
    const integrity = proposedIntegrity(request, view);
    for (integrity.foreign_keys, 0..) |fk, i| {
        if (!newForeignKey(request, view, fk.id)) continue;
        const parent = fk.target_definition orelse return error.ForeignKeyDefinitionRequired;
        if (!std.meta.eql(parent.object.scope, self.config().scope) or parent.object.branch != self.config().branch or parent.object.object == request.binding.target.object) return error.ForeignKeyScopeUnsupported;
        var seen = false;
        for (integrity.foreign_keys[0..i]) |earlier| if (earlier.target_object == fk.target_object and newForeignKey(request, view, earlier.id)) {
            seen = true;
            break;
        };
        if (!seen) out = try out.merge((try self.dependencySource(parent.object, policy, 0)).requirements);
    }
    return out;
}
fn protectForeignColumn(self: *Self, request: Request, view: *View, policy: Policy, current: P.Guard) !bool {
    const operation = (try self.store.operation(request.binding)).?;
    const integrity = proposedIntegrity(request, view);
    var index: usize = 0;
    for (integrity.foreign_keys) |fk| {
        if (!newForeignKey(request, view, fk.id)) continue;
        for (fk.target_columns) |column| {
            defer index += 1;
            if (index < operation.protected_columns) continue;
            if (index != operation.protected_columns) return error.InvalidDirectCatalogOperation;
            const parent = fk.target_definition.?;
            const source = try self.dependencySource(parent.object, policy, 0);
            if (!source.live or !std.meta.eql(parent, source.interpretation) or try self.pending(fk.target_object, current)) return error.ForeignKeyTargetChanged;
            const entry_value = try self.entry(fk.target_object) orelse return error.ForeignKeyTargetChanged;
            var parent_view = try self.open(self.allocator, entry_value, false);
            defer parent_view.deinit();
            if (parent_view.table.root.kind != .table) return error.CatalogKindMismatch;
            var columns: [c.fuze.TableSchema.max_columns]c.fuze.TableSchema.Column = undefined;
            const after_schema = switch (request.intent.action) {
                .create => |value| value.schema,
                .alter => |change| (try c.fuze.TableEvolution.apply(view.table.declaration.schema.schema, change, &columns)).after,
                else => return error.InvalidDirectCatalogOperation,
            };
            try fk.validateAgainstSchemas(after_schema, parent_view.table.declaration.schema.schema);
            var declaration = try s.TableDeclaration.prepare(self.allocator, .{ .kind = .table, .object = request.binding.target, .revision = if (request.intent.action == .create) 1 else try std.math.add(u64, view.table.declaration.definition.revision, 1), .schema = after_schema, .properties = view.table.declaration.definition.properties });
            defer declaration.deinit();
            const edge: Dependency.Edge = .{ .source = parent, .dependent = .{ .kind = .table, .interpretation = (try declaration.stored()).interpretation }, .privileges = 0, .foreign_key = .{ .constraint = fk.id, .column = column } };
            if (try self.dependencyEdge(edge) != null) return error.InvalidCatalogDependency;
            var batch: s.TreeStore.Batch = .{};
            try self.store.index.beginBatch(self.options.index_work_bytes, &batch);
            defer self.store.index.end();
            var next = self.store.root;
            const encoded = try r.pageValue(edge);
            next.dependents = try self.store.tree().put(next.dependents, try edge.forwardKey(), encoded);
            next.dependencies = try self.store.tree().put(next.dependencies, try edge.reverseKey(), encoded);
            var progress = operation;
            progress.dependency_steps = try std.math.add(u32, progress.dependency_steps, 1);
            progress.protected_columns += 1;
            progress.dependency_change = .{ .edge = edge, .remove = false };
            try self.record(next, progress, current);
            return true;
        }
    }
    if (index != operation.protected_columns) return error.InvalidDirectCatalogOperation;
    return false;
}

// Closing is recorded before cleanup, and stops further Table publication.
// One step examines one reverse edge. Obsolete edges are removed only after
// the original Table outcome is known; a missing reply never releases them.
fn closeDependencies(self: *Self, operation: r.Operation, phase: r.Phase, reason: r.Reason, current: P.Guard) !bool {
    if (operation.closing == null) {
        // No new registrations and no schema removal can need cleanup.
        if (operation.protected_columns == 0 and (operation.binding.action == .create or operation.binding.action == .rename or phase != .settled)) return false;
        const prefix = try Dependency.dependentKey(operation.binding.target);
        const first = (try self.store.tree().scan(self.store.root.dependencies, try pages.Key.init(&prefix))).entries[0] orelse return false;
        if (!std.mem.startsWith(u8, first.key.slice(), &prefix)) return false;
        var progress = operation;
        progress.closing = .{ .phase = phase, .reason = reason };
        progress.dependency_change = null;
        progress.dependency_steps = try std.math.add(u32, progress.dependency_steps, 1);
        var batch: s.TreeStore.Batch = .{};
        try self.store.index.beginBatch(self.options.index_work_bytes, &batch);
        defer self.store.index.end();
        try self.record(self.store.root, progress, current);
        return true;
    }
    const prefix = try Dependency.dependentKey(operation.binding.target);
    const page = try self.store.tree().scan(self.store.root.dependencies, operation.cleanup_after orelse try pages.Key.init(&prefix));
    const item = page.entries[0] orelse return false;
    if (!std.mem.startsWith(u8, item.key.slice(), &prefix)) return false;
    const edge = try r.fromValue(Dependency.Edge, self.allocator, item.value);
    try edge.validate();
    if (!std.meta.eql(item.key, try edge.reverseKey())) return error.InvalidCatalogDependency;
    var remove = false;
    if (edge.foreign_key) |foreign| {
        remove = true;
        const target = try self.entry(operation.binding.target.object) orelse return error.InvalidDirectCatalogOperation;
        if (target.seed != null) {
            var view = try self.open(self.allocator, target, false);
            defer view.deinit();
            if (view.table.root.next_lsn != 0 and !view.table.root.retired) {
                for (view.table.declaration.schema.schema.integrity.foreign_keys) |fk| if (fk.id == foreign.constraint) {
                    remove = false;
                    break;
                };
            }
        }
    }
    var progress = operation;
    progress.dependency_steps = try std.math.add(u32, progress.dependency_steps, 1);
    progress.cleanup_after = item.key;
    progress.dependency_change = if (remove) .{ .edge = edge, .remove = true } else null;
    var batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &batch);
    defer self.store.index.end();
    var next = self.store.root;
    if (remove) {
        next.dependents = try self.store.tree().remove(next.dependents, try edge.forwardKey());
        next.dependencies = try self.store.tree().remove(next.dependencies, try edge.reverseKey());
    }
    try self.record(next, progress, current);
    return true;
}

fn hasDependents(self: *Self, object: u64) !bool {
    const prefix = try r.idKey(object);
    const page = try self.store.tree().scan(self.store.root.dependents, prefix);
    const first = page.entries[0] orelse return false;
    if (!std.mem.startsWith(u8, first.key.slice(), prefix.slice())) return false;
    const edge = try r.fromValue(Dependency.Edge, self.allocator, first.value);
    try edge.validate();
    if (!std.meta.eql(first.key, try edge.forwardKey()) or edge.source.object.object != object) return error.InvalidCatalogDependency;
    return true;
}

fn dependentRequirements(self: *Self, policy: Policy, object: d.Object, write: bool) !p.Authorization.Guard {
    try object.validate();
    if (object.scope.realm != self.config().scope.realm or object.branch != 1) return error.CatalogDenied;
    if (std.meta.eql(object.scope, self.config().scope)) {
        if (try self.connectorCurrent(object.object)) |value| return self.connectorRequirements(policy, value, if (write) .administer else .inspect);
        if (try self.descriptorCurrent(object.object)) |value| return self.requirements(policy, try self.authorizationSchema(value.properties.namespace), value.properties.target(object.object), if (write) .alter else .inspect);
        if (try self.partitionRecord(DocumentTree, object.object)) |known| {
            const value = known.resulting orelse return error.CatalogDenied;
            return self.documentRequirements(policy, try self.authorizationSchema(value.properties.namespace), value.properties.target(object.object), if (write) .administer else .inspect);
        }
        if (try self.logRecord(object.object)) |known| {
            const value = known.resulting orelse return error.CatalogDenied;
            const namespace = try self.authorizationSchema(value.properties.namespace);
            _ = try self.requirements(policy, namespace, null, .schema);
            try self.verifiedObject(policy, L.authorityKind(value.kind()), object.object, value.properties.authorization, a.reference(namespace.authorization));
            return c.LogAuthority.requirements(self.config().authority, policy.subject, namespace, value.properties.target(object.object), if (write) .administer else .inspect);
        }
        if (try self.entry(object.object)) |target| if (target.seed) |seed| {
            var view = try self.open(self.allocator, target, false);
            defer view.deinit();
            if (seed.kind == .table) return self.requirements(policy, try self.authorizationSchema(view.properties.namespace), view.properties.target(object.object), if (write) .alter else .inspect);
            return self.kvRequirements(policy, try self.authorizationSchema(view.properties.namespace), view.properties.target(object.object), if (write) .administer else .inspect);
        };
        const known = try self.namedRecord(object.object) orelse return error.CatalogDenied;
        const value = known.resulting orelse return error.CatalogDenied;
        return self.documentRequirements(policy, try self.authorizationSchema(value.namespace), .{ .id = object.object, .schema = value.namespace, .authorization = value.authorization }, if (write) .administer else .inspect);
    }
    var result = try self.requirements(policy, null, null, .database);
    result.requirements[1] = .{ .object = .{ .kind = .resource, .id = object.scope.resource }, .privileges = if (write) 4 else 1 };
    return result;
}

/// Resource declarations use their catalog metadata authority, never write
/// access to the shared catalog's backing native resource. Registration may
/// precede publication after allocation has fixed the exact interpretation.
fn dependentDefinition(self: *Self, dependent: Dependency.Dependent) !bool {
    const object = dependent.interpretation.object;
    if (dependent.kind == .captured or dependent.kind == .maintained)
        return !std.meta.eql(object.scope, self.config().scope);
    if (!std.meta.eql(object.scope, self.config().scope)) return false;
    if (dependent.kind == .source or dependent.kind == .sink) {
        const value = try self.connectorCurrent(object.object) orelse return false;
        return !value.dropped and value.declaration.kind == (if (dependent.kind == .source) SourceArtifact.Kind.source else .sink) and std.meta.eql(value.declaration.interpretation, dependent.interpretation);
    }
    if (dependent.kind == .view or dependent.kind == .property_graph or dependent.kind == .foreign) {
        const value = try self.descriptorCurrent(object.object) orelse return false;
        return !value.retired and Descriptor.dependentKind(value.kind) == dependent.kind and std.meta.eql(value.interpretation, dependent.interpretation);
    }
    if (dependent.kind == .stream or dependent.kind == .queue) {
        const known = try self.logRecord(object.object) orelse return false;
        const value = known.resulting orelse return false;
        return known.phase == .complete and !value.stored.retired and
            (dependent.kind == .queue) == (value.kind() == .queue) and std.meta.eql(dependent.interpretation, value.stored.declaration.interpretation);
    }
    if (dependent.kind == .kv or dependent.kind == .managed or dependent.kind == .application) {
        const target = try self.entry(object.object) orelse return false;
        if (target.seed == null or target.seed.?.kind != .kv) return false;
        var view = try self.open(self.allocator, target, false);
        defer view.deinit();
        return view.table.root.next_lsn != 0 and !view.table.root.retired and std.meta.eql(dependent.interpretation, view.table.root.interpretation);
    }
    if (dependent.kind == .document) if (try self.partitionRecord(DocumentTree, object.object)) |known| {
        const value = known.resulting orelse return false;
        return known.phase == .complete and !value.stored.retired and std.meta.eql(dependent.interpretation, value.stored.declaration.interpretation);
    };
    const known = try self.namedRecord(object.object) orelse return false;
    if ((known.phase != .allocated and known.phase != .complete) or known.retired) return false;
    const value = known.resulting.?;
    if (dependent.kind != .document) return false;
    return std.meta.eql(dependent.interpretation, try value.interpretation(self.allocator));
}

fn dependencyAdministration(self: *Self, policy: Policy) !p.Authorization.Guard {
    var result = try self.requirements(policy, null, null, .database);
    result.requirements[1] = .{ .object = .{ .kind = .realm, .id = 0 }, .privileges = p.permission(.admin) };
    return result;
}

fn dependencyOperationRequirements(self: *Self, policy: Policy, binding: Dependency.Binding, write: bool) !p.Authorization.Guard {
    if (binding.authority == .dependent) return self.dependentRequirements(policy, binding.edge.dependent.interpretation.object, write);
    var found = try self.dependencySource(binding.edge.source.object, policy, 0);
    found.requirements.requirements[2].?.privileges = 0;
    found.requirements.requirements[2].?.access = .ownership;
    return (try self.dependencyAdministration(policy)).merge(found.requirements);
}

const DependencySource = struct { interpretation: d.Definition, live: bool, requirements: p.Authorization.Guard };
fn dependencySource(self: *Self, object: d.Object, policy: Policy, privileges: u64) !DependencySource {
    try object.validate();
    if (!std.meta.eql(object.scope, self.config().scope) or object.branch != self.config().branch) return error.CatalogDenied;
    const target = try self.entry(object.object) orelse return error.CatalogDenied;
    if (target.connector != null) {
        const value = try self.connectorCurrent(object.object) orelse return error.CatalogDenied;
        if (value.declaration.kind == .source or privileges & ~c.SourceAuthority.actions(value.declaration.kind) != 0) return error.InvalidCatalogDependency;
        var required = try self.connectorRequirements(policy, value, .inspect);
        if (privileges != 0) required.requirements[2].?.privileges = privileges;
        return .{ .interpretation = value.declaration.interpretation, .live = !value.dropped, .requirements = required };
    }
    if (target.log) |at| {
        const known = try self.store.logRecord(at);
        const value = known.resulting orelse return error.CatalogDenied;
        const namespace = try self.authorizationSchema(value.properties.namespace);
        _ = try self.requirements(policy, namespace, null, .schema);
        try self.verifiedObject(policy, L.authorityKind(value.kind()), object.object, value.properties.authorization, a.reference(namespace.authorization));
        var required = try c.LogAuthority.requirements(self.config().authority, policy.subject, namespace, value.properties.target(object.object), .inspect);
        if (privileges & ~c.LogAuthority.all_privileges != 0) return error.InvalidCatalogDependency;
        if (privileges != 0) required.requirements[2].?.privileges = privileges;
        return .{ .interpretation = value.stored.declaration.interpretation, .live = known.phase == .complete and !value.stored.retired, .requirements = required };
    }
    if (target.document) |at| {
        const known = try self.store.partitionRecord(DocumentTree, at);
        const value = known.resulting orelse return error.CatalogDenied;
        if (!std.meta.eql(value.stored.declaration.interpretation.object, object)) return error.InvalidDirectCatalogEntry;
        if (privileges != 0 and privileges != a.select and privileges != Dependency.document_read_write) return error.InvalidCatalogDependency;
        var required = try self.documentRequirements(policy, try self.authorizationSchema(value.properties.namespace), value.properties.target(object.object), if (privileges == 0) .inspect else .read);
        if (privileges == Dependency.document_read_write) required.requirements[2].?.privileges |= c.DocumentAuthority.mutate;
        return .{ .interpretation = value.stored.declaration.interpretation, .live = known.phase == .complete and !value.stored.retired, .requirements = required };
    }
    if (target.resource) |at| {
        const known = try self.store.resourceRecord(at);
        const value = known.resulting orelse return error.CatalogDenied;
        if (!std.meta.eql(value.object, object)) return error.InvalidDirectCatalogEntry;
        // SELECT is the shared logical read requirement. It maps to native
        // INSPECT/READ for named Document data; row mutation masks are not
        // meaningful for these source kinds and must not be reinterpreted.
        if (privileges != 0 and privileges != a.select) return error.InvalidCatalogDependency;
        var required = try self.documentRequirements(policy, try self.authorizationSchema(value.namespace), .{ .id = object.object, .schema = value.namespace, .authorization = value.authorization }, if (privileges == 0) .inspect else .read);
        if (privileges != 0) {
            var native: p.Authorization.Guard = .{ .subject = policy.subject, .requirements = @splat(null) };
            native.requirements[0] = .{ .object = .{ .kind = .resource, .id = value.resource }, .privileges = p.State.permission(.inspect) | p.State.permission(.read) };
            required = try required.merge(native);
        }
        return .{ .interpretation = try value.interpretation(self.allocator), .live = known.phase == .complete and !known.retired, .requirements = required };
    }
    const seed = target.seed orelse return error.CatalogDenied;
    const allowed = if (seed.kind == .kv) c.KVAuthority.all_privileges else a.table_actions;
    if (privileges & ~allowed != 0) return error.InvalidCatalogDependency;
    var view = try self.open(self.allocator, target, false);
    defer view.deinit();
    const namespace = try self.authorizationSchema(view.properties.namespace);
    var requested = if (seed.kind == .kv)
        try self.kvRequirements(policy, namespace, view.properties.target(object.object), .inspect)
    else
        try self.requirements(policy, namespace, view.properties.target(object.object), .inspect);
    if (privileges != 0) {
        requested.requirements[2].?.privileges = privileges |
            @as(u64, if (seed.kind == .kv and view.properties.native_binding == .secret_references and privileges & c.KVAuthority.read != 0) c.KVAuthority.use_secret else 0);
        requested.requirements[2].?.access = .all;
    }
    return .{ .interpretation = view.table.root.interpretation, .live = view.table.root.next_lsn != 0 and !view.table.root.retired, .requirements = requested };
}

fn dependencyEdge(self: *Self, edge: Dependency.Edge) !?pages.Value {
    const found = try self.store.tree().get(self.store.root.dependents, try edge.forwardKey());
    const reverse = try self.store.tree().get(self.store.root.dependencies, try edge.reverseKey());
    if (!std.meta.eql(found, reverse)) return error.InvalidCatalogDependency;
    if (found) |value| {
        const saved = try r.fromValue(Dependency.Edge, self.allocator, value);
        try saved.validate();
        if (!std.meta.eql(saved, edge)) return error.DataIdentityConflict;
    }
    return found;
}

pub fn dependencyState(self: *Self, edge: Dependency.Edge, policy: Policy) !Dependency.State {
    try self.requireInitialized();
    try edge.validate();
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const source = try self.dependencySource(edge.source.object, policy, 0);
    const required = try source.requirements.merge(try self.dependentRequirements(policy, edge.dependent.interpretation.object, false));
    const current = try policy.make_guard(policy.context, arena.allocator(), required, null);
    try check(current);
    const result: Dependency.State = .{ .edge = edge, .position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn }, .present = try self.dependencyEdge(edge) != null };
    try check(current);
    return result;
}

/// Recheck a registered dependency's exact live definitions and current action
/// privileges without creating an operation receipt or changing the graph.
/// The authenticated caller also rechecks the combined guard before disclosure.
pub fn checkDependency(self: *Self, edge: Dependency.Edge, policy: Policy) !void {
    try self.requireInitialized();
    try edge.validate();
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const source = try self.dependencySource(edge.source.object, policy, edge.privileges);
    const requested = try source.requirements.merge(try self.dependentRequirements(policy, edge.dependent.interpretation.object, false));
    const current = try policy.make_guard(policy.context, arena.allocator(), requested, null);
    try check(current);
    if (!source.live or !std.meta.eql(source.interpretation, edge.source) or
        !try self.dependentDefinition(edge.dependent) or try self.dependencyEdge(edge) == null) return error.CatalogDefinitionChanged;
    try check(current);
}

/// The initial managed profile excludes output chaining and multiple writers.
/// Checking under the catalog publication CAS makes this also a cycle guard:
/// no managed output can be another computation's input in either order.
/// Scan resident memory is one page; admission work uses the index byte budget.
fn managedDependencyAllowed(self: *Self, edge: Dependency.Edge) !bool {
    const prefix = try r.idKey(edge.source.object.object);
    var after = prefix;
    var bytes: usize = 0;
    while (true) {
        const page = try self.store.tree().scan(self.store.root.dependents, after);
        var found = false;
        for (page.entries) |slot| {
            const item = slot orelse return true;
            if (!std.mem.startsWith(u8, item.key.slice(), prefix.slice())) return true;
            bytes = try std.math.add(usize, bytes, @sizeOf(pages.Value));
            if (bytes > self.options.index_work_bytes) return error.StorageBudgetExceeded;
            const other = try r.fromValue(Dependency.Edge, self.allocator, item.value);
            try other.validate();
            if ((other.dependent.kind == .managed or (edge.dependent.kind == .managed and other.dependent.kind == .application)) and !std.meta.eql(other, edge) and
                ((other.privileges | edge.privileges) & (a.insert | a.delete) != 0)) return false;
            after = item.key;
            found = true;
        }
        if (!found) return true;
    }
}

/// One bounded catalog acceptance updates both directions and its exact receipt.
/// Register requires current source actions and dependent metadata write access.
/// Remove/cancel can close an explicitly known edge after source rights change;
/// they require dependent write access, never infer permission from PID ownership.
pub fn dependencyOperation(self: *Self, binding: Dependency.Binding, command: Dependency.Command, policy: Policy) !Dependency.Observation {
    try self.requireInitialized();
    try binding.validate();
    // Queue declaration edges also retain historical routing. Removing one
    // requires the Queue's closure/retention proof, not generic graph editing.
    if (binding.edge.foreign_key != null) return error.TableDependencyOwned;
    if (binding.edge.dependent.kind == .view or binding.edge.dependent.kind == .property_graph or binding.edge.dependent.kind == .foreign or binding.edge.dependent.kind == .source or binding.edge.dependent.kind == .sink) return error.CatalogDependencyOwned;
    if (binding.action == .remove and binding.edge.dependent.kind == .queue) return error.QueueDependencyRetained;
    if (!binding.connection.matches(self.config()) or binding.connection.principal != policy.subject.principal()) return error.CatalogDenied;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const inspect = try policy.make_guard(policy.context, arena.allocator(), try self.dependencyOperationRequirements(policy, binding, false), null);
    try check(inspect);
    if (try c.OperationBinding.lookupDependency(self.allocator, self.store.objects, binding.identity())) |known| try known.requireSame(binding);
    if (try self.store.dependency(binding)) |outcome| {
        try check(inspect);
        return .{ .outcome = outcome };
    }
    if (command == .inspect) return .not_observed;
    var requested = try self.dependencyOperationRequirements(policy, binding, true);
    var source: ?DependencySource = null;
    if (command == .accept and binding.action == .register) {
        const found = try self.dependencySource(binding.edge.source.object, policy, binding.edge.privileges);
        requested = try requested.merge(found.requirements);
        source = found;
    }
    const current = try policy.make_guard(policy.context, arena.allocator(), requested, null);
    try check(current);
    var outcome: Dependency.Outcome = .{
        .binding = binding,
        .position = .{ .partition = self.config().partition, .next_lsn = try std.math.add(u64, self.store.root.next_lsn, 1) },
        .phase = if (command == .cancel) .cancelled else .applied,
        .reason = .none,
        .changed = false,
    };
    if (source) |value| {
        if (!value.live or !std.meta.eql(value.interpretation, binding.edge.source) or !try self.dependentDefinition(binding.edge.dependent)) {
            outcome.phase = .rejected;
            outcome.reason = .stale_definition;
        } else if ((binding.edge.dependent.kind == .managed or binding.edge.dependent.kind == .application) and !try self.managedDependencyAllowed(binding.edge)) {
            outcome.phase = .rejected;
            outcome.reason = .source_busy;
        } else if (try self.pending(binding.edge.source.object.object, current)) {
            outcome.phase = .rejected;
            outcome.reason = .source_busy;
        }
    }
    const previous = try self.dependencyEdge(binding.edge);
    var index_batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &index_batch);
    defer self.store.index.end();
    try c.OperationBinding.claimDependencyInTree(self.allocator, &self.store.index, binding);
    var next = self.store.root;
    if (outcome.phase == .applied) {
        outcome.changed = (binding.action == .register) == (previous == null);
        if (outcome.changed) {
            if (binding.action == .register) {
                const encoded = try r.pageValue(binding.edge);
                next.dependents = try self.store.tree().put(next.dependents, try binding.edge.forwardKey(), encoded);
                next.dependencies = try self.store.tree().put(next.dependencies, try binding.edge.reverseKey(), encoded);
            } else {
                next.dependents = try self.store.tree().remove(next.dependents, try binding.edge.forwardKey());
                next.dependencies = try self.store.tree().remove(next.dependencies, try binding.edge.reverseKey());
            }
        }
    }
    next.next_lsn = outcome.position.next_lsn;
    try self.store.receiptIdentity(&next, binding.identity());
    try self.store.publish(next, .{ .dependency = outcome }, current);
    return .{ .outcome = outcome };
}

/// Bounded, current-authorized graph inspection. A continuation is tied to the
/// catalog position; a changed directory rejects rather than stitching pages.
/// Filtered entries still advance the bounded scan but reveal no dependent IDs.
pub fn dependencyPage(self: *Self, selection: Dependency.Selection, cursor: ?Dependency.Cursor, authority: Dependency.Authority, policy: Policy) !Dependency.Page {
    try self.requireInitialized();
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var prefix: pages.Key = undefined;
    var requested: p.Authorization.Guard = undefined;
    switch (selection) {
        .dependents => |object| {
            const found = try self.dependencySource(object, policy, 0);
            requested = found.requirements;
            prefix = try r.idKey(object.object);
        },
        .dependencies => |object| {
            try object.validate();
            if (object.scope.realm != self.config().scope.realm or object.branch != 1) return error.CatalogDenied;
            requested = if (authority == .dependent) try self.dependentRequirements(policy, object, false) else try self.dependencyAdministration(policy);
            prefix = try pages.Key.init(&try Dependency.dependentKey(object));
        },
    }
    if (authority == .catalog_administrator) requested = try requested.merge(try self.dependencyAdministration(policy));
    const current = try policy.make_guard(policy.context, arena.allocator(), requested, null);
    try check(current);
    const position: d.Position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn };
    var after_key = prefix;
    if (cursor) |after| {
        try after.validate();
        if (!std.meta.eql(after.selection, selection) or after.authority != authority) return error.InvalidCatalogCursor;
        if (!std.meta.eql(after.position, position)) return error.CatalogObservationChanged;
        if (!std.mem.startsWith(u8, after.after.slice(), prefix.slice())) return error.InvalidCatalogCursor;
        after_key = after.after;
    }
    const page = try self.store.tree().scan(if (selection == .dependents) self.store.root.dependents else self.store.root.dependencies, after_key);
    var result: Dependency.Page = .{ .position = position };
    var count: usize = 0;
    var disclosure = current;
    var last: ?pages.Key = null;
    for (page.entries[0..Dependency.page_entries]) |slot| {
        const item = slot orelse break;
        if (!std.mem.startsWith(u8, item.key.slice(), prefix.slice())) {
            try check(disclosure);
            return result;
        }
        const edge = try r.fromValue(Dependency.Edge, self.allocator, item.value);
        try edge.validate();
        switch (selection) {
            .dependents => |object| if (!std.meta.eql(object, edge.source.object)) return error.InvalidCatalogDependency,
            .dependencies => |object| if (!std.meta.eql(object, edge.dependent.interpretation.object)) return error.InvalidCatalogDependency,
        }
        if (!std.meta.eql(item.key, if (selection == .dependents) try edge.forwardKey() else try edge.reverseKey())) return error.InvalidCatalogDependency;
        last = item.key;
        const extra = if (selection == .dependents)
            (if (authority == .dependent) try self.dependentRequirements(policy, edge.dependent.interpretation.object, false) else try self.dependencyAdministration(policy))
        else blk: {
            const found = try self.dependencySource(edge.source.object, policy, 0);
            break :blk found.requirements;
        };
        const combined = try requested.merge(extra);
        const disclosure_guard = try policy.make_guard(policy.context, arena.allocator(), combined, null);
        check(disclosure_guard) catch |err| {
            if (err == error.CatalogDenied or err == error.Forbidden) continue;
            return err;
        };
        requested = combined;
        disclosure = disclosure_guard;
        result.entries[count] = edge;
        count += 1;
    }
    if (last) |after| if (page.entries[Dependency.page_entries] != null or page.next != null) {
        result.next = .{ .selection = selection, .authority = authority, .position = position, .after = after };
    };
    try check(disclosure);
    return result;
}

/// Row admission and outcomes belong to the Table partition. None of these
/// operations publishes a catalog root or resolves the current name again.
pub fn previewRows(self: *Self, request: s.TableDmlIntent.Request, policy: Policy) !RowPreview {
    try self.requireInitialized();
    try self.original(policy, request.binding);
    try request.validate();
    const target = try self.entry(request.binding.target.object) orelse return error.CatalogDenied;
    var view = try self.open(self.allocator, target, false);
    defer view.deinit();
    if (view.table.root.kind != .table) return error.CatalogKindMismatch;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const namespace = try self.authorizationSchema(view.properties.namespace);
    const access: a.Access = switch (request.binding.action) {
        .insert => .insert,
        .update => .update,
        .delete, .truncate => .delete,
        else => return error.UnsupportedTableAction,
    };
    const required = try (try self.requirements(policy, namespace, view.properties.target(target.object), access)).merge(try self.requirements(policy, namespace, view.properties.target(target.object), .inspect));
    const current = try policy.make_guard(policy.context, arena.allocator(), required, request.binding.prerequisite);
    try check(current);
    if (try c.OperationBinding.lookup(self.allocator, self.data_objects, request.binding.identity)) |known| try request.binding.requireSame(known);
    var result: RowPreview = .{
        .binding = request.binding,
        .directory_position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn },
        .current = .{ .interpretation = view.table.root.declared(), .position = .{ .partition = view.table.root.partition, .next_lsn = view.table.root.next_lsn }, .changed_lsn = view.table.root.changed_lsn, .row_count = view.table.root.live_rows },
        .reason = .none,
    };
    view.table.checkExpectations(request.binding, current) catch |err| switch (err) {
        error.TableDefinitionChanged => result.reason = .stale_definition,
        error.TableDataChanged => result.reason = .stale_data,
        error.TableRetired, error.TableNotCreated => result.reason = .object_conflict,
        else => return err,
    };
    if (result.reason == .none) {
        if (!std.meta.eql(request.interpretation, result.current.interpretation)) return error.TableSchemaChanged;
        if (try self.pendingWithView(target.object, &view, current)) result.reason = .object_conflict;
    }
    try check(current);
    return result;
}

pub fn admitRows(self: *Self, request: s.TableDmlIntent.Request, policy: Policy) !P.OperationState {
    try request.validate();
    return self.rowOperation(request.binding, .admit, request, policy);
}
pub fn performRows(self: *Self, binding: d.Binding, policy: Policy) !P.OperationState {
    return self.rowOperation(binding, .perform, null, policy);
}
pub fn rowStatus(self: *Self, binding: d.Binding, policy: Policy) !P.OperationState {
    return self.rowOperation(binding, .status, null, policy);
}
pub fn cancelRows(self: *Self, binding: d.Binding, policy: Policy) !P.OperationState {
    return self.rowOperation(binding, .cancel, null, policy);
}
pub fn applyRows(self: *Self, request: s.TableDmlIntent.Request, policy: Policy) !P.OperationState {
    try request.validate();
    return self.rowOperation(request.binding, .commit, request, policy);
}
fn commitClientTable(self: *Self, allocator: std.mem.Allocator, binding: c.DirectClientToken.Binding, routes: *Routing.Coverage, policy: Policy) !c.DirectClientToken.TableCommit {
    // Serialize the token across both owners. A retry always observes the
    // originally selected operation, even if the new preparation names another Table.
    const routed = try Routing.decision(self, routes.latest, binding.key);
    const previous = if (routed) |decision| decision.progress else try self.store.clientTokenState(binding.key);
    if (previous) |state| {
        if (state.capture != null) return error.SourceCaptureOperationRequired;
        if (state.source != null) return error.DocumentSourceOperationRequired;
        try self.requireTransactionMutation(state.receipt);
        try check(try self.intentGuard(allocator, state.receipt.binding.intent, policy));
        try state.receipt.binding.retry(binding);
        return routed orelse .{ .progress = state, .outcome = null };
    }
    const usage = try self.clientCharge(routes.latest, binding);
    if (!std.meta.eql(usage.limits, binding.budget.limits)) return error.ClientBudgetConflict;
    if (usage.operations >= usage.limits.operations or binding.budget.bytes > usage.limits.bytes - usage.bytes) return error.ClientTokenCapacity;
    const admission = try binding.tableAdmission(try self.nextClientId(routes.latest), routes.latest);
    // An append error may follow acceptance. Close the absence check until the
    // replacement has reverified the full physical inventory.
    errdefer routes.* = .{};
    var selected = routes.latest;
    const outcome = try self.commitSavedRows(allocator, binding.intent.table, admission, &selected, policy);
    if (outcome != .committed and outcome != .rejected) return error.InvalidTableClientOriginal;
    routes.latest = selected;
    routes.seen = selected.?.count;
    const accepted = (try Routing.decision(self, selected, binding.key)) orelse return error.InvalidTableClientOriginal;
    if (!std.meta.eql(outcome, accepted.outcome.?)) return error.InvalidTableClientOriginal;
    return accepted;
}
pub fn applySavedRows(self: *Self, allocator: std.mem.Allocator, reference: c.DirectTableIntent.Reference, policy: Policy) !P.OperationState {
    return self.commitSavedRows(allocator, reference, null, null, policy);
}
fn commitSavedRows(self: *Self, allocator: std.mem.Allocator, reference: c.DirectTableIntent.Reference, admission: ?s.TablePartitionRecord.ClientAdmission, selected: ?*?s.TableClientRoutes.Root, policy: Policy) !P.OperationState {
    if (reference.binding.action != .insert and reference.binding.action != .update and reference.binding.action != .delete and reference.binding.action != .truncate) return error.UnsupportedTableAction;
    try self.requireInitialized();
    try self.original(policy, reference.binding);
    try c.Model.nativeId(reference.namespace);
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const namespace_value = self.authorizationSchema(reference.namespace) catch |err| {
        try check(try self.guard(arena.allocator(), policy, null, null, .database));
        return err;
    };
    const target = try self.entry(reference.binding.target.object) orelse return error.CatalogDenied;
    if (target.seed == null) return error.CatalogDenied;
    var view = try self.open(self.allocator, target, false);
    defer view.deinit();
    if (view.properties.namespace != reference.namespace or view.table.root.next_lsn == 0) return error.CatalogDenied;
    if (view.table.root.kind != .table) {
        try check(try self.guard(arena.allocator(), policy, namespace_value, null, .schema));
        return error.CatalogKindMismatch;
    }
    const access: a.Access = switch (reference.binding.action) {
        .insert => .insert,
        .update => .update,
        .delete, .truncate => .delete,
        else => unreachable,
    };
    const required = try self.requirements(policy, namespace_value, view.properties.target(target.object), access);
    var current = try policy.make_guard(policy.context, arena.allocator(), required, null);
    try check(current);
    const request = (try c.DirectTableIntentStore.loadRows(allocator, arena.allocator(), self.data_objects, reference)) orelse return error.UnsupportedTableAction;
    try request.validate();
    if (request.binding.prerequisite != null) {
        current = try policy.make_guard(policy.context, arena.allocator(), required, request.binding.prerequisite);
        try check(current);
    }
    try self.claimDataBinding(request.binding);
    // commitOriginal checks the original operation even when the pending DDL
    // index is empty. Only a populated index needs the earlier distinction.
    if (self.store.root.pending != null and try view.table.operationState(request.binding, current) == .not_observed and
        try self.pendingWithView(target.object, &view, current)) return error.CatalogObjectBusy;
    view.table.lose_reply = self.lose_table_reply;
    const result = try view.table.commitOriginal(request, admission, current);
    if (selected) |output| output.* = view.table.root.client_routes;
    return result;
}

fn rowOperation(self: *Self, binding: d.Binding, action: enum { admit, commit, perform, status, cancel }, request: ?s.TableDmlIntent.Request, policy: Policy) !P.OperationState {
    try self.requireInitialized();
    try self.original(policy, binding);
    const access: a.Access = switch (binding.action) {
        .insert => .insert,
        .update => .update,
        .delete, .truncate => .delete,
        else => return error.UnsupportedTableAction,
    };
    const target = try self.entry(binding.target.object) orelse return error.CatalogDenied;
    var view = try self.open(self.allocator, target, action == .cancel);
    defer view.deinit();
    if (view.table.root.kind != .table) return error.CatalogKindMismatch;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const required = try self.requirements(policy, try self.authorizationSchema(view.properties.namespace), view.properties.target(target.object), access);
    const current = try policy.make_guard(policy.context, arena.allocator(), required, if (action == .admit or action == .commit or action == .perform) binding.prerequisite else null);
    try check(current);
    if (action == .admit or action == .commit) {
        try self.claimDataBinding(binding);
        if (try view.table.operationState(binding, current) == .not_observed and try self.pendingWithView(target.object, &view, current)) return error.CatalogObjectBusy;
    }
    view.table.lose_reply = self.lose_table_reply;
    return switch (action) {
        .admit => view.table.admit(request.?, current),
        .commit => view.table.commit(request.?, current),
        .perform => view.table.perform(binding, current),
        .status => view.table.operationState(binding, current),
        .cancel => view.table.cancel(binding, current),
    };
}

pub const KVAccess = struct { view: View, current: P.Guard, requirements: p.Authorization.Guard };

/// Borrow the common state owner under the KV domain's current policy. The
/// host serializes access with publication and returns/destroys the owned view.
pub fn kvAccess(self: *Self, allocator: std.mem.Allocator, object: d.Object, access: c.KVAuthority.Access, control: bool, prerequisite: ?p.Authorization.Guard, policy: Policy) !KVAccess {
    try self.requireInitialized();
    try object.validate();
    if (!std.meta.eql(object.scope, self.config().scope) or object.branch != self.config().branch) return error.CatalogDenied;
    const target = try self.entry(object.object) orelse return error.CatalogDenied;
    if (target.seed == null) return error.CatalogDenied;
    if (target.seed.?.kind != .kv) return error.CatalogKindMismatch;
    var view = try self.open(self.allocator, target, control);
    errdefer view.deinit();
    _ = try s.KVDeclaration.fromPhysical(view.table.declaration.definition);
    const required = try self.kvRequirements(policy, try self.authorizationSchema(view.properties.namespace), view.properties.target(object.object), access);
    const current = try policy.make_guard(policy.context, allocator, required, prerequisite);
    try check(current);
    if (view.table.root.next_lsn == 0) return error.CatalogRegistrationRequired;
    if (self.transaction_read) |context| {
        if (access == .read) {
            try self.overlayTransactionRead(&view, context, current, policy);
        } else if (access == .inspect) {
            const read_req = try self.kvRequirements(policy, try self.authorizationSchema(view.properties.namespace), view.properties.target(object.object), .read);
            const read_guard = try policy.make_guard(policy.context, allocator, read_req, prerequisite);
            try check(read_guard);
            try self.overlayTransactionRead(&view, context, read_guard, policy);
        } else return error.UnsupportedTransactionRead;
    }
    return .{ .view = view, .current = current, .requirements = required };
}

pub fn kvReady(self: *Self, object: d.Object, current: P.Guard) !void {
    if (try self.pending(object.object, current)) return error.CatalogObjectBusy;
}

const SnapshotAccess = struct { view: View, current: P.Guard };
pub const StorageObservation = struct {
    interpretation: s.TableDeclaration.Stored,
    position: d.Position,
    changed_lsn: u64,
    live_rows: u64,
    pending: struct { rows: u64, bytes: u64, complete: bool, oldest_lsn: ?u64 },
    archive_through: u64,
    recovery_through: ?u64,
    history_floor: u64,
    next_segment: u64,
    maintenance: @FieldType(P.Root, "maintenance"),
};
pub const FlushTarget = struct { object: d.Object, through: d.Position };
pub const FlushObservation = struct { target: FlushTarget, observed: StorageObservation, complete: bool };

fn storageAccess(self: *Self, allocator: std.mem.Allocator, object: d.Object, policy: Policy, write: bool) !SnapshotAccess {
    try self.requireInitialized();
    try object.validate();
    if (!std.meta.eql(object.scope, self.config().scope) or object.branch != self.config().branch) return error.CatalogDenied;
    const target = try self.entry(object.object) orelse return error.CatalogDenied;
    if (target.seed == null) return error.CatalogDenied;
    var view = try self.open(self.allocator, target, false);
    errdefer view.deinit();
    if (view.table.root.kind != .table) return error.CatalogKindMismatch;
    const current = try self.guard(allocator, policy, try self.authorizationSchema(view.properties.namespace), view.properties.target(object.object), if (write) .alter else .inspect);
    try check(current);
    if (view.table.root.next_lsn == 0) return error.CatalogRegistrationRequired;
    return .{ .view = view, .current = current };
}
fn storageState(view: *View, limit: u16, guard_value: P.Guard) !StorageObservation {
    const backlog = try view.table.pendingRows(limit, guard_value);
    const root = view.table.root;
    return .{
        .interpretation = root.declared(),
        .position = .{ .partition = root.partition, .next_lsn = root.next_lsn },
        .changed_lsn = root.changed_lsn,
        .live_rows = root.live_rows,
        .pending = .{ .rows = backlog.rows, .bytes = backlog.bytes, .complete = backlog.complete, .oldest_lsn = backlog.oldest_lsn },
        .archive_through = root.archive.through,
        .recovery_through = if (root.recovery) |known| known.next_lsn else null,
        .history_floor = root.history_floor,
        .next_segment = root.next_segment,
        .maintenance = root.maintenance,
    };
}
pub fn inspectStorage(self: *Self, object: d.Object, limit: u16, policy: Policy) !StorageObservation {
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();
    var selected = try self.storageAccess(arena.allocator(), object, policy, false);
    defer selected.view.deinit();
    return storageState(&selected.view, limit, selected.current);
}
/// Execute one bounded physical unit against the caller's saved exclusive cut.
/// Repeating the same target after uncertainty observes accepted coverage; it
/// does not enqueue another request or choose a new cut. Automatic scheduling
/// can independently satisfy this target. No logical receipt or pin is created.
pub fn flushStorage(self: *Self, target: FlushTarget, policy: Policy) !FlushObservation {
    try target.through.validate();
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();
    var selected = try self.storageAccess(arena.allocator(), target.object, policy, true);
    defer selected.view.deinit();
    if (target.through.partition != selected.view.table.root.partition) return error.InvalidTableBasis;
    selected.view.table.lose_reply = self.lose_table_reply;
    _ = try selected.view.table.flushThroughRows(target.through.next_lsn, (p.Storage.Flush{}).work_rows, selected.current);
    const observed = try storageState(&selected.view, 1, selected.current);
    return .{ .target = target, .observed = observed, .complete = observed.pending.oldest_lsn == null or observed.pending.oldest_lsn.? >= target.through.next_lsn };
}

fn snapshotAccess(self: *Self, allocator: std.mem.Allocator, object: d.Object, owner: d.Operation, policy: Policy, control: bool) !SnapshotAccess {
    try owner.validate();
    if (!std.meta.eql(owner.scope, object.scope) or owner.principal != policy.subject.principal()) return error.CatalogDenied;
    return self.readAccess(allocator, object, policy, control);
}
fn readAccess(self: *Self, allocator: std.mem.Allocator, object: d.Object, policy: Policy, control: bool) !SnapshotAccess {
    try self.requireInitialized();
    try object.validate();
    if (!std.meta.eql(object.scope, self.config().scope) or object.branch != self.config().branch) return error.CatalogDenied;
    const target = try self.entry(object.object) orelse return error.CatalogDenied;
    if (target.seed == null) return error.CatalogDenied;
    var view = try self.open(self.allocator, target, control);
    errdefer view.deinit();
    if (view.table.root.kind != .table) return error.CatalogKindMismatch;
    const current = try self.guard(allocator, policy, try self.authorizationSchema(view.properties.namespace), view.properties.target(object.object), .read);
    try check(current);
    if (self.transaction_read) |context| try self.overlayTransactionRead(&view, context, current, policy);
    return .{ .view = view, .current = current };
}

/// Pin ownership is private to the original principal. Possession of a handle
/// never substitutes for current database/schema/Table SELECT rights.
pub fn pinRows(self: *Self, object: d.Object, owner: d.Operation, expected: d.Position, policy: Policy) !P.SnapshotHandle {
    return self.pinRowsChecked(object, owner, expected, null, .snapshot, policy);
}

/// A delegated acquisition also freezes interpretation. Exact retries can
/// recover a retained old definition after the current Table has evolved.
pub fn pinRowsDefined(self: *Self, interpretation: d.Definition, owner: d.Operation, expected: d.Position, policy: Policy) !P.SnapshotHandle {
    try interpretation.validate();
    return self.pinRowsChecked(interpretation.object, owner, expected, interpretation, .snapshot, policy);
}

/// First acquisition selects the current frontier once. A lost reply or owner
/// restart recovers the retained original frontier, including after ALTER/DROP.
/// The native caller and executor checks remain the service's responsibility.
pub fn captureRowsDefined(self: *Self, interpretation: d.Definition, owner: d.Operation, minimum: d.Position, policy: Policy) !P.SnapshotHandle {
    try interpretation.validate();
    try self.requireUnreservedBranchPin(interpretation.object, owner);
    try minimum.validate();
    if (minimum.next_lsn == 0) return error.InvalidTableBasis;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var access = try self.snapshotAccess(arena.allocator(), interpretation.object, owner, policy, false);
    defer access.view.deinit();
    if (access.view.table.workspace_read) |read| {
        if (!std.meta.eql(owner, read.cut.begin.identity.begin) or
            read.source.source.accepted.partition != minimum.partition or read.source.source.accepted.next_lsn < minimum.next_lsn) return error.InvalidTransactionRead;
        if (!std.meta.eql(interpretation, read.source.source.interpretation)) return error.TableDefinitionChanged;
        try check(access.current);
        return .{ .owner = owner, .content = read.private };
    }
    const state = try access.view.table.pinState(owner, access.current);
    var selected = state.position;
    if (state.handle) |handle| {
        if (state.released) return error.TableSnapshotReleased;
        var retained = try access.view.table.inspectSnapshot(arena.allocator(), handle, access.current);
        defer retained.deinit();
        if (!std.meta.eql(interpretation, retained.root.interpretation)) return error.TableDefinitionChanged;
        selected = .{ .partition = retained.root.partition, .next_lsn = retained.root.next_lsn };
    } else if (!std.meta.eql(interpretation, access.view.table.root.interpretation)) return error.TableDefinitionChanged;
    if (selected.partition != minimum.partition or selected.next_lsn < minimum.next_lsn) return error.TableDataChanged;
    access.view.table.lose_reply = self.lose_table_reply;
    return access.view.table.pin(owner, selected, access.current);
}

/// Copy one authorized retained cut into the query's independent operation.
/// Validate an existing copy before consulting its source, which may now be
/// released. No current schema/frontier can replace the accepted source.
pub fn copyRowsDefined(self: *Self, interpretation: d.Definition, owner: d.Operation, expected: d.Position, source: P.SnapshotHandle, policy: Policy) !P.SnapshotHandle {
    try interpretation.validate();
    try expected.validate();
    try self.requireUnreservedBranchPin(interpretation.object, owner);
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    var access = try self.snapshotAccess(scratch.allocator(), interpretation.object, owner, policy, false);
    defer access.view.deinit();
    if (access.view.table.workspace_read != null) return error.InvalidTransactionRead;
    const state = try access.view.table.pinState(owner, access.current);
    if (state.released) return error.TableSnapshotReleased;
    var frozen = try access.view.table.inspectSnapshot(scratch.allocator(), state.handle orelse source, access.current);
    defer frozen.deinit();
    if (state.handle != null and !std.meta.eql(frozen.copied_from, source)) return error.DataIdentityConflict;
    if (!std.meta.eql(frozen.root.interpretation, interpretation)) return error.TableDefinitionChanged;
    if (frozen.root.partition != expected.partition or frozen.root.next_lsn != expected.next_lsn) return error.TableDataChanged;
    access.view.table.lose_reply = self.lose_table_reply;
    return access.view.table.copySnapshot(owner, source, access.current);
}

pub fn retainHistory(self: *Self, object: d.Object, owner: d.Operation, expected: d.Position, interpretation: ?d.Definition, policy: Policy) !P.SnapshotHandle {
    if (interpretation) |required| {
        try required.validate();
        if (!std.meta.eql(required.object, object)) return error.DataIdentityConflict;
    }
    return self.pinRowsChecked(object, owner, expected, interpretation, .history, policy);
}

fn pinRowsChecked(self: *Self, object: d.Object, owner: d.Operation, expected: d.Position, interpretation: ?d.Definition, retention: P.Retention, policy: Policy) !P.SnapshotHandle {
    try self.requireUnreservedBranchPin(object, owner);
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var access = try self.snapshotAccess(arena.allocator(), object, owner, policy, false);
    defer access.view.deinit();
    if (access.view.table.workspace_read) |read| {
        if (retention != .snapshot or !std.meta.eql(owner, read.cut.begin.identity.begin) or
            !std.meta.eql(expected, read.source.source.accepted)) return error.InvalidTransactionRead;
        if (interpretation) |required| if (!std.meta.eql(required, read.source.source.interpretation)) return error.TableDefinitionChanged;
        try check(access.current);
        return .{ .owner = owner, .content = read.private };
    }
    if (interpretation) |required| {
        const state = try access.view.table.pinState(owner, access.current);
        if (state.handle) |handle| {
            if (state.released) return error.TableSnapshotReleased;
            var retained = try access.view.table.inspectSnapshot(arena.allocator(), handle, access.current);
            defer retained.deinit();
            if (!std.meta.eql(required, retained.root.interpretation)) return error.TableDefinitionChanged;
        } else if (!std.meta.eql(required, access.view.table.root.interpretation)) return error.TableDefinitionChanged;
    }
    return switch (retention) {
        .snapshot => access.view.table.pin(owner, expected, access.current),
        .history => access.view.table.retainHistory(owner, expected, access.current),
    };
}

pub fn history(self: *Self, object: d.Object, lease: P.SnapshotHandle, from: d.Position, through: d.Position, frames: u8, policy: Policy) !P.HistoryPage {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var access = try self.snapshotAccess(arena.allocator(), object, lease.owner, policy, false);
    defer access.view.deinit();
    return access.view.table.retainedHistory(lease, from, through, frames, access.current);
}

pub fn historyDefinition(self: *Self, allocator: std.mem.Allocator, object: d.Object, lease: P.SnapshotHandle, point: ?P.HistoryPoint, policy: Policy) !P.HistoryDefinition {
    if (point) |required| if (!std.meta.eql(lease, required.lease)) return error.DataIdentityConflict;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var access = try self.snapshotAccess(arena.allocator(), object, lease.owner, policy, false);
    defer access.view.deinit();
    return if (point) |required| access.view.table.historyAt(allocator, required, access.current) else access.view.table.historyStart(allocator, lease, access.current);
}

/// Resolve the selected history point without reopening/recovering the same
/// Table for authority metadata. The dispatcher checks original grants first.
pub fn historyRead(self: *Self, allocator: std.mem.Allocator, object: d.Object, lease: P.SnapshotHandle, point: ?P.HistoryPoint, policy: Policy) !HistoryRead {
    if (point) |required| if (!std.meta.eql(lease, required.lease)) return error.DataIdentityConflict;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var access = try self.snapshotAccess(arena.allocator(), object, lease.owner, policy, false);
    defer access.view.deinit();
    var definition = if (point) |required| try access.view.table.historyAt(allocator, required, access.current) else try access.view.table.historyStart(allocator, lease, access.current);
    errdefer definition.deinit();
    return .{ .definition = definition, .authority = try self.sourceAuthority(&access) };
}

pub fn scanHistory(self: *Self, allocator: std.mem.Allocator, object: d.Object, point: P.HistoryPoint, after: ?P.SnapshotCursor, limits: P.ReadLimits, policy: Policy) !P.HistoryRows {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var access = try self.snapshotAccess(arena.allocator(), object, point.lease.owner, policy, false);
    defer access.view.deinit();
    return access.view.table.scanHistory(allocator, point, after, limits, access.current);
}

pub fn pinState(self: *Self, object: d.Object, owner: d.Operation, policy: Policy) !P.PinState {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var access = try self.snapshotAccess(arena.allocator(), object, owner, policy, true);
    defer access.view.deinit();
    if (access.view.table.workspace_read) |read| {
        if (!std.meta.eql(owner, read.cut.begin.identity.begin)) return error.InvalidTransactionRead;
        return .{ .interpretation = read.source.source.interpretation, .position = read.source.source.accepted, .retired = false, .handle = .{ .owner = owner, .content = read.private }, .released = false };
    }
    return access.view.table.pinState(owner, access.current);
}

pub fn snapshotDefinition(self: *Self, allocator: std.mem.Allocator, object: d.Object, handle: P.SnapshotHandle, policy: Policy) !P.SnapshotDefinition {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var access = try self.snapshotAccess(arena.allocator(), object, handle.owner, policy, false);
    defer access.view.deinit();
    return access.view.table.inspectSnapshot(allocator, handle, access.current);
}

/// Metadata-only coverage of an existing private pin. Current inspection
/// rights suffice; this never creates a pin or reads the pinned row payloads.
pub fn projectionDefinitions(self: *Self, object: d.Object, handle: P.SnapshotHandle, after: ?P.ProjectionEvidence.Cursor, policy: Policy) !P.ProjectionEvidence {
    try handle.owner.validate();
    if (!std.meta.eql(handle.owner.scope, object.scope) or handle.owner.principal != policy.subject.principal()) return error.CatalogDenied;
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    var access = try self.storageAccess(scratch.allocator(), object, policy, false);
    defer access.view.deinit();
    return access.view.table.inspectProjection(scratch.allocator(), handle, after, access.current);
}

/// Per-row placement discloses original row identities and requires SELECT.
pub fn projectionLocations(self: *Self, object: d.Object, handle: P.SnapshotHandle, after: ?P.SnapshotCursor, policy: Policy) !P.ProjectionLocations {
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    var access = try self.snapshotAccess(scratch.allocator(), object, handle.owner, policy, false);
    defer access.view.deinit();
    return access.view.table.inspectProjectionLocations(scratch.allocator(), handle, after, access.current);
}

pub fn prepareSchemaProjection(self: *Self, allocator: std.mem.Allocator, source: c.storage.TableDeclaration.Stored, target: ?c.storage.TableDeclaration.Stored, policy: Policy) !P.AcceptedDefinition {
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    var access = try self.storageAccess(scratch.allocator(), source.interpretation.object, policy, false);
    defer access.view.deinit();
    return access.view.table.prepareProjection(allocator, source, target, access.current);
}

pub fn scanSchemaProjection(self: *Self, allocator: std.mem.Allocator, snapshot: c.DirectTableProtocol.Snapshot, target: c.storage.TableDeclaration.Stored, after: ?P.SnapshotCursor, limits: P.ReadLimits, policy: Policy) !P.ProjectedPage {
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    var access = try self.snapshotAccess(scratch.allocator(), snapshot.object, snapshot.handle.owner, policy, false);
    defer access.view.deinit();
    return access.view.table.scanSnapshotProjected(allocator, snapshot.handle, target, after, limits, access.current);
}

pub fn snapshotRead(self: *Self, allocator: std.mem.Allocator, object: d.Object, handle: P.SnapshotHandle, policy: Policy) !SnapshotRead {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var access = try self.snapshotAccess(arena.allocator(), object, handle.owner, policy, false);
    defer access.view.deinit();
    var definition = try access.view.table.inspectSnapshot(allocator, handle, access.current);
    errdefer definition.deinit();
    return .{ .definition = definition, .authority = try self.sourceAuthority(&access) };
}

fn sourceAuthority(self: *Self, access: *const SnapshotAccess) !c.DirectReadAuthority {
    const namespace = try self.authorizationSchema(access.view.properties.namespace);
    const result: c.DirectReadAuthority = .{ .database = self.config().authority.database, .schema = namespace.authorization, .table = access.view.properties.authorization };
    try result.validate();
    try check(access.current);
    return result;
}

/// Resolve exactly the native objects whose current rights guard this source.
/// This does not grant access or acquire a pin. A computation uses these same
/// references in its own native publication guard after reading direct rows.
pub fn readAuthority(self: *Self, object: d.Object, owner: d.Operation, policy: Policy, control: bool) !c.DirectReadAuthority {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var access = try self.snapshotAccess(arena.allocator(), object, owner, policy, control);
    defer access.view.deinit();
    return self.sourceAuthority(&access);
}

/// Current rights for retained evidence are independent of live definition and
/// pin state. This reads the stable object, including after DROP/name reuse; it
/// creates no acquisition and returns no rows or replacement definition.
pub fn currentReadAuthority(self: *Self, object: d.Object, policy: Policy) !c.DirectReadAuthority {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var access = try self.readAccess(arena.allocator(), object, policy, false);
    defer access.view.deinit();
    return self.sourceAuthority(&access);
}

pub fn readRow(self: *Self, allocator: std.mem.Allocator, object: d.Object, handle: P.SnapshotHandle, key: []const u8, policy: Policy) !?P.OwnedRow {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var access = try self.snapshotAccess(arena.allocator(), object, handle.owner, policy, false);
    defer access.view.deinit();
    return access.view.table.readSnapshot(allocator, handle, key, access.current);
}

pub fn scanRows(self: *Self, allocator: std.mem.Allocator, object: d.Object, handle: P.SnapshotHandle, after: ?P.SnapshotCursor, limits: P.ReadLimits, policy: Policy) !P.SnapshotPage {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var access = try self.snapshotAccess(arena.allocator(), object, handle.owner, policy, false);
    defer access.view.deinit();
    return access.view.table.scanSnapshot(allocator, handle, after, limits, access.current);
}

pub fn scanColumns(self: *Self, allocator: std.mem.Allocator, object: d.Object, handle: P.SnapshotHandle, columns: []const u8, after: ?P.SnapshotCursor, limits: P.ReadLimits, policy: Policy) !P.SnapshotPage {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var access = try self.snapshotAccess(arena.allocator(), object, handle.owner, policy, false);
    defer access.view.deinit();
    return access.view.table.scanSnapshotColumns(allocator, handle, columns, after, limits, access.current);
}

pub fn scanFiltered(self: *Self, allocator: std.mem.Allocator, object: d.Object, handle: P.SnapshotHandle, plan: c.fuze.LogicalQuery.Plan, after: ?P.SnapshotCursor, limits: P.ReadLimits, policy: Policy) !P.FilteredPage {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var access = try self.snapshotAccess(arena.allocator(), object, handle.owner, policy, false);
    defer access.view.deinit();
    return access.view.table.scanSnapshotFiltered(allocator, handle, plan, after, limits, access.current);
}

pub fn releaseRows(self: *Self, object: d.Object, handle: P.SnapshotHandle, policy: Policy) !void {
    try self.requireUnreservedBranchPin(object, handle.owner);
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var access = try self.snapshotAccess(arena.allocator(), object, handle.owner, policy, true);
    defer access.view.deinit();
    if (access.view.table.workspace_read) |read| {
        if (!std.meta.eql(handle.owner, read.cut.begin.identity.begin) or !std.meta.eql(handle.content, read.private)) return error.InvalidTransactionRead;
        return check(access.current);
    }
    return access.view.table.releaseSnapshot(handle, access.current);
}

pub fn rangeRows(self: *Self, allocator: std.mem.Allocator, object: d.Object, handle: P.SnapshotHandle, interval: P.KeyRange, after: ?P.KeyRange.Cursor, limits: P.ReadLimits, policy: Policy) !P.KeyRangePage {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var access = try self.snapshotAccess(arena.allocator(), object, handle.owner, policy, false);
    defer access.view.deinit();
    return access.view.table.rangeSnapshot(allocator, handle, interval, after, limits, access.current);
}

fn terminal(self: *Self, previous: r.Operation, phase: r.Phase, reason: r.Reason, current: P.Guard) !void {
    if (try self.closeDependencies(previous, phase, reason, current)) return;
    var index_batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &index_batch);
    defer self.store.index.end();
    var next = self.store.root;
    const object_key = try r.idKey(previous.binding.target.object);
    if (try self.store.tree().get(next.pending, object_key)) |value| {
        const owner = try r.fromValue(d.Operation, self.allocator, value);
        if (std.meta.eql(owner, previous.binding.identity)) next.pending = try self.store.tree().remove(next.pending, object_key);
    }
    var operation = previous;
    operation.phase = phase;
    operation.reason = reason;
    operation.dependency_change = null;
    try self.record(next, operation, current);
}

pub fn cancel(self: *Self, binding: d.Binding, policy: Policy) !Observation {
    const observed = try self.status(binding, policy);
    if (observed == .finalizing) return self.settle(binding, policy);
    if (observed != .admitted) return observed;
    var request = (try self.loadRequest(binding)).?;
    defer request.deinit();
    const target = try self.entry(binding.target.object) orelse return error.InvalidDirectCatalogOperation;
    var view: ?View = null;
    defer if (view) |*value| value.deinit();
    if (target.seed != null) view = try self.open(self.allocator, target, true);
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const current = try self.requestGuard(arena.allocator(), policy, request.value, if (view) |*value| value else null, false);
    const close = observed.admitted.closing orelse r.Closure{ .phase = .cancelled, .reason = .none };
    try self.terminal(observed.admitted, close.phase, close.reason, current);
    return self.status(binding, policy);
}

pub fn settle(self: *Self, binding: d.Binding, policy: Policy) !Observation {
    const observed = try self.status(binding, policy);
    if (observed != .committed and observed != .finalizing) return observed;
    const operation = (try self.store.operation(binding)).?;
    if (operation.phase == .settled) return observed;
    var request = (try self.loadRequest(binding)).?;
    defer request.deinit();
    const target = try self.entry(binding.target.object) orelse return error.InvalidDirectCatalogOperation;
    var view = try self.open(self.allocator, target, true);
    defer view.deinit();
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const current = try self.requestGuard(arena.allocator(), policy, request.value, &view, false);
    try self.terminal(operation, .settled, .none, current);
    return self.status(binding, policy);
}

fn branchGuard(self: *Self, allocator: std.mem.Allocator, intent: c.DirectBranch.Intent, policy: Policy, create: bool) !P.Guard {
    try intent.validate();
    if (!intent.connection.matches(self.config()) or intent.connection.principal != policy.subject.principal()) return error.CatalogDenied;
    var access = try self.readAccess(allocator, intent.source.interpretation.object, policy, false);
    defer access.view.deinit();
    if (access.view.table.root.declared().kind != .table) return error.CatalogKindMismatch;
    if (access.view.properties.namespace != intent.namespace) return error.BranchIdentityConflict;
    const namespace = try self.authorizationSchema(intent.namespace);
    var requested = try self.requirements(policy, namespace, access.view.properties.target(intent.source.interpretation.object.object), .read);
    if (create) requested = try requested.merge(try self.requirements(policy, try self.schema(intent.namespace), null, .create_table));
    return policy.make_guard(policy.context, allocator, requested, null);
}

fn prepareBranchAdmission(self: *Self, intent: c.DirectBranch.Intent, policy: Policy) !void {
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    try check(try self.branchGuard(scratch.allocator(), intent, policy, true));
    if (try self.store.tree().get(self.store.root.branch_names, try r.nameKey(intent.namespace, intent.name)) != null) return error.BranchNameConflict;
    if (intent.parent != null) _ = try self.branchParent(scratch.allocator(), intent, policy);
    var access = try self.snapshotAccess(scratch.allocator(), intent.source.interpretation.object, intent.identity(), policy, false);
    defer access.view.deinit();
    const root = access.view.table.root;
    if (intent.parent == null and (root.retired or root.transaction != null or !std.meta.eql(root.interpretation, intent.source.interpretation) or
        root.partition != intent.source.accepted.partition or root.next_lsn != intent.source.accepted.next_lsn)) return error.BranchSourceChanged;
    // An unrelated pin using this identity cannot be adopted as branch work.
    if ((try access.view.table.pinState(intent.identity(), access.current)).handle != null) return error.DataIdentityConflict;
}

/// First acquisition requires the exact live parent. Once the child has its own
/// accepted copy, recovery uses that pin without reopening a retired ancestor.
fn branchParent(self: *Self, scratch: std.mem.Allocator, intent: c.DirectBranch.Intent, policy: Policy) !s.BranchSnapshot.Entry {
    var parent = try self.openBranch(scratch, intent.parent orelse return error.InvalidBranchCreation, policy);
    defer parent.deinit();
    if (!std.meta.eql(parent.entry.source, intent.source)) return error.BranchSourceChanged;
    if (parent.mode == .schema_only and intent.mode == .full_data) return error.InvalidBranchCreation;
    return parent.entry;
}

fn requireUnreservedBranchPin(self: *Self, object: d.Object, owner: d.Operation) !void {
    try self.requireInitialized();
    try owner.validate();
    if (!std.meta.eql(owner.scope, self.config().scope)) return error.DataIdentityConflict;
    try self.store.requireNoHistoryTransfer(owner);
    if (try c.OperationBinding.lookupHistory(self.allocator, self.store.objects, owner) != null) return error.HistoricalRetentionOwned;
    const value = try self.store.tree().get(self.store.root.branch_owners, try r.operationKey(owner)) orelse return;
    const progress = try self.store.branchByDigest(value);
    // Ordinary multi-source readers can use one owner on several Tables.
    // Only this branch's original source pin belongs to its retention owner.
    if (std.meta.eql(object, progress.receipt.binding.intent.branch.source.interpretation.object)) return error.BranchRetentionOwned;
}

fn branchProgress(self: *Self, key: c.DirectClientToken.Key, policy: Policy) !?c.DirectClientToken.Progress {
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return null;
    if (progress.receipt.binding.intent != .branch) return error.BranchOperationRequired;
    return progress;
}
fn branchStatus(self: *Self, progress: c.DirectClientToken.Progress) !c.DirectBranch.Status {
    return .{ .receipt = progress.receipt, .revision = progress.revision, .state = try c.DirectBranch.State.load(self.allocator, self.store.objects, progress) };
}

/// Host excludes database publication for creation/advance/cancel, as for
/// transaction cut acquisition. Admission reserves only the name and identity.
pub fn createBranch(self: *Self, request: @FieldType(c.DirectBranch.Request, "create"), policy: Policy) !c.DirectBranch.Status {
    const binding: c.DirectClientToken.Binding = .{ .key = request.key, .fingerprint = try request.intent.digest(), .intent = .{ .branch = request.intent }, .budget = request.budget };
    _ = try self.clientToken(.{ .bind = binding }, policy);
    return self.advanceBranch(request.key, false, policy);
}

fn publishBranchState(self: *Self, progress: *c.DirectClientToken.Progress, state: c.DirectBranch.State, current: P.Guard) !void {
    var next = self.store.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    var updated = progress.*;
    updated.revision = .{ .partition = self.config().partition, .next_lsn = next.next_lsn };
    updated.pending = state.pending();
    updated.cancel = state.cancelled();
    updated.record = try state.stage(self.store.objects, updated);
    var batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &batch);
    defer self.store.index.end();
    try self.store.clientIndices(&next, updated);
    try self.store.publish(next, .{ .client_token = updated }, current);
    progress.* = updated;
}

pub fn advanceBranch(self: *Self, key: c.DirectClientToken.Key, cancel_requested: bool, policy: Policy) !c.DirectBranch.Status {
    var progress = try self.branchProgress(key, policy) orelse return error.ClientOperationMissing;
    var state = (try self.branchStatus(progress)).state;
    if (state.phase == .published or state.phase == .cancelled or state.phase == .retired) return self.branchStatus(progress);
    const intent = progress.receipt.binding.intent.branch;
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    const current = try self.branchGuard(scratch.allocator(), intent, policy, !cancel_requested and state.phase == .admitted);
    try check(current);
    if (cancel_requested and state.phase == .admitted) {
        state.phase = .abandoning;
        try self.publishBranchState(&progress, state, current);
    }
    var access = try self.snapshotAccess(scratch.allocator(), intent.source.interpretation.object, intent.identity(), policy, false);
    defer access.view.deinit();
    const pin_state = try access.view.table.pinState(intent.identity(), access.current);
    access.view.table.lose_reply = self.lose_table_reply;
    if (state.phase == .abandoning or state.phase == .retiring) {
        if (pin_state.handle) |pin| if (!pin_state.released) try access.view.table.releaseSnapshot(pin, current);
        state.phase = if (state.phase == .abandoning) .cancelled else .retired;
        try self.publishBranchState(&progress, state, current);
        try check(current);
        return self.branchStatus(progress);
    }
    var epoch: ?P.Guard.Fence = null;
    var fenced: CutFence = .{ .underlying = current, .epoch = &epoch };
    const pin = if (pin_state.handle) |pin| blk: {
        if (pin_state.released) return error.TableSnapshotReleased;
        break :blk pin;
    } else if (intent.parent != null) blk: {
        const parent = try self.branchParent(scratch.allocator(), intent, policy);
        break :blk try access.view.table.copySnapshot(intent.identity(), parent.pin, fenced.guard());
    } else try access.view.table.pin(intent.identity(), intent.source.accepted, fenced.guard());
    var frozen = try access.view.table.inspectSnapshot(self.allocator, pin, fenced.guard());
    defer frozen.deinit();
    const source: d.SourceCut = .{ .interpretation = frozen.root.interpretation, .manifest = null, .checkpoint_lsn = 0, .accepted = frozen.position() };
    if (frozen.root.retired or !std.meta.eql(source, intent.source)) return error.BranchSourceChanged;
    var directory = try s.BranchSnapshot.init(self.allocator, self.data_objects, state.branch, intent.identity(), 1, self.options.resident_pages, self.options.index_work_bytes);
    defer directory.deinit();
    try directory.put(.{ .source = source, .pin = pin });
    const reference = try directory.stageManifest(.{
        .definition = p.Growth.current_definition,
        .identity = state.branch,
        .version = 1,
        // A direct Table projection is genesis; only an accepted parent head
        // supplies fork ancestry. Neither claims a complete catalog cut.
        .kind = if (intent.parent != null) .fork else .genesis,
        .mode = intent.mode,
        .catalog = progress.receipt.position,
        .objects = try directory.seal(),
        .retention_owner = intent.identity(),
        .parent = if (intent.parent) |parent| parent.reference else null,
        .merge_parent = null,
        .restored_from = null,
    });
    state.phase = .published;
    state.head = .{ .reference = reference, .generation = 1 };
    try self.publishBranchState(&progress, state, fenced.guard());
    try check(fenced.guard());
    return self.branchStatus(progress);
}

pub fn inspectBranch(self: *Self, key: c.DirectClientToken.Key, policy: Policy) !?c.DirectBranch.Status {
    return try self.branchStatus(try self.branchProgress(key, policy) orelse return null);
}
/// Persist unavailability before releasing retention. The original creation
/// remains successful, including when the retirement reply is lost.
pub fn retireBranch(self: *Self, request: @FieldType(c.DirectBranch.Request, "retire"), policy: Policy) !c.DirectBranch.Status {
    var progress = try self.branchProgress(request.key, policy) orelse return error.ClientOperationMissing;
    var state = (try self.branchStatus(progress)).state;
    try (state.head orelse return error.BranchNotPublished).requireSame(request.expected);
    if (state.phase != .published) return self.advanceBranch(request.key, false, policy);
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    const current = try self.branchGuard(scratch.allocator(), progress.receipt.binding.intent.branch, policy, false);
    try check(current);
    state.phase = .retiring;
    try self.publishBranchState(&progress, state, current);
    try check(current);
    return self.branchStatus(progress);
}

/// A bounded current-catalog traversal. A changed catalog rejects continuation;
/// callers must not append a newly started traversal to an earlier prefix.
pub fn listBranches(self: *Self, request: @FieldType(c.DirectBranch.Request, "list"), policy: Policy) !c.DirectBranch.Listing {
    try self.requireInitialized();
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    const current = try self.guard(scratch.allocator(), policy, try self.authorizationSchema(request.namespace), null, .schema);
    try check(current);
    const position: d.Position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn };
    if (request.after) |cursor| {
        try cursor.validate(request.namespace);
        if (!std.meta.eql(cursor.catalog, position)) return error.CatalogObservationChanged;
    }
    const page = try self.store.tree().scan(self.store.root.branches, if (request.after) |cursor| try r.idKey(cursor.after) else null);
    var result: c.DirectBranch.Listing = .{ .catalog = position, .namespace = request.namespace };
    var guards: [pages.page_entries]?P.Guard = @splat(null);
    var count: usize = 0;
    var last: u64 = 0;
    for (page.entries) |slot| {
        const item = slot orelse break;
        if (item.key.len != 8) return error.InvalidBranchState;
        last = std.mem.readInt(u64, item.key.data[0..8], .big);
        const progress = try self.store.branchByDigest(item.value);
        if (progress.id() != last) return error.InvalidBranchState;
        const intent = progress.receipt.binding.intent.branch;
        if (intent.connection.principal != policy.subject.principal() or intent.namespace != request.namespace) continue;
        const state = (try self.branchStatus(progress)).state;
        if (state.phase != .published) continue;
        const entry_guard = self.branchGuard(scratch.allocator(), intent, policy, false) catch |err| switch (err) {
            error.CatalogDenied, error.AccessDenied, error.Forbidden => continue,
            else => return err,
        };
        check(entry_guard) catch |err| switch (err) {
            error.CatalogDenied, error.AccessDenied, error.Forbidden => continue,
            else => return err,
        };
        guards[count] = entry_guard;
        result.entries[count] = .{ .name = intent.name, .head = state.head.?, .source = intent.source, .mode = intent.mode };
        count += 1;
    }
    if (page.next != null) result.next = .{ .catalog = position, .namespace = request.namespace, .after = last };
    try check(current);
    for (guards) |slot| if (slot) |entry_guard| try check(entry_guard);
    return result;
}
pub fn lookupBranch(self: *Self, namespace: u64, name: a.Name, policy: Policy) !?c.DirectBranch.Status {
    try self.requireInitialized();
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    const current = try self.guard(scratch.allocator(), policy, try self.authorizationSchema(namespace), null, .schema);
    try check(current);
    const value = try self.store.tree().get(self.store.root.branch_names, try r.nameKey(namespace, name)) orelse {
        try check(current);
        return null;
    };
    const progress = try self.store.branchByDigest(value);
    const intent = progress.receipt.binding.intent.branch;
    if (intent.namespace != namespace or !std.meta.eql(intent.name, name)) return error.InvalidBranchState;
    const checked = try self.branchProgress(progress.receipt.binding.key, policy) orelse return error.InvalidBranchState;
    const observed = try self.branchStatus(checked);
    try check(current);
    return if (observed.state.phase == .published) observed else null;
}

pub const BranchRead = struct {
    access: SnapshotAccess,
    entry: s.BranchSnapshot.Entry,
    mode: p.Branch.Mode,
    pub fn deinit(self: *BranchRead) void {
        self.access.view.deinit();
    }
};
/// The head is exact and current rights apply to the original source object.
/// No branch grant, execution binding or newer source is inferred from a name.
pub fn openBranch(self: *Self, scratch: std.mem.Allocator, head: p.Branch.Head, policy: Policy) !BranchRead {
    try self.requireInitialized();
    try head.validate();
    try head.reference.identity.requireScope(self.config().scope);
    const progress = try self.store.branchById(head.reference.identity.branch) orelse return error.BranchNotFound;
    const intent = progress.receipt.binding.intent.branch;
    const checked = try self.branchProgress(progress.receipt.binding.key, policy) orelse return error.InvalidBranchState;
    const observed = try self.branchStatus(checked);
    try (observed.state.head orelse return error.BranchNotPublished).requireSame(head);
    if (observed.state.phase != .published) return error.BranchRetired;
    const manifest = try s.BranchSnapshot.loadManifest(self.data_objects, head.reference);
    try intent.validateManifest(manifest, progress.receipt.position);
    var directory = try s.BranchSnapshot.init(self.allocator, self.data_objects, observed.state.branch, intent.identity(), 1, self.options.resident_pages, self.options.index_work_bytes);
    defer directory.deinit();
    try directory.restore(manifest.objects);
    const entry_value = try directory.get(intent.source.interpretation.object.object) orelse return error.IncompleteBranchDirectory;
    if (directory.root.count != 1 or !std.meta.eql(entry_value.source, intent.source)) return error.InvalidBranchState;
    try directory.verifyEntry(self.allocator, entry_value);
    var access = try self.snapshotAccess(scratch, intent.source.interpretation.object, intent.identity(), policy, false);
    errdefer access.view.deinit();
    var pinned = try access.view.table.inspectSnapshot(self.allocator, entry_value.pin, access.current);
    defer pinned.deinit();
    return .{ .access = access, .entry = entry_value, .mode = intent.mode };
}
fn historyDirectory(self: *Self, owner: d.Operation, kind: c.DirectHistoryDirectory.Kind, reference: ?c.DirectHistoryDirectory.Reference) !c.DirectHistoryDirectory {
    var directory = try c.DirectHistoryDirectory.init(self.allocator, self.data_objects, owner, self.config().branch, kind, if (reference) |value| @max(try value.total(), 1) else self.options.history_selection_limit, self.options.resident_pages, self.options.index_work_bytes);
    errdefer directory.deinit();
    if (reference) |value| try directory.restore(value);
    return directory;
}

pub fn selectHistory(self: *Self, request: @FieldType(c.DirectHistory.Request, "select"), policy: Policy) !c.DirectHistory.Selection {
    try self.requireInitialized();
    const selected = request.selection;
    if (!std.meta.eql(selected.owner.scope, self.config().scope) or selected.owner.principal != policy.subject.principal() or selected.branch != self.config().branch or self.transaction_read != null) return error.CatalogDenied;
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    var directory = try self.historyDirectory(selected.owner, .selection, selected.directory);
    defer directory.deinit();
    directory.object_limit = self.options.history_selection_limit;
    var required = try self.requirements(policy, try self.schema(request.namespace), null, .schema);
    if (try self.resolve(scratch.allocator(), request.namespace, request.name, policy)) |found| {
        var view = found;
        defer view.deinit();
        required = try required.merge(try self.selectHistoryTable(&directory, &view, null, policy));
    } else {
        var definition = try self.resolveDefinition(scratch.allocator(), request.namespace, request.name, policy) orelse return error.CatalogNameNotFound;
        defer definition.deinit();
        const value = definition.value;
        const stored = try value.stored(scratch.allocator());
        required = try required.merge(try self.requirements(policy, try self.schema(request.namespace), stored.properties.target(value.object.object), .read));
        try check(try policy.make_guard(policy.context, scratch.allocator(), required, null));
        try directory.putDescriptor(.{ .namespace = try self.schema(request.namespace), .declaration = stored, .catalog = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn } });
        for (value.sources) |source| {
            const target = try self.entry(source.declaration.interpretation.object.object) orelse return error.HistoricalSourceChanged;
            if (target.seed == null) return error.HistoricalSourceChanged;
            var view = try self.open(scratch.allocator(), target, false);
            defer view.deinit();
            if (!std.meta.eql(view.properties, source.properties)) return error.HistoricalSourceChanged;
            required = try required.merge(try self.selectHistoryTable(&directory, &view, source.declaration, policy));
        }
    }
    const current = try policy.make_guard(policy.context, scratch.allocator(), required, null);
    try check(current);
    const reference = try directory.seal();
    try check(current);
    return .{ .owner = selected.owner, .branch = selected.branch, .directory = reference };
}
fn selectHistoryTable(self: *Self, directory: *c.DirectHistoryDirectory, view: *View, expected: ?s.TableDeclaration.Stored, policy: Policy) !p.Authorization.Guard {
    const namespace = try self.schema(view.properties.namespace);
    const required = try self.requirements(policy, namespace, view.properties.target(view.table.root.interpretation.object.object), .read);
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    try check(try policy.make_guard(policy.context, scratch.allocator(), required, null));
    if (view.table.root.kind != .table or view.table.root.retired or view.table.root.next_lsn == 0 or view.table.root.transaction != null) return error.HistoricalSourceChanged;
    if (expected) |declaration| {
        if (!std.meta.eql(view.table.root.declared(), declaration)) return error.HistoricalSourceChanged;
        if (try directory.get(declaration.interpretation.object.object)) |known| {
            if (!std.meta.eql(known.declaration, declaration)) return error.HistoricalSourceChanged;
            return required; // An earlier explicit source cut remains frozen.
        }
    }
    try directory.put(.{ .namespace = namespace, .properties = view.properties, .declaration = view.table.root.declared(), .source = .{ .interpretation = view.table.root.interpretation, .manifest = null, .checkpoint_lsn = 0, .accepted = .{ .partition = view.table.root.partition, .next_lsn = view.table.root.next_lsn } }, .catalog = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn }, .pin = null });
    return required;
}

fn prepareHistoryAdmission(self: *Self, intent: c.DirectHistory.Intent, policy: Policy) !void {
    if (!intent.connection.matches(self.config()) or intent.connection.principal != policy.subject.principal() or self.transaction_read != null) return error.CatalogDenied;
    if (try intent.selection.total() > self.options.history_selection_limit) return error.HistoricalObjectLimit;
    if (intent.common) |common| {
        const progress = (try self.clientProgress(.{ .inspect = common.key }, policy)).state orelse return error.ClientOperationMissing;
        if (!progress.pending or progress.cancel or progress.receipt.binding.intent != .transaction) return error.TransactionCutNotAcquired;
        const acquired = try c.DirectTransaction.Acquired.load(self.allocator, self.data_objects, progress);
        if (!std.meta.eql(acquired.commonCut(), common.cut) or !std.meta.eql(acquired.catalog, @as(?c.DirectHistoryDirectory.Reference, intent.selection))) return error.HistoricalIdentityConflict;
        try self.store.requireNoHistoryTransfer(common.cut.transaction);
    }
    var directory = try self.historySelection(intent);
    defer directory.deinit();
}

fn historySelection(self: *Self, intent: c.DirectHistory.Intent) !c.DirectHistoryDirectory {
    return self.historyDirectory(intent.selectionOwner(), intent.selectionKind(), intent.selection);
}

/// A closing source transaction may already have published its decision while
/// retaining prepared Table barriers. The transfer may apply only that recorded
/// decision before copying its original pin; it cannot decide or resolve another
/// transaction. Otherwise cleanup and transfer would wait on each other.
fn historyAccess(self: *Self, allocator: std.mem.Allocator, intent: c.DirectHistory.Intent, object: d.Object, policy: Policy, control: bool) !SnapshotAccess {
    const common = intent.common orelse return self.snapshotAccess(allocator, object, intent.identity(), policy, control);
    try self.requireInitialized();
    if (!std.meta.eql(object.scope, intent.connection.scope) or object.branch != intent.connection.branch or intent.connection.principal != policy.subject.principal()) return error.CatalogDenied;
    const target = try self.entry(object.object) orelse return error.CatalogDenied;
    var view = try self.openTransaction(allocator, target, control, true);
    errdefer view.deinit();
    if (view.table.root.kind != .table) return error.CatalogKindMismatch;
    const current = try self.guard(allocator, policy, try self.authorizationSchema(view.properties.namespace), view.properties.target(object.object), .read);
    try check(current);
    if (view.table.root.transaction) |reference| {
        const prepared = try s.TableTransaction.load(allocator, self.data_objects, reference);
        if (!std.meta.eql(prepared.binding.begin.identity.begin, common.cut.transaction)) return error.TransactionPrepared;
        view.table.lose_reply = self.lose_table_reply;
        _ = try view.table.resolveTransaction(current) orelse return error.TransactionPrepared;
    }
    return .{ .view = view, .current = current };
}

fn historyProgress(self: *Self, key: c.DirectClientToken.Key, policy: Policy) !?c.DirectClientToken.Progress {
    const progress = (try self.clientProgress(.{ .inspect = key }, policy)).state orelse return null;
    if (progress.receipt.binding.intent != .history) return error.HistoricalOperationRequired;
    return progress;
}
fn historyStatus(self: *Self, progress: c.DirectClientToken.Progress) !c.DirectHistory.Status {
    return .{ .receipt = progress.receipt, .revision = progress.revision, .state = try c.DirectHistory.State.load(self.allocator, self.store.objects, progress) };
}
pub fn inspectHistory(self: *Self, key: c.DirectClientToken.Key, policy: Policy) !?c.DirectHistory.Status {
    return try self.historyStatus(try self.historyProgress(key, policy) orelse return null);
}
pub fn acquireHistory(self: *Self, request: @FieldType(c.DirectHistory.Request, "acquire"), policy: Policy) !c.DirectHistory.Status {
    _ = try self.clientToken(.{ .bind = .{ .key = request.key, .fingerprint = try request.intent.digest(), .intent = .{ .history = request.intent }, .budget = request.budget } }, policy);
    return self.advanceHistory(request.key, .advance, policy);
}
fn publishHistoryState(self: *Self, progress: *c.DirectClientToken.Progress, state: c.DirectHistory.State, current: P.Guard) !void {
    var next = self.store.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    var updated = progress.*;
    updated.revision = .{ .partition = self.config().partition, .next_lsn = next.next_lsn };
    updated.pending = state.pending();
    updated.cancel = state.cancelled();
    updated.record = try state.stage(self.store.objects, updated);
    var batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &batch);
    defer self.store.index.end();
    try self.store.clientIndices(&next, updated);
    try self.store.publish(next, .{ .client_token = updated }, current);
    progress.* = updated;
}
fn historyNext(directory: *c.DirectHistoryDirectory, after: ?u64) !?c.DirectHistoryDirectory.Entry {
    const page = try directory.page(if (after) |id| .{ .directory = try directory.commitment(), .after = id } else null);
    return page.entries[0];
}
fn historySourceUnchanged(self: *Self, view: *const View, value: c.DirectHistoryDirectory.Entry) !void {
    if (view.table.root.transaction != null or !std.meta.eql(view.table.root.declared(), value.declaration) or !std.meta.eql(view.properties, value.properties) or !std.meta.eql(try self.schema(value.namespace.id), value.namespace)) return error.HistoricalSourceChanged;
}
const HistoryEpoch = struct {
    underlying: P.Guard,
    expected: u64,
    fn guard(self: *HistoryEpoch) P.Guard {
        return .{ .context = self, .acquire = acquire, .release = release };
    }
    fn acquire(context: *anyopaque) !P.Guard.Fence {
        const self: *HistoryEpoch = @ptrCast(@alignCast(context));
        const fence = try self.underlying.acquire(self.underlying.context);
        errdefer self.underlying.release(self.underlying.context);
        if (fence.policy_epoch != self.expected) return error.HistoricalAuthorityChanged;
        return fence;
    }
    fn release(context: *anyopaque) void {
        const self: *HistoryEpoch = @ptrCast(@alignCast(context));
        self.underlying.release(self.underlying.context);
    }
};

/// Exactly one control transition or one Table pin step. The host serializes
/// acquisition with publication; no total-selection loop or current-cut retry.
pub fn advanceHistory(self: *Self, key: c.DirectClientToken.Key, command: enum { advance, abandon, release }, policy: Policy) !c.DirectHistory.Status {
    var progress = try self.historyProgress(key, policy) orelse return error.ClientOperationMissing;
    var state = (try self.historyStatus(progress)).state;
    if (self.transaction_read != null) return error.UnsupportedHistoricalTransaction;
    if (state.phase == .cancelled or state.phase == .released or (state.phase == .published and command != .release)) return self.historyStatus(progress);
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    const current = try self.guard(scratch.allocator(), policy, null, null, .database);
    try check(current);
    const intent = progress.receipt.binding.intent.history;
    if (command == .abandon and (state.phase == .acquiring or state.phase == .verifying)) {
        state.phase = .abandoning;
        try self.publishHistoryState(&progress, state, current);
        return self.historyStatus(progress);
    }
    if (command == .release and state.phase == .published) {
        state.phase = .releasing;
        try self.publishHistoryState(&progress, state, current);
        return self.historyStatus(progress);
    }
    if (command == .release and state.phase != .releasing) return error.HistoricalNotPublished;
    var selection = try self.historySelection(intent);
    defer selection.deinit();
    if (state.phase == .abandoning or state.phase == .releasing) {
        if (state.inflight) |object| {
            const value = try selection.get(object) orelse return error.InvalidHistoricalState;
            var access = try self.historyAccess(scratch.allocator(), intent, value.source.interpretation.object, policy, true);
            defer access.view.deinit();
            const pin = try access.view.table.pinState(intent.identity(), access.current);
            access.view.table.lose_reply = self.lose_table_reply;
            if (pin.handle) |handle| if (!pin.released) try access.view.table.releaseSnapshot(handle, access.current);
            state.inflight = null;
            try self.publishHistoryState(&progress, state, access.current);
            return self.historyStatus(progress);
        }
        var retained = try self.historyDirectory(intent.identity(), .retained, state.retained);
        defer retained.deinit();
        if (try historyNext(&retained, state.released_after)) |value| {
            var access = try self.historyAccess(scratch.allocator(), intent, value.source.interpretation.object, policy, true);
            defer access.view.deinit();
            const pin = try access.view.table.pinState(intent.identity(), access.current);
            if (!std.meta.eql(pin.handle, value.pin)) return error.InvalidHistoricalState;
            access.view.table.lose_reply = self.lose_table_reply;
            if (!pin.released) try access.view.table.releaseSnapshot(value.pin.?, access.current);
            state.released_after = value.source.interpretation.object.object;
            try self.publishHistoryState(&progress, state, access.current);
        } else {
            if (state.released_after != state.after) return error.IncompleteHistoricalSelection;
            state.phase = if (state.phase == .abandoning) .cancelled else .released;
            try self.publishHistoryState(&progress, state, current);
        }
        return self.historyStatus(progress);
    }
    if (state.phase == .acquiring) {
        var value = try historyNext(&selection, state.after) orelse {
            if (state.retained == null and intent.selection.count == 0 and intent.selection.descriptors != 0) {
                var empty = try self.historyDirectory(intent.identity(), .retained, null);
                defer empty.deinit();
                state.retained = try empty.seal();
            }
            if (state.inflight != null or state.retained == null or state.retained.?.count != intent.selection.count) return error.IncompleteHistoricalSelection;
            state.phase = .verifying;
            try self.publishHistoryState(&progress, state, current);
            return self.historyStatus(progress);
        };
        const object = value.source.interpretation.object;
        var access = try self.historyAccess(scratch.allocator(), intent, object, policy, false);
        defer access.view.deinit();
        const pin_state = try access.view.table.pinState(intent.identity(), access.current);
        if (state.inflight == null) {
            if (intent.common == null) try self.historySourceUnchanged(&access.view, value);
            if (pin_state.handle != null) return error.DataIdentityConflict;
            state.inflight = object.object;
            try self.publishHistoryState(&progress, state, access.current);
            return self.historyStatus(progress);
        }
        if (state.inflight.? != object.object) return error.InvalidHistoricalState;
        access.view.table.lose_reply = self.lose_table_reply;
        const original_pin = value.pin;
        if (intent.common != null) {
            value.pin = try access.view.table.copySnapshot(intent.identity(), original_pin.?, access.current);
        } else if (pin_state.handle) |handle| {
            if (pin_state.released) return error.TableSnapshotReleased;
            value.pin = handle;
        } else {
            try self.historySourceUnchanged(&access.view, value);
            value.pin = try access.view.table.pin(intent.identity(), value.source.accepted, access.current);
        }
        try value.verify(scratch.allocator(), self.data_objects);
        var frozen = try access.view.table.inspectSnapshot(scratch.allocator(), value.pin.?, access.current);
        defer frozen.deinit();
        if (!std.meta.eql(frozen.copied_from, original_pin)) return error.InvalidHistoricalState;
        var retained = try self.historyDirectory(intent.identity(), .retained, state.retained);
        defer retained.deinit();
        retained.object_limit = intent.selection.count;
        try retained.put(value);
        state.retained = try retained.seal();
        state.after = object.object;
        state.inflight = null;
        try self.publishHistoryState(&progress, state, access.current);
        return self.historyStatus(progress);
    }
    if (state.phase != .verifying or state.retained == null) return error.InvalidHistoricalState;
    var retained = try self.historyDirectory(intent.identity(), .retained, state.retained);
    defer retained.deinit();
    if (try historyNext(&retained, state.verified_after)) |value| {
        const selected_entry = try selection.get(value.source.interpretation.object.object) orelse return error.InvalidHistoricalState;
        var without_pin = value;
        without_pin.pin = selected_entry.pin;
        if (!std.meta.eql(selected_entry, without_pin)) return error.InvalidHistoricalState;
        var access = try self.historyAccess(scratch.allocator(), intent, value.source.interpretation.object, policy, false);
        defer access.view.deinit();
        var frozen = try access.view.table.inspectSnapshot(scratch.allocator(), value.pin.?, access.current);
        defer frozen.deinit();
        if (!std.meta.eql(frozen.copied_from, selected_entry.pin)) return error.InvalidHistoricalState;
        try value.verify(scratch.allocator(), self.data_objects);
        const epoch = try access.current.acquire(access.current.context);
        access.current.release(access.current.context);
        if (state.policy_epoch != null and state.policy_epoch.? != epoch.policy_epoch) {
            state.verified_after = null;
            state.descriptor_after = null;
            state.descriptors_verified = 0;
            state.policy_epoch = null;
            try self.publishHistoryState(&progress, state, current);
        } else {
            state.policy_epoch = epoch.policy_epoch;
            state.verified_after = value.source.interpretation.object.object;
            var fenced: HistoryEpoch = .{ .underlying = access.current, .expected = epoch.policy_epoch };
            try self.publishHistoryState(&progress, state, fenced.guard());
        }
    } else if (try historyNextDescriptor(&selection, state.descriptor_after)) |value| {
        const access = try self.verifyHistoryDescriptor(scratch.allocator(), &selection, value, policy);
        const epoch = try access.acquire(access.context);
        access.release(access.context);
        if (state.policy_epoch != null and state.policy_epoch.? != epoch.policy_epoch) {
            state.verified_after = null;
            state.descriptor_after = null;
            state.descriptors_verified = 0;
            state.policy_epoch = null;
            try self.publishHistoryState(&progress, state, current);
        } else {
            state.policy_epoch = epoch.policy_epoch;
            state.descriptor_after = value.declaration.interpretation.object.object;
            state.descriptors_verified = try std.math.add(u64, state.descriptors_verified, 1);
            var fenced: HistoryEpoch = .{ .underlying = access, .expected = epoch.policy_epoch };
            try self.publishHistoryState(&progress, state, fenced.guard());
        }
    } else {
        if (state.verified_after != state.after or state.policy_epoch == null or retained.root.count != intent.selection.count or state.descriptors_verified != intent.selection.descriptors) return error.IncompleteHistoricalSelection;
        const epoch = try current.acquire(current.context);
        current.release(current.context);
        if (epoch.policy_epoch != state.policy_epoch.?) {
            state.verified_after = null;
            state.descriptor_after = null;
            state.descriptors_verified = 0;
            state.policy_epoch = null;
            try self.publishHistoryState(&progress, state, current);
        } else {
            state.snapshot = .{ .definition = p.Growth.current_definition, .owner = intent.identity(), .branch = intent.connection.branch, .catalog_root = intent.selection.content, .sources_root = state.retained.?.content, .source_count = intent.selection.count, .consistency = if (intent.common) |common| .{ .common_transaction = common.cut } else if (intent.selection.count == 1) .{ .single_partition = (try historyNext(&retained, null)).?.source.accepted } else .independent };
            state.phase = .published;
            var fenced: HistoryEpoch = .{ .underlying = current, .expected = epoch.policy_epoch };
            try self.publishHistoryState(&progress, state, fenced.guard());
        }
    }
    return self.historyStatus(progress);
}

const HistoryPublication = struct {
    intent: c.DirectHistory.Intent,
    phase: c.DirectHistory.Phase,
    fn requirePublished(self: HistoryPublication) !void {
        if (self.phase == .releasing or self.phase == .released) return error.HistoricalSnapshotReleased;
        if (self.phase != .published) return error.HistoricalNotPublished;
    }
};
fn historyPublication(self: *Self, snapshot: d.Snapshot, policy: Policy) !HistoryPublication {
    try self.requireInitialized();
    try snapshot.validate();
    if (snapshot.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    if (!std.meta.eql(snapshot.owner.scope, self.config().scope) or snapshot.branch != self.config().branch or self.transaction_read != null) return error.CatalogDenied;
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    const current = try self.guard(scratch.allocator(), policy, null, null, .database);
    try check(current);
    const reservation = try c.OperationBinding.lookupHistory(self.allocator, self.store.objects, snapshot.owner) orelse return error.HistoricalNotPublished;
    const progress = try self.store.clientTokenState(reservation.key) orelse return error.HistoricalNotPublished;
    if (progress.receipt.binding.intent != .history or !std.meta.eql(progress.receipt.binding.intent.history, reservation.intent)) return error.InvalidHistoricalState;
    const state = (try self.historyStatus(progress)).state;
    const recorded = state.snapshot orelse return error.HistoricalNotPublished;
    if (!std.meta.eql(recorded, snapshot)) return error.HistoricalIdentityConflict;
    try check(current);
    return .{ .intent = reservation.intent, .phase = state.phase };
}
pub fn lookupHistory(self: *Self, snapshot: d.Snapshot, namespace_id: u64, name: a.Name, policy: Policy) !?u64 {
    const publication = try self.historyPublication(snapshot, policy);
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    const namespace = try self.guard(scratch.allocator(), policy, try self.authorizationSchema(namespace_id), null, .schema);
    try check(namespace);
    // Accepted selection metadata survives release. Resolve it before reporting
    // availability so a released selector never bypasses current object rights.
    var directory = try self.historySelection(publication.intent);
    defer directory.deinit();
    const value = try directory.lookup(namespace_id, name) orelse {
        try publication.requirePublished();
        try check(namespace);
        return null;
    };
    var access = try self.storageAccess(scratch.allocator(), value.source.interpretation.object, policy, false);
    defer access.view.deinit();
    try check(access.current);
    try publication.requirePublished();
    return value.source.interpretation.object.object;
}
pub const RetainedHistoryRead = struct {
    access: SnapshotAccess,
    authority: c.DirectReadAuthority,
    binding: c.DirectHistoryDirectory.Entry,
    pub fn deinit(self: *RetainedHistoryRead) void {
        self.access.view.deinit();
    }
};
pub fn openHistory(self: *Self, scratch: std.mem.Allocator, snapshot: d.Snapshot, object: u64, rows: bool, policy: Policy) !RetainedHistoryRead {
    const publication = try self.historyPublication(snapshot, policy);
    const target: d.Object = .{ .scope = snapshot.owner.scope, .branch = snapshot.branch, .object = object };
    // Check current rights before exposing retention or directory membership.
    var access = if (rows) try self.readAccess(scratch, target, policy, false) else try self.storageAccess(scratch, target, policy, false);
    errdefer access.view.deinit();
    try check(access.current);
    try publication.requirePublished();
    var directory = try self.historyDirectory(publication.intent.identity(), .retained, .{ .content = snapshot.sources_root, .count = snapshot.source_count, .descriptors = 0 });
    defer directory.deinit();
    const value = try directory.get(object) orelse return error.HistoricalObjectNotSelected;
    try snapshot.requireSource(value.source);
    // A published owner, not the requesting principal, owns the private pin.
    // Current metadata/SELECT rights still come from the original Table object.
    var frozen = try access.view.table.inspectSnapshot(scratch, value.pin.?, access.current);
    defer frozen.deinit();
    if (!std.meta.eql(frozen.root.declared(), value.declaration) or !std.meta.eql(frozen.position(), value.source.accepted)) return error.InvalidHistoricalBinding;
    return .{ .access = access, .authority = try self.sourceAuthority(&access), .binding = value };
}

/// Namespace lookup uses the retained spelling and current namespace rights.
pub fn namespaceHistory(self: *Self, snapshot: d.Snapshot, name: a.Name, policy: Policy) !?a.Schema {
    const publication = try self.historyPublication(snapshot, policy);
    var directory = try self.historySelection(publication.intent);
    defer directory.deinit();
    const value = try directory.namespaceByName(name) orelse {
        try publication.requirePublished();
        return null;
    };
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    const current = try self.guard(scratch.allocator(), policy, try self.authorizationSchema(value.id), null, .schema);
    try check(current);
    try publication.requirePublished();
    return value;
}

pub fn listHistory(self: *Self, output: std.mem.Allocator, input: @FieldType(c.DirectHistory.Request, "list"), policy: Policy) !c.DirectHistory.Listing {
    const publication = try self.historyPublication(input.snapshot, policy);
    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    const namespace = try self.authorizationSchema(input.namespace);
    const current = try self.guard(scratch.allocator(), policy, namespace, null, .schema);
    try check(current);
    try publication.requirePublished();
    var directory = try self.historyDirectory(publication.intent.identity(), .retained, .{ .content = input.snapshot.sources_root, .count = input.snapshot.source_count, .descriptors = 0 });
    defer directory.deinit();
    const page = try directory.page(input.after);
    var selected: [8]c.DirectHistoryDirectory.Entry = undefined;
    var count: usize = 0;
    for (page.entries) |slot| {
        const entry_value = slot orelse break;
        if (entry_value.namespace.id != input.namespace) continue;
        _ = scratch.reset(.retain_capacity);
        var access = try self.storageAccess(scratch.allocator(), entry_value.source.interpretation.object, policy, false);
        defer access.view.deinit();
        try check(access.current);
        selected[count] = entry_value;
        count += 1;
    }
    // Authenticated dispatch accumulates the selected objects' requirements and
    // fences their union after all output has been buffered.
    return .{ .snapshot = input.snapshot, .namespace = input.namespace, .entries = try output.dupe(c.DirectHistoryDirectory.Entry, selected[0..count]), .next = page.next };
}
// Named interpretation metadata shares the catalog's identity/name directories,
// native Table authority domain and one control-log acceptance boundary.
const Descriptor = c.DirectDefinition;
const Artifact = c.CatalogDefinition;

fn descriptorRecord(self: *Self, object: u64) !?Descriptor.Operation {
    const target = try self.entry(object) orelse return null;
    const value = try self.store.descriptorRecord(target.descriptor orelse return null);
    if (value.binding.target.object != object or value.phase != .applied) return error.InvalidCatalogDescriptor;
    return value;
}
fn descriptorCurrent(self: *Self, object: u64) !?Artifact.Stored {
    return if (try self.descriptorRecord(object)) |value| value.resulting else null;
}
fn descriptorGuard(self: *Self, allocator: std.mem.Allocator, request: Descriptor.Request, policy: Policy, write: bool, sources: bool) !P.Guard {
    if (request.binding.identity.principal != policy.subject.principal()) return error.CatalogDenied;
    const known = try self.descriptorCurrent(request.binding.target.object);
    const namespace = try self.authorizationSchema(if (known) |value| value.properties.namespace else request.intent.namespace);
    var target: ?a.Table = if (known) |value| value.properties.target(request.binding.target.object) else null;
    if (target == null) if (try policy.registered(policy.context, .table, request.binding.target.object)) |native| {
        try a.validateObject(self.config().authority, self.config().scope, .table, request.binding.target.object, a.reference(namespace.authorization), native);
        target = .{ .id = request.binding.target.object, .schema = namespace.id, .authorization = native.reference.id };
        if (request.intent.action == .create and native.owner != request.intent.action.create.owner) return error.CatalogIdentityConflict;
    };
    const access: a.Access = if (request.intent.action == .create and (write or target == null)) .create_table else if (write) .alter else .inspect;
    var required = try self.requirements(policy, namespace, target, access);
    if (request.intent.action == .create and write) required.selectable = request.intent.action.create.owner;
    if (sources) if (request.intent.payload()) |payload| for (payload.sources) |source| {
        const found = try self.dependencySource(source.declaration.interpretation.object, policy, a.select);
        required = try required.merge(found.requirements);
    };
    return policy.make_guard(policy.context, allocator, required, if (write) request.binding.prerequisite else null);
}
fn descriptorReason(self: *Self, request: Descriptor.Request, current: P.Guard) !Descriptor.Reason {
    const intent = request.intent;
    const binding = request.binding;
    if (try self.namespacePending(intent.namespace) != null) return .object_conflict;
    _ = try self.schema(intent.namespace);
    if (intent.action == .create) {
        if (try self.entry(binding.target.object) != null) return .object_conflict;
    } else {
        const known = try self.descriptorCurrent(binding.target.object) orelse return .object_conflict;
        if (known.kind != intent.kind or known.retired or try self.pending(binding.target.object, current)) return .object_conflict;
        if (!std.meta.eql(known.interpretation, binding.expected_definition.?) or known.properties.namespace != intent.namespace or !std.meta.eql(known.properties.name, intent.name)) return .stale_definition;
        if (intent.action == .drop and try self.hasDependents(binding.target.object)) return .dependency;
    }
    const name = if (intent.action == .rename) intent.action.rename else intent.name;
    if ((intent.action == .create or intent.action == .rename) and !try self.available(intent.namespace, name, binding.target.object, current)) return .name_conflict;
    if (intent.payload()) |payload| for (payload.sources) |source| {
        const target = try self.entry(source.declaration.interpretation.object.object) orelse return .stale_definition;
        if (target.seed == null or target.seed.?.kind != .table or try self.pending(target.object, current)) return .stale_definition;
        var view = try self.open(self.allocator, target, false);
        defer view.deinit();
        if (view.table.root.next_lsn == 0 or view.table.root.retired or !std.meta.eql(view.properties, source.properties) or !std.meta.eql(view.table.root.declared(), source.declaration)) return .stale_definition;
        const schema_bytes = try source.schema.decode(self.allocator, c.fuze.TableSchema.max_bytes);
        defer self.allocator.free(schema_bytes);
        var canonical: [c.fuze.TableSchema.max_bytes]u8 = undefined;
        if (!std.mem.eql(u8, schema_bytes, try view.table.declaration.schema.schema.encode(&canonical))) return error.InvalidCatalogDescriptor;
    };
    return .none;
}
/// Preview has no registration or immutable staging side effect.
pub fn previewDefinition(self: *Self, request: Descriptor.Request, policy: Policy) !Descriptor.Preview {
    try self.requireInitialized();
    try request.validate(self.allocator, self.config());
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const current = try self.descriptorGuard(scratch.allocator(), request, policy, true, true);
    try check(current);
    if (try c.OperationBinding.lookup(self.allocator, self.store.objects, request.binding.identity)) |known| try known.requireSame(request.binding);
    const result: Descriptor.Preview = .{ .binding = request.binding, .position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn }, .current = try self.descriptorCurrent(request.binding.target.object), .reason = try self.descriptorReason(request, current) };
    try check(current);
    return result;
}
/// A native registration is preparation, not declaration acceptance. Only the
/// original signed proposal may resume it. No data/source dependency is claimed
/// until the atomic publication record is accepted; admission revalidates all.
pub fn definitionRegistration(self: *Self, request: Descriptor.Request, policy: Policy) !?Registration {
    const prepared_preview = try self.previewDefinition(request, policy);
    if (request.intent.action != .create or prepared_preview.reason != .none) return null;
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const current = try self.descriptorGuard(scratch.allocator(), request, policy, true, true);
    const fence = try current.acquire(current.context);
    defer current.release(current.context);
    if (try policy.registered(policy.context, .table, request.binding.target.object) != null) return null;
    try c.OperationBinding.claim(self.allocator, self.store.objects, request.binding);
    const namespace = try self.schema(request.intent.namespace);
    return .{ .action = .{ .domain = self.config().authority.table_domain, .owner = request.intent.action.create.owner, .schema = a.reference(namespace.authorization), .binding = try a.binding(self.config().scope, .table, request.binding.target.object) }, .authorization_revision = fence.policy_epoch - 1 };
}
fn prepareDescriptor(self: *Self, allocator: std.mem.Allocator, request: Descriptor.Request, policy: Policy) !Artifact.Definition {
    const intent = request.intent;
    if (intent.action == .create) {
        const namespace = try self.schema(intent.namespace);
        const native = try policy.registered(policy.context, .table, request.binding.target.object) orelse return error.CatalogRegistrationRequired;
        try a.validateObject(self.config().authority, self.config().scope, .table, request.binding.target.object, a.reference(namespace.authorization), native);
        if (native.owner != intent.action.create.owner) return error.CatalogIdentityConflict;
        return intent.action.create.payload.definition(request.binding.target, 1, .{ .namespace = intent.namespace, .name = intent.name, .authorization = native.reference.id });
    }
    const previous = try self.descriptorCurrent(request.binding.target.object) orelse return error.InvalidCatalogDescriptor;
    const owned = try Artifact.load(allocator, self.store.objects, previous);
    // allocator is the request scratch arena; all returned slices stay alive.
    const old = owned.value;
    var next = old;
    next.revision = try intent.revision(request.binding);
    if (intent.action == .replace) {
        next = intent.action.replace.definition(request.binding.target, next.revision, previous.properties);
        var before = try Artifact.decodeSchema(allocator, old.schema);
        defer before.deinit();
        var after = try Artifact.decodeSchema(allocator, next.schema);
        defer after.deinit();
        if (after.schema.next_column < before.schema.next_column) return error.InvalidCatalogDescriptor;
        for (after.schema.columns) |column| {
            const retained = for (before.schema.columns) |prior| {
                if (prior.id == column.id) break true;
            } else false;
            if (!retained and column.id < before.schema.next_column) return error.InvalidCatalogDescriptor;
        }
        if (next.body == .property_graph) {
            const old_graph = old.body.property_graph;
            const new_graph = next.body.property_graph;
            if (new_graph.next_mapping < old_graph.next_mapping) return error.InvalidCatalogDescriptor;
            inline for (.{ "vertices", "edges" }) |kind| for (@field(new_graph, kind)) |mapping| {
                const retained = for (@field(old_graph, kind)) |prior| {
                    if (mapping.id == prior.id) break true;
                } else false;
                if (!retained and mapping.id < old_graph.next_mapping) return error.InvalidCatalogDescriptor;
            };
        }
    } else {
        var row_schema = try Artifact.decodeSchema(allocator, old.schema);
        defer row_schema.deinit();
        row_schema.schema.revision = next.revision;
        var bytes: [c.fuze.TableSchema.max_bytes]u8 = undefined;
        next.schema = try c.DirectTableProtocol.Binary.encode(allocator, try row_schema.schema.encode(&bytes));
        switch (intent.action) {
            .rename => |name| next.properties.name = name,
            .drop => next.retired = true,
            else => unreachable,
        }
    }
    try next.validate(allocator);
    return next;
}
fn recordDescriptor(self: *Self, input: Descriptor.Operation, current: P.Guard) !Descriptor.Operation {
    var batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &batch);
    defer self.store.index.end();
    var next = self.store.root;
    var operation = input;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    operation.position = .{ .partition = self.config().partition, .next_lsn = next.next_lsn };
    try operation.validate();
    if (operation.phase == .applied) {
        const stored = operation.resulting.?;
        const target: r.Entry = .{ .object = stored.interpretation.object.object, .partition = 0, .seed = null, .resource = null, .log = null, .document = null, .descriptor = self.store.root.next_lsn, .connector = null };
        next.objects = try self.store.tree().put(next.objects, try r.idKey(target.object), try r.pageValue(target));
        next.descriptor_definitions = try self.store.tree().put(next.descriptor_definitions, try Descriptor.definitionKey(stored.interpretation), try r.pageValue(stored));
        if (operation.binding.action == .create or operation.binding.action == .rename) {
            const name: r.Name = .{ .namespace = stored.properties.namespace, .name = stored.properties.name, .object = target.object, .reservation = operation.binding.identity };
            next.names = try self.store.tree().put(next.names, try r.nameKey(name.namespace, name.name), try r.pageValue(name));
        }
        if (operation.binding.action == .create) {
            var namespace = try self.schema(operation.namespace);
            namespace.revision = try std.math.add(u64, namespace.revision, 1);
            next.schemas = try self.store.tree().put(next.schemas, try r.idKey(namespace.id), try r.pageValue(namespace));
        }
        for (operation.removed) |maybe| if (maybe) |edge| {
            next.dependents = try self.store.tree().remove(next.dependents, try edge.forwardKey());
            next.dependencies = try self.store.tree().remove(next.dependencies, try edge.reverseKey());
        };
        for (operation.added) |maybe| if (maybe) |edge| {
            const value = try r.pageValue(edge);
            next.dependents = try self.store.tree().put(next.dependents, try edge.forwardKey(), value);
            next.dependencies = try self.store.tree().put(next.dependencies, try edge.reverseKey(), value);
        };
    }
    try self.store.receipt(&next, operation.binding);
    try self.store.publish(next, .{ .descriptor = operation }, current);
    return operation;
}
pub fn definitionOperation(self: *Self, request: Descriptor.Request, command: Descriptor.Command, policy: Policy) !Descriptor.Observation {
    if (command == .preview) return error.InvalidCatalogDescriptor;
    try self.requireInitialized();
    try request.validate(self.allocator, self.config());
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const previous = try self.store.descriptorOperation(request.binding);
    const current = try self.descriptorGuard(scratch.allocator(), request, policy, command != .inspect and previous == null, command == .accept and previous == null);
    try check(current);
    if (try c.OperationBinding.lookup(self.allocator, self.store.objects, request.binding.identity)) |known| try known.requireSame(request.binding);
    if (previous) |value| {
        try check(current);
        return .{ .operation = value };
    }
    if (command == .inspect) return .not_observed;
    const reason = if (command == .cancel) Descriptor.Reason.none else try self.descriptorReason(request, current);
    var operation: Descriptor.Operation = .{ .binding = request.binding, .intent = try Descriptor.IntentStore.stage(self.allocator, self.store.objects, self.config(), request), .kind = request.intent.kind, .namespace = request.intent.namespace, .name = if (request.intent.action == .rename) request.intent.action.rename else request.intent.name, .position = .{ .partition = self.config().partition, .next_lsn = 1 }, .phase = if (command == .cancel) .cancelled else if (reason != .none) .rejected else .applied, .reason = reason, .previous = null, .resulting = null };
    if (operation.phase == .applied) {
        operation.previous = try self.descriptorCurrent(request.binding.target.object);
        const value = try self.prepareDescriptor(scratch.allocator(), request, policy);
        if (!value.retired and value.body == .foreign and value.body.foreign.input.availability == .retained) {
            const bytes = try Artifact.loadInput(self.allocator, self.store.objects, value.body.foreign.input);
            self.allocator.free(bytes);
        }
        operation.resulting = try Artifact.stage(self.allocator, self.store.objects, value);
        operation.added = try Descriptor.edges(value, operation.resulting.?);
        if (operation.previous) |stored| {
            var old = try Artifact.load(self.allocator, self.store.objects, stored);
            defer old.deinit();
            operation.removed = try Descriptor.edges(old.value, stored);
        }
    }
    try c.OperationBinding.claim(self.allocator, self.store.objects, request.binding);
    return .{ .operation = try self.recordDescriptor(operation, current) };
}
pub fn inspectDefinition(self: *Self, allocator: std.mem.Allocator, expected: d.Definition, policy: Policy) !Artifact.Owned {
    try self.requireInitialized();
    try expected.validate();
    if (!std.meta.eql(expected.object.scope, self.config().scope) or expected.object.branch != self.config().branch) return error.CatalogDenied;
    const latest = try self.descriptorCurrent(expected.object.object) orelse return error.CatalogDenied;
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const current = try self.guard(scratch.allocator(), policy, try self.authorizationSchema(latest.properties.namespace), latest.properties.target(expected.object.object), .inspect);
    try check(current);
    const value = try self.store.tree().get(self.store.root.descriptor_definitions, try Descriptor.definitionKey(expected)) orelse return error.HistoricalArtifactUnavailable;
    const stored = try r.fromValue(Artifact.Stored, self.allocator, value);
    if (!std.meta.eql(stored.interpretation, expected) or stored.properties.namespace != latest.properties.namespace or stored.properties.authorization != latest.properties.authorization) return error.DataIdentityConflict;
    var owned = try Artifact.load(allocator, self.store.objects, stored);
    errdefer owned.deinit();
    try check(current);
    return owned;
}
pub fn resolveDefinition(self: *Self, allocator: std.mem.Allocator, namespace_id: u64, name: a.Name, policy: Policy) !?Artifact.Owned {
    try self.requireInitialized();
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const current = try self.guard(scratch.allocator(), policy, try self.schema(namespace_id), null, .schema);
    try check(current);
    const named = try self.candidate(namespace_id, name) orelse {
        try check(current);
        return null;
    };
    const stored = try self.descriptorCurrent(named.object) orelse {
        try check(current);
        return null;
    };
    if (stored.retired or stored.properties.namespace != namespace_id or !std.meta.eql(stored.properties.name, name)) {
        try check(current);
        return null;
    }
    return try self.inspectDefinition(allocator, stored.interpretation, policy);
}
pub fn listDefinitions(self: *Self, namespace_id: u64, after: ?u64, policy: Policy) !Descriptor.Page {
    try self.requireInitialized();
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const current = try self.guard(scratch.allocator(), policy, try self.schema(namespace_id), null, .schema);
    try check(current);
    const page = try self.store.tree().scan(self.store.root.objects, if (after) |id| try r.idKey(id) else null);
    var result: Descriptor.Page = .{ .next = null, .position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn } };
    var count: usize = 0;
    var disclosed = try self.requirements(policy, try self.schema(namespace_id), null, .schema);
    for (page.entries) |maybe| if (maybe) |entry_value| {
        const entry_value_decoded = try r.fromValue(r.Entry, self.allocator, entry_value.value);
        try self.validateEntry(entry_value_decoded, entry_value.key);
        result.next = entry_value_decoded.object;
        if (entry_value_decoded.descriptor == null) continue;
        const stored = (try self.descriptorCurrent(entry_value_decoded.object)).?;
        if (stored.retired or stored.properties.namespace != namespace_id) continue;
        const requirement = try self.requirements(policy, try self.authorizationSchema(namespace_id), stored.properties.target(stored.interpretation.object.object), .inspect);
        const required = try policy.make_guard(policy.context, scratch.allocator(), requirement, null);
        check(required) catch |err| {
            if (err == error.CatalogDenied) continue;
            return err;
        };
        disclosed = try disclosed.merge(requirement);
        result.entries[count] = stored;
        count += 1;
        if (count == result.entries.len) break;
    };
    if (count < result.entries.len and page.next == null) result.next = null;
    try check(try policy.make_guard(policy.context, scratch.allocator(), disclosed, null));
    // The service rechecks its accumulated current requirements after copying
    // the output, including entries accepted from a completely cached page.
    return result;
}
pub fn stageDefinitionInput(self: *Self, namespace_id: u64, bytes: []const u8, policy: Policy) !d.Content {
    try self.requireInitialized();
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const current = try self.guard(scratch.allocator(), policy, try self.schema(namespace_id), null, .create_table);
    try check(current);
    const result = try Artifact.stageInput(self.store.objects, bytes);
    try check(current);
    return result;
}

fn historyNextDescriptor(directory: *c.DirectHistoryDirectory, after: ?u64) !?c.DirectHistoryDirectory.DescriptorEntry {
    const page = try directory.descriptorPage(if (after) |id| .{ .directory = try directory.commitment(), .after = id } else null);
    return page.entries[0];
}
fn verifyHistoryDescriptor(self: *Self, allocator: std.mem.Allocator, selection: *c.DirectHistoryDirectory, value: c.DirectHistoryDirectory.DescriptorEntry, policy: Policy) !P.Guard {
    try value.validate(selection.root.owner, selection.root.branch);
    const stored = value.declaration;
    const current = try self.guard(allocator, policy, try self.authorizationSchema(stored.properties.namespace), stored.properties.target(stored.interpretation.object.object), .read);
    try check(current);
    var artifact = try self.inspectDefinition(allocator, stored.interpretation, policy);
    defer artifact.deinit();
    if (!std.meta.eql(try artifact.value.stored(allocator), stored)) return error.InvalidHistoricalBinding;
    for (artifact.value.sources) |source| {
        const retained = try selection.get(source.declaration.interpretation.object.object) orelse return error.IncompleteHistoricalSelection;
        if (!std.meta.eql(retained.declaration, source.declaration) or !std.meta.eql(retained.properties, source.properties)) return error.InvalidHistoricalBinding;
    }
    if (artifact.value.body == .foreign and artifact.value.body.foreign.input.availability == .retained) {
        const bytes = try Artifact.loadInput(allocator, self.store.objects, artifact.value.body.foreign.input);
        allocator.free(bytes);
    }
    try check(current);
    return current;
}

pub fn authorizeDefinition(self: *Self, expected: d.Definition, rows: bool, policy: Policy) !void {
    try self.requireInitialized();
    try expected.validate();
    if (!std.meta.eql(expected.object.scope, self.config().scope) or expected.object.branch != self.config().branch) return error.CatalogDenied;
    const latest = try self.descriptorCurrent(expected.object.object) orelse return error.CatalogDenied;
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const current = try self.guard(scratch.allocator(), policy, try self.authorizationSchema(latest.properties.namespace), latest.properties.target(expected.object.object), if (rows) .read else .inspect);
    try check(current);
    const value = try self.store.tree().get(self.store.root.descriptor_definitions, try Descriptor.definitionKey(expected)) orelse return error.HistoricalArtifactUnavailable;
    const stored = try r.fromValue(Artifact.Stored, self.allocator, value);
    if (!std.meta.eql(stored.interpretation, expected) or stored.properties.authorization != latest.properties.authorization or stored.properties.namespace != latest.properties.namespace) return error.DataIdentityConflict;
    try check(current);
}
pub fn historicalDefinition(self: *Self, allocator: std.mem.Allocator, snapshot: d.Snapshot, namespace_id: u64, name: a.Name, rows: bool, policy: Policy) !?Descriptor.Historical {
    const publication = try self.historyPublication(snapshot, policy);
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const current = try self.guard(scratch.allocator(), policy, try self.authorizationSchema(namespace_id), null, .schema);
    try check(current);
    var selection = try self.historySelection(publication.intent);
    defer selection.deinit();
    const entry_value = try selection.lookupDescriptor(namespace_id, name) orelse {
        try publication.requirePublished();
        try check(current);
        return null;
    };
    try self.authorizeDefinition(entry_value.declaration.interpretation, rows, policy);
    try publication.requirePublished();
    var owned = try self.inspectDefinition(self.allocator, entry_value.declaration.interpretation, policy);
    defer owned.deinit();
    if (!std.meta.eql(try owned.value.stored(self.allocator), entry_value.declaration)) return error.InvalidHistoricalBinding;
    const result: Descriptor.Historical = .{ .snapshot = snapshot, .binding = entry_value, .value = try Descriptor.clone(allocator, owned.value) };
    try self.authorizeDefinition(entry_value.declaration.interpretation, rows, policy);
    return result;
}

pub fn historicalDefinitions(self: *Self, snapshot: d.Snapshot, namespace_id: u64, after: ?u64, policy: Policy) !Descriptor.HistoricalPage {
    const publication = try self.historyPublication(snapshot, policy);
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const current = try self.guard(scratch.allocator(), policy, try self.authorizationSchema(namespace_id), null, .schema);
    try check(current);
    try publication.requirePublished();
    var selection = try self.historySelection(publication.intent);
    defer selection.deinit();
    const page = try selection.descriptorPage(if (after) |id| .{ .directory = publication.intent.selection, .after = id } else null);
    var result: Descriptor.HistoricalPage = .{ .snapshot = snapshot, .next = null };
    var count: usize = 0;
    for (page.entries) |maybe| if (maybe) |entry_value| {
        result.next = entry_value.declaration.interpretation.object.object;
        if (entry_value.namespace.id != namespace_id) continue;
        self.authorizeDefinition(entry_value.declaration.interpretation, false, policy) catch |err| {
            if (err == error.CatalogDenied) continue;
            return err;
        };
        result.entries[count] = entry_value;
        count += 1;
        if (count == result.entries.len) break;
    };
    if (count < result.entries.len and page.next == null) result.next = null;
    for (result.entries) |maybe| if (maybe) |entry_value| try self.authorizeDefinition(entry_value.declaration.interpretation, false, policy);
    try check(current);
    return result;
}

const Connector = c.DirectSource;
const SourceArtifact = c.SourceDeclaration;
fn connectorKind(kind: SourceArtifact.Kind) a.Kind {
    return kind.authority();
}
fn connectorCurrent(self: *Self, object: u64) !?Connector.State {
    const target = try self.entry(object) orelse return null;
    return (target.connector orelse return null).state;
}
fn connectorRequirements(self: *Self, policy: Policy, state: Connector.State, access: c.SourceAuthority.Access) !p.Authorization.Guard {
    const stored = state.declaration;
    const namespace = try self.authorizationSchema(stored.properties.namespace);
    _ = try self.requirements(policy, namespace, null, .schema);
    try self.verifiedObject(policy, connectorKind(stored.kind), stored.interpretation.object.object, stored.properties.authorization, a.reference(namespace.authorization));
    return c.SourceAuthority.requirements(self.config().authority, policy.subject, namespace, stored.properties.target(stored.interpretation.object.object), stored.kind, access);
}
fn connectorGuard(self: *Self, allocator: std.mem.Allocator, request: Connector.Request, policy: Policy, write: bool, dependencies: bool) !P.Guard {
    if (request.binding.identity.principal != policy.subject.principal()) return error.CatalogDenied;
    const known = try self.connectorCurrent(request.binding.target.object);
    var required = if (known) |value| try self.connectorRequirements(policy, value, if (write) .administer else .inspect) else try self.requirements(policy, try self.authorizationSchema(request.intent.namespace), null, .create_table);
    if (request.intent.action == .create and write) required.selectable = request.intent.action.create.owner;
    if (request.intent.action == .control and write and dependencies and request.intent.kind == .sink) {
        const control = request.intent.action.control;
        switch (control.command) {
            .authorize => required.selectable = control.executor_role,
            .activate, .resume_source => if (known) |value| {
                required.selectable = value.control.?.executor_role;
            },
            .suspend_source, .retire => {},
        }
    }
    if (dependencies and request.intent.action == .create and request.intent.kind == .sink) {
        const upstream = try self.dependencySource(request.intent.action.create.payload.sink.connection.object, policy, c.SourceAuthority.use);
        required = try required.merge(upstream.requirements);
    }
    if (dependencies and request.intent.action == .create and request.intent.kind == .source) {
        const source = request.intent.action.create.payload.source;
        const connection = try self.dependencySource(source.connection.object, policy, c.SourceAuthority.use);
        const destination = try self.dependencySource(source.destination.object, policy, c.LogAuthority.inspect | c.LogAuthority.append);
        required = try (try required.merge(connection.requirements)).merge(destination.requirements);
    }
    return policy.make_guard(policy.context, allocator, required, if (write) request.binding.prerequisite else null);
}
/// Recheck an exact connector definition/control alongside public state reads.
/// Using a sink also requires its active, explicitly authorized dispatch role.
pub fn checkCurrentDocument(self: *Self, scratch: std.mem.Allocator, expected: c.DirectTableProtocol.CurrentDocument, policy: Policy) !void {
    try self.requireInitialized();
    if (self.transaction_read != null) return error.UnsupportedTransactionRead;
    try expected.validate(self.config().scope, self.config().branch);
    const target = expected.guard.source.target;
    const current = try self.documentAuthorization(scratch, target, .read, policy);
    if (current.definition.properties.namespace != expected.namespace) return error.CatalogDenied;
    if (current.definition.stored.retired or !std.meta.eql(current.definition.stored.declaration.interpretation, target.interpretation)) return error.TransactionConflict;
    var owner = try self.transactionDocumentView(current.definition, target.partition, current.guard);
    defer owner.deinit();
    if (owner.root.transaction != null) _ = try owner.resolveTransaction(current.guard);
    try expected.guard.requireUnchanged(try owner.transactionGuard(current.guard));
    try check(current.guard);
}

pub fn checkCurrentConnector(self: *Self, scratch: std.mem.Allocator, expected: c.DirectTableProtocol.CurrentConnector, policy: Policy) !void {
    try self.requireInitialized();
    if (self.transaction_read != null) return error.UnsupportedTransactionRead;
    try expected.validate(self.config().scope, self.config().branch);
    const state = try self.connectorCurrent(expected.interpretation.object.object) orelse return error.CatalogDenied;
    const current = try policy.make_guard(policy.context, scratch, try self.connectorRequirements(policy, state, switch (expected.access) {
        .inspect => .inspect,
        .use => .use,
    }), null);
    try check(current);
    if (state.dropped or !std.meta.eql(state.declaration.interpretation, expected.interpretation) or state.declaration.kind != expected.kind) return error.DataIdentityConflict;
    if (!std.meta.eql(state.control, expected.control)) return error.InvalidSourceControl;
    if (expected.kind == .sink and expected.access == .use) {
        const control = state.control orelse return error.InvalidSourceControl;
        if (control.state != .active) return error.InvalidSourceControl;
        const role = policy.effective_role orelse if (policy.subject == .signed) policy.subject.signed.claim.role else null;
        if (role == null or role != control.executor_role) return error.CatalogDenied;
    }
    try check(current);
}
fn connectorWriter(self: *Self, destination: d.Object) !?Connector.Writer {
    const bytes = try self.store.tree().get(self.store.root.source_writers, try r.idKey(destination.object)) orelse return null;
    const writer = try r.fromValue(Connector.Writer, self.allocator, bytes);
    if (!std.meta.eql(writer.destination.object, destination)) return error.DataIdentityConflict;
    return writer;
}
fn connectorReason(self: *Self, request: Connector.Request, current: P.Guard, prior_operation: ?Connector.Operation) !Connector.Reason {
    const binding = request.binding;
    const intent = request.intent;
    if (try self.namespacePending(intent.namespace) != null) return .object_conflict;
    _ = try self.schema(intent.namespace);
    if (intent.action == .create) {
        if (try self.entry(binding.target.object) != null and prior_operation == null) return .object_conflict;
        if (!try self.available(intent.namespace, intent.name, binding.target.object, current)) return .name_conflict;
        if (intent.kind == .source) return self.connectorDependencies(intent.action.create.payload.source, current, binding);
        if (intent.kind == .sink) return self.connectorConnection(intent.action.create.payload.sink.connection, current);
    } else {
        const known = try self.connectorCurrent(binding.target.object) orelse return .object_conflict;
        if (known.dropped or known.declaration.kind != intent.kind) return .object_conflict;
        if (try self.pending(binding.target.object, current) and prior_operation == null) return .object_conflict;
        if (!std.meta.eql(known.declaration.interpretation, binding.expected_definition.?) or known.declaration.properties.namespace != intent.namespace or !std.meta.eql(known.declaration.properties.name, intent.name)) return .stale_definition;
        const epoch = switch (intent.action) {
            .control => |value| value.expected_epoch,
            .drop => |value| value.expected_epoch,
            else => unreachable,
        };
        if (epoch != if (known.control) |control| control.epoch else @as(?u64, null)) return .stale_control;
        if (intent.action == .control) {
            _ = known.control.?.apply(intent.action.control.command, intent.action.control.executor_role) catch return .stale_control;
        }
        if (intent.action == .drop) {
            if (known.control) |control| if (control.state != .retired) return .not_retired;
            if (try self.hasDependents(binding.target.object)) return .dependency;
        }
    }
    return .none;
}
pub fn previewSource(self: *Self, request: Connector.Request, policy: Policy) !Connector.Preview {
    try self.requireInitialized();
    try request.validate(self.allocator, self.config());
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const current = try self.connectorGuard(scratch.allocator(), request, policy, true, true);
    try check(current);
    const result: Connector.Preview = .{ .position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn }, .current = try self.connectorCurrent(request.binding.target.object), .reason = try self.connectorReason(request, current, null) };
    try check(current);
    return result;
}
/// Native registration is resumable only after the Catalog reserves prior_operation
/// ownership. It does not publish a declaration or grant the executor rights.
pub fn sourceRegistration(self: *Self, request: Connector.Request, policy: Policy) !?Registration {
    try self.requireInitialized();
    try request.validate(self.allocator, self.config());
    const operation = try self.store.connectorOperation(request.binding) orelse return error.SourceReservationRequired;
    if (!operation.pending() or request.intent.action != .create) return null;
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const current = try self.connectorGuard(scratch.allocator(), request, policy, true, true);
    try check(current);
    if (try self.connectorReason(request, current, operation) != .none) return null;
    const staged = try Connector.IntentStore.stage(self.allocator, self.store.objects, self.config(), request);
    if (!std.meta.eql(staged, operation.intent)) return error.DataIdentityConflict;
    const fence = try current.acquire(current.context);
    defer current.release(current.context);
    if (try policy.registered(policy.context, connectorKind(request.intent.kind), request.binding.target.object) != null) return null;
    const namespace = try self.schema(request.intent.namespace);
    return .{ .action = .{ .domain = self.config().authority.domain(connectorKind(request.intent.kind)), .owner = request.intent.action.create.owner, .schema = a.reference(namespace.authorization), .binding = try a.binding(self.config().scope, connectorKind(request.intent.kind), request.binding.target.object) }, .authorization_revision = fence.policy_epoch - 1 };
}
fn connectorEdges(value: SourceArtifact.Definition, stored: SourceArtifact.Stored) ![2]?Dependency.Edge {
    if (value.payload == .sink) {
        const edge: Dependency.Edge = .{ .source = value.payload.sink.connection, .dependent = .{ .kind = .sink, .interpretation = stored.interpretation }, .privileges = c.SourceAuthority.use };
        try edge.validate();
        return .{ edge, null };
    }
    if (value.payload != .source) return @splat(null);
    const source = value.payload.source;
    const dependent: Dependency.Dependent = .{ .kind = .source, .interpretation = stored.interpretation };
    const result: [2]?Dependency.Edge = .{
        .{ .source = source.connection, .dependent = dependent, .privileges = c.SourceAuthority.use },
        .{ .source = source.destination, .dependent = dependent, .privileges = c.LogAuthority.inspect | c.LogAuthority.append },
    };
    for (result) |edge| try edge.?.validate();
    return result;
}
fn recordConnector(self: *Self, input: Connector.Operation, prior_operation: ?Connector.Operation, current: P.Guard) !Connector.Operation {
    var batch: s.TreeStore.Batch = .{};
    try self.store.index.beginBatch(self.options.index_work_bytes, &batch);
    defer self.store.index.end();
    var next = self.store.root;
    var operation = input;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    operation.position = .{ .partition = self.config().partition, .next_lsn = next.next_lsn };
    try operation.validate();
    if (prior_operation == null) {
        if (next.source_operation_count >= self.options.source_operation_quota) return error.SourceDeclarationQuota;
        next.source_operation_count = try std.math.add(u64, next.source_operation_count, 1);
        next.source_reserved_bytes = try std.math.add(u64, next.source_reserved_bytes, Connector.reservation_bytes);
        if (next.source_reserved_bytes > self.options.source_byte_quota) return error.SourceDeclarationQuota;
    }
    const id = try r.idKey(operation.binding.target.object);
    if (operation.pending() or operation.phase == .applied or (prior_operation != null and prior_operation.?.pending())) {
        const target: r.Entry = .{ .object = operation.binding.target.object, .partition = 0, .seed = null, .resource = null, .log = null, .document = null, .descriptor = null, .connector = .{ .at = self.store.root.next_lsn, .state = operation.resulting orelse operation.previous } };
        next.objects = try self.store.tree().put(next.objects, id, try r.pageValue(target));
        if (operation.pending()) {
            next.pending = try self.store.tree().put(next.pending, id, try r.pageValue(operation.binding.identity));
            if (operation.binding.action == .create) {
                const name: r.Name = .{ .namespace = operation.namespace, .name = operation.name, .object = target.object, .reservation = operation.binding.identity };
                next.names = try self.store.tree().put(next.names, try r.nameKey(name.namespace, name.name), try r.pageValue(name));
                if (operation.destination) |destination| {
                    const writer: Connector.Writer = .{ .destination = destination, .source = operation.binding.target, .operation = operation.binding.identity };
                    next.source_writers = try self.store.tree().put(next.source_writers, try r.idKey(destination.object.object), try r.pageValue(writer));
                }
            }
        } else {
            next.pending = try self.store.tree().remove(next.pending, id);
            if (operation.destination) |destination| if ((operation.binding.action == .create and operation.phase != .applied) or (operation.binding.action == .drop and operation.phase == .applied)) {
                const writer = try self.connectorWriter(destination.object) orelse return error.InvalidSourceDeclaration;
                if (!std.meta.eql(writer.source, operation.binding.target)) return error.DataIdentityConflict;
                next.source_writers = try self.store.tree().remove(next.source_writers, try r.idKey(destination.object.object));
            };
        }
        if (operation.phase == .applied and operation.binding.action == .create) {
            var namespace = try self.schema(operation.namespace);
            namespace.revision = try std.math.add(u64, namespace.revision, 1);
            next.schemas = try self.store.tree().put(next.schemas, try r.idKey(namespace.id), try r.pageValue(namespace));
        }
    }
    for (operation.removed) |maybe| if (maybe) |edge| {
        next.dependents = try self.store.tree().remove(next.dependents, try edge.forwardKey());
        next.dependencies = try self.store.tree().remove(next.dependencies, try edge.reverseKey());
    };
    for (operation.added) |maybe| if (maybe) |edge| {
        const value = try r.pageValue(edge);
        next.dependents = try self.store.tree().put(next.dependents, try edge.forwardKey(), value);
        next.dependencies = try self.store.tree().put(next.dependencies, try edge.reverseKey(), value);
    };
    try c.OperationBinding.claimInTree(self.allocator, &self.store.index, operation.binding);
    try self.store.receipt(&next, operation.binding);
    try self.store.publish(next, .{ .connector = operation }, current);
    return operation;
}
pub fn sourceOperation(self: *Self, request: Connector.Request, command: Connector.Command, policy: Policy) !Connector.Observation {
    if (command == .preview) return error.InvalidSourceDeclaration;
    try self.requireInitialized();
    try request.validate(self.allocator, self.config());
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const prior_operation = try self.store.connectorOperation(request.binding);
    const mutate = command != .inspect and (prior_operation == null or prior_operation.?.pending());
    const current = try self.connectorGuard(scratch.allocator(), request, policy, mutate, mutate and command != .cancel);
    try check(current);
    if (try c.OperationBinding.lookup(self.allocator, self.store.objects, request.binding.identity)) |known| try known.requireSame(request.binding);
    if (prior_operation) |known| if (!known.pending() or command == .inspect or command == .reserve) {
        try check(current);
        return .{ .operation = known };
    };
    if (command == .inspect) return .not_observed;
    if (command == .execute and prior_operation == null) return error.SourceReservationRequired;
    const reason = if (command == .cancel) Connector.Reason.none else try self.connectorReason(request, current, prior_operation);
    var operation = prior_operation orelse Connector.Operation{
        .binding = request.binding,
        .intent = try Connector.IntentStore.commitment(self.allocator, self.config(), request),
        .kind = request.intent.kind,
        .namespace = request.intent.namespace,
        .name = request.intent.name,
        .position = .{ .partition = self.config().partition, .next_lsn = 1 },
        .phase = .reserved,
        .reason = .none,
        .previous = if (request.intent.action == .create) null else try self.connectorCurrent(request.binding.target.object),
        .expected_control = null,
        .resulting = null,
        .staged = null,
        .destination = if (request.intent.action == .create and request.intent.kind == .source) request.intent.action.create.payload.source.destination else null,
    };
    if (command == .cancel) operation.phase = .cancelled else if (reason != .none) {
        operation.phase = .rejected;
        operation.reason = reason;
    } else if (command == .execute) {
        // Only the original committed reservation owns these bytes. A repeat
        // verifies the same content; it never selects replacement names.
        const staged = try Connector.IntentStore.stage(self.allocator, self.store.objects, self.config(), request);
        if (!std.meta.eql(staged, operation.intent)) return error.DataIdentityConflict;
        var next: Connector.State = undefined;
        if (request.intent.action == .create) {
            const namespace = try self.schema(request.intent.namespace);
            const native = try policy.registered(policy.context, connectorKind(request.intent.kind), request.binding.target.object) orelse return error.CatalogRegistrationRequired;
            try a.validateObject(self.config().authority, self.config().scope, connectorKind(request.intent.kind), request.binding.target.object, a.reference(namespace.authorization), native);
            if (native.owner != request.intent.action.create.owner) return error.CatalogIdentityConflict;
            const value: SourceArtifact.Definition = .{ .definition = p.Growth.current_definition, .object = request.binding.target, .revision = 1, .properties = .{ .namespace = request.intent.namespace, .authorization = native.reference.id, .name = request.intent.name }, .owner = native.owner, .payload = request.intent.action.create.payload };
            const expected_artifact = try value.stored(self.allocator);
            if (operation.staged == null) {
                operation.staged = expected_artifact;
                return .{ .operation = try self.recordConnector(operation, prior_operation, current) };
            }
            if (!std.meta.eql(operation.staged.?, expected_artifact)) return error.DataIdentityConflict;
            next = .{ .declaration = try SourceArtifact.stage(self.allocator, self.store.objects, value), .control = if (request.intent.kind != .connection) Connector.Control.initial() else null, .dropped = false };
            operation.added = try connectorEdges(value, next.declaration);
        } else {
            next = operation.previous orelse return error.InvalidSourceDeclaration;
            if (request.intent.action == .control) next.control = try next.control.?.apply(request.intent.action.control.command, request.intent.action.control.executor_role) else {
                var owned = try SourceArtifact.load(self.allocator, self.store.objects, next.declaration);
                defer owned.deinit();
                next.dropped = true;
                operation.removed = try connectorEdges(owned.value, next.declaration);
                if (owned.value.payload == .source) operation.destination = owned.value.payload.source.destination;
            }
        }
        operation.expected_control = if (operation.previous) |previous| previous.control else null;
        operation.previous = null;
        operation.resulting = next;
        // The published declaration now owns the exact staged commitment. Keep
        // one copy in terminal records; pending recovery still retains staged.
        operation.staged = null;
        operation.phase = .applied;
    }
    return .{ .operation = try self.recordConnector(operation, prior_operation, current) };
}

pub const OwnedSourceMetadata = struct {
    artifact: SourceArtifact.Owned,
    value: Connector.Metadata,
    pub fn deinit(self: *OwnedSourceMetadata) void {
        self.artifact.deinit();
        self.* = undefined;
    }
};
pub fn inspectSource(self: *Self, allocator: std.mem.Allocator, expected: d.Definition, policy: Policy) !OwnedSourceMetadata {
    try self.requireInitialized();
    try expected.validate();
    if (!std.meta.eql(expected.object.scope, self.config().scope) or expected.object.branch != self.config().branch) return error.CatalogDenied;
    const state = try self.connectorCurrent(expected.object.object) orelse return error.CatalogDenied;
    if (!std.meta.eql(state.declaration.interpretation, expected)) return error.DataIdentityConflict;
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const current = try policy.make_guard(policy.context, scratch.allocator(), try self.connectorRequirements(policy, state, .inspect), null);
    try check(current);
    var artifact = try SourceArtifact.load(allocator, self.store.objects, state.declaration);
    errdefer artifact.deinit();
    var changed = false;
    if (artifact.value.payload == .sink) {
        const expected_connection = artifact.value.payload.sink.connection;
        const connection = try self.connectorCurrent(expected_connection.object.object);
        changed = connection == null or connection.?.dropped or !std.meta.eql(connection.?.declaration.interpretation, expected_connection);
    }
    if (artifact.value.payload == .source) {
        const source = artifact.value.payload.source;
        const connection = try self.connectorCurrent(source.connection.object.object);
        const destination = try self.logRecord(source.destination.object.object);
        changed = connection == null or connection.?.dropped or !std.meta.eql(connection.?.declaration.interpretation, source.connection) or destination == null or destination.?.resulting == null or destination.?.resulting.?.stored.retired or !std.meta.eql(destination.?.resulting.?.stored.declaration.interpretation, source.destination);
    }
    const result: OwnedSourceMetadata = .{ .artifact = artifact, .value = .{ .state = state, .definition = artifact.value, .position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn }, .dependency_state = if (changed) .definition_changed else .current } };
    try check(current);
    return result;
}
pub fn resolveSource(self: *Self, allocator: std.mem.Allocator, selection: Connector.Selection, name: a.Name, policy: Policy) !?OwnedSourceMetadata {
    try self.requireInitialized();
    try name.validate();
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    const current = try self.guard(scratch.allocator(), policy, try self.schema(selection.namespace), null, .schema);
    try check(current);
    const candidate_name = try self.candidate(selection.namespace, name) orelse {
        try check(current);
        return null;
    };
    const state = try self.connectorCurrent(candidate_name.object) orelse {
        try check(current);
        return null;
    };
    if (state.dropped or state.declaration.kind != selection.kind or state.declaration.properties.namespace != selection.namespace or !std.meta.eql(state.declaration.properties.name, name)) {
        try check(current);
        return null;
    }
    return try self.inspectSource(allocator, state.declaration.interpretation, policy);
}
pub fn listSources(self: *Self, selection: Connector.Selection, cursor: ?Connector.Cursor, policy: Policy) !Connector.Page {
    try self.requireInitialized();
    const role: ?u64 = policy.effective_role orelse if (policy.subject == .signed) policy.subject.signed.claim.role else null;
    if (cursor) |value| if (value.after == 0 or value.principal != policy.subject.principal() or value.role != role or !std.meta.eql(value.selection, selection)) return error.InvalidCatalogCursor;
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    var required = try self.requirements(policy, try self.schema(selection.namespace), null, .schema);
    try check(try policy.make_guard(policy.context, scratch.allocator(), required, null));
    var result: Connector.Page = .{ .next = null, .position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn } };
    var after = if (cursor) |value| value.after else @as(u64, 0);
    var count: usize = 0;
    var examined: usize = 0;
    outer: while (examined < 32 and count < result.entries.len) {
        const batch = try self.store.tree().scan(self.store.root.objects, if (after != 0) try r.idKey(after) else null);
        for (batch.entries) |maybe| if (maybe) |item| {
            const target = try r.fromValue(r.Entry, self.allocator, item.value);
            try self.validateEntry(target, item.key);
            after = target.object;
            examined += 1;
            result.next = .{ .selection = selection, .principal = policy.subject.principal(), .role = role, .after = after };
            if (target.connector != null) if (try self.connectorCurrent(target.object)) |state| {
                if (!state.dropped and state.declaration.kind == selection.kind and state.declaration.properties.namespace == selection.namespace) {
                    const entry_required = try self.connectorRequirements(policy, state, .inspect);
                    const entry_guard = try policy.make_guard(policy.context, scratch.allocator(), entry_required, null);
                    if (check(entry_guard)) |_| {
                        required = try required.merge(entry_required);
                        result.entries[count] = state;
                        count += 1;
                    } else |err| switch (err) {
                        error.CatalogDenied, error.AccessDenied, error.Forbidden => {},
                        else => return err,
                    }
                }
            };
            if (count == result.entries.len or examined == 32) break :outer;
        };
        if (batch.next == null) {
            result.next = null;
            break;
        }
    }
    try check(try policy.make_guard(policy.context, scratch.allocator(), required, null));
    return result;
}

fn connectorConnection(self: *Self, expected: d.Definition, current: P.Guard) !Connector.Reason {
    const connection = try self.connectorCurrent(expected.object.object) orelse return .stale_definition;
    if (connection.dropped or connection.declaration.kind != .connection or !std.meta.eql(connection.declaration.interpretation, expected) or try self.pending(expected.object.object, current)) return .stale_definition;
    return .none;
}
fn connectorDependencies(self: *Self, payload: SourceArtifact.Source, current: P.Guard, reservation: ?d.Binding) !Connector.Reason {
    const connection = try self.connectorConnection(payload.connection, current);
    if (connection != .none) return connection;
    const log = try self.logRecord(payload.destination.object.object) orelse return .stale_definition;
    const destination = log.resulting orelse return .stale_definition;
    if (log.phase != .complete or destination.kind() != .stream or destination.stored.retired or !std.meta.eql(destination.stored.declaration.interpretation, payload.destination) or try self.pending(payload.destination.object.object, current)) return .stale_definition;
    var owned = try s.LogDeclaration.load(self.allocator, self.data_objects, destination.stored);
    defer owned.deinit();
    if (!std.meta.eql(try c.SourceBinding.columns(owned.definition.schema, owned.definition.configuration), payload.columns)) return error.SourceSchemaMismatch;
    if (try self.connectorWriter(payload.destination.object)) |writer| if (reservation == null or !std.meta.eql(writer.source, reservation.?.target) or !std.meta.eql(writer.operation, reservation.?.identity) or !std.meta.eql(writer.destination, payload.destination)) return .writer_conflict;
    return .none;
}
/// Pure validation against the current Catalog and native authorization graph.
/// No object ID, operation ID, registration, staging or reservation is created.
pub fn prepareSource(self: *Self, proposal: Connector.Proposal, policy: Policy) !Connector.Preview {
    try self.requireInitialized();
    const connection: c.DirectTableProtocol.Connection = .{ .scope = self.config().scope, .audience = self.config().audience, .branch = 1, .principal = policy.subject.principal(), .role = null };
    try proposal.validate(connection);
    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
    defer scratch.deinit();
    var required = try self.requirements(policy, try self.authorizationSchema(proposal.namespace), null, .create_table);
    required.selectable = proposal.owner;
    if (proposal.payload == .sink) {
        const upstream = try self.dependencySource(proposal.payload.sink.connection.object, policy, c.SourceAuthority.use);
        required = try required.merge(upstream.requirements);
    }
    if (proposal.payload == .source) {
        const source = proposal.payload.source;
        const upstream = try self.dependencySource(source.connection.object, policy, c.SourceAuthority.use);
        const destination = try self.dependencySource(source.destination.object, policy, c.LogAuthority.inspect | c.LogAuthority.append);
        required = try (try required.merge(upstream.requirements)).merge(destination.requirements);
    }
    const current = try policy.make_guard(policy.context, scratch.allocator(), required, null);
    try check(current);
    const reason: Connector.Reason = if (try self.namespacePending(proposal.namespace) != null) .object_conflict else if (!try self.available(proposal.namespace, proposal.name, 0, current)) .name_conflict else if (proposal.payload == .source) try self.connectorDependencies(proposal.payload.source, current, null) else if (proposal.payload == .sink) try self.connectorConnection(proposal.payload.sink.connection, current) else .none;
    try check(current);
    return .{ .position = .{ .partition = self.config().partition, .next_lsn = self.store.root.next_lsn }, .current = null, .reason = reason };
}
