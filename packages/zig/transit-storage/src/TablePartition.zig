//! Single-owner Table acceptance and immutable row indexes. This owner is a
//! storage component: an adapter must provide current authorization and serialize
//! its use. No actor mailbox or native resource-block protocol carries row data.
const std = @import("std");
const p = @import("transit_protocol");
const d = p.DataLifecycle;
const f = @import("transit_fuze");
const Log = @import("TransitLog.zig");
const Objects = @import("TransitObjectStore.zig");
const TreeStore = @import("TreeStore.zig");
const OrderedKeys = @import("OrderedKeyIndex.zig");
const pages = TreeStore.pages;
const r = @import("TablePartitionRecord.zig");
const Declaration = @import("TableDeclaration.zig");
const Interpretations = @import("TableInterpretations.zig");
const Snapshot = @import("TableSnapshot.zig");
const Archive = @import("TableArchive.zig");
const Recovery = @import("TableRecovery.zig");
const StoredEvidence = @import("TableEvidence.zig");
const Dml = @import("TableDmlIntent.zig");
const Transaction = @import("TableTransaction.zig");
const Self = @This();
pub const Root = r.Root;
pub const Outcome = r.Outcome;
pub const Operation = r.Operation;
pub const OperationState = union(enum) { not_observed, admitted: Operation, rejected: Operation, cancelled: Operation, committed: Evidence };
pub const Evidence = struct {
    binding: d.Binding,
    resulting: Declaration.Stored,
    outcome: Outcome,
    transaction: ?p.Transaction.Decision,
};
const Changes = @import("TableChanges.zig");
pub const max_changes = Changes.max_changes;
pub const max_row_bytes = Log.max_payload_bytes - r.max_metadata_bytes - r.header_bytes;
pub const default_build_resident_bytes = 64 * 1024 * 1024;
pub const default_predicate_resident_bytes = 4 * 1024 * 1024;

/// The service acquires its authorization/retirement fence here and holds it
/// until release. This callback runs for observations and again after staging,
/// immediately before append. A lease supplied by a client is not a Guard.
pub const Guard = @import("PublicationGuard.zig");
pub const Options = struct {
    /// Explicitly selected by the database owner. Ordinary Table opens refuse
    /// KV declarations, including checkpoint-based recovery and cached roots.
    kind: Declaration.Kind = .table,
    /// Only transaction recovery/control owners may open an unresolved barrier.
    transaction_control: bool = false,
    resident_pages: usize = 16,
    index_work_bytes: usize = 64 * 1024 * 1024,
    /// Simultaneous private allocations for mutations, rewrites and flushes.
    /// Reader caches, index staging and WAL/provider buffers have separate bounds.
    build_resident_bytes: usize = default_build_resident_bytes,
    segment_cache_bytes: usize = f.TSeg.max_segment_bytes,
    /// Physical build granularity, independent of operation/result row limits.
    segment_rows_per_group: u32 = 256,
    segment_decode_bytes: usize = 64 * 1024 * 1024,
    /// Encoded predicate outcomes and scratch, separate from output decoding.
    segment_predicate_bytes: usize = default_predicate_resident_bytes,
    /// Total decoded visits across statement passes, independent of Table size.
    statement_scan_rows: u64 = 1_000_000,
    statement_scan_bytes: u64 = 64 * 1024 * 1024,
    /// Same physical namespace, with quota reserved for cancellation/rejection.
    control: ?struct { log: Log.Log, objects: Objects.ObjectStore } = null,
};
pub const Change = Changes.Change;
pub const Ingestion = Changes.Ingestion;
pub const SnapshotHandle = Snapshot.Handle;
pub const Retention = Snapshot.Retention;
pub const PinState = struct {
    interpretation: d.Definition,
    position: d.Position,
    retired: bool,
    handle: ?SnapshotHandle,
    released: bool,
};
pub const SnapshotDefinition = Snapshot.Owned;
/// Logical acceptance history is separate from physical flush/pin/control
/// records. A no-op statement still has an accepted operation and source root.
pub const HistoryEntry = struct {
    root: Root,
    receipt: r.Receipt,
    commitment: [32]u8,
};
pub const HistoryReceipt = r.Receipt;
pub const HistoryPage = struct {
    object: d.Object,
    through: d.Position,
    next: d.Position,
    scanned: u8 = 0,
    entries: [pages.page_entries]?HistoryEntry = @splat(null),
    count: u8 = 0,
};
/// A point within an explicitly retained history. The commitment is the exact
/// WAL record digest, not the current root or a native resource revision.
pub const HistoryPoint = struct {
    lease: SnapshotHandle,
    position: d.Position,
    commitment: [32]u8,
    pub fn cursorSource(self: HistoryPoint) !d.Content {
        try self.lease.owner.validate();
        try self.lease.content.validate();
        try self.position.validate();
        if (self.position.next_lsn == 0 or std.mem.allEqual(u8, &self.commitment, 0)) return error.InvalidTableHistory;
        var bytes: [2048]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&bytes);
        try std.json.Stringify.value(self, .{}, &writer);
        var hash = std.crypto.hash.sha2.Sha256.init(.{});
        hash.update("transit.table.history.cursor.v1\x00");
        hash.update(&p.Growth.definition_bytes);
        hash.update(writer.buffered());
        return .{ .bytes = writer.end, .sha256 = hash.finalResult() };
    }
};
pub const HistoryDefinition = struct {
    point: HistoryPoint,
    root: Root,
    declaration: Declaration.Owned,
    pub fn deinit(self: *HistoryDefinition) void {
        self.declaration.deinit();
        self.* = undefined;
    }
};
pub const HistoryRows = struct {
    point: HistoryPoint,
    page: SnapshotPage,
    pub fn deinit(self: *HistoryRows) void {
        self.page.deinit();
        self.* = undefined;
    }
};
pub const SnapshotCursor = struct { source: d.Content, after: [f.TableRow.Identity.encoded_bytes]u8 };
pub const KeyRange = @import("TableKeyRange.zig");
pub const KeyRangePage = struct {
    source: SnapshotHandle,
    interpretation: Declaration.Stored,
    accepted: d.Position,
    changed_lsn: u64,
    total_rows: u64,
    rows: [8]?OwnedRow = @splat(null),
    count: u8 = 0,
    encoded_bytes: u32 = 0,
    next: ?KeyRange.Cursor = null,
    pub fn deinit(self: *KeyRangePage) void {
        for (&self.rows) |*slot| if (slot.*) |*row| row.deinit();
        self.* = undefined;
    }
};
pub const ReadLimits = struct {
    rows: u8 = pages.page_entries,
    encoded_bytes: u32 = 4 * 1024 * 1024,
    pub fn validate(self: ReadLimits) !void {
        if (self.rows == 0 or self.rows > pages.page_entries or self.encoded_bytes == 0 or self.encoded_bytes > 16 * 1024 * 1024) return error.InvalidTableReadBudget;
    }
};
pub const SnapshotPage = struct {
    source: SnapshotHandle,
    interpretation: Declaration.Stored,
    accepted: d.Position,
    changed_lsn: u64,
    total_rows: u64,
    rows: [pages.page_entries]?OwnedRow = @splat(null),
    count: u8 = 0,
    encoded_bytes: u32 = 0,
    next: ?SnapshotCursor = null,

    pub fn deinit(self: *SnapshotPage) void {
        for (&self.rows) |*slot| if (slot.*) |*value| value.deinit();
        self.* = undefined;
    }
};
pub const FilteredPage = struct {
    page: SnapshotPage,
    /// Successfully consumed identity-index entries, including filtered rows.
    examined: u8 = 0,
    /// One-based source positions within this page, for each returned row.
    offsets: [pages.page_entries]u8 = @splat(0),
    /// The next identity failed semantically. Earlier rows remain available so
    /// their aggregate errors can win. No continuation or completion is implied.
    failure: ?struct { identity: f.TableRow.Identity, column: u8, instruction: u8, outcome: f.ColumnPredicate.Outcome } = null,
    pub fn deinit(self: *FilteredPage) void {
        self.page.deinit();
        self.* = undefined;
    }
};
/// One bounded observation of the current root. There is no continuation or
/// retention owner: `more` requires a separately acquired durable snapshot if
/// the caller needs complete traversal. Returned cells own their memory.
pub const CurrentPage = struct {
    interpretation: Declaration.Stored,
    accepted: d.Position,
    changed_lsn: u64,
    total_rows: u64,
    rows: [pages.page_entries]?OwnedRow = @splat(null),
    count: u8 = 0,
    encoded_bytes: u32 = 0,
    more: bool = false,
    pub fn deinit(self: *CurrentPage) void {
        for (&self.rows) |*slot| if (slot.*) |*value| value.deinit();
        self.* = undefined;
    }
};
pub const RowPage = struct {
    rows: [pages.page_entries]?OwnedRow = @splat(null),
    count: u8 = 0,
    encoded_bytes: u32 = 0,
    next: ?[f.TableRow.Identity.encoded_bytes]u8 = null,
    pub fn deinit(self: *RowPage) void {
        for (&self.rows) |*slot| if (slot.*) |*value| value.deinit();
        self.* = undefined;
    }
};
pub const OwnedRow = union(enum) {
    wal: f.TableRow.Owned,
    segment: f.TSeg.OwnedRow,
    page: struct {
        owner: *PageRows,
        value: f.TableRow.Row,
        fn deinit(self: *@This()) void {
            self.owner.release();
            self.* = undefined;
        }
    },
    pub fn row(self: *const OwnedRow) f.TableRow.Row {
        return switch (self.*) {
            .wal => |*value| value.row(),
            .segment => |*value| value.row(),
            .page => |value| value.value,
        };
    }
    pub fn deinit(self: *OwnedRow) void {
        switch (self.*) {
            inline else => |*value| value.deinit(),
        }
    }
};

/// Rows detached from a read page may outlive that page independently. They
/// share only immutable output storage, never the reader's reusable scratch.
const PageRows = struct {
    arena: std.heap.ArenaAllocator,
    references: std.atomic.Value(usize) = .init(1),

    fn init(allocator: std.mem.Allocator) !*PageRows {
        var arena = std.heap.ArenaAllocator.init(allocator);
        errdefer arena.deinit();
        const self = try arena.allocator().create(PageRows);
        self.* = .{ .arena = arena };
        return self;
    }
    fn release(self: *PageRows) void {
        if (self.references.fetchSub(1, .acq_rel) != 1) return;
        // The owner itself is in the arena's first block. Copy its state before
        // freeing that block, and never access self after releasing the arena.
        var arena = self.arena;
        arena.deinit();
    }
};

const ReadPage = struct {
    scratch: std.heap.ArenaAllocator,
    output: ?*PageRows = null,

    fn init(allocator: std.mem.Allocator) ReadPage {
        return .{ .scratch = .init(allocator) };
    }
    fn deinit(self: *ReadPage) void {
        self.scratch.deinit();
        if (self.output) |output| output.release();
    }
    fn reset(self: *ReadPage) std.mem.Allocator {
        _ = self.scratch.reset(.retain_capacity);
        return self.scratch.allocator();
    }
    /// Called only after validation and byte-budget admission. Rejected or
    /// filtered candidates never accumulate in retained output storage.
    fn keep(self: *ReadPage, row: f.TableRow.Row) !OwnedRow {
        if (self.output == null) self.output = try PageRows.init(self.scratch.child_allocator);
        const output = self.output.?;
        const a = output.arena.allocator();
        const cells = try a.alloc(f.Types.Values.Cell, row.cells.len);
        for (row.cells, cells) |cell, *copy| copy.* = try f.Types.Values.cloneValidated(a, cell);
        const previous = output.references.fetchAdd(1, .monotonic);
        std.debug.assert(previous != 0 and previous <= pages.page_entries);
        return .{ .page = .{ .owner = output, .value = .{ .identity = row.identity, .cells = cells } } };
    }
};

/// Last successful recovery work; diagnostic counts confer no authority.
pub const RecoveryWork = struct { checkpoint_lsn: u64 = 0, reused_lsn: u64 = 0, replayed_frames: u64 = 0 };
/// Disposable same-owner history prefix. Never persist, accept from a caller,
/// or reuse across physical storage owners. It contains no permissions or pin.
pub const RecoveryState = struct { root: Root, chain: [32]u8 };

const CachedSnapshot = struct {
    handle: SnapshotHandle,
    retention: Retention,
    root: Root,
    copied_from: ?SnapshotHandle = null,
};

allocator: std.mem.Allocator,
log: Log.Log,
objects: Objects.ObjectStore,
index: TreeStore,
declaration: Declaration.Owned,
root: Root,
chain: [32]u8 = @splat(0),
options: Options,
segment_cache: ?CachedSegment = null,
snapshot_cache: ?CachedSnapshot = null,
segment_reads: u64 = 0,
segment_range_reads: u64 = 0,
segment_bytes_read: u64 = 0,
row_groups_decoded: u64 = 0,
/// Candidate metadata entries returned, including the final page lookahead.
/// Excludes row decoding and the separate acceptance/recovery validation.
compaction_metadata_rows: u64 = 0,
row_groups_filtered: u64 = 0,
/// Last mutation/rewrite/flush workspace peak, including arena backing slack.
build_resident_peak: usize = 0,
recovery_required: bool = true,
recovery_archive: ?Archive.Coverage = null,
recovery_work: RecoveryWork = .{},
/// Failure injection at the durable append/reply boundary.
lose_reply: bool = false,
/// Private evaluation reuses the Table mutation engine but never appends to
/// the accepted Table log. Only TableWorkspace constructs this mode.
workspace: bool = false,
/// The catalog validates this exact view and its original pin before opening
/// each private read. Public/recovered Table owners never set this field.
workspace_read: ?p.Transaction.ReadView = null,

pub fn init(allocator: std.mem.Allocator, partition: u64, definition: Declaration.Definition, log: Log.Log, objects: Objects.ObjectStore, options: Options) !Self {
    try definition.validate();
    if (definition.kind != options.kind) return error.DataKindMismatch;
    if (partition == 0 or options.index_work_bytes == 0 or options.build_resident_bytes == 0 or options.statement_scan_rows == 0 or options.statement_scan_bytes == 0 or
        options.segment_rows_per_group == 0 or options.segment_rows_per_group > max_changes or options.segment_decode_bytes == 0 or options.segment_predicate_bytes == 0) return error.InvalidTableIdentity;
    var owned = try Declaration.prepare(allocator, definition);
    errdefer owned.deinit();
    var index = try TreeStore.init(allocator, objects, options.resident_pages);
    errdefer index.deinit();
    return .{ .allocator = allocator, .log = log, .objects = objects, .index = index, .declaration = owned, .options = options, .root = emptyRoot(try owned.stored(), partition) };
}

fn emptyRoot(stored: Declaration.Stored, partition: u64) Root {
    return .{ .kind = stored.kind, .interpretation = stored.interpretation, .declaration = stored.content, .schema_fingerprint = stored.schema_fingerprint, .retired = stored.retired, .next_segment = 1, .partition = partition, .operations = null, .pending = null, .identities = null, .ordered_rows = null, .physical_schemas = null, .column_origins = null, .definitions = null, .client_head = null, .client_routes = null, .archive = .empty, .recovery = null, .history_floor = 0, .history_pins = null, .maintenance = .empty, .transaction = null };
}

fn requireTransition(before: Root, record: r.Record, operation: ?Operation) !void {
    const after = record.root;
    if (before.kind != after.kind) return error.DataKindMismatch;
    if (record.client) |client| {
        if (before.kind != .table or !std.meta.eql(client.previous, before.client_head)) return error.InvalidTableClientOriginal;
        const link: r.ClientLink = .{
            .operation_id = client.original.operation_id,
            .evidence = try StoredEvidence.decodeReference(try StoredEvidence.expectedReference(try StoredEvidence.Record.fromAcceptance(record))),
        };
        if (!std.meta.eql(after.client_head, @as(?r.ClientLink, link))) return error.InvalidTableClientOriginal;
        const directory = after.client_routes orelse return error.InvalidTableClientOriginal;
        if (directory.last_id != link.operation_id or (before.client_routes != null and directory.count <= before.client_routes.?.count)) return error.InvalidTableClientOriginal;
    } else if (!std.meta.eql(after.client_head, before.client_head) or !std.meta.eql(after.client_routes, before.client_routes)) return error.InvalidTableClientOriginal;
    if (!std.meta.eql(after.maintenance, try @import("TableMaintenanceState.zig").transition(before, after, record.action))) return error.InvalidTableMaintenance;
    const defines = (record.action == .declaration and !after.retired) or
        (record.action == .mutation and record.action.mutation.binding.action == .create);
    if (!defines and !std.meta.eql(before.definitions, after.definitions)) return error.InvalidTableHistory;
    if ((record.action != .declaration or record.action.declaration.binding.action != .alter) and
        !std.meta.eql(before.column_origins, after.column_origins)) return error.InvalidTableHistory;
    if (record.action != .mutation and record.action != .checkpoint and record.action != .compaction and
        (record.action != .declaration or record.action.declaration.binding.action != .alter) and
        !std.meta.eql(before.physical_schemas, after.physical_schemas)) return error.InvalidTableHistory;
    if (record.action == .history_floor) {
        if (after.history_floor <= before.history_floor or after.history_floor > before.next_lsn or
            after.history_floor > before.archive.through or before.recovery == null or
            after.history_floor > before.recovery.?.next_lsn or !std.meta.eql(before.pins, after.pins)) return error.InvalidTableHistory;
    } else if (after.history_floor != before.history_floor) return error.InvalidTableHistory;
    if (record.action != .pin and record.action != .release and !std.meta.eql(before.history_pins, after.history_pins)) return error.InvalidTableHistory;
    if (record.action == .archive) {
        if (after.archive.through <= before.archive.through or after.archive.through > before.next_lsn or
            after.archive.through - before.archive.through > Archive.max_frames or
            std.meta.eql(before.archive.directory, after.archive.directory) or !std.meta.eql(before.pins, after.pins)) return error.InvalidTableHistory;
    } else if (!std.meta.eql(before.archive, after.archive)) return error.InvalidTableHistory;
    if (record.action == .recovery) {
        const reference = after.recovery orelse return error.InvalidTableHistory;
        if (reference.next_lsn != before.next_lsn or !std.meta.eql(before.pins, after.pins)) return error.InvalidTableHistory;
        if (before.recovery) |previous| if (reference.next_lsn <= previous.next_lsn) return error.InvalidTableHistory;
    } else if (!std.meta.eql(before.recovery, after.recovery)) return error.InvalidTableHistory;
    switch (record.action) {
        inline .mutation, .declaration => |value| {
            const binding = value.binding;
            if (!std.meta.eql(before.pins, after.pins)) return error.InvalidTableHistory;
            if (!std.meta.eql(before.operations, after.operations)) return error.InvalidTableHistory;
            if (record.action == .declaration and before.pending != null) return error.InvalidTableHistory;
            if (operation) |admitted| {
                if (record.action != .mutation or admitted.phase != .admitted) return error.InvalidTableHistory;
                try requireAdmissionBasis(before, admitted);
            } else if (!std.meta.eql(before.pending, after.pending)) return error.InvalidTableHistory;
            if (record.action == .mutation and after.changed_lsn != (if (value.outcome.affected != 0 or binding.action == .create or binding.action == .truncate) after.next_lsn else before.changed_lsn)) return error.InvalidTableHistory;
            if (record.action == .mutation and binding.action != .truncate and value.outcome.affected == 0 and
                (!std.meta.eql(before.identities, after.identities) or !std.meta.eql(before.ordered_rows, after.ordered_rows) or !std.meta.eql(before.rows, after.rows) or !std.meta.eql(before.scan_rows, after.scan_rows) or
                    !std.meta.eql(before.physical_schemas, after.physical_schemas) or before.live_rows != after.live_rows or before.next_segment != after.next_segment)) return error.InvalidTableHistory;
            if (before.next_lsn == 0) {
                if (record.action != .mutation or binding.action != .create or after.interpretation.revision != 1 or after.retired) return error.InvalidTableHistory;
            } else {
                if (before.retired or !std.meta.eql(binding.expected_definition, @as(?d.Definition, before.interpretation))) return error.InvalidTableHistory;
                if (record.action == .mutation) {
                    if (binding.action == .truncate) {
                        const basis = binding.expected_data orelse return error.InvalidTableHistory;
                        if (before.kind != .table or !basis.unchangedAt(.{ .partition = before.partition, .next_lsn = before.next_lsn }, before.changed_lsn) or
                            after.changed_lsn != after.next_lsn or after.live_rows != 0 or value.outcome.matched != before.live_rows or value.outcome.affected != before.live_rows or
                            after.rows != null or after.scan_rows != null or after.identities != null or after.ordered_rows != null or after.physical_schemas != null or
                            before.next_segment != after.next_segment or !std.meta.eql(before.pins, after.pins)) return error.InvalidTableHistory;
                    } else if (binding.action != .insert and binding.action != .update and binding.action != .delete) return error.InvalidTableHistory;
                    if (!std.meta.eql(before.declared(), after.declared())) return error.InvalidTableHistory;
                } else {
                    if (binding.action != .alter and binding.action != .rename and binding.action != .drop) return error.InvalidTableHistory;
                    if (after.interpretation.revision != try std.math.add(u64, before.interpretation.revision, 1) or after.retired != (binding.action == .drop) or after.live_rows != before.live_rows) return error.InvalidTableHistory;
                    if (binding.action != .alter and (!std.mem.eql(u8, &before.schema_fingerprint, &after.schema_fingerprint) or
                        !std.meta.eql(before.identities, after.identities) or !std.meta.eql(before.ordered_rows, after.ordered_rows) or !std.meta.eql(before.rows, after.rows) or !std.meta.eql(before.scan_rows, after.scan_rows) or before.next_segment != after.next_segment)) return error.InvalidTableHistory;
                }
            }
            if (operation == null) if (binding.expected_data) |expected| {
                if (!expected.unchangedAt(.{ .partition = before.partition, .next_lsn = before.next_lsn }, before.changed_lsn)) return error.InvalidTableHistory;
            };
        },
        else => {
            if (before.next_lsn == 0 or !std.meta.eql(before.declared(), after.declared()) or before.changed_lsn != after.changed_lsn or
                before.live_rows != after.live_rows or !std.meta.eql(before.receipts, after.receipts)) return error.InvalidTableHistory;
            if (!std.meta.eql(before.ordered_rows, after.ordered_rows)) return error.InvalidTableHistory;
            if (record.action != .checkpoint and record.action != .compaction and (!std.meta.eql(before.identities, after.identities) or !std.meta.eql(before.rows, after.rows) or !std.meta.eql(before.scan_rows, after.scan_rows) or before.next_segment != after.next_segment)) return error.InvalidTableHistory;
            if ((record.action == .checkpoint or record.action == .compaction or record.action == .maintenance) and (!std.meta.eql(before.pins, after.pins) or !std.meta.eql(before.identities, after.identities))) return error.InvalidTableHistory;
            if (record.action == .operation) {
                if (!std.meta.eql(before.pins, after.pins)) return error.InvalidTableHistory;
            } else if (!std.meta.eql(before.operations, after.operations) or !std.meta.eql(before.pending, after.pending)) return error.InvalidTableHistory;
            if (before.retired and record.action != .pin_copy and record.action != .release and record.action != .archive and record.action != .recovery and record.action != .history_floor and record.action != .maintenance) return error.InvalidTableHistory;
        },
    }
}

pub fn deinit(self: *Self) void {
    if (self.segment_cache) |*cached| cached.deinit(self.allocator);
    self.index.deinit();
    self.declaration.deinit();
    self.* = undefined;
}

fn tree(self: *Self) pages.Tree(TreeStore) {
    return .{ .store = &self.index };
}

/// Replay uses one bounded frame at a time, retaining only the latest roots.
/// The latest accepted WAL record locates an optional recovery baseline and the
/// archive. Replay verifies its publishing transition and the complete later
/// chain. Without a checkpoint the chain starts at creation.
pub fn recover(self: *Self) !void {
    try self.recoverSince(null);
}

pub fn recoveryState(self: *Self) !RecoveryState {
    if (self.workspace) return error.PrivateTableWorkspace;
    try self.ready();
    return .{ .root = self.root, .chain = self.chain };
}

