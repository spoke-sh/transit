const std = @import("std");
const t = std.testing;
const core = @import("transit_core");
const storage = @import("transit_storage");
const backend = @import("root.zig");
const p = core.protocol;
const g = p.Growth;
const a = p.Authorization;
const Engine = backend.DataAuthority.Engine;

fn rootKey() !p.Ed25519.KeyPair {
    return p.Ed25519.KeyPair.generateDeterministic(@splat(17));
}
fn userKey() !p.Ed25519.KeyPair {
    return p.Ed25519.KeyPair.generateDeterministic(@splat(29));
}
fn genesis() !core.growing.Genesis {
    return .{ .realm = 42, .root_key = (try rootKey()).public_key.toBytes(), .max_clock_error_ms = 5 };
}
fn clock(_: *anyopaque) !core.Time.Sample {
    return .{ .unix_ms = 100 };
}
fn submit(engine: *Engine, command: g.Command) !u64 {
    return engine.submit(try g.sign(.{ .realm = 42, .principal = 0, .sequence = (try engine.principal(0)).sequence + 1, .command = command }, try rootKey()));
}
fn provision(engine: *Engine) !struct { pid: u64, resource: u64, guard: a.Guard } {
    const pid = try submit(engine, .{ .spawn = .{} });
    const resource = try submit(engine, .{ .create_resource = .{ .writer = pid, .owned = false } });
    _ = try submit(engine, .{ .grant = .{ .subject = 1, .public_key = (try userKey()).public_key.toBytes(), .permissions = p.permission(.inspect) } });
    _ = try submit(engine, .{ .grant_resource = .{ .resource = resource, .subject = 1, .permissions = p.State.all_permissions } });
    var guard: a.Guard = .{ .subject = .{ .signed = try a.Proof.sign(.{
        .definition = g.current_definition,
        .realm = 42,
        .principal = 1,
        .credential_epoch = (try engine.principal(1)).credential_epoch,
        .role = null,
        .audience = 100,
        .context = @splat(5),
    }, try userKey()) }, .requirements = @splat(null) };
    guard.requirements[0] = .{ .object = .{ .kind = .resource, .id = resource }, .privileges = p.State.permission(.write) };
    return .{ .pid = pid, .resource = resource, .guard = guard };
}

test "direct owner cuts retain pre-fence acceptance while later appends continue" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var cursor: backend.DataCuts = undefined;
    {
        var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
        defer owner.deinit();
        var pages = try backend.PageStore.init(&owner, 1);
        defer pages.deinit();
        var journal: backend.Store = .{ .backend = &owner };
        var engine = try Engine.bootstrap(&journal, &pages, try genesis());
        var data: backend.DataStore = .{ .backend = &owner };
        const log = data.log();
        const policy = engine.head.authorization.revision + 1;
        _ = try log.append(10, 0, 1, policy, .catalog_ddl, "old-ten");
        _ = try log.append(2, 0, 1, policy, .row_delta, "old-two");
        var clock_context: u8 = 0;
        engine.clock = .{ .context = &clock_context, .read = clock };
        _ = try submit(&engine, .{ .storage_fence = {} });
        cursor = try backend.DataCuts.init(engine.head);
        _ = try log.append(2, 1, 2, policy, .row_delta, "new-two");
        _ = try log.append(1, 0, 2, policy, .row_delta, "new-owner");
        try t.expectError(error.StaleStorageEpoch, log.append(3, 0, 1, policy, .row_delta, "late-old-owner"));
        try owner.wal.fenceEpochs(3, 2, policy); // An empty fenced owner.
        try t.expectEqual(.progress, try cursor.next(&owner)); // Select 1.
        try t.expectEqual(.progress, try cursor.next(&owner)); // Only new work.
        try t.expectEqual(.progress, try cursor.next(&owner)); // Select 2 at tail 2.
        try t.expectEqual(@as(?u64, 2), cursor.next_lsn);
        _ = try log.append(2, 2, 2, policy, .row_delta, "after-selection");
        try t.expectEqual(.progress, try cursor.next(&owner)); // Skip LSN 1 only.
        try t.expectEqual(@as(?u64, 1), cursor.next_lsn);
    }
    // Save/restore the fixed cursor and reopen the actual bytes, without a live
    // native engine or cached partition descriptor from the first owner.
    const encoded = try std.json.Stringify.valueAlloc(t.allocator, cursor, .{});
    defer t.allocator.free(encoded);
    const parsed = try std.json.parseFromSlice(backend.DataCuts, t.allocator, encoded, .{});
    defer parsed.deinit();
    cursor = parsed.value;
    var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
    defer owner.deinit();
    var cuts: usize = 0;
    for (0..10) |_| {
        switch (try cursor.next(&owner)) {
            .progress => {},
            .complete => break,
            .cut => |cut| {
                try t.expectEqual(@as(u64, if (cuts == 0) 2 else 10), cut.header.partition_id);
                try t.expectEqual(@as(u64, 0), cut.header.lsn);
                try t.expectEqual(@as(u64, 1), cut.header.writer_epoch);
                var expected: [32]u8 = undefined;
                std.crypto.hash.sha2.Sha256.hash(if (cuts == 0) "old-two" else "old-ten", &expected, .{});
                try t.expectEqualSlices(u8, &expected, &cut.payload_hash);
                cuts += 1;
            },
        }
    }
    try t.expectEqual(@as(usize, 2), cuts);
    try t.expectEqual(.complete, try cursor.next(&owner));
    try t.expectEqual(@as(u64, 3), try owner.wal.tailLsn(2));
}

test "direct owner cuts preserve their cursor when required history or fence is invalid" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
    defer owner.deinit();
    var pages = try backend.PageStore.init(&owner, 1);
    defer pages.deinit();
    var journal: backend.Store = .{ .backend = &owner };
    var engine = try Engine.bootstrap(&journal, &pages, try genesis());
    try t.expectError(error.NoStorageFence, backend.DataCuts.init(engine.head));
    var data: backend.DataStore = .{ .backend = &owner };
    const log = data.log();
    const policy = engine.head.authorization.revision + 1;
    _ = try log.append(1, 0, 1, policy, .row_delta, "old-root");
    var clock_context: u8 = 0;
    engine.clock = .{ .context = &clock_context, .read = clock };
    _ = try submit(&engine, .{ .storage_fence = {} });
    var cursor = try backend.DataCuts.init(engine.head);
    _ = try log.append(1, 1, 2, policy, .row_delta, "new-root");
    try t.expectEqual(.progress, try cursor.next(&owner));
    try t.expectEqual(.progress, try cursor.next(&owner));
    const before = cursor;
    // A Table can archive/trim during discovery. Without its old physical WAL
    // anchor this traversal is incomplete; an empty result would be unsafe.
    try owner.wal.trimUpTo(1, 1);
    try t.expectError(error.WalHistoryTrimmed, cursor.next(&owner));
    try t.expectEqualDeep(before, cursor);
    cursor.genesis[0] ^= 1;
    const foreign = cursor;
    try t.expectError(error.InvalidStorageCollection, cursor.next(&owner));
    try t.expectEqualDeep(foreign, cursor);
    cursor = before;
    cursor.epoch += 1;
    const future = cursor;
    try t.expectError(error.InvalidStorageCollection, cursor.next(&owner));
    try t.expectEqualDeep(future, cursor);
}

test "direct data quota refuses a whole batch before charging payloads or inventory" {
    const Objects = storage.TransitObjectStore;
    const Inventory = @import("DataAllocations.zig");
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
    defer owner.deinit();
    const bytes = "private payload";
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    const items = [_]Objects.ImmutablePut{
        .{ .key = "first", .bytes = bytes, .sha256 = digest },
        .{ .key = "second", .bytes = bytes, .sha256 = digest },
    };
    var output: [items.len]Objects.ObjectMeta = undefined;
    const payload = bytes.len + 32 + 1024;
    const inventory = Inventory.record_bytes + storage.TransitLog.alignedFrameSize(Inventory.queue_record_bytes) + 1024;
    const one = payload + inventory;
    const start = owner.allocated;
    const queue = try owner.data_allocations.current();
    owner.limits.bytes = start + one - 1;
    try t.expectError(error.StorageQuota, owner.put("first", bytes, false));
    try t.expectEqual(start, owner.allocated);
    for ([_]usize{ payload, 2 * one - 1 }) |remaining| {
        owner.limits.bytes = start + remaining;
        try t.expectError(error.StorageQuota, owner.putBatch(&items, &output, false, true));
        try t.expectEqual(start, owner.allocated);
        try t.expectEqualDeep(queue, try owner.data_allocations.current());
        for (items) |item| try t.expect(try owner.objects.objectStore().head(item.key) == null);
    }
    owner.limits.bytes = start + 2 * one;
    try owner.putBatch(&items, &output, false, true);
    try t.expectEqual(owner.limits.bytes, owner.allocated);
    try owner.putBatch(&items, &output, false, true);
    try t.expectEqual(queue.tail + items.len, (try owner.data_allocations.current()).tail);
    try t.expectEqual(owner.limits.bytes, owner.allocated);
}

