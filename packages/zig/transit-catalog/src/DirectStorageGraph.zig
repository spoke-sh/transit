//! Retained direct-data dependencies. A storage adapter supplies durable work
//! and marks; this owner supplies catalog/Table interpretation and reachability.
const std = @import("std");
const c = @import("root.zig");
const s = c.storage;
const d = c.protocol.DataLifecycle;
const r = @import("DirectCatalogRecords.zig");
const CatalogStore = @import("DirectCatalogStore.zig");
const Intent = @import("DirectCatalogIntent.zig");
const Role = enum { current, recovery, history, snapshot, workspace };
const Walk = s.TableStorageWalk;
const Context = Walk.Context;
const W = c.DirectTransactionWorkspace;
const LogContext = struct {
    interpretation: d.Definition,
    partition: u64,
    ordinal: u32,
    next_lsn: u64,
    next_offset: u64,
    segments: ?s.TreeStore.pages.Reference,
    hidden: s.BitmapDirectory.Root,
    queue_read_releases: ?s.TreeStore.pages.Reference,
    archive: s.LogHistory.Coverage,
    fn fromRoot(root: s.StreamPartition.Root, archive: s.LogHistory.Coverage) !LogContext {
        try root.validate();
        return .{ .interpretation = root.declared.declaration.interpretation, .partition = root.initialization.partition, .ordinal = root.initialization.ordinal, .next_lsn = root.next_lsn, .next_offset = root.next_offset, .segments = root.segments, .hidden = root.hidden, .queue_read_releases = if (root.queue) |queue| queue.read_releases else null, .archive = archive };
    }
    fn requireTarget(self: LogContext, target: c.protocol.StreamQueue.Partition) !void {
        try target.validate();
        if (!std.meta.eql(target.interpretation.object, self.interpretation.object) or target.partition != self.ordinal or target.interpretation.revision > self.interpretation.revision or
            (target.interpretation.revision == self.interpretation.revision and !std.meta.eql(target.interpretation, self.interpretation))) return error.InvalidLogStorageGraph;
    }
    fn owner(self: LogContext, key: s.TreeStore.pages.Key) !d.Operation {
        if (key.len != 16) return error.InvalidLogStorageGraph;
        const identity: d.Operation = .{ .scope = self.interpretation.object.scope, .principal = std.mem.readInt(u64, key.data[0..8], .big), .operation = std.mem.readInt(u64, key.data[8..16], .big) };
        try identity.validate();
        return identity;
    }
};
const LogIndexKind = enum { pages_only, batches, receipts, producer_receipts, producers, groups, group_offsets, pins, transaction_pins, bitmap, ordered_keys, queue_items, queue_sidecars, queue_keys, queue_read_releases };
const TimerContext = struct {
    log: LogContext,
    seed: c.protocol.StreamQueue.Partition,
    kind: s.QueueTimeRun.Kind,
    serial: u64,
    fn validate(self: TimerContext) !void {
        try self.log.requireTarget(self.seed);
        if (self.seed.interpretation.revision != 1 or self.serial == 0) return error.InvalidLogStorageGraph;
    }
};
const DocumentContext = struct {
    interpretation: d.Definition,
    partition: u64,
    ordinal: u32,
    next_lsn: u64,
    archive: s.LogHistory.Coverage,
    fn fromRoot(root: s.DocumentPartitionRecord.Root, archive: s.LogHistory.Coverage) !DocumentContext {
        try root.validate();
        return .{
            .interpretation = root.declared.declaration.interpretation,
            .partition = root.initialization.partition,
            .ordinal = root.initialization.ordinal,
            .next_lsn = root.next_lsn,
            .archive = archive,
        };
    }
    fn requireTarget(self: DocumentContext, target: c.protocol.DocumentOperation.Partition) !void {
        try target.validate();
        if (!std.meta.eql(target.interpretation.object, self.interpretation.object) or
            target.partition != self.ordinal or
            target.interpretation.revision > self.interpretation.revision or
            (target.interpretation.revision == self.interpretation.revision and !std.meta.eql(target.interpretation, self.interpretation)))
        {
            return error.InvalidDocumentStorageGraph;
        }
    }
    fn owner(self: DocumentContext, key: s.TreeStore.pages.Key) !d.Operation {
        if (key.len != 16) return error.InvalidDocumentStorageGraph;
        const identity: d.Operation = .{
            .scope = self.interpretation.object.scope,
            .principal = std.mem.readInt(u64, key.data[0..8], .big),
            .operation = std.mem.readInt(u64, key.data[8..16], .big),
        };
        try identity.validate();
        return identity;
    }
};
const DocumentIndexKind = enum { pages_only, documents, row_keys, revisions, replicas, operations, reads, logical_records, logical_ordered };

pub const Work = union(enum) {
    catalog_history: c.DirectCatalogRoots,
    transaction_record_directories: struct { root: r.Root, walk: c.DirectCatalogWalk },
    transaction_records: struct { walk: c.DirectCatalogWalk, scope: c.DirectRecord.Scope, retain: bool },
    branch: struct { root: r.Root, progress: c.DirectClientToken.Progress },
    historical: struct { root: r.Root, progress: c.DirectClientToken.Progress, slot: u8 = 0 },
    historical_directory: struct { catalog: r.Root, owner: d.Operation, branch: u64, kind: c.DirectHistoryDirectory.Kind, reference: c.DirectHistoryDirectory.Reference, slot: u8 = 0 },
    historical_walk: struct { root: c.DirectHistoryDirectory.Root, walk: c.DirectCatalogWalk, descriptors: bool = false },
    transaction: struct { root: r.Root, progress: c.DirectClientToken.Progress, slot: u8 = 0 },
    queue_transfer_plan: c.DirectClientToken.Progress,
    capture_plan: c.DirectClientToken.Progress,
    document_source: struct { walk: c.DirectCatalogWalk, owner: [32]u8, source_bytes: u64, ready_bytes: u64, next_offset: u64 = 0 },
    capture_source: struct { walk: c.DirectCatalogWalk, owner: [32]u8, source_bytes: u64, ready_bytes: u64, next_offset: u64 = 0 },
    capture_manifest: c.protocol.SourceCapture.Reference,
    workload_intent: c.DirectWorkloadIntent.Reference,
    transaction_walk: struct { walk: c.DirectCatalogWalk, head: W.Head, scope: c.DirectRecord.Scope, tables: bool },
    transaction_intent: W.Request,
    transaction_document_intent: c.DirectTransactionDocumentWork.Request,
    document_transaction_actions: struct { identity: c.protocol.Transaction.Identity, guard: c.protocol.Transaction.DocumentGuard, directory: c.protocol.Transaction.Directory, after: ?u64 = null, seen: u64 = 0 },
    document_preparation: c.protocol.Transaction.Pin,
    transaction_log_intent: c.DirectTransactionLogWork.Request,
    private_index: struct { reference: s.TreeStore.pages.Reference, height: ?u8 = null, slot: u8 = 0, marked: bool = false },
    transaction_controls: struct { walk: c.DirectCatalogWalk, head: W.Head, scope: c.DirectRecord.Scope },
    transaction_savepoints: struct { root: r.Root, head: W.Head, scope: c.DirectRecord.Scope, next: ?c.DirectRecord.Reference, depth: u64 },
    table_preparation: struct { reference: s.TableTransaction.Reference, archive: ?s.TableArchive.Coverage = null },
    transaction_journal: u64,
    transaction_directory: struct { catalog: r.Root, identity: c.protocol.Transaction.Identity, directory: c.protocol.Transaction.Directory, kind: s.TransactionDirectory.Kind, after: ?s.TransactionDirectory.Cursor = null, started: bool = false },
    catalog_root: struct { root: r.Root, slot: u8 = 0 },
    catalog_walk: c.DirectCatalogWalk,
    catalog_intent: struct { configuration: r.Configuration, operation: r.Operation },
    connector_operation: struct { configuration: r.Configuration, operation: c.DirectSource.Operation },
    connector: struct { stored: c.SourceDeclaration.Stored, required: bool },
    descriptor_operation: struct { configuration: r.Configuration, operation: c.DirectDefinition.Operation },
    descriptor: c.CatalogDefinition.Stored,
    descriptor_sources: struct { stored: c.CatalogDefinition.Stored, next: u8 = 0 },
    foreign_input: d.Content,
    document_operation: struct { configuration: r.Configuration, operation: c.DirectDocumentTree.Operation },
    document_partitions: struct { definition: c.DirectDocumentTree.Definition, initialized: u32, next: u32 = 0 },
    log_operation: struct { configuration: r.Configuration, operation: c.DirectLog.Operation },
    log_declaration: s.LogDeclaration.Stored,
    queue_destination: d.Definition,
    log_partitions: struct { definition: c.DirectLog.Definition, initialized: u32, next: u32 = 0 },
    log_initialization: s.LogInitialization.Request,
    log_history: s.LogStorageRoots,
    log_root: struct { root: s.StreamPartition.Root, archive: s.LogHistory.Coverage, slot: u8 = 0 },
    log_index: struct { context: LogContext, reference: s.TreeStore.pages.Reference, kind: LogIndexKind, prefix_bytes: u16 = 0, height: ?u8 = null, slot: u8 = 0, marked: bool = false },
    log_compaction: struct { context: LogContext, state: s.StreamCompaction.State, slot: u8 = 0 },
    queue_sidecar: struct { context: LogContext, manifest: s.Tack, slot: u8 = 0 },
    queue_schedule: struct { context: TimerContext, root: s.QueueSchedule.Root, slot: u8 = 0, started: bool = false },
    queue_timer_index: struct { context: TimerContext, reference: s.TreeStore.pages.Reference, kind: enum { pending, levels }, height: ?u8 = null, slot: u8 = 0, marked: bool = false },
    queue_timer_run: struct { context: TimerContext, audit: s.QueueTimeDirectory.Audit, started: bool = false },
    queue_selection: struct { context: LogContext, receipt: c.protocol.StreamQueue.ClaimReceipt, slot: u8 = 0 },
    log_preparation: struct { reference: s.LogTransaction.Reference, archive: ?s.LogHistory.Coverage = null, slot: u8 = 0 },
    log_actions: struct { identity: c.protocol.Transaction.Identity, guard: c.protocol.Transaction.LogGuard, directory: c.protocol.Transaction.Directory, after: ?s.LogTransactionActions.Cursor = null, started: bool = false, count: u64 = 0, payload_bytes: u64 = 0 },
    log_transaction_source: struct { context: LogContext, handle: c.protocol.Transaction.Pin },
    log_read: struct { context: LogContext, handle: c.protocol.StreamRead.Handle, slot: u8 = 0 },
    log_segment: struct { context: LogContext, descriptor: s.LogSegment.Descriptor, evidence: s.LogEvidence.Record },
    log_wal: struct { context: LogContext, lsn: u64, receipt: ?c.protocol.StreamQueue.AppendReceipt = null },
    log_archive_range: struct { context: LogContext, from: u64, until: u64 },
    document_transaction_source: struct { context: DocumentContext, handle: c.protocol.Transaction.Pin },
    document_declaration: s.DocumentDeclaration.Stored,
    document_initialization: s.DocumentInitialization.Request,
    document_history: s.DocumentStorageRoots.Cursor,
    document_root: struct { root: s.DocumentPartitionRecord.Root, archive: s.LogHistory.Coverage, slot: u8 = 0 },
    document_index: struct { context: DocumentContext, reference: s.TreeStore.pages.Reference, kind: DocumentIndexKind, prefix_bytes: u16 = 0, height: ?u8 = null, slot: u8 = 0, marked: bool = false },
    document_read: struct { context: DocumentContext, handle: c.protocol.DocumentOperation.Read.Handle },
    document_collection: struct { context: DocumentContext, handle: c.protocol.DocumentOperation.Read.Handle },
    document_wal: struct { context: DocumentContext, lsn: u64 },
    table_history: s.TableStorageRoots,
    table_root: struct { root: s.TablePartition.Root, archive: s.TableArchive.Coverage, role: Role, slot: u8 = 0 },
    table_walk: struct { walk: Walk, archive: s.TableArchive.Coverage, live_pins: bool },
    declaration: s.TableDeclaration.Stored,
    evidence: struct { context: Context, edge: @FieldType(Walk.Edge, "evidence") },
    intent: s.TablePartition.Operation,
    snapshot: struct { context: Context, archive: s.TableArchive.Coverage, handle: s.TableSnapshot.Handle, live: bool },
    snapshot_copy: struct { context: Context, archive: s.TableArchive.Coverage, copy: s.TableSnapshot.Handle, source: s.TableSnapshot.Handle },
    wal: struct { context: Context, archive: s.TableArchive.Coverage, lsn: u64 },
    segment: d.Content,
};

pub fn collectible(key: []const u8) bool {
    // Saved staging references and permanent operation-to-target reservations
    // have independent lifetimes. Unknown generic object namespaces also remain
    // outside this collector's authority.
    for ([_][]const u8{ "transaction-records/", "progress-records/", "owned-records/", "catalog-history/", "catalog-definitions/", "catalog-sources/", "catalog-source-intents/", "catalog-definition-intents/", "catalog-foreign/", "data-index/", "bitmap-containers/", "data-maintenance/", "catalog-intents/", "catalog-log-intents/", "catalog-document-intents/", "log-definitions/", "log-evidence/", "log-reads/", "log-tx-sources/", "log-preparations/", "transaction-log-actions/", "transaction-log-payload/", "log-checkpoints/", "log-segments/", "queue-selections/", "queue-time-buffers/", "queue-time-runs/", "source-captures/", "source-capture-manifests/", "document-sources/", "document-definitions/", "document-evidence/", "document-reads/", "document-tx-sources/", "document-tx-actions/", "document-tx-preparations/", "document-collections/", "document-checkpoints/", "document-payloads/", "document-states/", "document-segment/", "table-definitions/", "table-evidence/", "table-intents/", "table-snapshots/", "table-checkpoints/", "table-history/", "table-segments/", "table-preparations/" }) |prefix| {
        if (std.mem.startsWith(u8, key, prefix)) return true;
    }
    return false;
}

pub fn fromFrame(allocator: std.mem.Allocator, frame: s.TransitLog.Frame) !Work {
    if (std.mem.startsWith(u8, frame.payload, "LINIT001")) return .{ .log_initialization = (try s.LogInitialization.decode(allocator, frame)).request };
    if (std.mem.startsWith(u8, frame.payload, "LOGPART1")) {
        const record = (try s.LogPartitionRecord.decode(allocator, frame, frame.header.partition_id, frame.header.lsn)).record;
        return .{ .log_history = try .init(.{ .root = record.root, .commitment = s.LogEvidence.hash(frame.payload) }) };
    }
    if (std.mem.startsWith(u8, frame.payload, "DINIT001")) return .{ .document_initialization = (try s.DocumentInitialization.decode(allocator, frame)).request };
    if (std.mem.startsWith(u8, frame.payload, "DOCPART1")) {
        const record = (try s.DocumentPartitionRecord.decode(allocator, frame, frame.header.partition_id, frame.header.lsn)).record;
        return .{ .document_history = try .init(record.root.initialization, record.root.next_lsn) };
    }
    if (std.mem.startsWith(u8, frame.payload, "TCATLOG1")) {
        const record = try CatalogStore.decodeFrame(allocator, frame, frame.header.partition_id, frame.header.lsn);
        return .{ .catalog_history = try .init(.{ .root = record.root, .chain = r.hash(frame.payload) }) };
    }
    if (std.mem.startsWith(u8, frame.payload, "TXDEC1\x00\x00")) return .{ .transaction_journal = frame.header.partition_id };
    const decoded = try s.TablePartitionRecord.decodeFrame(allocator, frame, frame.header.partition_id, frame.header.lsn);
    return .{ .table_history = try .init(.{ .root = decoded.record.root, .chain = r.hash(frame.payload) }) };
}

