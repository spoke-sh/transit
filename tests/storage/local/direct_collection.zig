//! Physical collection through real local native fences and database roots.
const std = @import("std");
const t = std.testing;
const c = @import("transit_catalog");
const s = c.storage;
const p = c.protocol;
const f = c.fuze;
const core = @import("transit_core");
const local = @import("transit_backend_local");
const Engine = core.growing.Engine(local.Store, local.PageStore);
const Collection = local.DataCollection.Collector(c.DirectStorageGraph);
const P = s.TablePartition;
const columns = [_]f.TableSchema.Column{.{ .id = 1, .name = "id", .type = .int64, .nullable = false }};
const schema: f.TableSchema.Schema = .{ .object = 7, .revision = 1, .next_column = 2, .columns = &columns, .primary_key = &.{1} };
const object: p.DataLifecycle.Object = .{ .scope = .{ .realm = 42, .resource = 2, .catalog = 3 }, .branch = 1, .object = 7 };

const SourceCatalog = struct {
    fixture: *Fixture,
    admission: c.DirectDocumentSource.Admission = .{},
    const authority: c.TableAuthority.Profile = .{ .database_domain = 1, .schema_domain = 2, .table_domain = 3, .stream_domain = 31, .queue_domain = 32, .kv_domain = 33, .connection_domain = 34, .source_domain = 35, .sink_domain = 36, .database = 4, .initial_schema = 1, .initial_schema_authority = 5 };
    fn make(raw: *anyopaque, _: std.mem.Allocator, required: p.Authorization.Guard, _: ?p.Authorization.Guard) !P.Guard {
        try required.validate();
        const self: *SourceCatalog = @ptrCast(@alignCast(raw));
        return self.fixture.guard();
    }
    fn sourceGuard(raw: *anyopaque, allocator: std.mem.Allocator, required: p.Authorization.Guard, _: ?p.DocumentOperation.Target, _: c.DirectDocumentSource.Access) !P.Guard {
        return make(raw, allocator, required, null);
    }
    fn registered(_: *anyopaque, kind: c.TableAuthority.Kind, id: u64) !?p.Authorization.Object {
        if (kind != .database and kind != .schema) return null;
        return .{ .reference = c.TableAuthority.reference(if (kind == .database) authority.database else authority.initial_schema_authority), .owner = 0, .registrar = 0, .actions = c.TableAuthority.actions(kind), .domain = authority.domain(kind), .binding = try c.TableAuthority.binding(object.scope, kind, id), .parent = if (kind == .database) null else c.TableAuthority.reference(authority.database), .revision = 1 };
    }
    fn policy(self: *SourceCatalog) c.DirectCatalog.Policy {
        return .{ .context = self, .subject = .{ .accepted = .{ .pid = 1, .input = 1, .principal = 0 } }, .make_guard = make, .registered = registered };
    }
    fn sourceAuthority(self: *SourceCatalog) c.DirectDocumentSource.Authority {
        return .{ .context = self, .admission = &self.admission, .make_guard = sourceGuard };
    }
    fn open(self: *SourceCatalog) !c.DirectCatalog {
        var catalog = try c.DirectCatalog.init(t.allocator, .{ .scope = object.scope, .branch = 1, .partition = 3, .audience = 1, .authority = authority, .database_name = try .init("main"), .initial_schema_name = try .init("public") }, self.fixture.data.log(), self.fixture.data.objects(), self.fixture.data.log(), self.fixture.data.objects(), .{ .resident_pages = 1 });
        errdefer catalog.deinit();
        try catalog.recover();
        return catalog;
    }
    fn descriptor(ordinal: u8) !c.DirectDocumentSource.Descriptor {
        const profile: p.DocumentProfile.Descriptor = .{ .definition = p.Growth.current_definition, .format = .json, .revision = 1, .grammar = .{ .bytes = 1, .sha256 = @splat(1) }, .schema = null, .segmenter = null, .encoding = .utf8, .framing = .single, .key_collation = .utf8_binary, .value_collation = .utf8_binary, .digest = undefined, .limits = .{ .input_bytes = 3, .expanded_bytes = 3, .expansion_ratio = 1, .parts = 1, .nodes = 1, .depth = 1, .token_bytes = 3, .attributes = 1, .diagnostics = 1, .work = 10 } };
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash("123", &digest, .{});
        return .{ .key = .{ .definition = p.Growth.current_definition, .connection = .{ .scope = object.scope, .branch = 1, .audience = 1, .principal = 0, .role = null }, .account = @splat(3), .token = @splat(ordinal) }, .operation = .{ .scope = object.scope, .principal = 0, .operation = 900 + @as(u64, ordinal) }, .namespace = 1, .target = .{ .partition = .{ .definition = p.Growth.current_definition, .interpretation = .{ .object = object, .revision = 1, .digest = @splat(7) }, .partition = 0 }, .document = @splat(ordinal) }, .kind = .create, .expected = null, .profile = try profile.sealed(), .part = 1, .source = .{ .bytes = 3, .sha256 = digest }, .budget = .{ .bytes = 4 * 1024 * 1024 }, .limits = .{ .work_bytes = 16 * 1024 * 1024, .work_pages = 4096 } };
    }
};

