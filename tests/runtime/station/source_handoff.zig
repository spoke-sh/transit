//! Check one retained HTTP poll across exclusive recovery and installed, signed reads.
const std = @import("std");
const node = @import("fixture_local_runtime");
const source = @import("transactional_source_import_internal");
const http = @import("transactional_http_internal");
const c = http.Capture.catalog;
const p = c.protocol;
const d = p.DataLifecycle;
const t = std.testing;

pub fn main(init: std.process.Init) !void {
    const status = node.telemetry.runService(init, "transit-source-handoff-proof", .info, run);
    if (status != 0) std.process.exit(status);
}

fn operation(client: c.DirectTableClient, id: u64) d.Operation {
    return .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = id };
}
fn key(client: c.DirectTableClient, token: u8) c.DirectClientToken.Key {
    return .{ .definition = p.Growth.current_definition, .connection = client.connection, .account = @splat(98), .token = @splat(token) };
}
fn createDefinition(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, object: u64, role: u64, name: []const u8, payload: c.SourceDeclaration.Payload) !d.Definition {
    const intent: c.DirectSource.Intent = .{ .kind = std.meta.activeTag(payload), .namespace = 1, .name = try .init(name), .action = .{ .create = .{ .owner = role, .payload = payload } } };
    const request: c.DirectSource.Request = .{ .intent = intent, .binding = .{ .definition = p.Growth.current_definition, .identity = operation(client, object), .target = .{ .scope = client.connection.scope, .branch = 1, .object = object }, .action = .create, .expected_definition = null, .expected_data = null, .intent = try intent.digest(arena.allocator()) } };
    _ = try c.DirectSourceClient.apply(arena, client, .{ .declaration = .{ .request = request, .command = .reserve } });
    const result = (try c.DirectSourceClient.apply(arena, client, .{ .declaration = .{ .request = request, .command = .execute } })).observation.operation;
    try t.expectEqual(.applied, result.phase);
    return result.resulting.?.declaration.interpretation;
}

fn prepare(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, binding: http.Binding, role: u64) !source.Saved {
    const allocator = arena.allocator();
    const capture = try http.Capture.discover(arena, client, binding.directory, binding.source);
    const original = try capture.observed(arena, client, client);
    try t.expectEqual(.GET, binding.scope.method);
    try t.expectEqualStrings("/feed", binding.scope.target);
    var ddl = try c.fuze.LogDdl.compile(allocator, "CREATE STREAM captured_polls (capture_id UUID NOT NULL, source_sequence UINT64 NOT NULL, observed_at TIMESTAMPTZ NOT NULL, http_status INTEGER NOT NULL, body_ref BINARY NOT NULL, body_bytes UINT64 NOT NULL, body_sha256 BINARY NOT NULL)", .transit, null);
    defer ddl.deinit();
    const object = 920000;
    const intent: c.DirectLog.Intent = .{ .kind = .stream, .namespace = 1, .name = try .init("captured_polls"), .action = .{ .create = .{
        .owner = role,
        .schema = try ddl.statement.action.create.bind(object),
        .configuration = .{ .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 }, .retention = .{ .max_age_ms = null }, .policy = .{ .stream = .{ .compact_key_column = null, .timestamp_column = null } } },
        .limits = .{ .append_rows = 128, .append_bytes = 1024 * 1024, .claim_rows = 16, .read_rows = 128, .read_bytes = 1024 * 1024, .active_leases = 64, .waiters = 64, .timer_steps = 64 },
    } } };
    const req: c.DirectLog.Request = .{ .intent = intent, .binding = .{ .definition = p.Growth.current_definition, .identity = operation(client, object), .target = .{ .scope = client.connection.scope, .branch = 1, .object = object }, .action = .create, .expected_definition = null, .expected_data = null, .intent = try intent.digest(allocator) } };
    _ = try c.DirectLogClient.apply(arena, client, .{ .admit = req });
    const result = (try c.DirectLogClient.apply(arena, client, .{ .operation = .{ .binding = req.binding, .command = .execute, .steps = 16 } })).operation.operation;
    try t.expectEqual(.complete, result.phase);
    const endpoint = try std.fmt.allocPrint(allocator, "http://{s}:{d}", .{ binding.endpoint.host, binding.endpoint.port });
    const upstream = try createDefinition(arena, client, object + 1, role, "poll_peer", .{ .connection = .{ .endpoint = endpoint } });
    const payload: c.SourceDeclaration.Payload = .{ .source = .{
        .connection = upstream,
        .destination = result.resulting.?.stored.declaration.interpretation,
        .executor = capture.writer,
        .http = .{ .method = .GET, .path = "/feed", .poll_interval_ms = 1000, .request_timeout_ms = 30000, .response_max_bytes = 65536 },
        .columns = .{ 1, 2, 3, 4, 5, 6, 7 },
    } };
    const declaration = try createDefinition(arena, client, object + 2, role, "poll_feed", payload);
    const saved: source.Saved = .{
        .definition = p.Growth.current_definition,
        .key = key(client, 1),
        .namespace = 1,
        .operation = operation(client, 920100),
        .source = payload.source.definition(declaration),
        .poll = .{ .definition = p.Growth.current_definition, .source = declaration, .operation = operation(client, 920101), .capture_id = @splat(1), .sequence = 1, .control_epoch = 1, .due_ms = 100, .state = .captured },
        .attempt = operation(client, original.attempt),
        .verifier = declaration,
        .observed_at_ms = 100,
        .origin = .{ .directory = binding.directory, .original = original, .holder = .{ .object = declaration, .purpose = .source, .principal = client.connection.principal, .token = 920108 } },
        .candidate = .{ .key = key(client, 2), .budget = .{ .bytes = 32 * 1024 * 1024 }, .limits = .{ .work_bytes = 128 * 1024 * 1024, .work_pages = 100000 } },
        .publication = .{ .key = key(client, 3), .begin = operation(client, 920102), .append = operation(client, 920103), .settlement = operation(client, 920104), .limits = .{ .resident_bytes = 8 * 1024 * 1024, .workspace_bytes = 16 * 1024 * 1024, .participants = 1, .statements = 1, .savepoints = 1 }, .budget = .{ .bytes = 16 * 1024 * 1024 } },
        .budget = .{ .bytes = 256 * 1024 },
        .work = .{ .bytes = 16 * 1024 * 1024, .parts = 65536 },
    };
    try saved.validate();
    return saved;
}

