//! Finite typed projection over one authenticated, retained Document revision.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const p = q.protocol;
const f = q.fuze;
const doc = p.DocumentOperation;
const Value = f.Types.Values;
const Page = q.storage.DocumentPartition.CausalPage;
const Kind = @typeInfo(@FieldType(Page, "kind")).optional.child;
const Dot = @typeInfo(@FieldType(Page, "dot")).optional.child;

pub const Selector = union(enum) {
    causal_path: []const []const u8,
    element_path: []const []const u8,
    element_identity: enum { replica, sequence, ordinal },
    ordered_node: u64,

    pub fn validate(self: Selector, field: f.Types.Field) !void {
        if (field.name.len == 0 or field.name.len > (f.Types.Limits{}).name_bytes or
            !std.unicode.utf8ValidateSlice(field.name)) return error.InvalidDocumentProjection;
        try field.validateConstraint();
        try field.type.validate(.{});
        var item = field.type;
        while (item == .list) item = item.list.type.*;
        switch (item) {
            .boolean, .int64, .uint64, .float64, .utf8, .binary => {},
            else => return error.UnsupportedDocumentProjection,
        }
        switch (self) {
            .causal_path => |path| try c.DirectDocumentData.checkPath(path),
            .element_path => |path| if (path.len != 0) try c.DirectDocumentData.checkPath(path),
            .element_identity => |part| {
                const expected: f.Types.Type = if (part == .replica) .binary else .uint64;
                if (std.meta.activeTag(field.type) != std.meta.activeTag(expected)) return error.InvalidDocumentProjection;
            },
            .ordered_node => {},
        }
    }
};

pub const Selection = struct {
    receipt: doc.Read.Receipt,
    selector: Selector,
    parent: ?q.storage.DocumentPartition.SequenceMap = null,
    field: f.Types.Field,

    pub fn validate(self: Selection) !void {
        try self.receipt.validate();
        if ((self.parent != null) != (self.selector == .element_path)) return error.InvalidDocumentProjection;
        if (self.receipt.request.from_revision != self.receipt.through_revision) return error.DocumentSingleRevisionRequired;
        try self.selector.validate(self.field);
        const action: c.DirectDocumentData.Request = switch (self.selector) {
            .causal_path => |path| .{ .causal_cursor = .{ .receipt = self.receipt, .path = path } },
            .element_path => |path| .{ .causal_cursor = .{ .receipt = self.receipt, .path = path, .parent = self.parent orelse return error.InvalidDocumentProjection } },
            .element_identity => return error.InvalidDocumentProjection,
            .ordered_node => |ordinal| .{ .ordered_cursor = .{ .receipt = self.receipt, .selection = .{ .kind = .node, .ordinal = ordinal } } },
        };
        try action.validate(self.receipt.request.operation.principal, self.receipt.request.operation.scope);
    }
};
pub const Projected = struct {
    cell: Value.Cell,
    steps: u32,
    bytes: u32,
    requests: u64,
    encoded_bytes: u64,
};
fn observed(kind: Kind) f.Types.Kind {
    return switch (kind) {
        .null_value => .null_value,
        .boolean => .boolean,
        .signed => .int64,
        .unsigned => .uint64,
        .float => .float64,
        .string => .utf8,
        .binary => .binary,
        .map => .map,
        .list => .list,
        .text => .utf8,
    };
}
fn scalar(kind: Kind, bytes: []const u8, expected: f.Types.Type, at_leaf: bool) !Value.Cell {
    if (kind == .null_value and at_leaf) {
        if (bytes.len != 0) return error.InvalidDocumentResponse;
        return .null;
    }
    const actual = observed(kind);
    if (!at_leaf or actual != f.Types.Kind.fromTag(std.meta.activeTag(expected))) return .{ .type_error = actual };
    const atom: Value.Atom = switch (kind) {
        .boolean => if (bytes.len == 1 and bytes[0] <= 1) .{ .boolean = bytes[0] == 1 } else return error.InvalidDocumentResponse,
        .signed => if (bytes.len == 8) .{ .signed = std.mem.readInt(i64, bytes[0..8], .little) } else return error.InvalidDocumentResponse,
        .unsigned => if (bytes.len == 8) .{ .unsigned = std.mem.readInt(u64, bytes[0..8], .little) } else return error.InvalidDocumentResponse,
        .float => if (bytes.len == 8) .{ .float = @bitCast(std.mem.readInt(u64, bytes[0..8], .little)) } else return error.InvalidDocumentResponse,
        .string, .binary => .{ .bytes = bytes },
        else => return error.InvalidDocumentResponse,
    };
    return .{ .value = .{ .atom = atom } };
}
fn order(_: void, a: Value.Alternative, b: Value.Alternative) bool {
    return a.before(b);
}

