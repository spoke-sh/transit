//! Signed direct-data capture composition; no actor or remote-effect dispatch.
const std = @import("std");
const t = std.testing;
const x = @import("transit_exchange_storage");
const c = x.data.catalog;
const p = c.protocol;
const d = p.DataLifecycle;
const Store = x.Store;
pub const lifecycle = @import("exchange_lifecycle.zig");
const Saved = struct { original: x.records.Original, stream: c.DirectLog.Definition, work: Store.Request };
/// Drain the already-authorized collection's bounded mark steps with the
/// exclusive disk owner. The service still establishes the cut, real-time grace
/// fence and physical sweep. No state, clock or reachability result is invented.
pub fn collectionMark(init: std.process.Init, root: []const u8, clock_error_ms: u32, segments_path: ?[]const u8) !void {
    const local = @import("transit_backend_local");
    var owner = try local.Backend.open(init.gpa, init.io, std.Io.Dir.cwd(), root, .{});
    defer owner.deinit();
    var pages = try local.PageStore.init(&owner, 8);
    defer pages.deinit();
    var journal: local.Store = .{ .backend = &owner };
    var engine = try local.DataAuthority.Engine.open(&journal, &pages, .{ .realm = 42, .root_key = (try p.Ed25519.KeyPair.generateDeterministic(@splat(17))).public_key.toBytes(), .max_clock_error_ms = clock_error_ms });
    var collector: local.DataCollection.Collector(c.DirectStorageGraph) = .{ .backend = &owner };
    for (0..100000) |steps| {
        const state = (try collector.current()) orelse return error.MissingCollection;
        try t.expect(!state.aborted);
        if (state.phase != .mark) {
            try t.expect(state.cuts.complete);
            if (segments_path) |out_path| {
                var keys: std.ArrayList([]const u8) = .empty;
                var cursor: u64 = 0;
                while (cursor < state.inventory_end) : (cursor += 1) {
                    if ((try owner.data_allocations.at(cursor)).item) |item| {
                        const key_slice = item.object_key.slice();
                        if (std.mem.startsWith(u8, key_slice, "log-segments/")) {
                            try keys.append(init.arena.allocator(), try init.arena.allocator().dupe(u8, key_slice));
                        }
                    }
                }
                const encoded = try p.Json.valueAlloc(init.arena.allocator(), keys.items);
                try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = out_path, .data = encoded });
            }
            std.debug.print("Exchange physical collection: {d} bounded mark steps completed.\n", .{steps});
            return;
        }
        try t.expect(try collector.step(&engine, .{ .unix_ms = @intCast(std.Io.Clock.real.now(init.io).toMilliseconds()) }));
    }
    return error.CaptureWorkBudget;
}

