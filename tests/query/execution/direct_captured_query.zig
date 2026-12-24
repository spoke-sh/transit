//! Public direct Table capture with native progress in an independent resource.
const std = @import("std");
const q = @import("transit_query");
const app = @import("transit_station_app");
const c = q.catalog;
const s = q.station;
const p = q.protocol;
const g = p.Growth;
const w = c.DirectTableProtocol;
const t = std.testing;
const r = q.UnifiedRecords;
const budgets: q.Bundle.Limits = .{ .pages = 64, .segments = 64, .result_bytes = 1048576 };
pub const State = struct { connection: q.UnifiedClient.Connection, bundle: w.Binary, declaration: q.Values.Source, capture: q.Values.Capture, worker_generation: u64, requester_generation: u64, job: u64 };
pub const Provision = struct { pid: u64, resource: u64, generation: u64 };
pub fn key(byte: u8) !p.Ed25519.KeyPair {
    return p.Ed25519.KeyPair.generateDeterministic(@splat(byte));
}
pub fn provision(admin: anytype, principal: u64, byte: u8) !Provision {
    const pid = try admin.submit(.{ .spawn = .{} });
    _ = try admin.submit(.{ .grant = .{ .subject = principal, .public_key = (try key(byte)).public_key.toBytes(), .permissions = p.permission(.inspect) | p.permission(.execute) | p.permission(.publish), .pid = pid } });
    const resource = try admin.submit(.{ .create_resource = .{ .writer = pid } });
    for ([_]u64{ 0, principal, 101 }) |subject| _ = try admin.submit(.{ .grant_resource = .{ .resource = resource, .subject = subject, .permissions = p.State.all_permissions } });
    _ = try admin.submit(.{ .associate = .{ .pid = pid, .name = try p.Value.init("state"), .resource = resource } });
    return .{ .pid = pid, .resource = resource, .generation = 1 };
}
pub fn send(client: c.DirectTableClient, pid: u64, payload: p.Value) !void {
    const identity = try client.authority.query(.{ .realm = 42, .principal = 101, .kind = .identity }, client.key);
    _ = try client.authority.submit(try g.sign(.{ .realm = 42, .principal = 101, .sequence = identity.principal_sequence + 1, .command = .{ .send = .{ .pid = pid, .value = try (s.Frame{ .kind = .cast, .payload = payload }).encode() } } }, client.key));
}
fn sourceReader(client: c.DirectTableClient, state: State) !s.client.ResourceReader.Reader {
    const reader: s.client.ResourceReader = .{ .wire = client.authority, .realm = 42, .principal = 0, .key = try key(17) };
    return reader.open(state.connection.resource);
}
fn observed(client: c.DirectTableClient, state: State, query_client: *q.UnifiedClient, namespace: u64) !?r.Job {
    const status = (try query_client.status(namespace)) orelse return null;
    if (status.correlation == 0) return null;
    var reader = try sourceReader(client, state);
    const index = (try reader.read(r.key('i', state.connection.requester, status.correlation))) orelse return null;
    return try q.UnifiedCapture.job(&reader, try r.readIdentity(index));
}
const Hosts = struct {
    source: s.GenServer,
    requester: s.GenServer,
    behavior: q.UnifiedBehavior.Source,
    requests: q.UnifiedBehavior.Requester,
    fn init(client: c.DirectTableClient, state: State, adapter: []u8, workspace: []u8, cancellation: *const q.fuze.execution.Cancellation) !Hosts {
        var tables = client;
        tables.connection.principal = 103;
        tables.key = try key(43);
        var result: Hosts = .{
            .source = try s.GenServer.init(.{ .client = client.authority, .realm = 42, .principal = 103, .pid = state.connection.source, .generation = state.worker_generation, .key = tables.key }, "state"),
            .requester = try s.GenServer.init(.{ .client = client.authority, .realm = 42, .principal = 104, .pid = state.connection.requester, .generation = state.requester_generation, .key = try key(47) }, "state"),
            .behavior = .{ .peer = state.connection.requester, .initializer = 101, .resources = .{ .wire = client.authority, .realm = 42, .principal = 103, .key = tables.key }, .tables = tables, .adapter = adapter, .workspace = workspace, .cancellation = cancellation },
            .requests = .{ .principal = 101, .source = state.connection.source },
        };
        result.source.failure_policy = .stop;
        result.requester.failure_policy = .stop;
        return result;
    }
    fn step(self: *Hosts, io: std.Io, admin: anytype) !void {
        const deadline: u64 = @intCast(std.Io.Clock.real.now(io).toMilliseconds() + 30000);
        const requesting = try self.requester.step(self.requests.interface(), deadline);
        if (requesting == .blocked) return self.requester.handler_error orelse error.Blocked;
        const producing = try self.source.step(self.behavior.interface(), deadline);
        if (producing == .blocked) return self.source.handler_error orelse error.Blocked;
        const delivery = try admin.client.query(.{ .realm = 42, .principal = 0, .kind = .delivery }, try key(17));
        if (delivery.body.delivery.next) |next| _ = try admin.submit(.{ .deliver = next });
    }
};
fn caller(client: c.DirectTableClient, state: State) q.UnifiedClient {
    return .{ .wire = client.authority, .tables = client, .connection = state.connection, .key = client.key };
}
pub fn table(allocator: std.mem.Allocator, client: c.DirectTableClient, role: u64, object: u64, name: []const u8, operation: u64, count: usize) !void {
    const schema: q.fuze.TableSchema.Schema = .{ .object = object, .revision = 1, .next_column = 2, .columns = &.{.{ .id = 1, .name = "id", .type = .int64, .nullable = false }}, .primary_key = &.{1} };
    const changes = try allocator.alloc(w.RowChange, count);
    defer allocator.free(changes);
    for (changes, 0..) |*change, i| {
        var row_bytes: [q.fuze.TableRow.max_bytes]u8 = undefined;
        const row: q.fuze.TableRow.Row = .{ .identity = try w.Rows.insertIdentity(.{ .scope = client.connection.scope, .principal = 101, .operation = operation + 1 }, @intCast(i)), .cells = &.{.{ .value = .{ .atom = .{ .signed = @intCast(i) } } }} };
        change.* = .{ .insert = try .encode(allocator, try row.encode(schema, &row_bytes)) };
    }
    try tableRows(allocator, client, role, name, operation, schema, changes);
}
pub fn tableRows(allocator: std.mem.Allocator, client: c.DirectTableClient, role: u64, name: []const u8, operation: u64, schema: q.fuze.TableSchema.Schema, changes: []const w.RowChange) !void {
    var bytes: [q.fuze.TableSchema.max_bytes]u8 = undefined;
    const encoded = try w.Binary.encode(allocator, try schema.encode(&bytes));
    var ddl: w.Ddl = .{ .binding = .{ .definition = g.current_definition, .identity = .{ .scope = client.connection.scope, .principal = 101, .operation = operation }, .target = .{ .scope = client.connection.scope, .branch = 1, .object = schema.object }, .action = .create, .expected_definition = null, .expected_data = null, .intent = @splat(0) }, .namespace = 1, .name = name, .action = .{ .create = .{ .owner = role, .schema = encoded } } };
    ddl.binding.intent = try ddl.digest(allocator);
    const admission = try client.call(.{ .admit_ddl = ddl });
    defer admission.deinit();
    const result = try client.call(.{ .operation = .{ .binding = ddl.binding, .command = .execute, .steps = 32 } });
    defer result.deinit();
    try t.expect(result.value.result.ddl == .committed);
    const created = result.value.result.ddl.committed;
    if (changes.len == 0) return;
    var rows: w.Rows = .{ .binding = ddl.binding, .interpretation = created.resulting, .schema = encoded, .changes = changes, .ingestion = .point };
    rows.binding.action = .insert;
    rows.binding.identity.operation = operation + 1;
    rows.binding.expected_definition = created.resulting.interpretation;
    rows.binding.expected_data = created.outcome.position;
    rows.binding.intent = try rows.digest(allocator);
    const accepted = try client.call(.{ .admit_rows = rows });
    defer accepted.deinit();
    const inserted = try client.call(.{ .operation = .{ .binding = rows.binding, .command = .execute, .steps = 32 } });
    defer inserted.deinit();
    try t.expectEqual(@as(u64, @intCast(changes.len)), inserted.value.result.rows.committed.outcome.live_rows);
}
/// Wide/nested source pages and composite-key seeks use the same original pin
/// after ALTER, DROP and name reuse. This does not admit a captured computation.
pub fn sourcePages(init: std.process.Init, client: c.DirectTableClient, admin: anytype, role: u64) !void {
    const f = q.fuze;
    const alloc = init.arena.allocator();
    var ddl = try f.TableDdl.compile(alloc, "CREATE TABLE source_pages (id INTEGER NOT NULL, tag TEXT NOT NULL, names LIST(UTF8), a INT128, b INT128, c INT128, d INT128, e INT128, f INT128, g INT128, h INT128, i INT128, j INT128, PRIMARY KEY (id, tag))", null, null);
    defer ddl.deinit();
    const schema = try ddl.statement.create.bind(65);
    var cells: [19][13]f.Types.Values.Cell = undefined;
    var changes: [19]w.RowChange = undefined;
    const scratch = try alloc.alloc(u8, f.TableRow.max_bytes);
    for (&cells, &changes, 0..) |*row, *change, i| {
        row[0] = .{ .value = .{ .atom = .{ .signed = @intCast(i) } } };
        row[1] = .{ .value = .{ .atom = .{ .bytes = "東京" } } };
        row[2] = .{ .value = .{ .list = &.{.{ .value = .{ .atom = .{ .bytes = "Ada" } } }} } };
        for (row[3..]) |*cell| cell.* = .{ .value = .{ .atom = .{ .signed = std.math.maxInt(i128) } } };
        change.* = .{ .insert = try w.Binary.encode(alloc, try (f.TableRow.Row{ .identity = try w.Rows.insertIdentity(.{ .scope = client.connection.scope, .principal = 101, .operation = 626 }, @intCast(i)), .cells = row }).encode(schema, scratch)) };
    }
    try tableRows(alloc, client, role, "source_pages", 625, schema, &changes);
    const lookup = try client.call(.{ .lookup = .{ .namespace = 1, .name = "source_pages" } });
    defer lookup.deinit();
    const definition = lookup.value.result.lookup.?;
    var source = try q.TableSource.from(init.gpa, client.connection, definition);
    defer source.deinit();
    const acquired = try client.call(.{ .pin = .{ .object = definition.interpretation.interpretation.object, .owner = .{ .scope = client.connection.scope, .principal = 101, .operation = 627 }, .expected = definition.position } });
    defer acquired.deinit();
    const snapshot: w.Snapshot = .{ .object = definition.interpretation.interpretation.object, .handle = acquired.value.result.pin };
    const basis = try source.source.capture(init.gpa, client, snapshot);
    var alter: w.Ddl = .{ .binding = .{ .definition = g.current_definition, .identity = .{ .scope = client.connection.scope, .principal = 101, .operation = 628 }, .target = snapshot.object, .action = .alter, .expected_definition = definition.interpretation.interpretation, .expected_data = null, .intent = @splat(0) }, .namespace = 1, .name = "source_pages", .action = .{ .alter = .{ .rename = .{ .column = 3, .name = "renamed_names" } } } };
    alter.binding.intent = try alter.digest(alloc);
    const admitted = try client.call(.{ .admit_ddl = alter });
    defer admitted.deinit();
    const altered = try client.call(.{ .operation = .{ .binding = alter.binding, .command = .execute, .steps = 32 } });
    defer altered.deinit();
    alter.binding.identity.operation = 629;
    alter.binding.expected_definition = altered.value.result.ddl.committed.resulting.interpretation;
    alter.binding.action = .drop;
    alter.action = .drop;
    alter.binding.intent = try alter.digest(alloc);
    const dropping = try client.call(.{ .admit_ddl = alter });
    defer dropping.deinit();
    const dropped = try client.call(.{ .operation = .{ .binding = alter.binding, .command = .execute, .steps = 32 } });
    defer dropped.deinit();
    try t.expect(dropped.value.result.ddl.committed.resulting.retired);
    try table(alloc, client, role, 66, "source_pages", 630, 1);
    const reused = try client.call(.{ .lookup = .{ .namespace = 1, .name = "source_pages" } });
    defer reused.deinit();
    try t.expectEqual(@as(u64, 66), reused.value.result.lookup.?.interpretation.interpretation.object.object);
    for ([_][]const u8{ "SELECT names FROM source_pages WHERE id = 11 AND tag = '東京'", "SELECT names FROM source_pages WHERE id = 99 AND tag = '東京'" }, 0..) |sql, i| {
        var query = try f.TableSelect.compile(init.gpa, sql, "source_pages", source.source.row_type, try basis.fingerprint(), null);
        defer query.deinit();
        var page = try source.source.page(init.gpa, basis, try q.TableSource.Cursor.start(basis), query.plan, client);
        defer page.deinit();
        try t.expectEqual(@as(u8, @intFromBool(i == 0)), page.count);
        try t.expect(page.next.done);
        try t.expectEqual(@as(u64, 1), page.next.ordinal);
        if (i == 0) {
            try t.expectEqual(@as(i128, 11), page.engine().rows[0].cells[0].value.atom.signed);
            try t.expectEqualStrings("Ada", page.engine().rows[0].cells[2].value.list[0].value.atom.bytes);
        }
        _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(basis.retained.authority.table), .owner = 0 } });
        try t.expectError(error.CatalogDenied, source.source.page(init.gpa, basis, try q.TableSource.Cursor.start(basis), query.plan, client));
        _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(basis.retained.authority.table), .owner = role } });
    }
    var query = try f.TableSelect.compile(init.gpa, "SELECT id, tag, names, j FROM source_pages", "source_pages", source.source.row_type, try basis.fingerprint(), null);
    defer query.deinit();
    var cursor = try q.TableSource.Cursor.start(basis);
    var progress = try f.LogicalStream.Progress.start(query.plan);
    const workspace = try alloc.alloc(u8, f.LogicalArrow.working_bytes);
    const output = try alloc.alloc(u8, f.LogicalArrow.segment_bytes);
    const cancellation = std.atomic.Value(bool).init(false);
    var output_fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
    while (!cursor.done) {
        var page = try source.source.page(init.gpa, basis, cursor, query.plan, client);
        defer page.deinit();
        const next = try f.LogicalStream.step(query.plan, progress, page.engine(), workspace, output, &cancellation, null);
        const part = next.segment.?;
        var decoded = try f.LogicalInspect.decode(init.gpa, try query.plan.outputSchema(&output_fields), part.bytes, part.rows, workspace);
        defer decoded.deinit();
        for (decoded.rows, 0..) |row, i| {
            try t.expectEqual(@as(i128, @intCast(cursor.scanned + i)), row.cells[0].value.atom.signed);
            try t.expectEqualStrings("東京", row.cells[1].value.atom.bytes);
            try t.expectEqualStrings("Ada", row.cells[2].value.list[0].value.atom.bytes);
            try t.expectEqual(std.math.maxInt(i128), row.cells[3].value.atom.signed);
        }
        cursor = page.next;
        progress = next.progress;
    }
    try t.expectEqual(@as(u64, 19), cursor.scanned);
    try t.expectEqual(@as(u64, 3), cursor.ordinal);
    const closed = try client.call(.{ .release = snapshot });
    defer closed.deinit();
    try t.expectError(error.SourceChanged, source.source.capture(init.gpa, client, snapshot));
}

