const std = @import("std");
const t = std.testing;
const p = @import("transit_protocol");
const f = @import("transit_fuze");
const s = @import("root.zig");
const q = p.StreamQueue;
const support = @import("log_test_support.zig");
const Queue = s.QueuePartition;
const options: Queue.Options = .{ .resident_pages = 1, .batch_bytes = 8192, .key_bytes = 256, .tail = .{ .slots = 1, .borrow_slots = 2, .slot_bytes = 8192, .resident_bytes = 16384 } };

const Policy = struct {
    calls: usize = 0,
    deny_at: usize = std.math.maxInt(usize),
    epoch: u64 = 1,
    held: bool = false,
    fn guard(self: *Policy) s.PublicationGuard {
        return .{ .context = self, .acquire = acquire, .release = release };
    }
    fn acquire(raw: *anyopaque) !s.PublicationGuard.Fence {
        const self: *Policy = @ptrCast(@alignCast(raw));
        try t.expect(!self.held);
        self.calls += 1;
        if (self.calls >= self.deny_at) return error.PermissionDenied;
        self.held = true;
        return .{ .writer_epoch = self.epoch, .policy_epoch = self.epoch };
    }
    fn release(raw: *anyopaque) void {
        const self: *Policy = @ptrCast(@alignCast(raw));
        t.expect(self.held) catch unreachable;
        self.held = false;
    }
};
const Clock = struct {
    value: ?s.LogTime.Sample = .exact(100),
    after: ?s.LogTime.Sample = null,
    change: bool = false,
    require_held: ?*bool = null,
    fn source(self: *Clock) s.LogTime.Source {
        return .{ .context = self, .read = sample };
    }
    fn sample(raw: *anyopaque) !?s.LogTime.Sample {
        const self: *Clock = @ptrCast(@alignCast(raw));
        if (self.require_held) |held| try t.expect(held.*);
        const result = self.value;
        if (self.change) {
            self.value = self.after;
            self.change = false;
        }
        return result;
    }
};
const Fault = struct {
    underlying: s.TransitLog.Log,
    lose_reply: bool = false,
    fn log(self: *Fault) s.TransitLog.Log {
        return .{ .context = self, .vtable = &.{ .append = append, .read = read, .tail = tail, .trim = trim, .fence = fence } };
    }
    fn cast(raw: *anyopaque) *Fault {
        return @ptrCast(@alignCast(raw));
    }
    fn append(raw: *anyopaque, partition: u64, expected: ?u64, writer: u64, policy: u64, kind: s.TransitLog.FrameKind, bytes: []const u8) !s.TransitLog.AppendReceipt {
        const self = cast(raw);
        const result = try self.underlying.append(partition, expected, writer, policy, kind, bytes);
        if (self.lose_reply) {
            self.lose_reply = false;
            return error.InjectedReplyLoss;
        }
        return result;
    }
    fn read(raw: *anyopaque, allocator: std.mem.Allocator, partition: u64, from: u64, count: usize) !s.TransitLog.Log.OwnedBatch {
        return cast(raw).underlying.read(allocator, partition, from, count);
    }
    fn tail(raw: *anyopaque, partition: u64) !u64 {
        return cast(raw).underlying.tail(partition);
    }
    fn trim(raw: *anyopaque, partition: u64, until: u64) !void {
        return cast(raw).underlying.trim(partition, until);
    }
    fn fence(raw: *anyopaque, partition: u64, writer: u64, policy: u64) !void {
        return cast(raw).underlying.fence(partition, writer, policy);
    }
};
fn operation(id: u64) p.DataLifecycle.Operation {
    return .{ .scope = support.definition(.queue).object.scope, .principal = 1, .operation = id };
}
fn declaration() !s.LogDeclaration.Owned {
    var definition = support.definition(.queue);
    definition.configuration.partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 };
    return s.LogDeclaration.prepare(t.allocator, definition);
}
fn initialize(wal: s.TransitLog.Log, objects: s.TransitObjectStore.ObjectStore, policy: *Policy, declared: *const s.LogDeclaration.Owned) !s.LogInitialization.Request {
    const initial: s.LogInitialization.Request = .{ .definition = p.Growth.current_definition, .declared = try s.LogDeclaration.stage(objects, declared), .operation = operation(1), .ordinal = 0, .partition = 91 };
    _ = try s.LogInitialization.initialize(t.allocator, wal, objects, initial, policy.guard());
    return initial;
}
fn request(declared: *const s.LogDeclaration.Owned, id: u64, buffer: []u8) !struct { append: q.Append, payload: []const u8 } {
    var encoder = try s.LogBatch.Encoder.init(declared.definition.schema, operation(id), .queue, 3, buffer);
    for ([_][]const u8{ "Alpha", "Beta", "aLPHa" }, [_]u64{ 1000, 0, 0 }) |name, delay| {
        const cells = [_]f.Types.Values.Cell{ .{ .value = .{ .atom = .{ .bytes = name } } }, .{ .value = .{ .atom = .{ .bytes = "payload" } } } };
        try encoder.append(.{ .cells = &cells, .visible_ms = delay });
    }
    const payload = try encoder.finish();
    return .{ .append = .{ .target = .{ .definition = p.Growth.current_definition, .interpretation = (try declared.stored()).declaration.interpretation, .partition = 0 }, .operation = operation(id), .kind = .queue, .producer = .{ .id = @splat(4), .epoch = 1, .sequence = id - 1 }, .rows = 3, .payload = s.LogBatch.content(payload) }, .payload = payload };
}
fn index(owner: *Queue, bitmap: *s.BitmapDirectory) s.QueueIndex {
    bitmap.* = .{ .store = &owner.owner.store, .objects = owner.owner.objects };
    return .{ .store = &owner.owner.store, .scratch = &owner.owner.scratch, .bitmap = bitmap, .container = &owner.owner.queue_container, .key_buffer = owner.owner.key_buffer, .timer_workspace = owner.owner.queue_timers, .timer_seed = owner.owner.root.initialization.target(), .timer_read_work = owner.owner.options.queue_timer_read_work };
}
fn selectedLease(objects: s.TransitObjectStore.ObjectStore, receipt: q.ClaimReceipt, at: u32) !q.Lease {
    var buffer: [s.QueueSelection.max_bytes]u8 = undefined;
    const selected = try s.QueueSelection.load(t.allocator, objects, receipt.leases.?, &buffer);
    try selected.requireReceipt(receipt);
    return selected.lease(at);
}

test "queue current time observations hold current policy without advancing accepted floors across restart" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{};
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    while (!(try owner.recoverStep(policy.guard(), 256)).complete) {}
    var bytes: [8192]u8 = undefined;
    const appended = try request(&declared, 2, &bytes);
    _ = try owner.enqueue(initial.declared, appended.append, appended.payload, policy.guard());
    const original = try owner.observe(initial.declared, policy.guard());
    const puts = objects.puts;
    clock.value = .{ .earliest_ms = 200, .latest_ms = 250 };
    clock.require_held = &policy.held;
    const observed = try owner.observeTime(initial.declared, policy.guard());
    try t.expectEqualDeep(original, observed.cut);
    try t.expectEqual(@as(?u64, 100), observed.floor_ms);
    try t.expectEqualDeep(clock.value.?, observed.time);
    try t.expectEqual(puts, objects.puts);
    try t.expectEqual(original.accepted.next_lsn, try wal.log().tail(original.accepted.partition));
    try owner.deinit();
    owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    while (!(try owner.recoverStep(policy.guard(), 256)).complete) {}
    try t.expectEqualDeep(observed, try owner.observeTime(initial.declared, policy.guard()));
    clock.value = .exact(99);
    try t.expectError(error.LogTimeRegression, owner.observeTime(initial.declared, policy.guard()));
    clock.value = null;
    try t.expectError(error.QueueTimeUnavailable, owner.observeTime(initial.declared, policy.guard()));
    try t.expectEqualDeep(original, try owner.observe(initial.declared, policy.guard()));
    clock.value = .exact(250);
    policy.deny_at = policy.calls + 1;
    try t.expectError(error.PermissionDenied, owner.observeTime(initial.declared, policy.guard()));
    try t.expect(!policy.held);
}

test "queue candidate persistence retains long FIFO key children and earlier roots" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{};
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    const first: [65]u8 = @splat('A');
    var other = first;
    other[64] = 'B';
    const alias: [65]u8 = @splat('a');
    var bytes: [8192]u8 = undefined;
    var encoder = try s.LogBatch.Encoder.init(declared.definition.schema, operation(2), .queue, 3, &bytes);
    for ([_][]const u8{ &first, &other, &alias }) |name| try encoder.append(.{ .cells = &.{ .{ .value = .{ .atom = .{ .bytes = name } } }, .{ .value = .{ .atom = .{ .bytes = "payload" } } } } });
    const payload = try encoder.finish();
    const initial_puts = objects.puts;
    _ = try owner.enqueue(initial.declared, .{ .target = initial.target(), .operation = operation(2), .kind = .queue, .producer = null, .rows = 3, .payload = s.LogBatch.content(payload) }, payload, policy.guard());
    const appended = owner.owner.root;
    const receipt = try owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(3), .maximum = 3, .lease_ms = 100, .predicate = null }, policy.guard());
    try t.expectEqual(@as(u32, 2), receipt.rows);
    const lease = try selectedLease(owner.owner.objects, receipt, 0);
    try t.expectEqual(@as(u64, 0), lease.offset);
    _ = try owner.settle(initial.declared, .{ .operation = operation(4), .lease = lease, .action = .ack }, policy.guard());
    try t.expectEqual(initial_puts, objects.puts);
    const settled = owner.owner.root;
    try owner.deinit();
    wal.deinit();
    objects.deinit();
    wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    policy.epoch += 1;
    owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    while (!(try owner.recoverStep(policy.guard(), 1)).complete) {}
    try t.expectEqual(@as(u64, 0), objects.puts);
    try t.expectEqualDeep(settled, owner.owner.root);
    var bitmap: s.BitmapDirectory = undefined;
    const queue = index(&owner, &bitmap);
    var key_bytes: [256]u8 = undefined;
    const column = declared.definition.schema.columns[0];
    const key = try f.Collation.encodeSortKey(.{ .value = .{ .atom = .{ .bytes = &first } } }, column.type, column.collation, &key_bytes);
    try t.expect(key.len > 64);
    try t.expectEqualDeep(s.QueueIndex.Head{ .first = 0, .last = 2 }, (try queue.head(appended.queue.?, key)).?);
    try t.expectEqualDeep(s.QueueIndex.Head{ .first = 2, .last = 2 }, (try queue.head(settled.queue.?, key)).?);
    try t.expectEqual(@as(u64, 2), (try queue.firstEligible(settled.queue.?, 100)).?.offset);
    try t.expectEqualDeep(receipt, try owner.claim(initial.declared, receipt.claim, policy.guard()));
    _ = try owner.checkpoint(owner.owner.root.position(), policy.guard());
    try t.expect(objects.puts > 0);
    try owner.deinit();
    owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    try t.expect((try owner.recoverStep(policy.guard(), 1)).complete);
    const checkpointed_queue = index(&owner, &bitmap);
    try t.expectEqualDeep(s.QueueIndex.Head{ .first = 2, .last = 2 }, (try checkpointed_queue.head(owner.owner.root.queue.?, key)).?);
    try t.expectEqual(@as(u64, 0), (try selectedLease(objects.objectStore(), receipt, 0)).offset);
}

test "queue partition resumes accepted timer merges through reply loss retirement and disk recovery" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var definition = support.definition(.queue);
    definition.configuration.partitioning.count = 1;
    definition.configuration.partitioning.key_column = null;
    definition.configuration.policy.queue.ordering = .unordered;
    definition.configuration.policy.queue.key_column = null;
    definition.limits.claim_rows = 256;
    definition.limits.active_leases = 512;
    var declared = try s.LogDeclaration.prepare(t.allocator, definition);
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{};
    var configured = options;
    configured.clock = clock.source();
    configured.batch_bytes = 128 * 1024;
    configured.tail.slot_bytes = configured.batch_bytes;
    configured.tail.resident_bytes = configured.batch_bytes * 2;
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var fault: Fault = .{ .underlying = wal.log() };
    var owner = try Queue.open(t.allocator, fault.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [128 * 1024]u8 = undefined;
    for (2..4) |id| {
        var encoder = try s.LogBatch.Encoder.init(declared.definition.schema, operation(id), .queue, 256, &bytes);
        for (0..256) |_| try encoder.append(.{ .cells = &.{ .{ .value = .{ .atom = .{ .bytes = "key" } } }, .{ .value = .{ .atom = .{ .bytes = "payload" } } } } });
        const payload = try encoder.finish();
        _ = try owner.enqueue(initial.declared, .{ .target = initial.target(), .operation = operation(id), .kind = .queue, .producer = null, .rows = 256, .payload = s.LogBatch.content(payload) }, payload, policy.guard());
    }
    try t.expectEqual(@as(u64, 2), owner.owner.root.queue.?.eligible.pending_chunks);
    // Freeze visibility work while these entries are still available. Claims
    // change the live item/bitmap basis while that merge retains its own basis.
    while (owner.owner.root.queue.?.eligible.work == null) try t.expect(try owner.scheduleMaintenanceUnit(initial.declared, 17, policy.guard()));
    var claimed: [2]q.ClaimReceipt = undefined;
    for (&claimed, 4..) |*receipt, id| {
        const prior_puts = objects.puts;
        receipt.* = try owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(id), .maximum = 256, .lease_ms = 100, .predicate = null }, policy.guard());
        try t.expectEqual(@as(u32, 256), receipt.rows);
        try t.expectEqual(prior_puts, objects.puts);
    }
    try t.expectEqual(@as(u64, 2), owner.owner.root.queue.?.deadlines.pending_chunks);
    const old_first = try selectedLease(owner.owner.objects, claimed[0], 0);
    const old_second = try selectedLease(owner.owner.objects, claimed[0], 1);
    _ = try owner.settle(initial.declared, .{ .operation = operation(6), .lease = old_first, .action = .{ .nack = .{ .visible_ms = 300 } } }, policy.guard());
    _ = try owner.settle(initial.declared, .{ .operation = operation(7), .lease = old_second, .action = .ack }, policy.guard());
    var both = false;
    for (0..16) |_| {
        try t.expect(try owner.scheduleMaintenanceUnit(initial.declared, 17, policy.guard()));
        const state = owner.owner.root.queue.?;
        if (state.eligible.work != null and state.deadlines.work != null and state.eligible.work.?.merge.output.rows > 0 and state.deadlines.work.?.merge.output.rows > 0) {
            both = true;
            break;
        }
    }
    try t.expect(both);
    // Two nonempty unfinished merges, including their frozen roots and output
    // directories, fit the unchanged LOGPART1 metadata budget on every write.
    const before = owner.owner.root;
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.scheduleMaintenanceUnit(initial.declared, 17, policy.guard()));
    try t.expectEqualDeep(before, owner.owner.root);
    try t.expectEqual(before.next_lsn, try wal.log().tail(initial.partition));
    policy.deny_at = std.math.maxInt(usize);
    fault.lose_reply = true;
    try t.expectError(error.LogAppendUncertain, owner.scheduleMaintenanceUnit(initial.declared, 17, policy.guard()));
    try t.expectError(error.LogRecoveryRequired, owner.observe(initial.declared, policy.guard()));
    const puts = objects.puts;
    try t.expect((try owner.recoverStep(policy.guard(), 1)).complete);
    try t.expectEqual(puts, objects.puts);
    const accepted = owner.owner.root;
    try owner.deinit();
    wal.deinit();
    objects.deinit();
    wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    fault.underlying = wal.log();
    policy.epoch += 1;
    owner = try Queue.open(t.allocator, fault.log(), objects.objectStore(), initial, policy.guard(), configured);
    while (!(try owner.recoverStep(policy.guard(), 1)).complete) {}
    try t.expectEqual(@as(u64, 0), objects.puts);
    try t.expectEqualDeep(accepted, owner.owner.root);
    definition.revision = 2;
    definition.retired = true;
    var retired = try s.LogDeclaration.prepare(t.allocator, definition);
    defer retired.deinit();
    const current = try s.LogDeclaration.stage(objects.objectStore(), &retired);
    clock.value = null; // Physical timer cleanup needs no lease-time decision.
    var units: usize = 0;
    while (try owner.scheduleMaintenanceUnit(current, 17, policy.guard())) : (units += 1) {
        if (units > 512) return error.FixtureBudget;
    }
    try t.expect(units > 50);
    const stable = owner.owner.root;
    const state = stable.queue.?;
    try t.expect(state.eligible.work == null and state.deadlines.work == null);
    try t.expectEqual(@as(u64, 0), state.eligible.pending_chunks + state.deadlines.pending_chunks);
    try t.expectEqual(@as(u64, 1), state.scheduled);
    try t.expectEqual(@as(u64, 510), state.active);
    try t.expectEqual(@as(u64, 0), state.eligible.level_count);
    try t.expect(state.deadlines.level_count > 0);
    const idle_puts = objects.puts;
    for (0..3) |_| try t.expect(!try owner.scheduleMaintenanceUnit(current, 17, policy.guard()));
    try t.expectEqual(idle_puts, objects.puts);
    try t.expectEqualDeep(stable, owner.owner.root);
    var bitmap: s.BitmapDirectory = undefined;
    const queue = index(&owner, &bitmap);
    try t.expect(try queue.firstEligible(state, 299) == null);
    try t.expectEqual(@as(u64, 0), (try queue.firstEligible(state, 300)).?.offset);
    try t.expectEqual(@as(u64, 2), (try queue.deadlineAfter(state, null)).?.offset);
    for (claimed) |receipt| try t.expectEqualDeep(receipt, (try owner.operation(receipt.claim.operation, policy.guard())).?.outcome.claim.receipt);
    const cut = stable.position();
    while (!(try owner.flush(cut, policy.guard())).complete) {}
    while (!(try owner.archive(cut, .{ .frames = 8 }, policy.guard())).complete) {}
    _ = try owner.checkpoint(cut, policy.guard());
    _ = try owner.trimArchived(policy.guard());
    try owner.deinit();
    owner = try Queue.open(t.allocator, fault.log(), objects.objectStore(), initial, policy.guard(), configured);
    try t.expect((try owner.recoverStep(policy.guard(), 1)).complete);
    try t.expectEqualDeep(state, owner.owner.root.queue.?);
    var page = try owner.readClaimPage(current, .{ .receipt = claimed[0], .next = 0 }, .{ .rows = 2, .encoded_bytes = 8192 }, t.allocator, policy.guard());
    defer page.deinit();
    try t.expectEqual(@as(usize, 2), page.rows().len);
    try t.expectEqual(p.QueueRead.State.available, page.rows()[0].lease.state);
    try t.expectEqual(p.QueueRead.State.acked, page.rows()[1].lease.state);
}