test "direct data inventory records newer content reuse before publication and recounts quota on reopen" {
    const Allocations = @import("DataAllocations.zig");
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const key = "segments/reused.data";
    const bytes = "shared immutable bytes";
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    const first = try Allocations.Allocation.init(1, key, .{ .size = bytes.len, .sha256 = digest });
    var reserved: u64 = 0;
    {
        var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
        defer owner.deinit();
        var pages = try backend.PageStore.init(&owner, 1);
        defer pages.deinit();
        var journal: backend.Store = .{ .backend = &owner };
        var engine = try Engine.bootstrap(&journal, &pages, try genesis());
        try owner.put(key, bytes, false);
        try t.expectEqualDeep(first, (try owner.data_allocations.latest(first.name())).?);
        const allocated = owner.allocated;
        const original_queue = try owner.data_allocations.current();
        try owner.put(key, bytes, false);
        try t.expectEqual(allocated, owner.allocated);
        try t.expectEqualDeep(original_queue, try owner.data_allocations.current());
        try t.expectError(error.ImmutableObjectConflict, owner.put(key, "conflicting bytes", false));
        try t.expectEqual(allocated, owner.allocated);
        var clock_context: u8 = 0;
        engine.clock = .{ .context = &clock_context, .read = clock };
        _ = try submit(&engine, .{ .storage_fence = {} });
        owner.limits.bytes = owner.allocated;
        // Deduplication still needs durable inventory capacity in the new epoch.
        try t.expectError(error.StorageQuota, owner.put(key, bytes, false));
        try t.expectEqualDeep(first, (try owner.data_allocations.latest(first.name())).?);
        try owner.put(key, bytes, true);
        const latest = (try owner.data_allocations.latest(first.name())).?;
        try t.expectEqual(engine.head.storage_epoch, latest.epoch);
        try t.expectEqualDeep(first.meta, latest.meta);
        try t.expectEqual(original_queue.tail + 1, (try owner.data_allocations.current()).tail);
        try t.expectError(error.AllocationConflict, owner.data_allocations.remove(first));
        reserved = owner.allocated;
    }
    var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
    defer owner.deinit();
    try t.expect(owner.allocated < reserved);
    var actual: u64 = 0;
    var walker = try owner.directory.walk(t.allocator);
    defer walker.deinit();
    while (try walker.next(t.io)) |entry| {
        if (entry.kind != .file) continue;
        const file = try entry.dir.openFile(t.io, entry.basename, .{});
        defer file.close(t.io);
        actual += try file.length(t.io);
    }
    try t.expectEqual(actual, owner.allocated);
    try t.expectEqual(@as(u64, 2), (try owner.data_allocations.latest(first.name())).?.epoch);
    var output: [64]u8 = undefined;
    try t.expectEqualStrings(bytes, try owner.read(key, &output));
}

test "direct data creation sync failures never publish an object without durable inventory" {
    const Allocations = @import("DataAllocations.zig");
    const Fault = struct {
        var real: *const std.Io.VTable = undefined;
        var calls: usize = 0;
        var remaining: usize = 0;
        var mutex: std.Io.Mutex = .init;
        fn sync(context: ?*anyopaque, file: std.Io.File) std.Io.File.SyncError!void {
            try mutex.lock(t.io);
            defer mutex.unlock(t.io);
            calls += 1;
            if (remaining != 0) {
                remaining -= 1;
                if (remaining == 0) return error.InputOutput;
            }
            return real.fileSync(context, file);
        }
    };
    Fault.real = t.io.vtable;
    var vtable = t.io.vtable.*;
    vtable.fileSync = Fault.sync;
    var io = t.io;
    io.vtable = &vtable;
    const key = "segments/uncertain.data";
    const bytes = "private staged bytes";
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    const wanted = try Allocations.Allocation.init(1, key, .{ .size = bytes.len, .sha256 = digest });
    var schedules: usize = 0;
    var failure: usize = 0;
    while (failure <= schedules) : (failure += 1) {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        {
            var owner = try backend.Backend.open(t.allocator, io, tmp.dir, "native", .{});
            defer owner.deinit();
            Fault.calls = 0;
            Fault.remaining = failure;
            if (failure == 0) {
                try owner.put(key, bytes, false);
                schedules = Fault.calls;
                try t.expect(schedules > 0 and schedules < 32);
                Fault.calls = 0;
                Fault.remaining = 1;
                try owner.put(key, bytes, false);
                try t.expectEqual(0, Fault.calls);
                try t.expectEqual(1, Fault.remaining);
                Fault.remaining = 0;
            } else {
                try t.expectError(error.InputOutput, owner.put(key, bytes, false));
                try t.expectEqual(@as(usize, 0), Fault.remaining);
            }
        }
        var owner = try backend.Backend.open(t.allocator, io, tmp.dir, "native", .{});
        defer owner.deinit();
        if (try owner.objects.objectStore().head(key) != null) {
            try t.expectEqualDeep(wanted, (try owner.data_allocations.latest(wanted.name())).?);
            const head = try owner.data_allocations.current();
            try t.expect(head.tail > 0);
            try t.expectEqualDeep(wanted, (try owner.data_allocations.at(head.tail - 1)).item.?);
        }
        Fault.calls = 0;
        try owner.put(key, bytes, false);
        try t.expect(Fault.calls > 0); // Reopen cannot inherit confirmation.
        try t.expectEqualDeep(wanted, (try owner.data_allocations.latest(wanted.name())).?);
        var output: [64]u8 = undefined;
        try t.expectEqualStrings(bytes, try owner.read(key, &output));
    }
}

test "direct data owner refuses a missing mandatory inventory directory" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
    owner.deinit();
    try tmp.dir.deleteTree(t.io, "native/data-allocations");
    try t.expectError(error.FileNotFound, backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{}));
    try t.expectError(error.FileNotFound, tmp.dir.openDir(t.io, "native/data-allocations", .{}));
}

test "direct data acceptance fences native policy and storage epochs without a native progress CAS" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
    defer owner.deinit();
    var pages = try backend.PageStore.init(&owner, 1);
    defer pages.deinit();
    var journal: backend.Store = .{ .backend = &owner };
    var engine = try Engine.bootstrap(&journal, &pages, try genesis());
    const setup = try provision(&engine);
    var authority: backend.DataAuthority = .{ .engine = &engine, .request = setup.guard, .audience = 100, .resource = setup.resource };
    const guard = authority.guard();
    const original = try guard.acquire(guard.context);
    try t.expect(!owner.authority.tryLock(t.io));
    guard.release(guard.context);
    var data: backend.DataStore = .{ .backend = &owner };
    const allocated = owner.allocated;
    try t.expectError(error.ObjectDigestMismatch, data.objects().putImmutable("data/wrong-digest.data", "data", @splat(0)));
    try t.expectEqual(allocated, owner.allocated);
    try t.expect(try data.objects().head("data/wrong-digest.data") == null);
    const before_native = engine.head.position;
    _ = try submit(&engine, .{ .send = .{ .pid = setup.pid, .value = try p.Value.init("unrelated input") } });
    try t.expect(engine.head.position > before_native);
    try t.expectEqual(original.policy_epoch, engine.head.authorization.revision + 1);
    _ = try data.log().append(17, 0, original.writer_epoch, original.policy_epoch, .row_delta, "accepted data");
    _ = try data.log().append(18, 0, original.writer_epoch, original.policy_epoch, .row_delta, "independent partition");
    _ = try submit(&engine, .{ .grant_resource = .{ .resource = setup.resource, .subject = 1, .permissions = 0 } });
    try t.expectError(error.AuthorizationChanged, data.log().append(17, 1, original.writer_epoch, original.policy_epoch, .row_delta, "stale policy"));
    try t.expectError(error.Forbidden, guard.acquire(guard.context));
    try t.expectEqual(@as(u64, 1), try data.log().tail(17));
    _ = try submit(&engine, .{ .grant_resource = .{ .resource = setup.resource, .subject = 1, .permissions = p.State.all_permissions } });
    const refreshed = try guard.acquire(guard.context);
    guard.release(guard.context);
    var clock_context: u8 = 0;
    engine.clock = .{ .context = &clock_context, .read = clock };
    _ = try submit(&engine, .{ .storage_fence = {} });
    try t.expectError(error.StaleStorageEpoch, data.log().append(17, 1, refreshed.writer_epoch, refreshed.policy_epoch, .row_delta, "stale storage"));
    const reacquired = try guard.acquire(guard.context);
    guard.release(guard.context);
    try t.expectEqual(original.writer_epoch, reacquired.writer_epoch);
    try t.expectEqual(engine.head.authorization.revision + 1, reacquired.policy_epoch);
    try t.expectError(error.StaleStorageEpoch, data.log().append(17, 1, reacquired.writer_epoch, reacquired.policy_epoch, .row_delta, "renewed old candidate"));
    try t.expectError(error.NativePartitionReserved, data.log().tail(0));
    try t.expectError(error.NoCheckpointIntent, data.log().trim(17, 1));
    try t.expect(data.observe.metrics.failures >= 3);
}

