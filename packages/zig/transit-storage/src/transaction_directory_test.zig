const std = @import("std");
const t = std.testing;
const s = @import("root.zig");
const p = @import("transit_protocol");
const x = p.Transaction;
const D = s.TransactionDirectory;
const support = @import("transaction_test_support.zig");
const identity = support.identity;
const participant = support.participant;
const begin = support.begin;
const attempt = support.attempt;
const preparation = support.preparation;

fn logParticipant(ordinal: u32) D.Entry {
    const state = participant(7).participant.state;
    return .{ .participant = .{ .log = .{ .guard = .{
        .kind = .queue,
        .source = .{ .target = .{ .definition = p.Growth.current_definition, .interpretation = state.guard.source.interpretation, .partition = ordinal }, .accepted = .{ .partition = 100 + @as(u64, ordinal), .next_lsn = 5 }, .retained_from = 0, .next = 10 },
        .changed_lsn = 3,
    }, .actions = .{ .content = support.content, .count = 2 } } } };
}

test "transaction directory partitions share object identity without aliasing or duplicate preparations" {
    try directoryPartitions(false);
    try directoryPartitions(true);
}

fn directoryPartitions(comptime document: bool) !void {
    const member = if (document) support.documentParticipant else logParticipant;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var frozen: x.Directory = undefined;
    {
        var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
        defer objects.deinit();
        var directory = try D.init(t.allocator, objects.objectStore(), identity, .participants, 100, 1, 1024 * 1024);
        defer directory.deinit();
        for (0..73) |ordinal| try directory.put(member(@intCast(ordinal)));
        frozen = try directory.seal();
        try t.expectEqual(@as(u64, 73), directory.root.writes);
        try directory.put(member(0));
        var conflict = member(0);
        if (document) conflict.participant.document.access = .read else conflict.participant.log.actions.?.count = 3;
        try t.expectError(error.TransactionIdentityConflict, directory.put(conflict));
        conflict = logParticipant(73);
        conflict.participant.log.guard.kind = .stream;
        try t.expectError(error.TransactionIdentityConflict, directory.put(conflict));
        try t.expectError(error.TransactionIdentityConflict, directory.put(participant(7)));
        try t.expectEqualDeep(frozen, try directory.commitment());
    }
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var directory = try D.init(t.allocator, objects.objectStore(), identity, .participants, 100, 0, 1024 * 1024);
    defer directory.deinit();
    try directory.restore(frozen);
    var after: ?D.Cursor = null;
    var count: u32 = 0;
    while (true) {
        const page = try directory.page(after);
        for (page.entries) |slot| if (slot) |entry| {
            try t.expectEqualDeep(member(count), entry);
            try t.expectEqualDeep(entry, (try directory.get(entry.target())).?);
            count += 1;
        };
        after = page.next orelse break;
    }
    try t.expectEqual(@as(u32, 73), count);
}

test "transaction grouped append and settlement require one exact owner preparation" {
    try groupedPreparation(false);
    try groupedPreparation(true);
}

fn groupedPreparation(comptime document: bool) !void {
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var participants = try D.init(t.allocator, objects.objectStore(), identity, .participants, 100, 1, 1024 * 1024);
    defer participants.deinit();
    const owner = if (document) support.documentParticipant(0) else logParticipant(0);
    try participants.put(owner);
    const selection = try participants.seal();
    const frozen = attempt(selection);
    try t.expectEqual(@as(u64, 1), frozen.writes);
    var prepared = try D.init(t.allocator, objects.objectStore(), identity, .preparations, 100, 1, 1024 * 1024);
    defer prepared.deinit();
    try t.expectError(error.IncompleteTransactionPreparation, participants.requireComplete(&prepared, begin(selection), frozen));
    var evidence: D.Entry = .{ .prepared = .{ .attempt = frozen, .target = owner.target(), .predecessor = owner.participant.guard(), .position = .{ .partition = 100, .next_lsn = 6 }, .successor = support.content } };
    try prepared.put(evidence);
    try participants.requireComplete(&prepared, begin(selection), frozen);
    // This proves neutral membership only; the current decision owner refuses
    // unsupported partitions before accepting a coordination record.
    try t.expectError(error.UnsupportedTransactionParticipant, owner.participant.requireLocalTable(begin(selection)));
    evidence.prepared.target.partition = 1;
    try t.expectError(error.InvalidTransactionPreparation, evidence.prepared.validate());
}