fn scope(value: anytype) ![32]u8 {
    var bytes: [128 * 1024]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&bytes);
    std.json.Stringify.value(value, .{}, &writer) catch return error.StorageMaintenanceBudget;
    return r.hash(writer.buffered());
}
/// A physical directory consumes only verified tree pages. Its leaf bytes
/// have no outgoing edges. Repeated catalog revisions can schedule the same
/// immutable root once per collection. Typed directories still interpret
/// entries under their own catalog configuration and frontier.
fn enqueueCatalogWalk(workspace: anytype, walk: c.DirectCatalogWalk) !void {
    if (walk.root.kind == .pages_only and try workspace.visited(try scope(.{ .catalog_page_root = walk.root.reference }))) return;
    try workspace.enqueue(.{ .catalog_walk = walk });
}
fn markContent(workspace: anytype, key: []const u8, content: d.Content) !void {
    try workspace.mark(key, .{ .size = content.bytes, .sha256 = content.sha256 });
}
/// Many row locators refer to a single batch in the Table WAL or a sealed
/// segment. Persist its work once at the same checkpoint as the traversal
/// that discovered it. Distinct owner, frontier and archive checks stay live.
fn enqueueTableContent(workspace: anytype, work: Work) !void {
    const required: Work = switch (work) {
        .wal => |edge| frame: {
            if (edge.lsn >= edge.context.next_lsn) return error.InvalidTableStorageGraph;
            var required = edge;
            // The Table frame decoder requires root.next_lsn == lsn + 1.
            // Once the parent admits that frame, a later frontier adds no
            // new check. The segment bound and source of the bytes still do.
            required.context.next_lsn = edge.lsn + 1;
            if (edge.lsn >= edge.archive.through) required.archive = .empty;
            break :frame .{ .wal = required };
        },
        .segment => work,
        else => unreachable,
    };
    if (try workspace.visited(try scope(.{ .scheduled_table_content = required }))) return;
    try workspace.enqueue(required);
}
/// Physical pages and ordered key chunks have no owner-dependent outgoing
/// references. Row locators and pins can select different archived frames
/// even at the same Table frontier.
fn tablePageScope(context: Context, root: Walk.Root, archive: s.TableArchive.Coverage, live_pins: bool) ![32]u8 {
    return switch (root.kind) {
        .pages_only, .ordered_rows => scope(.{ .table_directory = root }),
        .physical_schemas, .column_origins => scope(.{ .table_schema_directory = root, .object = context.object }),
        else => scope(.{ .table = context, .root = root, .archive = archive, .live_pins = root.kind == .pins and live_pins }),
    };
}
fn visitedTablePage(workspace: anytype, context: Context, root: Walk.Root, archive: s.TableArchive.Coverage, live_pins: bool) !bool {
    if (@hasDecl(@typeInfo(@TypeOf(workspace)).pointer.child, "visitedTablePage") and
        (root.kind == .rows or root.kind == .scan_rows))
    {
        const directory = try scope(.{ .table_row_page = root, .object = context.object, .partition = context.partition, .archive = archive });
        return workspace.visitedTablePage(directory, context.next_lsn, context.next_segment);
    }
    return workspace.visited(try tablePageScope(context, root, archive, live_pins));
}
fn markPage(index: *s.TreeStore, workspace: anytype, reference: s.TreeStore.pages.Reference) !void {
    var buffer: [96]u8 = undefined;
    const key = try s.TreeStore.key(reference.location, &buffer);
    const meta = try index.store.head(key) orelse return error.MissingDataIndexObject;
    if (!std.mem.eql(u8, &meta.sha256, &reference.location)) return error.InvalidDataIndexObject;
    try workspace.mark(key, meta);
}
fn requireOwner(context: Context, root: s.TablePartition.Root) !void {
    if (root.partition != context.partition or !std.meta.eql(root.interpretation.object, context.object) or
        root.next_lsn > context.next_lsn or root.next_segment > context.next_segment) return error.InvalidTableStorageGraph;
}

fn timerChunk(allocator: std.mem.Allocator, index: *s.TreeStore, workspace: anytype, context: TimerContext, chunk: s.QueueTimeRun.Descriptor) !void {
    try context.validate();
    if (!std.meta.eql(chunk.seed, context.seed) or chunk.kind != context.kind or chunk.serial >= context.serial) return error.InvalidLogStorageGraph;
    var output: [s.QueueTimeRun.max_rows]s.QueueTimeRun.Event = undefined;
    const events = try s.QueueTimeRun.load(allocator, index.store, chunk, &output);
    for (events) |event| if (event.offset >= context.log.next_offset) return error.InvalidLogStorageGraph;
    var name: [96]u8 = undefined;
    try markContent(workspace, try s.QueueTimeRun.key(chunk.content, &name), chunk.content);
}

fn logEntry(allocator: std.mem.Allocator, index: *s.TreeStore, workspace: anytype, context: LogContext, kind: LogIndexKind, prefix_bytes: u16, entry: s.TreeStore.pages.Entry) !void {
    switch (kind) {
        .pages_only => {},
        .queue_read_releases => {
            const receipt = try s.QueueReadRelease.entry(allocator, index, entry.key, entry.value, .{ .partition = context.partition, .next_lsn = context.next_lsn });
            try context.requireTarget(receipt.release.claim.claim.target);
            const content = try s.LogEvidence.decodeReference(entry.value);
            var name: [96]u8 = undefined;
            try markContent(workspace, try s.LogEvidence.key(content, &name), content);
        },
        .bitmap => {
            const prefix = try s.BitmapDirectory.prefixOf(entry.key);
            const reference = try s.BitmapDirectory.Reference.decode(entry.value);
            var directory: s.BitmapDirectory = .{ .store = index, .objects = index.store };
            var offsets = (try directory.read(prefix, reference)).iterator();
            while (offsets.next()) |low| if (((prefix << 16) | low) >= context.next_offset) return error.InvalidLogStorageGraph;
            var name: [96]u8 = undefined;
            try markContent(workspace, try s.BitmapDirectory.objectKey(reference, &name), .{ .bytes = reference.bytes, .sha256 = reference.digest });
        },
        .ordered_keys => {
            if (try s.OrderedKeyIndex.terminalValue(entry, prefix_bytes)) |value| _ = try s.StreamCompaction.decodeOffset(value, 0, context.next_offset);
            if (try s.OrderedKeyIndex.childIndex(entry, prefix_bytes)) |child| try workspace.enqueue(.{ .log_index = .{ .context = context, .reference = child, .kind = .ordered_keys, .prefix_bytes = prefix_bytes + entry.key.len } });
        },
        .queue_keys => {
            if (try s.OrderedKeyIndex.terminalValue(entry, prefix_bytes)) |value| {
                const head = try s.QueueIndex.Head.decode(value);
                if (head.last >= context.next_offset) return error.InvalidLogStorageGraph;
            }
            if (try s.OrderedKeyIndex.childIndex(entry, prefix_bytes)) |child| try workspace.enqueue(.{ .log_index = .{ .context = context, .reference = child, .kind = .queue_keys, .prefix_bytes = prefix_bytes + entry.key.len } });
        },
        .queue_items => {
            const item = try s.LogPartitionRecord.valueDecode(s.QueueItem, allocator, entry.value);
            try item.validate();
            if (!std.meta.eql(entry.key, try s.LogPartitionRecord.integerKey(item.offset)) or item.batch_next > context.next_offset or
                (item.next_key != null and item.next_key.? >= context.next_offset)) return error.InvalidLogStorageGraph;
            if (item.lease) |lease| try context.requireTarget(lease.target);
            if (item.blocked == .dead_letter) {
                const destination = item.blocked.dead_letter;
                if (!std.meta.eql(destination.object.scope, context.interpretation.object.scope) or
                    destination.object.branch != context.interpretation.object.branch or
                    std.meta.eql(destination.object, context.interpretation.object)) return error.InvalidQueueDestination;
                try workspace.enqueue(.{ .queue_destination = destination });
            }
        },
        .queue_sidecars => {
            const manifest = try s.Tack.decode(entry.value.data[0..entry.value.len]);
            try context.requireTarget(manifest.target);
            if (!std.meta.eql(entry.key, try s.LogPartitionRecord.integerKey(manifest.next)) or manifest.next > context.next_offset or
                manifest.accepted.partition != context.partition or manifest.accepted.next_lsn > context.next_lsn) return error.InvalidLogStorageGraph;
            try workspace.enqueue(.{ .queue_sidecar = .{ .context = context, .manifest = manifest } });
        },
        .batches, .receipts, .producer_receipts => {
            const evidence = try s.LogEvidence.load(allocator, index.store, entry.value);
            try context.requireTarget(evidence.target());
            if (evidence.accepted().partition != context.partition or evidence.accepted().next_lsn > context.next_lsn) return error.InvalidLogStorageGraph;
            switch (kind) {
                .receipts => if (!std.meta.eql(try context.owner(entry.key), evidence.operation())) return error.InvalidLogStorageGraph,
                .batches => {
                    if (evidence.outcome != .append) return error.InvalidLogStorageGraph;
                    const receipt = evidence.outcome.append;
                    if (receipt.append.capture) |capture| try workspace.enqueue(.{ .capture_manifest = capture.reference });
                    if (receipt.next > context.next_offset or !std.meta.eql(entry.key, try s.LogPartitionRecord.integerKey(receipt.next))) return error.InvalidLogStorageGraph;
                    const tree: s.TreeStore.pages.Tree(s.TreeStore) = .{ .store = index };
                    if (try tree.get(context.segments, entry.key)) |value| {
                        try workspace.enqueue(.{ .log_segment = .{ .context = context, .descriptor = try s.LogSegment.Descriptor.decode(value), .evidence = evidence } });
                    } else try workspace.enqueue(.{ .log_wal = .{ .context = context, .lsn = receipt.accepted.next_lsn - 1, .receipt = receipt } });
                },
                .producer_receipts => {
                    if (evidence.outcome != .append or evidence.outcome.append.append.producer == null or !std.meta.eql(entry.key, try s.LogPartitionRecord.producerKey(evidence.outcome.append.append, true))) return error.InvalidLogStorageGraph;
                },
                else => unreachable,
            }
            const content = try s.LogEvidence.decodeReference(entry.value);
            var name: [96]u8 = undefined;
            try markContent(workspace, try s.LogEvidence.key(content, &name), content);
            try workspace.enqueue(.{ .log_declaration = evidence.declared });
            if (evidence.outcome == .claim and evidence.outcome.claim.receipt.leases != null) try workspace.enqueue(.{ .queue_selection = .{ .context = context, .receipt = evidence.outcome.claim.receipt } });
        },
        .producers => {
            const producer = try s.LogPartitionRecord.valueDecode(c.protocol.StreamQueue.ProducerState, allocator, entry.value);
            try context.requireTarget(producer.target);
            if (entry.key.len != 24 or std.mem.readInt(u64, entry.key.data[0..8], .big) != producer.principal or !std.mem.eql(u8, entry.key.data[8..24], &producer.producer.id)) return error.InvalidLogStorageGraph;
        },
        .groups, .group_offsets => {
            const progress = try s.LogPartitionRecord.valueDecode(c.protocol.StreamQueue.GroupProgress, allocator, entry.value);
            try context.requireTarget(progress.target);
            const key = if (kind == .groups) try s.LogPartitionRecord.integerKey(progress.group.id) else try s.LogPartitionRecord.groupOffsetKey(progress);
            if (progress.next > context.next_offset or !std.meta.eql(entry.key, key)) return error.InvalidLogStorageGraph;
        },
        .transaction_pins => {
            const owner = try context.owner(entry.key);
            const pin = try s.LogTransaction.Pin.decode(entry.value);
            if (!pin.released) try workspace.enqueue(.{ .log_transaction_source = .{ .context = context, .handle = .{ .owner = owner, .content = pin.source } } });
        },
        .pins => {
            const owner = try context.owner(entry.key);
            const pin = try s.LogRead.Pin.decode(entry.value);
            if (!pin.released) try workspace.enqueue(.{ .log_read = .{ .context = context, .handle = .{ .owner = owner, .source = pin.source } } });
        },
    }
}

fn markDocumentBlob(allocator: std.mem.Allocator, context: DocumentContext, store: s.TransitObjectStore.ObjectStore, workspace: anytype, prefix: []const u8, content: d.Content) !void {
    try content.validate();
    var name: [96]u8 = undefined;
    const key = try std.fmt.bufPrint(&name, "{s}/{x}.data", .{ prefix, &content.sha256 });
    const meta = (try store.head(key)) orelse return error.DocumentStateObjectMissing;
    if (meta.size != content.bytes or !std.mem.eql(u8, &meta.sha256, &content.sha256)) return error.InvalidDocumentStorageGraph;
    try markContent(workspace, key, content);
    if (!std.mem.eql(u8, prefix, "document-states")) return;
    if (try s.DocumentLogicalState.isLogical(store, content)) {
        const state = try s.DocumentLogicalState.load(allocator, store, content);
        try context.requireTarget(state.target.partition);
        try workspace.enqueue(.{ .document_index = .{ .context = context, .reference = state.index.records, .kind = .logical_records } });
        try workspace.enqueue(.{ .document_index = .{ .context = context, .reference = state.index.ordered, .kind = .logical_ordered } });
    } else if (try s.DocumentRow.load(allocator, store, content)) |row| {
        try context.requireTarget(row.target.partition);
        try workspace.enqueue(.{ .document_declaration = row.declared });
        const payload_key = try std.fmt.bufPrint(&name, "document-payloads/{x}.data", .{&row.payload.sha256});
        const payload = try store.head(payload_key) orelse return error.DocumentStateObjectMissing;
        if (payload.size != row.payload.bytes or !std.meta.eql(payload.sha256, row.payload.sha256)) return error.InvalidDocumentStorageGraph;
        try markContent(workspace, payload_key, row.payload);
    }
}

fn enqueueDocumentRoots(workspace: anytype, context: DocumentContext, roots: s.DocumentTransaction.Roots) !void {
    for ([_]?s.TreeStore.pages.Reference{ roots.heads, roots.row_keys, roots.revisions, roots.replicas, roots.operations }, [_]DocumentIndexKind{ .documents, .row_keys, .revisions, .replicas, .operations }) |root, kind| {
        if (root) |ref| try workspace.enqueue(.{ .document_index = .{ .context = context, .reference = ref, .kind = kind } });
    }
}

fn documentEntry(allocator: std.mem.Allocator, index: *s.TreeStore, workspace: anytype, context: DocumentContext, kind: DocumentIndexKind, prefix_bytes: u16, entry: s.TreeStore.pages.Entry) !void {
    switch (kind) {
        .pages_only => {},
        .row_keys => {
            if (try s.OrderedKeyIndex.terminalValue(entry, prefix_bytes)) |value| _ = try s.DocumentRow.indexDocument(value);
            if (try s.OrderedKeyIndex.childIndex(entry, prefix_bytes)) |child| try workspace.enqueue(.{ .document_index = .{ .context = context, .reference = child, .kind = .row_keys, .prefix_bytes = prefix_bytes + entry.key.len } });
        },
        .logical_records => {
            if (entry.key.len != 32) return error.InvalidDocumentStorageGraph;
            const locator = try s.DocumentIndex.Locator.decode(entry.value);
            var name: [96]u8 = undefined;
            const key = try s.DocumentIndex.segmentKey(locator.segment, &name);
            const meta = try index.store.head(key) orelse return error.MissingDocumentSegment;
            if (meta.size != locator.length or !std.mem.eql(u8, &meta.sha256, &locator.segment)) return error.InvalidDocumentStorageGraph;
            try markContent(workspace, key, .{ .bytes = locator.length, .sha256 = locator.segment });
        },
        .logical_ordered => {
            // Canonical causal records have full keys <= 64 bytes. Preserve
            // the existing serialized maintenance cursor; this layout never
            // creates OrderedKeyIndex continuation directories.
            if (try s.OrderedKeyIndex.childIndex(entry, 0) != null) return error.InvalidDocumentStorageGraph;
        },
        .documents => {
            const parsed = try c.protocol.Json.parseFromSlice(s.DocumentPartition.DocumentHead, allocator, entry.value.slice());
            defer parsed.deinit();
            try parsed.value.validate();
            const cut = parsed.value.basis();
            const position = parsed.value.position();
            try context.requireTarget(cut.target.partition);
            if (entry.key.len != 16 or !std.mem.eql(u8, entry.key.data[0..16], &cut.target.document) or
                position.partition != context.partition or
                position.next_lsn > context.next_lsn) return error.InvalidDocumentStorageGraph;
            try markDocumentBlob(allocator, context, index.store, workspace, "document-states", cut.state);
        },
        .revisions => {
            const parsed = try c.protocol.Json.parseFromSlice(s.DocumentPartition.RevisionEntry, allocator, entry.value.slice());
            defer parsed.deinit();
            try parsed.value.operation.validate();
            if (!std.meta.eql(parsed.value.operation.scope, context.interpretation.object.scope) or parsed.value.lsn >= context.next_lsn or parsed.value.merge_epoch == 0) return error.InvalidDocumentStorageGraph;
            switch (parsed.value.kind) {
                .mutation => if (entry.key.len != 24) return error.InvalidDocumentStorageGraph,
                .checkpoint => if (entry.key.len != 32 or parsed.value.merge_epoch < 2 or parsed.value.merge_epoch != ~std.mem.readInt(u64, entry.key.data[24..32], .big)) return error.InvalidDocumentStorageGraph,
            }
            try markDocumentBlob(allocator, context, index.store, workspace, "document-states", parsed.value.state);
            try markDocumentBlob(allocator, context, index.store, workspace, "document-payloads", parsed.value.payload);
        },
        .replicas => {
            const parsed = try c.protocol.Json.parseFromSlice(c.protocol.DocumentOperation.ReplicaState, allocator, entry.value.slice());
            defer parsed.deinit();
            try parsed.value.validate();
            try context.requireTarget(parsed.value.target.partition);
            if (entry.key.len != 32 or
                !std.mem.eql(u8, entry.key.data[0..16], &parsed.value.target.document) or
                !std.mem.eql(u8, entry.key.data[16..32], &parsed.value.replica.id))
            {
                return error.InvalidDocumentStorageGraph;
            }
        },
        .operations => {
            const parsed = try c.protocol.Json.parseFromSlice(d.Content, allocator, entry.value.slice());
            defer parsed.deinit();
            const outcome = try s.DocumentEvidence.load(allocator, index.store, parsed.value);
            if (outcome == .rows) {
                try context.requireTarget(outcome.rows.request.basis.source.target);
                try markDocumentBlob(allocator, context, index.store, workspace, "document-payloads", outcome.rows.request.plan);
            }
            const expected_op = outcome.operation();
            if (!std.meta.eql(try context.owner(entry.key), expected_op)) return error.InvalidDocumentStorageGraph;
            var name: [96]u8 = undefined;
            try markContent(workspace, try s.DocumentEvidence.key(parsed.value, &name), parsed.value);
        },
        .reads => {
            const owner = try context.owner(entry.key);
            const parsed = try c.protocol.Json.parseFromSlice(s.DocumentPartition.PinEntry, allocator, entry.value.slice());
            defer parsed.deinit();
            try parsed.value.source.validate();
            if (!parsed.value.released) {
                switch (parsed.value.kind) {
                    .revision => try workspace.enqueue(.{ .document_read = .{ .context = context, .handle = .{ .owner = owner, .source = parsed.value.source } } }),
                    .transaction => try workspace.enqueue(.{ .document_transaction_source = .{ .context = context, .handle = .{ .owner = owner, .content = parsed.value.source } } }),
                    .collection => try workspace.enqueue(.{ .document_collection = .{ .context = context, .handle = .{ .owner = owner, .source = parsed.value.source } } }),
                }
            }
        },
    }
}

