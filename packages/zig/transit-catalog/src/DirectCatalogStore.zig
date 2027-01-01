//! Bounded immutable catalog directories whose roots are accepted by one control
//! partition. The Table partition remains its data/definition visibility owner.
const std = @import("std");
const c = @import("root.zig");
const p = c.protocol;
const d = p.DataLifecycle;
const s = c.storage;
const r = @import("DirectCatalogRecords.zig");
const pages = s.TreeStore.pages;
const Self = @This();
const Joined = @import("DirectTableTokens.zig");
const header_bytes = 40;

/// Process-local evidence from this owner's validated immutable log prefix.
/// This value owns all its fields. It is not a persisted checkpoint, a caller
/// snapshot, or authorization to skip initial recovery after owner replacement.
pub const RecoveryState = struct {
    root: r.Root,
    chain: [32]u8,
    table_tokens: ?Joined.Index = null,
    reconcile: bool = false,

    pub fn newerThan(self: RecoveryState, other: RecoveryState) bool {
        return self.reconcile or other.reconcile or self.root.next_lsn > other.root.next_lsn or
            Joined.generation(self.table_tokens) > Joined.generation(other.table_tokens);
    }
};
const CachedToken = struct { partition: u64, lsn: u64, state: c.DirectClientToken.Progress };
const CachedLog = struct { partition: u64, lsn: u64, log: c.DirectLog.Operation };

allocator: std.mem.Allocator,
log: s.TransitLog.Log,
objects: s.TransitObjectStore.ObjectStore,
index: s.TreeStore,
root: r.Root,
table_tokens: ?Joined.Index = null,
chain: [32]u8 = @splat(0),
recovery_required: bool = true,
lose_reply: bool = false,
recent_tokens: [64]?CachedToken = @splat(null),
recent_token_next: usize = 0,
recent_logs: [16]?CachedLog = @splat(null),
recent_log_next: usize = 0,

pub fn init(allocator: std.mem.Allocator, configuration: r.Configuration, log: s.TransitLog.Log, objects: s.TransitObjectStore.ObjectStore, resident_pages: usize) !Self {
    var value: Self = undefined;
    try value.initInPlace(allocator, configuration, log, objects, resident_pages);
    return value;
}

/// For owners with a stable destination, avoid copying the fixed caches
/// through the stack. Discard the uninitialized destination on error.
pub fn initInPlace(self: *Self, allocator: std.mem.Allocator, configuration: r.Configuration, log: s.TransitLog.Log, objects: s.TransitObjectStore.ObjectStore, resident_pages: usize) !void {
    const root = try r.Root.empty(configuration);
    self.* = .{ .allocator = allocator, .log = log, .objects = objects, .index = try s.TreeStore.init(allocator, objects, resident_pages), .root = root };
}

pub fn deinit(self: *Self) void {
    self.index.deinit();
    self.* = undefined;
}

pub fn tree(self: *Self) pages.Tree(s.TreeStore) {
    return .{ .store = &self.index };
}

pub fn ready(self: *Self) !void {
    if (self.recovery_required) return error.CatalogRecoveryRequired;
}

pub fn recover(self: *Self) !void {
    try self.recoverSince(null);
}

pub fn recoveryState(self: *Self) !RecoveryState {
    try self.ready();
    return .{ .root = self.root, .chain = self.chain, .table_tokens = self.table_tokens };
}

pub fn recoverSince(self: *Self, prior: ?RecoveryState) !void {
    return self.recoverSinceOptions(prior, false);
}

fn recoverSinceOptions(self: *Self, prior: ?RecoveryState, retain_cache: bool) !void {
    self.recovery_required = true;
    if (!retain_cache) {
        self.recent_tokens = @splat(null);
        self.recent_token_next = 0;
        self.recent_logs = @splat(null);
        self.recent_log_next = 0;
        self.index.clearCache();
    }
    errdefer {
        self.recent_tokens = @splat(null);
        self.recent_token_next = 0;
        self.recent_logs = @splat(null);
        self.recent_log_next = 0;
        self.index.clearCache();
    }
    const end = try self.log.tail(self.root.configuration.partition);
    if (end < self.root.next_lsn) return error.CatalogHistoryMissing;
    var next = try r.Root.empty(self.root.configuration);
    var chain: [32]u8 = @splat(0);
    if (prior) |known| {
        try known.root.validate();
        if (!std.meta.eql(known.root.configuration, self.root.configuration)) return error.InvalidDirectCatalogHistory;
        if (known.root.next_lsn > end) return error.CatalogHistoryMissing;
        if (known.root.next_lsn == 0) {
            if (!std.meta.eql(known.root, next) or !std.mem.eql(u8, &known.chain, &chain)) return error.InvalidDirectCatalogHistory;
        } else {
            // Recheck the accepted boundary before trusting this same-owner
            // prefix. A shortened log or a substituted boundary must fail.
            var anchor = try self.log.read(self.allocator, known.root.configuration.partition, known.root.next_lsn - 1, 1);
            defer anchor.deinit();
            if (anchor.frames.len != 1) return error.CatalogHistoryMissing;
            const frame = anchor.frames[0];
            const record = try decodeFrame(self.allocator, frame, known.root.configuration.partition, known.root.next_lsn - 1);
            if (!std.meta.eql(record.root, known.root) or !std.mem.eql(u8, &r.hash(frame.payload), &known.chain)) return error.InvalidDirectCatalogHistory;
            if (record.action == .client_token) self.cacheToken(known.root.configuration.partition, known.root.next_lsn - 1, record.action.client_token);
            if (record.action == .log) self.cacheLog(known.root.configuration.partition, known.root.next_lsn - 1, record.action.log);
        }
        next = known.root;
        chain = known.chain;
    }
    while (next.next_lsn < end) {
        var batch = try self.log.read(self.allocator, next.configuration.partition, next.next_lsn, 1);
        defer batch.deinit();
        if (batch.frames.len != 1) return error.CatalogHistoryMissing;
        const frame = batch.frames[0];
        const record = try decodeFrame(self.allocator, frame, next.configuration.partition, next.next_lsn);
        try successor(next, record.root);
        try self.operationTransition(next, record);
        if (!std.mem.eql(u8, &record.previous, &chain)) return error.InvalidDirectCatalogHistory;
        if (record.action == .client_token) self.cacheToken(next.configuration.partition, next.next_lsn, record.action.client_token);
        if (record.action == .log) self.cacheLog(next.configuration.partition, next.next_lsn, record.action.log);
        next = record.root;
        chain = r.hash(frame.payload);
    }
    for ([_]?pages.Reference{ next.schemas, next.schema_names, next.namespace_claims, next.namespace_pending, next.objects, next.names, next.operations, next.pending, next.native_allocations, next.dependents, next.dependencies, next.client_tokens, next.client_operations, next.client_pending, next.client_accounts, next.branches, next.branch_names, next.branch_owners, next.history_transactions, next.descriptor_definitions, next.source_writers, next.queue_transfer_sources, next.queue_transfer_pending, next.transaction_records, next.native_bindings }) |slot| if (slot) |reference| {
        _ = try self.index.load(reference);
    };
    self.root = next;
    self.chain = chain;
    self.table_tokens = if (prior) |known| known.table_tokens else null;
    self.recovery_required = false;
}

pub fn refresh(self: *Self) !void {
    return self.refreshSince(null);
}

pub fn refreshSince(self: *Self, prior: ?RecoveryState) !void {
    try self.ready();
    const current = try self.recoveryState();
    if (prior) |known| {
        if (known.reconcile or !std.meta.eql(known.root.configuration, self.root.configuration)) return error.CatalogRecoveryRequired;
        if (Joined.generation(known.table_tokens) > Joined.generation(self.table_tokens)) self.table_tokens = known.table_tokens;
    }
    const basis = if (prior) |known| (if (known.newerThan(current)) known else current) else current;
    if (try self.log.tail(self.root.configuration.partition) != self.root.next_lsn)
        try self.recoverSinceOptions(basis, true);
}

fn successor(before: r.Root, after: r.Root) !void {
    try after.validate();
    if (!std.meta.eql(before.configuration, after.configuration) or after.next_lsn != try std.math.add(u64, before.next_lsn, 1) or
        after.next_partition < before.next_partition) return error.InvalidDirectCatalogHistory;
}

fn encode(record: r.Record, output: []u8) ![]const u8 {
    if (output.len < header_bytes) return error.CatalogRecordTooLarge;
    output[0..8].* = "TCATLOG1".*;
    output[8..40].* = p.Growth.definition_bytes;
    var writer: std.Io.Writer = .fixed(output[header_bytes..]);
    try std.json.Stringify.value(record, .{}, &writer);
    return output[0 .. header_bytes + writer.end];
}

fn decode(allocator: std.mem.Allocator, bytes: []const u8, position: u64) !r.Record {
    if (bytes.len < header_bytes or bytes.len > r.max_record_bytes or !std.mem.eql(u8, bytes[0..8], "TCATLOG1")) return error.InvalidDirectCatalogHistory;
    if (!std.mem.eql(u8, bytes[8..40], &p.Growth.definition_bytes)) return error.IncompatibleDefinition;
    const parsed = try std.json.parseFromSlice(r.Record, allocator, bytes[header_bytes..], .{});
    defer parsed.deinit();
    try parsed.value.validate(position);
    return parsed.value;
}

/// Shared by recovery and retained-root traversal. The returned record owns all
/// fields; neither the WAL buffer nor the temporary JSON arena escapes.
pub fn decodeFrame(allocator: std.mem.Allocator, frame: s.TransitLog.Frame, partition: u64, position: u64) !r.Record {
    if (frame.header.partition_id != partition or frame.header.lsn != position or frame.header.kind != .catalog_ddl) return error.InvalidDirectCatalogHistory;
    const record = try decode(allocator, frame.payload, position);
    if (record.root.configuration.partition != partition) return error.InvalidDirectCatalogHistory;
    return record;
}

/// Caller stages all directories and supplies the final current authorization
/// fence. An uncertain append cannot be classified as rejected without recovery.
pub fn publish(self: *Self, next: r.Root, action: @FieldType(r.Record, "action"), guard: s.TablePartition.Guard) !void {
    try self.ready();
    try successor(self.root, next);
    const record: r.Record = .{ .definition = p.Growth.current_definition, .previous = self.chain, .root = next, .action = action };
    try record.validate(self.root.next_lsn);
    try self.operationTransition(self.root, record);
    var bytes: [r.max_record_bytes]u8 = undefined;
    const encoded = try encode(record, &bytes);
    const chain = r.hash(encoded);
    if (self.index.candidate != null) try self.index.flush();
    const fence = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    if (fence.writer_epoch == 0 or fence.policy_epoch == 0) return error.InvalidPartitionLease;
    const before_lsn = self.root.next_lsn;
    _ = self.log.append(next.configuration.partition, before_lsn, fence.writer_epoch, fence.policy_epoch, .catalog_ddl, encoded) catch |err| {
        self.recovery_required = true;
        return err;
    };
    self.root = next;
    self.chain = chain;
    if (action == .client_token) self.cacheToken(next.configuration.partition, before_lsn, action.client_token);
    if (action == .log) self.cacheLog(next.configuration.partition, before_lsn, action.log);
    if (self.lose_reply) return error.LostAcknowledgement;
}

fn cacheToken(self: *Self, partition: u64, lsn: u64, state: c.DirectClientToken.Progress) void {
    for (&self.recent_tokens) |*slot| if (slot.*) |*cached| {
        if (cached.partition == partition and cached.lsn == lsn) {
            cached.state = state;
            return;
        }
    };
    self.recent_tokens[self.recent_token_next] = .{ .partition = partition, .lsn = lsn, .state = state };
    self.recent_token_next = (self.recent_token_next + 1) % self.recent_tokens.len;
}