/// Stop after committed acquisition eligibility and before any remote pin.
pub fn prepare(init: std.process.Init, client: c.DirectTableClient, admin: anytype, role: u64) !State {
    const alloc = init.arena.allocator();
    const initialized = try client.call(.initialize);
    defer initialized.deinit();
    try table(alloc, client, role, 61, "captured_input", 610, 19);
    var worker = try provision(admin, 103, 43);
    var requester = try provision(admin, 104, 47);
    _ = try admin.submit(.{ .grant_resource = .{ .resource = requester.resource, .subject = 103, .permissions = p.State.permission(.inspect) | p.State.permission(.read) } });
    _ = try admin.submit(.{ .associate = .{ .pid = worker.pid, .name = try p.Value.init("requests"), .resource = requester.resource, .required = false } });
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .process, .id = requester.pid }, .grantee = role, .privileges = p.permission(.inspect) | p.permission(.send) } });
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .process, .id = worker.pid }, .grantee = role, .privileges = p.permission(.send) } });
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .realm, .id = 0 }, .grantee = role, .privileges = p.permission(.inspect) } });
    worker.generation = (try admin.client.query(.{ .realm = 42, .principal = 0, .kind = .{ .process = worker.pid } }, try key(17))).body.process.process.generation;
    requester.generation = (try admin.client.query(.{ .realm = 42, .principal = 0, .kind = .{ .process = requester.pid } }, try key(17))).body.process.process.generation;
    _ = try admin.submit(.{ .own = .{ .pid = worker.pid, .expected_generation = worker.generation, .worker = 103 } });
    worker.generation += 1;
    _ = try admin.submit(.{ .own = .{ .pid = requester.pid, .expected_generation = requester.generation, .worker = 104 } });
    requester.generation += 1;
    var state: State = .{ .connection = .{ .realm = 42, .principal = 101, .source = worker.pid, .resource = worker.resource, .requester = requester.pid, .requests = requester.resource }, .bundle = undefined, .declaration = undefined, .capture = undefined, .worker_generation = worker.generation, .requester_generation = requester.generation, .job = 0 };
    try t.expect(state.connection.resource != client.connection.scope.resource);
    try send(client, worker.pid, try q.UnifiedRequest.Command.encode(.initialize));
    var initializing = caller(client, state);
    _ = try initializing.submit(try initializing.prepare(.initialize));
    const policy: q.UnifiedBehavior.PolicyChange = .{ .expected_revision = 0, .policy = .{ .peer = requester.pid, .requests = requester.resource, .revision = 1, .allow = true, .limits = budgets, .target = .{ .catalog = .{ .scope = client.connection.scope, .owner = client.connection.audience, .principal = 101 } } } };
    try send(client, worker.pid, try policy.encode());
    const adapter = try alloc.alloc(u8, q.UnifiedBehavior.adapter_bytes);
    const workspace = try alloc.alloc(u8, q.fuze.LogicalArrow.working_bytes);
    const cancellation = q.fuze.execution.Cancellation.init(false);
    var hosts = try Hosts.init(client, state, adapter, workspace, &cancellation);
    var query_client = caller(client, state);
    for (0..100) |_| {
        try hosts.step(init.io, admin);
        var reader = try sourceReader(client, state);
        if (try q.UnifiedCapture.policy(&reader, requester.pid) != null) break;
    } else return error.QueryPolicyPending;
    const lookup = try client.call(.{ .lookup = .{ .namespace = 1, .name = "captured_input" } });
    defer lookup.deinit();
    const definition = lookup.value.result.lookup.?;
    var source = try q.TableSource.from(init.gpa, client.connection, definition);
    defer source.deinit();
    const description = try q.Bundle.fromSql(alloc, .{ .resource = client.connection.scope.resource, .source = .{ .table = source.source } }, "captured_input", "SELECT COUNT(*) AS n FROM captured_input", budgets);
    state.declaration = try q.Values.Source.fromNative(alloc, description.source);
    state.capture = .{ .executor = 103, .operation = "612", .expected = .{ .partition = try std.fmt.allocPrint(alloc, "{d}", .{definition.position.partition}), .next_lsn = try std.fmt.allocPrint(alloc, "{d}", .{definition.position.next_lsn}) } };
    const bundle = try query_client.authorizeCapture(description, try state.capture.native());
    var buffer: [q.Bundle.max_bytes]u8 = undefined;
    state.bundle = try .encode(alloc, try bundle.encode(&buffer));
    for (0..10000) |_| {
        if (try query_client.prepareNext(1, bundle)) |prepared| {
            const receipt = try query_client.submit(prepared);
            for (0..100) |_| {
                try hosts.step(init.io, admin);
                switch (try query_client.observe(receipt.position)) {
                    .committed => break,
                    .rejected => return error.QueryUploadRejected,
                    .pending => {},
                }
            } else return error.QueryUploadPending;
        } else {
            const job = try observed(client, state, &query_client, 1);
            if (job) |value| {
                if (value.phase == .acquiring) {
                    state.job = value.id;
                    const pin = try client.call(.{ .pin_status = .{ .object = bundle.retention.?.binding.interpretation.object, .owner = bundle.retention.?.binding.owner } });
                    defer pin.deinit();
                    try t.expect(pin.value.result.pin_state.handle == null);
                    return state;
                }
                if (value.phase != .admitted) return error.UnexpectedQueryPhase;
            }
            try hosts.step(init.io, admin);
        }
    }
    return error.QueryCapturePending;
}
fn replacement(admin: anytype, saved: State) !State {
    var state = saved;
    _ = try admin.submit(.{ .own = .{ .pid = state.connection.source, .expected_generation = state.worker_generation, .worker = 103 } });
    state.worker_generation += 1;
    _ = try admin.submit(.{ .own = .{ .pid = state.connection.requester, .expected_generation = state.requester_generation, .worker = 104 } });
    state.requester_generation += 1;
    return state;
}
fn renamePinned(allocator: std.mem.Allocator, client: c.DirectTableClient) !void {
    const lookup = try client.call(.{ .lookup = .{ .namespace = 1, .name = "captured_input" } });
    defer lookup.deinit();
    const definition = lookup.value.result.lookup.?;
    var ddl: w.Ddl = .{ .binding = .{ .definition = g.current_definition, .identity = .{ .scope = client.connection.scope, .principal = 101, .operation = 613 }, .target = definition.interpretation.interpretation.object, .action = .rename, .expected_definition = definition.interpretation.interpretation, .expected_data = definition.position, .intent = @splat(0) }, .namespace = 1, .name = "captured_input", .action = .{ .rename = "captured_renamed" } };
    ddl.binding.intent = try ddl.digest(allocator);
    const admission = try client.call(.{ .admit_ddl = ddl });
    defer admission.deinit();
    const result = try client.call(.{ .operation = .{ .binding = ddl.binding, .command = .execute, .steps = 32 } });
    defer result.deinit();
    try t.expectEqual(@as(u64, 2), result.value.result.ddl.committed.resulting.interpretation.revision);
}
/// A malformed success reply leaves the exact pin decision and source basis
/// intact. Stop before a native progress commit, then replace both hosts.
pub fn uncertain(init: std.process.Init, client: c.DirectTableClient, admin: anytype, saved: State, acquisition: bool) !State {
    const state = try replacement(admin, saved);
    const alloc = init.arena.allocator();
    const adapter = try alloc.alloc(u8, q.UnifiedBehavior.adapter_bytes);
    const workspace = try alloc.alloc(u8, q.fuze.LogicalArrow.working_bytes);
    const cancellation = q.fuze.execution.Cancellation.init(false);
    var hosts = try Hosts.init(client, state, adapter, workspace, &cancellation);
    for (0..1000) |_| {
        hosts.step(init.io, admin) catch |err| {
            try t.expectEqual(error.InvalidTableResponse, err);
            var reader = try sourceReader(client, state);
            const job = try q.UnifiedCapture.job(&reader, state.job);
            try t.expectEqual(if (acquisition) r.Phase.acquiring else .captured, job.phase);
            const bundle = try q.Bundle.decode(alloc, try state.bundle.decode(alloc, q.Bundle.max_bytes));
            const grant = bundle.retention.?;
            const pin = try client.call(.{ .pin_status = .{ .object = grant.binding.interpretation.object, .owner = grant.binding.owner } });
            defer pin.deinit();
            try t.expect(pin.value.result.pin_state.handle != null);
            try t.expectEqual(!acquisition, pin.value.result.pin_state.released);
            if (acquisition) {
                try t.expectError(error.IncompleteSource, q.CapturedTablePin.source(alloc, &reader, .{ .job = state.job, .source = 0 }, state.connection.source));
                // Definition changes after remote acceptance cannot retarget
                // recovery, even before the native handle has been recorded.
                try renamePinned(alloc, client);
            }
            return state;
        };
    }
    return error.MissingExpectedReplyFault;
}
/// New native generations resume the exact accepted cut after node restart.
pub fn recover(init: std.process.Init, client: c.DirectTableClient, admin: anytype, saved: State) !void {
    const state = try replacement(admin, saved);
    const alloc = init.arena.allocator();
    const adapter = try alloc.alloc(u8, q.UnifiedBehavior.adapter_bytes);
    const workspace = try alloc.alloc(u8, q.fuze.LogicalArrow.working_bytes);
    const cancellation = q.fuze.execution.Cancellation.init(false);
    var hosts = try Hosts.init(client, state, adapter, workspace, &cancellation);
    var query_client = caller(client, state);
    for (0..10000) |_| {
        try hosts.step(init.io, admin);
        if (try query_client.status(1)) |status| {
            if (status.phase == .complete) break;
            if (status.phase == .rejected or status.phase == .denied) return error.CapturedQueryFailed;
        }
    } else return error.QueryCapturePending;
    const bundle = try q.Bundle.decode(alloc, try state.bundle.decode(alloc, q.Bundle.max_bytes));
    const grant = bundle.retention.?;
    const pin = try client.call(.{ .pin_status = .{ .object = grant.binding.interpretation.object, .owner = grant.binding.owner } });
    defer pin.deinit();
    try t.expect(pin.value.result.pin_state.released);
    var reader = try sourceReader(client, state);
    const recorded = try q.CapturedTablePin.source(alloc, &reader, .{ .job = state.job, .source = 0 }, state.connection.source);
    try t.expectEqualDeep(grant.binding.expected, recorded.accepted);
    try t.expectEqual(@as(u64, 19), recorded.row_count);
    const completed = (try query_client.status(1)).?;
    const expected: q.UnifiedResult.Expected = .{ .resource = state.connection.resource, .source = state.connection.source, .requester = state.connection.requester, .correlation = completed.correlation, .request = completed.reference };
    const disclosed_expected = try expected.authorize(completed.manifest.?, null, query_client.authorizationClient());
    const opened = try q.UnifiedResult.open(completed.manifest.?, disclosed_expected, query_client.resources(), alloc);
    try t.expectEqualDeep(recorded, opened.table_basis.?.retained);
    const output = try alloc.alloc(u8, q.fuze.LogicalArrow.segment_bytes);
    var decoded: q.fuze.LogicalInspect.Batch = undefined;
    const page = try query_client.page(1, null, alloc, workspace, output, &decoded);
    defer decoded.deinit();
    try t.expect(page.next == null);
    try t.expectEqual(@as(usize, 1), decoded.rows.len);
    try t.expectEqual(@as(u128, 19), decoded.rows[0].cells[0].value.atom.unsigned);
    try t.expect(page.basis.cut.position == .table);
    try t.expectEqualSlices(u8, &try recorded.fingerprint(), &page.basis.cut.position.table);
    try t.expectEqualDeep(page.basis, try opened.table_basis.?.record());
    try t.expectEqualDeep(try q.TablePosition.captured(opened.table_basis.?), page.table_position.?);
    try t.expectEqual(recorded.accepted.partition, page.table_position.?.partition.value);
    try t.expectEqual(recorded.accepted.next_lsn, page.table_position.?.accepted.value);
    try t.expectEqual(@as(u64, 19), page.manifest.checkpoint.cursor.table_scanned);
    try t.expectEqual(@as(u64, 3), page.manifest.checkpoint.progress.pages);
    var executor = client;
    executor.connection.principal = 103;
    executor.key = try key(43);
    try t.expectError(error.AccessDenied, executor.call(.{ .lookup = .{ .namespace = 1, .name = "captured_renamed" } }));

    const original_role = (try query_client.authorizationClient().read(.identity)).body.authorization.body.identity.login_role;
    _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(recorded.authority.table), .owner = 0 } });
    var denied: q.fuze.LogicalInspect.Batch = undefined;
    try t.expectError(error.AccessDenied, query_client.page(1, null, alloc, workspace, output, &denied));
    try t.expectError(error.AccessDenied, q.UnifiedResult.open(completed.manifest.?, disclosed_expected, query_client.resources(), alloc));
    _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(recorded.authority.table), .owner = original_role } });

    // A fresh result disclosure may use a rotated credential. It must not
    // replace the original execution proof or reopen its closed pin.
    const fresh_key = try key(53);
    _ = try admin.change(.{ .rotate_credential = .{ .principal = 101, .expected_epoch = grant.proof.claim.credential_epoch, .public_key = fresh_key.public_key.toBytes() } });
    var fresh = query_client;
    fresh.key = fresh_key;
    var disclosed: q.fuze.LogicalInspect.Batch = undefined;
    const after = try fresh.page(1, null, alloc, workspace, output, &disclosed);
    defer disclosed.deinit();
    try t.expectEqualDeep(page.basis, after.basis);
    try t.expectEqual(@as(u128, 19), disclosed.rows[0].cells[0].value.atom.unsigned);
    var fresh_tables = client;
    fresh_tables.key = fresh_key;
    try cleanupAfterRotation(init, fresh_tables, admin, state, &hosts);
}