/// Advance one cursor, directory slot, or bounded object. At most three child
/// jobs are added. Caller publishes work, marks and this active cursor together;
/// any error discards all private cursor/root changes from this step.
pub fn step(allocator: std.mem.Allocator, index: *s.TreeStore, log: s.TransitLog.Log, work: *Work, workspace: anytype) !bool {
    switch (work.*) {
        .declaration, .evidence, .intent, .snapshot, .wal, .segment, .catalog_intent, .workload_intent, .connector_operation, .connector, .descriptor_operation, .descriptor, .foreign_input, .document_operation, .log_operation, .log_declaration, .queue_destination, .log_initialization, .log_segment, .log_wal, .document_declaration, .document_initialization, .document_read, .document_collection, .document_wal => if (try workspace.visited(try scope(work.*))) return true,
        else => {},
    }
    return switch (work.*) {
        .catalog_history => stepCatalogHistory(allocator, index, log, work, workspace),
        .historical, .historical_directory, .historical_walk, .branch => stepHistorical(allocator, index, work, workspace),
        .transaction => stepTransaction(allocator, index, log, work, workspace),
        .queue_transfer_plan, .capture_plan, .capture_manifest, .capture_source, .document_source => stepCapture(allocator, index, work, workspace),
        .transaction_walk, .transaction_savepoints, .transaction_controls, .transaction_intent, .transaction_document_intent, .document_transaction_actions, .document_preparation, .transaction_log_intent => stepTransactionWorkspace(allocator, index, log, work, workspace),
        .private_index, .transaction_journal, .transaction_directory, .table_preparation, .transaction_record_directories, .transaction_records => stepTransactionDirectory(allocator, index, log, work, workspace),
        .catalog_root, .catalog_walk, .catalog_intent, .workload_intent, .connector_operation, .connector, .descriptor_operation, .descriptor, .descriptor_sources, .foreign_input, .log_operation, .document_operation => stepCatalog(allocator, index, work, workspace),
        .log_declaration, .queue_destination, .log_partitions, .document_partitions, .log_initialization => stepLogDeclaration(allocator, index, log, work, workspace),
        .log_history, .log_root => stepLogHistory(allocator, index, log, work, workspace),
        .queue_schedule, .queue_timer_index, .queue_timer_run, .queue_selection, .queue_sidecar => stepQueue(allocator, index, work, workspace),
        .log_index, .log_compaction, .log_preparation, .log_actions, .log_transaction_source, .log_read, .log_archive_range, .log_segment, .log_wal => stepLogData(allocator, index, log, work, workspace),
        .document_declaration, .document_initialization, .document_history, .document_root, .document_index, .document_read, .document_transaction_source, .document_collection, .document_wal => stepDocument(allocator, index, log, work, workspace),
        .table_history, .table_root, .table_walk, .declaration, .evidence, .intent, .snapshot_copy, .snapshot, .wal, .segment => stepTable(allocator, index, log, work, workspace),
    };
}

noinline fn stepCatalogHistory(allocator: std.mem.Allocator, index: *s.TreeStore, log: s.TransitLog.Log, work: *Work, workspace: anytype) !bool {
    var key_buffer: [96]u8 = undefined;
    switch (work.*) {
        .catalog_history => |*walk| {
            const record = try walk.next(allocator, log) orelse return true;
            try workspace.enqueue(.{ .catalog_root = .{ .root = record.root } });
            if (record.action == .operation) try workspace.enqueue(.{ .catalog_intent = .{ .configuration = record.root.configuration, .operation = record.action.operation } });
            if (record.action == .connector) {
                var tree: s.TreeStore.pages.Tree(s.TreeStore) = .{ .store = index };
                const operation = record.action.connector;
                const latest = try tree.get(walk.cut.root.operations, try r.operationKey(operation.binding.identity)) orelse return error.InvalidSourceDeclaration;
                if (latest.len != 8) return error.InvalidSourceDeclaration;
                if (std.mem.readInt(u64, latest.data[0..8], .little) + 1 == operation.position.next_lsn)
                    try workspace.enqueue(.{ .connector_operation = .{ .configuration = record.root.configuration, .operation = operation } });
            }
            if (record.action == .descriptor) try workspace.enqueue(.{ .descriptor_operation = .{ .configuration = record.root.configuration, .operation = record.action.descriptor } });
            if (record.action == .document) try workspace.enqueue(.{ .document_operation = .{ .configuration = record.root.configuration, .operation = record.action.document } });
            if (record.action == .log) try workspace.enqueue(.{ .log_operation = .{ .configuration = record.root.configuration, .operation = record.action.log } });
            if (record.action == .client_token and record.action.client_token.receipt.binding.intent == .workload)
                try workspace.enqueue(.{ .workload_intent = record.action.client_token.receipt.binding.intent.workload });
            if (record.action == .client_token and record.action.client_token.receipt.binding.intent == .branch and !record.action.client_token.pending and !record.action.client_token.cancel)
                try workspace.enqueue(.{ .branch = .{ .root = record.root, .progress = record.action.client_token } });
            if (record.action == .client_token and record.action.client_token.receipt.binding.intent == .history)
                try workspace.enqueue(.{ .historical = .{ .root = record.root, .progress = record.action.client_token } });
            if (record.action == .client_token and record.action.client_token.receipt.binding.intent == .transaction_call) {
                const call = record.action.client_token.receipt.binding.intent.transaction_call;
                if (call.work == .statement) try workspace.enqueue(.{ .transaction_intent = call.work.statement.request });
                if (call.work == .document_statement) try workspace.enqueue(.{ .transaction_document_intent = call.work.document_statement.request });
                if (call.work == .log_statement) try workspace.enqueue(.{ .transaction_log_intent = call.work.log_statement.request });
            }
            if (record.action == .client_token and record.action.client_token.receipt.binding.intent == .external) {
                const progress = record.action.client_token;
                var tree: s.TreeStore.pages.Tree(s.TreeStore) = .{ .store = index };
                const latest = try tree.get(walk.cut.root.client_tokens, try s.TreeStore.pages.Key.init(&try progress.receipt.binding.key.digest())) orelse return error.InvalidClientToken;
                if (latest.len != 8) return error.InvalidClientToken;
                if (std.mem.readInt(u64, latest.data[0..8], .little) + 1 == progress.revision.next_lsn) {
                    if (progress.capture) |source| {
                        if (source.publication) |publication| {
                            const reference = try publication.stored();
                            const path = try c.DirectRecord.key(reference, &key_buffer);
                            // Registration precedes the put; the saved plan is
                            // sufficient to retry an unaccepted transaction.
                            if (try index.store.head(path) != null) try markContent(workspace, path, reference.content);
                        }
                        if (source.phase != .closed and source.phase != .published and source.phase != .aborted) {
                            const owner = try progress.receipt.binding.key.digest();
                            if (source.root) |reference| try workspace.enqueue(.{ .capture_source = .{
                                .walk = try .init(walk.cut.root, .{ .reference = reference, .kind = .values }),
                                .owner = owner,
                                .source_bytes = source.descriptor.evidence.body.bytes,
                                .ready_bytes = source.ready_bytes,
                            } });
                            if (source.staged) |chunk| {
                                const path = try s.CaptureChunks.key(owner, chunk, &key_buffer);
                                if (try index.store.head(path) != null) try markContent(workspace, path, chunk.content);
                            }
                            if (source.manifest) |manifest| {
                                const reference: c.DirectRecord.Reference = .{ .scope = progress.receipt.binding.key.scope(), .format = c.DirectSourceCapture.manifest_format, .content = manifest };
                                const path = try c.DirectRecord.key(reference, &key_buffer);
                                if (source.phase != .sealing or try index.store.head(path) != null) try markContent(workspace, path, manifest);
                            }
                        }
                    }
                    if (progress.source) |source| if (source.phase != .closed) {
                        const owner = try progress.receipt.binding.key.digest();
                        if (source.root) |reference| try workspace.enqueue(.{ .document_source = .{
                            .walk = try .init(walk.cut.root, .{ .reference = reference, .kind = .values }),
                            .owner = owner,
                            .source_bytes = source.descriptor.source.bytes,
                            .ready_bytes = source.ready_bytes,
                        } });
                        if (source.staged) |chunk| {
                            const path = try s.DocumentSource.key(owner, chunk, &key_buffer);
                            if (try index.store.head(path) != null) try markContent(workspace, path, chunk.content);
                        }
                    };
                    if (progress.original) |original| if (original.phase != .closed) {
                        const reference = progress.receipt.binding.intent.external.record;
                        const path = try c.DirectRecord.key(reference, &key_buffer);
                        if (original.phase != .reserved or try index.store.head(path) != null)
                            try markContent(workspace, path, reference.content);
                    };
                    if (progress.record) |reference| if (reference.format == c.DirectProgressRecord.format)
                        try markContent(workspace, try c.DirectRecord.key(reference, &key_buffer), reference.content);
                    if (progress.staged) |staged| {
                        const path = try c.DirectRecord.key(staged.reference, &key_buffer);
                        // A reservation may have no bytes. Subsequent creation
                        // receives a newer allocation epoch; current ready bytes
                        // above must always exist and pass the mark validation.
                        if (try index.store.head(path) != null) try markContent(workspace, path, staged.reference.content);
                    }
                }
            }
            if (record.action == .client_token and record.action.client_token.receipt.binding.intent == .transaction) {
                // Replay retains historical catalog directories. Private workspace
                // data belongs only to the latest accepted token at this cut.
                const key = try s.TreeStore.pages.Key.init(&try record.action.client_token.receipt.binding.key.digest());
                var tree: s.TreeStore.pages.Tree(s.TreeStore) = .{ .store = index };
                const latest = try tree.get(walk.cut.root.client_tokens, key) orelse return error.InvalidClientToken;
                if (latest.len != 8) return error.InvalidClientToken;
                if (std.mem.readInt(u64, latest.data[0..8], .little) + 1 == record.action.client_token.revision.next_lsn)
                    try workspace.enqueue(.{ .transaction = .{ .root = walk.cut.root, .progress = record.action.client_token } });
            }
            return false;
        },
        else => unreachable,
    }
    return true;
}

noinline fn stepHistorical(allocator: std.mem.Allocator, index: *s.TreeStore, work: *Work, workspace: anytype) !bool {
    var key_buffer: [96]u8 = undefined;
    switch (work.*) {
        .historical => |*value| {
            const intent = value.progress.receipt.binding.intent.history;
            const state = try c.DirectHistory.State.load(allocator, index.store, value.progress);
            const selected = switch (value.slot) {
                0 => intent.selection,
                1 => state.retained orelse return true,
                else => return true,
            };
            try workspace.enqueue(.{ .historical_directory = .{ .catalog = value.root, .owner = if (value.slot == 0) intent.selectionOwner() else intent.identity(), .branch = intent.connection.branch, .kind = if (value.slot == 0) intent.selectionKind() else .retained, .reference = selected } });
            value.slot += 1;
            return false;
        },
        .historical_directory => |*value| {
            const H = c.DirectHistoryDirectory;
            var directory = try H.init(allocator, index.store, value.owner, value.branch, value.kind, @max(try value.reference.total(), 1), 0, 1);
            defer directory.deinit();
            try directory.restore(value.reference);
            if (value.slot == 0) try markContent(workspace, try H.objectKey(value.reference.content, &key_buffer), value.reference.content);
            const roots = [_]?s.TreeStore.pages.Reference{ directory.root.objects, directory.root.names, directory.root.namespaces, directory.root.namespace_names, directory.root.descriptors, directory.root.descriptor_names, directory.root.descriptor_namespaces, directory.root.descriptor_namespace_names };
            if (value.slot == roots.len) return true;
            if (roots[value.slot]) |reference| try workspace.enqueue(.{ .historical_walk = .{ .root = directory.root, .descriptors = value.slot == 4, .walk = try .init(value.catalog, .{ .reference = reference, .kind = if (value.slot == 0 or value.slot == 4) .values else .pages_only }) } });
            value.slot += 1;
            return false;
        },
        .historical_walk => |*value| {
            const edge = try value.walk.next(allocator, index) orelse return true;
            switch (edge) {
                .page => |page| {
                    try markPage(index, workspace, page.reference);
                    if (try workspace.visited(try scope(.{ .historical = value.root, .page = page }))) try value.walk.skip();
                },
                .value => |entry| {
                    const H = c.DirectHistoryDirectory;
                    const content = try H.contentOf(entry.value);
                    if (value.descriptors) {
                        const binding = try H.load(index.store, H.DescriptorEntry, content);
                        try binding.validate(value.root.owner, value.root.branch);
                        if (entry.key.len != 8 or std.mem.readInt(u64, entry.key.data[0..8], .big) != binding.declaration.interpretation.object.object) return error.InvalidHistoricalDirectory;
                        try markContent(workspace, try H.objectKey(content, &key_buffer), content);
                        try workspace.enqueue(.{ .descriptor = binding.declaration });
                        return false;
                    }
                    const binding = try H.load(index.store, H.Entry, content);
                    try binding.validate(value.root.owner, value.root.branch, value.root.kind);
                    if (entry.key.len != 8 or std.mem.readInt(u64, entry.key.data[0..8], .big) != binding.source.interpretation.object.object) return error.InvalidHistoricalDirectory;
                    try markContent(workspace, try H.objectKey(content, &key_buffer), content);
                    // Retained control history preserves interpretation evidence.
                    // Current Table pin state separately owns data retention;
                    // an earlier acquisition record must not resurrect releases.
                    try workspace.enqueue(.{ .declaration = binding.declaration });
                },
                .declaration => return error.InvalidHistoricalDirectory,
            }
            return false;
        },
        .branch => |value| {
            const state = try c.DirectBranch.State.load(allocator, index.store, value.progress);
            const head = state.head orelse return error.InvalidBranchState;
            const intent = value.progress.receipt.binding.intent.branch;
            const manifest = try s.BranchSnapshot.loadManifest(index.store, head.reference);
            try intent.validateManifest(manifest, value.progress.receipt.position);
            var directory = try s.BranchSnapshot.init(allocator, index.store, state.branch, intent.identity(), 1, 0, 1);
            defer directory.deinit();
            try directory.restore(manifest.objects);
            const entry = try directory.get(intent.source.interpretation.object.object) orelse return error.IncompleteBranchDirectory;
            if (directory.root.count != 1 or !std.meta.eql(entry.source, intent.source)) return error.InvalidBranchState;
            // Historical publication evidence outlives the data pin. Opening
            // that pin here would make collection fail after retirement.
            const entry_content = try directory.entryContent(intent.source.interpretation.object.object) orelse return error.IncompleteBranchDirectory;
            try markContent(workspace, try s.BranchSnapshot.objectKey(entry_content, &key_buffer), entry_content);
            try markContent(workspace, try s.BranchSnapshot.objectKey(head.reference.content, &key_buffer), head.reference.content);
            try markContent(workspace, try s.BranchSnapshot.objectKey(manifest.objects.content, &key_buffer), manifest.objects.content);
            // Table live-pin traversal retains the data/archive closure. This
            // additional root protects the branch's own paged source directory.
            try enqueueCatalogWalk(workspace, try .init(value.root, .{ .reference = directory.root.entries.?, .kind = .pages_only }));
        },
        else => unreachable,
    }
    return true;
}

