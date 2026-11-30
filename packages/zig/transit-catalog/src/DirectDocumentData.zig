//! Signed payload operations on a catalogued Document tree. A caller retains
//! its original operation across uncertain publication and partition recovery.
const std = @import("std");
const c = @import("root.zig");
const p = c.protocol;
const d = p.DataLifecycle;
const doc = p.DocumentOperation;
const collection = doc.Read.Collection;
const s = c.storage;
const P = s.DocumentPartition;
const w = c.DirectTableProtocol;
const Outcome = s.DocumentEvidence.Outcome;

pub const Work = union(enum) {
    mutation: doc.Mutation,
    rows: s.DocumentRowStatement.Request,
    deletion: doc.Delete,
    checkpoint: doc.Checkpoint,
    read: doc.Read.Request,
    read_release: doc.Read.Release,
    collection_read: collection.Request,
    collection_release: collection.Release,

    pub fn target(self: Work) doc.Partition {
        return switch (self) {
            .deletion => |v| v.expected.target.partition,
            .rows => |v| v.basis.source.target,
            inline .collection_read, .collection_release => |v| v.target,
            inline else => |v| v.target.partition,
        };
    }
    pub fn identity(self: Work) d.Operation {
        return switch (self) {
            inline else => |v| v.operation,
        };
    }
    pub fn validate(self: Work) !void {
        switch (self) {
            inline else => |v| try v.validate(),
        }
    }
    fn access(self: Work) c.DocumentAuthority.Access {
        return switch (self) {
            .mutation => |m| if (m.lineage.profile == .versioned and m.lineage.parent_revision != null) .merge else .mutate,
            .deletion => .mutate,
            .rows => .merge,
            .checkpoint => .checkpoint,
            else => .read,
        };
    }
    pub fn content(self: Work) ?d.Content {
        return switch (self) {
            .mutation => |v| v.payload,
            .rows => |v| v.plan,
            .checkpoint => |v| v.checkpoint,
            else => null,
        };
    }
    pub fn requireOutcome(self: Work, value: Outcome) !void {
        try value.validate();
        switch (self) {
            inline else => |work, tag| {
                const name = @tagName(tag);
                if (!std.mem.eql(u8, name, @tagName(value))) return error.DocumentOperationConflict;
                const receipt = @field(value, name);
                const original = switch (comptime tag) {
                    .mutation => receipt.mutation,
                    .deletion => receipt.deletion,
                    .checkpoint => receipt.checkpoint,
                    .read, .collection_read, .rows => receipt.request,
                    .read_release, .collection_release => receipt.release,
                };
                if (!std.meta.eql(work, original)) return error.DocumentOperationConflict;
            },
        }
    }
};

fn checkRead(receipt: doc.Read.Receipt, cursor: anytype) !void {
    try receipt.validate();
    if (receipt.request.from_revision != receipt.through_revision or !std.meta.eql(cursor.read, receipt.handle()) or
        cursor.revision != receipt.through_revision or cursor.steps > receipt.request.max_steps or cursor.bytes > receipt.request.max_bytes or
        std.mem.allEqual(u8, &cursor.authentication, 0)) return error.InvalidDocumentCursor;
}
fn checkSequence(cursor: P.SequenceCursor) !void {
    try cursor.object.validate(false);
    try cursor.traversal.span.validate(true);
    if (cursor.traversal.after) |dot| try dot.validate(false);
    if (cursor.element) |dot| {
        try dot.validate(false);
        if (cursor.kind != .list or cursor.complete) return error.InvalidDocumentCursor;
    } else if (cursor.offset != 0 or cursor.alternative != 0) return error.InvalidDocumentCursor;
    if (cursor.complete != cursor.traversal.complete or cursor.steps == 0 or std.mem.allEqual(u8, &cursor.path, 0)) return error.InvalidDocumentCursor;
}
pub fn checkPath(path: []const []const u8) !void {
    if (path.len == 0 or path.len > std.math.maxInt(u16)) return error.DocumentPathCapacity;
    var total: usize = 0;
    for (path) |name| {
        if (name.len == 0 or name.len > w.max_work_bytes - total or !std.unicode.utf8ValidateSlice(name)) return error.DocumentPathCapacity;
        total += name.len;
    }
}

/// Source evidence stays typed throughout query execution and release.
pub const ReadReceipt = union(enum) {
    revision: doc.Read.Receipt,
    collection: collection.Receipt,

    pub fn fromOriginal(request: Work, outcome: Outcome) !ReadReceipt {
        try request.requireOutcome(outcome);
        return switch (outcome) {
            .read => |r| .{ .revision = r },
            .collection_read => |r| .{ .collection = r },
            else => error.InvalidDocumentResponse,
        };
    }

    pub fn work(self: ReadReceipt) Work {
        return switch (self) {
            .revision => |r| .{ .read = r.request },
            .collection => |r| .{ .collection_read = r.request },
        };
    }
    pub fn validate(self: ReadReceipt) !void {
        switch (self) {
            inline else => |r| try r.validate(),
        }
    }
    pub fn position(self: ReadReceipt) d.Position {
        return switch (self) {
            .revision => |r| r.cut.accepted,
            .collection => |r| r.cut.observed,
        };
    }
    pub fn release(self: ReadReceipt, operation: d.Operation) Work {
        return switch (self) {
            .revision => |r| .{ .read_release = .{ .target = r.request.target, .operation = operation, .read = r.handle() } },
            .collection => |r| .{ .collection_release = .{ .target = r.request.target, .operation = operation, .read = r.handle() } },
        };
    }
};

