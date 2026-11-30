//! Serialized direct Document partition owner (`DocumentPartition`).
//!
//! Accepts single-append WAL mutations, resolves duplicate client tokens and
//! replica sequence floors across disk reopen and lost replies, advances finite
//! merge-window epochs via checkpoints, pins and authenticates retained revision
//! reads, and coordinates WAL archival, recovery checkpoints, and physical trim.
const std = @import("std");
const p = @import("transit_protocol");
const d = p.DataLifecycle;
const doc = p.DocumentOperation;
const Log = @import("TransitLog.zig");
const Objects = @import("TransitObjectStore.zig");
const Declaration = @import("DocumentDeclaration.zig");
const Initialization = @import("DocumentInitialization.zig");
const Evidence = @import("DocumentEvidence.zig");
const Read = @import("DocumentRead.zig");
const Collection = @import("DocumentCollection.zig");
const collection = doc.Read.Collection;
const History = @import("LogHistory.zig");
const Transaction = @import("DocumentTransaction.zig");
const Recovery = @import("DocumentRecovery.zig");
const TreeStore = @import("TreeStore.zig");
const Guard = @import("PublicationGuard.zig");
const Records = @import("DocumentPartitionRecord.zig");
const pages = TreeStore.pages;
const Self = @This();
const Ordered = @import("DocumentOrderedTree.zig");
const OrderedChange = @import("transit_document").OrderedChange;
const Row = @import("DocumentRow.zig");
const Statement = @import("DocumentRowStatement.zig");
const OrderedKeys = @import("OrderedKeyIndex.zig");
const f = @import("transit_fuze");
const Logical = @import("DocumentLogicalState.zig");
const LogicalChange = @import("transit_document").LogicalChange;
const LogicalIndex = @import("DocumentIndex.zig");
const LogicalTree = @import("transit_document").CausalTree(LogicalIndex);

pub const Options = struct {
    resident_pages: usize = 16,
    logical: LogicalIndex.Store.Options = .{ .pending_records = 512, .segment_bytes = 256 * 1024, .scratch_bytes = 2 * 1024 * 1024 },
    index_work_bytes: usize = 8 * 1024 * 1024,
    statement_scan_rows: u64 = 1_000_000,
    statement_scan_bytes: u64 = 64 * 1024 * 1024,
    /// Stable owner-supplied key; reopening must preserve retained cursor authority.
    read_secret: [32]u8,
    /// Maximum replay records examined by open before returning a fenced owner.
    recovery_records: u16 = 64,
};

pub const RecoveryProgress = struct {
    examined: u16,
    position: d.Position,
    complete: bool,
};

pub const DocumentHead = collection.Head;

pub const RevisionEntry = struct {
    kind: enum { mutation, checkpoint },
    operation: d.Operation,
    state: d.Content,
    payload: d.Content,
    merge_epoch: u64,
    unresolved_conflicts: u16,
    lsn: u64,
};

pub const PinEntry = struct {
    kind: enum { revision, collection, transaction },
    released: bool,
    source: d.Content,
};

pub const RevisionStep = struct {
    revision: u64,
    state: []u8,
    cursor: doc.Read.Cursor,

    pub fn deinit(self: *RevisionStep, allocator: std.mem.Allocator) void {
        allocator.free(self.state);
        self.* = undefined;
    }
};

allocator: std.mem.Allocator,
log: Log.Log,
objects: Objects.ObjectStore,
store: TreeStore,
object_batch: ?*TreeStore.Batch = null,
logical_store: LogicalIndex.Store,
scratch: std.heap.ArenaAllocator,
authority: Read.Authority,
options: Options,
root: Records.Root,
commitment: [32]u8,
ready: bool = false,
/// Evaluated under the live owner's policy fence. Only the Catalog can publish
/// the returned logical roots in a transaction workspace or preparation.
private_evaluation: bool = false,
/// A single accepted statement may change several heads at the same WAL cut.
statement_position: ?d.Position = null,

pub fn open(
    allocator: std.mem.Allocator,
    log: Log.Log,
    objects: Objects.ObjectStore,
    request: Initialization.Request,
    guard: Guard,
    options: Options,
) !Self {
    try requireRecoveryBudget(options.recovery_records);
    const authority = try Read.Authority.init(options.read_secret);
    const initial = try Initialization.observe(allocator, log, objects, request, guard);
    var store = try TreeStore.init(allocator, objects, options.resident_pages);
    errdefer store.deinit();
    const logical_store = try LogicalIndex.Store.init(allocator, objects, .{ .document = request.declared.declaration.interpretation.object.object, .epoch = 1, .type_revision = std.math.cast(u32, request.declared.declaration.interpretation.revision) orelse return error.InvalidLogicalState }, options.logical);
    var self: Self = .{
        .allocator = allocator,
        .log = log,
        .objects = objects,
        .store = store,
        .logical_store = logical_store,
        .scratch = .init(allocator),
        .authority = authority,
        .options = options,
        .root = .{
            .definition = p.Growth.current_definition,
            .initialization = request,
            .declared = request.declared,
            .next_lsn = 1,
            .changed_next_lsn = 1,
            .documents_root = null,
            .row_keys = null,
            .revisions_root = null,
            .replicas_root = null,
            .operations_root = null,
            .reads_root = null,
            .archive = null,
            .recovery = null,
        },
        .commitment = initial.record.sha256,
        .ready = false,
    };
    errdefer {
        self.logical_store.deinit();
        self.scratch.deinit();
    }
    _ = try self.recoverStep(guard, options.recovery_records);
    return self;
}

fn beginCandidate(self: *Self) !void {
    if (self.object_batch == null) self.object_batch = try self.allocator.create(TreeStore.Batch);
    try self.store.beginBatch(self.options.index_work_bytes, self.object_batch.?);
}
pub fn deinit(self: *Self) void {
    if (self.object_batch) |batch| self.allocator.destroy(batch);
    self.logical_store.deinit();
    self.store.deinit();
    self.scratch.deinit();
    std.crypto.secureZero(u8, &self.options.read_secret);
    std.crypto.secureZero(u8, &self.authority.secret);
    self.* = undefined;
}

/// Resume bounded replay. All operations remain fenced until a step reports
/// complete against a freshly observed tail. Checkpoint lookup is fixed work
/// in addition to the replay record budget.
pub fn recoverStep(self: *Self, guard: Guard, budget: u16) !RecoveryProgress {
    defer _ = self.scratch.reset(.retain_capacity);
    self.ready = false;
    try requireRecoveryBudget(budget);
    try authorize(guard);
    const end = try self.log.tail(self.root.initialization.partition);
    if (end == 0) return error.DocumentInitializationMissing;
    if (end < self.root.next_lsn) return error.InvalidDocumentPartitionRecord;
    if (end > 1) {
        try self.selectCheckpoint(end, guard);
    }
    _ = self.scratch.reset(.retain_capacity);
    var examined: u16 = 0;
    while (examined < budget and self.root.next_lsn < end) : (examined += 1) {
        // Decoded records contain values only. Release frame/JSON scratch on
        // every iteration, after the batch's own deinit, not once per WAL tail.
        defer _ = self.scratch.reset(.retain_capacity);
        var batch = try self.log.read(self.scratch.allocator(), self.root.initialization.partition, self.root.next_lsn, 1);
        defer batch.deinit();
        if (batch.frames.len != 1) return error.DocumentHistoryUnavailable;
        const decoded = try Records.decode(
            self.scratch.allocator(),
            batch.frames[0],
            self.root.initialization.partition,
            self.root.next_lsn,
        );
        try self.root.initialization.requireSame(decoded.record.root.initialization);
        if (!std.mem.eql(u8, &decoded.record.previous_commitment, &self.commitment)) {
            return error.InvalidDocumentPartitionRecord;
        }
        if (decoded.record.action == .declaration) {
            const next = try self.declarationRoot(decoded.record.action.declaration);
            if (!std.meta.eql(next, decoded.record.root)) return error.InvalidDocumentPartitionRecord;
        } else if (!std.meta.eql(self.root.declared, decoded.record.root.declared)) return error.InvalidDocumentPartitionRecord;
        if (self.root.transaction != null and decoded.record.action != .transaction_prepare and decoded.record.action != .transaction_resolve) return error.InvalidTransactionPreparation;
        if (self.root.transaction == null and decoded.record.root.transaction != null and decoded.record.action != .transaction_prepare) return error.InvalidTransactionPreparation;
        switch (decoded.record.action) {
            .transaction_prepare => |handle| {
                const value = try Transaction.loadPreparation(self.objects, handle);
                if (self.root.transaction == null) try self.requireTransactionMembership(value.binding, value.coordination, value.guard, value.actions, false);
                if (!std.meta.eql(try self.prepareProgress(value, handle), decoded.record.root)) return error.InvalidTransactionPreparation;
            },
            .transaction_resolve => |decision| {
                const handle = self.root.transaction orelse return error.InvalidTransactionPreparation;
                const value = try Transaction.loadPreparation(self.objects, handle);
                const original = try value.decision(self.allocator, self.log, self.objects, handle) orelse return error.InvalidTransactionPreparation;
                if (!std.meta.eql(original, decision) or !std.meta.eql(try self.decisionRoot(value, handle, original), decoded.record.root)) return error.InvalidTransactionPreparation;
            },
            inline .transaction_pin, .transaction_release => |handle, tag| {
                const released = tag == .transaction_release;
                const key = try operationKey(handle.owner);
                const before = try self.tree().get(self.root.reads_root, key);
                if (before) |v| {
                    const old = try self.decodeValue(PinEntry, v);
                    if (!released or old.released or old.kind != .transaction or !std.meta.eql(old.source, handle.content)) return error.InvalidDocumentPartitionRecord;
                } else if (released) return error.InvalidDocumentPartitionRecord;
                var expected = self.root;
                expected.next_lsn = decoded.record.root.next_lsn;
                expected.reads_root = decoded.record.root.reads_root;
                const value = try self.tree().get(expected.reads_root, key) orelse return error.InvalidDocumentPartitionRecord;
                if (!std.meta.eql(expected, decoded.record.root) or !std.meta.eql(try self.decodeValue(PinEntry, value), PinEntry{ .source = handle.content, .released = released, .kind = .transaction })) return error.InvalidDocumentPartitionRecord;
            },
            else => {},
        }
        const changed = !std.meta.eql(self.root.documents_root, decoded.record.root.documents_root);
        if (!changed and !std.meta.eql(self.root.row_keys, decoded.record.root.row_keys)) return error.InvalidDocumentPartitionRecord;
        if (decoded.record.root.changed_next_lsn != (if (changed) decoded.record.root.next_lsn else self.root.changed_next_lsn))
            return error.InvalidDocumentPartitionRecord;
        if (decoded.record.evidence) |ev| {
            const outcome = try Evidence.load(self.scratch.allocator(), self.objects, ev);
            if (decoded.record.action == .deletion and
                (outcome != .deletion or !std.meta.eql(outcome.deletion, decoded.record.action.deletion)))
                return error.InvalidDocumentPartitionRecord;
        }
        try authorize(guard);
        self.root = decoded.record.root;
        self.commitment = decoded.commitment;
    }
    // Bound readiness validation to directory root pages. Descendants and state
    // objects retain their normal integrity checks when accessed.
    for ([_]?pages.Reference{
        self.root.documents_root,
        self.root.row_keys,
        self.root.revisions_root,
        self.root.replicas_root,
        self.root.operations_root,
        self.root.reads_root,
    }) |reference| if (reference) |value| {
        _ = try self.store.load(value);
    };
    try authorize(guard);
    const current_end = try self.log.tail(self.root.initialization.partition);
    if (current_end < self.root.next_lsn) return error.InvalidDocumentPartitionRecord;
    self.ready = self.root.next_lsn == current_end;
    return .{ .examined = examined, .position = self.root.position(), .complete = self.ready };
}

/// Adopt a committed catalog definition under the directory and partition fences.
/// An idle partition can skip unused catalog revisions. Roots and original
/// operation evidence stay bound to the exact decisions that produced them.
pub fn adoptDeclaration(self: *Self, declared: Declaration.Stored, guard: Guard) !void {
    defer _ = self.scratch.reset(.retain_capacity);
    try authorize(guard);
    try self.requireReady();
    if (std.meta.eql(self.root.declared, declared)) return;
    const root = try self.declarationRoot(declared);
    try self.publishRecord(.{ .definition = p.Growth.current_definition, .previous_commitment = self.commitment, .root = root, .action = .{ .declaration = declared }, .evidence = null }, .manifest_checkpoint, guard);
}

fn declarationRoot(self: *Self, declared: Declaration.Stored) !Records.Root {
    try declared.validate();
    const prior = self.root.declared.declaration;
    const next = declared.declaration;
    if (self.root.declared.retired or !std.meta.eql(next.interpretation.object, prior.interpretation.object) or
        next.interpretation.revision <= prior.interpretation.revision) return error.DocumentPartitionConflict;
    try prior.configuration.requireEvolution(next.configuration);
    var owned = try Declaration.load(self.scratch.allocator(), self.objects, declared);
    defer owned.deinit();
    if (!std.meta.eql(prior.schema, next.schema)) {
        var previous = try Declaration.load(self.scratch.allocator(), self.objects, self.root.declared);
        defer previous.deinit();
        if (owned.definition.schema.revision -| previous.definition.schema.revision > next.interpretation.revision - prior.interpretation.revision) return error.DocumentPartitionConflict;
        try Declaration.requireRepresentationEvolution(next.configuration.representation, previous.definition.schema, owned.definition.schema);
    }
    var root = self.root;
    root.next_lsn = (try self.nextPosition()).next_lsn;
    root.declared = declared;
    return root;
}

fn requireCurrent(self: *Self, partition: doc.Partition) !void {
    if (self.root.declared.retired or !std.meta.eql(partition.interpretation, self.root.declared.declaration.interpretation)) return error.DocumentPartitionConflict;
}

/// Resolve a caller's original operation under the supplied current access
/// fence. The service binds the operation's principal and partition target.
pub fn originalOutcome(self: *Self, operation: d.Operation, guard: Guard) !?Evidence.Outcome {
    defer _ = self.scratch.reset(.retain_capacity);
    try authorize(guard);
    try self.requireReady();
    const result = try self.findOutcome(operation);
    try authorize(guard);
    return result;
}

fn requireRecoveryBudget(budget: u16) !void {
    if (budget == 0 or budget > 256) return error.InvalidDocumentRecoveryBudget;
}

const RowChange = struct { previous: ?[]const u8, next: []const u8 };
const MutationFormat = union(enum) { raw, tree, row: RowChange };

fn rowDirectory(self: *Self) OrderedKeys {
    return .{ .store = &self.store };
}

/// Resolve a canonical SQL key under the same fence as a logical head read.
/// The ordered index compares the entire key, including multi-page keys.
pub fn observeRowKey(self: *Self, target: doc.Partition, key: []const u8, guard: Guard) !?DocumentHead {
    try authorize(guard);
    try self.requireReady();
    try self.requirePartition(target);
    try self.requireCurrent(target);
    if (self.root.declared.declaration.configuration.representation != .sql_row) return error.InvalidDocumentRow;
    const value = try self.rowDirectory().get(self.root.row_keys, key);
    const head = if (value) |encoded| blk: {
        const found = try self.observeHead(.{ .partition = target, .document = try Row.indexDocument(encoded) }, guard) orelse return error.InvalidDocumentRow;
        if (found != .live) return error.InvalidDocumentRow;
        break :blk found;
    } else null;
    try authorize(guard);
    return head;
}

/// A point lookup can bind a live declaration or a principal-owned retained
/// collection. Both the key and the logical row use that exact declaration.
pub fn readRow(self: *Self, output: std.mem.Allocator, request: Row.Read, principal: u64, guard: Guard) !Row.View {
    defer _ = self.scratch.reset(.retain_capacity);
    try request.validate();
    try authorize(guard);
    try self.requireReady();
    try self.requirePartition(request.target);
    const view = if (request.source) |receipt| pinned: {
        _ = try self.collectionCursor(receipt, principal, guard);
        const source = try Collection.load(self.scratch.allocator(), self.objects, receipt.source);
        if (!std.meta.eql(source.request, receipt.request) or !std.meta.eql(source.cut, receipt.cut)) return error.DocumentReadConflict;
        const rows = source.rows orelse return error.InvalidDocumentRow;
        break :pinned try self.rowAt(output, request, source.cut, source.heads_root, rows.keys, rows.declared);
    } else current: {
        try self.requireCurrent(request.target);
        break :current try self.rowAt(output, request, self.collectionCut(), self.root.documents_root, self.root.row_keys, self.root.declared);
    };
    errdefer view.deinit(output);
    try authorize(guard);
    return view;
}

fn rowAt(self: *Self, output: std.mem.Allocator, request: Row.Read, cut: collection.Cut, heads: ?pages.Reference, keys: ?pages.Reference, logical: Declaration.Stored) !Row.View {
    try request.target.requireSame(cut.target);
    if (logical.declaration.configuration.representation != .sql_row or logical.retired or
        !std.meta.eql(logical.declaration.interpretation, cut.target.interpretation)) return error.InvalidDocumentRow;
    const memory = self.scratch.allocator();
    var view: Row.View = .{ .cut = cut, .head = null, .value = null };
    const key = if (request.selection == .key) try request.selection.key.decode(memory, f.Collation.max_sort_key_bytes) else null;
    const id = if (key) |bytes| try Row.indexDocument(try self.rowDirectory().get(keys, bytes) orelse return view) else request.selection.document;
    view.head = try self.lookupHeadAt(heads, cut, id);
    if (view.head == null or view.head.? == .deleted) {
        if (key != null) return error.InvalidDocumentRow;
        return view;
    }
    var selected = try Declaration.load(memory, self.objects, logical);
    defer selected.deinit();
    const row = try self.projectRow(memory, view.head.?.live.cut, logical, selected.definition.schema, @min(request.max_bytes, logical.declaration.limits.read_bytes));
    var key_buffer: [f.Collation.max_sort_key_bytes]u8 = undefined;
    const stored_key = try row.row.storageKey(selected.definition.schema, &key_buffer);
    if (key) |expected| if (!std.mem.eql(u8, expected, stored_key)) return error.InvalidDocumentRow;
    const Binary = @import("DirectBinary.zig");
    const encoded = try Binary.encode(output, row.bytes);
    errdefer output.free(encoded.base64);
    view.value = .{ .payload = encoded, .key = try Binary.encode(output, stored_key) };
    return view;
}

const ProjectedRow = struct { row: f.TableRow.Row, bytes: []const u8 };

fn projectRow(self: *Self, memory: std.mem.Allocator, head: doc.Cut, logical: Declaration.Stored, schema: f.TableSchema.Schema, limit: u64) !ProjectedRow {
    const state = try Row.load(memory, self.objects, head.state) orelse return error.InvalidDocumentRow;
    try head.target.requireHistorical(state.target);
    if (state.payload.bytes > limit) return error.DocumentReadLimitExceeded;
    const bytes = try self.loadBytes(memory, "document-payloads", state.payload);
    const same = std.meta.eql(state.declared, logical);
    var physical = if (same) null else @as(?Declaration.Owned, try Declaration.load(memory, self.objects, state.declared));
    defer if (physical) |*owned| owned.deinit();
    const before = if (physical) |v| v.definition.schema else schema;
    const row = (try f.TableRow.decodeInto(memory, before, bytes)).row();
    if (!std.meta.eql(try Row.documentId(logical.declaration.interpretation.object, row.identity), head.target.document)) return error.InvalidDocumentRow;
    if (same) return .{ .row = row, .bytes = bytes };
    const mapping = try Declaration.rowProjection(before, schema);
    const cells = try memory.alloc(f.Types.Values.Cell, schema.columns.len);
    const projected: f.TableRow.Row = .{ .identity = row.identity, .cells = try mapping.row(row.cells, cells) };
    const size = try projected.encodedSize(schema);
    if (size > limit) return error.DocumentReadLimitExceeded;
    return .{ .row = projected, .bytes = try projected.encode(schema, try memory.alloc(u8, size)) };
}