/// A live serialized owner retains its verified immutable pages and declaration.
/// Other owners and physical maintenance can advance the log; validate that
/// successor from our checked prefix before using the resident state. Replacement
/// still starts with recovery, and uncertain publication poisons this owner.
pub fn refresh(self: *Self) !void {
    return self.refreshSince(null);
}

pub fn refreshSince(self: *Self, prior: ?RecoveryState) !void {
    if (self.workspace) return error.PrivateTableWorkspace;
    try self.ready();
    const current = try self.recoveryState();
    const basis = if (prior) |known| (if (known.root.partition == current.root.partition and
        std.meta.eql(known.root.interpretation.object, current.root.interpretation.object) and
        known.root.next_lsn > current.root.next_lsn) known else current) else current;
    if (try self.log.tail(self.root.partition) != self.root.next_lsn)
        try self.recoverSinceOptions(basis, true);
}

/// Revalidate a previously checked boundary, then replay only its successors.
/// A newer accepted checkpoint supersedes an older hint. New storage owners
/// always use recover(); neither this hint nor recovery authorizes disclosure.
pub fn recoverSince(self: *Self, prior: ?RecoveryState) !void {
    return self.recoverSinceOptions(prior, false);
}

fn recoverSinceOptions(self: *Self, prior: ?RecoveryState, retain_cache: bool) !void {
    if (self.workspace) return error.PrivateTableWorkspace;
    const had_prior_root = self.root.next_lsn != 0;
    const prior_declared = self.root.declared();
    self.recovery_required = true;
    if (!retain_cache) {
        self.index.clearCache();
        if (self.segment_cache) |*cached| cached.deinit(self.allocator);
        self.segment_cache = null;
        self.snapshot_cache = null;
    }
    errdefer {
        self.index.clearCache();
        if (self.segment_cache) |*cached| cached.deinit(self.allocator);
        self.segment_cache = null;
        self.snapshot_cache = null;
    }
    const end = try self.log.tail(self.root.partition);
    if (end < self.root.next_lsn) return error.TableHistoryMissing;
    var next = emptyRoot(try self.declaration.stored(), self.root.partition);
    var chain: [32]u8 = @splat(0);
    var work: RecoveryWork = .{};
    var selected: ?Recovery.Reference = null;
    self.recovery_archive = .empty;
    defer self.recovery_archive = null;
    if (end != 0) {
        var latest = try self.log.read(self.allocator, next.partition, end - 1, 1);
        defer latest.deinit();
        if (latest.frames.len != 1 or latest.frames[0].header.partition_id != next.partition or
            latest.frames[0].header.lsn != end - 1) return error.TableHistoryMissing;
        const record = (try decodeFrame(self.allocator, latest.frames[0], next.partition, end - 1)).record;
        if (record.root.kind != self.options.kind) return error.DataKindMismatch;
        if (!std.meta.eql(record.root.interpretation.object, next.interpretation.object) or
            record.root.partition != next.partition) return error.InvalidTableHistory;
        self.recovery_archive = record.root.archive;
        selected = record.root.recovery;
    }
    if (selected) |reference| {
        const basis = try Recovery.load(self.allocator, self.objects, reference, end, next.partition, next.interpretation.object);
        if (basis.root.kind != self.options.kind) return error.DataKindMismatch;
        next = basis.root;
        chain = basis.chain;
        work.checkpoint_lsn = next.next_lsn;
    }
    var checkpoint_boundary = selected != null;
    if (prior) |known| {
        try known.root.validate();
        if (known.root.kind != self.options.kind) return error.DataKindMismatch;
        if (known.root.partition != next.partition or
            !std.meta.eql(known.root.interpretation.object, next.interpretation.object)) return error.InvalidTableHistory;
        if (known.root.next_lsn > end) return error.TableHistoryMissing;
        // A superseding checkpoint may release the older hint's anchor. Use
        // the checkpoint's normal publishing-transition proof in that case.
        if (known.root.next_lsn > next.next_lsn or (selected == null and known.root.next_lsn == 0)) {
            if (known.root.next_lsn == 0) {
                if (!std.meta.eql(known.root, next) or !std.mem.eql(u8, &known.chain, &chain)) return error.InvalidTableHistory;
            } else {
                var anchor = try self.readHistoryFrame(known.root.next_lsn - 1);
                defer anchor.deinit();
                if (anchor.frames.len != 1) return error.TableHistoryMissing;
                const frame = anchor.frames[0];
                const record = (try decodeFrame(self.allocator, frame, next.partition, known.root.next_lsn - 1)).record;
                if (!std.meta.eql(record.root, known.root) or !std.mem.eql(u8, &r.hash(frame.payload), &known.chain) or
                    !std.meta.eql(known.root.recovery, selected)) return error.InvalidTableHistory;
            }
            next = known.root;
            chain = known.chain;
            work.reused_lsn = next.next_lsn;
            checkpoint_boundary = false;
        }
    }
    while (next.next_lsn < end) {
        var batch = try self.readHistoryFrame(next.next_lsn);
        defer batch.deinit();
        if (batch.frames.len != 1) return error.TableHistoryMissing;
        const frame = batch.frames[0];
        const decoded = try decodeFrame(self.allocator, frame, next.partition, next.next_lsn);
        const record = decoded.record;
        if (!std.mem.eql(u8, &record.previous, &chain) or
            !std.meta.eql(record.root.interpretation.object, next.interpretation.object) or record.root.partition != next.partition or
            record.root.changed_lsn < next.changed_lsn or record.root.next_segment < next.next_segment) return error.InvalidTableHistory;
        // The baseline is authorized only by this first replayed transition.
        // A staged object or a copied reference in an unrelated record is not a
        // checkpoint. Every later record must retain the selected reference.
        if (selected != null and (!std.meta.eql(record.root.recovery, selected) or
            (checkpoint_boundary and work.replayed_frames == 0 and record.action != .recovery))) return error.InvalidTableHistory;
        try requireTransition(next, record, try self.operationTransition(next, record));
        try self.requireTransactionTransition(next, record);
        try self.requireMaintenanceProgress(next, record);
        try self.requireReceiptTransition(next, record);
        try self.requireHistoryRetentionTransition(next, record);
        chain = r.hash(frame.payload);
        next = record.root;
        work.replayed_frames += 1;
    }
    // Verify all top-level roots before exposing the recovered state. Descendant
    // pages and row objects remain checked on access, never substituted by empty.
    for ([_]?pages.Reference{ next.rows, next.scan_rows, next.identities, next.ordered_rows, next.physical_schemas, next.column_origins, next.definitions, next.receipts, next.pins, next.history_pins, next.operations, next.pending, next.archive.directory }) |reference| if (reference) |ref| {
        _ = try self.index.load(ref);
    };
    if (end != 0 and (!retain_cache or !had_prior_root or !std.meta.eql(next.declared(), prior_declared))) {
        const declaration = try Declaration.load(self.allocator, self.objects, next.declared());
        self.declaration.deinit();
        self.declaration = declaration;
    }
    self.root = next;
    self.chain = chain;
    self.recovery_work = work;
    self.recovery_required = false;
    if (!self.options.transaction_control and self.root.transaction != null) return error.TransactionPrepared;
}

fn readHistoryFrame(self: *Self, lsn: u64) !Log.Log.OwnedBatch {
    const coverage = self.recovery_archive orelse self.root.archive;
    if (lsn < coverage.through) return Archive.read(self.allocator, &self.index, coverage, self.root.partition, lsn);
    return self.log.read(self.allocator, self.root.partition, lsn, 1);
}

/// Physical adapters use only coverage published by this partition's accepted
/// record. This does not permit logical expiry or collection of archive objects.
pub fn archivedThrough(allocator: std.mem.Allocator, frame: Log.Frame) !u64 {
    return (try decodeFrame(allocator, frame, frame.header.partition_id, frame.header.lsn)).record.root.archive.through;
}

const decodeFrame = r.decodeFrame;

fn ready(self: *Self) !void {
    if (self.recovery_required) return error.TableRecoveryRequired;
    if (self.root.transaction != null) return error.TransactionPrepared;
}

fn scope(self: *Self, operation: d.Operation) !void {
    try operation.validate();
    if (!std.meta.eql(operation.scope, self.root.interpretation.object.scope)) return error.DataIdentityConflict;
}

fn observed(self: *Self, binding: d.Binding) !?StoredEvidence.Accepted {
    try binding.validate();
    try self.scope(binding.identity);
    const value = try self.tree().get(self.root.receipts, try r.operationKey(binding.identity)) orelse return null;
    const record = try StoredEvidence.load(self.allocator, self.objects, value);
    if (record.evidence != .receipt or record.position.partition != self.root.partition or
        record.position.next_lsn > self.root.next_lsn) return error.InvalidTableReceipt;
    const accepted = record.evidence.receipt;
    try accepted.receipt.binding.requireSame(binding);
    return accepted;
}

/// Private routing evidence from the same retained directories used for
/// terminal recovery after WAL archival. The caller must hold current rights.
pub fn originalEvidence(self: *Self, binding: d.Binding, guard: Guard) !?StoredEvidence.Record {
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    try self.ready();
    try binding.validate();
    if (!std.meta.eql(binding.target, self.root.interpretation.object)) return error.DataIdentityConflict;
    const key = try r.operationKey(binding.identity);
    const primary = try self.tree().get(self.root.receipts, key);
    const value = primary orelse (try self.tree().get(self.root.operations, key) orelse return null);
    const record = try StoredEvidence.load(self.allocator, self.objects, value);
    try record.binding().requireSame(binding);
    if ((primary != null) != (record.evidence == .receipt) or record.position.partition != self.root.partition or
        record.position.next_lsn > self.root.next_lsn) return error.InvalidTableEvidence;
    return record;
}

/// Replay one link from a directory-selected accepted Table root. Prepared
/// transactions cannot alter an earlier terminal record. Startup can therefore
/// rebuild routing before recovering those transactions.
pub fn readClientLink(self: *Self, link: r.ClientLink) !StoredEvidence.Record {
    if (self.recovery_required or self.workspace) return error.TableRecoveryRequired;
    try link.validate();
    const pointer = try StoredEvidence.reference(link.evidence);
    const record = try StoredEvidence.load(self.allocator, self.objects, pointer);
    const decision = record.client orelse return error.InvalidTableClientOriginal;
    if (decision.original.operation_id != link.operation_id or record.position.partition != self.root.partition or
        record.position.next_lsn > self.root.next_lsn or !std.meta.eql(record.binding().target, self.root.interpretation.object))
        return error.InvalidTableClientOriginal;
    const directory = if (record.evidence == .operation) self.root.operations else self.root.receipts;
    const accepted = try self.tree().get(directory, try r.operationKey(record.binding().identity)) orelse return error.InvalidTableClientOriginal;
    if (!std.meta.eql(pointer, accepted)) return error.InvalidTableClientOriginal;
    return record;
}

fn requireReceiptTransition(self: *Self, before: Root, record: r.Record) !void {
    switch (record.action) {
        .mutation, .declaration => {},
        else => return,
    }
    const receipt = try record.receipt();
    if ((record.action == .declaration and !record.root.retired) or receipt.binding.action == .create) {
        const revision = record.root.interpretation.revision;
        if (try Interpretations.accepted(&self.index, before.definitions, revision) != null) return error.InvalidTableInterpretation;
        const entry = try Interpretations.accepted(&self.index, record.root.definitions, revision) orelse return error.MissingTableInterpretation;
        if (!std.meta.eql(entry, Interpretations.Accepted{ .declaration = record.root.declared(), .next_lsn = record.root.next_lsn, .origins = record.root.column_origins })) return error.InvalidTableInterpretation;
    }
    const key = try r.operationKey(receipt.binding.identity);
    if (try self.tree().get(before.receipts, key) != null) return error.InvalidTableReceipt;
    const pointer = try self.tree().get(record.root.receipts, key) orelse return error.InvalidTableReceipt;
    if (!std.meta.eql(pointer, try StoredEvidence.expectedReference(try StoredEvidence.Record.fromAcceptance(record)))) return error.InvalidTableReceipt;
}

fn stageClientRoutes(self: *Self, root: *Root, client: r.ClientAdmission, value: pages.Value) !void {
    if (self.root.client_head) |head| {
        if (client.prior == null or client.prior.?.last_id < head.operation_id) return error.InvalidTableClientOriginal;
    }
    root.client_routes = try @import("TableClientRoutes.zig").append(self.tree(), client.prior, client.keys, client.original.operation_id, client.original.budget, value);
    root.client_head = .{ .operation_id = client.original.operation_id, .evidence = try StoredEvidence.decodeReference(value) };
}

fn stageReceipt(self: *Self, record: *r.Record, admission: ?r.ClientAdmission) !void {
    const receipt = try record.receipt();
    if ((record.action == .declaration and !record.root.retired) or receipt.binding.action == .create) {
        const entry: Interpretations.Accepted = .{ .declaration = record.root.declared(), .next_lsn = record.root.next_lsn, .origins = record.root.column_origins };
        record.root.definitions = try self.tree().put(record.root.definitions, try Interpretations.key(entry.declaration.interpretation.revision), try entry.encode());
    }
    const value = try StoredEvidence.stageInTree(&self.index, try StoredEvidence.Record.fromAcceptance(record.*));
    record.root.receipts = try self.tree().put(record.root.receipts, try r.operationKey(receipt.binding.identity), value);
    if (admission) |client| try self.stageClientRoutes(&record.root, client, value);
}

/// Inspect a fixed, exclusive WAL interval after validated recovery. At most
/// `frames` physical records are visited, one bounded frame resident at a time.
/// Empty pages can advance over physical maintenance without inventing a data
/// change. This acquires no snapshot: callers must separately establish durable
/// retention before relying on a root for continued computation or collection.
pub fn history(self: *Self, from: d.Position, through: d.Position, frames: u8, guard: Guard) !HistoryPage {
    try self.ready();
    try from.validate();
    try through.validate();
    if (frames == 0 or frames > pages.page_entries) return error.InvalidTableReadBudget;
    if (from.partition != self.root.partition or through.partition != self.root.partition or
        from.next_lsn > through.next_lsn or through.next_lsn > self.root.next_lsn) return error.InvalidTableBasis;
    {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
    }
    if (from.next_lsn < self.root.history_floor) return error.TableHistoryExpired;
    var result: HistoryPage = .{ .object = self.root.interpretation.object, .through = through, .next = from };
    var previous: ?[32]u8 = null;
    while (result.next.next_lsn < through.next_lsn and result.scanned < frames) {
        var batch = try self.readHistoryFrame(result.next.next_lsn);
        defer batch.deinit();
        if (batch.frames.len != 1) return error.TableHistoryMissing;
        const frame = batch.frames[0];
        if (frame.header.partition_id != from.partition or frame.header.lsn != result.next.next_lsn or
            (frame.header.kind != .row_delta and frame.header.kind != .manifest_checkpoint)) return error.InvalidTableHistory;
        const decoded = try r.decode(self.allocator, frame.payload, frame.header.lsn);
        const record = decoded.record;
        if (!std.meta.eql(record.root.interpretation.object, result.object) or record.root.partition != from.partition or
            (record.action == .mutation) != (frame.header.kind == .row_delta) or
            (record.action != .mutation and decoded.rows.len != 0)) return error.InvalidTableHistory;
        if (previous) |digest| if (!std.mem.eql(u8, &record.previous, &digest)) return error.InvalidTableHistory;
        const commitment = r.hash(frame.payload);
        switch (record.action) {
            .mutation, .declaration => {
                result.entries[result.count] = .{ .root = record.root, .receipt = try record.receipt(), .commitment = commitment };
                result.count += 1;
            },
            .operation, .transaction_prepare, .transaction_abort, .checkpoint, .compaction, .maintenance, .archive, .recovery, .history_floor, .pin, .pin_copy, .release => {},
        }
        previous = commitment;
        result.scanned += 1;
        result.next.next_lsn = record.root.next_lsn;
    }
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    return result;
}

/// Traverse accepted logical transactions under a durable history lease. The
/// fixed upper bound is supplied by the caller; empty pages can advance past
/// physical records. No-op acceptances remain visible as individual entries.
pub fn retainedHistory(self: *Self, lease: SnapshotHandle, from: d.Position, through: d.Position, frames: u8, guard: Guard) !HistoryPage {
    var original = try self.inspectHistoryLease(self.allocator, lease, guard);
    defer original.deinit();
    if (from.partition != original.root.partition or from.next_lsn < original.root.next_lsn) return error.InvalidTableBasis;
    return self.history(from, through, frames, guard);
}

fn inspectHistoryLease(self: *Self, allocator: std.mem.Allocator, lease: SnapshotHandle, guard: Guard) !SnapshotDefinition {
    var original = try self.inspectSnapshot(allocator, lease, guard);
    errdefer original.deinit();
    if (original.retention != .history) return error.TableHistoryRetentionRequired;
    return original;
}

/// Initial inspection always resolves the lease's original point. It never
/// substitutes the latest Table frontier when work is admitted or resumed.
pub fn historyStart(self: *Self, allocator: std.mem.Allocator, lease: SnapshotHandle, guard: Guard) !HistoryDefinition {
    return self.openHistoryPoint(allocator, lease, null, guard);
}

/// Reopen exactly the saved historical root and interpretation, under current
/// authority and the original still-live history lease.
pub fn historyAt(self: *Self, allocator: std.mem.Allocator, point: HistoryPoint, guard: Guard) !HistoryDefinition {
    _ = try point.cursorSource();
    return self.openHistoryPoint(allocator, point.lease, point, guard);
}

fn openHistoryPoint(self: *Self, allocator: std.mem.Allocator, lease: SnapshotHandle, requested: ?HistoryPoint, guard: Guard) !HistoryDefinition {
    var original = try self.inspectHistoryLease(allocator, lease, guard);
    defer original.deinit();
    const position: d.Position = if (requested) |point| point.position else .{ .partition = original.root.partition, .next_lsn = original.root.next_lsn };
    if (position.partition != original.root.partition or position.next_lsn < original.root.next_lsn or position.next_lsn > self.root.next_lsn or position.next_lsn == 0) return error.InvalidTableBasis;
    var frame = try self.readHistoryFrame(position.next_lsn - 1);
    defer frame.deinit();
    if (frame.frames.len != 1) return error.TableHistoryMissing;
    const value = frame.frames[0];
    if (value.header.partition_id != position.partition or value.header.lsn != position.next_lsn - 1 or
        (value.header.kind != .row_delta and value.header.kind != .manifest_checkpoint)) return error.InvalidTableHistory;
    const digest = r.hash(value.payload);
    if (requested) |point| if (!std.mem.eql(u8, &digest, &point.commitment)) return error.TableHistoryConflict;
    const decoded = try r.decode(self.allocator, value.payload, value.header.lsn);
    const record = decoded.record;
    if ((record.action == .mutation) != (value.header.kind == .row_delta) or (record.action != .mutation and decoded.rows.len != 0)) return error.InvalidTableHistory;
    try self.requireBasis(record.root);
    var declaration = try Declaration.load(allocator, self.objects, record.root.declared());
    errdefer declaration.deinit();
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    return .{ .point = .{ .lease = lease, .position = position, .commitment = digest }, .root = record.root, .declaration = declaration };
}

fn operationAt(self: *Self, basis: Root, binding: d.Binding) !?Operation {
    try binding.validate();
    if (!std.meta.eql(binding.target, basis.interpretation.object)) return error.DataIdentityConflict;
    return self.operationForKey(basis, try r.operationKey(binding.identity), binding);
}

fn operationForKey(self: *Self, basis: Root, key: pages.Key, binding: ?d.Binding) !?Operation {
    const value = try self.tree().get(basis.operations, key) orelse return null;
    const record = try StoredEvidence.load(self.allocator, self.objects, value);
    if (record.evidence != .operation or record.position.partition != basis.partition or record.position.next_lsn > basis.next_lsn or
        !std.meta.eql(record.binding().target, basis.interpretation.object)) return error.InvalidTableOperation;
    const operation = record.evidence.operation;
    if (!std.meta.eql(key, try r.operationKey(operation.binding.identity))) return error.InvalidTableOperation;
    if (binding) |exact| try operation.binding.requireSame(exact);
    return operation;
}

fn requireAdmissionBasis(basis: Root, operation: Operation) !void {
    if (!std.meta.eql(operation.binding.expected_definition, @as(?d.Definition, basis.interpretation))) return error.TableDefinitionChanged;
    if (operation.binding.expected_data) |expected| {
        if (!expected.unchangedAt(operation.basis.position, operation.basis.changed_lsn) or
            operation.basis.position.partition != basis.partition or basis.changed_lsn != operation.basis.changed_lsn) return error.TableDataChanged;
    }
}

fn operationTransition(self: *Self, before: Root, record: r.Record) !?Operation {
    const binding = switch (record.action) {
        inline .mutation, .declaration, .operation => |value| value.binding,
        else => return null,
    };
    const previous = try self.operationAt(before, binding);
    const key = try r.operationKey(binding.identity);
    const after_pending = try self.tree().get(record.root.pending, key);
    if (record.action == .operation) {
        const next = record.action.operation;
        if (try self.tree().get(before.receipts, key) != null) return error.InvalidTableOperation;
        if (previous) |known| {
            if (known.phase != .admitted or next.phase == .admitted or !std.meta.eql(known.intent, next.intent) or !std.meta.eql(known.basis, next.basis)) return error.InvalidTableOperation;
            if (try self.tree().get(before.pending, key) == null) return error.InvalidTableOperation;
        } else {
            if (next.phase == .cancelled or next.basis.position.partition != before.partition or next.basis.position.next_lsn != before.next_lsn or
                next.basis.changed_lsn != before.changed_lsn or !std.meta.eql(next.basis.interpretation, before.interpretation)) return error.InvalidTableOperation;
            if (next.phase == .admitted) try requireAdmissionBasis(before, next);
        }
        const pointer = try self.tree().get(record.root.operations, key) orelse return error.InvalidTableOperation;
        if (!std.meta.eql(pointer, try StoredEvidence.expectedReference(try StoredEvidence.Record.fromAcceptance(record)))) return error.InvalidTableOperation;
        if (next.phase == .admitted) {
            const pending = after_pending orelse return error.InvalidTableOperation;
            if (!std.meta.eql(pointer, pending)) return error.InvalidTableOperation;
        } else if (after_pending != null) return error.InvalidTableOperation;
    } else if (previous != null) {
        if (record.action != .mutation or try self.tree().get(before.pending, key) == null or after_pending != null) return error.InvalidTableOperation;
    }
    return previous;
}

fn stateOf(operation: Operation) OperationState {
    return switch (operation.phase) {
        .admitted => .{ .admitted = operation },
        .rejected => .{ .rejected = operation },
        .cancelled => .{ .cancelled = operation },
    };
}

/// Inspection is read-only; a pending intent is never executed by observing it.
pub fn operationState(self: *Self, binding: d.Binding, guard: Guard) !OperationState {
    try self.ready();
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    if (try self.observed(binding)) |accepted| return .{ .committed = .{ .binding = binding, .resulting = accepted.resulting, .outcome = accepted.receipt.outcome, .transaction = accepted.receipt.transaction } };
    return stateOf(try self.operationAt(self.root, binding) orelse return .not_observed);
}

fn writeOperation(self: *Self, operation: Operation, client: ?r.ClientAdmission, guard: Guard) !OperationState {
    const ordinary_log = self.log;
    const ordinary_store = self.index.store;
    defer {
        self.log = ordinary_log;
        self.index.store = ordinary_store;
    }
    if (operation.phase != .admitted) if (self.options.control) |control| {
        self.log = control.log;
        self.index.store = control.objects;
    };
    var index_batch: TreeStore.Batch = .{};
    try self.index.beginBatch(self.options.index_work_bytes, &index_batch);
    defer self.index.end();
    var next = self.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    const key = try r.operationKey(operation.binding.identity);
    const value = try StoredEvidence.stageInTree(&self.index, .{ .client = if (client) |v| .{ .original = v.original, .previous = self.root.client_head } else null, .position = .{ .partition = next.partition, .next_lsn = next.next_lsn }, .evidence = .{ .operation = operation } });
    next.operations = try self.tree().put(next.operations, key, value);
    if (client) |admission| try self.stageClientRoutes(&next, admission, value);
    next.pending = if (operation.phase == .admitted) try self.tree().put(next.pending, key, value) else try self.tree().remove(next.pending, key);
    try self.publish(.{ .definition = p.Growth.current_definition, .client = if (client) |v| .{ .original = v.original, .previous = self.root.client_head } else null, .previous = self.chain, .root = next, .action = .{ .operation = operation } }, &.{}, guard);
    try self.reply();
    return stateOf(operation);
}