/// Private fixture inspection while the service is stopped. The exclusive
/// native owner and ordinary WAL/frame decoders verify accepted maintenance;
/// enabling a maintenance setting alone is not evidence of execution.
pub fn physical(init: std.process.Init, root: []const u8, profile: []const u8) !void {
    var owner = try @import("transit_backend_local").Backend.open(init.gpa, init.io, std.Io.Dir.cwd(), root, .{});
    defer owner.deinit();
    for (0..9) |index| {
        const path = try std.fmt.allocPrint(init.arena.allocator(), "{s}.exchange-storage.hold-{d}", .{ profile, index });
        const saved = try load(init, path);
        defer saved.deinit();
        const partition = saved.value.work.before.?.position.partition;
        const end = try owner.wal.log().tail(partition);
        try t.expect(end > 0);
        var batch = try owner.wal.log().read(init.gpa, partition, end - 1, 1);
        defer batch.deinit();
        try t.expectEqual(@as(usize, 1), batch.frames.len);
        const accepted = try c.storage.TablePartitionRecord.decodeFrame(init.gpa, batch.frames[0], partition, end - 1);
        try t.expectEqual(.kv, accepted.record.root.kind);
        try t.expect(std.meta.eql(saved.value.original.metadata, accepted.record.root.interpretation));
        try t.expect(accepted.record.root.next_segment > 1);
        try t.expect(accepted.record.root.maintenance.compacted_source_lsn > 0);
        try t.expect(accepted.record.root.maintenance.archived_source_lsn > 0);
    }
    std.debug.print("Exchange physical storage: nine metadata partitions flushed, archived and compacted.\n", .{});
}
fn operation(client: c.DirectTableClient, id: u64) d.Operation {
    return .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = id };
}
fn object(client: c.DirectTableClient, id: u64) d.Object {
    return .{ .scope = client.connection.scope, .branch = 1, .object = id };
}
fn uninstalled(client: c.DirectTableClient, id: u64) d.Definition {
    return .{ .object = object(client, id), .revision = 1, .digest = @splat(19) };
}
fn run(store: *Store, request: Store.Request) !void {
    const selected = try store.stage(request);
    for (0..128) |_| switch (try store.step(selected)) {
        .pending => {},
        .complete => return,
        .aborted => return error.UnexpectedAbortedCapture,
    };
    return error.CaptureWorkBudget;
}
fn runRecovering(store: *Store, request: Store.Request) !void {
    // Growth retains this exact original across bounded transport uncertainty.
    // The fault schedule uses run() so its driver can replace the process at
    // each selected boundary. Neither path chooses a fresh write on timeout.
    var staged = false;
    var delay_ms: u32 = 100;
    for (0..128) |_| {
        if (!staged) {
            _ = store.stage(request) catch |err| switch (err) {
                error.AuthorityTimeout, error.AuthorityUnavailable => {
                    try recoveryPause(store, &delay_ms, err);
                    continue;
                },
                else => return err,
            };
            staged = true;
        }
        const result = store.step(request.key) catch |err| switch (err) {
            error.AuthorityTimeout, error.AuthorityUnavailable => {
                try recoveryPause(store, &delay_ms, err);
                continue;
            },
            else => return err,
        };
        delay_ms = 100;
        switch (result) {
            .pending => {},
            .complete => return,
            .aborted => return error.UnexpectedAbortedCapture,
        }
    }
    return error.CaptureWorkBudget;
}
fn recoveryPause(store: *Store, delay_ms: *u32, cause: anyerror) !void {
    // A timed-out attempt may still hold the service lane. Preserve the same
    // original and fixed attempt/phase budgets without flooding its recovery.
    std.debug.print("Capture original recovery after {s}\n", .{@errorName(cause)});
    try std.Io.sleep(store.client.service.http.io, .fromMilliseconds(delay_ms.*), .awake);
    delay_ms.* = @min(1000, delay_ms.* * 2);
}
fn snapshotForRead(store: *Store, original: x.records.Original) !Store.Snapshot {
    // Cold metadata recovery may outlive one transport wait. No reader has
    // been acquired and no bytes have been returned yet, so retrying this
    // initial observation cannot splice another cut into an existing result.
    var delay_ms: u32 = 100;
    for (0..128) |_| {
        const found = store.snapshot(original) catch |err| switch (err) {
            error.AuthorityTimeout, error.AuthorityUnavailable => {
                try recoveryPause(store, &delay_ms, err);
                continue;
            },
            else => return err,
        };
        try t.expect(found != null);
        return found.?;
    }
    return error.CaptureWorkBudget;
}
fn declare(init: std.process.Init, client: c.DirectTableClient, role: u64, base: u64) !struct { original: x.records.Original, stream: c.DirectLog.Definition } {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const initialized = try client.call(.initialize);
    initialized.deinit();
    const declaration = try c.DirectKVClient.prepareDeclaration(arena.allocator(), .{
        .binding = .{ .definition = p.Growth.current_definition, .identity = operation(client, (base + 1)), .target = object(client, (base + 0)), .action = .create, .expected_definition = null, .expected_data = null, .intent = undefined },
        .namespace = 1,
        .name = try .init(try std.fmt.allocPrint(arena.allocator(), "capture_metadata_{d}", .{base})),
        .action = .{ .create = .{ .owner = role, .spec = Store.spec } },
    });
    _ = try c.DirectKVClient.apply(&arena, client, .{ .declaration = .{ .declaration = declaration, .command = .admit, .steps = 1 } });
    _ = try c.DirectKVClient.apply(&arena, client, .{ .declaration = .{ .declaration = declaration, .command = .execute, .steps = 64 } });
    const kv = (try c.DirectKVClient.apply(&arena, client, .{ .observe = object(client, (base + 0)) })).definition;
    const intent: c.DirectLog.Intent = .{ .kind = .stream, .namespace = 1, .name = try .init(try std.fmt.allocPrint(arena.allocator(), "capture_chunks_{d}", .{base})), .action = .{ .create = .{
        .owner = role,
        .schema = Store.schema((base + 10)),
        .configuration = .{ .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 }, .retention = .{ .max_age_ms = null }, .policy = .{ .stream = .{ .compact_key_column = null, .timestamp_column = null } } },
        .limits = .{ .append_rows = 1, .append_bytes = 256 * 1024, .claim_rows = 1, .read_rows = 32, .read_bytes = 256 * 1024, .active_leases = 16, .waiters = 16, .timer_steps = 16 },
    } } };
    const create: c.DirectLog.Request = .{ .intent = intent, .binding = .{ .definition = p.Growth.current_definition, .identity = operation(client, (base + 11)), .target = object(client, (base + 10)), .action = .create, .expected_definition = null, .expected_data = null, .intent = try intent.digest(init.gpa) } };
    _ = try c.DirectLogClient.apply(&arena, client, .{ .admit = create });
    const log = (try c.DirectLogClient.apply(&arena, client, .{ .operation = .{ .binding = create.binding, .command = .execute, .steps = 64 } })).operation.operation.resulting.?;
    const target: p.StreamQueue.Partition = .{ .definition = p.Growth.current_definition, .interpretation = log.stored.declaration.interpretation, .partition = 0 };
    // These definitions are attribution fixtures only. Storage does not admit an
    // effect or authenticate this synthetic caller/input/destination policy.
    const original: x.records.Original = .{ .capture = operation(client, (base + 50)), .caller = 9, .input = .{ .target = .{ .definition = p.Growth.current_definition, .interpretation = uninstalled(client, (base + 20)), .partition = 0 }, .operation = operation(client, (base + 51)), .ordinal = 0 }, .protocol = 1, .metadata = kv.interpretation.interpretation, .stream = target, .outbox = .{ .definition = p.Growth.current_definition, .interpretation = uninstalled(client, (base + 30)), .partition = 0 }, .destination = uninstalled(client, (base + 40)), .policy = uninstalled(client, (base + 60)), .deadline_ms = 1000000, .parent = null, .limits = .{ .chunk_bytes = 65536, .bytes = 32 * 1024 * 1024, .chunks = 1024, .followups = 0 } };
    return .{ .original = original, .stream = log };
}
pub fn prepare(init: std.process.Init, client: c.DirectTableClient, role: u64, path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const declared = try declare(init, client, role, 750000);
    const original = declared.original;
    const log = declared.stream;
    var store = Store.init(init.gpa, client);
    defer store.deinit();
    var work: Store.Request = .{ .definition = p.Growth.current_definition, .original = original, .stream = log, .key = try Store.key(client.connection, @splat(99), operation(client, 751000)), .namespace = 1, .base = 751000, .before = null, .work = .create, .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "") };
    try run(&store, work);
    const before = (try store.snapshot(original)).?;
    var bytes: [65536]u8 = undefined;
    for (&bytes, 0..) |*byte, i| byte.* = @truncate(i * 73 + 19);
    work.base = 751032;
    work.key = try Store.key(client.connection, @splat(99), operation(client, work.base));
    work.before = before;
    work.bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), &bytes);
    work.work = .{ .append = .{ .capture = original.capture, .append = operation(client, work.base + 4), .direction = .request, .ordinal = 0, .kind = 1, .offset = 0, .length = bytes.len, .digest = x.records.digest(&bytes), .attempt = null } };
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = try p.Json.valueAlloc(arena.allocator(), Saved{ .original = original, .stream = log, .work = work }) });
    _ = try store.stage(work);
}
fn load(init: std.process.Init, path: []const u8) !std.json.Parsed(Saved) {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, path, init.arena.allocator(), .limited(512 * 1024));
    return p.Json.parseFromSliceOwned(Saved, init.gpa, bytes);
}
fn savedWork(comptime T: type, init: std.process.Init, path: []const u8, proposed: T) !std.json.Parsed(T) {
    const bytes = std.Io.Dir.cwd().readFileAlloc(init.io, path, init.arena.allocator(), .limited(512 * 1024)) catch |err| switch (err) {
        error.FileNotFound => blk: {
            const encoded = try p.Json.valueAlloc(init.arena.allocator(), proposed);
            try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = encoded });
            break :blk encoded;
        },
        else => return err,
    };
    return p.Json.parseFromSliceOwned(T, init.gpa, bytes);
}
pub fn recover(init: std.process.Init, client: c.DirectTableClient, path: []const u8) !void {
    const saved = try load(init, path);
    defer saved.deinit();
    var store = Store.init(init.gpa, client);
    defer store.deinit();
    try run(&store, saved.value.work);
    const head = (try store.snapshot(saved.value.original)).?;
    try t.expectEqual(@as(u64, 1), head.head.request.chunks);
    try t.expectEqual(@as(u64, 65536), head.head.request.bytes);
    var seal = saved.value.work;
    seal.base = 751064;
    seal.key = try Store.key(client.connection, @splat(99), operation(client, seal.base));
    seal.before = head;
    seal.work = .{ .seal = .request };
    seal.bytes = try c.DirectTableProtocol.Binary.encode(init.arena.allocator(), "request-complete");
    const original_seal = try savedWork(Store.Request, init, try std.fmt.allocPrint(init.arena.allocator(), "{s}.seal", .{path}), seal);
    defer original_seal.deinit();
    try run(&store, original_seal.value);
}
pub fn verify(init: std.process.Init, client: c.DirectTableClient, path: []const u8) !void {
    const saved = try load(init, path);
    defer saved.deinit();
    var store = Store.init(init.gpa, client);
    defer store.deinit();
    const head = (try store.snapshot(saved.value.original)).?;
    const descriptor = try store.descriptor(saved.value.original, .request, 0, null);
    try t.expect(head.head.request_seal != null);
    var output: std.heap.ArenaAllocator = .init(init.gpa);
    defer output.deinit();
    const cursor = (try c.DirectStreamClient.apply(&output, client, .{ .cursor = .{ .target = saved.value.original.stream, .read = descriptor.read.handle() } })).cursor;
    const page = (try c.DirectStreamClient.apply(&output, client, .{ .page = .{ .cursor = cursor, .limits = .{ .rows = 1, .encoded_bytes = 256 * 1024, .scanned_rows = 1 } } })).page;
    try t.expect(page.cursor.coverage.complete);
    try t.expectEqual(@as(usize, 1), page.rows.len);
    const bytes = page.rows[0].value.cells[1].value.atom.bytes;
    try descriptor.chunk.verify(bytes);
    for (bytes, 0..) |byte, i| try t.expectEqual(@as(u8, @truncate(i * 73 + 19)), byte);
    const cut = (try c.DirectStreamClient.apply(&output, client, .{ .observe = saved.value.original.stream })).cut;
    try t.expectEqual(@as(u64, 1), cut.next);
}
pub fn readerWork(init: std.process.Init, client: c.DirectTableClient, path: []const u8, phase: []const u8) !void {
    const saved = try load(init, path);
    defer saved.deinit();
    var store = Store.init(init.gpa, client);
    defer store.deinit();
    const head = (try store.snapshot(saved.value.original)).?;
    const proposed = try x.Reader.prepare(&store, head, .request, 1, @splat(99), 752000);
    const read = try savedWork(x.Reader.Saved, init, try std.fmt.allocPrint(init.arena.allocator(), "{s}.read", .{path}), proposed);
    defer read.deinit();
    var reader = try x.Reader.init(init.gpa, client, read.value);
    defer reader.deinit();
    try reader.stage();
    if (std.mem.eql(u8, phase, "reader-close")) {
        for (0..8) |_| {
            if (try reader.close()) break;
        } else return error.CaptureWorkBudget;
        try t.expectError(error.ExchangeReadClosed, reader.open());
        return;
    }
    for (0..8) |_| {
        if (try reader.open()) break;
    } else return error.CaptureWorkBudget;
    if (std.mem.eql(u8, phase, "reader-open")) return;
    const captured = try reader.next(init.gpa);
    defer init.gpa.free(captured.bytes);
    try t.expect(captured.complete and captured.member != null);
    try t.expectEqual(@as(usize, 65536), captured.bytes.len);
    for (captured.bytes, 0..) |byte, i| try t.expectEqual(@as(u8, @truncate(i * 73 + 19)), byte);
    const terminal = try reader.next(init.gpa);
    try t.expect(terminal.complete and terminal.member == null);
    // Retained output survives another call's scratch reuse.
    for (captured.bytes, 0..) |byte, i| try t.expectEqual(@as(u8, @truncate(i * 73 + 19)), byte);
}