/// Evaluate all matches against the original head directory. Candidate roots
/// become visible together with the exact SQL counts at one WAL position.
pub fn applyRowStatement(self: *Self, request: Statement.Request, payload: []const u8, guard: Guard) !Statement.Receipt {
    return self.applyRowStatementAt(request, payload, null, guard);
}

fn applyRowStatementAt(self: *Self, request: Statement.Request, payload: []const u8, frozen: ?p.Transaction.DocumentGuard, guard: Guard) !Statement.Receipt {
    defer _ = self.scratch.reset(.retain_capacity);
    try request.validate();
    try authorize(guard);
    try self.requireReady();
    const target = request.basis.source.target;
    try self.requirePartition(target);
    if (request.plan.bytes != payload.len or !std.meta.eql(request.plan.sha256, Evidence.hash(payload))) return error.InvalidDocumentStatement;
    if (try self.findOutcome(request.operation)) |existing| {
        if (existing != .rows or !std.meta.eql(existing.rows.request, request)) return error.DocumentOperationConflict;
        try authorize(guard);
        return existing.rows;
    }
    try self.requireCurrent(target);
    if (self.root.declared.declaration.configuration.representation != .sql_row) return error.InvalidDocumentRow;
    const current = self.collectionCut();
    if (frozen) |begin| {
        if (!self.private_evaluation or !std.meta.eql(request.basis, begin)) return error.TransactionConflict;
    } else try request.basis.requireUnchanged(.{ .source = current });
    var declared = try Declaration.load(self.allocator, self.objects, self.root.declared);
    defer declared.deinit();
    var plan = try f.TableDmlCodec.decode(self.allocator, declared.definition.schema, payload);
    defer plan.deinit();
    if (std.meta.activeTag(plan.plan.action) != request.kind) return error.InvalidDocumentStatement;
    const original_root = self.root;
    const position = try self.nextPosition();
    var evaluation: RowEvaluation = .{
        .owner = self,
        .request = request,
        .plan = plan.plan,
        .original = original_root,
        .source = current,
        .guard = guard,
        .scratch = .init(self.allocator),
        .remaining_rows = self.options.statement_scan_rows,
        .remaining_bytes = self.options.statement_scan_bytes,
    };
    defer evaluation.scratch.deinit();
    evaluation.changes.update("transit.document.sql.changes.v1\x00");
    const next = evaluate: {
        const outer_private = self.private_evaluation;
        const outer_position = self.statement_position;
        self.private_evaluation = true;
        self.statement_position = position;
        defer {
            self.root = original_root;
            self.private_evaluation = outer_private;
            self.statement_position = outer_position;
        }
        try evaluation.run();
        break :evaluate self.root;
    };
    const result: Statement.Receipt = .{ .state = .applied, .reason = .none, .request = request, .accepted = position, .matched = evaluation.matched, .changed = evaluation.changed, .changes_digest = evaluation.changes.finalResult() };
    return self.publishRows(next, result, payload, guard);
}

/// Cancellation and deterministic refusal race successful publication at the
/// same partition WAL. Replaying any of them returns the original decision.
pub fn settleRows(self: *Self, request: Statement.Request, payload: []const u8, cancel: bool, guard: Guard) !Statement.Receipt {
    try request.validate();
    try self.requirePartition(request.basis.source.target);
    if (request.plan.bytes != payload.len or !std.meta.eql(request.plan.sha256, Evidence.hash(payload))) return error.InvalidDocumentStatement;
    if (try self.originalOutcome(request.operation, guard)) |existing| {
        if (existing != .rows or !std.meta.eql(existing.rows.request, request)) return error.DocumentOperationConflict;
        return existing.rows;
    }
    const reason: Statement.Reason = if (cancel) .none else reason: {
        return self.applyRowStatement(request, payload, guard) catch |err| switch (err) {
            error.DocumentPartitionConflict => break :reason .definition_changed,
            error.TransactionConflict => break :reason .data_changed,
            error.DuplicatePrimaryKey => break :reason .duplicate_key,
            error.DocumentMutationLimitExceeded, error.DocumentStatementScanLimit => break :reason .work_limit,
            error.TableCheckViolation => break :reason .check_violation,
            else => return err,
        };
    };
    return self.publishRows(self.root, .{ .request = request, .state = if (cancel) .cancelled else .rejected, .reason = reason, .accepted = try self.nextPosition(), .matched = 0, .changed = 0, .changes_digest = Evidence.hash("transit.document.sql.changes.v1\x00") }, payload, guard);
}

fn publishRows(self: *Self, candidate: Records.Root, result: Statement.Receipt, payload: []const u8, guard: Guard) !Statement.Receipt {
    try result.validate();
    try self.beginCandidate();
    defer self.store.end();
    _ = try self.stageBytes("document-payloads", payload);
    const evidence = try Evidence.stageCandidate(&self.store, .{ .rows = result });
    var next = candidate;
    next.next_lsn = result.accepted.next_lsn;
    next.operations_root = try self.tree().put(next.operations_root, try operationKey(result.request.operation), try self.encodeValue(evidence));
    try self.publishRecord(.{ .definition = p.Growth.current_definition, .previous_commitment = self.commitment, .root = next, .action = .{ .rows = result }, .evidence = evidence }, .row_delta, guard);
    return result;
}

const RowEvaluation = struct {
    owner: *Self,
    request: Statement.Request,
    plan: f.TableDml.Plan,
    original: Records.Root,
    source: collection.Cut,
    changes: std.crypto.hash.sha2.Sha256 = .init(.{}),
    guard: Guard,
    scratch: std.heap.ArenaAllocator,
    remaining_rows: u64,
    remaining_bytes: u64,
    matched: u64 = 0,
    changed: u64 = 0,

    fn run(self: *RowEvaluation) !void {
        if (self.plan.action == .insert) {
            for (self.plan.action.insert) |cells| {
                _ = self.scratch.reset(.retain_capacity);
                const op = try self.child();
                try self.write(.{ .identity = .{ .origin = op.principal, .operation = op.operation, .ordinal = 0 }, .cells = cells }, op, null);
                self.matched += 1;
                self.changed += 1;
            }
            return;
        }
        var key_cells: [f.TableSchema.max_columns]f.Types.Values.Cell = undefined;
        if (try self.plan.primaryKeyEquality(&key_cells)) |key| {
            var key_buffer: [f.Collation.max_sort_key_bytes]u8 = undefined;
            const encoded = try f.Collation.encodePrimaryKeySortKey(self.plan.schema, key, false, &key_buffer);
            const value = try self.owner.rowDirectory().get(self.original.row_keys, encoded) orelse return;
            const id = try Row.indexDocument(value);
            const head = try self.owner.lookupHeadAt(self.original.documents_root, self.source, id) orelse return error.InvalidDocumentRow;
            if (head != .live) return error.InvalidDocumentRow;
            try self.visit(head);
            return;
        }
        var after: ?pages.Key = null;
        while (true) {
            try authorize(self.guard);
            const page = try self.owner.tree().scan(self.original.documents_root, after);
            for (page.entries) |slot| {
                const entry = slot orelse break;
                if (entry.key.len != 16) return error.InvalidDocumentRow;
                const head = try self.owner.decodeHeadAt(entry.value, self.source, entry.key.data[0..16].*);
                try self.visit(head);
            }
            after = page.next;
            if (after == null) return;
        }
    }

    fn child(self: *RowEvaluation) !d.Operation {
        const op = try self.request.child(self.changed);
        if (try self.owner.findOutcome(op) != null) return error.DocumentOperationConflict;
        return op;
    }

    fn visit(self: *RowEvaluation, head: collection.Head) !void {
        _ = self.scratch.reset(.retain_capacity);
        _ = self.owner.scratch.reset(.retain_capacity);
        if (self.remaining_rows == 0) return error.DocumentStatementScanLimit;
        self.remaining_rows -= 1;
        if (head == .deleted) return;
        const memory = self.scratch.allocator();
        const projected = try self.owner.projectRow(memory, head.live.cut, self.original.declared, self.plan.schema, self.original.declared.declaration.limits.read_bytes);
        if (projected.bytes.len > self.remaining_bytes) return error.DocumentStatementScanLimit;
        self.remaining_bytes -= projected.bytes.len;
        if (!try self.plan.matches(projected.row.cells)) return;
        self.matched += 1;
        if (self.plan.action == .update) {
            var updated_cells: [f.TableSchema.max_columns]f.Types.Values.Cell = undefined;
            const updated = try self.plan.schema.update(projected.row.cells, self.plan.action.update, &updated_cells);
            const row: f.TableRow.Row = .{ .identity = projected.row.identity, .cells = updated };
            const bytes = try row.encode(self.plan.schema, try memory.alloc(u8, try row.encodedSize(self.plan.schema)));
            if (std.mem.eql(u8, bytes, projected.bytes)) return;
            try self.writeBytes(row.identity, try self.child(), head.live.cut, bytes);
        } else {
            const receipt = try self.owner.delete(.{ .operation = try self.child(), .expected = head.live.cut }, self.guard);
            self.recordChange("D", head.live.cut.target.document, receipt.deleted_revision, head.live.cut.state);
        }
        self.changed += 1;
    }

    fn write(self: *RowEvaluation, row: f.TableRow.Row, op: d.Operation, previous: ?doc.Cut) !void {
        const size = try row.encodedSize(self.plan.schema);
        if (size > self.original.declared.declaration.limits.change_bytes) return error.DocumentMutationLimitExceeded;
        const bytes = try row.encode(self.plan.schema, try self.scratch.allocator().alloc(u8, size));
        return self.writeBytes(row.identity, op, previous, bytes);
    }

    fn writeBytes(self: *RowEvaluation, identity: f.TableRow.Identity, op: d.Operation, previous: ?doc.Cut, bytes: []const u8) !void {
        const definition = self.original.declared.declaration;
        const id = try Row.documentId(definition.interpretation.object, identity);
        const epoch: u64 = if (previous) |cut| cut.merge_epoch else 1;
        const replica: ?doc.Replica = if (definition.configuration.profile == .causal_crdt) rep: {
            const replica_id = Statement.replica(op.principal);
            const known = try self.owner.getReplicaState(id, replica_id);
            const prior: u64 = if (known != null and known.?.replica.epoch == epoch) known.?.replica.sequence else 0;
            break :rep .{ .id = replica_id, .epoch = epoch, .preceding_sequence = prior, .sequence = try std.math.add(u64, prior, 1) };
        } else null;
        const mutation: doc.Mutation = .{
            .target = .{ .partition = self.request.basis.source.target, .document = id },
            .operation = op,
            .operations = 1,
            .payload = .{ .bytes = bytes.len, .sha256 = Evidence.hash(bytes) },
            .lineage = .{ .profile = definition.configuration.profile, .merge_epoch = epoch, .base_revision = if (previous) |cut| cut.accepted_revision else 0, .replica = replica, .parent_revision = null, .raw_span = null },
        };
        const receipt = if (replica == null) try self.owner.applyOrdered(mutation, bytes, self.guard) else try self.owner.applyCausal(mutation, bytes, self.guard);
        self.recordChange("W", id, receipt.accepted_revision, receipt.state);
    }

    fn recordChange(self: *RowEvaluation, kind: *const [1]u8, id: [16]u8, revision: u64, state: d.Content) void {
        self.changes.update(kind);
        self.changes.update(&id);
        var number: [8]u8 = undefined;
        std.mem.writeInt(u64, &number, revision, .big);
        self.changes.update(&number);
        std.mem.writeInt(u64, &number, state.bytes, .big);
        self.changes.update(&number);
        self.changes.update(&state.sha256);
    }
};

fn rowKeyAtHead(self: *Self, head: collection.LiveHead, output: []u8) ![]const u8 {
    const scratch = self.scratch.allocator();
    const state = try Row.load(scratch, self.objects, head.cut.state) orelse return error.InvalidDocumentRow;
    try head.cut.target.requireHistorical(state.target);
    var declared = try Declaration.load(scratch, self.objects, state.declared);
    defer declared.deinit();
    const payload = try self.loadBytes(scratch, "document-payloads", state.payload);
    const row = (try f.TableRow.decodeInto(scratch, declared.definition.schema, payload)).row();
    if (!std.meta.eql(try Row.documentId(declared.definition.object, row.identity), head.cut.target.document)) return error.InvalidDocumentRow;
    return row.storageKey(declared.definition.schema, output);
}

fn applyRow(self: *Self, mutation: doc.Mutation, payload: []const u8, guard: Guard) !doc.MutationReceipt {
    if (mutation.operations != 1 or mutation.lineage.raw_span != null or mutation.lineage.parent_revision != null) return error.InvalidDocumentRow;
    const scratch = self.scratch.allocator();
    const declared = try Declaration.load(scratch, self.objects, self.root.declared);
    const schema = declared.definition.schema;
    const row = (try f.TableRow.decodeInto(scratch, schema, payload)).row();
    try schema.validateWrite(row.cells);
    const id = try Row.documentId(declared.definition.object, row.identity);
    if (!std.meta.eql(id, mutation.target.document)) return error.InvalidDocumentRow;
    var old_key: [f.Collation.max_sort_key_bytes]u8 = undefined;
    const head = try self.getDocumentHead(id);
    if (mutation.lineage.base_revision != (if (head) |h| h.cut.accepted_revision else 0)) return error.DocumentRevisionConflict;
    if (head == null and (row.identity.origin != mutation.operation.principal or row.identity.operation != mutation.operation.operation)) return error.InvalidDocumentRow;
    const previous = if (head) |h| try self.rowKeyAtHead(h, &old_key) else null;
    var next_key: [f.Collation.max_sort_key_bytes]u8 = undefined;
    const next = try row.storageKey(schema, &next_key);
    const claimed = try self.rowDirectory().get(self.root.row_keys, next);
    if (claimed) |owner| {
        if (!std.meta.eql(id, try Row.indexDocument(owner))) return error.DuplicatePrimaryKey;
        if (previous == null or !std.mem.eql(u8, previous.?, next)) return error.InvalidDocumentRow;
    }
    if (previous) |old| {
        const current = try self.rowDirectory().get(self.root.row_keys, old) orelse return error.InvalidDocumentRow;
        if (!std.meta.eql(id, try Row.indexDocument(current))) return error.InvalidDocumentRow;
    }
    const state: Row = .{ .definition = p.Growth.current_definition, .target = mutation.target, .declared = self.root.declared, .payload = mutation.payload };
    var encoded: [Row.max_bytes]u8 = undefined;
    return self.acceptMutation(mutation, payload, try state.encode(&encoded), 0, .{ .row = .{ .previous = previous, .next = next } }, guard);
}

/// Evaluate a canonical causal map-tree change, seal private .tseg records,
/// then publish exactly one fenced WAL decision. No supplied state is accepted.
pub fn applyCausal(self: *Self, mutation: doc.Mutation, payload: []const u8, guard: Guard) !doc.MutationReceipt {
    defer _ = self.scratch.reset(.retain_capacity);
    try mutation.validate();
    try self.requirePartition(mutation.target.partition);
    try authorize(guard);
    try self.requireReady();
    if (payload.len != mutation.payload.bytes or !std.mem.eql(u8, &Evidence.hash(payload), &mutation.payload.sha256)) return error.InvalidDocumentMutation;
    if (try self.findOutcome(mutation.operation)) |existing| {
        if (existing != .mutation) return error.DocumentOperationConflict;
        try existing.mutation.requireMutation(mutation);
        try authorize(guard);
        return existing.mutation;
    }
    if (mutation.lineage.profile != .causal_crdt) return error.InvalidDocumentLineage;
    try self.requireCurrent(mutation.target.partition);
    const limits = self.root.declared.declaration.limits;
    if (self.root.declared.declaration.configuration.representation == .sql_row) {
        if (payload.len > limits.change_bytes) return error.DocumentMutationLimitExceeded;
        return self.applyRow(mutation, payload, guard);
    }
    if (payload.len > limits.change_bytes or mutation.operations > limits.operations_per_change) return error.DocumentMutationLimitExceeded;
    var decoder = try LogicalChange.Decoder.init(payload);
    const header = decoder.header;
    if (!std.mem.eql(u8, &header.definition, &p.Growth.definition_bytes)) return error.IncompatibleDefinition;
    const replica = mutation.lineage.replica orelse return error.InvalidDocumentLineage;
    if (mutation.lineage.profile != .causal_crdt or mutation.lineage.raw_span != null or mutation.lineage.parent_revision != null or
        self.root.declared.declaration.configuration.profile != .causal_crdt or
        !std.mem.eql(u8, &header.document, &mutation.target.document) or header.epoch != mutation.lineage.merge_epoch or
        !std.mem.eql(u8, &header.replica, &replica.id) or header.epoch != replica.epoch or header.sequence != replica.sequence or
        header.preceding_sequence != replica.preceding_sequence or header.operations != mutation.operations) return error.InvalidDocumentLineage;
    // Validate the complete input before staging, including trailing bytes.
    while (try decoder.next() != null) {}
    const head = try self.getDocumentHead(mutation.target.document);
    var base: LogicalIndex = .{};
    var summary: LogicalTree.Summary = .{};
    if (head) |h| {
        const state = try Logical.load(self.scratch.allocator(), self.objects, h.cut.state);
        try mutation.target.requireHistorical(state.target);
        if (state.layout != .causal_map) return error.DocumentLogicalLayoutMismatch;
        if (state.epoch != header.epoch) return error.DocumentEpochFenced;
        base.root = state.index;
        summary.conflicts = state.conflicts;
    }
    var history_key: [25]u8 = undefined;
    history_key[0] = 'H';
    history_key[1..17].* = header.replica;
    std.mem.writeInt(u64, history_key[17..25], header.sequence, .big);
    const history = try LogicalIndex.Key.init(&history_key);
    if (try base.get(&self.logical_store, history)) |entry| {
        if (entry.len != 48 or !std.mem.eql(u8, entry.data[16..48], &mutation.payload.sha256)) return error.DocumentReplicaConflict;
        const original_operation: d.Operation = .{ .scope = mutation.operation.scope, .principal = std.mem.readInt(u64, entry.data[0..8], .big), .operation = std.mem.readInt(u64, entry.data[8..16], .big) };
        const outcome = try self.findOutcome(original_operation) orelse return error.InvalidLogicalState;
        if (outcome != .mutation) return error.InvalidLogicalState;
        var expected = outcome.mutation.mutation;
        expected.operation = mutation.operation;
        if (!std.meta.eql(expected, mutation)) return error.DocumentReplicaConflict;
        return self.acceptCausalAlias(mutation, outcome.mutation, guard);
    }
    var logical_tree: LogicalTree = .{ .epoch = header.epoch, .index = try self.logical_store.begin(base, self.options.index_work_bytes), .summary = summary, .limits = .{ .depth = limits.path_depth, .conflicts = limits.unresolved_conflicts, .steps = limits.read_steps } };
    defer self.logical_store.abort();
    decoder = try LogicalChange.Decoder.init(payload);
    var ordinal: u16 = 0;
    while (try decoder.next()) |op| : (ordinal += 1) try logical_tree.applyOperation(&self.logical_store, header.dot(ordinal), op);
    var identity: [48]u8 = undefined;
    std.mem.writeInt(u64, identity[0..8], mutation.operation.principal, .big);
    std.mem.writeInt(u64, identity[8..16], mutation.operation.operation, .big);
    identity[16..48].* = mutation.payload.sha256;
    logical_tree.index = try logical_tree.index.put(&self.logical_store, history, try LogicalIndex.Value.init(&identity));
    const sealed = try self.logical_store.seal(logical_tree.index);
    const state: Logical.State = .{ .definition = p.Growth.current_definition, .target = mutation.target, .epoch = header.epoch, .conflicts = logical_tree.summary.conflicts, .layout = .causal_map, .nodes = 0, .parts = 0, .index = sealed.root.? };
    var bytes: [Logical.max_bytes]u8 = undefined;
    return self.acceptMutation(mutation, payload, try Logical.encode(state, &bytes), logical_tree.summary.conflicts, .tree, guard);
}