test "queue partition replay cannot replace a missing accepted item page with its derivation" {
    for ([_]usize{ 1, 16 }) |resident_pages| {
        for ([_]bool{ false, true }) |use_checkpoint| {
            var tmp = t.tmpDir(.{});
            defer tmp.cleanup();
            var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
            defer wal.deinit();
            var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
            defer objects.deinit();
            var declared = try declaration();
            defer declared.deinit();
            var policy: Policy = .{};
            const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
            var configured = options;
            configured.resident_pages = resident_pages;
            var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
            defer owner.deinit() catch unreachable;
            _ = try owner.recoverStep(policy.guard(), 1);
            var buffer: [8192]u8 = undefined;
            const first = try request(&declared, 2, &buffer);
            _ = try owner.enqueue(initial.declared, first.append, first.payload, policy.guard());
            const missing = owner.owner.root.queue.?.items.?;
            var name: [96]u8 = undefined;
            const object_key = try s.TreeStore.key(missing.location, &name);
            try t.expect((try objects.objectStore().head(object_key)) == null);
            if (use_checkpoint) {
                _ = try owner.checkpoint(owner.owner.root.position(), policy.guard());
            } else {
                while (!(try owner.flush(owner.owner.root.position(), policy.guard())).complete) {}
            }
            const accepted = owner.owner.root;
            const metadata = (try objects.objectStore().head(object_key)).?;
            const saved = try t.allocator.alloc(u8, @intCast(metadata.size));
            defer t.allocator.free(saved);
            _ = try objects.objectStore().getRange(object_key, 0, @intCast(metadata.size), saved);
            try owner.deinit();
            try objects.objectStore().delete(object_key);
            owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
            const puts = objects.puts;
            try t.expectError(error.MissingDataIndexObject, owner.recoverStep(policy.guard(), 16));
            try t.expect(!owner.owner.ready);
            try t.expectEqual(puts, objects.puts);
            // Restore the same accepted bytes, then prove this same WAL is valid.
            try owner.deinit();
            _ = try objects.objectStore().putImmutable(object_key, saved, metadata.sha256);
            owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
            try t.expect((try owner.recoverStep(policy.guard(), 16)).complete);
            try t.expectEqualDeep(accepted, owner.owner.root);
        }
    }
}

test "queue partition publishes payload FIFO and producer outcome together through lost replies and disk restart" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var fault: Fault = .{ .underlying = wal.log(), .lose_reply = true };
    var owner = try Queue.open(t.allocator, fault.log(), objects.objectStore(), initial, policy.guard(), options);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var buffer: [8192]u8 = undefined;
    const first = try request(&declared, 2, &buffer);
    try t.expectError(error.LogAppendUncertain, owner.enqueue(initial.declared, first.append, first.payload, policy.guard()));
    try t.expectError(error.LogRecoveryRequired, owner.operation(operation(2), policy.guard()));
    const puts = objects.puts;
    try t.expect((try owner.recoverStep(policy.guard(), 1)).complete);
    try t.expectEqual(puts, objects.puts);
    const original = try owner.enqueue(initial.declared, first.append, first.payload, policy.guard());
    try t.expectEqual(@as(u64, 2), original.accepted.next_lsn);
    for (3..14) |id| {
        const next = try request(&declared, id, &buffer);
        _ = try owner.enqueue(initial.declared, next.append, next.payload, policy.guard());
    }
    const before = owner.owner.root;
    try t.expectEqual(@as(u64, 36), before.next_offset);
    try t.expectEqual(@as(u64, 2), before.queue.?.scheduled);
    try owner.deinit();
    wal.deinit();
    objects.deinit();
    wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    policy.epoch = 2;
    owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), options);
    var steps: usize = 0;
    while (true) {
        const recovered = try owner.recoverStep(policy.guard(), 1);
        try t.expectEqual(@as(u16, 1), recovered.examined);
        steps += 1;
        if (recovered.complete) break;
        try t.expectError(error.LogRecoveryRequired, owner.observe(initial.declared, policy.guard()));
    }
    try t.expectEqual(@as(usize, 12), steps);
    try t.expectEqual(@as(u64, 0), objects.puts);
    try t.expectEqual(@as(u64, 0), wal.appends);
    try t.expectEqualDeep(before, owner.owner.root);
    try t.expectEqualDeep(original, (try owner.operation(operation(2), policy.guard())).?.outcome.append);
    var bitmap: s.BitmapDirectory = undefined;
    const queue = index(&owner, &bitmap);
    try t.expectEqual(@as(u64, 1), (try queue.firstEligible(before.queue.?, 999)).?.offset);
    for (0..36) |offset| {
        const item = try queue.item(before.queue.?, offset);
        try t.expectEqual(s.Tack.State.available, try queue.state(before.queue.?, item));
    }
    // Storage-level payload access only: Queue's public wrapper has no consume
    // or unleased payload-read operation.
    var payload = (try owner.owner.readBatch(initial.declared, 0, policy.guard())).?;
    try t.expectEqualDeep(original, payload.receipt);
    const retry = try request(&declared, 2, &buffer);
    try t.expectEqualSlices(u8, retry.payload, try payload.payload.bytes());
    payload.deinit();
    try t.expectEqualDeep(original, try owner.enqueue(initial.declared, retry.append, retry.payload, policy.guard()));
    const cut = before.position();
    while (!(try owner.flush(cut, policy.guard())).complete) {}
    while (!(try owner.archive(cut, .{ .frames = 2 }, policy.guard())).complete) {}
    _ = try owner.checkpoint(cut, policy.guard());
    try t.expectEqual(cut.next_lsn, try owner.trimArchived(policy.guard()));
    try owner.deinit();
    wal.deinit();
    objects.deinit();
    wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    policy.epoch = 3;
    owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), options);
    try t.expect((try owner.recoverStep(policy.guard(), 1)).complete);
    try t.expectEqualDeep(before.queue, owner.owner.root.queue);
    payload = (try owner.owner.readBatch(initial.declared, 0, policy.guard())).?;
    try t.expectEqualSlices(u8, retry.payload, try payload.payload.bytes());
    payload.deinit();
    try t.expectEqual(@as(u64, 0), objects.puts);
    try t.expectEqualDeep(original, try owner.enqueue(initial.declared, retry.append, retry.payload, policy.guard()));
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.operation(operation(2), policy.guard()));
}

test "queue partition rejects budget pressure and revoked publication without accepting staged roots" {
    var wal = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var small = options;
    small.queue_candidate_objects = 1;
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), small);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    const before = owner.owner.root;
    var buffer: [8192]u8 = undefined;
    const next = try request(&declared, 2, &buffer);
    const puts = objects.puts;
    try t.expectError(error.CandidateObjectBudgetExceeded, owner.enqueue(initial.declared, next.append, next.payload, policy.guard()));
    try t.expectEqual(puts, objects.puts);
    try t.expectEqualDeep(before, owner.owner.root);
    try t.expectEqual(@as(u64, 1), try wal.log().tail(91));
    try owner.deinit();
    owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), options);
    _ = try owner.recoverStep(policy.guard(), 1);
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.enqueue(initial.declared, next.append, next.payload, policy.guard()));
    try t.expectEqualDeep(before, owner.owner.root);
    try t.expectEqual(@as(u64, 1), try wal.log().tail(91));
    policy.deny_at = std.math.maxInt(usize);
    const accepted = try owner.enqueue(initial.declared, next.append, next.payload, policy.guard());
    try t.expectEqual(@as(u64, 2), accepted.accepted.next_lsn);
}

test "queue partition replay rejects a valid envelope with altered scheduling state" {
    var wal = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), options);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var buffer: [8192]u8 = undefined;
    const next = try request(&declared, 2, &buffer);
    _ = try owner.enqueue(initial.declared, next.append, next.payload, policy.guard());
    var batch = try wal.log().read(t.allocator, 91, 1, 1);
    defer batch.deinit();
    const decoded = try s.LogPartitionRecord.decode(t.allocator, batch.frames[0], 91, 1);
    var record = decoded.record;
    record.root.queue.?.scheduled -= 1;
    // Both roots are structurally valid and all referenced objects still exist.
    // Full deterministic reconstruction must reject the false accepted count.
    try record.validate(1);
    var encoded: [65536]u8 = undefined;
    const forged = try s.LogPartitionRecord.encode(record, decoded.payload, &encoded);
    var other = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer other.deinit();
    const same = try initialize(other.log(), objects.objectStore(), &policy, &declared);
    try t.expectEqualDeep(initial, same);
    _ = try other.log().append(91, 1, 1, 1, .row_delta, forged);
    var recovered = try Queue.open(t.allocator, other.log(), objects.objectStore(), initial, policy.guard(), options);
    defer recovered.deinit() catch unreachable;
    const puts = objects.puts;
    try t.expectError(error.InvalidLogHistory, recovered.recoverStep(policy.guard(), 1));
    try t.expectEqual(puts, objects.puts);
    try t.expectEqual(@as(u64, 0), recovered.owner.root.next_offset);
    try t.expectError(error.LogRecoveryRequired, recovered.observe(initial.declared, policy.guard()));
    // A physical scheduling record also requires exact reconstruction. A
    // syntactically valid sweep digest cannot substitute another frozen basis.
    try t.expect(try owner.scheduleMaintenanceUnit(initial.declared, 17, policy.guard()));
    var maintenance = try wal.log().read(t.allocator, 91, 2, 1);
    defer maintenance.deinit();
    record = (try s.LogPartitionRecord.decode(t.allocator, maintenance.frames[0], 91, 2)).record;
    try t.expect(record.action == .queue_schedule);
    record.root.queue.?.eligible.sweep.?.epoch[0] ^= 1;
    try record.validate(2);
    const altered = try s.LogPartitionRecord.encode(record, &.{}, &encoded);
    try recovered.deinit();
    other.deinit();
    other = s.LocalWal.LocalWal.initMemory(t.allocator);
    _ = try initialize(other.log(), objects.objectStore(), &policy, &declared);
    _ = try other.log().append(91, 1, 1, 1, .row_delta, batch.frames[0].payload);
    _ = try other.log().append(91, 2, 1, 1, .manifest_checkpoint, altered);
    recovered = try Queue.open(t.allocator, other.log(), objects.objectStore(), initial, policy.guard(), options);
    const before_replay = objects.puts;
    try t.expect(!(try recovered.recoverStep(policy.guard(), 1)).complete);
    const accepted = recovered.owner.root;
    try t.expectError(error.InvalidLogHistory, recovered.recoverStep(policy.guard(), 1));
    try t.expectEqual(before_replay, objects.puts);
    try t.expectEqualDeep(accepted, recovered.owner.root);
    try t.expectError(error.LogRecoveryRequired, recovered.observe(initial.declared, policy.guard()));
}