/// Freezes concrete work before acknowledging admission. The caller retains the
/// same binding through timeout, recovery, cancellation and terminal inspection.
pub fn admit(self: *Self, request: Dml.Request, guard: Guard) !OperationState {
    try self.ready();
    const state = try self.operationState(request.binding, guard);
    try request.validate();
    const content = try Dml.stage(self.allocator, self.objects, request);
    if (try self.operationAt(self.root, request.binding)) |known| {
        if (!std.meta.eql(known.intent, content)) return error.DataIdentityConflict;
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
        return state;
    }
    if (state == .committed) return error.DataIdentityConflict;
    var operation: Operation = .{
        .binding = request.binding,
        .intent = content,
        .basis = .{ .interpretation = self.root.interpretation, .position = .{ .partition = self.root.partition, .next_lsn = self.root.next_lsn }, .changed_lsn = self.root.changed_lsn },
        .phase = .admitted,
        .reason = .none,
    };
    self.expectations(request.binding) catch |err| switch (err) {
        error.TableDefinitionChanged => {
            operation.phase = .rejected;
            operation.reason = .definition_changed;
        },
        error.TableDataChanged => {
            operation.phase = .rejected;
            operation.reason = .data_changed;
        },
        else => return err,
    };
    return self.writeOperation(operation, null, guard);
}

fn expectedIntentContent(self: *Self, allocator: std.mem.Allocator, request: Dml.Request) !d.Content {
    if (self.root.next_lsn != 0 and std.meta.eql(request.interpretation, self.root.declared())) {
        return Dml.expectedContentWithSchema(allocator, self.declaration.schema.schema, request);
    }
    return Dml.expectedContent(allocator, self.objects, request);
}

/// Commit one complete frozen single-partition request with one data WAL
/// append. Original request acceptance/recovery may already belong to Catalog;
/// no intermediate Table admission record is required for this atomic path.
pub fn commit(self: *Self, request: Dml.Request, guard: Guard) !OperationState {
    return self.commitOriginal(request, null, guard);
}

/// One synchronized Table decision owns both the frozen token and its outcome.
/// The Catalog caller serializes account-wide ID selection before entering.
pub fn commitOriginal(self: *Self, request: Dml.Request, client: ?r.ClientAdmission, guard: Guard) !OperationState {
    try self.ready();
    try request.validate();
    const state = try self.operationState(request.binding, guard);
    if (client) |admission| {
        const original = admission.original;
        try original.validate(request.binding);
        if (self.workspace or self.root.kind != .table) return error.InvalidTableClientOriginal;
        if (state != .not_observed) {
            const record = (try self.originalEvidence(request.binding, guard)) orelse return error.DataIdentityConflict;
            if (record.client == null or !std.meta.eql(record.client.?.original, original)) return error.DataIdentityConflict;
        }
    }
    const content = try self.expectedIntentContent(self.allocator, request);
    if (try self.operationAt(self.root, request.binding)) |known| {
        if (!std.meta.eql(known.intent, content)) return error.DataIdentityConflict;
        return if (state == .admitted) self.perform(request.binding, guard) else state;
    }
    if (state == .committed) {
        if (request.statement != null) {
            const accepted = (try self.observed(request.binding)).?;
            if (!std.mem.eql(u8, &accepted.receipt.changes, &content.sha256)) return error.DataIdentityConflict;
            _ = try guard.acquire(guard.context);
            defer guard.release(guard.context);
        } else _ = try self.apply(request.binding, request.changes, request.ingestion, guard);
        return state;
    }
    var operation: Operation = .{ .binding = request.binding, .intent = content, .basis = .{ .interpretation = self.root.interpretation, .position = .{ .partition = self.root.partition, .next_lsn = self.root.next_lsn }, .changed_lsn = self.root.changed_lsn }, .phase = .admitted, .reason = .none };
    self.expectations(request.binding) catch |err| {
        operation.phase = .rejected;
        operation.reason = switch (err) {
            error.TableDefinitionChanged => .definition_changed,
            error.TableDataChanged => .data_changed,
            else => return err,
        };
        _ = try Dml.stage(self.allocator, self.objects, request);
        return self.writeOperation(operation, client, guard);
    };
    return self.performPrepared(operation, request, client, guard);
}

/// Explicit execution uses only the retained intent; it never resolves a name
/// or recompiles caller SQL against the latest definition.
pub fn perform(self: *Self, binding: d.Binding, guard: Guard) !OperationState {
    const state = try self.operationState(binding, guard);
    if (state != .admitted) return state;
    return self.performPrepared(state.admitted, null, null, guard);
}
fn performPrepared(self: *Self, operation: Operation, known_request: ?Dml.Request, client: ?r.ClientAdmission, guard: Guard) !OperationState {
    const binding = operation.binding;
    var memory: f.MemoryBudget = .{ .parent = self.allocator, .limit = self.options.build_resident_bytes };
    defer self.build_resident_peak = memory.peak;
    const outcome = self.performWithinBudget(memory.allocator(), operation, known_request, client, guard) catch |cause| {
        const err = buildFailure(&memory, cause);
        var rejected = operation;
        rejected.phase = .rejected;
        rejected.reason = switch (err) {
            error.TableDefinitionChanged => .definition_changed,
            error.TableDataChanged, error.KVRevisionChanged => .data_changed,
            error.DuplicatePrimaryKey, error.DuplicateBatchKey => .duplicate_key,
            error.TableRowMissing => .missing_row,
            error.TableRowIdentityChanged, error.DuplicateTableRowIdentity => .invalid_rows,
            error.CheckConstraintViolation => .check_violation,
            error.StorageCandidateTooLarge, error.TableStatementScanLimit, error.TableBatchTooLarge, error.TableBuildBudget => .work_limit,
            else => return err,
        };
        if (known_request) |request| _ = try Dml.stage(self.allocator, self.objects, request);
        return self.writeOperation(rejected, client, guard);
    };
    return .{ .committed = .{ .binding = binding, .resulting = self.root.declared(), .outcome = outcome, .transaction = null } };
}

fn performWithinBudget(self: *Self, allocator: std.mem.Allocator, operation: Operation, known_request: ?Dml.Request, client: ?r.ClientAdmission, guard: Guard) !Outcome {
    var loaded = if (known_request == null) try Dml.load(allocator, self.objects, operation.intent) else null;
    defer if (loaded) |*value| value.deinit();
    const request = known_request orelse loaded.?.request;
    try request.binding.requireSame(operation.binding);
    return if (request.statement) |plan|
        self.applyStatement(allocator, operation, plan, client, guard)
    else
        self.applyWithinBudget(allocator, operation.binding, request.changes, request.ingestion, client, guard);
}

pub fn cancel(self: *Self, binding: d.Binding, guard: Guard) !OperationState {
    const state = try self.operationState(binding, guard);
    if (state != .admitted) return state;
    var operation = state.admitted;
    operation.phase = .cancelled;
    return self.writeOperation(operation, null, guard);
}

pub const PendingPage = struct { items: [pages.page_entries]Operation = undefined, len: usize = 0, after: ?pages.Key = null };
pub fn pendingOperations(self: *Self, after: ?pages.Key, guard: Guard) !PendingPage {
    try self.ready();
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    const slice = try self.tree().scan(self.root.pending, after);
    var result: PendingPage = .{ .after = slice.next };
    for (slice.entries) |maybe_entry| {
        const entry = maybe_entry orelse break;
        const operation = try self.operationForKey(self.root, entry.key, null) orelse return error.InvalidTableOperation;
        if (operation.phase != .admitted) return error.InvalidTableOperation;
        result.items[result.len] = operation;
        result.len += 1;
    }
    return result;
}

pub fn observe(self: *Self, binding: d.Binding, guard: Guard) !?Outcome {
    const evidence = try self.observeEvidence(binding, guard) orelse return null;
    return evidence.outcome;
}

/// Returns the original resulting definition, even after later DDL. A catalog
/// must not substitute the current head when finishing an earlier operation.
pub fn observeEvidence(self: *Self, binding: d.Binding, guard: Guard) !?Evidence {
    try self.ready();
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    const accepted = try self.observed(binding) orelse return null;
    return .{ .binding = accepted.receipt.binding, .resulting = accepted.resulting, .outcome = accepted.receipt.outcome, .transaction = accepted.receipt.transaction };
}

/// Read-only expectation check under the current caller's authority fence.
/// This neither claims an identity nor admits or evaluates row work.
pub fn checkExpectations(self: *Self, binding: d.Binding, guard: Guard) !void {
    try self.ready();
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    try self.expectations(binding);
}

fn expectations(self: *Self, binding: d.Binding) !void {
    try binding.validate();
    if (self.root.retired) return error.TableRetired;
    if (self.root.next_lsn == 0 and binding.action != .create) return error.TableNotCreated;
    if (!std.meta.eql(binding.target, self.root.interpretation.object)) return error.DataIdentityConflict;
    if (binding.expected_definition) |expected| {
        if (!std.meta.eql(expected, self.root.interpretation)) return error.TableDefinitionChanged;
    } else if (self.root.next_lsn != 0 or binding.action != .create) return error.TableAlreadyExists;
    if (binding.action == .create and self.root.interpretation.revision != 1) return error.InvalidDataDefinition;
    if (binding.expected_data) |expected| {
        if (!expected.unchangedAt(.{ .partition = self.root.partition, .next_lsn = self.root.next_lsn }, self.root.changed_lsn)) return error.TableDataChanged;
    }
}

fn buildFailure(memory: *const f.MemoryBudget, err: anyerror) anyerror {
    return if (err == error.OutOfMemory and memory.exhausted) error.TableBuildBudget else err;
}

/// The adapter lowers an exact frozen intent to these concrete changes. Retry
/// equality checks both that binding and the complete ordered mutation bytes.
pub fn apply(self: *Self, binding: d.Binding, changes: []const Change, ingestion: Ingestion, guard: Guard) !Outcome {
    var memory: f.MemoryBudget = .{ .parent = self.allocator, .limit = self.options.build_resident_bytes };
    defer self.build_resident_peak = memory.peak;
    return self.applyWithinBudget(memory.allocator(), binding, changes, ingestion, null, guard) catch |err| return buildFailure(&memory, err);
}

fn applyWithinBudget(self: *Self, allocator: std.mem.Allocator, binding: d.Binding, changes: []const Change, ingestion: Ingestion, client: ?r.ClientAdmission, guard: Guard) !Outcome {
    try self.ready();
    if (changes.len > max_changes) return error.TableBatchTooLarge;
    if (binding.action != .create and binding.action != .insert and binding.action != .update and binding.action != .delete) return error.UnsupportedTableAction;
    var accepted: ?StoredEvidence.Accepted = null;
    var operation: ?Operation = null;
    {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
        accepted = try self.observed(binding);
        operation = try self.operationAt(self.root, binding);
        if (accepted == null) {
            if (operation) |known| {
                if (known.phase != .admitted) return error.TableOperationTerminal;
                if (self.root.retired) return error.TableRetired;
                try requireAdmissionBasis(self.root, known);
            } else try self.expectations(binding);
        }
    }
    var original: ?Declaration.Owned = null;
    defer if (original) |*value| value.deinit();
    if (accepted) |record| original = try Declaration.load(allocator, self.objects, record.resulting);
    if (operation) |known| {
        var frozen = try Dml.load(allocator, self.objects, known.intent);
        defer frozen.deinit();
        try frozen.request.binding.requireSame(binding);
        const requested = try Dml.expectedContentWithSchema(allocator, frozen.declaration.schema.schema, .{ .binding = binding, .interpretation = frozen.request.interpretation, .changes = changes, .ingestion = ingestion });
        if (!std.meta.eql(requested, known.intent)) return error.DataIdentityConflict;
    }
    const schema = if (original) |value| value.schema.schema else self.declaration.schema.schema;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var row_bytes: usize = 0;
    var largest_row: usize = 0;
    for (changes) |change| switch (change) {
        inline .put, .replace => |value| {
            try schema.validateWrite(value.row.cells);
            const length = try value.row.encodedSize(schema);
            if (length > max_row_bytes - row_bytes) return error.WriteFailed;
            row_bytes += length;
            largest_row = @max(largest_row, length);
        },
        .remove => {},
    };
    const bytes = try a.alloc(u8, row_bytes);
    var rows: std.Io.Writer = .fixed(bytes);
    const keys = try a.alloc([]const u8, changes.len);
    const old_keys = try a.alloc([]const u8, changes.len);
    const key_hashes = try a.alloc([32]u8, changes.len);
    const old_hashes = try a.alloc([32]u8, changes.len);
    const locators = try a.alloc(r.Locator, changes.len);
    var digest = std.crypto.hash.sha2.Sha256.init(.{});
    digest.update("transit.table.changes.v1\x00");
    for (changes, 0..) |change, i| {
        var key_bytes: [f.Collation.max_sort_key_bytes]u8 = undefined;
        const key = switch (change) {
            inline .put, .replace => |value| try value.row.storageKey(schema, &key_bytes),
            .remove => |value| value,
        };
        if (key.len == 0 or key.len > f.Collation.max_sort_key_bytes) return error.InvalidTableKey;
        keys[i] = try a.dupe(u8, key);
        const old_key = if (change == .replace) change.replace.key else key;
        if (old_key.len == 0 or old_key.len > f.Collation.max_sort_key_bytes) return error.InvalidTableKey;
        old_keys[i] = try a.dupe(u8, old_key);
        key_hashes[i] = r.hash(key);
        old_hashes[i] = r.hash(old_key);
        for (old_keys[0..i]) |previous| {
            if (std.mem.eql(u8, previous, old_key)) return error.DuplicateBatchKey;
        }
        for (keys[0..i], changes[0..i]) |previous, earlier| {
            if (change != .remove and earlier != .remove and std.mem.eql(u8, previous, key)) return error.DuplicateBatchKey;
        }
        for (0..i + 1) |j| {
            for ([_][]const u8{ keys[j], old_keys[j] }, [_][32]u8{ key_hashes[j], old_hashes[j] }) |previous, hashed| {
                if ((!std.mem.eql(u8, previous, key) and std.mem.eql(u8, &hashed, &key_hashes[i])) or
                    (!std.mem.eql(u8, previous, old_key) and std.mem.eql(u8, &hashed, &old_hashes[i]))) return error.TableKeyHashCollision;
            }
        }
        const tag: [1]u8 = .{switch (change) {
            .put => |value| @as(u8, @backingInt(value.expect)) + 1,
            .remove => 0,
            .replace => 4,
        }};
        digest.update(&tag);
        if (change == .put) {
            digest.update(&.{@intFromBool(change.put.expected_revision != null)});
            if (change.put.expected_revision) |revision| {
                if (self.options.kind != .kv or change.put.expect == .absent) return error.InvalidKVOperation;
                digest.update(&try revision.encode());
            }
        }
        var length: [8]u8 = undefined;
        std.mem.writeInt(u64, &length, key.len, .little);
        digest.update(&length);
        digest.update(key);
        if (change == .replace) {
            std.mem.writeInt(u64, &length, old_key.len, .little);
            digest.update(&length);
            digest.update(old_key);
        }
        switch (change) {
            inline .put, .replace => |value| {
                const offset = rows.end;
                const encoded = try value.row.encode(schema, bytes[offset..]);
                rows.end += encoded.len;
                std.mem.writeInt(u64, &length, encoded.len, .little);
                digest.update(&length);
                digest.update(encoded);
                locators[i] = .{ .kind = .wal, .schema_revision = schema.revision, .lsn = self.root.next_lsn, .offset = @intCast(offset), .length = @intCast(encoded.len), .digest = r.hash(encoded) };
            },
            .remove => {},
        }
    }
    const changes_digest = digest.finalResult();
    if (accepted) |record| {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
        const receipt = record.receipt;
        if (!std.mem.eql(u8, &changes_digest, &receipt.changes)) return error.DataIdentityConflict;
        return receipt.outcome;
    }
    var tree_batch: TreeStore.Batch = .{};
    try self.index.beginBatch(self.options.index_work_bytes, &tree_batch);
    defer self.index.end();
    var next = self.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    var matched: u64 = 0;
    var affected: u64 = 0;
    const changed = try a.alloc(bool, changes.len);
    @memset(changed, false);
    // Equal rows have equal canonical lengths. A larger old row is changed
    // without reserving the maximum codec buffer just to compare it.
    const previous_bytes = try a.alloc(u8, largest_row);
    const previous_ids = try a.alloc(?f.TableRow.Identity, changes.len);
    @memset(previous_ids, null);
    // Validate every row/key constraint against the accepted root before staging.
    for (changes, old_keys, 0..) |change, key, i| {
        var existing = try self.getAt(allocator, self.root, key);
        defer if (existing) |*row| row.deinit();
        if (existing) |*row| previous_ids[i] = row.row().identity;
        switch (change) {
            inline .put, .replace => |value| {
                const expectation = if (change == .put) change.put.expect else Changes.Expect.present;
                if (expectation == .absent and existing != null) return error.DuplicatePrimaryKey;
                if (expectation == .present and existing == null) return error.TableRowMissing;
                if (change == .put) if (change.put.expected_revision) |revision| {
                    if (existing == null or !std.meta.eql(existing.?.row().identity, revision)) return error.KVRevisionChanged;
                };
                matched += 1;
                if (existing) |*row| {
                    if ((change == .replace or (operation != null and binding.action == .update)) and !std.meta.eql(row.row().identity, value.row.identity)) return error.TableRowIdentityChanged;
                    const proposed = locators[i];
                    if (try row.row().encodedSize(schema) == proposed.length) {
                        const encoded = try row.row().encode(schema, previous_bytes);
                        if (std.mem.eql(u8, encoded, bytes[proposed.offset..][0..proposed.length])) continue;
                    }
                }
                if (existing == null) next.live_rows = try std.math.add(u64, next.live_rows, 1);
                changed[i] = true;
                affected += 1;
            },
            .remove => if (existing != null) {
                next.live_rows -= 1;
                changed[i] = true;
                matched += 1;
                affected += 1;
            },
        }
    }
    // Remove all old keys before testing destinations. This permits a complete
    // UPDATE to exchange keys while still rejecting collisions with survivors.
    var index_batch: RowIndexBatch = .{ .table = self, .root = &next };
    for (old_keys, changed, previous_ids) |key, is_changed, previous_id| {
        if (!is_changed) continue;
        const index_key = try r.rowKey(key);
        if (try self.tree().get(next.rows, index_key)) |value| {
            try index_batch.remove(key, index_key, previous_id orelse return error.InvalidTableRowReference, try r.Locator.decode(value));
        }
    }
    try index_batch.flush();
    for (changes, keys, changed) |change, key, is_changed| {
        if (is_changed and change != .remove and try self.tree().get(next.rows, try r.rowKey(key)) != null) return error.DuplicatePrimaryKey;
    }
    if (ingestion == .bulk) {
        var bulk: std.ArrayList(f.TableRow.Row) = .empty;
        for (changes, changed) |change, is_changed| if (is_changed) {
            if (change.row()) |row| try bulk.append(a, row);
        };
        if (bulk.items.len != 0) {
            const segment = try self.stageSegment(a, schema, next.next_segment, bulk.items);
            next.next_segment = try std.math.add(u64, next.next_segment, 1);
            for (changes, keys, 0..) |change, key, i| if (changed[i] and change != .remove) {
                const entry = segment.footer.findPrimaryKeySortKey(key) orelse return error.InvalidSegmentIndex;
                locators[i] = .{ .kind = .segment, .schema_revision = segment.footer.schema_revision, .lsn = segment.footer.segment_id, .offset = entry.global_row_offset, .length = @intCast(segment.content.bytes), .digest = segment.content.sha256 };
            };
        }
    } else {
        // The retry digest includes every requested change; accepted row bytes
        // contain only replacements. Unchanged rows retain their old locators.
        var written: usize = 0;
        for (changes, changed, locators) |change, is_changed, *locator| if (is_changed and change != .remove) {
            std.mem.copyForwards(u8, bytes[written..][0..locator.length], bytes[locator.offset..][0..locator.length]);
            locator.offset = @intCast(written);
            written += locator.length;
        };
        rows.end = written;
    }
    for (changes, keys, 0..) |change, key, i| {
        if (!changed[i] or change == .remove) continue;
        const index_key = try r.rowKey(key);
        try index_batch.insert(key, index_key, change.row().?.identity, locators[i]);
    }
    try index_batch.flush();
    if (operation != null) next.pending = try self.tree().remove(next.pending, try r.operationKey(binding.identity));
    if (affected != 0 or binding.action == .create) next.changed_lsn = next.next_lsn;
    const outcome: Outcome = .{ .position = .{ .partition = next.partition, .next_lsn = next.next_lsn }, .matched = matched, .affected = affected, .live_rows = next.live_rows };
    var record: r.Record = .{ .definition = p.Growth.current_definition, .client = if (client) |v| .{ .original = v.original, .previous = self.root.client_head } else null, .previous = self.chain, .root = next, .action = .{ .mutation = .{
        .transaction = null,
        .binding = binding,
        .changes = changes_digest,
        .outcome = outcome,
        .ingestion = if (ingestion == .point) .point else .bulk,
    } } };
    try self.stageReceipt(&record, client);
    try self.publish(record, if (ingestion == .point) rows.buffered() else &.{}, guard);
    try self.reply();
    return outcome;
}

const StatementBudget = struct {
    rows: u64,
    bytes: u64,
    fn visit(self: *StatementBudget, bytes: usize) !void {
        if (self.rows == 0 or bytes > self.bytes) return error.TableStatementScanLimit;
        self.rows -= 1;
        self.bytes -= bytes;
    }
};

fn statementEncode(allocator: std.mem.Allocator, row: f.TableRow.Row, schema: f.TableSchema.Schema, buffer: *[]u8) ![]const u8 {
    const size = try row.encodedSize(schema);
    if (size > f.TableRow.max_bytes) return error.TableBatchTooLarge;
    if (size > buffer.len) {
        const grown = try allocator.alloc(u8, @max(size, 4096));
        allocator.free(buffer.*);
        buffer.* = grown;
    }
    return row.encode(schema, buffer.*) catch |err| return if (err == error.WriteFailed) error.TableBatchTooLarge else err;
}

fn statementReplacement(allocator: std.mem.Allocator, plan: f.TableDml.Plan, original: f.TableRow.Row, original_bytes: []const u8, cells: []f.Types.Values.Cell, buffer: *[]u8) !?struct { row: f.TableRow.Row, encoded_len: usize } {
    const row: f.TableRow.Row = .{ .identity = original.identity, .cells = try plan.schema.update(original.cells, plan.action.update, cells) };
    const encoded = try statementEncode(allocator, row, plan.schema, buffer);
    if (std.mem.eql(u8, original_bytes, encoded)) return null;
    return .{ .row = row, .encoded_len = encoded.len };
}