fn fill(bytes: []u8, ordinal: usize) void {
    for (bytes, 0..) |*byte, i| byte.* = @truncate(i * 73 + ordinal * 29 + 19);
}
fn append(store: *Store, scratch: *std.heap.ArenaAllocator, work: *Store.Request, direction: x.records.Direction, bytes: []const u8) !void {
    work.base += 32;
    work.key = try Store.key(store.client.connection, work.key.account, operation(store.client, work.base));
    work.before = (try store.snapshot(work.original)).?;
    const coverage = work.before.?.head.coverage(direction);
    work.work = .{ .append = .{ .capture = work.original.capture, .append = operation(store.client, work.base + 4), .direction = direction, .ordinal = coverage.chunks, .kind = 1, .offset = coverage.bytes, .length = @intCast(bytes.len), .digest = x.records.digest(bytes), .attempt = if (direction == .request) null else .{ .effect = 1, .attempt = 1, .executor = 1, .generation = 1, .receipt = .{ .bytes = 1, .sha256 = @splat(11) } } } };
    work.bytes = try c.DirectTableProtocol.Binary.encode(scratch.allocator(), bytes);
    try runRecovering(store, work.*);
}
fn sealDirection(store: *Store, scratch: *std.heap.ArenaAllocator, work: *Store.Request, direction: x.records.Direction) !void {
    work.base += 32;
    work.key = try Store.key(store.client.connection, work.key.account, operation(store.client, work.base));
    work.before = (try store.snapshot(work.original)).?;
    work.work = .{ .seal = direction };
    work.bytes = try c.DirectTableProtocol.Binary.encode(scratch.allocator(), "finite-witness");
    try runRecovering(store, work.*);
}
pub fn growth(init: std.process.Init, client: c.DirectTableClient, path: []const u8) !void {
    const saved = try load(init, path);
    defer saved.deinit();
    var store = Store.init(init.gpa, client);
    defer store.deinit();
    var scratch: std.heap.ArenaAllocator = .init(init.gpa);
    defer scratch.deinit();
    var work = saved.value.work;
    work.original.capture = operation(client, 760000);
    work.base = 760032;
    work.key = try Store.key(client.connection, @splat(100), operation(client, work.base));
    work.before = null;
    work.work = .create;
    work.bytes = try c.DirectTableProtocol.Binary.encode(scratch.allocator(), "");
    try runRecovering(&store, work);
    var bytes: [65536]u8 = undefined;
    for (0..256) |ordinal| {
        _ = scratch.reset(.retain_capacity);
        fill(&bytes, ordinal);
        try append(&store, &scratch, &work, .request, &bytes);
        if (ordinal == 127) {
            // Another capture shares the Stream. Its members are traversal
            // gaps, not part of the large capture's ordered coverage.
            var other = work;
            other.original.capture = operation(client, 790000);
            other.base = 790032;
            other.key = try Store.key(client.connection, @splat(100), operation(client, other.base));
            other.before = null;
            other.work = .create;
            other.bytes = try c.DirectTableProtocol.Binary.encode(scratch.allocator(), "");
            try runRecovering(&store, other);
            try append(&store, &scratch, &other, .request, "");
            try sealDirection(&store, &scratch, &other, .request);
            try append(&store, &scratch, &other, .response, "single-response");
            try sealDirection(&store, &scratch, &other, .response);
            try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = try std.fmt.allocPrint(init.arena.allocator(), "{s}.empty", .{path}), .data = try p.Json.valueAlloc(scratch.allocator(), Saved{ .original = other.original, .stream = other.stream, .work = other }) });
        }
        if (ordinal % 32 == 31) std.debug.print("capture growth: {d} chunks\n", .{ordinal + 1});
    }
    _ = scratch.reset(.retain_capacity);
    try sealDirection(&store, &scratch, &work, .request);
    for ([_]usize{ 0, 1, 65536 }, 0..) |length, ordinal| {
        _ = scratch.reset(.retain_capacity);
        fill(bytes[0..length], ordinal);
        try append(&store, &scratch, &work, .response, bytes[0..length]);
    }
    _ = scratch.reset(.retain_capacity);
    try sealDirection(&store, &scratch, &work, .response);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = try std.fmt.allocPrint(init.arena.allocator(), "{s}.growth", .{path}), .data = try p.Json.valueAlloc(scratch.allocator(), Saved{ .original = work.original, .stream = work.stream, .work = work }) });
}
pub fn growthRead(init: std.process.Init, client: c.DirectTableClient, path: []const u8) !void {
    const saved = try load(init, try std.fmt.allocPrint(init.arena.allocator(), "{s}.growth", .{path}));
    defer saved.deinit();
    var store = Store.init(init.gpa, client);
    defer store.deinit();
    for ([_]x.records.Direction{ .request, .response }, 0..) |direction, index| {
        const head = try snapshotForRead(&store, saved.value.original);
        const read = try x.Reader.prepare(&store, head, direction, 1, @splat(100), 780000 + index * 32);
        var reader = try x.Reader.init(init.gpa, client, read);
        defer reader.deinit();
        try reader.stage();
        for (0..8) |_| {
            if (try reader.open()) break;
        } else return error.CaptureWorkBudget;
        var count: usize = 0;
        var total: usize = 0;
        var hash: std.crypto.hash.sha2.Sha256 = .init(.{});
        for (0..1024) |_| {
            const page = try reader.next(init.gpa);
            defer if (page.member != null) init.gpa.free(page.bytes);
            if (page.member) |member| {
                try t.expectEqual(count, member.ordinal);
                try t.expectEqual(total, member.offset);
                const expected: usize = if (direction == .request) 65536 else ([_]usize{ 0, 1, 65536 })[count];
                try t.expectEqual(expected, page.bytes.len);
                for (page.bytes, 0..) |byte, i| try t.expectEqual(@as(u8, @truncate(i * 73 + count * 29 + 19)), byte);
                hash.update(page.bytes);
                total += page.bytes.len;
                count += 1;
            }
            if (page.complete) break;
        } else return error.CaptureWorkBudget;
        try t.expectEqual(@as(usize, if (direction == .request) 256 else 3), count);
        var digest: [32]u8 = undefined;
        hash.final(&digest);
        std.debug.print("{{\"capture_direction\":\"{s}\",\"chunks\":{d},\"bytes\":{d},\"sha256\":\"{x}\"}}\n", .{ @tagName(direction), count, total, &digest });
        for (0..8) |_| {
            if (try reader.close()) break;
        } else return error.CaptureWorkBudget;
    }
    const small = try load(init, try std.fmt.allocPrint(init.arena.allocator(), "{s}.empty", .{path}));
    defer small.deinit();
    for ([_]x.records.Direction{ .request, .response }, 0..) |direction, index| {
        const head = try snapshotForRead(&store, small.value.original);
        var reader = try x.Reader.init(init.gpa, client, try x.Reader.prepare(&store, head, direction, 1, @splat(100), 781000 + index * 32));
        defer reader.deinit();
        try reader.stage();
        for (0..8) |_| {
            if (try reader.open()) break;
        } else return error.CaptureWorkBudget;
        const page = try reader.next(init.gpa);
        defer init.gpa.free(page.bytes);
        try t.expect(page.complete and page.member != null);
        try t.expectEqualSlices(u8, if (direction == .request) "" else "single-response", page.bytes);
        const terminal = try reader.next(init.gpa);
        try t.expect(terminal.complete and terminal.member == null);
        for (0..8) |_| {
            if (try reader.close()) break;
        } else return error.CaptureWorkBudget;
    }
}

