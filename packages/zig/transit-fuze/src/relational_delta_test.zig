const std = @import("std");
const t = std.testing;
const r = @import("transit_sql_frontend").Relational;
const e = @import("RelationalExecution.zig");
const Output = @import("RelationalOutput.zig");
const Delta = @import("RelationalDelta.zig");
const columns = [_]@import("transit_sql_frontend").TableSchema.Column{.{ .id = 1, .name = "v", .type = .int64, .nullable = true }};
const sources = [_]r.Source{
    .{ .alias = "l", .realm = 1, .resource = 101, .catalog = 9, .owner = 7, .schema = .{ .object = 11, .revision = 1, .next_column = 2, .columns = &columns } },
    .{ .alias = "r", .realm = 1, .resource = 202, .catalog = 9, .owner = 7, .schema = .{ .object = 22, .revision = 1, .next_column = 2, .columns = &columns } },
};
const plan: r.Plan = .{ .sources = &sources, .join = .{ .kind = .left, .left = .{ .source = 0, .id = 1 }, .right = .{ .source = 1, .id = 1 } }, .outputs = &.{.{ .name = "v", .expression = .{ .column = .{ .source = 1, .id = 1 } } }}, .lifetime = .maintained, .budgets = .{ .resident_bytes = 4096, .spill_bytes = 8192, .result_bytes = 16384, .output_rows = 100, .work_steps = 10000, .source_pins = 2 } };
fn cuts(revision: u64) ![2]r.Cut {
    var result: [2]r.Cut = undefined;
    for (sources, 0..) |source, i| result[i] = .{ .domain = .native_resource, .resource = source.resource, .revision = revision, .commitment = @splat(@intCast(revision)), .schema = try source.schema.fingerprint() };
    return result;
}
fn row(bound: r.Bound, ordinal: u64, right: ?r.RowIdentity, value: ?i64) !Output {
    var result: Output = .{ .binding = try bound.fingerprint(), .ordinal = ordinal, .row = .{ .identity = .{ .pair = .{ .left = .{ .origin = 1, .operation = 2, .ordinal = 0 }, .right = right } }, .len = 1 } };
    result.row.cells[0] = if (value) |v| .{ .value = .{ .atom = .{ .signed = v } } } else .null;
    return result;
}
fn roundtrip(value: Delta, previous: ?r.Bound, next: r.Bound) !void {
    var bytes: [Delta.fixed_bytes + 1]u8 = undefined;
    const encoded = try value.encode(previous, next, &bytes);
    try t.expectEqualDeep(value, try Delta.decode(t.allocator, previous, next, encoded));
    for (0..encoded.len) |length| {
        if (Delta.decode(t.allocator, previous, next, encoded[0..length])) |_| return error.AcceptedIncompleteDelta else |_| {}
    }
    bytes[encoded.len] = 0;
    try t.expectError(error.InvalidRelationalDelta, Delta.decode(t.allocator, previous, next, bytes[0 .. encoded.len + 1]));
    bytes[4] ^= 1;
    try t.expectError(error.IncompatibleDefinition, Delta.decode(t.allocator, previous, next, encoded));
}
test "delta identity preserves outer-match transitions and duplicate projected values" {
    const old_cuts = try cuts(1);
    const next_cuts = try cuts(2);
    const old: r.Bound = .{ .plan = plan, .cuts = &old_cuts };
    const next: r.Bound = .{ .plan = plan, .cuts = &next_cuts };
    const unmatched = try row(old, 0, null, null);
    const first = try row(next, 0, .{ .origin = 3, .operation = 4, .ordinal = 0 }, 7);
    const second = try row(next, 1, .{ .origin = 3, .operation = 4, .ordinal = 1 }, 7);
    try t.expectEqual(.lt, try Delta.identityOrder(unmatched.row.identity, first.row.identity, plan));
    try t.expectEqual(.lt, try Delta.identityOrder(first.row.identity, second.row.identity, plan));
    try t.expect(Delta.sameValues(first.row, second.row));
    try roundtrip(.{ .ordinal = 0, .before = unmatched }, old, next);
    try roundtrip(.{ .ordinal = 1, .after = first }, old, next);
    try roundtrip(.{ .ordinal = 2, .after = second }, old, next);
    // An outer transition changes identities; it cannot be disguised as one
    // same-row update. The complete owner transaction binds both changes.
    var buffer: [Delta.fixed_bytes]u8 = undefined;
    try t.expectError(error.InvalidRelationalDelta, (Delta{ .ordinal = 0, .before = unmatched, .after = first }).encode(old, next, &buffer));
    try roundtrip(.{ .ordinal = 0, .before = first }, next, old);
    try roundtrip(.{ .ordinal = 1, .after = unmatched }, next, old);
    try roundtrip(.{ .ordinal = 0, .after = first }, null, next);
    try t.expectError(error.InvalidRelationalDelta, (Delta{ .ordinal = 0, .before = unmatched }).encode(null, next, &buffer));
    try t.expectError(error.InvalidRelationalDelta, (Delta{ .ordinal = 0 }).encode(old, next, &buffer));
}
test "paired update carries both complete bases and ignores changing output ordinals" {
    const old_cuts = try cuts(1);
    const next_cuts = try cuts(2);
    const old: r.Bound = .{ .plan = plan, .cuts = &old_cuts };
    const next: r.Bound = .{ .plan = plan, .cuts = &next_cuts };
    const identity: r.RowIdentity = .{ .origin = 3, .operation = 4, .ordinal = 0 };
    const before = try row(old, 8, identity, 7);
    var after = try row(next, 3, identity, 8);
    try roundtrip(.{ .ordinal = 0, .before = before, .after = after }, old, next);
    var bytes: [Delta.fixed_bytes]u8 = undefined;
    var invalid = before;
    invalid.row.len = 255;
    try t.expectError(error.InvalidRelationalOutput, (Delta{ .ordinal = 0, .before = invalid, .after = after }).encode(old, next, &bytes));
    after.row.cells = before.row.cells;
    try t.expectError(error.InvalidRelationalDelta, (Delta{ .ordinal = 0, .before = before, .after = after }).encode(old, next, &bytes));
    after = try row(next, 3, identity, 8);
    const encoded = try (Delta{ .ordinal = 0, .before = before, .after = after }).encode(old, next, &bytes);
    try t.expectError(error.RelationalSourceChanged, Delta.decode(t.allocator, next, next, encoded));
    const a: @FieldType(e.Output, "identity") = .{ .group = .{ .len = 1 } };
    var b = a;
    b.group.values[0] = .{ .integer = -1 };
    var grouped = plan;
    grouped.group_by = &.{.{ .source = 0, .id = 1 }};
    try t.expectEqual(.lt, try Delta.identityOrder(a, b, grouped));
    try t.expectError(error.InvalidRelationalDelta, Delta.identityOrder(a, before.row.identity, plan));
}

