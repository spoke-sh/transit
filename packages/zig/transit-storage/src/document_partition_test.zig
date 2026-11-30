const std = @import("std");
const t = std.testing;
const p = @import("transit_protocol");
const f = @import("transit_fuze");
const s = @import("root.zig");
const d = p.DataLifecycle;
const doc = p.DocumentOperation;

const Policy = struct {
    calls: usize = 0,
    deny_at: usize = std.math.maxInt(usize),
    epoch: u64 = 1,
    held: bool = false,
    fn guard(self: *Policy) s.PublicationGuard {
        return .{ .context = self, .acquire = acquire, .release = release };
    }
    fn acquire(context: *anyopaque) !s.PublicationGuard.Fence {
        const self: *Policy = @ptrCast(@alignCast(context));
        try t.expect(!self.held);
        self.calls += 1;
        if (self.calls >= self.deny_at) return error.PermissionDenied;
        self.held = true;
        return .{ .writer_epoch = self.epoch, .policy_epoch = self.epoch };
    }
    fn release(context: *anyopaque) void {
        const self: *Policy = @ptrCast(@alignCast(context));
        t.expect(self.held) catch unreachable;
        self.held = false;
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
const sample_columns = [_]f.TableSchema.Column{
    .{ .id = 1, .name = "doc_key", .type = .utf8, .nullable = false, .collation = .utf8_binary },
};

fn sampleDefinition() s.DocumentDeclaration.Definition {
    return .{
        .object = .{
            .scope = .{ .realm = 1, .resource = 2, .catalog = 3 },
            .branch = 1,
            .object = 505,
        },
        .revision = 1,
        .schema = .{
            .object = 505,
            .revision = 1,
            .next_column = 2,
            .columns = &sample_columns,
        },
        .configuration = .{
            .partitioning = .{ .count = 4, .key_column = 1, .hash = .sha256_64 },
            .profile = .causal_crdt,
            .shredding = .{
                .frequent_path_threshold = 64,
                .max_shredded_columns = 32,
                .default_collation = .utf8_binary,
            },
            .retention = .{ .max_age_ms = null, .merge_window_revisions = 16 },
        },
        .limits = .{
            .change_bytes = 65_536,
            .operations_per_change = 64,
            .path_depth = 32,
            .read_steps = 4096,
            .read_bytes = 262_144,
            .unresolved_conflicts = 16,
        },
        .properties = "doc-partition-props",
    };
}

fn operation(id: u64) d.Operation {
    return .{
        .scope = sampleDefinition().object.scope,
        .principal = 7,
        .operation = id,
    };
}

fn hashBytes(bytes: []const u8) [32]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return digest;
}

test "document read authority matches shared protocol fixture and rejects modified cursor" {
    const parsed = try p.Json.parseFromSlice(
        doc.SchemaTypes,
        t.allocator,
        doc.fixture_json,
    );
    defer parsed.deinit();
    const authority = try s.DocumentRead.Authority.init(@splat(7));
    try authority.verify(parsed.value.read_cursor);
    const re_signed = try authority.sign(parsed.value.read_cursor.read, parsed.value.read_cursor.coverage);
    try t.expectEqualDeep(parsed.value.read_cursor, re_signed);

    var tampered = parsed.value.read_cursor;
    tampered.coverage.bytes += 1;
    try t.expectError(error.InvalidDocumentCursor, authority.verify(tampered));
}

test "simulation: direct Document recovery checkpoints preserve the accepted WAL frontier" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();

    var owned_decl = try s.DocumentDeclaration.prepare(t.allocator, sampleDefinition());
    defer owned_decl.deinit();
    const declared = try s.DocumentDeclaration.stage(objects.objectStore(), &owned_decl);
    var policy: Policy = .{};
    const init_req: s.DocumentInitialization.Request = .{
        .definition = p.Growth.current_definition,
        .declared = declared,
        .operation = operation(1),
        .ordinal = 0,
        .partition = 111,
    };
    _ = try s.DocumentInitialization.initialize(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard());

    var owner = try s.DocumentPartition.open(
        t.allocator,
        wal.log(),
        objects.objectStore(),
        init_req,
        policy.guard(),
        .{ .read_secret = @splat(7) },
    );
    defer owner.deinit();

    var empty_basis: s.DocumentRecovery.Baseline = .{
        .definition = p.Growth.current_definition,
        .root = owner.root,
        .commitment = owner.commitment,
    };
    try empty_basis.validate();
    empty_basis.commitment[0] ^= 1;
    try t.expectError(error.InvalidDocumentRecovery, empty_basis.validate());
    empty_basis.commitment = owner.commitment;
    empty_basis.root.changed_next_lsn += 1;
    try t.expectError(error.InvalidDocumentRecovery, empty_basis.validate());

    const empty = try owner.checkpointRecovery(owner.root.position(), policy.guard());
    try t.expectEqual(@as(u64, 1), empty.next_lsn);
    try t.expectEqualDeep(empty, owner.root.recovery.?);
    const payload = "title";
    const mutation: doc.Mutation = .{
        .target = .{ .partition = init_req.target(), .document = @splat(0x21) },
        .operation = operation(2),
        .lineage = .{
            .profile = .causal_crdt,
            .merge_epoch = 1,
            .base_revision = 0,
            .parent_revision = null,
            .replica = .{ .id = @splat(0x31), .epoch = 1, .sequence = 1, .preceding_sequence = 0 },
            .raw_span = null,
        },
        .operations = 1,
        .payload = .{ .bytes = payload.len, .sha256 = hashBytes(payload) },
    };
    const original = try owner.applyMutation(mutation, payload, "present", 0, policy.guard());
    var random = std.Random.DefaultPrng.init(t.random_seed);
    for (0..8) |step| {
        const before = owner.root.position();
        const prior = owner.root.recovery;
        const repeat = prior != null and random.random().boolean();
        const requested: d.Position = if (repeat) .{ .partition = before.partition, .next_lsn = prior.?.next_lsn } else before;

        // Denying either observation or publication leaves the last accepted root authoritative.
        const deny = random.random().boolean();
        if (deny) {
            policy.deny_at = policy.calls + 1;
            try t.expectError(error.PermissionDenied, owner.checkpointRecovery(requested, policy.guard()));
            try t.expectEqual(before, owner.root.position());
            try t.expectEqualDeep(prior, owner.root.recovery);
            policy.deny_at = std.math.maxInt(usize);
        }
        const accepted = try owner.checkpointRecovery(requested, policy.guard());
        try t.expectEqual(requested.next_lsn, accepted.next_lsn);
        try t.expectEqualDeep(accepted, owner.root.recovery.?);
        try t.expectEqual(before.next_lsn + @intFromBool(!repeat), owner.root.next_lsn);
        if (repeat) try t.expectEqualDeep(prior.?, accepted);
        var reopened = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard(), .{ .read_secret = @splat(7) });
        defer reopened.deinit();
        try t.expectEqualDeep(owner.root, reopened.root);
        try t.expectEqual(owner.commitment, reopened.commitment);
        try t.expectEqualDeep(accepted, try reopened.checkpointRecovery(requested, policy.guard()));
        try t.expectEqualDeep(original, try reopened.applyMutation(mutation, payload, "present", 0, policy.guard()));
        if (t.environ.containsConstant("TRANSIT_SIMULATION_TRACE")) {
            std.debug.print("SIMULATION {{\"domain\":\"checkpoint\",\"step\":{d},\"repeat\":{},\"denied\":{},\"checkpoint\":{d},\"head\":{d}}}\n", .{ step, repeat, deny, accepted.next_lsn, reopened.root.next_lsn });
        }
    }
}

test "document partition disk recovery preserves mutations checkpoints retained reads and trimmed baselines" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();

    var owned_decl = try s.DocumentDeclaration.prepare(t.allocator, sampleDefinition());
    defer owned_decl.deinit();
    const declared = try s.DocumentDeclaration.stage(objects.objectStore(), &owned_decl);
    var policy: Policy = .{};
    const init_req: s.DocumentInitialization.Request = .{
        .definition = p.Growth.current_definition,
        .declared = declared,
        .operation = operation(1),
        .ordinal = 0,
        .partition = 111,
    };
    _ = try s.DocumentInitialization.initialize(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard());

    var owner = try s.DocumentPartition.open(
        t.allocator,
        wal.log(),
        objects.objectStore(),
        init_req,
        policy.guard(),
        .{ .read_secret = @splat(7) },
    );
    defer owner.deinit();

    const doc_id: [16]u8 = @splat(0x21);
    const rep_id: [16]u8 = @splat(0x31);
    const target: doc.Target = .{
        .partition = init_req.target(),
        .document = doc_id,
    };

    const payload1 = "delta-op-1";
    const state1 = "{\"title\":\"v1\"}";
    const mut1: doc.Mutation = .{
        .target = target,
        .operation = operation(2),
        .lineage = .{
            .profile = .causal_crdt,
            .merge_epoch = 1,
            .base_revision = 0,
            .parent_revision = null,
            .replica = .{ .id = rep_id, .epoch = 1, .sequence = 1, .preceding_sequence = 0 },
            .raw_span = null,
        },
        .operations = 1,
        .payload = .{ .bytes = payload1.len, .sha256 = hashBytes(payload1) },
    };
    const rec1 = try owner.applyMutation(mut1, payload1, state1, 0, policy.guard());
    try t.expectEqual(@as(u64, 1), rec1.accepted_revision);
    try t.expectEqual(@as(u64, 2), rec1.accepted.next_lsn);
    const appends_after_m1 = wal.appends;
    // Exact retry returns the original receipt without appending to the WAL.
    try t.expectEqualDeep(rec1, try owner.applyMutation(mut1, payload1, state1, 0, policy.guard()));
    try t.expectEqual(appends_after_m1, wal.appends);

    // Different mutation with the same operation ID conflicts.
    var conflicting_mut1 = mut1;
    conflicting_mut1.operations = 2;
    try t.expectError(
        error.DocumentMutationConflict,
        owner.applyMutation(conflicting_mut1, payload1, state1, 0, policy.guard()),
    );

    // Replica sequence gap is rejected before WAL append.
    const payload2 = "delta-op-2";
    const state2 = "{\"title\":\"v2\"}";
    var mut2: doc.Mutation = .{
        .target = target,
        .operation = operation(3),
        .lineage = .{
            .profile = .causal_crdt,
            .merge_epoch = 1,
            .base_revision = 1,
            .parent_revision = null,
            .replica = .{ .id = rep_id, .epoch = 1, .sequence = 3, .preceding_sequence = 2 },
            .raw_span = null,
        },
        .operations = 1,
        .payload = .{ .bytes = payload2.len, .sha256 = hashBytes(payload2) },
    };
    try t.expectError(
        error.DocumentReplicaSequenceGap,
        owner.applyMutation(mut2, payload2, state2, 0, policy.guard()),
    );
    mut2.lineage.replica = .{ .id = rep_id, .epoch = 1, .sequence = 2, .preceding_sequence = 1 };
    const rec2 = try owner.applyMutation(mut2, payload2, state2, 0, policy.guard());
    try t.expectEqual(@as(u64, 2), rec2.accepted_revision);

    // Finite merge-window checkpoint advances merge_epoch to 2 and retained_from to 2.
    const cp_req: doc.Checkpoint = .{
        .target = target,
        .operation = operation(4),
        .previous_epoch = 1,
        .next_epoch = 2,
        .retained_from = 2,
        .checkpoint_revision = 2,
        .checkpoint = .{ .bytes = state2.len, .sha256 = hashBytes(state2) },
    };
    const cp_rec = try owner.publishCheckpoint(cp_req, state2, policy.guard());
    try t.expectEqual(@as(u64, 2), cp_rec.cut.merge_epoch);
    try t.expectEqual(@as(u64, 2), cp_rec.cut.retained_from);
    try t.expectEqualDeep(cp_rec, try owner.publishCheckpoint(cp_req, state2, policy.guard()));

    // Stale merge_epoch or pruned base_revision is fenced.
    const payload3 = "delta-op-3";
    const state3 = "{\"title\":\"v3\"}";
    var mut3: doc.Mutation = .{
        .target = target,
        .operation = operation(5),
        .lineage = .{
            .profile = .causal_crdt,
            .merge_epoch = 1,
            .base_revision = 2,
            .parent_revision = null,
            .replica = .{ .id = rep_id, .epoch = 1, .sequence = 3, .preceding_sequence = 2 },
            .raw_span = null,
        },
        .operations = 1,
        .payload = .{ .bytes = payload3.len, .sha256 = hashBytes(payload3) },
    };
    try t.expectError(
        error.DocumentEpochFenced,
        owner.applyMutation(mut3, payload3, state3, 0, policy.guard()),
    );
    mut3.lineage.merge_epoch = 2;
    mut3.lineage.replica = .{ .id = rep_id, .epoch = 2, .sequence = 1, .preceding_sequence = 0 };
    mut3.lineage.base_revision = 1;
    try t.expectError(
        error.DocumentHistoryUnavailable,
        owner.applyMutation(mut3, payload3, state3, 0, policy.guard()),
    );
    mut3.lineage.base_revision = 2;
    const rec3 = try owner.applyMutation(mut3, payload3, state3, 0, policy.guard());
    try t.expectEqual(@as(u64, 3), rec3.accepted_revision);

    // Begin retained read for revisions 2..3.
    var read_req: doc.Read.Request = .{
        .target = target,
        .operation = operation(6),
        .from_revision = 1,
        .through_revision = 3,
        .max_steps = 16,
        .max_bytes = 4096,
    };
    try t.expectError(error.DocumentHistoryUnavailable, owner.beginRead(read_req, policy.guard()));
    read_req.from_revision = 2;
    const read_rec = try owner.beginRead(read_req, policy.guard());
    const cursor0 = try owner.readCursor(read_rec, policy.guard());
    try t.expect(!cursor0.coverage.complete);

    // Reopen from disk and resume read cursor.
    owner.deinit();
    wal.deinit();
    objects.deinit();
    wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    policy.epoch = 2;
    owner = try s.DocumentPartition.open(
        t.allocator,
        wal.log(),
        objects.objectStore(),
        init_req,
        policy.guard(),
        .{ .read_secret = @splat(7), .recovery_records = 1 },
    );

    try t.expect(!owner.ready);
    try t.expectError(error.DocumentRecoveryRequired, owner.readNextRevision(t.allocator, cursor0, policy.guard()));
    var recovery_steps: usize = 0;
    while (!owner.ready) : (recovery_steps += 1) {
        try t.expect(recovery_steps < 16);
        const progress = try owner.recoverStep(policy.guard(), 1);
        try t.expectEqual(@as(u16, 1), progress.examined);
        try t.expectEqual(owner.ready, progress.complete);
    }

    var step1 = (try owner.readNextRevision(t.allocator, cursor0, policy.guard())).?;
    defer step1.deinit(t.allocator);
    try t.expectEqual(@as(u64, 2), step1.revision);
    try t.expectEqualStrings(state2, step1.state);
    try t.expect(!step1.cursor.coverage.complete);

    var step2 = (try owner.readNextRevision(t.allocator, step1.cursor, policy.guard())).?;
    defer step2.deinit(t.allocator);
    try t.expectEqual(@as(u64, 3), step2.revision);
    try t.expectEqualStrings(state3, step2.state);
    try t.expect(step2.cursor.coverage.complete);
    try t.expectEqual(@as(?s.DocumentPartition.RevisionStep, null), try owner.readNextRevision(t.allocator, step2.cursor, policy.guard()));
    // A later fetch must not invalidate the earlier caller-owned state.
    try t.expectEqualStrings(state2, step1.state);

    // A live handle does not allow its receipt to be relabelled or another
    // Document to release it.
    var relabelled = read_rec;
    relabelled.accepted.next_lsn += 1;
    try t.expectError(error.DocumentReadConflict, owner.readCursor(relabelled, policy.guard()));
    var wrong_target = target;
    wrong_target.document = @splat(0x22);
    try t.expectError(error.DocumentTargetConflict, owner.releaseRead(.{
        .target = wrong_target,
        .operation = operation(20),
        .read = read_rec.handle(),
    }, policy.guard()));

    // Both budgets are cumulative. Refusal preserves the caller's cursor and
    // cannot turn the delivered prefix into successful terminal coverage.
    var bounded_req = read_req;
    bounded_req.operation = operation(21);
    bounded_req.max_steps = 1;
    const bounded_read = try owner.beginRead(bounded_req, policy.guard());
    const bounded_start = try owner.readCursor(bounded_read, policy.guard());
    var bounded_step = (try owner.readNextRevision(t.allocator, bounded_start, policy.guard())).?;
    defer bounded_step.deinit(t.allocator);
    try t.expect(!bounded_step.cursor.coverage.complete);
    try t.expectError(error.DocumentReadLimitExceeded, owner.readNextRevision(t.allocator, bounded_step.cursor, policy.guard()));
    var repeated = (try owner.readNextRevision(t.allocator, bounded_start, policy.guard())).?;
    defer repeated.deinit(t.allocator);
    try t.expectEqualDeep(bounded_step.cursor, repeated.cursor);
    try t.expectEqualStrings(bounded_step.state, repeated.state);

    bounded_req.operation = operation(22);
    bounded_req.max_steps = 16;
    bounded_req.max_bytes = state2.len + state3.len - 1;
    const byte_read = try owner.beginRead(bounded_req, policy.guard());
    var byte_step = (try owner.readNextRevision(t.allocator, try owner.readCursor(byte_read, policy.guard()), policy.guard())).?;
    defer byte_step.deinit(t.allocator);
    try t.expectError(error.DocumentReadLimitExceeded, owner.readNextRevision(t.allocator, byte_step.cursor, policy.guard()));

    // The rejected revision must not allocate its payload even when it alone
    // exceeds the request budget.
    bounded_req.operation = operation(23);
    bounded_req.max_bytes = state2.len - 1;
    const tiny_read = try owner.beginRead(bounded_req, policy.guard());
    const tiny_cursor = try owner.readCursor(tiny_read, policy.guard());
    var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.DocumentReadLimitExceeded, owner.readNextRevision(failing.allocator(), tiny_cursor, policy.guard()));
    try t.expectEqual(@as(usize, 0), failing.alloc_index);

    // Current authorization gates both a buffered state and an empty terminal
    // observation. The failed buffered read releases its output allocation.
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.readNextRevision(t.allocator, cursor0, policy.guard()));
    policy.deny_at = std.math.maxInt(usize);
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.readNextRevision(t.allocator, step2.cursor, policy.guard()));
    policy.deny_at = std.math.maxInt(usize);

    const release_req: doc.Read.Release = .{
        .target = target,
        .operation = operation(7),
        .read = read_rec.handle(),
    };
    const release_rec = try owner.releaseRead(release_req, policy.guard());
    try t.expectEqualDeep(release_rec, try owner.releaseRead(release_req, policy.guard()));
    try t.expectError(error.DocumentReadReleased, owner.readNextRevision(t.allocator, cursor0, policy.guard()));

    // Enumerate roots before checkpointing.
    {
        var roots = try s.DocumentStorageRoots.Cursor.init(init_req, owner.root.next_lsn);
        var count: usize = 0;
        while (true) {
            switch (try roots.step(t.allocator, wal.log(), objects.objectStore())) {
                .empty => unreachable,
                .root => count += 1,
                .complete => break,
            }
        }
        try t.expect(count >= 2);
    }

    // Archive, checkpoint recovery, trim WAL, and reopen from trimmed WAL.
    const archive_cov = try owner.archive(owner.root.position(), .{}, policy.guard());
    try t.expect(archive_cov.through > 1);
    try t.expectError(error.DocumentCheckpointRequired, owner.trimArchived(policy.guard()));
    const recovery_ref = try owner.checkpointRecovery(owner.root.position(), policy.guard());
    try t.expect(recovery_ref.next_lsn >= archive_cov.through);
    const trimmed_through = try owner.trimArchived(policy.guard());
    try t.expectEqual(archive_cov.through, trimmed_through);

    // Even after WAL trim past lsn 0, DocumentInitialization.observe and DocumentStorageRoots succeed.
    const observed_init = try s.DocumentInitialization.observe(
        t.allocator,
        wal.log(),
        objects.objectStore(),
        init_req,
        policy.guard(),
    );
    try t.expectEqual(init_req.partition, observed_init.accepted.partition);
    {
        var roots = try s.DocumentStorageRoots.Cursor.init(init_req, owner.root.next_lsn);
        var count: usize = 0;
        while (true) {
            switch (try roots.step(t.allocator, wal.log(), objects.objectStore())) {
                .empty => unreachable,
                .root => count += 1,
                .complete => break,
            }
        }
        try t.expect(count >= 2);
    }

    owner.deinit();
    owner = try s.DocumentPartition.open(
        t.allocator,
        wal.log(),
        objects.objectStore(),
        init_req,
        policy.guard(),
        .{ .read_secret = @splat(7) },
    );
    try t.expectEqualDeep(rec3, try owner.applyMutation(mut3, payload3, state3, 0, policy.guard()));
}