noinline fn stepTransaction(allocator: std.mem.Allocator, index: *s.TreeStore, log: s.TransitLog.Log, work: *Work, workspace: anytype) !bool {
    var key_buffer: [96]u8 = undefined;
    switch (work.*) {
        .transaction => |*value| {
            const progress = value.progress;
            const begin = progress.receipt.binding.intent.transaction.begin;
            if (value.slot == 0) {
                if (progress.receipt.binding.intent.transaction.purpose == .queue_transfer) try workspace.enqueue(.{ .queue_transfer_plan = progress });
                if (progress.receipt.binding.intent.transaction.purpose == .source_capture) try workspace.enqueue(.{ .capture_plan = progress });
                var selected = try s.TransactionDirectory.init(allocator, index.store, begin.identity, .participants, begin.limits.participants, 0, 1);
                defer selected.deinit();
                try selected.restore(begin.objects);
                try markContent(workspace, try s.TransactionDirectory.objectKey(begin.objects.content, &key_buffer), begin.objects.content);
                if (selected.root.entries) |reference| try enqueueCatalogWalk(workspace, try .init(value.root, .{ .reference = reference, .kind = .pages_only }));
            } else {
                if (progress.record == null) return true;
                const control = if (progress.record.?.format == c.DirectTransactionControl.format) try c.DirectTransactionControl.load(allocator, index.store, progress) else null;
                if (value.slot == 10) {
                    if (control) |state| {
                        try workspace.enqueue(.{ .transaction_directory = .{ .catalog = value.root, .identity = begin.identity, .directory = state.binding.attempt.participants, .kind = .participants } });
                        if (state.preparations) |directory| try workspace.enqueue(.{ .transaction_directory = .{ .catalog = value.root, .identity = begin.identity, .directory = directory, .kind = .preparations } });
                        // A decision may have reached WAL before catalog progress.
                        if (try log.tail(progress.receipt.coordination.?) != 0) try workspace.enqueue(.{ .transaction_journal = progress.receipt.coordination.? });
                    }
                    return true;
                }
                const head = if (control) |state| state.workspace else try W.recover(allocator, index.store, progress);
                if (head == null) {
                    value.slot += 1;
                    return false;
                }
                const retained = head.?;
                switch (value.slot) {
                    1 => {
                        var sources = try s.TransactionDirectory.init(allocator, index.store, begin.identity, .sources, begin.limits.participants, 0, 1);
                        defer sources.deinit();
                        try sources.restore(retained.acquired.cut.sources);
                        try markContent(workspace, try s.TransactionDirectory.objectKey(retained.acquired.cut.sources.content, &key_buffer), retained.acquired.cut.sources.content);
                        if (sources.root.entries) |reference| try enqueueCatalogWalk(workspace, try .init(value.root, .{ .reference = reference, .kind = .pages_only }));
                        if (retained.acquired.catalog) |catalog| try workspace.enqueue(.{ .historical_directory = .{ .catalog = value.root, .owner = begin.identity.begin, .branch = progress.receipt.binding.key.connection.branch, .kind = .retained, .reference = catalog } });
                    },
                    2, 3 => if (if (value.slot == 2 and (control == null or !control.?.cleanup_complete)) retained.tables else if (value.slot == 3) retained.statements else null) |reference| {
                        try workspace.enqueue(.{ .transaction_walk = .{ .walk = try .init(value.root, .{ .reference = reference, .kind = .values }), .head = retained, .scope = progress.receipt.binding.key.scope(), .tables = value.slot == 2 } });
                    },
                    4 => if (retained.pending) |request| {
                        switch (request) {
                            .state => |state| try workspace.enqueue(.{ .transaction_intent = state }),
                            .document => |document| try workspace.enqueue(.{ .transaction_document_intent = document }),
                            .log => |pending_log| try workspace.enqueue(.{ .transaction_log_intent = pending_log }),
                        }
                    },
                    5 => if (retained.controls) |reference| {
                        try workspace.enqueue(.{ .transaction_controls = .{ .walk = try .init(value.root, .{ .reference = reference, .kind = .values }), .head = retained, .scope = progress.receipt.binding.key.scope() } });
                    },
                    6 => if (control == null or !control.?.cleanup_complete) {
                        if (retained.savepoints) |reference| try workspace.enqueue(.{ .transaction_savepoints = .{ .root = value.root, .head = retained, .scope = progress.receipt.binding.key.scope(), .next = reference, .depth = retained.savepoint_count } });
                    },
                    7 => if (control == null or !control.?.cleanup_complete) {
                        if (retained.pending_control) |pending| if (pending.tables) |reference| {
                            try workspace.enqueue(.{ .transaction_walk = .{ .walk = try .init(value.root, .{ .reference = reference, .kind = .values }), .head = retained, .scope = progress.receipt.binding.key.scope(), .tables = true } });
                        };
                    },
                    8 => if (control == null or !control.?.cleanup_complete) {
                        if (retained.logs) |directory| try workspace.enqueue(.{ .transaction_directory = .{ .catalog = value.root, .identity = begin.identity, .directory = directory, .kind = .participants } });
                    },
                    9 => {
                        const records = try c.DirectTransactionRecord.directory(allocator, index, value.root.transaction_records, progress.receipt.binding.key);
                        // Historical token versions never revive closed ownership.
                        // Committed result records retain independently of mutable
                        // output Tables; only completed abort cleanup closes them.
                        const retain = control == null or !control.?.cleanup_complete or control.?.decision.?.outcome != .aborted;
                        if (records.entries) |reference| try workspace.enqueue(.{ .transaction_records = .{ .walk = try .init(value.root, .{ .reference = reference, .kind = .values }), .scope = progress.receipt.binding.key.scope(), .retain = retain } });
                    },
                    else => return error.InvalidTableStorageGraph,
                }
            }
            value.slot += 1;
            return false;
        },
        else => unreachable,
    }
    return true;
}

noinline fn stepCapture(allocator: std.mem.Allocator, index: *s.TreeStore, work: *Work, workspace: anytype) !bool {
    var key_buffer: [96]u8 = undefined;
    switch (work.*) {
        .queue_transfer_plan => |progress| {
            const plan = try c.DirectQueueTransferPlan.fromReceipt(allocator, index.store, progress.receipt);
            var source = try s.LogDeclaration.resolve(allocator, index.store, plan.transfer.target().interpretation);
            defer source.deinit();
            var destination = try s.LogDeclaration.resolve(allocator, index.store, plan.transfer.destination.target.interpretation);
            defer destination.deinit();
            try workspace.enqueue(.{ .log_declaration = try source.stored() });
            try workspace.enqueue(.{ .log_declaration = try destination.stored() });
            if (progress.pending) {
                const bytes = (try c.DirectTransactionLogWork.loadPayload(allocator, index.store, .{ .queue_transfer = plan.transfer })).?;
                defer allocator.free(bytes);
                const content = plan.transfer.destination.payload;
                try markContent(workspace, try s.LogTransactionActions.payloadKey(content, &key_buffer), content);
            }
        },
        .capture_plan => |progress| {
            const plan = try c.DirectSourcePublication.load(allocator, index.store, progress.receipt.binding.intent.transaction.purpose.source_capture);
            try plan.requireReceipt(progress.receipt);
            if (progress.pending) {
                const manifest = try c.DirectSourceCapture.Manifest.load(allocator, index.store, plan.reference);
                var declaration = try s.LogDeclaration.resolve(allocator, index.store, plan.reference.destination);
                defer declaration.deinit();
                var buffer: [c.fuze.TableRow.max_bytes]u8 = undefined;
                const payload = try plan.envelope(allocator, manifest.evidence, &declaration, &buffer);
                const content = s.LogBatch.content(payload);
                try markContent(workspace, try s.LogTransactionActions.payloadKey(content, &key_buffer), content);
            }
        },
        .capture_manifest => |reference| {
            const manifest = try c.DirectSourceCapture.Manifest.load(allocator, index.store, reference);
            try markContent(workspace, try c.DirectSourceCapture.Manifest.key(reference.manifest, &key_buffer), reference.manifest);
            if (manifest.inventory) |inventory| try workspace.enqueue(.{ .capture_source = .{
                .walk = .initValues(inventory),
                .owner = manifest.candidate,
                .source_bytes = manifest.evidence.body.bytes,
                .ready_bytes = manifest.evidence.body.bytes,
            } });
        },
        .capture_source => |*value| {
            const edge = try value.walk.next(allocator, index) orelse {
                if (value.next_offset != value.ready_bytes) return error.InvalidSourceCaptureState;
                return true;
            };
            switch (edge) {
                .page => |page| try markPage(index, workspace, page.reference),
                .declaration => return error.InvalidSourceCaptureState,
                .value => |entry| {
                    const chunk = try s.CaptureChunks.Chunk.fromEntry(entry.key, entry.value, value.source_bytes);
                    if (chunk.offset != value.next_offset or chunk.content.bytes > value.ready_bytes - value.next_offset) return error.InvalidSourceCaptureState;
                    try markContent(workspace, try s.CaptureChunks.key(value.owner, chunk, &key_buffer), chunk.content);
                    value.next_offset += chunk.content.bytes;
                },
            }
            return false;
        },
        .document_source => |*value| {
            const edge = try value.walk.next(allocator, index) orelse {
                if (value.next_offset != value.ready_bytes) return error.InvalidDocumentSourceState;
                return true;
            };
            switch (edge) {
                .page => |page| try markPage(index, workspace, page.reference),
                .declaration => return error.InvalidDocumentSourceState,
                .value => |entry| {
                    const chunk = try s.DocumentSource.Chunk.fromEntry(entry.key, entry.value, value.source_bytes);
                    if (chunk.offset != value.next_offset or chunk.content.bytes > value.ready_bytes - value.next_offset) return error.InvalidDocumentSourceState;
                    try markContent(workspace, try s.DocumentSource.key(value.owner, chunk, &key_buffer), chunk.content);
                    value.next_offset += chunk.content.bytes;
                },
            }
            return false;
        },
        else => unreachable,
    }
    return true;
}

noinline fn stepTransactionWorkspace(allocator: std.mem.Allocator, index: *s.TreeStore, log: s.TransitLog.Log, work: *Work, workspace: anytype) !bool {
    var key_buffer: [96]u8 = undefined;
    switch (work.*) {
        .transaction_walk => |*value| {
            const edge = try value.walk.next(allocator, index) orelse return true;
            switch (edge) {
                .page => |page| try markPage(index, workspace, page.reference),
                .declaration => return error.InvalidTableStorageGraph,
                .value => |entry| {
                    const format = if (value.tables) W.table_format else W.statement_format;
                    const reference = try W.referenceOf(entry.value, value.scope, format);
                    if (value.tables) {
                        const state = try W.load(s.TableWorkspace.State, allocator, index.store, reference, value.scope, format);
                        try state.validate();
                        if (!std.meta.eql(state.begin, value.head.acquired.cut.begin) or state.last_statement > value.head.last_statement or
                            !std.meta.eql(entry.key, try W.idKey(state.root.interpretation.object.object))) return error.InvalidTableStorageGraph;
                        // Private positions are not public WAL positions. Use the
                        // real latest accepted owner's archive for old WAL locators.
                        const tail = try log.tail(state.root.partition);
                        if (tail == 0) return error.InvalidTableStorageGraph;
                        var batch = try log.read(allocator, state.root.partition, tail - 1, 1);
                        defer batch.deinit();
                        if (batch.frames.len != 1) return error.TableHistoryMissing;
                        const accepted = (try s.TablePartitionRecord.decodeFrame(allocator, batch.frames[0], state.root.partition, tail - 1)).record.root;
                        if (!std.meta.eql(accepted.interpretation.object, state.root.interpretation.object)) return error.InvalidTableStorageGraph;
                        try workspace.enqueue(.{ .table_root = .{ .root = state.root, .archive = accepted.archive, .role = .workspace } });
                    } else {
                        const stored = try W.load(W.StatementCompletion, allocator, index.store, reference, value.scope, format);
                        try stored.validate();
                        const request = stored.request();
                        if (!std.meta.eql(request.statement().transaction, value.head.acquired.cut.begin.identity) or
                            request.statement().sequence > value.head.last_statement or !std.meta.eql(entry.key, try W.idKey(request.statement().sequence))) return error.InvalidTableStorageGraph;
                        switch (request) {
                            .state => |pending_state| try workspace.enqueue(.{ .transaction_intent = pending_state }),
                            .document => |document| try workspace.enqueue(.{ .transaction_document_intent = document }),
                            .log => |pending_log| try workspace.enqueue(.{ .transaction_log_intent = pending_log }),
                        }
                    }
                },
            }
            return false;
        },
        .transaction_savepoints => |*value| {
            const reference = value.next orelse return true;
            const saved = try c.DirectTransactionSavepoint.load(allocator, index.store, value.scope, reference, value.head);
            if (saved.depth != value.depth) return error.InvalidTableStorageGraph;
            if (saved.tables) |tables| try workspace.enqueue(.{ .transaction_walk = .{ .walk = try .init(value.root, .{ .reference = tables, .kind = .values }), .head = value.head, .scope = value.scope, .tables = true } });
            if (saved.logs) |directory| try workspace.enqueue(.{ .transaction_directory = .{ .catalog = value.root, .identity = saved.transaction, .directory = directory, .kind = .participants } });
            value.next = saved.previous;
            value.depth -= 1;
            return value.next == null;
        },
        .transaction_controls => |*value| {
            const edge = try value.walk.next(allocator, index) orelse return true;
            switch (edge) {
                .page => |page| try markPage(index, workspace, page.reference),
                .declaration => return error.InvalidTableStorageGraph,
                .value => |entry| {
                    const format = c.DirectTransactionSavepoint.result_format;
                    const result = try W.load(c.DirectTransactionSavepoint.Result, allocator, index.store, try W.referenceOf(entry.value, value.scope, format), value.scope, format);
                    try result.validate();
                    if (!std.meta.eql(result.request.transaction, value.head.acquired.cut.begin.identity) or result.request.sequence > value.head.last_control or
                        !std.meta.eql(entry.key, try W.idKey(result.request.sequence)) or result.completed == null) return error.InvalidTableStorageGraph;
                },
            }
            return false;
        },
        .transaction_intent => |request| {
            try request.validate();
            var intent = try s.TableDmlIntent.load(allocator, index.store, request.intent);
            defer intent.deinit();
            try request.binding.requireSame(intent.request.binding);
            try markContent(workspace, try s.TableDmlIntent.key(request.intent, &key_buffer), request.intent);
            try workspace.enqueue(.{ .declaration = intent.request.interpretation });
        },
        .transaction_document_intent => |v| {
            try v.validate();
            if (v.work.content()) |payload| try markContent(workspace, try c.DirectTransactionDocumentWork.payloadKey(payload, &key_buffer), payload);
        },
        .document_transaction_actions => |*v| {
            const actions = s.DocumentTransactionActions;
            const root = try actions.load(index.store, v.identity, v.directory);
            if (!std.meta.eql(root.workspace.guard, v.guard)) return error.InvalidDocumentTransaction;
            const target = v.guard.source.target;
            if (v.after == null) {
                try markContent(workspace, try actions.objectKey(v.directory.content, &key_buffer), v.directory.content);
                const context: DocumentContext = .{ .interpretation = target.interpretation, .ordinal = target.partition, .partition = root.workspace.position.partition, .next_lsn = root.workspace.position.next_lsn, .archive = .empty };
                try workspace.enqueue(.{ .document_index = .{ .context = context, .reference = root.entries, .kind = .pages_only } });
                try enqueueDocumentRoots(workspace, context, root.workspace.roots);
            }
            if (try actions.next(index, root, v.after)) |item| {
                try markContent(workspace, try actions.objectKey(item.content, &key_buffer), item.content);
                if (item.entry.change.content()) |payload| {
                    try markContent(workspace, try c.DirectTransactionDocumentWork.payloadKey(payload, &key_buffer), payload);
                }
                v.after = item.entry.statement.sequence;
                v.seen += 1;
                if (v.seen > root.count) return error.InvalidDocumentTransaction;
                return false;
            }
            if (v.seen != root.count) return error.InvalidDocumentTransaction;
        },
        .document_preparation => |handle| {
            const prepared_doc = try s.DocumentTransaction.loadPreparation(index.store, handle);
            try markContent(workspace, try s.DocumentTransaction.preparationKey(handle.content, &key_buffer), handle.content);
            const root = prepared_doc.predecessor;
            var context = try DocumentContext.fromRoot(root, root.archive orelse .empty);
            context.next_lsn = (try prepared_doc.preparedPosition()).next_lsn;
            try workspace.enqueue(.{ .document_transaction_source = .{ .context = context, .handle = prepared_doc.source } });
            try enqueueDocumentRoots(workspace, context, prepared_doc.successor);
            try workspace.enqueue(.{ .document_transaction_actions = .{ .identity = prepared_doc.binding.begin.identity, .guard = prepared_doc.guard, .directory = prepared_doc.actions } });
        },
        .transaction_log_intent => |request| {
            try request.validate();
            if (try c.DirectTransactionLogWork.loadPayload(allocator, index.store, request.work)) |bytes| {
                defer allocator.free(bytes);
                const content = request.work.appendPayload().?.payload;
                try markContent(workspace, try s.LogTransactionActions.payloadKey(content, &key_buffer), content);
            }
        },
        else => unreachable,
    }
    return true;
}

