//! Installed private behavior proof: signed callers, ordinary data owners and
//! native PID authority. No backend or node imports are available to this host.
const std = @import("std");
const s = @import("station_behavior");
const Capture = @import("transit_exchange_capture");
const TxFlight = @import("transit_flight_exchange");
const RpcWorker = @import("transit_grpc_exchange");
const HttpWorker = @import("transit_http_exchange");
const c = s.catalog;
const p = c.protocol;
const d = p.DataLifecycle;
const t = std.testing;
const KV = c.DirectKVClient;
const Queue = c.DirectQueueClient;
const Stream = c.DirectStreamClient;
const Actor = s.Actor;
const Runner = s.Runner;
pub const Case = enum { small, large, head, begin, claim, input, acquire, dispatch, draft, staged, executed, decision, cleared, poison, exception, capacity, stop, stale, measured, capture, http_success, http_unknown, http_pre_dispatch, http_authorized, http_sealed, http_observed, rpc, flight, source_http, http_outbox, http_other_outbox, http_followups, preparation, http_partial, http_failure, malformed };
const LogicalChange = @import("transit_document").LogicalChange;
const document_id: [16]u8 = @splat(13);
const deleted_id: [16]u8 = @splat(14);
fn hasDocument(case: Case) bool {
    return case == .executed or case == .decision or case == .exception;
}
fn hasCapture(case: Case) bool {
    return switch (case) {
        .capture, .http_success, .http_unknown, .http_pre_dispatch, .http_authorized, .http_sealed, .http_observed, .rpc, .flight, .source_http, .http_outbox, .http_other_outbox, .http_followups, .preparation, .http_partial, .http_failure => true,
        else => false,
    };
}
const Saved = struct { definition: p.Growth.Definition, actor: Actor.Declaration, activation: p.Transaction.Execution, case: Case, enqueue: p.StreamQueue.Append };
fn replacement(case: Case) u64 {
    return 1000 + @as(u64, @backingInt(case));
}
fn replacementKey(case: Case) !p.Ed25519.KeyPair {
    return p.Ed25519.KeyPair.generateDeterministic(@splat(@as(u8, 80) + @backingInt(case)));
}
fn op(client: c.DirectTableClient, id: u64) d.Operation {
    return .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = id };
}
fn value(large: bool) []const u8 {
    return if (large) &large_value else &small_value;
}
fn sequenceValue(index: usize) [128]u8 {
    var result: [128]u8 = undefined;
    for (&result, 0..) |*byte, i| byte.* = @intCast((index * 17 + i * 31 + 7) % 256);
    return result;
}
const small_value = sequenceValue(0);
const large_value: [1024]u8 = @splat(0xff);
fn createKV(init: std.process.Init, client: c.DirectTableClient, output: *std.heap.ArenaAllocator, role: u64, object: u64, name: []const u8) !d.Definition {
    const declaration = try KV.prepareDeclaration(init.gpa, .{ .binding = .{ .definition = p.Growth.current_definition, .identity = op(client, object + 100), .target = .{ .scope = client.connection.scope, .branch = 1, .object = object }, .action = .create, .expected_definition = null, .expected_data = null, .intent = undefined }, .namespace = 1, .name = try .init(name), .action = .{ .create = .{ .owner = role, .spec = Actor.spec } } });
    _ = try KV.apply(output, client, .{ .declaration = .{ .declaration = declaration, .command = .admit, .steps = 1 } });
    try t.expect((try KV.apply(output, client, .{ .declaration = .{ .declaration = declaration, .command = .execute, .steps = 64 } })).declaration.operation == .committed);
    return (try KV.apply(output, client, .{ .observe = declaration.binding.target })).definition.interpretation.interpretation;
}
fn createLog(init: std.process.Init, client: c.DirectTableClient, output: *std.heap.ArenaAllocator, role: u64, object: u64, name: []const u8, kind: c.DirectLog.Kind) !p.StreamQueue.Partition {
    const intent: c.DirectLog.Intent = .{ .kind = kind, .namespace = 1, .name = try .init(name), .action = .{ .create = .{
        .owner = role,
        .schema = Runner.logSchema(object),
        .configuration = .{ .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 }, .retention = .{ .max_age_ms = null }, .policy = if (kind == .stream) .{ .stream = .{ .compact_key_column = null, .timestamp_column = null } } else .{ .queue = .{ .ordering = .key_fifo, .key_column = 1, .lease_ms = 300000, .maximum_lease_ms = 300000, .maximum_attempts = 5, .backoff = .{ .initial_ms = 10, .maximum_ms = 1000, .multiplier = 2 }, .dead_letter = null } } },
        .limits = .{ .append_rows = 128, .append_bytes = 1024 * 1024, .claim_rows = 16, .read_rows = 128, .read_bytes = 1024 * 1024, .active_leases = 64, .waiters = 64, .timer_steps = 64 },
    } } };
    const request: c.DirectLog.Request = .{ .intent = intent, .binding = .{ .definition = p.Growth.current_definition, .identity = op(client, object + 100), .target = .{ .scope = client.connection.scope, .branch = 1, .object = object }, .action = .create, .expected_definition = null, .expected_data = null, .intent = try intent.digest(init.gpa) } };
    _ = try c.DirectLogClient.apply(output, client, .{ .admit = request });
    const completed = (try c.DirectLogClient.apply(output, client, .{ .operation = .{ .binding = request.binding, .command = .execute, .steps = 16 } })).operation.operation;
    try t.expectEqual(.complete, completed.phase);
    return .{ .definition = p.Growth.current_definition, .interpretation = completed.resulting.?.stored.declaration.interpretation, .partition = 0 };
}
fn createDocument(init: std.process.Init, client: c.DirectTableClient, output: *std.heap.ArenaAllocator, role: u64, object: u64, name: []const u8) !p.DocumentOperation.Partition {
    const columns = [_]c.fuze.TableSchema.Column{.{ .id = 1, .name = "key", .type = .int64, .nullable = false }};
    const intent: c.DirectDocumentTree.Intent = .{ .namespace = 1, .name = try .init(name), .action = .{ .create = .{
        .owner = role,
        .schema = .{ .object = object, .revision = 1, .next_column = 2, .columns = &columns, .primary_key = &.{} },
        .configuration = .{ .partitioning = .{ .count = 1, .key_column = 1, .hash = .sha256_64 }, .profile = .causal_crdt, .shredding = .{ .frequent_path_threshold = 8, .max_shredded_columns = 4, .default_collation = .utf8_binary }, .retention = .{ .max_age_ms = null, .merge_window_revisions = null } },
        .limits = .{ .change_bytes = 65536, .operations_per_change = 32, .path_depth = 16, .read_steps = 4096, .read_bytes = 262144, .unresolved_conflicts = 16 },
    } } };
    const request: c.DirectDocumentTree.Request = .{ .intent = intent, .binding = .{ .definition = p.Growth.current_definition, .identity = op(client, object + 100), .target = .{ .scope = client.connection.scope, .branch = 1, .object = object }, .action = .create, .expected_definition = null, .expected_data = null, .intent = try intent.digest(init.gpa) } };
    _ = try c.DirectDocumentTreeClient.apply(output, client, .{ .admit = request });
    const completed = (try c.DirectDocumentTreeClient.apply(output, client, .{ .operation = .{ .binding = request.binding, .command = .execute, .steps = 16 } })).operation.operation;
    try t.expectEqual(.complete, completed.phase);
    return .{ .definition = p.Growth.current_definition, .interpretation = completed.resulting.?.stored.declaration.interpretation, .partition = 0 };
}
fn save(init: std.process.Init, path: []const u8, data: anytype) !void {
    const bytes = try p.Json.valueAlloc(init.gpa, data);
    defer init.gpa.free(bytes);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = bytes });
}
fn setup(init: std.process.Init, client: c.DirectTableClient, admin: anytype, role: u64, path: []const u8, case: Case, handoff_profile: ?[]const u8) !void {
    (try client.call(.initialize)).deinit();
    const base: u64 = 700000 + @as(u64, @backingInt(case)) * 1000;
    var output: std.heap.ArenaAllocator = .init(init.gpa);
    defer output.deinit();
    const allocator = output.allocator();
    const pid = try admin.submit(.{ .spawn = .{} });
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .process, .id = pid }, .grantee = role, .privileges = p.permission(.execute) | p.permission(.inspect) | (if (case == .large or hasCapture(case)) p.permission(.effect) else @as(u64, 0)) } });
    _ = try admin.submit(.{ .own = .{ .pid = pid, .expected_generation = 0, .worker = client.connection.principal } });
    const activation: p.Transaction.Execution = .{ .realm = client.connection.scope.realm, .pid = pid, .principal = client.connection.principal, .generation = 1, .code = 1, .workload = null, .input = null };
    const table_name = try std.fmt.allocPrint(allocator, "actor_rows_{s}", .{@tagName(case)});
    const sql = try std.fmt.allocPrint(allocator, "CREATE TABLE {s} (id BIGINT PRIMARY KEY)", .{table_name});
    var ddl = try c.DirectTablePreparedDdl.prepare(init.gpa, client, 1, sql, .transit, null);
    defer ddl.deinit();
    var table = try ddl.bind(init.gpa, client, base + 100, base);
    defer table.deinit();
    (try table.table.admit(client)).deinit();
    const created = try table.table.operation(client, .execute, 64);
    defer created.deinit();
    try t.expect(created.value.result.ddl == .committed);
    const control = try createKV(init, client, &output, role, base + 1, try std.fmt.allocPrint(allocator, "actor_control_{s}", .{@tagName(case)}));
    const state = try createKV(init, client, &output, role, base + 2, try std.fmt.allocPrint(allocator, "actor_state_{s}", .{@tagName(case)}));
    const inbox = try createLog(init, client, &output, role, base + 3, try std.fmt.allocPrint(allocator, "actor_inbox_{s}", .{@tagName(case)}), .queue);
    const journal = try createLog(init, client, &output, role, base + 4, try std.fmt.allocPrint(allocator, "actor_journal_{s}", .{@tagName(case)}), .stream);
    const outbox = try createLog(init, client, &output, role, base + 5, try std.fmt.allocPrint(allocator, "actor_outbox_{s}", .{@tagName(case)}), .queue);
    const document = if (hasDocument(case)) try createDocument(init, client, &output, role, base + 6, try std.fmt.allocPrint(allocator, "actor_doc_{s}", .{@tagName(case)})) else null;
    const predicate = try Runner.mailboxPredicate(allocator, inbox, pid);
    var actor: Actor.Declaration = .{ .definition = p.Growth.current_definition, .connection = client.connection, .namespace = 1, .pid = pid, .code = 1, .workload = null, .behavior = @splat(61), .control = control, .state = state, .document = document, .table = created.value.result.ddl.committed.resulting.interpretation, .table_name = try .init(table_name), .inbox = inbox, .journal = journal, .outbox = outbox, .predicate = predicate, .protocol = if (case == .malformed) .envelope else .raw_cast, .lease_ms = 300000, .limits = .{}, .transaction = c.DirectTransaction.default_limits };
    if (handoff_profile) |profile| {
        if (case != .http_success and case != .rpc) return error.InvalidCase;
        try setupExchangeRequester(init, client, admin, role, &output, &actor, profile, path, case);
    }
    var runner = try Runner.init(init.gpa, client, actor, activation);
    defer runner.deinit();
    try runner.bootstrap();
    const identity = op(client, base + 200);
    const cells = [_]c.fuze.Types.Values.Cell{ .{ .value = .{ .atom = .{ .signed = @intCast(pid) } } }, .{ .value = .{ .atom = .{ .bytes = value(case == .large) } } } };
    var buffer: [8192]u8 = undefined;
    const payload = try c.storage.LogBatch.encode(Runner.logSchema(inbox.interpretation.object.object), identity, .queue, &.{.{ .cells = &cells }}, &buffer);
    const enqueue: p.StreamQueue.Append = .{ .target = inbox, .operation = identity, .kind = .queue, .producer = null, .rows = 1, .payload = c.storage.LogBatch.content(payload) };
    if (handoff_profile == null) _ = try Queue.apply(&output, client, .{ .mutate = .{ .work = .{ .enqueue = enqueue }, .payload = payload } });
    if (hasCapture(case)) {
        const stream_name = try std.fmt.allocPrint(allocator, "actor_members_{s}", .{@tagName(case)});
        const stream = try createLog(init, client, &output, role, base + 6, stream_name, .stream);
        var capture: Capture = .{ .definition = p.Growth.current_definition, .namespace = actor.namespace, .state = state, .stream = stream, .stream_name = try .init(stream_name), .id = base, .writer = client.connection.principal, .pid = pid, .input = .{ .target = inbox, .operation = identity, .ordinal = 0 }, .protocol = 1, .caller_protocol = actor.protocol, .endpoint = @splat(31), .policy = @splat(32), .deadline_ms = 4000000000000, .limits = .{ .segment_bytes = 4096, .capture_bytes = 65536, .segments = 64 } };
        if (case == .rpc or case == .flight) {
            const route = try rpcRoute(init, path);
            var trust = try route.trust(init.gpa, init.io);
            defer trust.deinit(init.gpa);
            capture.protocol = RpcWorker.rpc.protocol_format;
            capture.endpoint = try route.endpointDigest(&trust);
            capture.policy = try route.policyDigest();
            capture.limits = .{ .segment_bytes = 8192, .capture_bytes = 262144, .segments = 256 };
        } else if (case != .capture) {
            const endpoint = try peerEndpoint(init, path, case);
            if (case == .http_outbox or case == .http_other_outbox) {
                const registration: HttpWorker.OutboxBinding = .{ .actor = actor, .route = .{ .endpoint = endpoint, .revision = 1, .scope = httpScope(case) } };
                try save(init, try std.fmt.allocPrint(allocator, "{s}.service", .{path}), registration);
            }
            capture.endpoint = try HttpWorker.endpointDigest(init.gpa, init.io, endpoint, 1);
            if (case == .http_followups) {
                const routes = [_]HttpWorker.Route{ followupRoute(endpoint, 2), followupRoute(endpoint, 3), followupRoute(endpoint, 4) };
                const registration: HttpWorker.OutboxBinding = .{ .actor = actor, .route = followupRoute(endpoint, 0), .additional_routes = &routes };
                try registration.validate();
                try save(init, try std.fmt.allocPrint(allocator, "{s}.service", .{path}), registration);
                capture.policy = try registration.route.policy();
            } else capture.policy = try HttpWorker.policyDigest(httpScope(case), httpCredentials(case), .{});
        }
        try save(init, try std.fmt.allocPrint(allocator, "{s}.config", .{path}), capture);
    }
    if (switch (case) {
        .small, .large, .dispatch, .decision, .exception, .stop, .poison, .rpc, .http_success, .preparation, .malformed => true,
        else => false,
    }) {
        const binding = .{
            .actor = try c.DirectHostValues.foreign(Actor.Input, allocator, actor.input()),
            .activation = try c.DirectHostValues.foreign(p.Transaction.Execution, allocator, activation),
        };
        try save(init, try std.fmt.allocPrint(allocator, "{s}.binding", .{path}), binding);
    }
    try save(init, path, Saved{ .definition = p.Growth.current_definition, .actor = actor, .activation = activation, .case = case, .enqueue = enqueue });
}
const Body = struct {
    case: Case,
    table: []const u8,
    calls: usize = 0,
    index: usize = 0,
    fn run(raw: *anyopaque, turn: *s.Turn) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        self.calls += 1;
        const current = sequenceValue(self.index);
        const expected: []const u8 = if (self.case == .large) &large_value else &current;
        try t.expectEqualSlices(u8, expected, turn.input);
        const previous = try turn.get("value");
        if (self.index == 0) try t.expect(previous == null) else try t.expectEqualSlices(u8, &sequenceValue(self.index - 1), previous.?);
        try turn.put("value", expected);
        if (self.case == .large) for ([_][]const u8{ "two", "three", "four", "five", "six" }) |name| try turn.put(name, expected);
        const sql = try std.fmt.allocPrint(turn.allocator, "INSERT INTO {s} (id) VALUES ($1)", .{self.table});
        try t.expect(try turn.readTable(&.{.{ .value = .{ .atom = .{ .signed = @intCast(42 + self.index) } } }}) == null);
        try turn.table(sql, &.{.{ .signed = @intCast(42 + self.index) }});
        const row = (try turn.readTable(&.{.{ .value = .{ .atom = .{ .signed = @intCast(42 + self.index) } } }})).?;
        try t.expectEqual(@as(i128, @intCast(42 + self.index)), row[0].value.atom.signed);
        if (hasDocument(self.case)) {
            for ([_][16]u8{ document_id, deleted_id }) |id| {
                try t.expect(try turn.documentHead(id) == null);
                const replica: [16]u8 = @splat(42);
                var buffer: [256]u8 = undefined;
                const payload = try LogicalChange.encode(.{ .definition = p.Growth.definition_bytes, .document = id, .epoch = 1, .replica = replica, .sequence = 1, .preceding_sequence = 0, .operations = 1 }, &.{.{ .field = "status", .value = .{ .kind = .string, .bytes = "handled" } }}, &buffer);
                try turn.writeDocument(.{ .mutate = .{ .document = id, .lineage = .{ .profile = .causal_crdt, .merge_epoch = 1, .base_revision = 0, .parent_revision = null, .replica = .{ .id = replica, .epoch = 1, .sequence = 1, .preceding_sequence = 0 }, .raw_span = null }, .operations = 1, .payload = payload } });
                const head = (try turn.documentHead(id)).?;
                try t.expect(head == .live);
                try t.expectEqual(@as(u64, 1), head.live.cut.accepted_revision);
                if (std.meta.eql(id, deleted_id)) {
                    try turn.writeDocument(.{ .delete = head.live.cut });
                    const tombstone = (try turn.documentHead(id)).?;
                    try t.expect(tombstone == .deleted);
                    try t.expectEqual(@as(u64, 2), tombstone.deleted.deleted_revision);
                }
            }
        }
        try turn.journal("handled");
        try turn.emit(expected);
        if (self.case == .exception or self.case == .stop) return error.DeliberateHandlerFailure;
        if (self.case == .capacity) {
            var huge: [65537]u8 = @splat(1);
            _ = turn.put("huge", &huge) catch {};
        }
        if (self.case == .poison) {
            const bad: [c.storage.KVPartition.max_key_bytes + 1]u8 = @splat(1);
            _ = turn.get(&bad) catch null;
        }
    }
};
const Interrupt = struct {
    init: std.process.Init,
    path: []const u8,
    at: Runner.Point,
    fn hit(raw: *anyopaque, point: Runner.Point) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        if (point != self.at) return;
        try save(self.init, self.path, .{ .point = point });
        while (true) try self.init.io.sleep(.fromSeconds(1), .awake);
    }
};
fn load(init: std.process.Init, path: []const u8) !Saved {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, path, init.arena.allocator(), .limited(1024 * 1024));
    const saved = (try p.Json.parseFromSlice(Saved, init.arena.allocator(), bytes)).value;
    if (saved.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    try saved.actor.validate();
    return saved;
}
fn committed(case: Case) bool {
    return case == .measured or case == .small or case == .large or case == .decision or case == .cleared;
}
fn verify(init: std.process.Init, client: c.DirectTableClient, saved: Saved, index: usize, admission_only: bool) !void {
    const count: usize = if (saved.case == .measured) 23 else 1;
    const turn = index + 1;
    var enqueue = saved.enqueue.operation;
    enqueue.operation += index;
    var output: std.heap.ArenaAllocator = .init(init.gpa);
    defer output.deinit();
    const expected = committed(saved.case);
    if (saved.case == .small and !admission_only) {
        const view = try s.Inspection.inspect(&output, client, .{
            .definition = p.Growth.current_definition,
            .control = .{ .named = .{ .namespace = 1, .name = "actor_control_small" } },
            .pid = try std.fmt.allocPrint(output.allocator(), "{d}", .{saved.actor.pid}),
        });
        const inspected = try c.DirectHostValues.native(s.Inspection.State, output.allocator(), view);
        try t.expectEqual(saved.actor.pid, inspected.pid);
        try t.expectEqual(try saved.actor.digest(init.gpa), inspected.actor);
        try t.expectEqualDeep(saved.actor.journal, inspected.journal.target);
        try t.expectEqual(@as(u64, 1), inspected.progress.completed);
        try t.expect(!inspected.progress.blocked);
    }
    if (saved.actor.document) |partition| {
        const tombstone = (try c.DirectDocumentClient.apply(&output, client, .{ .head = .{ .partition = partition, .document = deleted_id } })).head;
        try t.expectEqual(expected, tombstone != null);
        if (tombstone) |entry| {
            try t.expect(entry == .deleted);
            try t.expectEqual(@as(u64, 2), entry.deleted.deleted_revision);
            try t.expectEqual(deleted_id, entry.deleted.previous.target.document);
        }
        const head = (try c.DirectDocumentClient.apply(&output, client, .{ .head = .{ .partition = partition, .document = document_id } })).head;
        try t.expectEqual(expected, head != null);
        if (head) |accepted| {
            try t.expect(accepted == .live);
            try t.expectEqual(@as(u64, 1), accepted.live.cut.accepted_revision);
            try t.expectEqual(document_id, accepted.live.cut.target.document);
        }
    }
    const keys = [_][]const u8{ "value", "two", "three", "four", "five", "six" };
    for (keys[0..@as(usize, if (saved.case == .large) 6 else 1)]) |key| {
        const read = (try KV.apply(&output, client, .{ .get = .{ .object = saved.actor.state.object, .key = key } })).value;
        try t.expectEqual(expected, read.value != null);
        try t.expect(read.workspace == null);
        if (read.value) |cell| try t.expectEqualSlices(u8, if (saved.case == .large) &large_value else &sequenceValue(count - 1), cell.value.atom.bytes);
    }
    const table = try client.call(.{ .lookup = .{ .namespace = 1, .name = saved.actor.table_name.slice() } });
    defer table.deinit();
    try t.expectEqual(@as(u64, if (expected) count else 0), table.value.result.lookup.?.row_count);
    const digest = try saved.actor.digest(init.gpa);
    const metadata = table.value.result.lookup.?;
    const pinned = try client.call(.{ .pin = .{ .object = saved.actor.table.object, .owner = Actor.operation(client.connection, digest, metadata.position.next_lsn, "oracle", 0), .expected = metadata.position, .interpretation = saved.actor.table } });
    defer pinned.deinit();
    var rows = try c.DirectTableReader.open(init.gpa, client, .{ .object = saved.actor.table.object, .handle = pinned.value.result.pin });
    defer rows.deinit();
    var seen: usize = 0;
    // A physical Table scan does not promise primary-key order. Check the
    // complete independent value set, including duplicates and foreign rows.
    var values: [23]bool = @splat(false);
    while (try rows.next(client, .{})) |page| {
        var batch = page;
        defer batch.deinit();
        for (batch.rows[0..batch.count]) |row| {
            const id = row.?.row().cells[0].value.atom.signed;
            try t.expect(id >= 42 and id < 42 + @as(i128, @intCast(count)));
            const ordinal: usize = @intCast(id - 42);
            try t.expect(!values[ordinal]);
            values[ordinal] = true;
            seen += 1;
        }
    }
    try t.expectEqual(@as(usize, if (expected) count else 0), seen);
    try rows.release(client);
    const read: p.StreamRead.Request = .{ .target = saved.actor.journal, .operation = Actor.operation(client.connection, digest, turn, "journal-oracle", 0), .group = null, .from = index, .until = if (expected) turn else 0, .timestamp = null };
    const journal = (try Stream.apply(&output, client, .{ .mutate = .{ .work = .{ .consume = read } } })).operation.?.consume;
    const cursor = (try Stream.apply(&output, client, .{ .cursor = .{ .target = saved.actor.journal, .read = journal.handle() } })).cursor;
    const entries = (try Stream.apply(&output, client, .{ .page = .{ .cursor = cursor, .limits = .{ .rows = 8, .encoded_bytes = 8192 } } })).page;
    try t.expect(entries.cursor.coverage.complete);
    try t.expectEqual(@as(usize, @intFromBool(expected)), entries.rows.len);
    if (expected) {
        const Journal = struct { definition: [32]u8, transaction: d.Operation, input: p.StreamQueue.RecordIdentity, body: c.DirectTableProtocol.Binary };
        const recorded = (try p.Json.parseFromSlice(Journal, output.allocator(), entries.rows[0].value.cells[1].value.atom.bytes)).value;
        try t.expectEqual(digest, recorded.definition);
        try t.expectEqualDeep(Actor.operation(saved.actor.connection, digest, turn, "begin", 0), recorded.transaction);
        try t.expectEqualDeep(enqueue, recorded.input.operation);
        try t.expectEqualDeep(saved.actor.inbox, recorded.input.target);
        try t.expectEqual(@as(u32, 0), recorded.input.ordinal);
        try t.expectEqualSlices(u8, "handled", try recorded.body.decode(output.allocator(), 8192));
        try t.expectEqualDeep(Actor.operation(saved.actor.connection, digest, turn, "statement", if (saved.case == .large) 7 else if (hasDocument(saved.case)) 5 else 2), entries.rows[0].operation);
        var outbox_client = client;
        if (saved.case == .large) {
            outbox_client.connection.principal = replacement(saved.case);
            outbox_client.key = try replacementKey(saved.case);
        }
        const outbound: p.StreamQueue.Claim = .{ .target = saved.actor.outbox, .operation = Actor.operation(outbox_client.connection, digest, turn, "outbox-oracle", 0), .maximum = 1, .lease_ms = saved.actor.lease_ms, .predicate = null };
        const accepted = (try Queue.apply(&output, outbox_client, .{ .mutate = .{ .work = .{ .claim = outbound } } })).operation.?.claim;
        const output_rows = (try Queue.apply(&output, outbox_client, .{ .page = .{ .cursor = .{ .receipt = accepted, .next = 0 }, .limits = .{ .rows = 1, .encoded_bytes = 8192 } } })).page;
        try t.expect(output_rows.cursor.complete());
        try t.expectEqual(@as(usize, 1), output_rows.rows.len);
        try t.expectEqualSlices(u8, if (saved.case == .large) &large_value else &sequenceValue(index), output_rows.rows[0].value.cells[1].value.atom.bytes);
        try t.expectEqualDeep(Actor.operation(saved.actor.connection, digest, turn, "statement", if (saved.case == .large) 8 else if (hasDocument(saved.case)) 6 else 3), output_rows.rows[0].operation);
        const ack: p.StreamQueue.Settlement = .{ .operation = Actor.operation(outbox_client.connection, digest, turn, "outbox-oracle-ack", 0), .lease = output_rows.rows[0].lease.original, .action = .ack };
        if (saved.case == .large) {
            var declaring = saved.actor;
            declaring.connection = outbox_client.connection;
            const original = try s.Effect.prepare(declaring, output_rows, 0, 2, 1, outbox_client.key);
            const directory: s.EffectDirectory = .{ .control = saved.actor.control, .outbox = saved.actor.outbox };
            if (admission_only) {
                var forged = ack;
                forged.lease.epoch += 1;
                try t.expectError(error.InvalidEffectSource, directory.register(&output, outbox_client, .{ .saved = original, .ack = forged }));
                const key = try directory.register(&output, outbox_client, .{ .saved = original, .ack = ack });
                try t.expect((try directory.lookup(&output, outbox_client, key)).?.effect == null);
                // Lose the native reply. The harness now kills the disk owner.
                _ = try original.admit(&output, outbox_client);
                return;
            }
            const page = try directory.pageAt(&output, outbox_client, 0);
            const key = page.keys[0] orelse return error.MissingEffectOriginal;
            try t.expect(page.keys[1] == null and try page.next() == null);
            const loaded = (try directory.lookup(&output, outbox_client, key)).?;
            try t.expectEqualDeep(original, loaded.original.saved);
            try t.expectEqualDeep(ack, loaded.original.ack);
            const admitted = try directory.resolve(&output, outbox_client, key);
            try t.expectEqual(.pending, admitted.phase);
            try t.expectEqual(admitted.id, (try directory.lookup(&output, outbox_client, key)).?.effect.?);
            _ = try directory.acknowledge(&output, outbox_client, key);
            try t.expectEqualDeep(admitted, try directory.resolve(&output, outbox_client, key));
            try t.expectEqualDeep(original.admission.signed.request.command.admit_effect.source.execution.transaction, recorded.transaction);
            try t.expectEqual(0, (try client.authority.query(.{ .realm = 42, .principal = outbox_client.connection.principal, .kind = .{ .process = saved.actor.pid } }, outbox_client.key)).body.process.process.admitted);
        } else {
            _ = try Queue.apply(&output, outbox_client, .{ .mutate = .{ .work = .{ .settle = ack } } });
        }
    }

    try t.expectEqual(@as(u64, if (expected) count else 0), (try Stream.apply(&output, client, .{ .observe = saved.actor.journal })).cut.next);
    try t.expectEqual(@as(u64, if (expected) count else 0), (try Queue.apply(&output, client, .{ .observe = saved.actor.outbox })).cut.next);
    const claim: p.StreamQueue.Claim = .{ .target = saved.actor.inbox, .operation = Actor.operation(saved.actor.connection, digest, turn, "claim", 0), .maximum = 1, .lease_ms = saved.actor.lease_ms, .predicate = saved.actor.predicate };
    var recovery_client = client;
    recovery_client.connection.principal = replacement(saved.case);
    recovery_client.key = try replacementKey(saved.case);
    var execution = saved.activation;
    execution.input = claim;
    const recovered = try (c.DirectTransactionClient{ .catalog = recovery_client }).recover(.{ .key = Actor.token(saved.actor.connection, digest, turn), .execution = execution, .work = .inspect, .close_input = false });
    if (recovered) |original| {
        try t.expect(original.status.cleanup_complete);
        try t.expectEqual(if (expected) @FieldType(p.Transaction.Decision, "outcome").committed else @FieldType(p.Transaction.Decision, "outcome").aborted, original.status.observation.decided.outcome);
        try t.expectEqualDeep(Actor.operation(saved.actor.connection, digest, turn, "commit", 0), original.status.attempt.?.operation);
        try t.expectEqualDeep(execution, original.status.begin.execution.?);
    } else try t.expect(caseMissingBegin(saved.case));
    const receipt = (try Queue.apply(&output, client, .{ .operation = .{ .claim = claim } })).operation;
    if (receipt) |found| if (found == .claim) {
        if (saved.case == .large) {
            const release: p.QueueRead.Release = .{ .operation = Actor.operation(saved.actor.connection, digest, turn, "claim-release", 0), .claim = found.claim };
            const released = (try Queue.apply(&output, client, .{ .operation = .{ .release = release } })).operation orelse return error.MissingClaimReadRelease;
            try t.expect(released == .release);
            try released.release.requireRelease(release);
            try t.expectError(error.Conflict, Queue.apply(&output, client, .{ .page = .{ .cursor = .{ .receipt = found.claim, .next = 0 }, .limits = .{ .rows = 1, .encoded_bytes = 8192 } } }));
            try t.expectEqual(p.ErrorCode.QueryExpired, client.service.last_rejection.?);
        } else {
            const page = (try Queue.apply(&output, client, .{ .page = .{ .cursor = .{ .receipt = found.claim, .next = 0 }, .limits = .{ .rows = 1, .encoded_bytes = 8192 } } })).page;
            try t.expectEqual(@as(usize, 1), page.rows.len);
            try t.expectEqualDeep(enqueue, page.rows[0].operation);
            const lease = page.rows[0].lease;
            try lease.requireBasis(page.basis, found.claim);
            if (!expected and lease.state == .available) {
                // Maintenance can expire a staged turn's five-minute claim while
                // its worker is offline. Verify the original attempt and the
                // exact retry deadline, including after physical collection.
                const clock = page.basis.time orelse return error.MissingQueueTime;
                try t.expect(clock.earliest_ms >= lease.original.expires_ms);
                try t.expectEqual(p.QueueRead.Liveness.fenced, lease.liveness);
                try t.expectEqual(lease.original.epoch, lease.epoch);
                try t.expectEqual(lease.original.attempt, lease.attempt);
                const observed = (try Queue.apply(&output, client, .{ .inspect = .{ .target = saved.actor.inbox, .offset = lease.original.offset } })).inspection.item.?;
                try t.expectEqual(p.QueueRead.State.available, observed.state);
                try t.expectEqual(lease.original.expires_ms + 10, observed.visible_ms);
            } else {
                try t.expectEqual(@as(p.QueueRead.State, if (expected) .acked else .acquired), lease.state);
            }
        }
    };
}
fn emit(init: std.process.Init, out: *std.Io.Writer, data: anytype) !void {
    const bytes = try p.Json.valueAlloc(init.gpa, data);
    defer init.gpa.free(bytes);
    try out.writeAll(bytes);
    try out.writeByte('\n');
    try out.flush();
}
fn measure(init: std.process.Init, client: c.DirectTableClient, saved: Saved) !void {
    if (saved.case != .measured) return error.InvalidMeasurement;
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    const out = &stdout.interface;
    var probe: @import("transit_memory").AllocationProbe = .{ .parent = init.gpa };
    var wire = c.client.Client.init(probe.allocator(), init.io, client.service.url);
    defer wire.deinit();
    wire.timeout_ms = client.service.timeout_ms;
    var selected = client;
    selected.authority = &wire;
    selected.service = &wire;
    selected.allocator = probe.allocator();
    var runner = try Runner.init(probe.allocator(), selected, saved.actor, saved.activation);
    defer runner.deinit();
    var output: std.heap.ArenaAllocator = .init(init.gpa);
    defer output.deinit();
    var body: Body = .{ .case = .measured, .table = saved.actor.table_name.slice() };
    const digest = try saved.actor.digest(init.gpa);
    for (0..23) |index| {
        _ = output.reset(.retain_capacity);
        var identity = saved.enqueue.operation;
        identity.operation += index;
        try emit(init, out, .{ .event = "input_attempt", .index = index, .operation = identity });
        if (index != 0) {
            const current = sequenceValue(index);
            const cells = [_]c.fuze.Types.Values.Cell{ .{ .value = .{ .atom = .{ .signed = @intCast(saved.actor.pid) } } }, .{ .value = .{ .atom = .{ .bytes = &current } } } };
            var payload_buffer: [8192]u8 = undefined;
            const payload = try c.storage.LogBatch.encode(Runner.logSchema(saved.actor.inbox.interpretation.object.object), identity, .queue, &.{.{ .cells = &cells }}, &payload_buffer);
            var request = saved.enqueue;
            request.operation = identity;
            request.payload = c.storage.LogBatch.content(payload);
            _ = try Queue.apply(&output, client, .{ .mutate = .{ .work = .{ .enqueue = request }, .payload = payload } });
        }
        try emit(init, out, .{ .event = "attempt", .index = index, .operation = identity });
        body.index = index;
        probe.begin(false);
        const start = std.Io.Clock.awake.now(init.io);
        var result = runner.advance(.{ .context = &body, .run = Body.run, .failure = .stop }) catch |err| {
            try emit(init, out, .{ .event = "failure", .index = index, .cause = @errorName(err), .rejection = wire.last_rejection });
            return err;
        };
        for (0..16) |_| {
            if (result != .recovering) break;
            result = try runner.advance(.{ .context = &body, .run = Body.run, .failure = .stop });
        }
        const elapsed = start.durationTo(std.Io.Clock.awake.now(init.io)).toNanoseconds();
        const allocations = probe.counts;
        const peak = probe.peak_bytes;
        try t.expectEqual(Runner.Result.committed, result);
        try t.expectEqual(index + 1, body.calls);
        try emit(init, out, .{ .event = "confirmed", .index = index, .operation = Actor.operation(saved.actor.connection, digest, index + 1, "commit", 0) });
        const state = (try KV.apply(&output, client, .{ .get = .{ .object = saved.actor.state.object, .key = "value" } })).value.value.?.value.atom.bytes;
        try t.expectEqualSlices(u8, &sequenceValue(index), state);
        var hash: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(state, &hash, .{});
        const hex = std.fmt.bytesToHex(hash, .lower);
        try emit(init, out, .{ .event = "sample", .index = index, .stage = if (index < 3) "warmup" else "measured", .ns = elapsed, .backing = allocations, .client_peak_live_bytes = peak, .runner_peak_bytes = runner.memory.peak, .sha256 = hex[0..] });
    }
    try emit(init, out, .{ .event = "complete", .definition = p.Growth.current_definition, .turns = 23, .build_mode = @import("builtin").mode });
}
const BoundActor = struct { pid: u64, actor: Actor.Declaration, activation: p.Transaction.Execution };
fn createActor(init: std.process.Init, client: c.DirectTableClient, output: *std.heap.ArenaAllocator, admin: anytype, role: u64, worker_principal: u64, base: u64, label: []const u8, inbox: p.StreamQueue.Partition, mailboxes: []const p.StreamQueue.Partition) !BoundActor {
    return createActorWithColumns(init, client, output, admin, role, role, worker_principal, base, label, inbox, mailboxes, "id BIGINT PRIMARY KEY");
}