fn readPublished(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, saved: source.Saved, state: source.Journal.State, read_id: u64, release: bool) !void {
    const read = c.DirectSourceReadClient.apply;
    const reference = (try saved.plan(state.manifest.?)).reference;
    const opened = try read(arena, client, .{ .open = .{ .reference = reference, .operation = operation(client, read_id) } });
    var cursor = opened.opened;
    const publication = cursor.handle.publication;
    try publication.validate();
    try t.expectEqualDeep(state.outcome.?.decision, publication.decision);
    try t.expectEqualDeep(state.outcome.?.append.?, publication.append);
    try t.expectEqual(@as(u64, 1), publication.append.next - publication.append.first);
    var length: u64 = 0;
    while (true) {
        _ = arena.reset(.retain_capacity);
        const request: c.DirectSourceRead.Request = .{ .next = cursor };
        const result = try read(arena, client, request);
        try c.DirectSourceRead.validateResult(arena.allocator(), client.connection, request, result);
        const page = result.page;
        try t.expectEqual(length, page.offset);
        const bytes = try page.bytes.decode(arena.allocator(), p.SourceCapture.chunk_bytes);
        for (bytes, 0..) |byte, i| try t.expectEqual(@as(u8, @truncate((length + i) * 7 + 11)), byte);
        length += bytes.len;
        cursor = page.next;
        if (page.complete) break;
    }
    try t.expectEqual(@as(u64, 8193), length);
    if (!release) return;
    const close: c.DirectSourceRead.Request = .{ .close = .{ .handle = cursor.handle, .operation = operation(client, read_id + 1) } };
    try c.DirectSourceRead.validateResult(arena.allocator(), client.connection, close, try read(arena, client, close));
}