fn cacheLog(self: *Self, partition: u64, lsn: u64, log_op: c.DirectLog.Operation) void {
    for (&self.recent_logs) |*slot| if (slot.*) |*cached| {
        if (cached.partition == partition and cached.lsn == lsn) {
            cached.log = log_op;
            return;
        }
    };
    self.recent_logs[self.recent_log_next] = .{ .partition = partition, .lsn = lsn, .log = log_op };
    self.recent_log_next = (self.recent_log_next + 1) % self.recent_logs.len;
}

pub fn operation(self: *Self, binding: p.DataLifecycle.Binding) !?r.Operation {
    try self.ready();
    return self.operationAt(self.root, binding);
}

fn operationAt(self: *Self, basis: r.Root, binding: p.DataLifecycle.Binding) !?r.Operation {
    try binding.validate();
    if (!std.meta.eql(binding.identity.scope, basis.configuration.scope)) return error.DataIdentityConflict;
    const value = try self.tree().get(basis.operations, try r.operationKey(binding.identity)) orelse return null;
    if (value.len != 8) return error.InvalidDirectCatalogOperation;
    const at = std.mem.readInt(u64, value.data[0..8], .little);
    if (at >= basis.next_lsn) return error.InvalidDirectCatalogOperation;
    var batch = try self.log.read(self.allocator, basis.configuration.partition, at, 1);
    defer batch.deinit();
    if (batch.frames.len != 1 or batch.frames[0].header.lsn != at or batch.frames[0].header.partition_id != basis.configuration.partition or batch.frames[0].header.kind != .catalog_ddl) return error.CatalogHistoryMissing;
    const record = try decode(self.allocator, batch.frames[0].payload, at);
    if (record.action != .operation or !std.meta.eql(record.root.configuration, basis.configuration)) return error.InvalidDirectCatalogOperation;
    try record.action.operation.binding.requireSame(binding);
    return record.action.operation;
}

fn transactionRecordTransition(self: *Self, before: r.Root, record: r.Record) !void {
    const R = c.DirectTransactionRecord;
    const accepted = record.action.transaction_record;
    const key = accepted.transaction;
    const progress = try self.clientTokenAt(before, key) orelse return error.InvalidDirectCatalogTransition;
    try key.requireSame(progress.receipt.binding.key);
    if (progress.receipt.binding.intent != .transaction or !progress.pending or progress.cancel or
        progress.record == null or progress.record.?.format == c.DirectTransactionControl.format) return error.InvalidDirectCatalogTransition;
    const begin = progress.receipt.binding.intent.transaction.begin;
    const prior = try R.directory(self.allocator, &self.index, before.transaction_records, key);
    const after = try R.directory(self.allocator, &self.index, record.root.transaction_records, key);
    const old = try R.entry(self.allocator, &self.index, prior, accepted.entry.content);
    const next = try R.entry(self.allocator, &self.index, after, accepted.entry.content) orelse return error.InvalidDirectCatalogTransition;
    if (!std.meta.eql(next, accepted.entry)) return error.InvalidDirectCatalogTransition;
    if (old) |entry| {
        if (entry.ready or !next.ready or after.count != prior.count or after.bytes != prior.bytes or
            prior.pending == 0 or after.pending != prior.pending - 1) return error.InvalidDirectCatalogTransition;
    } else {
        if (next.ready or after.count != try std.math.add(u64, prior.count, 1) or
            after.pending != try std.math.add(u64, prior.pending, 1) or
            after.bytes != try std.math.add(u64, prior.bytes, try std.math.add(u64, next.content.bytes, R.metadata_charge))) return error.InvalidDirectCatalogTransition;
    }
    if (begin.mode == .read_only or after.bytes > begin.limits.workspace_bytes) return error.InvalidDirectCatalogTransition;
    var unchanged = record.root;
    unchanged.next_lsn = before.next_lsn;
    unchanged.transaction_records = before.transaction_records;
    if (!std.meta.eql(unchanged, before)) return error.InvalidDirectCatalogTransition;
}

fn operationTransition(self: *Self, before: r.Root, record: r.Record) !void {
    if (!std.meta.eql(before.native_bindings, record.root.native_bindings)) {
        if (record.action != .operation or record.action.operation.phase != .admitted or record.action.operation.binding.action != .create) return error.InvalidDirectCatalogTransition;
        const accepted = record.action.operation;
        if (try self.operationAt(before, accepted.binding) != null) return error.InvalidDirectCatalogTransition;
        var intent = try @import("DirectCatalogIntent.zig").load(self.allocator, self.objects, before.configuration, accepted.intent);
        defer intent.deinit();
        const kind = intent.value.intent.native_binding orelse return error.InvalidDirectCatalogTransition;
        const key = try r.nameKey(intent.value.intent.namespace, try .init(kind.name()));
        const encoded = try self.tree().get(record.root.native_bindings, key) orelse return error.InvalidDirectCatalogTransition;
        const selected = try r.fromValue(r.Name, self.allocator, encoded);
        if (selected.namespace != intent.value.intent.namespace or !std.meta.eql(selected.name, intent.value.intent.name) or selected.object != accepted.binding.target.object or !std.meta.eql(selected.reservation, accepted.binding.identity)) return error.InvalidDirectCatalogTransition;
    }

    if (record.action == .connector) return self.connectorTransition(before, record);
    if (!std.meta.eql(before.source_writers, record.root.source_writers) or before.source_operation_count != record.root.source_operation_count or before.source_reserved_bytes != record.root.source_reserved_bytes) return error.InvalidDirectCatalogTransition;
    if (record.action == .transaction_record) return self.transactionRecordTransition(before, record);
    if (!std.meta.eql(before.transaction_records, record.root.transaction_records)) return error.InvalidDirectCatalogTransition;
    if (record.action == .descriptor) return self.descriptorTransition(before, record);
    if (!std.meta.eql(before.descriptor_definitions, record.root.descriptor_definitions)) return error.InvalidDirectCatalogTransition;
    if (record.action == .client_token) return self.clientTokenTransition(before, record);
    if (!std.meta.eql(before.queue_transfer_sources, record.root.queue_transfer_sources) or !std.meta.eql(before.queue_transfer_pending, record.root.queue_transfer_pending)) return error.InvalidDirectCatalogTransition;
    if (!std.meta.eql(before.history_transactions, record.root.history_transactions)) return error.InvalidDirectCatalogTransition;
    if (!std.meta.eql(before.branches, record.root.branches) or !std.meta.eql(before.branch_names, record.root.branch_names) or !std.meta.eql(before.branch_owners, record.root.branch_owners)) return error.InvalidDirectCatalogTransition;
    if (!std.meta.eql(before.client_tokens, record.root.client_tokens) or before.client_token_count != record.root.client_token_count or !std.meta.eql(before.client_operations, record.root.client_operations) or !std.meta.eql(before.client_pending, record.root.client_pending) or !std.meta.eql(before.client_accounts, record.root.client_accounts)) return error.InvalidDirectCatalogTransition;
    if (record.action != .resource and !std.meta.eql(before.native_allocations, record.root.native_allocations)) return error.InvalidDirectCatalogTransition;
    if (record.action == .dependency) return self.dependencyTransition(before, record);
    if (record.action == .log) return self.logTransition(before, record);
    if (record.action != .operation and (!std.meta.eql(before.dependents, record.root.dependents) or !std.meta.eql(before.dependencies, record.root.dependencies))) return error.InvalidDirectCatalogTransition;
    if (record.action == .resource) return self.resourceTransition(before, record);
    if (record.action == .namespace) return self.namespaceTransition(before, record);
    if (record.action == .assertion) {
        const outcome = record.action.assertion;
        if (try self.assertionAt(before, outcome.binding) != null) return error.InvalidDirectCatalogTransition;
        var unchanged = record.root;
        unchanged.operations = before.operations;
        unchanged.next_lsn = before.next_lsn;
        if (!std.meta.eql(unchanged, before)) return error.InvalidDirectCatalogTransition;
        const result = try self.tree().get(record.root.operations, try r.operationKey(outcome.binding.identity())) orelse return error.InvalidDirectCatalogTransition;
        if (result.len != 8 or std.mem.readInt(u64, result.data[0..8], .little) != before.next_lsn) return error.InvalidDirectCatalogTransition;
        return;
    }
    if (record.action != .operation) return;
    const next = record.action.operation;
    const previous = try self.operationAt(before, next.binding);
    if (previous) |known| {
        if (!known.pending() or known.requires_settlement != next.requires_settlement or !std.meta.eql(known.intent, next.intent)) return error.InvalidDirectCatalogTransition;
        if (next.phase == known.phase) {
            if (next.dependency_steps != try std.math.add(u32, known.dependency_steps, 1) or next.protected_columns < known.protected_columns or next.protected_columns > known.protected_columns + 1) return error.InvalidDirectCatalogTransition;
            if (known.closing) |close| if (!std.meta.eql(next.closing, @as(?r.Closure, close)) or next.protected_columns != known.protected_columns) return error.InvalidDirectCatalogTransition;
            if (next.dependency_change) |change| {
                if ((!change.remove and (next.protected_columns != known.protected_columns + 1 or next.closing != null)) or (change.remove and next.closing == null)) return error.InvalidDirectCatalogTransition;
                try self.tableDependencyTransition(before, record.root, change);
            } else if (next.protected_columns != known.protected_columns or !std.meta.eql(before.dependents, record.root.dependents) or !std.meta.eql(before.dependencies, record.root.dependencies)) return error.InvalidDirectCatalogTransition;
            if (known.closing == null) {
                if (next.cleanup_after != null) return error.InvalidDirectCatalogTransition;
            } else {
                const prefix = try c.DirectDependency.dependentKey(next.binding.target);
                const scanned = (try self.tree().scan(before.dependencies, known.cleanup_after orelse try pages.Key.init(&prefix))).entries[0] orelse return error.InvalidDirectCatalogTransition;
                if (!std.meta.eql(next.cleanup_after, @as(?pages.Key, scanned.key))) return error.InvalidDirectCatalogTransition;
                if (next.dependency_change) |change| if (!std.meta.eql(scanned.key, try change.edge.reverseKey())) return error.InvalidDirectCatalogTransition;
            }
        } else {
            if (next.phase == .admitted or (next.phase == .ready and known.phase != .admitted) or next.dependency_steps != known.dependency_steps or next.protected_columns != known.protected_columns or next.dependency_change != null or !std.meta.eql(before.dependents, record.root.dependents) or !std.meta.eql(before.dependencies, record.root.dependencies)) return error.InvalidDirectCatalogTransition;
            if (known.closing) |close| if (next.phase != close.phase or next.reason != close.reason) return error.InvalidDirectCatalogTransition;
        }
    } else {
        if ((next.phase != .admitted and next.phase != .rejected) or next.dependency_steps != 0 or next.closing != null or !std.meta.eql(before.dependents, record.root.dependents) or !std.meta.eql(before.dependencies, record.root.dependencies)) return error.InvalidDirectCatalogTransition;
    }
    const result = try self.tree().get(record.root.operations, try r.operationKey(next.binding.identity)) orelse return error.InvalidDirectCatalogTransition;
    if (result.len != 8 or std.mem.readInt(u64, result.data[0..8], .little) != before.next_lsn) return error.InvalidDirectCatalogTransition;
    const object_key = try r.idKey(next.binding.target.object);
    const after_pending = try self.tree().get(record.root.pending, object_key);
    if (next.pending()) {
        const pending_identity = try r.fromValue(p.DataLifecycle.Operation, self.allocator, after_pending orelse return error.InvalidDirectCatalogTransition);
        if (!std.meta.eql(pending_identity, next.binding.identity)) return error.InvalidDirectCatalogTransition;
        const value = try self.tree().get(record.root.objects, object_key) orelse return error.InvalidDirectCatalogTransition;
        const target = try r.fromValue(r.Entry, self.allocator, value);
        try target.validate(before.configuration);
        if (target.resource != null or target.log != null or target.descriptor != null or target.connector != null) return error.InvalidDirectCatalogTransition;
        if (next.binding.action == .create) {
            if ((next.phase == .ready) != (target.seed != null)) return error.InvalidDirectCatalogTransition;
            if (next.phase == .ready and previous.?.phase != .ready) {
                const earlier = try self.tree().get(before.objects, object_key) orelse return error.InvalidDirectCatalogTransition;
                const allocated = try r.fromValue(r.Entry, self.allocator, earlier);
                if (allocated.seed != null or allocated.object != target.object or allocated.partition != target.partition) return error.InvalidDirectCatalogTransition;
            }
        }
    } else {
        const before_pending = try self.tree().get(before.pending, object_key);
        const owns = if (before_pending) |value| std.meta.eql(try r.fromValue(p.DataLifecycle.Operation, self.allocator, value), next.binding.identity) else false;
        if (owns) {
            if (after_pending != null) return error.InvalidDirectCatalogTransition;
        } else if (!std.meta.eql(before_pending, after_pending)) return error.InvalidDirectCatalogTransition;
    }
}

