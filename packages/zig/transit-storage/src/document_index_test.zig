const std = @import("std");
const t = std.testing;
const s = @import("root.zig");
const d = @import("transit_document");
const Index = s.DocumentIndex;
const Store = Index.Store;
const Document = d.Document(Index);
const identity: Index.Identity = .{ .document = 17, .epoch = 1, .type_revision = 1 };
const index_budget = 4 * 1024 * 1024;

fn edit(replica: u64, value: u64, observed: d.Model.Observed) !d.Change {
    var result: d.Change = .{ .document = 17, .epoch = 1, .replica = replica, .first = replica, .len = 1 };
    result.operations[0] = .{ .assign = .{ .field = try d.Model.Name.init("x"), .observed = observed, .value = .{ .unsigned = value } } };
    return result;
}
fn field(doc: Document, store: *Store) !Document.Register {
    return doc.field(store, .root, try d.Model.Name.init("x"));
}
fn stage(doc: Document, store: *Store, change: d.Change) !Document {
    var pending = doc;
    pending.index = try store.begin(doc.index, index_budget);
    defer store.abort();
    var candidate = try pending.apply(store, change);
    candidate.state.index = try store.seal(candidate.state.index);
    return candidate.state;
}
fn keyFor(i: usize) !Index.Key {
    // Cross a chunk boundary; exercise keys with a common 64-byte prefix.
    var bytes: [80]u8 = @splat('k');
    std.mem.writeInt(u64, bytes[72..80], i, .big);
    return Index.Key.init(&bytes);
}
fn valueFor(i: usize) !Index.Value {
    var bytes: [8]u8 = undefined;
    std.mem.writeInt(u64, &bytes, i, .big);
    return Index.Value.init(&bytes);
}

test "Document tseg candidates reopen on disk with conflicts, deduplication and retained roots" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var doc: Document = .{ .document = 17 };
    var retained = doc;
    {
        var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
        defer objects.deinit();
        var store = try Store.init(t.allocator, objects.objectStore(), identity, .{ .resident_pages = 1 });
        defer store.deinit();
        doc = try stage(doc, &store, try edit(1, 11, .{}));
        retained = doc;
        doc = try stage(doc, &store, try edit(2, 22, .{}));
        try t.expectEqual(.conflict, (try field(doc, &store)).status());
        doc = try stage(doc, &store, try edit(3, 33, (try field(doc, &store)).observed()));
        try t.expectEqual(@as(u64, 33), (try field(doc, &store)).assignments[0].value.unsigned);
        try t.expectEqual(@as(u64, 11), (try field(retained, &store)).assignments[0].value.unsigned);
        try t.expect(store.tree.misses > store.tree.cache.len);
    }
    {
        var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
        defer objects.deinit();
        var store = try Store.init(t.allocator, objects.objectStore(), identity, .{ .resident_pages = 1 });
        defer store.deinit();
        try t.expectEqual(@as(u64, 33), (try field(doc, &store)).assignments[0].value.unsigned);
        try t.expectEqual(@as(u64, 11), (try field(retained, &store)).assignments[0].value.unsigned);
        const duplicate = try doc.apply(&store, try edit(1, 11, .{}));
        try t.expect(duplicate.duplicate);
        try t.expectEqual(@as(u64, 1), duplicate.accepted_revision);
        try t.expectEqualDeep(doc, duplicate.state);
        try t.expectError(error.DocumentIdentityConflict, doc.apply(&store, try edit(1, 999, .{})));
    }
}