/// Conditional ordered create/root replacement or ordinal-path subtree replacement.
/// No publication occurs until the complete input and resulting tree are valid.
pub fn applyOrdered(self: *Self, mutation: doc.Mutation, payload: []const u8, guard: Guard) !doc.MutationReceipt {
    defer _ = self.scratch.reset(.retain_capacity);
    try mutation.validate();
    try self.requirePartition(mutation.target.partition);
    try authorize(guard);
    try self.requireReady();
    if (payload.len != mutation.payload.bytes or !std.mem.eql(u8, &Evidence.hash(payload), &mutation.payload.sha256)) return error.InvalidDocumentMutation;
    if (try self.findOutcome(mutation.operation)) |existing| {
        if (existing != .mutation) return error.DocumentOperationConflict;
        try existing.mutation.requireMutation(mutation);
        try authorize(guard);
        return existing.mutation;
    }
    if (mutation.lineage.profile != .versioned) return error.InvalidDocumentLineage;
    try self.requireCurrent(mutation.target.partition);
    const limits = self.root.declared.declaration.limits;
    if (self.root.declared.declaration.configuration.representation == .sql_row) {
        if (payload.len > limits.change_bytes) return error.DocumentMutationLimitExceeded;
        return self.applyRow(mutation, payload, guard);
    }
    if (payload.len > limits.change_bytes or mutation.operations != 1) return error.DocumentMutationLimitExceeded;
    if (mutation.lineage.parent_revision != null) return self.applyOrderedMerge(mutation, payload, guard);
    var decoder = try OrderedChange.Decoder.init(payload);
    const header = decoder.header;
    if (!std.mem.eql(u8, &header.definition, &p.Growth.definition_bytes)) return error.IncompatibleDefinition;
    if (mutation.lineage.profile != .versioned or self.root.declared.declaration.configuration.profile != .versioned or
        mutation.lineage.replica != null or mutation.lineage.parent_revision != null or mutation.lineage.raw_span != null or
        !std.mem.eql(u8, &header.document, &mutation.target.document) or header.epoch != mutation.lineage.merge_epoch or
        header.expected_revision != mutation.lineage.base_revision) return error.InvalidDocumentLineage;
    if (header.path.len / 4 > limits.path_depth) return error.DocumentDepthLimitExceeded;
    const frames = try self.scratch.allocator().alloc(OrderedChange.Frame, @as(usize, limits.path_depth) + 1);
    var validator: OrderedChange.Validator = .{ .frames = frames };
    while (try decoder.nextPart() != null) {}
    while (try decoder.next()) |node| try validator.push(node);
    try validator.finish();
    const head = try self.getDocumentHead(mutation.target.document);
    var base: LogicalIndex = .{};
    var count: u64 = 0;
    if (head) |h| {
        if (header.epoch != h.cut.merge_epoch) return error.DocumentEpochFenced;
        if (header.expected_revision != h.cut.accepted_revision) return error.DocumentRevisionConflict;
        const state = try Logical.load(self.scratch.allocator(), self.objects, h.cut.state);
        try mutation.target.requireHistorical(state.target);
        if (state.layout != .ordered) return error.DocumentLogicalLayoutMismatch;
        if (state.epoch != header.epoch) return error.DocumentEpochFenced;
        base.root = state.index;
        count = state.nodes;
    } else if (header.expected_revision != 0 or header.epoch != 1) return error.InvalidDocumentLineage;
    var budget: Ordered.Budget = .{ .remaining = limits.read_steps };
    var start: u64 = 0;
    var end = count;
    var depth: u32 = 0;
    if (header.path.len != 0) {
        start = try Ordered.resolve(base, &self.logical_store, header.path, count, &budget);
        end = try Ordered.subtreeEnd(base, &self.logical_store, start, count, &budget);
        depth = (try Ordered.node(base, &self.logical_store, start, &budget)).depth;
    }
    var builder = try Ordered.Builder.init(&self.logical_store, self.options.index_work_bytes, frames, &budget);
    defer self.logical_store.abort();
    // A subtree patch preserves the envelope's raw parts. A root replacement
    // supplies its complete new envelope, allowing deliberate part removal.
    if (header.path.len != 0) try builder.copyParts(base);
    decoder = try OrderedChange.Decoder.init(payload);
    while (try decoder.nextPart()) |part| try builder.addPart(part);
    var ordinal: u64 = 0;
    while (ordinal < start) : (ordinal += 1) try builder.copyNode(base, ordinal);
    while (try decoder.next()) |node| try builder.add(node, depth);
    ordinal = end;
    while (ordinal < count) : (ordinal += 1) try builder.copyNode(base, ordinal);
    const sealed = try builder.finish();
    if (builder.validator.conflicts > limits.unresolved_conflicts) return error.DocumentConflictLimitExceeded;
    const state: Logical.State = .{ .definition = p.Growth.current_definition, .target = mutation.target, .epoch = header.epoch, .conflicts = @intCast(builder.validator.conflicts), .layout = .ordered, .nodes = builder.count, .parts = builder.parts, .index = sealed.root.? };
    var bytes: [Logical.max_bytes]u8 = undefined;
    return self.acceptMutation(mutation, payload, try Logical.encode(state, &bytes), state.conflicts, .tree, guard);
}

fn applyOrderedMerge(self: *Self, mutation: doc.Mutation, payload: []const u8, guard: Guard) !doc.MutationReceipt {
    const merge = try doc.Merge.Inputs.decode(self.scratch.allocator(), payload);
    const head = (try self.getDocumentHead(mutation.target.document)) orelse return error.DocumentHistoryUnavailable;
    if (!std.meta.eql(head.cut, merge.expected)) return error.DocumentRevisionConflict;
    if (mutation.lineage.profile != .versioned or self.root.declared.declaration.configuration.profile != .versioned or
        mutation.lineage.replica != null or mutation.lineage.raw_span != null or !std.meta.eql(mutation.target, merge.expected.target) or
        mutation.lineage.base_revision != merge.expected.accepted_revision or mutation.lineage.merge_epoch != merge.expected.merge_epoch or
        mutation.lineage.parent_revision.? != merge.left.through_revision or mutation.operation.principal != merge.base.request.operation.principal) return error.InvalidDocumentMerge;
    const Walker = @import("DocumentOrderedMerge.zig");
    var inputs: [3]Walker.Input = undefined;
    for ([_]doc.Read.Receipt{ merge.base, merge.left, merge.right }, &inputs) |pin, *input| {
        _ = try self.readCursor(pin, guard);
        const revision = try self.pinnedRevision(pin.cut, pin.through_revision);
        const state = try Logical.load(self.scratch.allocator(), self.objects, revision.state);
        try mutation.target.requireHistorical(state.target);
        if (state.layout != .ordered or state.epoch != merge.expected.merge_epoch) return error.DocumentLogicalLayoutMismatch;
        input.* = .{ .index = .{ .root = state.index }, .nodes = state.nodes, .parts = state.parts };
    }
    const limits = self.root.declared.declaration.limits;
    const frames = try self.scratch.allocator().alloc(OrderedChange.Frame, @as(usize, limits.path_depth) + 1);
    var budget: Ordered.Budget = .{ .remaining = limits.read_steps };
    var builder = try Ordered.Builder.init(&self.logical_store, self.options.index_work_bytes, frames, &budget);
    defer self.logical_store.abort();
    const index = try Walker.build(self.scratch.allocator(), &builder, inputs);
    if (builder.validator.conflicts > limits.unresolved_conflicts) return error.DocumentConflictLimitExceeded;
    const state: Logical.State = .{ .definition = p.Growth.current_definition, .target = mutation.target, .epoch = merge.expected.merge_epoch, .conflicts = @intCast(builder.validator.conflicts), .layout = .ordered, .nodes = builder.count, .parts = builder.parts, .index = index.root.? };
    var encoded: [Logical.max_bytes]u8 = undefined;
    return self.acceptMutation(mutation, payload, try Logical.encode(state, &encoded), state.conflicts, .tree, guard);
}

/// A protected source supplies bounded verified windows. An accepted original
/// is resolved before opening its source again, including after source closure.
pub fn applyProfileSource(self: *Self, original: @import("DocumentProfileTree.zig").Original, memory: std.mem.Allocator, window: []u8, source: anytype, guard: Guard) !doc.MutationReceipt {
    const Profile = @import("DocumentProfileTree.zig");
    defer _ = self.scratch.reset(.retain_capacity);
    const payload = try original.encode(memory);
    const mutation = original.boundMutation(payload);
    try mutation.validate();
    try self.requirePartition(mutation.target.partition);
    try authorize(guard);
    try self.requireReady();
    if (try self.findOutcome(mutation.operation)) |existing| {
        if (existing != .mutation) return error.DocumentOperationConflict;
        try existing.mutation.requireMutation(mutation);
        try authorize(guard);
        return existing.mutation;
    }
    try self.requireCurrent(mutation.target.partition);
    const declaration = self.root.declared.declaration;
    if (declaration.configuration.representation != .tree) return error.InvalidDocumentRow;
    if (mutation.lineage.profile != declaration.configuration.profile or payload.len > declaration.limits.change_bytes or window.len == 0) return error.DocumentMutationLimitExceeded;
    const head = try self.getDocumentHead(mutation.target.document);
    if (original.expected) |cut| {
        if (head == null or !std.meta.eql(head.?.cut, cut)) return error.DocumentRevisionConflict;
    } else if (head != null) return error.DocumentRevisionConflict;
    const workspace = try Profile.allocateWorkspace(memory, original.binding.interpretation, declaration.limits.path_depth);
    var budget: Ordered.Budget = .{ .remaining = declaration.limits.read_steps };
    // Every private put consumes a step. A complete pending slab produces
    // at most one bounded segment, with at most one final partial segment.
    const segments = try std.math.divCeil(u64, budget.remaining, self.logical_store.pending.len);
    const segment_bytes = try std.math.mul(u64, segments, self.logical_store.segment.len);
    try source.reserveBuild(try std.math.add(u64, self.options.index_work_bytes, segment_bytes));
    var candidate = try Profile.init(&self.logical_store, original.binding, original.part, workspace, self.options.index_work_bytes, &budget);
    defer candidate.deinit();
    var offset: u64 = 0;
    if (original.part.bytes == 0) try candidate.write(0, "");
    while (offset < original.part.bytes) {
        try authorize(guard);
        const bytes = try source.read(offset, window);
        if (bytes.len == 0 or bytes.len > window.len or bytes.len > original.part.bytes - offset) return error.DocumentProfilePartConflict;
        try candidate.write(offset, bytes);
        offset += bytes.len;
    }
    const sealed = try candidate.finish();
    const state: Logical.State = .{ .definition = p.Growth.current_definition, .target = mutation.target, .epoch = mutation.lineage.merge_epoch, .conflicts = 0, .layout = .ordered, .nodes = sealed.nodes, .parts = sealed.parts, .index = sealed.index };
    var encoded: [Logical.max_bytes]u8 = undefined;
    return self.acceptMutation(mutation, payload, try Logical.encode(state, &encoded), state.conflicts, .tree, guard);
}

fn acceptCausalAlias(self: *Self, mutation: doc.Mutation, original: doc.MutationReceipt, guard: Guard) !doc.MutationReceipt {
    var receipt = original;
    receipt.mutation = mutation;
    receipt.accepted = try self.nextPosition();
    const evidence = try Evidence.stage(self.objects, .{ .mutation = receipt });
    try self.store.begin(self.options.index_work_bytes);
    defer self.store.end();
    var root = self.root;
    root.next_lsn = receipt.accepted.next_lsn;
    root.operations_root = try self.tree().put(root.operations_root, try operationKey(mutation.operation), try self.encodeValue(evidence));
    try self.publishRecord(.{ .definition = p.Growth.current_definition, .previous_commitment = self.commitment, .root = root, .action = .{ .mutation = receipt }, .evidence = evidence }, .row_delta, guard);
    return receipt;
}

/// Opaque receipt-owner component seam. Logical documents must use applyCausal/applyOrdered;
/// this seam cannot introduce or replace an integrated logical root.
pub fn applyMutation(self: *Self, mutation: doc.Mutation, payload_bytes: []const u8, state_bytes: []const u8, unresolved_conflicts: u16, guard: Guard) !doc.MutationReceipt {
    if (std.mem.startsWith(u8, state_bytes, Logical.magic) or std.mem.startsWith(u8, state_bytes, Row.magic)) return error.DocumentLogicalEvaluationRequired;
    return self.acceptMutation(mutation, payload_bytes, state_bytes, unresolved_conflicts, .raw, guard);
}

fn acceptMutation(
    self: *Self,
    mutation: doc.Mutation,
    payload_bytes: []const u8,
    state_bytes: []const u8,
    unresolved_conflicts: u16,
    format: MutationFormat,
    guard: Guard,
) !doc.MutationReceipt {
    defer _ = self.scratch.reset(.retain_capacity);
    try mutation.validate();
    try self.requirePartition(mutation.target.partition);
    try authorize(guard);
    try self.requireReady();

    if (try self.findOutcome(mutation.operation)) |existing| {
        if (existing != .mutation) return error.DocumentOperationConflict;
        try existing.mutation.requireMutation(mutation);
        try authorize(guard);
        return existing.mutation;
    }
    try self.requireCurrent(mutation.target.partition);
    if ((format == .row) != (self.root.declared.declaration.configuration.representation == .sql_row)) return error.InvalidDocumentRow;

    const limits = self.root.declared.declaration.limits;
    if (mutation.operations > limits.operations_per_change or
        payload_bytes.len == 0 or
        payload_bytes.len > limits.change_bytes or
        state_bytes.len == 0 or
        unresolved_conflicts > limits.unresolved_conflicts)
    {
        return error.DocumentMutationLimitExceeded;
    }
    if (mutation.payload.bytes != payload_bytes.len or
        !std.mem.eql(u8, &Evidence.hash(payload_bytes), &mutation.payload.sha256))
    {
        return error.InvalidDocumentMutation;
    }
    if (mutation.lineage.profile != self.root.declared.declaration.configuration.profile) {
        return error.InvalidDocumentLineage;
    }

    const current_head = try self.getDocumentHead(mutation.target.document);
    if (current_head) |head| {
        if (format == .raw and try Logical.isLogical(self.objects, head.cut.state)) return error.DocumentLogicalEvaluationRequired;
        if (mutation.lineage.merge_epoch != head.cut.merge_epoch) {
            return error.DocumentEpochFenced;
        }
        if (mutation.lineage.base_revision < head.cut.retained_from) {
            return error.DocumentHistoryUnavailable;
        }
        if (mutation.lineage.base_revision > head.cut.accepted_revision) {
            return error.DocumentRevisionBeyondCut;
        }
        if (mutation.lineage.parent_revision) |parent| {
            if (parent < head.cut.retained_from) return error.DocumentHistoryUnavailable;
            if (parent > head.cut.accepted_revision) return error.DocumentRevisionBeyondCut;
        }
    } else {
        if (mutation.lineage.base_revision != 0 or
            mutation.lineage.parent_revision != null or
            mutation.lineage.merge_epoch != 1)
        {
            return error.InvalidDocumentLineage;
        }
    }

    var next_replica: ?doc.ReplicaState = null;
    if (mutation.lineage.replica) |rep| {
        if (try self.getReplicaState(mutation.target.document, rep.id)) |existing_rep| {
            const disp = try existing_rep.check(mutation);
            switch (disp) {
                .retry => return error.DocumentReplicaConflict,
                .apply, .advance_epoch => {
                    var updated = existing_rep;
                    updated.replica = rep;
                    if (disp == .advance_epoch) updated.discarded_through = 0;
                    next_replica = updated;
                },
            }
        } else {
            next_replica = try doc.ReplicaState.initial(mutation);
        }
    }

    try self.beginCandidate();
    defer self.store.end();
    const payload_content = try self.stageBytes("document-payloads", payload_bytes);
    const state_content = try self.stageBytes("document-states", state_bytes);
    const next_revision: u64 = if (current_head) |h| h.cut.accepted_revision + 1 else 1;
    const retained_from: u64 = if (current_head) |h| h.cut.retained_from else 1;
    const accepted_pos = try self.nextPosition();

    const receipt: doc.MutationReceipt = .{
        .mutation = mutation,
        .accepted_revision = next_revision,
        .state = state_content,
        .unresolved_conflicts = unresolved_conflicts,
        .accepted = accepted_pos,
    };
    try receipt.validate();
    const evidence_content = try Evidence.stageCandidate(&self.store, .{ .mutation = receipt });

    const new_cut: doc.Cut = .{
        .target = mutation.target,
        .merge_epoch = mutation.lineage.merge_epoch,
        .retained_from = retained_from,
        .accepted_revision = next_revision,
        .state = state_content,
        .accepted = accepted_pos,
    };
    const new_head: DocumentHead = .{ .live = .{
        .cut = new_cut,
        .unresolved_conflicts = unresolved_conflicts,
    } };
    const rev_entry: RevisionEntry = .{
        .kind = .mutation,
        .operation = mutation.operation,
        .state = state_content,
        .payload = payload_content,
        .merge_epoch = mutation.lineage.merge_epoch,
        .unresolved_conflicts = unresolved_conflicts,
        .lsn = accepted_pos.next_lsn - 1,
    };

    var next_root = self.root;
    next_root.next_lsn = accepted_pos.next_lsn;
    next_root.changed_next_lsn = accepted_pos.next_lsn;
    if (format == .row) {
        const keys = format.row;
        if (keys.previous == null or !std.mem.eql(u8, keys.previous.?, keys.next)) {
            if (keys.previous) |old| next_root.row_keys = try self.rowDirectory().remove(next_root.row_keys, old);
            next_root.row_keys = try self.rowDirectory().put(next_root.row_keys, keys.next, try Row.indexValue(mutation.target.document));
        }
    }
    next_root.documents_root = try self.tree().put(
        next_root.documents_root,
        try docKey(mutation.target.document),
        try self.encodeValue(new_head),
    );
    next_root.revisions_root = try self.tree().put(
        next_root.revisions_root,
        try revisionKey(mutation.target.document, next_revision),
        try self.encodeValue(rev_entry),
    );
    if (next_replica) |rep_state| {
        next_root.replicas_root = try self.tree().put(
            next_root.replicas_root,
            try replicaKey(mutation.target.document, rep_state.replica.id),
            try self.encodeValue(rep_state),
        );
    }
    next_root.operations_root = try self.tree().put(
        next_root.operations_root,
        try operationKey(mutation.operation),
        try self.encodeValue(evidence_content),
    );

    try self.publishRecord(.{
        .definition = p.Growth.current_definition,
        .previous_commitment = self.commitment,
        .root = next_root,
        .action = .{ .mutation = receipt },
        .evidence = evidence_content,
    }, .row_delta, guard);
    return receipt;
}