const Partition = q.storage.DocumentPartition;
const QueryRun = struct {
    scratch: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    receipt: doc.Read.Receipt,
    requests_left: u64,
    max_bytes: u32,
    max_steps: u32,
    bytes: u32 = 0,
    steps: u32 = 0,
    cells: usize = 0,

    fn fetch(self: *QueryRun, request: c.DirectDocumentData.Request) !c.DirectDocumentData.Result {
        if (self.requests_left == 0) return error.QueryPageBudget;
        self.requests_left -= 1;
        _ = self.scratch.reset(.retain_capacity);
        const response = try c.DirectDocumentClient.apply(self.scratch, self.client, request);
        if (response == .recovering) return error.DocumentPartitionRecovering;
        return response;
    }
    fn charge(self: *QueryRun, steps: u32, bytes: u32) !void {
        if (steps > self.max_steps - self.steps) return error.QueryWorkBudget;
        if (bytes > self.max_bytes - self.bytes) return error.QueryResultBudget;
        self.steps += steps;
        self.bytes += bytes;
    }
    fn newCells(self: *QueryRun, count: usize) !void {
        // Every encoded logical cell has at least a one-byte state. Bound an
        // empty-value or conflict-heavy list before allocating its host cells.
        if (count > self.max_bytes - self.cells) return error.QueryResultBudget;
        self.cells += count;
    }
};
fn alternative(identity: Dot, cell: Value.Cell) Value.Alternative {
    return .{ .counter = identity.sequence, .replica = std.mem.readInt(u128, &identity.replica, .big), .ordinal = identity.ordinal, .value = switch (cell) {
        .null => .null,
        .type_error => |v| .{ .type_error = v },
        .value => |v| .{ .value = v },
        else => unreachable,
    } };
}
fn wantsSequence(kind: Kind, expected: f.Types.Type) bool {
    return (kind == .text and expected == .utf8) or (kind == .list and expected == .list);
}

const Item = struct {
    element: Dot,
    cursor: Partition.SequenceCursor,
    assignment: Dot,
    kind: Kind,
    bytes: []u8,

    fn cell(self: Item, run: *QueryRun, output: std.mem.Allocator, expected: f.Types.Type, at_leaf: bool) anyerror!Value.Cell {
        if (!at_leaf or !wantsSequence(self.kind, expected)) return scalar(self.kind, self.bytes, expected, at_leaf);
        const child = try run.fetch(.{ .sequence_child = .{ .receipt = run.receipt, .cursor = self.cursor, .assignment = self.assignment } });
        if (child != .sequence_cursor) return error.InvalidDocumentResponse;
        try run.charge(child.sequence_cursor.steps - self.cursor.steps, 0);
        return sequenceValue(run, output, child.sequence_cursor, expected);
    }
};