noinline fn stepTransactionDirectory(allocator: std.mem.Allocator, index: *s.TreeStore, log: s.TransitLog.Log, work: *Work, workspace: anytype) !bool {
    var key_buffer: [96]u8 = undefined;
    switch (work.*) {
        .private_index => |*value| {
            const page = try index.load(value.reference);
            if (value.height) |height| if (page.height != height) return error.InvalidTableStorageGraph;
            if (value.slot > page.count) return error.InvalidTableStorageGraph;
            if (!value.marked) {
                if (value.slot != 0) return error.InvalidTableStorageGraph;
                try markPage(index, workspace, value.reference);
                if (try workspace.visited(try scope(.{ .private_index = value.reference }))) return true;
                value.marked = true;
                return false;
            }
            if (value.slot == page.count) return true;
            if (page.body == .branch) try workspace.enqueue(.{ .private_index = .{ .reference = page.body.branch[value.slot].?.reference, .height = page.height - 1 } });
            value.slot += 1;
            return false;
        },
        .transaction_journal => |partition| {
            const binding = try s.TransactionDecisionLog.frozenBinding(allocator, log, partition);
            var journal = try s.TransactionDecisionLog.init(allocator, log, index.store, partition, binding);
            try journal.recover();
            var batch = try log.read(allocator, binding.begin.catalog.partition, binding.begin.catalog.next_lsn - 1, 1);
            defer batch.deinit();
            if (batch.frames.len != 1) return error.CatalogHistoryMissing;
            const catalog = (try CatalogStore.decodeFrame(allocator, batch.frames[0], binding.begin.catalog.partition, binding.begin.catalog.next_lsn - 1)).root;
            try workspace.enqueue(.{ .transaction_directory = .{ .catalog = catalog, .identity = binding.begin.identity, .directory = binding.attempt.participants, .kind = .participants } });
            if (journal.decision) |decision| try workspace.enqueue(.{ .transaction_directory = .{ .catalog = catalog, .identity = binding.begin.identity, .directory = decision.prepared, .kind = .preparations } });
        },
        .transaction_directory => |*value| {
            var directory = try s.TransactionDirectory.init(allocator, index.store, value.identity, value.kind, @max(1, value.directory.count), 0, 1);
            defer directory.deinit();
            try directory.restore(value.directory);
            if (!value.started) {
                try markContent(workspace, try s.TransactionDirectory.objectKey(value.directory.content, &key_buffer), value.directory.content);
                if (directory.root.entries) |reference| try enqueueCatalogWalk(workspace, try .init(value.catalog, .{ .reference = reference, .kind = .pages_only }));
                value.started = true;
                return false;
            }
            const page = try directory.page(value.after);
            const entry = page.entries[0] orelse return true;
            switch (entry) {
                .prepared => |prepared| switch (prepared.predecessor) {
                    .state => {
                        _ = try prepared.predecessor.requirePagedState();
                        try workspace.enqueue(.{ .table_preparation = .{ .reference = .{ .content = prepared.successor } } });
                    },
                    .log => try workspace.enqueue(.{ .log_preparation = .{ .reference = .{ .content = prepared.successor } } }),
                    .document => try workspace.enqueue(.{ .document_preparation = .{ .owner = value.identity.begin, .content = prepared.successor } }),
                },
                .participant => |participant| {
                    if (participant == .document) {
                        if (participant.document.actions) |actions| try workspace.enqueue(.{ .document_transaction_actions = .{ .identity = value.identity, .guard = participant.document.guard, .directory = actions } });
                    }
                    if (participant == .log) {
                        if (participant.log.actions) |actions| try workspace.enqueue(.{ .log_actions = .{ .identity = value.identity, .guard = participant.log.guard, .directory = actions } });
                    }
                },
                // Partition pin directories trace retained source content until
                // release. A terminal catalog receipt may outlive that content.
                .source => {},
            }
            value.after = entry.cursor();
            return false;
        },
        .table_preparation => |value| {
            const preparation = try s.TableTransaction.load(allocator, index.store, value.reference);
            try markContent(workspace, try s.TableTransaction.key(value.reference, &key_buffer), value.reference.content);
            if (value.archive) |archive| try workspace.enqueue(.{ .table_root = .{ .root = preparation.workspace.root, .archive = archive, .role = .workspace } });
        },
        .transaction_record_directories => |*value| {
            const edge = try value.walk.next(allocator, index) orelse return true;
            switch (edge) {
                .page => |page| {
                    try markPage(index, workspace, page.reference);
                    if (try workspace.visited(try scope(.{ .transaction_record_directory = page.reference }))) try value.walk.skip();
                },
                .value => |entry| {
                    const directory = try r.fromValue(c.DirectTransactionRecord.Directory, allocator, entry.value);
                    try directory.validate();
                    if (entry.key.len != 32) return error.InvalidTransactionRecord;
                    // Replay validates historical registration transitions. It
                    // needs inventory metadata, never abandoned payload bytes.
                    if (directory.entries) |reference| try enqueueCatalogWalk(workspace, try .init(value.root, .{ .reference = reference, .kind = .pages_only }));
                },
                .declaration => return error.InvalidTransactionRecord,
            }
            return false;
        },
        .transaction_records => |*value| {
            const edge = try value.walk.next(allocator, index) orelse return true;
            switch (edge) {
                .page => |page| try markPage(index, workspace, page.reference),
                .value => |entry| {
                    const record = try r.fromValue(c.DirectTransactionRecord.Entry, allocator, entry.value);
                    try record.validate();
                    if (!std.meta.eql(entry.key, try c.DirectTransactionRecord.entryKey(record.content))) return error.InvalidTransactionRecord;
                    if (value.retain) {
                        const reference: c.DirectRecord.Reference = .{ .scope = value.scope, .format = c.DirectTransactionRecord.format, .content = record.content };
                        const path = try c.DirectRecord.key(reference, &key_buffer);
                        // Reservation can precede physical creation. If absent,
                        // a later put belongs to the backend's newer allocation
                        // epoch and cannot be swept by this cut. Ready bytes must
                        // exist; missing accepted storage fails graph validation.
                        if (record.ready or try index.store.head(path) != null)
                            try markContent(workspace, path, reference.content);
                    }
                },
                .declaration => return error.InvalidTransactionRecord,
            }
            return false;
        },
        else => unreachable,
    }
    return true;
}

noinline fn stepCatalog(allocator: std.mem.Allocator, index: *s.TreeStore, work: *Work, workspace: anytype) !bool {
    var key_buffer: [96]u8 = undefined;
    switch (work.*) {
        .catalog_root => |*value| {
            const root = value.root;
            const Directory = struct { reference: ?s.TreeStore.pages.Reference, kind: enum { pages, objects, descriptors, transaction_records } = .pages };
            const directories = [_]Directory{
                .{ .reference = root.schemas },
                .{ .reference = root.schema_names },
                .{ .reference = root.namespace_claims },
                .{ .reference = root.namespace_pending },
                .{ .reference = root.objects, .kind = .objects },
                .{ .reference = root.names },
                .{ .reference = root.operations },
                .{ .reference = root.pending },
                .{ .reference = root.dependents },
                .{ .reference = root.dependencies },
                .{ .reference = root.client_tokens },
                .{ .reference = root.client_operations },
                .{ .reference = root.client_pending },
                .{ .reference = root.client_accounts },
                .{ .reference = root.branches },
                .{ .reference = root.branch_names },
                .{ .reference = root.branch_owners },
                .{ .reference = root.history_transactions },
                .{ .reference = root.descriptor_definitions, .kind = .descriptors },
                .{ .reference = root.queue_transfer_sources },
                .{ .reference = root.queue_transfer_pending },
                .{ .reference = root.source_writers },
                .{ .reference = root.transaction_records, .kind = .transaction_records },
                .{ .reference = root.native_bindings },
            };
            if (value.slot > directories.len) return error.InvalidDirectCatalogHistory;
            // An absent directory has no dependency or I/O. Skip it inside
            // this fixed-size list instead of persisting an empty GC step for
            // every unused kind in every historical upload publication.
            while (value.slot < directories.len) {
                const slot = value.slot;
                value.slot += 1;
                const directory = directories[slot];
                if (directory.reference) |reference| {
                    const kind: c.DirectCatalogWalk.Kind = switch (directory.kind) {
                        .pages => .pages_only,
                        .objects => .objects,
                        .descriptors, .transaction_records => .values,
                    };
                    const walk = try c.DirectCatalogWalk.init(root, .{ .reference = reference, .kind = kind });
                    if (directory.kind == .transaction_records) {
                        try workspace.enqueue(.{ .transaction_record_directories = .{ .root = root, .walk = walk } });
                    } else try enqueueCatalogWalk(workspace, walk);
                    return false;
                }
            }
            return true;
        },
        .catalog_walk => |*walk| {
            const edge = try walk.next(allocator, index) orelse return true;
            switch (edge) {
                .value => |entry| {
                    const stored = try r.fromValue(c.CatalogDefinition.Stored, allocator, entry.value);
                    try stored.validate();
                    if (!std.meta.eql(entry.key, try c.DirectDefinition.definitionKey(stored.interpretation)) or !std.meta.eql(stored.interpretation.object.scope, walk.configuration.?.scope) or stored.interpretation.object.branch != walk.configuration.?.branch) return error.InvalidTableStorageGraph;
                    try workspace.enqueue(.{ .descriptor = stored });
                },
                .page => |root| {
                    try markPage(index, workspace, root.reference);
                    const subtree = if (root.kind == .pages_only)
                        try scope(.{ .catalog_page_subtree = root.reference })
                    else
                        try scope(.{ .catalog = walk.configuration, .next_lsn = walk.next_lsn, .next_partition = walk.next_partition, .root = root });
                    if (try workspace.visited(subtree)) try walk.skip();
                },
                .declaration => |stored| try workspace.enqueue(.{ .declaration = stored }),
            }
            return false;
        },
        .catalog_intent => |value| {
            var intent = try Intent.load(allocator, index.store, value.configuration, value.operation.intent);
            defer intent.deinit();
            try value.operation.binding.requireSame(intent.value.binding);
            try markContent(workspace, try Intent.key(value.operation.intent, &key_buffer), value.operation.intent);
        },
        .workload_intent => |value| {
            var intent = try c.DirectWorkloadIntent.load(allocator, index.store, value);
            defer intent.deinit();
            var name: [96]u8 = undefined;
            try markContent(workspace, try c.DirectRecord.key(value.record, &name), value.record.content);
            try workspace.enqueue(.{ .log_declaration = value.source });
        },
        .connector_operation => |value| {
            const operation = value.operation;
            const IntentCodec = c.DirectSource.IntentStore;
            const path = try IntentCodec.key(operation.intent, &key_buffer);
            // Ownership precedes bytes. Closure of an unpublished request
            // releases staging; missing accepted artifacts always fail.
            if (operation.phase == .applied or (operation.pending() and try index.store.head(path) != null)) {
                var intent = try IntentCodec.load(allocator, index.store, value.configuration, operation.intent);
                defer intent.deinit();
                try operation.binding.requireSame(intent.value.binding);
                try markContent(workspace, path, operation.intent);
            }
            if (operation.resulting) |state| try workspace.enqueue(.{ .connector = .{ .stored = state.declaration, .required = true } });
            if (operation.previous) |state| try workspace.enqueue(.{ .connector = .{ .stored = state.declaration, .required = true } });
            if (operation.pending()) if (operation.staged) |stored| try workspace.enqueue(.{ .connector = .{ .stored = stored, .required = false } });
        },
        .connector => |value| {
            const path = try c.SourceDeclaration.key(value.stored.content, &key_buffer);
            if (!value.required and try index.store.head(path) == null) return true;
            var artifact = try c.SourceDeclaration.load(allocator, index.store, value.stored);
            defer artifact.deinit();
            try markContent(workspace, path, value.stored.content);
        },
        .descriptor_operation => |value| {
            const IntentCodec = c.DirectDefinition.IntentStore;
            var intent = try IntentCodec.load(allocator, index.store, value.configuration, value.operation.intent);
            defer intent.deinit();
            try value.operation.binding.requireSame(intent.value.binding);
            try markContent(workspace, try IntentCodec.key(value.operation.intent, &key_buffer), value.operation.intent);
            if (value.operation.resulting) |stored| try workspace.enqueue(.{ .descriptor = stored });
            if (value.operation.previous) |stored| try workspace.enqueue(.{ .descriptor = stored });
        },
        .descriptor => |stored| {
            var value = try c.CatalogDefinition.load(allocator, index.store, stored);
            defer value.deinit();
            try markContent(workspace, try c.CatalogDefinition.key(stored.content, &key_buffer), stored.content);
            if (value.value.sources.len != 0) try workspace.enqueue(.{ .descriptor_sources = .{ .stored = stored } });
            if (value.value.body == .foreign and value.value.body.foreign.input.availability == .retained) try workspace.enqueue(.{ .foreign_input = value.value.body.foreign.input.content });
        },
        .descriptor_sources => |*value| {
            var artifact = try c.CatalogDefinition.load(allocator, index.store, value.stored);
            defer artifact.deinit();
            if (value.next > artifact.value.sources.len) return error.InvalidCatalogDescriptor;
            if (value.next == artifact.value.sources.len) return true;
            try workspace.enqueue(.{ .declaration = artifact.value.sources[value.next].declaration });
            value.next += 1;
            return false;
        },
        .foreign_input => |content| {
            // Durable walk work owns fixed content identities, never slices
            // borrowed from the descriptor which produced this child job.
            const bytes = try c.CatalogDefinition.loadInput(allocator, index.store, .{ .content = content, .availability = .retained, .provenance = "" });
            defer allocator.free(bytes);
            try markContent(workspace, try c.CatalogDefinition.inputKey(content, &key_buffer), content);
        },
        inline .log_operation, .document_operation => |value, tag| {
            const is_tree = tag == .document_operation;
            const PartitionIntent = if (is_tree) c.DirectDocumentTree.IntentStore else c.DirectLog.IntentStore;
            var intent = try PartitionIntent.load(allocator, index.store, value.configuration, value.operation.intent);
            defer intent.deinit();
            try value.operation.binding.requireSame(intent.value.binding);
            try markContent(workspace, try PartitionIntent.key(value.operation.intent, &key_buffer), value.operation.intent);
            if (value.operation.resulting) |definition| {
                const declaration_field = if (is_tree) "document_declaration" else "log_declaration";
                try workspace.enqueue(@unionInit(Work, declaration_field, definition.stored));
                try workspace.enqueue(@unionInit(Work, declaration_field, definition.seed));
                // Later declarations preserve the original fully initialized
                // range; a private creation retains only its verified prefix.
                try workspace.enqueue(@unionInit(Work, if (is_tree) "document_partitions" else "log_partitions", .{ .definition = definition, .initialized = if (value.operation.binding.action == .create) value.operation.initialized else definition.count() }));
            }
        },
        else => unreachable,
    }
    return true;
}