/// Conditionally retire one logical ID through a single fenced append. Retained
/// revisions, operation evidence and live pins keep their original lifetimes.
pub fn delete(self: *Self, deletion: doc.Delete, guard: Guard) !doc.DeleteReceipt {
    return self.deleteAt(deletion, null, guard);
}

fn deleteAt(self: *Self, deletion: doc.Delete, workspace_floor: ?u64, guard: Guard) !doc.DeleteReceipt {
    defer _ = self.scratch.reset(.retain_capacity);
    try deletion.validate();
    try self.requirePartition(deletion.expected.target.partition);
    try authorize(guard);
    try self.requireReady();
    if (try self.findOutcome(deletion.operation)) |existing| {
        if (existing != .deletion) return error.DocumentOperationConflict;
        try existing.deletion.requireDeletion(deletion);
        try authorize(guard);
        return existing.deletion;
    }
    if (self.root.declared.retired) return error.DocumentPartitionConflict;
    const head = (try self.getDocumentHead(deletion.expected.target.document)) orelse return error.DocumentNotFound;
    const mapped: ?doc.Cut = if (std.meta.eql(head.cut, deletion.expected)) null else blk: {
        const floor = workspace_floor orelse return error.DocumentDeletionConflict;
        var expected = deletion.expected;
        if (!self.private_evaluation or head.cut.accepted.next_lsn <= floor or expected.accepted.next_lsn >= head.cut.accepted.next_lsn or expected.accepted.partition != head.cut.accepted.partition) return error.DocumentDeletionConflict;
        expected.accepted = head.cut.accepted;
        if (!std.meta.eql(expected, head.cut)) return error.DocumentDeletionConflict;
        break :blk head.cut;
    };
    const receipt: doc.DeleteReceipt = .{
        .deletion = deletion,
        .previous = mapped,
        .deleted_revision = head.cut.accepted_revision + 1,
        .accepted = try self.nextPosition(),
    };
    try receipt.validate();
    try self.beginCandidate();
    defer self.store.end();
    const evidence = try Evidence.stageCandidate(&self.store, .{ .deletion = receipt });
    var root = self.root;
    root.next_lsn = receipt.accepted.next_lsn;
    root.changed_next_lsn = root.next_lsn;
    if (root.declared.declaration.configuration.representation == .sql_row) {
        var key_bytes: [f.Collation.max_sort_key_bytes]u8 = undefined;
        const key = try self.rowKeyAtHead(head, &key_bytes);
        const stored = (try self.rowDirectory().get(root.row_keys, key)) orelse return error.InvalidDocumentRow;
        if (!std.meta.eql(try Row.indexDocument(stored), head.cut.target.document)) return error.InvalidDocumentRow;
        root.row_keys = try self.rowDirectory().remove(root.row_keys, key);
    }
    root.documents_root = try self.tree().put(root.documents_root, try docKey(head.cut.target.document), try self.encodeValue(DocumentHead{ .deleted = receipt.tombstone() }));
    root.operations_root = try self.tree().put(root.operations_root, try operationKey(deletion.operation), try self.encodeValue(evidence));
    try self.publishRecord(.{ .definition = p.Growth.current_definition, .previous_commitment = self.commitment, .root = root, .action = .{ .deletion = receipt }, .evidence = evidence }, .row_delta, guard);
    return receipt;
}

/// Current point observation. The host must authorize this target; the returned
/// owned evidence is neither a retained read pin nor a common snapshot.
pub fn observeHead(self: *Self, target: doc.Target, guard: Guard) !?DocumentHead {
    defer _ = self.scratch.reset(.retain_capacity);
    try target.validate();
    try self.requirePartition(target.partition);
    try authorize(guard);
    try self.requireReady();
    if (!std.meta.eql(target.partition.interpretation, self.root.declared.declaration.interpretation)) return error.DocumentPartitionConflict;
    const result = try self.lookupHead(target.document);
    try authorize(guard);
    return result;
}

pub const Resynchronization = struct {
    target: doc.Target,
    replica: [16]u8,
    head: ?DocumentHead,
    predecessor: ?doc.ReplicaState,
    observed: d.Position,

    pub fn validate(self: Resynchronization) !void {
        try self.target.validate();
        try self.observed.validate();
        if (self.observed.next_lsn == 0 or std.mem.allEqual(u8, &self.replica, 0)) return error.InvalidDocumentReplicaState;
        if (self.head) |head| {
            try head.validate();
            try self.target.requireHistorical(head.basis().target);
            if (self.observed.partition != head.position().partition or self.observed.next_lsn < head.position().next_lsn) return error.InvalidDocumentReplicaState;
        }
        if (self.predecessor) |prior| {
            const head = self.head orelse return error.InvalidDocumentReplicaState;
            try prior.validate();
            try self.target.requireHistorical(prior.target);
            if (head != .live or !std.meta.eql(self.replica, prior.replica.id) or head.live.cut.merge_epoch != prior.replica.epoch) return error.InvalidDocumentReplicaState;
        }
    }
};
pub fn resynchronize(self: *Self, target: doc.Target, replica: [16]u8, guard: Guard) !Resynchronization {
    defer _ = self.scratch.reset(.retain_capacity);
    const head = try self.observeHead(target, guard);
    if (self.root.declared.declaration.configuration.profile != .causal_crdt) return error.DocumentLogicalLayoutMismatch;
    var result: Resynchronization = .{ .target = target, .replica = replica, .head = head, .predecessor = null, .observed = self.collectionCut().observed };
    if (head) |current| if (current == .live) {
        if (try self.getReplicaState(target.document, replica)) |prior| {
            if (prior.replica.epoch == current.live.cut.merge_epoch) result.predecessor = prior;
        }
    };
    try result.validate();
    try authorize(guard);
    return result;
}
pub const AcceptedChange = union(enum) {
    checkpoint: doc.Cut,
    mutation: struct { receipt: doc.MutationReceipt, payload: []const u8 },
};
/// Read the canonical accepted change under a pinned revision. A checkpoint
/// replaces the head at the same revision and has its own observable boundary.
pub fn acceptedChange(self: *Self, output: std.mem.Allocator, pin: doc.Read.Receipt, byte_limit: usize, guard: Guard) !AcceptedChange {
    _ = try self.readCursor(pin, guard);
    defer _ = self.scratch.reset(.retain_capacity);
    if (pin.request.from_revision != pin.through_revision) return error.DocumentSingleRevisionRequired;
    const original = try self.pinnedRevision(pin.cut, pin.through_revision);
    const outcome = try self.findOutcome(original.operation) orelse return error.DocumentHistoryUnavailable;
    if (original.kind == .checkpoint) {
        if (outcome != .checkpoint) return error.InvalidDocumentPartitionRecord;
        const cut = outcome.checkpoint.cut;
        try pin.request.target.requireHistorical(cut.target);
        if (cut.accepted_revision != pin.through_revision or cut.merge_epoch != original.merge_epoch or
            cut.accepted.partition != pin.cut.accepted.partition or cut.accepted.next_lsn != try std.math.add(u64, original.lsn, 1) or
            !std.meta.eql(cut.state, original.state)) return error.InvalidDocumentPartitionRecord;
        try authorize(guard);
        return .{ .checkpoint = cut };
    }
    if (outcome != .mutation) return error.InvalidDocumentPartitionRecord;
    const receipt = outcome.mutation;
    try pin.request.target.requireHistorical(receipt.mutation.target);
    if (receipt.accepted_revision != pin.through_revision or receipt.accepted.partition != pin.cut.accepted.partition or receipt.accepted.next_lsn != try std.math.add(u64, original.lsn, 1) or
        !std.meta.eql(original.payload, receipt.mutation.payload) or !std.meta.eql(original.state, receipt.state)) return error.InvalidDocumentPartitionRecord;
    if (original.payload.bytes > @min(pin.request.max_bytes, byte_limit)) return error.DocumentReadLimitExceeded;
    const payload = try self.loadBytes(output, "document-payloads", original.payload);
    errdefer output.free(payload);
    try authorize(guard);
    return .{ .mutation = .{ .receipt = receipt, .payload = payload } };
}

/// A checkpoint advances the logical epoch of the exact accepted head. Ordered
/// topology and segments keep their physical identities across this transition.
pub fn previewCheckpoint(self: *Self, target: doc.Target, expected: doc.Cut, output: *[Logical.max_bytes]u8, guard: Guard) ![]const u8 {
    defer _ = self.scratch.reset(.retain_capacity);
    try authorize(guard);
    try self.requireReady();
    try self.requireCurrent(target.partition);
    try target.requireHistorical(expected.target);
    const head = (try self.getDocumentHead(target.document)) orelse return error.DocumentNotFound;
    if (!std.meta.eql(head.cut, expected)) return error.DocumentCheckpointConflict;
    const payload = try self.logicalCheckpoint(target, head.cut, output, guard);
    try authorize(guard);
    return payload;
}

fn logicalCheckpoint(self: *Self, target: doc.Target, cut: doc.Cut, buffer: *[Logical.max_bytes]u8, guard: Guard) ![]const u8 {
    if (self.root.declared.declaration.configuration.representation == .sql_row) {
        const row = try Row.load(self.scratch.allocator(), self.objects, cut.state) orelse return error.InvalidDocumentRow;
        try target.requireHistorical(row.target);
        return row.encode(buffer);
    }
    var state = try Logical.load(self.scratch.allocator(), self.objects, cut.state);
    try target.requireHistorical(state.target);
    if (state.epoch != cut.merge_epoch) return error.InvalidLogicalState;
    if (state.layout == .causal_map) {
        state.index = try @import("DocumentCausalCheckpoint.zig").rebuild(state.index, &self.logical_store, &self.store, self.options.index_work_bytes, self.root.declared.declaration.limits.read_steps, guard);
    }
    state.target = target;
    state.epoch = std.math.add(u64, state.epoch, 1) catch return error.DocumentRevisionExhausted;
    return Logical.encode(state, buffer);
}

pub fn publishCheckpoint(
    self: *Self,
    checkpoint: doc.Checkpoint,
    checkpoint_bytes: []const u8,
    guard: Guard,
) !doc.CheckpointReceipt {
    defer _ = self.scratch.reset(.retain_capacity);
    try checkpoint.validate();
    try self.requirePartition(checkpoint.target.partition);
    try authorize(guard);
    try self.requireReady();

    if (try self.findOutcome(checkpoint.operation)) |existing| {
        if (existing != .checkpoint) return error.DocumentOperationConflict;
        try existing.checkpoint.requireCheckpoint(checkpoint);
        try authorize(guard);
        return existing.checkpoint;
    }

    try self.requireCurrent(checkpoint.target.partition);
    const head = (try self.getDocumentHead(checkpoint.target.document)) orelse return error.DocumentHistoryUnavailable;
    if (self.root.declared.declaration.configuration.representation == .sql_row or try Logical.isLogical(self.objects, head.cut.state)) {
        var buffer: [Logical.max_bytes]u8 = undefined;
        if (!std.mem.eql(u8, checkpoint_bytes, try self.logicalCheckpoint(checkpoint.target, head.cut, &buffer, guard))) return error.InvalidDocumentCheckpoint;
    } else if (std.mem.startsWith(u8, checkpoint_bytes, Logical.magic) or std.mem.startsWith(u8, checkpoint_bytes, Row.magic)) return error.DocumentLogicalEvaluationRequired;
    if (checkpoint.previous_epoch != head.cut.merge_epoch or
        checkpoint.checkpoint_revision != head.cut.accepted_revision or
        checkpoint.retained_from < head.cut.retained_from or
        checkpoint.retained_from > head.cut.accepted_revision)
    {
        return error.InvalidDocumentCheckpoint;
    }
    if (checkpoint.checkpoint.bytes != checkpoint_bytes.len or
        !std.mem.eql(u8, &Evidence.hash(checkpoint_bytes), &checkpoint.checkpoint.sha256))
    {
        return error.InvalidDocumentCheckpoint;
    }

    const state_content = try self.stageBytes("document-states", checkpoint_bytes);
    const accepted_pos = try self.nextPosition();
    const new_cut: doc.Cut = .{
        .target = checkpoint.target,
        .merge_epoch = checkpoint.next_epoch,
        .retained_from = checkpoint.retained_from,
        .accepted_revision = checkpoint.checkpoint_revision,
        .state = state_content,
        .accepted = accepted_pos,
    };
    const receipt: doc.CheckpointReceipt = .{
        .checkpoint = checkpoint,
        .cut = new_cut,
    };
    try receipt.validate();
    const evidence_content = try Evidence.stage(self.objects, .{ .checkpoint = receipt });

    const new_head: DocumentHead = .{ .live = .{
        .cut = new_cut,
        .unresolved_conflicts = head.unresolved_conflicts,
    } };

    const previous_revision = try self.pinnedRevision(head.cut, new_cut.accepted_revision);
    const baseline: RevisionEntry = .{
        .kind = .checkpoint,
        .operation = checkpoint.operation,
        .state = state_content,
        .payload = previous_revision.payload,
        .merge_epoch = new_cut.merge_epoch,
        .unresolved_conflicts = head.unresolved_conflicts,
        .lsn = self.root.next_lsn,
    };
    try self.store.begin(self.options.index_work_bytes);
    defer self.store.end();
    var next_root = self.root;
    next_root.next_lsn = accepted_pos.next_lsn;
    next_root.changed_next_lsn = accepted_pos.next_lsn;
    next_root.documents_root = try self.tree().put(
        next_root.documents_root,
        try docKey(checkpoint.target.document),
        try self.encodeValue(new_head),
    );
    next_root.revisions_root = try self.tree().put(
        next_root.revisions_root,
        try checkpointRevisionKey(try revisionKey(checkpoint.target.document, new_cut.accepted_revision), new_cut.merge_epoch),
        try self.encodeValue(baseline),
    );
    next_root.operations_root = try self.tree().put(
        next_root.operations_root,
        try operationKey(checkpoint.operation),
        try self.encodeValue(evidence_content),
    );

    try self.publishRecord(.{
        .definition = p.Growth.current_definition,
        .previous_commitment = self.commitment,
        .root = next_root,
        .action = .{ .checkpoint = receipt },
        .evidence = evidence_content,
    }, .manifest_checkpoint, guard);
    return receipt;
}

pub const ReadEligibility = enum { waiting, eligible, unavailable };

/// Classify an unaccepted original at an exact source frontier. Once the WAL
/// has passed the cut, a later edit cannot recreate that source position.
pub fn readEligibility(self: *Self, request: anytype, expected: d.Position, guard: Guard) !ReadEligibility {
    defer _ = self.scratch.reset(.retain_capacity);
    try request.validate();
    try authorize(guard);
    try self.requireReady();
    const revision = @TypeOf(request) == doc.Read.Request;
    if (revision) if (request.expected) |original| if (!std.meta.eql(original, expected)) return error.DocumentReadConflict;
    const target = if (revision) request.target.partition else request.target;
    try self.requirePartition(target);
    const now = self.root.position();
    if (now.partition != expected.partition or expected.next_lsn == 0) return error.DocumentPartitionConflict;
    const current = self.root.declared.declaration;
    const over_budget = request.max_steps > current.limits.read_steps or request.max_bytes > current.limits.read_bytes;
    const status: ReadEligibility = status: {
        if (revision and request.collection != null) {
            const member = self.retainedMember(request, request.collection.?) catch |err| switch (err) {
                error.DocumentReadMissing => break :status .waiting,
                error.DocumentReadReleased, error.DocumentDeleted, error.DocumentNotFound, error.DocumentReadConflict, error.DocumentPartitionConflict, error.DocumentReadLimitExceeded => break :status .unavailable,
                else => return err,
            };
            if (!std.meta.eql(member.cut.accepted, expected)) break :status .unavailable;
            // A retained member survives changes to the live declaration's read limits.
            break :status if (over_budget) .waiting else .eligible;
        }
        if (self.root.declared.retired or current.interpretation.revision > target.interpretation.revision) break :status .unavailable;
        if (now.next_lsn < expected.next_lsn) break :status .waiting;
        if (!revision and now.next_lsn > expected.next_lsn) break :status .unavailable;
        if (current.interpretation.revision < target.interpretation.revision) break :status .waiting;
        if (!std.meta.eql(current.interpretation, target.interpretation) or over_budget) break :status .unavailable;
        if (!revision) break :status .eligible;
        const head = try self.lookupHead(request.target.document) orelse break :status .unavailable;
        if (head != .live or !std.meta.eql(head.live.cut.accepted, expected)) break :status .unavailable;
        const cut = head.live.cut;
        request.requireRange(cut, request.through_revision orelse cut.accepted_revision) catch |err| switch (err) {
            error.DocumentHistoryUnavailable, error.DocumentRevisionBeyondCut => break :status .unavailable,
            else => return err,
        };
        break :status .eligible;
    };
    try authorize(guard);
    return status;
}

pub fn beginRead(
    self: *Self,
    request: doc.Read.Request,
    guard: Guard,
) !doc.Read.Receipt {
    return self.beginReadAt(request, null, guard);
}

pub fn beginReadAt(self: *Self, request: doc.Read.Request, delegated: ?d.Position, guard: Guard) !doc.Read.Receipt {
    defer _ = self.scratch.reset(.retain_capacity);
    try request.validate();
    if (delegated) |position| if (request.expected) |original| if (!std.meta.eql(original, position)) return error.DocumentReadConflict;
    const expected = request.expected orelse delegated;
    try self.requirePartition(request.target.partition);
    try authorize(guard);
    try self.requireReady();

    if (try self.findOutcome(request.operation)) |existing| {
        if (existing != .read) return error.DocumentOperationConflict;
        try existing.read.requireRequest(request);
        if (expected) |position| if (!std.meta.eql(position, existing.read.cut.accepted)) return error.DocumentReadConflict;
        try authorize(guard);
        return existing.read;
    }
    if (request.collection == null) try self.requireCurrent(request.target.partition);

    const limits = self.root.declared.declaration.limits;
    if (request.max_steps > limits.read_steps or request.max_bytes > limits.read_bytes) {
        return error.InvalidDocumentRead;
    }

    const head = if (request.collection) |pin|
        try self.retainedMember(request, pin)
    else
        (try self.getDocumentHead(request.target.document)) orelse return error.DocumentHistoryUnavailable;
    try head.cut.requireRevision(request.from_revision);
    const through_revision = request.through_revision orelse head.cut.accepted_revision;
    try head.cut.requireRevision(through_revision);

    if (expected) |position| if (!std.meta.eql(position, head.cut.accepted)) return error.DocumentReadConflict;
    const source: Read.Source = .{
        .definition = p.Growth.current_definition,
        .request = request,
        .cut = head.cut,
        .through_revision = through_revision,
        .limits = limits,
    };
    const source_content = try Read.stage(self.objects, source);
    const accepted_pos = try self.nextPosition();
    const receipt: doc.Read.Receipt = .{
        .request = request,
        .cut = head.cut,
        .through_revision = through_revision,
        .source = source_content,
        .accepted = accepted_pos,
    };
    try receipt.validate();
    const evidence_content = try Evidence.stage(self.objects, .{ .read = receipt });
    const pin: PinEntry = .{ .kind = .revision, .released = false, .source = source_content };

    try self.store.begin(self.options.index_work_bytes);
    defer self.store.end();
    var next_root = self.root;
    next_root.next_lsn = accepted_pos.next_lsn;
    next_root.reads_root = try self.tree().put(
        next_root.reads_root,
        try operationKey(request.operation),
        try self.encodeValue(pin),
    );
    next_root.operations_root = try self.tree().put(
        next_root.operations_root,
        try operationKey(request.operation),
        try self.encodeValue(evidence_content),
    );

    try self.publishRecord(.{
        .definition = p.Growth.current_definition,
        .previous_commitment = self.commitment,
        .root = next_root,
        .action = .{ .read = receipt },
        .evidence = evidence_content,
    }, .manifest_checkpoint, guard);
    return receipt;
}