test "direct data candidates share physical quota and reserve control space without expiry" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
    defer owner.deinit();
    var pages = try backend.PageStore.init(&owner, 1);
    defer pages.deinit();
    var journal: backend.Store = .{ .backend = &owner };
    var engine = try Engine.bootstrap(&journal, &pages, try genesis());
    const setup = try provision(&engine);
    var authority: backend.DataAuthority = .{ .engine = &engine, .request = setup.guard, .audience = 100, .resource = setup.resource };
    const guard = authority.guard();
    const fence = try guard.acquire(guard.context);
    defer guard.release(guard.context);
    var data: backend.DataStore = .{ .backend = &owner };
    owner.limits.bytes = owner.allocated;
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("data", &digest, .{});
    try t.expectError(error.StorageQuota, data.objects().putImmutable("data/test.data", "data", digest));
    try t.expectError(error.StorageQuota, data.log().append(17, 0, fence.writer_epoch, fence.policy_epoch, .row_delta, "not accepted"));
    try t.expectEqual(@as(u64, 0), try data.log().tail(17));
    data.control = true;
    _ = try data.log().append(17, 0, fence.writer_epoch, fence.policy_epoch, .manifest_checkpoint, "explicit owner control");
    try t.expectEqual(@as(u64, 1), try data.log().tail(17));
}

test "direct Stream settlement release and recovery preserve control reserve under native quota and revocation" {
    const f = @import("transit_fuze");
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
    defer owner.deinit();
    var pages = try backend.PageStore.init(&owner, 1);
    defer pages.deinit();
    var journal: backend.Store = .{ .backend = &owner };
    var engine = try Engine.bootstrap(&journal, &pages, try genesis());
    const setup = try provision(&engine);
    var authority: backend.DataAuthority = .{ .engine = &engine, .request = setup.guard, .audience = 100, .resource = setup.resource };
    var data: backend.DataStore = .{ .backend = &owner };
    var control: backend.DataStore = .{ .backend = &owner, .control = true };
    const scope: p.DataLifecycle.Scope = .{ .realm = 42, .resource = setup.resource, .catalog = 3 };
    var declaration = try storage.LogDeclaration.prepare(t.allocator, .{
        .object = .{ .scope = scope, .branch = 1, .object = 7 },
        .revision = 1,
        .schema = .{ .object = 7, .revision = 1, .next_column = 2, .columns = &.{.{ .id = 1, .name = "id", .type = .int64, .nullable = false }} },
        .configuration = .{ .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 }, .retention = .{ .max_age_ms = null }, .policy = .{ .stream = .{ .compact_key_column = null, .timestamp_column = null } } },
        .limits = .{ .append_rows = 16, .append_bytes = 8192, .claim_rows = 16, .read_rows = 16, .read_bytes = 8192, .active_leases = 16, .waiters = 16, .timer_steps = 16 },
        .properties = "",
    });
    defer declaration.deinit();
    const initialized: storage.LogInitialization.Request = .{ .definition = g.current_definition, .declared = try storage.LogDeclaration.stage(data.objects(), &declaration), .operation = .{ .scope = scope, .principal = 1, .operation = 1 }, .ordinal = 0, .partition = 17 };
    _ = try storage.LogInitialization.initialize(t.allocator, data.log(), data.objects(), initialized, authority.guard());
    const options: storage.StreamPartition.Options = .{ .resident_pages = 1, .control = .{ .log = control.log(), .objects = control.objects() } };
    var stream = try storage.StreamPartition.open(t.allocator, data.log(), data.objects(), initialized, authority.guard(), options);
    defer stream.deinit() catch unreachable;
    _ = try stream.recoverStep(authority.guard(), 1);
    const assignment: p.StreamQueue.GroupAssignment = .{ .operation = .{ .scope = scope, .principal = 1, .operation = 2 }, .cut = try stream.observe(initialized.declared, authority.guard()), .expected = null, .group = .{ .id = 7, .generation = 1, .principal = 1 }, .next = 0 };
    _ = try stream.assign(initialized.declared, assignment, authority.guard());
    const cell: f.Types.Values.Cell = .{ .value = .{ .atom = .{ .signed = 42 } } };
    const operation: p.DataLifecycle.Operation = .{ .scope = scope, .principal = 1, .operation = 3 };
    var buffer: [8192]u8 = undefined;
    const payload = try storage.LogBatch.encode(declaration.definition.schema, operation, .stream, &.{.{ .cells = &.{cell} }}, &buffer);
    const append: p.StreamQueue.Append = .{ .target = initialized.target(), .operation = operation, .kind = .stream, .producer = null, .rows = 1, .payload = storage.LogBatch.content(payload) };
    const accepted = try stream.append(initialized.declared, append, payload, authority.guard());
    const pin = try stream.beginRead(initialized.declared, .{ .target = initialized.target(), .operation = .{ .scope = scope, .principal = 1, .operation = 4 }, .group = assignment.group, .from = 0, .until = null, .timestamp = null }, authority.guard());
    const signing = try storage.LogRead.Authority.init(@splat(7));
    var read = try stream.readPage(try stream.readCursor(pin.handle(), signing, authority.guard()), signing, .{ .rows = 1, .encoded_bytes = 8192 }, t.allocator, authority.guard());
    defer read.deinit();
    const before = stream.root;
    owner.limits.bytes = owner.allocated;
    var refused = append;
    refused.operation.operation = 7;
    const refused_payload = try storage.LogBatch.encode(declaration.definition.schema, refused.operation, .stream, &.{.{ .cells = &.{cell} }}, &buffer);
    refused.payload = storage.LogBatch.content(refused_payload);
    try t.expectError(error.StorageQuota, stream.append(initialized.declared, refused, refused_payload, authority.guard()));
    try t.expectEqualDeep(before, stream.root);
    const commit: p.StreamQueue.OffsetCommit = .{ .operation = .{ .scope = scope, .principal = 1, .operation = 5 }, .group = assignment.group, .coverage = read.cursor.coverage, .expected_next = 0, .next = 1 };
    const progress = try stream.commitOffset(initialized.declared, commit, .{ .exhausted = read.cursor }, signing, authority.guard());
    try t.expectError(error.StorageQuota, stream.append(initialized.declared, refused, refused_payload, authority.guard()));
    owner.limits = .{};
    _ = try submit(&engine, .{ .grant_resource = .{ .resource = setup.resource, .subject = 1, .permissions = 0 } });
    owner.limits.bytes = owner.allocated;
    const release: p.StreamRead.Release = .{ .target = initialized.target(), .operation = .{ .scope = scope, .principal = 1, .operation = 6 }, .read = pin.handle() };
    try t.expectError(error.Forbidden, stream.releaseRead(initialized.declared, release, authority.guard()));
    try t.expectError(error.Forbidden, stream.operation(commit.operation, authority.guard()));
    owner.limits = .{};
    _ = try submit(&engine, .{ .grant_resource = .{ .resource = setup.resource, .subject = 1, .permissions = p.State.all_permissions } });
    owner.limits.bytes = owner.allocated;
    const released = try stream.releaseRead(initialized.declared, release, authority.guard());
    const cut = stream.root.position();
    while (!(try stream.archive(cut, .{ .frames = 2 }, authority.guard())).complete) {}
    _ = try stream.checkpoint(cut, authority.guard());
    try t.expectEqual(cut.next_lsn, try stream.trimArchived(authority.guard()));
    try t.expectError(error.StreamReadReleased, stream.readCursor(pin.handle(), signing, authority.guard()));
    try stream.deinit();
    stream = try storage.StreamPartition.open(t.allocator, data.log(), data.objects(), initialized, authority.guard(), options);
    try t.expect((try stream.recoverStep(authority.guard(), 1)).complete);
    try t.expectEqualDeep(progress, (try stream.operation(commit.operation, authority.guard())).?.outcome.offset.receipt);
    try t.expectEqualDeep(released, (try stream.operation(release.operation, authority.guard())).?.outcome.release);
    try t.expectEqualDeep(accepted, (try stream.operation(operation, authority.guard())).?.outcome.append);
    try t.expectEqual(@as(u64, 1), stream.root.next_offset);
}