/// Cancellation records closure before a credential rotation. A separate fresh
/// cleanup proof survives an uncertain release and native worker replacement.
fn cleanupAfterRotation(init: std.process.Init, client: c.DirectTableClient, admin: anytype, saved: State, hosts: *Hosts) !void {
    const alloc = init.arena.allocator();
    var query_client = caller(client, saved);
    const lookup = try client.call(.{ .lookup = .{ .namespace = 1, .name = "captured_renamed" } });
    defer lookup.deinit();
    const definition = lookup.value.result.lookup.?;
    var source = try q.TableSource.from(init.gpa, client.connection, definition);
    defer source.deinit();
    const description = try q.Bundle.fromSql(alloc, .{ .resource = client.connection.scope.resource, .source = .{ .table = source.source } }, "captured_renamed", "SELECT * FROM captured_renamed", budgets);
    const bundle = try query_client.authorizeCapture(description, .{ .executor = 103, .operation = 614, .expected = definition.position, .selection = .current });
    // Selection is caller-authorized before the physical frontier changes.
    // The later native acquisition must retain its actual frontier, not report
    // the signed lower bound as though it were captured evidence.
    const intervening = try client.call(.{ .pin = .{ .object = definition.interpretation.interpretation.object, .owner = .{ .scope = client.connection.scope, .principal = 101, .operation = 690 }, .expected = definition.position } });
    defer intervening.deinit();
    const closed_intervening = try client.call(.{ .release = .{ .object = definition.interpretation.interpretation.object, .handle = intervening.value.result.pin } });
    defer closed_intervening.deinit();
    const reference = try bundle.reference(saved.connection.requests, 2);
    var pending: r.Job = undefined;
    for (0..10000) |_| {
        if (try query_client.prepareNext(2, bundle)) |prepared| {
            const receipt = try query_client.submit(prepared);
            for (0..100) |_| {
                try hosts.step(init.io, admin);
                switch (try query_client.observe(receipt.position)) {
                    .committed => break,
                    .rejected => return error.QueryUploadRejected,
                    .pending => {},
                }
            } else return error.QueryUploadPending;
        } else {
            if (try observed(client, saved, &query_client, 2)) |job| if (job.phase == .capturing) {
                pending = job;
                break;
            };
            try hosts.step(init.io, admin);
        }
    } else return error.QueryCapturePending;
    var reader = try sourceReader(client, saved);
    const retained = try q.CapturedTablePin.source(alloc, &reader, .{ .job = pending.id, .source = 0 }, saved.connection.source);
    try t.expect(retained.accepted.next_lsn > bundle.retention.?.binding.expected.next_lsn);
    _ = try query_client.submit(try query_client.prepare(.{ .cancel = 2 }));
    for (0..1000) |_| {
        try hosts.step(init.io, admin);
        reader = try sourceReader(client, saved);
        pending = try q.UnifiedCapture.job(&reader, pending.id);
        if (pending.phase == .cancelled) break;
        if (pending.phase == .complete) return error.CancellationTooLate;
    } else return error.QueryCancellationPending;

    const grant = bundle.retention.?;
    var fresh = client;
    fresh.key = try key(59);
    _ = try admin.change(.{ .rotate_credential = .{ .principal = 101, .expected_epoch = grant.proof.claim.credential_epoch, .public_key = fresh.key.public_key.toBytes() } });
    // The original authorization cannot settle the pin after rotation.
    for (0..4) |_| try hosts.step(init.io, admin);
    const before = try fresh.call(.{ .pin_status = .{ .object = retained.snapshot.object, .owner = retained.snapshot.handle.owner } });
    defer before.deinit();
    try t.expect(!before.value.result.pin_state.released);
    query_client = caller(fresh, saved);
    // A malformed fresh closure is a rejected control, not a poisoned worker.
    // It must neither replace the old read grant nor release the live pin.
    var forged = try c.DirectReadDelegation.Closure.prepare(fresh, grant);
    forged.signature[0] ^= 1;
    _ = try query_client.submit(try query_client.prepare(.{ .retry_cleanup = .{ .namespace = 2, .authorization = forged } }));
    for (0..1000) |_| {
        try hosts.step(init.io, admin);
        if (hosts.source.confirmation) |confirmation| if (confirmation.kind == .commit) {
            reader = try sourceReader(fresh, saved);
            if (try reader.read(r.key('e', confirmation.input, 0))) |reason| {
                try t.expectEqualStrings("CatalogDenied", reason.slice());
                const closing = (try q.CapturedTablePin.observe(alloc, &reader, .{ .job = pending.id, .source = 0 }, saved.connection.source)).?;
                try t.expectEqual(q.CapturedTablePin.Phase.closing, closing.phase);
                try t.expectEqualDeep(grant, closing.grant);
                break;
            }
        };
    } else return error.MissingCleanupRejection;
    const still_pinned = try fresh.call(.{ .pin_status = .{ .object = retained.snapshot.object, .owner = retained.snapshot.handle.owner } });
    defer still_pinned.deinit();
    try t.expect(!still_pinned.value.result.pin_state.released);
    const prepared = try query_client.prepareCleanup(2, bundle);
    _ = try query_client.submit(prepared);
    for (0..1000) |_| {
        hosts.step(init.io, admin) catch |err| {
            try t.expectEqual(error.InvalidTableResponse, err);
            break;
        };
    } else return error.MissingExpectedCleanupFault;
    const state = try replacement(admin, saved);
    var resumed = try Hosts.init(fresh, state, hosts.behavior.adapter, hosts.behavior.workspace, hosts.behavior.cancellation);
    for (0..100) |_| {
        try resumed.step(init.io, admin);
        reader = try sourceReader(fresh, state);
        const status = (try q.CapturedTablePin.observe(alloc, &reader, .{ .job = pending.id, .source = 0 }, state.connection.source)).?;
        if (status.phase == .closed) break;
    } else return error.QueryCleanupPending;
    const released = try fresh.call(.{ .pin_status = .{ .object = retained.snapshot.object, .owner = retained.snapshot.handle.owner } });
    defer released.deinit();
    try t.expect(released.value.result.pin_state.released);
    reader = try sourceReader(fresh, state);
    try t.expectEqualDeep(retained, try q.CapturedTablePin.source(alloc, &reader, .{ .job = pending.id, .source = 0 }, state.connection.source));
    try t.expectEqualDeep(reference, try bundle.reference(saved.connection.requests, 2));
    try cleanupBeforeAcquisition(init, fresh, admin, state, &resumed, retained.authority.table);
}