test "queue partition original claim selections and empty outcomes survive expiry and disk recovery" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var base = try declaration();
    defer base.deinit();
    var definition = base.definition;
    definition.limits.timer_steps = 1;
    var declared = try s.LogDeclaration.prepare(t.allocator, definition);
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{};
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var fault: Fault = .{ .underlying = wal.log() };
    var configured = options;
    configured.clock = clock.source();
    configured.queue_visibility_rows = 1;
    var allocations: f.memory.AllocationProbe = .{ .parent = t.allocator };
    defer t.expectEqual(@as(usize, 0), allocations.live_bytes) catch unreachable;
    var owner = try Queue.open(allocations.allocator(), fault.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    const appended = try request(&declared, 2, &bytes);
    _ = try owner.enqueue(initial.declared, appended.append, appended.payload, policy.guard());
    // An observed cut with two due heads exceeds the resident prefix. Reading
    // beyond that prefix must still find the other key through its durable index.
    var visibility_bitmap: s.BitmapDirectory = undefined;
    var visibility_index = index(&owner, &visibility_bitmap);
    visibility_index.visibility = &owner.owner.queue_visibility;
    try visibility_index.prepareVisibility(owner.owner.root.queue.?, 1000, 1);
    const first_due = (try visibility_index.firstEligible(owner.owner.root.queue.?, 1000)).?;
    try t.expectEqual(@as(u64, 1), first_due.offset);
    try t.expectEqual(@as(u64, 0), (try visibility_index.eligibleAfter(owner.owner.root.queue.?, try s.QueueIndex.timedKey(first_due.visible_ms, first_due.offset), 1000)).?.offset);
    const claim: q.Claim = .{ .target = initial.target(), .operation = operation(3), .maximum = 2, .lease_ms = 100, .predicate = null };
    fault.lose_reply = true;
    try t.expectError(error.LogAppendUncertain, owner.claim(initial.declared, claim, policy.guard()));
    try t.expectError(error.LogRecoveryRequired, owner.claim(initial.declared, claim, policy.guard()));
    const puts = objects.puts;
    try t.expect((try owner.recoverStep(policy.guard(), 1)).complete);
    try t.expectEqual(puts, objects.puts);
    const original = try owner.claim(initial.declared, claim, policy.guard());
    try t.expectEqual(@as(u32, 1), original.rows);
    var selection_buffer: [s.QueueSelection.max_bytes]u8 = undefined;
    var view = try s.QueueSelection.load(t.allocator, owner.owner.objects, original.leases.?, &selection_buffer);
    try view.requireReceipt(original);
    try t.expectEqual(@as(u64, 1), (try view.lease(0)).offset);
    try t.expectEqual(@as(u64, 200), (try view.lease(0)).expires_ms);
    var empty_request = claim;
    empty_request.operation = operation(4);
    const empty = try owner.claim(initial.declared, empty_request, policy.guard());
    try t.expect(empty.rows == 0 and empty.leases == null);
    // This prefix contains the future head. Warm visibility checks allocate no
    // backing memory and read no objects; they do not publish a claim.
    const idle_reads = objects.range_reads;
    allocations.begin(true);
    for (0..20) |_| {
        try visibility_index.prepareVisibility(owner.owner.root.queue.?, 100, 1);
        try t.expect(try visibility_index.firstEligible(owner.owner.root.queue.?, 100) == null);
    }
    try allocations.verify();
    allocations.begin(false);
    try t.expectEqual(idle_reads, objects.range_reads);
    clock.value = .exact(1000);
    try visibility_index.prepareVisibility(owner.owner.root.queue.?, 1000, 1);
    try t.expect(owner.owner.queue_visibility.observed_ms == null); // Cascade is incomplete.
    try t.expectEqual(@as(u64, 0), (try visibility_index.firstEligible(owner.owner.root.queue.?, 1000)).?.offset);
    try t.expectEqualDeep(empty, try owner.claim(initial.declared, empty_request, policy.guard()));
    try t.expectEqualDeep(original, try owner.claim(initial.declared, claim, policy.guard()));
    var fresh = claim;
    fresh.operation = operation(5);
    const alpha = try owner.claim(initial.declared, fresh, policy.guard());
    try t.expectEqual(@as(u32, 1), alpha.rows);
    view = try s.QueueSelection.load(t.allocator, owner.owner.objects, alpha.leases.?, &selection_buffer);
    try t.expectEqual(@as(u64, 0), (try view.lease(0)).offset);
    const root = owner.owner.root;
    try t.expectEqual(@as(u64, 2), root.queue.?.active);
    try t.expectEqual(@as(u64, 0), root.queue.?.scheduled);
    try owner.deinit();
    wal.deinit();
    objects.deinit();
    wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    policy.epoch = 2;
    clock.value = null;
    owner = try Queue.open(allocations.allocator(), wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    while (!(try owner.recoverStep(policy.guard(), 1)).complete) {}
    try t.expectEqualDeep(root, owner.owner.root);
    try t.expectEqual(@as(u64, 0), objects.puts);
    try t.expectEqualDeep(original, try owner.claim(initial.declared, claim, policy.guard()));
    try t.expectEqualDeep(empty, try owner.claim(initial.declared, empty_request, policy.guard()));
    var bitmap: s.BitmapDirectory = undefined;
    const queue = index(&owner, &bitmap);
    try t.expectEqual(@as(u64, 1), (try queue.firstExpired(root.queue.?, 1000)).?.offset);
    try t.expectEqual(s.Tack.State.available, try queue.state(root.queue.?, try queue.item(root.queue.?, 2)));
    fresh.operation = operation(6);
    try t.expectError(error.QueueTimeUnavailable, owner.claim(initial.declared, fresh, policy.guard()));
    var changed = claim;
    changed.maximum = 1;
    try t.expectError(error.QueueClaimConflict, owner.claim(initial.declared, changed, policy.guard()));
}

test "queue partition claim time and capacity refusals cannot publish empty success" {
    var wal = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var base = try declaration();
    defer base.deinit();
    var limited = base.definition;
    limited.limits.active_leases = 1;
    limited.limits.claim_rows = 1;
    var declared = try s.LogDeclaration.prepare(t.allocator, limited);
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{};
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    const appended = try request(&declared, 2, &bytes);
    _ = try owner.enqueue(initial.declared, appended.append, appended.payload, policy.guard());
    const before = owner.owner.root;
    var claim: q.Claim = .{ .target = initial.target(), .operation = operation(3), .maximum = 1, .lease_ms = 100, .predicate = null };
    clock.change = true;
    try t.expectError(error.QueueTimeUnavailable, owner.claim(initial.declared, claim, policy.guard()));
    try t.expectEqualDeep(before, owner.owner.root);
    try t.expectEqual(before.next_lsn, try wal.log().tail(91));
    clock.value = .exact(100);
    clock.after = .{ .earliest_ms = 199, .latest_ms = 200 };
    clock.change = true;
    try t.expectError(error.QueueTimeUnavailable, owner.claim(initial.declared, claim, policy.guard()));
    try t.expectEqualDeep(before, owner.owner.root);
    clock.value = .exact(100);
    clock.after = .exact(200);
    clock.change = true;
    try t.expectError(error.QueueLeaseExpired, owner.claim(initial.declared, claim, policy.guard()));
    try t.expectEqualDeep(before, owner.owner.root);
    clock.value = .exact(100);
    var competing = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer competing.deinit() catch unreachable;
    _ = try competing.recoverStep(policy.guard(), 1);
    _ = try owner.claim(initial.declared, claim, policy.guard());
    clock.value = .exact(1000);
    claim.operation = operation(4);
    try t.expectError(error.LogRecoveryRequired, competing.claim(initial.declared, claim, policy.guard()));
    try t.expect((try competing.recoverStep(policy.guard(), 1)).complete);
    const acquired = owner.owner.root;
    try t.expectEqualDeep(acquired, competing.owner.root);
    try t.expectError(error.QueueLeaseCapacityExceeded, owner.claim(initial.declared, claim, policy.guard()));
    try t.expectEqualDeep(acquired, owner.owner.root);
    try t.expect(try owner.operation(claim.operation, policy.guard()) == null);
    clock.value = .exact(99);
    try t.expectError(error.LogTimeRegression, owner.claim(initial.declared, claim, policy.guard()));
}

test "queue partition wait readiness cannot publish an empty claim when clock uncertainty widens" {
    var wal = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{};
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    const cells = [_]f.Types.Values.Cell{ .{ .value = .{ .atom = .{ .bytes = "entity" } } }, .{ .value = .{ .atom = .{ .bytes = "payload" } } } };
    const payload = try s.LogBatch.encode(declared.definition.schema, operation(2), .queue, &.{.{ .cells = &cells, .visible_ms = 200 }}, &bytes);
    _ = try owner.enqueue(initial.declared, .{ .target = initial.target(), .operation = operation(2), .kind = .queue, .producer = null, .rows = 1, .payload = s.LogBatch.content(payload) }, payload, policy.guard());
    const claim: q.Claim = .{ .target = initial.target(), .operation = operation(3), .maximum = 1, .lease_ms = 100, .predicate = null };
    const before = owner.owner.root;
    clock.value = .exact(200);
    try t.expect((try owner.claimReadiness(initial.declared, claim, policy.guard())).available);
    clock.value = .{ .earliest_ms = 199, .latest_ms = 201 };
    try t.expectError(error.QueueNotEligible, owner.claimNonempty(initial.declared, claim, policy.guard()));
    try t.expectEqualDeep(before, owner.owner.root);
    try t.expectEqual(before.next_lsn, try wal.log().tail(91));
    try t.expect(try owner.operation(claim.operation, policy.guard()) == null);
    const pending = try owner.claimReadiness(initial.declared, claim, policy.guard());
    try t.expect(!pending.available);
    try t.expectEqual(@as(?u64, 1), pending.wake_after_ms);
    clock.value = .exact(201);
    const accepted = try owner.claimNonempty(initial.declared, claim, policy.guard());
    try t.expectEqual(@as(u32, 1), accepted.rows);
    clock.value = null;
    try t.expectEqualDeep(accepted, try owner.claimNonempty(initial.declared, claim, policy.guard()));
}

test "queue partition replay refuses a canonical claim selecting an ineligible FIFO successor" {
    var wal = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{};
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    const appended = try request(&declared, 2, &bytes);
    _ = try owner.enqueue(initial.declared, appended.append, appended.payload, policy.guard());
    const claim: q.Claim = .{ .target = initial.target(), .operation = operation(3), .maximum = 2, .lease_ms = 100, .predicate = null };
    const receipt = try owner.claim(initial.declared, claim, policy.guard());
    var selection_buffer: [s.QueueSelection.max_bytes]u8 = undefined;
    const selection = try s.QueueSelection.load(t.allocator, owner.owner.objects, receipt.leases.?, &selection_buffer);
    var lease = try selection.lease(0);
    lease.offset = 2;
    var false_buffer: [s.QueueSelection.max_bytes]u8 = undefined;
    const false_bytes = try s.QueueSelection.encode(selection.metadata, &.{lease}, &false_buffer);
    const false_selection = s.LogBatch.content(false_bytes);
    var frames = try wal.log().read(t.allocator, 91, 1, 2);
    defer frames.deinit();
    var record = (try s.LogPartitionRecord.decode(t.allocator, frames.frames[1], 91, 2)).record;
    record.action.operation.outcome.claim.receipt.leases = false_selection;
    var buffer: [65536]u8 = undefined;
    try t.expectError(error.InvalidQueueSelection, s.LogPartitionRecord.encode(record, &.{}, &buffer));
    const encoded = try s.LogPartitionRecord.encode(record, false_bytes, &buffer);
    var other = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer other.deinit();
    _ = try initialize(other.log(), objects.objectStore(), &policy, &declared);
    _ = try other.log().append(91, 1, 1, 1, .row_delta, frames.frames[0].payload);
    _ = try other.log().append(91, 2, 1, 1, .manifest_checkpoint, encoded);
    var recovered = try Queue.open(t.allocator, other.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer recovered.deinit() catch unreachable;
    const puts = objects.puts;
    try t.expect(!(try recovered.recoverStep(policy.guard(), 1)).complete);
    try t.expectError(error.InvalidLogHistory, recovered.recoverStep(policy.guard(), 1));
    try t.expectEqual(@as(u64, 0), recovered.owner.root.queue.?.active);
    try t.expectEqual(puts, objects.puts);
}

test "queue partition fenced ACK NACK and renewal recover original outcomes after expiry and retirement" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{ .value = .exact(1000) };
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var fault: Fault = .{ .underlying = wal.log() };
    var owner = try Queue.open(t.allocator, fault.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    const appended = try request(&declared, 2, &bytes);
    _ = try owner.enqueue(initial.declared, appended.append, appended.payload, policy.guard());
    var claim: q.Claim = .{ .target = initial.target(), .operation = operation(3), .maximum = 2, .lease_ms = 100, .predicate = null };
    const claimed = try owner.claim(initial.declared, claim, policy.guard());
    const old_alpha = try selectedLease(owner.owner.objects, claimed, 0);
    const beta = try selectedLease(owner.owner.objects, claimed, 1);
    clock.value = .exact(1010);
    const renewal: q.Settlement = .{ .operation = operation(4), .lease = old_alpha, .action = .{ .extend = .{ .expires_ms = 1200 } } };
    fault.lose_reply = true;
    try t.expectError(error.LogAppendUncertain, owner.settle(initial.declared, renewal, policy.guard()));
    const puts = objects.puts;
    try t.expect((try owner.recoverStep(policy.guard(), 1)).complete);
    try t.expectEqual(puts, objects.puts);
    const renewed = try owner.settle(initial.declared, renewal, policy.guard());
    const cut = owner.owner.root.position();
    while (!(try owner.flush(cut, policy.guard())).complete) {}
    try owner.deinit();
    owner = try Queue.open(t.allocator, fault.log(), objects.objectStore(), initial, policy.guard(), configured);
    while (!(try owner.recoverStep(policy.guard(), 1)).complete) {}
    clock.value = .exact(1011);
    var ack: q.Settlement = .{ .operation = operation(5), .lease = old_alpha, .action = .ack };
    try t.expectError(error.QueueLeaseFenced, owner.settle(initial.declared, ack, policy.guard()));
    ack.lease.expires_ms = 1200;
    fault.lose_reply = true;
    try t.expectError(error.LogAppendUncertain, owner.settle(initial.declared, ack, policy.guard()));
    try t.expect((try owner.recoverStep(policy.guard(), 1)).complete);
    const acked = try owner.settle(initial.declared, ack, policy.guard());
    try t.expectEqual(@as(u64, 1), owner.owner.root.queue.?.terminal);
    clock.value = .exact(1013);
    const nack: q.Settlement = .{ .operation = operation(6), .lease = beta, .action = .{ .nack = .{ .visible_ms = 0 } } };
    const nacked = try owner.settle(initial.declared, nack, policy.guard());
    claim.operation = operation(7);
    const successor = try owner.claim(initial.declared, claim, policy.guard());
    const next_alpha = try selectedLease(owner.owner.objects, successor, 0);
    try t.expectEqual(@as(u64, 2), next_alpha.offset);
    try t.expectEqual(@as(u32, 1), successor.rows);
    clock.value = .exact(1014);
    claim.operation = operation(8);
    const retried = try owner.claim(initial.declared, claim, policy.guard());
    const next_beta = try selectedLease(owner.owner.objects, retried, 0);
    try t.expect(next_beta.offset == beta.offset and next_beta.epoch == 2 and next_beta.attempt == 2);
    const stale: q.Settlement = .{ .operation = operation(9), .lease = beta, .action = .ack };
    try t.expectError(error.QueueLeaseFenced, owner.settle(initial.declared, stale, policy.guard()));
    var retired_definition = declared.definition;
    retired_definition.revision = 2;
    retired_definition.retired = true;
    var retired = try s.LogDeclaration.prepare(t.allocator, retired_definition);
    defer retired.deinit();
    const current = try s.LogDeclaration.stage(objects.objectStore(), &retired);
    clock.value = .exact(1015);
    const closing: q.Settlement = .{ .operation = operation(9), .lease = next_alpha, .action = .ack };
    const closed = try owner.settle(current, closing, policy.guard());
    try t.expectEqual(@as(u64, 2), owner.owner.root.queue.?.terminal);
    claim.operation = operation(10);
    try t.expectError(error.LogDeclarationConflict, owner.claim(current, claim, policy.guard()));
    clock.value = .exact(next_beta.expires_ms);
    const expired: q.Settlement = .{ .operation = operation(10), .lease = next_beta, .action = .ack };
    try t.expectError(error.QueueLeaseExpired, owner.settle(current, expired, policy.guard()));
    const root = owner.owner.root;
    try owner.deinit();
    wal.deinit();
    objects.deinit();
    wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    clock.value = null;
    policy.epoch = 2;
    owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    while (!(try owner.recoverStep(policy.guard(), 1)).complete) {}
    try t.expectEqualDeep(root, owner.owner.root);
    try t.expectEqual(@as(u64, 0), objects.puts);
    try t.expectEqualDeep(renewed, try owner.settle(current, renewal, policy.guard()));
    try t.expectEqualDeep(acked, try owner.settle(current, ack, policy.guard()));
    try t.expectEqualDeep(nacked, try owner.settle(current, nack, policy.guard()));
    try t.expectEqualDeep(closed, try owner.settle(current, closing, policy.guard()));
    var recovered_page = try owner.readClaimPage(current, .{ .receipt = claimed, .next = 0 }, .{}, t.allocator, policy.guard());
    defer recovered_page.deinit();
    try t.expect(recovered_page.cursor.complete() and recovered_page.rows().len == 2);
    try t.expect(recovered_page.basis.time == null);
    try t.expectEqual(p.QueueRead.State.acked, recovered_page.rows()[0].lease.state);
    try t.expectEqual(p.QueueRead.Liveness.fenced, recovered_page.rows()[1].lease.liveness);
    try t.expectEqual(@as(u64, 2), recovered_page.rows()[1].lease.epoch);
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.settle(current, closing, policy.guard()));
}

test "queue partition settlement rechecks time at publication and keeps exhausted heads blocked" {
    var wal = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var base = try declaration();
    defer base.deinit();
    var definition = base.definition;
    definition.configuration.policy.queue.maximum_attempts = 1;
    var declared = try s.LogDeclaration.prepare(t.allocator, definition);
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{ .value = .exact(1000) };
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    const appended = try request(&declared, 2, &bytes);
    _ = try owner.enqueue(initial.declared, appended.append, appended.payload, policy.guard());
    const claimed = try owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(3), .maximum = 2, .lease_ms = 100, .predicate = null }, policy.guard());
    const alpha = try selectedLease(owner.owner.objects, claimed, 0);
    const nack: q.Settlement = .{ .operation = operation(4), .lease = alpha, .action = .{ .nack = .{ .visible_ms = 0 } } };
    const before = owner.owner.root;
    clock.value = .exact(1099);
    clock.after = .{ .earliest_ms = 1099, .latest_ms = 1100 };
    clock.change = true;
    try t.expectError(error.QueueTimeUnavailable, owner.settle(initial.declared, nack, policy.guard()));
    try t.expectEqualDeep(before, owner.owner.root);
    clock.value = .exact(1099);
    clock.after = .exact(1100);
    clock.change = true;
    try t.expectError(error.QueueLeaseExpired, owner.settle(initial.declared, nack, policy.guard()));
    try t.expectEqualDeep(before, owner.owner.root);
    clock.value = .exact(1099);
    _ = try owner.settle(initial.declared, nack, policy.guard());
    try t.expectEqual(@as(u64, 1), owner.owner.root.queue.?.blocked);
    try t.expectEqual(@as(u64, 0), owner.owner.root.queue.?.terminal);
    var bitmap: s.BitmapDirectory = undefined;
    const queue = index(&owner, &bitmap);
    const item = try queue.item(owner.owner.root.queue.?, 0);
    try t.expectEqual(s.Tack.State.available, try queue.state(owner.owner.root.queue.?, item));
    try t.expect(item.blocked == .exhausted);
    try t.expect(try queue.firstEligible(owner.owner.root.queue.?, 100000) == null);
}