test "document recovery bounds replay scratch and fences interrupted or invalid history" {
    // The disk test above owns persistence evidence; this memory fixture isolates
    // scratch growth across a longer replay without provider I/O allocations.
    var wal = s.LocalWal.LocalWal.initMemory(t.allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(t.allocator);
    defer objects.deinit();
    var definition = try s.DocumentDeclaration.prepare(t.allocator, sampleDefinition());
    defer definition.deinit();
    const declared = try s.DocumentDeclaration.stage(objects.objectStore(), &definition);
    var policy: Policy = .{};
    const initial: s.DocumentInitialization.Request = .{
        .definition = p.Growth.current_definition,
        .declared = declared,
        .operation = operation(1),
        .ordinal = 0,
        .partition = 112,
    };
    _ = try s.DocumentInitialization.initialize(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard());
    const options: s.DocumentPartition.Options = .{ .read_secret = @splat(9), .recovery_records = 1 };
    var owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), options);
    defer owner.deinit();
    const payload = "replay-payload";
    const state = "replay-state";
    var mutation: doc.Mutation = .{
        .target = .{ .partition = initial.target(), .document = @splat(0x33) },
        .operation = operation(2),
        .lineage = .{
            .profile = .causal_crdt,
            .merge_epoch = 1,
            .base_revision = 0,
            .parent_revision = null,
            .replica = .{ .id = @splat(0x44), .epoch = 1, .sequence = 1, .preceding_sequence = 0 },
            .raw_span = null,
        },
        .operations = 1,
        .payload = .{ .bytes = payload.len, .sha256 = hashBytes(payload) },
    };
    var last: doc.MutationReceipt = undefined;
    for (0..40) |index| {
        mutation.operation = operation(index + 2);
        mutation.lineage.base_revision = index;
        mutation.lineage.replica.?.sequence = index + 1;
        mutation.lineage.replica.?.preceding_sequence = index;
        last = try owner.applyMutation(mutation, payload, state, 0, policy.guard());
    }
    const appends = wal.appends;
    owner.deinit();
    owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), initial, policy.guard(), options);
    try t.expectEqual(@as(u64, 2), owner.root.next_lsn);
    try t.expect(!owner.ready);
    try t.expectError(error.DocumentRecoveryRequired, owner.applyMutation(mutation, payload, state, 0, policy.guard()));
    try t.expectError(error.InvalidDocumentRecoveryBudget, owner.recoverStep(policy.guard(), 0));
    try t.expectError(error.InvalidDocumentRecoveryBudget, owner.recoverStep(policy.guard(), 257));

    // Revoke after decoding a record but before installing it. Neither readiness
    // nor the published replay position may advance on that refusal.
    const before = owner.root.position();
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.recoverStep(policy.guard(), 1));
    try t.expectEqualDeep(before, owner.root.position());
    try t.expect(!owner.ready);
    policy.deny_at = std.math.maxInt(usize);

    // Warm the largest frame/JSON workspace using single-record steps, then
    // replay the remaining 24 records together. Scratch must not scale with the
    // number of records in a call. Allow allocator growth to its next capacity.
    var warm_capacity: usize = owner.scratch.queryCapacity();
    for (0..15) |_| {
        const progress = try owner.recoverStep(policy.guard(), 1);
        try t.expectEqual(@as(u16, 1), progress.examined);
        try t.expect(!progress.complete);
        warm_capacity = @max(warm_capacity, owner.scratch.queryCapacity());
    }
    const complete = try owner.recoverStep(policy.guard(), 32);
    try t.expectEqual(@as(u16, 24), complete.examined);
    try t.expect(complete.complete);
    try t.expectEqual(@as(u64, 41), complete.position.next_lsn);
    try t.expect(owner.scratch.queryCapacity() <= warm_capacity * 2);
    try t.expectEqualDeep(last, try owner.applyMutation(mutation, payload, state, 0, policy.guard()));
    try t.expectEqual(appends, wal.appends);

    // A failed recovery call also fences an owner that had previously been ready.
    policy.deny_at = policy.calls + 1;
    try t.expectError(error.PermissionDenied, owner.recoverStep(policy.guard(), 1));
    try t.expect(!owner.ready);
    policy.deny_at = std.math.maxInt(usize);
    try t.expect((try owner.recoverStep(policy.guard(), 1)).complete);

    // Invalid history fails open with exactly one cleanup of its moved TreeStore.
    // The testing allocator detects leaks and the former double-free error path.
    var invalid_root = owner.root;
    invalid_root.next_lsn += 1;
    var buffer: [s.DocumentPartitionRecord.max_bytes]u8 = undefined;
    const bytes = try s.DocumentPartitionRecord.encode(.{
        .definition = p.Growth.current_definition,
        .previous_commitment = @splat(0x55),
        .root = invalid_root,
        .action = .{ .declaration = declared },
        .evidence = null,
    }, &buffer);
    _ = try wal.log().append(initial.partition, owner.root.next_lsn, 1, 1, .manifest_checkpoint, bytes);
    try t.expectError(error.InvalidDocumentPartitionRecord, s.DocumentPartition.open(
        t.allocator,
        wal.log(),
        objects.objectStore(),
        initial,
        policy.guard(),
        .{ .read_secret = @splat(9) },
    ));
}