test "direct Table archive uses control reserve and trims only accepted coverage under current authority" {
    const f = @import("transit_fuze");
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
    defer owner.deinit();
    var pages = try backend.PageStore.init(&owner, 1);
    defer pages.deinit();
    var journal: backend.Store = .{ .backend = &owner };
    var engine = try Engine.bootstrap(&journal, &pages, try genesis());
    const setup = try provision(&engine);
    var authority: backend.DataAuthority = .{ .engine = &engine, .request = setup.guard, .audience = 100, .resource = setup.resource };
    var data: backend.DataStore = .{ .backend = &owner };
    var control: backend.DataStore = .{ .backend = &owner, .control = true };
    const object: p.DataLifecycle.Object = .{ .scope = .{ .realm = 42, .resource = setup.resource, .catalog = 3 }, .branch = 1, .object = 7 };
    const columns = [_]f.TableSchema.Column{.{ .id = 1, .name = "id", .type = .int64, .nullable = false }};
    const schema: f.TableSchema.Schema = .{ .object = 7, .revision = 1, .next_column = 2, .columns = &columns, .primary_key = &.{1} };
    var table = try storage.TablePartition.init(t.allocator, 17, .{ .object = object, .revision = 1, .schema = schema, .properties = "" }, data.log(), data.objects(), .{ .resident_pages = 1, .control = .{ .log = control.log(), .objects = control.objects() } });
    defer table.deinit();
    try table.recover();
    const exact: p.DataLifecycle.Binding = .{ .definition = g.current_definition, .identity = .{ .scope = object.scope, .principal = 1, .operation = 1 }, .target = object, .action = .create, .expected_definition = null, .expected_data = null, .intent = @splat(5) };
    const accepted = try table.apply(exact, &.{}, .point, authority.guard());
    var insertion = exact;
    insertion.identity.operation = 2;
    insertion.action = .insert;
    insertion.expected_definition = table.root.interpretation;
    _ = try table.apply(insertion, &.{.{ .put = .{ .row = .{ .identity = .{ .origin = 7, .operation = 2, .ordinal = 0 }, .cells = &.{.{ .value = .{ .atom = .{ .signed = 42 } } }} } } }}, .bulk, authority.guard());
    // An ordinary physical caller cannot substitute the WAL tail for coverage.
    try t.expectError(error.NoCheckpointIntent, data.log().trim(17, 1));
    try t.expectError(error.NoCheckpointIntent, data.trimUnit(17, 1));
    owner.limits.bytes = owner.allocated;
    try t.expectEqual(@as(usize, 1), (try table.compact(table.root.next_segment, .{}, authority.guard())).rows);
    try t.expect((try table.archive(accepted.position, .{}, authority.guard())).complete);
    _ = try table.checkpoint(.{ .partition = 17, .next_lsn = table.root.next_lsn }, authority.guard());
    try t.expectEqualDeep(accepted.position, try table.expireHistory(accepted.position, authority.guard()));
    owner.limits = .{};
    try t.expectError(error.NoCheckpointIntent, data.log().trim(17, table.root.next_lsn));
    try t.expectError(error.NoCheckpointIntent, data.trimUnit(17, table.root.next_lsn));
    _ = try submit(&engine, .{ .grant_resource = .{ .resource = setup.resource, .subject = 1, .permissions = 0 } });
    try t.expectError(error.Forbidden, table.trimArchived(authority.guard()));
    var untrimmed = try data.log().read(t.allocator, 17, 0, 1);
    untrimmed.deinit();
    _ = try submit(&engine, .{ .grant_resource = .{ .resource = setup.resource, .subject = 1, .permissions = p.State.all_permissions } });
    const unchanged = table.root;
    var units: usize = 0;
    while (true) {
        const disk = owner.wal.disk.?;
        const entries = disk.trim_entries;
        const frames = disk.trim_frames;
        const segments = disk.trim_segments;
        const progress = try data.trimUnit(17, accepted.position.next_lsn);
        units += 1;
        try t.expect(disk.trim_entries - entries <= 32);
        try t.expect(disk.trim_frames - frames <= 1);
        try t.expect(disk.trim_segments - segments <= 1);
        // Both authorities stay usable between physical units. The original
        // receipt remains observable through accepted archive coverage.
        try engine.refresh();
        try table.recover();
        try t.expectEqualDeep(unchanged, table.root);
        try t.expectEqualDeep(accepted, (try table.observe(exact, authority.guard())).?);
        if (progress.complete) break;
        try t.expect(units < 64);
    }
    try t.expect(units != 0);
    try t.expectEqual(@as(u64, 1), try table.trimArchived(authority.guard()));
    try t.expectError(error.WalHistoryTrimmed, data.log().read(t.allocator, 17, 0, 1));
    try table.recover();
    try t.expectEqualDeep(accepted, (try table.observe(exact, authority.guard())).?);
}

const ArchiveChange = enum { storage_fence, revoke, unrelated_grant };

test "direct Table archive and checkpoint recheck native authority after staging" {
    for ([_]bool{ false, true }) |checkpoint| {
        for ([_]ArchiveChange{ .storage_fence, .revoke, .unrelated_grant }) |change| {
            try archiveAuthorityAfterStaging(checkpoint, change);
        }
    }
}