fn createActorWithColumns(init: std.process.Init, client: c.DirectTableClient, output: *std.heap.ArenaAllocator, admin: anytype, role: u64, worker_role: u64, worker_principal: u64, base: u64, label: []const u8, inbox: p.StreamQueue.Partition, mailboxes: []const p.StreamQueue.Partition, columns: []const u8) !BoundActor {
    const allocator = output.allocator();
    const pid = try admin.submit(.{ .spawn = .{} });
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .process, .id = pid }, .grantee = worker_role, .privileges = p.permission(.execute) | p.permission(.inspect) } });
    _ = try admin.submit(.{ .own = .{ .pid = pid, .expected_generation = 0, .worker = worker_principal } });
    var actor_conn = client.connection;
    actor_conn.principal = worker_principal;
    const activation: p.Transaction.Execution = .{ .realm = client.connection.scope.realm, .pid = pid, .principal = worker_principal, .generation = 1, .code = 1, .workload = null, .input = null };
    const table_name = try std.fmt.allocPrint(allocator, "actor_rows_{s}", .{label});
    const sql = try std.fmt.allocPrint(allocator, "CREATE TABLE {s} ({s})", .{ table_name, columns });
    var ddl = try c.DirectTablePreparedDdl.prepare(init.gpa, client, 1, sql, .transit, null);
    defer ddl.deinit();
    var table = try ddl.bind(init.gpa, client, base + 100, base);
    defer table.deinit();
    (try table.table.admit(client)).deinit();
    const created = try table.table.operation(client, .execute, 64);
    defer created.deinit();
    try t.expect(created.value.result.ddl == .committed);
    const control = try createKV(init, client, output, role, base + 1, try std.fmt.allocPrint(allocator, "actor_control_{s}", .{label}));
    const state = try createKV(init, client, output, role, base + 2, try std.fmt.allocPrint(allocator, "actor_state_{s}", .{label}));
    const journal = try createLog(init, client, output, role, base + 4, try std.fmt.allocPrint(allocator, "actor_journal_{s}", .{label}), .stream);
    const outbox = try createLog(init, client, output, role, base + 5, try std.fmt.allocPrint(allocator, "actor_outbox_{s}", .{label}), .queue);
    const predicate = try Runner.mailboxPredicate(allocator, inbox, pid);
    const actor: Actor.Declaration = .{
        .definition = p.Growth.current_definition,
        .connection = actor_conn,
        .namespace = 1,
        .pid = pid,
        .code = 1,
        .workload = null,
        .behavior = @splat(62),
        .control = control,
        .state = state,
        .table = created.value.result.ddl.committed.resulting.interpretation,
        .table_name = try .init(table_name),
        .inbox = inbox,
        .journal = journal,
        .outbox = outbox,
        .predicate = predicate,
        .lease_ms = 300000,
        .limits = .{},
        .transaction = c.DirectTransaction.default_limits,
        .protocol = .envelope,
        .mailboxes = mailboxes,
    };
    return .{ .pid = pid, .actor = actor, .activation = activation };
}

fn enqueueEnvelope(output: *std.heap.ArenaAllocator, client: c.DirectTableClient, target: p.StreamQueue.Partition, op_id: u64, pid: u64, env: s.Envelope) !void {
    const raw = try env.encodeAlloc(output.allocator());
    const identity = op(client, op_id);
    const cells = [_]c.fuze.Types.Values.Cell{ .{ .value = .{ .atom = .{ .signed = @intCast(pid) } } }, .{ .value = .{ .atom = .{ .bytes = raw } } } };
    var buffer: [8192]u8 = undefined;
    const payload = try c.storage.LogBatch.encode(Runner.logSchema(target.interpretation.object.object), identity, .queue, &.{.{ .cells = &cells }}, &buffer);
    const enqueue: p.StreamQueue.Append = .{ .target = target, .operation = identity, .kind = .queue, .producer = null, .rows = 1, .payload = c.storage.LogBatch.content(payload) };
    _ = try Queue.apply(output, client, .{ .mutate = .{ .work = .{ .enqueue = enqueue }, .payload = payload } });
}

// Signed setup and observation for independently installed example programs.
// Application messages remain opaque bytes supplied by the SDK fixture.
const ExampleActors = struct { service: BoundActor, requester: BoundActor, table: BoundActor };

fn examplePath(init: std.process.Init, profile: []const u8, suffix: []const u8) ![]const u8 {
    return std.fmt.allocPrint(init.arena.allocator(), "{s}.example-{s}", .{ profile, suffix });
}

const LedgerDeployment = struct {
    definition: p.Growth.Definition,
    connection: c.DirectTableProtocol.Connection,
    pids: [3]u64,
};

fn setupLedger(init: std.process.Init, client: c.DirectTableClient, admin: anytype, role: u64, profile: []const u8) !void {
    var pids: [3]u64 = undefined;
    for (&pids) |*pid| {
        pid.* = try admin.submit(.{ .spawn = .{} });
        _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .process, .id = pid.* }, .grantee = role, .privileges = p.permission(.execute) | p.permission(.inspect) } });
        _ = try admin.submit(.{ .own = .{ .pid = pid.*, .expected_generation = 0, .worker = client.connection.principal } });
    }
    try save(init, try examplePath(init, profile, "ledger-deployment"), LedgerDeployment{ .definition = p.Growth.current_definition, .connection = client.connection, .pids = pids });
}

fn setupExamples(init: std.process.Init, client: c.DirectTableClient, admin: anytype, role: u64, profile: []const u8) !void {
    (try client.call(.initialize)).deinit();
    var output: std.heap.ArenaAllocator = .init(init.gpa);
    defer output.deinit();
    const a = output.allocator();
    const other = try p.Ed25519.KeyPair.generateDeterministic(@splat(122));
    _ = try admin.change(.{ .bind_credential = .{ .principal = 1202, .role = role, .public_key = other.public_key.toBytes() } });
    const service = try createLog(init, client, &output, role, 815001, "sdk_service_inbox", .queue);
    const requester = try createLog(init, client, &output, role, 815002, "sdk_requester_inbox", .queue);
    const table = try createLog(init, client, &output, role, 815003, "sdk_table_inbox", .queue);
    const actors: ExampleActors = .{
        .service = try createActor(init, client, &output, admin, role, 1202, 816000, "sdk_counter", service, &.{requester}),
        .requester = try createActor(init, client, &output, admin, role, client.connection.principal, 817000, "sdk_requester", requester, &.{service}),
        .table = try createActorWithColumns(init, client, &output, admin, role, role, client.connection.principal, 818000, "sdk_table", table, &.{}, "id BIGINT PRIMARY KEY, value BIGINT"),
    };
    inline for (.{ "service", "requester", "table" }) |name| {
        const original = @field(actors, name);
        var owner = client;
        owner.connection = original.actor.connection;
        if (owner.connection.principal == 1202) owner.key = other;
        var runner = try Runner.init(init.gpa, owner, original.actor, original.activation);
        defer runner.deinit();
        try runner.bootstrap();
        try save(init, try examplePath(init, profile, name), .{
            .actor = try c.DirectHostValues.foreign(Actor.Input, a, original.actor.input()),
            .activation = try c.DirectHostValues.foreign(p.Transaction.Execution, a, original.activation),
        });
    }
    inline for (.{ "add", "start", "insert", "update", "delete" }, .{ "service", "requester", "table", "table", "table" }, 0..) |input, name, index| {
        const actor = @field(actors, name).actor;
        const data = try std.Io.Dir.cwd().readFileAlloc(init.io, try examplePath(init, profile, input), a, .limited(8192));
        try enqueueEnvelope(&output, client, actor.inbox, 819000 + index, actor.pid, .{ .kind = .cast, .payload = data });
    }
    try save(init, try examplePath(init, profile, "actors"), actors);
}

fn exampleState(output: *std.heap.ArenaAllocator, client: c.DirectTableClient, actor: Actor.Declaration, key: []const u8) !?[]const u8 {
    const found = (try KV.apply(output, client, .{ .get = .{ .object = actor.state.object, .key = key } })).value;
    try t.expect(found.workspace == null);
    const cell = found.value orelse return null;
    return try std.fmt.allocPrint(output.allocator(), "{x}", .{cell.value.atom.bytes});
}

fn observeExamples(init: std.process.Init, client: c.DirectTableClient, profile: []const u8) !void {
    var output: std.heap.ArenaAllocator = .init(init.gpa);
    defer output.deinit();
    const a = output.allocator();
    const raw = try std.Io.Dir.cwd().readFileAlloc(init.io, try examplePath(init, profile, "actors"), a, .limited(256 * 1024));
    const actors = (try p.Json.parseFromSlice(ExampleActors, a, raw)).value;
    var completed: [3]u64 = undefined;
    inline for (.{ "service", "requester", "table" }, 0..) |name, i| {
        const actor = @field(actors, name).actor;
        const view = try s.Inspection.inspect(&output, client, .{
            .definition = p.Growth.current_definition,
            .control = .{ .exact = try c.DirectHostValues.foreign(d.Definition, a, actor.control) },
            .pid = try std.fmt.allocPrint(a, "{d}", .{actor.pid}),
        });
        const state = try c.DirectHostValues.native(s.Inspection.State, a, view);
        completed[i] = state.progress.completed;
        try t.expect(!state.progress.blocked and state.progress.phase == null and !state.progress.pending_release);
        try t.expectEqual(completed[i], state.journal.next);
        try t.expectEqual(completed[i], state.inbox.terminal);
    }
    const table = actors.table.actor;
    const lookup = try client.call(.{ .lookup = .{ .namespace = table.namespace, .name = table.table_name.slice() } });
    defer lookup.deinit();
    const metadata = lookup.value.result.lookup.?;
    const pinned = try client.call(.{ .pin = .{ .object = table.table.object, .owner = Actor.operation(client.connection, try table.digest(a), metadata.position.next_lsn, "example-check", 0), .expected = metadata.position, .interpretation = table.table } });
    defer pinned.deinit();
    var reader = try c.DirectTableReader.open(init.gpa, client, .{ .object = table.table.object, .handle = pinned.value.result.pin });
    defer reader.deinit();
    const Row = struct { id: i64, value: ?i64 };
    var rows: std.ArrayList(Row) = .empty;
    while (try reader.next(client, .{})) |page| {
        var batch = page;
        defer batch.deinit();
        for (batch.rows[0..batch.count]) |item| {
            const cells = item.?.row().cells;
            try t.expect(rows.items.len < 1 and cells.len == 2);
            try rows.append(a, .{ .id = @intCast(cells[0].value.atom.signed), .value = switch (cells[1]) {
                .null => null,
                .value => |v| @intCast(v.atom.signed),
                else => return error.UnexpectedCell,
            } });
        }
    }
    try reader.release(client);
    try t.expectEqual(metadata.row_count, rows.items.len);
    try save(init, try examplePath(init, profile, "observation"), .{
        .completed = completed,
        .rows = rows.items,
        .total = try exampleState(&output, client, actors.service.actor, "total"),
        .request = try exampleState(&output, client, actors.requester.actor, "request"),
        .observed = try exampleState(&output, client, actors.requester.actor, "observed"),
    });
}

fn settleHeadFor(output: *std.heap.ArenaAllocator, client: c.DirectTableClient, actor: Actor.Declaration, failure_turn: u64, op_id: u64) !void {
    const digest = try actor.digest(output.allocator());
    const claim: p.StreamQueue.Claim = .{ .target = actor.inbox, .operation = Actor.operation(actor.connection, digest, failure_turn, "claim", 0), .maximum = 1, .lease_ms = actor.lease_ms, .predicate = actor.predicate };
    const accepted = (try Queue.apply(output, client, .{ .operation = .{ .claim = claim } })).operation.?.claim;
    try t.expectEqual(@as(u32, 1), accepted.rows);
    const page = (try Queue.apply(output, client, .{ .page = .{ .cursor = .{ .receipt = accepted, .next = 0 }, .limits = .{ .rows = 1, .encoded_bytes = 8192 } } })).page;
    _ = try Queue.apply(output, client, .{ .mutate = .{ .work = .{ .settle = .{ .operation = op(client, op_id), .lease = page.rows[0].lease.original, .action = .ack } } } });
}

fn advanceComplete(runner: *Runner, handler: Runner.Handler) !Runner.Result {
    var result = try runner.advance(handler);
    for (0..16) |_| {
        if (result != .recovering) break;
        result = try runner.advance(handler);
    }
    return result;
}