test "document partition evaluates causal trees pages large values and recovers change aliases on disk" {
    const logical = @import("transit_document").LogicalChange;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var owned = try s.DocumentDeclaration.prepare(t.allocator, sampleDefinition());
    defer owned.deinit();
    const declared = try s.DocumentDeclaration.stage(objects.objectStore(), &owned);
    var policy: Policy = .{};
    const init_req: s.DocumentInitialization.Request = .{ .definition = p.Growth.current_definition, .declared = declared, .operation = operation(1), .ordinal = 0, .partition = 111 };
    _ = try s.DocumentInitialization.initialize(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard());
    var owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard(), .{ .read_secret = @splat(7) });
    defer owner.deinit();
    const header: logical.Header = .{ .definition = p.Growth.definition_bytes, .document = @splat(0x81), .replica = @splat(0x91), .epoch = 1, .sequence = 1, .preceding_sequence = 0, .operations = 12 };
    const long_name: [160]u8 = @splat('n');
    const long_value: [5000]u8 = @splat('v');
    var ops: [12]logical.Operation = undefined;
    var names: [10][2]u8 = undefined;
    ops[0] = .{ .field = "nested", .value = .{ .kind = .map } };
    ops[1] = .{ .object = header.dot(0), .field = &long_name, .value = .{ .kind = .string, .bytes = &long_value } };
    for (ops[2..], &names, 0..) |*op, *name, i| {
        name.* = .{ 'f', @as(u8, @intCast(i)) + '0' };
        op.* = .{ .field = name, .value = .{ .kind = .null_value } };
    }
    var buffer: [16384]u8 = undefined;
    const bytes = try logical.encode(header, &ops, &buffer);
    const target: doc.Target = .{ .partition = init_req.target(), .document = header.document };
    const mutation: doc.Mutation = .{ .target = target, .operation = operation(2), .lineage = .{ .profile = .causal_crdt, .merge_epoch = 1, .base_revision = 0, .parent_revision = null, .replica = .{ .id = header.replica, .epoch = 1, .sequence = 1, .preceding_sequence = 0 }, .raw_span = null }, .operations = header.operations, .payload = .{ .bytes = bytes.len, .sha256 = hashBytes(bytes) } };
    const absent_replica = try owner.resynchronize(target, header.replica, policy.guard());
    try t.expect(absent_replica.head == null and absent_replica.predecessor == null);
    const before = wal.appends;
    var fault: Fault = .{ .underlying = wal.log(), .lose_reply = true };
    owner.log = fault.log();
    try t.expectError(error.DocumentAppendUncertain, owner.applyCausal(mutation, bytes, policy.guard()));
    try t.expectEqual(before + 1, wal.appends);
    try t.expect(!owner.ready);
    owner.deinit();
    wal.deinit();
    objects.deinit();
    wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard(), .{ .read_secret = @splat(7), .recovery_records = 1 });
    while (!(try owner.recoverStep(policy.guard(), 1)).complete) {}
    const first = try owner.applyCausal(mutation, bytes, policy.guard());
    try t.expectEqual(@as(u64, 1), first.accepted_revision);
    try t.expectEqual(@as(u16, 0), first.unresolved_conflicts);
    try t.expectEqual(@as(u64, 0), wal.appends);
    const replay_appends = wal.appends;
    var alias = mutation;
    alias.operation = operation(3);
    const duplicate = try owner.applyCausal(alias, bytes, policy.guard());
    try t.expectEqual(first.accepted_revision, duplicate.accepted_revision);
    try t.expectEqualDeep(first.state, duplicate.state);
    try t.expectEqual(replay_appends + 1, wal.appends);
    try t.expectEqualDeep(duplicate, try owner.applyCausal(alias, bytes, policy.guard()));
    const read = try owner.beginRead(.{ .target = target, .operation = operation(4), .from_revision = 1, .through_revision = 1, .max_steps = 4096, .max_bytes = 6000 }, policy.guard());
    const original_change = (try owner.acceptedChange(t.allocator, read, 6000, policy.guard())).mutation;
    defer t.allocator.free(original_change.payload);
    try t.expectEqualDeep(first, original_change.receipt);
    try t.expectEqualSlices(u8, bytes, original_change.payload);
    try t.expectError(error.DocumentReadLimitExceeded, owner.acceptedChange(t.allocator, read, bytes.len - 1, policy.guard()));
    const sync = try owner.resynchronize(target, header.replica, policy.guard());
    try t.expectEqualDeep(read.cut, sync.head.?.live.cut);
    try t.expectEqualDeep(mutation.lineage.replica.?, sync.predecessor.?.replica);
    try t.expect((try owner.resynchronize(target, @splat(0xe9), policy.guard())).predecessor == null);
    const path: []const []const u8 = &.{ "nested", &long_name };
    var cursor = try owner.causalCursor(read, path, null, policy.guard());
    var tampered = cursor;
    tampered.offset = 240;
    try t.expectError(error.InvalidDocumentCursor, owner.readCausalPage(tampered, path, policy.guard()));
    try t.expectError(error.InvalidDocumentCursor, owner.readCausalPage(cursor, &.{"f0"}, policy.guard()));
    var consumed: usize = 0;
    while (try owner.readCausalPage(cursor, path, policy.guard())) |page| {
        try t.expectEqual(.value, page.status);
        try t.expectEqual(logical.Kind.string, page.kind.?);
        try t.expectEqual(consumed, page.offset);
        try t.expectEqualSlices(u8, long_value[consumed..][0..page.data.len], page.data.slice());
        consumed += page.data.len;
        cursor = page.cursor;
    }
    try t.expectEqual(long_value.len, consumed);
    try t.expect(cursor.complete);
    var null_cursor = try owner.causalCursor(read, &.{"f0"}, null, policy.guard());
    const null_page = (try owner.readCausalPage(null_cursor, &.{"f0"}, policy.guard())).?;
    try t.expectEqual(.null_value, null_page.status);
    null_cursor = null_page.cursor;
    try t.expect((try owner.readCausalPage(null_cursor, &.{"f0"}, policy.guard())) == null);
    const missing = try owner.causalCursor(read, &.{"absent"}, null, policy.guard());
    try t.expectEqual(.missing, (try owner.readCausalPage(missing, &.{"absent"}, policy.guard())).?.status);
    const wrong_type = try owner.causalCursor(read, &.{ "f0", "child" }, null, policy.guard());
    try t.expectEqual(.type_error, (try owner.readCausalPage(wrong_type, &.{ "f0", "child" }, policy.guard())).?.status);
    const fresh = try owner.causalCursor(read, path, null, policy.guard());
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.readCausalPage(fresh, path, policy.guard()));
    policy.deny_at = std.math.maxInt(usize);
    const short_read = try owner.beginRead(.{ .target = target, .operation = operation(5), .from_revision = 1, .through_revision = 1, .max_steps = 4096, .max_bytes = 100 }, policy.guard());
    try t.expectError(error.DocumentReadLimitExceeded, owner.readCausalPage(try owner.causalCursor(short_read, path, null, policy.guard()), path, policy.guard()));
    const short_steps = try owner.beginRead(.{ .target = target, .operation = operation(20), .from_revision = 1, .through_revision = 1, .max_steps = 1, .max_bytes = 6000 }, policy.guard());
    try t.expectError(error.DocumentReadLimitExceeded, owner.readCausalPage(try owner.causalCursor(short_steps, path, null, policy.guard()), path, policy.guard()));
    var foreign_buffer: [16384]u8 = undefined;
    @memcpy(foreign_buffer[0..bytes.len], bytes);
    foreign_buffer[8] ^= 1;
    const foreign_bytes = foreign_buffer[0..bytes.len];
    var foreign = mutation;
    foreign.operation = operation(21);
    foreign.payload = .{ .bytes = foreign_bytes.len, .sha256 = hashBytes(foreign_bytes) };
    try t.expectError(error.IncompatibleDefinition, owner.applyCausal(foreign, foreign_bytes, policy.guard()));
    var next_header = header;
    next_header.sequence = 2;
    next_header.preceding_sequence = 1;
    next_header.operations = 1;
    var next_buffer: [1024]u8 = undefined;
    const next_bytes = try logical.encode(next_header, &.{.{ .object = header.dot(0), .field = &long_name, .observed = &header.dot(1).bytes(), .value = .{ .kind = .string } }}, &next_buffer);
    var next_mutation = mutation;
    next_mutation.operation = operation(8);
    next_mutation.operations = 1;
    next_mutation.lineage.base_revision = 1;
    next_mutation.lineage.replica.?.sequence = 2;
    next_mutation.lineage.replica.?.preceding_sequence = 1;
    next_mutation.payload = .{ .bytes = next_bytes.len, .sha256 = hashBytes(next_bytes) };
    const second = try owner.applyCausal(next_mutation, next_bytes, policy.guard());
    try t.expectEqual(@as(u64, 2), second.accepted_revision);
    try t.expectEqualSlices(u8, long_value[0..240], (try owner.readCausalPage(fresh, path, policy.guard())).?.data.slice());
    var concurrent_header = header;
    concurrent_header.replica[15] += 1;
    concurrent_header.operations = 1;
    var concurrent_buffer: [1024]u8 = undefined;
    const concurrent_bytes = try logical.encode(concurrent_header, &.{.{ .object = header.dot(0), .field = &long_name, .value = .{ .kind = .string, .bytes = "concurrent" } }}, &concurrent_buffer);
    var concurrent = mutation;
    concurrent.operation = operation(9);
    concurrent.operations = 1;
    concurrent.lineage.base_revision = 1;
    concurrent.lineage.replica.?.id = concurrent_header.replica;
    concurrent.payload = .{ .bytes = concurrent_bytes.len, .sha256 = hashBytes(concurrent_bytes) };
    const third = try owner.applyCausal(concurrent, concurrent_bytes, policy.guard());
    try t.expectEqual(@as(u64, 3), third.accepted_revision);
    try t.expectEqual(@as(u16, 1), third.unresolved_conflicts);
    const conflict_read = try owner.beginRead(.{ .target = target, .operation = operation(10), .from_revision = 3, .through_revision = 3, .max_steps = 4096, .max_bytes = 6000 }, policy.guard());
    const tx_pin = try owner.pinTransaction(.{ .begin = operation(670), .branch = 1 }, owner.root.position(), policy.guard());
    const tx_source = try owner.inspectTransactionPin(tx_pin, policy.guard());
    const read_path: s.DocumentTransaction.Read = .{ .causal_path = .{ .target = target, .path = path } };
    const tx_conflict = (try owner.readTransaction(t.allocator, tx_source, tx_pin, null, read_path, policy.guard())).causal_path;
    try t.expectEqual(.conflict, tx_conflict.status.?);
    try t.expectEqual(2, tx_conflict.alternatives);
    const absent = try owner.readTransaction(t.allocator, tx_source, tx_pin, null, .{ .causal_path = .{ .target = target, .path = &.{"absent_field"} } }, policy.guard());
    try t.expectEqual(.missing, absent.causal_path.status.?);
    try t.expectEqual(0, absent.causal_path.alternatives);
    const conflict_first = (try owner.readCausalPage(try owner.causalCursor(conflict_read, path, null, policy.guard()), path, policy.guard())).?;
    try t.expectEqual(.conflict, conflict_first.status);
    try t.expectEqual(@as(u32, 2), conflict_first.alternatives);
    try t.expectEqual(@as(u16, 0), conflict_first.data.len);
    try t.expect(!conflict_first.cursor.complete);
    const conflict_last = (try owner.readCausalPage(conflict_first.cursor, path, policy.guard())).?;
    try t.expectEqualStrings("concurrent", conflict_last.data.slice());
    try t.expect(conflict_last.cursor.complete);
    var late_alias = mutation;
    late_alias.operation = operation(11);
    try t.expectEqual(@as(u64, 1), (try owner.applyCausal(late_alias, bytes, policy.guard())).accepted_revision);
    // A bad dependency after a valid first edit cannot publish a prefix.
    var invalid_header = next_header;
    invalid_header.sequence = 3;
    invalid_header.preceding_sequence = 2;
    invalid_header.operations = 2;
    var invalid_buffer: [1024]u8 = undefined;
    const invalid_bytes = try logical.encode(invalid_header, &.{
        .{ .field = "unpublished", .value = .{ .kind = .null_value } },
        .{ .object = .{ .replica = @splat(0xef), .sequence = 99 }, .field = "missing-parent", .value = .{ .kind = .map } },
    }, &invalid_buffer);
    var invalid_dependency = next_mutation;
    invalid_dependency.operation = operation(12);
    invalid_dependency.operations = 2;
    invalid_dependency.lineage.replica.?.sequence = 3;
    invalid_dependency.lineage.replica.?.preceding_sequence = 2;
    invalid_dependency.payload = .{ .bytes = invalid_bytes.len, .sha256 = hashBytes(invalid_bytes) };
    const before_refusal = wal.appends;
    try t.expectError(error.DocumentDependencyMissing, owner.applyCausal(invalid_dependency, invalid_bytes, policy.guard()));
    try t.expectEqual(before_refusal, wal.appends);
    var forged = mutation;
    forged.operation = operation(6);
    try t.expectError(error.DocumentLogicalEvaluationRequired, owner.applyMutation(forged, bytes, "supplied state", 0, policy.guard()));
    const appends = wal.appends;
    var invalid = mutation;
    invalid.operation = operation(7);
    invalid.payload = .{ .bytes = bytes.len - 1, .sha256 = hashBytes(bytes[0 .. bytes.len - 1]) };
    try t.expectError(error.InvalidDocumentEncoding, owner.applyCausal(invalid, bytes[0 .. bytes.len - 1], policy.guard()));
    try t.expectEqual(appends, wal.appends);
    owner.deinit();
    owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard(), .{ .read_secret = @splat(7) });
    try t.expectEqualDeep(duplicate, try owner.applyCausal(alias, bytes, policy.guard()));
    try t.expect((try owner.readCausalPage(cursor, path, policy.guard())) == null);
    const old_cut = conflict_read.cut;
    var checkpoint_buffer: [s.DocumentLogicalState.max_bytes]u8 = undefined;
    const checkpoint_bytes = try owner.previewCheckpoint(target, old_cut, &checkpoint_buffer, policy.guard());
    const checkpoint: doc.Checkpoint = .{ .target = target, .operation = operation(101), .previous_epoch = 1, .next_epoch = 2, .retained_from = 3, .checkpoint_revision = 3, .checkpoint = .{ .bytes = checkpoint_bytes.len, .sha256 = hashBytes(checkpoint_bytes) } };
    const epoch_two = try owner.publishCheckpoint(checkpoint, checkpoint_bytes, policy.guard());
    owner.deinit();
    owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard(), .{ .read_secret = @splat(7) });
    try t.expectEqualDeep(tx_conflict, (try owner.readTransaction(t.allocator, try owner.inspectTransactionPin(tx_pin, policy.guard()), tx_pin, null, read_path, policy.guard())).causal_path);
    try owner.releaseTransactionPin(tx_pin, policy.guard());
    try t.expectEqualDeep(epoch_two, try owner.publishCheckpoint(checkpoint, checkpoint_bytes, policy.guard()));
    try t.expectEqualDeep(conflict_first, (try owner.readCausalPage(try owner.causalCursor(conflict_read, path, null, policy.guard()), path, policy.guard())).?);
    const checkpoint_read = try owner.beginRead(.{ .target = target, .operation = operation(102), .from_revision = 3, .through_revision = 3, .max_steps = 4096, .max_bytes = 6000 }, policy.guard());
    try t.expectEqualDeep(epoch_two.cut, (try owner.acceptedChange(t.allocator, checkpoint_read, 6000, policy.guard())).checkpoint);
    const old_change = (try owner.acceptedChange(t.allocator, conflict_read, 6000, policy.guard())).mutation;
    defer t.allocator.free(old_change.payload);
    try t.expectEqualDeep(third, old_change.receipt);
    try t.expectEqualSlices(u8, concurrent_bytes, old_change.payload);
    try t.expect((try owner.resynchronize(target, header.replica, policy.guard())).predecessor == null);
    const restored = (try owner.readCausalPage(try owner.causalCursor(checkpoint_read, path, null, policy.guard()), path, policy.guard())).?;
    try t.expectEqual(.conflict, restored.status);
    try t.expectEqual(2, restored.alternatives);
    try t.expect(std.mem.allEqual(u8, &restored.dot.?.replica, 0));
    const restored_last = (try owner.readCausalPage(restored.cursor, path, policy.guard())).?;
    try t.expectEqualStrings("concurrent", restored_last.data.slice());
    try t.expect(restored.dot.?.sequence < restored_last.dot.?.sequence);
    const nested_path = [_][]const u8{"nested"};
    const parent = (try owner.readCausalPage(try owner.causalCursor(checkpoint_read, &nested_path, null, policy.guard()), &nested_path, policy.guard())).?.dot.?;
    var observed: [52]u8 = undefined;
    observed[0..26].* = restored.dot.?.bytes();
    observed[26..52].* = restored_last.dot.?.bytes();
    var epoch_header = header;
    epoch_header.operations = 1;
    epoch_header.epoch = 2;
    var epoch_buffer: [2048]u8 = undefined;
    const resolved = try logical.encode(epoch_header, &.{.{ .object = parent, .field = &long_name, .observed = &observed, .value = .{ .kind = .string, .bytes = "resolved" } }}, &epoch_buffer);
    var epoch_mutation = mutation;
    epoch_mutation.operation = operation(103);
    epoch_mutation.operations = 1;
    epoch_mutation.lineage.merge_epoch = 2;
    epoch_mutation.lineage.base_revision = 3;
    epoch_mutation.lineage.replica.?.epoch = 2;
    epoch_mutation.payload = .{ .bytes = resolved.len, .sha256 = hashBytes(resolved) };
    const updated = try owner.applyCausal(epoch_mutation, resolved, policy.guard());
    try t.expectEqual(4, updated.accepted_revision);
    try t.expectEqual(0, updated.unresolved_conflicts);
    const historical = try owner.beginRead(.{ .target = target, .operation = operation(104), .from_revision = 3, .through_revision = 3, .max_steps = 4096, .max_bytes = 6000 }, policy.guard());
    try t.expectEqual(4, historical.cut.accepted_revision);
    try t.expectEqualDeep(epoch_two.cut, (try owner.acceptedChange(t.allocator, historical, 6000, policy.guard())).checkpoint);
    try t.expectEqualDeep(restored.dot, (try owner.readCausalPage(try owner.causalCursor(historical, path, null, policy.guard()), path, policy.guard())).?.dot);
    try t.expectEqualDeep(epoch_mutation.lineage.replica.?, (try owner.resynchronize(target, header.replica, policy.guard())).predecessor.?.replica);
    policy.deny_at = policy.calls + 1;
    try t.expectError(error.PermissionDenied, owner.acceptedChange(t.allocator, read, 6000, policy.guard()));
    try t.expectError(error.PermissionDenied, owner.resynchronize(target, header.replica, policy.guard()));
    policy.deny_at = std.math.maxInt(usize);
    try t.expectEqualDeep(first, try owner.applyCausal(mutation, bytes, policy.guard()));
    _ = try owner.releaseRead(.{ .target = target, .operation = operation(13), .read = read.handle() }, policy.guard());
    try t.expectError(error.DocumentReadReleased, owner.acceptedChange(t.allocator, read, 6000, policy.guard()));
    try t.expectError(error.DocumentReadReleased, owner.readCausalPage(cursor, path, policy.guard()));
}

