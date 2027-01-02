const std = @import("std");
const t = std.testing;
const c = @import("catalog.zig");
const p = @import("pages.zig");
const Store = @import("pages_test.zig").Store;
const Principal = struct { id: u64, sequence: u64, public_key: [32]u8 };

test "catalogs retain wide identities and immutable namespace-scoped pages" {
    var store: Store = .{};
    defer store.deinit();
    var catalog = try c.Catalog(Store).open(&store, .{});
    for (0..96) |i| {
        const id = 256 + i * 257;
        try catalog.put(try c.key(.principal, id, 0, ""), Principal{ .id = id, .sequence = i, .public_key = @splat(@intCast(i)) });
        try catalog.put(try c.key(.mailbox, 42, i, ""), @as(u64, i));
    }
    try t.expectEqual(@as(u64, 192), catalog.snapshot.records);
    var old = try c.Catalog(Store).open(&store, catalog.snapshot);
    try catalog.put(try c.key(.principal, 256, 0, ""), Principal{ .id = 256, .sequence = 100, .public_key = @splat(0) });
    try t.expectEqual(@as(u64, 192), catalog.snapshot.records);
    try t.expectEqual(@as(u64, 0), (try old.get(Principal, try c.key(.principal, 256, 0, ""))).?.sequence);
    try t.expectEqual(@as(u64, 100), (try catalog.get(Principal, try c.key(.principal, 256, 0, ""))).?.sequence);
    var cursor: ?@import("pages.zig").Key = null;
    var count: u64 = 0;
    while (true) {
        const batch = try catalog.scan(u64, .{ .namespace = .mailbox, .major = 42 }, cursor);
        for (batch.records) |slot| if (slot) |record| {
            try t.expectEqual(count, record.value);
            count += 1;
        };
        cursor = batch.next;
        if (cursor == null) break;
    }
    try t.expectEqual(@as(u64, 96), count);
    try t.expectError(error.InvalidCatalogCursor, catalog.scan(u64, .{ .namespace = .mailbox, .major = 43 }, try c.key(.mailbox, 42, 0, "")));
    try t.expectEqual(@as(?u64, null), try catalog.get(u64, try c.key(.mailbox, 43, 0, "")));
    try catalog.remove(try c.key(.mailbox, 42, 0, ""));
    try t.expectEqual(@as(u64, 191), catalog.snapshot.records);
    try t.expectEqual(@as(?u64, 0), try old.get(u64, try c.key(.mailbox, 42, 0, "")));
}

test "catalog rejects unknown versions, malformed keys, oversized records and partial staging" {
    var store: Store = .{};
    defer store.deinit();
    try t.expectError(error.UnsupportedCatalogVersion, c.Catalog(Store).open(&store, .{ .version = 2 }));
    try t.expectError(error.InvalidCatalogSnapshot, c.Catalog(Store).open(&store, .{ .records = 1 }));
    var catalog = try c.Catalog(Store).open(&store, .{});
    try t.expectError(error.InvalidCatalogKey, catalog.put(.{}, @as(u64, 0)));
    const address = try c.key(.entry, 1, 0, "one");
    try t.expectError(error.CatalogRecordTooLarge, catalog.put(address, @as([4096]u8, @splat(0))));
    const before = catalog.snapshot;
    store.lose_at = 0;
    try t.expectError(error.StagingAcknowledgementLost, catalog.put(address, @as(u64, 1)));
    try t.expect(std.meta.eql(before, catalog.snapshot));
    store.lose_at = null;
    try catalog.put(address, @as(u64, 1));
    try t.expectEqual(@as(u64, 1), catalog.snapshot.records);
}

test "catalog nested range includes its exact lower key and fences other routes" {
    var store: Store = .{};
    defer store.deinit();
    var catalog = try c.Catalog(Store).open(&store, .{});
    for (0..16) |i| try catalog.put(try c.key(.mailbox, 42, i, ""), @as(u64, i));
    const address = try c.key(.mailbox, 42, 8, "");
    try catalog.put(try c.key(.mailbox, 42, 8, "next"), @as(u64, 100));
    const range: c.Range = .{ .namespace = .mailbox, .major = 42, .minor = 8 };
    const batch = try catalog.scan(u64, range, null);
    try t.expectEqual(@as(u64, 8), batch.records[0].?.value);
    try t.expectEqual(@as(u64, 100), batch.records[1].?.value);
    try t.expect(batch.records[2] == null and batch.next == null);
    const continued = try catalog.scan(u64, range, address);
    try t.expectEqual(@as(u64, 100), continued.records[0].?.value);
    try t.expect(continued.records[1] == null and continued.next == null);
    try t.expectError(error.InvalidCatalogCursor, catalog.scan(u64, range, try c.key(.mailbox, 42, 9, "")));
}