/// Denial before committed acquisition eligibility has no remote or native pin.
/// Fresh terminal cleanup must preserve that absence and the original failure.
fn cleanupBeforeAcquisition(init: std.process.Init, client: c.DirectTableClient, admin: anytype, state: State, hosts: *Hosts, table_authority: u64) !void {
    const alloc = init.arena.allocator();
    var query_client = caller(client, state);
    const lookup = try client.call(.{ .lookup = .{ .namespace = 1, .name = "captured_renamed" } });
    defer lookup.deinit();
    const definition = lookup.value.result.lookup.?;
    var source = try q.TableSource.from(init.gpa, client.connection, definition);
    defer source.deinit();
    const description = try q.Bundle.fromSql(alloc, .{ .resource = client.connection.scope.resource, .source = .{ .table = source.source } }, "captured_renamed", "SELECT COUNT(*) AS n FROM captured_renamed", budgets);
    const bundle = try query_client.authorizeCapture(description, .{ .executor = 103, .operation = 615, .expected = definition.position });
    var pending: r.Job = undefined;
    for (0..10000) |_| {
        if (try query_client.prepareNext(3, bundle)) |prepared| {
            const receipt = try query_client.submit(prepared);
            for (0..100) |_| {
                try hosts.step(init.io, admin);
                switch (try query_client.observe(receipt.position)) {
                    .committed => break,
                    .rejected => return error.QueryUploadRejected,
                    .pending => {},
                }
            } else return error.QueryUploadPending;
        } else {
            if (try observed(client, state, &query_client, 3)) |job| {
                try t.expectEqual(r.Phase.admitted, job.phase);
                pending = job;
                break;
            }
            try hosts.step(init.io, admin);
        }
    } else return error.QueryAdmissionPending;
    const original_role = (try query_client.authorizationClient().read(.identity)).body.authorization.body.identity.login_role;
    _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(table_authority), .owner = 0 } });
    for (0..1000) |_| {
        try hosts.step(init.io, admin);
        if (try query_client.status(3)) |status| if (status.phase == .denied) break;
    } else return error.QueryDenialPending;
    _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(table_authority), .owner = original_role } });
    var reader = try sourceReader(client, state);
    const failed = try q.UnifiedCapture.job(&reader, pending.id);
    try t.expectEqual(r.Phase.denied, failed.phase);
    try t.expect(try q.CapturedTablePin.observe(alloc, &reader, .{ .job = pending.id, .source = 0 }, state.connection.source) == null);
    _ = try query_client.submit(try query_client.prepareCleanup(3, bundle));
    for (0..100) |_| try hosts.step(init.io, admin);
    reader = try sourceReader(client, state);
    const after = try q.UnifiedCapture.job(&reader, pending.id);
    try t.expectEqualDeep(failed.failure, after.failure);
    try t.expectEqual(r.Phase.denied, after.phase);
    try t.expect(try q.CapturedTablePin.observe(alloc, &reader, .{ .job = pending.id, .source = 0 }, state.connection.source) == null);
    const remote = try client.call(.{ .pin_status = .{ .object = bundle.retention.?.binding.interpretation.object, .owner = bundle.retention.?.binding.owner } });
    defer remote.deinit();
    try t.expect(remote.value.result.pin_state.handle == null);
}