fn exerciseCalls(init: std.process.Init, client: c.DirectTableClient, admin: anytype, role: u64) !void {
    (try client.call(.initialize)).deinit();
    var output: std.heap.ArenaAllocator = .init(init.gpa);
    defer output.deinit();

    const key_1202 = try p.Ed25519.KeyPair.generateDeterministic(@splat(122));
    _ = try admin.change(.{ .bind_credential = .{ .principal = 1202, .role = role, .public_key = key_1202.public_key.toBytes() } });
    var client_1202 = client;
    client_1202.connection.principal = 1202;
    client_1202.key = key_1202;

    const shared_inbox = try createLog(init, client, &output, role, 810001, "calls_shared_inbox", .queue);
    const peer_inbox = try createLog(init, client, &output, role, 810002, "calls_peer_inbox", .queue);

    const caller_spec = try createActor(init, client, &output, admin, role, 101, 811000, "caller_a", shared_inbox, &.{peer_inbox});
    const callee_spec = try createActor(init, client, &output, admin, role, 1202, 812000, "callee_b", peer_inbox, &.{shared_inbox});
    // Spoofer C shares worker principal 1202 with Callee B, but owns a distinct PID.
    const spoofer_spec = try createActor(init, client, &output, admin, role, 1202, 813000, "spoofer_c", shared_inbox, &.{shared_inbox});

    var caller_runner = try Runner.init(init.gpa, client, caller_spec.actor, caller_spec.activation);
    defer caller_runner.deinit();
    try caller_runner.bootstrap();

    var callee_runner = try Runner.init(init.gpa, client_1202, callee_spec.actor, callee_spec.activation);
    defer callee_runner.deinit();
    try callee_runner.bootstrap();

    var spoofer_runner = try Runner.init(init.gpa, client_1202, spoofer_spec.actor, spoofer_spec.activation);
    defer spoofer_runner.deinit();
    try spoofer_runner.bootstrap();

    const CallerState = struct {
        peer_inbox: p.StreamQueue.Partition,
        callee_pid: u64,
        corr1: u64 = 0,
        corr2: u64 = 0,
        replies_seen: usize = 0,
        fn handle(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            const env = turn.context.envelope.?;
            switch (env.kind) {
                .cast => {
                    if (std.mem.eql(u8, turn.input, "start")) {
                        self.corr1 = try turn.call(self.peer_inbox, self.callee_pid, "compute:21");
                        try turn.put("status", "waiting-1");
                    } else if (std.mem.eql(u8, turn.input, "start-cancel")) {
                        self.corr2 = try turn.call(self.peer_inbox, self.callee_pid, "slow-op");
                    } else if (std.mem.eql(u8, turn.input, "do-cancel")) {
                        try turn.cancelWait(self.corr2);
                        try turn.put("status", "cancelled-2");
                    }
                },
                .reply => {
                    self.replies_seen += 1;
                    try turn.put("answer", turn.input);
                    try turn.put("status", "replied-1");
                },
                else => return error.UnexpectedEnvelopeKind,
            }
        }
    };

    const CalleeState = struct {
        return_inbox: p.StreamQueue.Partition,
        caller_pid: u64,
        calls_seen: usize = 0,
        cancels_seen: usize = 0,
        send_duplicate: bool = true,
        fn handle(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            const env = turn.context.envelope.?;
            switch (env.kind) {
                .call => {
                    try t.expectEqual(self.caller_pid, turn.context.origin.?.actor.pid);
                    self.calls_seen += 1;
                    try turn.put("last_request", turn.input);
                    try turn.reply(self.return_inbox, "42");
                    if (self.send_duplicate) {
                        self.send_duplicate = false;
                        try turn.sendEnvelope(self.return_inbox, self.caller_pid, .{ .kind = .reply, .correlation = env.correlation, .payload = "duplicate-99" });
                    }
                },
                .cancel => {
                    try t.expectEqual(self.caller_pid, turn.context.origin.?.actor.pid);
                    self.cancels_seen += 1;
                },
                else => return error.UnexpectedEnvelopeKind,
            }
        }
    };

    var caller_state: CallerState = .{ .peer_inbox = peer_inbox, .callee_pid = callee_spec.pid };
    var callee_state: CalleeState = .{ .return_inbox = shared_inbox, .caller_pid = caller_spec.pid };

    // 1. Concurrent enqueue mid-turn triggers optimistic TransactionConflict retry without blocking
    //    (both during statement evaluation at .acquire and during commit preparation at .executed).
    try enqueueEnvelope(&output, client, shared_inbox, 820001, caller_spec.pid, .{ .kind = .cast, .payload = "start" });
    const ConflictInjector = struct {
        alloc_arena: *std.heap.ArenaAllocator,
        caller: c.DirectTableClient,
        inbox: p.StreamQueue.Partition,
        spoofer_pid: u64,
        target_point: Runner.Point,
        op_id: u64,
        injected: bool = false,
        interrupt_settlement: bool = false,
        fn hit(raw: *anyopaque, pt: Runner.Point) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            if (pt == .decision and self.injected and self.interrupt_settlement) return error.SettlementInterrupted;
            if (pt != self.target_point or self.injected) return;
            self.injected = true;
            try enqueueEnvelope(self.alloc_arena, self.caller, self.inbox, self.op_id, self.spoofer_pid, .{ .kind = .cast, .payload = "spoof" });
        }
    };
    var injector_acquire: ConflictInjector = .{ .alloc_arena = &output, .caller = client, .inbox = shared_inbox, .spoofer_pid = spoofer_spec.pid, .target_point = .acquire, .op_id = 820002 };
    caller_runner.hook = .{ .context = &injector_acquire, .hit = ConflictInjector.hit };
    const first_step = try caller_runner.advance(.{ .context = &caller_state, .run = CallerState.handle });
    caller_runner.hook = null;
    try t.expect(injector_acquire.injected);
    try t.expectEqual(Runner.Result.recovering, first_step);
    try t.expectEqual(@as(u8, 1), (try caller_runner.inspect()).conflict_retries);
    try t.expect(!(try caller_runner.inspect()).blocked);

    var injector_commit: ConflictInjector = .{ .alloc_arena = &output, .caller = client, .inbox = shared_inbox, .spoofer_pid = spoofer_spec.pid, .target_point = .executed, .op_id = 820009, .interrupt_settlement = true };
    caller_runner.hook = .{ .context = &injector_commit, .hit = ConflictInjector.hit };
    try t.expectError(error.SettlementInterrupted, caller_runner.advance(.{ .context = &caller_state, .run = CallerState.handle }));
    caller_runner.hook = null;
    try t.expect(injector_commit.injected);
    // Inspect the proved abort on the same activation before retrying the
    // original claim. Recovery itself must never enter the behavior callback.
    const recovered = try caller_runner.openTurn(.block_input);
    try t.expectEqual(Runner.Result.recovering, recovered.result);
    try t.expectEqual(@as(u8, 2), (try caller_runner.inspect()).conflict_retries);
    try t.expect(!(try caller_runner.inspect()).blocked);

    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &caller_state, .run = CallerState.handle }));
    try t.expectEqual(@as(u8, 0), (try caller_runner.inspect()).conflict_retries);
    try t.expect(caller_state.corr1 != 0);

    // 2. Direct Queue.enqueue forging a reply (execution == null) is rejected before handler execution.
    try enqueueEnvelope(&output, client, shared_inbox, 820003, caller_spec.pid, .{ .kind = .reply, .correlation = caller_state.corr1, .payload = "forged-direct" });
    try t.expectError(error.HandlerStopped, caller_runner.advance(.{ .context = &caller_state, .run = CallerState.handle, .failure = .stop }));
    try t.expectEqual(@as(usize, 0), caller_state.replies_seen);
    _ = try advanceComplete(&caller_runner, .{ .context = &caller_state, .run = CallerState.handle, .failure = .block_input });
    const blocked_1 = try caller_runner.inspect();
    try t.expect(blocked_1.blocked);
    try settleHeadFor(&output, client, caller_spec.actor, blocked_1.failure, 820010);
    try caller_runner.retryBlocked();

    // 3. Same-principal cross-PID spoofing (Spoofer C replying under principal 1202 for Callee B) is rejected.
    const SpoofBody = struct {
        inbox: p.StreamQueue.Partition,
        victim_pid: u64,
        corr: u64,
        fn handle(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            try turn.sendEnvelope(self.inbox, self.victim_pid, .{ .kind = .reply, .correlation = self.corr, .payload = "forged-cross-pid" });
        }
    };
    var spoof_body: SpoofBody = .{ .inbox = shared_inbox, .victim_pid = caller_spec.pid, .corr = caller_state.corr1 };
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&spoofer_runner, .{ .context = &spoof_body, .run = SpoofBody.handle }));
    try t.expectError(error.HandlerStopped, caller_runner.advance(.{ .context = &caller_state, .run = CallerState.handle, .failure = .stop }));
    try t.expectEqual(@as(usize, 0), caller_state.replies_seen);
    _ = try advanceComplete(&caller_runner, .{ .context = &caller_state, .run = CallerState.handle, .failure = .block_input });
    const blocked_2 = try caller_runner.inspect();
    try t.expect(blocked_2.blocked);
    try settleHeadFor(&output, client, caller_spec.actor, blocked_2.failure, 820020);
    try caller_runner.retryBlocked();

    // 4. Legitimate Callee B processes call, sends reply + duplicate; Caller A runs once and absorbs duplicate as closed.
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&callee_runner, .{ .context = &callee_state, .run = CalleeState.handle }));
    try t.expectEqual(@as(usize, 1), callee_state.calls_seen);

    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &caller_state, .run = CallerState.handle }));
    try t.expectEqual(@as(usize, 1), caller_state.replies_seen);
    try t.expectEqualStrings("42", (try KV.apply(&output, client, .{ .get = .{ .object = caller_spec.actor.state.object, .key = "answer" } })).value.value.?.value.atom.bytes);

    // Second (duplicate) reply commits as closed disposition without re-invoking CallerState.handle.
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &caller_state, .run = CallerState.handle }));
    try t.expectEqual(@as(usize, 1), caller_state.replies_seen);
    try t.expectEqualStrings("42", (try KV.apply(&output, client, .{ .get = .{ .object = caller_spec.actor.state.object, .key = "answer" } })).value.value.?.value.atom.bytes);
    try t.expectEqualStrings(s.Wait.closed_reply_disposition, (try KV.apply(&output, client, .{ .get = .{ .object = caller_spec.actor.state.object, .key = s.Wait.disposition_key } })).value.value.?.value.atom.bytes);

    // 5. Explicit cancelWait closes the wait, delivers advisory cancel, and absorbs late callee reply.
    try enqueueEnvelope(&output, client, shared_inbox, 820030, caller_spec.pid, .{ .kind = .cast, .payload = "start-cancel" });
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &caller_state, .run = CallerState.handle }));
    try t.expect(caller_state.corr2 != 0);

    try enqueueEnvelope(&output, client, shared_inbox, 820031, caller_spec.pid, .{ .kind = .cast, .payload = "do-cancel" });
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &caller_state, .run = CallerState.handle }));

    // Callee B processes both the original call (emitting a now-late reply) and the advisory cancel.
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&callee_runner, .{ .context = &callee_state, .run = CalleeState.handle }));
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&callee_runner, .{ .context = &callee_state, .run = CalleeState.handle }));
    try t.expectEqual(@as(usize, 2), callee_state.calls_seen);
    try t.expectEqual(@as(usize, 1), callee_state.cancels_seen);

    // Caller A absorbs the late reply after cancellation without invoking CallerState.handle.
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &caller_state, .run = CallerState.handle }));
    try t.expectEqual(@as(usize, 1), caller_state.replies_seen);
    try t.expectEqualStrings("cancelled-2", (try KV.apply(&output, client, .{ .get = .{ .object = caller_spec.actor.state.object, .key = "status" } })).value.value.?.value.atom.bytes);
}

fn createTimerQueue(init: std.process.Init, client: c.DirectTableClient, output: *std.heap.ArenaAllocator, role: u64, object: u64, name: []const u8, lease_ms: u64) !p.StreamQueue.Partition {
    const intent: c.DirectLog.Intent = .{ .kind = .queue, .namespace = 1, .name = try .init(name), .action = .{ .create = .{
        .owner = role,
        .schema = Runner.logSchema(object),
        .configuration = .{ .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 }, .retention = .{ .max_age_ms = null }, .policy = .{ .queue = .{ .ordering = .unordered, .key_column = null, .lease_ms = lease_ms, .maximum_lease_ms = 300000, .maximum_attempts = 8, .backoff = .{ .initial_ms = 10, .maximum_ms = 100, .multiplier = 1 }, .dead_letter = null } } },
        .limits = .{ .append_rows = 128, .append_bytes = 1024 * 1024, .claim_rows = 16, .read_rows = 128, .read_bytes = 1024 * 1024, .active_leases = 64, .waiters = 64, .timer_steps = 64 },
    } } };
    const request: c.DirectLog.Request = .{ .intent = intent, .binding = .{ .definition = p.Growth.current_definition, .identity = op(client, object + 100), .target = .{ .scope = client.connection.scope, .branch = 1, .object = object }, .action = .create, .expected_definition = null, .expected_data = null, .intent = try intent.digest(init.gpa) } };
    _ = try c.DirectLogClient.apply(output, client, .{ .admit = request });
    const completed = (try c.DirectLogClient.apply(output, client, .{ .operation = .{ .binding = request.binding, .command = .execute, .steps = 16 } })).operation.operation;
    try t.expectEqual(.complete, completed.phase);
    return .{ .definition = p.Growth.current_definition, .interpretation = completed.resulting.?.stored.declaration.interpretation, .partition = 0 };
}

fn exerciseTimersAndPool(init: std.process.Init, client: c.DirectTableClient, admin: anytype, role: u64) !void {
    (try client.call(.initialize)).deinit();
    var output: std.heap.ArenaAllocator = .init(init.gpa);
    defer output.deinit();

    // Dedicated observer principal 1209 (no actor execution provenance).
    const key_1209 = try p.Ed25519.KeyPair.generateDeterministic(@splat(129));
    _ = try admin.change(.{ .bind_credential = .{ .principal = 1209, .role = role, .public_key = key_1209.public_key.toBytes() } });
    var obs_client = client;
    obs_client.connection.principal = 1209;
    obs_client.key = key_1209;

    const key_1203 = try p.Ed25519.KeyPair.generateDeterministic(@splat(123));
    _ = try admin.change(.{ .bind_credential = .{ .principal = 1203, .role = role, .public_key = key_1203.public_key.toBytes() } });
    var callee_client = client;
    callee_client.connection.principal = 1203;
    callee_client.key = key_1203;

    const timers_queue = try createTimerQueue(init, client, &output, role, 830001, "station_timers_q", 30000);
    const caller_inbox = try createLog(init, client, &output, role, 830002, "timer_caller_inbox", .queue);
    const callee_inbox = try createLog(init, client, &output, role, 830003, "timer_callee_inbox", .queue);

    var caller_spec = try createActor(init, client, &output, admin, role, 101, 831000, "timer_caller", caller_inbox, &.{callee_inbox});
    caller_spec.actor.timers = timers_queue;
    const callee_spec = try createActor(init, client, &output, admin, role, 1203, 832000, "timer_callee", callee_inbox, &.{caller_inbox});

    var caller_runner = try Runner.init(init.gpa, client, caller_spec.actor, caller_spec.activation);
    defer caller_runner.deinit();
    try caller_runner.bootstrap();

    var callee_runner = try Runner.init(init.gpa, callee_client, callee_spec.actor, callee_spec.activation);
    defer callee_runner.deinit();
    try callee_runner.bootstrap();

    var inspector: s.Observer.NativeInspector = .{
        .client = client.authority,
        .realm = client.connection.scope.realm,
        .principal = 1209,
        .key = key_1209,
    };
    var observer = try s.Observer.init(init.gpa, obs_client, timers_queue, null, 2000, 1, inspector.view());
    defer observer.deinit();

    const TimedCaller = struct {
        caller_client: c.DirectTableClient,
        timers_q: p.StreamQueue.Partition,
        peer_inbox: p.StreamQueue.Partition,
        callee_pid: u64,
        delay_ms: u64 = 2000,
        deadline_ms: u64 = 0,
        corr1: u64 = 0,
        corr2: u64 = 0,
        timeouts_seen: usize = 0,
        replies_seen: usize = 0,
        fn sampleDeadline(self: *@This(), alloc: std.mem.Allocator) !u64 {
            var tmp: std.heap.ArenaAllocator = .init(alloc);
            defer tmp.deinit();
            const now = (try Queue.apply(&tmp, self.caller_client, .{ .current_time = self.timers_q })).current_time.time.earliest_ms;
            self.deadline_ms = now + self.delay_ms;
            return self.deadline_ms;
        }
        fn handle(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            switch (turn.context.envelope.?.kind) {
                .cast => {
                    if (std.mem.eql(u8, turn.input, "slow")) {
                        const dl = try self.sampleDeadline(turn.allocator);
                        self.corr1 = try turn.callWithTimer(self.peer_inbox, self.callee_pid, "slow-op", dl, 1209);
                        try turn.put("timer_result", "waiting-slow");
                    } else if (std.mem.eql(u8, turn.input, "fast")) {
                        const dl = try self.sampleDeadline(turn.allocator);
                        self.corr2 = try turn.callWithTimer(self.peer_inbox, self.callee_pid, "fast-op", dl, 1209);
                        try turn.put("timer_result", "waiting-fast");
                    }
                },
                .timeout => {
                    self.timeouts_seen += 1;
                    const obs = try s.Timer.Observation.decode(turn.input);
                    try t.expect(obs.observed_ms >= self.deadline_ms);
                    try turn.put("timer_result", "timed-out");
                },
                .reply => {
                    self.replies_seen += 1;
                    try turn.put("timer_result", turn.input);
                },
                else => return error.UnexpectedEnvelopeKind,
            }
        }
    };
    const TimedCallee = struct {
        return_inbox: p.StreamQueue.Partition,
        fn handle(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            if (std.mem.eql(u8, turn.input, "slow-op")) {
                try turn.reply(self.return_inbox, "late-slow-reply");
            } else {
                try turn.reply(self.return_inbox, "fast-ok");
            }
        }
    };

    var timed_caller: TimedCaller = .{ .caller_client = client, .timers_q = timers_queue, .peer_inbox = callee_inbox, .callee_pid = callee_spec.pid, .delay_ms = 4500 };
    var timed_callee: TimedCallee = .{ .return_inbox = caller_inbox };

    // 1. Schedule the timed call. Fixed-clock native Queue tests cover the
    // before/at-deadline visibility boundary; Turn tests bind visible_ms to the
    // ticket deadline. Real disk commit can take longer than the timer delay,
    // so the first observer step must already carry the crash hook below.
    try enqueueEnvelope(&output, client, caller_inbox, 835001, caller_spec.pid, .{ .kind = .cast, .payload = "slow" });
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &timed_caller, .run = TimedCaller.handle }));

    // 2. Observer crash between TMO1 enqueue and ticket ACK deduplicates via deterministic d.Operation on restart.
    const CrashAtEnqueued = struct {
        crashed: bool = false,
        fn hit(raw: *anyopaque, pt: s.Observer.Point) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            if (pt == .enqueued and !self.crashed) {
                self.crashed = true;
                return error.SimulatedObserverCrash;
            }
        }
    };
    var crash_hook: CrashAtEnqueued = .{};
    observer.hook = .{ .context = &crash_hook, .hit = CrashAtEnqueued.hit };
    for (0..16) |_| {
        const res = observer.step(500) catch |err| {
            try t.expectEqual(error.SimulatedObserverCrash, err);
            break;
        };
        try t.expectEqual(s.Observer.Result.idle, res);
    }
    observer.hook = null;
    try t.expect(crash_hook.crashed);

    // Wait for un-ACKed timer ticket lease (2s + configured 2*10s clock error bound) to expire so restarted observer re-claims at epoch 2.
    var observer_restarted = try s.Observer.init(init.gpa, obs_client, timers_queue, null, 30000, 2, inspector.view());
    defer observer_restarted.deinit();
    var redelivered = false;
    for (0..120) |_| {
        if (try observer_restarted.step(500) == .delivered) {
            redelivered = true;
            break;
        }
    }
    try t.expect(redelivered);
    // QueuePartition deduplicated the identical deliver d.Operation: caller inbox cut has only 2 total rows (initial cast + 1 TMO1).
    try t.expectEqual(@as(u64, 2), (try Queue.apply(&output, client, .{ .observe = caller_inbox })).cut.next);

    // Caller processes TMO1 once; late callee reply is absorbed as closed-reply without invoking handler.
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &timed_caller, .run = TimedCaller.handle }));
    try t.expectEqual(@as(usize, 1), timed_caller.timeouts_seen);
    try t.expectEqualStrings("timed-out", (try KV.apply(&output, client, .{ .get = .{ .object = caller_spec.actor.state.object, .key = "timer_result" } })).value.value.?.value.atom.bytes);

    try t.expectEqual(Runner.Result.committed, try advanceComplete(&callee_runner, .{ .context = &timed_callee, .run = TimedCallee.handle }));
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &timed_caller, .run = TimedCaller.handle }));
    try t.expectEqual(@as(usize, 0), timed_caller.replies_seen);
    try t.expectEqualStrings("timed-out", (try KV.apply(&output, client, .{ .get = .{ .object = caller_spec.actor.state.object, .key = "timer_result" } })).value.value.?.value.atom.bytes);

    // 3. Reply-before-timeout race: fast reply closes wait, late TMO1 is absorbed as closed-timeout.
    timed_caller.delay_ms = 4500;
    try enqueueEnvelope(&output, client, caller_inbox, 835002, caller_spec.pid, .{ .kind = .cast, .payload = "fast" });
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &timed_caller, .run = TimedCaller.handle }));
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&callee_runner, .{ .context = &timed_callee, .run = TimedCallee.handle }));
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &timed_caller, .run = TimedCaller.handle }));
    try t.expectEqual(@as(usize, 1), timed_caller.replies_seen);
    try t.expectEqualStrings("fast-ok", (try KV.apply(&output, client, .{ .get = .{ .object = caller_spec.actor.state.object, .key = "timer_result" } })).value.value.?.value.atom.bytes);

    var delivered_second = false;
    for (0..40) |_| {
        if (try observer_restarted.step(500) == .delivered) {
            delivered_second = true;
            break;
        }
    }
    try t.expect(delivered_second);
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &timed_caller, .run = TimedCaller.handle }));
    try t.expectEqual(@as(usize, 1), timed_caller.timeouts_seen);
    try t.expectEqualStrings("fast-ok", (try KV.apply(&output, client, .{ .get = .{ .object = caller_spec.actor.state.object, .key = "timer_result" } })).value.value.?.value.atom.bytes);
    try t.expectEqualStrings(s.Wait.closed_timeout_disposition, (try KV.apply(&output, client, .{ .get = .{ .object = caller_spec.actor.state.object, .key = s.Wait.disposition_key } })).value.value.?.value.atom.bytes);

    // 4. Terminated target PID settles obsolete ticket cleanly; mismatched observer ticket is refused without settlement.
    const dead_pid = try admin.submit(.{ .spawn = .{} });
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .process, .id = dead_pid }, .grantee = role, .privileges = p.permission(.inspect) } });
    _ = try admin.submit(.{ .terminate = dead_pid });
    const enqueueTicket = struct {
        fn send(arena: *std.heap.ArenaAllocator, caller_c: c.DirectTableClient, q: p.StreamQueue.Partition, op_num: u64, ticket: s.Timer.Ticket) !void {
            const raw = try ticket.encodeAlloc(arena.allocator());
            const id = op(caller_c, op_num);
            const cells = [_]c.fuze.Types.Values.Cell{ .{ .value = .{ .atom = .{ .signed = @intCast(ticket.observer) } } }, .{ .value = .{ .atom = .{ .bytes = raw } } } };
            var buf: [8192]u8 = undefined;
            const payload = try c.storage.LogBatch.encode(Runner.logSchema(q.interpretation.object.object), id, .queue, &.{.{ .cells = &cells, .visible_ms = 0 }}, &buf);
            const append: p.StreamQueue.Append = .{ .target = q, .operation = id, .kind = .queue, .producer = null, .rows = 1, .payload = c.storage.LogBatch.content(payload) };
            _ = try Queue.apply(arena, caller_c, .{ .mutate = .{ .work = .{ .enqueue = append }, .payload = payload } });
        }
    }.send;
    try enqueueTicket(&output, client, timers_queue, 835010, .{
        .definition = p.Growth.current_definition,
        .kind = .wait_timeout,
        .target_pid = dead_pid,
        .target_inbox = caller_inbox,
        .correlation = 0x90001,
        .deadline_ms = 1,
        .observer = 1209,
    });
    try t.expectEqual(s.Observer.Result.settled_obsolete, try observer_restarted.step(100));

    try enqueueTicket(&output, client, timers_queue, 835011, .{
        .definition = p.Growth.current_definition,
        .kind = .wait_timeout,
        .target_pid = caller_spec.pid,
        .target_inbox = caller_inbox,
        .correlation = 0x90002,
        .deadline_ms = 1,
        .observer = 9999,
    });
    try t.expectError(error.UnexpectedObserverTicket, observer_restarted.step(100));

    try exercisePool(init, client, admin, role, null);
}

const active_indices = [_]usize{ 0, 137, 289, 412, 577, 701, 864, 999 };
const PoolPopulation = struct { template: Actor.Declaration, pids: [1000]u64 };

fn makePoolDeclaration(alloc: std.mem.Allocator, template: Actor.Declaration, pid: u64) !Actor.Declaration {
    var decl = template;
    decl.pid = pid;
    decl.predicate = try Runner.mailboxPredicate(alloc, template.inbox, pid);
    return decl;
}

fn verifyPool(init: std.process.Init, client: c.DirectTableClient, profile: []const u8) !void {
    const path = try examplePath(init, profile, "pool-population");
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, path, init.arena.allocator(), .limited(1024 * 1024));
    const population = (try p.Json.parseFromSlice(PoolPopulation, init.arena.allocator(), bytes)).value;
    var page: std.heap.ArenaAllocator = .init(init.gpa);
    defer page.deinit();
    for (population.pids, 0..) |pid, index| {
        _ = page.reset(.retain_capacity);
        const actor = try makePoolDeclaration(page.allocator(), population.template, pid);
        const row = try KV.readBinaryRow(&page, client, actor.control, &Actor.key(pid));
        const head = (try p.Json.parseFromSlice(Actor.Head, page.allocator(), row.bytes orelse return error.MissingActorHead)).value;
        try head.validate(actor, page.allocator());
        const active = std.mem.indexOfScalar(usize, &active_indices, index) != null;
        try t.expect(head.initialized and head.pending == null and !head.retired and !head.blocked);
        try t.expectEqual(@as(u64, @intFromBool(active)), head.completed);
        if (active) {
            const key = try std.fmt.allocPrint(page.allocator(), "actor:{d}", .{pid});
            const state = try KV.readBinaryRow(&page, client, actor.state, key);
            try t.expectEqualStrings(try std.fmt.allocPrint(page.allocator(), "payload-{d}", .{index}), state.bytes orelse return error.MissingActorState);
        }
    }
}