test "queue partition dead letter discovery bounds sweeps preserves recorded destinations and rechecks disclosure" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var base = try declaration();
    defer base.deinit();
    var definition = base.definition;
    var destination_definition = base.definition;
    destination_definition.object.object = 9;
    destination_definition.schema.object = 9;
    destination_definition.configuration.partitioning = .{ .count = 7, .key_column = 1, .hash = .sha256_64 };
    var destination_owned = try s.LogDeclaration.prepare(t.allocator, destination_definition);
    defer destination_owned.deinit();
    const destination = (try s.LogDeclaration.stage(objects.objectStore(), &destination_owned)).declaration.interpretation;
    definition.configuration.policy.queue.maximum_attempts = 1;
    definition.configuration.policy.queue.dead_letter = destination;
    var declared = try s.LogDeclaration.prepare(t.allocator, definition);
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{ .value = .exact(1000) };
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    const empty_counts = try owner.inspectQueue(initial.declared, null, policy.guard());
    try t.expectEqual(@as(u64, 0), empty_counts.cut.next);
    try t.expect(empty_counts.item == null);
    const empty = try owner.deadLetterNext(initial.declared, null, 1, policy.guard());
    try t.expect(empty.cursor.complete() and empty.candidate == null);
    try t.expectEqual(@as(u16, 0), empty.scanned);
    var bytes: [8192]u8 = undefined;
    const appended = try request(&declared, 2, &bytes);
    _ = try owner.enqueue(initial.declared, appended.append, appended.payload, policy.guard());
    const claim = try owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(3), .maximum = 2, .lease_ms = 100, .predicate = null }, policy.guard());
    const lease = try selectedLease(owner.owner.objects, claim, 0);
    try t.expectEqual(@as(u64, 0), lease.offset);
    const leased = try owner.inspectQueue(initial.declared, lease.offset, policy.guard());
    try t.expectEqual(lease.attempt, leased.item.?.attempts);
    try t.expectEqual(lease.epoch, leased.item.?.lease_epoch);
    try t.expectEqual(lease.expires_ms, leased.item.?.expires_ms.?);
    try t.expect(leased.active >= 1 and leased.item.?.state == .acquired);
    _ = try owner.settle(initial.declared, .{ .operation = operation(4), .lease = lease, .action = .{ .nack = .{ .visible_ms = 0 } } }, policy.guard());
    const blocked = try owner.inspectQueue(initial.declared, lease.offset, policy.guard());
    try t.expectEqual(@as(u64, 1), blocked.blocked);
    try t.expect(blocked.item.?.state == .available and blocked.item.?.expires_ms == null);
    try t.expectEqualDeep(destination, blocked.item.?.blocked.dead_letter);
    const first = try owner.deadLetterNext(initial.declared, null, 1, policy.guard());
    try t.expectEqual(@as(u16, 1), first.scanned);
    try t.expectEqual(@as(u64, 3), first.cursor.until);
    try t.expectEqual(@as(u64, 1), first.cursor.next);
    const found = first.candidate.?;
    try t.expectEqualDeep(destination, found.destination);
    try t.expectEqual(lease.epoch, found.source.lease_epoch);
    try t.expectEqual(lease.attempt, found.source.attempt);
    try t.expectEqual(@as(u64, 1000), found.source.not_before_ms);
    // Later appends extend live state, never this finite sweep.
    var later = try request(&declared, 5, &bytes);
    later.append.producer = null;
    _ = try owner.enqueue(initial.declared, later.append, later.payload, policy.guard());
    const before = owner.owner.root;
    clock.value = null;
    const destination_target: q.Partition = .{ .definition = p.Growth.current_definition, .interpretation = destination, .partition = 0 };
    const calls_before_work = policy.calls;
    const work = try owner.deadLetterWork(initial.declared, found, operation(6), destination_target, operation(7), &bytes, policy.guard());
    const work_checks = policy.calls - calls_before_work;
    try t.expect(work_checks >= 2);
    try t.expectEqualDeep(found.source, work.request.source.exhausted);
    try t.expectEqualDeep(destination_target, work.request.destination.target);
    _ = owner.owner.scratch.reset(.retain_capacity);
    // The expected source row and its original visibility are independent of
    // discovery. Encoding owns caller memory after all owner scratch is reset.
    const expected_cells = [_]f.Types.Values.Cell{ .{ .value = .{ .atom = .{ .bytes = "Alpha" } } }, .{ .value = .{ .atom = .{ .bytes = "payload" } } } };
    var expected_buffer: [8192]u8 = undefined;
    const expected_payload = try s.LogBatch.encode(destination_owned.definition.schema, operation(7), .queue, &.{.{ .cells = &expected_cells, .visible_ms = 1000 }}, &expected_buffer);
    try t.expectEqualSlices(u8, expected_payload, work.payload);
    try t.expectEqualDeep(s.LogBatch.content(expected_payload), work.request.destination.payload);
    const routed = try owner.deadLetterRoutedWork(initial.declared, found, operation(6), operation(7), &bytes, policy.guard());
    try t.expectEqualSlices(u8, expected_payload, routed.payload);
    var canonical_key: [256]u8 = undefined;
    const folded = try f.Collation.encodeSortKey(.{ .value = .{ .atom = .{ .bytes = "aLPHa" } } }, .utf8, .ascii_ci, &canonical_key);
    var route_digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(folded, &route_digest, .{});
    try t.expectEqual(@as(u32, @intCast(std.mem.readInt(u64, route_digest[0..8], .big) % 7)), routed.request.destination.target.partition);
    try t.expectEqualDeep(work.request.source, routed.request.source);
    var changed = found;
    changed.source.lease_epoch += 1;
    try t.expectError(error.QueueStateConflict, owner.deadLetterWork(initial.declared, changed, operation(6), destination_target, operation(7), &bytes, policy.guard()));
    changed = found;
    changed.source.not_before_ms += 1;
    try t.expectError(error.QueueStateConflict, owner.deadLetterWork(initial.declared, changed, operation(6), destination_target, operation(7), &bytes, policy.guard()));
    changed = found;
    changed.destination.digest[0] ^= 1;
    try t.expectError(error.InvalidTransactionTransfer, owner.deadLetterWork(initial.declared, changed, operation(6), destination_target, operation(7), &bytes, policy.guard()));
    try t.expectError(error.InvalidTransactionTransfer, owner.deadLetterWork(initial.declared, found, operation(7), destination_target, operation(7), &bytes, policy.guard()));
    policy.deny_at = policy.calls + work_checks;
    try t.expectError(error.PermissionDenied, owner.deadLetterWork(initial.declared, found, operation(6), destination_target, operation(7), &bytes, policy.guard()));
    policy.deny_at = std.math.maxInt(usize);
    const second = try owner.deadLetterNext(initial.declared, first.cursor, 1, policy.guard());
    try t.expect(second.candidate == null and !second.cursor.complete());
    const last = try owner.deadLetterNext(initial.declared, second.cursor, 1, policy.guard());
    try t.expect(last.candidate == null and last.cursor.complete());
    try t.expectEqual(@as(u64, 3), last.cursor.until);
    try t.expectEqual(@as(u64, 6), last.observed.next);
    const terminal = try owner.deadLetterNext(initial.declared, last.cursor, 1, policy.guard());
    try t.expect(terminal.cursor.complete() and terminal.candidate == null);
    try t.expectEqual(@as(u16, 0), terminal.scanned);
    try t.expectError(error.InvalidQueueTimerBudget, owner.deadLetterNext(initial.declared, null, 0, policy.guard()));
    var invalid = first.cursor;
    invalid.next = invalid.until + 1;
    try t.expectError(error.InvalidQueueCursor, owner.deadLetterNext(initial.declared, invalid, 1, policy.guard()));
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.inspectQueue(initial.declared, lease.offset, policy.guard()));
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.deadLetterNext(initial.declared, null, 1, policy.guard()));
    policy.deny_at = std.math.maxInt(usize);
    owner.owner.private_position = before.position();
    try t.expectError(error.PrivateLogWorkspace, owner.deadLetterNext(initial.declared, null, 1, policy.guard()));
    try t.expectError(error.PrivateLogWorkspace, owner.deadLetterWork(initial.declared, found, operation(6), destination_target, operation(7), &bytes, policy.guard()));
    owner.owner.private_position = null;
    try t.expectEqualDeep(before, owner.owner.root);
    try t.expectEqual(before.next_lsn, try wal.log().tail(initial.partition));
    // Catalog policy edits may change future exhaustion, not this disposition.
    definition.revision = 2;
    definition.configuration.policy.queue.dead_letter.?.object.object = 10;
    definition.configuration.policy.queue.dead_letter.?.digest = @splat(10);
    var edited = try s.LogDeclaration.prepare(t.allocator, definition);
    defer edited.deinit();
    const edited_stored = try s.LogDeclaration.stage(objects.objectStore(), &edited);
    const after_edit = try owner.deadLetterNext(edited_stored, null, 1, policy.guard());
    try t.expectEqualDeep(destination, after_edit.candidate.?.destination);
    const edited_work = try owner.deadLetterWork(edited_stored, after_edit.candidate.?, operation(6), destination_target, operation(7), &bytes, policy.guard());
    try t.expectEqualSlices(u8, expected_payload, edited_work.payload);
    try t.expectError(error.LogPartitionConflict, owner.deadLetterNext(edited_stored, first.cursor, 1, policy.guard()));
    try owner.deinit();
    objects.deinit();
    wal.deinit();
    wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    configured.clock = null;
    owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    while (!(try owner.recoverStep(policy.guard(), 2)).complete) {}
    const recovered = try owner.deadLetterNext(initial.declared, null, 1, policy.guard());
    try t.expectEqualDeep(found, recovered.candidate.?);
    try t.expectEqualDeep(before, owner.owner.root);
    try t.expectEqual(before.next_lsn, try wal.log().tail(initial.partition));
    _ = try owner.flush(owner.owner.root.position(), policy.guard());
    try owner.deinit();
    owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    while (!(try owner.recoverStep(policy.guard(), 2)).complete) {}
    const sealed_before = owner.owner.root;
    const sealed_work = try owner.deadLetterWork(initial.declared, found, operation(6), destination_target, operation(7), &bytes, policy.guard());
    try t.expectEqualSlices(u8, expected_payload, sealed_work.payload);
    try t.expectEqualDeep(work.request, sealed_work.request);
    try t.expectEqualDeep(sealed_before, owner.owner.root);
    try t.expectEqual(sealed_before.next_lsn, try wal.log().tail(initial.partition));
}