test "document list and text pages preserve anchors conflicts UTF-8 and signed pins through checkpoint recovery" {
    const logical = @import("transit_document").LogicalChange;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var owned = try s.DocumentDeclaration.prepare(t.allocator, sampleDefinition());
    defer owned.deinit();
    const declared = try s.DocumentDeclaration.stage(objects.objectStore(), &owned);
    var policy: Policy = .{};
    const init_req: s.DocumentInitialization.Request = .{ .definition = p.Growth.current_definition, .declared = declared, .operation = operation(1), .ordinal = 0, .partition = 111 };
    _ = try s.DocumentInitialization.initialize(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard());
    var owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard(), .{ .read_secret = @splat(7) });
    defer owner.deinit();
    const header: logical.Header = .{ .definition = p.Growth.definition_bytes, .document = @splat(0x81), .replica = @splat(0x91), .epoch = 1, .sequence = 1, .preceding_sequence = 0, .operations = 15 };
    const a = header.dot(0);
    const b = header.dot(1);
    const first_span = header.dot(2);
    const first_item = header.dot(3);
    const prefix: [239]u8 = @splat('a');
    const value = prefix ++ "猫z".*;
    const ops = [_]logical.Operation{
        .{ .field = "text", .value = .{ .kind = .text } },
        .{ .field = "list", .value = .{ .kind = .list } },
        .{ .object = a, .sequence = .{ .insert = .{} }, .value = .{ .kind = .string, .bytes = &value } },
        .{ .object = b, .sequence = .{ .insert = .{} }, .value = .{ .kind = .string, .bytes = "deleted" } },
        .{ .object = b, .sequence = .{ .insert = .{ .span = first_item, .offset = 1 } }, .value = .{ .kind = .string, .bytes = "first" } },
        .{ .object = b, .sequence = .{ .erase = .{ .span = first_item, .start = 0, .end = 1 } }, .value = null },
        .{ .object = b, .sequence = .{ .set = header.dot(4) }, .value = .{ .kind = .string, .bytes = "second" } },
        .{ .object = a, .sequence = .{ .erase = .{ .span = first_span, .start = 0, .end = 239 } }, .value = null },
        .{ .object = a, .sequence = .{ .insert = .{ .span = first_span, .offset = 239 } }, .value = .{ .kind = .string, .bytes = "é" } },
        .{ .object = b, .sequence = .{ .insert = .{} }, .value = .{ .kind = .null_value } },
        .{ .field = "maps", .value = .{ .kind = .list } },
        .{ .object = header.dot(10), .sequence = .{ .insert = .{} }, .value = .{ .kind = .map } },
        .{ .object = header.dot(11), .field = "name", .value = .{ .kind = .string, .bytes = "inside" } },
        .{ .object = header.dot(11), .field = "parts", .value = .{ .kind = .text } },
        .{ .object = header.dot(13), .sequence = .{ .insert = .{} }, .value = .{ .kind = .string, .bytes = "part" } },
    };
    var buffer: [4096]u8 = undefined;
    const bytes = try logical.encode(header, &ops, &buffer);
    const target: doc.Target = .{ .partition = init_req.target(), .document = header.document };
    const mutation: doc.Mutation = .{ .target = target, .operation = operation(2), .lineage = .{ .profile = .causal_crdt, .merge_epoch = 1, .base_revision = 0, .parent_revision = null, .replica = .{ .id = header.replica, .epoch = 1, .sequence = 1, .preceding_sequence = 0 }, .raw_span = null }, .operations = header.operations, .payload = .{ .bytes = bytes.len, .sha256 = hashBytes(bytes) } };
    const accepted = try owner.applyCausal(mutation, bytes, policy.guard());
    try t.expectEqual(1, accepted.unresolved_conflicts);
    const original: doc.Read.Request = .{ .target = target, .operation = operation(3), .from_revision = 1, .through_revision = 1, .expected = accepted.accepted, .max_steps = 4096, .max_bytes = 6000 };
    const read = try owner.beginRead(original, policy.guard());
    const initial = try owner.sequenceCursor(read, &.{"text"}, 0, null, policy.guard());
    var tampered = initial;
    tampered.object = b;
    try t.expectError(error.InvalidDocumentCursor, owner.readSequencePage(tampered, policy.guard()));
    try t.expectError(error.DocumentSequenceMissing, owner.sequenceCursor(read, &.{"list"}, 1, null, policy.guard()));
    const cut = read.cut;
    var checkpoint_buffer: [s.DocumentLogicalState.max_bytes]u8 = undefined;
    const baseline = try owner.previewCheckpoint(target, cut, &checkpoint_buffer, policy.guard());
    _ = try owner.publishCheckpoint(.{ .target = target, .operation = operation(4), .previous_epoch = 1, .next_epoch = 2, .retained_from = 1, .checkpoint_revision = 1, .checkpoint = .{ .bytes = baseline.len, .sha256 = hashBytes(baseline) } }, baseline, policy.guard());
    owner.deinit();
    owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard(), .{ .read_secret = @splat(7) });
    const after = try owner.beginRead(.{ .target = target, .operation = operation(5), .from_revision = 1, .through_revision = 1, .max_steps = 4096, .max_bytes = 6000 }, policy.guard());
    try t.expectEqualDeep(read, try owner.beginRead(original, policy.guard()));
    var late = original;
    late.operation = operation(90);
    try t.expectError(error.DocumentReadConflict, owner.beginRead(late, policy.guard()));
    try t.expectError(error.DocumentReadConflict, owner.beginReadAt(late, after.cut.accepted, policy.guard()));
    try t.expectEqual(.unavailable, try owner.readEligibility(late, original.expected.?, policy.guard()));
    try t.expect(try owner.originalOutcome(late.operation, policy.guard()) == null);
    for ([_]doc.Read.Receipt{ read, after }, 0..) |pinned, i| {
        var cursor = try owner.sequenceCursor(pinned, &.{"text"}, 0, null, policy.guard());
        if (i == 0) try t.expectEqualDeep(initial, cursor) else try t.expect(std.mem.allEqual(u8, &cursor.object.replica, 0));
        var text_bytes: [32]u8 = undefined;
        var length: usize = 0;
        while (try owner.readSequencePage(cursor, policy.guard())) |page| {
            try t.expect(page.cursor.steps > cursor.steps);
            switch (page.part) {
                .text => |chunk| {
                    try t.expect(std.unicode.utf8ValidateSlice(chunk.slice()));
                    @memcpy(text_bytes[length..][0..chunk.len], chunk.slice());
                    length += chunk.len;
                },
                .complete, .progress => {},
                else => return error.UnexpectedPage,
            }
            cursor = page.cursor;
        }
        try t.expectEqualStrings("é猫z", text_bytes[0..length]);
        policy.deny_at = policy.calls + 2;
        try t.expectError(error.PermissionDenied, owner.readSequencePage(cursor, policy.guard()));
        policy.deny_at = std.math.maxInt(usize);
        var maps = try owner.sequenceCursor(pinned, &.{"maps"}, 0, null, policy.guard());
        var selected: ?s.DocumentPartition.SequenceMap = null;
        while (try owner.readSequencePage(maps, policy.guard())) |page| {
            if (page.part == .element) {
                try t.expectEqual(.map, page.part.element.kind);
                selected = .{ .cursor = maps, .assignment = page.part.element.assignment };
                break;
            }
            maps = page.cursor;
        }
        const parent = selected orelse return error.MissingMapElement;
        const field = try owner.causalCursor(pinned, &.{"name"}, parent, policy.guard());
        const value_page = (try owner.readCausalPage(field, &.{"name"}, policy.guard())).?;
        try t.expectEqualStrings("inside", value_page.data.slice());
        try t.expect(try owner.readCausalPage(value_page.cursor, &.{"name"}, policy.guard()) == null);
        var foreign = field;
        foreign.object = .root;
        try t.expectError(error.InvalidDocumentCursor, owner.readCausalPage(foreign, &.{"name"}, policy.guard()));
        var wrong = parent;
        wrong.assignment = b;
        try t.expectError(error.DocumentSequenceMissing, owner.causalCursor(pinned, &.{"name"}, wrong, policy.guard()));
        const nested = try owner.sequenceCursor(pinned, &.{"parts"}, 0, parent, policy.guard());
        try t.expectEqual(.text, nested.kind);
        try t.expect(nested.steps > maps.steps);
        var items = try owner.sequenceCursor(pinned, &.{"list"}, 0, null, policy.guard());
        var found: usize = 0;
        while (try owner.readSequencePage(items, policy.guard())) |page| {
            if (page.part == .element) {
                const e = page.part.element;
                if (i == 1) try t.expect(std.mem.allEqual(u8, &e.assignment.replica, 0));
                switch (found) {
                    0 => try t.expectEqual(.null_value, e.kind),
                    1, 2 => {
                        try t.expectEqual(2, e.count);
                        try t.expectEqual(found - 1, e.alternative);
                        try t.expectEqualStrings(if (found == 1) "first" else "second", e.data.slice());
                    },
                    else => return error.UnexpectedPage,
                }
                found += 1;
            }
            items = page.cursor;
        }
        try t.expectEqual(3, found);
    }
    _ = try owner.releaseRead(.{ .target = target, .operation = operation(6), .read = read.handle() }, policy.guard());
    try t.expectError(error.DocumentReadReleased, owner.readSequencePage(initial, policy.guard()));
}

fn orderedMutation(target: doc.Target, id: u64, revision: u64, bytes: []const u8) doc.Mutation {
    return .{ .target = target, .operation = operation(id), .lineage = .{ .profile = .versioned, .merge_epoch = 1, .base_revision = revision, .parent_revision = null, .replica = null, .raw_span = null }, .operations = 1, .payload = .{ .bytes = bytes.len, .sha256 = hashBytes(bytes) } };
}

fn expectOrdered(owner: *s.DocumentPartition, read: doc.Read.Receipt, expected: []const @import("transit_document").OrderedChange.Node, policy: *Policy) !s.DocumentPartition.OrderedCursor {
    var cursor = try owner.orderedCursor(read, .{ .kind = .tree }, policy.guard());
    var seen: usize = 0;
    var value_bytes: usize = 0;
    var name_bytes: usize = 0;
    while (try owner.readOrderedPage(cursor, policy.guard())) |page| {
        const node = expected[@intCast(page.ordinal)];
        switch (page.section) {
            .node => {
                try t.expectEqual(seen, page.ordinal);
                try t.expectEqual(node.depth, page.node.?.depth);
                try t.expectEqual(node.kind, page.node.?.kind);
                try t.expectEqual(node.name.len, page.node.?.name_bytes);
                try t.expectEqual(node.value.len, page.node.?.value_bytes);
                try t.expectEqualDeep(node.span, page.node.?.span);
                seen += 1;
            },
            .name => {
                try t.expectEqualSlices(u8, node.name[@intCast(page.offset)..][0..page.data.len], page.data.slice());
                name_bytes += page.data.len;
            },
            .value => {
                try t.expectEqualSlices(u8, node.value[@intCast(page.offset)..][0..page.data.len], page.data.slice());
                value_bytes += page.data.len;
            },
            else => return error.UnexpectedOrderedSection,
        }
        // The copied page retains its bytes across the next scratch reset.
        const owned = page;
        if (!page.cursor.complete) _ = try owner.readOrderedPage(page.cursor, policy.guard());
        try t.expectEqualDeep(owned, page);
        cursor = page.cursor;
    }
    try t.expectEqual(expected.len, seen);
    var expected_names: usize = 0;
    var expected_values: usize = 0;
    for (expected) |node| {
        expected_names += node.name.len;
        expected_values += node.value.len;
    }
    try t.expectEqual(expected_names, name_bytes);
    try t.expectEqual(expected_values, value_bytes);
    try t.expect(cursor.complete);
    return cursor;
}

test "versioned three-way merge retains conflicting subtrees raw parts exact parents and the original decision" {
    const ordered = @import("transit_document").OrderedChange;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var definition = sampleDefinition();
    definition.configuration.profile = .versioned;
    definition.configuration.retention.merge_window_revisions = null;
    var prepared = try s.DocumentDeclaration.prepare(t.allocator, definition);
    defer prepared.deinit();
    const declared = try s.DocumentDeclaration.stage(objects.objectStore(), &prepared);
    var policy: Policy = .{};
    const init_req: s.DocumentInitialization.Request = .{ .definition = p.Growth.current_definition, .declared = declared, .operation = operation(1), .ordinal = 0, .partition = 112 };
    _ = try s.DocumentInitialization.initialize(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard());
    const options: s.DocumentPartition.Options = .{ .read_secret = @splat(17), .resident_pages = 1, .logical = .{ .pending_records = 8, .resident_pages = 1 } };
    var owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard(), options);
    defer owner.deinit();
    const target: doc.Target = .{ .partition = init_req.target(), .document = @splat(0xf1) };
    var pins: [3]doc.Read.Receipt = undefined;
    const originals = [_][]const u8{ "base", "left", "right" };
    for (originals, 0..) |raw, i| {
        const parts = [_]ordered.Part{.{ .id = 42, .bytes = raw, .digest = hashBytes(raw) }};
        const nodes = [_]ordered.Node{
            .{ .depth = 0, .kind = .map },
            .{ .depth = 1, .kind = .string, .name = "a", .value = if (i == 1) "left-a" else "a" },
            .{ .depth = 1, .kind = .string, .name = "b", .value = if (i == 2) "right-b" else "b" },
            .{ .depth = 1, .kind = .map, .name = "dup" },
            .{ .depth = 2, .kind = .string, .name = "q", .value = raw, .span = .{ .part = 42, .start = 0, .end = raw.len } },
            .{ .depth = 2, .kind = .null_value, .name = "q" },
        };
        var original: [2048]u8 = undefined;
        const bytes = try ordered.encode(.{ .definition = p.Growth.definition_bytes, .document = target.document, .epoch = 1, .expected_revision = i, .nodes = nodes.len, .parts = 1 }, &parts, &nodes, &original);
        const receipt = try owner.applyOrdered(orderedMutation(target, 10 + i, i, bytes), bytes, policy.guard());
        try t.expectEqual(i + 1, receipt.accepted_revision);
        pins[i] = try owner.beginRead(.{ .target = target, .operation = operation(20 + i), .from_revision = i + 1, .through_revision = i + 1, .max_steps = 4096, .max_bytes = 65536 }, policy.guard());
    }
    var inputs: doc.Merge.Inputs = .{ .expected = pins[2].cut, .base = pins[0], .left = pins[1], .right = pins[2] };
    var payload: [doc.Merge.max_bytes]u8 = undefined;
    try t.expectError(error.InvalidDocumentMerge, (doc.Merge.Inputs{ .expected = inputs.expected, .base = pins[2], .left = pins[1], .right = pins[0] }).encode(&payload));
    const bytes = try inputs.encode(&payload);
    var mutation = orderedMutation(target, 30, 3, bytes);
    mutation.lineage.parent_revision = 2;
    var forged = inputs;
    forged.base.accepted.next_lsn += 1;
    var other: [doc.Merge.max_bytes]u8 = undefined;
    const forged_bytes = try forged.encode(&other);
    var invalid = orderedMutation(target, 31, 3, forged_bytes);
    invalid.lineage.parent_revision = 2;
    const before = wal.appends;
    try t.expectError(error.DocumentReadConflict, owner.applyOrdered(invalid, forged_bytes, policy.guard()));
    try t.expectEqual(before, wal.appends);
    var fault: Fault = .{ .underlying = wal.log(), .lose_reply = true };
    owner.log = fault.log();
    try t.expectError(error.DocumentAppendUncertain, owner.applyOrdered(mutation, bytes, policy.guard()));
    owner.deinit();
    owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard(), options);
    const result = try owner.applyOrdered(mutation, bytes, policy.guard());
    try t.expectEqual(4, result.accepted_revision);
    try t.expectEqual(1, result.unresolved_conflicts);
    var stale = mutation;
    stale.operation = operation(32);
    try t.expectError(error.DocumentRevisionConflict, owner.applyOrdered(stale, bytes, policy.guard()));
    const pinned = try owner.beginRead(.{ .target = target, .operation = operation(33), .from_revision = 4, .through_revision = 4, .max_steps = 4096, .max_bytes = 65536 }, policy.guard());
    const expected = [_]ordered.Node{
        .{ .depth = 0, .kind = .map },
        .{ .depth = 1, .kind = .string, .name = "a", .value = "left-a" },
        .{ .depth = 1, .kind = .string, .name = "b", .value = "right-b" },
        .{ .depth = 1, .kind = .conflict, .name = "dup" },
        .{ .depth = 2, .kind = .map, .name = "dup" },
        .{ .depth = 3, .kind = .string, .name = "q", .value = "left", .span = .{ .part = 1, .start = 0, .end = 4 } },
        .{ .depth = 3, .kind = .null_value, .name = "q" },
        .{ .depth = 2, .kind = .map, .name = "dup" },
        .{ .depth = 3, .kind = .string, .name = "q", .value = "right", .span = .{ .part = 2, .start = 0, .end = 5 } },
        .{ .depth = 3, .kind = .null_value, .name = "q" },
    };
    _ = try expectOrdered(&owner, pinned, &expected, &policy);
    for (originals[1..], 1..) |raw, id| {
        const cursor = try owner.orderedCursor(pinned, .{ .kind = .part, .part = id }, policy.guard());
        const page = (try owner.readOrderedPage(cursor, policy.guard())).?;
        try t.expectEqualStrings(raw, page.data.slice());
    }
    for (pins, 0..) |pin, i| _ = try owner.releaseRead(.{ .target = target, .operation = operation(40 + i), .read = pin.handle() }, policy.guard());
    try t.expectEqualDeep(result, try owner.applyOrdered(mutation, bytes, policy.guard()));
    inputs.expected = pinned.cut;
    const released = try inputs.encode(&other);
    var retry = orderedMutation(target, 50, 4, released);
    retry.lineage.parent_revision = 2;
    try t.expectError(error.DocumentReadReleased, owner.applyOrdered(retry, released, policy.guard()));
}