test "protected Document sources survive real collection cuts and closure survives collector restart" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var fixture: Fixture = .{};
    try fixture.open(tmp.dir, true);
    defer fixture.close();
    var owner: SourceCatalog = .{ .fixture = &fixture };
    var catalog = try owner.open();
    defer catalog.deinit();
    try catalog.initialize(owner.policy());
    var bytes: [s.DocumentSource.chunk_bytes]u8 = @splat(17);
    var hash: std.crypto.hash.sha2.Sha256 = .init(.{});
    for (0..160) |_| hash.update(&bytes);
    var descriptor = try SourceCatalog.descriptor(1);
    descriptor.source = .{ .bytes = 10 * 1024 * 1024, .sha256 = hash.finalResult() };
    descriptor.profile.limits.input_bytes = descriptor.source.bytes;
    descriptor.profile.limits.expanded_bytes = descriptor.source.bytes;
    descriptor.profile = try descriptor.profile.sealed();
    descriptor.budget.bytes = 32 * 1024 * 1024;
    descriptor.limits.work_bytes = 128 * 1024 * 1024;
    descriptor.limits.work_pages = 100_000;
    var original = try catalog.documentSourceReserve(descriptor, owner.policy(), owner.sourceAuthority());
    var chunk_hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(&bytes, &chunk_hash, .{});
    const chunk: s.DocumentSource.Chunk = .{ .offset = 0, .content = .{ .bytes = bytes.len, .sha256 = chunk_hash } };
    // A nine-chunk prefix spans multiple inventory pages before the cut.
    for (0..9) |i| {
        var next_chunk = chunk;
        next_chunk.offset = i * bytes.len;
        original = try catalog.documentSourceUpload(.{ .control = .{ .key = descriptor.key, .expected = original.entry.revision }, .chunk = next_chunk, .bytes = &bytes }, owner.policy(), owner.sourceAuthority());
    }
    var pending_chunk = chunk;
    pending_chunk.offset = 9 * bytes.len;
    const upload: c.DirectDocumentSource.Upload = .{ .control = .{ .key = descriptor.key, .expected = original.entry.revision }, .chunk = pending_chunk, .bytes = &bytes };
    try s.DocumentSource.put(fixture.data.objects(), @splat(99), chunk, &bytes);
    catalog.store.lose_reply = true;
    try t.expectError(error.LostAcknowledgement, catalog.documentSourceUpload(upload, owner.policy(), owner.sourceAuthority()));
    catalog.store.lose_reply = false;
    try catalog.recover();
    var collector: Collection = .{ .backend = &fixture.owner };
    try collector.start(&fixture.engine, try fixture.fence());
    // The cut retains the paged ready prefix and an absent pending chunk.
    // Later chunks and replacement roots use the newer allocation epoch.
    original = try catalog.documentSourceUpload(upload, owner.policy(), owner.sourceAuthority());
    for (10..160) |i| {
        var next_chunk = chunk;
        next_chunk.offset = i * bytes.len;
        original = try catalog.documentSourceUpload(.{ .control = .{ .key = descriptor.key, .expected = original.entry.revision }, .chunk = next_chunk, .bytes = &bytes }, owner.policy(), owner.sourceAuthority());
    }
    catalog.deinit();
    catalog = try owner.open();
    const discovered = try catalog.documentSourceList(.{ .scope = descriptor.key.scope(), .target = descriptor.target, .pending = true }, null, owner.policy(), owner.sourceAuthority());
    try t.expectEqual(original.entry.id, discovered.entries[0].?.id);
    var verifier = try c.DirectDocumentSource.Verifier.init(descriptor.key, &owner.admission);
    defer verifier.deinit();
    while (!verifier.done) original = try catalog.documentSourceVerify(&verifier, .{ .bytes = s.DocumentSource.step_bytes, .pages = 4096 }, owner.policy(), owner.sourceAuthority());
    try t.expectEqual(.verified, original.entry.phase);
    for (0..100_000) |_| {
        if ((try collector.current()).?.phase == .wait) break;
        try t.expect(try collector.step(&fixture.engine, .{ .unix_ms = fixture.now }));
    }
    try t.expectEqual(.wait, (try collector.current()).?.phase);
    fixture.now = (try collector.current()).?.grace_until_ms + 1;
    _ = try fixture.fence();
    for (0..100_000) |_| {
        if ((try collector.current()).?.phase == .complete) break;
        try t.expect(try collector.step(&fixture.engine, .{ .unix_ms = fixture.now }));
    }
    try t.expectEqual(.complete, (try collector.current()).?.phase);
    try t.expect(!(try collector.current()).?.aborted);
    var path: [96]u8 = undefined;
    const source_owner = try descriptor.key.digest();
    for (0..160) |i| {
        var retained_chunk = chunk;
        retained_chunk.offset = i * bytes.len;
        const retained = (try fixture.data.objects().head(try s.DocumentSource.key(source_owner, retained_chunk, &path))).?;
        try t.expectEqual(chunk.content.bytes, retained.size);
        try t.expectEqualDeep(chunk.content.sha256, retained.sha256);
    }
    try t.expect(try fixture.data.objects().head(try s.DocumentSource.key(@splat(99), chunk, &path)) == null);
    for ([_]u64{ 0, 159 * s.DocumentSource.chunk_bytes }) |offset|
        for (try catalog.documentSourceRead(descriptor.key, offset, &bytes, owner.policy(), owner.sourceAuthority())) |byte| try t.expectEqual(17, byte);
    original = (try catalog.documentSourceInspect(.{ .key = descriptor.key }, owner.policy(), owner.sourceAuthority())).?;
    const closed = try catalog.documentSourceClose(.{ .key = descriptor.key, .expected = original.entry.revision }, owner.policy(), owner.sourceAuthority());
    try collector.start(&fixture.engine, try fixture.fence());
    for (0..100_000) |_| {
        if ((try collector.current()).?.phase == .wait) break;
        try t.expect(try collector.step(&fixture.engine, .{ .unix_ms = fixture.now }));
    }
    try t.expectEqual(.wait, (try collector.current()).?.phase);
    catalog.deinit();
    fixture.close();
    try fixture.open(tmp.dir, false);
    catalog = try owner.open();
    collector = .{ .backend = &fixture.owner };
    fixture.now = (try collector.current()).?.grace_until_ms + 1;
    _ = try fixture.fence();
    for (0..100_000) |_| {
        if ((try collector.current()).?.phase == .complete) break;
        try t.expect(try collector.step(&fixture.engine, .{ .unix_ms = fixture.now }));
    }
    const complete = (try collector.current()).?;
    try t.expect(complete.phase == .complete and !complete.aborted and complete.reclaimed_objects > 0);
    for (0..160) |i| {
        var reclaimed_chunk = chunk;
        reclaimed_chunk.offset = i * bytes.len;
        try t.expect(try fixture.data.objects().head(try s.DocumentSource.key(source_owner, reclaimed_chunk, &path)) == null);
    }
    try t.expectEqualDeep(closed, try catalog.documentSourceReserve(descriptor, owner.policy(), owner.sourceAuthority()));
    try t.expectError(error.OwnedRecordClosed, catalog.documentSourceUpload(upload, owner.policy(), owner.sourceAuthority()));
}

const Fixture = struct {
    aggregate: f.memory.Quota = .{ .limit = 65 * 1024 * 1024 },
    collection: f.memory.Quota = .{ .limit = 64 * 1024 * 1024 },
    foreground: f.memory.Budget = .{ .parent = undefined, .limit = 1024 * 1024 },
    held: []u8 = undefined,
    owner: local.Backend = undefined,
    pages: local.PageStore = undefined,
    journal: local.Store = undefined,
    data: local.DataStore = undefined,
    engine: Engine = undefined,
    table: P = undefined,
    now: u64 = 100,
    denied: bool = false,
    tier_config: ?std.json.Parsed(p.Storage.ObjectStorage) = null,
    tier_prefix: [256]u8 = undefined,

    fn keyPair() !p.Ed25519.KeyPair {
        return p.Ed25519.KeyPair.generateDeterministic(@splat(17));
    }
    fn clock(raw: *anyopaque) !core.Time.Sample {
        return .{ .unix_ms = @as(*Fixture, @ptrCast(@alignCast(raw))).now };
    }
    fn logClock(raw: *anyopaque) !?s.LogTime.Sample {
        return s.LogTime.Sample.exact(@as(*Fixture, @ptrCast(@alignCast(raw))).now);
    }
    fn open(self: *Fixture, directory: std.Io.Dir, fresh: bool) !void {
        self.collection.parent = &self.aggregate;
        self.foreground = .{ .parent = t.allocator, .quota = &self.aggregate, .limit = 1024 * 1024 };
        self.held = try self.foreground.allocator().alloc(u8, self.foreground.limit);
        const configuration = t.environ.getAlloc(t.allocator, "TRANSIT_TEST_OBJECT_STORAGE") catch |err| switch (err) {
            error.EnvironmentVariableMissing => null,
            else => return err,
        };
        defer if (configuration) |path| t.allocator.free(path);
        var tier: ?p.Storage.ObjectStorage = null;
        if (configuration) |path| {
            const raw = try std.Io.Dir.cwd().readFileAlloc(t.io, path, t.allocator, .limited(16384));
            defer t.allocator.free(raw);
            self.tier_config = try std.json.parseFromSlice(p.Storage.ObjectStorage, t.allocator, raw, .{ .allocate = .alloc_always });
            var options = self.tier_config.?.value;
            var directory_path: [4096]u8 = undefined;
            const length = try directory.realPath(t.io, &directory_path);
            var identity: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(directory_path[0..length], &identity, .{});
            options.prefix = try std.fmt.bufPrint(&self.tier_prefix, "{s}/{s}", .{ options.prefix, std.fmt.bytesToHex(identity, .lower) });
            tier = options;
        }
        self.owner = try local.Backend.openWithObjectStorage(t.allocator, t.io, directory, "native", .{}, tier);
        self.owner.collection_quota = &self.collection;
        self.pages = try local.PageStore.init(&self.owner, 1);
        self.journal = .{ .backend = &self.owner };
        self.data = .{ .backend = &self.owner };
        const genesis: core.growing.Genesis = .{ .realm = 42, .root_key = (try keyPair()).public_key.toBytes(), .max_clock_error_ms = 5 };
        self.engine = if (fresh) try Engine.bootstrap(&self.journal, &self.pages, genesis) else try Engine.open(&self.journal, &self.pages, genesis);
        self.engine.clock = .{ .context = self, .read = clock };
        self.table = try P.init(t.allocator, 17, .{ .object = object, .revision = 1, .schema = schema, .properties = "" }, self.data.log(), self.data.objects(), .{ .resident_pages = 1 });
        try self.table.recover();
    }
    fn drainTier(self: *Fixture) !void {
        const tier = self.owner.objects.tier orelse return;
        var steps: usize = 0;
        while ((try tier.queue.current()).pending_objects != 0) : (steps += 1) {
            if (steps == 200_000) return error.FixtureBudget;
            try self.owner.tierStep();
        }
        try t.expectEqual(@as(u64, 0), (try tier.observation()).pending_upload_bytes);
    }
    fn close(self: *Fixture) void {
        self.drainTier() catch |err| std.debug.panic("Tier collection drain failed: {s}", .{@errorName(err)});
        self.table.deinit();
        self.pages.deinit();
        self.owner.deinit();
        if (self.tier_config) |parsed| parsed.deinit();
        self.tier_config = null;
        self.foreground.allocator().free(self.held);
        std.debug.assert(self.aggregate.used.load(.acquire) == 0);
    }
    fn fence(self: *Fixture) !u64 {
        return self.engine.submit(try p.Growth.sign(.{ .realm = 42, .principal = 0, .sequence = (try self.engine.principal(0)).sequence + 1, .command = .{ .storage_fence = {} } }, try keyPair()));
    }
    // This component fixture supplies an explicit trusted guard. Signed policy
    // and revocation at collection boundaries are covered by test-local-catalog.
    fn acquire(raw: *anyopaque) !P.Guard.Fence {
        const self: *Fixture = @ptrCast(@alignCast(raw));
        if (self.denied) return error.PermissionDenied;
        return .{ .writer_epoch = self.engine.head.storage_epoch, .policy_epoch = self.engine.head.authorization.revision + 1 };
    }
    fn release(_: *anyopaque) void {}
    fn guard(self: *Fixture) P.Guard {
        return .{ .context = self, .acquire = acquire, .release = release };
    }
    fn collect(self: *Fixture) !Collection.State {
        // The same retained graph now traverses evicted provider objects.
        try self.drainTier();
        var collector: Collection = .{ .backend = &self.owner };
        try collector.start(&self.engine, try self.fence());
        const before_pressure = (try collector.current()).?;
        try self.collection.reserve(self.collection.limit);
        try t.expectError(error.StorageMaintenanceBudget, collector.step(&self.engine, .{ .unix_ms = self.now }));
        self.collection.release(self.collection.limit);
        try t.expectEqualDeep(before_pressure, (try collector.current()).?);
        var steps: usize = 0;
        while ((try collector.current()).?.phase != .wait) : (steps += 1) {
            if (steps == 100_000) return error.FixtureBudget;
            try t.expect(try collector.step(&self.engine, .{ .unix_ms = self.now }));
        }
        self.now = (try collector.current()).?.grace_until_ms + 1;
        _ = try self.fence();
        while ((try collector.current()).?.phase != .complete) : (steps += 1) {
            if (steps == 200_000) return error.FixtureBudget;
            try t.expect(try collector.step(&self.engine, .{ .unix_ms = self.now }));
        }
        const state = (try collector.current()).?;
        try t.expect(self.collection.peak.load(.acquire) > 0);
        try t.expectEqual(self.foreground.used, self.aggregate.used.load(.acquire));
        try t.expect(!state.aborted and state.reclaimed_objects > 0);
        std.debug.print("direct Table collection: {d} steps, {d} allocations reclaimed\n", .{ steps, state.reclaimed_objects });
        try self.drainTier();
        if (self.owner.objects.tier) |tier| try t.expect((try tier.observation()).deletes_completed > 0);
        return state;
    }
    fn expire(self: *Fixture, through: ?u64) !void {
        const cut: p.DataLifecycle.Position = .{ .partition = 17, .next_lsn = through orelse self.table.root.next_lsn };
        while (!(try self.table.archive(cut, .{}, self.guard())).complete) {}
        _ = try self.table.trimArchived(self.guard());
        _ = try self.table.checkpoint(.{ .partition = 17, .next_lsn = self.table.root.next_lsn }, self.guard());
        _ = try self.table.expireHistory(cut, self.guard());
    }
};