test "queue partition expiry fences renewed deadlines and records bounded retries across downtime" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var base = try declaration();
    defer base.deinit();
    var definition = base.definition;
    definition.configuration.policy.queue.maximum_attempts = 2;
    definition.limits.timer_steps = 1;
    var declared = try s.LogDeclaration.prepare(t.allocator, definition);
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{ .value = .exact(1000) };
    var configured = options;
    configured.clock = clock.source();
    configured.queue_deadline_rows = 1; // Active population is larger than its cached prefix.
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var fault: Fault = .{ .underlying = wal.log() };
    var allocations: f.memory.AllocationProbe = .{ .parent = t.allocator };
    defer t.expectEqual(@as(usize, 0), allocations.live_bytes) catch unreachable;
    var owner = try Queue.open(allocations.allocator(), fault.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    const appended = try request(&declared, 2, &bytes);
    _ = try owner.enqueue(initial.declared, appended.append, appended.payload, policy.guard());
    var claim: q.Claim = .{ .target = initial.target(), .operation = operation(3), .maximum = 2, .lease_ms = 100, .predicate = null };
    const original = try owner.claim(initial.declared, claim, policy.guard());
    const alpha = try selectedLease(owner.owner.objects, original, 0);
    // Warm the earliest prefix, then renew its lease. The old wakeup must not
    // expire a changed lease or hide the other acquired offset.
    try t.expect(!try owner.expireOne(initial.declared, policy.guard()));
    const idle_reads = objects.range_reads;
    allocations.begin(true);
    for (0..20) |_| try t.expect(!try owner.expireOne(initial.declared, policy.guard()));
    try t.expectEqual(idle_reads, objects.range_reads);
    policy.deny_at = policy.calls + 1;
    try t.expectError(error.PermissionDenied, owner.expireOne(initial.declared, policy.guard()));
    policy.deny_at = std.math.maxInt(usize);
    clock.value = null;
    try t.expectError(error.QueueTimeUnavailable, owner.expireOne(initial.declared, policy.guard()));
    try allocations.verify();
    allocations.begin(false);
    clock.value = .exact(1050);
    _ = try owner.settle(initial.declared, .{ .operation = operation(4), .lease = alpha, .action = .{ .extend = .{ .expires_ms = 1200 } } }, policy.guard());
    const before = owner.owner.root;
    clock.value = .{ .earliest_ms = 1099, .latest_ms = 1100 };
    try t.expect(!try owner.expireOne(initial.declared, policy.guard()));
    try t.expectEqualDeep(before, owner.owner.root);
    clock.value = .exact(1100);
    clock.after = .{ .earliest_ms = 1099, .latest_ms = 1101 };
    clock.change = true;
    try t.expectError(error.QueueTimeUnavailable, owner.expireOne(initial.declared, policy.guard()));
    try t.expectEqualDeep(before, owner.owner.root);
    clock.value = .exact(1100);
    fault.lose_reply = true;
    try t.expectError(error.LogAppendUncertain, owner.expireOne(initial.declared, policy.guard()));
    try owner.deinit();
    wal.deinit();
    objects.deinit();
    wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    clock.value = null;
    policy.epoch = 2;
    configured.queue_deadline_rows = 4; // Refill still obeys the smaller declared timer budget.
    owner = try Queue.open(allocations.allocator(), wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    while (!(try owner.recoverStep(policy.guard(), 1)).complete) {}
    try t.expectEqual(@as(u64, 0), objects.puts);
    try t.expectEqualDeep(original, try owner.claim(initial.declared, claim, policy.guard()));
    var bitmap: s.BitmapDirectory = undefined;
    var queue = index(&owner, &bitmap);
    try t.expectEqual(@as(u64, 1), owner.owner.root.queue.?.active);
    try t.expectEqual(@as(u64, 1101), (try queue.item(owner.owner.root.queue.?, 1)).visible_ms);
    try t.expectEqual(@as(u64, 1200), (try queue.item(owner.owner.root.queue.?, 0)).lease.?.expires_ms);
    try t.expectError(error.QueueTimeUnavailable, owner.expireOne(initial.declared, policy.guard()));
    clock.value = .exact(1150);
    claim.operation = operation(5);
    const retry = try owner.claim(initial.declared, claim, policy.guard());
    try t.expectEqual(@as(u32, 1), retry.rows);
    const beta = try selectedLease(owner.owner.objects, retry, 0);
    try t.expect(beta.offset == 1 and beta.attempt == 2 and beta.epoch == 2);
    try t.expect(!try owner.expireOne(initial.declared, policy.guard()));
    try t.expectEqual(@as(usize, 1), owner.owner.queue_deadlines.heap.len);
    clock.value = .exact(1000000);
    var retired_definition = declared.definition;
    retired_definition.revision = 2;
    retired_definition.retired = true;
    var retired = try s.LogDeclaration.prepare(t.allocator, retired_definition);
    defer retired.deinit();
    const current = try s.LogDeclaration.stage(objects.objectStore(), &retired);
    const frontier = owner.owner.root.next_lsn;
    try t.expect(try owner.expireOne(current, policy.guard()));
    try t.expectEqual(frontier + 1, owner.owner.root.next_lsn);
    try t.expectEqual(@as(u64, 1), owner.owner.root.queue.?.active);
    queue = index(&owner, &bitmap);
    try t.expectEqual(@as(u64, 1201), (try queue.item(owner.owner.root.queue.?, 0)).visible_ms);
    try t.expect(try owner.expireOne(current, policy.guard()));
    try t.expectEqual(frontier + 2, owner.owner.root.next_lsn);
    try t.expect(owner.owner.root.queue.?.active == 0 and owner.owner.root.queue.?.blocked == 1 and owner.owner.root.queue.?.terminal == 0);
    try t.expect(!try owner.expireOne(current, policy.guard()));
    try t.expectEqual(frontier + 2, owner.owner.root.next_lsn);
    const blocked = try queue.item(owner.owner.root.queue.?, 1);
    try t.expect(blocked.blocked == .exhausted);
    clock.value = .exact(999999);
    try t.expectError(error.LogTimeRegression, owner.expireOne(current, policy.guard()));

    // Expiry may record retirement before physical flushing starts. Accepted
    // payloads still seal, archive and recover; retirement cannot revive work.
    clock.value = .exact(1000000);
    try t.expect(owner.owner.root.declared.retired and owner.owner.root.sealed_through == 0);
    claim.operation = operation(6);
    try t.expectError(error.LogDeclarationConflict, owner.claim(current, claim, policy.guard()));
    const cut = owner.owner.root.position();
    try t.expect((try owner.flush(cut, policy.guard())).complete);
    try t.expectEqual(@as(u64, 3), owner.owner.root.sealed_through);
    const archived = owner.owner.root.position();
    while (!(try owner.archive(archived, .{ .frames = 2 }, policy.guard())).complete) {}
    _ = try owner.checkpoint(owner.owner.root.position(), policy.guard());
    _ = try owner.trimArchived(policy.guard());
    try t.expectError(error.WalHistoryTrimmed, wal.log().read(t.allocator, initial.partition, 0, 1));
    try owner.deinit();
    wal.deinit();
    objects.deinit();
    wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    clock.value = null;
    owner = try Queue.open(allocations.allocator(), wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    while (!(try owner.recoverStep(policy.guard(), 1)).complete) {}
    try t.expectEqualDeep(original, (try owner.operation(original.claim.operation, policy.guard())).?.outcome.claim.receipt);
    var page = try owner.readClaimPage(current, .{ .receipt = original, .next = 0 }, .{ .rows = 2, .encoded_bytes = 8192 }, t.allocator, policy.guard());
    defer page.deinit();
    try t.expect(page.cursor.complete() and page.len == 2);
    for (page.rows(), 0..) |row, offset| {
        try t.expectEqual(@as(u64, offset), row.lease.original.offset);
        try t.expectEqual(.available, row.lease.state);
    }
    try t.expectEqual(@as(u64, 0), objects.puts);
}

test "queue partition payload read release preserves leases and recovers its original outcome" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{ .value = .exact(1000) };
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var fault: Fault = .{ .underlying = wal.log() };
    var owner = try Queue.open(t.allocator, fault.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    const appended = try request(&declared, 2, &bytes);
    _ = try owner.enqueue(initial.declared, appended.append, appended.payload, policy.guard());
    const claimed = try owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(3), .maximum = 2, .lease_ms = 100, .predicate = null }, policy.guard());
    const empty = try owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(4), .maximum = 2, .lease_ms = 100, .predicate = null }, policy.guard());
    try t.expectEqual(@as(u32, 0), empty.rows);
    const lease = try selectedLease(owner.owner.objects, claimed, 0);
    const before = owner.owner.root;
    const release: p.QueueRead.Release = .{ .operation = operation(5), .claim = claimed };
    var forged = release;
    forged.claim.leases.?.sha256[0] ^= 1;
    try t.expectError(error.QueueClaimConflict, owner.releaseClaimRead(initial.declared, forged, policy.guard()));
    try t.expectEqualDeep(before, owner.owner.root);
    // Closure is control work and does not need trusted lease time. Current
    // authority is still checked at publication after private candidate staging.
    clock.value = null;
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.releaseClaimRead(initial.declared, release, policy.guard()));
    try t.expectEqualDeep(before, owner.owner.root);
    policy.deny_at = std.math.maxInt(usize);
    var retired_definition = declared.definition;
    retired_definition.revision = 2;
    retired_definition.retired = true;
    var retired = try s.LogDeclaration.prepare(t.allocator, retired_definition);
    defer retired.deinit();
    const current = try s.LogDeclaration.stage(objects.objectStore(), &retired);
    fault.lose_reply = true;
    try t.expectError(error.LogAppendUncertain, owner.releaseClaimRead(current, release, policy.guard()));
    try t.expectError(error.LogRecoveryRequired, owner.operation(release.operation, policy.guard()));
    const puts = objects.puts;
    try t.expect((try owner.recoverStep(policy.guard(), 1)).complete);
    try t.expectEqual(puts, objects.puts);
    const released = try owner.releaseClaimRead(current, release, policy.guard());
    var unchanged = before.queue.?;
    unchanged.read_releases = owner.owner.root.queue.?.read_releases;
    try t.expectEqualDeep(unchanged, owner.owner.root.queue.?);
    try t.expectEqualDeep(before.clock_ms, owner.owner.root.clock_ms);
    try t.expectEqualDeep(claimed, try owner.claim(current, claimed.claim, policy.guard()));
    try t.expectError(error.QueueReadReleased, owner.readClaimPage(current, .{ .receipt = claimed, .next = 0 }, .{}, t.allocator, policy.guard()));
    try t.expectError(error.QueueReadReleased, owner.readClaimPage(current, .{ .receipt = claimed, .next = claimed.rows }, .{}, t.allocator, policy.guard()));
    const empty_release: p.QueueRead.Release = .{ .operation = operation(6), .claim = empty };
    const empty_released = try owner.releaseClaimRead(current, empty_release, policy.guard());
    try t.expectError(error.QueueReadReleased, owner.readClaimPage(current, .{ .receipt = empty, .next = 0 }, .{}, t.allocator, policy.guard()));
    forged = release;
    forged.operation = operation(7);
    try t.expectError(error.QueueReadReleased, owner.releaseClaimRead(current, forged, policy.guard()));
    // Payload-read closure neither fences nor settles the still-live lease.
    clock.value = .exact(1001);
    _ = try owner.settle(current, .{ .operation = operation(7), .lease = lease, .action = .ack }, policy.guard());
    try t.expectEqual(@as(u64, 1), owner.owner.root.queue.?.terminal);
    const cut = owner.owner.root.position();
    while (!(try owner.flush(cut, policy.guard())).complete) {}
    const archived = owner.owner.root.position();
    while (!(try owner.archive(archived, .{ .frames = 2 }, policy.guard())).complete) {}
    _ = try owner.checkpoint(owner.owner.root.position(), policy.guard());
    _ = try owner.trimArchived(policy.guard());
    try t.expectError(error.WalHistoryTrimmed, wal.log().read(t.allocator, initial.partition, 0, 1));
    const accepted = owner.owner.root;
    try owner.deinit();
    wal.deinit();
    objects.deinit();
    wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    clock.value = null;
    owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    while (!(try owner.recoverStep(policy.guard(), 1)).complete) {}
    try t.expectEqualDeep(accepted, owner.owner.root);
    try t.expectEqualDeep(released, try owner.releaseClaimRead(current, release, policy.guard()));
    try t.expectEqualDeep(empty_released, try owner.releaseClaimRead(current, empty_release, policy.guard()));
    try t.expectEqualDeep(claimed, (try owner.operation(claimed.claim.operation, policy.guard())).?.outcome.claim.receipt);
    try t.expectEqual(@as(u64, 0), objects.puts);
    policy.deny_at = policy.calls + 1;
    try t.expectError(error.PermissionDenied, owner.releaseClaimRead(current, release, policy.guard()));
}

test "queue partition controls verify immutable declaration bytes before acceptance" {
    var wal = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{ .value = .exact(1000) };
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    const appended = try request(&declared, 2, &bytes);
    _ = try owner.enqueue(initial.declared, appended.append, appended.payload, policy.guard());
    var invented = initial.declared;
    invented.declaration.interpretation.revision = 2;
    try invented.validate();
    var claim: q.Claim = .{ .target = initial.target(), .operation = operation(3), .maximum = 2, .lease_ms = 100, .predicate = null };
    claim.target.interpretation = invented.declaration.interpretation;
    const enqueued = owner.owner.root;
    try t.expectError(error.InvalidLogDeclaration, owner.claim(invented, claim, policy.guard()));
    try t.expectEqualDeep(enqueued, owner.owner.root);
    claim.target = initial.target();
    const claimed = try owner.claim(initial.declared, claim, policy.guard());
    const acquired = owner.owner.root;
    const lease = try selectedLease(owner.owner.objects, claimed, 0);
    const ack: q.Settlement = .{ .operation = operation(4), .lease = lease, .action = .ack };
    try t.expectError(error.InvalidLogDeclaration, owner.settle(invented, ack, policy.guard()));
    try t.expectEqualDeep(acquired, owner.owner.root);
    clock.value = .exact(1100);
    try t.expectError(error.InvalidLogDeclaration, owner.expireOne(invented, policy.guard()));
    try t.expectError(error.InvalidLogDeclaration, owner.scheduleMaintenanceUnit(invented, 17, policy.guard()));
    try t.expectEqualDeep(acquired, owner.owner.root);
    try t.expectEqual(acquired.next_lsn, try wal.log().tail(91));
}

test "queue partition claim pages retain original payloads with bounded current lease observations" {
    var wal = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{ .value = .exact(1000) };
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    const appended = try request(&declared, 2, &bytes);
    _ = try owner.enqueue(initial.declared, appended.append, appended.payload, policy.guard());
    var claim: q.Claim = .{ .target = initial.target(), .operation = operation(3), .maximum = 2, .lease_ms = 100, .predicate = null };
    const accepted = try owner.claim(initial.declared, claim, policy.guard());
    const start: p.QueueRead.Cursor = .{ .receipt = accepted, .next = 0 };
    var first = try owner.readClaimPage(initial.declared, start, .{ .rows = 1 }, t.allocator, policy.guard());
    defer first.deinit();
    try t.expectEqual(@as(usize, 1), first.rows().len);
    try t.expect(!first.cursor.complete());
    try t.expectEqual(p.QueueRead.Liveness.live, first.rows()[0].lease.liveness);
    const retained_bytes = try t.allocator.dupe(u8, first.rows()[0].encoded);
    defer t.allocator.free(retained_bytes);
    var later = try request(&declared, 4, &bytes);
    later.append.producer = null;
    _ = try owner.enqueue(initial.declared, later.append, later.payload, policy.guard());
    var second = try owner.readClaimPage(initial.declared, first.cursor, .{ .rows = 1 }, t.allocator, policy.guard());
    defer second.deinit();
    try t.expect(second.cursor.complete());
    try t.expectEqual(@as(u64, 1), second.rows()[0].lease.original.offset);
    try t.expectEqualSlices(u8, retained_bytes, first.rows()[0].encoded);
    var byte_limited = try owner.readClaimPage(initial.declared, start, .{ .encoded_bytes = first.encoded_bytes + second.encoded_bytes - 1 }, t.allocator, policy.guard());
    defer byte_limited.deinit();
    try t.expect(byte_limited.rows().len == 1 and !byte_limited.cursor.complete());
    var decoded = try f.TableRow.decode(t.allocator, declared.definition.schema, first.rows()[0].encoded);
    defer decoded.deinit();
    try t.expectEqualStrings("Alpha", decoded.row().cells[0].value.atom.bytes);
    clock.value = .exact(1100);
    var expired = try owner.readClaimPage(initial.declared, start, .{}, t.allocator, policy.guard());
    defer expired.deinit();
    try t.expectEqual(p.QueueRead.Liveness.expired, expired.rows()[0].lease.liveness);
    try t.expectEqual(@as(u64, 2), owner.owner.root.queue.?.active);
    clock.value = .exact(2000);
    try t.expect(try owner.expireOne(initial.declared, policy.guard()));
    try t.expect(try owner.expireOne(initial.declared, policy.guard()));
    claim.operation = operation(5);
    const reassigned = try owner.claim(initial.declared, claim, policy.guard());
    var original_page = try owner.readClaimPage(initial.declared, start, .{}, t.allocator, policy.guard());
    defer original_page.deinit();
    try t.expectEqual(p.QueueRead.Liveness.fenced, original_page.rows()[0].lease.liveness);
    try t.expectEqual(@as(u64, 2), original_page.rows()[0].lease.epoch);
    try t.expectEqualDeep(accepted.claim.operation, original_page.rows()[0].lease.original.claim);
    try t.expectEqualSlices(u8, retained_bytes, original_page.rows()[0].encoded);
    clock.value = null;
    var unknown = try owner.readClaimPage(initial.declared, .{ .receipt = reassigned, .next = 0 }, .{}, t.allocator, policy.guard());
    defer unknown.deinit();
    try t.expect(unknown.basis.time == null);
    try t.expectEqual(p.QueueRead.Liveness.unavailable, unknown.rows()[0].lease.liveness);
    try t.expectError(error.QueueReadBudgetExceeded, owner.readClaimPage(initial.declared, start, .{ .encoded_bytes = 1 }, t.allocator, policy.guard()));
    var forged = start;
    forged.receipt.leases.?.sha256[0] ^= 1;
    try t.expectError(error.QueueClaimConflict, owner.readClaimPage(initial.declared, forged, .{}, t.allocator, policy.guard()));
    policy.deny_at = policy.calls + 3;
    try t.expectError(error.PermissionDenied, owner.readClaimPage(initial.declared, start, .{ .rows = 1 }, t.allocator, policy.guard()));
    policy.deny_at = std.math.maxInt(usize);
    var terminal = try owner.readClaimPage(initial.declared, second.cursor, .{}, t.allocator, policy.guard());
    defer terminal.deinit();
    try t.expect(terminal.cursor.complete() and terminal.rows().len == 0);
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.readClaimPage(initial.declared, second.cursor, .{}, t.allocator, policy.guard()));
    policy.deny_at = std.math.maxInt(usize);
    clock.value = .exact(2000);
    claim.operation = operation(6);
    const empty = try owner.claim(initial.declared, claim, policy.guard());
    try t.expectEqual(@as(u32, 0), empty.rows);
    var empty_page = try owner.readClaimPage(initial.declared, .{ .receipt = empty, .next = 0 }, .{}, t.allocator, policy.guard());
    defer empty_page.deinit();
    try t.expect(empty_page.cursor.complete() and empty_page.rows().len == 0);
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.readClaimPage(initial.declared, .{ .receipt = empty, .next = 0 }, .{}, t.allocator, policy.guard()));
}

test "queue partition claim page crosses original batches with one tail slot" {
    var wal = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var base = try declaration();
    defer base.deinit();
    var definition = base.definition;
    definition.configuration.policy.queue.ordering = .unordered;
    definition.configuration.policy.queue.key_column = null;
    var declared = try s.LogDeclaration.prepare(t.allocator, definition);
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{ .value = .exact(1000) };
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    for (2..4) |id| {
        const appended = try request(&declared, id, &bytes);
        _ = try owner.enqueue(initial.declared, appended.append, appended.payload, policy.guard());
    }
    const accepted = try owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(4), .maximum = 6, .lease_ms = 100, .predicate = null }, policy.guard());
    var page = try owner.readClaimPage(initial.declared, .{ .receipt = accepted, .next = 0 }, .{}, t.allocator, policy.guard());
    defer page.deinit();
    try t.expect(page.cursor.complete() and page.rows().len == 6);
    for (page.rows(), 0..) |row, i| {
        try t.expectEqual(i, row.lease.original.offset);
        try t.expectEqual(@as(u32, @intCast(i % 3)), row.ordinal);
        try t.expectEqualDeep(operation(2 + i / 3), row.operation);
        try row.lease.requireBasis(page.basis, accepted);
    }
}