pub fn retention(init: std.process.Init, client: c.DirectTableClient, role: u64, path: []const u8, recovering: bool) !void {
    var store = Store.init(init.gpa, client);
    defer store.deinit();
    var scratch: std.heap.ArenaAllocator = .init(init.gpa);
    defer scratch.deinit();
    for (0..9) |index| {
        _ = scratch.reset(.retain_capacity);
        const base = 800000 + index * 1000;
        const saved_path = try std.fmt.allocPrint(init.arena.allocator(), "{s}.hold-{d}", .{ path, index });
        if (!recovering) {
            const declared = try declare(init, client, role, base);
            var work: Store.Request = .{ .definition = p.Growth.current_definition, .original = declared.original, .stream = declared.stream, .key = try Store.key(client.connection, @splat(101), operation(client, base + 100)), .namespace = 1, .base = base + 100, .before = null, .work = .create, .bytes = try c.DirectTableProtocol.Binary.encode(scratch.allocator(), "") };
            // The fault and growth schedules exercise Store.create. Seed these
            // completed initial heads through ordinary signed KV operations so
            // collection concentrates on the nine held append/read boundaries,
            // without nine unrelated completed creation journals in its cut.
            const head = try p.Json.valueAllocBounded(scratch.allocator(), try x.Publication.Head.init(work.original), x.records.record_bytes);
            const seed = try c.DirectKVClient.prepareMutation(&scratch, .{ .definition = p.Growth.current_definition, .identity = operation(client, base + 100), .target = work.original.metadata.object, .action = .insert, .expected_definition = work.original.metadata, .expected_data = null, .intent = undefined }, Store.spec, &.{.{ .put = .{ .key = &try Store.manifestKey(work.original, .head, .request, 0), .value = .{ .value = .{ .atom = .{ .bytes = head } } }, .expect = .absent } }});
            _ = try c.DirectKVClient.apply(&scratch, client, .{ .mutate = seed });
            work.base += 32;
            work.key = try Store.key(client.connection, work.key.account, operation(client, work.base));
            work.before = (try store.snapshot(work.original)).?;
            work.bytes = try c.DirectTableProtocol.Binary.encode(scratch.allocator(), "held-capture");
            work.work = .{ .append = .{ .capture = work.original.capture, .append = operation(client, work.base + 4), .direction = .request, .ordinal = 0, .kind = 1, .offset = 0, .length = 12, .digest = x.records.digest("held-capture"), .attempt = null } };
            try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = saved_path, .data = try p.Json.valueAlloc(scratch.allocator(), Saved{ .original = work.original, .stream = work.stream, .work = work }) });
        }
        const saved = try load(init, saved_path);
        defer saved.deinit();
        _ = try store.stage(saved.value.work);
        if (!recovering and index == 0) continue;
        for (0..128) |_| {
            const result = try store.step(saved.value.work.key);
            if (result == .aborted) return error.UnexpectedAbortedCapture;
            if (!recovering) switch (index) {
                1 => if (store.progress.phase == .writing and store.progress.transaction != null and store.progress.transaction.?.last_statement != 0) break,
                2 => if (store.progress.phase == .retaining) break,
                3 => if (store.progress.phase == .finalizing and store.progress.transaction == null) break,
                4 => if (store.progress.phase == .publishing) break,
                else => {},
            };
            if (result == .complete) break;
        } else return error.CaptureWorkBudget;
        if (!recovering and index < 6) continue;
        var seal = saved.value.work;
        seal.base = base + 164;
        seal.key = try Store.key(client.connection, seal.key.account, operation(client, seal.base));
        seal.before = (try store.snapshot(seal.original)).?;
        seal.work = .{ .seal = .request };
        seal.bytes = try c.DirectTableProtocol.Binary.encode(scratch.allocator(), "held-witness");
        const original_seal = try savedWork(Store.Request, init, try std.fmt.allocPrint(init.arena.allocator(), "{s}.seal", .{saved_path}), seal);
        defer original_seal.deinit();
        _ = try store.stage(original_seal.value);
        for (0..128) |_| {
            const result = try store.step(original_seal.value.key);
            if (result == .aborted) return error.UnexpectedAbortedCapture;
            if (!recovering and index == 6 and store.progress.transaction != null and store.progress.transaction.?.last_statement != 0) break;
            if (result == .complete) break;
        } else return error.CaptureWorkBudget;
        if (!recovering and index == 6) continue;
        const head = (try store.snapshot(seal.original)).?;
        const read_path = try std.fmt.allocPrint(init.arena.allocator(), "{s}.read", .{saved_path});
        const proposed = try x.Reader.prepare(&store, head, .request, 1, @splat(101), base + 300);
        const original_read = try savedWork(x.Reader.Saved, init, read_path, proposed);
        defer original_read.deinit();
        var reader = try x.Reader.init(init.gpa, client, original_read.value);
        defer reader.deinit();
        try reader.stage();
        if (!recovering and index == 7) {
            // Both acquisitions reached the owners, but no reader checkpoint
            // observed their replies. Only Saved and native roots survive.
            _ = try c.DirectStreamClient.apply(&scratch, client, .{ .mutate = .{ .work = .{ .consume = original_read.value.read } } });
            _ = try c.DirectKVClient.apply(&scratch, client, .{ .pin = .{ .object = seal.original.metadata.object, .owner = original_read.value.operation(2), .expected = original_read.value.snapshot.position } });
            continue;
        }
        if (recovering and index == 8) {
            // This reader was already closing at the collection cut.
            for (0..8) |_| {
                if (try reader.close()) break;
            } else return error.CaptureWorkBudget;
            const refreshed = (try store.snapshot(seal.original)).?;
            const replacement = try x.Reader.init(init.gpa, client, try x.Reader.prepare(&store, refreshed, .request, 1, @splat(101), base + 400));
            reader.deinit();
            reader = replacement;
            try reader.stage();
        }
        for (0..8) |_| {
            const ready = try reader.open();
            if (ready) break;
        } else return error.CaptureWorkBudget;
        if (!recovering and index == 8) {
            try t.expect(!try reader.close());
            _ = try c.DirectStreamClient.apply(&scratch, client, .{ .mutate = .{ .work = .{ .release = .{ .target = original_read.value.read.target, .operation = original_read.value.operation(3), .read = reader.progress.read.?.handle() } } } });
            continue;
        }
        if (recovering) {
            const page = try reader.next(init.gpa);
            defer init.gpa.free(page.bytes);
            try t.expect(page.complete);
            try t.expectEqualSlices(u8, "held-capture", page.bytes);
        }
        for (0..8) |_| {
            const closed = try reader.close();
            if ((!recovering and reader.progress.read_closed) or closed) break;
        } else return error.CaptureWorkBudget;
    }
    if (!recovering) {
        var after: ?u64 = null;
        var count: usize = 0;
        var pages: usize = 0;
        for (0..128) |_| {
            const page = try Store.pending(client, .{ .definition = p.Growth.current_definition, .connection = client.connection, .account = @splat(101) }, after);
            _ = scratch.reset(.retain_capacity);
            const encoded = try p.Json.valueAllocBounded(scratch.allocator(), page, 256 * 1024);
            try t.expect(encoded.len <= 256 * 1024);
            for (page.entries) |entry| if (entry != null) {
                count += 1;
            };
            pages += 1;
            after = page.next;
            if (after == null) break;
        } else return error.CaptureWorkBudget;
        try t.expect(pages > 1 and count > 8);
    }
}