fn verifyPublicationGuards(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, role: u64, origin: *source.Origin, importer: *source.Importer) !void {
    const saved = importer.saved;
    const before = (try importer.inspect()).?.state;
    try t.expectEqual(.sealed, before.phase);
    try origin.authorize(saved);
    origin.expected.endpoint[0] ^= 1;
    try t.expectError(error.SourceOriginalUnverified, origin.authorize(saved));
    origin.expected.endpoint[0] ^= 1;
    var changed = saved;
    changed.source.http.path = "/another-feed";
    try t.expectError(error.SourceOriginalUnverified, origin.authorize(changed));
    changed = saved;
    changed.attempt.operation += 1;
    try t.expectError(error.SourceOriginalUnverified, origin.authorize(changed));

    const capture = try http.Capture.discover(arena, client, saved.origin.directory, saved.origin.original.source.key);
    try t.expectEqualDeep(saved.origin.original, try capture.observed(arena, client, client));
    origin.verified = capture;
    const journal = origin.destination;
    const allocator = arena.allocator();
    var state = try journal.catalog.kvAccess(allocator, capture.state.object, .read, false, null, journal.policy);
    const state_id = state.view.properties.authorization;
    state.view.deinit();
    const stream = try journal.catalog.logAuthorization(allocator, .stream, capture.stream, .read, journal.policy);
    const destination = try journal.catalog.logAuthorization(allocator, .stream, .{ .definition = p.Growth.current_definition, .interpretation = saved.source.destination, .partition = 0 }, .append, journal.policy);
    const required = destination.requirements;
    const objects = [_]u64{ state_id, stream.definition.properties.authorization };
    var admin: @import("fixture_direct_client_admin").Admin = .{ .client = client.authority };
    for (objects) |id| {
        // Construct the combined guard while authorized. Revocation then races
        // both this guard's final acquisition and an ordinary importer step.
        const guard = try origin.guard(allocator, required, saved);
        _ = try guard.acquire(guard.context);
        guard.release(guard.context);
        const object = c.TableAuthority.reference(id);
        _ = try admin.change(.{ .transfer_object = .{ .object = object, .owner = 0 } });
        try t.expectError(error.Forbidden, guard.acquire(guard.context));
        try t.expectError(error.AccessDenied, importer.step());
        _ = try admin.change(.{ .transfer_object = .{ .object = object, .owner = role } });
        try t.expectEqualDeep(before, (try importer.inspect()).?.state);
        try origin.authorize(saved);
        origin.verified = capture;
    }
}