test "queue partition terminal retention preserves original reads and replays expiry without writes" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var base = try declaration();
    defer base.deinit();
    var definition = base.definition;
    definition.configuration.retention.max_age_ms = 100;
    definition.configuration.policy.queue.ordering = .unordered;
    definition.configuration.policy.queue.key_column = null;
    var declared = try s.LogDeclaration.prepare(t.allocator, definition);
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{ .value = .exact(1000) };
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var fault: Fault = .{ .underlying = wal.log() };
    var owner = try Queue.open(t.allocator, fault.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    var appended: [2]q.AppendReceipt = undefined;
    for (&appended, 2..) |*receipt, id| {
        var encoder = try s.LogBatch.Encoder.init(declared.definition.schema, operation(id), .queue, 3, &bytes);
        for (0..3) |_| try encoder.append(.{ .cells = &.{ .{ .value = .{ .atom = .{ .bytes = "key" } } }, .{ .value = .{ .atom = .{ .bytes = "payload" } } } } });
        const payload = try encoder.finish();
        receipt.* = try owner.enqueue(initial.declared, .{ .target = initial.target(), .operation = operation(id), .kind = .queue, .producer = null, .rows = 3, .payload = s.LogBatch.content(payload) }, payload, policy.guard());
    }
    const cut = owner.owner.root.position();
    try t.expectEqual(Queue.ExpirationStatus.unsealed, (try owner.expireTerminalHistory(initial.declared, cut, policy.guard())).status);
    while (!(try owner.flush(cut, policy.guard())).complete) {}
    const claimed = try owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(4), .maximum = 3, .lease_ms = 1000, .predicate = null }, policy.guard());
    try t.expectEqual(@as(u32, 3), claimed.rows);
    var acked: [3]q.SettlementReceipt = undefined;
    for (0..2) |i| acked[i] = try owner.settle(initial.declared, .{ .operation = operation(5 + i), .lease = try selectedLease(owner.owner.objects, claimed, @intCast(i)), .action = .ack }, policy.guard());
    clock.value = .exact(1100);
    const before = owner.owner.root;
    try t.expectEqual(Queue.ExpirationStatus.nonterminal, (try owner.expireTerminalHistory(initial.declared, cut, policy.guard())).status);
    try t.expectEqualDeep(before, owner.owner.root);
    acked[2] = try owner.settle(initial.declared, .{ .operation = operation(7), .lease = try selectedLease(owner.owner.objects, claimed, 2), .action = .ack }, policy.guard());
    // A terminal segment still needs opted-in policy and trusted age. A compatible
    // candidate without retention cannot authorize expiration or change the root.
    var unlimited_definition = definition;
    unlimited_definition.revision = 2;
    unlimited_definition.configuration.retention.max_age_ms = null;
    var unlimited = try s.LogDeclaration.prepare(t.allocator, unlimited_definition);
    defer unlimited.deinit();
    const unlimited_stored = try s.LogDeclaration.stage(objects.objectStore(), &unlimited);
    try t.expectError(error.LogRetentionNotDeclared, owner.expireTerminalHistory(unlimited_stored, cut, policy.guard()));
    clock.value = null;
    try t.expectError(error.LogTimeUnavailable, owner.expireTerminalHistory(initial.declared, cut, policy.guard()));
    clock.value = .exact(1100);
    clock.after = .exact(1099);
    clock.change = true;
    try t.expectError(error.LogTimeRegression, owner.expireTerminalHistory(initial.declared, cut, policy.guard()));
    clock.value = .exact(1100);
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.expireTerminalHistory(initial.declared, cut, policy.guard()));
    policy.deny_at = std.math.maxInt(usize);
    try t.expectEqual(@as(u64, 0), owner.owner.root.retained_from);
    fault.lose_reply = true;
    try t.expectError(error.LogAppendUncertain, owner.expireTerminalHistory(initial.declared, cut, policy.guard()));
    const puts = objects.puts;
    try t.expect((try owner.recoverStep(policy.guard(), 1)).complete);
    try t.expectEqual(puts, objects.puts);
    try t.expectEqual(@as(u64, 3), owner.owner.root.retained_from);
    try t.expectEqual(Queue.ExpirationStatus.nonterminal, (try owner.expireTerminalHistory(initial.declared, cut, policy.guard())).status);
    var original_page = try owner.readClaimPage(initial.declared, .{ .receipt = claimed, .next = 0 }, .{}, t.allocator, policy.guard());
    defer original_page.deinit();
    try t.expect(original_page.cursor.complete() and original_page.rows().len == 3);
    try t.expectEqual(@as(u64, 3), original_page.basis.cut.retained_from);
    for (original_page.rows(), 0..) |row, i| {
        try t.expectEqual(i, row.lease.original.offset);
        try t.expectEqual(p.QueueRead.State.acked, row.lease.state);
        try t.expectEqualDeep(acked[i], try owner.settle(initial.declared, acked[i].settlement, policy.guard()));
    }
    const later = try owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(8), .maximum = 3, .lease_ms = 1000, .predicate = null }, policy.guard());
    var selection_bytes: [s.QueueSelection.max_bytes]u8 = undefined;
    const selection = try s.QueueSelection.load(t.allocator, owner.owner.objects, later.leases.?, &selection_bytes);
    try t.expectEqual(@as(u64, 3), selection.metadata.source.retained_from);
    for (0..3) |i| _ = try owner.settle(initial.declared, .{ .operation = operation(9 + i), .lease = try selection.lease(@intCast(i)), .action = .ack }, policy.guard());
    var retired_definition = definition;
    retired_definition.revision = 2;
    retired_definition.retired = true;
    var retired = try s.LogDeclaration.prepare(t.allocator, retired_definition);
    defer retired.deinit();
    const current = try s.LogDeclaration.stage(objects.objectStore(), &retired);
    const released = try owner.releaseClaimRead(current, .{ .operation = operation(12), .claim = claimed }, policy.guard());
    const later_released = try owner.releaseClaimRead(current, .{ .operation = operation(13), .claim = later }, policy.guard());
    const expired = try owner.expireTerminalHistory(current, cut, policy.guard());
    try t.expectEqual(Queue.ExpirationStatus.complete, expired.status);
    try t.expectEqual(@as(u32, 3), expired.expired_rows);
    try t.expectEqual(@as(u64, 6), expired.retained_from);
    try t.expect(owner.owner.root.batches == null and owner.owner.root.segments == null);
    try t.expectEqual(@as(u64, 6), owner.owner.root.queue.?.terminal);
    try t.expectEqual(@as(u32, 0), (try owner.expireTerminalHistory(current, cut, policy.guard())).expired_rows);
    const archived = owner.owner.root.position();
    while (!(try owner.archive(archived, .{ .frames = 2 }, policy.guard())).complete) {}
    _ = try owner.checkpoint(owner.owner.root.position(), policy.guard());
    _ = try owner.trimArchived(policy.guard());
    try t.expectError(error.WalHistoryTrimmed, wal.log().read(t.allocator, initial.partition, 0, 1));
    const accepted = owner.owner.root;
    try owner.deinit();
    wal.deinit();
    objects.deinit();
    wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    clock.value = null;
    owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    while (!(try owner.recoverStep(policy.guard(), 1)).complete) {}
    try t.expectEqualDeep(accepted, owner.owner.root);
    try t.expectEqualDeep(appended[0], (try owner.operation(operation(2), policy.guard())).?.outcome.append);
    try t.expectEqualDeep(claimed, (try owner.operation(operation(4), policy.guard())).?.outcome.claim.receipt);
    try t.expectEqualDeep(released, try owner.releaseClaimRead(current, released.release, policy.guard()));
    try t.expectEqualDeep(later_released, try owner.releaseClaimRead(current, later_released.release, policy.guard()));
    try t.expectError(error.QueueReadReleased, owner.readClaimPage(current, .{ .receipt = claimed, .next = 0 }, .{}, t.allocator, policy.guard()));
    try t.expectEqual(@as(u64, 0), objects.puts);
}

test "queue partition terminal retention replay refuses removal of another live batch" {
    var wal = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var base = try declaration();
    defer base.deinit();
    var definition = base.definition;
    definition.configuration.retention.max_age_ms = 1;
    definition.configuration.policy.queue.ordering = .unordered;
    definition.configuration.policy.queue.key_column = null;
    var declared = try s.LogDeclaration.prepare(t.allocator, definition);
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{ .value = .exact(1000) };
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [65536]u8 = undefined;
    for (2..5) |id| {
        const payload = try s.LogBatch.encode(declared.definition.schema, operation(id), .queue, &.{.{ .cells = &.{ .{ .value = .{ .atom = .{ .bytes = "key" } } }, .{ .value = .{ .atom = .{ .bytes = "value" } } } } }}, &bytes);
        _ = try owner.enqueue(initial.declared, .{ .target = initial.target(), .operation = operation(id), .kind = .queue, .producer = null, .rows = 1, .payload = s.LogBatch.content(payload) }, payload, policy.guard());
    }
    const claimed = try owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(5), .maximum = 1, .lease_ms = 100, .predicate = null }, policy.guard());
    const lease = try selectedLease(owner.owner.objects, claimed, 0);
    try t.expectEqual(@as(u64, 0), lease.offset);
    _ = try owner.settle(initial.declared, .{ .operation = operation(6), .lease = lease, .action = .ack }, policy.guard());
    const cut = owner.owner.root.position();
    while (!(try owner.flush(cut, policy.guard())).complete) {}
    clock.value = .exact(1001);
    const before = owner.owner.root;
    _ = try owner.expireTerminalHistory(initial.declared, cut, policy.guard());
    var last = try wal.log().read(t.allocator, initial.partition, before.next_lsn, 1);
    defer last.deinit();
    var record = (try s.LogPartitionRecord.decode(t.allocator, last.frames[0], initial.partition, before.next_lsn)).record;
    try t.expect(record.action == .expire);
    const tree: s.TreeStore.pages.Tree(s.TreeStore) = .{ .store = &owner.owner.store };
    try owner.owner.store.begin(options.index_work_bytes);
    record.root.batches = try tree.remove(record.root.batches, try s.LogPartitionRecord.integerKey(2));
    record.root.segments = try tree.remove(record.root.segments, try s.LogPartitionRecord.integerKey(2));
    owner.owner.store.end();
    // The expired prefix key is absent and the resulting directories are valid,
    // but this record also discards an available batch that had no expiry right.
    try record.validate(before.next_lsn);
    const forged = try s.LogPartitionRecord.encode(record, &.{}, &bytes);
    var other = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer other.deinit();
    _ = try initialize(other.log(), objects.objectStore(), &policy, &declared);
    var at: u64 = 1;
    while (at < before.next_lsn) : (at += 1) {
        var frame = try wal.log().read(t.allocator, initial.partition, at, 1);
        defer frame.deinit();
        _ = try other.log().append(initial.partition, at, 1, 1, frame.frames[0].header.kind, frame.frames[0].payload);
    }
    _ = try other.log().append(initial.partition, at, 1, 1, last.frames[0].header.kind, forged);
    var recovered = try Queue.open(t.allocator, other.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer recovered.deinit() catch unreachable;
    const puts = objects.puts;
    while (recovered.owner.root.next_lsn < before.next_lsn) _ = try recovered.recoverStep(policy.guard(), 1);
    try t.expectEqualDeep(before, recovered.owner.root);
    try t.expectError(error.InvalidLogHistory, recovered.recoverStep(policy.guard(), 1));
    try t.expectEqualDeep(before, recovered.owner.root);
    try t.expectEqual(puts, objects.puts);
    try t.expect(!recovered.owner.ready);
}

test "log transaction queue cuts retain prior claims and distinguish physical from logical progress" {
    var wal = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{};
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var configured = options;
    configured.clock = clock.source();
    var queue = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer queue.deinit() catch unreachable;
    _ = try queue.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    const batch = try request(&declared, 2, &bytes);
    _ = try queue.enqueue(initial.declared, batch.append, batch.payload, policy.guard());
    const claimed = try queue.claim(initial.declared, .{ .target = initial.target(), .operation = operation(3), .maximum = 1, .lease_ms = 100, .predicate = null }, policy.guard());
    const basis = queue.owner.root;
    try t.expectEqual(basis.next_lsn, basis.changed_lsn);
    const identity: p.Transaction.Identity = .{ .begin = operation(100), .branch = 1 };
    const pin = try queue.pinTransactionSource(initial.declared, identity, basis.position(), policy.guard());
    const original = try queue.inspectTransactionSource(pin, policy.guard());
    try t.expectEqualDeep(basis, original.root);
    while (!(try queue.flush(queue.owner.root.position(), policy.guard())).complete) {}
    while (try queue.scheduleMaintenanceUnit(initial.declared, 16, policy.guard())) {}
    try (try original.guard()).requireUnchanged(try s.LogTransaction.logGuard(queue.owner.root));
    const lease = try selectedLease(objects.objectStore(), claimed, 0);
    _ = try queue.settle(initial.declared, .{ .operation = operation(4), .lease = lease, .action = .ack }, policy.guard());
    try t.expectEqual(queue.owner.root.next_lsn, queue.owner.root.changed_lsn);
    try t.expectError(error.TransactionConflict, (try original.guard()).requireUnchanged(try s.LogTransaction.logGuard(queue.owner.root)));
    try t.expectEqualDeep(basis, (try queue.inspectTransactionSource(pin, policy.guard())).root);
    try queue.deinit();
    queue = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    while (!(try queue.recoverStep(policy.guard(), 2)).complete) {}
    try t.expectEqualDeep(basis, (try queue.inspectTransactionSource(pin, policy.guard())).root);
    try queue.releaseTransactionSource(pin, policy.guard());
    try t.expectError(error.LogTransactionSourceReleased, queue.inspectTransactionSource(pin, policy.guard()));
}

test "log transaction private Queue evaluation composes enqueue and fenced ACK without settling input" {
    var wal = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{};
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    const first = try request(&declared, 2, &bytes);
    _ = try owner.enqueue(initial.declared, first.append, first.payload, policy.guard());
    const claim = try owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(20), .maximum = 1, .lease_ms = 100, .predicate = null }, policy.guard());
    const lease = try selectedLease(owner.owner.objects, claim, 0);
    const identity: p.Transaction.Identity = .{ .begin = operation(100), .branch = 1 };
    const basis = owner.owner.root;
    const pin = try owner.pinTransactionSource(initial.declared, identity, basis.position(), policy.guard());
    try t.expectEqualDeep(lease, try selectedLease(objects.objectStore(), claim, 0));
    const before = owner.owner.root;
    var actions = try s.LogTransactionActions.init(t.allocator, objects.objectStore(), identity, try s.LogTransaction.logGuard(basis), 20, 1024 * 1024, 1, 1024 * 1024);
    defer actions.deinit();
    const statement: p.Transaction.Statement = .{ .transaction = identity, .sequence = 1, .intent = @splat(9) };
    const added = try request(&declared, 3, &bytes);
    try actions.put(.{ .statement = statement, .ordinal = 1, .action = .{ .append = added.append } }, added.payload);
    try actions.put(.{ .statement = statement, .ordinal = 2, .action = .{ .queue_ack = .{ .operation = operation(21), .lease = lease, .action = .ack } } }, null);
    const directory = try actions.seal();
    const limits: s.LogTransaction.EvaluationLimits = .{ .actions = 20, .payload_bytes = 1024 * 1024, .resident_bytes = 16 * 1024 * 1024, .last_statement = 1 };
    const evaluated = try owner.owner.evaluateTransaction(pin, directory, limits, null, null, policy.guard());
    try t.expectEqualDeep(before, owner.owner.root);
    try t.expectEqual(before.next_lsn, try wal.log().tail(91));
    try t.expectEqual(@as(u64, 6), evaluated.root.next_offset);
    try t.expectEqualDeep(clock.value, evaluated.observed);
    try t.expect(evaluated.resident_peak != 0 and evaluated.resident_peak <= limits.resident_bytes);
    var bitmap: s.BitmapDirectory = undefined;
    const items = index(&owner, &bitmap);
    const original = try items.item(before.queue.?, lease.offset);
    try t.expectEqual(.acquired, try items.state(before.queue.?, original));
    const settled = try items.item(evaluated.root.queue.?, lease.offset);
    try t.expectEqual(.acked, try items.state(evaluated.root.queue.?, settled));
    try t.expect(try owner.operation(operation(21), policy.guard()) == null);
    clock.value = .exact(201);
    try t.expectError(error.QueueLeaseExpired, owner.owner.evaluateTransaction(pin, directory, limits, null, null, policy.guard()));
    try t.expectEqualDeep(before, owner.owner.root);
    try t.expectEqual(before.next_lsn, try wal.log().tail(91));
    clock.value = .exact(100);
    _ = try owner.settle(initial.declared, .{ .operation = operation(22), .lease = lease, .action = .ack }, policy.guard());
    try t.expectError(error.TransactionConflict, owner.owner.evaluateTransaction(pin, directory, limits, null, null, policy.guard()));
}