test "document partition ordered trees retain raw parts BP and conditional revisions across disk recovery" {
    const ordered = @import("transit_document").OrderedChange;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var definition = sampleDefinition();
    definition.configuration.profile = .versioned;
    definition.configuration.retention.merge_window_revisions = null;
    var prepared = try s.DocumentDeclaration.prepare(t.allocator, definition);
    defer prepared.deinit();
    const declared = try s.DocumentDeclaration.stage(objects.objectStore(), &prepared);
    var policy: Policy = .{};
    const init_req: s.DocumentInitialization.Request = .{ .definition = p.Growth.current_definition, .declared = declared, .operation = operation(1), .ordinal = 0, .partition = 112 };
    _ = try s.DocumentInitialization.initialize(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard());
    const options: s.DocumentPartition.Options = .{ .read_secret = @splat(17), .resident_pages = 1, .logical = .{ .pending_records = 8, .resident_pages = 1 } };
    var owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard(), options);
    defer owner.deinit();
    const target: doc.Target = .{ .partition = init_req.target(), .document = @splat(0xf1) };
    const raw = "{\"dup\":123456789012345678901234567890}";
    const parts = [_]ordered.Part{.{ .id = 42, .bytes = raw, .digest = hashBytes(raw) }};
    const large: [5000]u8 = @splat('v');
    const nodes = [_]ordered.Node{
        .{ .depth = 0, .kind = .map, .span = .{ .part = 42, .start = 0, .end = raw.len } },
        .{ .depth = 1, .kind = .number, .name = "dup", .value = "123456789012345678901234567890", .span = .{ .part = 42, .start = 7, .end = 37 } },
        .{ .depth = 1, .kind = .list, .name = "dup" },
        .{ .depth = 2, .kind = .null_value },
        .{ .depth = 2, .kind = .string, .value = &large },
        .{ .depth = 1, .kind = .text, .value = "mixed content" },
        .{ .depth = 1, .kind = .missing },
        .{ .depth = 1, .kind = .type_error, .value = "expected integer" },
        .{ .depth = 1, .kind = .conflict },
        .{ .depth = 2, .kind = .null_value },
        .{ .depth = 2, .kind = .string, .value = "alternative" },
    };
    const header: ordered.Header = .{ .definition = p.Growth.definition_bytes, .document = target.document, .epoch = 1, .expected_revision = 0, .nodes = nodes.len, .parts = parts.len };
    var buffer: [16384]u8 = undefined;
    const bytes = try ordered.encode(header, &parts, &nodes, &buffer);
    const mutation = orderedMutation(target, 2, 0, bytes);
    const before = wal.appends;
    var fault: Fault = .{ .underlying = wal.log(), .lose_reply = true };
    owner.log = fault.log();
    try t.expectError(error.DocumentAppendUncertain, owner.applyOrdered(mutation, bytes, policy.guard()));
    try t.expectEqual(before + 1, wal.appends);
    owner.deinit();
    wal.deinit();
    objects.deinit();
    wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard(), options);
    const first = try owner.applyOrdered(mutation, bytes, policy.guard());
    try t.expectEqual(@as(u64, 1), first.accepted_revision);
    try t.expectEqual(@as(u16, 1), first.unresolved_conflicts);
    const stored = try s.DocumentLogicalState.load(t.allocator, objects.objectStore(), first.state);
    var descriptor_bytes: [s.DocumentLogicalState.max_bytes]u8 = undefined;
    const descriptor = try s.DocumentLogicalState.encode(stored, &descriptor_bytes);
    descriptor_bytes[8] ^= 1;
    try t.expectError(error.IncompatibleDefinition, s.DocumentLogicalState.decode(t.allocator, descriptor));
    descriptor_bytes[8] ^= 1;
    const layout_field = "\"layout\":\"ordered\",";
    const layout_at = std.mem.indexOf(u8, descriptor, layout_field).?;
    std.mem.copyForwards(u8, descriptor_bytes[layout_at..], descriptor[layout_at + layout_field.len ..]);
    try t.expectError(error.MissingField, s.DocumentLogicalState.decode(t.allocator, descriptor_bytes[0 .. descriptor.len - layout_field.len]));
    try t.expectEqual(@as(u64, 0), wal.appends);
    const read = try owner.beginRead(.{ .target = target, .operation = operation(3), .from_revision = 1, .through_revision = 1, .max_steps = 4096, .max_bytes = 16384 }, policy.guard());
    const complete = try expectOrdered(&owner, read, &nodes, &policy);
    try expectOrderedNavigation(&owner, read, &nodes, &policy);
    var changed_read = read;
    changed_read.request.max_bytes -= 1;
    try t.expectError(error.DocumentReadConflict, owner.inspectOrderedNode(changed_read, 0, policy.guard()));
    policy.deny_at = policy.calls + 3;
    try t.expectError(error.PermissionDenied, owner.inspectOrderedNode(read, 0, policy.guard()));
    policy.deny_at = std.math.maxInt(usize);
    const raw_cursor = try owner.orderedCursor(read, .{ .kind = .part, .part = 42 }, policy.guard());
    const raw_page = (try owner.readOrderedPage(raw_cursor, policy.guard())).?;
    try t.expectEqualSlices(u8, raw, raw_page.data.slice());
    try t.expectEqualSlices(u8, &hashBytes(raw), &raw_page.part.?.digest);
    try t.expect(raw_page.cursor.complete);
    const topology = (try owner.readOrderedPage(try owner.orderedCursor(read, .{ .kind = .topology }, policy.guard()), policy.guard())).?;
    const bp = "(()(()())()()()(()()))";
    try t.expectEqual(nodes.len * 2, bp.len);
    for (bp, 0..) |paren, bit| try t.expectEqual(paren == '(', topology.data.data[bit / 8] & (@as(u8, 1) << @intCast(bit % 8)) != 0);
    try t.expect(topology.cursor.complete);
    var tampered = raw_cursor;
    tampered.selection.part = 43;
    try t.expectError(error.InvalidDocumentCursor, owner.readOrderedPage(tampered, policy.guard()));
    const fresh = try owner.orderedCursor(read, .{ .kind = .tree }, policy.guard());
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.readOrderedPage(fresh, policy.guard()));
    policy.deny_at = std.math.maxInt(usize);
    const short = try owner.beginRead(.{ .target = target, .operation = operation(4), .from_revision = 1, .through_revision = 1, .max_steps = 1, .max_bytes = 1 }, policy.guard());
    try t.expectError(error.DocumentReadLimitExceeded, owner.readOrderedPage(try owner.orderedCursor(short, .{ .kind = .tree }, policy.guard()), policy.guard()));
    try t.expectError(error.DocumentReadLimitExceeded, owner.inspectOrderedNode(short, 0, policy.guard()));

    // Replace only the second duplicate-name child, leaving the first and raw
    // source part untouched. The path is a child ordinal, not a name lookup.
    var patch_buffer: [1024]u8 = undefined;
    var patch_header = header;
    patch_header.expected_revision = 1;
    patch_header.nodes = 1;
    patch_header.parts = 0;
    patch_header.path = &.{ 1, 0, 0, 0 };
    const patch = ordered.Node{ .depth = 0, .kind = .string, .name = "dup", .value = "replacement" };
    const patch_bytes = try ordered.encode(patch_header, &.{}, &.{patch}, &patch_buffer);
    const patch_mutation = orderedMutation(target, 5, 1, patch_bytes);
    const second = try owner.applyOrdered(patch_mutation, patch_bytes, policy.guard());
    try t.expectEqual(@as(u64, 2), second.accepted_revision);
    try t.expectEqualDeep(first, try owner.applyOrdered(mutation, bytes, policy.guard()));
    try t.expectError(error.DocumentRevisionConflict, owner.applyOrdered(orderedMutation(target, 6, 1, patch_bytes), patch_bytes, policy.guard()));
    var expected: [9]ordered.Node = undefined;
    @memcpy(expected[0..2], nodes[0..2]);
    expected[2] = patch;
    expected[2].depth = 1;
    @memcpy(expected[3..], nodes[5..]);
    const next_read = try owner.beginRead(.{ .target = target, .operation = operation(7), .from_revision = 2, .through_revision = 2, .max_steps = 4096, .max_bytes = 16384 }, policy.guard());
    _ = try expectOrdered(&owner, next_read, &expected, &policy);
    _ = try expectOrdered(&owner, read, &nodes, &policy);
    try expectOrderedNavigation(&owner, next_read, &expected, &policy);
    try expectOrderedNavigation(&owner, read, &nodes, &policy);
    try t.expectEqualSlices(u8, raw, (try owner.readOrderedPage(try owner.orderedCursor(next_read, .{ .kind = .part, .part = 42 }, policy.guard()), policy.guard())).?.data.slice());

    // All rejected candidates leave the WAL/head unchanged, including a late
    // span error after private segments have already been sealed.
    const at_refusal = wal.appends;
    var invalid_buffer: [16384]u8 = undefined;
    var invalid_nodes = nodes;
    invalid_nodes[10].span = .{ .part = 42, .start = 0, .end = raw.len + 1 };
    var invalid_header = header;
    invalid_header.expected_revision = 2;
    const invalid = try ordered.encode(invalid_header, &parts, &invalid_nodes, &invalid_buffer);
    try t.expectError(error.InvalidOrderedSpan, owner.applyOrdered(orderedMutation(target, 8, 2, invalid), invalid, policy.guard()));
    invalid_buffer[8] ^= 1;
    try t.expectError(error.IncompatibleDefinition, owner.applyOrdered(orderedMutation(target, 8, 2, invalid), invalid, policy.guard()));
    invalid_buffer[8] ^= 1;
    invalid_buffer[126] ^= 1;
    try t.expectError(error.InvalidOrderedPart, owner.applyOrdered(orderedMutation(target, 8, 2, invalid), invalid, policy.guard()));
    try t.expectEqual(at_refusal, wal.appends);
    const work_limit = owner.options.index_work_bytes;
    owner.options.index_work_bytes = 1;
    const budget_bytes = try ordered.encode(invalid_header, &parts, &nodes, &invalid_buffer);
    try t.expectError(error.StorageCandidateTooLarge, owner.applyOrdered(orderedMutation(target, 8, 2, budget_bytes), budget_bytes, policy.guard()));
    owner.options.index_work_bytes = work_limit;
    try t.expectEqual(at_refusal, wal.appends);
    // More nodes than either the pending slab or a topology page can hold.
    // The depth stack remains constant; intermediate sealed segments stay private.
    var wide_nodes: [1002]ordered.Node = @splat(.{ .depth = 1, .kind = .null_value });
    wide_nodes[0] = .{ .depth = 0, .kind = .list };
    var wide_header = header;
    wide_header.document = @splat(0xf2);
    wide_header.nodes = wide_nodes.len;
    wide_header.parts = 0;
    var wide_buffer: [32768]u8 = undefined;
    const wide_bytes = try ordered.encode(wide_header, &.{}, &wide_nodes, &wide_buffer);
    const wide_target: doc.Target = .{ .partition = target.partition, .document = wide_header.document };
    _ = try owner.applyOrdered(orderedMutation(wide_target, 10, 0, wide_bytes), wide_bytes, policy.guard());
    const wide_read = try owner.beginRead(.{ .target = wide_target, .operation = operation(11), .from_revision = 1, .through_revision = 1, .max_steps = 4096, .max_bytes = 32768 }, policy.guard());
    _ = try expectOrdered(&owner, wide_read, &wide_nodes, &policy);
    var bp_cursor = try owner.orderedCursor(wide_read, .{ .kind = .topology }, policy.guard());
    var bp_bits: usize = 0;
    while (try owner.readOrderedPage(bp_cursor, policy.guard())) |page| {
        for (page.data.slice()) |byte| for (0..8) |bit| {
            const want_open = bp_bits == 0 or (bp_bits < wide_nodes.len * 2 - 1 and bp_bits % 2 == 1);
            try t.expectEqual(want_open, byte & (@as(u8, 1) << @intCast(bit)) != 0);
            bp_bits += 1;
        };
        bp_cursor = page.cursor;
    }
    try t.expectEqual((wide_nodes.len * 2 + 7) / 8 * 8, bp_bits);
    // Structural reads cross the 1,920-bit chunk boundary with a one-page
    // index cache, without retaining a topology-sized resident array.
    const root_inspection = try owner.inspectOrderedNode(wide_read, 0, policy.guard());
    try t.expectEqualDeep(@import("transit_document").SuccinctTree.Navigation{ .ordinal = 0, .depth = 0, .first_child = 1, .subtree_end = wide_nodes.len }, root_inspection.node);
    try t.expectEqual(@as(u32, wide_nodes.len * 2 + 3), root_inspection.steps);
    for ([_]u64{ 1, 959, 960, 1001 }) |ordinal| {
        const inspected = try owner.inspectOrderedNode(wide_read, ordinal, policy.guard());
        try t.expectEqualDeep(@import("transit_document").SuccinctTree.Navigation{ .ordinal = ordinal, .depth = 1, .parent = 0, .next_sibling = if (ordinal + 1 < wide_nodes.len) ordinal + 1 else null, .subtree_end = ordinal + 1 }, inspected.node);
        try t.expectEqual(@as(u64, 1), inspected.revision);
    }
    try t.expectError(error.DocumentPathMissing, owner.inspectOrderedNode(wide_read, wide_nodes.len, policy.guard()));
    const bounded = try owner.beginRead(.{ .target = wide_target, .operation = operation(12), .from_revision = 1, .through_revision = 1, .max_steps = root_inspection.steps, .max_bytes = 31 }, policy.guard());
    try t.expectEqualDeep(root_inspection, try owner.inspectOrderedNode(bounded, 0, policy.guard()));
    const less_work = try owner.beginRead(.{ .target = wide_target, .operation = operation(13), .from_revision = 1, .through_revision = 1, .max_steps = root_inspection.steps - 1, .max_bytes = 31 }, policy.guard());
    try t.expectError(error.DocumentReadLimitExceeded, owner.inspectOrderedNode(less_work, 0, policy.guard()));
    const less_output = try owner.beginRead(.{ .target = wide_target, .operation = operation(14), .from_revision = 1, .through_revision = 1, .max_steps = root_inspection.steps, .max_bytes = 30 }, policy.guard());
    try t.expectError(error.DocumentReadLimitExceeded, owner.inspectOrderedNode(less_output, 0, policy.guard()));
    const range_read = try owner.beginRead(.{ .target = target, .operation = operation(15), .from_revision = 1, .through_revision = 2, .max_steps = 4096, .max_bytes = 16384 }, policy.guard());
    try t.expectError(error.DocumentSingleRevisionRequired, owner.inspectOrderedNode(range_read, 0, policy.guard()));
    const before_inspection = wal.appends;
    owner.deinit();
    owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard(), options);
    try t.expectEqualDeep(root_inspection, try owner.inspectOrderedNode(wide_read, 0, policy.guard()));
    try t.expectEqual(before_inspection, wal.appends);
    _ = try owner.releaseRead(.{ .target = target, .operation = operation(9), .read = read.handle() }, policy.guard());
    try t.expectError(error.DocumentReadReleased, owner.readOrderedPage(complete, policy.guard()));
    try t.expectError(error.DocumentReadReleased, owner.inspectOrderedNode(read, 0, policy.guard()));
}