noinline fn stepLogDeclaration(allocator: std.mem.Allocator, index: *s.TreeStore, log: s.TransitLog.Log, work: *Work, workspace: anytype) !bool {
    var key_buffer: [96]u8 = undefined;
    switch (work.*) {
        .log_declaration => |stored| {
            var declaration = try s.LogDeclaration.load(allocator, index.store, stored);
            defer declaration.deinit();
            try markContent(workspace, try s.LogDeclaration.key(stored.content, &key_buffer), stored.content);
            if (stored.declaration.configuration.policy == .queue) {
                if (stored.declaration.configuration.policy.queue.dead_letter) |destination| try workspace.enqueue(.{ .queue_destination = destination });
            }
        },
        .queue_destination => |interpretation| {
            var declaration = try s.LogDeclaration.resolve(allocator, index.store, interpretation);
            defer declaration.deinit();
            if (declaration.definition.configuration.policy != .queue or declaration.definition.retired) return error.InvalidQueueDestination;
            try workspace.enqueue(.{ .log_declaration = try declaration.stored() });
        },
        inline .log_partitions, .document_partitions => |*value, tag| {
            try value.definition.validate();
            if (value.next > value.initialized or value.initialized > value.definition.count()) return error.InvalidLogCatalogOperation;
            if (value.next == value.initialized) return true;
            try workspace.enqueue(@unionInit(Work, if (tag == .document_partitions) "document_initialization" else "log_initialization", try value.definition.genesis(value.next)));
            value.next += 1;
            return false;
        },
        .log_initialization => |request| {
            try request.validate();
            _ = try s.LogInitialization.readStored(allocator, log, index.store, request);
            try workspace.enqueue(.{ .log_declaration = request.declared });
            const end = try log.tail(request.partition);
            if (end > 1) {
                var latest = try log.read(allocator, request.partition, end - 1, 1);
                defer latest.deinit();
                if (latest.frames.len != 1) return error.LogHistoryUnavailable;
                const decoded = (try s.LogPartitionRecord.decode(allocator, latest.frames[0], request.partition, end - 1)).record;
                try request.requireSame(decoded.root.initialization);
                try workspace.enqueue(.{ .log_history = try .init(.{ .root = decoded.root, .commitment = s.LogEvidence.hash(latest.frames[0].payload) }) });
            }
        },
        else => unreachable,
    }
    return true;
}

noinline fn stepLogHistory(allocator: std.mem.Allocator, index: *s.TreeStore, log: s.TransitLog.Log, work: *Work, workspace: anytype) !bool {
    var key_buffer: [96]u8 = undefined;
    switch (work.*) {
        .log_history => |*walk| {
            const context = try LogContext.fromRoot(walk.cut.root, walk.cut.root.archive);
            switch (try walk.next(allocator, index, log)) {
                .complete => return true,
                .current => |root| if (root.queue == null or root.next_lsn == 1) {
                    try workspace.enqueue(.{ .log_root = .{ .root = root, .archive = context.archive } });
                } else {
                    try workspace.enqueue(.{ .log_declaration = root.declared });
                    try workspace.enqueue(.{ .log_declaration = root.initialization.declared });
                },
                .checkpoint => |checkpoint| {
                    try markContent(workspace, try s.LogRecovery.key(checkpoint.reference.content, &key_buffer), checkpoint.reference.content);
                    try workspace.enqueue(.{ .log_root = .{ .root = checkpoint.basis.root, .archive = context.archive } });
                },
                .initialization => |initialized| try workspace.enqueue(.{ .log_declaration = initialized.request.declared }),
                .frame => |record| {
                    if (walk.cut.root.queue == null or record.isMaterializedBarrier()) {
                        try workspace.enqueue(.{ .log_root = .{ .root = record.root, .archive = context.archive } });
                    } else {
                        try workspace.enqueue(.{ .log_declaration = record.root.declared });
                        if (record.action == .operation) {
                            if (!std.meta.eql(record.action.operation.declared, record.root.declared)) {
                                if (record.action.operation.outcome == .append and record.action.operation.outcome.append.append.capture != null) return error.InvalidLogStorageGraph;
                                try workspace.enqueue(.{ .log_declaration = record.action.operation.declared });
                            } else if (record.action.operation.outcome == .append) {
                                if (record.action.operation.outcome.append.append.capture) |capture| {
                                    try workspace.enqueue(.{ .capture_manifest = capture.reference });
                                }
                            }
                        }
                    }
                    try workspace.enqueue(.{ .log_wal = .{ .context = context, .lsn = record.root.next_lsn - 1 } });
                    if (record.action == .archive) try workspace.enqueue(.{ .log_archive_range = .{ .context = context, .from = record.action.archive.from_lsn, .until = record.root.archive.through } });
                },
            }
            return false;
        },
        .log_root => |*value| {
            const root = value.root;
            const queue = root.queue orelse s.QueueIndex.Root.empty;
            const directories = [_]?s.TreeStore.pages.Reference{ root.batches, root.receipts, root.producers, root.producer_receipts, root.groups, root.group_offsets, root.pins, root.transaction_pins, root.archive.directory, root.segments, root.hidden.containers, queue.items, queue.sidecars, queue.keys, queue.read_releases };
            const kinds = [_]LogIndexKind{ .batches, .receipts, .producers, .producer_receipts, .groups, .group_offsets, .pins, .transaction_pins, .pages_only, .pages_only, .bitmap, .queue_items, .queue_sidecars, .queue_keys, .queue_read_releases };
            if (value.slot > directories.len + 4) return error.InvalidLogStorageGraph;
            if (value.slot == directories.len + 4) return true;
            const context = try LogContext.fromRoot(root, value.archive);
            if (value.slot == 0) {
                try workspace.enqueue(.{ .log_declaration = root.declared });
                try workspace.enqueue(.{ .log_declaration = root.initialization.declared });
                if (root.compaction) |state| try workspace.enqueue(.{ .log_compaction = .{ .context = context, .state = state } });
            } else if (value.slot <= directories.len) {
                if (directories[value.slot - 1]) |reference| try workspace.enqueue(.{ .log_index = .{ .context = context, .reference = reference, .kind = kinds[value.slot - 1] } });
            } else if (value.slot == directories.len + 3) {
                if (root.transaction) |reference| try workspace.enqueue(.{ .log_preparation = .{ .reference = reference, .archive = value.archive } });
            } else if (root.queue != null) {
                const visible = value.slot == directories.len + 1;
                const scheduled = if (visible) queue.eligible else queue.deadlines;
                try workspace.enqueue(.{ .queue_schedule = .{ .context = .{ .log = context, .seed = root.initialization.target(), .kind = if (visible) .visible else .lease, .serial = scheduled.serial }, .root = scheduled } });
            }
            value.slot += 1;
            return false;
        },
        else => unreachable,
    }
    return true;
}

noinline fn stepQueue(allocator: std.mem.Allocator, index: *s.TreeStore, work: *Work, workspace: anytype) !bool {
    switch (work.*) {
        .queue_schedule => |*value| {
            try value.context.validate();
            try value.root.validate();
            if (value.context.serial != value.root.serial or value.slot > 8) return error.InvalidLogStorageGraph;
            if (value.slot == 8) return true;
            if (!value.started) {
                if (value.slot != 0) return error.InvalidLogStorageGraph;
                if (try workspace.visited(try scope(.{ .queue_schedule = .{ .context = value.context, .root = value.root } }))) return true;
                value.started = true;
                return false;
            }
            switch (value.slot) {
                0 => if (value.root.active) |content| {
                    var bytes: [s.QueueTimeBuffer.max_bytes]u8 = undefined;
                    var events: [s.QueueTimeBuffer.max_rows]s.QueueTimeRun.Event = undefined;
                    const buffer = try s.QueueTimeBuffer.load(value.context.seed, value.context.kind, index.store, content, &bytes, &events);
                    if (buffer.len != value.root.active_rows) return error.InvalidLogStorageGraph;
                    for (buffer.rows()) |event| if (event.offset >= value.context.log.next_offset) return error.InvalidLogStorageGraph;
                    var name: [96]u8 = undefined;
                    try markContent(workspace, try s.QueueTimeBuffer.key(content, &name), content);
                },
                1, 2 => {
                    const reference = if (value.slot == 1) value.root.pending else value.root.levels;
                    if (reference) |root| try workspace.enqueue(.{ .queue_timer_index = .{ .context = value.context, .reference = root, .kind = if (value.slot == 1) .pending else .levels } });
                },
                3, 4 => if (value.root.work) |merge_work| {
                    if (!std.meta.eql(merge_work.merge.seed, value.context.seed) or merge_work.merge.kind != value.context.kind or merge_work.merge.basis.next_offset > value.context.log.next_offset) return error.InvalidLogStorageGraph;
                    const reference = if (value.slot == 3) merge_work.merge.basis.items else merge_work.merge.basis.sidecars;
                    if (reference) |root| {
                        var context = value.context.log;
                        context.next_offset = merge_work.merge.basis.next_offset;
                        try workspace.enqueue(.{ .log_index = .{ .context = context, .reference = root, .kind = if (value.slot == 3) .queue_items else .queue_sidecars } });
                    }
                },
                5, 6, 7 => if (value.root.work) |merge_work| {
                    const run = switch (value.slot) {
                        5 => merge_work.merge.sources[0],
                        6 => merge_work.merge.sources[1],
                        else => merge_work.merge.output,
                    };
                    try workspace.enqueue(.{ .queue_timer_run = .{ .context = value.context, .audit = .{ .basis = run } } });
                },
                else => unreachable,
            }
            value.slot += 1;
            return false;
        },
        .queue_timer_index => |*value| {
            try value.context.validate();
            const page = try index.load(value.reference);
            if (value.height) |height| if (page.height != height) return error.InvalidLogStorageGraph;
            if (value.slot > page.count) return error.InvalidLogStorageGraph;
            if (!value.marked) {
                if (value.slot != 0) return error.InvalidLogStorageGraph;
                try markPage(index, workspace, value.reference);
                if (try workspace.visited(try scope(.{ .queue_timer_index = .{ .context = value.context, .reference = value.reference, .kind = value.kind } }))) return true;
                value.marked = true;
                return false;
            }
            if (value.slot == page.count) return true;
            switch (page.body) {
                .branch => |children| try workspace.enqueue(.{ .queue_timer_index = .{ .context = value.context, .reference = children[value.slot].?.reference, .kind = value.kind, .height = page.height - 1 } }),
                .leaf => |entries| {
                    const entry = entries[value.slot].?;
                    switch (value.kind) {
                        .pending => {
                            const chunk = try s.QueueTimeRun.Descriptor.decode(entry.value);
                            if (!std.meta.eql(entry.key, try s.QueueSchedule.pendingKey(chunk))) return error.InvalidLogStorageGraph;
                            try timerChunk(allocator, index, workspace, value.context, chunk);
                        },
                        .levels => {
                            const slot = try s.QueueSchedule.Slot.decode(entry.key);
                            const run = try s.LogPartitionRecord.valueDecode(s.QueueTimeDirectory.Root, allocator, entry.value);
                            if (run.rows == 0 or run.first.?.bucket() != slot.bucket or run.last.?.bucket() != slot.bucket) return error.InvalidLogStorageGraph;
                            try workspace.enqueue(.{ .queue_timer_run = .{ .context = value.context, .audit = .{ .basis = run } } });
                        },
                    }
                },
            }
            value.slot += 1;
            return false;
        },
        .queue_timer_run => |*value| {
            try value.context.validate();
            try value.audit.basis.validate();
            if (!value.started) {
                if (value.audit.rows != 0 or value.audit.chunks != 0 or value.audit.after != null or value.audit.complete) return error.InvalidLogStorageGraph;
                if (try workspace.visited(try scope(.{ .queue_timer_run = .{ .context = value.context, .root = value.audit.basis } }))) return true;
                if (value.audit.basis.directory) |reference| try workspace.enqueue(.{ .log_index = .{ .context = value.context.log, .reference = reference, .kind = .pages_only } });
                value.started = true;
                return false;
            }
            const directory: s.QueueTimeDirectory = .{ .store = index, .seed = value.context.seed, .kind = value.context.kind, .bucket = if (value.audit.basis.first) |event| event.bucket() else 0 };
            var audit = value.audit;
            if (try directory.audit(&audit)) |entry| try timerChunk(allocator, index, workspace, value.context, entry.chunk);
            value.audit = audit;
            return audit.complete;
        },
        .queue_selection => |*value| {
            try value.receipt.validate();
            const content = value.receipt.leases orelse return error.InvalidLogStorageGraph;
            if (value.slot > 3 or content.bytes > s.QueueSelection.max_bytes) return error.InvalidLogStorageGraph;
            if (value.slot == 3) return true;
            const buffer = try allocator.alloc(u8, @intCast(content.bytes));
            defer allocator.free(buffer);
            const selection = try s.QueueSelection.load(allocator, index.store, content, buffer);
            try selection.requireReceipt(value.receipt);
            const source = selection.metadata.source;
            try value.context.requireTarget(value.receipt.claim.target);
            if (value.receipt.accepted.partition != value.context.partition or value.receipt.accepted.next_lsn > value.context.next_lsn or source.next_offset > value.context.next_offset) return error.InvalidLogStorageGraph;
            if (value.slot == 0) {
                var name: [96]u8 = undefined;
                try markContent(workspace, try s.QueueSelection.objectKey(content, &name), content);
                try workspace.enqueue(.{ .log_declaration = selection.metadata.declared });
                // Only closure accepted in this exact retained cut can remove
                // the selection's payload dependency. Old replay roots retain
                // their own closure directory and therefore their old payloads.
                if (try s.QueueReadRelease.find(allocator, index, value.context.queue_read_releases, value.receipt, .{ .partition = value.context.partition, .next_lsn = value.context.next_lsn }) != null) return true;
            } else {
                const roots = [_]?s.TreeStore.pages.Reference{ source.batches, source.segments };
                if (roots[value.slot - 1]) |reference| {
                    var context = value.context;
                    context.interpretation = value.receipt.claim.target.interpretation;
                    context.next_lsn = source.accepted.next_lsn;
                    context.next_offset = source.next_offset;
                    context.segments = source.segments;
                    context.hidden = .empty;
                    context.queue_read_releases = null;
                    try workspace.enqueue(.{ .log_index = .{ .context = context, .reference = reference, .kind = if (value.slot == 1) .batches else .pages_only } });
                }
            }
            value.slot += 1;
            return false;
        },
        .queue_sidecar => |*value| {
            try value.manifest.validate();
            if (value.slot > value.manifest.states.len) return error.InvalidLogStorageGraph;
            if (value.slot == value.manifest.states.len) return true;
            if (value.manifest.states[value.slot].containers) |reference| try workspace.enqueue(.{ .log_index = .{ .context = value.context, .reference = reference, .kind = .bitmap } });
            value.slot += 1;
            return false;
        },
        else => unreachable,
    }
    return true;
}