test "Document tseg directory grows beyond its buffers and preserves ordered prefix reads" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var index: Index = .{};
    var retained: Index = .{};
    {
        var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
        defer objects.deinit();
        var store = try Store.init(t.allocator, objects.objectStore(), identity, .{ .pending_records = 8, .resident_pages = 1 });
        defer store.deinit();
        for (0..40) |batch| {
            var candidate = try store.begin(index, index_budget);
            for (0..8) |offset| {
                const i = batch * 8 + offset;
                candidate = try candidate.put(&store, try keyFor(i), try valueFor(i));
            }
            index = try store.seal(candidate);
        }
        retained = index;
        var candidate = try store.begin(index, index_budget);
        // Overlay keys bracket the current first key, including a repeated put.
        candidate = try candidate.put(&store, try keyFor(0), try valueFor(900));
        candidate = try candidate.put(&store, try keyFor(0), try valueFor(901));
        const first = (try candidate.next(&store, null)).?;
        try t.expectEqualDeep(try valueFor(901), first.value);
        index = try store.seal(candidate);
        try t.expectEqual(@as(u64, 320), index.root.?.entries);
    }
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var store = try Store.init(t.allocator, objects.objectStore(), identity, .{ .pending_records = 8, .resident_pages = 1 });
    defer store.deinit();
    var after: ?Index.Key = null;
    for (0..320) |i| {
        const entry = (try index.next(&store, after)).?;
        try t.expectEqualDeep(try keyFor(i), entry.key);
        try t.expectEqualDeep(try valueFor(if (i == 0) 901 else i), entry.value);
        after = entry.key;
    }
    try t.expect((try index.next(&store, after)) == null);
    try t.expectEqualDeep(try valueFor(0), (try retained.get(&store, try keyFor(0))).?);
}

test "Document tseg sequence retains deleted anchors and detached history" {
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var store = try Store.init(t.allocator, objects.objectStore(), identity, .{ .resident_pages = 1 });
    defer store.deinit();
    var doc: Document = .{ .document = 17 };
    var change: d.Change = .{ .document = 17, .epoch = 1, .replica = 1, .first = 1, .len = 3 };
    const text: d.Dot = .{ .replica = 1, .counter = 1 };
    const a: d.Dot = .{ .replica = 1, .counter = 2 };
    change.operations[0] = .{ .assign = .{ .field = try d.Model.Name.init("text"), .value = .text } };
    change.operations[1] = .{ .insert = .{ .object = text, .value = .{ .character = 'a' } } };
    change.operations[2] = .{ .insert = .{ .object = text, .after = a, .value = .{ .character = 'b' } } };
    doc = try stage(doc, &store, change);
    const retained = doc;
    change.previous = 3;
    change.first = 4;
    change.len = 2;
    change.operations[0] = .{ .delete_element = .{ .object = text, .element = a } };
    change.operations[1] = .{ .insert = .{ .object = text, .after = a, .value = .{ .character = 'c' } } };
    doc = try stage(doc, &store, change);
    for ([_]Document{ retained, doc }, [_][]const u8{ "ab", "cb" }) |snapshot, expected| {
        var cursor: Document.SequenceCursor = .{};
        var count: usize = 0;
        var ended = false;
        for (0..32) |_| {
            switch (try snapshot.sequenceStep(&store, text, &cursor)) {
                .end => {
                    ended = true;
                    break;
                },
                .more => {},
                .item => |item| {
                    try t.expect(count < expected.len);
                    try t.expectEqual(@as(u32, expected[count]), item.values.assignments[0].value.character);
                    count += 1;
                },
            }
        }
        try t.expect(ended);
        try t.expectEqual(expected.len, count);
    }
    change.previous = 5;
    change.first = 6;
    change.len = 1;
    change.operations[0] = .{ .remove = .{ .field = try d.Model.Name.init("text"), .observed = try d.Model.Observed.init(&.{text}) } };
    doc = try stage(doc, &store, change);
    try t.expectEqual(.missing, (try doc.field(&store, .root, try d.Model.Name.init("text"))).status());
    try t.expectEqual(.object, (try retained.field(&store, .root, try d.Model.Name.init("text"))).status());
}