fn exercisePool(init: std.process.Init, client: c.DirectTableClient, admin: anytype, role: u64, profile: ?[]const u8) !void {
    (try client.call(.initialize)).deinit();
    var output: std.heap.ArenaAllocator = .init(init.gpa);
    defer output.deinit();
    // Zero-worker idle Pool: 1,000 durable actors in paged KV over 4 active Runner slots.
    const pool_inbox = try createLog(init, client, &output, role, 836001, "pool_shared_inbox", .queue);
    const seed_actor = try createActor(init, client, &output, admin, role, 101, 837000, "pool_seed", pool_inbox, &.{});
    {
        var seed_runner = try Runner.init(init.gpa, client, seed_actor.actor, seed_actor.activation);
        defer seed_runner.deinit();
        try seed_runner.bootstrap();
    }

    var pids: [1000]u64 = undefined;
    pids[0] = seed_actor.pid;
    for (1..1000) |idx| {
        var is_active = false;
        for (active_indices) |active_idx| if (active_idx == idx) {
            is_active = true;
            break;
        };
        if (is_active) {
            const spawned = try admin.submit(.{ .spawn = .{} });
            _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .process, .id = spawned }, .grantee = role, .privileges = p.permission(.execute) | p.permission(.inspect) } });
            _ = try admin.submit(.{ .own = .{ .pid = spawned, .expected_generation = 0, .worker = 101 } });
            pids[idx] = spawned;
        } else {
            pids[idx] = 900_000 + idx;
        }
    }

    // Persist the remaining 999 initialized Actor.Head rows in two paged KV batches.
    for ([_]struct { start: usize, end: usize, op_num: u64 }{
        .{ .start = 1, .end = 500, .op_num = 838001 },
        .{ .start = 500, .end = 1000, .op_num = 838002 },
    }) |batch| {
        var batch_arena: std.heap.ArenaAllocator = .init(init.gpa);
        defer batch_arena.deinit();
        var changes = try batch_arena.allocator().alloc(c.storage.KVPartition.Change, batch.end - batch.start);
        var keys = try batch_arena.allocator().alloc([14]u8, batch.end - batch.start);
        for (batch.start..batch.end, 0..) |idx, slot| {
            const decl = try makePoolDeclaration(batch_arena.allocator(), seed_actor.actor, pids[idx]);
            var head = Actor.Head.initial(try decl.digest(batch_arena.allocator()));
            head.initialized = true;
            keys[slot] = Actor.key(pids[idx]);
            const raw_head = try p.Json.valueAllocBounded(batch_arena.allocator(), head, Actor.max_bytes);
            changes[slot] = .{ .put = .{ .key = &keys[slot], .value = .{ .value = .{ .atom = .{ .bytes = raw_head } } }, .expect = .absent } };
        }
        const mut = try KV.prepareMutation(&batch_arena, .{
            .definition = p.Growth.current_definition,
            .identity = op(client, batch.op_num),
            .target = seed_actor.actor.control.object,
            .action = .insert,
            .expected_definition = seed_actor.actor.control,
            .expected_data = null,
            .intent = undefined,
        }, Actor.spec, changes);
        _ = try KV.apply(&batch_arena, client, .{ .mutate = mut });
    }

    const PoolDirectory = struct {
        template: Actor.Declaration,
        pids: []const u64,
        turns_handled: usize = 0,
        fn handleActor(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.turns_handled += 1;
            const k = try std.fmt.allocPrint(turn.allocator, "actor:{d}", .{turn.context.actor_pid});
            try turn.put(k, turn.input);
        }
        fn resolve(raw: *anyopaque, alloc: std.mem.Allocator, pid: u64) !?s.Pool.Binding {
            const self: *@This() = @ptrCast(@alignCast(raw));
            var found = false;
            for (self.pids) |candidate| if (candidate == pid) {
                found = true;
                break;
            };
            if (!found) return null;
            const decl = try makePoolDeclaration(alloc, self.template, pid);
            return .{
                .actor = decl,
                .activation = .{ .realm = decl.connection.scope.realm, .pid = pid, .principal = decl.connection.principal, .generation = 1, .code = decl.code, .workload = decl.workload, .input = null },
                .handler = .{ .context = raw, .run = handleActor },
            };
        }
    };

    var directory: PoolDirectory = .{ .template = seed_actor.actor, .pids = &pids };
    var pool = try s.Pool.init(init.gpa, client, pool_inbox, 300000, 16384, 4, 1, .{ .context = &directory, .resolve = PoolDirectory.resolve });
    defer pool.deinit();

    // Idle check: 1,000 durable actors hold zero resident Runners.
    try t.expectEqual(@as(usize, 0), pool.activeCount());
    try t.expectEqual(s.Pool.StepResult.idle, try pool.step(20));
    try t.expectEqual(@as(usize, 0), pool.activeCount());

    // Enqueue 8 messages across scattered actors in the 1,000 population.
    for (active_indices, 0..) |actor_idx, msg_i| {
        const msg = try std.fmt.allocPrint(output.allocator(), "payload-{d}", .{actor_idx});
        try enqueueEnvelope(&output, client, pool_inbox, 839000 + msg_i, pids[actor_idx], .{ .kind = .cast, .payload = msg });
    }

    // Fill the 4 slots and prove the 5th claim defers until a slot frees up.
    for (0..4) |_| try t.expect(try pool.claimIntoSlot(100));
    try t.expectEqual(@as(usize, 4), pool.activeCount());
    try t.expect(!(try pool.claimIntoSlot(null)));

    while (pool.completed_turns < active_indices.len) {
        _ = try pool.step(50);
    }
    try t.expectEqual(@as(u64, active_indices.len), pool.completed_turns);
    try t.expectEqual(@as(usize, 4), pool.peak_active_runners);
    try t.expectEqual(@as(usize, 0), pool.activeCount());
    try t.expectEqual(active_indices.len, directory.turns_handled);

    for (active_indices) |actor_idx| {
        const key_name = try std.fmt.allocPrint(output.allocator(), "actor:{d}", .{pids[actor_idx]});
        const expected_val = try std.fmt.allocPrint(output.allocator(), "payload-{d}", .{actor_idx});
        const actual_val = (try KV.apply(&output, client, .{ .get = .{ .object = seed_actor.actor.state.object, .key = key_name } })).value.value.?.value.atom.bytes;
        try t.expectEqualStrings(expected_val, actual_val);
    }

    pool.shutdown();
    try t.expectEqual(@as(usize, 0), pool.activeCount());
    try t.expectError(error.PoolStopped, pool.step(10));
    if (profile) |file| try save(init, try examplePath(init, file, "pool-population"), PoolPopulation{ .template = seed_actor.actor, .pids = pids });
}

fn exerciseServices(init: std.process.Init, client: c.DirectTableClient, admin: anytype, role: u64) !void {
    (try client.call(.initialize)).deinit();
    var output: std.heap.ArenaAllocator = .init(init.gpa);
    defer output.deinit();

    const key_1210 = try p.Ed25519.KeyPair.generateDeterministic(@splat(130));
    _ = try admin.change(.{ .bind_credential = .{ .principal = 1210, .role = role, .public_key = key_1210.public_key.toBytes() } });
    var obs_client = client;
    obs_client.connection.principal = 1210;
    obs_client.key = key_1210;

    const svc_inbox = try createLog(init, client, &output, role, 850001, "svc_shared_inbox", .queue);
    const timers_queue = try createTimerQueue(init, client, &output, role, 850002, "svc_timers_q", 30000);

    const reg_spec = try createActor(init, client, &output, admin, role, 101, 851000, "svc_registry", svc_inbox, &.{});
    const caller_spec = try createActor(init, client, &output, admin, role, 101, 852000, "svc_caller", svc_inbox, &.{});
    const target1_spec = try createActor(init, client, &output, admin, role, 101, 853000, "svc_target1", svc_inbox, &.{});
    const target2_spec = try createActor(init, client, &output, admin, role, 101, 854000, "svc_target2", svc_inbox, &.{});
    var sup_spec = try createActor(init, client, &output, admin, role, 101, 855000, "svc_supervisor", svc_inbox, &.{});
    sup_spec.actor.timers = timers_queue;

    const child_pid = try admin.submit(.{ .spawn = .{} });
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .process, .id = child_pid }, .grantee = role, .privileges = p.permission(.execute) | p.permission(.inspect) } });
    _ = try admin.submit(.{ .own = .{ .pid = child_pid, .expected_generation = 0, .worker = 101 } });

    const replacement_pid = try admin.submit(.{ .spawn = .{} });
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .process, .id = replacement_pid }, .grantee = role, .privileges = p.permission(.execute) | p.permission(.inspect) } });
    _ = try admin.submit(.{ .own = .{ .pid = replacement_pid, .expected_generation = 0, .worker = 101 } });

    var reg_runner = try Runner.init(init.gpa, client, reg_spec.actor, reg_spec.activation);
    defer reg_runner.deinit();
    try reg_runner.bootstrap();

    var caller_runner = try Runner.init(init.gpa, client, caller_spec.actor, caller_spec.activation);
    defer caller_runner.deinit();
    try caller_runner.bootstrap();

    var target1_runner = try Runner.init(init.gpa, client, target1_spec.actor, target1_spec.activation);
    defer target1_runner.deinit();
    try target1_runner.bootstrap();

    var target2_runner = try Runner.init(init.gpa, client, target2_spec.actor, target2_spec.activation);
    defer target2_runner.deinit();
    try target2_runner.bootstrap();

    var sup_runner = try Runner.init(init.gpa, client, sup_spec.actor, sup_spec.activation);
    defer sup_runner.deinit();
    try sup_runner.bootstrap();

    // 1. Scoped Registry: register, route in caller transaction, then rebind/unregister without redirecting already-routed message.
    const RegistryBody = struct {
        state_object: u64,
        return_inbox: p.StreamQueue.Partition,
        caller_pid: u64,
        fn handle(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            switch (turn.context.envelope.?.kind) {
                .cast => {
                    if (std.mem.eql(u8, turn.input, "provision")) {
                        try s.Registry.create(turn, self.state_object, 1);
                        try s.Registry.grant(turn, 1, .{ .process = self.caller_pid }, .{ .lookup = true, .mutate = true });
                    }
                },
                .call => try s.Registry.handle(turn, self.state_object, self.return_inbox),
                else => return error.UnexpectedEnvelopeKind,
            }
        }
    };
    const RouteCallerBody = struct {
        inbox: p.StreamQueue.Partition,
        reg_pid: u64,
        target1: u64,
        target2: u64,
        last_routed: u64 = 0,
        last_revision: u64 = 0,
        phase: enum { idle, registering, looking_up_1, rebinding, looking_up_2, unregistering } = .idle,
        fn handle(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            const ledger = try s.Registry.Name.init("ledger");
            switch (turn.context.envelope.?.kind) {
                .cast => {
                    if (std.mem.eql(u8, turn.input, "register")) {
                        self.phase = .registering;
                        const req = try (s.Registry.Request{ .scope = 1, .name = ledger, .operation = .register, .destination = self.target1 }).encodeAlloc(turn.allocator);
                        _ = try turn.call(self.inbox, self.reg_pid, req);
                    } else if (std.mem.eql(u8, turn.input, "lookup-and-route-1")) {
                        self.phase = .looking_up_1;
                        const req = try (s.Registry.Request{ .scope = 1, .name = ledger, .operation = .lookup }).encodeAlloc(turn.allocator);
                        _ = try turn.call(self.inbox, self.reg_pid, req);
                    } else if (std.mem.eql(u8, turn.input, "rebind")) {
                        self.phase = .rebinding;
                        const req = try (s.Registry.Request{ .scope = 1, .name = ledger, .operation = .rebind, .expected_revision = 1, .destination = self.target2 }).encodeAlloc(turn.allocator);
                        _ = try turn.call(self.inbox, self.reg_pid, req);
                    } else if (std.mem.eql(u8, turn.input, "lookup-and-route-2")) {
                        self.phase = .looking_up_2;
                        const req = try (s.Registry.Request{ .scope = 1, .name = ledger, .operation = .lookup }).encodeAlloc(turn.allocator);
                        _ = try turn.call(self.inbox, self.reg_pid, req);
                    } else if (std.mem.eql(u8, turn.input, "unregister")) {
                        self.phase = .unregistering;
                        const req = try (s.Registry.Request{ .scope = 1, .name = ledger, .operation = .unregister, .expected_revision = 2 }).encodeAlloc(turn.allocator);
                        _ = try turn.call(self.inbox, self.reg_pid, req);
                    }
                },
                .reply => {
                    const b = try s.Registry.Binding.decode(turn.input);
                    self.last_revision = b.revision;
                    if (self.phase == .looking_up_1) {
                        self.last_routed = try s.Registry.route(turn, self.reg_pid, self.inbox, "first-order");
                    } else if (self.phase == .looking_up_2) {
                        self.last_routed = try s.Registry.route(turn, self.reg_pid, self.inbox, "second-order");
                    }
                },
                else => return error.UnexpectedEnvelopeKind,
            }
        }
    };
    const TargetBody = struct {
        received: usize = 0,
        fn handle(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.received += 1;
            try turn.put("last", turn.input);
        }
    };

    var reg_body: RegistryBody = .{ .state_object = reg_spec.actor.state.object.object, .return_inbox = svc_inbox, .caller_pid = caller_spec.pid };
    var route_caller: RouteCallerBody = .{ .inbox = svc_inbox, .reg_pid = reg_spec.pid, .target1 = target1_spec.pid, .target2 = target2_spec.pid };
    var target1_body: TargetBody = .{};
    var target2_body: TargetBody = .{};

    try enqueueEnvelope(&output, client, svc_inbox, 856001, reg_spec.pid, .{ .kind = .cast, .payload = "provision" });
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&reg_runner, .{ .context = &reg_body, .run = RegistryBody.handle }));

    // Register "ledger" -> target1
    try enqueueEnvelope(&output, client, svc_inbox, 856002, caller_spec.pid, .{ .kind = .cast, .payload = "register" });
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &route_caller, .run = RouteCallerBody.handle }));
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&reg_runner, .{ .context = &reg_body, .run = RegistryBody.handle }));
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &route_caller, .run = RouteCallerBody.handle }));
    try t.expectEqual(@as(u64, 1), route_caller.last_revision);

    // Lookup and route "first-order" to target1 BEFORE target1 runs; then rebind "ledger" -> target2 and unregister!
    try enqueueEnvelope(&output, client, svc_inbox, 856003, caller_spec.pid, .{ .kind = .cast, .payload = "lookup-and-route-1" });
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &route_caller, .run = RouteCallerBody.handle }));
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&reg_runner, .{ .context = &reg_body, .run = RegistryBody.handle }));
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &route_caller, .run = RouteCallerBody.handle }));
    try t.expectEqual(target1_spec.pid, route_caller.last_routed);

    try enqueueEnvelope(&output, client, svc_inbox, 856004, caller_spec.pid, .{ .kind = .cast, .payload = "rebind" });
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &route_caller, .run = RouteCallerBody.handle }));
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&reg_runner, .{ .context = &reg_body, .run = RegistryBody.handle }));
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &route_caller, .run = RouteCallerBody.handle }));
    try t.expectEqual(@as(u64, 2), route_caller.last_revision);

    try enqueueEnvelope(&output, client, svc_inbox, 856005, caller_spec.pid, .{ .kind = .cast, .payload = "lookup-and-route-2" });
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &route_caller, .run = RouteCallerBody.handle }));
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&reg_runner, .{ .context = &reg_body, .run = RegistryBody.handle }));
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &route_caller, .run = RouteCallerBody.handle }));
    try t.expectEqual(target2_spec.pid, route_caller.last_routed);

    try enqueueEnvelope(&output, client, svc_inbox, 856006, caller_spec.pid, .{ .kind = .cast, .payload = "unregister" });
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &route_caller, .run = RouteCallerBody.handle }));
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&reg_runner, .{ .context = &reg_body, .run = RegistryBody.handle }));
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &route_caller, .run = RouteCallerBody.handle }));
    try t.expectEqual(@as(u64, 3), route_caller.last_revision);

    // Target1 still receives "first-order" and Target2 receives "second-order" despite subsequent rebind and tombstone.
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&target1_runner, .{ .context = &target1_body, .run = TargetBody.handle }));
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&target2_runner, .{ .context = &target2_body, .run = TargetBody.handle }));
    try t.expectEqual(@as(usize, 1), target1_body.received);
    try t.expectEqual(@as(usize, 1), target2_body.received);
    try t.expectEqualStrings("first-order", (try KV.apply(&output, client, .{ .get = .{ .object = target1_spec.actor.state.object, .key = "last" } })).value.value.?.value.atom.bytes);
    try t.expectEqualStrings("second-order", (try KV.apply(&output, client, .{ .get = .{ .object = target2_spec.actor.state.object, .key = "last" } })).value.value.?.value.atom.bytes);

    // 2. Transactional Supervisor + Observer BackoffResponder over declared data and Timer Queue.
    const SupervisorBody = struct {
        child_id: u64,
        replacement_id: u64,
        retire_cut: u64 = 0,
        fn handle(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            if (std.mem.eql(u8, turn.input, "register-child")) {
                try s.Supervisor.register(turn, .{ .pid = self.child_id, .observer = 1210, .limit = 1, .backoff_ms = 2500 });
                return;
            }
            if (std.mem.eql(u8, turn.input, "replace-child")) {
                try s.Supervisor.replace(turn, self.child_id, self.retire_cut, .{ .pid = self.replacement_id, .observer = 1210, .limit = 2, .backoff_ms = 0 });
                return;
            }
            try s.Supervisor.handle(turn);
        }
    };
    var sup_body: SupervisorBody = .{ .child_id = child_pid, .replacement_id = replacement_pid };
    try enqueueEnvelope(&output, client, svc_inbox, 856101, sup_spec.pid, .{ .kind = .cast, .payload = "register-child" });
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&sup_runner, .{ .context = &sup_body, .run = SupervisorBody.handle }));

    var inspector: s.Observer.NativeInspector = .{
        .client = client.authority,
        .realm = client.connection.scope.realm,
        .principal = 1210,
        .key = key_1210,
    };
    var backoff_responder: s.Supervisor.BackoffResponder = .{ .process_view = inspector.view() };
    var observer = try s.Observer.init(init.gpa, obs_client, timers_queue, null, 30000, 10, inspector.view());
    defer observer.deinit();
    observer.backoff_builder = backoff_responder.builder();

    const now_ms = (try Queue.apply(&output, client, .{ .current_time = timers_queue })).current_time.time.earliest_ms;
    const proc_before = try inspector.view().inspect(&inspector, child_pid);
    const fail_obs = try (s.Supervisor.Observation{
        .pid = child_pid,
        .generation = proc_before.generation,
        .failure = 1,
        .cut = proc_before.position,
        .observed_ms = now_ms,
        .kind = .failed,
    }).encode();
    try enqueueEnvelope(&output, obs_client, svc_inbox, 856102, sup_spec.pid, .{ .kind = .cast, .payload = &fail_obs });
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&sup_runner, .{ .context = &sup_body, .run = SupervisorBody.handle }));

    const child_k = s.Supervisor.key(child_pid);
    const waiting_child = try s.Supervisor.Child.decode((try KV.apply(&output, client, .{ .get = .{ .object = sup_spec.actor.state.object, .key = &child_k } })).value.value.?.value.atom.bytes);
    try t.expectEqual(s.Supervisor.Phase.retry_wait, waiting_child.phase);

    // Observer claims due supervisor_backoff ticket from timers Queue and delivers SUP1 to transition to retry_requested.
    var backoff_delivered = false;
    for (0..16) |_| {
        if (try observer.step(500) == .delivered) {
            backoff_delivered = true;
            break;
        }
    }
    try t.expect(backoff_delivered);
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&sup_runner, .{ .context = &sup_body, .run = SupervisorBody.handle }));
    const requested_child = try s.Supervisor.Child.decode((try KV.apply(&output, client, .{ .get = .{ .object = sup_spec.actor.state.object, .key = &child_k } })).value.value.?.value.atom.bytes);
    try t.expectEqual(s.Supervisor.Phase.retry_requested, requested_child.phase);
    try t.expectEqual(@as(u8, 1), requested_child.attempts);

    // Permanent termination retires child; conditional replace binds replacement_pid.
    _ = try admin.submit(.{ .terminate = child_pid });
    const proc_term = try inspector.view().inspect(&inspector, child_pid);
    sup_body.retire_cut = proc_term.position;
    const term_obs = try (s.Supervisor.Observation{
        .pid = child_pid,
        .generation = proc_term.generation,
        .failure = 0,
        .cut = proc_term.position,
        .observed_ms = requested_child.observed_ms + 10,
        .kind = .terminated,
    }).encode();
    try enqueueEnvelope(&output, obs_client, svc_inbox, 856103, sup_spec.pid, .{ .kind = .cast, .payload = &term_obs });
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&sup_runner, .{ .context = &sup_body, .run = SupervisorBody.handle }));

    try enqueueEnvelope(&output, client, svc_inbox, 856104, sup_spec.pid, .{ .kind = .cast, .payload = "replace-child" });
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&sup_runner, .{ .context = &sup_body, .run = SupervisorBody.handle }));

    const retired_child = try s.Supervisor.Child.decode((try KV.apply(&output, client, .{ .get = .{ .object = sup_spec.actor.state.object, .key = &child_k } })).value.value.?.value.atom.bytes);
    try t.expectEqual(s.Supervisor.Phase.retired, retired_child.phase);
    try t.expectEqual(@as(?u64, replacement_pid), retired_child.successor);
    const succ_k = s.Supervisor.key(replacement_pid);
    const succ_child = try s.Supervisor.Child.decode((try KV.apply(&output, client, .{ .get = .{ .object = sup_spec.actor.state.object, .key = &succ_k } })).value.value.?.value.atom.bytes);
    try t.expectEqual(s.Supervisor.Phase.watching, succ_child.phase);
}

const ServerServicesSaved = struct {
    definition: p.Growth.Definition,
    obs_principal: u64,
    local_life_principal: u64,
    replacement_worker: u64,
    obs_watch: s.ServiceController.Watch,
    local_life_watch: s.ServiceController.Watch,
    sup_actor: Actor.Declaration,
    sup_activation: p.Transaction.Execution,
    caller_actor: Actor.Declaration,
    caller_activation: p.Transaction.Execution,
    local_child_actor: Actor.Declaration,
    local_child_pid: u64,
    corr: u64,
};

const ProfileAuthority = struct {
    catalog: struct {
        authority: c.TableAuthority.Profile,
    },
};

fn grantDataObject(admin: anytype, auth_id: u64, grantee: u64, privileges: u64) !void {
    _ = try admin.change(.{ .grant = .{
        .object = c.TableAuthority.reference(auth_id),
        .grantee = grantee,
        .privileges = privileges,
    } });
}

/// An independent requester receives its own process and data grants. Only the
/// connector has native effect permission and access to its capture state.
fn setupExchangeRequester(init: std.process.Init, client: c.DirectTableClient, admin: anytype, role: u64, output: *std.heap.ArenaAllocator, connector: *Actor.Declaration, profile: []const u8, path: []const u8, case: Case) !void {
    const a = output.allocator();
    const prof = (try std.json.parseFromSlice(ProfileAuthority, a, try std.Io.Dir.cwd().readFileAlloc(init.io, profile, a, .limited(1024 * 1024)), .{ .ignore_unknown_fields = true })).value;
    const login = (try admin.change(.{ .create_role = .{ .name = try p.Value.init("exchange-requester"), .login = true } })).?;
    const key = try p.Ed25519.KeyPair.generateDeterministic(@splat(68));
    const principal = 7448;
    _ = try admin.change(.{ .bind_credential = .{ .principal = principal, .role = login, .public_key = key.public_key.toBytes() } });
    try grantDataObject(admin, prof.catalog.authority.database, login, c.TableAuthority.connect);
    try grantDataObject(admin, prof.catalog.authority.initial_schema_authority, login, c.TableAuthority.usage);
    const inbox = try createLog(init, client, output, role, 889000, "exchange_requester_inbox", .queue);
    const requester = try createActorWithColumns(init, client, output, admin, role, login, principal, 890000, "exchange_requester", inbox, &.{connector.inbox}, "id BIGINT PRIMARY KEY");
    for ([_]d.Definition{ requester.actor.control, requester.actor.state }) |object| {
        const meta = (try KV.apply(output, client, .{ .observe = object.object })).definition;
        if (std.meta.eql(object, requester.actor.control)) {
            _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(meta.authorization), .owner = login } });
        } else try grantDataObject(admin, meta.authorization, login, c.KVAuthority.inspect | c.KVAuthority.read | c.KVAuthority.write);
    }
    const table = try client.call(.{ .lookup = .{ .namespace = 1, .name = requester.actor.table_name.slice() } });
    defer table.deinit();
    try grantDataObject(admin, table.value.result.lookup.?.authorization, login, c.TableAuthority.select | c.TableAuthority.insert | c.TableAuthority.update | c.TableAuthority.delete);
    const mailbox = try std.fmt.allocPrint(a, "actor_inbox_{s}", .{@tagName(case)});
    for ([_][]const u8{ "exchange_requester_inbox", "actor_journal_exchange_requester", "actor_outbox_exchange_requester", mailbox }, 0..) |name, i| {
        const log = (try c.DirectLogClient.apply(output, client, .{ .lookup = .{ .namespace = 1, .name = name } })).lookup.?;
        try grantDataObject(admin, log.declaration.properties.authorization, login, if (i == 0) c.LogAuthority.all_privileges else c.LogAuthority.inspect | c.LogAuthority.append);
    }
    var owner = client;
    owner.connection = requester.actor.connection;
    owner.key = key;
    var runner = try Runner.init(init.gpa, owner, requester.actor, requester.activation);
    defer runner.deinit();
    try runner.bootstrap();
    const denied = owner.authority.query(.{ .realm = owner.connection.scope.realm, .principal = principal, .kind = .{ .effects = .{ .pid = connector.pid } } }, key);
    try t.expectError(error.AccessDenied, denied);
    try t.expectError(error.AccessDenied, s.ControlKV.read(connector.state, output, owner, "exchange"));
    connector.protocol = .envelope;
    connector.mailboxes = try a.dupe(p.StreamQueue.Partition, &.{inbox});
    const trigger = 891000;
    const original: p.StreamQueue.RecordIdentity = .{ .target = inbox, .operation = op(client, trigger), .ordinal = 0 };
    const h = c.DirectHostValues;
    const Endpoint = struct { pid: u64, inbox: p.StreamQueue.Partition };
    const Route = struct { requester: Endpoint, connector: Endpoint, original: p.StreamQueue.RecordIdentity };
    const route: Route = .{ .requester = .{ .pid = requester.pid, .inbox = inbox }, .connector = .{ .pid = connector.pid, .inbox = connector.inbox }, .original = original };
    try save(init, try std.fmt.allocPrint(a, "{s}.requester", .{path}), .{
        .route = try h.foreign(Route, a, route),
        .binding = .{ .actor = try h.foreign(Actor.Input, a, requester.actor.input()), .activation = try h.foreign(p.Transaction.Execution, a, requester.activation) },
    });
}