test "log transaction terminal candidates reject standalone replay before reconstructing source state" {
    var wal = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var destination_definition = support.definition(.queue);
    destination_definition.object.object = 5;
    destination_definition.schema.object = 5;
    destination_definition.configuration.partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 };
    var destination = try s.LogDeclaration.prepare(t.allocator, destination_definition);
    defer destination.deinit();
    const destination_stored = try s.LogDeclaration.stage(objects.objectStore(), &destination);
    var source_definition = support.definition(.queue);
    source_definition.configuration.partitioning = destination_definition.configuration.partitioning;
    source_definition.configuration.policy.queue.dead_letter = destination_stored.declaration.interpretation;
    var source = try s.LogDeclaration.prepare(t.allocator, source_definition);
    defer source.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{};
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &source);
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    const input = try request(&source, 2, &bytes);
    _ = try owner.enqueue(initial.declared, input.append, input.payload, policy.guard());
    const claim = try owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(20), .maximum = 1, .lease_ms = 100, .predicate = null }, policy.guard());
    const lease = try selectedLease(owner.owner.objects, claim, 0);
    try t.expectEqual(@as(u64, 1), lease.offset);
    _ = try owner.flush(owner.owner.root.position(), policy.guard());
    try owner.deinit();
    owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    while (!(try owner.recoverStep(policy.guard(), 8)).complete) {}
    const identity: p.Transaction.Identity = .{ .begin = operation(100), .branch = 1 };
    const basis = owner.owner.root;
    const pin = try owner.pinTransactionSource(initial.declared, identity, basis.position(), policy.guard());
    const before = owner.owner.root;
    const cells = [_]f.Types.Values.Cell{ .{ .value = .{ .atom = .{ .bytes = "Beta" } } }, .{ .value = .{ .atom = .{ .bytes = "payload" } } } };
    const payload = try s.LogBatch.encode(destination.definition.schema, operation(22), .queue, &.{.{ .cells = &cells }}, &bytes);
    const transfer: p.Transaction.TerminalTransfer = .{ .operation = operation(21), .source = .{ .nack = lease }, .destination = .{ .target = .{ .definition = p.Growth.current_definition, .interpretation = destination_stored.declaration.interpretation, .partition = 0 }, .operation = operation(22), .kind = .queue, .producer = null, .rows = 1, .payload = s.LogBatch.content(payload) } };
    // A cold segment read borrows a tail slab before the same publication
    // buffer is reused for the destination's encoding.
    try owner.owner.validateTransferPayload(transfer, policy.guard());
    var actions = try s.LogTransactionActions.init(t.allocator, objects.objectStore(), identity, try s.LogTransaction.logGuard(basis), 20, 1024 * 1024, 1, 1024 * 1024);
    defer actions.deinit();
    try actions.put(.{ .statement = .{ .transaction = identity, .sequence = 1, .intent = @splat(9) }, .ordinal = 1, .action = .{ .queue_terminal = transfer } }, null);
    const directory = try actions.seal();
    const candidate = try owner.owner.evaluateTransaction(pin, directory, .{ .actions = 20, .payload_bytes = 1024 * 1024, .resident_bytes = 16 * 1024 * 1024, .last_statement = 1 }, null, null, policy.guard());
    try t.expectEqualDeep(before, owner.owner.root);
    const record: s.LogPartitionRecord.Record = .{ .definition = p.Growth.current_definition, .previous = owner.owner.commitment, .root = candidate.root, .action = .{ .operation = .{ .declared = initial.declared, .execution = null, .outcome = .{ .terminal = .{ .receipt = .{ .transfer = transfer, .accepted = candidate.root.position() }, .observed = clock.value.? } } } } };
    try record.validate(before.next_lsn);
    var encoded: [65536]u8 = undefined;
    _ = try wal.log().append(91, before.next_lsn, 1, 1, record.frameKind(), try s.LogPartitionRecord.encode(record, &.{}, &encoded));
    const puts = objects.puts;
    try t.expectError(error.InvalidLogPreparation, owner.recoverStep(policy.guard(), 1));
    try t.expectEqual(puts, objects.puts);
    try t.expectEqualDeep(before, owner.owner.root);
}

const TransactionVerification = struct {
    owner: *Queue,
    policy: *Policy,
    time_check: ?s.LogTransaction.DecisionTime = null,
    fn heldFence(raw: *anyopaque) !s.PublicationGuard.Fence {
        const self: *@This() = @ptrCast(@alignCast(raw));
        try t.expect(self.policy.held);
        return .{ .writer_epoch = self.policy.epoch, .policy_epoch = self.policy.epoch };
    }
    fn releaseHeld(_: *anyopaque) void {}
    fn participant(raw: *anyopaque, selected: p.Transaction.Participant) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        try t.expect(self.policy.held);
        try t.expect(selected == .log);
        try selected.log.guard.requireUnchanged(try s.LogTransaction.logGuard(self.owner.owner.root));
    }
    fn prepared(raw: *anyopaque, value: p.Transaction.Prepared) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        try t.expect(self.policy.held);
        self.time_check = try self.owner.verifyPrepared(value, .{ .context = self, .acquire = heldFence, .release = releaseHeld });
    }
    fn beforeDecision(raw: *anyopaque) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        try t.expect(self.policy.held);
        try self.owner.verifyDecisionTime(self.time_check orelse return error.MissingTransactionVerification);
    }
    fn callbacks(self: *@This()) s.TransactionDecisionLog.Verification {
        return .{ .context = self, .participant = participant, .prepared = prepared, .before_decision = beforeDecision };
    }
};

test "log transaction Queue decision rechecks frozen claims and live leases and recovers accepted ACK without a clock" {
    const Mode = enum { expired, commit, changed_lease, changed_predicate, changed_maximum };
    for (std.enums.values(Mode)) |mode| {
        const commit = mode == .commit;
        const changed = mode == .changed_lease or mode == .changed_predicate or mode == .changed_maximum;
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
        defer wal.deinit();
        var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
        defer objects.deinit();
        var declared = try declaration();
        defer declared.deinit();
        var policy: Policy = .{};
        var clock: Clock = .{};
        var configured = options;
        configured.clock = clock.source();
        const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
        var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
        defer owner.deinit() catch unreachable;
        _ = try owner.recoverStep(policy.guard(), 1);
        var bytes: [8192]u8 = undefined;
        const first = try request(&declared, 2, &bytes);
        _ = try owner.enqueue(initial.declared, first.append, first.payload, policy.guard());
        const claim = try owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(20), .maximum = if (mode == .changed_maximum) 2 else 1, .lease_ms = 100, .predicate = null }, policy.guard());
        const lease = try selectedLease(owner.owner.objects, claim, 0);
        const identity: p.Transaction.Identity = .{ .begin = operation(100), .branch = 1 };
        const basis = owner.owner.root;
        const pin = try owner.pinTransactionSource(initial.declared, identity, basis.position(), policy.guard());
        var actions = try s.LogTransactionActions.init(t.allocator, objects.objectStore(), identity, try s.LogTransaction.logGuard(basis), 20, 1024 * 1024, 1, 1024 * 1024);
        defer actions.deinit();
        const statement: p.Transaction.Statement = .{ .transaction = identity, .sequence = 1, .intent = @splat(9) };
        const added = try request(&declared, 3, &bytes);
        try actions.put(.{ .statement = statement, .ordinal = 1, .action = .{ .append = added.append } }, added.payload);
        try actions.put(.{ .statement = statement, .ordinal = 2, .action = .{ .queue_ack = .{ .operation = operation(21), .lease = lease, .action = .ack } } }, null);
        const directory = try actions.seal();
        const limits: s.LogTransaction.EvaluationLimits = .{ .actions = 20, .payload_bytes = 1024 * 1024, .resident_bytes = 16 * 1024 * 1024, .last_statement = 1 };

        const fixtures = @import("transaction_test_support.zig");
        var selected = try s.TransactionDirectory.init(t.allocator, objects.objectStore(), identity, .participants, 10, 1, 1024 * 1024);
        defer selected.deinit();
        try selected.put(.{ .participant = .{ .log = .{ .guard = try s.LogTransaction.logGuard(basis), .actions = directory } } });
        const participants = try selected.seal();
        var binding: s.TransactionDecisionLog.Binding = .{ .begin = fixtures.begin(participants), .attempt = fixtures.attempt(participants) };
        binding.begin.identity = identity;
        binding.begin.limits.resident_bytes = limits.resident_bytes;
        var frozen_claim = claim.claim;
        frozen_claim.maximum = 1;
        if (mode == .changed_lease) frozen_claim.lease_ms += 1;
        if (mode == .changed_predicate) frozen_claim.predicate = try p.QueuePredicate.init("different accepted selection");
        binding.begin.execution = .{ .realm = identity.begin.scope.realm, .pid = 7, .principal = identity.begin.principal, .generation = 1, .code = 1, .workload = null, .input = frozen_claim };
        binding.attempt.transaction = identity;
        binding.attempt.operation.principal = identity.begin.principal;
        var journal = try s.TransactionDecisionLog.init(t.allocator, wal.log(), objects.objectStore(), 99, binding);
        try journal.recover();
        try journal.freeze(policy.guard());
        const prepared = try owner.prepareTransaction(binding, 99, try s.LogTransaction.logGuard(basis), pin, directory, limits, policy.guard());
        var preparations = try s.TransactionDirectory.init(t.allocator, objects.objectStore(), identity, .preparations, 10, 1, 1024 * 1024);
        defer preparations.deinit();
        try preparations.put(.{ .prepared = prepared });
        const sealed = try preparations.seal();
        var verify: TransactionVerification = .{ .owner = &owner, .policy = &policy };
        if (!changed) {
            var incomplete_checks = verify.callbacks();
            incomplete_checks.before_decision = null;
            try t.expectError(error.MissingTransactionVerification, journal.commit(sealed, incomplete_checks, policy.guard()));
        }
        try t.expectEqual(@as(u64, 1), try wal.log().tail(99));
        if (changed) {
            try t.expectError(error.QueueClaimConflict, journal.commit(sealed, verify.callbacks(), policy.guard()));
            try t.expectEqual(@as(u64, 1), try wal.log().tail(99));
            _ = try journal.abort(policy.guard());
        } else if (commit) {
            _ = try journal.commit(sealed, verify.callbacks(), policy.guard());
        } else {
            // Time advances after the expensive prepare validation. The final
            // callback must catch expiry before the decision can be appended.
            clock.change = true;
            clock.after = .exact(201);
            try t.expectError(error.QueueLeaseExpired, journal.commit(sealed, verify.callbacks(), policy.guard()));
            clock.value = .{ .earliest_ms = 199, .latest_ms = 201 };
            try t.expectError(error.QueueTimeUnavailable, journal.commit(sealed, verify.callbacks(), policy.guard()));
            clock.value = .exact(201);
            try t.expectError(error.QueueLeaseExpired, journal.commit(sealed, verify.callbacks(), policy.guard()));
            try t.expectEqual(@as(u64, 1), try wal.log().tail(99));
            _ = try journal.abort(policy.guard());
        }
        try t.expectError(error.TransactionPrepared, owner.observe(initial.declared, policy.guard()));
        // Publication of an already accepted decision and its replay require no
        // current clock. The decision's guarded lease check is durable authority.
        clock.value = null;
        const decision = (try owner.resolveTransaction(policy.guard())).?;
        try t.expect((decision.outcome == .committed) == commit);
        try t.expectEqual(@as(u64, if (commit) 6 else 3), (try owner.observe(initial.declared, policy.guard())).next);
        var bitmap: s.BitmapDirectory = undefined;
        const items = index(&owner, &bitmap);
        const item = try items.item(owner.owner.root.queue.?, lease.offset);
        try t.expectEqual(if (commit) s.Tack.State.acked else .acquired, try items.state(owner.owner.root.queue.?, item));
        const final = owner.owner.root;
        try owner.deinit();
        owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
        while (!(try owner.recoverStep(policy.guard(), 1)).complete) {}
        try t.expectEqualDeep(final, owner.owner.root);
        try t.expect((try owner.operation(operation(21), policy.guard()) != null) == commit);
        try t.expect((try owner.operation(operation(3), policy.guard()) != null) == commit);
    }
}

test "queue partition cancellation fences late admission and preserves original accepted work on disk" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var fault: Fault = .{ .underlying = wal.log(), .lose_reply = false };
    var owner = try Queue.open(t.allocator, fault.log(), objects.objectStore(), initial, policy.guard(), options);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    const input = try request(&declared, 2, &bytes);
    const work: p.LogWorkload.QueueRequest = .{ .enqueue = input.append };
    const before = owner.owner.root;
    try t.expectEqual(@as(?s.LogEvidence.Record, null), try owner.operation(operation(2), policy.guard()));
    fault.lose_reply = true;
    try t.expectError(error.LogAppendUncertain, owner.cancel(initial.declared, work, policy.guard()));
    try t.expectError(error.LogRecoveryRequired, owner.operation(operation(2), policy.guard()));
    try owner.deinit();
    owner = try Queue.open(t.allocator, fault.log(), objects.objectStore(), initial, policy.guard(), options);
    while (!(try owner.recoverStep(policy.guard(), 1)).complete) {}
    const closed = (try owner.operation(operation(2), policy.guard())).?;
    try t.expect(closed.outcome == .closed);
    try closed.outcome.closed.requireQueue(work);
    try t.expectEqual(before.next_offset, owner.owner.root.next_offset);
    try t.expectEqual(before.changed_lsn, owner.owner.root.changed_lsn);
    try t.expectEqualDeep(before.clock_ms, owner.owner.root.clock_ms);
    try t.expectEqualDeep(before.queue, owner.owner.root.queue);
    const closed_root = owner.owner.root;
    try t.expectEqualDeep(closed, try owner.cancel(initial.declared, work, policy.guard()));
    try t.expectError(error.LogOperationConflict, owner.enqueue(initial.declared, input.append, input.payload, policy.guard()));
    var altered = work;
    altered.enqueue.payload.sha256[0] ^= 1;
    try t.expectError(error.DataIdentityConflict, owner.cancel(initial.declared, altered, policy.guard()));
    try t.expectEqualDeep(closed_root, owner.owner.root);
    policy.deny_at = policy.calls + 1;
    try t.expectError(error.PermissionDenied, owner.cancel(initial.declared, work, policy.guard()));
    try t.expectError(error.PermissionDenied, owner.operation(operation(2), policy.guard()));
    policy.deny_at = std.math.maxInt(usize);
    var accepted_input = try request(&declared, 3, &bytes);
    accepted_input.append.producer = null;
    const accepted_work: p.LogWorkload.QueueRequest = .{ .enqueue = accepted_input.append };
    const receipt = try owner.enqueue(initial.declared, accepted_input.append, accepted_input.payload, policy.guard());
    const accepted_root = owner.owner.root;
    const retained = try owner.cancel(initial.declared, accepted_work, policy.guard());
    try t.expectEqualDeep(receipt, retained.outcome.append);
    try t.expectEqualDeep(accepted_root, owner.owner.root);
    var retired_definition = declared.definition;
    retired_definition.revision += 1;
    retired_definition.retired = true;
    var retired = try s.LogDeclaration.prepare(t.allocator, retired_definition);
    defer retired.deinit();
    const current = try s.LogDeclaration.stage(objects.objectStore(), &retired);
    try t.expectEqualDeep(closed, try owner.cancel(current, work, policy.guard()));
    try t.expectEqualDeep(accepted_root, owner.owner.root);
}

fn predicateClaim(declared: *const s.LogDeclaration.Owned, target: q.Partition, id: u64, text: []const u8) !q.Claim {
    var prepared = try f.LogClaimSql.Prepared.init(t.allocator, text, declared.definition.schema, .transit, null);
    defer prepared.deinit();
    var bound = try prepared.bind(t.allocator, &.{}, null);
    defer bound.deinit();
    return .{ .target = target, .operation = operation(id), .maximum = 16, .lease_ms = 100, .predicate = try f.QueuePredicate.encode(t.allocator, target, declared.definition.schema, bound.fields, bound.plan.plan) };
}