test "Document tseg failed staging and stale candidate handles cannot change retained roots" {
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var store = try Store.init(t.allocator, objects.objectStore(), identity, .{ .pending_records = 1 });
    defer store.deinit();
    const key = try Index.Key.init("key");
    var initial = try store.begin(.{}, index_budget);
    initial = try initial.put(&store, key, try Index.Value.init("old"));
    const retained = try store.seal(initial);
    try t.expectError(error.StaleDocumentCandidate, initial.get(&store, key));
    var candidate = try store.begin(retained, 1);
    const prefix = candidate;
    candidate = try candidate.put(&store, key, try Index.Value.init("new"));
    try t.expectError(error.StaleDocumentCandidate, prefix.put(&store, key, try Index.Value.init("fork")));
    try t.expectEqualStrings("old", (try prefix.get(&store, key)).?.slice());
    try t.expectError(error.DocumentCandidateTooLarge, candidate.put(&store, key, try Index.Value.init("overflow")));
    try t.expectError(error.StorageCandidateTooLarge, store.seal(candidate));
    try t.expectError(error.StaleDocumentCandidate, candidate.get(&store, key));
    try t.expectEqualStrings("old", (try retained.get(&store, key)).?.slice());
    candidate = try store.begin(retained, index_budget);
    var other = try Store.init(t.allocator, objects.objectStore(), identity, .{});
    defer other.deinit();
    _ = try other.begin(retained, index_budget);
    try t.expectError(error.StaleDocumentCandidate, candidate.get(&other, key));
    store.abort();
    _ = try store.begin(retained, index_budget);
    try t.expectError(error.StaleDocumentCandidate, candidate.get(&store, key));
    store.abort();
    var foreign = retained;
    foreign.root.?.definition[0] ^= 1;
    try t.expectError(error.IncompatibleDefinition, foreign.get(&store, key));
    foreign = retained;
    foreign.root.?.identity.epoch += 1;
    try t.expectError(error.DocumentIdentityMismatch, foreign.get(&store, key));
}

test "Document tseg scratch and segment bounds differ from provider allocation failure" {
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    for ([_]Store.Options{ .{ .scratch_bytes = 1 }, .{ .segment_bytes = 128 }, .{} }, 0..) |options, i| {
        var store = try Store.init(t.allocator, objects.objectStore(), identity, options);
        defer store.deinit();
        var candidate = try store.begin(.{}, index_budget);
        candidate = try candidate.put(&store, try Index.Key.init("key"), try Index.Value.init("value"));
        var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
        if (i == 2) objects.allocator = failing.allocator();
        defer objects.allocator = t.allocator;
        try t.expectError(switch (i) {
            0 => error.DocumentScratchBudget,
            1 => error.DocumentSegmentBudget,
            else => error.OutOfMemory,
        }, store.seal(candidate));
        try t.expect(!store.active);
    }
}

test "Document tseg cached reads allocate nothing and cold reads reject corruption or missing segments" {
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var allocator = t.FailingAllocator.init(t.allocator, .{});
    var store = try Store.init(allocator.allocator(), objects.objectStore(), identity, .{});
    defer store.deinit();
    var candidate = try store.begin(.{}, index_budget);
    const key = try Index.Key.init("key");
    candidate = try candidate.put(&store, key, try Index.Value.init("value"));
    const index = try store.seal(candidate);
    try t.expectEqualStrings("value", (try index.get(&store, key)).?.slice());
    allocator.fail_index = allocator.alloc_index;
    const reads = objects.range_reads;
    for (0..100) |_| try t.expectEqualStrings("value", (try index.get(&store, key)).?.slice());
    try t.expect(!allocator.has_induced_failure);
    try t.expectEqual(reads, objects.range_reads);
    allocator.fail_index = std.math.maxInt(usize);
    for (objects.objects.items) |*object| {
        if (!std.mem.startsWith(u8, object.key, "document-segment/")) continue;
        object.bytes[0] ^= 1;
        store.cached_segment = null;
        try t.expectError(error.InvalidDocumentSegment, index.get(&store, key));
        object.bytes[0] ^= 1;
        const metadata = (try objects.objectStore().head(object.key)).?;
        _ = try objects.reclaimImmutableObject(object.key, metadata);
        try t.expectError(error.MissingDocumentSegment, index.get(&store, key));
        return;
    }
    return error.MissingSegmentFixture;
}