fn binding(table: *P, operation: u64) p.DataLifecycle.Binding {
    return .{ .definition = p.Growth.current_definition, .identity = .{ .scope = object.scope, .principal = 4, .operation = operation }, .target = object, .action = if (table.root.next_lsn == 0) .create else .insert, .expected_definition = if (table.root.next_lsn == 0) null else table.root.interpretation, .expected_data = null, .intent = @splat(7) };
}
fn change(value: *const f.Types.Values.Cell, operation: u64) P.Change {
    return .{ .put = .{ .row = .{ .identity = .{ .origin = 7, .operation = operation, .ordinal = 0 }, .cells = @as(*const [1]f.Types.Values.Cell, @ptrCast(value)) }, .expect = .absent } };
}
fn key(value: i128, buffer: []u8) ![]const u8 {
    return f.Collation.encodePrimaryKeySortKey(schema, &.{.{ .value = .{ .atom = .{ .signed = value } } }}, false, buffer);
}
fn archived(table: *P, lsn: u64) !p.DataLifecycle.Content {
    const tree: s.TreeStore.pages.Tree(s.TreeStore) = .{ .store = &table.index };
    const value = (try tree.get(table.root.archive.directory, try s.TableArchive.key(lsn))).?;
    return s.TableArchive.decodeReference(value);
}
fn segment(table: *P) !p.DataLifecycle.Content {
    var walk = try s.TableStorageWalk.init(try .fromRoot(table.root), .{ .kind = .rows, .reference = table.root.rows.? });
    while (try walk.next(&table.index)) |edge| if (edge == .segment) return edge.segment;
    return error.MissingSegment;
}
fn expectSegment(fixture: *Fixture, content: p.DataLifecycle.Content, present: bool) !void {
    var name: [96]u8 = undefined;
    try t.expectEqual(present, try fixture.owner.objects.objectStore().head(try std.fmt.bufPrint(&name, "table-segments/{x}.tseg", .{&content.sha256})) != null);
}
fn expectArchive(fixture: *Fixture, content: p.DataLifecycle.Content, present: bool) !void {
    var name: [96]u8 = undefined;
    try t.expectEqual(present, try fixture.owner.objects.objectStore().head(try s.TableArchive.objectKey(content.sha256, &name)) != null);
}

fn streamDefinition(compact_key: ?u64) !s.LogDeclaration.Owned {
    return s.LogDeclaration.prepare(t.allocator, .{
        .object = .{ .scope = object.scope, .branch = 1, .object = 8 },
        .revision = 1,
        .schema = .{ .object = 8, .revision = 1, .next_column = 2, .columns = &columns },
        .configuration = .{
            .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 },
            .retention = .{ .max_age_ms = null },
            .policy = .{ .stream = .{ .compact_key_column = compact_key, .timestamp_column = null } },
        },
        .limits = .{ .append_rows = 128, .append_bytes = 8192, .claim_rows = 16, .read_rows = 128, .read_bytes = 8192, .active_leases = 64, .waiters = 64, .timer_steps = 64 },
        .properties = "",
    });
}