test "bounded control records survive data reads and invalidate on root changes" {
    var store: Store = .{};
    defer store.deinit();
    var catalog = try c.Catalog(Store).open(&store, .{});
    const grant = try c.key(.authorization_grant, 4, 3, "");
    try catalog.put(grant, @as(u64, 7));
    for (0..32) |i| try catalog.put(try c.key(.entry, 4, i, "data"), @as(u64, i));
    var cache: c.RecordCache = .{};
    catalog.record_cache = &cache;
    try t.expectEqual(@as(?u64, 7), try catalog.get(u64, grant));
    for (0..32) |i| _ = try catalog.get(u64, try c.key(.entry, 4, i, "data"));
    const before = store.reads;
    try t.expectEqual(@as(?u64, 7), try catalog.get(u64, grant));
    try t.expectEqual(before, store.reads);
    try t.expect(cache.hits > 0);
    const old = catalog.snapshot;
    try catalog.put(grant, @as(u64, 0));
    try t.expectEqual(@as(?u64, 0), try catalog.get(u64, grant));
    var retained = try c.Catalog(Store).open(&store, old);
    retained.record_cache = &cache;
    try t.expectEqual(@as(?u64, 7), try retained.get(u64, grant));
    try t.expectEqual(@as(?u64, 0), try catalog.get(u64, grant));
    try catalog.remove(grant);
    try t.expectEqual(@as(?u64, null), try catalog.get(u64, grant));
}

test "binding IDs and principal sequences follow their exact immutable root" {
    const Sequence = @import("growing.zig").Sequence;
    var store: Store = .{};
    defer store.deinit();
    var catalog = try c.Catalog(Store).open(&store, .{});
    var cache: c.RecordCache = .{};
    catalog.record_cache = &cache;
    const binding = try c.key(.authorization_binding, 7, 0, "table");
    const principal = try c.key(.principal, 3, 0, "");
    try catalog.put(binding, @as(u64, 12));
    try catalog.put(principal, Sequence{ .sequence = 9 });
    for (0..2) |_| {
        try t.expectEqual(@as(?u64, 12), try catalog.get(u64, binding));
        try t.expectEqual(9, (try catalog.get(Sequence, principal)).?.sequence);
    }
    try t.expectEqual(2, cache.decoded_hits);
    try catalog.remove(binding);
    try catalog.put(principal, Sequence{ .sequence = 10 });
    try t.expectEqual(null, try catalog.get(u64, binding));
    try t.expectEqual(10, (try catalog.get(Sequence, principal)).?.sequence);
}

test "decoded control records preserve type ownership roots and private candidates" {
    const protocol = @import("root.zig").protocol;
    const Role = protocol.Authorization.Role;
    const Domain = protocol.Authorization.Domain;
    var store: Store = .{};
    defer store.deinit();
    var catalog = try c.Catalog(Store).open(&store, .{});
    var cache: c.RecordCache = .{};
    catalog.record_cache = &cache;
    const key = try c.key(.authorization_role, 7, 0, "");
    var role: Role = .{ .id = 7, .name = try protocol.Value.init("reader"), .owner = 0, .revision = 1, .login = true };
    try catalog.put(key, role);
    var first = (try catalog.get(Role, key)).?;
    first.name.data[0] = 'x';
    try t.expectEqualDeep(role, (try catalog.get(Role, key)).?);
    try t.expectEqual(1, cache.decoded_hits);
    // A different requested type must parse independently and reject this record.
    if (catalog.get(Domain, key)) |_| return error.WrongRecordTypeAccepted else |_| {}
    try t.expectEqualDeep(role, (try catalog.get(Role, key)).?);
    const old = catalog.snapshot;
    role.enabled = false;
    role.revision = 2;
    try catalog.put(key, role);
    try t.expectEqualDeep(role, (try catalog.get(Role, key)).?);
    var retained = try c.Catalog(Store).open(&store, old);
    retained.record_cache = &cache;
    try t.expect((try retained.get(Role, key)).?.enabled);
    var pending: c.Candidate = .{};
    catalog.pending = &pending;
    var draft = role;
    draft.revision = 3;
    draft.enabled = true;
    try catalog.put(key, draft);
    try t.expectEqualDeep(draft, (try catalog.get(Role, key)).?);
    catalog.pending = null;
    try t.expectEqualDeep(role, (try catalog.get(Role, key)).?);
    const domain_key = try c.key(.authorization_domain, 9, 0, "");
    const domain: Domain = .{ .id = 9, .registrar = 0, .actions = 1, .lifetime_resource = 42, .revision = 4 };
    try catalog.put(domain_key, domain);
    try t.expectEqualDeep(domain, (try catalog.get(Domain, domain_key)).?);
    const before = cache.decoded_hits;
    try t.expectEqualDeep(domain, (try catalog.get(Domain, domain_key)).?);
    try t.expectEqual(before + 1, cache.decoded_hits);
}