fn tableDependencyTransition(self: *Self, before: r.Root, after: r.Root, change: r.DependencyChange) !void {
    const edge = change.edge;
    const forward = try edge.forwardKey();
    const reverse = try edge.reverseKey();
    const previous = try self.tree().get(before.dependents, forward);
    if (!std.meta.eql(previous, try self.tree().get(before.dependencies, reverse))) return error.InvalidDirectCatalogTransition;
    if (change.remove != (previous != null)) return error.InvalidDirectCatalogTransition;
    if (previous) |value| if (!std.meta.eql(edge, try r.fromValue(c.DirectDependency.Edge, self.allocator, value))) return error.InvalidDirectCatalogTransition;
    const expected: ?pages.Value = if (change.remove) null else try r.pageValue(edge);
    if (!std.meta.eql(expected, try self.tree().get(after.dependents, forward)) or !std.meta.eql(expected, try self.tree().get(after.dependencies, reverse))) return error.InvalidDirectCatalogTransition;
}

pub fn clientToken(self: *Self, key: c.DirectClientToken.Key) !?c.DirectClientToken.Receipt {
    const state = try self.clientTokenState(key) orelse return null;
    return state.receipt;
}
/// Domain-owned publication discovery by original identity. Generic callers keep
/// exact connection checks in clientTokenState; this helper is not a wire action.
pub fn clientTokenIdentity(self: *Self, key: c.DirectClientToken.Key) !?c.DirectClientToken.Progress {
    try self.ready();
    try key.validate();
    if (!key.connection.matches(self.root.configuration)) return error.DataIdentityConflict;
    const digest = try key.digest();
    const value = try self.tree().get(self.root.client_tokens, try pages.Key.init(&digest)) orelse return Joined.lookup(self, digest);
    const state = try self.tokenRecord(self.root, value);
    if (!std.mem.eql(u8, &digest, &try state.receipt.binding.key.digest())) return error.DataIdentityConflict;
    return state;
}
pub fn clientTokenState(self: *Self, key: c.DirectClientToken.Key) !?c.DirectClientToken.Progress {
    try self.ready();
    if (try self.clientTokenAt(self.root, key)) |state| return state;
    const state = try Joined.lookup(self, try key.digest()) orelse return null;
    try key.requireSame(state.receipt.binding.key);
    return state;
}
/// Internal graph/publication resolution. The caller enforces the published
/// destination's policy; this does not expose original-token discovery publicly.
pub fn clientTokenDigest(self: *Self, digest: [32]u8) !?c.DirectClientToken.Progress {
    try self.ready();
    const value = try self.tree().get(self.root.client_tokens, try pages.Key.init(&digest)) orelse return Joined.lookup(self, digest);
    const state = try self.tokenRecord(self.root, value);
    if (!std.mem.eql(u8, &digest, &try state.receipt.binding.key.digest())) return error.DataIdentityConflict;
    return state;
}
fn tokenRecord(self: *Self, basis: r.Root, value: pages.Value) !c.DirectClientToken.Progress {
    if (value.len != 8) return error.InvalidClientToken;
    const at = std.mem.readInt(u64, value.data[0..8], .little);
    if (at == 0 or at >= basis.next_lsn) return error.InvalidClientToken;
    for (&self.recent_tokens) |*slot| if (slot.*) |*cached| {
        if (cached.partition == basis.configuration.partition and cached.lsn == at) return cached.state;
    };
    return self.loadTokenRecord(basis.configuration, at);
}
noinline fn loadTokenRecord(self: *Self, configuration: r.Configuration, at: u64) !c.DirectClientToken.Progress {
    var batch = try self.log.read(self.allocator, configuration.partition, at, 1);
    defer batch.deinit();
    if (batch.frames.len != 1) return error.CatalogHistoryMissing;
    const record = try decodeFrame(self.allocator, batch.frames[0], configuration.partition, at);
    if (record.action != .client_token or !std.meta.eql(record.root.configuration, configuration)) return error.InvalidClientToken;
    self.cacheToken(configuration.partition, at, record.action.client_token);
    return record.action.client_token;
}
fn tokenFromIndexValue(self: *Self, basis: r.Root, value: pages.Value) !c.DirectClientToken.Progress {
    if (value.len != 32) return error.InvalidClientToken;
    const token_lsn = try self.tree().get(basis.client_tokens, try pages.Key.init(value.data[0..32])) orelse return error.InvalidClientToken;
    const state = try self.tokenRecord(basis, token_lsn);
    if (!std.mem.eql(u8, &try state.receipt.binding.key.digest(), value.data[0..32])) return error.InvalidClientToken;
    return state;
}
fn clientTokenAt(self: *Self, basis: r.Root, key: c.DirectClientToken.Key) !?c.DirectClientToken.Progress {
    try key.validate();
    if (!key.connection.matches(basis.configuration)) return error.DataIdentityConflict;
    const value = try self.tree().get(basis.client_tokens, try pages.Key.init(&try key.digest())) orelse return null;
    const state = try self.tokenRecord(basis, value);
    try key.requireSame(state.receipt.binding.key);
    return state;
}
pub fn clientOperation(self: *Self, scope: c.DirectRecord.Scope, id: u64) !?c.DirectClientToken.Progress {
    try self.ready();
    const key = try c.DirectClientToken.accountKey(scope, id);
    const state = if (try self.tree().get(self.root.client_operations, key)) |value|
        try self.tokenFromIndexValue(self.root, value)
    else if (self.table_tokens) |index|
        try Joined.byValue(self, try self.tree().get(index.operations, key) orelse return null)
    else
        return null;
    if (state.id() != id or !std.meta.eql(state.receipt.binding.key.scope(), scope)) return error.DataIdentityConflict;
    return state;
}
pub fn clientPage(self: *Self, selection: c.DirectClientToken.Selection) !c.DirectClientToken.Page {
    try self.ready();
    var result: c.DirectClientToken.Page = .{};
    const after = try c.DirectClientToken.accountKey(selection.scope, selection.after orelse 0);
    const prefix = try c.DirectClientToken.accountPrefix(selection.scope);
    // Both sources are ordered by the same account key. Read at most one
    // page from each and resume strictly after the last disclosed ID.
    const catalog = try self.tree().scan(if (selection.pending) self.root.client_pending else self.root.client_operations, after);
    const tables = if (!selection.pending and self.table_tokens != null)
        try self.tree().scan(self.table_tokens.?.operations, after)
    else
        pages.Slice{};
    var a: usize = 0;
    var b: usize = 0;
    for (&result.entries) |*slot| {
        const left = catalog.entries[a];
        const right = tables.entries[b];
        if (left == null and right == null) break;
        const order = if (left == null) std.math.Order.gt else if (right == null) std.math.Order.lt else std.mem.order(u8, left.?.key.slice(), right.?.key.slice());
        if (order == .eq) return error.InvalidClientToken;
        const entry = if (order == .lt) left.? else right.?;
        if (entry.key.len != 32) return error.InvalidClientToken;
        if (!std.mem.eql(u8, entry.key.data[0..24], &prefix)) break;
        const state = if (order == .lt) try self.tokenFromIndexValue(self.root, entry.value) else try Joined.byValue(self, entry.value);
        if (!std.meta.eql(state.receipt.binding.key.scope(), selection.scope) or
            state.id() != std.mem.readInt(u64, entry.key.data[24..32], .big) or
            (selection.pending and !state.pending)) return error.InvalidClientToken;
        slot.* = state;
        if (order == .lt) a += 1 else b += 1;
    }
    if (a + b == result.entries.len and (catalog.next != null or tables.next != null or
        (a < catalog.entries.len and catalog.entries[a] != null) or (b < tables.entries.len and tables.entries[b] != null)))
        result.next = result.entries[a + b - 1].?.id();
    return result;
}

pub fn totalTokens(self: *Self) !u64 {
    return std.math.add(u64, self.root.client_token_count, Joined.generation(self.table_tokens));
}

pub fn clientUsage(self: *Self, basis: r.Root, key: c.DirectClientToken.Key) !?c.DirectClientToken.Usage {
    const catalog = try self.catalogUsage(basis, key);
    const tables = try Joined.usage(self, key) orelse return catalog;
    var total = catalog orelse return tables;
    if (!std.meta.eql(total.limits, tables.limits)) return error.ClientBudgetConflict;
    total.operations = try std.math.add(u64, total.operations, tables.operations);
    total.bytes = try std.math.add(u64, total.bytes, tables.bytes);
    if (total.operations > total.limits.operations or total.bytes > total.limits.bytes) return error.ClientTokenCapacity;
    return total;
}