test "unchanged exceptional cells do not produce a maintained delta" {
    const Cell = @import("transit_sql_frontend").Types.Values.Cell;
    const Alternative = @import("transit_sql_frontend").Types.Values.Alternative;
    const old_cuts = try cuts(1);
    const new_cuts = try cuts(2);
    const old: r.Bound = .{ .plan = plan, .cuts = &old_cuts };
    const next: r.Bound = .{ .plan = plan, .cuts = &new_cuts };
    const right: r.RowIdentity = .{ .origin = 3, .operation = 4, .ordinal = 0 };
    var before = try row(old, 0, right, null);
    var after = try row(next, 0, right, null);
    const alternatives = [_]Alternative{
        .{ .counter = 1, .replica = 7, .value = .{ .value = .{ .atom = .{ .signed = 42 } } } },
        .{ .counter = 2, .replica = 8, .value = .{ .type_error = .utf8 } },
    };
    var independent = alternatives;

    before.row.cells[0] = .missing;
    after.row.cells[0] = .missing;
    try t.expect(Delta.sameValues(before.row, after.row));
    after.row.cells[0] = .null;
    try t.expect(!Delta.sameValues(before.row, after.row));
    before.row.cells[0] = .{ .type_error = .boolean };
    after.row.cells[0] = .{ .type_error = .binary };
    try t.expect(!Delta.sameValues(before.row, after.row));

    for ([_]Cell{ .{ .type_error = .binary }, .{ .conflict = &alternatives } }) |cell| {
        before.row.cells[0] = cell;
        after.row.cells[0] = if (cell == .conflict) .{ .conflict = &independent } else cell;
        try t.expect(Delta.sameValues(before.row, after.row));
        const delta: Delta = .{ .ordinal = 0, .before = before, .after = after };
        try t.expectError(error.InvalidRelationalDelta, delta.encodeAlloc(t.allocator, old, next));
    }
    independent[0].value.value.atom.signed = 43;
    try t.expect(!Delta.sameValues(before.row, after.row));
    independent = alternatives;
    independent[1].value.type_error = .boolean;
    try t.expect(!Delta.sameValues(before.row, after.row));
    independent = alternatives;
    independent[1].counter += 1;
    try t.expect(!Delta.sameValues(before.row, after.row));
    independent = alternatives;
    independent[1].replica += 1;
    const change: Delta = .{ .ordinal = 0, .before = before, .after = after };
    const encoded = try change.encodeAlloc(t.allocator, old, next);
    defer t.allocator.free(encoded);
    var restored = try Delta.decode(t.allocator, old, next, encoded);
    defer restored.deinit();
    try t.expect(Delta.sameValues(before.row, restored.before.?.row));
    try t.expect(Delta.sameValues(after.row, restored.after.?.row));
}