test "policy scan pages bind exact roots ranges and continuations with bounded residency" {
    try controlScanPages(.authorization_member);
}

test "dependency scan pages invalidate empty and retained ranges on exact root changes" {
    try controlScanPages(.required_association);
}

fn controlScanPages(namespace: c.Namespace) !void {
    var store: Store = .{};
    defer store.deinit();
    var catalog = try c.Catalog(Store).open(&store, .{});
    for (0..19) |i| try catalog.put(try c.key(namespace, 7, i, ""), @as(u64, i));
    try catalog.put(try c.key(namespace, 8, 0, ""), @as(u64, 80));
    try catalog.put(try c.key(.authorization_resource_grant, 7, 0, ""), @as(u64, 70));
    var cache: c.ControlScanCache = .{};
    catalog.control_scan_cache = &cache;
    const range: c.Range = .{ .namespace = namespace, .major = 7 };
    var after: ?p.Key = null;
    var count: u64 = 0;
    while (true) {
        const page = try catalog.scan(u64, range, after);
        const before = store.reads;
        try t.expectEqualDeep(page, try catalog.scan(u64, range, after));
        try t.expectEqual(before, store.reads);
        for (page.records) |slot| if (slot) |record| {
            try t.expectEqual(count, record.value);
            count += 1;
        };
        after = page.next;
        if (after == null) break;
    }
    try t.expectEqual(@as(u64, 19), count);
    try t.expectEqual(@as(u64, 80), (try catalog.scan(u64, .{ .namespace = namespace, .major = 8 }, null)).records[0].?.value);
    try t.expectEqual(@as(u64, 70), (try catalog.scan(u64, .{ .namespace = .authorization_resource_grant, .major = 7 }, null)).records[0].?.value);
    try t.expectEqual(@as(u64, 3), (try catalog.scan(u64, .{ .namespace = namespace, .major = 7, .minor = 3 }, null)).records[0].?.value);
    try t.expectError(error.InvalidCatalogCursor, catalog.scan(u64, range, try c.key(namespace, 8, 0, "")));

    const old = catalog.snapshot;
    const empty: c.Range = .{ .namespace = namespace, .major = 9 };
    try t.expectEqual(null, (try catalog.scan(u64, empty, null)).records[0]);
    const before = store.reads;
    try t.expectEqual(null, (try catalog.scan(u64, empty, null)).records[0]);
    try t.expectEqual(before, store.reads);
    try catalog.put(try c.key(namespace, 9, 0, ""), @as(u64, 90));
    try t.expectEqual(@as(u64, 90), (try catalog.scan(u64, empty, null)).records[0].?.value);
    var retained = try c.Catalog(Store).open(&store, old);
    retained.control_scan_cache = &cache;
    try t.expectEqual(null, (try retained.scan(u64, empty, null)).records[0]);
    try t.expectEqual(@as(u64, 90), (try catalog.scan(u64, empty, null)).records[0].?.value);
    try catalog.remove(try c.key(namespace, 9, 0, ""));
    try t.expectEqual(null, (try catalog.scan(u64, empty, null)).records[0]);
    for (20..100) |i| _ = try catalog.scan(u64, .{ .namespace = namespace, .major = i }, null);
    try t.expect(@sizeOf(c.ControlScanCache) < 140 * 1024);
    try t.expectEqual(null, (try catalog.scan(u64, empty, null)).records[0]);
}