pub fn readCursor(self: *Self, receipt: doc.Read.Receipt, guard: Guard) !doc.Read.Cursor {
    defer _ = self.scratch.reset(.retain_capacity);
    try receipt.validate();
    try authorize(guard);
    try self.requireReady();
    _ = try self.requireLivePin(receipt.handle());
    const outcome = (try self.findOutcome(receipt.request.operation)) orelse return error.DocumentReadMissing;
    if (outcome != .read or !std.meta.eql(outcome.read, receipt)) return error.DocumentReadConflict;
    const coverage = try receipt.initialCoverage();
    const cursor = try self.authority.sign(receipt.handle(), coverage);
    try authorize(guard);
    return cursor;
}

pub fn readNextRevision(
    self: *Self,
    output: std.mem.Allocator,
    cursor: doc.Read.Cursor,
    guard: Guard,
) !?RevisionStep {
    defer _ = self.scratch.reset(.retain_capacity);
    try authorize(guard);
    try self.requireReady();
    try self.authority.verify(cursor);
    const pin = try self.requireLivePin(cursor.read);
    const source = try Read.load(self.scratch.allocator(), self.objects, pin.source);
    try self.requirePartition(source.cut.target.partition);
    if (!std.meta.eql(source.cut, cursor.coverage.cut) or
        source.request.from_revision != cursor.coverage.from_revision or
        source.through_revision != cursor.coverage.through_revision or
        !std.meta.eql(source.request.operation, cursor.read.owner) or
        cursor.coverage.steps != cursor.coverage.next_revision - cursor.coverage.from_revision or
        cursor.coverage.steps > source.request.max_steps or
        cursor.coverage.bytes > source.request.max_bytes)
    {
        return error.DocumentReadConflict;
    }
    if (cursor.coverage.complete) {
        try authorize(guard);
        return null;
    }

    const rev = cursor.coverage.next_revision;
    const rev_entry = try self.pinnedRevision(source.cut, rev);
    // These are cumulative request budgets. Refuse before loading or allocating
    // the next state; exhausting a budget is not successful read completion.
    if (cursor.coverage.steps == source.request.max_steps or
        rev_entry.state.bytes > source.request.max_bytes - cursor.coverage.bytes)
    {
        return error.DocumentReadLimitExceeded;
    }
    const state_bytes = try self.loadBytes(output, "document-states", rev_entry.state);
    errdefer output.free(state_bytes);

    var next_coverage = cursor.coverage;
    next_coverage.next_revision = rev + 1;
    next_coverage.steps += 1;
    next_coverage.bytes += @intCast(state_bytes.len);
    next_coverage.complete = next_coverage.next_revision == next_coverage.through_revision + 1;
    const next_cursor = try self.authority.sign(cursor.read, next_coverage);
    try authorize(guard);
    return .{
        .revision = rev,
        .state = state_bytes,
        .cursor = next_cursor,
    };
}

/// A storage-component cursor for one pinned revision and one exact typed map
/// path. Byte offsets may split UTF-8; consumers assemble the declared value.
pub const CausalCursor = struct {
    object: LogicalChange.Dot,
    read: doc.Read.Handle,
    revision: u64,
    path: [32]u8,
    assignment: u32 = 0,
    offset: u32 = 0,
    steps: u32 = 0,
    bytes: u32 = 0,
    complete: bool = false,
    authentication: [32]u8 = @splat(0),
};
pub const CausalPage = struct {
    status: LogicalTree.Status,
    /// One-based segment where traversal resolved, failed, or met a conflict.
    depth: u16,
    encountered: ?LogicalChange.Kind,
    alternatives: u32,
    dot: ?LogicalChange.Dot = null,
    kind: ?LogicalChange.Kind = null,
    total_bytes: u32 = 0,
    offset: u32 = 0,
    data: LogicalIndex.Value = .{},
    cursor: CausalCursor,
};
fn requireCausalPath(path: []const []const u8, limits: p.DocumentDeclaration.Limits) !void {
    if (path.len == 0 or path.len > limits.path_depth) return error.DocumentPathCapacity;
    var bytes: usize = 0;
    for (path) |name| {
        if (name.len > limits.change_bytes - bytes) return error.DocumentPathCapacity;
        bytes += name.len;
        if (name.len == 0 or !std.unicode.utf8ValidateSlice(name)) return error.InvalidLogicalOperation;
    }
}
pub fn pathHash(path: []const []const u8) ![32]u8 {
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    for (path) |name| {
        var length: [4]u8 = undefined;
        std.mem.writeInt(u32, &length, std.math.cast(u32, name.len) orelse return error.DocumentPathCapacity, .big);
        hasher.update(&length);
        hasher.update(name);
    }
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return digest;
}
fn signPage(self: *Self, value: anytype, comptime domain: []const u8) !@TypeOf(value) {
    var out = value;
    out.authentication = @splat(0);
    var buffer: [4096]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var encoder: std.json.Stringify = .{ .writer = &writer };
    try p.Json.write(out, &encoder);
    var mac = std.crypto.auth.hmac.sha2.HmacSha256.init(&self.options.read_secret);
    mac.update(domain ++ "\x00");
    mac.update(&p.Growth.definition_bytes);
    mac.update(writer.buffered());
    mac.final(&out.authentication);
    return out;
}
fn signCausal(self: *Self, value: CausalCursor) !CausalCursor {
    return self.signPage(value, "transit.document.causal.page.v1");
}
/// A relative read selects the map assignment actually visible at a retained
/// list position. A bare object dot cannot establish reachability.
pub const SequenceMap = struct { cursor: SequenceCursor, assignment: LogicalChange.Dot };
const MapOrigin = struct { object: LogicalChange.Dot = .root, steps: u32 = 0, bytes: u32 = 0 };

fn mapOrigin(self: *Self, receipt: doc.Read.Receipt, parent: ?SequenceMap, guard: Guard) !MapOrigin {
    const selected = parent orelse return .{};
    const cursor = selected.cursor;
    if (!std.meta.eql(cursor.read, receipt.handle()) or cursor.revision != receipt.through_revision or
        cursor.kind != .list or cursor.offset != 0) return error.InvalidDocumentCursor;
    const page = try self.readSequencePage(cursor, guard) orelse return error.DocumentSequenceMissing;
    if (page.part != .element or !page.part.element.assignment.eql(selected.assignment)) return error.DocumentSequenceMissing;
    if (page.part.element.kind != .map) return error.DocumentTypeError;
    return .{ .object = selected.assignment, .steps = page.cursor.steps, .bytes = page.cursor.bytes };
}

pub fn mapPathHash(object: LogicalChange.Dot, path: []const []const u8) ![32]u8 {
    const names = try pathHash(path);
    if (object.eql(.root)) return names;
    var digest = std.crypto.hash.sha2.Sha256.init(.{});
    digest.update("transit.document.sequence.map.v1" ++ "\x00");
    digest.update(&object.bytes());
    digest.update(&names);
    return digest.finalResult();
}

pub fn causalCursor(self: *Self, receipt: doc.Read.Receipt, path: []const []const u8, parent: ?SequenceMap, guard: Guard) !CausalCursor {
    _ = try self.readCursor(receipt, guard);
    if (receipt.request.from_revision != receipt.through_revision) return error.DocumentSingleRevisionRequired;
    const origin = try self.mapOrigin(receipt, parent, guard);
    defer _ = self.scratch.reset(.retain_capacity);
    const source = try Read.load(self.scratch.allocator(), self.objects, receipt.source);
    try requireCausalPath(path, source.limits);
    const result = try self.signCausal(.{ .read = receipt.handle(), .revision = receipt.through_revision, .path = try mapPathHash(origin.object, path), .object = origin.object, .steps = origin.steps, .bytes = origin.bytes });
    try authorize(guard);
    return result;
}
/// One bounded page owns its bytes inline. Every page, including terminal and
/// missing results, rechecks the live pin and current disclosure authority.
pub fn readCausalPage(self: *Self, cursor: CausalCursor, path: []const []const u8, guard: Guard) !?CausalPage {
    return self.readCausalPageInner(cursor, path, guard) catch |err| switch (err) {
        error.DocumentEvaluationBudget => error.DocumentReadLimitExceeded,
        else => err,
    };
}
fn readCausalPageInner(self: *Self, cursor: CausalCursor, path: []const []const u8, guard: Guard) !?CausalPage {
    defer _ = self.scratch.reset(.retain_capacity);
    try authorize(guard);
    try self.requireReady();
    const signed = try self.signCausal(cursor);
    if (!std.crypto.timing_safe.eql([32]u8, signed.authentication, cursor.authentication) or !std.mem.eql(u8, &cursor.path, &try mapPathHash(cursor.object, path))) return error.InvalidDocumentCursor;
    const pin = try self.requireLivePin(cursor.read);
    const source = try Read.load(self.scratch.allocator(), self.objects, pin.source);
    try self.requirePartition(source.cut.target.partition);
    try requireCausalPath(path, source.limits);
    if (source.request.from_revision != cursor.revision or source.through_revision != cursor.revision or cursor.steps > source.request.max_steps or cursor.bytes > source.request.max_bytes) return error.DocumentReadConflict;
    if (cursor.complete) {
        try authorize(guard);
        return null;
    }
    if (cursor.steps == source.request.max_steps) return error.DocumentReadLimitExceeded;
    const revision = try self.pinnedRevision(source.cut, cursor.revision);
    const state = try Logical.load(self.scratch.allocator(), self.objects, revision.state);
    try source.cut.target.requireHistorical(state.target);
    if (state.layout != .causal_map) return error.DocumentLogicalLayoutMismatch;
    var logical_tree: LogicalTree = .{ .index = .{ .root = state.index }, .summary = .{ .conflicts = state.conflicts }, .limits = .{ .depth = source.limits.path_depth, .conflicts = source.limits.unresolved_conflicts, .steps = source.request.max_steps - cursor.steps } };
    const view = logical_tree.lookupFrom(&self.logical_store, cursor.object, path) catch |err| switch (err) {
        error.DocumentEvaluationBudget => return error.DocumentReadLimitExceeded,
        else => return err,
    };
    var page: CausalPage = .{ .status = view.status, .depth = view.depth, .encountered = view.encountered, .alternatives = view.count, .cursor = cursor };
    if (view.slot) |slot| {
        if (cursor.assignment >= view.count) return error.InvalidDocumentCursor;
        const assigned = try logical_tree.assignmentAt(&self.logical_store, slot, cursor.assignment);
        page.dot = assigned.dot;
        page.kind = assigned.value.kind;
        page.total_bytes = assigned.value.bytes;
        page.offset = cursor.offset;
        if (cursor.offset > assigned.value.bytes or cursor.offset % @import("transit_document").CausalTreeChunkBytes != 0) return error.InvalidDocumentCursor;
        if (assigned.value.bytes != 0) {
            const length = @min(@import("transit_document").CausalTreeChunkBytes, assigned.value.bytes - cursor.offset);
            if (length > source.request.max_bytes - cursor.bytes) return error.DocumentReadLimitExceeded;
            page.data = try logical_tree.valueChunk(&self.logical_store, assigned.dot, cursor.offset / @import("transit_document").CausalTreeChunkBytes);
            if (page.data.len != length) return error.InvalidLogicalState;
        }
        page.cursor.offset += page.data.len;
        page.cursor.bytes += page.data.len;
        if (page.cursor.offset == assigned.value.bytes) {
            page.cursor.offset = 0;
            page.cursor.assignment += 1;
            page.cursor.complete = page.cursor.assignment == view.count;
        }
    } else page.cursor.complete = true;
    page.cursor.steps += logical_tree.work;
    page.cursor = try self.signCausal(page.cursor);
    try authorize(guard);
    return page;
}

const Sequence = @import("transit_document").CausalSequence;
pub const SequenceCursor = struct {
    read: doc.Read.Handle,
    revision: u64,
    path: [32]u8,
    selected: u32,
    object: LogicalChange.Dot,
    kind: Sequence.Kind,
    traversal: Sequence.Cursor = .{},
    element: ?LogicalChange.Dot = null,
    alternative: u32 = 0,
    offset: u32 = 0,
    steps: u32,
    bytes: u32 = 0,
    complete: bool = false,
    authentication: [32]u8 = @splat(0),
};
pub const SequenceElement = struct {
    element: LogicalChange.Dot,
    assignment: LogicalChange.Dot,
    alternative: u32,
    count: u32,
    kind: LogicalChange.Kind,
    total_bytes: u32,
    offset: u32,
    data: LogicalIndex.Value,
};
pub const SequencePage = struct {
    part: union(enum) { progress, complete, text: LogicalIndex.Value, element: SequenceElement },
    cursor: SequenceCursor,
};

fn pinnedCausalTree(self: *Self, source: Read.Source, revision: u64, steps: u32) !LogicalTree {
    try self.requirePartition(source.cut.target.partition);
    if (source.request.from_revision != revision or source.through_revision != revision or steps > source.request.max_steps) return error.DocumentReadConflict;
    const item = try self.pinnedRevision(source.cut, revision);
    const state = try Logical.load(self.scratch.allocator(), self.objects, item.state);
    try source.cut.target.requireHistorical(state.target);
    if (state.layout != .causal_map) return error.DocumentLogicalLayoutMismatch;
    return .{ .index = .{ .root = state.index }, .summary = .{ .conflicts = state.conflicts }, .limits = .{ .depth = source.limits.path_depth, .conflicts = source.limits.unresolved_conflicts, .steps = source.request.max_steps - steps } };
}
pub fn sequenceCursor(self: *Self, receipt: doc.Read.Receipt, path: []const []const u8, selected: u32, parent: ?SequenceMap, guard: Guard) !SequenceCursor {
    _ = try self.readCursor(receipt, guard);
    const origin = try self.mapOrigin(receipt, parent, guard);
    defer _ = self.scratch.reset(.retain_capacity);
    const source = try Read.load(self.scratch.allocator(), self.objects, receipt.source);
    try requireCausalPath(path, source.limits);
    var logical_tree = try self.pinnedCausalTree(source, receipt.through_revision, origin.steps);
    const view = try logical_tree.lookupFrom(&self.logical_store, origin.object, path);
    if (view.slot == null or view.depth != path.len or selected >= view.count) return error.DocumentSequenceMissing;
    const assignment = try logical_tree.assignmentAt(&self.logical_store, view.slot.?, selected);
    const kind: Sequence.Kind = switch (assignment.value.kind) {
        .text => .text,
        .list => .list,
        else => return error.DocumentTypeError,
    };
    const result = try self.signPage(SequenceCursor{ .read = receipt.handle(), .revision = receipt.through_revision, .path = try mapPathHash(origin.object, path), .selected = selected, .object = assignment.dot, .kind = kind, .steps = origin.steps + logical_tree.work, .bytes = origin.bytes }, "transit.document.sequence.page.v1");
    try authorize(guard);
    return result;
}
pub fn sequencePath(parent: SequenceCursor, assignment: LogicalChange.Dot) [32]u8 {
    var digest = std.crypto.hash.sha2.Sha256.init(.{});
    digest.update("transit.document.sequence.child.v1");
    digest.update(&parent.path);
    digest.update(&parent.object.bytes());
    digest.update(&assignment.bytes());
    return digest.finalResult();
}
/// Descend only through a sequence assignment disclosed by this signed parent
/// step. A caller cannot substitute a detached or unrelated object identity.
pub fn childSequenceCursor(self: *Self, parent: SequenceCursor, assignment: LogicalChange.Dot, guard: Guard) !SequenceCursor {
    if (parent.kind != .list or parent.complete or parent.offset != 0) return error.InvalidDocumentCursor;
    const page = try self.readSequencePage(parent, guard) orelse return error.InvalidDocumentCursor;
    if (page.part != .element) return error.DocumentSequenceMissing;
    const item = page.part.element;
    if (!item.assignment.eql(assignment) or item.total_bytes != 0) return error.DocumentSequenceMissing;
    const kind: Sequence.Kind = switch (item.kind) {
        .text => .text,
        .list => .list,
        else => return error.DocumentTypeError,
    };
    const result = try self.signPage(SequenceCursor{ .read = parent.read, .revision = parent.revision, .path = sequencePath(parent, assignment), .selected = item.alternative, .object = assignment, .kind = kind, .steps = page.cursor.steps, .bytes = page.cursor.bytes }, "transit.document.sequence.page.v1");
    try authorize(guard);
    return result;
}
pub fn readSequencePage(self: *Self, previous: SequenceCursor, guard: Guard) !?SequencePage {
    return self.sequencePageInner(previous, guard) catch |err| switch (err) {
        error.DocumentEvaluationBudget => error.DocumentReadLimitExceeded,
        else => err,
    };
}
fn sequencePageInner(self: *Self, previous: SequenceCursor, guard: Guard) !?SequencePage {
    defer _ = self.scratch.reset(.retain_capacity);
    try authorize(guard);
    try self.requireReady();
    const signed = try self.signPage(previous, "transit.document.sequence.page.v1");
    if (!std.crypto.timing_safe.eql([32]u8, previous.authentication, signed.authentication)) return error.InvalidDocumentCursor;
    const pin = try self.requireLivePin(previous.read);
    const source = try Read.load(self.scratch.allocator(), self.objects, pin.source);
    if (previous.bytes > source.request.max_bytes) return error.InvalidDocumentCursor;
    var logical_tree = try self.pinnedCausalTree(source, previous.revision, previous.steps);
    if (previous.complete) {
        try authorize(guard);
        return null;
    }
    var cursor = previous;
    const remaining = source.request.max_bytes - cursor.bytes;
    const store = &self.logical_store;
    var part: @FieldType(SequencePage, "part") = .progress;
    if (cursor.element == null) {
        switch (try logical_tree.readSequence(store, cursor.object, &cursor.traversal, remaining)) {
            .progress => {},
            .complete => {
                cursor.complete = true;
                part = .complete;
            },
            .text => |value| {
                if (cursor.kind != .text or value.len == 0) return error.InvalidLogicalState;
                part = .{ .text = value };
                cursor.bytes += value.len;
            },
            .element => |element| {
                if (cursor.kind != .list) return error.InvalidLogicalState;
                cursor.element = element;
            },
        }
    }
    if (cursor.element) |element| {
        const slot = try LogicalTree.elementKey(cursor.object, element);
        const field = try logical_tree.elementField(store, cursor.object, element);
        if (cursor.alternative >= field.count) return error.InvalidDocumentCursor;
        const assigned = try logical_tree.assignmentAt(store, slot, cursor.alternative);
        const width = @import("transit_document").CausalTreeChunkBytes;
        if (cursor.offset > assigned.value.bytes or cursor.offset % width != 0) return error.InvalidDocumentCursor;
        var data: LogicalIndex.Value = .{};
        if (assigned.value.bytes > cursor.offset) {
            const count = @min(width, assigned.value.bytes - cursor.offset);
            if (count > remaining) return error.DocumentReadLimitExceeded;
            data = try logical_tree.valueChunk(store, assigned.dot, cursor.offset / width);
            if (data.len != count) return error.InvalidLogicalState;
        }
        part = .{ .element = .{ .element = element, .assignment = assigned.dot, .alternative = cursor.alternative, .count = field.count, .kind = assigned.value.kind, .offset = cursor.offset, .total_bytes = assigned.value.bytes, .data = data } };
        cursor.offset += data.len;
        cursor.bytes += data.len;
        if (cursor.offset == assigned.value.bytes) {
            cursor.offset = 0;
            cursor.alternative += 1;
            if (cursor.alternative == field.count) {
                cursor.alternative = 0;
                cursor.element = null;
            }
        }
    }
    cursor.steps += logical_tree.work;
    const result: SequencePage = .{ .part = part, .cursor = try self.signPage(cursor, "transit.document.sequence.page.v1") };
    try authorize(guard);
    return result;
}

