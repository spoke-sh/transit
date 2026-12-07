const std = @import("std");
const t = std.testing;
const root = @import("root.zig");
const r = root.records;
const p = r.p;
const Model = root.Model;
const Fixture = struct {
    original: r.Original,
    original_hash: [32]u8,
    storage_keys: []const struct { kind: []const u8, direction: r.Direction, ordinal: u64, key: [32]u8 },
    hold_key: [32]u8,
    storage_token: [16]u8,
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

test "publication prepares without coverage and finalizes only its original receipt" {
    const corpus = try fixture();
    defer corpus.deinit();
    const scratch = try t.allocator.alloc(u8, r.scratch_bytes);
    defer t.allocator.free(scratch);
    const preparation = (try root.Record.decode(corpus.value.records[8].encoded, scratch)).body.preparation;
    const chunk = (try root.Record.decode(corpus.value.records[1].encoded, scratch)).body.chunk;
    var head = try root.Publication.Head.init(corpus.value.original);
    try t.expectError(error.ExchangePreparationMissing, head.finalize(chunk, ""));
    head = try head.prepare(preparation, "");
    try t.expectEqual(@as(u64, 0), head.request.chunks);
    try t.expectError(error.ExchangePreparationPending, head.seal(.request, "frozen-request"));
    try t.expectError(error.ExchangePreparationPending, head.prepare(preparation, ""));
    var changed = chunk;
    changed.record.operation.operation += 1;
    try t.expectError(error.ExchangeConflict, head.finalize(changed, ""));
    head = try head.finalize(chunk, "");
    head = try head.seal(.request, "frozen-request");
    try t.expectEqualDeep(head, try head.seal(.request, "frozen-request"));
    try t.expectError(error.ExchangeConflict, head.seal(.request, "changed"));
    const expected = (try root.Record.decode(corpus.value.records[12].encoded, scratch)).body.head;
    try t.expectEqualDeep(expected, head);
    try t.expectError(error.InvalidExchangePreparation, head.prepare(preparation, ""));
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
        if (std.mem.eql(u8, scenario.name, "late-seal")) try t.expect(model.response_seal != null);
    }
}

test "accepted pending, admission and attempt bindings cannot be replaced" {
    const corpus = try fixture();
    defer corpus.deinit();
    const scratch = try t.allocator.alloc(u8, r.scratch_bytes);
    defer t.allocator.free(scratch);
    var model = try Model.init(corpus.value.original);
    for (corpus.value.scenarios[0].steps) |vector| {
        const step = (try root.Record.decode(vector.encoded, scratch)).body.step;
        var raw: [64]u8 = undefined;
        const bytes = try std.fmt.hexToBytes(&raw, vector.raw);
        if (!vector.accepted) continue;
        model = try model.apply(step, bytes);
        var changed = step;
        changed.expected_revision = model.revision;
        switch (changed.event) {
            .pending => |*pending| pending.saved.sha256[0] ^= 1,
            .admitted => |*admitted| admitted.effect += 1,
            .attempt => |*attempt| attempt.executor += 1,
            .outcome => |*outcome| outcome.receipt.sha256[0] ^= 1,
            else => continue,
        }
        if (model.apply(changed, "")) |_| return error.AcceptedChangedOriginal else |_| {}
    }
}

fn recordAt(corpus: Fixture, index: usize, scratch: []u8) !root.Record {
    return root.Record.decode(corpus.records[index].encoded, scratch);
}

test "coverage refuses gaps, reordering, substituted cuts and corrupted bytes" {
    const corpus = try fixture();
    defer corpus.deinit();
    const scratch = try t.allocator.alloc(u8, r.scratch_bytes);
    defer t.allocator.free(scratch);
    const original = corpus.value.original;
    const first = (try recordAt(corpus.value, 2, scratch)).body.chunk;
    const second = (try recordAt(corpus.value, 3, scratch)).body.chunk;
    const initial = try r.Coverage.initial(original, .response);
    const prefix = try initial.append(original, .response, first, "abc\x00");
    try t.expectError(error.InvalidExchangeCoverage, initial.append(original, .response, second, "\xffxyz"));
    try t.expectError(error.InvalidExchangeCoverage, prefix.append(original, .response, first, "abc\x00"));
    try t.expectError(error.ExchangeConflict, initial.append(original, .response, first, "abcd"));
    try t.expectError(error.InvalidExchangeChunk, initial.append(original, .response, first, "abc"));
    var changed = second;
    changed.cut.accepted.partition += 1;
    try t.expectError(error.InvalidExchangeCoverage, prefix.append(original, .response, changed, "\xffxyz"));
    changed = second;
    changed.log_offset = first.log_offset;
    try t.expectError(error.InvalidExchangeCoverage, prefix.append(original, .response, changed, "\xffxyz"));
    changed = second;
    changed.cut.accepted.next_lsn = 1;
    try t.expectError(error.InvalidExchangeCoverage, prefix.append(original, .response, changed, "\xffxyz"));
    changed = first;
    changed.record.target.interpretation.revision += 1;
    changed.cut.target = changed.record.target;
    try t.expectError(error.LogPartitionConflict, initial.append(original, .response, changed, "abc\x00"));
    changed = first;
    changed.capture.operation += 1;
    try t.expectError(error.ExchangeConflict, initial.append(original, .response, changed, "abc\x00"));
    changed = first;
    changed.cut.retained_from = changed.log_offset + 1;
    try t.expectError(error.InvalidExchangeChunk, initial.append(original, .response, changed, "abc\x00"));
    var seal = (try recordAt(corpus.value, 5, scratch)).body.seal;
    try t.expectError(error.ExchangeConflict, seal.require(original, .response, prefix));
    seal.coverage = initial;
    try t.expectError(error.InvalidExchangeCoverage, seal.validate());
}