fn catalogUsage(self: *Self, basis: r.Root, key: c.DirectClientToken.Key) !?c.DirectClientToken.Usage {
    const value = try self.tree().get(basis.client_accounts, try c.DirectClientToken.usageKey(key)) orelse return null;
    return try r.fromValue(c.DirectClientToken.Usage, self.allocator, value);
}
pub fn clientIndices(self: *Self, next: *r.Root, state: c.DirectClientToken.Progress) !void {
    const key = state.receipt.binding.key;
    if (state.receipt.binding.intent == .branch) try self.branchIndices(next, state);
    if (queueTransfer(state)) try self.queueTransferIndices(next, state);
    const prior = try self.clientTokenAt(self.root, key);
    if (state.receipt.binding.intent == .history) {
        if (state.receipt.binding.intent.history.common) |common| {
            const owner = try r.operationKey(common.cut.transaction);
            const previous = try self.tree().get(next.history_transactions, owner);
            const digest = try pages.Value.init(&try key.digest());
            if (prior == null) {
                if (previous != null) return error.HistoricalRetentionPending;
                next.history_transactions = try self.tree().put(next.history_transactions, owner, digest);
            } else if (prior.?.pending and !state.pending) {
                if (!std.meta.eql(previous, @as(?pages.Value, digest))) return error.InvalidHistoricalState;
                next.history_transactions = try self.tree().remove(next.history_transactions, owner);
            }
        }
    }
    const usage = (try self.catalogUsage(self.root, key)) orelse c.DirectClientToken.Usage.initial(state.receipt.binding.budget.limits);
    const updated = try usage.transition(prior, state);
    if (prior == null or !std.meta.eql(updated, usage)) {
        next.client_accounts = try self.tree().put(next.client_accounts, try c.DirectClientToken.usageKey(key), try r.pageValue(updated));
    }
    var at: [8]u8 = undefined;
    std.mem.writeInt(u64, &at, self.root.next_lsn, .little);
    const value = try pages.Value.init(&at);
    const digest = try state.receipt.binding.key.digest();
    next.client_tokens = try self.tree().put(next.client_tokens, try pages.Key.init(&digest), value);
    const ordered = try c.DirectClientToken.accountKey(state.receipt.binding.key.scope(), state.id());
    const digest_value = try pages.Value.init(&digest);
    if (prior == null) {
        next.client_operations = try self.tree().put(next.client_operations, ordered, digest_value);
    }
    if (prior == null or prior.?.pending != state.pending) {
        next.client_pending = if (state.pending) try self.tree().put(next.client_pending, ordered, digest_value) else try self.tree().remove(next.client_pending, ordered);
    }
}
fn clientTokenTransition(self: *Self, before: r.Root, record: r.Record) !void {
    const accepted = record.action.client_token;
    if (accepted.receipt.binding.intent == .transaction and accepted.receipt.binding.intent.transaction.purpose == .source_capture) {
        const plan = try c.DirectSourcePublication.load(self.allocator, self.objects, accepted.receipt.binding.intent.transaction.purpose.source_capture);
        try plan.requireProgress(self.allocator, self.objects, accepted);
        const candidate = (try self.clientTokenAt(before, plan.candidate)) orelse return error.InvalidSourcePublication;
        const capture = candidate.capture orelse return error.InvalidSourcePublication;
        if (capture.phase != .publishing or capture.publication == null or !std.meta.eql(capture.publication.?, plan)) return error.InvalidSourcePublication;
    }
    const key = accepted.receipt.binding.key;
    const prior = try self.clientTokenAt(before, key);
    if (prior) |old| {
        if (!std.meta.eql(old.receipt, accepted.receipt) or (!old.pending and accepted.pending) or
            (old.cancel and !accepted.cancel) or record.root.client_token_count != before.client_token_count) return error.InvalidDirectCatalogTransition;
        if (old.capture) |capture| {
            try c.DirectSourceCapture.State.transition(capture, accepted.capture orelse return error.InvalidSourceCaptureTransition);
        } else if (accepted.capture != null) return error.InvalidSourceCaptureTransition;
        if (old.source) |source| {
            try c.DirectDocumentSource.State.transition(source, accepted.source orelse return error.InvalidDocumentSourceTransition);
        } else if (accepted.source != null) return error.InvalidDocumentSourceTransition;
        if (old.original) |original| {
            const next = accepted.original orelse return error.InvalidDirectCatalogTransition;
            try c.DirectOwnedRecord.State.transition(original, next);
            if (original.phase == .closed) return error.InvalidDirectCatalogTransition;
            if (next.phase == .closed and original.phase == .attached and
                (old.pending or old.record == null or old.record.?.format != c.DirectProgressRecord.format or old.staged != null)) return error.InvalidDirectCatalogTransition;
        } else if (accepted.original != null) return error.InvalidDirectCatalogTransition;
        if (accepted.staged) |staged| {
            if (!std.meta.eql(staged.expected, old.revision) or !std.meta.eql(old.record, accepted.record) or
                old.pending != accepted.pending or old.cancel != accepted.cancel) return error.InvalidDirectCatalogTransition;
        } else if (accepted.record) |reference| if (reference.format == c.DirectProgressRecord.format) {
            if (!std.meta.eql(old.record, accepted.record)) {
                const staged = old.staged orelse return error.InvalidDirectCatalogTransition;
                if (!std.meta.eql(reference, staged.reference) or accepted.pending != staged.pending or accepted.cancel != staged.cancel)
                    return error.InvalidDirectCatalogTransition;
            } else if (old.pending != accepted.pending or old.cancel != accepted.cancel or old.staged != null) return error.InvalidDirectCatalogTransition;
        };
    } else {
        var initial = c.DirectClientToken.Progress.initial(accepted.receipt);
        if (accepted.capture) |capture| initial.capture = c.DirectSourceCapture.State.initial(capture.descriptor);
        if (accepted.source) |source| initial.source = c.DirectDocumentSource.State.initial(source.descriptor);
        if (!std.meta.eql(accepted, initial) or
            record.root.client_token_count != try std.math.add(u64, before.client_token_count, 1)) return error.InvalidDirectCatalogTransition;
        if (accepted.receipt.coordination) |partition| {
            const transaction = accepted.receipt.binding.intent.transaction;
            if (partition != before.next_partition or record.root.next_partition != try std.math.add(u64, before.next_partition, 1) or
                transaction.begin.catalog.partition != before.configuration.partition or
                transaction.begin.catalog.next_lsn > before.next_lsn)
                return error.InvalidDirectCatalogTransition;
            if (transaction.begin.catalog.next_lsn != before.next_lsn) {
                // Only an exact, already durable protected reservation can
                // retain an earlier selection after unrelated publication.
                if (transaction.purpose == .interactive) return error.InvalidDirectCatalogTransition;
                const saved = try c.OperationBinding.lookupTransaction(self.allocator, self.objects, transaction.identity()) orelse return error.InvalidDirectCatalogTransition;
                if (!std.meta.eql(saved.reference, transaction) or !std.mem.eql(u8, &saved.token, &try key.digest())) return error.InvalidDirectCatalogTransition;
            }
        }
    }
    if (accepted.receipt.binding.intent == .history) {
        const state = try c.DirectHistory.State.load(self.allocator, self.objects, accepted);
        if (prior) |old| {
            try c.DirectHistory.State.transition(try c.DirectHistory.State.load(self.allocator, self.objects, old), state);
        } else if (!std.meta.eql(state, c.DirectHistory.State.initial())) return error.InvalidHistoricalTransition;
    }
    var unchanged = record.root;
    try self.historyTransition(before, record, prior);
    unchanged.history_transactions = before.history_transactions;
    try self.branchTransition(before, record);
    try self.queueTransferTransition(before, record);
    if (queueTransfer(accepted)) {
        unchanged.queue_transfer_sources = before.queue_transfer_sources;
        unchanged.queue_transfer_pending = before.queue_transfer_pending;
    }
    if (accepted.receipt.binding.intent == .branch) {
        unchanged.branches = before.branches;
        unchanged.branch_names = before.branch_names;
        unchanged.branch_owners = before.branch_owners;
    }
    unchanged.next_lsn = before.next_lsn;
    unchanged.client_tokens = before.client_tokens;
    unchanged.client_token_count = before.client_token_count;
    unchanged.client_operations = before.client_operations;
    unchanged.client_pending = before.client_pending;
    unchanged.client_accounts = before.client_accounts;
    if (prior == null and accepted.receipt.coordination != null) unchanged.next_partition = before.next_partition;
    const usage = (try self.catalogUsage(before, key)) orelse c.DirectClientToken.Usage.initial(accepted.receipt.binding.budget.limits);
    const after_usage = try self.catalogUsage(record.root, key) orelse return error.InvalidDirectCatalogTransition;
    if (!std.meta.eql(try usage.transition(prior, accepted), after_usage)) return error.InvalidDirectCatalogTransition;
    if (!std.meta.eql(unchanged, before)) return error.InvalidDirectCatalogTransition;
    const expected = before.next_lsn;
    const digest = try key.digest();
    const value = try self.tree().get(record.root.client_tokens, try pages.Key.init(&digest)) orelse return error.InvalidDirectCatalogTransition;
    if (value.len != 8 or std.mem.readInt(u64, value.data[0..8], .little) != expected) return error.InvalidDirectCatalogTransition;
    const ordered = try c.DirectClientToken.accountKey(key.scope(), accepted.id());
    const digest_value = try pages.Value.init(&digest);
    if (prior == null and try self.tree().get(before.client_operations, ordered) != null) return error.InvalidDirectCatalogTransition;
    if (prior != null and !std.meta.eql(record.root.client_operations, before.client_operations)) return error.InvalidDirectCatalogTransition;
    if (!std.meta.eql(digest_value, try self.tree().get(record.root.client_operations, ordered) orelse return error.InvalidDirectCatalogTransition)) return error.InvalidDirectCatalogTransition;
    if (prior != null and prior.?.pending == accepted.pending and !std.meta.eql(record.root.client_pending, before.client_pending)) return error.InvalidDirectCatalogTransition;
    const pending_value = try self.tree().get(record.root.client_pending, ordered);
    if (accepted.pending) {
        if (!std.meta.eql(digest_value, pending_value orelse return error.InvalidDirectCatalogTransition)) return error.InvalidDirectCatalogTransition;
    } else if (pending_value != null) return error.InvalidDirectCatalogTransition;
}

/// A single pending transfer owns a transaction's original retention. The
/// reservation changes atomically with the original history token's state.
fn historyTransition(self: *Self, before: r.Root, record: r.Record, prior: ?c.DirectClientToken.Progress) !void {
    const accepted = record.action.client_token;
    const common = if (accepted.receipt.binding.intent == .history) accepted.receipt.binding.intent.history.common else null;
    if (common) |selected| {
        const key = try r.operationKey(selected.cut.transaction);
        const previous = try self.tree().get(before.history_transactions, key);
        const digest = try pages.Value.init(&try accepted.receipt.binding.key.digest());
        const next = try self.tree().get(record.root.history_transactions, key);
        if (prior == null) {
            if (previous != null or !std.meta.eql(next, @as(?pages.Value, digest))) return error.InvalidDirectCatalogTransition;
            return;
        }
        if (prior.?.pending and !accepted.pending) {
            if (!std.meta.eql(previous, @as(?pages.Value, digest)) or next != null) return error.InvalidDirectCatalogTransition;
            return;
        }
    }
    if (!std.meta.eql(before.history_transactions, record.root.history_transactions)) return error.InvalidDirectCatalogTransition;
}

pub fn historyTransferPending(self: *Self, owner: d.Operation) !bool {
    const value = try self.tree().get(self.root.history_transactions, try r.operationKey(owner)) orelse return false;
    const progress = try self.tokenFromIndexValue(self.root, value);
    if (progress.receipt.binding.intent != .history or !progress.pending) return error.InvalidHistoricalState;
    const common = progress.receipt.binding.intent.history.common orelse return error.InvalidHistoricalState;
    if (!std.meta.eql(common.cut.transaction, owner)) return error.InvalidHistoricalState;
    return true;
}
pub fn requireNoHistoryTransfer(self: *Self, owner: d.Operation) !void {
    if (try self.historyTransferPending(owner)) return error.HistoricalRetentionPending;
}