test "direct Stream collection preserves pinned cuts and original receipts through native trim and restart" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var fixture: Fixture = .{};
    try fixture.open(tmp.dir, true);
    defer fixture.close();
    var definition = try streamDefinition(null);
    defer definition.deinit();
    const initialized: s.LogInitialization.Request = .{
        .definition = p.Growth.current_definition,
        .declared = try s.LogDeclaration.stage(fixture.data.objects(), &definition),
        .operation = .{ .scope = object.scope, .principal = 0, .operation = 100 },
        .ordinal = 0,
        .partition = 23,
    };
    _ = try s.LogInitialization.initialize(t.allocator, fixture.data.log(), fixture.data.objects(), initialized, fixture.guard());
    const stream_options: s.StreamPartition.Options = .{ .resident_pages = 1, .clock = .{ .context = &fixture, .read = Fixture.logClock } };
    var stream = try s.StreamPartition.open(t.allocator, fixture.data.log(), fixture.data.objects(), initialized, fixture.guard(), stream_options);
    defer stream.deinit() catch unreachable;
    try t.expect((try stream.recoverStep(fixture.guard(), 1)).complete);
    const op: p.DataLifecycle.Operation = .{ .scope = object.scope, .principal = 0, .operation = 101 };
    const cell: f.Types.Values.Cell = .{ .value = .{ .atom = .{ .signed = 42 } } };
    var buffer: [8192]u8 = undefined;
    const payload = try s.LogBatch.encode(definition.definition.schema, op, .stream, &.{.{ .cells = &.{cell} }}, &buffer);
    const request: p.StreamQueue.Append = .{ .target = initialized.target(), .operation = op, .kind = .stream, .producer = null, .rows = 1, .payload = s.LogBatch.content(payload) };
    const accepted = try stream.append(initialized.declared, request, payload, fixture.guard());
    const read = try stream.beginRead(initialized.declared, .{ .target = initialized.target(), .operation = .{ .scope = object.scope, .principal = 0, .operation = 102 }, .group = null, .from = 0, .until = null, .timestamp = null }, fixture.guard());
    const authority = try s.LogRead.Authority.init(@splat(7));
    const cursor = try stream.readCursor(read.handle(), authority, fixture.guard());
    try t.expect((try stream.flush(stream.root.position(), fixture.guard())).complete);
    const tree: s.TreeStore.pages.Tree(s.TreeStore) = .{ .store = &stream.store };
    const segment_reference = try s.LogSegment.Descriptor.decode((try tree.get(stream.root.segments, try s.LogPartitionRecord.integerKey(1))).?);
    const cut = stream.root.position();
    while (!(try stream.archive(cut, .{ .frames = 1 }, fixture.guard())).complete) {}
    const checkpoint = try stream.checkpoint(cut, fixture.guard());
    const payload_archive = try s.TableArchive.decodeReference((try tree.get(stream.root.archive.directory, try s.TableArchive.key(accepted.accepted.next_lsn - 1))).?);
    try t.expectEqual(cut.next_lsn, try stream.trimArchived(fixture.guard()));
    try t.expectError(error.WalHistoryTrimmed, fixture.data.log().read(t.allocator, 23, 0, 1));
    // A post-checkpoint archive transition needs its copied frames during replay,
    // independently of whether any payload locator refers to those controls.
    const replay_cut = stream.root.position();
    while (!(try stream.archive(replay_cut, .{ .frames = 1 }, fixture.guard())).complete) {}
    const orphan = try s.LogRead.stage(fixture.data.objects(), .{
        .request = .{ .target = initialized.target(), .operation = .{ .scope = object.scope, .principal = 0, .operation = 999 }, .group = null, .from = 0, .until = null, .timestamp = null },
        .declared = initialized.declared,
        .cut = try stream.observe(initialized.declared, fixture.guard()),
        .until = 1,
        .batches = stream.root.batches,
        .segments = stream.root.segments,
        .hidden = stream.root.hidden,
    });
    const orphan_checkpoint = try s.LogRecovery.stage(fixture.data.objects(), .{ .root = stream.root, .commitment = stream.commitment });
    _ = try fixture.collect();
    var name: [96]u8 = undefined;
    try t.expect(try fixture.data.objects().head(try s.LogRead.key(orphan.source, &name)) == null);
    try t.expect(try fixture.data.objects().head(try s.LogRecovery.key(orphan_checkpoint.content, &name)) == null);
    try t.expect(try fixture.data.objects().head(try s.LogRead.key(read.source, &name)) != null);
    try t.expect(try fixture.data.objects().head(try s.LogRecovery.key(checkpoint.content, &name)) != null);
    try expectArchive(&fixture, payload_archive, true);
    try t.expect(try fixture.data.objects().head(try s.LogSegment.segmentKey(segment_reference.segment.?, &name)) != null);
    try stream.deinit();
    fixture.close();
    try fixture.open(tmp.dir, false);
    stream = try s.StreamPartition.open(t.allocator, fixture.data.log(), fixture.data.objects(), initialized, fixture.guard(), stream_options);
    while (!(try stream.recoverStep(fixture.guard(), 1)).complete) {}
    var page = try stream.readPage(cursor, authority, .{ .rows = 1, .encoded_bytes = 8192 }, t.allocator, fixture.guard());
    defer page.deinit();
    try t.expectEqual(@as(u32, 1), page.count);
    try t.expect(page.cursor.coverage.complete);
    try t.expectEqualDeep(accepted, try stream.append(initialized.declared, request, payload, fixture.guard()));
    _ = try stream.releaseRead(initialized.declared, .{ .target = initialized.target(), .operation = .{ .scope = object.scope, .principal = 0, .operation = 103 }, .read = read.handle() }, fixture.guard());
    _ = try fixture.collect();
    try t.expect(try fixture.data.objects().head(try s.LogRead.key(read.source, &name)) != null);
    try stream.deinit();
    stream = try s.StreamPartition.open(t.allocator, fixture.data.log(), fixture.data.objects(), initialized, fixture.guard(), stream_options);
    while (!(try stream.recoverStep(fixture.guard(), 1)).complete) {}
    try t.expectError(error.StreamReadReleased, stream.readCursor(read.handle(), authority, fixture.guard()));
    _ = try stream.checkpoint(stream.root.position(), fixture.guard());
    _ = try fixture.collect();
    try t.expect(try fixture.data.objects().head(try s.LogRead.key(read.source, &name)) == null);
    try t.expect(try fixture.data.objects().head(try s.LogRecovery.key(checkpoint.content, &name)) == null);
    try expectArchive(&fixture, payload_archive, false);
    try t.expect(try fixture.data.objects().head(try s.LogSegment.segmentKey(segment_reference.segment.?, &name)) != null);
    try t.expectEqualDeep(read, (try stream.operation(read.request.operation, fixture.guard())).?.outcome.read);
    try t.expectError(error.StreamReadReleased, stream.readCursor(read.handle(), authority, fixture.guard()));
    try stream.deinit();
    fixture.close();
    try fixture.open(tmp.dir, false);
    stream = try s.StreamPartition.open(t.allocator, fixture.data.log(), fixture.data.objects(), initialized, fixture.guard(), stream_options);
    try t.expect((try stream.recoverStep(fixture.guard(), 1)).complete);
    try t.expectEqualDeep(accepted, (try stream.operation(op, fixture.guard())).?.outcome.append);
    try t.expectError(error.StreamReadReleased, stream.readCursor(read.handle(), authority, fixture.guard()));

    // Explicit policy opt-in may expire the timed prefix. Only a later accepted
    // recovery baseline closes its replay dependencies for physical collection.
    var revised = definition.definition;
    revised.revision = 2;
    revised.configuration.retention.max_age_ms = 100;
    var revised_definition = try s.LogDeclaration.prepare(t.allocator, revised);
    defer revised_definition.deinit();
    const revised_stored = try s.LogDeclaration.stage(fixture.data.objects(), &revised_definition);
    const expired = try stream.expireHistory(revised_stored, stream.root.position(), fixture.guard());
    try t.expectEqual(s.StreamPartition.ExpirationStatus.complete, expired.status);
    try t.expectEqual(@as(u64, 1), expired.retained_from);
    _ = try stream.checkpoint(stream.root.position(), fixture.guard());
    _ = try fixture.collect();
    try t.expect(try fixture.data.objects().head(try s.LogSegment.segmentKey(segment_reference.segment.?, &name)) == null);
    try stream.deinit();
    fixture.close();
    try fixture.open(tmp.dir, false);
    stream = try s.StreamPartition.open(t.allocator, fixture.data.log(), fixture.data.objects(), initialized, fixture.guard(), stream_options);
    try t.expect((try stream.recoverStep(fixture.guard(), 1)).complete);
    const expired_cut = try stream.observe(revised_stored, fixture.guard());
    try t.expectEqual(@as(u64, 1), expired_cut.retained_from);
    try t.expectEqual(@as(u64, 1), expired_cut.next);
    try t.expectEqualDeep(accepted, try stream.append(revised_stored, request, payload, fixture.guard()));
    try t.expectError(error.LogRangeExpired, stream.beginRead(revised_stored, .{ .target = .{ .definition = p.Growth.current_definition, .interpretation = revised_stored.declaration.interpretation, .partition = 0 }, .operation = .{ .scope = object.scope, .principal = 0, .operation = 104 }, .group = null, .from = 0, .until = null, .timestamp = null }, fixture.guard()));
}