/// Independent oracle over the input's preorder depths, not BP navigation.
fn expectOrderedNavigation(owner: *s.DocumentPartition, receipt: doc.Read.Receipt, nodes: []const @import("transit_document").OrderedChange.Node, policy: *Policy) !void {
    for (nodes, 0..) |node, ordinal| {
        var parent: ?u64 = null;
        var before = ordinal;
        while (before > 0) {
            before -= 1;
            if (nodes[before].depth < node.depth) {
                parent = before;
                break;
            }
        }
        var end = ordinal + 1;
        while (end < nodes.len and nodes[end].depth > node.depth) : (end += 1) {}
        const want: @import("transit_document").SuccinctTree.Navigation = .{
            .ordinal = ordinal,
            .depth = node.depth,
            .parent = parent,
            .first_child = if (ordinal + 1 < end) ordinal + 1 else null,
            .next_sibling = if (end < nodes.len and nodes[end].depth == node.depth) end else null,
            .subtree_end = end,
        };
        const observed = try owner.inspectOrderedNode(receipt, ordinal, policy.guard());
        try t.expectEqualDeep(want, observed.node);
        try t.expectEqual(receipt.through_revision, observed.revision);
    }
}

test "document collection disk cuts preserve empty and paged membership across live edits recovery and release" {
    try collectionDisk(false);
    try collectionDisk(true);
}

fn collectionDisk(comptime ordered: bool) !void {
    const C = doc.Read.Collection;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var definition = sampleDefinition();
    definition.configuration.profile = if (ordered) .versioned else .causal_crdt;
    var declared = try s.DocumentDeclaration.prepare(t.allocator, definition);
    defer declared.deinit();
    const initialization: s.DocumentInitialization.Request = .{
        .definition = p.Growth.current_definition,
        .declared = try s.DocumentDeclaration.stage(objects.objectStore(), &declared),
        .operation = operation(1),
        .ordinal = 0,
        .partition = 111,
    };
    var policy: Policy = .{};
    _ = try s.DocumentInitialization.initialize(t.allocator, wal.log(), objects.objectStore(), initialization, policy.guard());
    var fault: Fault = .{ .underlying = wal.log() };
    const options: s.DocumentPartition.Options = .{ .read_secret = @splat(7), .resident_pages = 1, .recovery_records = 1 };
    var owner = try s.DocumentPartition.open(t.allocator, fault.log(), objects.objectStore(), initialization, policy.guard(), options);
    defer owner.deinit();
    const empty_request: C.Request = .{
        .target = initialization.target(),
        .operation = operation(2),
        .max_steps = 4096,
        .max_bytes = 262144,
        .page_heads = 3,
        .page_bytes = 8192,
    };
    const empty_guard = try owner.transactionGuard(policy.guard());
    try t.expect((try owner.observeHead(.{ .partition = initialization.target(), .document = @splat(99) }, policy.guard())) == null);
    const before_failure = try wal.log().tail(initialization.partition);
    {
        const original = owner.store.store;
        var failing = original.vtable.*;
        failing.putImmutableBatch = struct {
            fn partial(context: *anyopaque, batch: []const s.TransitObjectStore.ImmutablePut, _: []s.TransitObjectStore.ObjectMeta) !void {
                const local: *s.LocalSegmentStore.LocalSegmentStore = @ptrCast(@alignCast(context));
                try t.expect(batch.len > 1);
                const first = batch[0];
                _ = try local.objectStore().putImmutable(first.key, first.bytes, first.sha256);
                return error.DiskFull;
            }
        }.partial;
        owner.store.store.vtable = &failing;
        defer owner.store.store = original;
        try t.expectError(error.DiskFull, owner.beginCollectionRead(empty_request, policy.guard()));
    }
    try t.expectEqual(before_failure, try wal.log().tail(initialization.partition));
    try t.expect((try owner.originalOutcome(empty_request.operation, policy.guard())) == null);
    const empty = try owner.beginCollectionRead(empty_request, policy.guard());
    try t.expectEqualDeep(empty, try owner.beginCollectionRead(empty_request, policy.guard()));
    try t.expectEqualDeep(empty_guard.source, empty.cut);
    try empty_guard.requireUnchanged(try owner.transactionGuard(policy.guard()));
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.transactionGuard(policy.guard()));
    policy.deny_at = std.math.maxInt(usize);
    const empty_cursor = try owner.collectionCursor(empty, 7, policy.guard());
    const empty_page = try owner.readCollectionPage(empty_cursor, 7, policy.guard());
    try t.expectEqual(@as(u8, 0), empty_page.count);
    try t.expect(empty_page.cursor.coverage.complete);
    try t.expectEqual(@as(u32, 1), empty_page.cursor.coverage.steps);
    try t.expectEqual(@as(u64, 1), empty.cut.changed_next_lsn);
    try t.expect(empty.cut.heads_digest == null);

    // Forty heads need several immutable directory pages, with only one resident.
    var original: [40]doc.MutationReceipt = undefined;
    for (&original, 0..) |*receipt, i| {
        var id: [16]u8 = @splat(0);
        id[15] = @intCast(i + 1);
        var bytes: [2048]u8 = undefined;
        const payload = if (ordered)
            try s.OrderedDocumentChange.encode(.{ .definition = p.Growth.definition_bytes, .document = id, .epoch = 1, .expected_revision = 0, .nodes = 1, .parts = 0 }, &.{}, &.{.{ .depth = 0, .kind = .string, .value = "original" }}, &bytes)
        else
            try s.LogicalDocumentChange.encode(.{ .definition = p.Growth.definition_bytes, .document = id, .replica = @splat(9), .epoch = 1, .sequence = 1, .preceding_sequence = 0, .operations = 1 }, &.{.{ .field = "body", .value = .{ .kind = .string, .bytes = "original" } }}, &bytes);
        var mutation = orderedMutation(.{ .partition = initialization.target(), .document = id }, 10 + i, 0, payload);
        if (!ordered) {
            mutation.lineage.profile = .causal_crdt;
            mutation.lineage.replica = .{ .id = @splat(9), .epoch = 1, .sequence = 1, .preceding_sequence = 0 };
        }
        receipt.* = if (ordered) try owner.applyOrdered(mutation, payload, policy.guard()) else try owner.applyCausal(mutation, payload, policy.guard());
        if (!ordered and i == original.len - 1) {
            const changed = owner.root.changed_next_lsn;
            mutation.operation = operation(60);
            _ = try owner.applyCausal(mutation, payload, policy.guard());
            try t.expectEqual(changed, owner.root.changed_next_lsn);
        }
    }
    const head_page = try owner.store.load(owner.root.documents_root.?);
    try t.expect(head_page.height > 0);
    const data_frontier = original[39].accepted.next_lsn;
    const populated_guard = try owner.transactionGuard(policy.guard());
    try t.expectError(error.TransactionConflict, empty_guard.requireUnchanged(populated_guard));
    try t.expectEqual(data_frontier, owner.root.changed_next_lsn);
    var request = empty_request;
    request.operation = operation(70);
    fault.lose_reply = true;
    try t.expectError(error.DocumentAppendUncertain, owner.beginCollectionRead(request, policy.guard()));
    try t.expectError(error.DocumentRecoveryRequired, owner.readCollectionPage(empty_cursor, 7, policy.guard()));
    try t.expectError(error.DocumentRecoveryRequired, owner.transactionGuard(policy.guard()));
    owner.deinit();
    owner = try s.DocumentPartition.open(t.allocator, fault.log(), objects.objectStore(), initialization, policy.guard(), options);
    while (!owner.ready) _ = try owner.recoverStep(policy.guard(), 1);
    try populated_guard.requireUnchanged(try owner.transactionGuard(policy.guard()));
    const tail = try wal.log().tail(111);
    const receipt = try owner.beginCollectionRead(request, policy.guard());
    try t.expectEqual(tail, try wal.log().tail(111));
    try t.expectError(error.DocumentReadConflict, owner.releaseRead(.{ .target = original[0].mutation.target, .operation = operation(81), .read = receipt.handle() }, policy.guard()));
    const revision_read = try owner.beginRead(.{ .target = original[0].mutation.target, .operation = operation(82), .from_revision = 1, .through_revision = 1, .max_steps = 4096, .max_bytes = 262144 }, policy.guard());
    try t.expectError(error.DocumentReadConflict, owner.releaseCollectionRead(.{ .target = request.target, .operation = operation(83), .read = revision_read.handle() }, policy.guard()));
    _ = try owner.releaseRead(.{ .target = original[0].mutation.target, .operation = operation(84), .read = revision_read.handle() }, policy.guard());
    try populated_guard.requireUnchanged(try owner.transactionGuard(policy.guard()));
    try t.expectEqual(data_frontier, receipt.cut.changed_next_lsn);
    var cursor = try owner.collectionCursor(receipt, 7, policy.guard());
    const first = try owner.readCollectionPage(cursor, 7, policy.guard());
    try t.expectEqual(@as(u8, 3), first.count);
    try t.expectEqualDeep(first, try owner.readCollectionPage(cursor, 7, policy.guard()));
    try t.expectError(error.PermissionDenied, owner.readCollectionPage(cursor, 8, policy.guard()));
    try t.expectError(error.PermissionDenied, owner.collectionCursor(receipt, 8, policy.guard()));
    var forged = cursor;
    forged.coverage.complete = true;
    forged.coverage.steps = 1;
    try t.expectError(error.InvalidDocumentCursor, owner.readCollectionPage(forged, 7, policy.guard()));
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.readCollectionPage(cursor, 7, policy.guard()));
    policy.deny_at = std.math.maxInt(usize);

    // Exact cumulative work/byte boundaries admit a full page, then refuse
    // further disclosure. The pin appends do not alter the retained directory.
    for (0..2) |budget_kind| {
        var bounded = request;
        bounded.operation = operation(76 + budget_kind);
        if (budget_kind == 0) bounded.max_steps = first.cursor.coverage.steps else {
            bounded.max_bytes = first.cursor.coverage.bytes;
            bounded.page_bytes = bounded.max_bytes;
        }
        const pinned = try owner.beginCollectionRead(bounded, policy.guard());
        const page = try owner.readCollectionPage(try owner.collectionCursor(pinned, 7, policy.guard()), 7, policy.guard());
        try t.expectEqualDeep(first.heads, page.heads);
        try t.expect(!page.cursor.coverage.complete);
        try t.expectError(error.DocumentReadLimitExceeded, owner.readCollectionPage(page.cursor, 7, policy.guard()));
    }

    // Later membership and revisions cannot change the retained directory.
    var added: [16]u8 = @splat(0);
    added[15] = 41;
    var buffer: [2048]u8 = undefined;
    const bytes = if (ordered)
        try s.OrderedDocumentChange.encode(.{ .definition = p.Growth.definition_bytes, .document = added, .epoch = 1, .expected_revision = 0, .nodes = 1, .parts = 0 }, &.{}, &.{.{ .depth = 0, .kind = .string, .value = "later" }}, &buffer)
    else
        try s.LogicalDocumentChange.encode(.{ .definition = p.Growth.definition_bytes, .document = added, .replica = @splat(9), .epoch = 1, .sequence = 1, .preceding_sequence = 0, .operations = 1 }, &.{.{ .field = "body", .value = .{ .kind = .string, .bytes = "later" } }}, &buffer);
    var add = orderedMutation(.{ .partition = initialization.target(), .document = added }, 71, 0, bytes);
    if (!ordered) {
        add.lineage.profile = .causal_crdt;
        add.lineage.replica = .{ .id = @splat(9), .epoch = 1, .sequence = 1, .preceding_sequence = 0 };
    }
    _ = if (ordered) try owner.applyOrdered(add, bytes, policy.guard()) else try owner.applyCausal(add, bytes, policy.guard());
    const replaced_id = original[0].mutation.target.document;
    const replacement = if (ordered)
        try s.OrderedDocumentChange.encode(.{ .definition = p.Growth.definition_bytes, .document = replaced_id, .epoch = 1, .expected_revision = 1, .nodes = 1, .parts = 0 }, &.{}, &.{.{ .depth = 0, .kind = .string, .value = "replacement" }}, &buffer)
    else
        try s.LogicalDocumentChange.encode(.{ .definition = p.Growth.definition_bytes, .document = replaced_id, .replica = @splat(9), .epoch = 1, .sequence = 2, .preceding_sequence = 1, .operations = 1 }, &.{.{ .field = "body", .value = .{ .kind = .string, .bytes = "replacement" } }}, &buffer);
    var update = orderedMutation(.{ .partition = initialization.target(), .document = replaced_id }, 75, 1, replacement);
    if (!ordered) {
        update.lineage.profile = .causal_crdt;
        update.lineage.replica = .{ .id = @splat(9), .epoch = 1, .sequence = 2, .preceding_sequence = 1 };
    }
    const updated = if (ordered) try owner.applyOrdered(update, replacement, policy.guard()) else try owner.applyCausal(update, replacement, policy.guard());
    try t.expectError(error.TransactionConflict, populated_guard.requireUnchanged(try owner.transactionGuard(policy.guard())));
    try t.expectEqual(@as(u64, 2), updated.accepted_revision);
    try t.expectEqual(updated.accepted.next_lsn, owner.root.changed_next_lsn);
    try t.expectEqualDeep(empty_page, try owner.readCollectionPage(empty_cursor, 7, policy.guard()));
    try t.expectEqualDeep(first, try owner.readCollectionPage(cursor, 7, policy.guard()));

    // Delete a real logical tree while its old value and collection membership
    // are pinned. A lost reply must recover the one original tombstone.
    const live_head = (try owner.observeHead(add.target, policy.guard())).?.live;
    const deletion: doc.Delete = .{ .operation = operation(90), .expected = live_head.cut };
    var stale = deletion;
    stale.expected.state.sha256[0] ^= 1;
    try t.expectError(error.DocumentDeletionConflict, owner.delete(stale, policy.guard()));
    var absent = deletion;
    absent.expected.target.document = @splat(99);
    try t.expectError(error.DocumentNotFound, owner.delete(absent, policy.guard()));
    const value_request: doc.Read.Request = .{ .target = add.target, .operation = operation(91), .from_revision = 1, .through_revision = 1, .max_steps = 4096, .max_bytes = 262144 };
    const value_read = try owner.beginRead(value_request, policy.guard());
    var value_cursor = try owner.readCursor(value_read, policy.guard());
    var before_delete_request = request;
    before_delete_request.operation = operation(92);
    const before_delete = try owner.beginCollectionRead(before_delete_request, policy.guard());
    const before_delete_guard = try owner.transactionGuard(policy.guard());
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.delete(deletion, policy.guard()));
    policy.deny_at = std.math.maxInt(usize);
    try before_delete_guard.requireUnchanged(try owner.transactionGuard(policy.guard()));
    fault.lose_reply = true;
    try t.expectError(error.DocumentAppendUncertain, owner.delete(deletion, policy.guard()));
    try t.expectError(error.DocumentRecoveryRequired, owner.observeHead(add.target, policy.guard()));
    owner.deinit();
    owner = try s.DocumentPartition.open(t.allocator, fault.log(), objects.objectStore(), initialization, policy.guard(), options);
    while (!owner.ready) _ = try owner.recoverStep(policy.guard(), 1);
    const delete_tail = try wal.log().tail(111);
    const deleted = try owner.delete(deletion, policy.guard());
    try t.expectEqual(delete_tail, try wal.log().tail(111));
    try t.expectEqual(@as(u64, 2), deleted.deleted_revision);
    try t.expectEqualDeep(deleted.tombstone(), (try owner.observeHead(add.target, policy.guard())).?.deleted);
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.observeHead(add.target, policy.guard()));
    policy.deny_at = std.math.maxInt(usize);
    try t.expectError(error.TransactionConflict, before_delete_guard.requireUnchanged(try owner.transactionGuard(policy.guard())));
    try t.expectError(error.DocumentDeletionConflict, owner.delete(stale, policy.guard()));
    var second_delete = deletion;
    second_delete.operation = operation(93);
    try t.expectError(error.DocumentDeleted, owner.delete(second_delete, policy.guard()));
    var recreate = add;
    recreate.operation = operation(94);
    const recreate_bytes = if (ordered)
        try s.OrderedDocumentChange.encode(.{ .definition = p.Growth.definition_bytes, .document = added, .epoch = 1, .expected_revision = 0, .nodes = 1, .parts = 0 }, &.{}, &.{.{ .depth = 0, .kind = .string, .value = "later" }}, &buffer)
    else
        try s.LogicalDocumentChange.encode(.{ .definition = p.Growth.definition_bytes, .document = added, .replica = @splat(9), .epoch = 1, .sequence = 1, .preceding_sequence = 0, .operations = 1 }, &.{.{ .field = "body", .value = .{ .kind = .string, .bytes = "later" } }}, &buffer);
    try t.expectError(error.DocumentDeleted, if (ordered) owner.applyOrdered(recreate, recreate_bytes, policy.guard()) else owner.applyCausal(recreate, recreate_bytes, policy.guard()));
    try t.expectEqual(@as(u64, 1), (if (ordered) try owner.applyOrdered(add, recreate_bytes, policy.guard()) else try owner.applyCausal(add, recreate_bytes, policy.guard())).accepted_revision);
    var new_read = value_request;
    new_read.operation = operation(95);
    try t.expectError(error.DocumentDeleted, owner.beginRead(new_read, policy.guard()));
    try t.expectEqualDeep(value_read, try owner.beginRead(value_request, policy.guard()));
    var retained_value = (try owner.readNextRevision(t.allocator, value_cursor, policy.guard())).?;
    retained_value.deinit(t.allocator);
    // A fresh collection enumerates the tombstone; the older one retains live
    // membership. Both count each allocated ID once and require exhaustion.
    var after_delete_request = request;
    after_delete_request.operation = operation(96);
    const after_delete = try owner.beginCollectionRead(after_delete_request, policy.guard());
    for ([_]C.Receipt{ before_delete, after_delete }, 0..) |selected, which| {
        var selected_cursor = try owner.collectionCursor(selected, 7, policy.guard());
        var count: usize = 0;
        var tombstones: usize = 0;
        while (true) {
            const page = try owner.readCollectionPage(selected_cursor, 7, policy.guard());
            for (page.heads[0..page.count]) |head| {
                count += 1;
                if (head.? == .deleted) {
                    tombstones += 1;
                    try t.expectEqualDeep(deleted.tombstone(), head.?.deleted);
                }
            }
            selected_cursor = page.cursor;
            if (selected_cursor.coverage.complete) break;
        }
        try t.expectEqual(@as(usize, 41), count);
        try t.expectEqual(which, tombstones);
    }

    var too_small = request;
    too_small.operation = operation(72);
    too_small.max_steps = 1;
    const short = try owner.beginCollectionRead(too_small, policy.guard());
    try t.expectError(error.DocumentReadLimitExceeded, owner.readCollectionPage(try owner.collectionCursor(short, 7, policy.guard()), 7, policy.guard()));
    too_small = request;
    too_small.operation = operation(73);
    too_small.max_bytes = 1;
    too_small.page_bytes = 1;
    const short_bytes = try owner.beginCollectionRead(too_small, policy.guard());
    try t.expectError(error.DocumentReadLimitExceeded, owner.readCollectionPage(try owner.collectionCursor(short_bytes, 7, policy.guard()), 7, policy.guard()));

    _ = try owner.archive(owner.root.position(), .{}, policy.guard());
    _ = try owner.checkpointRecovery(owner.root.position(), policy.guard());
    _ = try owner.trimArchived(policy.guard());
    owner.deinit();
    owner = try s.DocumentPartition.open(t.allocator, fault.log(), objects.objectStore(), initialization, policy.guard(), options);
    while (!owner.ready) _ = try owner.recoverStep(policy.guard(), 1);
    try t.expectEqualDeep(deleted, try owner.delete(deletion, policy.guard()));
    try t.expectEqualDeep(deleted.tombstone(), (try owner.observeHead(add.target, policy.guard())).?.deleted);
    // Key rotation invalidates authentication, not the retained source. Reissue
    // from the exact receipt under current authority and the replacement key.
    var rotated_options = options;
    rotated_options.read_secret = @splat(8);
    owner.deinit();
    owner = try s.DocumentPartition.open(t.allocator, fault.log(), objects.objectStore(), initialization, policy.guard(), rotated_options);
    while (!owner.ready) _ = try owner.recoverStep(policy.guard(), 1);
    try t.expectError(error.InvalidDocumentCursor, owner.readNextRevision(t.allocator, value_cursor, policy.guard()));
    value_cursor = try owner.readCursor(value_read, policy.guard());
    retained_value = (try owner.readNextRevision(t.allocator, value_cursor, policy.guard())).?;
    retained_value.deinit(t.allocator);
    _ = try owner.releaseRead(.{ .target = add.target, .operation = operation(97), .read = value_read.handle() }, policy.guard());
    try t.expectError(error.DocumentReadReleased, owner.readNextRevision(t.allocator, value_cursor, policy.guard()));
    owner.deinit();
    owner = try s.DocumentPartition.open(t.allocator, fault.log(), objects.objectStore(), initialization, policy.guard(), options);
    while (!owner.ready) _ = try owner.recoverStep(policy.guard(), 1);
    var seen: usize = 0;
    while (true) {
        const page = try owner.readCollectionPage(cursor, 7, policy.guard());
        for (page.heads[0..page.count]) |head| {
            try t.expect(seen < original.len);
            try t.expectEqualDeep(original[seen].mutation.target, head.?.live.cut.target);
            try t.expectEqualDeep(original[seen].state, head.?.live.cut.state);
            try t.expectEqual(@as(u64, 1), head.?.live.cut.accepted_revision);
            seen += 1;
        }
        cursor = page.cursor;
        if (cursor.coverage.complete) break;
    }
    try t.expectEqual(original.len, seen);
    const appends = wal.appends;
    try t.expectEqual(@as(u8, 0), (try owner.readCollectionPage(cursor, 7, policy.guard())).count);
    try t.expectEqual(appends, wal.appends);
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, owner.readCollectionPage(cursor, 7, policy.guard()));
    policy.deny_at = std.math.maxInt(usize);
    // Bind a child revision to the head actually present in the original
    // collection, after replacing that document and inserting another ID.
    const member_request: doc.Read.Request = .{ .target = original[0].mutation.target, .operation = operation(140), .from_revision = 1, .through_revision = 1, .max_steps = 4096, .max_bytes = 262144, .collection = receipt.handle() };
    const member = try owner.beginRead(member_request, policy.guard());
    try t.expectEqualDeep(original[0].state, member.cut.state);
    try t.expectEqual(@as(u64, 1), member.cut.accepted_revision);
    var wrong_cut = member;
    wrong_cut.cut.accepted_revision += 1;
    try t.expectError(error.InvalidDocumentRead, wrong_cut.validate());
    var mismatch = member_request;
    mismatch.operation = operation(141);
    mismatch.through_revision = 2;
    mismatch.from_revision = 2;
    try t.expectError(error.DocumentReadConflict, owner.beginRead(mismatch, policy.guard()));
    mismatch = member_request;
    mismatch.operation = operation(142);
    mismatch.target = add.target;
    try t.expectError(error.DocumentNotFound, owner.beginRead(mismatch, policy.guard()));
    mismatch = member_request;
    mismatch.operation.principal += 1;
    try t.expectError(error.InvalidDocumentRead, owner.beginRead(mismatch, policy.guard()));
    const release: C.Release = .{ .target = request.target, .operation = operation(74), .read = receipt.handle() };
    const release_frontier = owner.root.changed_next_lsn;
    const release_guard = try owner.transactionGuard(policy.guard());
    fault.lose_reply = true;
    try t.expectError(error.DocumentAppendUncertain, owner.releaseCollectionRead(release, policy.guard()));
    owner.deinit();
    owner = try s.DocumentPartition.open(t.allocator, fault.log(), objects.objectStore(), initialization, policy.guard(), options);
    while (!owner.ready) _ = try owner.recoverStep(policy.guard(), 1);
    const release_tail = try wal.log().tail(111);
    // An evicted SQL directory can lose its reply before replacing its recovery
    // slot. Resolve both recorded identities without creating another pin.
    try t.expectEqualDeep(receipt, try owner.beginCollectionRead(request, policy.guard()));
    const released = try owner.releaseCollectionRead(release, policy.guard());
    try release_guard.requireUnchanged(try owner.transactionGuard(policy.guard()));
    try t.expectEqual(release_tail, try wal.log().tail(111));
    try t.expectEqual(release_frontier, owner.root.changed_next_lsn);
    try t.expectEqualDeep(released, try owner.releaseCollectionRead(release, policy.guard()));
    try t.expectError(error.DocumentReadReleased, owner.readCollectionPage(cursor, 7, policy.guard()));
    try t.expectEqualDeep(receipt, try owner.beginCollectionRead(request, policy.guard()));
    try t.expectError(error.DocumentReadReleased, owner.collectionCursor(receipt, 7, policy.guard()));

    // The original acquisition survives parent release. A fresh operation
    // cannot use the released parent to acquire another revision.
    try t.expectEqualDeep(member, try owner.beginRead(member_request, policy.guard()));
    var next_member = member_request;
    next_member.operation = operation(143);
    try t.expectError(error.DocumentReadReleased, owner.beginRead(next_member, policy.guard()));
    var historical = (try owner.readNextRevision(t.allocator, try owner.readCursor(member, policy.guard()), policy.guard())).?;
    defer historical.deinit(t.allocator);
    try t.expectEqualDeep(member.cut.state, s.LogBatch.content(historical.state));
    _ = try owner.releaseRead(.{ .target = member_request.target, .operation = operation(144), .read = member.handle() }, policy.guard());

    // A missing retained directory must not be mistaken for an empty cut. Use
    // another live pin and reopen to remove any warm page-cache influence.
    var bounded = request;
    bounded.operation = operation(76);
    bounded.max_steps = first.cursor.coverage.steps;
    const still_live = try owner.beginCollectionRead(bounded, policy.guard());
    const retained = try s.DocumentCollection.load(t.allocator, objects.objectStore(), still_live.source);
    var name: [96]u8 = undefined;
    try objects.objectStore().delete(try s.TreeStore.key(retained.heads_root.?.location, &name));
    owner.deinit();
    owner = try s.DocumentPartition.open(t.allocator, fault.log(), objects.objectStore(), initialization, policy.guard(), options);
    while (!owner.ready) _ = try owner.recoverStep(policy.guard(), 1);
    const unavailable = try owner.collectionCursor(still_live, 7, policy.guard());
    try t.expectError(error.MissingDataIndexObject, owner.readCollectionPage(unavailable, 7, policy.guard()));
}