test "policy scan cache excludes data and preserves failed reads and candidate fences" {
    var store: Store = .{};
    defer store.deinit();
    var catalog = try c.Catalog(Store).open(&store, .{});
    try catalog.put(try c.key(.authorization_member, 7, 0, ""), @as(u64, 7));
    for (0..32) |i| try catalog.put(try c.key(.entry, 1, i, ""), @as(u64, i));
    var cache: c.ControlScanCache = .{};
    catalog.control_scan_cache = &cache;
    const range: c.Range = .{ .namespace = .authorization_member, .major = 7 };
    store.missing = true;
    try t.expectError(error.PageUnavailable, catalog.scan(u64, range, null));
    store.missing = false;
    store.corrupt = true;
    try t.expectError(error.CorruptPage, catalog.scan(u64, range, null));
    store.corrupt = false;
    const page = try catalog.scan(u64, range, null);
    for (0..32) |i| _ = try catalog.scan(u64, .{ .namespace = .entry, .major = 1, .minor = i }, null);
    const before = store.reads;
    try t.expectEqualDeep(page, try catalog.scan(u64, range, null));
    try t.expectEqual(before, store.reads);
    _ = try catalog.scan(u64, .{ .namespace = .entry, .major = 1 }, null);
    const data_reads = store.reads;
    _ = try catalog.scan(u64, .{ .namespace = .entry, .major = 1 }, null);
    try t.expect(store.reads > data_reads);
    var pending: c.Candidate = .{};
    catalog.pending = &pending;
    try catalog.put(try c.key(.authorization_member, 7, 1, ""), @as(u64, 8));
    try t.expectError(error.UnflushedCandidateScan, catalog.scan(u64, range, null));
    try catalog.flush();
    const changed = try catalog.scan(u64, range, null);
    try t.expectEqual(@as(u64, 8), changed.records[1].?.value);
}

test "catalog mutation counts share paths and preserve mixed changes, retained cuts and failed candidates" {
    var store: Store = .{};
    defer store.deinit();
    var catalog = try c.Catalog(Store).open(&store, .{});
    for (0..64) |i| try catalog.put(try c.key(.entry, 7, i * 2, ""), @as(u64, i));
    const retained = catalog.snapshot;
    const changes = [_]p.Mutation{
        try c.putMutation(try c.key(.entry, 7, 43, ""), @as(u64, 1043)),
        try c.putMutation(try c.key(.entry, 7, 40, ""), @as(u64, 1040)),
        .{ .key = try c.key(.entry, 7, 46, ""), .value = null },
        try c.putMutation(try c.key(.entry, 7, 129, ""), @as(u64, 1129)),
        .{ .key = try c.key(.entry, 7, 45, ""), .value = null },
        try c.putMutation(try c.key(.entry, 7, 50, ""), @as(u64, 25)),
        .{ .key = try c.key(.entry, 7, 48, ""), .value = null },
        try c.putMutation(try c.key(.entry, 7, 41, ""), @as(u64, 1041)),
    };
    store.reads = 0;
    for (changes) |change| _ = try catalog.tree.get(retained.root, change.key);
    const control_root = try catalog.tree.mutate(retained.root, &changes);
    const separate_reads = store.reads;
    store.reads = 0;
    const before_writes = store.writes;
    try catalog.mutate(&changes);
    const shared_reads = store.reads;
    const stages = store.writes - before_writes;
    try t.expect(shared_reads < separate_reads);
    try t.expectEqualDeep(control_root, catalog.snapshot.root);
    try t.expectEqual(@as(u64, 65), catalog.snapshot.records);
    std.debug.print("Catalog mutation batch: {d} separate loads, {d} shared loads for eight mixed changes.\n", .{ separate_reads, shared_reads });
    const old = try c.Catalog(Store).open(&store, retained);
    for (0..130) |i| {
        const prior: ?u64 = if (i < 128 and i % 2 == 0) @intCast(i / 2) else null;
        const expected: ?u64 = switch (i) {
            40, 41, 43, 129 => @intCast(1000 + i),
            46, 48 => null,
            else => prior,
        };
        const address = try c.key(.entry, 7, i, "");
        try t.expectEqual(prior, try old.get(u64, address));
        try t.expectEqual(expected, try catalog.get(u64, address));
    }
    // A failed read, including a read after immutable staging, cannot install
    // either the new root or its count. Each candidate starts at the old cut.
    for (0..shared_reads) |offset| {
        var candidate = try c.Catalog(Store).open(&store, retained);
        store.missing_at = store.reads + offset;
        try t.expectError(error.PageUnavailable, candidate.mutate(&changes));
        store.missing_at = null;
        try t.expectEqualDeep(retained, candidate.snapshot);
    }
    var corrupt_candidate = try c.Catalog(Store).open(&store, retained);
    store.corrupt = true;
    try t.expectError(error.CorruptPage, corrupt_candidate.mutate(&changes));
    store.corrupt = false;
    try t.expectEqualDeep(retained, corrupt_candidate.snapshot);
    for (0..stages) |offset| for (0..2) |kind| {
        var candidate = try c.Catalog(Store).open(&store, retained);
        store.fail_at = if (kind == 0) store.writes + offset else null;
        store.lose_at = if (kind == 1) store.writes + offset else null;
        if (kind == 0) {
            try t.expectError(error.StagingFailed, candidate.mutate(&changes));
        } else {
            try t.expectError(error.StagingAcknowledgementLost, candidate.mutate(&changes));
        }
        store.fail_at = null;
        store.lose_at = null;
        try t.expectEqualDeep(retained, candidate.snapshot);
    };
    const unchanged = catalog.snapshot;
    const writes = store.writes;
    try catalog.mutate(&.{ changes[5], changes[4] });
    try t.expectEqual(writes, store.writes);
    try t.expectEqualDeep(unchanged, catalog.snapshot);
    const reads = store.reads;
    try catalog.mutate(&.{});
    try t.expectEqual(reads, store.reads);
    try t.expectEqual(writes, store.writes);
    try t.expectEqualDeep(unchanged, catalog.snapshot);
}