test "direct Stream collection retains pending compaction and pinned visibility after checkpoint" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var fixture: Fixture = .{};
    try fixture.open(tmp.dir, true);
    defer fixture.close();
    var definition = try streamDefinition(1);
    defer definition.deinit();
    const initial: s.LogInitialization.Request = .{
        .definition = p.Growth.current_definition,
        .declared = try s.LogDeclaration.stage(fixture.data.objects(), &definition),
        .operation = .{ .scope = object.scope, .principal = 0, .operation = 100 },
        .ordinal = 0,
        .partition = 23,
    };
    _ = try s.LogInitialization.initialize(t.allocator, fixture.data.log(), fixture.data.objects(), initial, fixture.guard());
    var stream = try s.StreamPartition.open(t.allocator, fixture.data.log(), fixture.data.objects(), initial, fixture.guard(), .{ .resident_pages = 1 });
    defer stream.deinit() catch unreachable;
    _ = try stream.recoverStep(fixture.guard(), 1);
    const op: p.DataLifecycle.Operation = .{ .scope = object.scope, .principal = 0, .operation = 101 };
    const cell: f.Types.Values.Cell = .{ .value = .{ .atom = .{ .signed = 42 } } };
    var buffer: [8192]u8 = undefined;
    const payload = try s.LogBatch.encode(definition.definition.schema, op, .stream, &.{ .{ .cells = &.{cell} }, .{ .cells = &.{cell} }, .{ .cells = &.{cell} } }, &buffer);
    const request: p.StreamQueue.Append = .{ .target = initial.target(), .operation = op, .kind = .stream, .producer = null, .rows = 3, .payload = s.LogBatch.content(payload) };
    const receipt = try stream.append(initial.declared, request, payload, fixture.guard());
    const before = try stream.beginRead(initial.declared, .{ .target = initial.target(), .operation = .{ .scope = object.scope, .principal = 0, .operation = 102 }, .group = null, .from = 0, .until = null, .timestamp = null }, fixture.guard());
    _ = try stream.flush(stream.root.position(), fixture.guard());
    const cut = stream.root.position();
    _ = try stream.compactStep(initial.declared, cut, 1, fixture.guard());
    while (stream.root.compaction.?.phase != .mark or stream.root.compaction.?.next == 0) _ = try stream.compactStep(initial.declared, cut, 1, fixture.guard());
    const work = stream.root.compaction.?;
    try t.expectEqual(@as(u64, 1), work.candidate.cardinality);
    var directory: s.BitmapDirectory = .{ .store = &stream.store, .objects = fixture.data.objects() };
    const mask = (try directory.reference(work.candidate, 0)).?;
    _ = try stream.checkpoint(stream.root.position(), fixture.guard());
    _ = try fixture.collect();
    var name: [96]u8 = undefined;
    try t.expect(try fixture.data.objects().head(try s.BitmapDirectory.objectKey(mask, &name)) != null);
    try stream.deinit();
    fixture.close();
    try fixture.open(tmp.dir, false);
    stream = try s.StreamPartition.open(t.allocator, fixture.data.log(), fixture.data.objects(), initial, fixture.guard(), .{ .resident_pages = 1 });
    while (!(try stream.recoverStep(fixture.guard(), 1)).complete) {}
    while ((try stream.compactStep(initial.declared, cut, 1, fixture.guard())).status != .complete) {}
    const after = try stream.beginRead(initial.declared, .{ .target = initial.target(), .operation = .{ .scope = object.scope, .principal = 0, .operation = 103 }, .group = null, .from = 0, .until = null, .timestamp = null }, fixture.guard());
    const authority = try s.LogRead.Authority.init(@splat(7));
    _ = try stream.checkpoint(stream.root.position(), fixture.guard());
    _ = try fixture.collect();
    try t.expect(try fixture.data.objects().head(try s.BitmapDirectory.objectKey(mask, &name)) == null);
    try stream.deinit();
    fixture.close();
    try fixture.open(tmp.dir, false);
    stream = try s.StreamPartition.open(t.allocator, fixture.data.log(), fixture.data.objects(), initial, fixture.guard(), .{ .resident_pages = 1 });
    while (!(try stream.recoverStep(fixture.guard(), 1)).complete) {}
    var original = try stream.readPage(try stream.readCursor(before.handle(), authority, fixture.guard()), authority, .{ .rows = 3, .encoded_bytes = 8192 }, t.allocator, fixture.guard());
    defer original.deinit();
    var compacted = try stream.readPage(try stream.readCursor(after.handle(), authority, fixture.guard()), authority, .{ .rows = 3, .encoded_bytes = 8192 }, t.allocator, fixture.guard());
    defer compacted.deinit();
    try t.expect(original.count == 3 and original.cursor.coverage.complete);
    try t.expect(compacted.count == 1 and compacted.rows()[0].offset == 2 and compacted.cursor.coverage.complete and compacted.cursor.coverage.through == 3);
    try t.expectEqualDeep(receipt, (try stream.operation(op, fixture.guard())).?.outcome.append);

    const tree: s.TreeStore.pages.Tree(s.TreeStore) = .{ .store = &stream.store };
    const batch_key = try s.LogPartitionRecord.integerKey(3);
    const old_directory = stream.root.segments.?;
    const old_segment = try s.LogSegment.Descriptor.decode((try tree.get(stream.root.segments, batch_key)).?);
    while (try stream.rewriteMaintenanceUnit(initial.declared, fixture.guard())) {}
    const rewritten = try s.LogSegment.Descriptor.decode((try tree.get(stream.root.segments, batch_key)).?);
    try t.expect(rewritten.layout == .sparse and rewritten.rows == 1);
    try t.expect(!std.meta.eql(old_segment.segment, rewritten.segment));
    _ = try stream.checkpoint(stream.root.position(), fixture.guard());
    _ = try fixture.collect();
    // The earlier compacted pin still owns the complete physical placement.
    try t.expect(try fixture.data.objects().head(try s.TreeStore.key(old_directory.location, &name)) != null);
    try t.expect(try fixture.data.objects().head(try s.LogSegment.segmentKey(old_segment.segment.?, &name)) != null);
    try t.expect(try fixture.data.objects().head(try s.LogSegment.segmentKey(rewritten.segment.?, &name)) != null);
    for ([_]p.StreamRead.Receipt{ before, after }, 104..) |pin, id| {
        _ = try stream.releaseRead(initial.declared, .{ .target = initial.target(), .operation = .{ .scope = object.scope, .principal = 0, .operation = id }, .read = pin.handle() }, fixture.guard());
    }
    _ = try fixture.collect();
    // Release alone cannot close the old recovery baseline's dependencies.
    try t.expect(try fixture.data.objects().head(try s.LogSegment.segmentKey(old_segment.segment.?, &name)) != null);
    _ = try stream.checkpoint(stream.root.position(), fixture.guard());
    _ = try fixture.collect();
    try t.expect(try fixture.data.objects().head(try s.LogSegment.segmentKey(old_segment.segment.?, &name)) == null);
    try t.expect(try fixture.data.objects().head(try s.LogSegment.segmentKey(rewritten.segment.?, &name)) != null);
    try stream.deinit();
    fixture.close();
    try fixture.open(tmp.dir, false);
    stream = try s.StreamPartition.open(t.allocator, fixture.data.log(), fixture.data.objects(), initial, fixture.guard(), .{ .resident_pages = 1 });
    while (!(try stream.recoverStep(fixture.guard(), 1)).complete) {}
    const latest = try stream.beginRead(initial.declared, .{ .target = initial.target(), .operation = .{ .scope = object.scope, .principal = 0, .operation = 106 }, .group = null, .from = 0, .until = null, .timestamp = null }, fixture.guard());
    var page = try stream.readPage(try stream.readCursor(latest.handle(), authority, fixture.guard()), authority, .{ .rows = 3, .encoded_bytes = 8192 }, t.allocator, fixture.guard());
    defer page.deinit();
    try t.expect(page.count == 1 and page.rows()[0].offset == 2 and page.cursor.coverage.complete);
    try t.expectEqualDeep(receipt, (try stream.operation(op, fixture.guard())).?.outcome.append);
}

// Catalog tests verify real receipt encodings. Give each directory here a
// distinct one-page tree so no other live entry can mask a missed graph edge.
const ClientPages = struct {
    const pages = s.TreeStore.pages;
    const Index = s.TablePartitionRecord.ClientIndex;
    tree: pages.Tree(s.TreeStore),

    fn directory(self: *ClientPages, generation: u8, slot: u8) !pages.Reference {
        return self.tree.put(null, try pages.Key.init(&.{ generation, slot }), try pages.Value.init("retained"));
    }
    fn prepare(raw: *anyopaque, record: *const s.TablePartitionRecord.Record) !Index {
        const self: *ClientPages = @ptrCast(@alignCast(raw));
        const n: u8 = if (record.root.client_index) |old| @intCast(old.generation + 1) else 1;
        const result: Index = .{
            .generation = n,
            .local_count = n,
            .next_lsn = record.root.next_lsn,
            .tokens = try self.directory(n, 1),
            .operations = try self.directory(n, 2),
            .accounts = try self.directory(n, 3),
            .owners = try self.directory(n, 4),
        };
        try self.tree.store.flush();
        return result;
    }
    fn expectPages(fixture: *Fixture, index: Index, present: bool) !void {
        for ([_]pages.Reference{ index.tokens, index.operations, index.accounts, index.owners }) |ref| {
            var name: [96]u8 = undefined;
            const meta = try fixture.data.objects().head(try s.TreeStore.key(ref.location, &name));
            try t.expectEqual(present, meta != null);
            if (meta) |object_meta| try t.expectEqualDeep(ref.location, object_meta.sha256);
        }
    }
};