fn archiveAuthorityAfterStaging(checkpoint: bool, change: ArchiveChange) !void {
    const f = @import("transit_fuze");
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
    defer owner.deinit();
    var pages = try backend.PageStore.init(&owner, 1);
    defer pages.deinit();
    var journal: backend.Store = .{ .backend = &owner };
    var engine = try Engine.bootstrap(&journal, &pages, try genesis());
    const setup = try provision(&engine);
    var clock_context: u8 = 0;
    engine.clock = .{ .context = &clock_context, .read = clock };
    const command: g.Command = switch (change) {
        .storage_fence => .{ .storage_fence = {} },
        .revoke => .{ .grant_resource = .{ .resource = setup.resource, .subject = 1, .permissions = 0 } },
        .unrelated_grant => blk: {
            const other = try submit(&engine, .{ .create_resource = .{ .writer = setup.pid, .owned = false } });
            try t.expect(other != setup.resource);
            break :blk .{ .grant_resource = .{ .resource = other, .subject = 1, .permissions = p.State.all_permissions } };
        },
    };
    var authority: backend.DataAuthority = .{ .engine = &engine, .request = setup.guard, .audience = 100, .resource = setup.resource };
    var data: backend.DataStore = .{ .backend = &owner };
    var control: backend.DataStore = .{ .backend = &owner, .control = true };
    const object: p.DataLifecycle.Object = .{ .scope = .{ .realm = 42, .resource = setup.resource, .catalog = 3 }, .branch = 1, .object = 7 };
    const schema: f.TableSchema.Schema = .{ .object = 7, .revision = 1, .next_column = 2, .columns = &.{.{ .id = 1, .name = "id", .type = .int64, .nullable = false }}, .primary_key = &.{1} };
    var table = try storage.TablePartition.init(t.allocator, 17, .{ .object = object, .revision = 1, .schema = schema, .properties = "" }, data.log(), data.objects(), .{ .resident_pages = 1, .control = .{ .log = control.log(), .objects = control.objects() } });
    defer table.deinit();
    try table.recover();
    const creation: p.DataLifecycle.Binding = .{ .definition = g.current_definition, .identity = .{ .scope = object.scope, .principal = 1, .operation = 1 }, .target = object, .action = .create, .expected_definition = null, .expected_data = null, .intent = @splat(5) };
    const accepted = try table.apply(creation, &.{.{ .put = .{ .row = .{
        .identity = .{ .origin = 7, .operation = 1, .ordinal = 0 },
        .cells = &.{.{ .value = .{ .atom = .{ .signed = 42 } } }},
    } } }}, .point, authority.guard());
    try t.expect(try table.archiveMaintenanceUnit(.{}, authority.guard()));
    if (checkpoint) try t.expect(try table.archiveMaintenanceUnit(.{}, authority.guard()));

    const Race = struct {
        authority: *backend.DataAuthority,
        allocated: u64,
        command: g.Command,
        calls: usize = 0,

        fn acquire(context: *anyopaque) !storage.TablePartition.Guard.Fence {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.calls += 1;
            if (self.calls == 3) {
                // Check staging before the native command consumes any bytes.
                const native = self.authority.engine;
                try t.expect(native.journal.backend.allocated > self.allocated);
                _ = try submit(native, self.command);
            }
            const guard = self.authority.guard();
            return guard.acquire(guard.context);
        }

        fn release(context: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            const guard = self.authority.guard();
            guard.release(guard.context);
        }
    };
    const before = try table.recoveryState();
    const revision = engine.head.authorization.revision;
    var race: Race = .{ .authority = &authority, .allocated = owner.allocated, .command = command };
    const result = table.archiveMaintenanceUnit(.{}, .{ .context = &race, .acquire = Race.acquire, .release = Race.release });
    try t.expectEqual(@as(usize, 3), race.calls);
    var fresh: backend.DataAuthority = .{ .engine = &engine, .request = setup.guard, .audience = 100, .resource = setup.resource };
    if (change == .unrelated_grant) {
        try t.expect(try result);
        try t.expect(engine.head.authorization.revision > revision);
    } else {
        try t.expectError(if (change == .storage_fence) error.StaleStorageEpoch else error.Forbidden, result);
        try t.expectEqual(before.root.next_lsn, try data.log().tail(17));
        try t.expectEqualDeep(before.root, table.root);
        try t.expectEqualDeep(before.chain, table.chain);
        if (change == .storage_fence) {
            try t.expectError(error.TableRecoveryRequired, table.recoveryState());
            try table.recover();
            try t.expectEqualDeep(accepted, (try table.observe(creation, authority.guard())).?);
            try t.expectError(error.StaleStorageEpoch, table.archiveMaintenanceUnit(.{}, authority.guard()));
            try table.recover();
        } else {
            try t.expectError(error.Forbidden, table.observe(creation, authority.guard()));
            try t.expectError(error.Forbidden, table.history(.{ .partition = 17, .next_lsn = 0 }, accepted.position, 1, fresh.guard()));
            try t.expectError(error.Forbidden, table.archiveMaintenanceUnit(.{}, fresh.guard()));
            _ = try submit(&engine, .{ .grant_resource = .{ .resource = setup.resource, .subject = 1, .permissions = p.State.all_permissions } });
        }
        try t.expectEqualDeep(before, try table.recoveryState());
        try t.expect(try table.archiveMaintenanceUnit(.{}, fresh.guard()));
    }

    try t.expectEqual(before.root.next_lsn + 1, try data.log().tail(17));
    var publication = try data.log().read(t.allocator, 17, before.root.next_lsn, 1);
    defer publication.deinit();
    try t.expectEqual(@as(usize, 1), publication.frames.len);
    const header = publication.frames[0].header;
    try t.expectEqual(engine.head.storage_epoch, header.writer_epoch);
    try t.expectEqual(engine.head.authorization.revision + 1, header.policy_epoch);
    if (!checkpoint) try t.expect(try table.archiveMaintenanceUnit(.{}, fresh.guard()));
    try t.expect(try table.archiveMaintenanceUnit(.{}, fresh.guard()));
    try table.recover();
    try t.expect(!(try table.archiveMaintenanceUnit(.{}, fresh.guard())));
    try t.expectEqual(@as(u64, 5), table.root.next_lsn);
    try t.expectEqual(@as(u64, 3), table.recovery_work.checkpoint_lsn);
    try t.expectEqual(accepted.position.next_lsn, table.root.archive.through);
    try t.expectEqual(accepted.position.next_lsn, table.root.maintenance.archived_source_lsn);
    try t.expect(table.root.maintenance.archive_target == null);
    try t.expectEqualDeep(accepted, (try table.observe(creation, fresh.guard())).?);
}

test "native policy revocation after Table staging denies the whole batch and exact observation" {
    try revocationAfterStaging(false);
    try revocationAfterStaging(true);
}

test "native storage fence after Table staging requires a fresh candidate without losing receipts" {
    try storageFenceAfterStaging(.point);
    try storageFenceAfterStaging(.bulk);
}

fn storageFenceAfterStaging(ingestion: storage.TablePartition.Ingestion) !void {
    const f = @import("transit_fuze");
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
    defer owner.deinit();
    var pages = try backend.PageStore.init(&owner, 1);
    defer pages.deinit();
    var journal: backend.Store = .{ .backend = &owner };
    var engine = try Engine.bootstrap(&journal, &pages, try genesis());
    const setup = try provision(&engine);
    var clock_context: u8 = 0;
    engine.clock = .{ .context = &clock_context, .read = clock };
    var authority: backend.DataAuthority = .{ .engine = &engine, .request = setup.guard, .audience = 100, .resource = setup.resource };
    var data: backend.DataStore = .{ .backend = &owner };
    const object: p.DataLifecycle.Object = .{ .scope = .{ .realm = 42, .resource = setup.resource, .catalog = 3 }, .branch = 1, .object = 7 };
    const columns = [_]f.TableSchema.Column{.{ .id = 1, .name = "id", .type = .int64, .nullable = false }};
    const schema: f.TableSchema.Schema = .{ .object = 7, .revision = 1, .next_column = 2, .columns = &columns, .primary_key = &.{1} };
    var table = try storage.TablePartition.init(t.allocator, 17, .{ .object = object, .revision = 1, .schema = schema, .properties = "" }, data.log(), data.objects(), .{ .resident_pages = 1 });
    defer table.deinit();
    try table.recover();
    const creation: p.DataLifecycle.Binding = .{ .definition = g.current_definition, .identity = .{ .scope = object.scope, .principal = 1, .operation = 1 }, .target = object, .action = .create, .expected_definition = null, .expected_data = null, .intent = @splat(5) };
    const created = try table.apply(creation, &.{}, .point, authority.guard());
    var binding = creation;
    binding.identity.operation = 2;
    binding.action = .insert;
    binding.expected_definition = table.root.interpretation;
    const changes = [_]storage.TablePartition.Change{.{ .put = .{ .row = .{
        .identity = .{ .origin = 7, .operation = 2, .ordinal = 0 },
        .cells = &.{.{ .value = .{ .atom = .{ .signed = 42 } } }},
    } } }};
    const Race = struct {
        authority: *backend.DataAuthority,
        engine: *Engine,
        calls: usize = 0,
        fn acquire(context: *anyopaque) !storage.TablePartition.Guard.Fence {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.calls += 1;
            if (self.calls == 2) _ = try submit(self.engine, .{ .storage_fence = {} });
            const guard = self.authority.guard();
            return guard.acquire(guard.context);
        }
        fn release(context: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            const guard = self.authority.guard();
            guard.release(guard.context);
        }
    };
    var race: Race = .{ .authority = &authority, .engine = &engine };
    const allocated = owner.allocated;
    const before = table.root;
    try t.expectError(error.StaleStorageEpoch, table.apply(binding, &changes, ingestion, .{ .context = &race, .acquire = Race.acquire, .release = Race.release }));
    try t.expectEqual(@as(usize, 2), race.calls);
    try t.expect(owner.allocated > allocated);
    try t.expectEqual(before.next_lsn, try data.log().tail(17));
    try t.expectEqualDeep(before, table.root);
    try table.recover();
    // Read authorization remains current; a stale candidate is not a revoked
    // reader. Both acceptance observations remain exact across the fence.
    try t.expectEqualDeep(created, (try table.observe(creation, authority.guard())).?);
    try t.expect(try table.observe(binding, authority.guard()) == null);
    try t.expectError(error.StaleStorageEpoch, table.apply(binding, &changes, ingestion, authority.guard()));
    try table.recover();
    var fresh: backend.DataAuthority = .{ .engine = &engine, .request = setup.guard, .audience = 100, .resource = setup.resource };
    const accepted = try table.apply(binding, &changes, ingestion, fresh.guard());
    try t.expectEqual(@as(u64, 1), accepted.affected);
    try table.recover();
    try t.expectEqualDeep(accepted, (try table.observe(binding, authority.guard())).?);
    try t.expectEqualDeep(accepted, try table.apply(binding, &changes, ingestion, fresh.guard()));
    try t.expectEqual(@as(u64, 1), table.root.live_rows);
    try t.expectEqual(created.position.next_lsn + 1, table.root.next_lsn);
}