pub const RetainedSource = struct {
    authority: c.DirectReadAuthority,
    /// Only SQL-row collection pins carry a frozen relational declaration.
    rows: ?struct { stored: s.DocumentDeclaration.Stored, declaration: w.Binary },

    pub fn decodeRows(self: RetainedSource, allocator: std.mem.Allocator, receipt: collection.Receipt) !s.DocumentDeclaration.Owned {
        const rows = self.rows orelse return error.InvalidDocumentRow;
        const declared = rows.stored.declaration;
        if (rows.stored.retired or declared.configuration.representation != .sql_row or !std.meta.eql(declared.interpretation, receipt.request.target.interpretation)) return error.InvalidDocumentResponse;
        const bytes = try rows.declaration.decode(allocator, s.DocumentDeclaration.max_bytes);
        errdefer allocator.free(bytes);
        return s.DocumentDeclaration.decodeOwned(allocator, rows.stored, bytes);
    }
};

pub const Request = union(enum) {
    apply: struct { work: Work, payload: ?w.Binary, cancel_rows: bool = false },
    original: Work,
    retained_source: ReadReceipt,
    read_eligibility: struct { work: Work, expected: d.Position },
    head: doc.Target,
    guard: doc.Partition,
    observe: doc.Partition,
    row: s.DocumentRow.Read,
    resynchronize: struct { target: doc.Target, replica: [16]u8 },
    accepted_change: doc.Read.Receipt,
    transaction_view: s.DocumentTransaction.Read,
    transaction_observation: doc.Partition,
    checkpoint_preview: struct { target: doc.Target, expected: doc.Cut },
    cursor: doc.Read.Receipt,
    revision: doc.Read.Cursor,
    causal_cursor: struct { receipt: doc.Read.Receipt, path: []const []const u8, parent: ?P.SequenceMap = null },
    causal_page: struct { receipt: doc.Read.Receipt, path: []const []const u8, cursor: P.CausalCursor },
    sequence_cursor: struct { receipt: doc.Read.Receipt, path: []const []const u8, selected: u32, parent: ?P.SequenceMap = null },
    sequence_child: struct { receipt: doc.Read.Receipt, cursor: P.SequenceCursor, assignment: @FieldType(P.SequenceCursor, "object") },
    sequence_page: struct { receipt: doc.Read.Receipt, cursor: P.SequenceCursor },
    ordered_cursor: struct { receipt: doc.Read.Receipt, selection: P.OrderedSelection },
    ordered_page: struct { receipt: doc.Read.Receipt, cursor: P.OrderedCursor },
    ordered_node: struct { receipt: doc.Read.Receipt, ordinal: u64 },
    collection_cursor: collection.Receipt,
    collection_page: struct { receipt: collection.Receipt, cursor: collection.Cursor },

    pub fn target(self: Request) doc.Partition {
        return switch (self) {
            .apply => |v| v.work.target(),
            .original => |v| v.target(),
            .retained_source => |r| r.work().target(),
            .read_eligibility => |v| v.work.target(),
            inline .guard, .observe, .transaction_observation => |v| v,
            .head => |v| v.partition,
            .row => |v| v.target,
            .resynchronize => |v| v.target.partition,
            .accepted_change => |v| v.request.target.partition,
            .transaction_view => |v| v.partition(),
            .checkpoint_preview => |v| v.target.partition,
            .cursor => |v| v.request.target.partition,
            .revision => |v| v.coverage.cut.target.partition,
            .collection_cursor => |v| v.request.target,
            .collection_page => |v| v.receipt.request.target,
            inline .causal_cursor, .causal_page, .sequence_cursor, .sequence_page, .sequence_child, .ordered_cursor, .ordered_page, .ordered_node => |v| v.receipt.request.target.partition,
        };
    }
    pub fn identity(self: Request) ?d.Operation {
        return switch (self) {
            .apply => |v| v.work.identity(),
            .original => |v| v.identity(),
            .retained_source => |r| r.work().identity(),
            .read_eligibility => |v| v.work.identity(),
            inline .cursor, .collection_cursor, .accepted_change => |v| v.request.operation,
            .revision => |v| v.read.owner,
            .collection_page => |v| v.cursor.read.owner,
            inline .causal_cursor, .causal_page, .sequence_cursor, .sequence_page, .sequence_child, .ordered_cursor, .ordered_page, .ordered_node => |v| v.receipt.request.operation,
            .row => |v| if (v.source) |receipt| receipt.request.operation else null,
            .head, .guard, .observe, .resynchronize, .transaction_view, .transaction_observation, .checkpoint_preview => null,
        };
    }
    pub fn control(self: Request) bool {
        return self == .original or self == .read_eligibility or (self == .apply and (self.apply.work == .read_release or self.apply.work == .collection_release));
    }
    fn access(self: Request) c.DocumentAuthority.Access {
        return switch (self) {
            .apply => |v| v.work.access(),
            .original => |v| v.access(),
            .checkpoint_preview => .checkpoint,
            else => .read,
        };
    }
    pub fn mutation(self: Request) bool {
        return self == .apply;
    }
    pub fn validate(self: Request, principal: u64, scope: d.Scope) !void {
        const selected = self.target();
        try selected.validate();
        if (!std.meta.eql(selected.interpretation.object.scope, scope)) return error.CatalogDenied;
        if (self.identity()) |op| {
            try selected.requireOperation(op);
            if (op.principal != principal) return error.CatalogDenied;
        }
        switch (self) {
            .read_eligibility => |v| {
                if (v.work != .read and v.work != .collection_read) return error.InvalidDocumentRead;
                try v.work.validate();
                try v.expected.validate();
                if (v.work == .read) if (v.work.read.expected) |original| if (!std.meta.eql(original, v.expected)) return error.DocumentReadConflict;
                if (v.expected.next_lsn == 0) return error.InvalidDocumentRead;
            },
            .resynchronize => |v| {
                try v.target.validate();
                if (std.mem.allEqual(u8, &v.replica, 0)) return error.InvalidDocumentReplicaState;
            },
            .accepted_change => |receipt| {
                try receipt.validate();
                if (receipt.request.from_revision != receipt.through_revision) return error.DocumentSingleRevisionRequired;
            },
            .checkpoint_preview => |v| {
                try v.target.validate();
                try v.expected.validate();
                try v.target.requireHistorical(v.expected.target);
            },
            .apply => |v| {
                try v.work.validate();
                if (v.cancel_rows and v.work != .rows) return error.InvalidDocumentStatement;
                if ((v.payload != null) != (v.work.content() != null)) return error.InvalidDocumentMutation;
            },
            inline .causal_cursor, .causal_page, .sequence_cursor => |v| {
                try v.receipt.validate();
                try checkPath(v.path);
                if (@hasField(@TypeOf(v), "cursor")) {
                    try checkRead(v.receipt, v.cursor);
                    try v.cursor.object.validate(true);
                    if (!std.meta.eql(try P.mapPathHash(v.cursor.object, v.path), v.cursor.path)) return error.InvalidDocumentCursor;
                } else if (v.parent) |parent| {
                    try parent.assignment.validate(false);
                    try checkRead(v.receipt, parent.cursor);
                    try checkSequence(parent.cursor);
                    if (parent.cursor.kind != .list or parent.cursor.complete or parent.cursor.offset != 0) return error.InvalidDocumentCursor;
                }
            },
            inline .sequence_page, .sequence_child => |v, tag| {
                if (comptime tag == .sequence_child) {
                    try v.assignment.validate(false);
                    if (v.cursor.kind != .list or v.cursor.complete or v.cursor.offset != 0) return error.InvalidDocumentCursor;
                }
                try checkRead(v.receipt, v.cursor);
                try checkSequence(v.cursor);
            },
            .ordered_cursor => |v| {
                try v.receipt.validate();
                try v.selection.validate();
            },
            .ordered_node => |v| try v.receipt.validate(),
            .ordered_page => |v| {
                try checkRead(v.receipt, v.cursor);
                try v.cursor.selection.validate();
            },
            .collection_page => |v| {
                try v.receipt.validate();
                try v.cursor.validate();
                if (!std.meta.eql(v.receipt.handle(), v.cursor.read)) return error.InvalidDocumentCursor;
            },
            inline else => |v| try v.validate(),
        }
    }
};