test "pending bindings and hold originals reject identity changes" {
    const corpus = try fixture();
    defer corpus.deinit();
    const scratch = try t.allocator.alloc(u8, r.scratch_bytes);
    defer t.allocator.free(scratch);
    const original = corpus.value.original;
    const pending = (try recordAt(corpus.value, 6, scratch)).body.pending;
    var changed = pending;
    changed.source.offset += 1;
    const new_commitment = try changed.source.commitment();
    try t.expectEqualDeep(pending.commitment.key, new_commitment.key);
    try t.expectError(error.ExchangeConflict, changed.validate());
    changed.commitment = new_commitment;
    try t.expect(!std.meta.eql(try pending.hash(), try changed.hash()));
    changed = pending;
    changed.source.execution.pid += 1;
    changed.commitment = try changed.source.commitment();
    try t.expectError(error.ExchangeConflict, changed.require(original, pending.request));
    var hold = (try recordAt(corpus.value, 7, scratch)).body.hold;
    const held = hold;
    hold.phase = .releasing;
    hold.release = held.acquire;
    hold.release.?.operation += 1;
    try r.Hold.transition(held, hold);
    var replaced = hold;
    replaced.holder += 1;
    try t.expectError(error.ExchangeConflict, r.Hold.transition(held, replaced));
    replaced = hold;
    replaced.cut.next += 1;
    try t.expectError(error.ExchangeConflict, r.Hold.transition(held, replaced));
    replaced = hold;
    replaced.phase = .released;
    try t.expectError(error.InvalidExchangeHold, r.Hold.transition(hold, replaced));
    replaced.released = .{ .bytes = 1, .sha256 = r.digest("receipt") };
    replaced.release.?.operation += 1;
    try t.expectError(error.InvalidExchangeHold, r.Hold.transition(hold, replaced));
    replaced = hold;
    replaced.acquired = null;
    try t.expectError(error.InvalidExchangeHold, r.Hold.transition(held, replaced));
    replaced.acquired = held.acquired;
    replaced.acquired.?.sha256[0] ^= 1;
    try t.expectError(error.ExchangeConflict, r.Hold.transition(held, replaced));
    replaced = hold;
    replaced.phase = .released;
    replaced.released = .{ .bytes = 1, .sha256 = r.digest("receipt") };
    try r.Hold.transition(hold, replaced);
    const released: root.Record = .{ .definition = p.Growth.current_definition, .body = .{ .hold = replaced } };
    var output: [r.record_bytes]u8 = undefined;
    const restored = (try root.Record.decode(try released.encode(&output), scratch)).body.hold;
    try t.expectEqualDeep(held.acquired, restored.acquired);
    try t.expectEqualDeep(replaced.released, restored.released);
}

test "fixed decode/output buffers, boundary sizes and owned values" {
    const corpus = try fixture();
    defer corpus.deinit();
    const scratch = try t.allocator.alloc(u8, r.scratch_bytes);
    defer t.allocator.free(scratch);
    const output = try t.allocator.alloc(u8, r.output_bytes);
    defer t.allocator.free(output);
    const raw = try t.allocator.alloc(u8, r.chunk_bytes + 1);
    defer t.allocator.free(raw);
    @memset(raw, 0xab);
    var member = (try recordAt(corpus.value, 2, scratch)).body.chunk;
    member.length = r.chunk_bytes;
    member.digest = r.digest(raw[0..r.chunk_bytes]);
    try member.verify(raw[0..r.chunk_bytes]);
    member.length += 1;
    try t.expectError(error.InvalidExchangeChunk, member.verify(raw));
    const value: root.Record = .{ .definition = p.Growth.current_definition, .body = .{ .original = corpus.value.original } };
    const encoded = try value.encode(output);
    const decoded = try root.Record.decode(encoded, scratch);
    @memset(output, 0xee);
    @memset(scratch, 0xdd);
    try t.expectEqualDeep(value, decoded);
    try t.expectError(error.WriteFailed, value.encode(output[0..1]));
    try t.expectError(error.OutOfMemory, root.Record.decode(corpus.value.records[0].encoded, scratch[0..0]));
    // Refusal precedes parsing/allocation even with no scratch available.
    try t.expectError(error.InvalidExchangeRecord, root.Record.decode(output[0 .. r.record_bytes + 1], scratch[0..0]));
    if (root.Record.decode(output[0..r.record_bytes], scratch)) |_| return error.AcceptedGarbage else |_| {}
}