fn revocationAfterStaging(prerequisite: bool) !void {
    const f = @import("transit_fuze");
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
    defer owner.deinit();
    var pages = try backend.PageStore.init(&owner, 1);
    defer pages.deinit();
    var journal: backend.Store = .{ .backend = &owner };
    var engine = try Engine.bootstrap(&journal, &pages, try genesis());
    const setup = try provision(&engine);
    var authority: backend.DataAuthority = .{ .engine = &engine, .request = setup.guard, .audience = 100, .resource = setup.resource };
    const revoking: u64 = if (prerequisite) 2 else 1;
    if (prerequisite) {
        const original_key = try p.Ed25519.KeyPair.generateDeterministic(@splat(41));
        _ = try submit(&engine, .{ .grant = .{ .subject = 2, .public_key = original_key.public_key.toBytes(), .permissions = p.permission(.inspect) } });
        _ = try submit(&engine, .{ .grant_resource = .{ .resource = setup.resource, .subject = 2, .permissions = p.State.all_permissions } });
        var condition = setup.guard;
        condition.subject = .{ .signed = try a.Proof.sign(.{ .definition = g.current_definition, .realm = 42, .principal = 2, .credential_epoch = (try engine.principal(2)).credential_epoch, .role = null, .audience = 200, .context = @splat(7) }, original_key) };
        authority.prerequisite = condition;
    }
    var data: backend.DataStore = .{ .backend = &owner };
    const object: p.DataLifecycle.Object = .{ .scope = .{ .realm = 42, .resource = setup.resource, .catalog = 3 }, .branch = 1, .object = 7 };
    const columns = [_]f.TableSchema.Column{.{ .id = 1, .name = "id", .type = .int64, .nullable = false }};
    const schema: f.TableSchema.Schema = .{ .object = 7, .revision = 1, .next_column = 2, .columns = &columns, .primary_key = &.{1} };
    var table = try storage.TablePartition.init(t.allocator, 17, .{ .object = object, .revision = 1, .schema = schema, .properties = "" }, data.log(), data.objects(), .{ .resident_pages = 1 });
    defer table.deinit();
    try table.recover();
    const binding: p.DataLifecycle.Binding = .{ .definition = g.current_definition, .identity = .{ .scope = object.scope, .principal = 1, .operation = 1 }, .target = object, .action = .create, .expected_definition = null, .expected_data = null, .intent = @splat(5), .prerequisite = authority.prerequisite };
    const changes = [_]storage.TablePartition.Change{.{ .put = .{ .row = .{
        .identity = .{ .origin = 7, .operation = 1, .ordinal = 0 },
        .cells = &.{.{ .value = .{ .atom = .{ .signed = 42 } } }},
    } } }};
    const Race = struct {
        authority: *backend.DataAuthority,
        engine: *Engine,
        resource: u64,
        principal: u64,
        calls: usize = 0,
        fn acquire(context: *anyopaque) !storage.TablePartition.Guard.Fence {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.calls += 1;
            if (self.calls == 2) _ = try submit(self.engine, .{ .grant_resource = .{ .resource = self.resource, .subject = self.principal, .permissions = 0 } });
            const guard = self.authority.guard();
            return guard.acquire(guard.context);
        }
        fn release(context: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            const guard = self.authority.guard();
            guard.release(guard.context);
        }
    };
    var race: Race = .{ .authority = &authority, .engine = &engine, .resource = setup.resource, .principal = revoking };
    const before = owner.allocated;
    try t.expectError(error.Forbidden, table.apply(binding, &changes, .bulk, .{ .context = &race, .acquire = Race.acquire, .release = Race.release }));
    try t.expect(owner.allocated > before);
    try t.expectEqual(@as(u64, 0), try data.log().tail(17));
    try t.expectEqual(@as(u64, 0), table.root.live_rows);
    try t.expectError(error.Forbidden, table.observe(binding, authority.guard()));
    _ = try submit(&engine, .{ .grant_resource = .{ .resource = setup.resource, .subject = revoking, .permissions = p.State.all_permissions } });
    try t.expectEqual(@as(u64, 1), (try table.apply(binding, &changes, .bulk, authority.guard())).affected);
    try table.recover();
    try t.expectEqual(@as(u64, 1), (try table.observe(binding, authority.guard())).?.affected);
    _ = try submit(&engine, .{ .retire_resource = setup.resource });
    try t.expectError(error.StateResourceExpired, table.observe(binding, authority.guard()));
}

test "batched native and direct publications retain inventory across every sync failure" {
    const Objects = storage.TransitObjectStore;
    const Native = @import("NativeAllocations.zig");
    const Direct = @import("DataAllocations.zig");
    const Fault = struct {
        var real: *const std.Io.VTable = undefined;
        var calls: usize = 0;
        var remaining: usize = 0;
        var mutex: std.Io.Mutex = .init;
        fn sync(context: ?*anyopaque, file: std.Io.File) std.Io.File.SyncError!void {
            try mutex.lock(t.io);
            defer mutex.unlock(t.io);
            calls += 1;
            if (remaining != 0) {
                remaining -= 1;
                if (remaining == 0) return error.InputOutput;
            }
            return real.fileSync(context, file);
        }
        fn put(owner: *backend.Backend, native: bool, items: []const Objects.ImmutablePut) !void {
            if (native) {
                const batch = [_]backend.Backend.NativePut{
                    .{ .address = @splat(1), .bytes = items[0].bytes },
                    .{ .address = @splat(2), .bytes = items[1].bytes },
                };
                try owner.putNativeBatch(1, &batch, false, true);
            } else {
                var output: [2]Objects.ObjectMeta = undefined;
                var data: backend.DataStore = .{ .backend = owner };
                try data.objects().putImmutableBatch(items, &output);
            }
        }
    };
    Fault.real = t.io.vtable;
    var vtable = t.io.vtable.*;
    vtable.fileSync = Fault.sync;
    var io = t.io;
    io.vtable = &vtable;
    for ([_]bool{ false, true }) |native| {
        var names: [2][96]u8 = undefined;
        var items: [2]Objects.ImmutablePut = undefined;
        var allocations: [2]Native.Allocation = undefined;
        for (&items, &allocations, &names, 0..) |*item, *allocation, *name, i| {
            const bytes: []const u8 = if (i == 0) "first" else "second";
            var digest: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
            allocation.* = .{ .epoch = 1, .kind = .page, .address = @splat(@intCast(i + 1)), .meta = .{ .size = bytes.len, .sha256 = digest } };
            item.* = .{ .key = if (native) try allocation.key(name) else if (i == 0) "first" else "second", .bytes = bytes, .sha256 = digest };
        }
        var schedules: usize = 0;
        var failure: usize = 0;
        while (failure <= schedules) : (failure += 1) {
            var tmp = t.tmpDir(.{});
            defer tmp.cleanup();
            {
                var owner = try backend.Backend.open(t.allocator, io, tmp.dir, "native", .{});
                defer owner.deinit();
                Fault.calls = 0;
                Fault.remaining = failure;
                if (failure == 0) {
                    try Fault.put(&owner, native, &items);
                    schedules = Fault.calls;
                    try t.expect(schedules > 0 and schedules < 40);
                    if (!native) {
                        Fault.calls = 0;
                        try Fault.put(&owner, native, &items);
                        try t.expectEqual(@as(usize, 0), Fault.calls);
                    }
                } else {
                    try t.expectError(error.InputOutput, Fault.put(&owner, native, &items));
                    try t.expectEqual(@as(usize, 0), Fault.remaining);
                }
            }
            var owner = try backend.Backend.open(t.allocator, io, tmp.dir, "native", .{});
            defer owner.deinit();
            for (items, allocations) |item, allocation| if (try owner.objects.objectStore().head(item.key)) |_| {
                if (native) {
                    try t.expectEqualDeep(allocation, (try owner.allocations.read(allocation.name())).?);
                } else {
                    const wanted = try Direct.Allocation.init(1, item.key, allocation.meta);
                    try t.expectEqualDeep(wanted, (try owner.data_allocations.latest(wanted.name())).?);
                }
            };
            // A replacement owner cannot inherit a volatile confirmation.
            Fault.calls = 0;
            try Fault.put(&owner, native, &items);
            try t.expect(Fault.calls > 0);
            for (items) |item| {
                var output: [16]u8 = undefined;
                try t.expectEqualStrings(item.bytes, try owner.read(item.key, &output));
            }
        }
    }
}