/// Consume one visible list element with all its assignments. The caller owns
/// the returned bytes until its row arena resets. Tombstones remain private.
fn nextElement(run: *QueryRun, output: std.mem.Allocator, cursor: *Partition.SequenceCursor) !?[]Item {
    var items: []Item = &.{};
    var id: ?Dot = null;
    while (true) {
        const before = cursor.*;
        const response = try run.fetch(.{ .sequence_page = .{ .receipt = run.receipt, .cursor = before } });
        if (response != .sequence_page) return error.InvalidDocumentResponse;
        const page = response.sequence_page orelse {
            if (!before.complete or items.len != 0) return error.InvalidDocumentResponse;
            return null;
        };
        try run.charge(page.cursor.steps - before.steps, page.cursor.bytes - before.bytes);
        cursor.* = page.cursor;
        switch (page.part) {
            .progress, .complete => continue,
            .text => return error.InvalidDocumentResponse,
            .element => |e| {
                if (items.len == 0) {
                    if (e.alternative != 0 or e.offset != 0) return error.InvalidDocumentResponse;
                    if (e.count > f.Types.Query.max_conflicts) return error.DocumentProjectionCapacity;
                    try run.newCells(1);
                    if (e.count > 1) try run.newCells(e.count);
                    items = try output.alloc(Item, e.count);
                    id = e.element;
                }
                if (e.count != items.len or !e.element.eql(id.?)) return error.InvalidDocumentResponse;
                const item = &items[e.alternative];
                if (e.offset == 0) {
                    if (e.total_bytes - e.data.len > run.max_bytes - run.bytes) return error.QueryResultBudget;
                    item.* = .{ .element = e.element, .cursor = before, .assignment = e.assignment, .kind = e.kind, .bytes = try output.alloc(u8, e.total_bytes) };
                }
                if (!e.assignment.eql(item.assignment) or e.kind != item.kind or e.total_bytes != item.bytes.len)
                    return error.InvalidDocumentResponse;
                const end = e.offset + e.data.len;
                @memcpy(item.bytes[e.offset..end], e.data.slice());
                if (end == item.bytes.len and e.alternative + 1 == e.count) return items;
            },
        }
    }
}

fn sequenceValue(run: *QueryRun, output: std.mem.Allocator, cursor_: Partition.SequenceCursor, expected: f.Types.Type) anyerror!Value.Cell {
    if ((cursor_.kind == .text and expected != .utf8) or (cursor_.kind == .list and expected != .list)) return error.InvalidDocumentResponse;
    var cursor = cursor_;
    var text_bytes: std.ArrayList(u8) = .empty;
    var elements: std.ArrayList(Value.Cell) = .empty;
    if (cursor.kind == .list) {
        while (try nextElement(run, output, &cursor)) |items| {
            if (elements.items.len >= (f.Types.Limits{}).children) return error.DocumentProjectionCapacity;
            const cell = try elementValue(run, output, items, expected.list.type.*, true);
            try elements.append(output, cell);
        }
    } else while (true) {
        const response = try run.fetch(.{ .sequence_page = .{ .receipt = run.receipt, .cursor = cursor } });
        if (response != .sequence_page) return error.InvalidDocumentResponse;
        const page = response.sequence_page orelse break;
        try run.charge(page.cursor.steps - cursor.steps, page.cursor.bytes - cursor.bytes);
        switch (page.part) {
            .progress, .complete => {},
            .text => |chunk| try text_bytes.appendSlice(output, chunk.slice()),
            .element => return error.InvalidDocumentResponse,
        }
        cursor = page.cursor;
    }
    if (!cursor.complete) return error.InvalidDocumentResponse;
    return if (cursor.kind == .text) .{ .value = .{ .atom = .{ .bytes = text_bytes.items } } } else .{ .value = .{ .list = elements.items } };
}

fn elementValue(run: *QueryRun, output: std.mem.Allocator, items: []const Item, expected: f.Types.Type, at_leaf: bool) anyerror!Value.Cell {
    if (items.len == 1) return items[0].cell(run, output, expected, at_leaf);
    const alternatives = try output.alloc(Value.Alternative, items.len);
    for (items, alternatives) |item, *result| result.* = alternative(item.assignment, try item.cell(run, output, expected, at_leaf));
    std.mem.sort(Value.Alternative, alternatives, {}, order);
    return .{ .conflict = alternatives };
}