/// A retained predicate is evaluated privately under its frozen logical basis.
/// Remove changed keys before adding replacements so collisions with survivors
/// and across groups reject the entire statement. No selected-row collection
/// grows with durable cardinality; each pass uses a page and one bounded group.
fn applyStatement(self: *Self, allocator: std.mem.Allocator, operation: Operation, plan: f.TableDml.Plan, client: ?r.ClientAdmission, guard: Guard) !Outcome {
    try self.ready();
    {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
        if (self.root.retired) return error.TableRetired;
        try requireAdmissionBasis(self.root, operation);
    }
    if (plan.action == .insert or operation.binding.expected_data == null) return error.InvalidTableStatementIntent;
    if (!std.mem.eql(u8, &try plan.schema.fingerprint(), &self.root.schema_fingerprint)) return error.TableSchemaChanged;
    var tree_batch: TreeStore.Batch = .{};
    try self.index.beginBatch(self.options.index_work_bytes, &tree_batch);
    defer self.index.end();
    if (plan.action == .truncate) {
        if (self.root.kind != .table or operation.binding.action != .truncate or plan.predicate != null) return error.InvalidTableStatementIntent;
        var next = self.root;
        next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
        next.rows = null;
        next.scan_rows = null;
        next.identities = null;
        next.ordered_rows = null;
        next.physical_schemas = null;
        next.live_rows = 0;
        return self.finishStatement(operation, next, self.root.live_rows, self.root.live_rows, client, guard);
    }
    var budget: StatementBudget = .{ .rows = self.options.statement_scan_rows, .bytes = self.options.statement_scan_bytes };
    var before_bytes = try allocator.alloc(u8, 4096);
    defer allocator.free(before_bytes);
    var after_bytes = try allocator.alloc(u8, 4096);
    defer allocator.free(after_bytes);
    var cells: [f.TableSchema.max_columns]f.Types.Values.Cell = undefined;
    var next = self.root;
    var index_batch: RowIndexBatch = .{ .table = self, .root = &next };
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    var matched: u64 = 0;
    var affected: u64 = 0;
    var cursor: ?pages.Key = null;
    while (true) {
        const batch = try self.scan(self.root, cursor);
        for (batch.entries) |slot| if (slot) |entry| {
            var owned = try self.readRow(allocator, self.root, entry.key, entry.value);
            defer owned.deinit();
            const row = owned.row();
            const encoded = try statementEncode(allocator, row, plan.schema, &before_bytes);
            try budget.visit(encoded.len);
            if (!try plan.matches(row.cells)) continue;
            matched += 1;
            if (plan.action == .update and try statementReplacement(allocator, plan, row, encoded, &cells, &after_bytes) == null) continue;
            affected += 1;
            var ordered_key: [f.Collation.max_sort_key_bytes]u8 = undefined;
            try index_batch.remove(try row.storageKey(plan.schema, &ordered_key), entry.key, row.identity, try r.Locator.decode(entry.value));
        };
        cursor = batch.next orelse break;
    }
    try index_batch.flush();
    if (plan.action == .delete) {
        next.live_rows -= affected;
    } else if (affected != 0) {
        cursor = null;
        var done = false;
        var written: u64 = 0;
        while (!done) {
            var arena = std.heap.ArenaAllocator.init(allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var rows: std.ArrayList(f.TableRow.Row) = .empty;
            var bytes: usize = 0;
            group: while (rows.items.len < max_changes) {
                const batch = try self.scan(self.root, cursor);
                for (batch.entries) |slot| if (slot) |entry| {
                    // Unselected rows are freed immediately, even when a group
                    // spans arbitrarily many unselected input pages.
                    var owned = try self.readRow(allocator, self.root, entry.key, entry.value);
                    defer owned.deinit();
                    const original = owned.row();
                    const encoded = try statementEncode(allocator, original, plan.schema, &before_bytes);
                    try budget.visit(encoded.len);
                    if (try plan.matches(original.cells)) {
                        if (try statementReplacement(allocator, plan, original, encoded, &cells, &after_bytes)) |replaced| {
                            const row = replaced.row;
                            const length = replaced.encoded_len;
                            if (length > max_row_bytes - bytes or rows.items.len == max_changes) break :group;
                            const copy = try a.alloc(f.Types.Values.Cell, row.cells.len);
                            for (row.cells, copy) |value, *target| target.* = try f.Types.Values.cloneValidated(a, value);
                            try rows.append(a, .{ .identity = row.identity, .cells = copy });
                            bytes += length;
                        }
                    }
                    cursor = try (try r.Locator.decode(entry.value)).scanKey();
                };
                if (batch.next == null) {
                    done = true;
                    break;
                }
            }
            if (rows.items.len == 0) {
                if (!done) return error.TableBatchTooLarge;
                break;
            }
            const segment = try self.stageSegment(a, plan.schema, next.next_segment, rows.items);
            next.next_segment = try std.math.add(u64, next.next_segment, 1);
            for (segment.footer.pk_index) |entry| {
                const key = try r.rowKey(entry.pk_sort_key);
                if (try self.tree().get(next.rows, key) != null) return error.DuplicatePrimaryKey;
                const locator: r.Locator = .{ .kind = .segment, .schema_revision = segment.footer.schema_revision, .lsn = segment.footer.segment_id, .offset = entry.global_row_offset, .length = @intCast(segment.content.bytes), .digest = segment.content.sha256 };
                try index_batch.insert(entry.pk_sort_key, key, entry.identity, locator);
                written += 1;
            }
            try index_batch.flush();
        }
        if (written != affected) return error.InvalidTableHistory;
    }
    return self.finishStatement(operation, next, matched, affected, client, guard);
}

fn finishStatement(self: *Self, operation: Operation, successor: Root, matched: u64, affected: u64, client: ?r.ClientAdmission, guard: Guard) !Outcome {
    var next = successor;
    const key = try r.operationKey(operation.binding.identity);
    next.pending = try self.tree().remove(next.pending, key);
    if (affected != 0 or operation.binding.action == .truncate) next.changed_lsn = next.next_lsn;
    const outcome: Outcome = .{ .position = .{ .partition = next.partition, .next_lsn = next.next_lsn }, .matched = matched, .affected = affected, .live_rows = next.live_rows };
    var record: r.Record = .{ .definition = p.Growth.current_definition, .client = if (client) |v| .{ .original = v.original, .previous = self.root.client_head } else null, .previous = self.chain, .root = next, .action = .{ .mutation = .{ .transaction = null, .binding = operation.binding, .changes = operation.intent.sha256, .outcome = outcome, .ingestion = .bulk } } };
    try self.stageReceipt(&record, client);
    try self.publish(record, &.{}, guard);
    try self.reply();
    return outcome;
}

pub const Edit = union(enum) {
    rename: []const u8,
    alter: struct { change: f.TableEvolution.Change, properties: []const u8 },
    drop: []const u8,
};

/// The catalog validates names, dependencies and its canonical properties before
/// calling this owner. All rewritten rows and the resulting definition become
/// visible at one Table log append. No independently writable manifest exists.
pub fn changeDefinition(self: *Self, binding: d.Binding, edit: Edit, guard: Guard) !Outcome {
    var memory: f.MemoryBudget = .{ .parent = self.allocator, .limit = self.options.build_resident_bytes };
    defer self.build_resident_peak = memory.peak;
    return self.changeDefinitionWithinBudget(memory.allocator(), binding, edit, guard) catch |err| return buildFailure(&memory, err);
}

fn changeDefinitionWithinBudget(self: *Self, allocator: std.mem.Allocator, binding: d.Binding, edit: Edit, guard: Guard) !Outcome {
    try self.ready();
    const action: d.Action = switch (edit) {
        .rename => .rename,
        .alter => .alter,
        .drop => .drop,
    };
    if (binding.action != action) return error.UnsupportedTableAction;
    const properties = switch (edit) {
        .alter => |value| value.properties,
        inline else => |value| value,
    };
    if (properties.len > Declaration.max_properties_bytes) return error.InvalidTableDeclaration;
    var accepted: ?StoredEvidence.Accepted = null;
    {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
        accepted = try self.observed(binding);
        if (accepted == null) {
            try self.expectations(binding);
            if (self.root.pending != null) return error.TableOperationsPending;
            if (try self.operationAt(self.root, binding) != null) return error.DataIdentityConflict;
        }
    }
    const intent = try allocator.alloc(u8, Declaration.max_properties_bytes + 4096);
    defer allocator.free(intent);
    var writer: std.Io.Writer = .fixed(intent);
    try std.json.Stringify.value(edit, .{}, &writer);
    const digest = r.hash(writer.buffered());
    if (accepted) |record| {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
        const receipt = record.receipt;
        if (!std.mem.eql(u8, &digest, &receipt.changes)) return error.DataIdentityConflict;
        return receipt.outcome;
    }
    var columns: [f.TableSchema.max_columns]f.TableSchema.Column = undefined;
    var transition: ?f.TableEvolution.Transition = if (edit == .alter) try f.TableEvolution.apply(self.declaration.schema.schema, edit.alter.change, &columns) else null;
    if (transition) |value| _ = try f.TableConstraints.checkSynchronousEvolutionAdmission(value, self.root.live_rows != 0);
    var replacement = try Declaration.prepare(self.allocator, .{
        .kind = self.root.kind,
        .object = self.root.interpretation.object,
        .revision = try std.math.add(u64, self.root.interpretation.revision, 1),
        .schema = if (transition) |value| value.after else self.declaration.schema.schema,
        .properties = properties,
        .retired = edit == .drop,
    });
    var moved = false;
    defer if (!moved) replacement.deinit();
    const stored = try Declaration.stage(self.objects, &replacement);
    var next = self.root;
    next.interpretation = stored.interpretation;
    next.declaration = stored.content;
    next.schema_fingerprint = stored.schema_fingerprint;
    next.retired = stored.retired;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    next.changed_lsn = next.next_lsn;
    var tree_batch: TreeStore.Batch = .{};
    try self.index.beginBatch(self.options.index_work_bytes, &tree_batch);
    defer self.index.end();
    if (transition) |*value| {
        value.after = replacement.schema.schema;
        if (try value.canProject()) {
            for (value.before.columns) |column| {
                _ = value.after.index(column.id) catch |err| {
                    if (err != error.UnknownColumn) return err;
                    next.column_origins = try self.tree().remove(next.column_origins, try Interpretations.key(column.id));
                    continue;
                };
            }
            for (value.after.columns) |column| {
                _ = value.before.index(column.id) catch |err| {
                    if (err != error.UnknownColumn) return err;
                    next.column_origins = try self.tree().put(next.column_origins, try Interpretations.key(column.id), try Interpretations.encode(stored));
                    continue;
                };
            }
        } else if (value.work == .validate_rows) {
            try self.validateTransition(allocator, value.*);
        } else {
            // Physical rewrites of populated Tables belong to the phased
            // lifecycle. An empty current root can adopt the new layout while
            // every historical root retains its own interpretation and data.
            if (self.root.live_rows != 0) return error.OnlinePhasedRewriteRequired;
            next.rows = null;
            next.scan_rows = null;
            next.identities = null;
            next.ordered_rows = null;
            next.physical_schemas = null;
            next.column_origins = null;
        }
    }
    const outcome: Outcome = .{ .position = .{ .partition = next.partition, .next_lsn = next.next_lsn }, .matched = 0, .affected = 0, .live_rows = next.live_rows };
    var record: r.Record = .{ .definition = p.Growth.current_definition, .client = null, .previous = self.chain, .root = next, .action = .{ .declaration = .{ .binding = binding, .changes = digest, .outcome = outcome } } };
    try self.stageReceipt(&record, null);
    try self.publish(record, &.{}, guard);
    // Both allocations were prepared before acceptance. Even a lost reply leaves
    // this live owner using exactly the schema selected by its accepted root.
    self.declaration.deinit();
    self.declaration = replacement;
    moved = true;
    try self.reply();
    return outcome;
}

/// Aggregate bounded locator deltas before staging interpretation pages. Many
/// rows sharing one schema incur one directory update per index batch.
const SchemaCounts = struct {
    entries: [2 * pages.mutation_batch]struct { revision: u64, delta: i64 } = undefined,
    len: usize = 0,

    fn add(self: *@This(), revision: u64, delta: i64) !void {
        for (self.entries[0..self.len]) |*entry| if (entry.revision == revision) {
            entry.delta += delta;
            return;
        };
        if (self.len == self.entries.len) return error.InvalidTableInterpretation;
        self.entries[self.len] = .{ .revision = revision, .delta = delta };
        self.len += 1;
    }

    fn apply(self: @This(), table: *Self, root: *Root) !void {
        for (self.entries[0..self.len]) |entry| root.physical_schemas = try Interpretations.adjust(&table.index, root.physical_schemas, entry.revision, entry.delta, root.declared());
    }
};

/// One bounded write set for all row indexes. The roots remain private until
/// their enclosing acceptance is published; no batch is an acceptance boundary.
const RowIndexBatch = struct {
    const Entry = struct { key: OrderedKeys.Key, hash: pages.Key, identity: f.TableRow.Identity, locator: r.Locator, remove: bool };
    table: *Self,
    root: *Root,
    entries: [pages.mutation_batch]Entry = undefined,
    count: usize = 0,

    fn remove(self: *@This(), key: []const u8, hash: pages.Key, identity: f.TableRow.Identity, locator: r.Locator) !void {
        if (self.count != 0 and !self.entries[0].remove) try self.flush();
        try self.append(.{ .key = try OrderedKeys.Key.init(key), .hash = hash, .identity = identity, .locator = locator, .remove = true });
    }
    fn insert(self: *@This(), key: []const u8, hash: pages.Key, identity: f.TableRow.Identity, locator: r.Locator) !void {
        if (self.count != 0 and self.entries[0].remove) try self.flush();
        if (hash.len != 32) return error.InvalidTableKey;
        // Pending entries are part of the private candidate even before flush.
        for (self.entries[0..self.count]) |entry| {
            if (std.meta.eql(entry.hash, hash)) return error.DuplicatePrimaryKey;
            if (std.meta.eql(entry.identity, identity)) return error.DuplicateTableRowIdentity;
        }
        if (try self.table.tree().get(self.root.rows, hash) != null) return error.DuplicatePrimaryKey;
        if (try self.table.tree().get(self.root.identities, try pages.Key.init(&try identity.encode())) != null) return error.DuplicateTableRowIdentity;
        try self.append(.{ .key = try OrderedKeys.Key.init(key), .hash = hash, .identity = identity, .locator = locator, .remove = false });
    }
    fn append(self: *@This(), entry: Entry) !void {
        if (self.count == self.entries.len) try self.flush();
        self.entries[self.count] = entry;
        self.count += 1;
    }
    fn flush(self: *@This()) !void {
        if (self.count == 0) return;
        var changes: [pages.mutation_batch]pages.Mutation = undefined;
        const entries = self.entries[0..self.count];
        var schemas: SchemaCounts = .{};
        for (entries) |entry| try schemas.add(entry.locator.schema_revision, if (entry.remove) -1 else 1);
        try schemas.apply(self.table, self.root);
        for (entries, changes[0..self.count]) |entry, *change| change.* = .{ .key = entry.hash, .value = if (entry.remove) null else try entry.locator.encode() };
        self.root.rows = try self.table.tree().mutate(self.root.rows, changes[0..self.count]);
        for (entries, changes[0..self.count]) |entry, *change| change.* = .{ .key = try pages.Key.init(&try entry.identity.encode()), .value = if (entry.remove) null else try pages.Value.init(entry.hash.data[0..32]) };
        self.root.identities = try self.table.tree().mutate(self.root.identities, changes[0..self.count]);
        for (entries, changes[0..self.count]) |entry, *change| change.* = .{ .key = try entry.locator.scanKey(), .value = if (entry.remove) null else try entry.locator.scanValue(entry.hash) };
        self.root.scan_rows = try self.table.tree().mutate(self.root.scan_rows, changes[0..self.count]);
        var ordered: [pages.mutation_batch]OrderedKeys.Mutation = undefined;
        for (entries, ordered[0..self.count]) |*entry, *change| change.* = .{ .key = entry.key.slice(), .value = if (entry.remove) null else entry.hash.data[0..32].* };
        self.root.ordered_rows = try self.table.orderedKeys().mutate(self.root.ordered_rows, ordered[0..self.count]);
        self.count = 0;
    }
};

fn orderedKeys(self: *Self) OrderedKeys {
    return .{ .store = &self.index };
}

/// A validation-only ALTER never rewrites row bytes or rebuilds indexes. The
/// complete scan uses the statement's explicit work quota and one reused page
/// arena. A failure publishes no successor definition or successful prefix.
fn validateTransition(self: *Self, allocator: std.mem.Allocator, transition: f.TableEvolution.Transition) !void {
    var budget: StatementBudget = .{ .rows = self.options.statement_scan_rows, .bytes = self.options.statement_scan_bytes };
    if (self.root.live_rows > budget.rows) return error.TableStatementScanLimit;
    var scratch = std.heap.ArenaAllocator.init(allocator);
    defer scratch.deinit();
    var cursor: ?pages.Key = null;
    var count: u64 = 0;
    while (true) {
        _ = scratch.reset(.retain_capacity);
        const batch = try self.scan(self.root, cursor);
        for (batch.entries) |slot| if (slot) |entry| {
            var old = try self.readRowSchemaInto(scratch.allocator(), self.root, transition.before, entry.key, entry.value, .point);
            const row = old.row();
            try budget.visit(try row.encodedSize(transition.before));
            var cells: [f.TableSchema.max_columns]f.Types.Values.Cell = undefined;
            _ = try transition.row(row.cells, &cells);
            count = try std.math.add(u64, count, 1);
        };
        cursor = batch.next orelse break;
    }
    if (count != self.root.live_rows) return error.InvalidTableHistory;
}

fn publish(self: *Self, proposed: r.Record, row_bytes: []const u8, guard: Guard) !void {
    var record = proposed;
    record.root.maintenance = try @import("TableMaintenanceState.zig").transition(self.root, record.root, record.action);
    try record.validate(self.root.next_lsn);
    try requireTransition(self.root, record, try self.operationTransition(self.root, record));
    try self.requireTransactionTransition(self.root, record);
    try self.requireMaintenanceProgress(self.root, record);
    try self.requireReceiptTransition(self.root, record);
    try self.requireHistoryRetentionTransition(self.root, record);
    if (self.workspace) {
        // Private row locations must be immutable segments. A virtual workspace
        // frontier can never be used as an accepted WAL row location.
        switch (record.action) {
            .mutation => |value| if (value.ingestion != .bulk or value.binding.action == .create or row_bytes.len != 0) return error.InvalidTransactionWorkspace,
            .operation => {},
            else => return error.UnsupportedTransactionStatement,
        }
        if (self.index.candidate != null) try self.index.flush();
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
        self.root = record.root;
        return;
    }
    if (self.root.next_lsn == 0) _ = try Declaration.stage(self.objects, &self.declaration);
    if (self.index.candidate != null) try self.index.flush();
    const max_record_bytes = @min(Log.max_payload_bytes, r.header_bytes + r.max_metadata_bytes + row_bytes.len);
    var stack_buf: [r.header_bytes + r.max_metadata_bytes + 4096]u8 = undefined;
    const buffer = if (max_record_bytes <= stack_buf.len) stack_buf[0..max_record_bytes] else try self.allocator.alloc(u8, max_record_bytes);
    defer if (max_record_bytes > stack_buf.len) self.allocator.free(buffer);
    const payload = try r.encode(record, row_bytes, buffer);
    const chain = r.hash(payload);
    const fence = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    if (fence.writer_epoch == 0 or fence.policy_epoch == 0) return error.InvalidPartitionLease;
    _ = self.log.append(self.root.partition, self.root.next_lsn, fence.writer_epoch, fence.policy_epoch, if (record.action == .mutation) .row_delta else .manifest_checkpoint, payload) catch |err| {
        self.recovery_required = true;
        return err;
    };
    // No fallible allocation or publication remains after the acceptance record.
    self.root = record.root;
    self.chain = chain;
}

fn reply(self: *Self) !void {
    if (self.lose_reply) return error.LostAcknowledgement;
}

fn transactionSuccessor(before: Root, prepared: Transaction.Record) !Root {
    var next = before;
    next.next_lsn = try std.math.add(u64, before.next_lsn, 1);
    next.transaction = null;
    if (prepared.workspace.changed) {
        const private = prepared.workspace.root;
        inline for (.{ "rows", "scan_rows", "identities", "ordered_rows", "physical_schemas", "column_origins", "live_rows" }) |field|
            @field(next, field) = @field(private, field);
        next.next_segment = @max(before.next_segment, private.next_segment);
        next.changed_lsn = next.next_lsn;
    }
    return next;
}

fn requireTransactionTransition(self: *Self, before: Root, record: r.Record) !void {
    const after = record.root;
    const reference = if (record.action == .transaction_prepare) after.transaction else before.transaction;
    if (reference) |ref| {
        const preparation = try Transaction.load(self.allocator, self.objects, ref);
        const expected_position = (try preparation.prepared(ref)).position;
        var expected = before;
        expected.next_lsn = try std.math.add(u64, before.next_lsn, 1);
        switch (record.action) {
            .transaction_prepare => {
                if (before.transaction != null or !std.meta.eql(before, preparation.predecessor) or
                    after.next_lsn != expected_position.next_lsn) return error.InvalidTransactionPreparation;
                var journal = try @import("TransactionDecisionLog.zig").init(self.allocator, self.log, self.objects, preparation.coordination, preparation.binding);
                try journal.recover();
                if (journal.next_lsn == 0) return error.TransactionNotFrozen;
                expected.transaction = ref;
            },
            .transaction_abort => |value| {
                if (!std.meta.eql(ref, value.prepared)) return error.InvalidTransactionPreparation;
                const decision = try Transaction.decision(self.allocator, self.log, self.objects, preparation, ref) orelse return error.TransactionPrepared;
                if (decision.outcome != .aborted or !std.meta.eql(decision, value.decision)) return error.InvalidTransactionDecision;
                expected.transaction = null;
            },
            .mutation => |value| {
                const transaction = value.transaction orelse return error.TransactionPrepared;
                if (!std.meta.eql(ref, transaction.prepared)) return error.InvalidTransactionPreparation;
                const decision = try Transaction.decision(self.allocator, self.log, self.objects, preparation, ref) orelse return error.TransactionPrepared;
                if (decision.outcome != .committed or !std.meta.eql(decision, transaction.decision) or
                    !std.meta.eql(value.binding, preparation.commitBinding()) or !std.mem.eql(u8, &value.changes, &ref.content.sha256) or
                    value.ingestion != .bulk or value.outcome.matched != preparation.workspace.matched or value.outcome.affected != preparation.workspace.affected)
                    return error.InvalidTransactionDecision;
                expected = try transactionSuccessor(before, preparation);
                // The ordinary receipt validator proves this one exact insert.
                expected.receipts = after.receipts;
            },
            else => return error.TransactionPrepared,
        }
        expected.maintenance = try @import("TableMaintenanceState.zig").transition(before, expected, record.action);
        if (!std.meta.eql(expected, after)) return error.InvalidTransactionPreparation;
    } else {
        if (record.action == .transaction_prepare or record.action == .transaction_abort or after.transaction != null or
            (record.action == .mutation and record.action.mutation.transaction != null)) return error.InvalidTransactionPreparation;
    }
}

/// The caller retains the frozen workspace and excludes database publication.
/// The accepted reference fences every ordinary operation until resolution.
pub fn prepareTransaction(self: *Self, binding: @import("TransactionDecisionLog.zig").Binding, coordination: u64, basis: p.Transaction.StateGuard, workspace: @import("TableWorkspace.zig").State, guard: Guard) !p.Transaction.Prepared {
    if (self.workspace) return error.PrivateTableWorkspace;
    if (self.recovery_required) return error.TableRecoveryRequired;
    _ = try guard.acquire(guard.context);
    guard.release(guard.context);
    if (self.root.transaction) |reference| {
        const original = try Transaction.load(self.allocator, self.objects, reference);
        if (!std.meta.eql(original.binding, binding) or original.coordination != coordination or
            !std.meta.eql(original.guard, basis) or !std.meta.eql(original.workspace, workspace)) return error.TransactionPrepared;
        return original.prepared(reference);
    }
    try basis.requireUnchanged(Transaction.tableGuard(self.root));
    var original_pin = try self.inspectSnapshot(self.allocator, workspace.source, guard);
    defer original_pin.deinit();
    if (!std.meta.eql(original_pin.root.declared(), workspace.root.declared())) return error.InvalidTransactionPreparation;
    var journal = try @import("TransactionDecisionLog.zig").init(self.allocator, self.log, self.objects, coordination, binding);
    try journal.recover();
    if (journal.next_lsn != 1) return error.TransactionNotFrozen;
    var selected = try @import("TransactionDirectory.zig").init(self.allocator, self.objects, binding.begin.identity, .participants, binding.begin.limits.participants, 1, self.options.index_work_bytes);
    defer selected.deinit();
    try selected.restore(binding.attempt.participants);
    const participant = (try selected.get(Transaction.target(self.root)) orelse return error.TransactionObjectNotSelected).participant;
    if (participant != .state or participant.state.access != .write or !std.meta.eql(participant.state.guard, basis)) return error.InvalidTransactionPreparation;
    const preparation: Transaction.Record = .{ .definition = p.Growth.current_definition, .coordination = coordination, .binding = binding, .guard = basis, .predecessor = self.root, .workspace = workspace };
    const reference = try Transaction.stage(self.objects, preparation);
    var next = self.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    next.transaction = reference;
    try self.publish(.{ .definition = p.Growth.current_definition, .client = null, .previous = self.chain, .root = next, .action = .transaction_prepare }, &.{}, guard);
    try self.reply();
    return preparation.prepared(reference);
}

/// Materialize only the actual durable decision. An absent decision preserves
/// the barrier. Caller cancellation and a supplied descriptor cannot resolve it.
pub fn resolveTransaction(self: *Self, guard: Guard) !?p.Transaction.Decision {
    if (self.workspace) return error.PrivateTableWorkspace;
    if (self.recovery_required) return error.TableRecoveryRequired;
    _ = try guard.acquire(guard.context);
    guard.release(guard.context);
    const reference = self.root.transaction orelse return null;
    const preparation = try Transaction.load(self.allocator, self.objects, reference);
    const decision = try Transaction.decision(self.allocator, self.log, self.objects, preparation, reference) orelse return error.TransactionPrepared;
    var next = self.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    next.transaction = null;
    if (decision.outcome == .aborted) {
        try self.publish(.{ .definition = p.Growth.current_definition, .client = null, .previous = self.chain, .root = next, .action = .{ .transaction_abort = .{ .prepared = reference, .decision = decision } } }, &.{}, guard);
    } else {
        next = try transactionSuccessor(self.root, preparation);
        const outcome: Outcome = .{ .position = .{ .partition = next.partition, .next_lsn = next.next_lsn }, .matched = preparation.workspace.matched, .affected = preparation.workspace.affected, .live_rows = next.live_rows };
        var record: r.Record = .{ .definition = p.Growth.current_definition, .client = null, .previous = self.chain, .root = next, .action = .{ .mutation = .{ .binding = preparation.commitBinding(), .changes = reference.content.sha256, .outcome = outcome, .ingestion = .bulk, .transaction = .{ .prepared = reference, .decision = decision } } } };
        var tree_batch: TreeStore.Batch = .{};
        try self.index.beginBatch(self.options.index_work_bytes, &tree_batch);
        defer self.index.end();
        try self.stageReceipt(&record, null);
        try self.publish(record, &.{}, guard);
    }
    try self.reply();
    return decision;
}

pub fn get(self: *Self, allocator: std.mem.Allocator, key: []const u8, guard: Guard) !?OwnedRow {
    try self.ready();
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    if (self.root.retired) return error.TableRetired;
    return self.getAt(allocator, self.root, key);
}

/// Exact frozen roots are internal read bases; the public adapter must acquire
/// and verify a retained pin before allowing a basis to outlive its request.
pub fn getAt(self: *Self, allocator: std.mem.Allocator, basis: Root, key: []const u8) !?OwnedRow {
    try self.ready();
    try self.requireBasis(basis);
    const value = try self.tree().get(basis.rows, try r.rowKey(key)) orelse return null;
    var row = try self.readRowWithSchema(allocator, basis, self.declaration.schema.schema, try r.rowKey(key), value, .point);
    errdefer row.deinit();
    var actual: [f.Collation.max_sort_key_bytes]u8 = undefined;
    if (!std.mem.eql(u8, key, try row.row().storageKey(self.declaration.schema.schema, &actual))) return error.TableKeyHashCollision;
    return row;
}

fn requireBasis(self: *Self, basis: Root) !void {
    try basis.validate();
    if (basis.kind != self.options.kind) return error.DataKindMismatch;
    if (!std.meta.eql(basis.interpretation.object, self.root.interpretation.object) or basis.partition != self.root.partition or
        basis.next_lsn > self.root.next_lsn) return error.InvalidTableBasis;
}

/// The opaque cursor follows physical WAL/segment order for locality. SQL
/// ordering belongs to its plan, never to this directory's traversal order.
pub fn scan(self: *Self, basis: Root, after: ?pages.Key) !pages.Slice {
    try self.ready();
    try self.requireBasis(basis);
    return self.scanDirectory(basis, after);
}

/// Decode an already validated root during replay as well as ordinary reads.
/// This does not admit a caller or establish a public read basis.
fn scanDirectory(self: *Self, basis: Root, after: ?pages.Key) !pages.Slice {
    var batch = try self.tree().scan(basis.scan_rows, after);
    for (&batch.entries) |*slot| if (slot.*) |*entry| {
        if (entry.value.len != r.Locator.scan_bytes) return error.InvalidTableRowReference;
        const value = entry.value;
        const locator = try r.Locator.decode(try pages.Value.init(value.data[32..r.Locator.scan_bytes]));
        if (!std.meta.eql(entry.key, try locator.scanKey())) return error.InvalidTableRowReference;
        entry.key = try pages.Key.init(value.data[0..32]);
        entry.value = try locator.encode();
    };
    return batch;
}

pub fn readRow(self: *Self, allocator: std.mem.Allocator, basis: Root, key: pages.Key, value: pages.Value) !OwnedRow {
    return self.readRowWithSchema(allocator, basis, self.declaration.schema.schema, key, value, .group);
}

const ReadMode = enum { point, group };

fn readRowWithSchema(self: *Self, allocator: std.mem.Allocator, basis: Root, schema: f.TableSchema.Schema, key: pages.Key, value: pages.Value, mode: ReadMode) !OwnedRow {
    var selected: f.TableProjection = .{ .len = @intCast(schema.columns.len) };
    for (selected.indices[0..selected.len], 0..) |*column, i| column.* = @intCast(i);
    return self.readRowWithColumns(allocator, basis, schema, key, value, mode, selected);
}

fn readRowSchemaInto(self: *Self, allocator: std.mem.Allocator, basis: Root, schema: f.TableSchema.Schema, key: pages.Key, value: pages.Value, mode: ReadMode) !DecodedRow {
    var selected: f.TableProjection = .{ .len = @intCast(schema.columns.len) };
    for (selected.indices[0..selected.len], 0..) |*column, i| column.* = @intCast(i);
    return self.readRowInto(allocator, basis, schema, key, value, mode, selected, true);
}

pub const AcceptedDefinition = struct {
    accepted: Interpretations.Accepted,
    definition: Declaration.Owned,
    pub fn deinit(self: *AcceptedDefinition) void {
        self.definition.deinit();
        self.* = undefined;
    }
};

/// Exact accepted interpretation, with current authorization supplied by the
/// adapter. This reads metadata only and never acquires a data pin. An artifact
/// staged by a caller is insufficient, even if its declaration is well formed.
pub fn inspectDefinition(self: *Self, allocator: std.mem.Allocator, target: Declaration.Stored, guard: Guard) !AcceptedDefinition {
    try self.ready();
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    try target.validate();
    if (target.retired or !std.meta.eql(target.interpretation.object, self.root.interpretation.object)) return error.InvalidTableInterpretation;
    const accepted = try Interpretations.accepted(&self.index, self.root.definitions, target.interpretation.revision) orelse return error.MissingTableInterpretation;
    if (!std.meta.eql(accepted.declaration, target) or accepted.next_lsn > self.root.next_lsn) return error.InvalidTableInterpretation;
    return .{ .accepted = accepted, .definition = try Declaration.load(allocator, self.objects, target) };
}

/// Freeze and validate a forward interpretation without reading rows or pinning
/// target data. CURRENT resolves once here; later calls use the returned target.
pub fn prepareProjection(self: *Self, allocator: std.mem.Allocator, source: Declaration.Stored, target: ?Declaration.Stored, guard: Guard) !AcceptedDefinition {
    var original = try self.inspectDefinition(allocator, source, guard);
    defer original.deinit();
    var destination = try self.inspectDefinition(allocator, target orelse self.root.declared(), guard);
    errdefer destination.deinit();
    var scratch = std.heap.ArenaAllocator.init(allocator);
    defer scratch.deinit();
    _ = try self.resolveSchemaProjection(scratch.allocator(), original.definition.schema.schema, destination.definition.schema.schema, destination.accepted);
    _ = try guard.acquire(guard.context);
    guard.release(guard.context);
    return destination;
}

fn physicalSchema(self: *Self, allocator: std.mem.Allocator, basis: Root, logical: f.TableSchema.Schema, revision: u64, owned: *?Declaration.Owned) !f.TableSchema.Schema {
    const mapping = try Interpretations.physical(&self.index, basis.physical_schemas, revision) orelse return error.MissingTableInterpretation;
    const stored = mapping.declaration;
    if (!std.meta.eql(stored.interpretation.object, basis.interpretation.object) or stored.interpretation.revision > basis.interpretation.revision or
        mapping.rows > basis.live_rows or revision > logical.revision) return error.InvalidTableInterpretation;
    if (revision == logical.revision) {
        if (!std.mem.eql(u8, &stored.schema_fingerprint, &try logical.fingerprint())) return error.InvalidTableInterpretation;
        return logical;
    }
    owned.* = try Declaration.load(allocator, self.objects, stored);
    if (owned.*.?.schema.schema.revision != revision) return error.InvalidTableInterpretation;
    return owned.*.?.schema.schema;
}

/// All output cells detach from physical buffers and ADD-time declarations.
/// Resolve at most one bounded directory path per absent logical column.
fn projectPhysicalRowInto(self: *Self, allocator: std.mem.Allocator, basis: Root, physical: f.TableSchema.Schema, logical: f.TableSchema.Schema, selected: f.TableProjection, row: f.TableRow.Row) !f.TableRow.Row {
    const a = allocator;
    var initials: [f.TableSchema.max_columns]f.TableSchemaProjection.Initial = undefined;
    var count: usize = 0;
    for (logical.columns) |column| {
        _ = physical.index(column.id) catch |err| {
            if (err != error.UnknownColumn) return err;
            const entry = try self.tree().get(basis.column_origins, try Interpretations.key(column.id)) orelse return error.MissingTableInterpretation;
            const stored = try Interpretations.decode(entry);
            if (!std.meta.eql(stored.interpretation.object, basis.interpretation.object) or stored.interpretation.revision > basis.interpretation.revision) return error.InvalidTableInterpretation;
            var origin = try Declaration.load(allocator, self.objects, stored);
            defer origin.deinit();
            const schema = origin.schema.schema;
            if (schema.revision <= physical.revision or schema.revision > logical.revision or column.id != schema.next_column - 1) return error.InvalidTableInterpretation;
            const initial = schema.columns[try schema.index(column.id)].initial();
            initials[count] = .{ .column = column.id, .value = try f.Types.Values.cloneValidated(a, initial) };
            count += 1;
            continue;
        };
    }
    const projection = try f.TableSchemaProjection.init(physical, logical, initials[0..count]);
    var logical_cells: [f.TableSchema.max_columns]f.Types.Values.Cell = undefined;
    const projected = try projection.row(row.cells, &logical_cells);
    const cells = try a.alloc(f.Types.Values.Cell, selected.len);
    for (selected.columns(), cells) |index, *cell| cell.* = try f.Types.Values.cloneValidated(a, projected[index]);
    return .{ .identity = row.identity, .cells = cells };
}

fn readRowWithColumns(self: *Self, allocator: std.mem.Allocator, basis: Root, schema: f.TableSchema.Schema, key: pages.Key, value: pages.Value, mode: ReadMode, selected: f.TableProjection) !OwnedRow {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    return switch (try self.readRowInto(arena.allocator(), basis, schema, key, value, mode, selected, false)) {
        .wal => |decoded| .{ .wal = .{ .value = .{ .descriptor = .{ .arena = arena, .type = decoded.value.field.type }, .field = decoded.value.field, .cell = decoded.value.cell }, .identity = decoded.identity } },
        .segment => |row| .{ .segment = .{ .arena = arena, .identity = row.identity, .cells = row.cells } },
        .projected => |row| blk: {
            // Scratch includes discarded physical values and declarations.
            // Only the selected logical cells belong to this point result.
            var output = std.heap.ArenaAllocator.init(allocator);
            errdefer output.deinit();
            const cells = try output.allocator().alloc(f.Types.Values.Cell, row.cells.len);
            for (row.cells, cells) |cell, *copy| copy.* = try f.Types.Values.cloneValidated(output.allocator(), cell);
            arena.deinit();
            break :blk .{ .segment = .{ .arena = output, .identity = row.identity, .cells = cells } };
        },
    };
}

const DecodedRow = union(enum) {
    wal: f.TableRow.DecodedInto,
    segment: f.TableRow.Row,
    projected: f.TableRow.Row,
    fn row(self: *const DecodedRow) f.TableRow.Row {
        return switch (self.*) {
            .wal => |*value| value.row(),
            .segment, .projected => |value| value,
        };
    }
};

/// Values belong to the caller's arena. Page readers may additionally borrow
/// verified cached segment payloads until their next read, then detach only
/// admitted rows. Temporary (uncached) groups always copy before release.
fn readRowInto(self: *Self, allocator: std.mem.Allocator, basis: Root, schema: f.TableSchema.Schema, key: pages.Key, value: pages.Value, mode: ReadMode, selected: f.TableProjection, borrow_segment: bool) !DecodedRow {
    try self.ready();
    try self.requireBasis(basis);
    if (!std.mem.eql(u8, &try schema.fingerprint(), &basis.schema_fingerprint)) return error.InvalidTableBasis;
    var columns: [f.TableSchema.max_columns]f.TableSchema.Column = undefined;
    const projected_schema = if (selected.len == schema.columns.len) schema else try selected.projectedSchema(schema, &columns);
    const locator = try r.Locator.decode(value);
    var physical: ?Declaration.Owned = null;
    defer if (physical) |*owned| owned.deinit();
    const physical_schema = try self.physicalSchema(allocator, basis, schema, locator.schema_revision, &physical);
    const mixed = physical_schema.revision != schema.revision;
    var physical_selected = selected;
    if (mixed) {
        physical_selected.len = @intCast(physical_schema.columns.len);
        for (physical_selected.indices[0..physical_selected.len], 0..) |*column, i| column.* = @intCast(i);
    }
    const result: DecodedRow = switch (locator.kind) {
        .wal => blk: {
            if (locator.lsn >= basis.next_lsn or locator.length > f.TableRow.max_bytes) return error.InvalidTableRowReference;
            var batch = try self.readHistoryFrame(locator.lsn);
            defer batch.deinit();
            if (batch.frames.len != 1 or batch.frames[0].header.lsn != locator.lsn) return error.TableHistoryMissing;
            const decoded = try r.decode(self.allocator, batch.frames[0].payload, locator.lsn);
            if (decoded.record.action != .mutation or (!std.meta.eql(decoded.record.root.interpretation.object, basis.interpretation.object) or !std.mem.eql(u8, &decoded.record.root.schema_fingerprint, &try physical_schema.fingerprint())) or
                locator.offset > decoded.rows.len or locator.length > decoded.rows.len - locator.offset) return error.InvalidTableRowReference;
            const bytes = decoded.rows[locator.offset..][0..locator.length];
            if (!std.mem.eql(u8, &r.hash(bytes), &locator.digest)) return error.InvalidTableRowReference;
            const full = try f.TableRow.decodeInto(allocator, physical_schema, bytes);
            if (!mixed and selected.len == schema.columns.len) break :blk .{ .wal = full };
            if (mixed) break :blk .{ .projected = try self.projectPhysicalRowInto(allocator, basis, physical_schema, schema, selected, full.row()) };
            const cells = try allocator.alloc(f.Types.Values.Cell, selected.len);
            for (selected.columns(), cells) |index, *cell| cell.* = try f.Types.Values.cloneValidated(allocator, full.row().cells[index]);
            break :blk .{ .projected = .{ .identity = full.identity, .cells = cells } };
        },
        .segment => blk: {
            var temporary: ?CachedSegment = null;
            defer if (temporary) |*segment| segment.deinit(self.allocator);
            const segment = try self.loadSegment(locator, &temporary);
            const footer = &segment.reader.footer;
            if (footer.object_id != physical_schema.object or footer.schema_revision != physical_schema.revision or
                !std.mem.eql(u8, &footer.layout_fingerprint, &try physical_schema.layoutFingerprint())) return error.TableSchemaChanged;
            if (footer.segment_id != locator.lsn or locator.offset >= footer.pk_index.len or footer.pk_index[locator.offset].global_row_offset != locator.offset) return error.InvalidTableRowReference;
            const entry = footer.pk_index[locator.offset];
            if (!std.mem.eql(u8, segment.projection.columns(), physical_selected.columns())) {
                if (segment.decoded) |*group| group.deinit();
                if (segment.encoded) |*encoded| encoded.deinit();
                segment.decoded = null;
                segment.encoded = null;
                segment.projection = physical_selected;
            }
            if (segment.decoded) |*group| if (group.view().index != entry.row_group or group.view().rowIndex(entry.row_in_group) == null or (mode == .group and group.view().rows != null)) {
                group.deinit();
                segment.decoded = null;
            };
            if (segment.encoded) |*encoded| if (encoded.index != entry.row_group) {
                encoded.deinit();
                segment.encoded = null;
            };
            if (segment.decoded == null) {
                var projection: [128]usize = undefined;
                for (projection[0..physical_selected.len], physical_selected.columns()) |*slot, index| slot.* = index;
                var source: SegmentSource = .{ .owner = self, .locator = locator };
                if (mode == .point) {
                    if (segment.encoded == null) segment.encoded = try segment.reader.encodedGroup(self.allocator, source.source(), physical_schema, entry.row_group, projection[0..physical_selected.len], f.TSeg.max_segment_bytes);
                    const decoded = try segment.encoded.?.select(self.allocator, physical_schema, &.{entry.row_in_group}, self.options.segment_decode_bytes);
                    segment.decoded = .{ .owned = decoded };
                } else {
                    // Scans reuse verified plain payloads and bounded decoded
                    // metadata across adjacent rows; outputs detach below.
                    if (segment.encoded) |*encoded| encoded.deinit();
                    segment.encoded = null;
                    const buffered = try segment.reader.bufferedGroup(self.allocator, source.source(), physical_schema, entry.row_group, projection[0..physical_selected.len], f.TSeg.max_segment_bytes, self.options.segment_decode_bytes);
                    segment.decoded = .{ .buffered = buffered };
                }
                self.row_groups_decoded +|= 1;
            }
            const cells = try allocator.alloc(f.Types.Values.Cell, physical_selected.len);
            const group = segment.decoded.?.view();
            const row_index = group.rowIndex(entry.row_in_group) orelse return error.InvalidTableRowReference;
            for (group.columns, cells) |column, *cell| {
                if (row_index >= column.len()) return error.InvalidTableRowReference;
                cell.* = if (borrow_segment and temporary == null) column.cell(row_index) else try f.Types.Values.cloneValidated(allocator, column.cell(row_index));
            }
            if (mixed) {
                break :blk .{ .projected = try self.projectPhysicalRowInto(allocator, basis, physical_schema, schema, selected, .{ .identity = entry.identity, .cells = cells }) };
            }
            break :blk .{ .segment = .{ .identity = entry.identity, .cells = cells } };
        },
    };
    var actual: [f.Collation.max_sort_key_bytes]u8 = undefined;
    if (!std.meta.eql(key, try r.rowKey(try result.row().storageKey(projected_schema, &actual)))) return error.InvalidTableRowReference;
    return result;
}

fn segmentKey(digest: [32]u8, buffer: *[96]u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, "table-segments/{x}.tseg", .{&digest});
}