fn run(init: std.process.Init, diagnostics: *node.telemetry.Runtime) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    if (args.len != 6) return error.InvalidArguments;
    const dir = std.Io.Dir.cwd();
    const config = (try p.Json.parseFromSliceOwned(node.Config, allocator, try dir.readFileAlloc(init.io, args[1], allocator, .limited(65536)))).value;
    const worker = (try p.Json.parseFromSliceOwned(http.Config, allocator, try dir.readFileAlloc(init.io, args[2], allocator, .limited(65536)))).value;
    try t.expectEqual(p.Growth.current_definition, worker.definition);
    const role = try std.fmt.parseInt(u64, args[3], 10);
    const mode = args[5];
    const network = std.mem.eql(u8, mode, "public") or std.mem.eql(u8, mode, "observed");
    const rt = if (network) null else try node.Runtime.open(init, config, .{ .bootstrap = false, .initialize = false, .maintain = false }, diagnostics);
    defer if (rt) |runtime| runtime.close();
    var authority = c.client.Client.init(init.gpa, init.io, worker.url);
    defer authority.deinit();
    if (rt) |runtime| authority.local = runtime.endpoint();
    var service = c.client.Client.init(init.gpa, init.io, worker.url);
    defer service.deinit();
    if (rt) |runtime| service.local = runtime.endpoint();
    var signing_key = try c.client.readKey(init.gpa, init.io, worker.seed_file);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&signing_key));
    const client: c.DirectTableClient = .{ .allocator = init.gpa, .authority = &authority, .service = &service, .connection = worker.binding.connection, .key = signing_key };
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    if (std.mem.eql(u8, mode, "prepare")) {
        const saved = try prepare(&arena, client, worker.binding, role);
        try dir.writeFile(init.io, .{ .sub_path = args[4], .data = try saved.encode(allocator) });
        const registration: source.Registration = .{ .definition = p.Growth.current_definition, .input = saved, .writer = client.connection, .writer_seed_file = worker.seed_file, .reader_seed_file = worker.seed_file, .endpoint = try http.endpointDigest(init.gpa, init.io, worker.binding.endpoint, worker.binding.endpoint_revision) };
        try registration.validate(config.genesis.realm);
        try dir.writeFile(init.io, .{ .sub_path = try std.mem.concat(allocator, u8, &.{ args[4], ".registration" }), .data = try p.Json.valueAlloc(allocator, registration) });
        const digest = try registration.digest();
        try dir.writeFile(init.io, .{ .sub_path = try std.mem.concat(allocator, u8, &.{ args[4], ".digest" }), .data = try c.TableValues.hex(allocator, &digest) });
        return;
    }
    const raw = try dir.readFileAlloc(init.io, args[4], allocator, .limited(source.Saved.max_bytes + 1));
    const saved = (try source.Saved.load(allocator, raw)).value;
    const state_path = try std.mem.concat(allocator, u8, &.{ args[4], ".state" });
    if (network) {
        if (std.mem.eql(u8, mode, "observed")) {
            const capture = try http.Capture.discover(&arena, client, saved.origin.directory, saved.origin.original.source.key);
            try t.expectEqualDeep(saved.origin.original, try capture.observed(&arena, client, client));
            return;
        }
        const state = (try p.Json.parseFromSliceOwned(source.Journal.State, allocator, try dir.readFileAlloc(init.io, state_path, allocator, .limited(65536)))).value;
        return readPublished(&arena, client, saved, state, 920110, true);
    }
    const interest = try p.Json.hashBounded("transit.test.protected-source-handoff.v1", .{ saved, mode }, source.Saved.max_bytes + 256);
    var claim = (try client.signed(.initialize, @splat(53))).proof.claim;
    claim.context = interest;
    const table = &rt.?.table.?;
    var policy = try node.Policy.init(&rt.?.engine, table.configuration, try p.Authorization.Proof.sign(claim, signing_key), interest, null);
    // This exclusive importer owns a catalog for its whole invocation. The
    // signed local dispatcher can discard any of its own residents on denial.
    var control: node.DataStore = .{ .backend = &rt.?.owner, .control = true };
    var data: node.DataStore = .{ .backend = &rt.?.owner };
    const catalog = try init.gpa.create(c.DirectCatalog);
    defer init.gpa.destroy(catalog);
    catalog.* = try c.DirectCatalog.init(init.gpa, table.configuration, control.log(), control.objects(), data.log(), data.objects(), table.options);
    defer catalog.deinit();
    try catalog.recover();
    const journal: source.Journal = .{ .catalog = catalog, .policy = policy.policy() };
    var origin: source.Origin = .{ .writer = client, .reader = client, .destination = journal, .expected = .{ .endpoint = try http.endpointDigest(init.gpa, init.io, worker.binding.endpoint, worker.binding.endpoint_revision), .poll = saved.poll, .attempt = saved.attempt, .verifier = saved.verifier, .reference = saved.origin }, .scratch = &arena };
    var limit: c.DirectSourceCapture.Admission = .{ .limit = c.DirectSourceCapture.aggregate_resident_bytes };
    var importer: source.Importer = undefined;
    try importer.init(init.gpa, saved, &origin, journal, &limit);
    defer importer.deinit();
    if (std.mem.eql(u8, mode, "rights")) return verifyPublicationGuards(&arena, client, role, &origin, &importer);
    const keep_pin = std.mem.eql(u8, mode, "retain_read");
    if (keep_pin or std.mem.eql(u8, mode, "readback")) {
        const prior = (try importer.inspect()) orelse return error.MissingSourceOutcome;
        try t.expectEqual(.released, prior.state.phase);
        try readPublished(&arena, client, saved, prior.state, if (keep_pin) 920110 else 920112, !keep_pin);
        return dir.writeFile(init.io, .{ .sub_path = state_path, .data = try p.Json.valueAlloc(allocator, prior.state) });
    }
    if (std.mem.eql(u8, mode, "release_ack_lost")) {
        const prior = (try importer.inspect()) orelse return error.MissingSourceOutcome;
        try t.expectEqual(.settled, prior.state.phase);
        try origin.release(saved);
        try marker(init, args[4]);
        return;
    }
    for (0..128) |_| {
        if (std.mem.eql(u8, mode, "decision_ack_lost")) {
            if (try importer.inspect()) |prior| catalog.lose_transaction_reply = prior.state.phase == .publishing;
        }
        const state = importer.step() catch |err| {
            if (std.mem.eql(u8, mode, "decision_ack_lost") and catalog.lose_transaction_reply and err == error.LostAcknowledgement) {
                try marker(init, args[4]);
                return;
            }
            return err;
        };
        table.recovery = try catalog.recoveryState();
        if (std.mem.eql(u8, mode, @tagName(state.phase))) {
            if (state.phase == .released or state.phase == .settled) {
                const result = state.outcome orelse return error.MissingSourceOutcome;
                try t.expectEqual(.committed, result.decision.outcome);
                try t.expectEqualDeep(saved.publication.settlement, result.decision.attempt.operation);
                try t.expectEqualDeep(saved.publication.append, result.append.?.append.operation);
                try t.expectEqual(@as(u64, 8193), state.evidence.?.body.bytes);
                var digest: std.crypto.hash.sha2.Sha256 = .init(.{});
                for (0..8193) |i| digest.update(&.{@as(u8, @intCast((i * 7 + 11) % 256))});
                try t.expectEqualDeep(digest.finalResult(), state.evidence.?.body.sha256);
            }
            return;
        }
        if (state.phase == .released) return error.MissingProcessBoundary;
    }
    return error.SourceHandoffWorkLimit;
}

fn marker(init: std.process.Init, path: []const u8) !void {
    const ready = try std.fmt.allocPrint(init.arena.allocator(), "{s}.ready", .{path});
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = ready, .data = "ready" });
    while (true) try init.io.sleep(.fromSeconds(60), .awake);
}