// Exercise the same bounded envelope as the catalog cut test on a real
// allocation journal. This isolated redo WAL stands in for the pre-accepted
// bytes. It is never consulted by a production open or collection.
test "cut redo restores allocation inventory across disk reopen and quota refusal" {
    const Redo = storage.TestCutRedo;
    const Allocation = @import("DataAllocations.zig").Allocation;
    const Hash = std.crypto.hash.sha2.Sha256;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var commitment: [32]u8 = undefined;
    {
        var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "target", .{});
        defer owner.deinit();
        var pages = try backend.PageStore.init(&owner, 1);
        defer pages.deinit();
        var journal: backend.Store = .{ .backend = &owner };
        const engine = try Engine.bootstrap(&journal, &pages, try genesis());
        const policy = engine.head.authorization.revision + 1;
        var scratch: [512]u8 = undefined;
        const encoded = try storage.TransitLog.encodeFrame(10, 1, policy, 0, 0, .catalog_ddl, "candidate", &scratch);
        var puts: [3]Redo.Put = undefined;
        for (&puts, [_][]const u8{ "index/node", "cut/root", "history/key" }) |*item, key| {
            item.* = .{ .key = key, .bytes = key, .sha256 = undefined };
            Hash.hash(key, &item.sha256, .{});
        }
        const candidate: Redo = .{ .frame = (try storage.TransitLog.decodeFrame(encoded)).frame, .objects = &puts };
        var buffer: [4096]u8 = undefined;
        const payload = try candidate.encode(&buffer);
        Hash.hash(payload, &commitment, .{});
        var redo = try Redo.Wal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "redo", .{});
        defer redo.deinit();
        _ = try redo.appendFrame(10, 0, 1, policy, .catalog_ddl, payload);
    }
    const Step = enum { refuse, marker, partial, materialize, publish, reconcile };
    for ([_]Step{ .refuse, .marker, .partial, .materialize, .publish, .reconcile }) |step| {
        var redo = try Redo.Wal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "redo", .{});
        defer redo.deinit();
        try t.expectEqual(1, try redo.tailLsn(10));
        var frames = try redo.readFrames(t.allocator, 10, 0, 1);
        defer frames.deinit();
        var puts: [Redo.max_objects]Redo.Put = undefined;
        const cut = try Redo.decode(frames.frames[0].payload, commitment, &puts);
        const h = cut.frame.header;
        var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "target", .{});
        defer owner.deinit();
        var data: backend.DataStore = .{ .backend = &owner };
        const log = data.log();
        try t.expectEqual(@as(u64, @intFromBool(step == .reconcile)), try log.tail(h.partition_id));
        var output: [3]storage.TransitObjectStore.ObjectMeta = undefined;
        const first = cut.objects[0];
        const first_allocation = try Allocation.init(h.writer_epoch, first.key, .{ .size = first.bytes.len, .sha256 = first.sha256 });
        switch (step) {
            .refuse => {
                owner.limits.bytes = owner.allocated;
                try t.expectError(error.StorageQuota, data.objects().putImmutableBatch(cut.objects, &output));
                try t.expectEqual(0, (try owner.data_allocations.current()).tail);
                try t.expectEqual(null, try data.objects().head(first.key));
                continue;
            },
            .marker => {
                // Stop after the inventory is durable but before object links.
                try t.expect(try owner.data_allocations.record(first_allocation));
                continue;
            },
            .partial => {
                try t.expectEqualDeep(first_allocation, (try owner.data_allocations.latest(first_allocation.name())).?);
                try t.expectEqual(null, try data.objects().head(first.key));
                try data.objects().putImmutableBatch(cut.objects[0..2], output[0..2]);
                continue;
            },
            .materialize => try data.objects().putImmutableBatch(cut.objects, &output),
            .publish, .reconcile => {},
        }
        const head = try owner.data_allocations.current();
        try t.expectEqual(cut.objects.len, head.tail);
        try t.expectEqual(cut.objects.len, head.source_activity);
        for (cut.objects, 0..) |item, i| {
            const allocation = try Allocation.init(h.writer_epoch, item.key, .{ .size = item.bytes.len, .sha256 = item.sha256 });
            try t.expectEqualDeep(allocation, (try owner.data_allocations.latest(allocation.name())).?);
            try t.expectEqualDeep(allocation, (try owner.data_allocations.at(i)).item.?);
            var bytes: [128]u8 = undefined;
            try t.expectEqualDeep(allocation.meta, (try data.objects().getObject(item.key, &bytes)).?);
            try t.expectEqualSlices(u8, item.bytes, bytes[0..item.bytes.len]);
        }
        if (step == .materialize) continue;
        if (step == .publish) {
            try t.expectError(error.StaleStorageEpoch, log.append(h.partition_id, h.lsn, h.writer_epoch + 1, h.policy_epoch, h.kind, cut.frame.payload));
            try t.expectError(error.AuthorizationChanged, log.append(h.partition_id, h.lsn, h.writer_epoch, h.policy_epoch + 1, h.kind, cut.frame.payload));
            _ = try log.append(h.partition_id, h.lsn, h.writer_epoch, h.policy_epoch, h.kind, cut.frame.payload);
            continue;
        }
        var accepted = try owner.wal.readFrames(t.allocator, h.partition_id, h.lsn, 1);
        defer accepted.deinit();
        try t.expectEqualDeep(cut.frame, accepted.frames[0]);
        try t.expectError(error.WalLsnConflict, log.append(h.partition_id, h.lsn, h.writer_epoch, h.policy_epoch, h.kind, cut.frame.payload));
    }
}

test "cut redo refuses unrelated inventory without repairing a marker or publishing a frame" {
    const Redo = storage.TestCutRedo;
    const Replay = backend.TestCutReplay;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const scratch = try t.allocator.alloc(u8, Redo.limit + 32);
    defer t.allocator.free(scratch);
    var puts: [Redo.max_objects]Redo.Put = undefined;
    {
        var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
        defer owner.deinit();
        var pages = try backend.PageStore.init(&owner, 1);
        defer pages.deinit();
        var journal: backend.Store = .{ .backend = &owner };
        const engine = try Engine.bootstrap(&journal, &pages, try genesis());
        var redo = try Redo.Wal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "redo", .{});
        defer redo.deinit();
        var frame_bytes: [512]u8 = undefined;
        const encoded = try storage.TransitLog.encodeFrame(10, 1, engine.head.authorization.revision + 1, 0, 0, .catalog_ddl, "candidate", &frame_bytes);
        var items: [2]Redo.Put = undefined;
        for (&items, [_][]const u8{ "retained", "missing" }) |*item, key| {
            item.* = .{ .key = key, .bytes = key, .sha256 = undefined };
            std.crypto.hash.sha2.Sha256.hash(key, &item.sha256, .{});
        }
        try owner.put("retained", "retained", false);
        const candidate: Redo = .{ .frame = (try storage.TransitLog.decodeFrame(encoded)).frame, .objects = &items };
        var plan = try Replay.plan(&owner, &redo, candidate, scratch, &puts);
        defer plan.close();
        try t.expectEqual(2, plan.cut.inventory.?.missing);
        try plan.admit();
    }
    var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
    defer owner.deinit();
    var redo = try Redo.Wal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "redo", .{});
    defer redo.deinit();
    var frames = try redo.readFrames(t.allocator, 10, 0, 1);
    defer frames.deinit();
    var decoded: [Redo.max_objects]Redo.Put = undefined;
    const cut = try Redo.fromJournal(frames.frames[0], &decoded);
    // Same epoch, cursor, tail and activity as a completed intent. Only the
    // stored key and digest distinguish it from the expected allocation.
    try owner.put("unrelated", "other", false);
    const before = owner.allocated;
    try t.expectError(error.InvalidAllocationHistory, Replay.plan(&owner, &redo, cut, scratch, &puts));
    try t.expectEqual(before, owner.allocated);
    try t.expectEqual(0, try owner.wal.log().tail(10));
    try t.expectEqual(null, try owner.objects.headObject("missing"));
    const missing = try @import("DataAllocations.zig").Allocation.init(1, "missing", .{ .size = "missing".len, .sha256 = cut.objects[1].sha256 });
    try t.expectEqual(null, try owner.data_allocations.latest(missing.name()));
}