noinline fn stepLogData(allocator: std.mem.Allocator, index: *s.TreeStore, log: s.TransitLog.Log, work: *Work, workspace: anytype) !bool {
    var key_buffer: [96]u8 = undefined;
    switch (work.*) {
        .log_index => |*value| {
            const page = try index.load(value.reference);
            if (value.height) |height| if (page.height != height) return error.InvalidLogStorageGraph;
            if (value.slot > page.count) return error.InvalidLogStorageGraph;
            if (!value.marked) {
                if (value.slot != 0) return error.InvalidLogStorageGraph;
                try markPage(index, workspace, value.reference);
                if (try workspace.visited(try scope(.{ .log_index = .{ .context = value.context, .reference = value.reference, .kind = value.kind, .prefix_bytes = value.prefix_bytes } }))) return true;
                value.marked = true;
                return false;
            }
            if (value.slot == page.count) return true;
            switch (page.body) {
                .branch => |children| try workspace.enqueue(.{ .log_index = .{ .context = value.context, .reference = children[value.slot].?.reference, .kind = value.kind, .prefix_bytes = value.prefix_bytes, .height = page.height - 1 } }),
                .leaf => |entries| try logEntry(allocator, index, workspace, value.context, value.kind, value.prefix_bytes, entries[value.slot].?),
            }
            value.slot += 1;
            return false;
        },
        .log_compaction => |*value| {
            const state = value.state;
            try state.validate();
            try value.context.requireTarget(state.source.cut.target);
            if (state.source.cut.accepted.partition != value.context.partition or state.source.cut.accepted.next_lsn >= value.context.next_lsn or state.source.cut.next > value.context.next_offset) return error.InvalidLogStorageGraph;
            const roots = [_]?s.TreeStore.pages.Reference{ state.source.batches, state.source.segments, state.source.hidden.containers, state.latest, state.candidate.containers };
            const kinds = [_]LogIndexKind{ .batches, .pages_only, .bitmap, .ordered_keys, .bitmap };
            if (value.slot > roots.len + 1) return error.InvalidLogStorageGraph;
            if (value.slot == roots.len + 1) return true;
            if (value.slot == 0) {
                try workspace.enqueue(.{ .log_declaration = state.source.declared });
            } else if (roots[value.slot - 1]) |reference| {
                var context = value.context;
                context.interpretation = state.source.cut.target.interpretation;
                context.next_lsn = state.source.cut.accepted.next_lsn;
                context.next_offset = state.source.cut.next;
                context.segments = state.source.segments;
                context.hidden = state.source.hidden;
                try workspace.enqueue(.{ .log_index = .{ .context = context, .reference = reference, .kind = kinds[value.slot - 1] } });
            }
            value.slot += 1;
            return false;
        },
        .log_preparation => |*value| {
            const preparation = try s.LogTransaction.loadPreparation(index.store, value.reference);
            const context = try LogContext.fromRoot(preparation.successor, value.archive orelse preparation.predecessor.archive);
            switch (value.slot) {
                0 => try markContent(workspace, try s.LogTransaction.preparationKey(value.reference, &key_buffer), value.reference.content),
                1, 2 => if (value.archive) |archive| {
                    const root = if (value.slot == 1) preparation.predecessor else preparation.successor;
                    try workspace.enqueue(.{ .log_root = .{ .root = root, .archive = archive } });
                },
                3 => try workspace.enqueue(.{ .log_actions = .{ .identity = preparation.binding.begin.identity, .guard = preparation.guard, .directory = preparation.actions } }),
                4, 5 => {
                    var journal = try s.TransactionDecisionLog.init(allocator, log, index.store, preparation.coordination, preparation.binding);
                    try journal.recover();
                    if (journal.next_lsn == 0) return error.TransactionNotFrozen;
                    const directory = if (value.slot == 4) preparation.binding.attempt.participants else if (journal.decision) |decision| decision.prepared else {
                        value.slot += 1;
                        return false;
                    };
                    var selected = try s.TransactionDirectory.init(allocator, index.store, preparation.binding.begin.identity, if (value.slot == 4) .participants else .preparations, @max(1, directory.count), 0, 1);
                    defer selected.deinit();
                    try selected.restore(directory);
                    try markContent(workspace, try s.TransactionDirectory.objectKey(directory.content, &key_buffer), directory.content);
                    if (selected.root.entries) |reference| try workspace.enqueue(.{ .log_index = .{ .context = context, .reference = reference, .kind = .pages_only } });
                },
                6 => return true,
                else => return error.InvalidLogStorageGraph,
            }
            value.slot += 1;
            return false;
        },
        .log_actions => |*value| {
            var actions = try s.LogTransactionActions.init(allocator, index.store, value.identity, value.guard, @max(1, value.directory.count), std.math.maxInt(u64), 0, 1);
            defer actions.deinit();
            try actions.restore(value.directory);
            if (!value.started) {
                try markContent(workspace, try s.LogTransactionActions.objectKey(value.directory.content, &key_buffer), value.directory.content);
                for ([_]?s.TreeStore.pages.Reference{ actions.root.entries, actions.root.operations }) |root| if (root) |reference| {
                    try workspace.enqueue(.{ .private_index = .{ .reference = reference } });
                };
                value.started = true;
                return false;
            }
            const page = try actions.page(value.after);
            const entry = page.entries[0] orelse {
                if (value.count != actions.root.count or value.payload_bytes != actions.root.payload_bytes) return error.InvalidTransactionActions;
                return true;
            };
            value.count = try std.math.add(u64, value.count, 1);
            if (value.count > actions.root.count) return error.InvalidTransactionActions;
            const at = s.LogTransactionActions.cursor(entry.work);
            const content = try actions.entryContent(at);
            try markContent(workspace, try s.LogTransactionActions.objectKey(content, &key_buffer), content);
            if (s.LogTransactionActions.append(entry.work)) |appended| {
                const payload = appended.payload;
                const bytes = try allocator.alloc(u8, @intCast(payload.bytes));
                defer allocator.free(bytes);
                _ = try actions.readPayload(entry.work, bytes);
                try markContent(workspace, try s.LogTransactionActions.payloadKey(payload, &key_buffer), payload);
                value.payload_bytes = try std.math.add(u64, value.payload_bytes, payload.bytes);
            }
            value.after = at;
            return false;
        },
        .log_transaction_source => |value| {
            const source = try s.LogTransaction.loadSource(index.store, value.handle);
            try value.context.requireTarget((try source.guard()).source.target);
            if (source.root.initialization.partition != value.context.partition or source.root.next_lsn >= value.context.next_lsn or source.root.next_offset > value.context.next_offset) return error.InvalidLogStorageGraph;
            try markContent(workspace, try s.LogTransaction.sourceKey(value.handle.content, &key_buffer), value.handle.content);
            try workspace.enqueue(.{ .log_root = .{ .root = source.root, .archive = value.context.archive } });
        },
        .log_read => |*value| {
            const basis = try s.LogRead.load(allocator, index.store, value.handle);
            try value.context.requireTarget(basis.cut.target);
            if (basis.cut.accepted.partition != value.context.partition or basis.cut.accepted.next_lsn >= value.context.next_lsn or basis.cut.next > value.context.next_offset) return error.InvalidLogStorageGraph;
            const directories = [_]?s.TreeStore.pages.Reference{ basis.batches, basis.segments, basis.hidden.containers };
            const kinds = [_]LogIndexKind{ .batches, .pages_only, .bitmap };
            if (value.slot > directories.len + 1) return error.InvalidLogStorageGraph;
            if (value.slot == directories.len + 1) return true;
            if (value.slot == 0) {
                if (try workspace.visited(try scope(work.*))) return true;
                try markContent(workspace, try s.LogRead.key(value.handle.source, &key_buffer), value.handle.source);
                try workspace.enqueue(.{ .log_declaration = basis.declared });
                value.slot += 1;
                return false;
            }
            var context = value.context;
            context.interpretation = basis.cut.target.interpretation;
            context.next_lsn = basis.cut.accepted.next_lsn;
            context.next_offset = basis.cut.next;
            context.segments = basis.segments;
            context.hidden = basis.hidden;
            // Looking up a descriptor through this directory does not mark its
            // pages. Pins must retain both locator pages and pointed-to objects.
            if (directories[value.slot - 1]) |reference| {
                try workspace.enqueue(.{ .log_index = .{ .context = context, .reference = reference, .kind = kinds[value.slot - 1] } });
            }
            value.slot += 1;
            return false;
        },
        .log_archive_range => |*value| {
            if (value.from > value.until or value.until >= value.context.next_lsn) return error.InvalidLogStorageGraph;
            if (value.from == value.until) return true;
            try workspace.enqueue(.{ .log_wal = .{ .context = value.context, .lsn = value.from } });
            value.from += 1;
            return false;
        },
        .log_segment => |value| {
            const evidence = value.evidence;
            try evidence.validate();
            try value.context.requireTarget(evidence.target());
            if (evidence.outcome != .append or evidence.accepted().partition != value.context.partition or evidence.accepted().next_lsn > value.context.next_lsn or evidence.outcome.append.next > value.context.next_offset or evidence.outcome.append.append.payload.bytes > s.LogPartitionRecord.max_batch_bytes) return error.InvalidLogStorageGraph;
            var declaration = try s.LogDeclaration.load(allocator, index.store, evidence.declared);
            defer declaration.deinit();
            const output = try allocator.alloc(u8, @intCast(evidence.outcome.append.append.payload.bytes));
            defer allocator.free(output);
            const payload = try s.LogSegment.materialize(allocator, index.store, value.descriptor, &declaration, evidence, output);
            try s.LogSegment.requireVisibility(value.descriptor, payload, declaration.definition.schema, evidence.outcome.append, index, value.context.hidden);
            if (value.descriptor.segment) |segment| try markContent(workspace, try s.LogSegment.segmentKey(segment, &key_buffer), segment);
        },
        .log_wal => |value| {
            if (value.lsn >= value.context.next_lsn) return error.InvalidLogStorageGraph;
            var batch = if (value.lsn < value.context.archive.through)
                try s.LogHistory.read(allocator, index, value.context.archive, value.context.partition, value.lsn)
            else
                try log.read(allocator, value.context.partition, value.lsn, 1);
            defer batch.deinit();
            if (batch.frames.len != 1) return error.LogHistoryUnavailable;
            if (value.lsn == 0) {
                const initialized = try s.LogInitialization.decode(allocator, batch.frames[0]);
                try value.context.requireTarget(initialized.request.target());
                if (value.receipt != null) return error.InvalidLogStorageGraph;
            } else {
                const record = (try s.LogPartitionRecord.decode(allocator, batch.frames[0], value.context.partition, value.lsn)).record;
                if (record.root.next_offset > value.context.next_offset) return error.InvalidLogStorageGraph;
                try value.context.requireTarget((try record.root.cut(record.root.declared)).target);
                if (value.receipt) |receipt| if (record.action != .operation or record.action.operation.outcome != .append or !std.meta.eql(record.action.operation.outcome.append, receipt)) return error.InvalidLogStorageGraph;
            }
            if (value.lsn < value.context.archive.through) {
                const tree: s.TreeStore.pages.Tree(s.TreeStore) = .{ .store = index };
                const reference = try tree.get(value.context.archive.directory, try s.TableArchive.key(value.lsn)) orelse return error.LogHistoryUnavailable;
                const content = try s.TableArchive.decodeReference(reference);
                try markContent(workspace, try s.TableArchive.objectKey(content.sha256, &key_buffer), content);
            }
        },
        else => unreachable,
    }
    return true;
}

noinline fn stepDocument(allocator: std.mem.Allocator, index: *s.TreeStore, log: s.TransitLog.Log, work: *Work, workspace: anytype) !bool {
    var key_buffer: [96]u8 = undefined;
    switch (work.*) {
        .document_declaration => |stored| {
            var declaration = try s.DocumentDeclaration.load(allocator, index.store, stored);
            defer declaration.deinit();
            try markContent(workspace, try s.DocumentDeclaration.key(stored.content, &key_buffer), stored.content);
        },
        .document_initialization => |request| {
            try request.validate();
            _ = try s.DocumentInitialization.readStored(allocator, log, index.store, request);
            try workspace.enqueue(.{ .document_declaration = request.declared });
            const end = try log.tail(request.partition);
            if (end > 1) {
                var latest = try log.read(allocator, request.partition, end - 1, 1);
                defer latest.deinit();
                if (latest.frames.len != 1) return error.DocumentHistoryUnavailable;
                const decoded = (try s.DocumentPartitionRecord.decode(allocator, latest.frames[0], request.partition, end - 1)).record;
                try request.requireSame(decoded.root.initialization);
                try workspace.enqueue(.{ .document_history = try .init(decoded.root.initialization, decoded.root.next_lsn) });
            }
        },
        .document_history => |*walk| {
            switch (try walk.step(allocator, log, index.store)) {
                .complete => return true,
                .empty => |initialized| try workspace.enqueue(.{ .document_declaration = initialized.declared }),
                .root => |root| {
                    const archive = if (walk.latest) |latest| (latest.record.root.archive orelse s.LogHistory.Coverage.empty) else (root.archive orelse s.LogHistory.Coverage.empty);
                    const context = try DocumentContext.fromRoot(root, archive);
                    if (root.recovery) |rec| {
                        try markContent(workspace, try s.DocumentRecovery.key(rec.content, &key_buffer), rec.content);
                    }
                    try workspace.enqueue(.{ .document_root = .{ .root = root, .archive = archive } });
                    try workspace.enqueue(.{ .document_wal = .{ .context = context, .lsn = root.next_lsn - 1 } });
                },
            }
            return false;
        },
        .document_root => |*value| {
            const root = value.root;
            const archive_dir = if (root.archive) |a| a.directory else null;
            const directories = [_]?s.TreeStore.pages.Reference{ root.documents_root, root.row_keys, root.revisions_root, root.replicas_root, root.operations_root, root.reads_root, archive_dir };
            const kinds = [_]DocumentIndexKind{ .documents, .row_keys, .revisions, .replicas, .operations, .reads, .pages_only };
            if (value.slot > directories.len + 1) return error.InvalidDocumentStorageGraph;
            if (value.slot == directories.len + 1) return true;
            const context = try DocumentContext.fromRoot(root, value.archive);
            if (value.slot == 0) {
                if (root.transaction) |handle| try workspace.enqueue(.{ .document_preparation = handle });
                try workspace.enqueue(.{ .document_declaration = root.declared });
                try workspace.enqueue(.{ .document_declaration = root.initialization.declared });
            } else if (directories[value.slot - 1]) |reference| {
                try workspace.enqueue(.{ .document_index = .{ .context = context, .reference = reference, .kind = kinds[value.slot - 1] } });
            }
            value.slot += 1;
            return false;
        },
        .document_index => |*value| {
            const page = try index.load(value.reference);
            if (value.height) |height| if (page.height != height) return error.InvalidDocumentStorageGraph;
            if (value.slot > page.count) return error.InvalidDocumentStorageGraph;
            if (!value.marked) {
                if (value.slot != 0) return error.InvalidDocumentStorageGraph;
                try markPage(index, workspace, value.reference);
                if (try workspace.visited(try scope(.{ .document_index = .{ .context = value.context, .reference = value.reference, .kind = value.kind, .prefix_bytes = value.prefix_bytes } }))) return true;
                value.marked = true;
                return false;
            }
            if (value.slot == page.count) return true;
            switch (page.body) {
                .branch => |children| try workspace.enqueue(.{ .document_index = .{ .context = value.context, .reference = children[value.slot].?.reference, .kind = value.kind, .prefix_bytes = value.prefix_bytes, .height = page.height - 1 } }),
                .leaf => |entries| try documentEntry(allocator, index, workspace, value.context, value.kind, value.prefix_bytes, entries[value.slot].?),
            }
            value.slot += 1;
            return false;
        },
        .document_read => |value| {
            const source = try s.DocumentRead.load(allocator, index.store, value.handle.source);
            try value.context.requireTarget(source.cut.target.partition);
            if (!std.meta.eql(source.request.operation, value.handle.owner) or
                source.cut.accepted.partition != value.context.partition or
                source.cut.accepted.next_lsn >= value.context.next_lsn)
            {
                return error.InvalidDocumentStorageGraph;
            }
            try markContent(workspace, try s.DocumentRead.key(value.handle.source, &key_buffer), value.handle.source);
        },
        .document_transaction_source => |value| {
            const source = try s.DocumentTransaction.loadSource(index.store, value.handle);
            const cut = source.guard.source;
            try value.context.requireTarget(cut.target);
            if (cut.observed.partition != value.context.partition or cut.observed.next_lsn >= value.context.next_lsn) return error.InvalidDocumentStorageGraph;
            try markContent(workspace, try s.DocumentTransaction.sourceKey(value.handle.content, &key_buffer), value.handle.content);
            try workspace.enqueue(.{ .document_declaration = source.declared });
            var frozen = value.context;
            frozen.interpretation = cut.target.interpretation;
            frozen.next_lsn = cut.observed.next_lsn;
            for ([_]?s.TreeStore.pages.Reference{ source.heads, source.row_keys, source.revisions, source.replicas, source.operations }, [_]DocumentIndexKind{ .documents, .row_keys, .revisions, .replicas, .operations }) |root, kind| {
                if (root) |ref| try workspace.enqueue(.{ .document_index = .{ .context = frozen, .reference = ref, .kind = kind } });
            }
        },
        .document_collection => |value| {
            const source = try s.DocumentCollection.load(allocator, index.store, value.handle.source);
            try value.context.requireTarget(source.cut.target);
            if (!std.meta.eql(source.request.operation, value.handle.owner) or
                source.cut.observed.partition != value.context.partition or
                source.cut.observed.next_lsn >= value.context.next_lsn) return error.InvalidDocumentStorageGraph;
            try markContent(workspace, try s.DocumentCollection.key(value.handle.source, &key_buffer), value.handle.source);
            var retained = value.context;
            retained.interpretation = source.cut.target.interpretation;
            retained.next_lsn = source.cut.observed.next_lsn;
            if (source.heads_root) |root| try workspace.enqueue(.{ .document_index = .{ .context = retained, .reference = root, .kind = .documents } });
            if (source.rows) |rows| {
                try workspace.enqueue(.{ .document_declaration = rows.declared });
                if (rows.keys) |root| try workspace.enqueue(.{ .document_index = .{ .context = retained, .reference = root, .kind = .row_keys } });
            }
        },
        .document_wal => |value| {
            if (value.lsn >= value.context.next_lsn) return error.InvalidDocumentStorageGraph;
            var batch = if (value.lsn < value.context.archive.through)
                try s.LogHistory.read(allocator, index, value.context.archive, value.context.partition, value.lsn)
            else
                try log.read(allocator, value.context.partition, value.lsn, 1);
            defer batch.deinit();
            if (batch.frames.len != 1) return error.DocumentHistoryUnavailable;
            if (value.lsn == 0) {
                const initialized = try s.DocumentInitialization.decode(allocator, batch.frames[0]);
                try value.context.requireTarget(initialized.request.target());
            } else {
                const record = (try s.DocumentPartitionRecord.decode(allocator, batch.frames[0], value.context.partition, value.lsn)).record;
                try value.context.requireTarget(record.root.initialization.target());
            }
            if (value.lsn < value.context.archive.through) {
                const tree: s.TreeStore.pages.Tree(s.TreeStore) = .{ .store = index };
                const reference = try tree.get(value.context.archive.directory, try s.TableArchive.key(value.lsn)) orelse return error.DocumentHistoryUnavailable;
                const content = try s.TableArchive.decodeReference(reference);
                try markContent(workspace, try s.TableArchive.objectKey(content.sha256, &key_buffer), content);
            }
        },
        else => unreachable,
    }
    return true;
}