test "direct Table collection protects client pages needed only by checkpoint and replay" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var fixture: Fixture = .{};
    try fixture.open(tmp.dir, true);
    defer fixture.close();
    const table = &fixture.table;
    const zero: f.Types.Values.Cell = .{ .value = .{ .atom = .{ .signed = 0 } } };
    _ = try table.apply(binding(table, 1), &.{change(&zero, 1)}, .point, fixture.guard());
    var publication: ClientPages = .{ .tree = .{ .store = &table.index } };
    const orphan = blk: {
        try table.index.begin(1024 * 1024);
        defer table.index.end();
        break :blk try publication.directory(1, 5);
    };
    var generations: [3]ClientPages.Index = undefined;
    var receipts: [3]s.TablePartitionRecord.Outcome = undefined;
    for (&generations, &receipts, 2..) |*index, *receipt, id| {
        const cell: f.Types.Values.Cell = .{ .value = .{ .atom = .{ .signed = id } } };
        const request = binding(table, id);
        var row = change(&cell, id);
        row.put.row.identity = try s.TableDmlIntent.insertIdentity(request.identity, 0);
        const result = try table.commitClient(.{ .binding = request, .interpretation = table.root.declared(), .changes = &.{row}, .ingestion = .point }, fixture.guard(), .{ .context = &publication, .prepare = ClientPages.prepare });
        receipt.* = result.committed.outcome;
        index.* = table.root.client_index.?;
        if (id == 2) _ = try table.checkpoint(receipt.position, fixture.guard());
    }
    var name: [96]u8 = undefined;
    const key_name = try s.TreeStore.key(orphan.location, &name);
    try t.expect(try fixture.data.objects().head(key_name) != null);
    _ = try fixture.collect();
    try t.expect(try fixture.data.objects().head(key_name) == null);
    for (generations) |index| try ClientPages.expectPages(&fixture, index, true);
    const cut = receipts[2].position;
    while (!(try table.archive(cut, .{}, fixture.guard())).complete) {}
    _ = try table.checkpoint(.{ .partition = 17, .next_lsn = table.root.next_lsn }, fixture.guard());
    try t.expectEqual(cut.next_lsn, try table.trimArchived(fixture.guard()));
    try t.expectError(error.WalHistoryTrimmed, fixture.data.log().read(t.allocator, 17, cut.next_lsn - 1, 1));
    _ = try fixture.collect();
    for (generations, 0..) |index, i| try ClientPages.expectPages(&fixture, index, i == 2);
    fixture.close();
    try fixture.open(tmp.dir, false);
    try t.expectEqual(0, table.root.history_floor);
    try t.expectEqualDeep(generations[2], table.root.client_index.?);
    for (receipts, 2..) |receipt, id| try t.expectEqualDeep(receipt, (try table.observe(binding(table, id), fixture.guard())).?);
}

test "direct Table collection expires old graph while preserving pins, pending work and original receipts" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var fixture: Fixture = .{};
    try fixture.open(tmp.dir, true);
    defer fixture.close();
    const one: f.Types.Values.Cell = .{ .value = .{ .atom = .{ .signed = 1 } } };
    const two: f.Types.Values.Cell = .{ .value = .{ .atom = .{ .signed = 2 } } };
    const three: f.Types.Values.Cell = .{ .value = .{ .atom = .{ .signed = 3 } } };
    const original = binding(&fixture.table, 1);
    const outcome = try fixture.table.apply(original, &.{change(&one, 1)}, .point, fixture.guard());
    const wal_pin = try fixture.table.pin(.{ .scope = object.scope, .principal = 4, .operation = 100 }, .{ .partition = 17, .next_lsn = fixture.table.root.next_lsn }, fixture.guard());
    _ = try fixture.table.flush(fixture.guard());
    const pinned_segment = try segment(&fixture.table);
    const segment_pin = try fixture.table.pin(.{ .scope = object.scope, .principal = 4, .operation = 101 }, .{ .partition = 17, .next_lsn = fixture.table.root.next_lsn }, fixture.guard());
    _ = try fixture.table.apply(binding(&fixture.table, 2), &.{change(&two, 2)}, .bulk, fixture.guard());
    var first_key: [4096]u8 = undefined;
    var deletion = binding(&fixture.table, 3);
    deletion.action = .delete;
    _ = try fixture.table.apply(deletion, &.{.{ .remove = try key(1, &first_key) }}, .point, fixture.guard());
    _ = try fixture.table.compact(fixture.table.root.next_segment, .{}, fixture.guard());
    const pending = binding(&fixture.table, 4);
    var pending_change = change(&three, 4);
    pending_change.put.row.identity = try s.TableDmlIntent.insertIdentity(pending.identity, 0);
    _ = try fixture.table.admit(.{ .binding = pending, .interpretation = fixture.table.root.declared(), .changes = &.{pending_change}, .ingestion = .point }, fixture.guard());
    const history_frontier = fixture.table.root.next_lsn;
    const history_pin = try fixture.table.retainHistory(.{ .scope = object.scope, .principal = 4, .operation = 102 }, .{ .partition = 17, .next_lsn = history_frontier }, fixture.guard());
    try fixture.expire(history_frontier);
    const pinned_frame = try archived(&fixture.table, 0);
    const history_anchor = try archived(&fixture.table, history_frontier - 1);
    const deletion_position = (try fixture.table.observe(deletion, fixture.guard())).?.position;
    const obsolete_frame = try archived(&fixture.table, deletion_position.next_lsn - 1);
    _ = try fixture.collect();
    try expectArchive(&fixture, pinned_frame, true);
    try expectArchive(&fixture, history_anchor, true);
    try expectArchive(&fixture, obsolete_frame, false);
    try expectSegment(&fixture, pinned_segment, true);
    fixture.close();
    try fixture.open(tmp.dir, false);
    for ([_]P.SnapshotHandle{ wal_pin, segment_pin }) |pin| {
        var row = (try fixture.table.readSnapshot(t.allocator, pin, try key(1, &first_key), fixture.guard())).?;
        defer row.deinit();
        try t.expectEqual(@as(i128, 1), row.row().cells[0].value.atom.signed);
    }
    try t.expectEqualDeep(outcome, (try fixture.table.observe(original, fixture.guard())).?);
    try t.expect((try fixture.table.operationState(pending, fixture.guard())) == .admitted);
    fixture.denied = true;
    try t.expectError(error.PermissionDenied, fixture.table.readSnapshot(t.allocator, wal_pin, try key(1, &first_key), fixture.guard()));
    try t.expectError(error.PermissionDenied, fixture.table.observe(original, fixture.guard()));
    fixture.denied = false;
    try fixture.table.releaseSnapshot(wal_pin, fixture.guard());
    try fixture.table.releaseSnapshot(segment_pin, fixture.guard());
    try fixture.table.releaseSnapshot(history_pin, fixture.guard());
    try fixture.expire(null);
    _ = try fixture.collect();
    try expectArchive(&fixture, pinned_frame, false);
    try expectArchive(&fixture, history_anchor, false);
    try expectSegment(&fixture, pinned_segment, false);
    fixture.close();
    try fixture.open(tmp.dir, false);
    try t.expectEqualDeep(outcome, try fixture.table.apply(original, &.{change(&one, 1)}, .point, fixture.guard()));
    const performed = (try fixture.table.perform(pending, fixture.guard())).committed;
    try t.expectEqual(@as(u64, 1), performed.outcome.affected);
    try t.expectEqual(@as(u64, 2), performed.outcome.live_rows);
    var second_key: [4096]u8 = undefined;
    var row = (try fixture.table.get(t.allocator, try key(2, &second_key), fixture.guard())).?;
    defer row.deinit();
    try t.expectEqual(@as(i128, 2), row.row().cells[0].value.atom.signed);
    try t.expect(try fixture.table.get(t.allocator, try key(1, &first_key), fixture.guard()) == null);
}