const CachedSegment = struct {
    digest: [32]u8,
    length: u32,
    reader: f.TSegReader,
    decoded: ?union(enum) {
        owned: f.TSegReader.Group,
        buffered: f.TSegReader.BufferedGroup,
        pub fn view(group: *@This()) *f.TSegReader.Group {
            return switch (group.*) {
                .owned => |*value| value,
                .buffered => |*value| &value.decoded,
            };
        }
        fn deinit(group: *@This()) void {
            switch (group.*) {
                inline else => |*value| value.deinit(),
            }
            group.* = undefined;
        }
    } = null,
    encoded: ?f.TSegReader.EncodedGroup = null,
    decisions: ?struct { plan: [32]u8, value: f.TSegReader.Decisions } = null,
    projection: f.TableProjection = .{},
    fn deinit(self: *CachedSegment, _: std.mem.Allocator) void {
        if (self.decoded) |*group| group.deinit();
        if (self.encoded) |*group| group.deinit();
        if (self.decisions) |*value| value.value.deinit();
        self.reader.deinit();
    }
};

fn loadSegment(self: *Self, locator: r.Locator, temporary: *?CachedSegment) !*CachedSegment {
    if (self.segment_cache) |*cached| {
        if (std.mem.eql(u8, &cached.digest, &locator.digest) and cached.length == locator.length) return cached;
        cached.deinit(self.allocator);
        self.segment_cache = null;
    }
    if (locator.length == 0 or locator.length > f.TSeg.max_segment_bytes) return error.InvalidTableRowReference;
    var source: SegmentSource = .{ .owner = self, .locator = locator };
    try source.verify();
    var reader = try f.TSegReader.open(self.allocator, source.source(), locator.length, f.TSeg.max_segment_bytes);
    errdefer reader.deinit();
    if (reader.footer.total_rows > max_changes) return error.InvalidTableSegment;
    const segment: CachedSegment = .{ .digest = locator.digest, .length = locator.length, .reader = reader };
    self.segment_reads +|= 1;
    if (locator.length <= self.options.segment_cache_bytes) {
        self.segment_cache = segment;
        return &self.segment_cache.?;
    }
    temporary.* = segment;
    return &temporary.*.?;
}

const SegmentSource = struct {
    owner: *Self,
    locator: r.Locator,
    fn source(self: *SegmentSource) f.TSegReader.Source {
        return .{ .context = self, .read = read };
    }
    fn verify(self: *SegmentSource) !void {
        var name: [96]u8 = undefined;
        const metadata = try self.owner.objects.head(try segmentKey(self.locator.digest, &name)) orelse return error.TableSegmentMissing;
        if (metadata.size != self.locator.length or !std.mem.eql(u8, &metadata.sha256, &self.locator.digest)) return error.InvalidTableRowReference;
    }
    fn read(context: *anyopaque, offset: u64, out: []u8) !void {
        const self: *SegmentSource = @ptrCast(@alignCast(context));
        if (offset > self.locator.length or out.len > self.locator.length - offset) return error.InvalidTableRowReference;
        var name: [96]u8 = undefined;
        const bytes = try self.owner.objects.getRange(try segmentKey(self.locator.digest, &name), offset, @intCast(out.len), out);
        if (bytes.len != out.len) return error.InvalidTableRowReference;
        if (bytes.ptr != out.ptr) @memcpy(out, bytes);
        self.owner.segment_range_reads +|= 1;
        self.owner.segment_bytes_read +|= out.len;
    }
};

fn stageSegment(self: *Self, allocator: std.mem.Allocator, schema: f.TableSchema.Schema, segment_id: u64, rows: []const f.TableRow.Row) !struct { content: d.Content, footer: f.TSeg.Footer } {
    // Reserve one page initially. Small private statements must not reserve the
    // maximum segment size before any bytes are encoded. Growth stays inside
    // the same build allocator and the existing absolute segment bound.
    var buffer = try allocator.alloc(u8, @min(64 * 1024, f.TSeg.max_segment_bytes));
    defer allocator.free(buffer);
    const bytes = while (true) {
        const encoded = f.TSeg.writeSegment(allocator, schema, rows, .{ .segment_id = segment_id, .rows_per_group = self.options.segment_rows_per_group }, buffer) catch |err| switch (err) {
            error.BufferTooSmall, error.WriteFailed => {
                if (buffer.len == f.TSeg.max_segment_bytes) return err;
                buffer = try allocator.realloc(buffer, @min(buffer.len * 2, f.TSeg.max_segment_bytes));
                continue;
            },
            else => return err,
        };
        break encoded;
    };
    const digest = r.hash(bytes);
    var name: [96]u8 = undefined;
    const metadata = try self.index.stageObject(try segmentKey(digest, &name), bytes, digest);
    if (metadata.size != bytes.len or !std.mem.eql(u8, &metadata.sha256, &digest)) return error.InvalidTableSegment;
    return .{ .content = .{ .bytes = bytes.len, .sha256 = digest }, .footer = try f.TSeg.readFooter(allocator, bytes) };
}

/// Flush at most one bounded group of accepted WAL rows. The accepted row index
/// itself is the paged manifest; replacing locators publishes no logical change.
pub fn flush(self: *Self, guard: Guard) !usize {
    return self.flushThrough(self.root.next_lsn, guard);
}

/// The exclusive acceptance cut is fixed by the caller. Later writes, including
/// replacements of older rows, cannot extend this physical-work obligation.
/// Historical pins retain their own WAL dependencies after current rows move.
pub fn flushThrough(self: *Self, through: u64, guard: Guard) !usize {
    return self.flushThroughRows(through, max_changes, guard);
}