test "queue predicate selection preserves FIFO original empty and lost replies across disk recovery" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{ .value = .exact(1000) };
    var configured = options;
    configured.clock = clock.source();
    configured.queue_visibility_rows = 1;
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var fault: Fault = .{ .underlying = wal.log() };
    var owner = try Queue.open(t.allocator, fault.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    const appended = try request(&declared, 2, &bytes);
    _ = try owner.enqueue(initial.declared, appended.append, appended.payload, policy.guard());
    // Offset 2 matches but cannot pass its nonmatching Alpha head at offset 0.
    const blocked = try predicateClaim(&declared, initial.target(), 3, "CLAIM * FROM tasks WHERE key <> 'Beta' AND _offset > 0 WITH LEASE '100ms'");
    try t.expect(!(try owner.claimReadiness(initial.declared, blocked, policy.guard())).available);
    const empty = try owner.claim(initial.declared, blocked, policy.guard());
    try t.expectEqual(@as(u32, 0), empty.rows);
    try t.expectEqual(@as(u64, 0), owner.owner.root.queue.?.active);
    const beta = try predicateClaim(&declared, initial.target(), 4, "CLAIM key, _receipt_handle FROM tasks WHERE key = 'bETA' OR _offset > 1 WITH LEASE '100ms'");
    try t.expect((try owner.claimReadiness(initial.declared, beta, policy.guard())).available);
    fault.lose_reply = true;
    try t.expectError(error.LogAppendUncertain, owner.claim(initial.declared, beta, policy.guard()));
    while (!(try owner.recoverStep(policy.guard(), 1)).complete) {}
    const receipt = try owner.claim(initial.declared, beta, policy.guard());
    try t.expectEqual(@as(u32, 1), receipt.rows);
    try t.expectEqual(@as(u64, 1), (try selectedLease(owner.owner.objects, receipt, 0)).offset);
    var changed = beta;
    changed.predicate = blocked.predicate;
    try t.expectError(error.QueueClaimConflict, owner.claim(initial.declared, changed, policy.guard()));
    // A new matching append cannot change an already accepted empty selection.
    var encoder = try s.LogBatch.Encoder.init(declared.definition.schema, operation(5), .queue, 1, &bytes);
    try encoder.append(.{ .cells = &.{ .{ .value = .{ .atom = .{ .bytes = "Gamma" } } }, .{ .value = .{ .atom = .{ .bytes = "payload" } } } } });
    const payload = try encoder.finish();
    _ = try owner.enqueue(initial.declared, .{ .target = initial.target(), .operation = operation(5), .kind = .queue, .producer = null, .rows = 1, .payload = s.LogBatch.content(payload) }, payload, policy.guard());
    const root = owner.owner.root;
    try owner.deinit();
    wal.deinit();
    objects.deinit();
    wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    policy.epoch = 2;
    clock.value = null;
    owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    while (!(try owner.recoverStep(policy.guard(), 1)).complete) {}
    try t.expectEqualDeep(root, owner.owner.root);
    try t.expectEqualDeep(receipt, try owner.claim(initial.declared, beta, policy.guard()));
    try t.expectEqualDeep(empty, try owner.claim(initial.declared, blocked, policy.guard()));
}

test "queue predicate budget and authorization refusals publish no partial selection" {
    var wal = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var base = try declaration();
    defer base.deinit();
    var definition = base.definition;
    definition.limits.read_rows = 1;
    var declared = try s.LogDeclaration.prepare(t.allocator, definition);
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{ .value = .exact(1000) };
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);
    var bytes: [8192]u8 = undefined;
    const appended = try request(&declared, 2, &bytes);
    _ = try owner.enqueue(initial.declared, appended.append, appended.payload, policy.guard());
    const claim = try predicateClaim(&declared, initial.target(), 3, "CLAIM * FROM tasks WHERE _offset >= 0 WITH LEASE '100ms'");
    const root = owner.owner.root;
    try t.expectError(error.QueuePredicateBudgetExceeded, owner.claimReadiness(initial.declared, claim, policy.guard()));
    try t.expectError(error.QueuePredicateBudgetExceeded, owner.claim(initial.declared, claim, policy.guard()));
    try t.expectEqualDeep(root, owner.owner.root);
    var one = claim;
    one.maximum = 1;
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.claim(initial.declared, one, policy.guard()));
    try t.expectEqualDeep(root, owner.owner.root);
    policy.deny_at = std.math.maxInt(usize);
    const accepted = try owner.claim(initial.declared, one, policy.guard());
    try t.expectEqual(@as(u32, 1), accepted.rows);
}

test "queue partition foreground lifecycle performs zero object puts until checkpoint and retains open claim sources" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{ .value = .exact(1000) };
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);

    const baseline_puts = objects.puts;
    var bytes: [8192]u8 = undefined;
    const first_batch = try request(&declared, 2, &bytes);
    _ = try owner.enqueue(initial.declared, first_batch.append, first_batch.payload, policy.guard());
    const open_claim = try owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(3), .maximum = 1, .lease_ms = 500, .predicate = null }, policy.guard());
    const open_lease = try selectedLease(owner.owner.objects, open_claim, 0);
    const filtered_claim = try predicateClaim(&declared, initial.target(), 4, "CLAIM * FROM tasks WHERE key = 'Alpha' WITH LEASE '100ms'");
    const claimed_beta = try owner.claim(initial.declared, filtered_claim, policy.guard());
    try t.expectEqual(@as(u32, 1), claimed_beta.rows);
    const beta_lease = try selectedLease(owner.owner.objects, claimed_beta, 0);
    clock.value = .exact(1010);
    const extended = try owner.settle(initial.declared, .{ .operation = operation(5), .lease = beta_lease, .action = .{ .extend = .{ .expires_ms = 1150 } } }, policy.guard());
    var renewed_beta = beta_lease;
    renewed_beta.expires_ms = extended.settlement.action.extend.expires_ms;
    clock.value = .exact(1020);
    _ = try owner.settle(initial.declared, .{ .operation = operation(6), .lease = renewed_beta, .action = .{ .nack = .{ .visible_ms = 1025 } } }, policy.guard());
    clock.value = .exact(1030);
    const reclaimed_beta = try owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(7), .maximum = 1, .lease_ms = 50, .predicate = filtered_claim.predicate }, policy.guard());
    const reclaimed_lease = try selectedLease(owner.owner.objects, reclaimed_beta, 0);
    clock.value = .exact(1100);
    try t.expect(try owner.expireOne(initial.declared, policy.guard()));
    _ = try owner.releaseClaimRead(initial.declared, .{ .operation = operation(8), .claim = claimed_beta }, policy.guard());
    var cancelled_batch = try request(&declared, 9, &bytes);
    cancelled_batch.append.producer = null;
    _ = try owner.cancel(initial.declared, .{ .enqueue = cancelled_batch.append }, policy.guard());
    while (try owner.scheduleMaintenanceUnit(initial.declared, 16, policy.guard())) {}

    // Advance batches root past open_claim's frozen source.batches before checkpointing.
    for (10..13) |op_id| {
        var extra = try request(&declared, op_id, &bytes);
        extra.append.producer = null;
        _ = try owner.enqueue(initial.declared, extra.append, extra.payload, policy.guard());
    }
    clock.value = .exact(1110);
    _ = try owner.settle(initial.declared, .{ .operation = operation(13), .lease = open_lease, .action = .ack }, policy.guard());
    _ = reclaimed_lease;

    // Zero TransitObjectStore PUTs occurred across the entire foreground and timer lifecycle!
    try t.expectEqual(baseline_puts, objects.puts);
    try t.expect(owner.hasPendingCheckpoint());
    try t.expect(owner.uncheckpointedFrames() >= 10);

    try t.expect(try owner.checkpointMaintenanceUnit(policy.guard()));
    try t.expect(objects.puts > baseline_puts);
    try t.expect(!owner.hasPendingCheckpoint());
    try t.expectEqual(@as(u64, 0), owner.uncheckpointedFrames());
    try t.expect(!try owner.checkpointMaintenanceUnit(policy.guard()));

    // Append post-checkpoint WAL delta, then verify cold recovery from LCHECK01 + WAL tail
    // and verify open_claim's unreleased pre-checkpoint source.batches remained reachable!
    var tail_batch = try request(&declared, 14, &bytes);
    tail_batch.append.producer = null;
    const pre_tail_puts = objects.puts;
    _ = try owner.enqueue(initial.declared, tail_batch.append, tail_batch.payload, policy.guard());
    try t.expectEqual(pre_tail_puts, objects.puts);
    const expected_root = owner.owner.root;
    try owner.deinit();

    owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    while (!(try owner.recoverStep(policy.guard(), 2)).complete) {}
    try t.expectEqualDeep(expected_root, owner.owner.root);
    var open_page = try owner.readClaimPage(initial.declared, .{ .receipt = open_claim, .next = 0 }, .{ .rows = 4, .encoded_bytes = 8192 }, t.allocator, policy.guard());
    defer open_page.deinit();
    try t.expectEqual(@as(usize, 1), open_page.rows().len);
    try t.expectEqual(@as(u64, 1), open_page.rows()[0].lease.original.offset);
    try t.expectEqual(p.QueueRead.State.acked, open_page.rows()[0].lease.state);
}

test "queue partition checkpoint watermarks coalesce or refuse without dropping idempotent retries or settlements" {
    var wal = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{ .value = .exact(1000) };
    var configured = options;
    configured.clock = clock.source();
    configured.queue_checkpoint_soft_frames = 2;
    configured.queue_checkpoint_hard_frames = 4;
    configured.queue_checkpoint_hard_mode = .refuse;
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var owner = try Queue.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);

    var bytes: [8192]u8 = undefined;
    var blocked_bytes: [8192]u8 = undefined;
    var first_receipt: q.AppendReceipt = undefined;
    for (0..3) |step| {
        var batch = try request(&declared, 2 + step, &bytes);
        batch.append.producer = null;
        const r = try owner.enqueue(initial.declared, batch.append, batch.payload, policy.guard());
        if (step == 0) first_receipt = r;
        if (step == 1) try t.expect(owner.needsCheckpoint());
    }
    const claimed = try owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(20), .maximum = 1, .lease_ms = 100, .predicate = null }, policy.guard());
    const lease = try selectedLease(owner.owner.objects, claimed, 0);
    try t.expectEqual(@as(u64, 4), owner.uncheckpointedFrames());

    // At hard watermark under .refuse, fresh enqueue and fresh claim refuse with QueueCheckpointBacklog.
    var blocked_batch = try request(&declared, 30, &blocked_bytes);
    blocked_batch.append.producer = null;
    const blocked_lsn = owner.owner.root.next_lsn;
    try t.expectError(error.QueueCheckpointBacklog, owner.enqueue(initial.declared, blocked_batch.append, blocked_batch.payload, policy.guard()));
    try t.expectError(error.QueueCheckpointBacklog, owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(31), .maximum = 1, .lease_ms = 100, .predicate = null }, policy.guard()));
    try t.expectEqual(blocked_lsn, owner.owner.root.next_lsn);

    // Idempotent retries of accepted operations and progress/closure operations still succeed!
    var retry_first = try request(&declared, 2, &bytes);
    retry_first.append.producer = null;
    try t.expectEqualDeep(first_receipt, try owner.enqueue(initial.declared, retry_first.append, retry_first.payload, policy.guard()));
    try t.expectEqualDeep(claimed, try owner.claim(initial.declared, claimed.claim, policy.guard()));
    clock.value = .exact(1010);
    _ = try owner.settle(initial.declared, .{ .operation = operation(32), .lease = lease, .action = .ack }, policy.guard());
    const settle_checkpoint = owner.owner.root.recovery.?;
    _ = try owner.releaseClaimRead(initial.declared, .{ .operation = operation(33), .claim = claimed }, policy.guard());
    try t.expectEqual(@as(u64, 2), owner.uncheckpointedFrames());

    // Switch to .coalesce, advance back to hard_frames, and verify fresh enqueue automatically checkpoints!
    owner.owner.options.queue_checkpoint_hard_mode = .coalesce;
    _ = try owner.enqueue(initial.declared, blocked_batch.append, blocked_batch.payload, policy.guard());
    var fourth_batch = try request(&declared, 34, &bytes);
    fourth_batch.append.producer = null;
    _ = try owner.enqueue(initial.declared, fourth_batch.append, fourth_batch.payload, policy.guard());
    try t.expectEqual(@as(u64, 4), owner.uncheckpointedFrames());
    var fifth_batch = try request(&declared, 35, &bytes);
    fifth_batch.append.producer = null;
    const coalesced = try owner.enqueue(initial.declared, fifth_batch.append, fifth_batch.payload, policy.guard());
    try t.expectEqual(owner.owner.root.next_lsn, coalesced.accepted.next_lsn);
    try t.expectEqual(@as(u64, 1), owner.uncheckpointedFrames());
    try t.expect(owner.owner.root.recovery.?.next_lsn > settle_checkpoint.next_lsn);
}

test "queue partition maintains deadline visibility and affinity caches incrementally without directory refills" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var declared = try declaration();
    defer declared.deinit();
    var policy: Policy = .{};
    var clock: Clock = .{ .value = .exact(1000) };
    var configured = options;
    configured.clock = clock.source();
    const initial = try initialize(wal.log(), objects.objectStore(), &policy, &declared);
    var allocations: f.memory.AllocationProbe = .{ .parent = t.allocator };
    defer t.expectEqual(@as(usize, 0), allocations.live_bytes) catch unreachable;
    var owner = try Queue.open(allocations.allocator(), wal.log(), objects.objectStore(), initial, policy.guard(), configured);
    defer owner.deinit() catch unreachable;
    _ = try owner.recoverStep(policy.guard(), 1);

    var bytes: [8192]u8 = undefined;
    const batch = try request(&declared, 2, &bytes);
    _ = try owner.enqueue(initial.declared, batch.append, batch.payload, policy.guard());
    const probe_claim: q.Claim = .{ .target = initial.target(), .operation = operation(99), .maximum = 1, .lease_ms = 100, .predicate = null };
    try t.expect((try owner.claimReadiness(initial.declared, probe_claim, policy.guard())).available);
    try t.expect(owner.owner.queue_visibility.matches(owner.owner.root.queue.?.items, owner.owner.root.queue.?.scheduled));

    const first_claim = try owner.claim(initial.declared, .{ .target = initial.target(), .operation = operation(3), .maximum = 2, .lease_ms = 100, .predicate = null }, policy.guard());
    const alpha = try selectedLease(owner.owner.objects, first_claim, 0);
    _ = try selectedLease(owner.owner.objects, first_claim, 1);
    _ = try owner.checkpoint(owner.owner.root.position(), policy.guard());
    try t.expect(!try owner.expireOne(initial.declared, policy.guard()));
    try t.expect(owner.owner.queue_deadlines.matches(owner.owner.root.queue.?.items, owner.owner.root.queue.?.active));
    try t.expect(owner.owner.queue_visibility.matches(owner.owner.root.queue.?.items, owner.owner.root.queue.?.scheduled));

    clock.value = .exact(1020);
    const extended = try owner.settle(initial.declared, .{ .operation = operation(4), .lease = alpha, .action = .{ .extend = .{ .expires_ms = 1300 } } }, policy.guard());
    try t.expect(owner.owner.queue_deadlines.matches(owner.owner.root.queue.?.items, owner.owner.root.queue.?.active));
    try t.expect(owner.owner.queue_visibility.matches(owner.owner.root.queue.?.items, owner.owner.root.queue.?.scheduled));

    // After settle(.extend), an un-due expireOne probe must consult the incremental DeadlineCache with zero disk object reads!
    const probe_reads = objects.range_reads;
    clock.value = .exact(1050);
    try t.expect(!try owner.expireOne(initial.declared, policy.guard()));
    try t.expectEqual(probe_reads, objects.range_reads);

    // Second item still expires at 1100; incremental DeadlineCache preserves the extended 1300 lease across expiry!
    clock.value = .exact(1100);
    try t.expect(try owner.expireOne(initial.declared, policy.guard()));
    try t.expect(owner.owner.queue_deadlines.matches(owner.owner.root.queue.?.items, owner.owner.root.queue.?.active));
    try t.expect(owner.owner.queue_visibility.matches(owner.owner.root.queue.?.items, owner.owner.root.queue.?.scheduled));

    const post_expiry_reads = objects.range_reads;
    clock.value = .exact(1200);
    try t.expect(!try owner.expireOne(initial.declared, policy.guard()));
    try t.expectEqual(post_expiry_reads, objects.range_reads);

    var renewed_alpha = alpha;
    renewed_alpha.expires_ms = extended.settlement.action.extend.expires_ms;
    clock.value = .exact(1210);
    _ = try owner.settle(initial.declared, .{ .operation = operation(5), .lease = renewed_alpha, .action = .ack }, policy.guard());
    try t.expect(owner.owner.queue_deadlines.matches(owner.owner.root.queue.?.items, owner.owner.root.queue.?.active));
    try t.expect(owner.owner.queue_visibility.matches(owner.owner.root.queue.?.items, owner.owner.root.queue.?.scheduled));
}
