//! Prepare canonical Document inputs without signing, dispatch or storage access.
const std = @import("std");
const core = @import("transit_document");
const c = @import("root.zig");
const p = c.protocol;
const host = c.DirectHostValues;
const wire = c.DirectTableProtocol;
const M = core.LogicalChange;
const O = core.OrderedChange;
const Allocator = std.mem.Allocator;

pub const Scalar = union(enum) {
    null_value,
    map,
    list,
    text,
    boolean: bool,
    signed: []const u8,
    unsigned: []const u8,
    float: f64,
    string: []const u8,
    binary: wire.Binary,

    fn native(self: Scalar, a: Allocator, limit: u32) !M.Value {
        return switch (self) {
            inline .null_value, .map, .list, .text => |_, tag| .{ .kind = @field(M.Kind, @tagName(tag)) },
            .boolean => |v| .{ .kind = .boolean, .bytes = if (v) &.{1} else &.{0} },
            .string => |v| .{ .kind = .string, .bytes = v },
            .binary => |v| .{ .kind = .binary, .bytes = try v.decode(a, limit) },
            inline .signed, .unsigned, .float => |v, tag| bits: {
                const T = switch (tag) {
                    .signed => i64,
                    .unsigned => u64,
                    .float => f64,
                    else => unreachable,
                };
                const n: T = if (tag == .float) v else try host.native(T, a, v);
                const encoded = try a.create([8]u8);
                std.mem.writeInt(u64, encoded, @bitCast(n), .little);
                break :bits .{ .kind = @field(M.Kind, @tagName(tag)), .bytes = encoded };
            },
        };
    }
};
const MapEdit = struct {
    object: host.Value(M.Dot),
    field: []const u8,
    sequence: ?host.Value(M.SequenceEdit) = null,
    observed: []const host.Value(M.Dot),
    value: ?Scalar,
};
const Ordered = struct {
    path: []const u32,
    parts: []const struct { id: []const u8, content: wire.Binary },
    nodes: []const struct { depth: u32, kind: O.Kind, name: []const u8, value: wire.Binary, span: ?host.Value(O.Span) },
};
pub const Input = struct {
    definition: p.Growth.Definition,
    document: host.Value([16]u8),
    merge_epoch: []const u8,
    base_revision: []const u8,
    byte_limit: u32,
    change: union(enum) { causal: struct { replica: host.Value([16]u8), sequence: []const u8, edits: []const MapEdit }, ordered: Ordered, merge: host.Value(p.DocumentOperation.Merge.Inputs) },
};
pub const Prepared = struct {
    definition: p.Growth.Definition,
    document: host.Value([16]u8),
    lineage: host.Value(p.DocumentOperation.Lineage),
    operations: u16,
    payload: wire.Binary,
};

pub const Native = struct { document: [16]u8, lineage: p.DocumentOperation.Lineage, operations: u16, payload: []const u8 };

pub fn prepare(scratch: *std.heap.ArenaAllocator, output: Allocator, input: Input) !Prepared {
    const native = try compile(scratch.allocator(), input);
    return .{ .definition = input.definition, .document = try host.foreign([16]u8, output, native.document), .lineage = try host.foreign(p.DocumentOperation.Lineage, output, native.lineage), .operations = native.operations, .payload = try wire.Binary.encode(output, native.payload) };
}