fn serverServicesSetup(init: std.process.Init, client: c.DirectTableClient, admin: anytype, role: u64, profile_path: []const u8) !void {
    (try client.call(.initialize)).deinit();
    var output: std.heap.ArenaAllocator = .init(init.gpa);
    defer output.deinit();

    const prof_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, profile_path, output.allocator(), .limited(1024 * 1024));
    const prof = (try std.json.parseFromSlice(ProfileAuthority, output.allocator(), prof_bytes, .{ .ignore_unknown_fields = true })).value;
    const db_auth = prof.catalog.authority.database;
    const schema_auth = prof.catalog.authority.initial_schema_authority;

    const svc_inbox = try createLog(init, client, &output, role, 860001, "srv_shared_inbox", .queue);
    const timers_queue = try createTimerQueue(init, client, &output, role, 860002, "srv_timers_q", 30000);
    const inbox_auth = (try c.DirectLogClient.apply(&output, client, .{ .lookup = .{ .namespace = 1, .name = "srv_shared_inbox" } })).lookup.?.declaration.properties.authorization;
    const timers_auth = (try c.DirectLogClient.apply(&output, client, .{ .lookup = .{ .namespace = 1, .name = "srv_timers_q" } })).lookup.?.declaration.properties.authorization;

    var sup_spec = try createActor(init, client, &output, admin, role, 101, 861000, "srv_supervisor", svc_inbox, &.{});
    sup_spec.actor.timers = timers_queue;

    var caller_spec = try createActor(init, client, &output, admin, role, 101, 862000, "srv_caller", svc_inbox, &.{svc_inbox});
    caller_spec.actor.timers = timers_queue;

    var sub_child_spec = try createActor(init, client, &output, admin, role, 101, 863000, "srv_sub_child", svc_inbox, &.{});
    sub_child_spec.actor.workload = @splat(13);

    const key_repl_worker = try p.Ed25519.KeyPair.generateDeterministic(@splat(134));
    _ = try admin.change(.{ .bind_credential = .{ .principal = 1214, .role = role, .public_key = key_repl_worker.public_key.toBytes() } });
    var local_worker_client = client;
    local_worker_client.connection.principal = 1214;
    local_worker_client.key = key_repl_worker;

    const local_child_spec = try createActor(init, client, &output, admin, role, 1214, 864000, "srv_local_child", svc_inbox, &.{});

    const sup_state_auth = (try KV.apply(&output, client, .{ .observe = sup_spec.actor.state.object })).definition.authorization;
    const sub_ctrl_auth = (try KV.apply(&output, client, .{ .observe = sub_child_spec.actor.control.object })).definition.authorization;
    const local_ctrl_auth = (try KV.apply(&output, client, .{ .observe = local_child_spec.actor.control.object })).definition.authorization;

    // Provision least-privilege service principals:
    // 1211: observe (seed 131), 1212: Substrate child lifecycle (seed 132),
    // 1213: local child lifecycle (seed 133), 1214: local child worker (seed 134),
    // 1215: Substrate child worker (seed 135).
    const key_obs = try p.Ed25519.KeyPair.generateDeterministic(@splat(131));
    const key_sub_life = try p.Ed25519.KeyPair.generateDeterministic(@splat(132));
    const key_local_life = try p.Ed25519.KeyPair.generateDeterministic(@splat(133));
    const key_sub_worker_init = try p.Ed25519.KeyPair.generateDeterministic(@splat(135));
    const key_sub_worker_act1 = try p.Ed25519.KeyPair.generateDeterministic(@splat(136));
    const key_sub_worker_act2 = try p.Ed25519.KeyPair.generateDeterministic(@splat(137));

    const obs_role = (try admin.change(.{ .create_role = .{ .name = try p.Value.init("srv-obs-role"), .login = true } })).?;
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .realm, .id = 0 }, .grantee = obs_role, .privileges = p.permission(.inspect) } });
    try grantDataObject(admin, db_auth, obs_role, c.TableAuthority.connect);
    try grantDataObject(admin, schema_auth, obs_role, c.TableAuthority.usage);
    try grantDataObject(admin, timers_auth, obs_role, c.LogAuthority.inspect | c.LogAuthority.read | c.LogAuthority.acquire | c.LogAuthority.settle);
    try grantDataObject(admin, inbox_auth, obs_role, c.LogAuthority.inspect | c.LogAuthority.append);
    try grantDataObject(admin, sup_state_auth, obs_role, c.KVAuthority.inspect | c.KVAuthority.read);
    try grantDataObject(admin, sub_ctrl_auth, obs_role, c.KVAuthority.inspect | c.KVAuthority.read);
    try grantDataObject(admin, local_ctrl_auth, obs_role, c.KVAuthority.inspect | c.KVAuthority.read);
    _ = try admin.change(.{ .bind_credential = .{ .principal = 1211, .role = obs_role, .public_key = key_obs.public_key.toBytes() } });

    const sub_life_role = (try admin.change(.{ .create_role = .{ .name = try p.Value.init("srv-sub-life-role"), .login = true } })).?;
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .process, .id = sub_child_spec.pid }, .grantee = sub_life_role, .privileges = p.permission(.inspect) | p.permission(.admin) } });
    try grantDataObject(admin, db_auth, sub_life_role, c.TableAuthority.connect);
    try grantDataObject(admin, schema_auth, sub_life_role, c.TableAuthority.usage);
    try grantDataObject(admin, sup_state_auth, sub_life_role, c.KVAuthority.inspect | c.KVAuthority.read);
    try grantDataObject(admin, sub_ctrl_auth, sub_life_role, c.KVAuthority.inspect | c.KVAuthority.read | c.KVAuthority.write);
    _ = try admin.change(.{ .bind_credential = .{ .principal = 1212, .role = sub_life_role, .pid = sub_child_spec.pid, .public_key = key_sub_life.public_key.toBytes() } });

    const local_life_role = (try admin.change(.{ .create_role = .{ .name = try p.Value.init("srv-local-life-role"), .login = true } })).?;
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .process, .id = local_child_spec.pid }, .grantee = local_life_role, .privileges = p.permission(.inspect) | p.permission(.admin) } });
    try grantDataObject(admin, db_auth, local_life_role, c.TableAuthority.connect);
    try grantDataObject(admin, schema_auth, local_life_role, c.TableAuthority.usage);
    try grantDataObject(admin, sup_state_auth, local_life_role, c.KVAuthority.inspect | c.KVAuthority.read);
    try grantDataObject(admin, local_ctrl_auth, local_life_role, c.KVAuthority.inspect | c.KVAuthority.read | c.KVAuthority.write);
    _ = try admin.change(.{ .bind_credential = .{ .principal = 1213, .role = local_life_role, .pid = local_child_spec.pid, .public_key = key_local_life.public_key.toBytes() } });

    const sub_worker_role = (try admin.change(.{ .create_role = .{ .name = try p.Value.init("srv-sub-worker-role"), .login = true } })).?;
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .process, .id = sub_child_spec.pid }, .grantee = sub_worker_role, .privileges = p.permission(.execute) | p.permission(.inspect) } });
    _ = try admin.change(.{ .membership = .{ .member = sub_worker_role, .role = role, .inherit = true } });
    _ = try admin.change(.{ .bind_credential = .{ .principal = 1215, .role = sub_worker_role, .pid = sub_child_spec.pid, .public_key = key_sub_worker_init.public_key.toBytes() } });

    // Substrate-bind and activate sub_child at generation 3.
    const op_intent1 = try admin.submit(.{ .runtime_intent = .{
        .pid = sub_child_spec.pid,
        .expected_revision = 0,
        .instance = @splat(11),
        .resource = @splat(12),
        .workload = @splat(13),
        .desired = .running,
    } });
    _ = try admin.submit(.{ .runtime_observe = .{
        .pid = sub_child_spec.pid,
        .revision = 1,
        .operation = op_intent1,
        .incarnation = @splat(14),
        .outcome = .ready,
    } });
    _ = try admin.submit(.{ .activate = .{
        .pid = sub_child_spec.pid,
        .revision = 1,
        .expected_generation = 2,
        .worker = 1215,
        .worker_incarnation = @splat(15),
        .public_key = key_sub_worker_act1.public_key.toBytes(),
    } });
    sub_child_spec.actor.connection.principal = 1215;
    sub_child_spec.activation = .{
        .realm = client.connection.scope.realm,
        .pid = sub_child_spec.pid,
        .principal = 1215,
        .generation = 3,
        .code = 1,
        .workload = @splat(13),
        .input = null,
    };
    var sub_worker_client = client;
    sub_worker_client.connection.principal = 1215;
    sub_worker_client.key = key_sub_worker_act1;

    var sup_runner = try Runner.init(init.gpa, client, sup_spec.actor, sup_spec.activation);
    defer sup_runner.deinit();
    try sup_runner.bootstrap();

    var caller_runner = try Runner.init(init.gpa, client, caller_spec.actor, caller_spec.activation);
    defer caller_runner.deinit();
    try caller_runner.bootstrap();

    var sub_child_runner = try Runner.init(init.gpa, sub_worker_client, sub_child_spec.actor, sub_child_spec.activation);
    defer sub_child_runner.deinit();
    try sub_child_runner.bootstrap();

    var local_child_runner = try Runner.init(init.gpa, local_worker_client, local_child_spec.actor, local_child_spec.activation);
    defer local_child_runner.deinit();
    try local_child_runner.bootstrap();

    var obs_conn = client.connection;
    obs_conn.principal = 1211;
    var sub_life_conn = client.connection;
    sub_life_conn.principal = 1212;
    var local_life_conn = client.connection;
    local_life_conn.principal = 1213;

    const sub_obs_watch: s.ServiceController.Watch = .{
        .connection = obs_conn,
        .timers = timers_queue,
        .supervisor_pid = sup_spec.pid,
        .supervisor_state = sup_spec.actor.state,
        .supervisor_inbox = svc_inbox,
        .child = .{ .pid = sub_child_spec.pid, .control = sub_child_spec.actor.control, .worker_principal = 1215 },
    };
    const sub_life_watch: s.ServiceController.Watch = .{
        .connection = sub_life_conn,
        .supervisor_pid = sup_spec.pid,
        .supervisor_state = sup_spec.actor.state,
        .child = .{ .pid = sub_child_spec.pid, .control = sub_child_spec.actor.control, .worker_principal = 1215 },
    };

    // 1. Readiness check() neither advances principal_sequence nor accepts foreign PIDs/rotated keys.
    var obs_ctrl = try s.ServiceController.init(init.gpa, client.authority, client.service, client.connection.scope.realm, 1211, key_obs, .observe, &.{sub_obs_watch}, 30000, 101);
    defer obs_ctrl.deinit();
    try obs_ctrl.check();
    try t.expectEqual(@as(u64, 0), (try client.authority.query(.{ .realm = 42, .principal = 1211, .kind = .identity }, key_obs)).principal_sequence);

    // Multiplexing a child with an idle Timer Queue must preserve the same
    // accepted cut while other actors use it in serializable transactions.
    var child_watch = sub_obs_watch;
    child_watch.timers = null;
    const watches = [_]s.ServiceController.Watch{ child_watch, .{ .connection = obs_conn, .timers = timers_queue } };
    var multiplexed = try s.ServiceController.init(init.gpa, client.authority, client.service, client.connection.scope.realm, 1211, key_obs, .observe, &watches, 30000, 105);
    defer multiplexed.deinit();
    const idle_cut = (try Queue.apply(&output, client, .{ .observe = timers_queue })).cut;
    for (0..watches.len) |_| try t.expect(!try multiplexed.step(100));
    try t.expectEqualDeep(idle_cut, (try Queue.apply(&output, client, .{ .observe = timers_queue })).cut);

    var sub_life_ctrl = try s.ServiceController.init(init.gpa, client.authority, client.service, client.connection.scope.realm, 1212, key_sub_life, .lifecycle, &.{sub_life_watch}, 30000, 102);
    defer sub_life_ctrl.deinit();
    try sub_life_ctrl.check();
    try t.expectEqual(@as(u64, 0), (try client.authority.query(.{ .realm = 42, .principal = 1212, .kind = .identity }, key_sub_life)).principal_sequence);

    var wrong_key_ctrl = try s.ServiceController.init(init.gpa, client.authority, client.service, client.connection.scope.realm, 1212, key_local_life, .lifecycle, &.{sub_life_watch}, 30000, 103);
    defer wrong_key_ctrl.deinit();
    try t.expectError(error.AccessDenied, wrong_key_ctrl.check());

    var cross_pid_watch = sub_life_watch;
    cross_pid_watch.child = .{ .pid = local_child_spec.pid, .control = local_child_spec.actor.control, .worker_principal = 1214 };
    var cross_pid_ctrl = try s.ServiceController.init(init.gpa, client.authority, client.service, client.connection.scope.realm, 1212, key_sub_life, .lifecycle, &.{cross_pid_watch}, 30000, 104);
    defer cross_pid_ctrl.deinit();
    try t.expectError(error.UnsafeControllerPrincipal, cross_pid_ctrl.check());

    // 2. Substrate stop-before-retry + post-intent crash recovery (`Point.after_own`).
    const SupSetupBody = struct {
        sub_pid: u64,
        local_pid: u64,
        fn handle(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            if (std.mem.eql(u8, turn.input, "register-children")) {
                try s.Supervisor.register(turn, .{ .pid = self.sub_pid, .observer = 1211, .limit = 2, .backoff_ms = 0 });
                try s.Supervisor.register(turn, .{ .pid = self.local_pid, .observer = 1211, .limit = 1, .backoff_ms = 100 });
                return;
            }
            try s.Supervisor.handle(turn);
        }
    };
    var sup_body: SupSetupBody = .{ .sub_pid = sub_child_spec.pid, .local_pid = local_child_spec.pid };
    try enqueueEnvelope(&output, client, svc_inbox, 865001, sup_spec.pid, .{ .kind = .cast, .payload = "register-children" });
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&sup_runner, .{ .context = &sup_body, .run = SupSetupBody.handle }));

    const FailBody = struct {
        fail: bool = true,
        fn handle(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            if (self.fail) return error.DeliberateChildFailure;
            try turn.put("handled", turn.input);
        }
    };
    var fail_body: FailBody = .{ .fail = true };
    try enqueueEnvelope(&output, client, svc_inbox, 865002, sub_child_spec.pid, .{ .kind = .cast, .payload = "sub-fail-then-succeed" });
    try t.expectEqual(Runner.Result.blocked, try advanceComplete(&sub_child_runner, .{ .context = &fail_body, .run = FailBody.handle }));
    try t.expect((try sub_child_runner.inspect()).blocked);

    // Observe failure -> Supervisor records retry_requested immediately (backoff_ms = 0).
    try t.expect(try obs_ctrl.step(null));
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&sup_runner, .{ .context = &sup_body, .run = SupSetupBody.handle }));

    // Lifecycle step 1: submits runtime_intent(.desired = .stopped), fencing old worker while Actor.Head stays blocked!
    const root_key = try p.Ed25519.KeyPair.generateDeterministic(@splat(17));
    try t.expect(try sub_life_ctrl.step(null));
    const after_stop_intent = (try client.authority.query(.{ .realm = 42, .principal = 0, .kind = .{ .process = sub_child_spec.pid } }, root_key)).body.process.process;
    try t.expectEqual(.stopped, after_stop_intent.binding.?.desired);
    try t.expectEqual(.pending, after_stop_intent.binding.?.phase);
    try t.expectError(error.Rejected, sub_child_runner.inspect());
    try t.expect((try sub_life_ctrl.inspectBlockedFailure(sub_life_watch, sub_child_spec.pid)) != null);

    // Lifecycle step 2 before provider stopped confirmation: refuses to advance!
    try t.expect(!try sub_life_ctrl.step(null));
    try t.expect((try sub_life_ctrl.inspectBlockedFailure(sub_life_watch, sub_child_spec.pid)) != null);

    // Substrate provider confirms physical stop.
    _ = try admin.submit(.{ .runtime_observe = .{
        .pid = sub_child_spec.pid,
        .revision = after_stop_intent.binding.?.revision,
        .operation = after_stop_intent.binding.?.operation,
        .incarnation = @splat(14),
        .outcome = .stopped,
    } });

    // Crash after runtime_intent(.desired = .running) commits, before Actor.Head unblock.
    const CrashHook = struct {
        crashed: bool = false,
        fn hit(raw: *anyopaque, pt: s.ServiceController.Point) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            if (pt == .after_own and !self.crashed) {
                self.crashed = true;
                return error.SimulatedControllerCrash;
            }
        }
    };
    var crash_hook: CrashHook = .{};
    sub_life_ctrl.hook = .{ .context = &crash_hook, .hit = CrashHook.hit };
    try t.expectError(error.SimulatedControllerCrash, sub_life_ctrl.step(null));
    try t.expect(crash_hook.crashed);
    const after_crash = (try client.authority.query(.{ .realm = 42, .principal = 0, .kind = .{ .process = sub_child_spec.pid } }, root_key)).body.process.process;
    try t.expectEqual(.running, after_crash.binding.?.desired);
    try t.expectEqual(@as(u64, 3), after_crash.binding.?.revision);
    try t.expect((try sub_life_ctrl.inspectBlockedFailure(sub_life_watch, sub_child_spec.pid)) != null);

    // Fresh restarted lifecycle controller finishes unblocking Actor.Head without another runtime_intent.
    var sub_life_ctrl2 = try s.ServiceController.init(init.gpa, client.authority, client.service, client.connection.scope.realm, 1212, key_sub_life, .lifecycle, &.{sub_life_watch}, 30000, 105);
    defer sub_life_ctrl2.deinit();
    try t.expect(try sub_life_ctrl2.step(null));
    const after_recover = (try client.authority.query(.{ .realm = 42, .principal = 0, .kind = .{ .process = sub_child_spec.pid } }, root_key)).body.process.process;
    try t.expectEqual(@as(u64, 3), after_recover.binding.?.revision);
    try t.expect((try sub_life_ctrl2.inspectBlockedFailure(sub_life_watch, sub_child_spec.pid)) == null);

    // Substrate provider activates replacement worker incarnation; original held input commits!
    _ = try admin.submit(.{ .runtime_observe = .{
        .pid = sub_child_spec.pid,
        .revision = 3,
        .operation = after_recover.binding.?.operation,
        .incarnation = @splat(14),
        .outcome = .ready,
    } });
    _ = try admin.submit(.{ .activate = .{
        .pid = sub_child_spec.pid,
        .revision = 3,
        .expected_generation = after_recover.generation,
        .worker = 1215,
        .worker_incarnation = @splat(16),
        .public_key = key_sub_worker_act2.public_key.toBytes(),
    } });
    const activated_proc = (try client.authority.query(.{ .realm = 42, .principal = 0, .kind = .{ .process = sub_child_spec.pid } }, root_key)).body.process.process;
    var sub_worker_client2 = sub_worker_client;
    sub_worker_client2.key = key_sub_worker_act2;
    var sub_activation2 = sub_child_spec.activation;
    sub_activation2.generation = activated_proc.generation;
    var sub_child_runner2 = try Runner.init(init.gpa, sub_worker_client2, sub_child_spec.actor, sub_activation2);
    defer sub_child_runner2.deinit();
    fail_body.fail = false;
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&sub_child_runner2, .{ .context = &fail_body, .run = FailBody.handle }));
    try t.expectEqualStrings("sub-fail-then-succeed", (try KV.apply(&output, client, .{ .get = .{ .object = sub_child_spec.actor.state.object, .key = "handled" } })).value.value.?.value.atom.bytes);

    // 3. Stage local_child failure + caller timer ticket for OS `transit __transit_role_v1 station` processes.
    fail_body.fail = true;
    try enqueueEnvelope(&output, client, svc_inbox, 865003, local_child_spec.pid, .{ .kind = .cast, .payload = "local-fail-then-succeed" });
    try t.expectEqual(Runner.Result.blocked, try advanceComplete(&local_child_runner, .{ .context = &fail_body, .run = FailBody.handle }));
    try t.expect((try local_child_runner.inspect()).blocked);

    const now_earliest_ms = (try Queue.apply(&output, client, .{ .current_time = timers_queue })).current_time.time.earliest_ms;
    const CallerTimerBody = struct {
        inbox: p.StreamQueue.Partition,
        target: u64,
        deadline_ms: u64,
        corr: u64 = 0,
        fn handle(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            if (turn.context.envelope.?.kind == .cast) {
                self.corr = try turn.callWithTimer(self.inbox, self.target, "unanswered-call", self.deadline_ms, 1211);
                try turn.put("timer", "waiting");
            } else if (turn.context.envelope.?.kind == .timeout) {
                try turn.put("timer", "timed_out");
            }
        }
    };
    // Target sub_child_spec.pid so the call stays unanswered while caller's timer fires.
    var caller_timer: CallerTimerBody = .{ .inbox = svc_inbox, .target = sub_child_spec.pid, .deadline_ms = now_earliest_ms + 100 };
    try enqueueEnvelope(&output, client, svc_inbox, 865004, caller_spec.pid, .{ .kind = .cast, .payload = "start-timer" });
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&caller_runner, .{ .context = &caller_timer, .run = CallerTimerBody.handle }));
    try t.expect(caller_timer.corr != 0);

    const local_obs_watch: s.ServiceController.Watch = .{
        .connection = obs_conn,
        .timers = timers_queue,
        .supervisor_pid = sup_spec.pid,
        .supervisor_state = sup_spec.actor.state,
        .supervisor_inbox = svc_inbox,
        .child = .{ .pid = local_child_spec.pid, .control = local_child_spec.actor.control, .worker_principal = 1214 },
    };
    const local_life_watch: s.ServiceController.Watch = .{
        .connection = local_life_conn,
        .supervisor_pid = sup_spec.pid,
        .supervisor_state = sup_spec.actor.state,
        .child = .{ .pid = local_child_spec.pid, .control = local_child_spec.actor.control, .worker_principal = 1214 },
    };
    const saved_path = try std.fmt.allocPrint(output.allocator(), "{s}.server-services", .{profile_path});
    try save(init, saved_path, ServerServicesSaved{
        .definition = p.Growth.current_definition,
        .obs_principal = 1211,
        .local_life_principal = 1213,
        .replacement_worker = 1214,
        .obs_watch = local_obs_watch,
        .local_life_watch = local_life_watch,
        .sup_actor = sup_spec.actor,
        .sup_activation = sup_spec.activation,
        .caller_actor = caller_spec.actor,
        .caller_activation = caller_spec.activation,
        .local_child_actor = local_child_spec.actor,
        .local_child_pid = local_child_spec.pid,
        .corr = caller_timer.corr,
    });
}

fn serverServicesPump(init: std.process.Init, client: c.DirectTableClient, profile_path: []const u8) !void {
    var output: std.heap.ArenaAllocator = .init(init.gpa);
    defer output.deinit();
    const saved_path = try std.fmt.allocPrint(output.allocator(), "{s}.server-services", .{profile_path});
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, saved_path, output.allocator(), .limited(1024 * 1024));
    const saved = (try p.Json.parseFromSlice(ServerServicesSaved, output.allocator(), bytes)).value;

    var sup_runner = try Runner.init(init.gpa, client, saved.sup_actor, saved.sup_activation);
    defer sup_runner.deinit();
    const SupPump = struct {
        fn handle(_: *anyopaque, turn: *s.Turn) !void {
            try s.Supervisor.handle(turn);
        }
    };
    var dummy: u8 = 0;
    const ck = s.Supervisor.key(saved.local_child_pid);
    for (0..80) |_| {
        _ = try advanceComplete(&sup_runner, .{ .context = &dummy, .run = SupPump.handle });
        const raw = (try KV.apply(&output, client, .{ .get = .{ .object = saved.sup_actor.state.object, .key = &ck } })).value.value.?.value.atom.bytes;
        const child = try s.Supervisor.Child.decode(raw);
        if (child.phase == .retry_requested) return;
        try init.io.sleep(.fromMilliseconds(50), .awake);
    }
    return error.SupervisorRetryNotRequested;
}

fn serverServicesCheckGated(init: std.process.Init, client: c.DirectTableClient, profile_path: []const u8) !void {
    var output: std.heap.ArenaAllocator = .init(init.gpa);
    defer output.deinit();
    const root_key = try p.Ed25519.KeyPair.generateDeterministic(@splat(17));
    const saved_path = try std.fmt.allocPrint(output.allocator(), "{s}.server-services", .{profile_path});
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, saved_path, output.allocator(), .limited(1024 * 1024));
    const saved = (try p.Json.parseFromSlice(ServerServicesSaved, output.allocator(), bytes)).value;
    const proc = (try client.authority.query(.{ .realm = 42, .principal = 0, .kind = .{ .process = saved.local_child_pid } }, root_key)).body.process.process;
    try t.expectEqual(@as(u64, 1), proc.generation);
    const key_repl = try p.Ed25519.KeyPair.generateDeterministic(@splat(134));
    var worker_client = client;
    worker_client.connection.principal = 1214;
    worker_client.key = key_repl;
    const dummy_act: p.Transaction.Execution = .{ .realm = 42, .pid = saved.local_child_pid, .principal = 1214, .generation = 1, .code = 1, .workload = null, .input = null };
    var child_runner = try Runner.init(init.gpa, worker_client, saved.local_child_actor, dummy_act);
    defer child_runner.deinit();
    try t.expect((try child_runner.inspect()).blocked);
}