pub const RelationalHost = struct {
    bundle: q.RelationalBundle,
    bytes: []const u8,
    reference: s.PublicationReference,
    clients: []const c.DirectTableClient,
    workspace: []u8,
    exchanged: bool = false,
    named: ?app.NamedRelational = null,
    recovery_seed: ?u8 = null,
    pub const correlation_key = p.Value.init("direct-relational-correlation") catch unreachable;
    pub const wake_key = p.Value.init("direct-relational-wake") catch unreachable;
    pub const collected_key = p.Value.init("direct-relational-collected") catch unreachable;
    fn handle(raw: ?*anyopaque, turn: *s.Turn, frame: s.Frame) anyerror!void {
        const self: *@This() = @ptrCast(@alignCast(raw.?));
        const local = (s.Frame.source(turn.delivery.input) catch 0) == turn.delivery.pid;
        const external = switch (turn.delivery.input.origin) {
            .external => |origin| origin.principal == 101,
            else => false,
        };
        if (frame.kind == .reply) return;
        if (frame.kind == .call) {
            if (!local) return error.AccessDenied;
            if (self.named) |named| {
                _ = try named.activate(turn, try app.NamedRelationalRecords.Activation.decode(frame.payload), self.clients, self.workspace);
                return;
            }
            if (self.bundle.plan.lifetime == .maintained) {
                _ = try q.RelationalMaintenance.start(turn, try s.PublicationReference.decode(frame.payload), self.clients, self.workspace);
            } else _ = try q.RelationalCapture.start(turn, try s.PublicationReference.decode(frame.payload), self.clients, self.workspace);
            return;
        }
        if (frame.kind != .cast) return error.InvalidProofFrame;
        if (std.mem.eql(u8, frame.payload.slice(), "prime")) {
            if (!external) return error.AccessDenied;
            return; // Commit the GenServer's initial framework state separately.
        }
        if (self.named) |named| {
            const payload = frame.payload.slice();
            if (std.mem.startsWith(u8, payload, "NRI1") or std.mem.startsWith(u8, payload, "NRU1") or std.mem.startsWith(u8, payload, "NRG1") or std.mem.startsWith(u8, payload, "NRT1")) return named.control(turn, self.workspace);
            if (std.mem.startsWith(u8, payload, "NRA1")) {
                if (!external) return error.AccessDenied;
                _ = try app.NamedRelationalRecords.Activation.decode(frame.payload);
                const correlation = try turn.call(turn.delivery.pid, frame.payload, null);
                try turn.write(correlation_key, q.UnifiedRecords.identityValue(correlation));
                return;
            }
        }
        if (std.mem.eql(u8, frame.payload.slice(), "configure")) {
            if (!external) return error.AccessDenied;
            if (self.named) |named| return named.initialize(turn);
            try q.RelationalCapture.setPolicy(turn, .{ .peer = turn.delivery.pid, .requests = turn.view.resource, .principal = 101, .revision = 1, .request = try self.bundle.fingerprint(), .allow = true });
            return;
        }
        if (std.mem.eql(u8, frame.payload.slice(), "upload")) {
            if (!local and !external) return error.AccessDenied;
            const ready = try s.PublicationUpload.step(turn, .{ .domain = .query_request, .namespace = self.reference.namespace, .identity_key = q.RelationalRecords.key('u', self.reference.namespace, 0), .identity = try self.reference.encode(), .limits = .{ .record_bytes = q.RelationalBundle.max_bytes, .staging_bytes = q.RelationalBundle.max_bytes, .staging_records = 1 }, .records = &.{.{ .id = 1, .spec = self.reference.spec, .bytes = self.bytes }} });
            if (ready) {
                if (self.named != null) return;
                const correlation = try turn.call(turn.delivery.pid, try self.reference.encode(), null);
                try turn.write(correlation_key, q.UnifiedRecords.identityValue(correlation));
                if (self.exchanged) try q.RelationalMaintenance.selectExchanges(turn, .{ .peer = turn.delivery.pid, .correlation = correlation }, self.reference);
            } else try turn.cast(turn.delivery.pid, frame.payload);
            return;
        }
        if (self.bundle.plan.lifetime == .maintained) {
            if (external) {
                const correlation = try q.UnifiedRecords.readIdentity((try turn.read(correlation_key)).?);
                const identity: q.RelationalMaintenanceRecords.Identity = .{ .peer = turn.delivery.pid, .correlation = correlation };
                if (std.mem.eql(u8, frame.payload.slice(), "wake")) {
                    _ = try q.RelationalMaintenance.wake(turn, identity, self.clients, self.workspace);
                    try turn.write(wake_key, q.UnifiedRecords.identityValue(turn.delivery.input.position));
                    return;
                }
                if (std.mem.eql(u8, frame.payload.slice(), "close")) return q.RelationalMaintenance.close(turn, identity, .cancelled, null);
                if (std.mem.eql(u8, frame.payload.slice(), "retire")) return q.RelationalMaintenance.close(turn, identity, .retired, null);
            }
            if (!local) return error.AccessDenied;
            _ = try q.RelationalMaintenance.advance(turn, try q.RelationalMaintenanceRecords.Continuation.decode(frame.payload), self.clients, self.workspace);
            return;
        }
        if (std.mem.eql(u8, frame.payload.slice(), "collect")) {
            if (!local and !external) return error.AccessDenied;
            const correlation = try q.UnifiedRecords.readIdentity((try turn.read(correlation_key)).?);
            const id = try q.UnifiedRecords.readIdentity((try turn.read(q.RelationalRecords.key('i', turn.delivery.pid, correlation))).?);
            if (try q.RelationalCapture.collect(turn, id)) {
                try turn.write(collected_key, q.UnifiedRecords.identityValue(id));
            } else try turn.cast(turn.delivery.pid, frame.payload);
            return;
        }
        if (!local) return error.AccessDenied;
        _ = try q.RelationalCapture.advance(turn, try q.UnifiedRecords.Continuation.decode(frame.payload), self.clients, self.workspace);
    }
    pub fn interface(self: *@This()) s.GenServer.Handler {
        return .{ .context = self, .handle = handle };
    }
};
pub fn relational(init: std.process.Init, client: c.DirectTableClient, admin: anytype) !void {
    try relationalCase(init, client, admin, false, false, false);
    try relationalCase(init, client, admin, true, false, false);
    try relationalCase(init, client, admin, true, false, true);
}
pub fn namedRelational(init: std.process.Init, client: c.DirectTableClient, admin: anytype) !void {
    try relationalCase(init, client, admin, false, true, false);
    try relationalCase(init, client, admin, true, true, false);
}
pub fn prepareNamed(init: std.process.Init, client: c.DirectTableClient, naming: app.NamedRelational, draft: app.NamedRelationalRecords.Draft, bundle: q.RelationalBundle) !std.json.Parsed(app.NamedRelationalPublication) {
    const Publication = app.NamedRelationalPublication;
    const alloc = init.arena.allocator();
    var registrations: [q.fuze.Relational.max_sources]Publication.Registration = undefined;
    var count: usize = 0;
    for (bundle.sources, 0..) |_, index| {
        if (try bundle.sourceOrdinal(index) != index) continue;
        registrations[count] = .{ .connection = client.connection, .operation = 4000000 + naming.configuration.scope.resource * 100 + draft.expected * 10 + count };
        count += 1;
    }
    var prepared = try Publication.prepare(alloc, naming.configuration.scope, draft, bundle, registrations[0..count]);
    defer prepared.deinit();
    const saved = try Publication.save(alloc, prepared.value);
    const args = try init.minimal.args.toSlice(alloc);
    const path = try std.fmt.allocPrint(alloc, "{s}/named-publication-{d}-{d}.json", .{ std.fs.path.dirname(args[3]) orelse ".", naming.configuration.scope.resource, draft.expected + 1 });
    {
        var atomic = try std.Io.Dir.cwd().createFileAtomic(init.io, path, .{ .replace = true, .permissions = .fromMode(0o600) });
        defer atomic.deinit(init.io);
        var buffer: [4096]u8 = undefined;
        var writer = atomic.file.writerStreaming(init.io, &buffer);
        try writer.interface.writeAll(saved);
        try writer.interface.flush();
        try atomic.file.sync(init.io);
        try atomic.replace(init.io);
    }
    try t.expectError(error.NamedQueryDependencyMissing, prepared.value.publication(alloc, &.{client}));
    for (0..q.fuze.Relational.max_sources + 1) |_| {
        const disk = try std.Io.Dir.cwd().readFileAlloc(init.io, path, alloc, .limited(Publication.max_saved_bytes));
        try t.expectEqualStrings(saved, disk);
        var restored = try Publication.load(alloc, disk);
        errdefer restored.deinit();
        restored.value.register(alloc, &.{client}) catch |err| {
            if (err != error.InvalidTableResponse) return err;
            restored.deinit();
            continue;
        };
        _ = try restored.value.publication(alloc, &.{client});
        return restored;
    }
    return error.NamedDependencyRecoveryPending;
}
pub fn retireNamed(init: std.process.Init, client: c.DirectTableClient, admin: anytype, host: *s.GenServer, behavior: *RelationalHost) !void {
    const naming = behavior.named.?;
    const Publication = app.NamedRelationalPublication;
    const alloc = init.arena.allocator();
    const args = try init.minimal.args.toSlice(alloc);
    const directory = std.fs.path.dirname(args[3]) orelse ".";
    const resources: s.client.ResourceReader = .{ .wire = client.authority, .realm = 42, .principal = 101, .key = client.key };
    for (1..3) |revision| {
        const path = try std.fmt.allocPrint(alloc, "{s}/named-publication-{d}-{d}.json", .{ directory, naming.configuration.scope.resource, revision });
        const saved = try std.Io.Dir.cwd().readFileAlloc(init.io, path, alloc, .limited(Publication.max_saved_bytes));
        var plan = try Publication.load(alloc, saved);
        defer plan.deinit();
        const reference = try plan.value.proposal.reference(naming.configuration.scope);
        try send(client, naming.configuration.scope.owner, try (app.NamedRelationalRecords.Control{ .retire = reference }).encode());
        for (0..1000) |_| {
            try relationalStep(init, client, admin, host, behavior);
            var reader = try resources.open(naming.configuration.scope.resource);
            if (try naming.retired(&reader, reference)) break;
        } else return error.NamedRetirementPending;
        var operations: [q.fuze.Relational.max_sources]u64 = undefined;
        var count: usize = 0;
        for (plan.value.bindings) |slot| if (slot) |binding| {
            operations[count] = binding.operation + 5000000;
            count += 1;
        };
        const removals = try plan.value.removals(alloc, operations[0..count]);
        const cleanup_path = try std.fmt.allocPrint(alloc, "{s}/named-removal-{d}-{d}.json", .{ directory, naming.configuration.scope.resource, revision });
        const cleanup = try p.Json.valueAlloc(alloc, removals);
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = cleanup_path, .data = cleanup });
        const restored = try p.Json.parseFromSlice(@TypeOf(removals), alloc, try std.Io.Dir.cwd().readFileAlloc(init.io, cleanup_path, alloc, .limited(16384)));
        defer restored.deinit();
        for (restored.value) |slot| if (slot) |binding| {
            const result = try client.call(.{ .dependency_operation = .{ .binding = binding, .command = .accept } });
            defer result.deinit();
            try t.expect(result.value.result.dependency_operation.outcome.changed);
            const recovered = try client.call(.{ .dependency_operation = .{ .binding = binding, .command = .inspect } });
            defer recovered.deinit();
            try t.expectEqualDeep(result.value.result.dependency_operation, recovered.value.result.dependency_operation);
        };
        // An original registration receipt cannot republish a removed edge.
        try plan.value.register(alloc, &.{client});
        try t.expectError(error.NamedQueryDependencyMissing, plan.value.publication(alloc, &.{client}));
        try t.expectEqualStrings(saved, try std.Io.Dir.cwd().readFileAlloc(init.io, path, alloc, .limited(Publication.max_saved_bytes)));
    }
}
pub fn namedDrop(client: c.DirectTableClient, name: []const u8, operation: u64, blocked: bool) !void {
    const lookup = try client.call(.{ .lookup = .{ .namespace = 1, .name = name } });
    defer lookup.deinit();
    const source = lookup.value.result.lookup.?;
    var drop: w.Ddl = .{ .binding = .{ .definition = g.current_definition, .identity = .{ .scope = client.connection.scope, .principal = 101, .operation = operation }, .target = source.interpretation.interpretation.object, .action = .drop, .expected_definition = source.interpretation.interpretation, .expected_data = source.position, .intent = @splat(0) }, .namespace = 1, .name = name, .action = .drop };
    drop.binding.intent = try drop.digest(client.allocator);
    const admitted = try client.call(.{ .admit_ddl = drop });
    defer admitted.deinit();
    if (blocked) return t.expectEqual(.dependency, admitted.value.result.ddl.rejected.reason);
    const committed = try client.call(.{ .operation = .{ .binding = drop.binding, .command = .execute, .steps = 8 } });
    defer committed.deinit();
    try t.expect(committed.value.result.ddl == .committed);
}
fn relationalStep(init: std.process.Init, client: c.DirectTableClient, admin: anytype, host: *s.GenServer, behavior: *RelationalHost) !void {
    if (try namedStep(init, host, behavior, admin) == .blocked) return host.handler_error orelse error.Blocked;
    const delivery = try client.authority.query(.{ .realm = 42, .principal = 0, .kind = .delivery }, try key(17));
    if (delivery.body.delivery.next) |next| _ = try admin.submit(.{ .deliver = next });
}
/// Persist the exact proposal before dispatch. The HTTP fixture loses the
/// accepted naming reply and replaces the node; recovery then rotates the
/// worker and reconstructs its host, without running the naming handler again.
pub fn namedStep(init: std.process.Init, host: *s.GenServer, behavior: *RelationalHost, admin: anytype) !s.GenServer.Step {
    const Saved = struct { definition: g.Definition, pending: s.client.Session.Pending };
    var seed: ?u8 = null;
    if (behavior.named != null and host.pending_kind == .commit) if (host.pending) |pending| {
        const turn = switch (pending.signed.request.command) {
            .turn => |value| value,
            .turn_with_versions => |value| value.turn,
            else => return error.InvalidNamedRecovery,
        };
        for (turn.mutations) |slot| if (slot) |mutation| if (mutation.value) |value| {
            if (std.mem.startsWith(u8, value.slice(), "NRD1")) seed = 201;
            if (std.mem.startsWith(u8, value.slice(), "NRP1")) seed = 202;
            if (std.mem.startsWith(u8, value.slice(), "NRT1")) seed = 203;
        };
    };
    const alloc = init.arena.allocator();
    const path = if (seed != null) path: {
        const args = try init.minimal.args.toSlice(alloc);
        const name = try std.fmt.allocPrint(alloc, "{s}/named-pending-{d}.json", .{ std.fs.path.dirname(args[3]) orelse ".", host.session.principal });
        var atomic = try std.Io.Dir.cwd().createFileAtomic(init.io, name, .{ .replace = true, .permissions = .fromMode(0o600) });
        defer atomic.deinit(init.io);
        var buffer: [4096]u8 = undefined;
        var output = atomic.file.writerStreaming(init.io, &buffer);
        var encoder: std.json.Stringify = .{ .writer = &output.interface };
        try p.Json.write(Saved{ .definition = g.current_definition, .pending = host.pending.? }, &encoder);
        try output.interface.flush();
        try atomic.file.sync(init.io);
        try atomic.replace(init.io);
        break :path name;
    } else null;
    const result = host.step(behavior.interface(), @intCast(std.Io.Clock.real.now(init.io).toMilliseconds() + 30000)) catch |err| recovery: {
        if (err != error.InvalidAuthorityResponse or seed == null) return err;
        const before = try std.Io.Dir.cwd().readFileAlloc(init.io, path.?, alloc, .limited(1024 * 1024));
        const saved = try p.Json.parseFromSlice(Saved, alloc, before);
        defer saved.deinit();
        try t.expectEqual(g.current_definition, saved.value.definition);
        try t.expectEqualDeep(host.pending.?, saved.value.pending);
        const fresh = try key(seed.?);
        const old = host.session;
        _ = try admin.submit(.{ .rotate_worker = .{ .pid = old.pid, .worker = old.principal, .expected_generation = old.generation, .expected_public_key = old.key.public_key.toBytes(), .expected_permissions = p.permission(.inspect) | p.permission(.execute) | p.permission(.publish), .public_key = fresh.public_key.toBytes() } });
        var stale = old;
        stale.key = fresh;
        try t.expectError(error.StaleActivation, stale.receive());
        // Rotation denies the old signature even for accepted work. Current
        // authority observes the exact old request; it must not re-sign it as
        // another mutation or infer acceptance from the published name.
        try t.expectError(error.AccessDenied, saved.value.pending.submit(old.client));
        const authority: s.client.AuthorizationClient = .{ .transport = old.client, .realm = old.realm, .principal = old.principal, .key = fresh };
        const receipt_observation = try authority.read(.{ .receipt = saved.value.pending.signed.request });
        try t.expect(receipt_observation.body.authorization.body.receipt != null);
        var altered = saved.value.pending.signed.request;
        switch (altered.command) {
            .turn => |*turn| turn.input += 1,
            .turn_with_versions => |*value| value.turn.input += 1,
            else => unreachable,
        }
        try t.expectError(error.Rejected, authority.read(.{ .receipt = altered }));
        try t.expectEqual(.ConflictingRetry, old.client.last_rejection.?);
        const after = try std.Io.Dir.cwd().readFileAlloc(init.io, path.?, alloc, .limited(1024 * 1024));
        try t.expectEqualStrings(before, after);
        const clients = try alloc.dupe(c.DirectTableClient, behavior.clients);
        for (clients) |*client| client.key = fresh;
        behavior.clients = clients;
        behavior.recovery_seed = seed;
        var session = old;
        session.key = fresh;
        session.generation += 1;
        host.* = try s.GenServer.init(session, "state");
        host.failure_policy = .stop;
        std.debug.print("Direct named recovery: principal={d} generation={d} original proposal recovered after node replacement and key rotation\n", .{ session.principal, session.generation });
        break :recovery .committed;
    };
    if (path) |name| try std.Io.Dir.cwd().deleteFile(init.io, name);
    return result;
}
fn relationalCase(init: std.process.Init, client: c.DirectTableClient, admin: anytype, independent: bool, named: bool, text: bool) !void {
    const alloc = init.arena.allocator();
    const principal: u64 = if (text) 180 else if (named) (if (independent) 152 else 151) else if (independent) 106 else 105;
    const seed: u8 = if (independent) 71 else 61;
    var worker = try provision(admin, principal, seed);
    const role = (try (s.client.AuthorizationClient{ .transport = client.authority, .realm = 42, .principal = 101, .key = client.key }).read(.identity)).body.authorization.body.identity.login_role;
    const left_name = if (text) "captured_text_left" else if (named) (if (independent) "named_left" else "named_join") else if (independent) "captured_left" else "captured_join";
    const right_name = if (text) "captured_text_right" else if (independent) (if (named) "named_right" else "captured_right") else left_name;
    const offset: u64 = if (text) 2000 else if (named) 1000 else 0;
    const left_operation = (if (independent) @as(u64, 619) else 617) + offset;
    if (text) {
        try textTable(client, left_name, 2063, 2619, "('Alpha',10),('aLPHA',20),('',30),(NULL,40),('Zulu',50)");
        try textTable(client, right_name, 2064, 2621, "('ALPHA',3),('alpha',5),(NULL,6),('',7)");
    } else {
        try table(alloc, client, role, (if (independent) @as(u64, 63) else 62) + offset, left_name, left_operation, if (named) 1 else 2);
        if (named) try separateSegments(alloc, client, left_name, left_operation + 100);
        if (independent) try table(alloc, client, role, 64 + offset, right_name, 621 + offset, 2);
    }
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .process, .id = worker.pid }, .grantee = role, .privileges = p.permission(.send) | p.permission(.inspect) } });
    worker.generation = (try admin.client.query(.{ .realm = 42, .principal = 0, .kind = .{ .process = worker.pid } }, try key(17))).body.process.process.generation;
    _ = try admin.submit(.{ .own = .{ .pid = worker.pid, .expected_generation = worker.generation, .worker = principal } });
    worker.generation += 1;
    const lookup = try client.call(.{ .lookup = .{ .namespace = 1, .name = left_name } });
    defer lookup.deinit();
    const definition = lookup.value.result.lookup.?;
    var source = try q.TableSource.from(init.gpa, client.connection, definition);
    defer source.deinit();
    var schema = try q.fuze.TableSchema.decode(alloc, try definition.schema.decode(alloc, q.fuze.TableSchema.max_bytes));
    defer schema.deinit();
    const second = try client.call(.{ .lookup = .{ .namespace = 1, .name = right_name } });
    defer second.deinit();
    const right_definition = second.value.result.lookup.?;
    var right_source = try q.TableSource.from(init.gpa, client.connection, right_definition);
    defer right_source.deinit();
    var right_schema = try q.fuze.TableSchema.decode(alloc, try right_definition.schema.decode(alloc, q.fuze.TableSchema.max_bytes));
    defer right_schema.deinit();
    const declarations = [_]q.fuze.Relational.Source{
        .{ .alias = "a", .realm = 42, .resource = client.connection.scope.resource, .catalog = client.connection.scope.catalog, .owner = client.connection.audience, .schema = schema.schema },
        .{ .alias = "b", .realm = 42, .resource = client.connection.scope.resource, .catalog = client.connection.scope.catalog, .owner = client.connection.audience, .schema = right_schema.schema },
    };
    const sql = if (text) try std.fmt.allocPrint(alloc, "SELECT a.k, COUNT(*) AS n, COUNT(b.v) AS present, SUM(b.v) AS total FROM {s} a LEFT JOIN {s} b ON a.k = b.k WHERE a.k IS NULL OR a.k >= '' GROUP BY a.k", .{ left_name, right_name }) else try std.fmt.allocPrint(alloc, "SELECT COUNT(*) AS n FROM {s} a JOIN {s} b ON a.id = b.id WHERE a.id = 0 AND b.id = 0", .{ left_name, right_name });
    var syntax = try q.fuze.RelationalSql.parse(alloc, sql, null);
    defer syntax.deinit();
    const description: q.RelationalBundle = .{ .plan = try syntax.bind(&declarations, .captured, .{ .resident_bytes = q.RelationalCapture.resident_base + 8 * 1024 * 1024, .spill_bytes = 8 * 1024 * 1024, .result_bytes = 1024, .output_rows = 10, .work_steps = 10000, .source_pins = if (independent) 2 else 1 }, null), .sources = &.{ source.source, right_source.source } };
    const capture: q.Bundle.Capture = .{ .executor = principal, .operation = (if (independent) @as(u64, 623) else 616) + offset, .expected = definition.position };
    const right_capture: q.Bundle.Capture = .{ .executor = principal, .operation = (if (independent) @as(u64, 624) else 616) + offset, .expected = right_definition.position };
    const bundle = try description.authorizeCapture(alloc, .{ .transport = client.authority, .realm = 42, .principal = 101, .key = client.key }, &.{ client, client }, worker.pid, worker.resource, worker.pid, worker.resource, &.{ capture, right_capture });
    var bytes: [q.RelationalBundle.max_bytes]u8 = undefined;
    var executor = client;
    executor.connection.principal = principal;
    executor.key = try key(seed);
    const clients = [_]c.DirectTableClient{ executor, executor };
    var behavior: RelationalHost = .{ .bundle = bundle, .bytes = try bundle.encode(&bytes), .reference = try bundle.reference(worker.resource, 1), .clients = &clients, .workspace = try alloc.alloc(u8, 4 * 1024 * 1024) };
    if (named) behavior.named = .{ .configuration = .{ .scope = .{ .realm = 42, .resource = worker.resource, .owner = worker.pid, .namespace = 55 }, .administrator = 101, .records = 4096, .bytes = 32 * 1024 * 1024 } };
    var host = try s.GenServer.init(.{ .client = client.authority, .realm = 42, .principal = principal, .pid = worker.pid, .generation = worker.generation, .key = executor.key }, "state");
    host.failure_policy = .stop;
    if (named) try send(client, worker.pid, try p.Value.init("prime"));
    try send(client, worker.pid, try p.Value.init("configure"));
    try send(client, worker.pid, try p.Value.init("upload"));
    const resources: s.client.ResourceReader = .{ .wire = client.authority, .realm = 42, .principal = 101, .key = client.key };
    var named_reference: ?app.NamedRelationalRecords.Reference = null;
    if (behavior.named) |naming| {
        for (0..1000) |_| {
            try relationalStep(init, client, admin, &host, &behavior);
            var reader = try resources.open(worker.resource);
            const descriptor = behavior.reference.publication().inspect(&reader, behavior.reference.record) catch |err| {
                if (err == error.PublicationNotFound or err == error.PublicationUninitialized or err == error.RecordNotFound) continue;
                return err;
            };
            if (descriptor.state == .published) break;
        } else return error.NamedUploadPending;
        var reader = try resources.open(worker.resource);
        const name = try app.NamedRelationalRecords.Name.init("totals");
        try t.expect(try naming.lookup(&reader, name) == null);
        try t.expect(try q.RelationalCapture.policy(&reader, worker.pid) == null);
        var publication = try prepareNamed(init, client, naming, .{ .name = name, .object = 1001, .expected = 0, .peer = worker.pid, .request = behavior.reference }, bundle);
        defer publication.deinit();
        const control = try (try publication.value.publication(alloc, &.{client})).encode();
        try send(client, worker.pid, control);
        for (0..1000) |_| {
            try relationalStep(init, client, admin, &host, &behavior);
            reader = try resources.open(worker.resource);
            named_reference = try naming.lookup(&reader, name);
            if (named_reference != null) break;
        } else return error.NamedPublicationPending;
        try t.expectEqualDeep(try publication.value.proposal.reference(naming.configuration.scope), named_reference.?);
        try t.expect(try q.RelationalCapture.policy(&reader, worker.pid) == null);
        try t.expect(try reader.read(RelationalHost.correlation_key) == null);
        // Repeated definition reads do not activate or acquire source pins.
        const first = try naming.definition(&reader, named_reference.?);
        try t.expectEqualDeep(first, try naming.definition(&reader, named_reference.?));
        for (bundle.retention, 0..) |grant, i| {
            if (try bundle.sourceOrdinal(i) != i) continue;
            const status = try client.call(.{ .pin_status = .{ .object = grant.binding.interpretation.object, .owner = grant.binding.owner } });
            defer status.deinit();
            try t.expect(status.value.result.pin_state.handle == null);
        }
        try send(client, worker.pid, control);
        try send(client, worker.pid, try (app.NamedRelationalRecords.Control{ .authorize = .{ .reference = named_reference.?, .expected = 0, .principal = 101, .allow = true } }).encode());
        for (0..1000) |_| {
            try relationalStep(init, client, admin, &host, &behavior);
            reader = try resources.open(worker.resource);
            if (try q.RelationalCapture.policy(&reader, worker.pid)) |policy| {
                try t.expectEqual(@as(u64, 1), policy.revision);
                break;
            }
        } else return error.NamedAuthorizationPending;
        try t.expect(try reader.read(RelationalHost.correlation_key) == null);
        try send(client, worker.pid, try (app.NamedRelationalRecords.Activation{ .reference = named_reference.?, .policy_revision = 1 }).encode());
    }
    var replaced = false;
    var job_id: u64 = 0;
    for (0..10000) |attempt| {
        try relationalStep(init, client, admin, &host, &behavior);
        var reader = try resources.open(worker.resource);
        if (try reader.read(RelationalHost.correlation_key)) |value| {
            const correlation = try q.UnifiedRecords.readIdentity(value);
            if (try reader.read(q.RelationalRecords.key('i', worker.pid, correlation))) |index| {
                job_id = try q.UnifiedRecords.readIdentity(index);
                const stored = try q.RelationalCapture.job(&reader, job_id);
                if (attempt % 100 == 0) std.debug.print("Direct relational capture: independent={} attempt={d} phase={s} acquired={d} checkpoint={d} outputs={d}\n", .{ independent, attempt, @tagName(stored.phase), stored.acquired, stored.checkpoint, stored.outputs });
                if (!replaced and (if (text) stored.phase == .capturing and stored.checkpoint != 0 else stored.phase == .acquiring and stored.acquired == @as(u8, if (independent) 1 else 0))) {
                    worker.generation = host.session.generation;
                    executor.key = host.session.key;
                    _ = try admin.submit(.{ .own = .{ .pid = worker.pid, .expected_generation = worker.generation, .worker = principal } });
                    worker.generation += 1;
                    host = try s.GenServer.init(.{ .client = client.authority, .realm = 42, .principal = principal, .pid = worker.pid, .generation = worker.generation, .key = executor.key }, "state");
                    host.failure_policy = .stop;
                    replaced = true;
                }
                if (stored.phase == .failed or stored.phase == .denied) return error.RelationalQueryFailed;
                if (stored.phase == .complete) {
                    const retained = (try q.CapturedTablePin.observe(alloc, &reader, .{ .job = job_id, .source = 0 }, worker.pid)).?;
                    const other = try q.CapturedTablePin.observe(alloc, &reader, .{ .job = job_id, .source = 1 }, worker.pid);
                    if (retained.phase == .closed and (!independent or (other != null and other.?.phase == .closed))) break;
                }
            }
        }
    } else return error.RelationalQueryPending;
    try t.expect(replaced);
    var reader = try resources.open(worker.resource);
    if (behavior.named) |naming| {
        const stored = try q.RelationalCapture.job(&reader, job_id);
        try t.expectEqualDeep(named_reference.?, try naming.attribution(&reader, stored.destination, stored.policy_revision));
        try t.expectEqualDeep(behavior.reference, (try naming.definition(&reader, named_reference.?)).request);
        // A later named revision cannot relabel an already completed result or
        // silently replace its execution policy and original source grants.
        var publication = try prepareNamed(init, client, naming, .{ .name = named_reference.?.identity.name, .object = named_reference.?.identity.object, .expected = 1, .peer = worker.pid, .request = behavior.reference }, bundle);
        defer publication.deinit();
        try send(client, worker.pid, try (try publication.value.publication(alloc, &.{client})).encode());
        for (0..1000) |_| {
            try relationalStep(init, client, admin, &host, &behavior);
            reader = try resources.open(worker.resource);
            const current = (try naming.lookup(&reader, named_reference.?.identity.name)).?;
            if (current.identity.revision == 2) break;
        } else return error.NamedPublicationPending;
        try t.expectEqualDeep(named_reference.?, try naming.attribution(&reader, stored.destination, stored.policy_revision));
        try t.expectEqual(@as(u64, 1), (try q.RelationalCapture.policy(&reader, worker.pid)).?.revision);
    }
    try t.expectEqual(independent, try q.CapturedTablePin.observe(alloc, &reader, .{ .job = job_id, .source = 1 }, worker.pid) != null);
    const vector = try q.RelationalCaptured.Vector.decode(bundle, (try reader.read(q.RelationalRecords.key('v', job_id, 0))).?);
    try t.expectEqual(independent, vector.entries[0].partition != vector.entries[1].partition);
    const options: q.RelationalResult.Options = .{ .owner = worker.pid, .peer = worker.pid, .resource = worker.resource, .job = job_id, .requests = 2000 };
    const disclosure = try q.ResultDisclosure.prepare(.{ .transport = client.authority, .realm = 42, .principal = 101, .key = client.key }, try options.selection(bundle));
    const before_merge = if (named) blk: {
        const original = try q.RelationalResult.open(client.allocator, resources, bundle, options, disclosure, @splat(66));
        defer original.deinit();
        const first = try initialFreshness(client, original);
        try t.expect(first.count == 2 and vector.count == first.count);
        for (vector.entries[0..2], first.entries[0..2], bundle.sources) |cut, entry, captured_source| {
            try t.expectEqualDeep(captured_source.interpretation.interpretation, entry.interpretation);
            try t.expectEqual(cut.partition, entry.captured.partition);
            try t.expectEqual(cut.position, entry.captured.next_lsn);
        }
        try original.close();
        try mergeSource(init, client, first.entries[0], .{ left_operation + 1, left_operation + 100 });
        break :blk first;
    } else null;
    const result = try q.RelationalResult.open(client.allocator, resources, bundle, options, disclosure, @splat(67));
    defer result.deinit();
    if (behavior.named) |naming| {
        const retained_definition = try naming.capturedDefinition(result);
        try t.expectEqualDeep(named_reference.?, try retained_definition.reference());
        try t.expectEqual(@as(u64, 0), result.ordinal);
        var foreign = naming;
        foreign.configuration.scope.resource += 1;
        try t.expectError(error.NamedQueryChanged, foreign.capturedDefinition(result));
    }
    if (before_merge) |first| try freshnessProof(init, client, admin, role, independent, left_name, result, first);
    try capturedRows(result, text);
    if (named) try t.expectError(error.QueryClosed, result.freshness(&.{ client, client }));
    if (behavior.named) |naming| try t.expectError(error.QueryClosed, naming.capturedDefinition(result));
    const retained = try q.CapturedTablePin.source(alloc, &reader, .{ .job = job_id, .source = if (independent) 1 else 0 }, worker.pid);
    _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(retained.authority.table), .owner = 0 } });
    try t.expectError(error.CatalogDenied, q.RelationalResult.open(client.allocator, resources, bundle, options, disclosure, @splat(68)));
    _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(retained.authority.table), .owner = role } });
    const restored = try q.RelationalResult.open(client.allocator, resources, bundle, options, disclosure, @splat(69));
    defer restored.deinit();
    try capturedRows(restored, text);
    try t.expectError(error.AccessDenied, behavior.clients[0].call(.{ .lookup = .{ .namespace = 1, .name = right_name } }));
    if (named) {
        const current_name = if (independent) "freshness_independent" else "freshness_alias";
        const operation: u64 = 6000000 + worker.resource * 10;
        try namedDrop(client, current_name, operation, true);
        try retireNamed(init, client, admin, &host, &behavior);
        var current = try resources.open(worker.resource);
        try t.expectEqual(null, try behavior.named.?.lookup(&current, named_reference.?.identity.name));
        try t.expectEqualDeep(named_reference.?, try behavior.named.?.attribution(&current, worker.pid, 1));
        try namedDrop(client, current_name, operation + 1, false);
        const historical = try q.RelationalResult.open(client.allocator, resources, bundle, options, disclosure, @splat(70));
        defer historical.deinit();
        try t.expectEqualDeep(named_reference.?, try (try behavior.named.?.capturedDefinition(historical)).reference());
        var historical_output = (try historical.next()).?;
        defer historical_output.deinit();
        try t.expectEqual(@as(u128, 1), historical_output.cells[0].value.atom.unsigned);
        try t.expect(try historical.next() == null);
    }
    if (text) try textMaintenance(init, client, admin, role, description);
}