test "catalog mutation validation rejects the whole batch before page I/O" {
    var store: Store = .{};
    defer store.deinit();
    var catalog = try c.Catalog(Store).open(&store, .{});
    const valid = try c.putMutation(try c.key(.entry, 1, 0, ""), @as(u64, 1));
    try catalog.mutate(&.{valid});
    const retained = catalog.snapshot;
    const reads = store.reads;
    const writes = store.writes;
    const other = try c.key(.entry, 1, 1, "");
    try t.expectError(error.InvalidCatalogKey, catalog.mutate(&.{ valid, .{ .key = .{}, .value = null } }));
    try t.expectError(error.DuplicatePageMutation, catalog.mutate(&.{ valid, valid }));
    try t.expectError(error.InvalidPageValue, catalog.mutate(&.{ valid, .{ .key = other, .value = .{ .len = 2049 } } }));
    const excessive: [p.mutation_batch + 1]p.Mutation = @splat(valid);
    try t.expectError(error.PageMutationBudget, catalog.mutate(&excessive));
    try t.expectEqual(reads, store.reads);
    try t.expectEqual(writes, store.writes);
    try t.expectEqualDeep(retained, catalog.snapshot);
}

test "complete candidates preserve read-your-writes and old roots through every staging failure" {
    var store: Store = .{};
    defer store.deinit();
    var catalog = try c.Catalog(Store).open(&store, .{});
    for (0..100) |i| try catalog.put(try c.key(.entry, 2, i, ""), @as(u64, i));
    const original = catalog.snapshot;
    const Changes = struct {
        fn apply(candidate: anytype) !void {
            for (0..40) |i| {
                const address = try c.key(.entry, 2, i * 3, "");
                if (i % 3 == 0) try candidate.remove(address) else try candidate.put(address, @as(u64, 500 + i));
            }
            // Replacing a pending key consumes no second slot; deletion is a
            // visible value in the overlay, distinct from "not pending".
            const address = try c.key(.entry, 2, 1, "");
            try candidate.put(address, @as(u64, 1000));
            try t.expectEqual(@as(?u64, 1000), try candidate.get(u64, address));
            try candidate.remove(address);
            try t.expectEqual(@as(?u64, null), try candidate.get(u64, address));
        }
    };
    var separate = try c.Catalog(Store).open(&store, original);
    const before_separate = store.writes;
    try Changes.apply(&separate);
    const separate_stages = store.writes - before_separate;
    var pending: c.Candidate = .{};
    catalog.pending = &pending;
    const before = store.writes;
    try Changes.apply(&catalog);
    try t.expectEqual(before, store.writes);
    try t.expectEqualDeep(original, catalog.snapshot);
    try t.expectError(error.UnflushedCandidateScan, catalog.scan(u64, .{ .namespace = .entry }, null));
    const observed = try catalog.getMany(u64, &.{ try c.key(.entry, 2, 1, ""), try c.key(.entry, 2, 3, "") });
    try t.expectEqual(@as(?u64, null), observed[0]);
    try t.expectEqual(@as(?u64, 501), observed[1]);
    try catalog.flush();
    const stages = store.writes - before;
    try t.expect(stages < separate_stages);
    try t.expectEqual(separate.snapshot.records, catalog.snapshot.records);
    for (0..121) |i| {
        const address = try c.key(.entry, 2, i, "");
        try t.expectEqual(try separate.get(u64, address), try catalog.get(u64, address));
    }
    var retained = try c.Catalog(Store).open(&store, original);
    try t.expectEqual(@as(?u64, 1), try retained.get(u64, try c.key(.entry, 2, 1, "")));
    for (0..stages) |fault| {
        var failed = try c.Catalog(Store).open(&store, original);
        pending = .{};
        failed.pending = &pending;
        try Changes.apply(&failed);
        store.lose_at = store.writes + fault;
        try t.expectError(error.StagingAcknowledgementLost, failed.flush());
        try t.expectEqualDeep(original, failed.snapshot);
        store.lose_at = null;
        try failed.flush();
        try t.expectEqual(catalog.snapshot.records, failed.snapshot.records);
    }
    std.debug.print("Complete catalog candidate: {d} separate stages, {d} shared stages; all acknowledgement faults preserved the old root.\n", .{ separate_stages, stages });
}