pub const OrderedSelection = struct {
    kind: enum { tree, part, topology, node },
    part: u64 = 0,
    ordinal: ?u64 = null,
    pub fn validate(self: OrderedSelection) !void {
        if ((self.kind == .part) != (self.part != 0) or (self.kind == .node) != (self.ordinal != null)) return error.InvalidDocumentCursor;
    }
};
pub const OrderedSection = enum { node, name, value, raw, topology };
pub const OrderedCursor = struct {
    read: doc.Read.Handle,
    revision: u64,
    selection: OrderedSelection,
    ordinal: u64 = 0,
    section: OrderedSection = .node,
    offset: u64 = 0,
    steps: u32 = 0,
    bytes: u32 = 0,
    complete: bool = false,
    authentication: [32]u8 = @splat(0),
};
pub const OrderedPage = struct {
    ordinal: u64,
    section: OrderedSection,
    node: ?Ordered.Node = null,
    part: ?Ordered.Part = null,
    total_bytes: u64 = 0,
    offset: u64,
    data: LogicalIndex.Value = .{},
    cursor: OrderedCursor,
};
pub const OrderedNodeInspection = struct {
    revision: u64,
    node: Ordered.Navigation,
    steps: u32,
};

/// Structural metadata from persisted BP, under one exact retained revision.
/// Output owns every field; failure never discloses a partial traversal.
pub fn inspectOrderedNode(self: *Self, receipt: doc.Read.Receipt, ordinal: u64, guard: Guard) !OrderedNodeInspection {
    return self.inspectOrderedNodeInner(receipt, ordinal, guard) catch |err| switch (err) {
        error.DocumentEvaluationBudget => error.DocumentReadLimitExceeded,
        else => err,
    };
}
fn inspectOrderedNodeInner(self: *Self, receipt: doc.Read.Receipt, ordinal: u64, guard: Guard) !OrderedNodeInspection {
    _ = try self.readCursor(receipt, guard);
    defer _ = self.scratch.reset(.retain_capacity);
    if (receipt.request.from_revision != receipt.through_revision) return error.DocumentSingleRevisionRequired;
    try self.requirePartition(receipt.request.target.partition);
    if (receipt.request.max_bytes < 23) return error.DocumentReadLimitExceeded;
    const revision = try self.pinnedRevision(receipt.cut, receipt.through_revision);
    const state = try Logical.load(self.scratch.allocator(), self.objects, revision.state);
    try receipt.request.target.requireHistorical(state.target);
    if (state.layout != .ordered) return error.DocumentLogicalLayoutMismatch;
    if (state.epoch != revision.merge_epoch or state.conflicts != revision.unresolved_conflicts) return error.InvalidLogicalState;
    const source = try Read.load(self.scratch.allocator(), self.objects, receipt.source);
    const ancestors = try self.scratch.allocator().alloc(u64, @as(usize, source.limits.path_depth) + 1);
    var budget: Ordered.Budget = .{ .remaining = receipt.request.max_steps };
    const result = try Ordered.navigate(.{ .root = state.index }, &self.logical_store, state.nodes, ordinal, ancestors, &budget);
    if (result.byteSize() > receipt.request.max_bytes) return error.DocumentReadLimitExceeded;
    try authorize(guard);
    return .{ .revision = receipt.through_revision, .node = result, .steps = @intCast(budget.used) };
}
fn signOrdered(self: *Self, value: OrderedCursor) !OrderedCursor {
    var out = value;
    out.authentication = @splat(0);
    var buffer: [2048]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var encoder: std.json.Stringify = .{ .writer = &writer };
    try p.Json.write(out, &encoder);
    var mac = std.crypto.auth.hmac.sha2.HmacSha256.init(&self.options.read_secret);
    mac.update("transit.document.ordered.page.v1\x00");
    mac.update(&p.Growth.definition_bytes);
    mac.update(writer.buffered());
    mac.final(&out.authentication);
    return out;
}
pub fn orderedCursor(self: *Self, receipt: doc.Read.Receipt, selection: OrderedSelection, guard: Guard) !OrderedCursor {
    _ = try self.readCursor(receipt, guard);
    if (receipt.request.from_revision != receipt.through_revision) return error.DocumentSingleRevisionRequired;
    try selection.validate();
    const cursor = try self.signOrdered(.{ .read = receipt.handle(), .revision = receipt.through_revision, .selection = selection, .ordinal = selection.ordinal orelse 0, .section = switch (selection.kind) {
        .tree, .node => .node,
        .part => .raw,
        .topology => .topology,
    } });
    try authorize(guard);
    return cursor;
}
fn advanceOrdered(cursor: *OrderedCursor, count: u64) void {
    cursor.ordinal += 1;
    cursor.offset = 0;
    cursor.section = .node;
    cursor.complete = cursor.selection.kind == .node or cursor.ordinal == count;
}
/// Owned, bounded pages over one retained revision. Node metadata, names and
/// values are distinct sections; raw parts and BP bytes use the same pin gates.
pub fn readOrderedPage(self: *Self, cursor: OrderedCursor, guard: Guard) !?OrderedPage {
    return self.readOrderedPageInner(cursor, guard) catch |err| switch (err) {
        error.DocumentEvaluationBudget => error.DocumentReadLimitExceeded,
        else => err,
    };
}
fn readOrderedPageInner(self: *Self, cursor: OrderedCursor, guard: Guard) !?OrderedPage {
    defer _ = self.scratch.reset(.retain_capacity);
    try authorize(guard);
    try self.requireReady();
    try cursor.selection.validate();
    const signed = try self.signOrdered(cursor);
    if (!std.crypto.timing_safe.eql([32]u8, signed.authentication, cursor.authentication)) return error.InvalidDocumentCursor;
    const pin = try self.requireLivePin(cursor.read);
    const source = try Read.load(self.scratch.allocator(), self.objects, pin.source);
    try self.requirePartition(source.cut.target.partition);
    if (source.request.from_revision != cursor.revision or source.through_revision != cursor.revision or cursor.steps > source.request.max_steps or cursor.bytes > source.request.max_bytes) return error.DocumentReadConflict;
    if (cursor.complete) {
        try authorize(guard);
        return null;
    }
    const revision = try self.pinnedRevision(source.cut, cursor.revision);
    const state = try Logical.load(self.scratch.allocator(), self.objects, revision.state);
    try source.cut.target.requireHistorical(state.target);
    if (state.layout != .ordered) return error.DocumentLogicalLayoutMismatch;
    if (state.epoch != revision.merge_epoch or state.conflicts != revision.unresolved_conflicts) return error.InvalidLogicalState;
    const index: LogicalIndex = .{ .root = state.index };
    var budget: Ordered.Budget = .{ .remaining = source.request.max_steps - cursor.steps };
    var page: OrderedPage = .{ .ordinal = cursor.ordinal, .section = cursor.section, .offset = cursor.offset, .cursor = cursor };
    var disclosed: u64 = 0;
    var tag: u8 = undefined;
    var id: u64 = 0;
    switch (cursor.selection.kind) {
        .tree, .node => {
            if (cursor.selection.ordinal) |ordinal| if (cursor.ordinal != ordinal) return error.InvalidDocumentCursor;
            if (cursor.ordinal >= state.nodes) return error.InvalidDocumentCursor;
            const node = try Ordered.node(index, &self.logical_store, cursor.ordinal, &budget);
            switch (cursor.section) {
                .node => {
                    page.node = node;
                    disclosed = (try node.encode()).len;
                    if (node.name_bytes != 0) page.cursor.section = .name else if (node.value_bytes != 0) page.cursor.section = .value else advanceOrdered(&page.cursor, state.nodes);
                },
                .name, .value => {
                    page.total_bytes = if (cursor.section == .name) node.name_bytes else node.value_bytes;
                    tag = if (cursor.section == .name) 'K' else 'V';
                    id = cursor.ordinal;
                },
                else => return error.InvalidDocumentCursor,
            }
        },
        .part => {
            if (cursor.section != .raw) return error.InvalidDocumentCursor;
            try budget.charge();
            const part_value = try index.get(&self.logical_store, try Ordered.key('P', cursor.selection.part, 0)) orelse return error.DocumentPartMissing;
            page.part = try Ordered.Part.decode(part_value);
            page.total_bytes = page.part.?.bytes;
            disclosed = part_value.len;
            tag = 'R';
            id = cursor.selection.part;
            if (page.total_bytes == 0) page.cursor.complete = true;
        },
        .topology => {
            if (cursor.section != .topology) return error.InvalidDocumentCursor;
            page.total_bytes = (state.nodes * 2 + 7) / 8;
            tag = 'B';
        },
    }
    if (page.total_bytes != 0) {
        if (cursor.offset >= page.total_bytes or cursor.offset % Ordered.chunk_bytes != 0) return error.InvalidDocumentCursor;
        const length = @min(Ordered.chunk_bytes, page.total_bytes - cursor.offset);
        if (disclosed + length > source.request.max_bytes - cursor.bytes) return error.DocumentReadLimitExceeded;
        page.data = try Ordered.get(index, &self.logical_store, tag, id, cursor.offset / Ordered.chunk_bytes, &budget);
        if (page.data.len != length) return error.InvalidOrderedState;
        disclosed += length;
        page.cursor.offset += length;
        if (page.cursor.offset == page.total_bytes) {
            page.cursor.offset = 0;
            if (cursor.selection.kind == .part or cursor.selection.kind == .topology) page.cursor.complete = true else {
                const node = try Ordered.node(index, &self.logical_store, cursor.ordinal, &budget);
                if (cursor.section == .name and node.value_bytes != 0) page.cursor.section = .value else advanceOrdered(&page.cursor, state.nodes);
            }
        }
    }
    if (disclosed > source.request.max_bytes - cursor.bytes) return error.DocumentReadLimitExceeded;
    page.cursor.bytes += @intCast(disclosed);
    page.cursor.steps += @intCast(budget.used);
    page.cursor = try self.signOrdered(page.cursor);
    try authorize(guard);
    return page;
}

pub fn releaseRead(
    self: *Self,
    release: doc.Read.Release,
    guard: Guard,
) !doc.Read.ReleaseReceipt {
    defer _ = self.scratch.reset(.retain_capacity);
    try release.validate();
    try self.requirePartition(release.target.partition);
    try authorize(guard);
    try self.requireReady();

    if (try self.findOutcome(release.operation)) |existing| {
        if (existing != .read_release) return error.DocumentOperationConflict;
        try existing.read_release.requireRelease(release);
        try authorize(guard);
        return existing.read_release;
    }

    const pin = try self.requireLivePin(release.read);
    const source = try Read.load(self.scratch.allocator(), self.objects, pin.source);
    try source.request.target.requireSame(release.target);
    if (!std.meta.eql(source.request.operation, release.read.owner)) return error.DocumentReadConflict;
    const accepted_pos = try self.nextPosition();
    const receipt: doc.Read.ReleaseReceipt = .{
        .release = release,
        .accepted = accepted_pos,
    };
    try receipt.validate();
    const evidence_content = try Evidence.stage(self.objects, .{ .read_release = receipt });
    const released_pin: PinEntry = .{ .kind = .revision, .released = true, .source = pin.source };

    try self.store.begin(self.options.index_work_bytes);
    defer self.store.end();
    var next_root = self.root;
    next_root.next_lsn = accepted_pos.next_lsn;
    next_root.reads_root = try self.tree().put(
        next_root.reads_root,
        try operationKey(release.read.owner),
        try self.encodeValue(released_pin),
    );
    next_root.operations_root = try self.tree().put(
        next_root.operations_root,
        try operationKey(release.operation),
        try self.encodeValue(evidence_content),
    );

    try self.publishRecord(.{
        .definition = p.Growth.current_definition,
        .previous_commitment = self.commitment,
        .root = next_root,
        .action = .{ .read_release = receipt },
        .evidence = evidence_content,
    }, .manifest_checkpoint, guard);
    return receipt;
}

pub fn transactionPinState(self: *Self, identity: d.Operation, guard: Guard) !Transaction.PinState {
    defer _ = self.scratch.reset(.retain_capacity);
    try self.root.initialization.target().requireOperation(identity);
    try authorize(guard);
    try self.requireReady();
    const value = try self.tree().get(self.root.reads_root, try operationKey(identity)) orelse {
        try authorize(guard);
        return .{};
    };
    const pin = try self.decodeValue(PinEntry, value);
    if (pin.kind != .transaction) return error.DocumentOperationConflict;
    try pin.source.validate();
    try authorize(guard);
    return .{ .handle = .{ .owner = identity, .content = pin.source }, .released = pin.released };
}

fn requireTransactionMembership(self: *Self, binding: @import("TransactionDecisionLog.zig").Binding, coordination: u64, basis: p.Transaction.DocumentGuard, actions: p.Transaction.Directory, active: bool) !void {
    if (coordination == self.root.initialization.partition) return error.InvalidTransactionPartition;
    var journal = try @import("TransactionDecisionLog.zig").init(self.allocator, self.log, self.objects, coordination, binding);
    try journal.recover();
    if (journal.next_lsn == 0 or (active and journal.decision != null)) return error.TransactionNotFrozen;
    var selected = try @import("TransactionDirectory.zig").init(self.allocator, self.objects, binding.begin.identity, .participants, binding.begin.limits.participants, 1, self.options.index_work_bytes);
    defer selected.deinit();
    try selected.restore(binding.attempt.participants);
    const entry = try selected.get((p.Transaction.Guard{ .document = basis }).target()) orelse return error.TransactionObjectNotSelected;
    if (entry.participant != .document or !std.meta.eql(entry.participant.document.guard, basis) or
        !std.meta.eql(entry.participant.document.actions, @as(?p.Transaction.Directory, actions))) return error.InvalidTransactionPreparation;
}

pub fn prepareTransaction(self: *Self, binding: @import("TransactionDecisionLog.zig").Binding, coordination: u64, basis: p.Transaction.DocumentGuard, pin: p.Transaction.Pin, directory: p.Transaction.Directory, guard: Guard) !p.Transaction.Prepared {
    try self.requireRecovered();
    try binding.validate();
    try authorize(guard);
    const handle = if (self.root.transaction) |known| known else blk: {
        try self.requireTransactionMembership(binding, coordination, basis, directory, true);
        try basis.requireUnchanged(try self.transactionGuard(guard));
        if (self.root.declared.retired) return error.TransactionConflict;
        const source = try self.inspectTransactionPin(pin, guard);
        if (!std.meta.eql(source.guard, basis) or !std.meta.eql(source.identity, binding.begin.identity)) return error.InvalidTransactionCut;
        const original = self.root;
        const successor = try self.evaluatePreparation(binding, source, pin, directory, guard);
        const value: Transaction.Preparation = .{ .definition = p.Growth.current_definition, .coordination = coordination, .binding = binding, .guard = basis, .source = pin, .actions = directory, .predecessor = original, .successor = successor };
        break :blk try Transaction.stagePreparation(self.objects, value);
    };
    const value = try Transaction.loadPreparation(self.objects, handle);
    if (!std.meta.eql(value.binding, binding) or value.coordination != coordination or !std.meta.eql(value.actions, directory) or
        !std.meta.eql(value.guard, basis) or !std.meta.eql(value.source, pin)) return error.TransactionPrepared;
    const prepared = try value.prepared(handle);
    // A committed Document operation carries a real, distinct physical
    // acceptance position even when several edits share one common decision.
    if (self.root.transaction != null and self.root.next_lsn < prepared.position.next_lsn) try self.requireTransactionMembership(binding, coordination, basis, directory, true);
    while (self.root.next_lsn < prepared.position.next_lsn) {
        const next = try self.prepareProgress(value, handle);
        try self.publishRecord(.{ .definition = p.Growth.current_definition, .root = next, .previous_commitment = self.commitment, .action = .{ .transaction_prepare = handle }, .evidence = null }, .manifest_checkpoint, guard);
    }
    if (self.root.next_lsn != prepared.position.next_lsn or !std.meta.eql(self.root.transaction, @as(?p.Transaction.Pin, handle))) return error.InvalidTransactionPreparation;
    try authorize(guard);
    return prepared;
}

fn prepareProgress(self: *Self, value: Transaction.Preparation, handle: p.Transaction.Pin) !Records.Root {
    var prior = value.predecessor;
    if (self.root.transaction) |known| {
        if (!std.meta.eql(handle, known) or self.root.next_lsn <= prior.next_lsn) return error.InvalidTransactionPreparation;
        prior.transaction = known;
        prior.next_lsn = self.root.next_lsn;
    }
    if (!std.meta.eql(self.root, prior) or self.root.next_lsn >= (try value.preparedPosition()).next_lsn) return error.InvalidTransactionPreparation;
    prior.next_lsn = (try self.nextPosition()).next_lsn;
    prior.transaction = handle;
    return prior;
}

fn evaluatePreparation(self: *Self, binding: @import("TransactionDecisionLog.zig").Binding, source: Transaction.Source, pin: p.Transaction.Pin, directory: p.Transaction.Directory, guard: Guard) !Transaction.Roots {
    const Actions = @import("DocumentTransactionActions.zig");
    const actions = try Actions.load(self.objects, binding.begin.identity, directory);
    try actions.workspace.requireSource(source, pin);
    if (actions.workspace.last_statement > binding.attempt.last_statement) return error.InvalidTransactionPreparation;
    const original = self.root;
    self.private_evaluation = true;
    defer {
        self.root = original;
        self.private_evaluation = false;
    }
    var cursor: ?u64 = null;
    var count: u64 = 0;
    while (try Actions.next(&self.store, actions, cursor)) |item| {
        const entry = item.entry;
        count += 1;
        if (count > actions.count or try self.findOutcome(entry.change.operation()) != null) return error.TransactionConflict;
        const bytes = if (entry.change.content()) |content| try self.loadBytes(self.allocator, "document-payloads", content) else &.{};
        defer self.allocator.free(bytes);
        const result = try self.applyPrivateChange(entry.statement, entry.change, bytes, source.guard, original.next_lsn, guard);
        if (!std.meta.eql(result, entry.outcome) or self.root.next_lsn != try std.math.add(u64, original.next_lsn, count)) return error.InvalidTransactionPreparation;
        cursor = entry.statement.sequence;
    }
    if (count != directory.count) return error.InvalidTransactionPreparation;
    return Transaction.Roots.fromPartition(self.root);
}