test "bounded incremental capture exceeds resident buffers and rejects total budget" {
    const corpus = try fixture();
    defer corpus.deinit();
    const scratch = try t.allocator.alloc(u8, r.scratch_bytes);
    defer t.allocator.free(scratch);
    const output = try t.allocator.alloc(u8, r.record_bytes);
    defer t.allocator.free(output);
    var original = corpus.value.original;
    original.limits.bytes = 16 * 1024 * 1024;
    const raw: [4096]u8 = @splat(0xad);
    var member = (try recordAt(corpus.value, 1, scratch)).body.chunk;
    member.length = raw.len;
    member.digest = r.digest(&raw);
    var model = try Model.init(original);
    for (0..4096) |index| {
        member.ordinal = index;
        member.offset = index * raw.len;
        member.log_offset = index;
        member.record.operation.operation = 100 + index;
        member.cut.next = index + 1;
        member.cut.accepted.next_lsn = index + 2;
        model = try model.apply(.{ .expected_revision = model.revision, .event = .{ .chunk = member } }, &raw);
        if (index % 127 == 0) {
            const value: root.Record = .{ .definition = p.Growth.current_definition, .body = .{ .progress = model } };
            model = (try root.Record.decode(try value.encode(output), scratch)).body.progress;
            @memset(scratch, 0xaa);
        }
    }
    try t.expectEqual(16 * 1024 * 1024, model.request.bytes);
    try t.expectEqual(4096, model.request.chunks);
    member.ordinal += 1;
    member.offset += raw.len;
    member.log_offset += 1;
    member.cut.next += 1;
    member.cut.accepted.next_lsn += 1;
    try t.expectError(error.ExchangeBudget, model.apply(.{ .expected_revision = model.revision, .event = .{ .chunk = member } }, &raw));
    try t.expect(@sizeOf(Model) < r.record_bytes);
}

test "checked counters and stale revisions never change accepted progress" {
    const corpus = try fixture();
    defer corpus.deinit();
    const scratch = try t.allocator.alloc(u8, r.scratch_bytes);
    defer t.allocator.free(scratch);
    var original = corpus.value.original;
    original.limits.bytes = std.math.maxInt(u64);
    original.limits.chunks = std.math.maxInt(u64);
    var member = (try recordAt(corpus.value, 2, scratch)).body.chunk;
    member.offset = std.math.maxInt(u64);
    try t.expectError(error.ExchangeOverflow, member.validate());
    member = (try recordAt(corpus.value, 1, scratch)).body.chunk;
    member.ordinal = std.math.maxInt(u64);
    const coverage: r.Coverage = .{ .chunks = std.math.maxInt(u64), .bytes = 0, .chain = r.digest("prefix"), .last = .{ .offset = 0, .accepted = .{ .partition = 99, .next_lsn = 1 } } };
    member.log_offset = 1;
    member.cut.next = 2;
    try t.expectError(error.ExchangeOverflow, coverage.append(original, .request, member, ""));
    var model = try Model.init(original);
    model.revision = std.math.maxInt(u64);
    model.last_step = r.digest("last step");
    const failure: r.p.DataLifecycle.Content = .{ .bytes = 1, .sha256 = r.digest("failure") };
    try t.expectError(error.ExchangeOverflow, model.apply(.{ .expected_revision = model.revision, .event = .{ .close_capture = failure } }, ""));
    try t.expectEqual(null, model.capture_failure);
    try t.expectError(error.ExchangeStaleRevision, model.apply(.{ .expected_revision = 0, .event = .{ .close_capture = failure } }, ""));
}

test "followup lineage binds root, parent, child and descendant hold identities" {
    const corpus = try fixture();
    defer corpus.deinit();
    const scratch = try t.allocator.alloc(u8, r.scratch_bytes);
    defer t.allocator.free(scratch);
    const root_original = corpus.value.original;
    const lineage = (try recordAt(corpus.value, 13, scratch)).body.lineage;
    var child_original = root_original;
    child_original.capture = lineage.child;
    child_original.parent = root_original.capture;
    try lineage.requireChild(root_original, root_original, child_original);
    var without_context = lineage;
    without_context.context = null;
    try without_context.requireChild(root_original, root_original, child_original);
    var mismatch = child_original;
    mismatch.parent = null;
    try t.expectError(error.ExchangeConflict, lineage.requireChild(root_original, root_original, mismatch));
    mismatch = child_original;
    mismatch.deadline_ms += 1;
    try t.expectError(error.ExchangeConflict, lineage.requireChild(root_original, root_original, mismatch));
    var over_budget = lineage;
    over_budget.ordinal = root_original.limits.followups + 1;
    try t.expectError(error.ExchangeBudget, over_budget.requireChild(root_original, root_original, child_original));
    var invalid = lineage;
    invalid.hold = lineage.child;
    try t.expectError(error.InvalidExchangeLineage, invalid.validate());
}