/// Output owns all returned bytes and alternatives. Scratch is reused for each
/// signed fetch. The caller owns the pin, including its independent release.
pub fn read(retained: *std.heap.ArenaAllocator, scratch: *std.heap.ArenaAllocator, client: c.DirectTableClient, selection: Selection, request_limit: u64, byte_limit: u64, step_limit: u64) !Projected {
    try selection.validate();
    const output = retained.allocator();
    if (request_limit < 3 or byte_limit == 0 or step_limit == 0) return error.QueryPageBudget;
    const path = switch (selection.selector) {
        .element_identity => return error.InvalidDocumentProjection,
        .ordered_node => |ordinal| return readOrdered(output, scratch, client, selection, ordinal, request_limit, byte_limit, step_limit),
        .causal_path, .element_path => |value| value,
    };
    const receipt = selection.receipt;
    var run: QueryRun = .{ .scratch = scratch, .client = client, .receipt = receipt, .requests_left = request_limit, .max_bytes = @intCast(@min(byte_limit, receipt.request.max_bytes)), .max_steps = @intCast(@min(step_limit, receipt.request.max_steps)) };
    const first = try run.fetch(.{ .causal_cursor = .{ .receipt = receipt, .path = path, .parent = selection.parent } });
    if (first != .causal_cursor) return error.DocumentPartitionRecovering;
    var cursor = first.causal_cursor;
    const parent_steps = if (selection.parent) |parent| parent.cursor.steps else 0;
    try run.charge(cursor.steps - parent_steps, 0);
    var alternatives: []Value.Alternative = &.{};
    var dot: ?Dot = null;
    var kind: ?Kind = null;
    var body: []u8 = &.{};
    var status: ?@FieldType(Page, "status") = null;
    var depth: u16 = 0;
    var projected: ?Value.Cell = null;
    while (!cursor.complete) {
        const response = try run.fetch(.{ .causal_page = .{ .receipt = receipt, .path = path, .cursor = cursor } });
        if (response != .causal_page) return error.DocumentPartitionRecovering;
        const page = response.causal_page orelse return error.InvalidDocumentResponse;
        try run.charge(page.cursor.steps - cursor.steps, page.cursor.bytes - cursor.bytes);
        if (status == null) {
            status = page.status;
            depth = page.depth;
            if (page.status == .conflict) {
                if (page.alternatives > f.Types.Query.max_conflicts) return error.DocumentConflictLimitExceeded;
                try run.newCells(page.alternatives);
                alternatives = try output.alloc(Value.Alternative, page.alternatives);
            }
        } else if (status != page.status or depth != page.depth or
            (status == .conflict and page.alternatives != alternatives.len)) return error.InvalidDocumentResponse;
        switch (page.status) {
            .missing => projected = .missing,
            .type_error => projected = .{ .type_error = observed(page.encountered orelse return error.InvalidDocumentResponse) },
            else => {
                const identity = page.dot orelse return error.InvalidDocumentResponse;
                const tag = page.kind orelse return error.InvalidDocumentResponse;
                if (cursor.offset == 0) {
                    if (page.total_bytes - page.data.len > run.max_bytes - run.bytes) return error.QueryResultBudget;
                    body = try output.alloc(u8, page.total_bytes);
                    dot = identity;
                    kind = tag;
                }
                if (!std.meta.eql(dot orelse return error.InvalidDocumentResponse, identity) or kind != tag or body.len != page.total_bytes) return error.InvalidDocumentResponse;
                const end = page.offset + page.data.len;
                @memcpy(body[page.offset..end], page.data.data[0..page.data.len]);
                if (end == body.len) {
                    const cell = if (page.depth == path.len and wantsSequence(tag, selection.field.type)) value: {
                        const start = try run.fetch(.{ .sequence_cursor = .{ .receipt = receipt, .path = path, .selected = cursor.assignment, .parent = selection.parent } });
                        if (start != .sequence_cursor or !start.sequence_cursor.object.eql(identity)) return error.InvalidDocumentResponse;
                        try run.charge(start.sequence_cursor.steps - parent_steps, 0);
                        break :value try sequenceValue(&run, output, start.sequence_cursor, selection.field.type);
                    } else try scalar(tag, body, selection.field.type, page.depth == path.len);
                    if (page.status == .conflict) {
                        if (cursor.assignment >= alternatives.len) return error.InvalidDocumentResponse;
                        alternatives[cursor.assignment] = alternative(identity, cell);
                    } else projected = cell;
                }
            },
        }
        cursor = page.cursor;
    }
    if (status == .conflict) {
        if (cursor.assignment != alternatives.len) return error.InvalidDocumentResponse;
        std.mem.sort(Value.Alternative, alternatives, {}, order);
        projected = .{ .conflict = alternatives };
    }
    const cell = projected orelse return error.InvalidDocumentResponse;
    const size = try encodedSize(cell, selection.field, byte_limit);
    // The owner checks the live revision pin and current grant even at EOF.
    const end = try run.fetch(.{ .causal_page = .{ .receipt = receipt, .path = path, .cursor = cursor } });
    if (end != .causal_page or end.causal_page != null) return error.InvalidDocumentResponse;
    return .{ .encoded_bytes = size, .cell = cell, .steps = run.steps, .bytes = run.bytes, .requests = request_limit - run.requests_left };
}