fn serverServicesVerify(init: std.process.Init, client: c.DirectTableClient, admin: anytype, profile_path: []const u8) !void {
    var output: std.heap.ArenaAllocator = .init(init.gpa);
    defer output.deinit();
    const saved_path = try std.fmt.allocPrint(output.allocator(), "{s}.server-services", .{profile_path});
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, saved_path, output.allocator(), .limited(1024 * 1024));
    const saved = (try p.Json.parseFromSlice(ServerServicesSaved, output.allocator(), bytes)).value;

    // 1. Caller actor processes TMO1 delivered by the OS observer role.
    var caller_runner = try Runner.init(init.gpa, client, saved.caller_actor, saved.caller_activation);
    defer caller_runner.deinit();
    const CallerVerify = struct {
        fn handle(_: *anyopaque, turn: *s.Turn) !void {
            try t.expectEqual(s.Envelope.Kind.timeout, turn.context.envelope.?.kind);
            try turn.put("timer", "timed_out");
        }
    };
    var dummy: u8 = 0;
    var caller_done = false;
    for (0..100) |_| {
        if (try advanceComplete(&caller_runner, .{ .context = &dummy, .run = CallerVerify.handle }) == .committed) {
            caller_done = true;
            break;
        }
        try init.io.sleep(.fromMilliseconds(50), .awake);
    }
    try t.expect(caller_done);
    try t.expectEqualStrings("timed_out", (try KV.apply(&output, client, .{ .get = .{ .object = saved.caller_actor.state.object, .key = "timer" } })).value.value.?.value.atom.bytes);
    const wk = s.Wait.key(saved.corr);
    const wait_rec = try s.Wait.Record.decode(output.allocator(), (try KV.apply(&output, client, .{ .get = .{ .object = saved.caller_actor.state.object, .key = &wk } })).value.value.?.value.atom.bytes);
    try t.expectEqual(s.Wait.Phase.timed_out, wait_rec.phase);

    // 2. Wait for OS lifecycle role to finish own + unblockChildHead, then run replacement worker (1214, gen 2).
    const key_repl = try p.Ed25519.KeyPair.generateDeterministic(@splat(134));
    var repl_client = client;
    repl_client.connection.principal = 1214;
    repl_client.key = key_repl;
    const repl_activation: p.Transaction.Execution = .{
        .realm = client.connection.scope.realm,
        .pid = saved.local_child_pid,
        .principal = 1214,
        .generation = 2,
        .code = 1,
        .workload = null,
        .input = null,
    };
    var repl_runner = try Runner.init(init.gpa, repl_client, saved.local_child_actor, repl_activation);
    defer repl_runner.deinit();

    const root_key = try p.Ed25519.KeyPair.generateDeterministic(@splat(17));
    var unblocked = false;
    for (0..100) |_| {
        const proc = (try client.authority.query(.{ .realm = 42, .principal = 0, .kind = .{ .process = saved.local_child_pid } }, root_key)).body.process.process;
        if (proc.owner == @as(?u64, 1214) and proc.generation == 2 and !(try repl_runner.inspect()).blocked) {
            unblocked = true;
            break;
        }
        try init.io.sleep(.fromMilliseconds(50), .awake);
    }
    try t.expect(unblocked);

    const SucceedBody = struct {
        fn handle(_: *anyopaque, turn: *s.Turn) !void {
            try turn.put("handled", turn.input);
        }
    };
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&repl_runner, .{ .context = &dummy, .run = SucceedBody.handle }));
    try t.expectEqualStrings("local-fail-then-succeed", (try KV.apply(&output, client, .{ .get = .{ .object = saved.local_child_actor.state.object, .key = "handled" } })).value.value.?.value.atom.bytes);

    // 3. Rotate lifecycle principal 1213's credential key while OS lifecycle process is running idle!
    const key_local_life = try p.Ed25519.KeyPair.generateDeterministic(@splat(133));
    const rotated_key = try p.Ed25519.KeyPair.generateDeterministic(@splat(138));
    const auth_id = (try client.authority.query(.{ .realm = 42, .principal = 1213, .kind = .{ .authorization = .{ .kind = .identity } } }, key_local_life)).body.authorization.body.identity;
    _ = try admin.change(.{ .rotate_credential = .{ .principal = 1213, .expected_epoch = auth_id.credential_epoch, .public_key = rotated_key.public_key.toBytes() } });
}