test "direct Queue collection requires terminal expiry claim closure and replay closure" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var fixture: Fixture = .{};
    try fixture.open(tmp.dir, true);
    defer fixture.close();
    var base = try streamDefinition(null);
    defer base.deinit();
    var value = base.definition;
    value.configuration.retention.max_age_ms = 100;
    value.configuration.policy = .{ .queue = .{ .ordering = .unordered, .key_column = null, .lease_ms = 1000, .maximum_lease_ms = 1000, .maximum_attempts = 5, .backoff = .{ .initial_ms = 1, .maximum_ms = 100, .multiplier = 2 }, .dead_letter = null } };
    var definition = try s.LogDeclaration.prepare(t.allocator, value);
    defer definition.deinit();
    const initial: s.LogInitialization.Request = .{ .definition = p.Growth.current_definition, .declared = try s.LogDeclaration.stage(fixture.data.objects(), &definition), .operation = .{ .scope = object.scope, .principal = 0, .operation = 100 }, .ordinal = 0, .partition = 23 };
    _ = try s.LogInitialization.initialize(t.allocator, fixture.data.log(), fixture.data.objects(), initial, fixture.guard());
    const options: s.QueuePartition.Options = .{ .resident_pages = 1, .clock = .{ .context = &fixture, .read = Fixture.logClock } };
    var queue = try s.QueuePartition.open(t.allocator, fixture.data.log(), fixture.data.objects(), initial, fixture.guard(), options);
    defer queue.deinit() catch unreachable;
    try t.expect((try queue.recoverStep(fixture.guard(), 1)).complete);
    const op: p.DataLifecycle.Operation = .{ .scope = object.scope, .principal = 0, .operation = 101 };
    const cell: f.Types.Values.Cell = .{ .value = .{ .atom = .{ .signed = 42 } } };
    var bytes: [8192]u8 = undefined;
    const payload = try s.LogBatch.encode(definition.definition.schema, op, .queue, &.{.{ .cells = &.{cell} }}, &bytes);
    const request: p.StreamQueue.Append = .{ .target = initial.target(), .operation = op, .kind = .queue, .producer = null, .rows = 1, .payload = s.LogBatch.content(payload) };
    const enqueued = try queue.enqueue(initial.declared, request, payload, fixture.guard());
    _ = try queue.flush(queue.owner.root.position(), fixture.guard());
    const tree: s.TreeStore.pages.Tree(s.TreeStore) = .{ .store = &queue.owner.store };
    const sealed = try s.LogSegment.Descriptor.decode((try tree.get(queue.owner.root.segments, try s.LogPartitionRecord.integerKey(1))).?);
    const claimed = try queue.claim(initial.declared, .{ .target = initial.target(), .operation = .{ .scope = object.scope, .principal = 0, .operation = 102 }, .maximum = 1, .lease_ms = 1000, .predicate = null }, fixture.guard());
    var selection_bytes: [s.QueueSelection.max_bytes]u8 = undefined;
    const selection = try s.QueueSelection.load(t.allocator, queue.owner.objects, claimed.leases.?, &selection_bytes);
    const acked = try queue.settle(initial.declared, .{ .operation = .{ .scope = object.scope, .principal = 0, .operation = 103 }, .lease = try selection.lease(0), .action = .ack }, fixture.guard());
    fixture.now = 200;
    const expired = try queue.expireTerminalHistory(initial.declared, queue.owner.root.position(), fixture.guard());
    try t.expectEqual(@as(u64, 1), expired.retained_from);
    const cut = queue.owner.root.position();
    while (!(try queue.archive(cut, .{ .frames = 2 }, fixture.guard())).complete) {}
    _ = try queue.checkpoint(queue.owner.root.position(), fixture.guard());
    _ = try queue.trimArchived(fixture.guard());
    try t.expectError(error.WalHistoryTrimmed, fixture.data.log().read(t.allocator, 23, 0, 1));
    _ = try fixture.collect();
    var name: [96]u8 = undefined;
    try t.expect(try fixture.data.objects().head(try s.LogSegment.segmentKey(sealed.segment.?, &name)) != null);
    try queue.deinit();
    fixture.close();
    try fixture.open(tmp.dir, false);
    queue = try s.QueuePartition.open(t.allocator, fixture.data.log(), fixture.data.objects(), initial, fixture.guard(), options);
    while (!(try queue.recoverStep(fixture.guard(), 1)).complete) {}
    var page = try queue.readClaimPage(initial.declared, .{ .receipt = claimed, .next = 0 }, .{}, t.allocator, fixture.guard());
    defer page.deinit();
    try t.expect(page.cursor.complete() and page.len == 1);
    try t.expectEqual(@as(u64, 1), page.basis.cut.retained_from);
    try t.expectEqual(p.QueueRead.State.acked, page.rows()[0].lease.state);
    const released = try queue.releaseClaimRead(initial.declared, .{ .operation = .{ .scope = object.scope, .principal = 0, .operation = 104 }, .claim = claimed }, fixture.guard());
    // A privately staged checkpoint grants no closure. The accepted old baseline
    // still retains the open selection, independently of current release state.
    const orphan = try s.LogRecovery.stage(fixture.data.objects(), .{ .root = queue.owner.root, .commitment = queue.owner.commitment });
    _ = try fixture.collect();
    try t.expect(try fixture.data.objects().head(try s.LogRecovery.key(orphan.content, &name)) == null);
    try t.expect(try fixture.data.objects().head(try s.LogSegment.segmentKey(sealed.segment.?, &name)) != null);
    _ = try queue.checkpoint(queue.owner.root.position(), fixture.guard());
    _ = try fixture.collect();
    try t.expect(try fixture.data.objects().head(try s.LogSegment.segmentKey(sealed.segment.?, &name)) == null);
    try t.expect(try fixture.data.objects().head(try s.QueueSelection.objectKey(claimed.leases.?, &name)) != null);
    try queue.deinit();
    fixture.close();
    try fixture.open(tmp.dir, false);
    queue = try s.QueuePartition.open(t.allocator, fixture.data.log(), fixture.data.objects(), initial, fixture.guard(), options);
    try t.expect((try queue.recoverStep(fixture.guard(), 1)).complete);
    try t.expectEqual(@as(u64, 1), queue.owner.root.retained_from);
    try t.expectEqualDeep(enqueued, try queue.enqueue(initial.declared, request, payload, fixture.guard()));
    try t.expectEqualDeep(claimed, try queue.claim(initial.declared, claimed.claim, fixture.guard()));
    try t.expectEqualDeep(acked, try queue.settle(initial.declared, acked.settlement, fixture.guard()));
    try t.expectEqualDeep(released, try queue.releaseClaimRead(initial.declared, released.release, fixture.guard()));
    try t.expectError(error.QueueReadReleased, queue.readClaimPage(initial.declared, .{ .receipt = claimed, .next = 0 }, .{}, t.allocator, fixture.guard()));
    var stale = acked.settlement;
    stale.operation.operation = 105;
    try t.expectError(error.QueueLeaseFenced, queue.settle(initial.declared, stale, fixture.guard()));
}

test "pinned cut redo rebuilds a real allocation inventory and catalog together after reopen" {
    try c.testing.withPinnedCut(checkCutRecovery);
}

