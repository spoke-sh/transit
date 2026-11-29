//! Finite scalar projection over one authenticated, retained Document revision.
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

pub const Selector = union(enum) { causal_path: []const []const u8, ordered_node: u64 };

pub const Selection = struct {
    receipt: doc.Read.Receipt,
    selector: Selector,
    field: f.Types.Field,

    pub fn validate(self: Selection) !void {
        try self.receipt.validate();
        if (self.receipt.request.from_revision != self.receipt.through_revision) return error.DocumentSingleRevisionRequired;
        if (self.field.name.len == 0 or self.field.name.len > (f.Types.Limits{}).name_bytes or
            !std.unicode.utf8ValidateSlice(self.field.name)) return error.InvalidDocumentProjection;
        try self.field.validateConstraint();
        try self.field.type.validate(.{});
        switch (self.field.type) {
            .boolean, .int64, .uint64, .float64, .utf8, .binary => {},
            else => return error.UnsupportedDocumentProjection,
        }
        const action: c.DirectDocumentData.Request = switch (self.selector) {
            .causal_path => |path| .{ .causal_cursor = .{ .receipt = self.receipt, .path = path } },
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

/// Output owns all returned bytes and alternatives. Scratch is reused for each
/// signed fetch. The caller owns the pin, including its independent release.
pub fn read(retained: *std.heap.ArenaAllocator, scratch: *std.heap.ArenaAllocator, client: c.DirectTableClient, selection: Selection, request_limit: u64, byte_limit: u64, step_limit: u64) !Projected {
    try selection.validate();
    const output = retained.allocator();
    if (request_limit < 3 or byte_limit == 0 or step_limit == 0) return error.QueryPageBudget;
    const path = switch (selection.selector) {
        .ordered_node => |ordinal| return readOrdered(output, scratch, client, selection, ordinal, request_limit, byte_limit, step_limit),
        .causal_path => |value| value,
    };
    const receipt = selection.receipt;
    const first = try c.DirectDocumentClient.apply(scratch, client, .{ .causal_cursor = .{ .receipt = receipt, .path = path } });
    if (first != .causal_cursor) return error.DocumentPartitionRecovering;
    var cursor = first.causal_cursor;
    var requests: u64 = 1;
    var alternatives: []Value.Alternative = &.{};
    var dot: ?Dot = null;
    var kind: ?Kind = null;
    var body: []u8 = &.{};
    var status: ?@FieldType(Page, "status") = null;
    var depth: u16 = 0;
    var projected: ?Value.Cell = null;
    var allocated: u64 = 0;
    const limit = @min(byte_limit, receipt.request.max_bytes);
    while (!cursor.complete) {
        _ = scratch.reset(.retain_capacity);
        if (requests >= request_limit - 1) return error.QueryPageBudget;
        requests += 1;
        const response = try c.DirectDocumentClient.apply(scratch, client, .{ .causal_page = .{ .receipt = receipt, .path = path, .cursor = cursor } });
        if (response != .causal_page) return error.DocumentPartitionRecovering;
        const page = response.causal_page orelse return error.InvalidDocumentResponse;
        if (page.cursor.steps > step_limit) return error.QueryWorkBudget;
        if (status == null) {
            status = page.status;
            depth = page.depth;
            if (page.status == .conflict) {
                if (page.alternatives > f.Types.Query.max_conflicts) return error.DocumentConflictLimitExceeded;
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
                    if (page.total_bytes > limit - allocated) return error.QueryResultBudget;
                    allocated += page.total_bytes;
                    body = try output.alloc(u8, page.total_bytes);
                    dot = identity;
                    kind = tag;
                }
                if (!std.meta.eql(dot orelse return error.InvalidDocumentResponse, identity) or kind != tag or body.len != page.total_bytes) return error.InvalidDocumentResponse;
                const end = page.offset + page.data.len;
                @memcpy(body[page.offset..end], page.data.data[0..page.data.len]);
                if (end == body.len) {
                    const cell = try scalar(tag, body, selection.field.type, page.depth == path.len);
                    if (page.status == .conflict) {
                        if (cursor.assignment >= alternatives.len) return error.InvalidDocumentResponse;
                        alternatives[cursor.assignment] = .{
                            .counter = identity.sequence,
                            .replica = std.mem.readInt(u128, &identity.replica, .big),
                            .ordinal = identity.ordinal,
                            .value = switch (cell) {
                                .null => .null,
                                .type_error => |v| .{ .type_error = v },
                                .value => |v| .{ .value = v },
                                else => unreachable,
                            },
                        };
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
    try requireSize(cell, selection.field, byte_limit);
    _ = scratch.reset(.retain_capacity);
    // The owner checks the live revision pin and current grant even at EOF.
    const end = try c.DirectDocumentClient.apply(scratch, client, .{ .causal_page = .{ .receipt = receipt, .path = path, .cursor = cursor } });
    if (end != .causal_page or end.causal_page != null) return error.InvalidDocumentResponse;
    return .{ .cell = cell, .steps = cursor.steps, .bytes = cursor.bytes, .requests = requests + 1 };
}

fn requireSize(cell: Value.Cell, field: f.Types.Field, limit: u64) !void {
    var buffer: [256]u8 = undefined;
    var encoded: std.Io.Writer.Discarding = .init(&buffer);
    try f.Types.Codec.writeBound(cell, field, &encoded.writer);
    if (encoded.fullCount() > limit) return error.QueryResultBudget;
}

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
    try requireSize(cell, selection.field, byte_limit);
    _ = scratch.reset(.retain_capacity);
    const terminal = try c.DirectDocumentClient.apply(scratch, client, .{ .ordered_page = .{ .receipt = receipt, .cursor = cursor } });
    if (terminal != .ordered_page or terminal.ordered_page != null) return error.InvalidDocumentResponse;
    return .{ .cell = cell, .steps = cursor.steps, .bytes = cursor.bytes, .requests = requests + 1 };
}