pub const ReadEligibility = struct {
    operation: d.Operation,
    expected: d.Position,
    state: enum { original, waiting, eligible, unavailable },
    authority: c.DirectReadAuthority,
};

pub const Result = union(enum) {
    recovering: P.RecoveryProgress,
    receipt: ?Outcome,
    retained_source: RetainedSource,
    read_eligibility: ReadEligibility,
    head: ?collection.Head,
    guard: p.Transaction.DocumentGuard,
    observation: struct { guard: p.Transaction.DocumentGuard, authority: c.DirectReadAuthority },
    row: s.DocumentRow.View,
    resynchronize: P.Resynchronization,
    accepted_change: union(enum) { checkpoint: doc.Cut, mutation: struct { receipt: doc.MutationReceipt, payload: w.Binary } },
    transaction_view: s.DocumentTransaction.ReadResult,
    transaction_observation: p.Transaction.DocumentReadView,
    checkpoint_preview: w.Binary,
    cursor: doc.Read.Cursor,
    revision: ?struct { revision: u64, state: w.Binary, cursor: doc.Read.Cursor },
    causal_cursor: P.CausalCursor,
    causal_page: ?P.CausalPage,
    sequence_cursor: P.SequenceCursor,
    sequence_page: ?P.SequencePage,
    ordered_cursor: P.OrderedCursor,
    ordered_page: ?P.OrderedPage,
    ordered_node: P.OrderedNodeInspection,
    collection_cursor: collection.Cursor,
    collection_page: collection.Page,

    pub fn requireDelegatedCut(self: Result, grant: c.DirectReadDelegation) !void {
        if (self == .receipt) if (self.receipt) |outcome| switch (outcome) {
            .read => |r| try grant.requireSource(r.request.target.partition.interpretation, r.cut.accepted),
            .collection_read => |r| try grant.requireSource(r.request.target.interpretation, r.cut.observed),
            .read_release, .collection_release => {},
            else => return error.TableDelegationDenied,
        };
    }

    pub fn validate(self: Result, allocator: std.mem.Allocator, request: Request) !void {
        if (self == .recovering) {
            try self.recovering.position.validate();
            if (self.recovering.complete or self.recovering.examined > 64 or self.recovering.position.next_lsn == 0) return error.InvalidDocumentResponse;
            return;
        }
        switch (request) {
            .read_eligibility => |v| {
                if (self != .read_eligibility or !std.meta.eql(self.read_eligibility.operation, v.work.identity()) or !std.meta.eql(self.read_eligibility.expected, v.expected)) return error.InvalidDocumentResponse;
                try self.read_eligibility.authority.validate();
            },
            .retained_source => |receipt| {
                if (self != .retained_source) return error.InvalidDocumentResponse;
                try self.retained_source.authority.validate();
                if (self.retained_source.rows != null) {
                    if (receipt != .collection) return error.InvalidDocumentResponse;
                    var owned = try self.retained_source.decodeRows(allocator, receipt.collection);
                    owned.deinit();
                }
            },
            .observe => |target| {
                if (self != .observation) return error.InvalidDocumentResponse;
                try self.observation.guard.validate();
                try self.observation.guard.source.target.requireSame(target);
                try self.observation.authority.validate();
            },
            .guard => |target| {
                if (self != .guard) return error.InvalidDocumentResponse;
                try self.guard.validate();
                try self.guard.source.target.requireSame(target);
            },
            .resynchronize => |v| {
                if (self != .resynchronize) return error.InvalidDocumentResponse;
                try self.resynchronize.validate();
                if (!std.meta.eql(v.target, self.resynchronize.target) or !std.meta.eql(v.replica, self.resynchronize.replica)) return error.InvalidDocumentResponse;
            },
            .accepted_change => |pin| {
                if (self != .accepted_change) return error.InvalidDocumentResponse;
                switch (self.accepted_change) {
                    .checkpoint => |cut| {
                        try cut.validate();
                        try pin.request.target.requireHistorical(cut.target);
                        if (cut.merge_epoch < 2 or cut.merge_epoch > pin.cut.merge_epoch or cut.accepted_revision != pin.through_revision or
                            cut.accepted.partition != pin.cut.accepted.partition or cut.accepted.next_lsn > pin.cut.accepted.next_lsn or
                            (cut.accepted_revision == pin.cut.accepted_revision and !std.meta.eql(cut, pin.cut))) return error.InvalidDocumentResponse;
                    },
                    .mutation => |found| {
                        try found.receipt.validate();
                        try pin.request.target.requireHistorical(found.receipt.mutation.target);
                        if (found.receipt.mutation.lineage.merge_epoch > pin.cut.merge_epoch or found.receipt.accepted_revision != pin.through_revision or found.receipt.accepted.partition != pin.cut.accepted.partition or found.receipt.accepted.next_lsn > pin.cut.accepted.next_lsn or
                            (pin.through_revision == pin.cut.accepted_revision and !std.meta.eql(pin.cut.state, found.receipt.state))) return error.InvalidDocumentResponse;
                        const bytes = try found.payload.decode(allocator, pin.request.max_bytes);
                        defer allocator.free(bytes);
                        if (!std.meta.eql(found.receipt.mutation.payload, s.LogBatch.content(bytes))) return error.InvalidDocumentResponse;
                    },
                }
            },
            .transaction_observation => |target| {
                if (self != .transaction_observation) return error.InvalidDocumentResponse;
                try self.transaction_observation.validate();
                try target.requireSame(self.transaction_observation.source.source.target);
            },
            .transaction_view => |v| {
                if (self != .transaction_view) return error.InvalidDocumentResponse;
                try self.transaction_view.validate(allocator, v);
            },
            .row => |v| {
                if (self != .row) return error.InvalidDocumentResponse;
                try self.row.validate(allocator, v);
            },
            .apply, .original => {
                if (self != .receipt) return error.InvalidDocumentResponse;
                if (self.receipt) |v| try (if (request == .original) request.original else request.apply.work).requireOutcome(v) else if (request == .apply) return error.InvalidDocumentResponse;
            },
            .checkpoint_preview => |v| {
                if (self != .checkpoint_preview) return error.InvalidDocumentResponse;
                const bytes = try self.checkpoint_preview.decode(allocator, s.DocumentLogicalState.max_bytes);
                defer allocator.free(bytes);
                const state = try s.DocumentLogicalState.decode(allocator, bytes);
                if (!std.meta.eql(state.target, v.target) or state.epoch != try std.math.add(u64, v.expected.merge_epoch, 1)) return error.InvalidDocumentResponse;
            },
            .head => |target| {
                if (self != .head) return error.InvalidDocumentResponse;
                if (self.head) |head| {
                    try head.validate();
                    try target.requireHistorical(head.basis().target);
                }
            },
            .cursor => |v| {
                if (self != .cursor) return error.InvalidDocumentResponse;
                try self.cursor.validate();
                if (!std.meta.eql(self.cursor.read, v.handle()) or !std.meta.eql(self.cursor.coverage, try v.initialCoverage())) return error.InvalidDocumentResponse;
            },
            .revision => |before| {
                if (self != .revision) return error.InvalidDocumentResponse;
                if (self.revision) |step| {
                    try step.cursor.validate();
                    const bytes = try step.state.decode(allocator, w.max_work_bytes);
                    defer allocator.free(bytes);
                    var expected = before.coverage;
                    if (expected.complete or step.revision != expected.next_revision) return error.InvalidDocumentResponse;
                    expected.next_revision = try std.math.add(u64, expected.next_revision, 1);
                    expected.steps = try std.math.add(u32, expected.steps, 1);
                    expected.bytes = try std.math.add(u32, expected.bytes, @intCast(bytes.len));
                    expected.complete = step.revision == expected.through_revision;
                    if (bytes.len == 0 or !std.meta.eql(before.read, step.cursor.read) or !std.meta.eql(expected, step.cursor.coverage)) return error.InvalidDocumentResponse;
                } else if (!before.coverage.complete) return error.InvalidDocumentResponse;
            },
            .causal_cursor => |v| {
                if (self != .causal_cursor) return error.InvalidDocumentResponse;
                const got = self.causal_cursor;
                try checkRead(v.receipt, got);
                const object: @TypeOf(got.object) = if (v.parent) |parent| parent.assignment else .root;
                if (!got.object.eql(object) or !std.meta.eql(try P.mapPathHash(object, v.path), got.path) or
                    got.complete or got.assignment != 0 or got.offset != 0) return error.InvalidDocumentResponse;
                if (v.parent) |parent| {
                    if (got.steps <= parent.cursor.steps or got.bytes != parent.cursor.bytes) return error.InvalidDocumentResponse;
                } else if (got.steps != 0 or got.bytes != 0) return error.InvalidDocumentResponse;
            },
            .sequence_cursor => |v| {
                if (self != .sequence_cursor) return error.InvalidDocumentResponse;
                const got = self.sequence_cursor;
                try checkRead(v.receipt, got);
                try checkSequence(got);
                const object: @TypeOf(got.object) = if (v.parent) |parent| parent.assignment else .root;
                if (!std.meta.eql(try P.mapPathHash(object, v.path), got.path) or got.selected != v.selected or
                    !std.meta.eql(got.traversal, @as(@FieldType(P.SequenceCursor, "traversal"), .{})) or
                    got.element != null or got.complete or got.bytes != (if (v.parent) |parent| parent.cursor.bytes else 0))
                    return error.InvalidDocumentResponse;
                if (v.parent) |parent| if (got.steps <= parent.cursor.steps) return error.InvalidDocumentResponse;
            },
            .sequence_child => |v| {
                if (self != .sequence_cursor) return error.InvalidDocumentResponse;
                const got = self.sequence_cursor;
                try checkRead(v.receipt, got);
                try checkSequence(got);
                if (!std.meta.eql(P.sequencePath(v.cursor, v.assignment), got.path) or !got.object.eql(v.assignment) or got.selected != v.cursor.alternative or
                    !std.meta.eql(got.traversal, @as(@FieldType(P.SequenceCursor, "traversal"), .{})) or
                    got.element != null or got.complete or got.steps <= v.cursor.steps or got.bytes != v.cursor.bytes) return error.InvalidDocumentResponse;
            },
            .sequence_page => |v| {
                if (self != .sequence_page) return error.InvalidDocumentResponse;
                const page = self.sequence_page orelse {
                    if (!v.cursor.complete) return error.InvalidDocumentResponse;
                    return;
                };
                const before = v.cursor;
                const after = page.cursor;
                try checkRead(v.receipt, after);
                try checkSequence(after);
                if (before.complete or after.steps <= before.steps or after.bytes < before.bytes or
                    !std.meta.eql(before.path, after.path) or before.selected != after.selected or
                    !before.object.eql(after.object) or before.kind != after.kind or (page.part == .complete) != after.complete) return error.InvalidDocumentResponse;
                const added = after.bytes - before.bytes;
                switch (page.part) {
                    .progress, .complete => if (added != 0 or after.element != null or before.element != null or
                        std.meta.eql(before.traversal, after.traversal)) return error.InvalidDocumentResponse,
                    .text => |data| {
                        try data.validate(false);
                        if (before.kind != .text or added != data.len or data.len == 0 or !std.unicode.utf8ValidateSlice(data.slice()) or
                            !std.mem.allEqual(u8, data.data[data.len..], 0) or std.meta.eql(before.traversal, after.traversal)) return error.InvalidDocumentResponse;
                    },
                    .element => |e| {
                        try e.element.validate(false);
                        try e.assignment.validate(false);
                        try e.data.validate(false);
                        if (before.kind != .list or e.alternative != before.alternative or e.alternative >= e.count or
                            e.offset != before.offset or e.offset > e.total_bytes or e.data.len > e.total_bytes - e.offset or
                            added != e.data.len or !std.mem.allEqual(u8, e.data.data[e.data.len..], 0)) return error.InvalidDocumentResponse;
                        if (before.element) |id| {
                            if (!id.eql(e.element) or !std.meta.eql(before.traversal, after.traversal)) return error.InvalidDocumentResponse;
                        } else if (std.meta.eql(before.traversal, after.traversal)) return error.InvalidDocumentResponse;
                        if (!after.traversal.span.eql(e.element)) return error.InvalidDocumentResponse;
                        const end = e.offset + e.data.len;
                        const finished = end == e.total_bytes;
                        const next = e.alternative + @intFromBool(finished);
                        if ((!finished and e.data.len == 0) or after.offset != (if (finished) @as(u32, 0) else end) or
                            after.alternative != (if (next == e.count) @as(u32, 0) else next) or
                            !std.meta.eql(after.element, if (next == e.count) null else @as(@TypeOf(after.element), e.element))) return error.InvalidDocumentResponse;
                    },
                }
            },
            .ordered_cursor => |v| {
                if (self != .ordered_cursor) return error.InvalidDocumentResponse;
                const got = self.ordered_cursor;
                try checkRead(v.receipt, got);
                const section: P.OrderedSection = switch (v.selection.kind) {
                    .tree, .node => .node,
                    .part => .raw,
                    .topology => .topology,
                };
                if (!std.meta.eql(v.selection, got.selection) or got.section != section or got.ordinal != (v.selection.ordinal orelse 0) or got.complete or got.offset != 0 or got.steps != 0 or got.bytes != 0) return error.InvalidDocumentResponse;
            },
            inline .causal_page, .ordered_page => |v, tag| {
                if (!std.mem.eql(u8, @tagName(self), @tagName(tag))) return error.InvalidDocumentResponse;
                const page = @field(self, @tagName(tag)) orelse {
                    if (!v.cursor.complete) return error.InvalidDocumentResponse;
                    return;
                };
                try page.data.validate(false);
                try checkRead(v.receipt, page.cursor);
                if (v.cursor.complete or page.cursor.steps <= v.cursor.steps or page.cursor.bytes < v.cursor.bytes or
                    page.data.len > page.cursor.bytes - v.cursor.bytes or page.offset != v.cursor.offset or
                    page.offset > page.total_bytes or page.data.len > page.total_bytes - page.offset or
                    !std.mem.allEqual(u8, page.data.data[page.data.len..], 0)) return error.InvalidDocumentResponse;
                if (comptime tag == .causal_page) {
                    if (!page.cursor.object.eql(v.cursor.object) or !std.meta.eql(v.cursor.path, page.cursor.path) or (page.dot == null) != (page.kind == null) or
                        page.data.len != page.cursor.bytes - v.cursor.bytes or page.cursor.assignment < v.cursor.assignment or
                        page.cursor.assignment > page.alternatives) return error.InvalidDocumentResponse;
                    if (page.depth == 0 or page.depth > v.path.len or
                        (page.encountered != null) != (page.status == .type_error)) return error.InvalidDocumentResponse;
                    switch (page.status) {
                        .value, .null_value => if (page.depth != v.path.len or page.alternatives != 1 or page.dot == null or
                            (page.kind == .null_value) != (page.status == .null_value)) return error.InvalidDocumentResponse,
                        .conflict => if (page.alternatives < 2 or page.dot == null) return error.InvalidDocumentResponse,
                        .missing, .type_error => if (page.alternatives != 0 or page.dot != null or page.total_bytes != 0 or
                            !page.cursor.complete or (page.status == .type_error and (page.depth == v.path.len or page.encountered == .map))) return error.InvalidDocumentResponse,
                    }
                    if (page.dot) |dot| {
                        try dot.validate(false);
                        const end = page.offset + page.data.len;
                        const finished = end == page.total_bytes;
                        if ((!finished and page.data.len == 0) or page.cursor.offset != (if (finished) @as(u32, 0) else end) or
                            page.cursor.assignment != (std.math.add(u32, v.cursor.assignment, @intFromBool(finished)) catch return error.InvalidDocumentResponse) or
                            page.cursor.complete != (page.cursor.assignment == page.alternatives)) return error.InvalidDocumentResponse;
                    }
                } else {
                    if (!std.meta.eql(v.cursor.selection, page.cursor.selection) or v.cursor.section != page.section or
                        v.cursor.ordinal != page.ordinal or page.cursor.ordinal < v.cursor.ordinal) return error.InvalidDocumentResponse;
                }
            },
            .ordered_node => |v| {
                if (self != .ordered_node or self.ordered_node.revision != v.receipt.through_revision or
                    self.ordered_node.node.ordinal != v.ordinal or self.ordered_node.steps > v.receipt.request.max_steps) return error.InvalidDocumentResponse;
            },
            .collection_cursor => |receipt| {
                if (self != .collection_cursor) return error.InvalidDocumentResponse;
                try self.collection_cursor.validate();
                const coverage = self.collection_cursor.coverage;
                if (!std.meta.eql(self.collection_cursor.read, receipt.handle()) or coverage.steps != 0 or coverage.after != null or coverage.complete) return error.InvalidDocumentResponse;
            },
            .collection_page => |v| {
                if (self != .collection_page) return error.InvalidDocumentResponse;
                try self.collection_page.validate();
                const after = self.collection_page.cursor;
                const before = v.cursor.coverage;
                if (!std.meta.eql(after.read, v.cursor.read) or after.coverage.heads != try std.math.add(u64, before.heads, self.collection_page.count) or
                    after.coverage.steps < before.steps or after.coverage.bytes < before.bytes or (before.complete and !std.meta.eql(after, v.cursor))) return error.InvalidDocumentResponse;
                if (after.coverage.bytes > v.receipt.request.max_bytes or after.coverage.steps > v.receipt.request.max_steps or
                    after.coverage.bytes - before.bytes > v.receipt.request.page_bytes or self.collection_page.count > v.receipt.request.page_heads) return error.InvalidDocumentResponse;
                var previous = before.after;
                for (self.collection_page.heads[0..self.collection_page.count]) |row| {
                    const basis = row.?.basis();
                    try v.receipt.cut.target.requireHistorical(basis.target.partition);
                    const position = row.?.position();
                    if (position.partition != v.receipt.cut.observed.partition or position.next_lsn > v.receipt.cut.changed_next_lsn) return error.InvalidDocumentResponse;
                    if (previous) |id| if (std.mem.order(u8, &id, &basis.target.document) != .lt) return error.InvalidDocumentResponse;
                    previous = basis.target.document;
                }
                if (!std.meta.eql(previous, after.coverage.after)) return error.InvalidDocumentResponse;
            },
        }
    }
};