fn caseMissingBegin(case: Case) bool {
    return case == .head;
}
fn httpCredentials(case: Case) []const HttpWorker.http.Credentials.Grant {
    return if (case == .http_success) &.{.{ .binding = "peer", .version = 1, .header = "Authorization" }} else &.{};
}
fn httpRequest(case: Case, body_bytes: usize) HttpWorker.http.Request {
    const scope = httpScope(case);
    return .{ .method = scope.method, .target = switch (case) {
        .source_http => &.{.{ .literal = "/feed" }},
        .http_other_outbox => &.{.{ .literal = "/independent" }},
        else => &.{.{ .literal = "/committed" }},
    }, .headers = if (case == .http_success) &.{.{ .name = "Authorization", .value = &.{ .{ .literal = "Bearer " }, .{ .secret = .{ .binding = "peer", .version = 1 } } } }} else &.{}, .body_bytes = body_bytes };
}
fn httpScope(case: Case) HttpWorker.http.Service.Scope {
    return switch (case) {
        .source_http => .{ .method = .GET, .target = "/feed" },
        .http_success => .{ .method = .POST, .target = "/committed", .headers = &.{"Authorization"} },
        .http_other_outbox => .{ .method = .POST, .target = "/independent" },
        else => .{ .method = .POST, .target = "/committed" },
    };
}
fn rpcFile(init: std.process.Init, path: []const u8, suffix: []const u8, maximum: usize) ![]const u8 {
    const name = try std.fmt.allocPrint(init.arena.allocator(), "{s}.{s}", .{ path, suffix });
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, name, init.arena.allocator(), .limited(maximum + 1));
    if (bytes.len > maximum) return error.StreamTooLong;
    return bytes;
}
fn rpcRoute(init: std.process.Init, path: []const u8) !RpcWorker.Route {
    return (try p.Json.parseFromSliceOwned(RpcWorker.Route, init.arena.allocator(), try rpcFile(init, path, "route", 16384))).value;
}
fn peerEndpoint(init: std.process.Init, path: []const u8, case: Case) !HttpWorker.http.Transport.Endpoint {
    const file = try std.fmt.allocPrint(init.arena.allocator(), "{s}.endpoint", .{path});
    const raw = try std.Io.Dir.cwd().readFileAlloc(init.io, file, init.arena.allocator(), .limited(512));
    const peer = (try p.Json.parseFromSliceOwned(struct { address: []const u8, port: u16 }, init.arena.allocator(), raw)).value;
    const trust = switch (case) {
        .http_success, .http_pre_dispatch, .http_authorized, .http_unknown => try std.fmt.allocPrint(init.arena.allocator(), "{s}.pem", .{path}),
        else => null,
    };
    // The server-independence fixture holds this response until the other
    // Queue finishes its transaction. Keep its transport deadline beyond the
    // bounded readiness and verification stages of that schedule.
    const timeout_ms: u32 = if (case == .http_outbox) 300000 else 30000;
    var endpoint: HttpWorker.http.Transport.Endpoint = .{ .host = "localhost", .address = peer.address, .tls = trust != null, .ca_file = trust, .port = peer.port, .timeout_ms = timeout_ms };
    if (case == .http_followups) endpoint.response_headers = &.{ "location", "content-length" };
    return endpoint;
}
fn withholdBuffered(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, admin: anytype, role: u64, capture: Capture, buffered: Capture.Buffered, cursor: *Capture.Cursor) !void {
    const meta = (try c.DirectLogClient.apply(arena, client, .{ .lookup = .{ .namespace = 1, .name = capture.stream_name.slice() } })).lookup.?;
    const authority = c.TableAuthority.reference(meta.declaration.properties.authorization);
    const prior = cursor.*;
    _ = try admin.change(.{ .transfer_object = .{ .object = authority, .owner = 0 } });
    try t.expectError(error.AccessDenied, buffered.disclose(capture, arena, client, cursor));
    try t.expectEqualDeep(prior, cursor.*);
    _ = try admin.change(.{ .transfer_object = .{ .object = authority, .owner = role } });
}
fn followupCapture(parent: Capture, offset: u64) !Capture {
    var child = parent;
    child.id += offset;
    child.input.operation = Actor.scopedOperation(parent.state.object.scope, parent.writer, try parent.digest(), parent.id, "notify", 0);
    child.input.ordinal = 0;
    return child;
}
fn decision(reason: @FieldType(Capture.Decision, "reason")) Capture.Decision {
    return .{ .reason = reason, .policy = 7, .revision = 11, .context = @splat(83) };
}
const followup_targets = [_][]const u8{ "/committed", "/committed", "/moved", "/status", "/remote" };
const followup_methods = [_]std.http.Method{ .POST, .POST, .POST, .GET, .DELETE };
const followup_reasons = [_]HttpWorker.http.Policy.Reason{ .retry, .redirect, .reconcile, .cancel };
fn followupRoute(endpoint: HttpWorker.http.Transport.Endpoint, index: usize) HttpWorker.Route {
    return .{ .endpoint = endpoint, .revision = 1, .scope = .{ .method = followup_methods[index], .target = followup_targets[index], .headers = &.{"Idempotency-Key"} }, .followups = .{ .retry = .{ .id = 11, .revision = 1, .key_header = "Idempotency-Key" }, .redirect = .{ .id = 12, .revision = 1 }, .reconcile = .{ .id = 13, .revision = 1, .method = .GET, .target = "/status" }, .cancel = .{ .id = 14, .revision = 1, .method = .DELETE, .target = "/remote" } } };
}
fn exerciseHttpFollowup(init: std.process.Init, client: c.DirectTableClient, saved: Saved, path: []const u8, root: Capture, phase: []const u8) !void {
    const phases = [_][]const u8{ "original", "retry", "redirect", "reconcile", "cancel", "finish" };
    const index = for (phases, 0..) |name, n| {
        if (std.mem.eql(u8, phase, name)) break n;
    } else return error.InvalidPhase;
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const endpoint = try peerEndpoint(init, path, saved.case);
    var parent = root;
    var selected = root;
    var effects: [5]u64 = undefined;
    for (0..index) |n| {
        const result = try selected.observed(&arena, client, client);
        try t.expectEqual(@as(u32, if (n < 2) 307 else if (n == 4) 202 else 200), result.terminal.code);
        for (effects[0..n]) |prior| try t.expect(prior != result.effect);
        effects[n] = result.effect;
        parent = selected;
        if (n + 1 < phases.len - 1) {
            selected = try followupCapture(parent, 1);
            selected.policy = try followupRoute(endpoint, n + 1).policy();
        }
    }
    if (index < phases.len - 1) {
        const route = followupRoute(endpoint, index);
        const bytes: []const u8 = if (index < 3) "request body" else "";
        const target = [_]HttpWorker.http.Request.Piece{.{ .literal = followup_targets[index] }};
        const req: HttpWorker.http.Request = .{ .method = followup_methods[index], .target = &target, .body_bytes = bytes.len, .headers = &.{.{ .name = "Idempotency-Key", .value = &.{.{ .literal = "accepted-root" }} }} };
        if (index == 0) {
            try selected.create(&arena, client);
            try selected.configureAttempts(&arena, client, phases.len - 1);
        } else {
            const before = followupRoute(endpoint, index - 1);
            const reason = followup_reasons[index - 1];
            if (index == 1) {
                try t.expectError(error.HttpFollowupChanged, HttpWorker.followup(&arena, client, parent, selected, reason, before, route, null, req, "changed body"));
            }
            const link = try HttpWorker.followup(&arena, client, parent, selected, reason, before, route, null, req, bytes);
            try t.expectEqualDeep(link, try HttpWorker.followup(&arena, client, parent, selected, reason, before, route, null, req, bytes));
            try t.expectEqual(index + 1, link.ordinal);
            try t.expectEqual(10 + index, link.decision.policy);
            try t.expectEqualDeep(root.input, link.root_input);
            if (index == 1) {
                try t.expectError(error.ExchangeMemberConflict, HttpWorker.prepareDeclaredMember(&arena, client, selected, route, null, req, "changed body", 0));
            }
        }
        for (0..selected.limits.segments) |ordinal| {
            if (try HttpWorker.prepareDeclaredMember(&arena, client, selected, route, null, req, bytes, @intCast(ordinal))) break;
        } else return error.MissingExchangeMember;
    }
    const Transition = struct {
        previous: ?Capture,
        next: ?Capture,
        fn run(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            if (self.previous) |previous| _ = try previous.completeCaller(turn);
            if (self.next) |next| try next.freezeRequest(turn);
        }
    };
    var body: Transition = .{ .previous = if (index != 0) parent else null, .next = if (index < phases.len - 1) selected else null };
    var runner = try Runner.init(init.gpa, client, saved.actor, saved.activation);
    defer runner.deinit();
    try t.expectEqual(Runner.Result.committed, try advanceComplete(&runner, .{ .context = &body, .run = Transition.run }));
    if (body.next == null) {
        try root.retire(&arena, client);
        try t.expectEqual(@as(u64, 5), (try Queue.apply(&arena, client, .{ .observe = saved.actor.outbox })).cut.next);
    }
}
fn exercisePreparation(init: std.process.Init, client: c.DirectTableClient, saved: Saved, path: []const u8, http_capture: Capture, phase: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const endpoint = try peerEndpoint(init, path, saved.case);
    const http_route: HttpWorker.Route = .{ .endpoint = endpoint, .revision = 1, .scope = httpScope(saved.case) };
    const rpc_route: RpcWorker.Route = .{
        .endpoint = .{ .host = endpoint.host, .address = endpoint.address, .port = endpoint.port, .tls = false },
        .revision = 1,
        .scope = .{ .method = "/proof.Service/Read", .shape = .unary, .descriptor_digest = @splat(41) },
    };
    var rpc_capture = http_capture;
    rpc_capture.id += 1;
    rpc_capture.protocol = RpcWorker.rpc.protocol_format;
    const anchors: RpcWorker.rpc.transport.Trust = .{};
    rpc_capture.endpoint = try rpc_route.endpointDigest(&anchors);
    rpc_capture.policy = try rpc_route.policyDigest();
    var captures = [2]Capture{ http_capture, rpc_capture };
    const request = httpRequest(saved.case, 1024);
    const req: RpcWorker.rpc.Request = .{ .method = rpc_route.scope.method, .shape = .unary, .descriptor_digest = rpc_route.scope.descriptor_digest };
    if (std.mem.eql(u8, phase, "proposal")) {
        const h = c.DirectHostValues;
        const a = arena.allocator();
        const Binary = c.DirectTableProtocol.Binary;
        var http_bytes: [HttpWorker.http.Request.maximum_head_bytes]u8 = undefined;
        var http_writer: std.Io.Writer = .fixed(&http_bytes);
        try request.provenance(&http_writer);
        var rpc_bytes: [RpcWorker.rpc.Request.maximum_bytes]u8 = undefined;
        return save(init, try std.fmt.allocPrint(a, "{s}.proposals", .{path}), .{
            .http = .{ .capture = try h.foreign(Capture, a, http_capture), .route = try h.foreign(HttpWorker.Route, a, http_route), .metadata = try Binary.encode(a, http_writer.buffered()), .data = try Binary.encode(a, "abc") },
            .grpc = .{ .capture = try h.foreign(Capture, a, rpc_capture), .route = try h.foreign(RpcWorker.Route, a, rpc_route), .metadata = try Binary.encode(a, try req.provenance(&rpc_bytes)), .data = try Binary.encode(a, "GRB") },
        });
    }
    if (std.mem.eql(u8, phase, "refuse")) {
        for (captures) |capture| try capture.create(&arena, client);
        try t.expectError(error.ExchangePreparationRefused, HttpWorker.prepareDeclaredMember(&arena, client, http_capture, http_route, null, request, "abc", 0));
        try t.expectError(error.ExchangePreparationRefused, HttpWorker.prepareDeclaredMember(&arena, client, http_capture, http_route, null, request, "abc", 0));
        try t.expectError(error.ExchangeMemberConflict, HttpWorker.prepareDeclaredMember(&arena, client, http_capture, http_route, null, request, "xxxx", 0));
        try t.expectError(error.ExchangePreparationRefused, RpcWorker.prepareDeclaredMember(&arena, client, rpc_capture, rpc_route, null, req, "GRB", 0));
        try t.expectError(error.InvalidExchangePhase, http_capture.abandon(&arena, client));
        try t.expectError(error.ExchangeStillHeld, rpc_capture.retire(&arena, client));
        return;
    }
    for (captures, 0..) |capture, index| {
        const failure = (try capture.preparationFailure(&arena, client)) orelse return error.MissingPreparationFailure;
        try t.expectEqualDeep(capture.input, failure.input);
        try t.expectEqualDeep(try capture.digest(), failure.declaration);
        if (index == 0) {
            const detail = failure.validation.http;
            try t.expectEqualStrings("request.body_bytes", detail.field[0..detail.field_len]);
            try t.expectEqualStrings("InvalidHttpRequest", detail.cause[0..detail.cause_len]);
            try t.expectEqual(@as(u64, 1024), detail.expected_number);
            try t.expectEqual(@as(u64, 3), detail.actual_number);
        } else {
            const detail = failure.validation.grpc;
            try t.expectEqualStrings("request.batch.bytes", detail.field[0..detail.field_len]);
            try t.expectEqualStrings("InvalidGrpcBatch", detail.cause[0..detail.cause_len]);
            try t.expectEqual(@as(u64, 3), detail.actual_number);
        }
    }
    if (std.mem.eql(u8, phase, "complete")) {
        const BodyWithRefusal = struct {
            fn handle(raw: *anyopaque, turn: *s.Turn) !void {
                const pair: *[2]Capture = @ptrCast(@alignCast(raw));
                for (pair) |capture| {
                    const refusal = try capture.completePreparation(turn);
                    try t.expectEqualDeep(turn.source, refusal.input);
                }
                try turn.put("handled", "not_dispatched");
            }
        };
        var runner = try Runner.init(init.gpa, client, saved.actor, saved.activation);
        defer runner.deinit();
        try t.expectEqual(Runner.Result.committed, try advanceComplete(&runner, .{ .context = &captures, .run = BodyWithRefusal.handle }));
        return;
    }
    const retire = std.mem.eql(u8, phase, "retire");
    if (!retire and !std.mem.eql(u8, phase, "verify")) return error.InvalidPhase;
    for (captures) |capture| {
        const seen = try Capture.inspectOutcome(&arena, client, saved.actor.pid, saved.actor.state, capture.id, try capture.digest());
        try t.expectEqual(Capture.Disposition.not_dispatched, seen.disposition.?);
        try t.expectEqual(if (retire) Capture.Phase.refused else Capture.Phase.retired, seen.phase);
        try t.expect(seen.native == null and seen.coverage.members == 0 and !seen.caller_held);
        if (retire) try capture.retire(&arena, client);
    }
    const outbox = (try Queue.apply(&arena, client, .{ .inspect = .{ .target = saved.actor.outbox, .offset = null } })).inspection;
    try t.expectEqual(@as(u64, 0), outbox.cut.next);
    const inbox = (try Queue.apply(&arena, client, .{ .inspect = .{ .target = saved.actor.inbox, .offset = 0 } })).inspection;
    try t.expectEqual(@as(u64, 1), inbox.terminal);
    const effects = try client.authority.query(.{ .realm = client.connection.scope.realm, .principal = client.connection.principal, .kind = .{ .effects = .{ .pid = saved.actor.pid } } }, client.key);
    try t.expect(effects.body.effects.entries[0] == null);
    try t.expectEqualStrings("not_dispatched", (try KV.apply(&arena, client, .{ .get = .{ .object = saved.actor.state.object, .key = "handled" } })).value.value.?.value.atom.bytes);
}
fn exerciseCapture(init: std.process.Init, client: c.DirectTableClient, admin: anytype, role: u64, saved: Saved, path: []const u8, phase: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const config = try std.fmt.allocPrint(arena.allocator(), "{s}.config", .{path});
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, config, arena.allocator(), .limited(8192));
    var capture = (try p.Json.parseFromSliceOwned(Capture, arena.allocator(), bytes)).value;
    try capture.validate();
    if (saved.case == .preparation) return exercisePreparation(init, client, saved, path, capture, phase);
    if (saved.case == .http_followups) return exerciseHttpFollowup(init, client, saved, path, capture, phase);
    if (std.mem.eql(u8, phase, "httpcheckpoint")) {
        const inspected = try Capture.inspectOutcome(&arena, client, capture.pid, capture.state, capture.id, try capture.digest());
        var cursor = try capture.open(&arena, client);
        var body_bytes: usize = 0;
        while (true) {
            const part = try (try capture.buffer(&arena, client, cursor)).disclose(capture, &arena, client, &cursor);
            if (part == .end) break;
            if (part.member.evidence.kind == @backingInt(HttpWorker.http.Kind.response_body)) body_bytes += part.member.bytes.len;
        }
        return save(init, try std.fmt.allocPrint(arena.allocator(), "{s}.checkpoint", .{path}), .{
            .body_bytes = body_bytes,
            .phase = inspected.phase,
            .disposition = inspected.disposition,
            .failure = inspected.failure,
            .coverage = inspected.coverage,
            .native = inspected.native.?.id,
        });
    }
    if (std.mem.eql(u8, phase, "retirecaller") or std.mem.eql(u8, phase, "retiredcaller")) {
        const record = try std.fmt.allocPrint(arena.allocator(), "{s}.replacement", .{path});
        try t.expectEqual(saved.actor.pid, capture.pid);
        if (std.mem.eql(u8, phase, "retirecaller")) {
            _ = try admin.submit(.{ .terminate = saved.actor.pid });
            const next = try admin.submit(.{ .spawn = .{} });
            try t.expect(next != saved.actor.pid);
            return save(init, record, next);
        }
        const bytes_pid = try std.Io.Dir.cwd().readFileAlloc(init.io, record, arena.allocator(), .limited(64));
        const successor_pid = (try p.Json.parseFromSliceOwned(u64, arena.allocator(), bytes_pid)).value;
        const root_key = try p.Ed25519.KeyPair.generateDeterministic(@splat(17));
        const prior = (try client.authority.query(.{ .realm = 42, .principal = 0, .kind = .{ .process = saved.actor.pid } }, root_key)).body.process.process;
        const other = (try client.authority.query(.{ .realm = 42, .principal = 0, .kind = .{ .process = successor_pid } }, root_key)).body.process.process;
        try t.expect(prior.lifecycle == .terminated and other.admitted == 0);
        const progress = try capture.inspect(&arena, client);
        try t.expect(progress.disposition == .observed and progress.caller_held);
        const notification = try capture.notifyCaller(&arena, client);
        try t.expectEqualDeep(saved.actor.inbox, notification.append.target);
        return;
    }
    if (std.mem.eql(u8, phase, "proposal")) {
        const h = c.DirectHostValues;
        const a = arena.allocator();
        const output = try std.fmt.allocPrint(a, "{s}.proposal", .{path});
        if (saved.case == .rpc) {
            var route = try rpcRoute(init, path);
            var anchors = try route.trust(a, init.io);
            defer anchors.deinit(a);
            if (route.retry_policy != null) {
                const child = try followupCapture(capture, 1);
                try save(init, try std.fmt.allocPrint(a, "{s}.child", .{path}), try h.foreign(Capture, a, child));
            }
            const metadata = try rpcFile(init, path, "metadata", 8192);
            route.endpoint.ca_file = null;
            return save(init, output, .{
                .capture = try h.foreign(Capture, a, capture),
                .trust_digest = try h.foreign(?[32]u8, a, if (route.endpoint.tls) anchors.digest() else null),
                .request = .{ .grpc = .{ .route = try h.foreign(RpcWorker.Route, a, route), .metadata = try c.DirectTableProtocol.Binary.encode(a, metadata), .batch = try c.DirectTableProtocol.Binary.encode(a, try rpcFile(init, path, "batch", RpcWorker.rpc.Batch.maximum_bytes)) } },
            });
        }
        if (saved.case == .http_success) {
            var endpoint = try peerEndpoint(init, path, saved.case);
            var anchors = try HttpWorker.http.Transport.Trust.load(a, init.io, endpoint.ca_file.?);
            defer anchors.deinit(a);
            endpoint.ca_file = null;
            const scope = httpScope(saved.case);
            const route: HttpWorker.Route = .{ .endpoint = endpoint, .revision = 1, .scope = scope, .credentials = httpCredentials(saved.case) };
            const request = httpRequest(saved.case, large_value.len);
            var metadata: [HttpWorker.http.Request.maximum_head_bytes]u8 = undefined;
            var writer: std.Io.Writer = .fixed(&metadata);
            try request.provenance(&writer);
            return save(init, output, .{
                .capture = try h.foreign(Capture, a, capture),
                .trust_digest = try h.foreign(?[32]u8, a, anchors.digest()),
                .request = .{ .http = .{ .route = try h.foreign(HttpWorker.Route, a, route), .metadata = try c.DirectTableProtocol.Binary.encode(a, writer.buffered()), .body = try c.DirectTableProtocol.Binary.encode(a, &large_value) } },
            });
        }
        return error.InvalidExchangeRecord;
    }
    if (std.mem.eql(u8, phase, "stage")) {
        try capture.create(&arena, client);
        if (saved.case == .capture) {
            try capture.configureAttempts(&arena, client, 4);
            try capture.configureAttempts(&arena, client, 4);
            try t.expectError(error.ExchangePolicyChanged, capture.configureAttempts(&arena, client, 5));
            try t.expectError(error.UnsettledExchange, capture.followup(&arena, client, try followupCapture(capture, 1), decision(.retry)));
        }
        if (saved.case == .flight) {
            const route = try rpcRoute(init, path);
            var descriptor = try RpcWorker.rpc.transport.Descriptor.parse(init.gpa, try rpcFile(init, path, "descriptor", 65536));
            defer descriptor.deinit();
            var message: [16384]u8 = undefined;
            const call = try TxFlight.flight.get(&descriptor, "finite-int64", &.{.{ .name = "authorization", .value = .{ .secret = .{ .binding = "peer", .version = 1 } } }}, &message);
            for (0..capture.limits.segments) |i| {
                _ = arena.reset(.retain_capacity);
                if (try TxFlight.prepareMember(&arena, init.io, client, capture, route, call, @intCast(i))) return;
            }
            return error.MissingRpcRequestMember;
        }
        if (saved.case == .rpc) {
            const route = try rpcRoute(init, path);
            if (route.retry_policy != null) try capture.configureAttempts(&arena, client, 2);
            var req = try RpcWorker.rpc.Request.parse(init.gpa, try rpcFile(init, path, "metadata", 8192));
            defer req.deinit();
            const batch = try rpcFile(init, path, "batch", RpcWorker.rpc.Batch.maximum_bytes);
            var ordinal: u32 = 0;
            while (ordinal < capture.limits.segments) : (ordinal += 1) {
                _ = arena.reset(.retain_capacity);
                if (try RpcWorker.prepareMember(&arena, init.io, client, capture, route, req.request, batch, ordinal)) return;
            }
            return error.MissingRpcRequestMember;
        }
        if (saved.case != .capture) {
            const endpoint = try peerEndpoint(init, path, saved.case);
            const scope = httpScope(saved.case);
            const body: []const u8 = if (saved.case == .source_http) "" else &large_value;
            const request = httpRequest(saved.case, body.len);
            const route: HttpWorker.Route = .{ .endpoint = endpoint, .revision = 1, .scope = scope, .credentials = httpCredentials(saved.case) };
            for (0..3) |ordinal| {
                try t.expectEqual(ordinal == 2, try HttpWorker.prepareMember(&arena, init.io, client, capture, route, request, body, @intCast(ordinal)));
            }
            return;
        }
        try capture.stage(&arena, client, 0, 1, &large_value);
        try t.expectError(error.ExchangeMemberConflict, capture.stage(&arena, client, 0, 1, "changed"));
        return;
    }
    if (std.mem.eql(u8, phase, "freeze")) {
        try capture.publishMember(&arena, client);
        if (saved.case == .capture) {
            try capture.stage(&arena, client, 0, 1, &large_value);
            try t.expectError(error.ExchangeMemberConflict, capture.stage(&arena, client, 0, 1, "changed"));
            try capture.stage(&arena, client, 1, 2, "");
            try capture.publishMember(&arena, client);
        }
        const BodyWithCapture = struct {
            fn handle(context: *anyopaque, turn: *s.Turn) !void {
                const current: *Capture = @ptrCast(@alignCast(context));
                for ([_][]const u8{ "one", "two", "three", "four", "five" }) |key| try turn.put(key, &large_value);
                try current.freezeRequest(turn);
                try turn.journal("capture request");
            }
        };
        var runner = try Runner.init(init.gpa, client, saved.actor, saved.activation);
        defer runner.deinit();
        try t.expectEqual(Runner.Result.committed, try advanceComplete(&runner, .{ .context = &capture, .run = BodyWithCapture.handle }));
        return;
    }
    const directory: s.EffectDirectory = .{ .control = saved.actor.control, .outbox = saved.actor.outbox };
    if (std.mem.eql(u8, phase, "attach")) {
        const digest = try saved.actor.digest(arena.allocator());
        const claim: p.StreamQueue.Claim = .{ .target = saved.actor.outbox, .operation = Actor.operation(client.connection, digest, 1, "worker-claim", 0), .maximum = 1, .lease_ms = if (saved.case == .capture) 500 else saved.actor.lease_ms, .predicate = null };
        const selection = (try Queue.apply(&arena, client, .{ .mutate = .{ .work = .{ .claim = claim } } })).operation.?.claim;
        const page = (try Queue.apply(&arena, client, .{ .page = .{ .cursor = .{ .receipt = selection, .next = 0 }, .limits = .{ .rows = 1, .encoded_bytes = 32768 } } })).page;
        try t.expectEqual(@as(usize, 1), page.rows.len);
        const caps = try client.authority.query(.{ .realm = 42, .principal = client.connection.principal, .kind = .{ .process = saved.actor.pid } }, client.key);
        const admission = try s.Effect.prepare(saved.actor, page, 0, saved.activation.generation, caps.principal_sequence + 1, client.key);
        const key = try directory.register(&arena, client, .{ .saved = admission, .ack = .{ .lease = page.rows[0].lease.original, .operation = Actor.operation(client.connection, digest, 1, "worker-ack", 0), .action = .ack } });
        try capture.attach(&arena, client, directory, client, key);
        if (saved.case != .capture) _ = try directory.acknowledge(&arena, client, key);
        const release: p.QueueRead.Release = .{ .claim = selection, .operation = Actor.operation(client.connection, digest, 1, "worker-release", 0) };
        const released = (try Queue.apply(&arena, client, .{ .mutate = .{ .work = .{ .release = release } } })).operation.?.release;
        try released.requireRelease(release);
        try t.expectEqualDeep(capture, try Capture.discover(&arena, client, directory, key));
        try capture.attach(&arena, client, directory, client, key);
        if (saved.case == .capture) {
            try t.expect((try capture.authorize(&arena, client)) != null);
        } else if (saved.case == .rpc or saved.case == .flight) {
            const route = try rpcRoute(init, path);
            const files = [_]RpcWorker.File{.{ .binding = "peer", .version = 1, .path = try std.fmt.allocPrint(arena.allocator(), "{s}.credential", .{path}) }};
            const config_rpc: RpcWorker.Config = .{ .definition = p.Growth.current_definition, .url = client.authority.url, .seed_file = try std.fmt.allocPrint(arena.allocator(), "{s}.seed", .{path}), .binding = .{ .connection = client.connection, .source = key, .directory = directory, .route = route }, .files = &files };
            try save(init, try std.fmt.allocPrint(arena.allocator(), "{s}.worker", .{path}), config_rpc);
        } else {
            const files: []const HttpWorker.http.Credentials.File = if (saved.case == .http_success) &.{.{ .binding = "peer", .version = 1, .header = "Authorization", .file = try std.fmt.allocPrint(arena.allocator(), "{s}.credential", .{path}) }} else &.{};
            const worker_config: HttpWorker.Config = .{ .definition = p.Growth.current_definition, .url = client.authority.url, .seed_file = try std.fmt.allocPrint(arena.allocator(), "{s}.seed", .{path}), .binding = .{ .connection = client.connection, .source = key, .directory = directory, .endpoint = try peerEndpoint(init, path, saved.case), .endpoint_revision = 1, .scope = httpScope(saved.case), .credentials = httpCredentials(saved.case), .files = files } };
            try save(init, try std.fmt.allocPrint(arena.allocator(), "{s}.worker", .{path}), worker_config);
        }
        return;
    }
    if (std.mem.eql(u8, phase, "redelivery")) {
        const key = (try directory.pageAt(&arena, client, 0)).keys[0].?;
        const entry = (try directory.lookup(&arena, client, key)).?;
        const first = entry.original.ack;
        const digest = try saved.actor.digest(arena.allocator());
        for (0..120) |_| {
            const sample = (try Queue.apply(&arena, client, .{ .current_time = saved.actor.outbox })).current_time;
            if (sample.time.earliest_ms >= first.lease.expires_ms) break;
            try init.io.sleep(.fromMilliseconds(250), .awake);
        } else return error.QueueLeaseDidNotExpire;
        if (directory.acknowledge(&arena, client, key)) |_| return error.ExpiredLeaseAcknowledged else |err| {
            if (err != error.QueueLeaseExpired and err != error.QueueLeaseFenced) return err;
        }
        // Reclamation walks every prior case's durable queues. Wait on the
        // original nonempty claim while that owner advances its bounded sweep.
        const reclaim: p.StreamQueue.Claim = .{ .target = saved.actor.outbox, .operation = Actor.operation(client.connection, digest, 1, "redelivered-claim", 0), .maximum = 1, .lease_ms = saved.actor.lease_ms, .predicate = null };
        const started = std.Io.Clock.awake.now(init.io);
        const selection = while (started.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds() < 120_000) {
            _ = arena.reset(.retain_capacity);
            const observed = try Queue.apply(&arena, client, .{ .wait = .{ .claim = reclaim, .milliseconds = c.client.WaitHint.max_ms } });
            switch (observed) {
                .timed_out => continue,
                .operation => |accepted| {
                    const result = accepted orelse return error.QueueRowDidNotRedeliver;
                    if (result != .claim or result.claim.rows != 1) return error.InvalidQueueResponse;
                    break result.claim;
                },
                else => return error.InvalidQueueResponse,
            }
        } else return error.QueueRowDidNotRedeliver;
        const cursor: p.QueueRead.Cursor = .{ .receipt = selection, .next = 0 };
        const page = (try Queue.apply(&arena, client, .{ .page = .{ .cursor = cursor, .limits = .{ .rows = 1, .encoded_bytes = 32768 } } })).page;
        try t.expectEqual(@as(usize, 1), page.rows.len);
        const ack: p.StreamQueue.Settlement = .{ .lease = page.rows[0].lease.original, .operation = Actor.operation(client.connection, digest, 1, "redelivered-ack", 0), .action = .ack };
        try t.expect(ack.lease.epoch > first.lease.epoch);
        var forged = ack;
        forged.lease.epoch += 1;
        try t.expectError(error.InvalidEffectSource, directory.recordRedelivery(&arena, client, key, cursor, forged));
        try directory.recordRedelivery(&arena, client, key, cursor, ack);
        try t.expectError(error.InvalidEffectSource, directory.acknowledgeRedelivery(&arena, client, key, first));
        _ = try directory.acknowledgeRedelivery(&arena, client, key, ack);
        return;
    }
    if (std.mem.eql(u8, phase, "flightverify")) {
        const arrow = TxFlight.flight.flight.query.fuze.arrow;
        var replay = try TxFlight.open(&arena, capture, client);
        const workspace = try init.gpa.alloc(u8, 8 * 1024 * 1024 + 65536);
        defer init.gpa.free(workspace);
        var rows: u32 = 0;
        var batches: u32 = 0;
        var complete = false;
        while (try replay.next(&arena, workspace, client)) |event| switch (event) {
            .schema => try t.expectEqual(@as(u32, 0), rows),
            .batch => |captured| {
                var memory: std.heap.FixedBufferAllocator = .init(workspace);
                var input: std.Io.Reader = .fixed(captured.ipc);
                var reader = arrow.IpcStreamReader(*std.Io.Reader).init(memory.allocator(), &input);
                defer reader.deinit();
                const schema = try reader.readSchema();
                try t.expectEqual(@as(usize, 2), schema.fields.len);
                try t.expectEqualStrings("id", schema.fields[0].name);
                try t.expectEqualStrings("value", schema.fields[1].name);
                try t.expect(!schema.fields[0].nullable and schema.fields[1].nullable);
                var batch = (try reader.nextRecordBatch()).?;
                defer batch.deinit();
                try t.expectEqual(captured.rows, batch.numRows());
                const ids: arrow.Int64Array = .{ .data = batch.column(0).data() };
                const values: arrow.Int64Array = .{ .data = batch.column(1).data() };
                for (0..batch.numRows()) |i| {
                    try t.expectEqual(@as(i64, rows), try ids.value(i));
                    try t.expectEqual(rows % 5 == 0, values.data.isNull(i));
                    if (rows % 5 != 0) try t.expectEqual(@as(i64, 9007199254740993) + rows, try values.value(i));
                    rows += 1;
                }
                batches += 1;
            },
            .complete => |terminal| {
                try t.expect(!complete and terminal.status == 0);
                complete = true;
            },
        };
        try t.expect(complete and rows == 41 and batches == 6);
        return;
    }
    if (std.mem.eql(u8, phase, "rpcretry") or std.mem.eql(u8, phase, "rpcretryfinish")) {
        const child = try followupCapture(capture, 1);
        const outbox = try Capture.Outbox.init(arena.allocator(), saved.actor);
        const first = std.mem.eql(u8, phase, "rpcretry");
        if (first) {
            const route = try rpcRoute(init, path);
            var trust = try route.trust(init.gpa, init.io);
            defer trust.deinit(init.gpa);
            const digest = trust.digest();
            var req = try RpcWorker.rpc.Request.parse(init.gpa, try rpcFile(init, path, "metadata", 8192));
            defer req.deinit();
            const batch = try rpcFile(init, path, "batch", RpcWorker.rpc.Batch.maximum_bytes);
            try t.expectError(error.GrpcFollowupNotGranted, RpcWorker.followup(&arena, client, capture, child, .cancel, route, digest, req.request, batch));
            const changed = try arena.allocator().dupe(u8, batch);
            changed[changed.len - 1] ^= 1;
            try t.expectError(error.GrpcFollowupChanged, RpcWorker.followup(&arena, client, capture, child, .retry, route, digest, req.request, changed));
            const link = try RpcWorker.followup(&arena, client, capture, child, .retry, route, digest, req.request, batch);
            try t.expectEqualDeep(link, try RpcWorker.followup(&arena, client, capture, child, .retry, route, digest, req.request, batch));
            try t.expectEqualDeep(capture.input, link.root_input);
            try t.expectEqual(@as(u32, 2), link.ordinal);
            try t.expectError(error.ExchangeMemberConflict, RpcWorker.prepareDeclaredMember(&arena, client, child, route, digest, req.request, changed, 0));
            for (0..child.limits.segments) |n| {
                if (try RpcWorker.prepareDeclaredMember(&arena, client, child, route, digest, req.request, batch, @intCast(n))) break;
            } else return error.MissingRpcRequestMember;
        } else {
            const previous = try capture.observed(&arena, client, client);
            const repeated = try child.observed(&arena, client, client);
            try t.expect(previous.effect != repeated.effect);
            try t.expectEqualDeep(previous.terminal, repeated.terminal);
            const active = (try outbox.next(&arena, client, 50)).?;
            try outbox.finish(&arena, client, active);
        }
        const Retry = struct {
            previous: Capture,
            next: ?Capture,
            fn run(raw: *anyopaque, turn: *s.Turn) !void {
                const me: *@This() = @ptrCast(@alignCast(raw));
                try t.expectEqual(.observed, (try me.previous.completeCaller(turn)).disposition);
                if (me.next) |next| try next.freezeRequest(turn);
            }
        };
        var step: Retry = .{ .previous = if (first) capture else child, .next = if (first) child else null };
        var runner = try Runner.init(init.gpa, client, saved.actor, saved.activation);
        defer runner.deinit();
        try t.expectEqual(Runner.Result.committed, try advanceComplete(&runner, .{ .context = &step, .run = Retry.run }));
        if (first) {
            const active = (try outbox.next(&arena, client, 50)).?;
            try outbox.acknowledge(&arena, client, active);
            const bytes_config = try rpcFile(init, path, "worker", 65536);
            var worker = (try p.Json.parseFromSliceOwned(RpcWorker.Config, arena.allocator(), bytes_config)).value;
            worker.binding.source = active.source;
            try save(init, try std.fmt.allocPrint(arena.allocator(), "{s}.child-worker", .{path}), worker);
        } else {
            try capture.retire(&arena, client);
            try child.retire(&arena, client);
        }
        return;
    }
    if (std.mem.eql(u8, phase, "rpcunknown")) {
        const progress = try capture.inspect(&arena, client);
        try t.expectEqual(Capture.Disposition.closed_unknown, progress.disposition.?);
        try t.expectError(error.ExchangeStillOpen, RpcWorker.Transcript.open(&arena, client, capture, progress.coverage.chain, .captured));
        return;
    }
    if (std.mem.eql(u8, phase, "rpcverify") or std.mem.eql(u8, phase, "httpverify") or std.mem.eql(u8, phase, "httpverifypublic") or std.mem.eql(u8, phase, "httpverifyexample")) {
        const reference: Capture.Directory.Reference = .{ .state = capture.state, .id = capture.id, .declaration = try capture.digest() };
        const observed = try Capture.inspectOutcome(&arena, client, capture.pid, reference.state, reference.id, reference.declaration);
        try t.expectEqual(capture.id, observed.capture_id);
        try t.expect(observed.native.?.position > 0 and observed.native.?.attempt != null);
        try t.expectEqualDeep(reference.declaration, observed.declaration);
        if (observed.disposition == .observed) {
            try t.expect(observed.native.?.phase == .observed and observed.terminal != null);
        } else {
            try t.expect(observed.native.?.phase == .closed_unknown and observed.failure != null);
        }
        var foreign = reference;
        foreign.declaration[0] ^= 1;
        try t.expectError(error.InvalidExchangeRecord, Capture.inspectOutcome(&arena, client, capture.pid, foreign.state, foreign.id, foreign.declaration));
        const c_host = c.DirectHostValues;
        const selected = .{
            .definition = p.Growth.current_definition,
            .pid = try c_host.foreign(u64, arena.allocator(), capture.pid),
            .state = .{ .exact = try c_host.foreign(p.DataLifecycle.Definition, arena.allocator(), reference.state) },
            .capture_id = try c_host.foreign(u64, arena.allocator(), reference.id),
            .expected = try c_host.foreign([32]u8, arena.allocator(), reference.declaration),
        };
        try save(init, try std.fmt.allocPrint(arena.allocator(), "{s}.inspection", .{path}), selected);
    }
    const http_reference = std.mem.eql(u8, phase, "httpreplay");
    if (http_reference or std.mem.eql(u8, phase, "rpcverify")) {
        const cursor = try capture.open(&arena, client);
        try t.expectEqual(Capture.Disposition.observed, cursor.disposition.?);
        const a = arena.allocator();
        var viewer = client.connection;
        viewer.principal = 7422;
        viewer.role = null;
        try save(init, try std.fmt.allocPrint(a, "{s}.replay", .{path}), .{
            .connection = try c.DirectHostValues.foreign(c.DirectTableProtocol.Connection, a, viewer),
            .capture = try c.DirectHostValues.foreign(Capture, a, capture),
            .chain = try c.DirectHostValues.foreign([32]u8, a, cursor.basis.chain),
        });
        if (http_reference) return;
        var replay = try RpcWorker.Transcript.open(&arena, client, capture, cursor.basis.chain, .captured);
        const expected = try rpcFile(init, path, "expected", RpcWorker.rpc.Batch.maximum_bytes);
        const sha = try rpcFile(init, path, "secret-sha256", 32);
        const status = try std.fmt.parseInt(u32, try rpcFile(init, path, "status", 2), 10);
        var offset: usize = 0;
        var messages: u32 = 0;
        var remaining: usize = 0;
        var trailer = false;
        while (true) {
            _ = arena.reset(.retain_capacity);
            const part = try replay.next(&arena, client);
            if (part == .complete) {
                try t.expect(trailer and remaining == 0 and offset == expected.len);
                try t.expectEqual(messages, part.complete.terminal.received_messages);
                try t.expectEqual(status, part.complete.terminal.status);
                try t.expectError(error.ExchangeReplayComplete, replay.next(&arena, client));
                return;
            }
            // A redacted metadata value may never be materialized by replay.
            if (part.member.bytes.len >= 32) for (0..part.member.bytes.len - 31) |i| {
                var digest: [32]u8 = undefined;
                std.crypto.hash.sha2.Sha256.hash(part.member.bytes[i..][0..32], &digest, .{});
                try t.expect(!std.mem.eql(u8, sha, &digest));
            };
            switch (part.member.kind) {
                .response_message => {
                    try t.expect(remaining == 0 and expected.len - offset >= 4);
                    const header = try RpcWorker.rpc.exchange.codec.decode(RpcWorker.rpc.Capture.Message, try p.Value.init(part.member.bytes));
                    remaining = std.mem.readInt(u32, expected[offset..][0..4], .little);
                    offset += 4;
                    try t.expectEqual(messages, header.index);
                    try t.expectEqual(remaining, header.length);
                    messages += 1;
                },
                .response_body => {
                    try t.expect(part.member.bytes.len <= remaining and part.member.bytes.len <= expected.len - offset);
                    try t.expectEqualSlices(u8, expected[offset..][0..part.member.bytes.len], part.member.bytes);
                    remaining -= part.member.bytes.len;
                    offset += part.member.bytes.len;
                },
                .trailers => {
                    const block = try RpcWorker.rpc.Metadata.decode(part.member.bytes, true);
                    try t.expectEqual(@as(?u32, status), block.status);
                    for (block.entries()) |field| {
                        if (std.mem.eql(u8, field.name, "x-replay")) {
                            try t.expectEqualStrings("exact", field.value);
                            trailer = true;
                        }
                    }
                },
                else => {},
            }
        }
    }
    const example_http = std.mem.eql(u8, phase, "httpverifyexample");
    const public_http = example_http or std.mem.eql(u8, phase, "httpverifypublic");
    if (public_http or std.mem.eql(u8, phase, "httpverify")) {
        const ok = saved.case == .http_success or saved.case == .http_outbox or saved.case == .http_other_outbox or saved.case == .http_sealed or saved.case == .http_observed;
        const expected: Capture.Disposition = if (ok) .observed else .closed_unknown;
        const original = (try directory.pageAt(&arena, client, 0)).keys[0].?;
        const effect = try directory.resolve(&arena, client, original);
        try t.expect(effect.attempt != null and effect.executor == capture.writer);
        if (ok) {
            const verified = try capture.observed(&arena, client, client);
            try t.expectEqual(effect.id, verified.effect);
            try t.expectEqual(effect.attempt.?, verified.attempt);
            try t.expectEqualDeep(effect.source.?, verified.source);
            try t.expectEqual(@as(u32, 200), verified.terminal.code);
        } else {
            try t.expect(effect.phase == .closed_unknown);
            try t.expectError(error.ExchangeStillOpen, capture.observed(&arena, client, client));
        }
        var cursor = try capture.open(&arena, client);
        var returned: usize = 0;
        while (true) {
            _ = arena.reset(.retain_capacity);
            const part = try (try capture.buffer(&arena, client, cursor)).disclose(capture, &arena, client, &cursor);
            if (part == .end) {
                try t.expectEqual(expected, part.end.disposition.?);
                if (ok) try t.expectEqual(@as(u32, 200), part.end.terminal.?.code) else try t.expect(part.end.terminal == null);
                break;
            }
            if (part.member.evidence.kind == @backingInt(HttpWorker.http.Kind.response_body)) {
                for (part.member.bytes) |byte| {
                    try t.expectEqual(@as(u8, @intCast((returned * 7 + 11) % 256)), byte);
                    returned += 1;
                }
            }
        }
        try t.expectEqual(@as(usize, if (ok) 8193 else if (saved.case == .http_partial) 4096 else 0), returned);
        if (example_http) {
            const key = try std.fmt.allocPrint(arena.allocator(), "exchange-result-{d}", .{capture.id});
            const row = try s.ControlKV.read(saved.actor.state, &arena, client, key);
            const recorded = (try p.Json.parseFromSliceOwned(Capture.Outcome, arena.allocator(), row.bytes orelse return error.MissingExchangeOutcome)).value;
            try t.expectEqualDeep(try capture.digest(), recorded.capture);
            try t.expectEqual(effect.id, recorded.effect.?);
            try t.expectEqual(effect.attempt.?, recorded.attempt.?);
            try t.expectEqualDeep(cursor.basis, recorded.coverage);
        } else {
            for ([_][]const u8{ "one", "two", "three", "four", "five" }) |key| {
                const value_row = try s.ControlKV.read(saved.actor.state, &arena, client, key);
                try t.expectEqualSlices(u8, &large_value, value_row.bytes.?);
            }
        }
        const CompleteHttp = struct {
            cap: Capture,
            expected: Capture.Disposition,
            case: Case,
            fn run(raw: *anyopaque, turn: *s.Turn) !void {
                const me: *@This() = @ptrCast(@alignCast(raw));
                const observed = me.cap.completeCaller(turn) catch |err| {
                    std.debug.print("HTTP caller {d} completion failed: {s}\n", .{ me.cap.pid, @errorName(err) });
                    return err;
                };
                try t.expectEqual(me.expected, observed.disposition);
                if (me.case == .http_partial or me.case == .http_failure) {
                    const failure = observed.failure orelse return error.MissingExchangeFailure;
                    try t.expectEqualDeep(observed.coverage, failure.prefix);
                    if (me.case == .http_partial) {
                        try t.expectEqual(HttpWorker.http.exchange.Failure.Reason.recovered_incomplete, failure.cause.reason);
                    } else {
                        try t.expectEqual(HttpWorker.http.exchange.Failure.Reason.transport_failure, failure.cause.reason);
                        try t.expect(failure.cause.cause().len > 0);
                    }
                }
                try turn.put("http-result", @tagName(observed.disposition));
            }
        };
        if (!public_http) {
            var completion: CompleteHttp = .{ .cap = capture, .expected = expected, .case = saved.case };
            var runner = try Runner.init(init.gpa, client, saved.actor, saved.activation);
            defer runner.deinit();
            try t.expectEqual(Runner.Result.committed, try advanceComplete(&runner, .{ .context = &completion, .run = CompleteHttp.run }));
        }
        if (!example_http) try t.expectEqualStrings(@tagName(expected), (try s.ControlKV.read(saved.actor.state, &arena, client, "http-result")).bytes.?);
        const inputs: u64 = if (example_http and saved.actor.protocol == .envelope) 3 else 2;
        try t.expectEqual(inputs, (try Queue.apply(&arena, client, .{ .observe = saved.actor.inbox })).cut.next);
        return;
    }
    if (std.mem.eql(u8, phase, "response")) {
        const key = (try directory.pageAt(&arena, client, 0)).keys[0].?;
        const admission = (try directory.lookup(&arena, client, key)).?;
        try t.expectEqualDeep(admission.redelivery.?, (try directory.acknowledgeRedelivery(&arena, client, key, admission.redelivery.?)).settlement);
        try t.expectEqual(admission.effect.?, (try directory.resolve(&arena, client, key)).id);
        try t.expect(try capture.authorize(&arena, client) == null);
        for (2..12) |i| {
            _ = arena.reset(.retain_capacity);
            const ordinal: u32 = @intCast(i);
            try capture.stage(&arena, client, ordinal, 5, &sequenceValue(i));
            try capture.publishMember(&arena, client);
        }
        try t.expectError(error.InvalidExchangePhase, capture.seal(&arena, client, .{ .ordinal = 12, .kind = 9, .code = 200 }));
        try capture.stage(&arena, client, 12, 9, "terminal");
        return;
    }
    if (std.mem.eql(u8, phase, "seal")) {
        try capture.publishMember(&arena, client);
        try capture.seal(&arena, client, .{ .ordinal = 12, .kind = 9, .code = 200 });
        return;
    }
    const holder: Capture.Holder = .{ .token = 7, .principal = client.connection.principal, .purpose = .source, .object = saved.actor.table };
    var descendant = holder;
    descendant.token += 1;
    descendant.purpose = .descendant;
    if (std.mem.eql(u8, phase, "observe")) {
        try t.expectEqual(Capture.Disposition.observed, try capture.settle(&arena, client));
        const basis = try capture.hold(&arena, client, client, holder, false);
        try t.expectEqual(@as(u32, 13), basis.members);
        try t.expectEqualDeep(basis, try capture.hold(&arena, client, client, descendant, false));
        try t.expectEqualDeep(basis, try capture.hold(&arena, client, client, holder, false));
        const child = try followupCapture(capture, 1);
        const link = try capture.followup(&arena, client, child, decision(.retry));
        try t.expectEqual(@as(u32, 2), link.ordinal);
        try t.expectEqualDeep(capture.input, link.root_input);
        try t.expectEqualDeep(link, try capture.followup(&arena, client, child, decision(.retry)));
        try t.expectError(error.ExchangeIdentityConflict, capture.followup(&arena, client, child, decision(.redirect)));
        try t.expectError(error.NotRootExchange, child.configureAttempts(&arena, client, 9));
        var expired = child;
        expired.deadline_ms -= 1;
        try t.expectError(error.InvalidExchangeLineage, capture.followup(&arena, client, expired, decision(.cancel)));
        const sibling = try followupCapture(capture, 2);
        try t.expectEqual(@as(u32, 3), (try capture.followup(&arena, client, sibling, decision(.redirect))).ordinal);
        try sibling.abandon(&arena, client);
        try sibling.abandon(&arena, client);
        try sibling.retire(&arena, client);
        try child.stage(&arena, client, 0, 1, "explicit second request");
        try child.publishMember(&arena, client);
        const receipt = try capture.notifyCaller(&arena, client);
        try t.expectEqualDeep(receipt, try capture.notifyCaller(&arena, client));
        try t.expectError(error.ExchangeStillHeld, capture.retire(&arena, client));
        return;
    }
    if (std.mem.eql(u8, phase, "replay")) {
        var cursor = try capture.open(&arena, client);
        for (0..13) |i| {
            _ = arena.reset(.retain_capacity);
            const buffered = try capture.buffer(&arena, client, cursor);
            if (i == 0) try withholdBuffered(&arena, client, admin, role, capture, buffered, &cursor);
            const part = (try buffered.disclose(capture, &arena, client, &cursor)).member;
            try t.expectEqual(@as(u32, @intCast(i)), part.evidence.ordinal);
            try t.expectEqualSlices(u8, switch (i) {
                0 => &large_value,
                1 => "",
                12 => "terminal",
                else => &sequenceValue(i),
            }, part.bytes);
        }
        const terminal = try capture.buffer(&arena, client, cursor);
        try withholdBuffered(&arena, client, admin, role, capture, terminal, &cursor);
        const end = (try terminal.disclose(capture, &arena, client, &cursor)).end;
        try t.expectEqual(Capture.Disposition.observed, end.disposition.?);
        try t.expectEqual(@as(u64, large_value.len + 10 * 128 + 8), end.coverage.bytes);
        try t.expectEqual(@as(u32, 200), end.terminal.?.code);
        const Complete = struct {
            fn run(ctx: *anyopaque, turn: *s.Turn) !void {
                const current: *Capture = @ptrCast(@alignCast(ctx));
                const observed = try current.completeCaller(turn);
                try turn.put("reply", &observed.coverage.chain);
                const child = try followupCapture(current.*, 1);
                try child.freezeRequest(turn);
            }
        };
        var runner = try Runner.init(init.gpa, client, saved.actor, saved.activation);
        defer runner.deinit();
        try t.expectEqual(Runner.Result.committed, try advanceComplete(&runner, .{ .context = &capture, .run = Complete.run }));
        try t.expectError(error.ExchangeStillHeld, capture.retire(&arena, client));
        return;
    }
    if (std.mem.eql(u8, phase, "childauthorize") or std.mem.eql(u8, phase, "childrecover")) {
        const outbox = try Capture.Outbox.init(arena.allocator(), saved.actor);
        const active = (try outbox.next(&arena, client, 50)) orelse return error.MissingExchange;
        const child = try Capture.discover(&arena, client, outbox.directory(), active.source);
        try t.expectEqualDeep(try followupCapture(capture, 1), child);
        try outbox.acknowledge(&arena, client, active);
        if (std.mem.eql(u8, phase, "childauthorize")) {
            try t.expect(try child.authorize(&arena, client) != null);
            return;
        }
        try t.expect(try child.authorize(&arena, client) == null);
        try t.expectEqual(.closed_unknown, try child.settle(&arena, client));
        try t.expectEqual(.closed_unknown, try child.settle(&arena, client));
        const grandchild = try followupCapture(child, 3);
        const link = try child.followup(&arena, client, grandchild, decision(.reconcile));
        try t.expectEqualDeep(capture.input, link.root_input);
        try t.expectEqual(capture.id, link.root);
        try t.expectEqual(child.id, link.parent);
        try t.expectEqual(@as(u32, 4), link.ordinal);
        try t.expectError(error.ExchangeAttemptBudgetExceeded, capture.followup(&arena, client, try followupCapture(capture, 5), decision(.cancel)));
        try outbox.finish(&arena, client, active);
        const CompleteChild = struct {
            fn run(ctx: *anyopaque, turn: *s.Turn) !void {
                const current: *const Capture = @ptrCast(@alignCast(ctx));
                try t.expectEqual(.closed_unknown, (try current.completeCaller(turn)).disposition);
            }
        };
        var runner = try Runner.init(init.gpa, client, saved.actor, saved.activation);
        defer runner.deinit();
        var original = child;
        try t.expectEqual(Runner.Result.committed, try advanceComplete(&runner, .{ .context = &original, .run = CompleteChild.run }));
        try t.expectError(error.ExchangeStillHeld, child.retire(&arena, client));
        return;
    }
    if (std.mem.eql(u8, phase, "cleanup")) {
        _ = try capture.hold(&arena, client, client, holder, true);
        _ = try capture.hold(&arena, client, client, holder, true);
        try t.expectError(error.ExchangeStillHeld, capture.retire(&arena, client));
        try t.expectError(error.ExchangeStillHeld, capture.collect(&arena, client));
        try t.expectError(error.ExchangeDependencyReleased, capture.hold(&arena, client, client, holder, false));
        _ = try capture.hold(&arena, client, client, descendant, true);
        try t.expectError(error.ExchangeStillHeld, capture.retire(&arena, client));
        const child = try followupCapture(capture, 1);
        const grandchild = try followupCapture(child, 3);
        try grandchild.abandon(&arena, client);
        try t.expectError(error.ExchangeAttemptBudgetExceeded, child.followup(&arena, client, try followupCapture(child, 8), decision(.cancel)));
        try capture.retire(&arena, client);
        var done = false;
        for (0..13) |_| {
            _ = arena.reset(.retain_capacity);
            done = try capture.collect(&arena, client);
        }
        try t.expect(done and try capture.collect(&arena, client));
        try t.expectError(error.ExchangeUnavailable, capture.open(&arena, client));
        try child.retire(&arena, client);
        try grandchild.retire(&arena, client);
        try t.expectEqual(@as(u64, 14), (try Stream.apply(&arena, client, .{ .observe = capture.stream })).cut.next);
        return;
    }
    if (std.mem.eql(u8, phase, "directory")) {
        const Emit = struct {
            fn run(_: *anyopaque, turn: *s.Turn) !void {
                try turn.emit("directory entry");
            }
        };
        var runner = try Runner.init(init.gpa, client, saved.actor, saved.activation);
        defer runner.deinit();
        const digest = try saved.actor.digest(arena.allocator());
        for (0..8) |i| {
            _ = arena.reset(.retain_capacity);
            try enqueueEnvelope(&arena, client, saved.actor.inbox, 846001 + i, saved.actor.pid, .{ .kind = .cast, .payload = "emit" });
            try t.expectEqual(Runner.Result.committed, try advanceComplete(&runner, .{ .context = &capture, .run = Emit.run }));
            const claim: p.StreamQueue.Claim = .{ .target = saved.actor.outbox, .operation = Actor.operation(client.connection, digest, i, "directory-claim", 0), .maximum = 1, .lease_ms = saved.actor.lease_ms, .predicate = null };
            const selection = (try Queue.apply(&arena, client, .{ .mutate = .{ .work = .{ .claim = claim } } })).operation.?.claim;
            const page = (try Queue.apply(&arena, client, .{ .page = .{ .cursor = .{ .receipt = selection, .next = 0 }, .limits = .{ .rows = 1, .encoded_bytes = 8192 } } })).page;
            try t.expectEqual(@as(usize, 1), page.rows.len);
            const process = try client.authority.query(.{ .realm = client.connection.scope.realm, .principal = client.connection.principal, .kind = .{ .process = saved.actor.pid } }, client.key);
            const signed = try s.Effect.prepare(saved.actor, page, 0, saved.activation.generation, process.principal_sequence + 1, client.key);
            const key = try directory.register(&arena, client, .{ .saved = signed, .ack = .{ .lease = page.rows[0].lease.original, .operation = Actor.operation(client.connection, digest, i, "directory-ack", 0), .action = .ack } });
            _ = try directory.acknowledge(&arena, client, key);
            const release: p.QueueRead.Release = .{ .claim = selection, .operation = Actor.operation(client.connection, digest, i, "directory-release", 0) };
            try (try Queue.apply(&arena, client, .{ .mutate = .{ .work = .{ .release = release } } })).operation.?.release.requireRelease(release);
        }
        return;
    }
    if (std.mem.eql(u8, phase, "pages")) {
        const first = try directory.pageAt(&arena, client, 0);
        const second = try directory.pageAt(&arena, client, (try first.next()).?);
        try t.expect(try second.next() == null and second.keys[2] == null);
        var keys: [10][32]u8 = undefined;
        for (0..keys.len) |i| {
            _ = arena.reset(.retain_capacity);
            keys[i] = if (i < first.keys.len) first.keys[i].? else second.keys[i - first.keys.len].?;
            for (keys[0..i]) |prior| try t.expect(!std.meta.eql(prior, keys[i]));
            const entry = (try directory.lookup(&arena, client, keys[i])).?;
            try t.expectEqual(@as(u64, i), entry.original.source().offset);
            try t.expectEqual(entry.effect.?, (try directory.resolve(&arena, client, keys[i])).id);
        }
        return;
    }
    return error.InvalidPhase;
}

