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

/// Decode one owned proposal without opening a collection or creating an
/// operation. Re-encoding checks the byte envelope against its declared lineage.
pub fn decode(arena: *std.heap.ArenaAllocator, proposal: Prepared, byte_limit: u32) !Input {
    if (proposal.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    if (byte_limit == 0 or byte_limit > wire.max_work_bytes) return error.InvalidDocumentLimits;
    const a = arena.allocator();
    const bytes = try proposal.payload.decode(a, byte_limit);
    const lineage = try host.native(p.DocumentOperation.Lineage, a, proposal.lineage);
    try lineage.validate();
    const input: Input = .{
        .definition = proposal.definition,
        .document = proposal.document,
        .merge_epoch = proposal.lineage.merge_epoch,
        .base_revision = proposal.lineage.base_revision,
        .byte_limit = byte_limit,
        .change = if (lineage.profile == .causal_crdt)
            try decodeCausal(a, bytes)
        else if (lineage.parent_revision != null)
            .{ .merge = try host.foreign(p.DocumentOperation.Merge.Inputs, a, try p.DocumentOperation.Merge.Inputs.decode(a, bytes)) }
        else
            .{ .ordered = try decodeOrdered(a, bytes) },
    };
    const canonical = try compile(a, input);
    if (canonical.operations != proposal.operations or !std.meta.eql(canonical.lineage, lineage) or
        !std.mem.eql(u8, canonical.payload, bytes)) return error.InvalidDocumentMutation;
    return input;
}

fn decodeCausal(a: Allocator, bytes: []const u8) !@FieldType(Input, "change") {
    var reader = try M.Decoder.init(bytes);
    if (reader.remaining > bytes.len / 34) return error.InvalidLogicalChange;
    const edits = try a.alloc(MapEdit, reader.remaining);
    for (edits) |*edit| {
        const entry = (try reader.next()) orelse return error.InvalidLogicalChange;
        const observed = try a.alloc(host.Value(M.Dot), entry.observed.len / 26);
        for (observed, 0..) |*dot, i| dot.* = try host.foreign(M.Dot, a, M.Dot.fromBytes(entry.observed[i * 26 ..][0..26]));
        edit.* = .{
            .object = try host.foreign(M.Dot, a, entry.object),
            .field = entry.field,
            .sequence = try host.foreign(?M.SequenceEdit, a, entry.sequence),
            .observed = observed,
            .value = if (entry.value) |value| try decodeScalar(a, value) else null,
        };
    }
    if (try reader.next() != null) return error.InvalidLogicalChange;
    return .{ .causal = .{ .replica = try host.foreign([16]u8, a, reader.header.replica), .sequence = try host.foreign(u64, a, reader.header.sequence), .edits = edits } };
}

fn decodeScalar(a: Allocator, value: M.Value) !Scalar {
    try value.validate();
    return switch (value.kind) {
        inline .map, .list, .text, .null_value => |tag| @unionInit(Scalar, @tagName(tag), {}),
        .boolean => .{ .boolean = value.bytes[0] != 0 },
        .signed => .{ .signed = try host.foreign(i64, a, std.mem.readInt(i64, value.bytes[0..8], .little)) },
        .unsigned => .{ .unsigned = try host.foreign(u64, a, std.mem.readInt(u64, value.bytes[0..8], .little)) },
        .float => .{ .float = @bitCast(std.mem.readInt(u64, value.bytes[0..8], .little)) },
        .string => .{ .string = value.bytes },
        .binary => .{ .binary = try wire.Binary.encode(a, value.bytes) },
    };
}

fn decodeOrdered(a: Allocator, bytes: []const u8) !Ordered {
    var reader = try O.Decoder.init(bytes);
    if (reader.remaining_nodes > bytes.len / 14 or reader.remaining_parts > bytes.len / 44) return error.InvalidOrderedChange;
    const path = try a.alloc(u32, reader.header.path.len / 4);
    for (path, 0..) |*child, i| child.* = std.mem.readInt(u32, reader.header.path[i * 4 ..][0..4], .little);
    const parts = try a.alloc(std.meta.Elem(@FieldType(Ordered, "parts")), reader.remaining_parts);
    for (parts) |*part| {
        const item = (try reader.nextPart()) orelse return error.InvalidOrderedChange;
        part.* = .{ .id = try host.foreign(u64, a, item.id), .content = try wire.Binary.encode(a, item.bytes) };
    }
    const nodes = try a.alloc(std.meta.Elem(@FieldType(Ordered, "nodes")), reader.remaining_nodes);
    for (nodes) |*node| {
        const item = (try reader.next()) orelse return error.InvalidOrderedChange;
        node.* = .{ .depth = item.depth, .kind = item.kind, .name = item.name, .value = try wire.Binary.encode(a, item.value), .span = try host.foreign(?O.Span, a, item.span) };
    }
    if (try reader.next() != null) return error.InvalidOrderedChange;
    return .{ .path = path, .parts = parts, .nodes = nodes };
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
    try t.expectEqualDeep(input, try decode(&tmp, saved, input.byte_limit));
    var corrupt = saved;
    corrupt.operations += 1;
    try t.expectError(error.InvalidDocumentMutation, decode(&tmp, corrupt, input.byte_limit));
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
    try t.expectEqualDeep(input, try decode(&tmp, try prepare(&tmp, a, input), input.byte_limit));
    const ordered = try compile(a, input);
    try t.expectEqual(.versioned, ordered.lineage.profile);
    var tree = try O.Decoder.init(ordered.payload);
    try t.expectEqual(.list, (try tree.next()).?.kind);
    try t.expectEqualStrings("a", (try tree.next()).?.value);
    try t.expect(try tree.next() == null);
    input.byte_limit = 64;
    try t.expectError(error.DocumentEncodingCapacity, compile(a, input));
}