fn flushSource(client: c.DirectTableClient, name: []const u8) !void {
    const found = try client.call(.{ .lookup = .{ .namespace = 1, .name = name } });
    defer found.deinit();
    const table_info = found.value.result.lookup.?;
    const response = try client.call(.{ .flush = .{ .object = table_info.interpretation.interpretation.object, .through = table_info.position } });
    defer response.deinit();
    try t.expect(response.value.result.flush.complete);
}

fn separateSegments(allocator: std.mem.Allocator, client: c.DirectTableClient, name: []const u8, operation: u64) !void {
    try flushSource(client, name);
    const sql = try std.fmt.allocPrint(allocator, "INSERT INTO {s} VALUES (1)", .{name});
    var dml = try c.DirectTablePreparedDml.prepare(allocator, client, 1, sql, .transit, null);
    defer dml.deinit();
    var insertion = try dml.bind(allocator, client, operation, &.{}, .point, null);
    defer insertion.deinit();
    (try insertion.admit(client)).deinit();
    const inserted = try insertion.operation(client, .execute, 32);
    defer inserted.deinit();
    try t.expect(inserted.value.result.rows == .committed);
    try flushSource(client, name);
}

// Only the two explicit inspection pins control the node restarts in the
// Python peer. Neither pin belongs to the captured result or its worker.
fn segmentLocations(client: c.DirectTableClient, source: q.RelationalFreshness.Entry, inserts: [2]u64, through: p.DataLifecycle.Position, merged: bool) !void {
    const object = source.interpretation.object;
    const owner: p.DataLifecycle.Operation = .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = 90000 + 2 * object.object + @as(u64, @intFromBool(merged)) };
    const pin = try client.call(.{ .pin = .{ .object = object, .owner = owner, .expected = through } });
    defer pin.deinit();
    const snapshot: w.Snapshot = .{ .object = object, .handle = pin.value.result.pin };
    const response = try client.call(.{ .projection_locations = .{ .snapshot = snapshot, .after = null } });
    defer response.deinit();
    const page = response.value.result.projection_locations;
    try t.expect(page.count == 2 and page.next == null and page.total_rows == 2);
    try t.expectEqualDeep(snapshot.handle, page.snapshot);
    try t.expectEqualDeep(source.interpretation, page.logical.interpretation);
    for (inserts, 0..) |operation, i| {
        const entry = page.entries[i].?;
        const identity = try w.Rows.insertIdentity(.{ .scope = owner.scope, .principal = owner.principal, .operation = operation }, 0);
        try t.expectEqualDeep(identity, entry.identity);
        try t.expect(entry.location == .segment);
        const location = entry.location.segment;
        try t.expectEqual(if (merged) 3 else i + 1, location.id);
        try t.expectEqual(if (merged) i else 0, location.row);
        if (merged) try t.expectEqualDeep(page.entries[0].?.location.segment.content, location.content);
    }
    (try client.call(.{ .release = snapshot })).deinit();
}