noinline fn stepTable(allocator: std.mem.Allocator, index: *s.TreeStore, log: s.TransitLog.Log, work: *Work, workspace: anytype) !bool {
    var key_buffer: [96]u8 = undefined;
    switch (work.*) {
        .table_history => |*walk| {
            const context = try Context.fromRoot(walk.cut.root);
            const archive = walk.cut.root.archive;
            switch (try walk.next(allocator, index, log)) {
                .complete => return true,
                .progress => {},
                .current => |root| try workspace.enqueue(.{ .table_root = .{ .root = root, .archive = archive, .role = .current } }),
                .checkpoint => |checkpoint| {
                    try markContent(workspace, try s.TableRecovery.key(checkpoint.reference.content, &key_buffer), checkpoint.reference.content);
                    try workspace.enqueue(.{ .table_root = .{ .root = checkpoint.basis.root, .archive = archive, .role = .recovery } });
                },
                .frame => |frame| {
                    const record = frame.record;
                    try workspace.enqueue(.{ .table_root = .{ .root = record.root, .archive = archive, .role = if (frame.role == .recovery) .recovery else .history } });
                    try enqueueTableContent(workspace, .{ .wal = .{ .context = context, .archive = archive, .lsn = record.root.next_lsn - 1 } });
                    if (frame.role == .recovery) switch (record.action) {
                        inline .pin, .release => |pin| try workspace.enqueue(.{ .snapshot = .{ .context = context, .archive = archive, .handle = .{ .owner = pin.owner, .content = pin.basis }, .live = false } }),
                        .pin_copy => |pin| {
                            try workspace.enqueue(.{ .snapshot_copy = .{ .context = context, .archive = archive, .copy = .{ .owner = pin.owner, .content = pin.basis }, .source = pin.source } });
                        },
                        else => {},
                    };
                },
            }
            return false;
        },
        .table_root => |*value| {
            const root = value.root;
            const controls = value.role == .current or value.role == .recovery or value.role == .workspace;
            const directories = [_]?s.TreeStore.pages.Reference{ root.rows, root.scan_rows, root.identities, root.ordered_rows, root.physical_schemas, root.column_origins, root.definitions, if (controls) root.receipts else null, if (controls) root.operations else null, if (controls) root.pending else null, if (controls) root.pins else null, if (controls) root.history_pins else null, if (value.role == .current) root.archive.directory else null, if (controls and root.client_routes != null) root.client_routes.?.tokens else null, if (controls and root.client_routes != null) root.client_routes.?.operations else null, if (controls and root.client_routes != null) root.client_routes.?.accounts else null };
            const kinds = [_]Walk.Kind{ .rows, .scan_rows, .pages_only, .ordered_rows, .physical_schemas, .column_origins, .definitions, .receipts, .operations, .pages_only, .pins, .pages_only, .pages_only, .pages_only, .pages_only, .pages_only };
            if (value.slot > directories.len + 1) return error.InvalidTableStorageGraph;
            if (value.slot == directories.len + 1) return true;
            const slot = value.slot;
            value.slot += 1;
            if (slot == 0) {
                try workspace.enqueue(.{ .declaration = root.declared() });
                if (root.transaction) |reference| try workspace.enqueue(.{ .table_preparation = .{ .reference = reference, .archive = if (value.role == .current) value.archive else null } });
            } else if (directories[slot - 1]) |reference| {
                try workspace.enqueue(.{ .table_walk = .{ .walk = try Walk.init(try Context.fromRoot(root), .{ .reference = reference, .kind = kinds[slot - 1] }), .archive = value.archive, .live_pins = value.role == .current } });
            }
            return false;
        },
        .table_walk => |*value| {
            const edge = try value.walk.next(index) orelse return true;
            const context = value.walk.context;
            switch (edge) {
                .page => |root| {
                    try markPage(index, workspace, root.reference);
                    if (try visitedTablePage(workspace, context, root, value.archive, value.live_pins)) try value.walk.skip();
                },
                .index => |root| try workspace.enqueue(.{ .table_walk = .{ .walk = try Walk.init(context, root), .archive = value.archive, .live_pins = value.live_pins } }),
                .segment => |content| try enqueueTableContent(workspace, .{ .segment = content }),
                .declaration => |stored| try workspace.enqueue(.{ .declaration = stored }),
                .definition => |accepted| {
                    try workspace.enqueue(.{ .declaration = accepted.declaration });
                    if (accepted.origins) |root| try workspace.enqueue(.{ .table_walk = .{ .walk = try Walk.init(context, .{ .reference = root, .kind = .column_origins }), .archive = value.archive, .live_pins = false } });
                },
                .wal => |position| try enqueueTableContent(workspace, .{ .wal = .{ .context = context, .archive = value.archive, .lsn = position.next_lsn - 1 } }),
                .snapshot => |handle| try workspace.enqueue(.{ .snapshot = .{ .context = context, .archive = value.archive, .handle = handle, .live = value.live_pins } }),
                .evidence => |evidence| try workspace.enqueue(.{ .evidence = .{ .context = context, .edge = evidence } }),
                .archive => return error.InvalidTableStorageGraph, // Archive values are weak; required frames have explicit jobs.
            }
            return false;
        },
        .declaration => |stored| {
            var declaration = try s.TableDeclaration.load(allocator, index.store, stored);
            defer declaration.deinit();
            try markContent(workspace, try s.TableDeclaration.key(stored.content, &key_buffer), stored.content);
        },
        .evidence => |value| {
            const evidence = try s.TableEvidence.load(allocator, index.store, try s.TableEvidence.reference(value.edge.content));
            if (!std.meta.eql(evidence.binding().identity, value.edge.owner) or !std.meta.eql(evidence.binding().target, value.context.object) or
                evidence.position.partition != value.context.partition or evidence.position.next_lsn > value.context.next_lsn or
                (evidence.evidence == .receipt) != (value.edge.kind == .receipt)) return error.InvalidTableStorageGraph;
            try markContent(workspace, try s.TableEvidence.key(value.edge.content, &key_buffer), value.edge.content);
            if (evidence.client) |decision| {
                const original = decision.original;
                const binding = try c.DirectClientToken.Binding.fromTable(original, evidence.binding());
                var frozen = try c.DirectTableIntentStore.load(allocator, index.store, binding.intent.table);
                defer frozen.deinit();
                try markContent(workspace, try c.DirectTableIntentStore.key(binding.intent.table, &key_buffer), original.saved);
            }
            switch (evidence.evidence) {
                .receipt => |accepted| try workspace.enqueue(.{ .declaration = accepted.resulting }),
                .operation => |operation| try workspace.enqueue(.{ .intent = operation }),
            }
        },
        .intent => |operation| {
            var intent = try s.TableDmlIntent.load(allocator, index.store, operation.intent);
            defer intent.deinit();
            try operation.binding.requireSame(intent.request.binding);
            try markContent(workspace, try s.TableDmlIntent.key(operation.intent, &key_buffer), operation.intent);
            try workspace.enqueue(.{ .declaration = intent.request.interpretation });
        },
        .snapshot_copy => |value| {
            // Recovery validates both immutable manifests. Split the pair out
            // of the WAL-frame step to preserve the collector's bounded fanout.
            for ([_]s.TableSnapshot.Handle{ value.copy, value.source }) |handle|
                try workspace.enqueue(.{ .snapshot = .{ .context = value.context, .archive = value.archive, .handle = handle, .live = false } });
        },
        .snapshot => |value| {
            var frozen = try s.TableSnapshot.load(allocator, index.store, value.handle);
            defer frozen.deinit();
            try requireOwner(value.context, frozen.root);
            try markContent(workspace, try s.TableSnapshot.key(value.handle.content, &key_buffer), value.handle.content);
            if (value.live) {
                try workspace.enqueue(.{ .table_root = .{ .root = frozen.root, .archive = value.archive, .role = .snapshot } });
                if (frozen.retention == .history) {
                    if (frozen.root.next_lsn == 0) return error.InvalidTableStorageGraph;
                    try enqueueTableContent(workspace, .{ .wal = .{ .context = value.context, .archive = value.archive, .lsn = frozen.root.next_lsn - 1 } });
                }
            } else try workspace.enqueue(.{ .declaration = frozen.root.declared() });
        },
        .wal => |value| {
            if (value.lsn >= value.context.next_lsn) return error.InvalidTableStorageGraph;
            var batch = if (value.lsn < value.archive.through)
                try s.TableArchive.read(allocator, index, value.archive, value.context.partition, value.lsn)
            else
                try log.read(allocator, value.context.partition, value.lsn, 1);
            defer batch.deinit();
            if (batch.frames.len != 1) return error.TableHistoryMissing;
            const record = (try s.TablePartitionRecord.decodeFrame(allocator, batch.frames[0], value.context.partition, value.lsn)).record;
            try requireOwner(value.context, record.root);
            if (value.lsn < value.archive.through) {
                const tree: s.TreeStore.pages.Tree(s.TreeStore) = .{ .store = index };
                const entry = try tree.get(value.archive.directory, try s.TableArchive.key(value.lsn)) orelse return error.TableHistoryMissing;
                const content = try s.TableArchive.decodeReference(entry);
                try markContent(workspace, try s.TableArchive.objectKey(content.sha256, &key_buffer), content);
            }
            // A row locator owns this frame's bytes, not its obsolete root graph.
        },
        .segment => |content| {
            try content.validate();
            if (content.bytes > s.TransitObjectStore.max_object_bytes) return error.InvalidTableStorageGraph;
            const key = try std.fmt.bufPrint(&key_buffer, "table-segments/{x}.tseg", .{&content.sha256});
            const meta = try index.store.head(key) orelse return error.TableSegmentMissing;
            if (meta.size != content.bytes or !std.mem.eql(u8, &meta.sha256, &content.sha256)) return error.InvalidTableStorageGraph;
            var buffer: [64 * 1024]u8 = undefined;
            var digest = std.crypto.hash.sha2.Sha256.init(.{});
            var offset: u64 = 0;
            while (offset < content.bytes) {
                const length: u32 = @intCast(@min(buffer.len, content.bytes - offset));
                const bytes = try index.store.getRange(key, offset, length, &buffer);
                if (bytes.len != length) return error.InvalidTableStorageGraph;
                digest.update(bytes);
                offset += length;
            }
            if (!std.mem.eql(u8, &digest.finalResult(), &content.sha256)) return error.InvalidTableStorageGraph;
            try markContent(workspace, key, content);
        },
        else => unreachable,
    }
    return true;
}

test "only page-only catalog directories share scheduled work across frontiers" {
    const Schedule = struct {
        roots: std.AutoHashMap([32]u8, void),
        directories: std.ArrayList(c.DirectCatalogWalk) = .empty,

        pub fn visited(self: *@This(), digest: [32]u8) !bool {
            return (try self.roots.getOrPut(digest)).found_existing;
        }
        pub fn enqueue(self: *@This(), work: Work) !void {
            try self.directories.append(std.testing.allocator, work.catalog_walk);
        }
    };
    var schedule: Schedule = .{ .roots = .init(std.testing.allocator) };
    defer schedule.roots.deinit();
    defer schedule.directories.deinit(std.testing.allocator);
    var walk = c.DirectCatalogWalk.initValues(.{ .digest = @splat(1), .location = @splat(2) });
    walk.root.kind = .pages_only;
    for (1..4) |lsn| {
        walk.next_lsn = lsn;
        try enqueueCatalogWalk(&schedule, walk);
    }
    try std.testing.expectEqual(1, schedule.directories.items.len);
    for ([_]c.DirectCatalogWalk.Kind{ .objects, .values }) |kind| {
        walk.root.kind = kind;
        for (1..4) |lsn| {
            walk.next_lsn = lsn;
            try enqueueCatalogWalk(&schedule, walk);
            const scheduled = schedule.directories.items[schedule.directories.items.len - 1];
            try std.testing.expectEqual(kind, scheduled.root.kind);
            try std.testing.expectEqual(lsn, scheduled.next_lsn);
        }
    }
    try std.testing.expectEqual(7, schedule.directories.items.len);
}

test "Table locators share verified frames across admitting frontiers and preserve archive provenance" {
    const Schedule = struct {
        keys: std.AutoHashMap([32]u8, void),
        count: usize = 0,
        pub fn visited(self: *@This(), digest: [32]u8) !bool {
            return (try self.keys.getOrPut(digest)).found_existing;
        }
        pub fn enqueue(self: *@This(), _: Work) !void {
            self.count += 1;
        }
    };
    var schedule: Schedule = .{ .keys = .init(std.testing.allocator) };
    defer schedule.keys.deinit();
    const context: Context = .{ .object = .{ .scope = .{ .realm = 1, .resource = 2, .catalog = 3 }, .branch = 1, .object = 4 }, .partition = 5, .next_lsn = 4, .next_segment = 1 };
    var work: Work = .{ .wal = .{ .context = context, .archive = .empty, .lsn = 1 } };
    for (0..12) |_| try enqueueTableContent(&schedule, work);
    try std.testing.expectEqual(1, schedule.count);
    work.wal.context.next_lsn = work.wal.lsn;
    try std.testing.expectError(error.InvalidTableStorageGraph, enqueueTableContent(&schedule, work));
    work.wal.context.next_lsn = 5;
    try enqueueTableContent(&schedule, work);
    try std.testing.expectEqual(1, schedule.count);
    work.wal.archive = .{ .through = 1, .directory = .{ .digest = @splat(1), .location = @splat(2) } };
    try enqueueTableContent(&schedule, work);
    try std.testing.expectEqual(1, schedule.count);
    work.wal.archive.through = 2;
    try enqueueTableContent(&schedule, work);
    try std.testing.expectEqual(2, schedule.count);
    work.wal.archive.directory.?.digest[0] ^= 1;
    try enqueueTableContent(&schedule, work);
    try std.testing.expectEqual(3, schedule.count);
    work.wal.context.next_segment += 1;
    try enqueueTableContent(&schedule, work);
    work.wal.lsn += 1;
    try enqueueTableContent(&schedule, work);
    const segment: Work = .{ .segment = .{ .sha256 = @splat(7), .bytes = 3 } };
    for (0..12) |_| try enqueueTableContent(&schedule, segment);
    try std.testing.expectEqual(6, schedule.count);
}

test "Table page reuse preserves archive, pin and interpretation ownership" {
    const reference: s.TreeStore.pages.Reference = .{ .digest = @splat(1), .location = @splat(2) };
    const archive: s.TableArchive.Coverage = .{ .through = 2, .directory = reference };
    const context: Context = .{ .object = .{ .scope = .{ .realm = 1, .resource = 2, .catalog = 3 }, .branch = 1, .object = 4 }, .partition = 5, .next_lsn = 4, .next_segment = 1 };
    var later = context;
    later.next_lsn += 1;
    var other = later;
    other.object.object += 1;
    for ([_]Walk.Kind{ .pages_only, .ordered_rows, .physical_schemas, .column_origins }) |kind| {
        const root: Walk.Root = .{ .reference = reference, .kind = kind };
        const first = try tablePageScope(context, root, .empty, false);
        try std.testing.expectEqual(first, try tablePageScope(later, root, archive, true));
        if (kind == .physical_schemas or kind == .column_origins)
            try std.testing.expect(!std.meta.eql(first, try tablePageScope(other, root, archive, true)));
    }
    for ([_]Walk.Kind{ .rows, .scan_rows, .pins }) |kind| {
        const root: Walk.Root = .{ .reference = reference, .kind = kind };
        const first = try tablePageScope(context, root, .empty, false);
        try std.testing.expect(!std.meta.eql(first, try tablePageScope(context, root, archive, false)));
        try std.testing.expect(!std.meta.eql(first, try tablePageScope(later, root, .empty, false)));
        try std.testing.expectEqual(kind != .pins, std.meta.eql(first, try tablePageScope(context, root, .empty, true)));
    }
}