pub fn compile(a: Allocator, input: Input) !Native {
    if (input.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    if (input.byte_limit == 0 or input.byte_limit > wire.max_work_bytes) return error.InvalidDocumentLimits;
    const document = try host.native([16]u8, a, input.document);
    const epoch = try c.TableValues.unsigned(input.merge_epoch);
    const base = try c.TableValues.unsigned(input.base_revision);
    var lineage: p.DocumentOperation.Lineage = .{ .profile = .versioned, .merge_epoch = epoch, .base_revision = base, .parent_revision = null, .replica = null, .raw_span = null };
    var operations: u16 = 1;
    const buffer = try a.alloc(u8, input.byte_limit);
    const bytes = switch (input.change) {
        .causal => |change| causal: {
            const sequence = try c.TableValues.unsigned(change.sequence);
            if (sequence == 0 or change.edits.len == 0 or change.edits.len > std.math.maxInt(u16) or change.edits.len > input.byte_limit / 34) return error.InvalidLogicalChange;
            const replica = try host.native([16]u8, a, change.replica);
            lineage.profile = .causal_crdt;
            lineage.replica = .{ .epoch = epoch, .id = replica, .sequence = sequence, .preceding_sequence = sequence - 1 };
            operations = @intCast(change.edits.len);
            const edits = try a.alloc(M.Operation, change.edits.len);
            for (edits, change.edits) |*edit, value| {
                if (value.observed.len > std.math.maxInt(u16) or value.observed.len > input.byte_limit / 26) return error.InvalidLogicalOperation;
                const observed = try a.alloc(u8, value.observed.len * 26);
                for (value.observed, 0..) |dot, i| observed[i * 26 ..][0..26].* = (try host.native(M.Dot, a, dot)).bytes();
                edit.* = .{ .object = try host.native(M.Dot, a, value.object), .field = value.field, .sequence = try host.native(?M.SequenceEdit, a, value.sequence), .observed = observed, .value = if (value.value) |scalar| try scalar.native(a, input.byte_limit) else null };
            }
            break :causal try M.encode(.{ .definition = p.Growth.definition_bytes, .document = document, .epoch = epoch, .replica = replica, .sequence = sequence, .preceding_sequence = sequence - 1, .operations = operations }, edits, buffer);
        },
        .merge => |value| merged: {
            var merge = try host.native(p.DocumentOperation.Merge.Inputs, a, value);
            if (merge.right.through_revision < merge.left.through_revision) std.mem.swap(p.DocumentOperation.Read.Receipt, &merge.left, &merge.right);
            try merge.validate();
            if (!std.mem.eql(u8, &document, &merge.expected.target.document) or base != merge.expected.accepted_revision or epoch != merge.expected.merge_epoch) return error.InvalidDocumentMerge;
            lineage.parent_revision = merge.left.through_revision;
            break :merged try merge.encode(buffer);
        },
        .ordered => |change| ordered: {
            if (change.path.len > std.math.maxInt(u16) or change.nodes.len == 0 or change.nodes.len > input.byte_limit / 14 or change.parts.len > input.byte_limit / 44) return error.InvalidOrderedChange;
            const path = try a.alloc(u8, change.path.len * 4);
            for (change.path, 0..) |child, i| std.mem.writeInt(u32, path[i * 4 ..][0..4], child, .little);
            const parts = try a.alloc(O.Part, change.parts.len);
            for (parts, change.parts) |*part, value| {
                const content = try value.content.decode(a, input.byte_limit);
                part.* = .{ .id = try c.TableValues.unsigned(value.id), .bytes = content, .digest = M.hash(content) };
            }
            const nodes = try a.alloc(O.Node, change.nodes.len);
            var validator: O.Validator = .{ .frames = try a.alloc(O.Frame, nodes.len) };
            for (nodes, change.nodes) |*node, value| {
                node.* = .{ .depth = value.depth, .kind = value.kind, .name = value.name, .value = try value.value.decode(a, input.byte_limit), .span = try host.native(?O.Span, a, value.span) };
                try validator.push(node.*);
            }
            try validator.finish();
            break :ordered try O.encode(.{ .definition = p.Growth.definition_bytes, .document = document, .epoch = epoch, .expected_revision = base, .path = path, .nodes = @intCast(nodes.len), .parts = @intCast(parts.len) }, parts, nodes, buffer);
        },
    };
    try lineage.validate();
    return .{ .document = document, .lineage = lineage, .operations = operations, .payload = bytes };
}

test "direct Document caller prepares typed causal and ordered inputs without a database" {
    const t = std.testing;
    var tmp = std.heap.ArenaAllocator.init(t.allocator);
    defer tmp.deinit();
    const a = tmp.allocator();
    var input: Input = .{ .definition = p.Growth.current_definition, .document = "12345678901234567890123456789012", .merge_epoch = "1", .base_revision = "0", .byte_limit = 1024, .change = .{ .causal = .{
        .replica = "ff00112233445566778899aabbccddee",
        .sequence = "1",
        .edits = &.{.{ .object = try host.foreign(M.Dot, a, .root), .observed = &.{}, .field = "count", .value = .{ .unsigned = "18446744073709551615" } }},
    } } };
    const saved = try prepare(&tmp, a, input);
    const payload = try saved.payload.decode(a, input.byte_limit);
    var decoder = try M.Decoder.init(payload);
    try t.expectEqual(p.Growth.definition_bytes, decoder.header.definition);
    try t.expectEqual(@as(u8, 255), decoder.header.replica[0]);
    const op = (try decoder.next()).?;
    try t.expectEqualStrings("count", op.field);
    try t.expectEqual(.unsigned, op.value.?.kind);
    try t.expectEqual(std.math.maxInt(u64), std.mem.readInt(u64, op.value.?.bytes[0..8], .little));
    try t.expect(try decoder.next() == null);
    input.change = .{ .ordered = .{ .path = &.{}, .parts = &.{}, .nodes = &.{
        .{ .depth = 0, .kind = .list, .name = "", .value = .{ .base64 = "" }, .span = null },
        .{ .depth = 1, .kind = .string, .name = "", .value = .{ .base64 = "YQ==" }, .span = null },
    } } };
    const ordered = try compile(a, input);
    try t.expectEqual(.versioned, ordered.lineage.profile);
    var tree = try O.Decoder.init(ordered.payload);
    try t.expectEqual(.list, (try tree.next()).?.kind);
    try t.expectEqualStrings("a", (try tree.next()).?.value);
    try t.expect(try tree.next() == null);
    input.byte_limit = 64;
    try t.expectError(error.DocumentEncodingCapacity, compile(a, input));
}