pub fn resolveTransaction(self: *Self, guard: Guard) !?p.Transaction.Decision {
    try authorize(guard);
    try self.requireRecovered();
    const handle = self.root.transaction orelse return null;
    const value = try Transaction.loadPreparation(self.objects, handle);
    const decision = try value.decision(self.allocator, self.log, self.objects, handle) orelse return error.TransactionPrepared;
    const root = try self.decisionRoot(value, handle, decision);
    try self.publishRecord(.{ .definition = p.Growth.current_definition, .previous_commitment = self.commitment, .root = root, .action = .{ .transaction_resolve = decision }, .evidence = null }, .manifest_checkpoint, guard);
    return decision;
}

fn decisionRoot(self: *Self, value: Transaction.Preparation, handle: p.Transaction.Pin, decision: p.Transaction.Decision) !Records.Root {
    try decision.requireAttempt(value.binding.attempt);
    const full = try value.preparedPosition();
    if (!std.meta.eql(self.root.transaction, @as(?p.Transaction.Pin, handle)) or self.root.next_lsn <= value.predecessor.next_lsn or self.root.next_lsn > full.next_lsn) return error.InvalidTransactionPreparation;
    var expected = value.predecessor;
    expected.next_lsn = self.root.next_lsn;
    expected.transaction = handle;
    if (!std.meta.eql(expected, self.root)) return error.InvalidTransactionPreparation;
    var next = self.root;
    next.transaction = null;
    next.next_lsn = (try self.nextPosition()).next_lsn;
    if (decision.outcome == .committed) {
        if (self.root.next_lsn != full.next_lsn) return error.InvalidTransactionPreparation;
        value.successor.install(&next);
        if (!std.meta.eql(next.documents_root, self.root.documents_root)) next.changed_next_lsn = next.next_lsn;
    }
    return next;
}

pub fn pinTransaction(self: *Self, identity: p.Transaction.Identity, expected: d.Position, guard: Guard) !p.Transaction.Pin {
    try identity.requireObject(self.root.declared.declaration.interpretation.object);
    try expected.validate();
    const prior = try self.transactionPinState(identity.begin, guard);
    if (prior.handle) |known| {
        if (prior.released) return error.DocumentTransactionSourceReleased;
        const source = try self.inspectTransactionPin(known, guard);
        if (!std.meta.eql(source.guard.source.observed, expected)) return error.TransactionIdentityConflict;
        return known;
    }
    if (self.root.declared.retired or !std.meta.eql(self.root.position(), expected)) return error.TransactionConflict;
    if (try self.findOutcome(identity.begin) != null) return error.DocumentOperationConflict;
    const source: Transaction.Source = .{ .definition = p.Growth.current_definition, .identity = identity, .initialization = self.root.initialization, .declared = self.root.declared, .guard = .{ .source = self.collectionCut() }, .heads = self.root.documents_root, .row_keys = self.root.row_keys, .revisions = self.root.revisions_root, .replicas = self.root.replicas_root, .operations = self.root.operations_root };
    const handle = try Transaction.stageSource(self.objects, source);
    try self.publishTransactionPin(handle, false, guard);
    return handle;
}

pub fn inspectTransactionPin(self: *Self, handle: p.Transaction.Pin, guard: Guard) !Transaction.Source {
    const prior = try self.transactionPinState(handle.owner, guard);
    if (prior.handle == null or !std.meta.eql(prior.handle.?, handle)) return error.DocumentTransactionSourceMissing;
    if (prior.released) return error.DocumentTransactionSourceReleased;
    const source = try Transaction.loadSource(self.objects, handle);
    try self.root.initialization.requireSame(source.initialization);
    try authorize(guard);
    return source;
}

pub fn releaseTransactionPin(self: *Self, handle: p.Transaction.Pin, guard: Guard) !void {
    const prior = try self.transactionPinState(handle.owner, guard);
    if (prior.handle == null or !std.meta.eql(prior.handle.?, handle)) return error.DocumentTransactionSourceMissing;
    if (!prior.released) try self.publishTransactionPin(handle, true, guard);
}

fn publishTransactionPin(self: *Self, handle: p.Transaction.Pin, released: bool, guard: Guard) !void {
    defer _ = self.scratch.reset(.retain_capacity);
    try self.store.begin(self.options.index_work_bytes);
    defer self.store.end();
    var root = self.root;
    root.next_lsn = (try self.nextPosition()).next_lsn;
    root.reads_root = try self.tree().put(root.reads_root, try operationKey(handle.owner), try self.encodeValue(PinEntry{ .kind = .transaction, .released = released, .source = handle.content }));
    try self.publishRecord(.{ .definition = p.Growth.current_definition, .previous_commitment = self.commitment, .root = root, .action = if (released) .{ .transaction_release = handle } else .{ .transaction_pin = handle }, .evidence = null }, .manifest_checkpoint, guard);
}

/// Observe a conservative whole-partition transaction guard. This does not
/// acquire a read pin, enlist the partition, or establish a common snapshot.
pub fn transactionGuard(self: *Self, guard: Guard) !p.Transaction.DocumentGuard {
    try authorize(guard);
    try self.requireReady();
    const result: p.Transaction.DocumentGuard = .{ .source = self.collectionCut() };
    try result.validate();
    try authorize(guard);
    return result;
}

fn collectionCut(self: *const Self) collection.Cut {
    return .{
        .target = .{
            .definition = p.Growth.current_definition,
            .interpretation = self.root.declared.declaration.interpretation,
            .partition = self.root.initialization.ordinal,
        },
        .observed = self.root.position(),
        .changed_next_lsn = self.root.changed_next_lsn,
        .heads_digest = if (self.root.documents_root) |r| r.digest else null,
    };
}

/// Retain one exact partition-head directory, including the accepted empty set.
/// The host supplies current partition read authority for request.operation.
pub fn beginCollectionRead(self: *Self, request: collection.Request, guard: Guard) !collection.Receipt {
    return self.beginCollectionReadAt(request, null, guard);
}

pub fn beginCollectionReadAt(self: *Self, request: collection.Request, expected: ?d.Position, guard: Guard) !collection.Receipt {
    defer _ = self.scratch.reset(.retain_capacity);
    try request.validate();
    try self.requirePartition(request.target);
    try authorize(guard);
    try self.requireReady();
    if (try self.findOutcome(request.operation)) |existing| {
        if (existing != .collection_read) return error.DocumentOperationConflict;
        try existing.collection_read.requireRequest(request);
        if (expected) |position| if (!std.meta.eql(position, existing.collection_read.cut.observed)) return error.DocumentReadConflict;
        try authorize(guard);
        return existing.collection_read;
    }
    try self.requireCurrent(request.target);
    const limits = self.root.declared.declaration.limits;
    if (request.max_steps > limits.read_steps or request.max_bytes > limits.read_bytes) return error.InvalidDocumentRead;
    if (expected) |position| if (!std.meta.eql(position, self.collectionCut().observed)) return error.DocumentReadConflict;
    const source: Collection.Source = .{
        .definition = p.Growth.current_definition,
        .request = request,
        .cut = self.collectionCut(),
        .heads_root = self.root.documents_root,
        .rows = if (self.root.declared.declaration.configuration.representation == .sql_row) .{ .declared = self.root.declared, .keys = self.root.row_keys } else null,
    };
    try self.beginCandidate();
    defer self.store.end();
    const content = try Collection.stageCandidate(&self.store, source);
    const accepted_pos = try self.nextPosition();
    const receipt: collection.Receipt = .{ .request = request, .cut = source.cut, .source = content, .accepted = accepted_pos };
    try receipt.validate();
    const evidence = try Evidence.stageCandidate(&self.store, .{ .collection_read = receipt });
    var root = self.root;
    root.next_lsn = accepted_pos.next_lsn;
    root.reads_root = try self.tree().put(root.reads_root, try operationKey(request.operation), try self.encodeValue(PinEntry{
        .kind = .collection,
        .released = false,
        .source = content,
    }));
    root.operations_root = try self.tree().put(root.operations_root, try operationKey(request.operation), try self.encodeValue(evidence));
    try self.publishRecord(.{
        .definition = p.Growth.current_definition,
        .previous_commitment = self.commitment,
        .root = root,
        .action = .{ .collection_read = receipt },
        .evidence = evidence,
    }, .manifest_checkpoint, guard);
    return receipt;
}

/// Caller identity is trusted host context, not a field taken from the cursor.
pub fn collectionCursor(self: *Self, receipt: collection.Receipt, principal: u64, guard: Guard) !collection.Cursor {
    defer _ = self.scratch.reset(.retain_capacity);
    try receipt.validate();
    if (principal != receipt.request.operation.principal) return error.PermissionDenied;
    try self.requirePartition(receipt.request.target);
    try authorize(guard);
    try self.requireReady();
    _ = try self.requirePin(receipt.handle(), .collection);
    const outcome = (try self.findOutcome(receipt.request.operation)) orelse return error.DocumentReadMissing;
    if (outcome != .collection_read or !std.meta.eql(outcome.collection_read, receipt)) return error.DocumentReadConflict;
    const cursor = try Collection.sign(self.authority.secret, receipt.handle(), .{
        .after = null,
        .heads = 0,
        .steps = 0,
        .bytes = 0,
        .complete = false,
    });
    try authorize(guard);
    return cursor;
}

const CollectionStore = struct {
    store: *TreeStore,
    steps: u32,
    maximum: u32,
    fn charge(self: *@This()) !void {
        if (self.steps >= self.maximum) return error.DocumentReadLimitExceeded;
        self.steps += 1;
    }
    pub fn load(self: *@This(), reference: pages.Reference) !pages.Page {
        try self.charge();
        return self.store.load(reference);
    }
};

/// Resolve a member against the live collection pin before publishing its
/// independent revision pin. In particular a later checkpoint may have the
/// same revision number with a different state digest and merge epoch.
fn retainedMember(self: *Self, request: doc.Read.Request, handle: doc.Read.Handle) !collection.LiveHead {
    const pin = try self.requirePin(handle, .collection);
    const source = try Collection.load(self.scratch.allocator(), self.objects, pin.source);
    if (!std.meta.eql(source.request.operation, handle.owner)) return error.DocumentReadConflict;
    try request.target.partition.requireSame(source.cut.target);
    var counted: CollectionStore = .{ .store = &self.store, .steps = 0, .maximum = @min(request.max_steps, source.request.max_steps) };
    const members: pages.Tree(CollectionStore) = .{ .store = &counted };
    const value = try members.get(source.heads_root, try docKey(request.target.document)) orelse return error.DocumentNotFound;
    const member = try self.decodeHeadAt(value, source.cut, request.target.document);
    if (member == .deleted) return error.DocumentDeleted;
    if (member.live.cut.accepted_revision != request.from_revision) return error.DocumentReadConflict;
    return member.live;
}

/// At most 16 owned heads. Charge every scan and directory-page visit, including
/// cache hits, against cumulative work. Byte accounting is canonical head JSON.
/// A failed call discloses no prefix; retrying the input cursor is deterministic.
pub fn readCollectionPage(self: *Self, cursor: collection.Cursor, principal: u64, guard: Guard) !collection.Page {
    defer _ = self.scratch.reset(.retain_capacity);
    if (principal != cursor.read.owner.principal) return error.PermissionDenied;
    try authorize(guard);
    try self.requireReady();
    try Collection.verify(self.authority.secret, cursor);
    const pin = try self.requirePin(cursor.read, .collection);
    const source = try Collection.load(self.scratch.allocator(), self.objects, pin.source);
    try self.requirePartition(source.cut.target);
    if (!std.meta.eql(source.request.operation, cursor.read.owner) or
        cursor.coverage.steps > source.request.max_steps or cursor.coverage.bytes > source.request.max_bytes)
        return error.DocumentReadConflict;
    var result: collection.Page = .{ .heads = @splat(null), .count = 0, .cursor = cursor };
    if (cursor.coverage.complete) {
        try authorize(guard);
        return result;
    }
    var counted: CollectionStore = .{ .store = &self.store, .steps = cursor.coverage.steps, .maximum = source.request.max_steps };
    const reader: pages.Tree(CollectionStore) = .{ .store = &counted };
    var page_bytes: u32 = 0;
    var coverage = cursor.coverage;
    scan: while (true) {
        try counted.charge();
        const batch = try reader.scan(source.heads_root, if (coverage.after) |id| try docKey(id) else null);
        for (batch.entries) |slot| {
            const entry = slot orelse break;
            if (result.count == source.request.page_heads) break :scan;
            if (entry.key.len != 16) return error.InvalidDocumentCollection;
            const head = try self.decodeValue(DocumentHead, entry.value);
            try head.validate();
            const cut = head.basis();
            const position = head.position();
            try source.cut.target.requireHistorical(cut.target.partition);
            if (!std.mem.eql(u8, entry.key.slice(), &cut.target.document) or
                position.partition != source.cut.observed.partition or
                position.next_lsn > source.cut.changed_next_lsn)
                return error.InvalidDocumentCollection;
            const size: u32 = entry.value.len;
            if (size > source.request.page_bytes - page_bytes) {
                if (result.count == 0) return error.DocumentReadLimitExceeded;
                break :scan;
            }
            if (size > source.request.max_bytes - coverage.bytes) return error.DocumentReadLimitExceeded;
            result.heads[result.count] = head;
            result.count += 1;
            page_bytes += size;
            coverage.bytes += size;
            coverage.heads = std.math.add(u64, coverage.heads, 1) catch return error.DocumentReadLimitExceeded;
            coverage.after = cut.target.document;
        }
        if (batch.next == null) {
            coverage.complete = true;
            break;
        }
        if (result.count == source.request.page_heads) break;
    }
    coverage.steps = counted.steps;
    result.cursor = try Collection.sign(self.authority.secret, cursor.read, coverage);
    try result.validate();
    try authorize(guard);
    return result;
}

pub fn releaseCollectionRead(self: *Self, release: collection.Release, guard: Guard) !collection.ReleaseReceipt {
    defer _ = self.scratch.reset(.retain_capacity);
    try release.validate();
    try self.requirePartition(release.target);
    try authorize(guard);
    try self.requireReady();
    if (try self.findOutcome(release.operation)) |existing| {
        if (existing != .collection_release) return error.DocumentOperationConflict;
        try existing.collection_release.requireRelease(release);
        try authorize(guard);
        return existing.collection_release;
    }
    const pin = try self.requirePin(release.read, .collection);
    const source = try Collection.load(self.scratch.allocator(), self.objects, pin.source);
    try source.request.target.requireSame(release.target);
    if (!std.meta.eql(source.request.operation, release.read.owner)) return error.DocumentReadConflict;
    const receipt: collection.ReleaseReceipt = .{ .release = release, .accepted = try self.nextPosition() };
    try receipt.validate();
    try self.beginCandidate();
    defer self.store.end();
    const evidence = try Evidence.stageCandidate(&self.store, .{ .collection_release = receipt });
    var root = self.root;
    root.next_lsn = receipt.accepted.next_lsn;
    root.reads_root = try self.tree().put(root.reads_root, try operationKey(release.read.owner), try self.encodeValue(PinEntry{
        .kind = .collection,
        .released = true,
        .source = pin.source,
    }));
    root.operations_root = try self.tree().put(root.operations_root, try operationKey(release.operation), try self.encodeValue(evidence));
    try self.publishRecord(.{
        .definition = p.Growth.current_definition,
        .previous_commitment = self.commitment,
        .root = root,
        .action = .{ .collection_release = receipt },
        .evidence = evidence,
    }, .manifest_checkpoint, guard);
    return receipt;
}

pub fn archive(
    self: *Self,
    cut: d.Position,
    limits: History.Limits,
    guard: Guard,
) !History.Coverage {
    defer _ = self.scratch.reset(.retain_capacity);
    try cut.validate();
    try limits.validate();
    try authorize(guard);
    try self.requireReady();
    if (cut.partition != self.root.initialization.partition or
        cut.next_lsn == 0 or
        cut.next_lsn > self.root.next_lsn)
    {
        return error.InvalidDocumentArchive;
    }
    const current_archive = self.root.archive orelse History.Coverage.empty;
    if (current_archive.through >= cut.next_lsn) {
        try authorize(guard);
        return current_archive;
    }

    try self.store.begin(self.options.index_work_bytes);
    defer self.store.end();
    const staged = try History.stage(
        self.scratch.allocator(),
        &self.store,
        self.log,
        cut.partition,
        current_archive,
        cut,
        limits,
    );
    if (staged.frames == 0) return error.InvalidDocumentArchive;
    try History.verifyExtension(
        self.scratch.allocator(),
        &self.store,
        current_archive,
        staged.coverage,
        cut.partition,
        self.root.next_lsn,
    );
    var next_root = self.root;
    next_root.next_lsn = (try self.nextPosition()).next_lsn;
    next_root.archive = staged.coverage;
    try self.publishRecord(.{
        .definition = p.Growth.current_definition,
        .previous_commitment = self.commitment,
        .root = next_root,
        .action = .{ .archive = staged.coverage },
        .evidence = null,
    }, .manifest_checkpoint, guard);
    return staged.coverage;
}

pub fn checkpointRecovery(
    self: *Self,
    cut: d.Position,
    guard: Guard,
) !Records.RecoveryReference {
    defer _ = self.scratch.reset(.retain_capacity);
    try cut.validate();
    try authorize(guard);
    try self.requireReady();
    if (cut.partition != self.root.initialization.partition or
        cut.next_lsn == 0 or
        cut.next_lsn > self.root.next_lsn)
    {
        return error.InvalidDocumentRecovery;
    }
    if (self.root.recovery) |reference| {
        if (reference.next_lsn >= cut.next_lsn) {
            try authorize(guard);
            return reference;
        }
    }
    const reference = try Recovery.stage(self.objects, self.root, self.commitment);
    const next_lsn = (try self.nextPosition()).next_lsn;
    const loaded = try Recovery.load(self.scratch.allocator(), self.objects, reference, next_lsn, self.root.initialization);
    if (!std.meta.eql(loaded.root, self.root) or !std.mem.eql(u8, &loaded.commitment, &self.commitment)) {
        return error.InvalidDocumentRecovery;
    }
    var next_root = self.root;
    next_root.next_lsn = next_lsn;
    next_root.recovery = reference;
    try self.publishRecord(.{
        .definition = p.Growth.current_definition,
        .previous_commitment = self.commitment,
        .root = next_root,
        .action = .{ .recovery_checkpoint = reference },
        .evidence = null,
    }, .manifest_checkpoint, guard);
    return reference;
}

pub fn archivedThrough(allocator: std.mem.Allocator, frame: Log.Frame) !u64 {
    if (std.mem.startsWith(u8, frame.payload, "DINIT001")) {
        _ = try Initialization.decode(allocator, frame);
        return 0;
    }
    const root = (try Records.decode(allocator, frame, frame.header.partition_id, frame.header.lsn)).record.root;
    const cov = root.archive orelse return 0;
    const reference = root.recovery orelse return 0;
    return @min(cov.through, reference.next_lsn);
}