fn mergeSource(init: std.process.Init, client: c.DirectTableClient, source: q.RelationalFreshness.Entry, inserts: [2]u64) !void {
    const request: w.Action = .{ .storage = .{ .object = source.interpretation.object, .pending_limit = 2 } };
    const before = try client.call(request);
    defer before.deinit();
    const initial = before.value.result.storage;
    const target = initial.maintenance.compaction_source_lsn;
    try t.expect(initial.next_segment == 3 and initial.maintenance.compacted_source_lsn < target);
    try t.expectEqual(source.current.?.changed_lsn, initial.changed_lsn);
    try segmentLocations(client, source, inserts, initial.position, false);
    const start = std.Io.Clock.awake.now(init.io);
    while (start.durationTo(std.Io.Clock.awake.now(init.io)).toSeconds() < 60) {
        const response = try client.call(request);
        defer response.deinit();
        const after = response.value.result.storage;
        try t.expectEqual(target, after.maintenance.compaction_source_lsn);
        try t.expectEqual(initial.changed_lsn, after.changed_lsn);
        if (after.maintenance.compaction_target == null and after.maintenance.compacted_source_lsn == target) {
            try t.expectEqual(@as(u64, 4), after.next_segment);
            try segmentLocations(client, source, inserts, after.position, true);
            std.debug.print("Table {d}: segments 1 and 2 merged into 3 at {d}, changed_lsn {d}\n", .{ source.interpretation.object.object, after.position.next_lsn, after.changed_lsn });
            return;
        }
        try std.Io.sleep(init.io, .fromMilliseconds(50), .awake);
    }
    return error.CompactionIncomplete;
}

fn initialFreshness(client: c.DirectTableClient, result: *q.RelationalResult) !q.RelationalFreshness {
    // The HTTP fault peer rejects two otherwise successful observations. Neither
    // generic conflict nor unavailability proves definition drift or freshness.
    try t.expectError(error.Conflict, result.freshness(&.{ client, client }));
    try t.expectEqual(p.ErrorCode.Conflict, client.service.last_rejection.?);
    try t.expectError(error.AuthorityUnavailable, result.freshness(&.{ client, client }));
    const first = try result.freshness(&.{ client, client });
    try t.expect(first.fresh());
    try t.expect(first.entries[0].current.?.accepted.next_lsn > first.entries[0].captured.next_lsn);
    return first;
}

fn expectPhysicalProgress(previous: q.RelationalFreshness, current: q.RelationalFreshness) !void {
    try t.expect(current.count == 2 and current.fresh());
    for (previous.entries[0..2], current.entries[0..2]) |before, after| {
        try t.expectEqualDeep(before.captured, after.captured);
        try t.expectEqualDeep(before.interpretation, after.interpretation);
        try t.expectEqual(before.current.?.changed_lsn, after.current.?.changed_lsn);
        if (before.captured.partition == previous.entries[0].captured.partition) {
            try t.expect(after.current.?.accepted.next_lsn > before.current.?.accepted.next_lsn);
        }
    }
}

fn freshnessProof(init: std.process.Init, client: c.DirectTableClient, admin: anytype, role: u64, independent: bool, name: []const u8, result: *q.RelationalResult, first: q.RelationalFreshness) !void {
    const merged = try result.freshness(&.{ client, client });
    try expectPhysicalProgress(first, merged);
    const operation: u64 = if (independent) 1800 else 1700;
    const mutations = @import("fixture_direct_maintained_query");
    // Accepted no-ops advance the log but not the source's logical-change mark.
    try mutations.mutation(init, client, name, operation, 999, false);
    const noop = try result.freshness(&.{ client, client });
    try expectPhysicalProgress(merged, noop);
    try mutations.mutation(init, client, name, operation + 1, 1, false);
    const changed = try result.freshness(&.{ client, client });
    try t.expect(!changed.fresh());
    try t.expectEqual(q.RelationalFreshness.State.stale, changed.entries[0].state);
    try t.expect(changed.entries[0].current.?.changed_lsn > first.entries[0].captured.next_lsn);
    try t.expectEqual(if (independent) q.RelationalFreshness.State.fresh else .stale, changed.entries[1].state);
    try t.expectEqualDeep(first.entries[0].interpretation, changed.entries[0].interpretation);

    const found = try client.call(.{ .lookup = .{ .namespace = 1, .name = name } });
    defer found.deinit();
    const definition = found.value.result.lookup.?;
    _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(definition.authorization), .owner = 0 } });
    try t.expectError(error.CatalogDenied, result.freshness(&.{ client, client }));
    _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(definition.authorization), .owner = role } });
    var rename: w.Ddl = .{ .binding = .{ .definition = g.current_definition, .identity = .{ .scope = client.connection.scope, .principal = 101, .operation = operation + 2 }, .target = definition.interpretation.interpretation.object, .action = .rename, .expected_definition = definition.interpretation.interpretation, .expected_data = definition.position, .intent = @splat(0) }, .namespace = 1, .name = name, .action = .{ .rename = if (independent) "freshness_independent" else "freshness_alias" } };
    rename.binding.intent = try rename.digest(init.arena.allocator());
    (try client.call(.{ .admit_ddl = rename })).deinit();
    const renamed = try client.call(.{ .operation = .{ .binding = rename.binding, .command = .execute, .steps = 8 } });
    defer renamed.deinit();
    try t.expect(renamed.value.result.ddl == .committed);
    const rebound = try result.freshness(&.{ client, client });
    try t.expect(!rebound.fresh());
    try t.expectEqual(q.RelationalFreshness.State.definition_changed, rebound.entries[0].state);
    try t.expect(rebound.entries[0].current == null);
    try t.expectEqualDeep(first.entries[0].interpretation, rebound.entries[0].interpretation);
    // The caller still verifies the original result under its retained cuts.
}