pub const Cached = struct {
    initialization: s.DocumentInitialization.Request,
    owner: P,
    pub fn deinit(self: *Cached) void {
        self.owner.deinit();
    }
};

pub const Open = union(enum) { ready: *P, recovering: P.RecoveryProgress };
pub fn openPartition(catalog: *c.DirectCatalog, target: p.DocumentOperation.Partition, current: c.DirectCatalog.DocumentAuthorization, slot: *?Cached, secret: [32]u8) !Open {
    const genesis = try current.definition.genesis(target.partition);
    if (slot.*) |*prior| if (!std.meta.eql(prior.initialization, genesis)) {
        prior.deinit();
        slot.* = null;
    };
    if (slot.* == null) slot.* = .{ .initialization = genesis, .owner = try P.open(catalog.allocator, catalog.data_log, catalog.data_objects, genesis, current.guard, .{ .read_secret = secret }) };
    const owner = &slot.*.?.owner;
    if (!owner.ready or try catalog.data_log.tail(genesis.partition) != owner.root.next_lsn) {
        const progress = try owner.recoverStep(current.guard, 64);
        if (!progress.complete) return .{ .recovering = progress };
    }
    if (owner.root.transaction != null) _ = try owner.resolveTransaction(current.guard);
    try owner.adoptDeclaration(current.definition.stored, current.guard);
    return .{ .ready = owner };
}