fn encodedSize(cell: Value.Cell, field: f.Types.Field, limit: u64) !u64 {
    var buffer: [256]u8 = undefined;
    var encoded: std.Io.Writer.Discarding = .init(&buffer);
    try f.Types.Codec.writeBound(cell, field, &encoded.writer);
    if (encoded.fullCount() > limit) return error.QueryResultBudget;
    return encoded.fullCount();
}

/// A row source over a single list on a pinned revision. Filtered rows, missing
/// fields and an empty list all consume the same original request/work budget.
pub const Expansion = struct {
    client: c.DirectTableClient,
    receipt: doc.Read.Receipt,
    declarations: std.heap.ArenaAllocator,
    scratch: std.heap.ArenaAllocator,
    row: std.heap.ArenaAllocator,
    fields: f.Types.Decoded,
    selectors: []Selector,
    cursor: Partition.SequenceCursor,
    requests: u64,
    request_limit: u64,
    source_bytes: u32,
    steps: u32,
    result_bytes: u64,

    pub fn init(allocator: std.mem.Allocator, client: c.DirectTableClient, receipt: doc.Read.Receipt, projection: q.DirectDocumentRetention.Projection, limits: q.DirectTableQuery.Limits) !*Expansion {
        const path = projection.expand orelse return error.InvalidDocumentProjection;
        const self = try allocator.create(Expansion);
        errdefer allocator.destroy(self);
        self.* = .{
            .client = client,
            .receipt = receipt,
            .declarations = .init(allocator),
            .scratch = .init(allocator),
            .row = .init(allocator),
            .fields = try projection.decode(allocator),
            .selectors = undefined,
            .cursor = undefined,
            .requests = 2,
            .request_limit = limits.requests,
            .source_bytes = receipt.request.max_bytes,
            .steps = receipt.request.max_steps,
            .result_bytes = limits.result_bytes,
        };
        errdefer self.close();
        const a = self.declarations.allocator();
        self.selectors = try a.alloc(Selector, projection.selectors.len);
        for (projection.selectors, self.selectors) |selector, *owned| owned.* = switch (selector) {
            inline .causal_path, .element_path => |names, tag| blk: {
                const copy = try a.alloc([]const u8, names.len);
                for (names, copy) |name, *out| out.* = try a.dupe(u8, name);
                break :blk @unionInit(Selector, @tagName(tag), copy);
            },
            .element_identity => selector,
            .ordered_node => return error.InvalidDocumentProjection,
        };
        var run = self.budget();
        const field = try run.fetch(.{ .causal_cursor = .{ .receipt = receipt, .path = path } });
        if (field != .causal_cursor) return error.DocumentPartitionRecovering;
        const first = try run.fetch(.{ .causal_page = .{ .receipt = receipt, .cursor = field.causal_cursor, .path = path } });
        if (first != .causal_page) return error.DocumentPartitionRecovering;
        const page = first.causal_page orelse return error.InvalidDocumentResponse;
        try run.charge(page.cursor.steps, page.cursor.bytes);
        if (page.status == .missing) return error.QueryExpansionMissing;
        if (page.status == .null_value) return error.QueryExpansionNull;
        if (page.status == .conflict) return error.QueryExpansionConflict;
        if (page.status != .value or page.depth != path.len or page.kind != .list) return error.QueryExpansionTypeError;
        const source = try run.fetch(.{ .sequence_cursor = .{ .receipt = receipt, .path = path, .selected = 0 } });
        if (source != .sequence_cursor or !source.sequence_cursor.object.eql(page.dot orelse return error.InvalidDocumentResponse))
            return error.InvalidDocumentResponse;
        self.cursor = source.sequence_cursor;
        try run.charge(self.cursor.steps, self.cursor.bytes);
        self.account(&run);
        return self;
    }

    fn budget(self: *Expansion) QueryRun {
        return .{ .scratch = &self.scratch, .client = self.client, .receipt = self.receipt, .requests_left = (self.request_limit - self.requests) / 2, .max_bytes = self.source_bytes, .max_steps = self.steps };
    }

    fn account(self: *Expansion, run: *QueryRun) void {
        self.requests += ((self.request_limit - self.requests) / 2 - run.requests_left) * 2;
        self.source_bytes -= run.bytes;
        self.steps -= run.steps;
    }

    pub fn next(self: *Expansion) !?[]const Value.Cell {
        _ = self.row.reset(.retain_capacity);
        const output = self.row.allocator();
        var run = self.budget();
        const items = (try nextElement(&run, output, &self.cursor)) orelse {
            self.account(&run);
            return null;
        };
        const cells = try output.alloc(Value.Cell, self.selectors.len);
        for (self.selectors, self.fields.type.structure, cells) |selector, field, *cell| {
            if (selector == .element_identity) {
                const element = &items[0].element;
                cell.* = .{ .value = .{ .atom = switch (selector.element_identity) {
                    .replica => .{ .bytes = &element.replica },
                    .sequence => .{ .unsigned = element.sequence },
                    .ordinal => .{ .unsigned = element.ordinal },
                } } };
                self.result_bytes -= try encodedSize(cell.*, field, self.result_bytes);
            } else if (selector == .element_path and (selector.element_path.len == 0 or items.len != 1 or items[0].kind != .map)) {
                cell.* = try elementValue(&run, output, items, field.type, selector.element_path.len == 0);
                self.result_bytes -= try encodedSize(cell.*, field, self.result_bytes);
            } else {
                const parent: ?Partition.SequenceMap = if (selector == .element_path) .{ .cursor = items[0].cursor, .assignment = items[0].assignment } else null;
                const value = try read(&self.row, &self.scratch, self.client, .{ .receipt = self.receipt, .selector = selector, .field = field, .parent = parent }, run.requests_left, @min(run.max_bytes - run.bytes, self.result_bytes), run.max_steps - run.steps);
                cell.* = value.cell;
                run.requests_left -= value.requests;
                try run.charge(value.steps, value.bytes);
                self.result_bytes -= value.encoded_bytes;
            }
        }
        self.account(&run);
        return cells;
    }

    fn close(self: *Expansion) void {
        self.fields.deinit();
        self.row.deinit();
        self.scratch.deinit();
        self.declarations.deinit();
    }

    pub fn deinit(self: *Expansion) void {
        const allocator = self.row.child_allocator;
        self.close();
        allocator.destroy(self);
    }
};