/// Bound one scheduler turn separately from the threshold selecting a Table.
/// Partial work retains the same fixed cut; subsequent units rediscover the
/// remaining current WAL rows from accepted locators.
pub fn flushThroughRows(self: *Self, through: u64, rows: usize, guard: Guard) !usize {
    try self.ready();
    if (through > self.root.next_lsn) return error.InvalidTableBasis;
    if (rows == 0 or rows > max_changes) return error.InvalidTableFlushBudget;
    var memory: f.MemoryBudget = .{ .parent = self.allocator, .limit = self.options.build_resident_bytes };
    defer self.build_resident_peak = memory.peak;
    return self.flushWithinBudget(memory.allocator(), through, rows, guard) catch |err| return buildFailure(&memory, err);
}

pub const PendingRows = struct {
    rows: u64 = 0,
    bytes: u64 = 0,
    /// A lower bound is never presented as an exact pending count.
    complete: bool = true,
    /// Physical WAL record containing the oldest current row, not a history
    /// floor or the oldest row retained by a historical reader.
    oldest_lsn: ?u64 = null,
};

/// Read only the bounded manifest prefix; no row decoding, staging or work
/// request occurs. The owner serializes this observation with Table publication.
pub fn pendingRows(self: *Self, limit: usize, guard: Guard) !PendingRows {
    try self.ready();
    if (limit == 0 or limit > max_changes) return error.InvalidTableReadBudget;
    {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
    }
    var result: PendingRows = .{};
    var after: ?pages.Key = null;
    observe: while (true) {
        const batch = try self.scan(self.root, after);
        for (batch.entries) |slot| if (slot) |entry| {
            const locator = try r.Locator.decode(entry.value);
            if (locator.kind != .wal) break :observe;
            if (result.rows == limit) {
                result.complete = false;
                break :observe;
            }
            if (result.oldest_lsn == null) result.oldest_lsn = locator.lsn;
            result.rows += 1;
            result.bytes = try std.math.add(u64, result.bytes, locator.length);
        };
        after = batch.next orelse break;
    }
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    return result;
}

fn flushWithinBudget(self: *Self, allocator: std.mem.Allocator, through: u64, row_limit: usize, guard: Guard) !usize {
    try self.ready();
    if (self.root.retired) return error.TableRetired;
    {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
    }
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rows: std.ArrayList(f.TableRow.Row) = .empty;
    var bytes: usize = 0;
    var after: ?pages.Key = null;
    find: while (rows.items.len < row_limit) {
        const batch = try self.scan(self.root, after);
        for (batch.entries) |slot| if (slot) |entry| {
            const locator = try r.Locator.decode(entry.value);
            // WAL locators sort before segment locators. Once this boundary is
            // reached there is no unflushed work later in the durable directory.
            if (locator.kind != .wal or locator.lsn >= through) break :find;
            if (locator.length > max_row_bytes - bytes or rows.items.len == row_limit) break :find;
            const row = try self.readRow(a, self.root, entry.key, entry.value);
            try rows.append(a, row.row());
            bytes += locator.length;
        };
        after = batch.next orelse break;
    }
    if (rows.items.len == 0) return 0;
    try self.publishSegmentRows(a, rows.items, false, guard);
    return rows.items.len;
}

fn publishSegmentRows(self: *Self, allocator: std.mem.Allocator, rows: []const f.TableRow.Row, compaction: bool, guard: Guard) !void {
    var tree_batch: TreeStore.Batch = .{};
    try self.index.beginBatch(self.options.index_work_bytes, &tree_batch);
    defer self.index.end();
    var next = self.root;
    const segment = try self.stageSegment(allocator, self.declaration.schema.schema, next.next_segment, rows);
    next.next_segment = try std.math.add(u64, next.next_segment, 1);
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    var offset: usize = 0;
    while (offset < segment.footer.pk_index.len) {
        const count = @min(pages.mutation_batch, segment.footer.pk_index.len - offset);
        var changes: [pages.mutation_batch]pages.Mutation = undefined;
        var keys: [pages.mutation_batch]pages.Key = undefined;
        var locators: [pages.mutation_batch]r.Locator = undefined;
        var schemas: SchemaCounts = .{};
        for (segment.footer.pk_index[offset..][0..count], 0..) |entry, i| {
            locators[i] = .{ .kind = .segment, .schema_revision = segment.footer.schema_revision, .lsn = segment.footer.segment_id, .offset = entry.global_row_offset, .length = @intCast(segment.content.bytes), .digest = segment.content.sha256 };
            keys[i] = try r.rowKey(entry.pk_sort_key);
            const previous = try r.Locator.decode(try self.tree().get(next.rows, keys[i]) orelse return error.InvalidTableRowReference);
            try schemas.add(previous.schema_revision, -1);
            try schemas.add(locators[i].schema_revision, 1);
            changes[i] = .{ .key = try previous.scanKey(), .value = null };
        }
        try schemas.apply(self, &next);
        next.scan_rows = try self.tree().mutate(next.scan_rows, changes[0..count]);
        for (0..count) |i| changes[i] = .{ .key = keys[i], .value = try locators[i].encode() };
        next.rows = try self.tree().mutate(next.rows, changes[0..count]);
        for (0..count) |i| changes[i] = .{ .key = try locators[i].scanKey(), .value = try locators[i].scanValue(keys[i]) };
        next.scan_rows = try self.tree().mutate(next.scan_rows, changes[0..count]);
        offset += count;
    }
    try self.publish(.{ .definition = p.Growth.current_definition, .client = null, .previous = self.chain, .root = next, .action = if (compaction) .compaction else .checkpoint }, &.{}, guard);
    try self.reply();
}

pub const CompactionLimits = struct {
    rows: usize = max_changes,
    encoded_bytes: usize = max_row_bytes,
    /// Private row/encoder/build allocations, separate from configured reader
    /// caches, index staging work and provider buffers.
    resident_bytes: usize = 64 * 1024 * 1024,
    fn validate(self: CompactionLimits) !void {
        if (self.rows == 0 or self.rows > max_changes or self.encoded_bytes == 0 or
            self.encoded_bytes > max_row_bytes or self.resident_bytes == 0) return error.InvalidTableCompactionBudget;
    }
};
pub const CompactionProgress = struct {
    before_segment: u64,
    rows: usize,
    input_segments: usize,
    encoded_bytes: usize,
    resident_peak: usize,
    complete: bool,
};

/// Rewrite live rows from segments below a fixed, previously observed
/// next_segment. New output sorts above that boundary, so the accepted row
/// locators themselves are resumable progress after a lost reply/restart.
/// The caller retains the same boundary until complete; no history expires.
pub fn compact(self: *Self, before_segment: u64, limits: CompactionLimits, guard: Guard) !CompactionProgress {
    try self.ready();
    try limits.validate();
    if (before_segment == 0 or before_segment > self.root.next_segment) return error.InvalidTableBasis;
    if (self.root.retired) return error.TableRetired;
    {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
    }
    var memory: f.MemoryBudget = .{ .parent = self.allocator, .limit = limits.resident_bytes };
    return self.compactBounded(0, before_segment, false, limits, &memory, guard) catch |err| {
        return if (err == error.OutOfMemory and memory.exhausted) error.TableCompactionBudget else err;
    };
}

fn compactBounded(self: *Self, after_segment: u64, before_segment: u64, whole_inputs: bool, limits: CompactionLimits, memory: *f.MemoryBudget, guard: Guard) !CompactionProgress {
    const ordinary_log = self.log;
    const ordinary_objects = self.objects;
    const ordinary_store = self.index.store;
    defer {
        self.log = ordinary_log;
        self.objects = ordinary_objects;
        self.index.store = ordinary_store;
    }
    if (self.options.control) |control| {
        self.log = control.log;
        self.objects = control.objects;
        self.index.store = control.objects;
    }
    // A strict prefix of every segment locator skips all WAL locators with one
    // paged seek, independently of unflushed backlog size.
    const first = try segmentScanStart(after_segment);
    const initial = try self.scan(self.root, first);
    if (initial.entries[0] == null or (try r.Locator.decode(initial.entries[0].?.value)).lsn >= before_segment) {
        return .{ .before_segment = before_segment, .rows = 0, .input_segments = 0, .encoded_bytes = 0, .resident_peak = 0, .complete = true };
    }
    const bounded = memory.allocator();
    var arena = std.heap.ArenaAllocator.init(bounded);
    defer arena.deinit();
    var scratch = std.heap.ArenaAllocator.init(bounded);
    defer scratch.deinit();
    const a = arena.allocator();
    const encoded = try bounded.alloc(u8, max_row_bytes);
    defer bounded.free(encoded);
    var rows: std.ArrayList(f.TableRow.Row) = .empty;
    var bytes: usize = 0;
    var segments: usize = 0;
    var last_segment: ?u64 = null;
    var after: ?pages.Key = first;
    find: while (rows.items.len < limits.rows) {
        const batch = try self.scan(self.root, after);
        for (batch.entries) |slot| if (slot) |entry| {
            if (rows.items.len == limits.rows) break :find;
            const locator = try r.Locator.decode(entry.value);
            if (locator.kind != .segment) return error.InvalidTableRowReference;
            if (locator.lsn >= before_segment) break :find;
            _ = scratch.reset(.retain_capacity);
            var owned = try self.readRow(scratch.allocator(), self.root, entry.key, entry.value);
            defer owned.deinit();
            const row = owned.row();
            const length = (try row.encode(self.declaration.schema.schema, encoded)).len;
            if (length > limits.encoded_bytes - bytes) break :find;
            const cells = try a.alloc(f.Types.Values.Cell, row.cells.len);
            for (row.cells, cells) |cell, *copy| copy.* = try f.Types.Values.cloneValidated(a, cell);
            try rows.append(a, .{ .identity = row.identity, .cells = cells });
            bytes += length;
            if (last_segment == null or last_segment.? != locator.lsn) segments += 1;
            last_segment = locator.lsn;
            after = try locator.scanKey();
        };
        if (batch.next == null) break;
    }
    // One bounded metadata lookahead, before acceptance, identifies whether
    // this batch exhausts the fixed segment boundary without decoding a row.
    const remaining = try self.scan(self.root, after);
    const complete = if (remaining.entries[0]) |entry| (try r.Locator.decode(entry.value)).lsn >= before_segment else true;
    // Automatic selection never turns a row/byte bound into fragmentation.
    // No staging or append has happened; the caller can retain the first input.
    if (whole_inputs and !complete)
        return .{ .before_segment = before_segment, .rows = 0, .input_segments = 0, .encoded_bytes = bytes, .resident_peak = memory.peak, .complete = false };
    if (rows.items.len == 0) {
        if (!complete) return error.TableCompactionBudget;
        return .{ .before_segment = before_segment, .rows = 0, .input_segments = 0, .encoded_bytes = 0, .resident_peak = memory.peak, .complete = true };
    }
    try self.publishSegmentRows(a, rows.items, true, guard);
    return .{ .before_segment = before_segment, .rows = rows.items.len, .input_segments = segments, .encoded_bytes = bytes, .resident_peak = memory.peak, .complete = complete };
}

pub const ArchiveProgress = struct {
    through: d.Position,
    frames: u8,
    encoded_bytes: usize,
    complete: bool,
};

fn requireMaintenanceProgress(self: *Self, before: Root, record: r.Record) !void {
    if (record.action != .maintenance) return;
    const action = record.action.maintenance;
    if (action != .complete_compaction and action != .skip_compaction) return;
    if (before.retired and action == .complete_compaction) return;
    const target = before.maintenance.compaction_target orelse return error.InvalidTableMaintenance;
    const remaining = try self.scanDirectory(before, try segmentScanStart(target.after_segment));
    if (action == .skip_compaction) {
        const entry = remaining.entries[0] orelse return error.InvalidTableMaintenance;
        const locator = try r.Locator.decode(entry.value);
        if (locator.kind != .segment or locator.lsn != action.skip_compaction) return error.InvalidTableMaintenance;
        return;
    }
    if (remaining.entries[0]) |entry| {
        const locator = try r.Locator.decode(entry.value);
        if (locator.kind != .segment or locator.lsn < target.before_segment) return error.InvalidTableMaintenance;
    }
}

/// A strict prefix of the next segment's row keys also skips every WAL row.
fn segmentScanStart(after_segment: u64) !pages.Key {
    var bytes: [9]u8 = undefined;
    bytes[0] = 2;
    std.mem.writeInt(u64, bytes[1..9], try std.math.add(u64, after_segment, 1), .big);
    return pages.Key.init(&bytes);
}

const CompactionCandidate = struct { locator: r.Locator, rows: usize, complete: bool };

/// Count at most max_rows + 1 locators with one directory page of lookahead;
/// never decode input rows to select work.
/// An oversized input is skipped by its ordered segment prefix, not by scanning
/// all of its rows. Every call retains only one candidate and one directory page.
fn compactionCandidate(self: *Self, after_segment: u64, before_segment: u64, max_rows: usize) !?CompactionCandidate {
    var after = try segmentScanStart(after_segment);
    var candidate: ?CompactionCandidate = null;
    while (true) {
        const batch = try self.scan(self.root, after);
        for (batch.entries) |slot| if (slot != null) {
            self.compaction_metadata_rows +|= 1;
        };
        for (batch.entries) |slot| if (slot) |entry| {
            const locator = try r.Locator.decode(entry.value);
            if (locator.kind != .segment) return error.InvalidTableRowReference;
            if (candidate == null) {
                if (locator.lsn >= before_segment) return null;
                candidate = .{ .locator = locator, .rows = 0, .complete = true };
            }
            const selected = &candidate.?;
            if (locator.lsn != selected.locator.lsn) return candidate;
            if (locator.length != selected.locator.length or locator.schema_revision != selected.locator.schema_revision or
                !std.mem.eql(u8, &locator.digest, &selected.locator.digest)) return error.InvalidTableRowReference;
            selected.rows += 1;
            if (selected.rows > max_rows) {
                selected.complete = false;
                return candidate;
            }
            after = try locator.scanKey();
        };
        if (batch.next == null) return candidate;
    }
}

fn compactionSparse(self: *Self, candidate: CompactionCandidate) !bool {
    var temporary: ?CachedSegment = null;
    defer if (temporary) |*segment| segment.deinit(self.allocator);
    const segment = try self.loadSegment(candidate.locator, &temporary);
    const footer = segment.reader.footer;
    if (footer.segment_id != candidate.locator.lsn or candidate.rows > footer.total_rows) return error.InvalidTableRowReference;
    return candidate.rows <= footer.total_rows / 2;
}

fn publishMaintenance(self: *Self, action: @import("TableMaintenanceState.zig").Action, guard: Guard) !void {
    const ordinary_log = self.log;
    defer self.log = ordinary_log;
    if (self.options.control) |control| self.log = control.log;
    var next = self.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    try self.publish(.{ .definition = p.Growth.current_definition, .client = null, .previous = self.chain, .root = next, .action = .{ .maintenance = action } }, &.{}, guard);
    try self.reply();
}

/// Accept or advance one fixed archive/checkpoint target. Each call publishes at
/// most one record; a lost reply is resolved by recovering the accepted root.
/// Bookkeeping alone never starts another pass after a finite workload settles.
pub fn archiveMaintenanceUnit(self: *Self, limits: Archive.Limits, guard: Guard) !bool {
    try self.ready();
    try limits.validate();
    {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
    }
    const target = self.root.maintenance.archive_target orelse {
        if (self.root.maintenance.archive_source_lsn <= self.root.maintenance.archived_source_lsn) return false;
        try self.publishMaintenance(.begin_archive, guard);
        return true;
    };
    if (self.root.archive.through < target.through_lsn) {
        _ = try self.archive(.{ .partition = self.root.partition, .next_lsn = target.through_lsn }, limits, guard);
        return true;
    }
    const checkpoint_lsn = target.checkpoint_lsn orelse return error.InvalidTableMaintenance;
    if (self.root.recovery == null or self.root.recovery.?.next_lsn < checkpoint_lsn) {
        _ = try self.checkpoint(.{ .partition = self.root.partition, .next_lsn = checkpoint_lsn }, guard);
        return true;
    }
    try self.publishMaintenance(.complete_archive, guard);
    return true;
}

/// Accept or advance one fixed segment boundary. Later foreground writes can
/// select another pass after this one completes; compaction output cannot.
/// Retirement closes unfinished compaction without relocating retained rows.
pub fn compactionMaintenanceUnit(self: *Self, limits: CompactionLimits, guard: Guard) !bool {
    try self.ready();
    try limits.validate();
    {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
    }
    const target = self.root.maintenance.compaction_target orelse {
        if (self.root.retired or self.root.next_segment <= 1 or
            self.root.maintenance.compaction_source_lsn <= self.root.maintenance.compacted_source_lsn) return false;
        try self.publishMaintenance(.begin_compaction, guard);
        return true;
    };
    if (!self.root.retired) work: {
        const first = try self.compactionCandidate(target.after_segment, target.before_segment, limits.rows) orelse break :work;
        var before_segment: ?u64 = null;
        if (first.complete) {
            if (try self.compactionSparse(first)) {
                before_segment = first.locator.lsn + 1;
            } else if (first.rows < limits.rows) {
                if (try self.compactionCandidate(first.locator.lsn, target.before_segment, limits.rows - first.rows)) |second| {
                    if (second.complete) before_segment = second.locator.lsn + 1;
                }
            }
        }
        if (before_segment) |end| {
            var memory: f.MemoryBudget = .{ .parent = self.allocator, .limit = limits.resident_bytes };
            const progress = self.compactBounded(target.after_segment, end, true, limits, &memory, guard) catch |err| {
                return if (err == error.OutOfMemory and memory.exhausted) error.TableCompactionBudget else err;
            };
            if (progress.rows != 0) return true;
        }
        try self.publishMaintenance(.{ .skip_compaction = first.locator.lsn }, guard);
        return true;
    }
    try self.publishMaintenance(.complete_compaction, guard);
    return true;
}

/// Copy a bounded prefix towards a fixed accepted frontier. Publication changes
/// physical placement only; receipts, history and row identities remain exact.
pub fn archive(self: *Self, through: d.Position, limits: Archive.Limits, guard: Guard) !ArchiveProgress {
    try self.ready();
    try limits.validate();
    if (through.partition != self.root.partition or through.next_lsn > self.root.next_lsn) return error.InvalidTableBasis;
    {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
    }
    var result: ArchiveProgress = .{ .through = .{ .partition = self.root.partition, .next_lsn = self.root.archive.through }, .frames = 0, .encoded_bytes = 0, .complete = self.root.archive.through >= through.next_lsn };
    if (result.complete) return result;
    const ordinary_log = self.log;
    const ordinary_store = self.index.store;
    defer {
        self.log = ordinary_log;
        self.index.store = ordinary_store;
    }
    if (self.options.control) |control| {
        self.log = control.log;
        self.index.store = control.objects;
    }
    var tree_batch: TreeStore.Batch = .{};
    try self.index.beginBatch(self.options.index_work_bytes, &tree_batch);
    defer self.index.end();
    var next = self.root;
    while (next.archive.through < through.next_lsn and result.frames < limits.frames) {
        var batch = try self.log.read(self.allocator, self.root.partition, next.archive.through, 1);
        defer batch.deinit();
        if (batch.frames.len != 1 or batch.frames[0].header.partition_id != self.root.partition or
            batch.frames[0].header.lsn != next.archive.through) return error.TableHistoryMissing;
        const frame = batch.frames[0];
        if (frame.payload.len > Log.max_payload_bytes) return error.InvalidTableHistory;
        const size = Log.alignedFrameSize(frame.payload.len);
        if (size > limits.encoded_bytes - result.encoded_bytes) break;
        const value = try Archive.stage(self.allocator, self.index.store, frame);
        next.archive.directory = try self.tree().put(next.archive.directory, try Archive.key(next.archive.through), value);
        next.archive.through += 1;
        result.frames += 1;
        result.encoded_bytes += size;
    }
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    try self.publish(.{ .definition = p.Growth.current_definition, .client = null, .previous = self.chain, .root = next, .action = .archive }, &.{}, guard);
    try self.reply();
    result.through.next_lsn = next.archive.through;
    result.complete = next.archive.through >= through.next_lsn;
    return result;
}

/// Publish a verified recovery baseline covering at least the requested cut.
/// Retry the same cut after an uncertain reply; accepted coverage avoids another
/// append. This changes neither logical retention nor physical trim authority.
pub fn checkpoint(self: *Self, through: d.Position, guard: Guard) !Recovery.Reference {
    try self.ready();
    if (through.partition != self.root.partition or through.next_lsn == 0 or
        through.next_lsn > self.root.next_lsn) return error.InvalidTableBasis;
    {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
    }
    if (self.root.recovery) |reference| if (reference.next_lsn >= through.next_lsn) return reference;
    const ordinary_log = self.log;
    defer self.log = ordinary_log;
    const objects = if (self.options.control) |control| control.objects else self.objects;
    if (self.options.control) |control| self.log = control.log;
    const reference = try Recovery.stage(objects, .{ .root = self.root, .chain = self.chain });
    var next = self.root;
    next.recovery = reference;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    try self.publish(.{ .definition = p.Growth.current_definition, .client = null, .previous = self.chain, .root = next, .action = .recovery }, &.{}, guard);
    try self.reply();
    return reference;
}

/// Resume removal of WAL files covered by the accepted immutable archive. The
/// last acceptance record always remains in WAL, including after interruption.
pub fn trimArchived(self: *Self, guard: Guard) !u64 {
    try self.ready();
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    const through = self.root.archive.through;
    if (through == 0) return 0;
    self.log.trim(self.root.partition, through) catch |err| {
        self.recovery_required = true;
        return err;
    };
    return through;
}

/// Explicit one-off opt-in to a logical history floor. The caller supplies a
/// maintenance-authorized guard; neither quota pressure nor physical trimming
/// invokes this operation. Complete archive and recovery coverage must precede
/// expiry. Snapshot values, pending work and original receipts remain retained.
pub fn expireHistory(self: *Self, through: d.Position, guard: Guard) !d.Position {
    try self.ready();
    try through.validate();
    if (through.partition != self.root.partition or through.next_lsn > self.root.next_lsn) return error.InvalidTableBasis;
    {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
    }
    if (through.next_lsn <= self.root.history_floor) return .{ .partition = self.root.partition, .next_lsn = self.root.history_floor };
    if (through.next_lsn > self.root.archive.through or self.root.recovery == null or
        through.next_lsn > self.root.recovery.?.next_lsn) return error.TableHistoryCoverageRequired;
    if (try self.oldestHistoryLease(self.root)) |oldest| if (through.next_lsn > oldest) return error.TableHistoryPinned;
    const ordinary_log = self.log;
    defer self.log = ordinary_log;
    if (self.options.control) |control| self.log = control.log;
    var next = self.root;
    next.history_floor = through.next_lsn;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    try self.publish(.{ .definition = p.Growth.current_definition, .client = null, .previous = self.chain, .root = next, .action = .history_floor }, &.{}, guard);
    try self.reply();
    return .{ .partition = next.partition, .next_lsn = next.history_floor };
}

fn oldestHistoryLease(self: *Self, basis: Root) !?u64 {
    const first = (try self.tree().scan(basis.history_pins, null)).entries[0] orelse return null;
    const identity = try Snapshot.historyOwner(basis.interpretation.object.scope, first.key);
    const pin_value = try Snapshot.Pin.decode(first.value);
    if (pin_value.released or identity.next_lsn > basis.next_lsn or identity.next_lsn < basis.history_floor) return error.InvalidTablePin;
    const original = try self.tree().get(basis.pins, try r.operationKey(identity.owner)) orelse return error.InvalidTablePin;
    if (!std.meta.eql(original, first.value)) return error.InvalidTablePin;
    var frozen = try Snapshot.load(self.allocator, self.objects, .{ .owner = identity.owner, .content = pin_value.content });
    defer frozen.deinit();
    if (frozen.retention != .history or frozen.root.partition != basis.partition or
        frozen.root.next_lsn != identity.next_lsn or !std.meta.eql(frozen.root.interpretation.object, basis.interpretation.object)) return error.InvalidTablePin;
    return identity.next_lsn;
}