pub fn execute(scratch: std.mem.Allocator, output: std.mem.Allocator, catalog: *c.DirectCatalog, slot: *?Cached, secret: [32]u8, policy: c.DirectCatalog.Policy, delegation: ?c.DirectReadDelegation, request: Request) !Result {
    try request.validate(policy.subject.principal(), catalog.store.root.configuration.scope);
    if (request == .transaction_view or request == .transaction_observation) return error.UnsupportedTransactionRead;
    if (delegation) |grant| try grant.allow(.{ .document_data = request });
    const expected = if (delegation) |grant| grant.binding.expected else null;
    const target = request.target();
    const current = try catalog.documentAuthorization(scratch, target, request.access(), policy);
    const owner = switch (try openPartition(catalog, target, current, slot, secret)) {
        .ready => |owner| owner,
        .recovering => |progress| return .{ .recovering = progress },
    };
    const result: Result = switch (request) {
        .read_eligibility => |v| blk: {
            try c.OperationBinding.document(scratch, catalog.data_objects, v.work, false);
            var observed: ReadEligibility = .{ .operation = v.work.identity(), .expected = v.expected, .state = .original, .authority = try readAuthority(current.requirements) };
            if (try owner.originalOutcome(v.work.identity(), current.guard)) |found| {
                try v.work.requireOutcome(found);
                if (delegation) |grant| try (Result{ .receipt = found }).requireDelegatedCut(grant);
                break :blk .{ .read_eligibility = observed };
            }
            const status = switch (v.work) {
                inline .read, .collection_read => |r| try owner.readEligibility(r, v.expected, current.guard),
                else => unreachable,
            };
            observed.state = switch (status) {
                .eligible => .eligible,
                .waiting => .waiting,
                .unavailable => .unavailable,
            };
            break :blk .{ .read_eligibility = observed };
        },
        .retained_source => |receipt| blk: {
            var source: RetainedSource = .{ .authority = try readAuthority(current.requirements), .rows = null };
            switch (receipt) {
                .revision => |r| _ = try owner.readCursor(r, current.guard),
                .collection => |r| {
                    _ = try owner.collectionCursor(r, policy.subject.principal(), current.guard);
                    const original = try s.DocumentCollection.load(scratch, catalog.data_objects, r.source);
                    if (!std.meta.eql(original.cut, r.cut) or !std.meta.eql(original.request, r.request)) return error.DocumentReadConflict;
                    if (original.rows) |rows| {
                        var frozen = try s.DocumentDeclaration.load(scratch, catalog.data_objects, rows.declared);
                        defer frozen.deinit();
                        source.rows = .{ .stored = rows.declared, .declaration = try w.Binary.encode(output, frozen.bytes) };
                    }
                },
            }
            break :blk .{ .retained_source = source };
        },
        .original => |work| blk: {
            try c.OperationBinding.document(scratch, catalog.data_objects, work, false);
            const outcome = try owner.originalOutcome(work.identity(), current.guard);
            if (outcome) |found| try work.requireOutcome(found);
            break :blk .{ .receipt = outcome };
        },
        .apply => |v| blk: {
            const payload = if (v.payload) |wire| try wire.decode(scratch, w.max_work_bytes) else "";
            if (v.work.content()) |content| if (!std.meta.eql(s.LogBatch.content(payload), content)) return error.InvalidDocumentMutation;
            if (delegation) |grant| switch (v.work) {
                inline .read_release, .collection_release => |release, tag| {
                    const acquisition = try owner.originalOutcome(release.read.owner, current.guard) orelse return error.DocumentReadMissing;
                    const receipt = if (tag == .read_release) switch (acquisition) {
                        .read => |r| r,
                        else => return error.DocumentReadConflict,
                    } else switch (acquisition) {
                        .collection_read => |r| r,
                        else => return error.DocumentReadConflict,
                    };
                    try grant.allow(.{ .document_data = .{ .original = if (tag == .read_release) .{ .read = receipt.request } else .{ .collection_read = receipt.request } } });
                    try (Result{ .receipt = acquisition }).requireDelegatedCut(grant);
                    if (!std.meta.eql(receipt.handle(), release.read)) return error.DocumentReadConflict;
                },
                else => {},
            };
            {
                _ = try current.guard.acquire(current.guard.context);
                defer current.guard.release(current.guard.context);
                try c.OperationBinding.document(scratch, catalog.data_objects, v.work, true);
            }
            const receipt: Outcome = switch (v.work) {
                .mutation => |m| .{ .mutation = if (m.lineage.profile == .causal_crdt) try owner.applyCausal(m, payload, current.guard) else try owner.applyOrdered(m, payload, current.guard) },
                .rows => |v1| .{ .rows = try owner.settleRows(v1, payload, v.cancel_rows, current.guard) },
                .deletion => |v1| .{ .deletion = try owner.delete(v1, current.guard) },
                .checkpoint => |v1| .{ .checkpoint = try owner.publishCheckpoint(v1, payload, current.guard) },
                .read => |v1| .{ .read = try owner.beginReadAt(v1, expected, current.guard) },
                .read_release => |v1| .{ .read_release = try owner.releaseRead(v1, current.guard) },
                .collection_read => |v1| .{ .collection_read = try owner.beginCollectionReadAt(v1, expected, current.guard) },
                .collection_release => |v1| .{ .collection_release = try owner.releaseCollectionRead(v1, current.guard) },
            };
            break :blk .{ .receipt = receipt };
        },
        .transaction_view, .transaction_observation => unreachable,
        .guard => .{ .guard = try owner.transactionGuard(current.guard) },
        .observe => .{ .observation = .{ .guard = try owner.transactionGuard(current.guard), .authority = try readAuthority(current.requirements) } },
        .head => |v| .{ .head = try owner.observeHead(v, current.guard) },
        .row => |v| .{ .row = try owner.readRow(output, v, policy.subject.principal(), current.guard) },
        .resynchronize => |v| .{ .resynchronize = try owner.resynchronize(v.target, v.replica, current.guard) },
        .accepted_change => |v| .{ .accepted_change = switch (try owner.acceptedChange(scratch, v, w.max_work_bytes, current.guard)) {
            .checkpoint => |cut| .{ .checkpoint = cut },
            .mutation => |found| blk: {
                defer scratch.free(found.payload);
                break :blk .{ .mutation = .{ .receipt = found.receipt, .payload = try w.Binary.encode(output, found.payload) } };
            },
        } },
        .checkpoint_preview => |v| blk: {
            var bytes: [s.DocumentLogicalState.max_bytes]u8 = undefined;
            break :blk .{ .checkpoint_preview = try w.Binary.encode(output, try owner.previewCheckpoint(v.target, v.expected, &bytes, current.guard)) };
        },
        .cursor => |v| .{ .cursor = try owner.readCursor(v, current.guard) },
        .revision => |v| blk: {
            var step = try owner.readNextRevision(scratch, v, current.guard) orelse break :blk .{ .revision = null };
            defer step.deinit(scratch);
            break :blk .{ .revision = .{ .revision = step.revision, .state = try w.Binary.encode(output, step.state), .cursor = step.cursor } };
        },
        .causal_cursor => |v| .{ .causal_cursor = try owner.causalCursor(v.receipt, v.path, v.parent, current.guard) },
        .causal_page => |v| .{ .causal_page = try owner.readCausalPage(v.cursor, v.path, current.guard) },
        .sequence_cursor => |v| .{ .sequence_cursor = try owner.sequenceCursor(v.receipt, v.path, v.selected, v.parent, current.guard) },
        .sequence_child => |v| .{ .sequence_cursor = try owner.childSequenceCursor(v.cursor, v.assignment, current.guard) },
        .sequence_page => |v| .{ .sequence_page = try owner.readSequencePage(v.cursor, current.guard) },
        .ordered_cursor => |v| .{ .ordered_cursor = try owner.orderedCursor(v.receipt, v.selection, current.guard) },
        .ordered_page => |v| .{ .ordered_page = try owner.readOrderedPage(v.cursor, current.guard) },
        .ordered_node => |v| .{ .ordered_node = try owner.inspectOrderedNode(v.receipt, v.ordinal, current.guard) },
        .collection_cursor => |v| .{ .collection_cursor = try owner.collectionCursor(v, policy.subject.principal(), current.guard) },
        .collection_page => |v| .{ .collection_page = try owner.readCollectionPage(v.cursor, policy.subject.principal(), current.guard) },
    };
    if (delegation) |grant| try result.requireDelegatedCut(grant);
    _ = try current.guard.acquire(current.guard.context);
    current.guard.release(current.guard.context);
    return result;
}

fn readAuthority(requirements: p.Authorization.Guard) !c.DirectReadAuthority {
    const slots = requirements.requirements;
    const authority: c.DirectReadAuthority = .{
        .database = (slots[0] orelse return error.InvalidDocumentAuthority).object.id,
        .schema = (slots[1] orelse return error.InvalidDocumentAuthority).object.id,
        .table = (slots[2] orelse return error.InvalidDocumentAuthority).object.id,
    };
    if (!std.meta.eql(try authority.readGuard(requirements.subject, .document), requirements)) return error.InvalidDocumentAuthority;
    return authority;
}