pub fn resourceRecord(self: *Self, at: u64) !c.DirectResource.Operation {
    try self.ready();
    return self.resourceRecordAt(self.root, at);
}
fn resourceRecordAt(self: *Self, basis: r.Root, at: u64) !c.DirectResource.Operation {
    if (at == 0 or at >= basis.next_lsn) return error.InvalidDirectCatalogOperation;
    var batch = try self.log.read(self.allocator, basis.configuration.partition, at, 1);
    defer batch.deinit();
    if (batch.frames.len != 1 or batch.frames[0].header.lsn != at or batch.frames[0].header.partition_id != basis.configuration.partition or batch.frames[0].header.kind != .catalog_ddl) return error.CatalogHistoryMissing;
    const record = try decode(self.allocator, batch.frames[0].payload, at);
    if (record.action != .resource) return error.DataIdentityConflict;
    if (!std.meta.eql(record.root.configuration, basis.configuration)) return error.InvalidDirectCatalogOperation;
    return record.action.resource;
}
pub fn resourceOperation(self: *Self, binding: c.DirectResource.Binding) !?c.DirectResource.Operation {
    try self.ready();
    return self.resourceAt(self.root, binding);
}
fn resourceAt(self: *Self, basis: r.Root, binding: c.DirectResource.Binding) !?c.DirectResource.Operation {
    try binding.validate();
    if (!binding.connection.matches(basis.configuration)) return error.DataIdentityConflict;
    const value = try self.tree().get(basis.operations, try r.operationKey(binding.identity())) orelse return null;
    if (value.len != 8) return error.InvalidDirectCatalogOperation;
    const outcome = try self.resourceRecordAt(basis, std.mem.readInt(u64, value.data[0..8], .little));
    try outcome.binding.requireSame(binding);
    return outcome;
}
fn resourceTransition(self: *Self, before: r.Root, record: r.Record) !void {
    const next = record.action.resource;
    const previous = try self.resourceAt(before, next.binding);
    if (previous) |known| {
        if (!known.pending() or next.phase == .admitted) return error.InvalidDirectCatalogTransition;
        if (next.phase == .allocated and (known.phase != .prepared or next.binding.action != .create)) return error.InvalidDirectCatalogTransition;
        if (next.phase == .prepared and (known.phase != .admitted or next.binding.action != .create)) return error.InvalidDirectCatalogTransition;
        if (known.allocation != null and !std.meta.eql(known.allocation, next.allocation)) return error.InvalidDirectCatalogTransition;
        if (next.phase == .complete and next.binding.action == .create and known.phase != .allocated) return error.InvalidDirectCatalogTransition;
        if (known.resulting != null and next.phase != .complete and !std.meta.eql(known.resulting, next.resulting)) return error.InvalidDirectCatalogTransition;
        if (next.phase == .complete) {
            if (next.binding.action == .create) {
                if (!std.meta.eql(known.resulting, next.resulting)) return error.InvalidDirectCatalogTransition;
            } else {
                var expected = known.resulting orelse return error.InvalidDirectCatalogTransition;
                expected.revision = try std.math.add(u64, expected.revision, 1);
                if (next.binding.action == .rename) expected.name = next.binding.action.rename;
                if (!std.meta.eql(expected, next.resulting.?)) return error.InvalidDirectCatalogTransition;
            }
        }
    } else if (next.phase != .admitted and next.phase != .rejected and next.phase != .cancelled) return error.InvalidDirectCatalogTransition;
    if (previous == null and next.phase == .admitted and next.binding.action != .create) {
        const key = try r.idKey(next.binding.object.object);
        const entry = try r.fromValue(r.Entry, self.allocator, try self.tree().get(before.objects, key) orelse return error.InvalidDirectCatalogTransition);
        const at = entry.resource orelse return error.InvalidDirectCatalogTransition;
        const current = try self.resourceRecordAt(before, at);
        if (current.phase != .complete or current.retired or !std.meta.eql(current.resulting, next.resulting) or !std.meta.eql(try current.resulting.?.interpretation(self.allocator), next.binding.expected.?)) return error.InvalidDirectCatalogTransition;
    }
    var unchanged = record.root;
    unchanged.next_lsn = before.next_lsn;
    unchanged.operations = before.operations;
    unchanged.pending = before.pending;
    unchanged.objects = before.objects;
    unchanged.names = before.names;
    unchanged.native_allocations = before.native_allocations;
    if (!std.meta.eql(unchanged, before)) return error.InvalidDirectCatalogTransition;
    const allocation_key = try r.principalKey(next.binding.connection.principal);
    const before_allocation = try self.tree().get(before.native_allocations, allocation_key);
    const after_allocation = try self.tree().get(record.root.native_allocations, allocation_key);
    if (next.phase == .prepared) {
        if (before_allocation != null or !std.meta.eql(after_allocation, @as(?pages.Value, try r.pageValue(next.binding.identity())))) return error.InvalidDirectCatalogTransition;
    } else if (previous != null and previous.?.phase == .prepared) {
        if (!std.meta.eql(before_allocation, @as(?pages.Value, try r.pageValue(next.binding.identity()))) or after_allocation != null) return error.InvalidDirectCatalogTransition;
    } else if (!std.meta.eql(record.root.native_allocations, before.native_allocations)) return error.InvalidDirectCatalogTransition;
    const receipt_value = try self.tree().get(record.root.operations, try r.operationKey(next.binding.identity())) orelse return error.InvalidDirectCatalogTransition;
    if (receipt_value.len != 8 or std.mem.readInt(u64, receipt_value.data[0..8], .little) != before.next_lsn) return error.InvalidDirectCatalogTransition;
    const id = try r.idKey(next.binding.object.object);
    const after_pending = try self.tree().get(record.root.pending, id);
    if (next.pending()) {
        const identity = try r.fromValue(p.DataLifecycle.Operation, self.allocator, after_pending orelse return error.InvalidDirectCatalogTransition);
        if (!std.meta.eql(identity, next.binding.identity())) return error.InvalidDirectCatalogTransition;
    } else if (previous != null) {
        if (after_pending != null) return error.InvalidDirectCatalogTransition;
    } else if (!std.meta.eql(after_pending, try self.tree().get(before.pending, id))) return error.InvalidDirectCatalogTransition;
    const updates_object = if (next.binding.action == .create) next.phase == .admitted or previous != null else next.phase == .complete;
    if (updates_object) {
        const target = try r.fromValue(r.Entry, self.allocator, try self.tree().get(record.root.objects, id) orelse return error.InvalidDirectCatalogTransition);
        const expected: r.Entry = .{ .object = next.binding.object.object, .partition = 0, .seed = null, .resource = before.next_lsn, .log = null, .descriptor = null, .connector = null };
        if (!std.meta.eql(expected, target)) return error.InvalidDirectCatalogTransition;
        if (previous == null and try self.tree().get(before.objects, id) != null) return error.InvalidDirectCatalogTransition;
    } else if (!std.meta.eql(before.objects, record.root.objects)) return error.InvalidDirectCatalogTransition;
    if (next.phase == .admitted and next.binding.action != .drop) {
        const namespace = if (next.binding.action == .create) next.binding.action.create.namespace else next.resulting.?.namespace;
        const name = if (next.binding.action == .create) next.binding.action.create.name else next.binding.action.rename;
        const expected: r.Name = .{ .namespace = namespace, .name = name, .object = next.binding.object.object, .reservation = next.binding.identity() };
        const found = try r.fromValue(r.Name, self.allocator, try self.tree().get(record.root.names, try r.nameKey(namespace, name)) orelse return error.InvalidDirectCatalogTransition);
        if (!std.meta.eql(expected, found)) return error.InvalidDirectCatalogTransition;
    } else if (!std.meta.eql(before.names, record.root.names)) return error.InvalidDirectCatalogTransition;
}

pub fn namespaceOperation(self: *Self, binding: c.DirectNamespace.Binding) !?c.DirectNamespace.Operation {
    try self.ready();
    return self.namespaceAt(self.root, binding);
}

pub fn logRecord(self: *Self, at: u64) !c.DirectLog.Operation {
    try self.ready();
    return self.logRecordAt(self.root, at);
}
fn logRecordAt(self: *Self, basis: r.Root, at: u64) !c.DirectLog.Operation {
    if (at == 0 or at >= basis.next_lsn) return error.InvalidLogCatalogOperation;
    for (&self.recent_logs) |*slot| if (slot.*) |*cached| {
        if (cached.partition == basis.configuration.partition and cached.lsn == at) return cached.log;
    };
    return self.loadLogRecord(basis.configuration, at);
}
noinline fn loadLogRecord(self: *Self, configuration: r.Configuration, at: u64) !c.DirectLog.Operation {
    var batch = try self.log.read(self.allocator, configuration.partition, at, 1);
    defer batch.deinit();
    if (batch.frames.len != 1) return error.CatalogHistoryMissing;
    const record = try decodeFrame(self.allocator, batch.frames[0], configuration.partition, at);
    if (record.action != .log) return error.DataIdentityConflict;
    if (!std.meta.eql(record.root.configuration, configuration)) return error.InvalidDirectCatalogOperation;
    self.cacheLog(configuration.partition, at, record.action.log);
    return record.action.log;
}
pub fn logOperation(self: *Self, binding: p.DataLifecycle.Binding) !?c.DirectLog.Operation {
    try self.ready();
    return self.logAt(self.root, binding);
}
fn logAt(self: *Self, basis: r.Root, binding: p.DataLifecycle.Binding) !?c.DirectLog.Operation {
    try binding.validate();
    if (!std.meta.eql(binding.identity.scope, basis.configuration.scope)) return error.DataIdentityConflict;
    const value = try self.tree().get(basis.operations, try r.operationKey(binding.identity)) orelse return null;
    if (value.len != 8) return error.InvalidLogCatalogOperation;
    const result = try self.logRecordAt(basis, std.mem.readInt(u64, value.data[0..8], .little));
    try result.binding.requireSame(binding);
    return result;
}
fn logTransition(self: *Self, before: r.Root, record: r.Record) !void {
    const next = record.action.log;
    const edge = if (next.phase == .complete) try next.resulting.?.deadLetterEdge() else null;
    if (edge) |dependency_edge| {
        const expected = try r.pageValue(dependency_edge);
        if (!std.meta.eql(@as(?pages.Value, expected), try self.tree().get(record.root.dependents, try dependency_edge.forwardKey())) or
            !std.meta.eql(@as(?pages.Value, expected), try self.tree().get(record.root.dependencies, try dependency_edge.reverseKey()))) return error.InvalidDirectCatalogTransition;
    } else if (!std.meta.eql(before.dependents, record.root.dependents) or !std.meta.eql(before.dependencies, record.root.dependencies)) return error.InvalidDirectCatalogTransition;
    const previous = try self.logAt(before, next.binding);
    if (previous) |known| {
        if (!known.pending() or next.phase == .admitted or !std.meta.eql(known.intent, next.intent) or
            known.kind != next.kind or known.namespace != next.namespace or !std.meta.eql(known.name, next.name) or
            known.owner != next.owner or known.first_partition != next.first_partition or known.partition_count != next.partition_count or
            next.initialized < known.initialized or next.initialized - known.initialized > 1) return error.InvalidDirectCatalogTransition;
        if (known.resulting) |result| if (!std.meta.eql(@as(?c.DirectLog.Definition, result), next.resulting)) return error.InvalidDirectCatalogTransition;
    } else if (next.phase != .admitted and next.phase != .rejected) return error.InvalidDirectCatalogTransition;
    const allocating = previous == null and next.phase == .admitted and next.binding.action == .create;
    if (record.root.next_partition != (if (allocating) try std.math.add(u64, before.next_partition, next.partition_count) else before.next_partition)) return error.InvalidDirectCatalogTransition;
    if (allocating and next.first_partition != before.next_partition) return error.InvalidDirectCatalogTransition;
    var unchanged = record.root;
    unchanged.next_lsn = before.next_lsn;
    unchanged.next_partition = before.next_partition;
    unchanged.objects = before.objects;
    unchanged.operations = before.operations;
    unchanged.names = before.names;
    unchanged.pending = before.pending;
    unchanged.dependents = before.dependents;
    unchanged.dependencies = before.dependencies;
    if (allocating) unchanged.schemas = before.schemas;
    if (!std.meta.eql(unchanged, before)) return error.InvalidDirectCatalogTransition;
    const receipt_value = try self.tree().get(record.root.operations, try r.operationKey(next.binding.identity)) orelse return error.InvalidDirectCatalogTransition;
    if (receipt_value.len != 8 or std.mem.readInt(u64, receipt_value.data[0..8], .little) != before.next_lsn) return error.InvalidDirectCatalogTransition;
    const id = try r.idKey(next.binding.target.object);
    const after_pending = try self.tree().get(record.root.pending, id);
    if (next.pending()) {
        const identity = try r.fromValue(p.DataLifecycle.Operation, self.allocator, after_pending orelse return error.InvalidDirectCatalogTransition);
        if (!std.meta.eql(identity, next.binding.identity)) return error.InvalidDirectCatalogTransition;
    } else if (previous != null) {
        if (after_pending != null) return error.InvalidDirectCatalogTransition;
    } else if (!std.meta.eql(after_pending, try self.tree().get(before.pending, id))) return error.InvalidDirectCatalogTransition;
    const updates_object = if (next.binding.action == .create) next.phase == .admitted or previous != null else next.phase == .complete;
    if (updates_object) {
        const target = try r.fromValue(r.Entry, self.allocator, try self.tree().get(record.root.objects, id) orelse return error.InvalidDirectCatalogTransition);
        const expected: r.Entry = .{ .object = next.binding.target.object, .partition = next.first_partition, .seed = null, .resource = null, .log = before.next_lsn, .descriptor = null, .connector = null };
        if (!std.meta.eql(expected, target)) return error.InvalidDirectCatalogTransition;
        if (allocating and try self.tree().get(before.objects, id) != null) return error.InvalidDirectCatalogTransition;
    } else if (!std.meta.eql(before.objects, record.root.objects)) return error.InvalidDirectCatalogTransition;
    if (next.phase == .admitted and (next.binding.action == .create or next.binding.action == .rename)) {
        const expected: r.Name = .{ .namespace = next.namespace, .name = next.name, .object = next.binding.target.object, .reservation = next.binding.identity };
        const found = try r.fromValue(r.Name, self.allocator, try self.tree().get(record.root.names, try r.nameKey(next.namespace, next.name)) orelse return error.InvalidDirectCatalogTransition);
        if (!std.meta.eql(expected, found)) return error.InvalidDirectCatalogTransition;
    } else if (!std.meta.eql(before.names, record.root.names)) return error.InvalidDirectCatalogTransition;
}

