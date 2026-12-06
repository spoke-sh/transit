const std = @import("std");
const t = std.testing;
const root = @import("root.zig");
const r = root.records;
const p = r.p;
const Model = root.Model;
const Fixture = struct {
    original: r.Original,
    original_hash: [32]u8,
    records: []const struct { encoded: []const u8, sha256: [32]u8 },
    invalid: []const []const u8,
    scenarios: []const struct {
        name: []const u8,
        steps: []const struct { encoded: []const u8, raw: []const u8, accepted: bool, revision: u64 },
        disposition: ?@FieldType(r.Outcome, "disposition"),
    },
};
fn fixture() !std.json.Parsed(Fixture) {
    return p.Json.parseFromSlice(Fixture, t.allocator, @embedFile("fixtures.json"));
}

test "independent canonical records, commitments and malformed encodings" {
    const corpus = try fixture();
    defer corpus.deinit();
    const scratch = try t.allocator.alloc(u8, r.scratch_bytes);
    defer t.allocator.free(scratch);
    const output = try t.allocator.alloc(u8, r.record_bytes);
    defer t.allocator.free(output);
    try t.expectEqualDeep(corpus.value.original_hash, try corpus.value.original.commitment());
    for (corpus.value.records) |vector| {
        const value = try root.Record.decode(vector.encoded, scratch);
        @memset(scratch, 0xaa);
        try t.expectEqualStrings(vector.encoded, try value.encode(output));
        try t.expectEqualDeep(vector.sha256, r.digest(vector.encoded));
    }
    for (corpus.value.invalid) |bytes| {
        if (root.Record.decode(bytes, scratch)) |_| return error.AcceptedInvalidFixture else |_| {}
    }
}

test "independent success, late closure, lost binding and preparation histories" {
    const corpus = try fixture();
    defer corpus.deinit();
    const scratch = try t.allocator.alloc(u8, r.scratch_bytes);
    defer t.allocator.free(scratch);
    const output = try t.allocator.alloc(u8, r.record_bytes);
    defer t.allocator.free(output);
    for (corpus.value.scenarios) |scenario| {
        var model = try Model.init(corpus.value.original);
        for (scenario.steps, 0..) |vector, index| {
            const step = (try root.Record.decode(vector.encoded, scratch)).body.step;
            var raw: [64]u8 = undefined;
            const bytes = try std.fmt.hexToBytes(&raw, vector.raw);
            if (model.apply(step, bytes)) |next| {
                if (!vector.accepted) {
                    std.debug.print("unexpected acceptance: {s} step {d}\n", .{ scenario.name, index });
                    return error.UnexpectedAcceptance;
                }
                model = next;
            } else |err| {
                if (vector.accepted) {
                    std.debug.print("unexpected {s}: {s} step {d}\n", .{ @errorName(err), scenario.name, index });
                    return err;
                }
            }
            try t.expectEqual(vector.revision, model.revision);
            // Replacement at every boundary: only the saved value survives.
            const saved: root.Record = .{ .definition = p.Growth.current_definition, .body = .{ .progress = model } };
            const encoded = try saved.encode(output);
            model = (try root.Record.decode(encoded, scratch)).body.progress;
            @memset(scratch, 0xcc);
        }
        try t.expect(model.retired);
        try t.expectEqual(0, model.holds);
        try t.expectEqual(scenario.disposition, if (model.outcome) |outcome| outcome.disposition else null);
    }
}