test "idle document partition adopts an additive schema and recovers the same definition" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var definition = sampleDefinition();
    var first = try s.DocumentDeclaration.prepare(t.allocator, definition);
    defer first.deinit();
    const seed = try s.DocumentDeclaration.stage(objects.objectStore(), &first);
    const init_request: s.DocumentInitialization.Request = .{ .definition = p.Growth.current_definition, .declared = seed, .operation = operation(1), .ordinal = 0, .partition = 111 };
    var policy: Policy = .{};
    _ = try s.DocumentInitialization.initialize(t.allocator, wal.log(), objects.objectStore(), init_request, policy.guard());
    var columns: [f.TableSchema.max_columns]f.TableSchema.Column = undefined;
    definition.schema = (try f.TableEvolution.apply(definition.schema, .{ .add = .{ .name = "note", .type = .utf8 } }, &columns)).after;
    definition.revision = 3; // No local operation needed the intermediate catalog definition.
    var extended = try s.DocumentDeclaration.prepare(t.allocator, definition);
    defer extended.deinit();
    const stored = try s.DocumentDeclaration.stage(objects.objectStore(), &extended);
    {
        var partition = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), init_request, policy.guard(), .{ .read_secret = @splat(7) });
        defer partition.deinit();
        try partition.adoptDeclaration(stored, policy.guard());
        const position = partition.root.next_lsn;
        try partition.adoptDeclaration(stored, policy.guard());
        try t.expectEqual(position, partition.root.next_lsn);
    }
    var reopened = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), init_request, policy.guard(), .{ .read_secret = @splat(7) });
    defer reopened.deinit();
    try t.expectEqualDeep(seed, reopened.root.initialization.declared);
    try t.expectEqualDeep(stored, reopened.root.declared);
    try t.expectError(error.DocumentPartitionConflict, reopened.adoptDeclaration(seed, policy.guard()));
    var replaced = definition;
    replaced.revision += 1;
    replaced.schema.revision += 1;
    columns[0].name = "replaced";
    var invalid = try s.DocumentDeclaration.prepare(t.allocator, replaced);
    defer invalid.deinit();
    try t.expectError(error.UnsupportedDocumentSchemaChange, reopened.adoptDeclaration(try s.DocumentDeclaration.stage(objects.objectStore(), &invalid), policy.guard()));
    try t.expectEqualDeep(stored, reopened.root.declared);
}