pub fn conflicts(init: std.process.Init, client: c.DirectTableClient, path: []const u8) !void {
    const saved = try load(init, path);
    defer saved.deinit();
    var store = Store.init(init.gpa, client);
    defer store.deinit();
    const before = (try store.snapshot(saved.value.original)).?;
    var stale = saved.value.work;
    stale.base = 754000;
    stale.key = try Store.key(client.connection, @splat(99), operation(client, stale.base));
    stale.work.append.append = operation(client, stale.base + 4);
    _ = try store.stage(stale);
    for (0..128) |_| {
        const result = try store.step(stale.key);
        if (result == .aborted) break;
        try t.expect(result != .complete);
    } else return error.CaptureWorkBudget;
    try t.expectEqualDeep(before.head, (try store.snapshot(saved.value.original)).?.head);
    // A current row revision cannot authorize a fabricated unsealed head.
    var forged = stale;
    forged.base = 754800;
    forged.key = try Store.key(client.connection, @splat(99), operation(client, forged.base));
    forged.before = before;
    forged.before.?.head = try Store.publication.Head.init(saved.value.original);
    forged.work.append.append = operation(client, forged.base + 4);
    _ = try store.stage(forged);
    for (0..128) |_| {
        const result = try store.step(forged.key);
        if (result == .aborted) break;
        try t.expect(result != .complete);
    } else return error.CaptureWorkBudget;
    const unchanged = (try store.snapshot(saved.value.original)).?;
    try t.expectEqualDeep(before.head, unchanged.head);
    try t.expectEqualDeep(before.revision, unchanged.revision);
    var changed = saved.value.work;
    changed.bytes = try c.DirectTableProtocol.Binary.encode(init.arena.allocator(), "changed");
    changed.work.append.length = 7;
    changed.work.append.digest = x.records.digest("changed");
    try t.expectError(error.Conflict, store.stage(changed));
    const encoded = try p.Json.valueAlloc(init.arena.allocator(), changed);
    const foreign = try std.mem.replaceOwned(u8, init.gpa, encoded, @tagName(p.Growth.current_definition), "foreign");
    defer init.gpa.free(foreign);
    try t.expectError(error.InvalidJsonShape, p.Json.parseFromSliceOwned(Store.Request, init.gpa, foreign));
    var memory: [0]u8 = .{};
    var fixed: std.heap.FixedBufferAllocator = .init(&memory);
    var refused = Store.init(fixed.allocator(), client);
    defer refused.deinit();
    try t.expectError(error.OutOfMemory, refused.step(saved.value.work.key));
    try t.expectEqual(.complete, try store.step(saved.value.work.key));
    try verify(init, client, path);
    // Another capture changes the same KV after publication work is saved.
    // The original atomic mutation fences only this capture's prepared head.
    var scratch: std.heap.ArenaAllocator = .init(init.gpa);
    defer scratch.deinit();
    var fresh = saved.value.work;
    fresh.original.capture = operation(client, 754050);
    fresh.base = 754100;
    fresh.key = try Store.key(client.connection, @splat(104), operation(client, fresh.base));
    fresh.before = null;
    fresh.work = .create;
    fresh.bytes = try c.DirectTableProtocol.Binary.encode(scratch.allocator(), "");
    try run(&store, fresh);
    fresh.base += 32;
    fresh.key = try Store.key(client.connection, fresh.key.account, operation(client, fresh.base));
    fresh.before = (try store.snapshot(fresh.original)).?;
    fresh.work = saved.value.work.work;
    fresh.work.append.capture = fresh.original.capture;
    fresh.work.append.append = operation(client, fresh.base + 4);
    fresh.bytes = saved.value.work.bytes;
    var rival = fresh;
    rival.base += 32;
    rival.key = try Store.key(client.connection, rival.key.account, operation(client, rival.base));
    rival.work.append.append = operation(client, rival.base + 4);
    const cut = (try c.DirectStreamClient.apply(&scratch, client, .{ .observe = fresh.original.stream })).cut;
    // Both writers evaluate against the same accepted head before either
    // settles. Exactly one common decision may append the next member.
    for ([_]Store.Request{ fresh, rival }) |candidate| {
        _ = try store.stage(candidate);
        for (0..128) |_| {
            try t.expectEqual(.pending, try store.step(candidate.key));
            if (store.progress.transaction != null and store.progress.transaction.?.last_statement != 0) break;
        } else return error.CaptureWorkBudget;
    }
    for (0..128) |_| {
        try t.expectEqual(.pending, try store.step(fresh.key));
        if (store.progress.phase == .publishing) break;
    } else return error.CaptureWorkBudget;
    for (0..128) |_| {
        const result = try store.step(rival.key);
        try t.expect(result != .complete);
        if (result == .aborted) break;
    } else return error.CaptureWorkBudget;
    const after_race = (try c.DirectStreamClient.apply(&scratch, client, .{ .observe = fresh.original.stream })).cut;
    try t.expectEqual(cut.next + 1, after_race.next);
    const noise = try c.DirectKVClient.prepareMutation(&scratch, .{ .definition = p.Growth.current_definition, .identity = operation(client, 754700), .target = fresh.original.metadata.object, .action = .insert, .expected_definition = fresh.original.metadata, .expected_data = null, .intent = undefined }, Store.spec, &.{.{ .put = .{ .key = "independent-key", .value = .{ .value = .{ .atom = .{ .bytes = "concurrent" } } }, .expect = .absent } }});
    _ = try c.DirectKVClient.apply(&scratch, client, .{ .mutate = noise });
    for (0..128) |_| {
        const result = try store.step(fresh.key);
        try t.expect(result != .aborted);
        if (result == .complete) break;
    } else return error.CaptureWorkBudget;
    try t.expectEqual(@as(u64, 1), (try store.snapshot(fresh.original)).?.head.request.chunks);
}