pub fn dependency(self: *Self, binding: c.DirectDependency.Binding) !?c.DirectDependency.Outcome {
    try self.ready();
    return self.dependencyAt(self.root, binding);
}
fn dependencyAt(self: *Self, basis: r.Root, binding: c.DirectDependency.Binding) !?c.DirectDependency.Outcome {
    try binding.validate();
    if (!binding.connection.matches(basis.configuration)) return error.DataIdentityConflict;
    const value = try self.tree().get(basis.operations, try r.operationKey(binding.identity())) orelse return null;
    if (value.len != 8) return error.InvalidDirectCatalogOperation;
    const at = std.mem.readInt(u64, value.data[0..8], .little);
    if (at >= basis.next_lsn) return error.InvalidDirectCatalogOperation;
    var batch = try self.log.read(self.allocator, basis.configuration.partition, at, 1);
    defer batch.deinit();
    if (batch.frames.len != 1 or batch.frames[0].header.lsn != at or batch.frames[0].header.partition_id != basis.configuration.partition or batch.frames[0].header.kind != .catalog_ddl) return error.CatalogHistoryMissing;
    const record = try decode(self.allocator, batch.frames[0].payload, at);
    if (record.action != .dependency) return error.DataIdentityConflict;
    if (!std.meta.eql(record.root.configuration, basis.configuration)) return error.InvalidDirectCatalogOperation;
    try record.action.dependency.binding.requireSame(binding);
    return record.action.dependency;
}
fn dependencyTransition(self: *Self, before: r.Root, record: r.Record) !void {
    const outcome = record.action.dependency;
    if (try self.dependencyAt(before, outcome.binding) != null) return error.InvalidDirectCatalogTransition;
    var unchanged = record.root;
    unchanged.operations = before.operations;
    unchanged.dependents = before.dependents;
    unchanged.dependencies = before.dependencies;
    unchanged.next_lsn = before.next_lsn;
    if (!std.meta.eql(unchanged, before)) return error.InvalidDirectCatalogTransition;
    const receipt_value = try self.tree().get(record.root.operations, try r.operationKey(outcome.binding.identity())) orelse return error.InvalidDirectCatalogTransition;
    if (receipt_value.len != 8 or std.mem.readInt(u64, receipt_value.data[0..8], .little) != before.next_lsn) return error.InvalidDirectCatalogTransition;
    const edge = outcome.binding.edge;
    const forward = try edge.forwardKey();
    const reverse = try edge.reverseKey();
    const previous = try self.tree().get(before.dependents, forward);
    if (!std.meta.eql(previous, try self.tree().get(before.dependencies, reverse))) return error.InvalidDirectCatalogTransition;
    if (previous) |value| {
        if (!std.meta.eql(edge, try r.fromValue(c.DirectDependency.Edge, self.allocator, value))) return error.DataIdentityConflict;
    }
    const should_change = outcome.phase == .applied and ((outcome.binding.action == .register) == (previous == null));
    if (outcome.changed != should_change) return error.InvalidDirectCatalogTransition;
    if (!outcome.changed) {
        if (!std.meta.eql(record.root.dependents, before.dependents) or !std.meta.eql(record.root.dependencies, before.dependencies)) return error.InvalidDirectCatalogTransition;
    }
    const expected: ?pages.Value = if (outcome.changed)
        (if (outcome.binding.action == .register) try r.pageValue(edge) else null)
    else
        previous;
    if (!std.meta.eql(expected, try self.tree().get(record.root.dependents, forward)) or
        !std.meta.eql(expected, try self.tree().get(record.root.dependencies, reverse))) return error.InvalidDirectCatalogTransition;
}
fn namespaceAt(self: *Self, basis: r.Root, binding: c.DirectNamespace.Binding) !?c.DirectNamespace.Operation {
    try binding.validate();
    if (!binding.connection.matches(basis.configuration)) return error.DataIdentityConflict;
    const value = try self.tree().get(basis.operations, try r.operationKey(binding.identity())) orelse return null;
    if (value.len != 8) return error.InvalidDirectCatalogOperation;
    const at = std.mem.readInt(u64, value.data[0..8], .little);
    if (at >= basis.next_lsn) return error.InvalidDirectCatalogOperation;
    var batch = try self.log.read(self.allocator, basis.configuration.partition, at, 1);
    defer batch.deinit();
    if (batch.frames.len != 1 or batch.frames[0].header.lsn != at or batch.frames[0].header.partition_id != basis.configuration.partition or batch.frames[0].header.kind != .catalog_ddl) return error.CatalogHistoryMissing;
    const record = try decode(self.allocator, batch.frames[0].payload, at);
    if (record.action != .namespace) return error.DataIdentityConflict;
    if (!std.meta.eql(record.root.configuration, basis.configuration)) return error.InvalidDirectCatalogOperation;
    try binding.requireSame(record.action.namespace.binding);
    return record.action.namespace;
}
fn namespaceTransition(self: *Self, before: r.Root, record: r.Record) !void {
    const next = record.action.namespace;
    const previous = try self.namespaceAt(before, next.binding);
    if (previous) |known| {
        if (known.phase != .admitted) return error.InvalidDirectCatalogTransition;
        if (next.phase == .admitted and (next.after == null or next.after.? <= (known.after orelse 0))) return error.InvalidDirectCatalogTransition;
    } else if (next.phase == .applied or next.after != null) return error.InvalidDirectCatalogTransition;
    var unchanged = record.root;
    unchanged.next_lsn = before.next_lsn;
    unchanged.schemas = before.schemas;
    unchanged.schema_names = before.schema_names;
    unchanged.namespace_claims = before.namespace_claims;
    unchanged.namespace_pending = before.namespace_pending;
    unchanged.operations = before.operations;
    if (!std.meta.eql(unchanged, before)) return error.InvalidDirectCatalogTransition;
    const recorded = try self.tree().get(record.root.operations, try r.operationKey(next.binding.identity())) orelse return error.InvalidDirectCatalogTransition;
    if (recorded.len != 8 or std.mem.readInt(u64, recorded.data[0..8], .little) != before.next_lsn) return error.InvalidDirectCatalogTransition;
    const id = try r.idKey(next.binding.namespace);
    const pending = try self.tree().get(record.root.namespace_pending, id);
    if (next.phase == .admitted) {
        const identity = try r.fromValue(p.DataLifecycle.Operation, self.allocator, pending orelse return error.InvalidDirectCatalogTransition);
        if (!std.meta.eql(identity, next.binding.identity())) return error.InvalidDirectCatalogTransition;
    } else if (previous != null) {
        if (pending != null) return error.InvalidDirectCatalogTransition;
    } else if (!std.meta.eql(pending, try self.tree().get(before.namespace_pending, id))) return error.InvalidDirectCatalogTransition;
    if (next.resulting) |result| {
        const found = try r.fromValue(c.TableAuthority.Schema, self.allocator, try self.tree().get(record.root.schemas, id) orelse return error.InvalidDirectCatalogTransition);
        if (!std.meta.eql(found, result)) return error.InvalidDirectCatalogTransition;
    } else if (!std.meta.eql(record.root.schemas, before.schemas)) return error.InvalidDirectCatalogTransition;
    if (next.binding.action == .create and (next.phase == .admitted or previous != null)) {
        const claimed = try r.fromValue(p.DataLifecycle.Operation, self.allocator, try self.tree().get(record.root.namespace_claims, id) orelse return error.InvalidDirectCatalogTransition);
        if (!std.meta.eql(claimed, next.binding.identity())) return error.InvalidDirectCatalogTransition;
    }
}

/// Adds the exact log position to the candidate's operation directory. Its
/// existence in staged pages does not make the operation admitted or terminal.
pub fn receipt(self: *Self, next: *r.Root, binding: p.DataLifecycle.Binding) !void {
    return self.receiptIdentity(next, binding.identity);
}
pub fn receiptIdentity(self: *Self, next: *r.Root, identity: p.DataLifecycle.Operation) !void {
    var bytes: [8]u8 = undefined;
    std.mem.writeInt(u64, &bytes, self.root.next_lsn, .little);
    next.operations = try self.tree().put(next.operations, try r.operationKey(identity), try pages.Value.init(&bytes));
}

pub fn assertion(self: *Self, binding: c.NameAssertion.Binding) !?c.NameAssertion.Outcome {
    try self.ready();
    return self.assertionAt(self.root, binding);
}
fn assertionAt(self: *Self, basis: r.Root, binding: c.NameAssertion.Binding) !?c.NameAssertion.Outcome {
    try binding.validate();
    if (!binding.connection.matches(basis.configuration)) return error.DataIdentityConflict;
    const value = try self.tree().get(basis.operations, try r.operationKey(binding.identity())) orelse return null;
    if (value.len != 8) return error.InvalidDirectCatalogOperation;
    const at = std.mem.readInt(u64, value.data[0..8], .little);
    if (at >= basis.next_lsn) return error.InvalidDirectCatalogOperation;
    var batch = try self.log.read(self.allocator, basis.configuration.partition, at, 1);
    defer batch.deinit();
    if (batch.frames.len != 1 or batch.frames[0].header.lsn != at or batch.frames[0].header.partition_id != basis.configuration.partition or batch.frames[0].header.kind != .catalog_ddl) return error.CatalogHistoryMissing;
    const record = try decode(self.allocator, batch.frames[0].payload, at);
    if (record.action != .assertion) return error.DataIdentityConflict;
    if (!std.meta.eql(record.root.configuration, basis.configuration)) return error.InvalidDirectCatalogOperation;
    try record.action.assertion.binding.requireSame(binding);
    return record.action.assertion;
}

/// Branch IDs are accepted catalog positions, never caller-chosen or reused.
/// All directories point to the existing client-token owner.
pub fn branchByDigest(self: *Self, digest: pages.Value) !c.DirectClientToken.Progress {
    const progress = try self.tokenFromIndexValue(self.root, digest);
    if (progress.receipt.binding.intent != .branch) return error.InvalidBranchState;
    return progress;
}

fn queueTransfer(progress: c.DirectClientToken.Progress) bool {
    return progress.receipt.binding.intent == .transaction and progress.receipt.binding.intent.transaction.purpose == .queue_transfer;
}

/// Permanent source identity is independent of worker, account and policy
/// revision. Only the owning catalog API may disclose or advance this result.
pub fn queueTransferSource(self: *Self, source: [32]u8) !?c.DirectClientToken.Progress {
    try self.ready();
    const value = try self.tree().get(self.root.queue_transfer_sources, try pages.Key.init(&source)) orelse return null;
    const progress = try self.tokenFromIndexValue(self.root, value);
    const plan = try c.DirectQueueTransferPlan.fromReceipt(self.allocator, self.objects, progress.receipt);
    if (!std.mem.eql(u8, &source, &try plan.sourceKey())) return error.InvalidDirectCatalogTransition;
    return progress;
}