// Keep the redo journal separate and disposable. Only the materialized
// objects, inventory, participant pin and catalog use the real local owner.
// Each step drops all of its handles before the next one opens the store.
fn checkCutRecovery(input: *const c.testing.PinnedCut) !void {
    const Redo = s.TestCutRedo;
    const h = input.candidate.frame.header;
    const Replay = local.TestCutReplay;
    const root = try Fixture.keyPair();
    const genesis: core.growing.Genesis = .{ .realm = input.cfg.scope.realm, .root_key = root.public_key.toBytes(), .max_clock_error_ms = 5 };
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var base: u64 = undefined;
    var ceiling: u64 = undefined;
    var original_charge: usize = undefined;
    const ReplayFault = struct {
        var content: ?std.Io.File.Handle = null;
        var real: *const std.Io.VTable = undefined;
        var armed: std.atomic.Value(bool) = .init(false);

        fn sync(context: ?*anyopaque, file: std.Io.File) std.Io.File.SyncError!void {
            if (armed.load(.acquire) and (if (content) |handle| handle == file.handle else (file.length(t.io) catch 0) == @FieldType(local.Backend, "data_allocations").record_bytes) and
                armed.swap(false, .acq_rel)) return error.InputOutput;
            return real.fileSync(context, file);
        }
    };
    ReplayFault.real = t.io.vtable;
    var vtable = t.io.vtable.*;
    vtable.fileSync = ReplayFault.sync;
    var fault_io = t.io;
    fault_io.vtable = &vtable;
    const Step = enum { seed, admit, refuse, intent, content, partial, replay, recover, collect, collected };
    for ([_]Step{ .seed, .admit, .refuse, .intent, .content, .partial, .replay, .recover, .collect, .collected }) |step| {
        const io = if (step == .intent or step == .content) fault_io else t.io;
        var owner = try local.Backend.open(t.allocator, io, tmp.dir, "target", .{});
        defer owner.deinit();
        var decoded: [Redo.max_objects]Redo.Put = undefined;
        var restart = if (step != .seed) try Replay.Restart.open(&owner, &decoded) else null;
        defer if (restart) |*r| r.deinit();
        if (restart) |*r| switch (step) {
            .admit => try t.expect(r.state == .prefix),
            .recover, .collect, .collected => try t.expect(r.state == .applied),
            else => try t.expect(r.state == .pending),
        };
        var pages = try local.PageStore.init(&owner, 1);
        defer pages.deinit();
        var journal: local.Store = .{ .backend = &owner };
        var engine = if (step == .seed) try Engine.bootstrap(&journal, &pages, genesis) else try Engine.open(&journal, &pages, genesis);
        try t.expectEqual(h.policy_epoch, engine.head.authorization.revision + 1);
        if (step == .collect) {
            try collectRecoveredCut(&owner, &engine, root, genesis.realm, false);
            continue;
        }
        if (step != .collected) try t.expectEqual(h.writer_epoch, engine.head.storage_epoch);
        const accepted = step == .recover or step == .collected;
        var data: local.DataStore = .{ .backend = &owner };
        const objects = data.objects();
        const log = data.log();
        if (step == .seed) {
            var redo = try Redo.Wal.openDiskWithOptions(t.allocator, io, owner.directory, Replay.Restart.path, Redo.rotating);
            defer redo.deinit();
            for (input.objects.objects.items) |item| _ = try objects.putImmutable(item.key, item.bytes, item.sha256);
            for (input.wal.partitions.items) |part| {
                for (0..part.next_lsn) |lsn| {
                    var one = try input.wal.readFrames(t.allocator, part.partition_id, lsn, 1);
                    defer one.deinit();
                    const frame = one.frames[0];
                    const fhead = frame.header;
                    _ = try log.append(part.partition_id, lsn, fhead.writer_epoch, fhead.policy_epoch, fhead.kind, frame.payload);
                }
            }
            base = (try owner.data_allocations.current()).tail;
            try Redo.copyPrefix(input.wal, &redo, h.lsn, h.partition_id);
            continue;
        }
        const scratch = try t.allocator.alloc(u8, Redo.limit + 32);
        defer t.allocator.free(scratch);
        var puts: [Redo.max_objects]Redo.Put = undefined;
        const redo = &restart.?.journal;
        if (step == .admit) {
            var stale = input.candidate;
            stale.frame.header.writer_epoch += 1;
            try t.expectError(error.StaleStorageEpoch, Replay.plan(&owner, redo, stale, scratch, &puts));
            stale = input.candidate;
            stale.frame.header.policy_epoch += 1;
            try t.expectError(error.AuthorizationChanged, Replay.plan(&owner, redo, stale, scratch, &puts));
            stale = input.candidate;
            stale.frame.header.lsn += 1;
            try t.expectError(error.WalLsnConflict, Replay.plan(&owner, redo, stale, scratch, &puts));
            var plan = try Replay.plan(&owner, redo, input.candidate, scratch, &puts);
            defer plan.close();
            const before = owner.allocated;
            original_charge = plan.projection_charge;
            ceiling = before + plan.journal_charge + plan.projection_charge;
            owner.limits.bytes = ceiling - 1;
            try t.expectError(error.StorageQuota, plan.admit());
            try t.expectEqual(before, owner.allocated);
            try t.expectEqual(h.lsn, try redo.tailLsn(h.partition_id));
            try t.expectEqual(base, (try owner.data_allocations.current()).tail);
            owner.limits.bytes = ceiling;
            try plan.admit();
            try t.expectEqual(ceiling, owner.allocated);
            try t.expectError(error.StorageQuota, owner.reserve(1, false));
            try t.expectError(error.InvalidCutRedo, plan.admit());
            try t.expect(!owner.collection.tryLock());
            try t.expect(!owner.authority.tryLock(t.io));
            try t.expectEqual(h.lsn, try owner.wal.log().tail(h.partition_id));
            continue;
        }
        try t.expectEqual(h.lsn + 1, try redo.tailLsn(h.partition_id));
        const cut = if (accepted) restart.?.state.applied else restart.?.state.pending;
        try t.expectEqual(base, cut.inventory.?.tail);
        try t.expectEqualDeep(input.candidate.frame, cut.frame);
        try t.expectEqualDeep(input.candidate.objects, cut.objects);
        try t.expectEqual(h.lsn + @as(u64, @intFromBool(accepted)), try log.tail(h.partition_id));
        for (input.wal.partitions.items) |part| {
            if (part.partition_id != h.partition_id) try t.expectEqual(part.next_lsn, try log.tail(part.partition_id));
        }
        if (!accepted) {
            var plan = try Replay.plan(&owner, redo, cut, scratch, &puts);
            defer plan.close();
            if (step == .refuse) {
                owner.limits.bytes = owner.allocated;
                try t.expectError(error.StorageQuota, plan.admit());
                try t.expectError(error.InvalidCutRedo, plan.materialize(1));
                try t.expectEqual(base, (try owner.data_allocations.current()).tail);
                try t.expectEqual(null, try owner.objects.headObject(cut.objects[0].key));
                continue;
            }
            // A new owner must fit the remaining work inside the original
            // ceiling even after a prefix made it to disk.
            owner.limits.bytes = ceiling;
            if (step == .replay) try t.expect(plan.projection_charge < original_charge);
            try plan.admit();
            const prepaid = owner.allocated;
            try t.expect(!owner.collection.tryLock());
            try t.expect(!owner.authority.tryLock(t.io));
            try t.expect(cut.objects.len > 1);
            if (step == .intent or step == .content) {
                ReplayFault.content = if (step == .content) owner.objects.local.disk.?.objects_dir.handle else null;
                ReplayFault.armed.store(true, .release);
                try t.expectError(error.InputOutput, plan.materialize(cut.objects.len));
                try t.expectEqual(base + s.TransitObjectStore.max_put_batch, (try owner.data_allocations.current()).tail);
                try t.expect(!ReplayFault.armed.load(.acquire));
                try t.expectEqual(step == .content, try owner.data_allocations.latest(plan.allocations[0].name()) != null);
                try t.expectEqual(null, try owner.objects.headObject(cut.objects[0].key));
                try t.expectError(error.InvalidCutRedo, plan.materialize(1));
                continue;
            }
            try plan.materialize(if (step == .partial) cut.objects.len / 2 else cut.objects.len);
            try t.expectEqual(prepaid, owner.allocated);
            try t.expectError(error.InvalidCutRedo, plan.materialize(cut.objects.len));
            continue;
        }
        if (step == .recover) try t.expectEqual(base + cut.objects.len, (try owner.data_allocations.current()).tail);
        for (cut.objects, 0..) |item, i| {
            const meta = (try objects.head(item.key)).?;
            try t.expectEqualDeep(item.sha256, meta.sha256);
            if (step == .collected) continue;
            const entry = (try owner.data_allocations.at(base + i)).item.?;
            try t.expectEqualSlices(u8, item.key, entry.object_key.slice());
            try t.expectEqualDeep(entry.meta, meta);
        }
        var catalog = try c.DirectCatalog.init(t.allocator, input.cfg, log, objects, log, objects, .{ .resident_pages = 1, .table = .{ .resident_pages = 1 } });
        defer catalog.deinit();
        try catalog.recover();
        try t.expectEqualDeep(input.state, try catalog.recoveryState());
        try t.expectEqualDeep(input.progress, (try catalog.store.clientTokenState(input.key)).?);
        if (step == .collected) {
            try t.expectError(error.StaleStorageEpoch, log.append(h.partition_id, h.lsn, h.writer_epoch, h.policy_epoch, h.kind, cut.frame.payload));
            continue;
        }
        try t.expectEqualDeep(input.acquired, try catalog.acquireTransaction(input.key, input.policy));
        try t.expectEqual(h.lsn + 1, try log.tail(h.partition_id));

        try collectRecoveredCut(&owner, &engine, root, genesis.realm, true);
    }
}

fn collectRecoveredCut(owner: *local.Backend, engine: *Engine, root: p.Ed25519.KeyPair, realm_id: u64, start: bool) !void {
    var clock: Fixture = .{};
    const original = engine.clock;
    defer engine.clock = original;
    engine.clock = .{ .context = &clock, .read = Fixture.clock };
    var collector: Collection = .{ .backend = owner };
    const orphan = "catalog-history/orphan";
    const fence = struct {
        fn apply(e: *Engine, signer: p.Ed25519.KeyPair, realm: u64) !u64 {
            return e.submit(try p.Growth.sign(.{ .realm = realm, .principal = 0, .sequence = (try e.principal(0)).sequence + 1, .command = .{ .storage_fence = {} } }, signer));
        }
    }.apply;
    if (start) {
        try owner.put(orphan, "unused", false);
        try collector.start(engine, try fence(engine, root, realm_id));
        return;
    }
    try t.expect((try collector.current()).?.phase != .complete);
    for (0..100_000) |_| {
        const state = (try collector.current()).?;
        if (state.phase == .complete) break;
        if (state.phase == .wait and clock.now < state.grace_until_ms) {
            clock.now = state.grace_until_ms + 1;
            _ = try fence(engine, root, realm_id);
        }
        try t.expect(try collector.step(engine, .{ .unix_ms = clock.now }));
    } else return error.FixtureBudget;
    try t.expect(!(try collector.current()).?.aborted);
    var data: local.DataStore = .{ .backend = owner };
    try t.expectEqual(null, try data.objects().head(orphan));
}