const OrderedPage = q.storage.DocumentPartition.OrderedPage;
const OrderedNode = @typeInfo(@FieldType(OrderedPage, "node")).optional.child;

fn orderedCell(node: OrderedNode, body: []const u8, expected: f.Types.Type) !Value.Cell {
    const kind: Kind = switch (node.kind) {
        .null_value => .null_value,
        .boolean => .boolean,
        .signed => .signed,
        .unsigned => .unsigned,
        .float => .float,
        .string, .text, .attribute, .comment, .processing_instruction => .string,
        .binary => .binary,
        .map => .map,
        .list => return .{ .type_error = .list },
        .element => return .{ .type_error = .structure },
        .missing => return .missing,
        .type_error => return .{ .type_error = .unknown },
        // Lexical numbers have arbitrary precision. A caller can inspect their
        // original bytes through the ordered reader without rounding them.
        .number, .conflict => return error.UnsupportedDocumentProjection,
    };
    return scalar(kind, body, expected, true);
}

fn readOrdered(output: std.mem.Allocator, scratch: *std.heap.ArenaAllocator, client: c.DirectTableClient, selection: Selection, ordinal: u64, request_limit: u64, byte_limit: u64, step_limit: u64) !Projected {
    const receipt = selection.receipt;
    const first = try c.DirectDocumentClient.apply(scratch, client, .{ .ordered_cursor = .{
        .receipt = receipt,
        .selection = .{ .kind = .node, .ordinal = ordinal },
    } });
    if (first != .ordered_cursor) return error.DocumentPartitionRecovering;
    var cursor = first.ordered_cursor;
    var requests: u64 = 1;
    var node: ?OrderedNode = null;
    var body: []u8 = &.{};
    var copied: usize = 0;
    while (!cursor.complete) {
        _ = scratch.reset(.retain_capacity);
        if (requests >= request_limit - 1) return error.QueryPageBudget;
        requests += 1;
        const response = try c.DirectDocumentClient.apply(scratch, client, .{ .ordered_page = .{ .receipt = receipt, .cursor = cursor } });
        if (response != .ordered_page) return error.DocumentPartitionRecovering;
        const page = response.ordered_page orelse return error.InvalidDocumentResponse;
        if (page.ordinal != ordinal) return error.InvalidDocumentResponse;
        if (page.cursor.steps > step_limit) return error.QueryWorkBudget;
        if (page.cursor.bytes > byte_limit) return error.QueryResultBudget;
        switch (page.section) {
            .node => {
                if (node != null) return error.InvalidDocumentResponse;
                node = page.node orelse return error.InvalidDocumentResponse;
                if (node.?.value_bytes > @min(byte_limit, receipt.request.max_bytes)) return error.QueryResultBudget;
                body = try output.alloc(u8, node.?.value_bytes);
            },
            .name => {
                if (node == null or page.total_bytes != node.?.name_bytes) return error.InvalidDocumentResponse;
            },
            .value => {
                if (node == null or page.total_bytes != body.len or page.offset != copied or page.data.len == 0) return error.InvalidDocumentResponse;
                @memcpy(body[copied..][0..page.data.len], page.data.data[0..page.data.len]);
                copied += page.data.len;
            },
            else => return error.InvalidDocumentResponse,
        }
        cursor = page.cursor;
    }
    if (copied != body.len) return error.InvalidDocumentResponse;
    const cell = try orderedCell(node orelse return error.InvalidDocumentResponse, body, selection.field.type);
    const size = try encodedSize(cell, selection.field, byte_limit);
    _ = scratch.reset(.retain_capacity);
    const terminal = try c.DirectDocumentClient.apply(scratch, client, .{ .ordered_page = .{ .receipt = receipt, .cursor = cursor } });
    if (terminal != .ordered_page or terminal.ordered_page != null) return error.InvalidDocumentResponse;
    return .{ .encoded_bytes = size, .cell = cell, .steps = cursor.steps, .bytes = cursor.bytes, .requests = requests + 1 };
}