test "cut redo discovery rejects ambiguous histories and incomplete projections before service" {
    const Redo = storage.TestCutRedo;
    const Restart = backend.TestCutReplay.Restart;
    const Scenario = enum { absent, unmarked, empty, multiple, prefix, conflict, missing, marker, capacity, applied };
    const scratch = try t.allocator.alloc(u8, Redo.limit + 32);
    defer t.allocator.free(scratch);
    for (std.enums.values(Scenario)) |scenario| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
        defer owner.deinit();
        var puts: [Redo.max_objects]Redo.Put = undefined;
        if (scenario == .absent or scenario == .unmarked) {
            if (scenario == .unmarked) try owner.directory.createDir(t.io, Restart.path, .default_dir);
            try t.expectError(error.FileNotFound, Restart.open(&owner, &puts));
            try t.expectError(error.FileNotFound, owner.directory.access(t.io, Restart.path ++ "/.definition", .{}));
            continue;
        }
        var item: Redo.Put = .{ .key = "item", .bytes = "payload", .sha256 = undefined };
        std.crypto.hash.sha2.Sha256.hash(item.bytes, &item.sha256, .{});
        const id = 10;
        const charge = blk: {
            var wal = try Redo.Wal.openDiskWithOptions(t.allocator, t.io, owner.directory, Restart.path, Redo.rotating);
            defer wal.deinit();
            if (scenario == .empty) break :blk 0;
            _ = try wal.appendFrame(id, 0, 1, 1, .catalog_ddl, "first");
            if (scenario == .multiple) _ = try wal.appendFrame(id + 1, 0, 1, 1, .catalog_ddl, "other");
            _ = try owner.wal.appendFrame(id, 0, 1, 1, .catalog_ddl, if (scenario == .prefix) "alien" else "first");
            var frame: [512]u8 = undefined;
            const encoded = try storage.TransitLog.encodeFrame(id, 1, 1, 1, 0, .catalog_ddl, "cut", &frame);
            const candidate: Redo = .{
                .frame = (try storage.TransitLog.decodeFrame(encoded)).frame,
                .objects = &.{item},
                .inventory = .{ .tail = 0, .cursor = 0, .activity = 0, .missing = 1 },
            };
            try candidate.publish(&wal, scratch);
            if (scenario != .prefix and scenario != .multiple) {
                _ = try owner.wal.appendFrame(id, 1, 1, 1, .catalog_ddl, if (scenario == .conflict) "bad" else "cut");
                if (scenario == .marker) {
                    _ = try owner.objects.objectStore().putImmutable(item.key, item.bytes, item.sha256);
                } else if (scenario == .capacity or scenario == .applied) {
                    try owner.put(item.key, item.bytes, false);
                }
            }
            break :blk try backend.Backend.countFiles(t.io, wal.disk.?.dir);
        };
        const before = owner.allocated;
        if (scenario == .capacity or scenario == .applied) owner.limits.bytes = before + charge - @as(u64, @intFromBool(scenario == .capacity));
        const tail = try owner.wal.tailLsn(id);
        if (scenario == .applied) {
            var restart = try Restart.open(&owner, &puts);
            defer restart.deinit();
            try t.expect(restart.state == .applied);
            try t.expectEqual(before + charge, owner.allocated);
        } else {
            try t.expectError(switch (scenario) {
                .capacity => error.StorageQuota,
                .marker => error.InvalidAllocationHistory,
                else => error.InvalidCutRedo,
            }, Restart.open(&owner, &puts));
            try t.expectEqual(before, owner.allocated);
        }
        try t.expectEqual(tail, try owner.wal.tailLsn(id));
    }
}

test "cut redo credits only verified linked bytes when a descriptor never became durable" {
    const Replay = backend.TestCutReplay;
    const Redo = storage.TestCutRedo;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const scratch = try t.allocator.alloc(u8, Redo.limit + 32);
    defer t.allocator.free(scratch);
    var puts: [Redo.max_objects]Redo.Put = undefined;
    const payload = try t.allocator.alloc(u8, 128 * 1024);
    defer t.allocator.free(payload);
    @memset(payload, 42);
    const ceiling = blk: {
        var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
        defer owner.deinit();
        var pages = try backend.PageStore.init(&owner, 1);
        defer pages.deinit();
        var journal: backend.Store = .{ .backend = &owner };
        const engine = try Engine.bootstrap(&journal, &pages, try genesis());
        var redo = try Redo.Wal.openDiskWithOptions(t.allocator, t.io, owner.directory, Replay.Restart.path, Redo.rotating);
        defer redo.deinit();
        var frame_bytes: [512]u8 = undefined;
        const encoded = try storage.TransitLog.encodeFrame(10, 1, engine.head.authorization.revision + 1, 0, 0, .catalog_ddl, "candidate", &frame_bytes);
        var items: [2]Redo.Put = .{
            .{ .key = "large", .bytes = payload, .sha256 = undefined },
            .{ .key = "small", .bytes = "remaining", .sha256 = undefined },
        };
        for (&items) |*item| std.crypto.hash.sha2.Sha256.hash(item.bytes, &item.sha256, .{});
        var plan = try Replay.plan(&owner, &redo, .{ .frame = (try storage.TransitLog.decodeFrame(encoded)).frame, .objects = &items }, scratch, &puts);
        defer plan.close();
        try plan.admit();
        try plan.materialize(1);
        // Model a durable content link and sidecar with no durable key.
        try owner.objects.deleteObject("large");
        break :blk owner.allocated;
    };
    var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
    defer owner.deinit();
    owner.limits.bytes = ceiling;
    try t.expectEqual(null, try owner.objects.headObject("large"));
    var decoded: [Redo.max_objects]Redo.Put = undefined;
    var restart = try Replay.Restart.open(&owner, &decoded);
    defer restart.deinit();
    var plan = try Replay.plan(&owner, &restart.journal, restart.state.pending, scratch, &puts);
    defer plan.close();
    try plan.admit();
    try plan.materialize(2);
    try t.expect(owner.allocated <= ceiling);
    try t.expectEqual(2, (try owner.data_allocations.current()).tail);
    try t.expectEqual(1, try owner.wal.tailLsn(10));
    const meta = (try owner.objects.objectStore().getObject("large", scratch)).?;
    try t.expectEqual(payload.len, meta.size);
    try t.expectEqualSlices(u8, payload, scratch[0..payload.len]);
}

test "cut redo restarts bounded temporary cleanup without unlinking final names" {
    const Redo = storage.TestCutRedo;
    const Restart = backend.TestCutReplay.Restart;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var puts: [Redo.max_objects]Redo.Put = undefined;
    const survivors = [_][]const u8{ "0123456789abcdef0", "0123456789abcdeF", "0123456789abcde_" };
    const base = blk: {
        var owner = try backend.Backend.open(t.allocator, t.io, tmp.dir, "native", .{});
        defer owner.deinit();
        var redo = try Redo.Wal.openDiskWithOptions(t.allocator, t.io, owner.directory, Restart.path, Redo.rotating);
        defer redo.deinit();
        _ = try redo.appendFrame(10, 0, 1, 1, .catalog_ddl, "prefix");
        _ = try owner.wal.appendFrame(10, 0, 1, 1, .catalog_ddl, "prefix");
        const keys = owner.objects.local.disk.?.keys_dir;
        for (survivors) |name| try keys.writeFile(t.io, .{ .sub_path = name, .data = "foreign" });
        const before = try backend.Backend.countFiles(t.io, keys);
        for (0..2 * storage.TransitObjectStore.max_put_batch + 1) |index| {
            var name: [16]u8 = undefined;
            _ = try std.fmt.bufPrint(&name, "{x:0>16}", .{index});
            // A completed link can leave a private alias to durable data.
            try owner.directory.hardLink(".definition", keys, &name, t.io, .{ .follow_symlinks = false });
        }
        break :blk before;
    };
    const Fault = struct {
        var directory: ?std.Io.File.Handle = null;
        var barriers: usize = 0;

        fn sync(context: ?*anyopaque, file: std.Io.File) std.Io.File.SyncError!void {
            if (directory == file.handle) {
                barriers += 1;
                if (barriers == 2) return error.InputOutput;
            }
            return t.io.vtable.fileSync(context, file);
        }
    };
    var vtable = t.io.vtable.*;
    vtable.fileSync = Fault.sync;
    var fault_io = t.io;
    fault_io.vtable = &vtable;
    for (0..4) |pass| {
        var owner = try backend.Backend.open(t.allocator, if (pass == 1) fault_io else t.io, tmp.dir, "native", .{});
        defer owner.deinit();
        const before = owner.allocated;
        const keys = owner.objects.local.disk.?.keys_dir;
        if (pass == 0) {
            try t.expectError(error.CutCleanupPending, Restart.open(&owner, &puts));
            try t.expectEqual(base + 32 * (storage.TransitObjectStore.max_put_batch + 1), try backend.Backend.countFiles(t.io, keys));
            try t.expectEqual(before, owner.allocated);
            continue;
        }
        if (pass == 1) {
            Fault.directory = keys.handle;
            try t.expectError(error.InputOutput, Restart.open(&owner, &puts));
            try t.expectEqual(2, Fault.barriers);
            try t.expectEqual(base + 32, try backend.Backend.countFiles(t.io, keys));
            try t.expectEqual(before, owner.allocated);
            continue;
        }
        var restart = try Restart.open(&owner, &puts);
        defer restart.deinit();
        try t.expect(restart.state == .prefix);
        try t.expectEqual(base, try backend.Backend.countFiles(t.io, keys));
        try t.expectEqual(before - @as(u64, if (pass == 2) 32 else 0), owner.allocated);
        for (survivors) |name| try keys.access(t.io, name, .{});
        try t.expectEqual(1, try owner.wal.tailLsn(10));
    }
}