pub fn trimArchived(self: *Self, guard: Guard) !u64 {
    try self.requireReady();
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    const cov = self.root.archive orelse return 0;
    if (cov.through == 0) return 0;
    const reference = self.root.recovery orelse return error.DocumentCheckpointRequired;
    const through = @min(cov.through, reference.next_lsn);
    self.log.trim(self.root.initialization.partition, through) catch |err| {
        self.ready = false;
        return err;
    };
    return through;
}

fn selectCheckpoint(self: *Self, end: u64, guard: Guard) !void {
    if (end <= 1) return;
    var latest = try self.log.read(self.scratch.allocator(), self.root.initialization.partition, end - 1, 1);
    defer latest.deinit();
    if (latest.frames.len != 1) return error.DocumentHistoryUnavailable;
    const record = (try Records.decode(
        self.scratch.allocator(),
        latest.frames[0],
        self.root.initialization.partition,
        end - 1,
    )).record;
    try self.root.initialization.requireSame(record.root.initialization);
    const reference = record.root.recovery orelse return;
    if (reference.next_lsn <= self.root.next_lsn) return;
    const basis = try Recovery.load(self.scratch.allocator(), self.objects, reference, end, self.root.initialization);
    var publication = try self.log.read(self.scratch.allocator(), self.root.initialization.partition, reference.next_lsn, 1);
    defer publication.deinit();
    if (publication.frames.len != 1) return error.DocumentRecoveryMissing;
    try Recovery.requirePublication(
        basis,
        reference,
        (try Records.decode(
            self.scratch.allocator(),
            publication.frames[0],
            self.root.initialization.partition,
            reference.next_lsn,
        )).record,
    );
    try authorize(guard);
    self.root = basis.root;
    self.commitment = basis.commitment;
}

fn publishRecord(self: *Self, record: Records.Record, kind: Log.FrameKind, guard: Guard) !void {
    var buffer: [Records.max_bytes]u8 = undefined;
    const bytes = try Records.encode(record, &buffer);
    // The WAL or a transaction workspace may publish only durable objects.
    if (self.store.candidate != null) try self.store.flush();
    const fence = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    if (fence.writer_epoch == 0 or fence.policy_epoch == 0) return error.InvalidWalEpoch;
    if (self.private_evaluation) {
        if (record.action != .mutation and record.action != .deletion and record.action != .rows) return error.InvalidTransactionWork;
        self.root = record.root;
        return;
    }
    const receipt = self.log.append(
        self.root.initialization.partition,
        self.root.next_lsn,
        fence.writer_epoch,
        fence.policy_epoch,
        kind,
        bytes,
    ) catch |err| {
        self.ready = false;
        return switch (err) {
            error.StaleWriterEpoch, error.StalePolicyEpoch => err,
            else => error.DocumentAppendUncertain,
        };
    };
    if (receipt.partition_id != record.root.initialization.partition or
        receipt.lsn != self.root.next_lsn or
        receipt.next_lsn != record.root.next_lsn)
    {
        self.ready = false;
        return error.DocumentAppendUncertain;
    }
    self.root = record.root;
    self.commitment = Evidence.hash(bytes);
}

fn stageBytes(self: *Self, prefix: []const u8, bytes: []const u8) !d.Content {
    const content: d.Content = .{ .bytes = bytes.len, .sha256 = Evidence.hash(bytes) };
    var name: [96]u8 = undefined;
    const key = try std.fmt.bufPrint(&name, "{s}/{x}.data", .{ prefix, &content.sha256 });
    const accepted = try self.store.stageObject(key, bytes, content.sha256);
    if (accepted.size != content.bytes or !std.mem.eql(u8, &accepted.sha256, &content.sha256)) {
        return error.InvalidDocumentStateObject;
    }
    return content;
}

fn loadBytes(self: *Self, allocator: std.mem.Allocator, prefix: []const u8, content: d.Content) ![]u8 {
    try content.validate();
    var name: [96]u8 = undefined;
    const key = try std.fmt.bufPrint(&name, "{s}/{x}.data", .{ prefix, &content.sha256 });
    if (content.bytes > Objects.max_object_bytes) return error.InvalidDocumentStateObject;
    const out = try allocator.alloc(u8, @intCast(content.bytes));
    errdefer allocator.free(out);
    try self.objects.readVerified(key, out, content.sha256, error.DocumentStateObjectMissing, error.InvalidDocumentStateObject);
    return out;
}

fn findOutcome(self: *Self, op: d.Operation) !?Evidence.Outcome {
    try op.validate();
    if (!std.meta.eql(op.scope, self.root.initialization.operation.scope)) {
        return error.DocumentPartitionConflict;
    }
    if (std.meta.eql(op, self.root.initialization.operation)) {
        return error.DocumentOperationConflict;
    }
    const key = try operationKey(op);
    if (try self.tree().get(self.root.reads_root, key)) |prior| {
        if ((try self.decodeValue(PinEntry, prior)).kind == .transaction) return error.DocumentOperationConflict;
    }
    const val = (try self.tree().get(self.root.operations_root, key)) orelse return null;
    const content = try self.decodeValue(d.Content, val);
    return try Evidence.load(self.scratch.allocator(), self.objects, content);
}

fn requireLivePin(self: *Self, handle: doc.Read.Handle) !PinEntry {
    return self.requirePin(handle, .revision);
}

fn requirePin(self: *Self, handle: doc.Read.Handle, kind: @FieldType(PinEntry, "kind")) !PinEntry {
    try handle.validate();
    const val = (try self.tree().get(self.root.reads_root, try operationKey(handle.owner))) orelse return error.DocumentReadMissing;
    const pin = try self.decodeValue(PinEntry, val);
    if (pin.kind != kind or !std.meta.eql(pin.source, handle.source)) return error.DocumentReadConflict;
    if (pin.released) return error.DocumentReadReleased;
    return pin;
}

fn pinnedRevision(self: *Self, cut: doc.Cut, revision: u64) !RevisionEntry {
    try cut.requireRevision(revision);
    const key = try revisionKey(cut.target.document, revision);
    // The complemented epoch sorts the newest visible checkpoint first.
    // Earlier pins can still resolve their original bytes after multiple checkpoints.
    const found: RevisionEntry = found: {
        if (cut.merge_epoch > 1) {
            const batch = try self.tree().scanFrom(self.root.revisions_root, try checkpointRevisionKey(key, cut.merge_epoch));
            if (batch.entries[0]) |entry| {
                if (entry.key.len == 32 and std.mem.startsWith(u8, entry.key.slice(), key.slice())) {
                    const baseline = try self.decodeValue(RevisionEntry, entry.value);
                    if (baseline.kind != .checkpoint or baseline.merge_epoch != ~std.mem.readInt(u64, entry.key.data[24..32], .big)) return error.InvalidDocumentPartitionRecord;
                    break :found baseline;
                }
            }
        }
        const original = try self.tree().get(self.root.revisions_root, key) orelse return error.DocumentHistoryUnavailable;
        const mutation = try self.decodeValue(RevisionEntry, original);
        if (mutation.kind != .mutation) return error.InvalidDocumentPartitionRecord;
        break :found mutation;
    };
    if (found.merge_epoch > cut.merge_epoch or found.lsn >= cut.accepted.next_lsn or
        (revision == cut.accepted_revision and (found.merge_epoch != cut.merge_epoch or !std.meta.eql(found.state, cut.state)))) return error.InvalidDocumentPartitionRecord;
    return found;
}

fn getDocumentHead(self: *Self, document_id: [16]u8) !?collection.LiveHead {
    return switch (try self.lookupHead(document_id) orelse return null) {
        .live => |head| head,
        .deleted => error.DocumentDeleted,
    };
}

fn lookupHead(self: *Self, document_id: [16]u8) !?DocumentHead {
    return self.lookupHeadAt(self.root.documents_root, self.collectionCut(), document_id);
}

pub const Evaluated = struct { workspace: Transaction.Workspace, outcome: Transaction.Provisional };

pub fn evaluateTransaction(self: *Self, begin: p.Transaction.Begin, pin: p.Transaction.Pin, previous: ?Transaction.Workspace, statement: p.Transaction.Statement, change: Transaction.Change, payload: []const u8, guard: Guard) !Evaluated {
    try begin.validate();
    try change.requireStatement(statement);
    if (begin.mode == .read_only) return error.ReadOnlyTransaction;
    if (!std.meta.eql(begin.identity, statement.transaction) or statement.sequence > begin.limits.statements or self.private_evaluation) return error.InvalidTransactionWorkspace;
    const frozen = try self.inspectTransactionPin(pin, guard);
    if (!std.meta.eql(frozen.identity, begin.identity) or !std.meta.eql(change.partition(), frozen.guard.source.target)) return error.TransactionObjectNotSelected;
    const original = self.root;
    defer {
        self.root = original;
        self.private_evaluation = false;
    }
    self.private_evaluation = true;
    self.root.declared = frozen.declared;
    self.root.reads_root = null;
    self.root.archive = null;
    self.root.recovery = null;
    if (previous) |workspace| {
        try workspace.requireSource(frozen, pin);
        if (workspace.last_statement >= statement.sequence) return error.TransactionStatementConflict;
        workspace.roots.install(&self.root);
        self.root.next_lsn = workspace.position.next_lsn;
        self.root.changed_next_lsn = workspace.position.next_lsn;
    } else {
        Transaction.Roots.fromSource(frozen).install(&self.root);
        self.root.next_lsn = frozen.guard.source.observed.next_lsn;
        self.root.changed_next_lsn = frozen.guard.source.changed_next_lsn;
    }
    if (try self.findOutcome(change.operation()) != null) return error.DocumentOperationConflict;
    const outcome = try self.applyPrivateChange(statement, change, payload, frozen.guard, null, guard);
    const workspace: Transaction.Workspace = .{ .definition = p.Growth.current_definition, .identity = begin.identity, .source = pin, .guard = frozen.guard, .roots = Transaction.Roots.fromPartition(self.root), .last_statement = statement.sequence, .position = self.root.position() };
    try workspace.validate();
    try authorize(guard);
    return .{ .workspace = workspace, .outcome = outcome };
}

fn applyPrivateChange(self: *Self, statement: p.Transaction.Statement, change: Transaction.Change, payload: []const u8, frozen: p.Transaction.DocumentGuard, workspace_floor: ?u64, guard: Guard) !Transaction.Provisional {
    const outcome: Transaction.Provisional = .{ .statement = statement, .result = switch (change) {
        .mutation => |v| blk: {
            const receipt = if (v.lineage.profile == .causal_crdt) try self.applyCausal(v, payload, guard) else try self.applyOrdered(v, payload, guard);
            break :blk .{ .edit = .{ .target = v.target, .revision = receipt.accepted_revision, .state = receipt.state } };
        },
        .deletion => |v| blk: {
            if (payload.len != 0) return error.InvalidTransactionWork;
            const receipt = try self.deleteAt(v, workspace_floor, guard);
            break :blk .{ .edit = .{ .target = v.expected.target, .revision = receipt.deleted_revision, .state = null } };
        },
        .rows => |v| blk: {
            const receipt = try self.applyRowStatementAt(v, payload, frozen, guard);
            break :blk .{ .rows = .{ .target = change.partition(), .matched = receipt.matched, .changed = receipt.changed, .changes_digest = receipt.changes_digest } };
        },
    } };
    try outcome.requireChange(statement, change);
    return outcome;
}

pub fn readTransaction(self: *Self, output: std.mem.Allocator, frozen: Transaction.Source, pin: p.Transaction.Pin, workspace: ?Transaction.Workspace, request: Transaction.Read, guard: Guard) !Transaction.ReadResult {
    defer _ = self.scratch.reset(.retain_capacity);
    try authorize(guard);
    try self.root.initialization.requireSame(frozen.initialization);
    try request.validate();
    if (!std.meta.eql(request.partition(), frozen.guard.source.target)) return error.InvalidTransactionRead;
    var cut = frozen.guard.source;
    var heads = frozen.heads;
    var keys = frozen.row_keys;
    if (workspace) |active| {
        try active.requireSource(frozen, pin);
        heads = active.roots.heads;
        keys = active.roots.row_keys;
        cut.observed = active.position;
        if (!std.meta.eql(heads, frozen.heads)) cut.changed_next_lsn = active.position.next_lsn;
        cut.heads_digest = if (heads) |ref| ref.digest else null;
    }
    const limits = frozen.declared.declaration.limits;
    const result: Transaction.ReadResult = switch (request) {
        .guard => .{ .guard = frozen.guard },
        .head => |target| .{ .head = try self.lookupHeadAt(heads, cut, target.document) },
        .row => |v| .{ .row = try self.rowAt(output, v, cut, heads, keys, frozen.declared) },
        .members => |v| members: {
            var out: @FieldType(Transaction.ReadResult, "members") = .{};
            var counted: CollectionStore = .{ .store = &self.store, .steps = 0, .maximum = limits.read_steps };
            const reader: pages.Tree(CollectionStore) = .{ .store = &counted };
            var after = if (v.after) |id| @as(?pages.Key, try docKey(id)) else null;
            var bytes: usize = 0;
            while (true) {
                try counted.charge();
                const batch = try reader.scan(heads, after);
                for (batch.entries) |row| {
                    const entry = row orelse break;
                    if (out.count == v.limit) break :members .{ .members = out };
                    if (entry.key.len != 16) return error.InvalidDocumentCollection;
                    if (entry.value.len > limits.read_bytes - bytes) {
                        if (out.count == 0) return error.DocumentReadLimitExceeded;
                        break :members .{ .members = out };
                    }
                    bytes += entry.value.len;
                    out.heads[out.count] = try self.decodeHeadAt(entry.value, cut, entry.key.data[0..16].*);
                    out.count += 1;
                }
                after = batch.next;
                if (after == null) {
                    out.complete = true;
                    break :members .{ .members = out };
                }
                if (out.count == v.limit) break :members .{ .members = out };
            }
        },
        .causal_path => |v| path: {
            try requireCausalPath(v.path, limits);
            const head = try self.lookupHeadAt(heads, cut, v.target.document);
            var out: @FieldType(Transaction.ReadResult, "causal_path") = .{ .head = head, .path = try pathHash(v.path), .status = null, .alternatives = 0 };
            if (head != null and head.? == .live) {
                const state = try Logical.load(self.scratch.allocator(), self.objects, head.?.basis().state);
                try v.target.requireHistorical(state.target);
                if (state.layout != .causal_map) return error.DocumentLogicalLayoutMismatch;
                var tree_view: LogicalTree = .{ .index = .{ .root = state.index }, .summary = .{ .conflicts = state.conflicts }, .limits = .{ .depth = limits.path_depth, .conflicts = limits.unresolved_conflicts, .steps = limits.read_steps } };
                const view = try tree_view.lookup(&self.logical_store, v.path);
                out.status = view.status;
                out.alternatives = view.count;
            }
            break :path .{ .causal_path = out };
        },
    };
    errdefer if (result == .row) result.row.deinit(output);
    try result.validate(self.scratch.allocator(), request);
    try authorize(guard);
    return result;
}

fn lookupHeadAt(self: *Self, root: ?pages.Reference, frontier: collection.Cut, document_id: [16]u8) !?DocumentHead {
    const val = (try self.tree().get(root, try docKey(document_id))) orelse return null;
    return try self.decodeHeadAt(val, frontier, document_id);
}

fn decodeHeadAt(self: *Self, val: pages.Value, frontier: collection.Cut, document_id: [16]u8) !DocumentHead {
    const head = try self.decodeValue(DocumentHead, val);
    try head.validate();
    const cut = head.basis();
    try frontier.target.requireHistorical(cut.target.partition);
    if (!std.mem.eql(u8, &document_id, &cut.target.document) or head.position().partition != frontier.observed.partition or head.position().next_lsn > frontier.changed_next_lsn)
        return error.InvalidDocumentPartitionRecord;
    return head;
}

fn getReplicaState(self: *Self, document_id: [16]u8, replica_id: [16]u8) !?doc.ReplicaState {
    const val = (try self.tree().get(self.root.replicas_root, try replicaKey(document_id, replica_id))) orelse return null;
    return try self.decodeValue(doc.ReplicaState, val);
}

fn encodeValue(self: *Self, value: anytype) !pages.Value {
    _ = self;
    var buffer: [2048]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var encoder: std.json.Stringify = .{ .writer = &writer };
    try p.Json.write(value, &encoder);
    return pages.Value.init(writer.buffered());
}

fn decodeValue(self: *Self, comptime T: type, value: pages.Value) !T {
    const parsed = try p.Json.parseFromSlice(T, self.scratch.allocator(), value.slice());
    return parsed.value;
}

fn docKey(document_id: [16]u8) !pages.Key {
    return pages.Key.init(&document_id);
}

fn revisionKey(document_id: [16]u8, revision: u64) !pages.Key {
    var bytes: [24]u8 = undefined;
    @memcpy(bytes[0..16], &document_id);
    std.mem.writeInt(u64, bytes[16..24], revision, .big);
    return pages.Key.init(&bytes);
}

fn checkpointRevisionKey(revision: pages.Key, epoch: u64) !pages.Key {
    var bytes: [32]u8 = undefined;
    @memcpy(bytes[0..24], revision.slice());
    std.mem.writeInt(u64, bytes[24..32], ~epoch, .big);
    return pages.Key.init(&bytes);
}

fn replicaKey(document_id: [16]u8, replica_id: [16]u8) !pages.Key {
    var bytes: [32]u8 = undefined;
    @memcpy(bytes[0..16], &document_id);
    @memcpy(bytes[16..32], &replica_id);
    return pages.Key.init(&bytes);
}

fn operationKey(op: d.Operation) !pages.Key {
    var bytes: [16]u8 = undefined;
    std.mem.writeInt(u64, bytes[0..8], op.principal, .big);
    std.mem.writeInt(u64, bytes[8..16], op.operation, .big);
    return pages.Key.init(&bytes);
}

fn tree(self: *Self) pages.Tree(TreeStore) {
    return .{ .store = &self.store };
}

fn nextPosition(self: *Self) !d.Position {
    if (self.statement_position) |position| return position;
    return .{
        .partition = self.root.initialization.partition,
        .next_lsn = std.math.add(u64, self.root.next_lsn, 1) catch return error.DocumentPositionExhausted,
    };
}

fn authorize(guard: Guard) !void {
    _ = try guard.acquire(guard.context);
    guard.release(guard.context);
}

fn requireReady(self: *Self) !void {
    try self.requireRecovered();
    if (self.root.transaction != null) return error.TransactionPrepared;
}
fn requireRecovered(self: *Self) !void {
    if (!self.ready) return error.DocumentRecoveryRequired;
    if (self.private_evaluation) return;
    if (try self.log.tail(self.root.initialization.partition) != self.root.next_lsn) {
        self.ready = false;
        return error.DocumentRecoveryRequired;
    }
}

fn requirePartition(self: *Self, target: doc.Partition) !void {
    try target.validate();
    if (target.partition != self.root.initialization.ordinal or
        !std.meta.eql(
            target.interpretation.object,
            self.root.initialization.declared.declaration.interpretation.object,
        ))
    {
        return error.DocumentPartitionConflict;
    }
}