fn captureReplayAccess(init: std.process.Init, client: c.DirectTableClient, admin: anytype, profile: []const u8, path: []const u8, saved: Saved, phase: []const u8) !void {
    const a = init.arena.allocator();
    const name = try std.fmt.allocPrint(a, "actor_members_{s}", .{@tagName(saved.case)});
    const log = (try c.DirectLogClient.apply(init.arena, client, .{ .lookup = .{ .namespace = 1, .name = name } })).lookup.?;
    const object = log.declaration.properties.authorization;
    const role_file = try std.fmt.allocPrint(a, "{s}.replay-role", .{path});
    if (std.mem.eql(u8, phase, "setup")) {
        const prof = (try std.json.parseFromSlice(ProfileAuthority, a, try std.Io.Dir.cwd().readFileAlloc(init.io, profile, a, .limited(1024 * 1024)), .{ .ignore_unknown_fields = true })).value;
        const viewer_name = try std.fmt.allocPrint(a, "capture-reader-{s}", .{@tagName(saved.case)});
        const viewer = (try admin.change(.{ .create_role = .{ .name = try p.Value.init(viewer_name), .login = true } })).?;
        try grantDataObject(admin, prof.catalog.authority.database, viewer, c.TableAuthority.connect);
        try grantDataObject(admin, prof.catalog.authority.initial_schema_authority, viewer, c.TableAuthority.usage);
        const state = (try KV.apply(init.arena, client, .{ .observe = saved.actor.state.object })).definition;
        try grantDataObject(admin, state.authorization, viewer, c.KVAuthority.inspect | c.KVAuthority.read);
        try grantDataObject(admin, object, viewer, c.LogAuthority.inspect | c.LogAuthority.read);
        const key = try p.Ed25519.KeyPair.generateDeterministic(@splat(47));
        _ = try admin.change(.{ .bind_credential = .{ .principal = 7422, .role = viewer, .public_key = key.public_key.toBytes() } });
        return save(init, role_file, viewer);
    }
    const viewer = (try p.Json.parseFromSliceOwned(u64, a, try std.Io.Dir.cwd().readFileAlloc(init.io, role_file, a, .limited(64)))).value;
    if (std.mem.eql(u8, phase, "revokemembers")) {
        _ = try admin.change(.{ .revoke_privileges = .{ .object = c.TableAuthority.reference(object), .grantee = viewer, .privileges = c.LogAuthority.read } });
    } else try grantDataObject(admin, object, viewer, c.LogAuthority.read);
}

pub fn run(init: std.process.Init, client: c.DirectTableClient, admin: anytype, role: u64, profile: []const u8, command: []const u8) !void {
    if (std.mem.eql(u8, command, "ledger-setup")) return setupLedger(init, client, admin, role, profile);
    if (std.mem.eql(u8, command, "ledger-retire")) {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, try examplePath(init, profile, "ledger-deployment"), init.arena.allocator(), .limited(8192));
        const saved = (try p.Json.parseFromSlice(LedgerDeployment, init.arena.allocator(), bytes)).value;
        if (saved.definition != p.Growth.current_definition or !std.meta.eql(saved.connection, client.connection)) return error.InvalidLedgerBinding;
        _ = try admin.submit(.{ .terminate = saved.pids[0] });
        return;
    }
    if (std.mem.eql(u8, command, "examples-setup")) return setupExamples(init, client, admin, role, profile);
    if (std.mem.eql(u8, command, "examples-observe")) return observeExamples(init, client, profile);
    if (std.mem.eql(u8, command, "calls")) return exerciseCalls(init, client, admin, role);
    if (std.mem.eql(u8, command, "pool-create")) return exercisePool(init, client, admin, role, profile);
    if (std.mem.eql(u8, command, "pool-verify")) return verifyPool(init, client, profile);
    if (std.mem.eql(u8, command, "timers_pool")) return exerciseTimersAndPool(init, client, admin, role);
    if (std.mem.eql(u8, command, "services")) return exerciseServices(init, client, admin, role);
    if (std.mem.eql(u8, command, "server_services_setup")) return serverServicesSetup(init, client, admin, role, profile);
    if (std.mem.eql(u8, command, "server_services_pump")) return serverServicesPump(init, client, profile);
    if (std.mem.eql(u8, command, "server_services_check_gated")) return serverServicesCheckGated(init, client, profile);
    if (std.mem.eql(u8, command, "server_services_verify")) return serverServicesVerify(init, client, admin, profile);
    var parts = std.mem.splitScalar(u8, command, '-');
    const phase = parts.next() orelse return error.InvalidPhase;
    const case = std.meta.stringToEnum(Case, parts.next() orelse return error.InvalidCase) orelse return error.InvalidCase;
    if (parts.next() != null) return error.InvalidPhase;
    const path = try std.fmt.allocPrint(init.arena.allocator(), "{s}.station-{s}", .{ profile, @tagName(case) });
    if (case == .http_other_outbox) {
        var other = client;
        other.connection.principal = 7421;
        other.key = try p.Ed25519.KeyPair.generateDeterministic(@splat(46));
        if (std.mem.eql(u8, phase, "setup")) {
            _ = try admin.change(.{ .bind_credential = .{ .principal = other.connection.principal, .role = role, .public_key = other.key.public_key.toBytes() } });
            return setup(init, other, admin, role, path, case, null);
        }
        return exerciseCapture(init, other, admin, role, try load(init, path), path, phase);
    }
    const handoff = std.mem.eql(u8, phase, "setuphandoff");
    if (handoff or std.mem.eql(u8, phase, "setup")) {
        try setup(init, client, admin, role, path, case, if (handoff) profile else null);
        if (case == .rpc or case == .http_success)
            try captureReplayAccess(init, client, admin, profile, path, try load(init, path), "setup");
        return;
    }
    var saved = try load(init, path);
    if (case == .malformed and std.mem.eql(u8, phase, "blockedinput")) {
        var runner = try Runner.init(init.gpa, client, saved.actor, saved.activation);
        defer runner.deinit();
        const head = try runner.inspect();
        const held = head.blocked_input orelse return error.MissingBlockedInput;
        try t.expect(head.blocked and head.completed == 0 and head.pending == null);
        try t.expectEqualDeep(saved.enqueue.operation, held.source.operation);
        try t.expectEqualDeep(saved.enqueue.target, held.source.target);
        try t.expectEqualSlices(u8, value(false), try held.input.decode(init.arena.allocator(), saved.actor.limits.bytes));
        return save(init, try std.fmt.allocPrint(init.arena.allocator(), "{s}.blocked", .{path}), .{ .source = held.source, .input = held.input, .completed = head.completed });
    }
    const capture_viewer = case == .rpc or case == .http_success;
    if (capture_viewer and (std.mem.eql(u8, phase, "revokemembers") or std.mem.eql(u8, phase, "restoremembers")))
        return captureReplayAccess(init, client, admin, profile, path, saved, phase);
    if ((case == .small or capture_viewer) and (std.mem.eql(u8, phase, "viewer") or std.mem.eql(u8, phase, "ungrant"))) {
        const a = init.arena.allocator();
        const role_file = try std.fmt.allocPrint(a, "{s}.viewer-role", .{path});
        if (std.mem.eql(u8, phase, "ungrant")) {
            const viewer_role = (try p.Json.parseFromSlice(u64, a, try std.Io.Dir.cwd().readFileAlloc(init.io, role_file, a, .limited(64)))).value;
            _ = try admin.change(.{ .revoke_privileges = .{ .object = .{ .kind = .process, .id = saved.actor.pid }, .grantee = viewer_role, .privileges = p.permission(.inspect) } });
            return;
        }
        const prof = (try std.json.parseFromSlice(ProfileAuthority, a, try std.Io.Dir.cwd().readFileAlloc(init.io, profile, a, .limited(1024 * 1024)), .{ .ignore_unknown_fields = true })).value;
        const viewer_role = (try admin.change(.{ .create_role = .{ .name = try p.Value.init("station-actor-viewer"), .login = true } })).?;
        try grantDataObject(admin, prof.catalog.authority.database, viewer_role, c.TableAuthority.connect);
        try grantDataObject(admin, prof.catalog.authority.initial_schema_authority, viewer_role, c.TableAuthority.usage);
        const state = if (capture_viewer) saved.actor.state else saved.actor.control;
        const control = (try KV.apply(init.arena, client, .{ .observe = state.object })).definition;
        try grantDataObject(admin, control.authorization, viewer_role, c.KVAuthority.inspect | c.KVAuthority.read);
        const logs: []const []const u8 = if (capture_viewer) &.{try std.fmt.allocPrint(a, "actor_members_{s}", .{@tagName(case)})} else &.{ "actor_inbox_small", "actor_journal_small", "actor_outbox_small" };
        for (logs) |name| {
            const log = (try c.DirectLogClient.apply(init.arena, client, .{ .lookup = .{ .namespace = 1, .name = name } })).lookup.?;
            try grantDataObject(admin, log.declaration.properties.authorization, viewer_role, if (capture_viewer) c.LogAuthority.inspect | c.LogAuthority.read else c.LogAuthority.inspect);
        }
        _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .process, .id = saved.actor.pid }, .grantee = viewer_role, .privileges = p.permission(.inspect) } });
        const key = try p.Ed25519.KeyPair.generateDeterministic(@splat(48));
        _ = try admin.change(.{ .bind_credential = .{ .principal = 7423, .role = viewer_role, .public_key = key.public_key.toBytes() } });
        return save(init, role_file, viewer_role);
    }
    if (hasCapture(case)) return exerciseCapture(init, client, admin, role, saved, path, phase);
    const admission_only = case == .large and std.mem.eql(u8, phase, "admit");
    if (admission_only or std.mem.eql(u8, phase, "verify")) {
        for (0..@as(usize, if (case == .measured) 23 else 1)) |index| try verify(init, client, saved, index, admission_only);
        return;
    }
    if (std.mem.eql(u8, phase, "measure")) return measure(init, client, saved);
    var selected = client;
    if (std.mem.eql(u8, phase, "execute") and case == .stale)
        _ = try admin.change(.{ .bind_credential = .{ .principal = replacement(case), .role = role, .public_key = (try replacementKey(case)).public_key.toBytes() } });
    if (std.mem.eql(u8, phase, "recover")) {
        if (case != .stale) _ = try admin.change(.{ .bind_credential = .{ .principal = replacement(case), .role = role, .public_key = (try replacementKey(case)).public_key.toBytes() } });
        _ = try admin.submit(.{ .own = .{ .pid = saved.actor.pid, .expected_generation = if (case == .stale) 2 else 1, .worker = replacement(case) } });
        selected.connection.principal = replacement(case);
        selected.key = try replacementKey(case);
        saved.activation.principal = replacement(case);
        saved.activation.generation = if (case == .stale) 3 else 2;
    }
    var runner = try Runner.init(init.gpa, selected, saved.actor, saved.activation);
    defer runner.deinit();
    var body: Body = .{ .case = case, .table = saved.actor.table_name.slice() };
    var interrupt: Interrupt = .{ .init = init, .path = try std.fmt.allocPrint(init.arena.allocator(), "{s}.ready", .{path}), .at = std.meta.stringToEnum(Runner.Point, @tagName(case)) orelse .original };
    if (std.mem.eql(u8, phase, "execute") and interrupt.at != .original and case != .dispatch) runner.hook = .{ .context = &interrupt, .hit = Interrupt.hit };
    const Takeover = struct {
        authority: @TypeOf(admin),
        pid: u64,
        changed: bool = false,
        worker: u64,
        fn hit(raw: *anyopaque, point: Runner.Point) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            if (point != .draft) return;
            _ = try self.authority.submit(.{ .own = .{ .pid = self.pid, .expected_generation = 1, .worker = self.worker } });
            self.changed = true;
        }
    };
    var takeover: Takeover = .{ .authority = admin, .pid = saved.actor.pid, .worker = replacement(case) };
    if (std.mem.eql(u8, phase, "execute") and case == .stale) runner.hook = .{ .context = &takeover, .hit = Takeover.hit };

    if (std.mem.eql(u8, phase, "recover")) {
        const before = try runner.inspect();
        if (before.pending) |pending| try save(init, try std.fmt.allocPrint(init.arena.allocator(), "{s}.original", .{path}), pending);
        for (0..16) |_| {
            if ((try runner.inspect()).pending == null) break;
            _ = try runner.advance(.{ .context = &body, .run = Body.run });
        }
        const final = try runner.inspect();
        try t.expect(final.pending == null);
        try t.expectEqual(@as(u64, if (case == .measured) 23 else @intFromBool(committed(case))), final.completed);
        try t.expectEqual(@as(usize, 0), body.calls);
    } else {
        if (case == .stale) {
            try t.expectError(error.Rejected, runner.advance(.{ .context = &body, .run = Body.run }));
            try t.expect(takeover.changed);
        } else if (case == .stop) try t.expectError(error.HandlerStopped, runner.advance(.{ .context = &body, .run = Body.run, .failure = .stop })) else {
            var result = switch (case) {
                .dispatch, .large => scoped: {
                    const opened = try runner.openTurn(.block_input);
                    try t.expect(opened == .ready);
                    const scope = opened.ready;
                    try t.expectError(error.ActorScopeActive, runner.openTurn(.stop));
                    try t.expectError(error.ActorScopeActive, runner.inspect());
                    var foreign = scope;
                    foreign.generation += 1;
                    try t.expectError(error.ActorScopeMismatch, runner.finishTurn(foreign));
                    const turn = try runner.turnBody(scope);
                    if (case == .dispatch) {
                        // The host dies with a live scope and an unpublished write.
                        try turn.put("value", "unfinished");
                        try Interrupt.hit(&interrupt, .dispatch);
                        return error.ExpectedProcessReplacement;
                    }
                    try Body.run(&body, turn);
                    const result = try runner.finishTurn(scope);
                    try t.expectError(error.ActorScopeClosed, runner.turnBody(scope));
                    try t.expectError(error.ActorScopeClosed, runner.finishTurn(scope));
                    break :scoped result;
                },
                else => try runner.advance(.{ .context = &body, .run = Body.run }),
            };
            for (0..16) |_| {
                if (result != .recovering) break;
                result = try runner.advance(.{ .context = &body, .run = Body.run });
            }
            try t.expectEqual(if (committed(case)) Runner.Result.committed else Runner.Result.blocked, result);
            if (case == .large) {
                var verify_output: std.heap.ArenaAllocator = .init(init.gpa);
                defer verify_output.deinit();
                const digest = try saved.actor.digest(init.gpa);
                const claim: p.StreamQueue.Claim = .{ .target = saved.actor.inbox, .operation = Actor.operation(saved.actor.connection, digest, 1, "claim", 0), .maximum = 1, .lease_ms = saved.actor.lease_ms, .predicate = saved.actor.predicate };
                const found = (try Queue.apply(&verify_output, selected, .{ .operation = .{ .claim = claim } })).operation.?.claim;
                const first_release = try runner.releaseClaimRead(1, found);
                try t.expectEqualDeep(first_release, try runner.releaseInputRead(1));
            }
        }
        try t.expectEqual(@as(usize, 1), body.calls);
    }
}