test "ordered raw part windows bind every byte before the private index can seal" {
    const Ordered = @import("DocumentOrderedTree.zig");
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "parts");
    defer objects.deinit();
    var store = try Store.init(t.allocator, objects.objectStore(), identity, .{ .resident_pages = 1 });
    defer store.deinit();

    var body: [822]u8 = undefined;
    for (&body, 0..) |*byte, i| byte.* = @truncate(i);
    const bytes: []const u8 = &body;
    const expected: Ordered.Part = .{ .bytes = bytes.len, .digest = d.LogicalChange.hash(bytes) };
    var frames: [2]d.OrderedChange.Frame = undefined;
    var budget: Ordered.Budget = .{ .remaining = 1000 };
    var builder = try Ordered.Builder.init(&store, index_budget, &frames, &budget);
    defer store.abort();
    try builder.beginPart(3, expected);
    try builder.appendPart(bytes[0..1]);
    try t.expectError(error.InvalidOrderedPart, builder.finishPart());
    try t.expectError(error.InvalidOrderedPart, builder.finish());
    try t.expectError(error.InvalidOrderedPart, builder.beginPart(4, expected));
    try t.expectError(error.InvalidOrderedPart, builder.appendPart(bytes));
    try builder.appendPart(bytes[1..478]);
    try builder.appendPart(bytes[478..]);
    try builder.finishPart();
    try builder.addPart(.{ .id = 3, .bytes = bytes, .digest = expected.digest });
    try t.expectEqual(1, builder.parts);
    try t.expectError(error.DocumentPartIdentityConflict, builder.beginPart(3, .{ .bytes = 1, .digest = expected.digest }));
    try builder.add(.{ .depth = 0, .kind = .binary, .span = .{ .part = 3, .start = 0, .end = bytes.len } }, 0);
    const sealed = try builder.finish();
    try t.expectEqualDeep(expected, try Ordered.part(sealed, &store, 3, &budget));
    var offset: usize = 0;
    while (offset < bytes.len) {
        const record = try Ordered.get(sealed, &store, 'R', 3, offset / Ordered.chunk_bytes, &budget);
        const length = @min(Ordered.chunk_bytes, bytes.len - offset);
        try t.expectEqualSlices(u8, bytes[offset..][0..length], record.slice());
        offset += length;
    }
    var invalid = try Ordered.Builder.init(&store, index_budget, &frames, &budget);
    try invalid.beginPart(3, expected);
    try invalid.appendPart(bytes[0 .. bytes.len - 1]);
    try invalid.appendPart("z");
    try t.expectError(error.InvalidOrderedPart, invalid.finishPart());
    try t.expectError(error.InvalidOrderedPart, invalid.finish());
    try t.expect(try invalid.index.get(&store, try Ordered.key('P', 3, 0)) == null);
}