pub const QueueTransferPage = struct { entries: [8]?c.DirectClientToken.Progress = @splat(null), next: ?[32]u8 = null };
pub fn queueTransferPending(self: *Self, after: ?[32]u8) !QueueTransferPage {
    try self.ready();
    const page = try self.tree().scan(self.root.queue_transfer_pending, if (after) |key| try pages.Key.init(&key) else null);
    var result: QueueTransferPage = .{};
    for (page.entries, 0..) |slot, i| {
        const entry = slot orelse break;
        if (entry.key.len != 32) return error.InvalidDirectCatalogTransition;
        const progress = try self.tokenFromIndexValue(self.root, entry.value);
        const plan = try c.DirectQueueTransferPlan.fromReceipt(self.allocator, self.objects, progress.receipt);
        if (!progress.pending or !std.mem.eql(u8, entry.key.slice(), &try plan.sourceKey())) return error.InvalidDirectCatalogTransition;
        result.entries[i] = progress;
    }
    if (page.next) |key| {
        if (key.len != 32) return error.InvalidDirectCatalogTransition;
        result.next = key.data[0..32].*;
    }
    return result;
}

fn queueTransferIndices(self: *Self, next: *r.Root, progress: c.DirectClientToken.Progress) !void {
    const plan = try c.DirectQueueTransferPlan.fromReceipt(self.allocator, self.objects, progress.receipt);
    try plan.requireProgress(self.allocator, self.objects, progress);
    const source = try pages.Key.init(&try plan.sourceKey());
    const prior = try self.clientTokenAt(self.root, plan.key);
    const digest = try pages.Value.init(&try plan.key.digest());
    if (prior == null) {
        if (try self.tree().get(next.queue_transfer_sources, source) != null) return error.ClientTokenConflict;
        next.queue_transfer_sources = try self.tree().put(next.queue_transfer_sources, source, digest);
        next.queue_transfer_pending = try self.tree().put(next.queue_transfer_pending, source, digest);
    } else if (prior.?.pending and !progress.pending) {
        const control = try c.DirectTransactionControl.load(self.allocator, self.objects, progress);
        if (!control.cleanup_complete or control.decision == null) return error.InvalidTransactionControl;
        next.queue_transfer_pending = try self.tree().remove(next.queue_transfer_pending, source);
    }
}

fn queueTransferTransition(self: *Self, before: r.Root, record: r.Record) !void {
    const progress = record.action.client_token;
    if (!queueTransfer(progress)) {
        if (!std.meta.eql(before.queue_transfer_sources, record.root.queue_transfer_sources) or
            !std.meta.eql(before.queue_transfer_pending, record.root.queue_transfer_pending)) return error.InvalidDirectCatalogTransition;
        return;
    }
    const plan = try c.DirectQueueTransferPlan.fromReceipt(self.allocator, self.objects, progress.receipt);
    try plan.requireProgress(self.allocator, self.objects, progress);
    const source = try pages.Key.init(&try plan.sourceKey());
    const expected = try pages.Value.init(&try plan.key.digest());
    const prior = try self.clientTokenAt(before, plan.key);
    if (prior) |old| {
        if (!std.meta.eql(before.queue_transfer_sources, record.root.queue_transfer_sources)) return error.InvalidDirectCatalogTransition;
        if (old.pending == progress.pending and !std.meta.eql(before.queue_transfer_pending, record.root.queue_transfer_pending)) return error.InvalidDirectCatalogTransition;
    } else if (!progress.pending or try self.tree().get(before.queue_transfer_sources, source) != null or
        try self.tree().get(before.queue_transfer_pending, source) != null) return error.InvalidDirectCatalogTransition;
    if (!std.meta.eql(@as(?pages.Value, expected), try self.tree().get(record.root.queue_transfer_sources, source))) return error.InvalidDirectCatalogTransition;
    const pending = try self.tree().get(record.root.queue_transfer_pending, source);
    if (progress.pending) {
        if (!std.meta.eql(@as(?pages.Value, expected), pending)) return error.InvalidDirectCatalogTransition;
    } else {
        const control = try c.DirectTransactionControl.load(self.allocator, self.objects, progress);
        if (pending != null or !control.cleanup_complete or control.decision == null) return error.InvalidDirectCatalogTransition;
    }
}
// Branch identity is Catalog-wide and follows the acceptance position.
// Account operation IDs can coincide for two different branch owners.
pub fn branchById(self: *Self, id: u64) !?c.DirectClientToken.Progress {
    const value = try self.tree().get(self.root.branches, try r.idKey(id)) orelse return null;
    const progress = try self.branchByDigest(value);
    if (progress.receipt.position.next_lsn != id or progress.receipt.binding.intent != .branch) return error.InvalidBranchState;
    return progress;
}
fn branchIndices(self: *Self, next: *r.Root, progress: c.DirectClientToken.Progress) !void {
    const intent = progress.receipt.binding.intent.branch;
    const prior = try self.clientTokenAt(self.root, progress.receipt.binding.key);
    const state = try c.DirectBranch.State.load(self.allocator, self.objects, progress);
    const name = try r.nameKey(intent.namespace, intent.name);
    if (prior == null) {
        if (try self.tree().get(next.branch_names, name) != null) return error.BranchNameConflict;
        if (try self.tree().get(next.branch_owners, try r.operationKey(intent.identity())) != null) return error.DataIdentityConflict;
        const digest = try pages.Value.init(&try progress.receipt.binding.key.digest());
        next.branches = try self.tree().put(next.branches, try r.idKey(state.branch.branch), digest);
        next.branch_owners = try self.tree().put(next.branch_owners, try r.operationKey(intent.identity()), digest);
        next.branch_names = try self.tree().put(next.branch_names, name, digest);
    } else if (state.phase == .cancelled or state.phase == .retired) {
        next.branch_names = try self.tree().remove(next.branch_names, name);
    }
}
fn branchTransition(self: *Self, before: r.Root, record: r.Record) !void {
    const progress = record.action.client_token;
    if (progress.receipt.binding.intent != .branch) {
        if (!std.meta.eql(before.branches, record.root.branches) or !std.meta.eql(before.branch_names, record.root.branch_names) or !std.meta.eql(before.branch_owners, record.root.branch_owners)) return error.InvalidDirectCatalogTransition;
        return;
    }
    const intent = progress.receipt.binding.intent.branch;
    const state = try c.DirectBranch.State.load(self.allocator, self.objects, progress);
    const prior = try self.clientTokenAt(before, progress.receipt.binding.key);
    const name = try r.nameKey(intent.namespace, intent.name);
    const owner = try r.operationKey(intent.identity());
    if (prior) |old| {
        const known = try c.DirectBranch.State.load(self.allocator, self.objects, old);
        try c.DirectBranch.State.transition(known, state);
        if (!std.meta.eql(before.branches, record.root.branches) or !std.meta.eql(before.branch_owners, record.root.branch_owners)) return error.InvalidDirectCatalogTransition;
        if (state.phase != .cancelled and state.phase != .retired and !std.meta.eql(before.branch_names, record.root.branch_names)) return error.InvalidDirectCatalogTransition;
    } else {
        if (state.phase != .admitted or try self.tree().get(before.branch_names, name) != null or try self.tree().get(before.branch_owners, owner) != null or try self.tree().get(before.branches, try r.idKey(state.branch.branch)) != null) return error.InvalidDirectCatalogTransition;
    }
    const expected = try pages.Value.init(&try progress.receipt.binding.key.digest());
    if (!std.meta.eql(@as(?pages.Value, expected), try self.tree().get(record.root.branches, try r.idKey(state.branch.branch))) or !std.meta.eql(@as(?pages.Value, expected), try self.tree().get(record.root.branch_owners, owner))) return error.InvalidDirectCatalogTransition;
    const named = try self.tree().get(record.root.branch_names, name);
    if (state.phase == .cancelled or state.phase == .retired) {
        if (named != null) return error.InvalidDirectCatalogTransition;
    } else if (!std.meta.eql(@as(?pages.Value, expected), named)) return error.InvalidDirectCatalogTransition;
}

pub fn descriptorRecord(self: *Self, at: u64) !c.DirectDefinition.Operation {
    try self.ready();
    return self.descriptorRecordAt(self.root, at);
}
fn descriptorRecordAt(self: *Self, basis: r.Root, at: u64) !c.DirectDefinition.Operation {
    if (at == 0 or at >= basis.next_lsn) return error.InvalidCatalogDescriptor;
    var batch = try self.log.read(self.allocator, basis.configuration.partition, at, 1);
    defer batch.deinit();
    if (batch.frames.len != 1) return error.CatalogHistoryMissing;
    const record = try decodeFrame(self.allocator, batch.frames[0], basis.configuration.partition, at);
    if (record.action != .descriptor) return error.DataIdentityConflict;
    if (!std.meta.eql(record.root.configuration, basis.configuration)) return error.InvalidDirectCatalogOperation;
    return record.action.descriptor;
}
pub fn descriptorOperation(self: *Self, binding: d.Binding) !?c.DirectDefinition.Operation {
    try self.ready();
    return self.descriptorAt(self.root, binding);
}
fn descriptorAt(self: *Self, basis: r.Root, binding: d.Binding) !?c.DirectDefinition.Operation {
    try binding.validate();
    if (!std.meta.eql(binding.identity.scope, basis.configuration.scope)) return error.DataIdentityConflict;
    const value = try self.tree().get(basis.operations, try r.operationKey(binding.identity)) orelse return null;
    if (value.len != 8) return error.InvalidCatalogDescriptor;
    const result = try self.descriptorRecordAt(basis, std.mem.readInt(u64, value.data[0..8], .little));
    try result.binding.requireSame(binding);
    return result;
}
fn descriptorTransition(self: *Self, before: r.Root, record: r.Record) !void {
    const outcome = record.action.descriptor;
    if (try self.descriptorAt(before, outcome.binding) != null) return error.InvalidDirectCatalogTransition;
    var unchanged = record.root;
    unchanged.next_lsn = before.next_lsn;
    unchanged.operations = before.operations;
    if (outcome.phase == .applied) {
        unchanged.objects = before.objects;
        unchanged.descriptor_definitions = before.descriptor_definitions;
        unchanged.dependents = before.dependents;
        unchanged.dependencies = before.dependencies;
        if (outcome.binding.action == .create or outcome.binding.action == .rename) unchanged.names = before.names;
        if (outcome.binding.action == .create) unchanged.schemas = before.schemas;
    }
    if (!std.meta.eql(unchanged, before)) return error.InvalidDirectCatalogTransition;
    const receipt_value = try self.tree().get(record.root.operations, try r.operationKey(outcome.binding.identity)) orelse return error.InvalidDirectCatalogTransition;
    if (receipt_value.len != 8 or std.mem.readInt(u64, receipt_value.data[0..8], .little) != before.next_lsn) return error.InvalidDirectCatalogTransition;
    if (outcome.phase != .applied) return;
    const stored = outcome.resulting.?;
    const id = try r.idKey(stored.interpretation.object.object);
    const target = try r.fromValue(r.Entry, self.allocator, try self.tree().get(record.root.objects, id) orelse return error.InvalidDirectCatalogTransition);
    const expected: r.Entry = .{ .object = stored.interpretation.object.object, .partition = 0, .seed = null, .resource = null, .log = null, .descriptor = before.next_lsn, .connector = null };
    if (!std.meta.eql(expected, target)) return error.InvalidDirectCatalogTransition;
    const prior = try self.tree().get(before.objects, id);
    if (outcome.binding.action == .create) {
        if (prior != null) return error.InvalidDirectCatalogTransition;
    } else {
        const prior_entry = try r.fromValue(r.Entry, self.allocator, prior orelse return error.InvalidDirectCatalogTransition);
        const known = try self.descriptorRecordAt(before, prior_entry.descriptor orelse return error.InvalidDirectCatalogTransition);
        if (!std.meta.eql(known.resulting, outcome.previous)) return error.InvalidDirectCatalogTransition;
    }
    const version_key = try c.DirectDefinition.definitionKey(stored.interpretation);
    if (try self.tree().get(before.descriptor_definitions, version_key) != null) return error.InvalidDirectCatalogTransition;
    const version = try r.fromValue(c.CatalogDefinition.Stored, self.allocator, try self.tree().get(record.root.descriptor_definitions, version_key) orelse return error.InvalidDirectCatalogTransition);
    if (!std.meta.eql(version, stored)) return error.InvalidDirectCatalogTransition;
    if (outcome.binding.action == .create or outcome.binding.action == .rename) {
        const name: r.Name = .{ .namespace = stored.properties.namespace, .name = stored.properties.name, .object = target.object, .reservation = outcome.binding.identity };
        const found = try r.fromValue(r.Name, self.allocator, try self.tree().get(record.root.names, try r.nameKey(name.namespace, name.name)) orelse return error.InvalidDirectCatalogTransition);
        if (!std.meta.eql(name, found)) return error.InvalidDirectCatalogTransition;
    }
    for (outcome.removed) |maybe| if (maybe) |edge| {
        const forward = try edge.forwardKey();
        const reverse = try edge.reverseKey();
        const old = try self.tree().get(before.dependents, forward) orelse return error.InvalidDirectCatalogTransition;
        if (!std.meta.eql(old, try self.tree().get(before.dependencies, reverse) orelse return error.InvalidDirectCatalogTransition) or !std.meta.eql(try r.fromValue(c.DirectDependency.Edge, self.allocator, old), edge) or try self.tree().get(record.root.dependents, forward) != null or try self.tree().get(record.root.dependencies, reverse) != null) return error.InvalidDirectCatalogTransition;
    };
    for (outcome.added) |maybe| if (maybe) |edge| {
        const forward = try edge.forwardKey();
        const reverse = try edge.reverseKey();
        const expected_value = try r.pageValue(edge);
        if (try self.tree().get(before.dependents, forward) != null or try self.tree().get(before.dependencies, reverse) != null or !std.meta.eql(expected_value, try self.tree().get(record.root.dependents, forward) orelse return error.InvalidDirectCatalogTransition) or !std.meta.eql(expected_value, try self.tree().get(record.root.dependencies, reverse) orelse return error.InvalidDirectCatalogTransition)) return error.InvalidDirectCatalogTransition;
    };
}