test "decoded dependencies in control scans follow the exact root and respect candidate isolation" {
    const protocol = @import("root.zig").protocol;
    const Association = protocol.Growth.Association;
    var store: Store = .{};
    defer store.deinit();
    var catalog = try c.Catalog(Store).open(&store, .{});
    var records: c.RecordCache = .{};
    var scans: c.ControlScanCache = .{};
    catalog.record_cache = &records;
    catalog.control_scan_cache = &scans;
    const range: c.Range = .{ .namespace = .required_association, .major = 7 };
    const key = try c.key(.required_association, 7, 2, "");
    const original: Association = .{ .pid = 7, .name = try protocol.Value.init("source"), .resource = 2, .revision = 1, .required = true };
    try catalog.put(key, original);
    const old = catalog.snapshot;
    var first = try catalog.scan(Association, range, null);
    first.records[0].?.value.name.data[0] = 'x';
    try t.expectEqualDeep(original, (try catalog.scan(Association, range, null)).records[0].?.value);
    try t.expectEqual(1, records.decoded_hits);
    // Fault injection: the exact key under one root must have one value.
    // A cached decode cannot override conflicting verified page bytes.
    records.entries[0].?.value.?.data[0] ^= 1;
    try t.expectError(error.InvalidCatalogSnapshot, catalog.scan(Association, range, null));
    records.entries[0].?.value.?.data[0] ^= 1;
    if (catalog.scan(protocol.Authorization.Grant, range, null)) |_| return error.WrongRecordTypeAccepted else |_| {}
    try t.expectEqualDeep(original, (try catalog.scan(Association, range, null)).records[0].?.value);
    var replacement = original;
    replacement.revision += 1;
    try catalog.put(key, replacement);
    try t.expectEqualDeep(replacement, (try catalog.scan(Association, range, null)).records[0].?.value);
    var retained = try c.Catalog(Store).open(&store, old);
    retained.record_cache = &records;
    retained.control_scan_cache = &scans;
    try t.expectEqualDeep(original, (try retained.scan(Association, range, null)).records[0].?.value);
    var pending: c.Candidate = .{};
    catalog.pending = &pending;
    try catalog.put(key, original);
    try t.expectError(error.UnflushedCandidateScan, catalog.scan(Association, range, null));
}