fn requireHistoryRetentionTransition(self: *Self, before: Root, record: r.Record) !void {
    switch (record.action) {
        .pin_copy => |value| {
            if (try self.tree().get(before.pins, try r.operationKey(value.owner)) != null) return error.InvalidTablePin;
            const original = try self.tree().get(before.pins, try r.operationKey(value.source.owner)) orelse return error.InvalidTablePin;
            if (!std.meta.eql(original, try (Snapshot.Pin{ .content = value.source.content }).encode())) return error.InvalidTablePin;
            const published = try self.tree().get(record.root.pins, try r.operationKey(value.owner)) orelse return error.InvalidTablePin;
            if (!std.meta.eql(published, try (Snapshot.Pin{ .content = value.basis }).encode())) return error.InvalidTablePin;
            var source = try Snapshot.load(self.allocator, self.objects, value.source);
            defer source.deinit();
            var copied = try Snapshot.load(self.allocator, self.objects, .{ .owner = value.owner, .content = value.basis });
            defer copied.deinit();
            if (copied.retention != .snapshot or !std.meta.eql(copied.copied_from, value.source) or
                !std.meta.eql(source.root, copied.root)) return error.InvalidTablePin;
        },
        .history_floor => {
            if (try self.oldestHistoryLease(before)) |oldest| if (record.root.history_floor > oldest) return error.InvalidTableHistory;
        },
        inline .pin, .release => |value| {
            const after_pin = try self.tree().get(record.root.pins, try r.operationKey(value.owner)) orelse return error.InvalidTablePin;
            const expected = try (Snapshot.Pin{ .content = value.basis, .released = record.action == .release }).encode();
            if (!std.meta.eql(after_pin, expected)) return error.InvalidTablePin;
            var frozen = if (self.recovery_required)
                try Snapshot.load(self.allocator, self.objects, .{ .owner = value.owner, .content = value.basis })
            else
                try self.loadSnapshot(self.allocator, .{ .owner = value.owner, .content = value.basis });
            defer frozen.deinit();
            if (record.action == .pin and frozen.copied_from != null) return error.InvalidTablePin;
            if (frozen.retention == .snapshot) {
                if (!std.meta.eql(before.history_pins, record.root.history_pins)) return error.InvalidTablePin;
                return;
            }
            const key = try Snapshot.historyKey(value.owner, frozen.root.next_lsn);
            const earlier = try self.tree().get(before.history_pins, key);
            const later = try self.tree().get(record.root.history_pins, key);
            if (record.action == .pin) {
                if (earlier != null or later == null or !std.meta.eql(later.?, expected) or frozen.root.next_lsn != before.next_lsn) return error.InvalidTablePin;
            } else {
                const live = try (Snapshot.Pin{ .content = value.basis }).encode();
                if (earlier == null or later != null or !std.meta.eql(earlier.?, live)) return error.InvalidTablePin;
            }
        },
        else => {},
    }
}

/// Capture exactly the requested accepted frontier, including unflushed rows.
/// Complete logical history remains retained in WAL or accepted archives. Pin
/// ownership and release are durable; releasing a pin does not delete objects.
pub fn pin(self: *Self, owner: d.Operation, expected: d.Position, guard: Guard) !SnapshotHandle {
    return self.retain(owner, expected, .snapshot, guard);
}

/// Explicit retention of the original root and its logical successors. This
/// does not advance a computation or grant rights to read future history.
pub fn retainHistory(self: *Self, owner: d.Operation, expected: d.Position, guard: Guard) !SnapshotHandle {
    return self.retain(owner, expected, .history, guard);
}

fn loadSnapshot(self: *Self, allocator: std.mem.Allocator, handle: SnapshotHandle) !SnapshotDefinition {
    if (self.snapshot_cache) |cached| {
        if (std.meta.eql(cached.handle, handle) and std.meta.eql(cached.root.declared(), self.root.declared())) {
            return .{ .owner = handle.owner, .retention = cached.retention, .root = cached.root, .schema = try self.declaration.schema.schema.clone(allocator), .copied_from = cached.copied_from };
        }
    }
    const frozen = try Snapshot.load(allocator, self.objects, handle);
    self.snapshot_cache = .{ .handle = handle, .retention = frozen.retention, .root = frozen.root, .copied_from = frozen.copied_from };
    return frozen;
}

fn retain(self: *Self, owner: d.Operation, expected: d.Position, retention: Retention, guard: Guard) !SnapshotHandle {
    try self.ready();
    try self.scope(owner);
    {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
        if (try self.tree().get(self.root.pins, try r.operationKey(owner))) |value| {
            const existing = try Snapshot.Pin.decode(value);
            if (existing.released) return error.TableSnapshotReleased;
            const handle: SnapshotHandle = .{ .owner = owner, .content = existing.content };
            var frozen = try self.loadSnapshot(self.allocator, handle);
            defer frozen.deinit();
            if (frozen.copied_from != null or retention != frozen.retention or expected.partition != frozen.root.partition or expected.next_lsn != frozen.root.next_lsn) return error.DataIdentityConflict;
            return handle;
        }
        if (self.root.retired) return error.TableRetired;
        if (self.root.next_lsn == 0) return error.TableNotCreated;
        if (expected.partition != self.root.partition or expected.next_lsn != self.root.next_lsn) return error.TableDataChanged;
    }
    const basis = self.root;
    var tree_batch: TreeStore.Batch = .{};
    try self.index.beginBatch(self.options.index_work_bytes, &tree_batch);
    defer self.index.end();
    const handle = try Snapshot.stageInTree(self.allocator, &self.index, owner, retention, basis, self.declaration.schema.schema);
    var next = self.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    next.pins = try self.tree().put(next.pins, try r.operationKey(owner), try (Snapshot.Pin{ .content = handle.content }).encode());
    if (retention == .history) next.history_pins = try self.tree().put(next.history_pins, try Snapshot.historyKey(owner, self.root.next_lsn), try (Snapshot.Pin{ .content = handle.content }).encode());
    const previous_cache = self.snapshot_cache;
    self.snapshot_cache = .{ .handle = handle, .retention = retention, .root = basis };
    self.publish(.{ .definition = p.Growth.current_definition, .client = null, .previous = self.chain, .root = next, .action = .{ .pin = .{ .owner = owner, .basis = handle.content } } }, &.{}, guard) catch |err| {
        self.snapshot_cache = previous_cache;
        return err;
    };
    try self.reply();
    return handle;
}

/// Give a retained cut an independent owner without observing the current head.
/// The source must still be live on first acceptance. Exact retries retain the
/// copied handle even after source release; a different source is a conflict.
pub fn copySnapshot(self: *Self, owner: d.Operation, source: SnapshotHandle, guard: Guard) !SnapshotHandle {
    try self.ready();
    try self.scope(owner);
    try self.scope(source.owner);
    try source.content.validate();
    if (std.meta.eql(owner, source.owner)) return error.DataIdentityConflict;
    {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
        if (try self.tree().get(self.root.pins, try r.operationKey(owner))) |value| {
            const existing = try Snapshot.Pin.decode(value);
            if (existing.released) return error.TableSnapshotReleased;
            const handle: SnapshotHandle = .{ .owner = owner, .content = existing.content };
            var copied = try self.loadSnapshot(self.allocator, handle);
            defer copied.deinit();
            if (!std.meta.eql(copied.copied_from, source)) return error.DataIdentityConflict;
            return handle;
        }
        if ((try self.requirePin(source)).released) return error.TableSnapshotReleased;
    }
    var frozen = try self.loadSnapshot(self.allocator, source);
    defer frozen.deinit();
    var tree_batch: TreeStore.Batch = .{};
    try self.index.beginBatch(self.options.index_work_bytes, &tree_batch);
    defer self.index.end();
    const handle = try Snapshot.stageCopyInTree(self.allocator, &self.index, owner, source, frozen.root, frozen.schema.schema);
    var next = self.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    next.pins = try self.tree().put(next.pins, try r.operationKey(owner), try (Snapshot.Pin{ .content = handle.content }).encode());
    // Publication validation compares both immutable manifests, including an
    // older schema that cannot use the current declaration's snapshot cache.
    // Staging these objects alone grants neither a pin nor read authority.
    try self.index.flush();
    try self.publish(.{ .definition = p.Growth.current_definition, .client = null, .previous = self.chain, .root = next, .action = .{ .pin_copy = .{ .owner = owner, .basis = handle.content, .source = source } } }, &.{}, guard);
    try self.reply();
    return handle;
}

fn requirePin(self: *Self, handle: SnapshotHandle) !Snapshot.Pin {
    try self.scope(handle.owner);
    const value = try self.tree().get(self.root.pins, try r.operationKey(handle.owner)) orelse return error.TableSnapshotNotPinned;
    const existing = try Snapshot.Pin.decode(value);
    if (!std.meta.eql(existing.content, handle.content)) return error.DataIdentityConflict;
    return existing;
}

/// Recover the original acquisition without acquiring a pin. An absent pin
/// plus a later physical frontier proves that its old exact-frontier request
/// can no longer succeed. Release remains a separately authorized mutation.
pub fn pinState(self: *Self, owner: d.Operation, guard: Guard) !PinState {
    try self.ready();
    try self.scope(owner);
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    const value = try self.tree().get(self.root.pins, try r.operationKey(owner));
    const existing = if (value) |bytes| try Snapshot.Pin.decode(bytes) else null;
    return .{
        .interpretation = self.root.interpretation,
        .position = .{ .partition = self.root.partition, .next_lsn = self.root.next_lsn },
        .retired = self.root.retired,
        .handle = if (existing) |pin_value| .{ .owner = owner, .content = pin_value.content } else null,
        .released = if (existing) |pin_value| pin_value.released else false,
    };
}

pub fn releaseSnapshot(self: *Self, handle: SnapshotHandle, guard: Guard) !void {
    try self.ready();
    {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
        if ((try self.requirePin(handle)).released) return;
    }
    var frozen = try self.loadSnapshot(self.allocator, handle);
    defer frozen.deinit();
    var tree_batch: TreeStore.Batch = .{};
    try self.index.beginBatch(self.options.index_work_bytes, &tree_batch);
    defer self.index.end();
    var next = self.root;
    next.next_lsn = try std.math.add(u64, next.next_lsn, 1);
    next.pins = try self.tree().put(next.pins, try r.operationKey(handle.owner), try (Snapshot.Pin{ .content = handle.content, .released = true }).encode());
    if (frozen.retention == .history) next.history_pins = try self.tree().remove(next.history_pins, try Snapshot.historyKey(handle.owner, frozen.root.next_lsn));
    try self.publish(.{ .definition = p.Growth.current_definition, .client = null, .previous = self.chain, .root = next, .action = .{ .release = .{ .owner = handle.owner, .basis = handle.content } } }, &.{}, guard);
    try self.reply();
}

pub fn readSnapshot(self: *Self, allocator: std.mem.Allocator, handle: SnapshotHandle, key: []const u8, guard: Guard) !?OwnedRow {
    try self.ready();
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    var frozen = if (self.workspace_read) |view| try self.privateSnapshot(self.allocator, handle, view) else blk: {
        if ((try self.requirePin(handle)).released) return error.TableSnapshotReleased;
        break :blk try self.loadSnapshot(self.allocator, handle);
    };
    defer frozen.deinit();
    try self.requireBasis(frozen.root);
    const index_key = try r.rowKey(key);
    const value = try self.tree().get(frozen.root.rows, index_key) orelse return null;
    var row = try self.readRowWithSchema(allocator, frozen.root, frozen.schema.schema, index_key, value, .point);
    errdefer row.deinit();
    var actual: [f.Collation.max_sort_key_bytes]u8 = undefined;
    if (!std.mem.eql(u8, key, try row.row().storageKey(frozen.schema.schema, &actual))) return error.TableKeyHashCollision;
    return row;
}

fn privateSnapshot(self: *Self, allocator: std.mem.Allocator, handle: SnapshotHandle, view: p.Transaction.ReadView) !SnapshotDefinition {
    try view.validate();
    if (!self.workspace or !std.meta.eql(handle.owner, view.cut.begin.identity.begin) or
        !std.meta.eql(handle.content, view.private) or
        !std.meta.eql(self.root.interpretation, view.source.source.interpretation))
        return error.InvalidTransactionRead;
    return .{ .owner = handle.owner, .retention = .snapshot, .root = self.root, .schema = try self.declaration.schema.schema.clone(allocator), .transaction = view };
}

/// Returns the original schema and source basis. Inspection never acquires or
/// renews a pin; the existing owner must remain live and currently authorized.
pub fn inspectSnapshot(self: *Self, allocator: std.mem.Allocator, handle: SnapshotHandle, guard: Guard) !SnapshotDefinition {
    try self.ready();
    if (self.workspace_read) |view| {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
        return self.privateSnapshot(allocator, handle, view);
    }
    {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
        if ((try self.requirePin(handle)).released) return error.TableSnapshotReleased;
    }
    var frozen = try self.loadSnapshot(allocator, handle);
    errdefer frozen.deinit();
    try self.requireBasis(frozen.root);
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    return frozen;
}

/// One physical definition per step, including rows still backed by the WAL.
/// Counts describe the immutable locator directory, not execution completion.
/// No segment or row payload is read, and no pin is acquired or renewed.
pub const ProjectionEvidence = struct {
    pub const Column = struct {
        column: f.TableSchema.ColumnId,
        source: union(enum) {
            physical: f.TableSchema.ColumnId,
            initial: struct { definition: d.Definition, state: f.Types.State },
        },
    };
    pub const Entry = struct {
        physical: Declaration.Stored,
        schema_revision: u64,
        rows: u64,
        columns: [f.TableSchema.max_columns]?Column = @splat(null),
        column_count: u8,
    };
    pub const Cursor = struct { source: d.Content, after: u64 };
    snapshot: SnapshotHandle,
    logical: Declaration.Stored,
    accepted: d.Position,
    total_rows: u64,
    entry: ?Entry,
    next: ?Cursor,
};

/// scratch belongs to the caller and can be reset after return. Every returned
/// identity, count and mapping is owned. The bound is one physical definition
/// plus at most one ADD-time declaration per logical column, independent of
/// the number of physical definitions or retained segments in the Table.
pub fn inspectProjection(self: *Self, scratch: std.mem.Allocator, handle: SnapshotHandle, after: ?ProjectionEvidence.Cursor, guard: Guard) !ProjectionEvidence {
    var frozen = try self.inspectSnapshot(scratch, handle, guard);
    defer frozen.deinit();
    const basis = frozen.root;
    const logical = frozen.schema.schema;
    const cursor: ?pages.Key = if (after) |value| blk: {
        if (!std.meta.eql(value.source, handle.content)) return error.InvalidTableSnapshotCursor;
        const key_value = try Interpretations.key(value.after);
        if (try self.tree().get(basis.physical_schemas, key_value) == null) return error.InvalidTableSnapshotCursor;
        break :blk key_value;
    } else null;
    const page = try self.tree().scan(basis.physical_schemas, cursor);
    var result: ProjectionEvidence = .{ .snapshot = handle, .logical = basis.declared(), .accepted = frozen.position(), .total_rows = basis.live_rows, .entry = null, .next = null };
    if (page.entries[0]) |item| {
        const revision = try Interpretations.identity(item.key);
        const mapping = try Interpretations.Physical.decode(item.value);
        var physical_owner: ?Declaration.Owned = null;
        defer if (physical_owner) |*owned| owned.deinit();
        const physical = try self.physicalSchema(scratch, basis, logical, revision, &physical_owner);
        var evidence: ProjectionEvidence.Entry = .{ .physical = mapping.declaration, .schema_revision = revision, .rows = mapping.rows, .column_count = @intCast(logical.columns.len) };
        var initials: [f.TableSchema.max_columns]f.TableSchemaProjection.Initial = undefined;
        var initial_count: usize = 0;
        for (logical.columns, 0..) |column, i| {
            if (physical.index(column.id)) |_| {
                evidence.columns[i] = .{ .column = column.id, .source = .{ .physical = column.id } };
            } else |err| {
                if (err != error.UnknownColumn) return err;
                const value = try self.tree().get(basis.column_origins, try Interpretations.key(column.id)) orelse return error.MissingTableInterpretation;
                const stored = try Interpretations.decode(value);
                if (!std.meta.eql(stored.interpretation.object, basis.interpretation.object) or stored.interpretation.revision > basis.interpretation.revision) return error.InvalidTableInterpretation;
                var origin = try Declaration.load(scratch, self.objects, stored);
                defer origin.deinit();
                const schema = origin.schema.schema;
                if (schema.revision <= physical.revision or schema.revision > logical.revision or column.id != schema.next_column - 1) return error.InvalidTableInterpretation;
                const initial = schema.columns[try schema.index(column.id)].initial();
                initials[initial_count] = .{ .column = column.id, .value = try f.Types.Values.cloneValidated(scratch, initial) };
                initial_count += 1;
                evidence.columns[i] = .{ .column = column.id, .source = .{ .initial = .{ .definition = stored.interpretation, .state = std.meta.activeTag(initial) } } };
            }
        }
        _ = try f.TableSchemaProjection.init(physical, logical, initials[0..initial_count]);
        result.entry = evidence;
        if (page.entries[1] != null or page.next != null) result.next = .{ .source = handle.content, .after = revision };
    } else if (after == null and basis.live_rows != 0) return error.MissingTableInterpretation;
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    return result;
}

pub const ProjectionLocations = struct {
    pub const Entry = struct {
        identity: f.TableRow.Identity,
        physical: Declaration.Stored,
        schema_revision: u64,
        location: union(enum) {
            wal: struct { lsn: u64, offset: u32, bytes: u32, row_digest: [32]u8 },
            segment: struct { id: u64, row: u32, content: d.Content },
        },
    };
    snapshot: SnapshotHandle,
    logical: Declaration.Stored,
    accepted: d.Position,
    total_rows: u64,
    entries: [pages.page_entries]?Entry = @splat(null),
    count: u8 = 0,
    next: ?SnapshotCursor = null,
};

/// Bounded locator coverage complements definition-level projection evidence.
/// This reports durable references; it does not claim that payload checksums,
/// decoding or query execution have completed. Reading those payloads retains
/// their normal corruption/unavailability checks. Original row identities bind
/// continuations even when several entries share one immutable segment.
pub fn inspectProjectionLocations(self: *Self, scratch: std.mem.Allocator, handle: SnapshotHandle, after: ?SnapshotCursor, guard: Guard) !ProjectionLocations {
    var frozen = try self.inspectSnapshot(scratch, handle, guard);
    defer frozen.deinit();
    const basis = frozen.root;
    const cursor: ?pages.Key = if (after) |value| blk: {
        if (!std.meta.eql(value.source, handle.content)) return error.InvalidTableSnapshotCursor;
        const key_value = try pages.Key.init(&value.after);
        if (try self.tree().get(basis.identities, key_value) == null) return error.InvalidTableSnapshotCursor;
        break :blk key_value;
    } else null;
    const page = try self.tree().scan(basis.identities, cursor);
    var result: ProjectionLocations = .{ .snapshot = handle, .logical = basis.declared(), .accepted = frozen.position(), .total_rows = basis.live_rows };
    for (page.entries) |maybe| {
        const item = maybe orelse break;
        if (item.key.len != f.TableRow.Identity.encoded_bytes or item.value.len != 32) return error.InvalidTableRowReference;
        const key_value = try pages.Key.init(item.value.data[0..32]);
        const stored = try self.tree().get(basis.rows, key_value) orelse return error.InvalidTableRowReference;
        const locator = try r.Locator.decode(stored);
        const mapping = try Interpretations.physical(&self.index, basis.physical_schemas, locator.schema_revision) orelse return error.MissingTableInterpretation;
        var physical_owner: ?Declaration.Owned = null;
        defer if (physical_owner) |*owned| owned.deinit();
        _ = try self.physicalSchema(scratch, basis, frozen.schema.schema, locator.schema_revision, &physical_owner);
        const identity = try f.TableRow.Identity.decode(item.key.data[0..f.TableRow.Identity.encoded_bytes]);
        const location: @FieldType(ProjectionLocations.Entry, "location") = switch (locator.kind) {
            .wal => blk: {
                if (locator.lsn >= basis.next_lsn or locator.length == 0 or locator.length > f.TableRow.max_bytes) return error.InvalidTableRowReference;
                break :blk .{ .wal = .{ .lsn = locator.lsn, .offset = locator.offset, .bytes = locator.length, .row_digest = locator.digest } };
            },
            .segment => blk: {
                if (locator.lsn == 0 or locator.lsn >= basis.next_segment or locator.length == 0 or locator.length > f.TSeg.max_segment_bytes) return error.InvalidTableRowReference;
                const content: d.Content = .{ .bytes = locator.length, .sha256 = locator.digest };
                try content.validate();
                break :blk .{ .segment = .{ .id = locator.lsn, .row = locator.offset, .content = content } };
            },
        };
        result.entries[result.count] = .{ .identity = identity, .physical = mapping.declaration, .schema_revision = locator.schema_revision, .location = location };
        result.count += 1;
    }
    if (page.next) |next| {
        if (next.len != f.TableRow.Identity.encoded_bytes) return error.InvalidTableRowReference;
        result.next = .{ .source = handle.content, .after = next.data[0..f.TableRow.Identity.encoded_bytes].* };
    }
    if (after == null and page.next == null and result.count != basis.live_rows) return error.InvalidTableInterpretation;
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    return result;
}

/// Physical pages are independent of query result batches. Values in the
/// returned page own their storage and remain valid across subsequent reads.
/// Cursor completion means this pinned Table traversal is exhausted, not that
/// a query or an independently captured source vector is complete.
pub fn scanSnapshot(self: *Self, allocator: std.mem.Allocator, handle: SnapshotHandle, after: ?SnapshotCursor, limits: ReadLimits, guard: Guard) !SnapshotPage {
    try limits.validate();
    var frozen = try self.inspectSnapshot(allocator, handle, guard);
    defer frozen.deinit();
    var page = try self.scanRetainedRoot(allocator, frozen.root, frozen.schema.schema, handle, handle.content, after, limits, guard);
    page.accepted = frozen.position();
    page.changed_lsn = frozen.changedLsn();
    return page;
}

pub const ProjectedPage = struct {
    /// Original source evidence is unchanged; row cells use the separate target.
    page: SnapshotPage,
    target: Interpretations.Accepted,
    pub fn deinit(self: *ProjectedPage) void {
        self.page.deinit();
        self.* = undefined;
    }
};

pub fn projectionCursorSource(handle: SnapshotHandle, target: Interpretations.Accepted) !d.Content {
    try handle.owner.validate();
    try handle.content.validate();
    const encoded = try target.encode();
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    const domain = "transit.table.schema-projection.v1\x00";
    hash.update(domain);
    hash.update(&p.Growth.definition_bytes);
    var length: [8]u8 = undefined;
    std.mem.writeInt(u64, &length, handle.content.bytes, .little);
    hash.update(&length);
    hash.update(&handle.content.sha256);
    hash.update(encoded.slice());
    return .{ .bytes = domain.len + 32 + 8 + 32 + encoded.len, .sha256 = hash.finalResult() };
}

/// Forward mapping over an existing source pin. The target must be an accepted
/// definition of this object; its exact ADD origins remain metadata-owned even
/// after later DROP COLUMN or normalization. Source/target metadata is validated
/// before any row read, including empty sources. No target data pin is acquired.
pub fn scanSnapshotProjected(self: *Self, allocator: std.mem.Allocator, handle: SnapshotHandle, target: Declaration.Stored, after: ?SnapshotCursor, limits: ReadLimits, guard: Guard) !ProjectedPage {
    try limits.validate();
    var source = try self.inspectSnapshot(allocator, handle, guard);
    defer source.deinit();
    var destination = try self.inspectDefinition(allocator, target, guard);
    defer destination.deinit();
    var scratch = std.heap.ArenaAllocator.init(allocator);
    defer scratch.deinit();
    const projection = try self.resolveSchemaProjection(scratch.allocator(), source.schema.schema, destination.definition.schema.schema, destination.accepted);
    const cursor_source = try projectionCursorSource(handle, destination.accepted);
    const input_after: ?SnapshotCursor = if (after) |cursor| blk: {
        if (!std.meta.eql(cursor.source, cursor_source)) return error.InvalidTableSnapshotCursor;
        break :blk .{ .source = handle.content, .after = cursor.after };
    } else null;
    // Input and output bytes are separate bounds. At most one eight-row input
    // page is resident; a narrow target does not require whole-source materialization.
    var input = try self.scanRetainedRoot(allocator, source.root, source.schema.schema, handle, handle.content, input_after, .{ .rows = limits.rows, .encoded_bytes = 16 * 1024 * 1024 }, guard);
    defer input.deinit();
    var result: ProjectedPage = .{ .target = destination.accepted, .page = .{
        .source = handle,
        .interpretation = source.root.declared(),
        .accepted = source.position(),
        .changed_lsn = source.changedLsn(),
        .total_rows = source.root.live_rows,
        .next = if (input.next) |cursor| .{ .source = cursor_source, .after = cursor.after } else null,
    } };
    errdefer result.deinit();
    var output = ReadPage.init(allocator);
    defer output.deinit();
    var cells: [f.TableSchema.max_columns]f.Types.Values.Cell = undefined;
    for (input.rows[0..input.count]) |slot| {
        const row = slot.?.row();
        const mapped: f.TableRow.Row = .{ .identity = row.identity, .cells = try projection.row(row.cells, &cells) };
        const bytes = try mapped.encodedSize(destination.definition.schema.schema);
        if (bytes > limits.encoded_bytes - result.page.encoded_bytes) {
            if (result.page.count == 0) return error.TableReadBudgetTooSmall;
            const previous = result.page.rows[result.page.count - 1].?.row().identity;
            result.page.next = .{ .source = cursor_source, .after = try previous.encode() };
            break;
        }
        result.page.rows[result.page.count] = try output.keep(mapped);
        result.page.count += 1;
        result.page.encoded_bytes += @intCast(bytes);
    }
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    return result;
}