fn permission(admin: anytype, configuration: c.DirectCatalog.Configuration, original: x.records.Original, role: u64, metadata: bool, allow: bool) !void {
    const binding = try c.TableAuthority.binding(configuration.scope, if (metadata) .kv else .stream, if (metadata) original.metadata.object.object else original.stream.interpretation.object.object);
    const target = (try admin.query(.{ .binding = .{ .domain = if (metadata) configuration.authority.kv_domain else configuration.authority.stream_domain, .key = binding } })).body.authorization.body.binding orelse return error.MissingCaptureAuthority;
    const rights = if (metadata) c.KVAuthority.read else c.LogAuthority.read;
    _ = try admin.change(if (allow) .{ .grant = .{ .object = target.reference, .grantee = role, .privileges = rights } } else .{ .revoke_privileges = .{ .object = target.reference, .grantee = role, .privileges = rights, .behavior = .cascade } });
}
fn originalRead(store: *Store, snapshot: Store.Snapshot, direction: x.records.Direction, account: [32]u8, base: u64) !x.Reader.Saved {
    const key = try Store.key(store.client.connection, account, operation(store.client, base));
    const inspected = try store.client.call(.{ .client_progress = .{ .inspect = key } });
    defer inspected.deinit();
    const state = inspected.value.result.client_progress.state orelse
        return x.Reader.prepare(store, snapshot, direction, 1, account, base);
    // A diagnostic continuation must resolve the saved acquisition, even if
    // its own metadata pin has advanced the current partition position.
    const reference = state.receipt.binding.intent.external.record;
    const bytes = try c.DirectRecord.read(store.arena.allocator(), store.client, reference);
    const wrapper = (try p.Json.parseFromSlice(c.DirectOwnedRecord.Envelope, store.arena.allocator(), bytes)).value;
    try wrapper.validate(reference);
    try t.expectEqual(x.Reader.original_format, wrapper.format);
    const guarded = try wrapper.bytes.decode(store.arena.allocator(), c.DirectRecord.max_bytes);
    const saved = (try p.Json.parseFromSlice(x.Reader.Saved, store.arena.allocator(), try store.unguard(guarded, snapshot.head.original))).value;
    try saved.validate();
    try t.expectEqualDeep(key, saved.key);
    try t.expectEqual(direction, saved.direction);
    try t.expectEqualDeep(snapshot.head.original, saved.snapshot.head.original);
    return saved;
}
fn closeRead(reader: *x.Reader) !void {
    var delay_ms: u32 = 100;
    for (0..8) |_| {
        const closed = reader.close() catch |err| switch (err) {
            error.AuthorityTimeout, error.AuthorityUnavailable => {
                try recoveryPause(&reader.store, &delay_ms, err);
                continue;
            },
            else => return err,
        };
        if (closed) return;
    }
    return error.CaptureWorkBudget;
}
pub fn access(init: std.process.Init, owner: c.DirectTableClient, configuration: c.DirectCatalog.Configuration, path: []const u8, phase: []const u8) !void {
    var admin: @import("fixture_direct_client_admin").Admin = .{ .client = owner.authority };
    const empty = std.mem.indexOf(u8, phase, "empty") != null;
    const selected_path = if (empty) try std.fmt.allocPrint(init.arena.allocator(), "{s}.growth", .{path}) else path;
    const saved = try load(init, selected_path);
    defer saved.deinit();
    const viewer_path = try std.fmt.allocPrint(init.arena.allocator(), "{s}.viewer", .{path});
    const key = try p.Ed25519.KeyPair.generateDeterministic(@splat(31));
    if (std.mem.eql(u8, phase, "access-prepare")) {
        // The shared provisioner owns this signed, read-only caller identity.
        const role = (try owner.authority.query(.{ .realm = 42, .principal = 102, .kind = .{ .authorization = .{ .kind = .identity } } }, key)).body.authorization.body.identity.login_role;
        for ([_]u64{ configuration.authority.database, configuration.authority.initial_schema_authority }) |object_id|
            _ = try admin.change(.{ .grant = .{ .object = c.TableAuthority.reference(object_id), .grantee = role, .privileges = 1 } });
        for ([_]bool{ true, false }) |metadata| try permission(&admin, configuration, saved.value.original, role, metadata, true);
        const large = try load(init, try std.fmt.allocPrint(init.arena.allocator(), "{s}.growth", .{path}));
        defer large.deinit();
        try t.expectEqualDeep(saved.value.original.metadata, large.value.original.metadata);
        try t.expectEqualDeep(saved.value.original.stream, large.value.original.stream);
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = viewer_path, .data = try p.Json.valueAlloc(init.arena.allocator(), role) });
        return;
    }
    const viewer_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, viewer_path, init.arena.allocator(), .limited(1024));
    const viewer = try p.Json.parseFromSlice(u64, init.gpa, viewer_bytes);
    defer viewer.deinit();
    const metadata = std.mem.endsWith(u8, phase, "metadata");
    if (std.mem.startsWith(u8, phase, "access-deny-")) return permission(&admin, configuration, saved.value.original, viewer.value, metadata, false);
    var client = owner;
    client.connection.principal = 102;
    client.key = key;
    var store = Store.init(init.gpa, client);
    defer store.deinit();
    const terminal = std.mem.indexOf(u8, phase, "terminal") != null;
    const base: u64 = 753000 + @as(u64, if (empty) 4 else if (terminal) 2 else 0) * 32 + @as(u64, if (metadata) 0 else 32);
    const head = try snapshotForRead(&store, saved.value.original);
    var reader = try x.Reader.init(init.gpa, client, try originalRead(&store, head, if (empty) .response else .request, @splat(102), base));
    defer reader.deinit();
    if (std.mem.startsWith(u8, phase, "access-close-")) return closeRead(&reader);
    try reader.stage();
    for (0..8) |_| {
        if (try reader.open()) break;
    } else return error.CaptureWorkBudget;
    std.debug.print("Capture viewer: original reader opened\n", .{});
    if (terminal) {
        const first = try reader.next(init.gpa);
        defer init.gpa.free(first.bytes);
        try t.expect(first.complete and first.member != null);
    }
    try t.expectError(error.AccessDenied, reader.next(init.gpa));
    try t.expectError(error.ExchangeReadFailed, reader.next(init.gpa));
    std.debug.print("Capture viewer: buffered read denied\n", .{});
    // Read denial above is authoritative. Cleanup can itself lose the reply
    // while the service replays after denied disclosure; that is unresolved,
    // never permission to declare the original read closed.
    if (reader.close()) |_| return error.UnexpectedCleanupProgress else |err| switch (err) {
        error.AccessDenied => {},
        error.AuthorityTimeout, error.AuthorityUnavailable => std.debug.print("Capture cleanup unresolved after {s}\n", .{@errorName(err)}),
        else => return err,
    }
    const pending = try client.call(.{ .client_progress = .{ .inspect = reader.saved.key } });
    defer pending.deinit();
    try t.expect(pending.value.result.client_progress.state.?.pending);
    std.debug.print("Capture viewer: original cleanup remains pending\n", .{});
    try permission(&admin, configuration, saved.value.original, viewer.value, metadata, true);
    // Establish restored current access independently before resolving saved
    // cleanup. Denial evicts the service's disposable owners; this targeted
    // observation serializes cold metadata recovery instead of overlapping
    // several untargeted record reads. It never changes the reader's saved cut.
    const restored = try snapshotForRead(&store, saved.value.original);
    try t.expectEqualDeep(reader.saved.snapshot.head, restored.head);
    std.debug.print("Capture viewer: restored metadata access verified\n", .{});
    try t.expectError(error.ExchangeReadFailed, reader.next(init.gpa));
    try closeRead(&reader);
    std.debug.print("Capture viewer: original cleanup complete\n", .{});
}