test "typed Document SQL keys preserve collation, incarnation and original receipt across reopen" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();

    const columns = [_]f.TableSchema.Column{.{ .id = 1, .name = "name", .type = .utf8, .nullable = false, .collation = .ascii_ci }};
    var definition = sampleDefinition();
    definition.schema.columns = &columns;
    definition.schema.primary_key = &.{1};
    definition.configuration.representation = .sql_row;
    definition.configuration.profile = .versioned;
    definition.configuration.partitioning = .{ .count = 1, .hash = .sha256_64, .key_column = null };
    var declared = try s.DocumentDeclaration.prepare(t.allocator, definition);
    defer declared.deinit();
    const init_req: s.DocumentInitialization.Request = .{ .definition = p.Growth.current_definition, .declared = try s.DocumentDeclaration.stage(objects.objectStore(), &declared), .operation = operation(1), .ordinal = 0, .partition = 111 };
    var policy: Policy = .{};
    _ = try s.DocumentInitialization.initialize(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard());
    var owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard(), .{ .read_secret = @splat(1) });
    defer owner.deinit();
    const lowercase = [_]f.Types.Values.Cell{.{ .value = .{ .atom = .{ .bytes = "notes" } } }};
    const uppercase = [_]f.Types.Values.Cell{.{ .value = .{ .atom = .{ .bytes = "NOTES" } } }};
    const first_row: f.TableRow.Row = .{ .identity = .{ .origin = operation(2).principal, .operation = 2, .ordinal = 0 }, .cells = &lowercase };
    const second_row: f.TableRow.Row = .{ .identity = .{ .origin = operation(3).principal, .operation = 3, .ordinal = 0 }, .cells = &uppercase };
    var first_buffer: [4096]u8 = undefined;
    var second_buffer: [4096]u8 = undefined;
    const first_bytes = try first_row.encode(definition.schema, &first_buffer);
    const second_bytes = try second_row.encode(definition.schema, &second_buffer);
    const first_target: doc.Target = .{ .partition = init_req.target(), .document = try s.DocumentRow.documentId(definition.object, first_row.identity) };
    const second_target: doc.Target = .{ .partition = init_req.target(), .document = try s.DocumentRow.documentId(definition.object, second_row.identity) };
    const first = orderedMutation(first_target, 2, 0, first_bytes);
    const second = orderedMutation(second_target, 3, 0, second_bytes);
    const receipt = try owner.applyOrdered(first, first_bytes, policy.guard());
    const after_first = wal.appends;
    try t.expectError(error.DuplicatePrimaryKey, owner.applyOrdered(second, second_bytes, policy.guard()));
    try t.expectError(error.InvalidDocumentRow, owner.applyMutation(second, second_bytes, "opaque", 0, policy.guard()));
    try t.expectEqual(after_first, wal.appends);
    var key_buffer: [f.Collation.max_sort_key_bytes]u8 = undefined;
    const key = try second_row.storageKey(definition.schema, &key_buffer);
    const pin = try owner.beginCollectionRead(.{ .operation = operation(9), .target = init_req.target(), .max_bytes = 4096, .max_steps = 64, .page_heads = 1, .page_bytes = 2048 }, policy.guard());
    const tx_pin = try owner.pinTransaction(.{ .begin = operation(10), .branch = 1 }, owner.root.position(), policy.guard());
    const tx_source = try owner.inspectTransactionPin(tx_pin, policy.guard());
    const wire_key = try s.DirectBinary.encode(t.allocator, key);
    defer t.allocator.free(wire_key.base64);
    const point: s.DocumentRow.Read = .{ .target = init_req.target(), .selection = .{ .key = wire_key }, .source = null, .max_bytes = 4096 };
    const old = (try owner.observeRowKey(init_req.target(), key, policy.guard())).?.live.cut;
    try t.expectEqualDeep(first_target, old.target);
    var buffer: [s.DocumentLogicalState.max_bytes]u8 = undefined;
    const checkpoint_bytes = try owner.previewCheckpoint(old.target, old, &buffer, policy.guard());
    const checkpoint: doc.Checkpoint = .{ .target = old.target, .operation = operation(8), .previous_epoch = 1, .next_epoch = 2, .retained_from = 1, .checkpoint_revision = 1, .checkpoint = .{ .bytes = checkpoint_bytes.len, .sha256 = hashBytes(checkpoint_bytes) } };
    try t.expectError(error.InvalidDocumentCheckpoint, owner.publishCheckpoint(checkpoint, "substituted", policy.guard()));
    const retained = (try owner.publishCheckpoint(checkpoint, checkpoint_bytes, policy.guard())).cut;
    try t.expectEqualDeep(retained, (try owner.observeRowKey(init_req.target(), key, policy.guard())).?.live.cut);
    _ = try owner.delete(.{ .expected = retained, .operation = operation(4) }, policy.guard());
    try t.expect(try owner.observeRowKey(init_req.target(), key, policy.guard()) == null);
    _ = try owner.applyOrdered(second, second_bytes, policy.guard());
    const alternate_name = [_]f.Types.Values.Cell{.{ .value = .{ .atom = .{ .bytes = "archive" } } }};
    const third_row: f.TableRow.Row = .{ .identity = .{ .origin = operation(5).principal, .operation = 5, .ordinal = 0 }, .cells = &alternate_name };
    const third_target: doc.Target = .{ .partition = init_req.target(), .document = try s.DocumentRow.documentId(definition.object, third_row.identity) };
    var third_buffer: [4096]u8 = undefined;
    const third_bytes = try third_row.encode(definition.schema, &third_buffer);
    const third_receipt = try owner.applyOrdered(orderedMutation(third_target, 5, 0, third_bytes), third_bytes, policy.guard());
    const renamed: f.TableRow.Row = .{ .identity = second_row.identity, .cells = &alternate_name };
    var updated_buffer: [4096]u8 = undefined;
    const updated = try renamed.encode(definition.schema, &updated_buffer);
    const update = orderedMutation(second_target, 6, 1, updated);
    const before_collision = wal.appends;
    try t.expectError(error.DuplicatePrimaryKey, owner.applyOrdered(update, updated, policy.guard()));
    try t.expectEqual(before_collision, wal.appends);
    const third_cut = (try owner.observeHead(third_target, policy.guard())).?.live.cut;
    try t.expectEqualDeep(third_receipt.state, third_cut.state);
    _ = try owner.delete(.{ .expected = third_cut, .operation = operation(7) }, policy.guard());
    _ = try owner.applyOrdered(update, updated, policy.guard());
    try t.expect(try owner.observeRowKey(init_req.target(), key, policy.guard()) == null);
    const renamed_key = try renamed.storageKey(definition.schema, &key_buffer);
    var reopened = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard(), .{ .read_secret = @splat(1) });
    defer reopened.deinit();
    try t.expectEqualDeep(second_target, (try reopened.observeRowKey(init_req.target(), renamed_key, policy.guard())).?.live.cut.target);
    try t.expect((try reopened.observeHead(first_target, policy.guard())).? == .deleted);
    var pinned = point;
    pinned.source = pin;
    const principal = operation(9).principal;
    const retained_view = try reopened.readRow(t.allocator, pinned, principal, policy.guard());
    defer retained_view.deinit(t.allocator);
    try retained_view.validate(t.allocator, pinned);
    try t.expectEqualDeep(first_target, retained_view.head.?.live.cut.target);
    const retained_bytes = try retained_view.value.?.payload.decode(t.allocator, pinned.max_bytes);
    defer t.allocator.free(retained_bytes);
    try t.expectEqualSlices(u8, first_bytes, retained_bytes);
    try t.expectError(error.PermissionDenied, reopened.readRow(t.allocator, pinned, principal + 1, policy.guard()));
    const transaction = try reopened.readTransaction(t.allocator, tx_source, tx_pin, null, .{ .row = point }, policy.guard());
    defer transaction.row.deinit(t.allocator);
    try t.expectEqualDeep(retained_view.head, transaction.row.head);
    const missing = try reopened.readRow(t.allocator, point, principal, policy.guard());
    try t.expect(missing.head == null);
    var cols: [f.TableSchema.max_columns]f.TableSchema.Column = undefined;
    var after = definition;
    after.revision += 1;
    after.schema = (try f.TableEvolution.apply(definition.schema, .{ .add = .{ .name = "note", .type = .utf8 } }, &cols)).after;
    var add = try s.DocumentDeclaration.prepare(t.allocator, after);
    defer add.deinit();
    const added = try s.DocumentDeclaration.stage(objects.objectStore(), &add);
    try reopened.adoptDeclaration(added, policy.guard());
    var by_id = point;
    by_id.target.interpretation = added.declaration.interpretation;
    by_id.selection = .{ .document = second_target.document };
    const projected = try reopened.readRow(t.allocator, by_id, principal, policy.guard());
    defer projected.deinit(t.allocator);
    try projected.validate(t.allocator, by_id);
    const projected_bytes = try projected.value.?.payload.decode(t.allocator, by_id.max_bytes);
    defer t.allocator.free(projected_bytes);
    var owned = try f.TableRow.decode(t.allocator, after.schema, projected_bytes);
    defer owned.deinit();
    try t.expectEqualDeep(second_row.identity, owned.identity);
    try t.expectEqualSlices(u8, "archive", owned.row().cells[0].value.atom.bytes);
    try t.expect(owned.row().cells[1] == .null);
    policy.deny_at = policy.calls + 2;
    try t.expectError(error.PermissionDenied, reopened.readRow(t.allocator, by_id, principal, policy.guard()));
    policy.deny_at = std.math.maxInt(usize);
    by_id.max_bytes = 1;
    try t.expectError(error.DocumentReadLimitExceeded, reopened.readRow(t.allocator, by_id, principal, policy.guard()));
    try reopened.releaseTransactionPin(tx_pin, policy.guard());
    _ = try reopened.releaseCollectionRead(.{ .target = pin.request.target, .operation = operation(11), .read = pin.handle() }, policy.guard());
    try t.expectError(error.DocumentReadReleased, reopened.readRow(t.allocator, pinned, principal, policy.guard()));
    try t.expectEqualDeep(receipt, try reopened.applyOrdered(first, first_bytes, policy.guard()));
}

const FrozenRows = struct {
    request: s.DocumentRowStatement.Request,
    bytes: []const u8,
    fn freeze(memory: std.mem.Allocator, schema: f.TableSchema.Schema, owner: *s.DocumentPartition, sql: []const u8, op: u64, guard: s.PublicationGuard) !FrozenRows {
        var compiled = try f.TableDml.compile(memory, sql, "notes", schema, null);
        defer compiled.deinit();
        const bytes = try f.TableDmlCodec.encode(memory, compiled.plan, try memory.alloc(u8, 16 * 1024));
        return .{ .request = .{ .basis = try owner.transactionGuard(guard), .operation = operation(op), .kind = std.meta.activeTag(compiled.plan.action), .plan = s.LogBatch.content(bytes) }, .bytes = bytes };
    }
    fn apply(self: FrozenRows, owner: *s.DocumentPartition, policy: *Policy) !s.DocumentRowStatement.Receipt {
        return owner.applyRowStatement(self.request, self.bytes, policy.guard());
    }
};

test "Document SQL statements publish atomic counts and recover one lost WAL decision" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var fault: Fault = .{ .underlying = wal.log() };
    var policy: Policy = .{};
    var definition = sampleDefinition();
    const columns = [_]f.TableSchema.Column{
        .{ .id = 1, .name = "id", .type = .int64, .nullable = false },
        .{ .id = 2, .name = "score", .type = .int64, .nullable = false },
    };
    definition.schema = .{ .object = definition.object.object, .revision = 1, .next_column = 3, .columns = &columns, .primary_key = &.{1} };
    definition.configuration.representation = .sql_row;
    definition.configuration.partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 };
    var declared = try s.DocumentDeclaration.prepare(t.allocator, definition);
    defer declared.deinit();
    const init_req: s.DocumentInitialization.Request = .{ .definition = p.Growth.current_definition, .declared = try s.DocumentDeclaration.stage(objects.objectStore(), &declared), .operation = operation(1), .ordinal = 0, .partition = 111 };
    _ = try s.DocumentInitialization.initialize(t.allocator, wal.log(), objects.objectStore(), init_req, policy.guard());
    var owner = try s.DocumentPartition.open(t.allocator, fault.log(), objects.objectStore(), init_req, policy.guard(), .{ .read_secret = @splat(1) });
    defer owner.deinit();
    var memory: std.heap.ArenaAllocator = .init(t.allocator);
    defer memory.deinit();
    const a = memory.allocator();
    const schema = definition.schema;
    const original = try FrozenRows.freeze(a, schema, &owner, "INSERT INTO notes VALUES (1, 5), (2, 7)", 29, policy.guard());
    const before = wal.appends;
    fault.lose_reply = true;
    try t.expectError(error.DocumentAppendUncertain, original.apply(&owner, &policy));
    try t.expectEqual(before + 1, wal.appends);
    var recovered = try s.DocumentPartition.open(t.allocator, fault.log(), objects.objectStore(), init_req, policy.guard(), .{ .read_secret = @splat(1) });
    defer recovered.deinit();
    const receipt = try original.apply(&recovered, &policy);
    try t.expectEqual(@as(u64, 2), receipt.matched);
    try t.expectEqual(receipt.matched, receipt.changed);
    for (0..2) |ordinal| {
        const child = (try recovered.originalOutcome(try original.request.child(ordinal), policy.guard())).?.mutation;
        try t.expectEqualDeep(receipt.accepted, child.accepted);
    }
    const duplicate = try FrozenRows.freeze(a, schema, &recovered, "INSERT INTO notes VALUES (3, 1), (2, 9)", 30, policy.guard());
    const root = recovered.root;
    try t.expectError(error.DuplicatePrimaryKey, duplicate.apply(&recovered, &policy));
    try t.expectEqualDeep(root, recovered.root);
    try t.expect(try recovered.originalOutcome(try duplicate.request.child(0), policy.guard()) == null);
    const noop = try FrozenRows.freeze(a, schema, &recovered, "UPDATE notes SET score = 5 WHERE id = 1", 31, policy.guard());
    const unchanged = try noop.apply(&recovered, &policy);
    try t.expectEqual(@as(u64, 1), unchanged.matched);
    try t.expectEqual(@as(u64, 0), unchanged.changed);
    const update = try FrozenRows.freeze(a, schema, &recovered, "UPDATE notes SET score = 9", 32, policy.guard());
    const removal = try FrozenRows.freeze(a, schema, &recovered, "DELETE FROM notes WHERE score = 5", 33, policy.guard());
    const changed = try update.apply(&recovered, &policy);
    try t.expectEqual(@as(u64, 2), changed.changed);
    try t.expectError(error.TransactionConflict, removal.apply(&recovered, &policy));
    const empty = try FrozenRows.freeze(a, schema, &recovered, "DELETE FROM notes WHERE score = 5", 34, policy.guard());
    try t.expectEqual(@as(u64, 0), (try empty.apply(&recovered, &policy)).matched);
    const last = try FrozenRows.freeze(a, schema, &recovered, "DELETE FROM notes WHERE score = 9", 35, policy.guard());
    try t.expectEqual(@as(u64, 2), (try last.apply(&recovered, &policy)).changed);
    try t.expectEqualDeep(receipt, try original.apply(&recovered, &policy));
    try t.expectEqual(before + 5, wal.appends);
    const stale = try recovered.settleRows(removal.request, removal.bytes, false, policy.guard());
    try t.expectEqual(.rejected, stale.state);
    try t.expectEqual(.data_changed, stale.reason);
    const pending = try FrozenRows.freeze(a, schema, &recovered, "INSERT INTO notes VALUES (1, 5)", 36, policy.guard());
    const cancelled = try recovered.settleRows(pending.request, pending.bytes, true, policy.guard());
    try t.expectEqual(.cancelled, cancelled.state);
    var reopened = try s.DocumentPartition.open(t.allocator, fault.log(), objects.objectStore(), init_req, policy.guard(), .{ .read_secret = @splat(1) });
    defer reopened.deinit();
    try t.expectEqualDeep(stale, try reopened.settleRows(removal.request, removal.bytes, true, policy.guard()));
    try t.expectEqualDeep(cancelled, try reopened.settleRows(pending.request, pending.bytes, false, policy.guard()));
    try t.expectEqualDeep(receipt, try reopened.settleRows(original.request, original.bytes, true, policy.guard()));
    try t.expectEqual(before + 7, wal.appends);
}