fn textTable(client: c.DirectTableClient, name: []const u8, object: u64, operation: u64, values: []const u8) !void {
    const allocator = client.allocator;
    const ddl_text = try std.fmt.allocPrint(allocator, "CREATE TABLE {s} (k TEXT COLLATE ASCII_CI, v BIGINT)", .{name});
    defer allocator.free(ddl_text);
    var ddl = try c.DirectTablePreparedDdl.prepare(allocator, client, 1, ddl_text, .transit, null);
    defer ddl.deinit();
    var creation = try ddl.bind(allocator, client, operation, object);
    defer creation.deinit();
    (try creation.table.admit(client)).deinit();
    const created = try creation.table.operation(client, .execute, 32);
    defer created.deinit();
    try t.expect(created.value.result.ddl == .committed);
    const insert_text = try std.fmt.allocPrint(allocator, "INSERT INTO {s} VALUES {s}", .{ name, values });
    defer allocator.free(insert_text);
    var dml = try c.DirectTablePreparedDml.prepare(allocator, client, 1, insert_text, .transit, null);
    defer dml.deinit();
    var insertion = try dml.bind(allocator, client, operation + 1, &.{}, .bulk, null);
    defer insertion.deinit();
    (try insertion.admit(client)).deinit();
    const inserted = try insertion.operation(client, .execute, 32);
    defer inserted.deinit();
    try t.expect(inserted.value.result.rows == .committed);
}
fn capturedRows(reader: *q.RelationalResult, text: bool) !void {
    if (!text) {
        var row = (try reader.next()).?;
        defer row.deinit();
        try t.expectEqual(@as(u128, 1), row.cells[0].value.atom.unsigned);
    } else {
        const keys = [_]?[]const u8{ null, "", "Alpha", "Zulu" };
        const counts = [_]u64{ 1, 1, 4, 1 };
        const present = [_]u64{ 0, 1, 4, 0 };
        const sums = [_]?i64{ null, 7, 16, null };
        var held: ?q.fuze.RelationalExecution.Output = null;
        defer if (held) |*row| row.deinit();
        for (keys, counts, present, sums) |key_value, count_value, nonnull, sum| {
            var row = (try reader.next()).?;
            defer row.deinit();
            if (key_value) |key_text| try t.expectEqualStrings(key_text, row.cells[0].value.atom.bytes) else try t.expect(row.cells[0] == .null);
            try t.expectEqual(@as(u128, count_value), row.cells[1].value.atom.unsigned);
            try t.expectEqual(@as(u128, nonnull), row.cells[2].value.atom.unsigned);
            if (sum) |value| try t.expectEqual(@as(i128, value), row.cells[3].value.atom.signed) else try t.expect(row.cells[3] == .null);
            if (held) |previous| try t.expectEqualStrings("Alpha", previous.identity.group.values[0].?.text);
            if (key_value != null and std.mem.eql(u8, key_value.?, "Alpha")) {
                held = row;
                row.buffer = .{};
                row.identity.group.buffer = .{};
            }
        }
    }
    try t.expect(try reader.next() == null);
}

fn textMaintenance(init: std.process.Init, client: c.DirectTableClient, admin: anytype, role: u64, description: q.RelationalBundle) !void {
    const allocator = client.allocator;
    const principal = 181;
    var worker = try provision(admin, principal, 74);
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .process, .id = worker.pid }, .grantee = role, .privileges = p.permission(.send) | p.permission(.inspect) } });
    worker.generation = (try admin.client.query(.{ .realm = 42, .principal = 0, .kind = .{ .process = worker.pid } }, try key(17))).body.process.process.generation;
    _ = try admin.submit(.{ .own = .{ .pid = worker.pid, .expected_generation = worker.generation, .worker = principal } });
    worker.generation += 1;
    var requested = description;
    requested.plan.lifetime = .maintained;
    requested.plan.budgets.resident_bytes = q.RelationalMaintenance.resident_base + 8 * 1024 * 1024;
    var captures: [2]q.Bundle.Capture = undefined;
    for ([_][]const u8{ "captured_text_left", "captured_text_right" }, 0..) |name, i| {
        const found = try client.call(.{ .lookup = .{ .namespace = 1, .name = name } });
        defer found.deinit();
        captures[i] = .{ .executor = principal, .operation = 3000 + i, .expected = found.value.result.lookup.?.position };
    }
    const bundle = try requested.authorizeCapture(allocator, .{ .transport = client.authority, .realm = 42, .principal = 101, .key = client.key }, &.{ client, client }, worker.pid, worker.resource, worker.pid, worker.resource, &captures);
    defer allocator.free(bundle.retention);
    var encoded: [q.RelationalBundle.max_bytes]u8 = undefined;
    var executor = client;
    executor.connection.principal = principal;
    executor.key = try key(74);
    const clients = [_]c.DirectTableClient{ executor, executor };
    const workspace = try allocator.alloc(u8, 4 * 1024 * 1024);
    defer allocator.free(workspace);
    var behavior: RelationalHost = .{ .bundle = bundle, .bytes = try bundle.encode(&encoded), .reference = try bundle.reference(worker.resource, 1), .clients = &clients, .workspace = workspace };
    var host = try s.GenServer.init(.{ .client = client.authority, .realm = 42, .principal = principal, .pid = worker.pid, .generation = worker.generation, .key = executor.key }, "state");
    host.failure_policy = .stop;
    try send(client, worker.pid, try .init("configure"));
    try send(client, worker.pid, try .init("upload"));
    const resources: s.client.ResourceReader = .{ .wire = client.authority, .realm = 42, .principal = 101, .key = client.key };
    var identity: q.RelationalMaintenanceRecords.Identity = undefined;
    var previous: ?q.RelationalRevision.Position = null;
    for (1..3) |revision| {
        var replaced = false;
        for (0..5000) |_| {
            try relationalStep(init, client, admin, &host, &behavior);
            var reader = try resources.open(worker.resource);
            const correlation = (try reader.read(RelationalHost.correlation_key)) orelse continue;
            identity = .{ .peer = worker.pid, .correlation = try q.UnifiedRecords.readIdentity(correlation) };
            const stored = q.RelationalMaintenance.head(&reader, identity) catch |err| {
                if (err == error.QueryNotFound) continue;
                return err;
            };
            if (stored.phase == .failed) return error.MaintainedQueryFailed;
            if (!replaced and stored.phase == .running) {
                // The captured basis is published before the first compute
                // checkpoint. Missing work here is the initial zero cursor.
                if (try reader.read(q.RelationalMaintenanceRecords.key('w', stored.id, revision, 0))) |saved| {
                    const work = try q.RelationalMaintenanceRecords.Work.decode(saved);
                    if (work.checkpoint != 0 and work.phase == .compute) {
                        _ = try admin.submit(.{ .own = .{ .pid = worker.pid, .expected_generation = host.session.generation, .worker = principal } });
                        var session = host.session;
                        session.generation += 1;
                        host = try s.GenServer.init(session, "state");
                        host.failure_policy = .stop;
                        replaced = true;
                    }
                }
            }
            if (stored.phase == .idle and stored.revision == revision) break;
        } else return error.MaintainedQueryPending;
        try t.expect(replaced);
        const options: q.RelationalRevision.Options = .{ .owner = worker.pid, .resource = worker.resource, .identity = identity, .revision = revision, .requests = 10000 };
        const disclosure = try q.ResultDisclosure.prepare(.{ .transport = client.authority, .realm = 42, .principal = 101, .key = client.key }, try options.selection(bundle));
        const result = try q.RelationalRevision.open(allocator, resources, bundle, options, disclosure, @splat(@intCast(190 + revision)));
        defer result.deinit();
        const expected_keys = [_]?[]const u8{ null, "", if (revision == 1) "Alpha" else "aLPHA", "Zulu" };
        for (expected_keys, 0..) |expected, index| {
            var event = (try result.next()) orelse return error.ExpectedTextRow;
            defer event.deinit();
            const row = event.row;
            if (expected) |value| try t.expectEqualStrings(value, row.cells[0].value.atom.bytes) else try t.expect(row.cells[0] == .null);
            try t.expectEqual(@as(u128, if (index == 2) (if (revision == 1) 4 else 2) else 1), row.cells[1].value.atom.unsigned);
        }
        try t.expect(try result.next() == null);
        const position = try result.checkpoint();
        if (previous) |before| {
            const next_options = try before.nextOptions(10000, null);
            const next_disclosure = try q.ResultDisclosure.prepare(.{ .transport = client.authority, .realm = 42, .principal = 101, .key = client.key }, try next_options.selection(bundle));
            const delta = try q.RelationalRevision.openNext(allocator, resources, bundle, before, next_disclosure, @splat(195), 10000, null);
            defer delta.deinit();
            std.debug.print("Direct text revision: revision={d} outputs={d} deltas={d}\n", .{ revision, delta.manifest.work.outputs, delta.manifest.work.deltas });
            var event = (try delta.next()) orelse return error.ExpectedTextDelta;
            defer event.deinit();
            const old_row = event.delta.before orelse return error.ExpectedTextDeltaBefore;
            const new_row = event.delta.after orelse return error.ExpectedTextDeltaAfter;
            try t.expectEqualStrings("Alpha", old_row.row.cells[0].value.atom.bytes);
            try t.expectEqualStrings("aLPHA", new_row.row.cells[0].value.atom.bytes);
            try t.expectEqual(std.math.Order.eq, try q.fuze.RelationalDelta.identityOrder(old_row.row.identity, new_row.row.identity, bundle.plan));
            try t.expect(try delta.next() == null);
            try t.expectEqualDeep(position, try delta.checkpoint());
        }
        previous = position;
        if (revision == 1) {
            // Remove only the earliest contributor. Equal collated identity must
            // retain a paired value change when its representative spelling changes.
            var deletion = try c.DirectTablePreparedDml.prepare(allocator, client, 1, "DELETE FROM captured_text_left WHERE v = 10", .transit, null);
            defer deletion.deinit();
            var intent = try deletion.bind(allocator, client, 3002, &.{}, .bulk, null);
            defer intent.deinit();
            (try intent.admit(client)).deinit();
            const deleted = try intent.operation(client, .execute, 32);
            defer deleted.deinit();
            try t.expect(deleted.value.result.rows == .committed);
            try send(client, worker.pid, try .init("wake"));
        }
    }
    try send(client, worker.pid, try .init("close"));
    for (0..100) |_| {
        try relationalStep(init, client, admin, &host, &behavior);
        var reader = try resources.open(worker.resource);
        const stored = try q.RelationalMaintenance.head(&reader, identity);
        if (stored.phase == .cancelled and stored.cleanup_cursor == stored.count) break;
    } else return error.MaintainedQueryPending;
}