pub fn connectorRecord(self: *Self, at: u64) !c.DirectSource.Operation {
    try self.ready();
    return self.connectorRecordAt(self.root, at);
}
fn connectorRecordAt(self: *Self, basis: r.Root, at: u64) !c.DirectSource.Operation {
    if (at == 0 or at >= basis.next_lsn) return error.InvalidSourceDeclaration;
    var batch = try self.log.read(self.allocator, basis.configuration.partition, at, 1);
    defer batch.deinit();
    if (batch.frames.len != 1) return error.CatalogHistoryMissing;
    const record = try decodeFrame(self.allocator, batch.frames[0], basis.configuration.partition, at);
    if (record.action != .connector) return error.DataIdentityConflict;
    if (!std.meta.eql(record.root.configuration, basis.configuration)) return error.InvalidDirectCatalogOperation;
    return record.action.connector;
}
pub fn connectorOperation(self: *Self, binding: d.Binding) !?c.DirectSource.Operation {
    try self.ready();
    return self.connectorAt(self.root, binding);
}
fn connectorAt(self: *Self, basis: r.Root, binding: d.Binding) !?c.DirectSource.Operation {
    try binding.validate();
    if (!std.meta.eql(binding.identity.scope, basis.configuration.scope)) return error.DataIdentityConflict;
    const value = try self.tree().get(basis.operations, try r.operationKey(binding.identity)) orelse return null;
    if (value.len != 8) return error.InvalidSourceDeclaration;
    const result = try self.connectorRecordAt(basis, std.mem.readInt(u64, value.data[0..8], .little));
    try result.binding.requireSame(binding);
    return result;
}
fn connectorTransition(self: *Self, before: r.Root, record: r.Record) !void {
    const outcome = record.action.connector;
    const original = try self.connectorAt(before, outcome.binding);
    if (original) |known| {
        if (!known.pending() or !std.meta.eql(known.intent, outcome.intent) or known.kind != outcome.kind or known.namespace != outcome.namespace or !std.meta.eql(known.name, outcome.name) or (outcome.phase != .applied and !std.meta.eql(known.previous, outcome.previous))) return error.InvalidDirectCatalogTransition;
        if (outcome.phase == .applied and (outcome.previous != null or !std.meta.eql(outcome.expected_control, if (known.previous) |state| state.control else null))) return error.InvalidDirectCatalogTransition;
        if (outcome.phase == .applied and outcome.binding.action == .create) {
            const staged = known.staged orelse return error.InvalidDirectCatalogTransition;
            if (!std.meta.eql(staged, outcome.resulting.?.declaration) or outcome.staged != null) return error.InvalidDirectCatalogTransition;
        } else if (known.staged != null and !std.meta.eql(known.staged, outcome.staged)) return error.InvalidDirectCatalogTransition;
        if (known.destination != null and !std.meta.eql(known.destination, outcome.destination)) return error.InvalidDirectCatalogTransition;
        if (before.source_operation_count != record.root.source_operation_count or before.source_reserved_bytes != record.root.source_reserved_bytes) return error.InvalidDirectCatalogTransition;
    } else {
        if (outcome.staged != null or outcome.phase == .applied or record.root.source_operation_count != try std.math.add(u64, before.source_operation_count, 1) or record.root.source_reserved_bytes != try std.math.add(u64, before.source_reserved_bytes, c.DirectSource.reservation_bytes)) return error.InvalidDirectCatalogTransition;
    }
    var unchanged = record.root;
    unchanged.next_lsn = before.next_lsn;
    unchanged.operations = before.operations;
    unchanged.source_operation_count = before.source_operation_count;
    unchanged.source_reserved_bytes = before.source_reserved_bytes;
    const changes_object = outcome.pending() or outcome.phase == .applied or original != null;
    if (changes_object) {
        unchanged.objects = before.objects;
        unchanged.pending = before.pending;
        unchanged.source_writers = before.source_writers;
        if (outcome.pending() and outcome.binding.action == .create) unchanged.names = before.names;
        if (outcome.phase == .applied and outcome.binding.action == .create) unchanged.schemas = before.schemas;
    }
    if (outcome.phase == .applied) {
        unchanged.dependents = before.dependents;
        unchanged.dependencies = before.dependencies;
    }
    if (!std.meta.eql(unchanged, before)) return error.InvalidDirectCatalogTransition;
    const receipt_value = try self.tree().get(record.root.operations, try r.operationKey(outcome.binding.identity)) orelse return error.InvalidDirectCatalogTransition;
    if (receipt_value.len != 8 or std.mem.readInt(u64, receipt_value.data[0..8], .little) != before.next_lsn) return error.InvalidDirectCatalogTransition;
    if (!changes_object) return;
    const id = try r.idKey(outcome.binding.target.object);
    const entry = try r.fromValue(r.Entry, self.allocator, try self.tree().get(record.root.objects, id) orelse return error.InvalidDirectCatalogTransition);
    const expected: r.Entry = .{ .object = outcome.binding.target.object, .partition = 0, .seed = null, .resource = null, .log = null, .descriptor = null, .connector = .{ .at = before.next_lsn, .state = outcome.resulting orelse outcome.previous } };
    try entry.validate(before.configuration);
    if (!std.meta.eql(entry, expected)) return error.InvalidDirectCatalogTransition;
    const old_entry = try self.tree().get(before.objects, id);
    if (original == null and outcome.binding.action == .create) {
        if (old_entry != null) return error.InvalidDirectCatalogTransition;
    } else {
        const previous_entry = try r.fromValue(r.Entry, self.allocator, old_entry orelse return error.InvalidDirectCatalogTransition);
        try previous_entry.validate(before.configuration);
        const previous = previous_entry.connector orelse return error.InvalidDirectCatalogTransition;
        const expected_previous = if (outcome.phase == .applied) original.?.previous else outcome.previous;
        if (previous.at >= before.next_lsn or !std.meta.eql(previous.state, expected_previous)) return error.InvalidDirectCatalogTransition;
        if (expected_previous) |state| if (outcome.resulting) |resulting| if (!std.meta.eql(state.declaration, resulting.declaration)) return error.InvalidDirectCatalogTransition;
    }
    const pending = try self.tree().get(record.root.pending, id);
    if (outcome.pending()) {
        if (!std.meta.eql(try r.fromValue(d.Operation, self.allocator, pending orelse return error.InvalidDirectCatalogTransition), outcome.binding.identity)) return error.InvalidDirectCatalogTransition;
    } else if (pending != null) return error.InvalidDirectCatalogTransition;
    if (outcome.pending() and outcome.binding.action == .create) {
        const name: r.Name = .{ .namespace = outcome.namespace, .name = outcome.name, .object = outcome.binding.target.object, .reservation = outcome.binding.identity };
        const found = try r.fromValue(r.Name, self.allocator, try self.tree().get(record.root.names, try r.nameKey(name.namespace, name.name)) orelse return error.InvalidDirectCatalogTransition);
        if (!std.meta.eql(name, found)) return error.InvalidDirectCatalogTransition;
    }
    if (outcome.destination) |destination| {
        const key = try r.idKey(destination.object.object);
        const writer_before = try self.tree().get(before.source_writers, key);
        const writer_after = try self.tree().get(record.root.source_writers, key);
        const removing = (outcome.binding.action == .create and !outcome.pending() and outcome.phase != .applied) or (outcome.binding.action == .drop and outcome.phase == .applied);
        if (removing) {
            const writer = try r.fromValue(c.DirectSource.Writer, self.allocator, writer_before orelse return error.InvalidDirectCatalogTransition);
            if (writer_after != null or !std.meta.eql(writer.source, outcome.binding.target) or !std.meta.eql(writer.destination, destination)) return error.InvalidDirectCatalogTransition;
        } else if (outcome.binding.action == .create) {
            const writer: c.DirectSource.Writer = .{ .destination = destination, .source = outcome.binding.target, .operation = outcome.binding.identity };
            const found = try r.fromValue(c.DirectSource.Writer, self.allocator, writer_after orelse return error.InvalidDirectCatalogTransition);
            if (!std.meta.eql(writer, found) or (original == null and writer_before != null) or (original != null and !std.meta.eql(writer_before, writer_after))) return error.InvalidDirectCatalogTransition;
        } else if (!std.meta.eql(before.source_writers, record.root.source_writers)) return error.InvalidDirectCatalogTransition;
    } else if (!std.meta.eql(before.source_writers, record.root.source_writers)) return error.InvalidDirectCatalogTransition;
    for (outcome.removed) |maybe| if (maybe) |edge| {
        const forward = try edge.forwardKey();
        const reverse = try edge.reverseKey();
        const old = try self.tree().get(before.dependents, forward) orelse return error.InvalidDirectCatalogTransition;
        if (!std.meta.eql(old, try self.tree().get(before.dependencies, reverse) orelse return error.InvalidDirectCatalogTransition) or !std.meta.eql(try r.fromValue(c.DirectDependency.Edge, self.allocator, old), edge) or try self.tree().get(record.root.dependents, forward) != null or try self.tree().get(record.root.dependencies, reverse) != null) return error.InvalidDirectCatalogTransition;
    };
    for (outcome.added) |maybe| if (maybe) |edge| {
        const forward = try edge.forwardKey();
        const reverse = try edge.reverseKey();
        const expected_value = try r.pageValue(edge);
        if (try self.tree().get(before.dependents, forward) != null or try self.tree().get(before.dependencies, reverse) != null or !std.meta.eql(expected_value, try self.tree().get(record.root.dependents, forward) orelse return error.InvalidDirectCatalogTransition) or !std.meta.eql(expected_value, try self.tree().get(record.root.dependencies, reverse) orelse return error.InvalidDirectCatalogTransition)) return error.InvalidDirectCatalogTransition;
    };
}