/// The caller owns source/target schemas and scratch until mapping completes.
/// Every absent column gets its immutable ADD value, never the target's default.
fn resolveSchemaProjection(self: *Self, scratch: std.mem.Allocator, source: f.TableSchema.Schema, target: f.TableSchema.Schema, accepted: Interpretations.Accepted) !f.TableSchemaProjection {
    if (source.object != target.object or source.revision > target.revision) return error.IncompatibleSchemaProjection;
    var initials: [f.TableSchema.max_columns]f.TableSchemaProjection.Initial = undefined;
    var count: usize = 0;
    for (target.columns) |column| {
        _ = source.index(column.id) catch |err| {
            if (err != error.UnknownColumn) return err;
            const entry = try self.tree().get(accepted.origins, try Interpretations.key(column.id)) orelse return error.MissingTableInterpretation;
            const stored = try Interpretations.decode(entry);
            if (!std.meta.eql(stored.interpretation.object, accepted.declaration.interpretation.object) or stored.interpretation.revision > accepted.declaration.interpretation.revision) return error.InvalidTableInterpretation;
            var origin = try Declaration.load(scratch, self.objects, stored);
            defer origin.deinit();
            const schema = origin.schema.schema;
            if (schema.revision <= source.revision or schema.revision > target.revision or column.id != schema.next_column - 1) return error.InvalidTableInterpretation;
            initials[count] = .{ .column = column.id, .value = try f.Types.Values.cloneValidated(scratch, schema.columns[try schema.index(column.id)].initial()) };
            count += 1;
            continue;
        };
    }
    return f.TableSchemaProjection.init(source, target, initials[0..count]);
}

/// Read a canonical physical column subset while preserving identity traversal,
/// full-key verification and the original retained interpretation. WAL rows use
/// bounded full decoding; segment reads fetch only the selected column pages.
pub fn scanSnapshotColumns(self: *Self, allocator: std.mem.Allocator, handle: SnapshotHandle, columns: []const u8, after: ?SnapshotCursor, limits: ReadLimits, guard: Guard) !SnapshotPage {
    try limits.validate();
    var frozen = try self.inspectSnapshot(allocator, handle, guard);
    defer frozen.deinit();
    const selected = try f.TableProjection.init(frozen.schema.schema, columns);
    const source = try selected.cursorSource(handle.content);
    const cursor: ?pages.Key = if (after) |value| blk: {
        if (!std.meta.eql(value.source, source)) return error.InvalidTableSnapshotCursor;
        const key = try pages.Key.init(&value.after);
        if (try self.tree().get(frozen.root.identities, key) == null) return error.InvalidTableSnapshotCursor;
        break :blk key;
    } else null;
    const page = try self.scanRootColumns(allocator, frozen.root, frozen.schema.schema, selected, cursor, limits, guard);
    return .{
        .source = handle,
        .interpretation = frozen.root.declared(),
        .accepted = frozen.position(),
        .changed_lsn = frozen.changedLsn(),
        .total_rows = frozen.root.live_rows,
        .rows = page.rows,
        .count = page.count,
        .encoded_bytes = page.encoded_bytes,
        .next = if (page.next) |next| .{ .source = source, .after = next } else null,
    };
}

/// Continuations bind the exact retained source and complete original plan.
/// The adapter must separately validate the plan's source-basis authority.
pub fn filteredCursorSource(handle: SnapshotHandle, plan: f.LogicalQuery.Plan) !d.Content {
    return filteredCursorFingerprint(handle, try plan.fingerprint());
}

pub fn filteredCursorFingerprint(handle: SnapshotHandle, fingerprint: [32]u8) !d.Content {
    try handle.content.validate();
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    const domain = "transit.table.filtered-cursor.v1\x00";
    hash.update(domain);
    hash.update(&p.Growth.definition_bytes);
    var size: [8]u8 = undefined;
    std.mem.writeInt(u64, &size, handle.content.bytes, .little);
    hash.update(&size);
    hash.update(&handle.content.sha256);
    hash.update(&fingerprint);
    return .{ .bytes = domain.len + 32 + 8 + 32 + 32, .sha256 = hash.finalResult() };
}

/// Examine at most one identity-index page. Segment decisions are evaluated in
/// encoded form and cached, but only live locators participate in source order.
/// Empty pages may have continuations. `failure` must be settled after consuming
/// the preceding returned rows; it never establishes source completion.
pub fn scanSnapshotFiltered(self: *Self, allocator: std.mem.Allocator, handle: SnapshotHandle, plan: f.LogicalQuery.Plan, after: ?SnapshotCursor, limits: ReadLimits, guard: Guard) !FilteredPage {
    try limits.validate();
    var frozen = try self.inspectSnapshot(allocator, handle, guard);
    defer frozen.deinit();
    const schema = frozen.schema.schema;
    const selected = try f.TableProjection.fromPlan(schema, plan);
    var instructions: [f.ColumnPredicate.Program.max_instructions]f.ColumnPredicate.Program.Instruction = undefined;
    const raw = try f.ColumnPredicate.Program.fromPlan(plan, &instructions);
    var preparation_budget: f.MemoryBudget = .{ .parent = allocator, .limit = self.options.segment_predicate_bytes };
    var prepared = f.ColumnPredicate.PreparedProgram.init(preparation_budget.allocator(), schema, raw) catch |err|
        return if (preparation_budget.exhausted) error.SegmentReadBudgetExceeded else err;
    defer prepared.deinit();
    const program = &prepared;
    const decision_budget = self.options.segment_predicate_bytes - preparation_budget.used;
    const source = try filteredCursorSource(handle, plan);
    const fingerprint = try plan.fingerprint();
    const cursor: ?pages.Key = if (after) |value| blk: {
        if (!std.meta.eql(value.source, source)) return error.InvalidTableSnapshotCursor;
        const key = try pages.Key.init(&value.after);
        if (try self.tree().get(frozen.root.identities, key) == null) return error.InvalidTableSnapshotCursor;
        break :blk key;
    } else null;
    var memory = ReadPage.init(allocator);
    defer memory.deinit();
    var result: FilteredPage = .{ .page = .{
        .source = handle,
        .interpretation = frozen.root.declared(),
        .accepted = frozen.position(),
        .changed_lsn = frozen.changedLsn(),
        .total_rows = frozen.root.live_rows,
    } };
    errdefer result.deinit();
    var columns: [f.TableSchema.max_columns]f.TableSchema.Column = undefined;
    const projected = try selected.projectedSchema(schema, &columns);
    const batch = try self.tree().scan(frozen.root.identities, cursor);
    var previous = cursor;
    for (batch.entries) |slot| {
        const entry = slot orelse break;
        if (result.page.count == limits.rows) {
            result.page.next = .{ .source = source, .after = previous.?.data[0..f.TableRow.Identity.encoded_bytes].* };
            break;
        }
        if (entry.key.len != f.TableRow.Identity.encoded_bytes or entry.value.len != 32) return error.InvalidTableRowReference;
        const identity = try f.TableRow.Identity.decode(entry.key.data[0..f.TableRow.Identity.encoded_bytes]);
        const key = try pages.Key.init(entry.value.data[0..32]);
        const value = try self.tree().get(frozen.root.rows, key) orelse return error.InvalidTableRowReference;
        const locator = try r.Locator.decode(value);
        const scratch = memory.reset();
        var row: ?DecodedRow = null;
        // Historical physical indices cannot interpret logical column positions.
        // Mixed layouts use the same projected row evaluator as WAL rows.
        const decision = if (locator.kind == .segment and locator.schema_revision == schema.revision)
            try self.segmentDecision(frozen.root, schema, locator, key, identity, program, fingerprint, decision_budget)
        else blk: {
            row = try self.readRowSchemaInto(scratch, frozen.root, schema, key, value, .point);
            if (!std.meta.eql(identity, row.?.row().identity)) return error.InvalidTableRowReference;
            var instruction: ?u8 = null;
            const truth = program.truth(schema, row.?.row().cells, &instruction) catch |err| switch (err) {
                error.QueryTypeError, error.QueryConflict => {
                    const at = instruction orelse return err;
                    break :blk f.TSegReader.Decision{ .failure = .{ .column = program.instructions[at].atom.column, .instruction = at, .outcome = if (err == error.QueryTypeError) .type_error else .conflict } };
                },
                else => return err,
            };
            break :blk f.TSegReader.Decision{ .selected = truth.selects() };
        };
        if (decision.failure) |failure| {
            result.failure = .{ .identity = identity, .column = failure.column, .instruction = failure.instruction, .outcome = failure.outcome };
            break;
        }
        if (decision.selected) {
            var projected_cells: [f.TableSchema.max_columns]f.Types.Values.Cell = undefined;
            const selected_row: f.TableRow.Row = if (row) |full| blk: {
                for (selected.columns(), projected_cells[0..selected.len]) |index, *cell| cell.* = full.row().cells[index];
                break :blk .{ .identity = identity, .cells = projected_cells[0..selected.len] };
            } else blk: {
                const decoded = try self.readRowInto(scratch, frozen.root, schema, key, value, .point, selected, true);
                if (!std.meta.eql(identity, decoded.row().identity)) return error.InvalidTableRowReference;
                break :blk decoded.row();
            };
            const encoded_bytes = try selected_row.encodedSize(projected);
            if (encoded_bytes > limits.encoded_bytes - result.page.encoded_bytes) {
                if (result.page.count == 0) return error.TableReadBudgetTooSmall;
                result.page.next = .{ .source = source, .after = previous.?.data[0..f.TableRow.Identity.encoded_bytes].* };
                break;
            }
            result.offsets[result.page.count] = result.examined + 1;
            result.page.rows[result.page.count] = try memory.keep(selected_row);
            result.page.count += 1;
            result.page.encoded_bytes += @intCast(encoded_bytes);
        }
        result.examined += 1;
        previous = entry.key;
    }
    if (result.failure == null and result.page.next == null) if (batch.next) |key| {
        if (key.len != f.TableRow.Identity.encoded_bytes) return error.InvalidTableRowReference;
        result.page.next = .{ .source = source, .after = key.data[0..f.TableRow.Identity.encoded_bytes].* };
    };
    // No buffered row, empty page, semantic failure or terminal count bypasses
    // the current disclosure gate.
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    return result;
}

fn segmentDecision(self: *Self, basis: Root, schema: f.TableSchema.Schema, locator: r.Locator, key: pages.Key, identity: f.TableRow.Identity, program: *const f.ColumnPredicate.PreparedProgram, fingerprint: [32]u8, decision_budget: usize) !f.TSegReader.Decision {
    var physical: ?Declaration.Owned = null;
    defer if (physical) |*owned| owned.deinit();
    _ = try self.physicalSchema(self.allocator, basis, schema, locator.schema_revision, &physical);
    var temporary: ?CachedSegment = null;
    defer if (temporary) |*segment| segment.deinit(self.allocator);
    const segment = try self.loadSegment(locator, &temporary);
    const footer = &segment.reader.footer;
    if (footer.object_id != schema.object or footer.schema_revision != schema.revision or
        !std.mem.eql(u8, &footer.layout_fingerprint, &try schema.layoutFingerprint())) return error.TableSchemaChanged;
    if (footer.segment_id != locator.lsn or locator.offset >= footer.pk_index.len or footer.pk_index[locator.offset].global_row_offset != locator.offset) return error.InvalidTableRowReference;
    const entry = footer.pk_index[locator.offset];
    if (!std.meta.eql(entry.identity, identity) or !std.meta.eql(key, try r.rowKey(entry.pk_sort_key))) return error.InvalidTableRowReference;
    if (segment.decisions) |*cached| if (cached.value.index != entry.row_group or !std.mem.eql(u8, &cached.plan, &fingerprint)) {
        cached.value.deinit();
        segment.decisions = null;
    };
    if (segment.decisions == null) {
        var source: SegmentSource = .{ .owner = self, .locator = locator };
        const decisions = try segment.reader.preparedDecisions(self.allocator, source.source(), schema, entry.row_group, program, .{ .decoded_bytes = decision_budget });
        segment.decisions = .{ .plan = fingerprint, .value = decisions };
        self.row_groups_filtered +|= 1;
    }
    if (segment.decisions.?.value.allocatedBytes() > decision_budget) return error.SegmentReadBudgetExceeded;
    if (entry.row_in_group >= segment.decisions.?.value.rows.len) return error.InvalidTableRowReference;
    return segment.decisions.?.value.rows[entry.row_in_group];
}

/// Traverse complete collation-aware keys on an exact retained root. A cursor
/// cannot change either its source or interval, including after rename/rewrite.
pub fn rangeSnapshot(self: *Self, allocator: std.mem.Allocator, handle: SnapshotHandle, range: KeyRange, after: ?KeyRange.Cursor, limits: ReadLimits, guard: Guard) !KeyRangePage {
    try limits.validate();
    const interval = try range.fingerprint();
    var frozen = try self.inspectSnapshot(allocator, handle, guard);
    defer frozen.deinit();
    var previous: ?KeyRange.Key = null;
    if (after) |cursor| {
        try cursor.after.validate();
        if (!std.meta.eql(cursor.source, handle.content) or !std.mem.eql(u8, &cursor.interval, &interval) or
            !range.contains(cursor.after.slice()) or try self.orderedKeys().get(frozen.root.ordered_rows, cursor.after.slice()) == null) return error.InvalidTableSnapshotCursor;
        previous = cursor.after;
    }
    var memory = ReadPage.init(allocator);
    defer memory.deinit();
    var result: KeyRangePage = .{
        .source = handle,
        .interpretation = frozen.root.declared(),
        .accepted = frozen.position(),
        .changed_lsn = frozen.changedLsn(),
        .total_rows = frozen.root.live_rows,
    };
    errdefer result.deinit();
    while (try self.orderedKeys().seek(frozen.root.ordered_rows, if (previous) |*key| .{ .key = key.slice(), .inclusive = false } else range.lower, range.upper)) |entry| {
        if (result.count == limits.rows) {
            result.next = .{ .source = handle.content, .interval = interval, .after = previous.? };
            break;
        }
        const row_key = try pages.Key.init(&entry.value);
        const locator = try self.tree().get(frozen.root.rows, row_key) orelse return error.InvalidTableRowReference;
        const row = try self.readRowSchemaInto(memory.reset(), frozen.root, frozen.schema.schema, row_key, locator, .group);
        var key_bytes: [f.Collation.max_sort_key_bytes]u8 = undefined;
        if (!std.mem.eql(u8, entry.key.slice(), try row.row().storageKey(frozen.schema.schema, &key_bytes))) return error.InvalidTableRowReference;
        const encoded_bytes = try row.row().encodedSize(frozen.schema.schema);
        if (encoded_bytes > limits.encoded_bytes - result.encoded_bytes) {
            if (result.count == 0) return error.TableReadBudgetTooSmall;
            result.next = .{ .source = handle.content, .interval = interval, .after = previous.? };
            break;
        }
        result.rows[result.count] = try memory.keep(row.row());
        result.count += 1;
        result.encoded_bytes += @intCast(encoded_bytes);
        previous = entry.key;
    }
    // Empty ranges, completion metadata and buffered values all require current
    // permission at disclosure, just like identity-ordered retained scans.
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    return result;
}

/// Cursor attribution includes the historical WAL commitment, so a cursor from
/// one revision cannot skip rows in another revision under the same lease.
pub fn scanHistory(self: *Self, allocator: std.mem.Allocator, point: HistoryPoint, after: ?SnapshotCursor, limits: ReadLimits, guard: Guard) !HistoryRows {
    try limits.validate();
    var historical = try self.historyAt(allocator, point, guard);
    defer historical.deinit();
    return .{ .point = point, .page = try self.scanRetainedRoot(allocator, historical.root, historical.declaration.schema.schema, point.lease, try point.cursorSource(), after, limits, guard) };
}

fn scanRetainedRoot(self: *Self, allocator: std.mem.Allocator, basis: Root, schema: f.TableSchema.Schema, handle: SnapshotHandle, cursor_source: d.Content, after: ?SnapshotCursor, limits: ReadLimits, guard: Guard) !SnapshotPage {
    const cursor: ?pages.Key = if (after) |value| blk: {
        if (!std.meta.eql(value.source, cursor_source)) return error.InvalidTableSnapshotCursor;
        const key = try pages.Key.init(&value.after);
        if (try self.tree().get(basis.identities, key) == null) return error.InvalidTableSnapshotCursor;
        break :blk key;
    } else null;
    const page = try self.scanRootRows(allocator, basis, schema, cursor, limits, guard);
    return .{
        .source = handle,
        .interpretation = basis.declared(),
        .accepted = .{ .partition = basis.partition, .next_lsn = basis.next_lsn },
        .changed_lsn = basis.changed_lsn,
        .total_rows = basis.live_rows,
        .rows = page.rows,
        .count = page.count,
        .encoded_bytes = page.encoded_bytes,
        .next = if (page.next) |next| .{ .source = cursor_source, .after = next } else null,
    };
}

/// The owner must serialize calls, as for all partition methods. This copies
/// one current root under current read authority without appending a record,
/// acquiring a pin or promising that a later request observes the same root.
pub fn observeRows(self: *Self, allocator: std.mem.Allocator, limits: ReadLimits, guard: Guard) !CurrentPage {
    try self.ready();
    try limits.validate();
    {
        _ = try guard.acquire(guard.context);
        defer guard.release(guard.context);
        if (self.root.retired) return error.TableRetired;
        if (self.root.next_lsn == 0) return error.TableNotFound;
    }
    const basis = self.root;
    const page = try self.scanRootRows(allocator, basis, self.declaration.schema.schema, null, limits, guard);
    return .{
        .interpretation = basis.declared(),
        .accepted = .{ .partition = basis.partition, .next_lsn = basis.next_lsn },
        .changed_lsn = basis.changed_lsn,
        .total_rows = basis.live_rows,
        .rows = page.rows,
        .count = page.count,
        .encoded_bytes = page.encoded_bytes,
        .more = page.next != null,
    };
}

/// An optimistic read of current data. The position is a logical-change fence,
/// not a retention pin: any intervening logical change rejects the read.
/// Physical/control publications and accepted no-ops may advance the root.
fn currentBasis(self: *Self, expected: d.Position, guard: Guard) !Root {
    try self.ready();
    try expected.validate();
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    if (self.root.retired) return error.TableRetired;
    if (self.root.next_lsn == 0) return error.TableNotFound;
    if (expected.next_lsn == 0 or !expected.unchangedAt(.{ .partition = self.root.partition, .next_lsn = self.root.next_lsn }, self.root.changed_lsn)) return error.TableDataChanged;
    return self.root;
}

pub fn readCurrent(self: *Self, allocator: std.mem.Allocator, expected: d.Position, key: []const u8, guard: Guard) !?OwnedRow {
    const basis = try self.currentBasis(expected, guard);
    const index_key = try r.rowKey(key);
    var row: ?OwnedRow = if (try self.tree().get(basis.rows, index_key)) |value|
        try self.readRowWithSchema(allocator, basis, self.declaration.schema.schema, index_key, value, .point)
    else
        null;
    errdefer if (row) |*value| value.deinit();
    if (row) |value| {
        var actual: [f.Collation.max_sort_key_bytes]u8 = undefined;
        if (!std.mem.eql(u8, key, try value.row().storageKey(self.declaration.schema.schema, &actual))) return error.TableKeyHashCollision;
    }
    // Absence and buffered rows both need current disclosure authority.
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    return row;
}

/// Ordered suffix under the original logical-change fence. Calls must remain
/// serialized by the owner. A cursor is only a seek key; complete coverage
/// requires an unbroken traversal from null and the original total row count.
pub fn scanCurrent(self: *Self, allocator: std.mem.Allocator, expected: d.Position, after: ?f.TableRow.Identity, limits: ReadLimits, guard: Guard) !RowPage {
    try limits.validate();
    const basis = try self.currentBasis(expected, guard);
    const cursor: ?pages.Key = if (after) |identity| blk: {
        const key = try pages.Key.init(&try identity.encode());
        if (try self.tree().get(basis.identities, key) == null) return error.InvalidTableSnapshotCursor;
        break :blk key;
    } else null;
    return self.scanRootRows(allocator, basis, self.declaration.schema.schema, cursor, limits, guard);
}

fn scanRootRows(self: *Self, allocator: std.mem.Allocator, basis: Root, schema: f.TableSchema.Schema, cursor: ?pages.Key, limits: ReadLimits, guard: Guard) !RowPage {
    var selected: f.TableProjection = .{ .len = @intCast(schema.columns.len) };
    for (selected.indices[0..selected.len], 0..) |*column, i| column.* = @intCast(i);
    return self.scanRootColumns(allocator, basis, schema, selected, cursor, limits, guard);
}

fn scanRootColumns(self: *Self, allocator: std.mem.Allocator, basis: Root, schema: f.TableSchema.Schema, selected: f.TableProjection, cursor: ?pages.Key, limits: ReadLimits, guard: Guard) !RowPage {
    var columns: [f.TableSchema.max_columns]f.TableSchema.Column = undefined;
    const projected_schema = if (selected.len == schema.columns.len) schema else try selected.projectedSchema(schema, &columns);
    const batch = try self.tree().scan(basis.identities, cursor);
    var memory = ReadPage.init(allocator);
    defer memory.deinit();
    var result: RowPage = .{};
    errdefer result.deinit();
    var previous: ?pages.Key = cursor;
    for (batch.entries) |slot| {
        const entry = slot orelse break;
        if (result.count == limits.rows) {
            result.next = previous.?.data[0..f.TableRow.Identity.encoded_bytes].*;
            break;
        }
        if (entry.key.len != f.TableRow.Identity.encoded_bytes or entry.value.len != 32) return error.InvalidTableRowReference;
        const row_key = try pages.Key.init(entry.value.data[0..32]);
        const locator = try self.tree().get(basis.rows, row_key) orelse return error.InvalidTableRowReference;
        const row = try self.readRowInto(memory.reset(), basis, schema, row_key, locator, .group, selected, true);
        if (!std.mem.eql(u8, entry.key.data[0..entry.key.len], &try row.row().identity.encode())) return error.InvalidTableRowReference;
        const encoded_bytes = try row.row().encodedSize(projected_schema);
        if (encoded_bytes > limits.encoded_bytes - result.encoded_bytes) {
            if (result.count == 0) return error.TableReadBudgetTooSmall;
            result.next = previous.?.data[0..f.TableRow.Identity.encoded_bytes].*;
            break;
        }
        result.rows[result.count] = try memory.keep(row.row());
        result.count += 1;
        result.encoded_bytes += @intCast(encoded_bytes);
        previous = entry.key;
    }
    if (result.next == null) if (batch.next) |key| {
        if (key.len != f.TableRow.Identity.encoded_bytes) return error.InvalidTableRowReference;
        result.next = key.data[0..f.TableRow.Identity.encoded_bytes].*;
    };
    // Authorization may change while rows are decoded or copied. Recheck after
    // buffering, including empty output and end-of-source metadata.
    _ = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    return result;
}