test "profile windows produce the same ordered nodes spans and part bytes as the complete frame" {
    const profiles = @import("transit_document_profiles");
    const p = @import("transit_protocol");
    const Ordered = @import("DocumentOrderedTree.zig");
    const limits: p.DocumentProfile.Limits = .{ .input_bytes = 8192, .expanded_bytes = 8192, .expansion_ratio = 1, .parts = 1, .nodes = 256, .depth = 12, .token_bytes = 256, .attributes = 8, .diagnostics = 1, .work = 65536 };
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var disk = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "profile");
    defer disk.deinit();
    var store = try Store.init(t.allocator, disk.objectStore(), identity, .{ .resident_pages = 1, .pending_records = 8 });
    defer store.deinit();
    const scope: p.DataLifecycle.Scope = .{ .realm = 1, .resource = 2, .catalog = 3 };
    const source_target: p.DocumentOperation.Target = .{ .partition = .{ .definition = p.Growth.current_definition, .interpretation = .{ .object = .{ .scope = scope, .branch = 1, .object = 17 }, .revision = 1, .digest = @splat(9) }, .partition = 0 }, .document = @splat(7) };
    var mime: [807]u8 = undefined;
    const header = "X-A: first\r\nx-a: second\r\n\r\n";
    @memcpy(mime[0..header.len], header);
    for (mime[header.len..], 0..) |*byte, i| byte.* = @truncate(i);
    const cases = [_]struct { format: p.DocumentProfile.Format, bytes: []const u8 }{
        .{ .format = .json, .bytes = "{\"snow\":[true,null,{\"snow\":\"雪\"}],\"snow\":4}" },
        .{ .format = .xml, .bytes = "<?version x?><r a=\"b\">雪<!--c--><x/></r>" },
        .{ .format = .mime, .bytes = &mime },
        .{ .format = .mime, .bytes = "\r\n" },
    };
    for (cases) |case| {
        const descriptor = try profiles.Profile.descriptor(case.format, limits);
        const part: p.DocumentProfile.Part = .{ .definition = descriptor.definition, .profile = descriptor.digest, .id = 1, .bytes = case.bytes.len, .sha256 = d.LogicalChange.hash(case.bytes), .coverage = .complete, .source = null };
        var commitment = try p.DocumentProfile.Container.Commitment.init(descriptor.digest, 0);
        try commitment.addPart(part);
        const binding = try (p.DocumentProfile.Candidate.Binding{ .definition = descriptor.definition, .target = source_target, .operation = .{ .scope = scope, .principal = 8, .operation = 9 }, .base = null, .interpretation = descriptor, .source = try commitment.finish(), .digest = undefined }).sealed();
        var token: [256]u8 = undefined;
        var decoded: [256]u8 = undefined;
        var json: [12]profiles.Json.Frame = undefined;
        var xml: [12]profiles.Xml.Frame = undefined;
        var names: [12 * 256]u8 = undefined;
        var attributes: [8]profiles.Xml.Attribute = undefined;
        const parser: profiles.Reader.Workspace = switch (case.format) {
            .json => .{ .json = .{ .frames = &json, .token = &token } },
            .xml => .{ .xml = .{ .frames = &xml, .names = &names, .attributes = &attributes, .raw = &token, .decoded = &decoded } },
            .mime => .{ .mime = .{ .raw = &token, .unfolded = &decoded } },
            else => unreachable,
        };
        var frames: [14]d.OrderedChange.Frame = undefined;
        var name: [256]u8 = undefined;
        var containers: [12]u64 = undefined;
        var budget: Ordered.Budget = .{ .remaining = 50000 };
        var candidate = try s.DocumentProfileTree.init(&store, binding, part, .{ .parser = parser, .name = &name, .containers = &containers, .frames = &frames }, index_budget, &budget);
        defer candidate.deinit();
        var offset: usize = 0;
        while (offset < case.bytes.len) {
            const length = @min(13, case.bytes.len - offset);
            try candidate.write(offset, case.bytes[offset..][0..length]);
            offset += length;
        }
        const sealed = try candidate.finish();
        try t.expectEqualDeep(binding, sealed.binding);
        try t.expectEqualDeep(part, sealed.part);
        const actual: Index = .{ .root = sealed.index };

        var ends: [12]usize = undefined;
        var frame: [8192]u8 = undefined;
        const saved = try profiles.OrderedInput.encode(descriptor, part, .{ .document = source_target.document, .epoch = 1, .expected_revision = 0 }, case.bytes, .{ .name = &name, .ends = &ends, .reader = parser }, &frame);
        var decoder = try d.OrderedChange.Decoder.init(saved.bytes);
        var oracle = try Ordered.Builder.init(&store, index_budget, &frames, &budget);
        defer store.abort();
        while (try decoder.nextPart()) |raw| try oracle.addPart(raw);
        while (try decoder.next()) |node| try oracle.add(node, 0);
        const expected = try oracle.finish();
        try t.expectEqual(oracle.count, sealed.nodes);
        try t.expectEqual(oracle.parts, sealed.parts);
        var cursor: ?Index.Key = null;
        while (true) {
            const item = try expected.next(&store, cursor);
            const got = try actual.next(&store, cursor);
            try t.expectEqualDeep(item, got);
            cursor = if (item) |entry| entry.key else break;
        }
    }
}