pub fn tampered(init: std.process.Init, client: c.DirectTableClient, path: []const u8, phase: []const u8) !void {
    const variants = [_][]const u8{ "tamper-corrupt", "tamper-missing", "tamper-substitute", "tamper-reorder", "tamper-prefix", "tamper-allocation" };
    var index: usize = 0;
    while (index < variants.len and !std.mem.eql(u8, variants[index], phase)) : (index += 1) {}
    if (index == variants.len) return error.InvalidArgument;
    const saved = try load(init, if (index >= 3) try std.fmt.allocPrint(init.arena.allocator(), "{s}.growth", .{path}) else path);
    defer saved.deinit();
    var store = Store.init(init.gpa, client);
    defer store.deinit();
    var head = try snapshotForRead(&store, saved.value.original);
    if (index == 4) {
        const first = try store.descriptor(saved.value.original, .request, 0, null);
        var bytes: [65536]u8 = undefined;
        fill(&bytes, 0);
        head.head.request = try (try x.records.Coverage.initial(saved.value.original, .request)).append(saved.value.original, .request, first.chunk, &bytes);
        head.head.request_seal.?.coverage = head.head.request;
    }
    var reader = try x.Reader.init(init.gpa, client, try originalRead(&store, head, .request, @splat(103), 755000 + index * 32));
    defer reader.deinit();
    try reader.stage();
    if (index == 4) {
        var rejected = false;
        for (0..8) |_| {
            _ = reader.open() catch |err| {
                try t.expectEqual(error.ExchangeConflict, err);
                rejected = true;
                break;
            };
        }
        try t.expect(rejected);
        for (0..8) |_| {
            if (try reader.close()) break;
        } else return error.CaptureWorkBudget;
        return;
    }
    for (0..8) |_| {
        if (try reader.open()) break;
    } else return error.CaptureWorkBudget;
    if (index == 5) {
        var bytes: [0]u8 = .{};
        var refused: std.heap.FixedBufferAllocator = .init(&bytes);
        try t.expectError(error.OutOfMemory, reader.next(refused.allocator()));
    } else if (reader.next(init.gpa)) |page| {
        if (page.member != null) init.gpa.free(page.bytes);
        return error.AcceptedDamagedCapture;
    } else |err| switch (err) {
        error.ExchangeConflict, error.ExchangeMemberMissing, error.InvalidExchangeCoverage, error.InvalidExchangeChunk, error.InvalidTableResponse, error.InvalidStreamResponse => {},
        else => return err,
    }
    try t.expectError(error.ExchangeReadFailed, reader.next(init.gpa));
    for (0..8) |_| {
        if (try reader.close()) break;
    } else return error.CaptureWorkBudget;
}