test "transaction directories page beyond resident cache and retain frozen roots on disk" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var original: x.Directory = undefined;
    var full: x.Directory = undefined;
    {
        var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
        defer objects.deinit();
        var directory = try D.init(t.allocator, objects.objectStore(), identity, .participants, 1000, 1, 1024 * 1024);
        defer directory.deinit();
        for (1..74) |i| {
            try directory.put(participant(i));
            if (i == 8) original = try directory.seal();
        }
        full = try directory.seal();
        try t.expectEqualDeep(full, try directory.commitment());
        try t.expectEqual(@as(usize, 1), directory.index.cache.len);
        const staged = directory.index.staged_pages;
        try directory.put(participant(1));
        try t.expectEqual(staged, directory.index.staged_pages);
        var conflict = participant(1);
        conflict.participant.state.access = .read;
        try t.expectError(error.TransactionIdentityConflict, directory.put(conflict));
        try t.expectEqualDeep(full, try directory.commitment());
    }
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var directory = try D.init(t.allocator, objects.objectStore(), identity, .participants, 1000, 0, 1024 * 1024);
    defer directory.deinit();
    for ([_]x.Directory{ original, full }) |selected| {
        try directory.restore(selected);
        var after: ?D.Cursor = null;
        var count: u64 = 0;
        while (true) {
            const page = try directory.page(after);
            for (page.entries) |entry| if (entry) |value| {
                count += 1;
                try t.expectEqualDeep(participant(count), value);
            };
            after = page.next orelse break;
        }
        try t.expectEqual(selected.count, count);
        try t.expectEqual(selected.count, directory.root.writes);
    }
    var forged = full;
    forged.count -= 1;
    try t.expectError(error.InvalidTransactionDirectory, directory.restore(forged));
    var name: [96]u8 = undefined;
    try objects.objectStore().delete(try D.objectKey(full.content, &name));
    try t.expectError(error.MissingTransactionDirectory, directory.restore(full));
    try directory.restore(original);
}

test "transaction directory refusal leaves accepted selection and private root unchanged" {
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var directory = try D.init(t.allocator, objects.objectStore(), identity, .participants, 1, 1, 1024 * 1024);
    defer directory.deinit();
    try directory.put(participant(1));
    const original = try directory.seal();
    try t.expectError(error.TransactionParticipantLimit, directory.put(participant(2)));
    directory.entry_limit = 2;
    directory.index_work_bytes = 1;
    try t.expectError(error.StorageCandidateTooLarge, directory.put(participant(2)));
    try t.expectEqualDeep(original, try directory.commitment());
    try t.expect((try directory.getTable(2)) == null);
    try directory.put(participant(1));
}

test "transaction preparation requires exact complete membership and original attempt" {
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var participants = try D.init(t.allocator, objects.objectStore(), identity, .participants, 1000, 1, 1024 * 1024);
    defer participants.deinit();
    try participants.put(participant(1));
    try participants.put(participant(2));
    var reader = participant(3);
    reader.participant.state.access = .read;
    try participants.put(reader);
    const selected = try participants.seal();
    var frozen = attempt(selected);
    frozen.writes = 2;
    var prepared = try D.init(t.allocator, objects.objectStore(), identity, .preparations, 1000, 1, 1024 * 1024);
    defer prepared.deinit();
    try prepared.put(preparation(1, frozen));
    try t.expectError(error.IncompleteTransactionPreparation, participants.requireComplete(&prepared, begin(selected), frozen));
    try prepared.put(preparation(2, frozen));
    try participants.requireComplete(&prepared, begin(selected), frozen);
    var wrong = frozen;
    wrong.workspace.sha256[0] ^= 1;
    try t.expectError(error.TransactionIdentityConflict, participants.requireComplete(&prepared, begin(selected), wrong));
    // Extra preparations, including a read-only participant, cannot commit.
    try prepared.put(preparation(3, frozen));
    try t.expectError(error.IncompleteTransactionPreparation, participants.requireComplete(&prepared, begin(selected), frozen));
}

test "transaction directory retries an entry after partial batch publication on disk" {
    const Objects = s.TransitObjectStore;
    const Partial = struct {
        fn put(ctx: *anyopaque, batch: []const Objects.ImmutablePut, output: []Objects.ObjectMeta) !void {
            const backend: *s.LocalSegmentStore.LocalSegmentStore = @ptrCast(@alignCast(ctx));
            try t.expectEqual(2, batch.len);
            try t.expect(std.mem.startsWith(u8, batch[0].key, "transaction-directory/"));
            try t.expect(std.mem.startsWith(u8, batch[1].key, "data-index/"));
            try backend.putImmutableBatch(batch[0..1], output[0..1]);
            return error.InputOutput;
        }
    };
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var before: x.Directory = undefined;
    {
        var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
        defer objects.deinit();
        var store = objects.objectStore();
        var calls = store.vtable.*;
        store.vtable = &calls;
        var directory = try D.init(t.allocator, store, identity, .participants, 2, 1, 1024 * 1024);
        defer directory.deinit();
        try directory.put(participant(1));
        before = try directory.seal();
        calls.putImmutableBatch = Partial.put;
        try t.expectError(error.InputOutput, directory.put(participant(2)));
        try t.expectEqualDeep(before, try directory.commitment());
        try t.expect(try directory.getTable(2) == null);
    }
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var recovered = try D.init(t.allocator, objects.objectStore(), identity, .participants, 2, 0, 1024 * 1024);
    defer recovered.deinit();
    try recovered.restore(before);
    try t.expectEqualDeep(participant(1), (try recovered.getTable(1)).?);
    try t.expect(try recovered.getTable(2) == null);
    try recovered.put(participant(2));
    const after = try recovered.seal();
    try recovered.put(participant(2));
    try t.expectEqualDeep(after, try recovered.commitment());
    try t.expectEqualDeep(participant(2), (try recovered.getTable(2)).?);
}
