//! Selected lifecycle counterexamples against the real TablePartition owner
//! and token/routing traces against DirectCatalog and Queue owners.
//! Installed SQL and physical power loss have
//! separate owners; this adapter does not simulate them.
const std = @import("std");
const c = @import("transit_catalog");
const s = @import("transit_storage");
const p = @import("transit_protocol");
const f = @import("transit_fuze");
const a = c.TableAuthority;
const d = p.DataLifecycle;
const D = c.DirectCatalog;
const P = s.TablePartition;
const Event = enum {
    Init,
    Truncate,
    EmptyTruncate,
    Freeze,
    Accept,
    Commit,
    Retry,
    Cancel,
    Observe,
    LaterInsert,
    Crash,
    Recover,
    Fence,
    Execution,
    Inspection,
    LoseReply,
    Cleanup,
    TokenConflict,
    TokenIsolation,
    Submit1,
    Submit2,
    LoseReply1,
    LoseReply2,
    Rebind,
    Joined,
    RouteSame,
    RouteTables,
    RouteQueue,
    RouteAccounts,
    RoutePolicy,
    RouteDistinct,
    RouteQuota,
    Stage1,
    Stage2,
    Admit1,
    Admit2,
    Duplicate1,
    Duplicate2,
    Commit1,
    Commit2,
    Inspect,
    Revoke,
    Respond,
    Replace,
    RebuildCatalog,
    LoseBinding1,
    LoseBinding2,
};
const columns = [_]f.TableSchema.Column{
    .{ .id = 1, .name = "id", .type = .int64, .nullable = false },
    .{ .id = 2, .name = "value", .type = .int64, .nullable = false },
};
const schema: f.TableSchema.Schema = .{ .object = 7, .revision = 1, .next_column = 3, .columns = &columns, .primary_key = &.{1} };
const object: d.Object = .{ .scope = .{ .realm = 1, .resource = 2, .catalog = 3 }, .branch = 1, .object = 7 };
const Access = struct {
    allowed: bool = true,
    epoch: u64 = 1,
    fn acquire(context: *anyopaque) !P.Guard.Fence {
        const self: *Access = @ptrCast(@alignCast(context));
        if (!self.allowed) return error.PermissionDenied;
        return .{ .writer_epoch = self.epoch, .policy_epoch = 1 };
    }
    fn release(_: *anyopaque) void {}
    fn guard(self: *Access) P.Guard {
        return .{ .context = self, .acquire = acquire, .release = release };
    }
};
fn owner(allocator: std.mem.Allocator, wal: *s.LocalWal.LocalWal, objects: *s.LocalSegmentStore.LocalSegmentStore) !P {
    var table = try P.init(allocator, 17, .{ .object = object, .revision = 1, .schema = schema, .properties = "" }, wal.log(), objects.objectStore(), .{ .resident_pages = 1 });
    errdefer table.deinit();
    try table.recover();
    return table;
}
fn binding(table: *P, id: u64, action: d.Action) d.Binding {
    return .{ .definition = p.Growth.current_definition, .identity = .{ .scope = object.scope, .principal = 4, .operation = id }, .target = object, .action = action, .expected_definition = if (action == .create) null else table.root.interpretation, .expected_data = if (action == .create) null else .{ .partition = 17, .next_lsn = table.root.next_lsn }, .intent = @splat(7) };
}
fn insert(table: *P, access: *Access, id: i64, operation: u64) !void {
    const exact = binding(table, operation, .insert);
    const cells = [_]f.Types.Values.Cell{ .{ .value = .{ .atom = .{ .signed = id } } }, .{ .value = .{ .atom = .{ .signed = 1 } } } };
    const changes = [_]P.Change{.{ .put = .{ .row = .{ .identity = try s.TableDmlIntent.insertIdentity(exact.identity, 0), .cells = &cells }, .expect = .absent } }};
    const state = try table.commit(.{ .binding = exact, .interpretation = table.root.declared(), .changes = &changes, .ingestion = .point }, access.guard());
    if (state != .committed) return error.InsertNotCommitted;
}
fn expectedError(err: anyerror) ![]const u8 {
    return switch (err) {
        error.LostAcknowledgement, error.PermissionDenied, error.StaleWriterEpoch => @errorName(err),
        else => return err,
    };
}
fn replay(allocator: std.mem.Allocator, events: []const Event, out: *std.Io.Writer) !void {
    var wal = s.LocalWal.LocalWal.initMemory(allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(allocator);
    defer objects.deinit();
    var table = try owner(allocator, &wal, &objects);
    defer table.deinit();
    var access: Access = .{};
    _ = try table.apply(binding(&table, 1, .create), &.{}, .point, access.guard());
    const reset = events[0] == .Truncate or events[0] == .EmptyTruncate;
    const initial: u64 = if (events[0] == .EmptyTruncate) 0 else 2;
    if (initial != 0) {
        try insert(&table, &access, 1, 2);
        try insert(&table, &access, 2, 3);
    }
    const snapshot = try table.pin(.{ .scope = object.scope, .principal = 4, .operation = 4 }, .{ .partition = 17, .next_lsn = table.root.next_lsn }, access.guard());
    var compiled = try f.TableDml.compile(allocator, if (reset) "TRUNCATE TABLE events" else "UPDATE events SET value = 2", "events", schema, null);
    defer compiled.deinit();
    var exact = binding(&table, 10, if (reset) .truncate else .update);
    exact.intent = try compiled.plan.fingerprint(allocator);
    var execution = true;
    var inspection = true;
    var online = true;
    var epoch: u64 = 1;
    const initial_frontier = table.root.changed_lsn;
    var lost_reply = false;
    var first: ?P.Evidence = null;
    var last_error: []const u8 = "none";
    for (events) |event| {
        last_error = "none";
        access.allowed = execution;
        switch (event) {
            .Init, .LoseReply, .Truncate, .EmptyTruncate => {},
            .Freeze => {
                exact = binding(&table, 10, if (reset) .truncate else .update);
                exact.intent = try compiled.plan.fingerprint(allocator);
            },
            .Accept => {
                _ = table.admit(.{ .binding = exact, .interpretation = table.root.declared(), .changes = &.{}, .ingestion = .bulk, .statement = compiled.plan }, access.guard()) catch |err| blk: {
                    last_error = try expectedError(err);
                    break :blk P.OperationState.not_observed;
                };
            },
            .Commit, .Retry, .Cancel, .Observe => {
                if (!online) return error.UnmappedOfflineAction;
                access.allowed = if (event == .Observe or event == .Retry) inspection else execution;
                // The first completion reply is deliberately lost. Observation
                // below must recover the exact receipt, including after retry.
                table.lose_reply = event == .Commit and first == null;
                const result = (switch (event) {
                    .Commit => table.commit(.{ .binding = exact, .interpretation = table.root.declared(), .changes = &.{}, .ingestion = .bulk, .statement = compiled.plan }, access.guard()),
                    .Cancel => table.cancel(exact, access.guard()),
                    else => table.operationState(exact, access.guard()),
                }) catch |err| blk: {
                    last_error = try expectedError(err);
                    break :blk P.OperationState.not_observed;
                };
                if (std.mem.eql(u8, last_error, "LostAcknowledgement")) lost_reply = true;
                table.lose_reply = false;
                if (result == .committed) {
                    if (first) |original| if (!std.meta.eql(original, result.committed)) return error.ChangedOriginalOutcome;
                }
            },
            .LaterInsert => {
                var current: Access = .{ .epoch = epoch };
                try insert(&table, &current, 3, 20);
            },
            .Execution => execution = !execution,
            .Inspection => inspection = !inspection,
            .Fence => {
                epoch = 2;
                try wal.fenceEpochs(17, epoch, 1);
            },
            .Crash => {
                online = false;
            },
            .Recover => {
                table.deinit();
                table = try owner(allocator, &wal, &objects);
                access.epoch = epoch;
                online = true;
            },
            .Cleanup => {
                var current: Access = .{ .epoch = epoch };
                _ = try table.checkpoint(.{ .partition = 17, .next_lsn = table.root.next_lsn }, current.guard());
            },
            else => return error.UnmappedWriteLifecycleAction,
        }
        // An uncertain append poisons the owner. Reconstruct it before the
        // oracle reads; this extra recovery is recorded in the model guide.
        if (table.recovery_required) try table.recover();
        // Independent inspection for the oracle, never caller disclosure.
        var auditor: Access = .{ .epoch = epoch };
        const state = try table.operationState(exact, auditor.guard());
        if (state == .committed) {
            if (first) |original| {
                if (!std.meta.eql(original, state.committed)) return error.ChangedOriginalOutcome;
            } else first = state.committed;
        }
    }
    var auditor: Access = .{ .epoch = epoch };
    const state = try table.operationState(exact, auditor.guard());
    var rows: [3]i128 = @splat(0);
    var after: ?s.TreeStore.pages.Key = null;
    while (true) {
        const batch = try table.scan(table.root, after);
        for (batch.entries) |slot| if (slot) |entry| {
            var row = try table.readRow(allocator, table.root, entry.key, entry.value);
            defer row.deinit();
            const index = row.row().cells[0].value.atom.signed - 1;
            if (index < 0 or index >= rows.len or rows[@intCast(index)] != 0) return error.UnexpectedRow;
            rows[@intCast(index)] = row.row().cells[1].value.atom.signed;
        };
        after = batch.next orelse break;
    }
    var retained = try table.scanSnapshot(allocator, snapshot, null, .{}, auditor.guard());
    defer retained.deinit();
    if (retained.total_rows != initial) return error.RetainedSnapshotChanged;
    for (retained.rows) |slot| if (slot) |row| {
        if (row.row().cells[1].value.atom.signed != 1) return error.RetainedSnapshotChanged;
    };
    try std.json.Stringify.value(.{ .rows = rows, .decision = @tagName(state), .matched = if (state == .committed) state.committed.outcome.matched else 0, .changed = if (state == .committed) state.committed.outcome.affected else 0, .last_error = last_error, .retained_rows = retained.total_rows, .advanced = table.root.changed_lsn > initial_frontier, .lost_reply = lost_reply }, .{}, out);
    try out.writeByte('\n');
}

const cat_scope: d.Scope = .{ .realm = 1, .resource = 3, .catalog = 1 };
const cat_profile: a.Profile = .{ .database_domain = 1, .schema_domain = 2, .table_domain = 3, .stream_domain = 31, .queue_domain = 32, .kv_domain = 33, .connection_domain = 34, .source_domain = 35, .sink_domain = 36, .database = 4, .initial_schema = 1, .initial_schema_authority = 5 };
const CatAccess = struct {
    allowed: bool = true,
    epoch: u64 = 1,
    const Context = struct { access: *CatAccess, requested: p.Authorization.Guard };
    fn make(raw: *anyopaque, allocator: std.mem.Allocator, requested: p.Authorization.Guard, prerequisite: ?p.Authorization.Guard) !P.Guard {
        if (prerequisite != null) return error.CatalogDenied;
        try requested.validate();
        const result = try allocator.create(Context);
        result.* = .{ .access = @ptrCast(@alignCast(raw)), .requested = requested };
        return .{ .context = result, .acquire = acquire, .release = release };
    }
    fn acquire(raw: *anyopaque) !P.Guard.Fence {
        const ctx: *Context = @ptrCast(@alignCast(raw));
        if (!ctx.access.allowed) return error.CatalogDenied;
        return .{ .writer_epoch = ctx.access.epoch, .policy_epoch = 1 };
    }
    fn release(_: *anyopaque) void {}
    fn registered(_: *anyopaque, kind: a.Kind, id: u64) !?p.Authorization.Object {
        const native: u64 = switch (kind) {
            .database => cat_profile.database,
            .schema => if (id == 1) cat_profile.initial_schema_authority else 20000 + id,
            .table, .queue => 100 + id,
            .stream, .kv, .connection, .source, .sink => return null,
        };
        return .{
            .reference = a.reference(native),
            .owner = 0,
            .registrar = 1,
            .actions = a.actions(kind),
            .domain = cat_profile.domain(kind),
            .binding = try a.binding(cat_scope, kind, id),
            .parent = switch (kind) {
                .database => null,
                .schema => a.reference(cat_profile.database),
                .table, .queue => a.reference(cat_profile.initial_schema_authority),
                .stream, .kv, .connection, .source, .sink => return null,
            },
            .revision = 1,
        };
    }
    fn policy(self: *CatAccess) D.Policy {
        return .{ .context = self, .subject = .{ .accepted = .{ .pid = 3, .input = 1, .principal = 1 } }, .make_guard = make, .registered = registered };
    }
};

fn initCatalog(allocator: std.mem.Allocator, wal: *s.LocalWal.LocalWal, objects: *s.LocalSegmentStore.LocalSegmentStore) !D {
    return openCatalog(allocator, wal.log(), wal.log(), objects);
}

fn openCatalog(allocator: std.mem.Allocator, control: s.TransitLog.Log, data: s.TransitLog.Log, objects: *s.LocalSegmentStore.LocalSegmentStore) !D {
    const cfg: D.Configuration = .{ .scope = cat_scope, .branch = 1, .partition = 1, .audience = 3, .authority = cat_profile, .database_name = try a.Name.init("main"), .initial_schema_name = try a.Name.init("public") };
    var catalog = try D.init(allocator, cfg, control, objects.objectStore(), data, objects.objectStore(), .{ .resident_pages = 1, .table = .{ .resident_pages = 1 } });
    errdefer catalog.deinit();
    try catalog.recover();
    return catalog;
}

fn createCatTable(allocator: std.mem.Allocator, catalog: *D, access: *CatAccess, object_id: u64, operation: u64, name: []const u8) !void {
    const tbl_schema: f.TableSchema.Schema = .{ .object = object_id, .revision = 1, .next_column = 3, .columns = &columns, .primary_key = &.{1} };
    const intent: D.Intent = .{ .kind = .table, .namespace = 1, .name = try a.Name.init(name), .action = .{ .create = .{ .schema = tbl_schema, .owner = 0 } } };
    const req: D.Request = .{
        .binding = .{ .definition = p.Growth.current_definition, .identity = .{ .scope = cat_scope, .principal = 1, .operation = operation }, .target = .{ .scope = cat_scope, .branch = 1, .object = object_id }, .action = .create, .expected_definition = null, .expected_data = null, .intent = try intent.digest(allocator) },
        .intent = intent,
    };
    _ = try catalog.admit(req, access.policy());
    _ = try catalog.perform(req.binding, access.policy());
    _ = try catalog.settle(req.binding, access.policy());
}

fn renameCatTable(allocator: std.mem.Allocator, catalog: *D, access: *CatAccess, from: []const u8, to: []const u8, operation: u64) !void {
    var view = (try catalog.resolve(allocator, 1, try a.Name.init(from), access.policy())).?;
    defer view.deinit();
    const intent: D.Intent = .{ .kind = .table, .namespace = 1, .name = view.properties.name, .action = .{ .rename = try a.Name.init(to) } };
    const req: D.Request = .{
        .binding = .{ .definition = p.Growth.current_definition, .identity = .{ .scope = cat_scope, .principal = 1, .operation = operation }, .target = view.table.root.interpretation.object, .action = .rename, .expected_definition = view.table.root.interpretation, .expected_data = null, .intent = try intent.digest(allocator) },
        .intent = intent,
    };
    _ = try catalog.admit(req, access.policy());
    _ = try catalog.perform(req.binding, access.policy());
    _ = try catalog.settle(req.binding, access.policy());
}

const RowProposal = struct {
    account: u8 = 1,
    token: u8 = 1,
    fingerprint: u8 = 1,
    primary_key: i64 = 101,
};
fn makeRowTokenBinding(allocator: std.mem.Allocator, catalog: *D, access: *CatAccess, name: []const u8, operation: u64, proposal: RowProposal) !c.DirectClientToken.Binding {
    var view = (try catalog.resolve(allocator, 1, try a.Name.init(name), access.policy())).?;
    defer view.deinit();
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const connection: c.DirectTableProtocol.Connection = .{ .scope = cat_scope, .branch = 1, .audience = 3, .principal = 1, .role = null };
    const scratch = try alloc.alloc(u8, 4096);
    const tbl_schema = view.table.declaration.schema.schema;
    const wire_schema = try c.DirectTableProtocol.Binary.encode(alloc, try tbl_schema.encode(scratch));
    const orig_binding: d.Binding = .{
        .definition = p.Growth.current_definition,
        .identity = .{ .scope = cat_scope, .principal = 1, .operation = operation },
        .target = view.table.root.interpretation.object,
        .action = .insert,
        .expected_definition = view.table.root.interpretation,
        .expected_data = null,
        .intent = @splat(0),
    };
    const cells = [_]f.Types.Values.Cell{
        .{ .value = .{ .atom = .{ .signed = proposal.primary_key } } },
        .{ .value = .{ .atom = .{ .signed = 1 } } },
    };
    const row: f.TableRow.Row = .{ .identity = try c.DirectTableProtocol.Rows.insertIdentity(orig_binding.identity, 0), .cells = &cells };
    const encoded_row = try row.encode(tbl_schema, scratch);
    const changes = [_]c.DirectTableProtocol.RowChange{.{ .insert = try c.DirectTableProtocol.Binary.encode(alloc, encoded_row) }};
    var work: c.DirectTableProtocol.Rows = .{
        .binding = orig_binding,
        .interpretation = view.table.root.declared(),
        .schema = wire_schema,
        .changes = &changes,
        .ingestion = .point,
    };
    work.binding.intent = try work.digest(alloc);
    var intent = try c.DirectTableIntent.create(allocator, connection, .{ .rows = work });
    defer intent.deinit();
    return .{
        .key = .{ .definition = p.Growth.current_definition, .connection = connection, .account = @splat(proposal.account), .token = @splat(proposal.token) },
        .fingerprint = @splat(proposal.fingerprint),
        .intent = .{ .table = try c.DirectTableIntentStore.stage(catalog.data_objects, &intent, 1) },
    };
}

fn replayTokens(allocator: std.mem.Allocator, isolation: bool, events: []const Event, out: *std.Io.Writer) !void {
    var wal = s.LocalWal.LocalWal.initMemory(allocator);
    defer wal.deinit();
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(allocator);
    defer objects.deinit();
    var catalog = try initCatalog(allocator, &wal, &objects);
    defer catalog.deinit();
    var access: CatAccess = .{};
    try catalog.initialize(access.policy());
    try createCatTable(allocator, &catalog, &access, 1, 10, "table_1");
    try createCatTable(allocator, &catalog, &access, 2, 11, "table_2");

    const b1 = try makeRowTokenBinding(allocator, &catalog, &access, "table_1", 101, .{});
    const b2 = if (isolation)
        try makeRowTokenBinding(allocator, &catalog, &access, "table_1", 102, .{ .account = 2 })
    else
        try makeRowTokenBinding(allocator, &catalog, &access, "table_2", 102, .{ .primary_key = 102, .fingerprint = 2 });

    var replies: [2]u64 = .{ 0, 0 };
    var target1: u64 = 0;
    var retained = true;
    var last_error: []const u8 = "none";

    for (events) |event| {
        last_error = "none";
        switch (event) {
            .Init => {},
            .Submit1, .Submit2 => {
                const idx: usize = if (event == .Submit1) 0 else 1;
                const req = if (idx == 0) b1 else b2;
                if (catalog.clientToken(.{ .bind = req }, access.policy())) |rec| {
                    const op = rec.?.binding.intent.table.binding.identity.operation;
                    replies[idx] = if (op == 101) 1 else 2;
                    if (idx == 0) target1 = rec.?.binding.intent.table.binding.target.object;
                } else |err| switch (err) {
                    error.ClientTokenConflict => {
                        replies[idx] = 3;
                        last_error = "ClientTokenConflict";
                    },
                    else => return err,
                }
            },
            .LoseReply1 => replies[0] = 0,
            .LoseReply2 => replies[1] = 0,
            .Rebind => {
                try renameCatTable(allocator, &catalog, &access, "table_1", "table_tmp", 20);
                try renameCatTable(allocator, &catalog, &access, "table_2", "table_1", 21);
                try renameCatTable(allocator, &catalog, &access, "table_tmp", "table_2", 22);
            },
            .Recover => {
                const count_before = catalog.store.root.client_token_count;
                catalog.deinit();
                catalog = try initCatalog(allocator, &wal, &objects);
                retained = retained and (catalog.store.root.client_token_count == count_before);
                if (count_before > 0) {
                    retained = retained and ((try catalog.clientToken(.{ .lookup = b1.key }, access.policy())) != null);
                }
            },
            else => return error.UnmappedTokenAction,
        }
    }
    try std.json.Stringify.value(.{
        .replies = replies,
        .retained = retained,
        .target1 = target1,
        .unique_tokens = catalog.store.root.client_token_count,
        .last_error = last_error,
    }, .{}, out);
    try out.writeByte('\n');
}

// Direct Queue fixture for a real competing workload binding. The same Catalog,
// WAL and object store own both proposals, including after reconstruction.
fn makeEnqueue(allocator: std.mem.Allocator, catalog: *D, access: *CatAccess) !c.DirectClientToken.Binding {
    const intent: c.DirectLog.Intent = .{ .kind = .queue, .namespace = 1, .name = try .init("jobs"), .action = .{ .create = .{
        .owner = 0,
        .schema = .{ .object = 10, .revision = 1, .next_column = 2, .columns = columns[0..1], .primary_key = &.{} },
        .configuration = .{
            .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 },
            .retention = .{ .max_age_ms = null },
            .policy = .{ .queue = .{ .ordering = .unordered, .key_column = null, .lease_ms = 100, .maximum_lease_ms = 1000, .maximum_attempts = 5, .backoff = .{ .initial_ms = 10, .maximum_ms = 1000, .multiplier = 2 }, .dead_letter = null } },
        },
        .limits = .{ .append_rows = 128, .append_bytes = 1024 * 1024, .claim_rows = 16, .read_rows = 128, .read_bytes = 1024 * 1024, .active_leases = 64, .waiters = 64, .timer_steps = 64 },
    } } };
    const request: c.DirectLog.Request = .{ .intent = intent, .binding = .{
        .definition = p.Growth.current_definition,
        .identity = .{ .scope = cat_scope, .principal = 1, .operation = 12 },
        .target = .{ .scope = cat_scope, .branch = 1, .object = 10 },
        .action = .create,
        .expected_definition = null,
        .expected_data = null,
        .intent = try intent.digest(allocator),
    } };
    const policy = access.policy();
    _ = try catalog.admitLog(request, policy);
    const definition = (try catalog.logOperation(request.binding, .execute, policy)).operation.resulting.?;
    const connection: c.DirectTableProtocol.Connection = .{ .scope = cat_scope, .branch = 1, .audience = 3, .principal = 1, .role = null };
    const identity: d.Operation = .{ .scope = cat_scope, .principal = 1, .operation = 102 };
    var bytes: [8192]u8 = undefined;
    const payload = try s.LogBatch.encode(intent.action.create.schema, identity, .queue, &.{.{ .cells = &.{.{ .value = .{ .atom = .{ .signed = 42 } } }} }}, &bytes);
    const encoded = try c.DirectTableProtocol.Binary.encode(allocator, payload);
    defer allocator.free(encoded.base64);
    const append: p.StreamQueue.Append = .{
        .target = .{ .definition = p.Growth.current_definition, .interpretation = definition.stored.declaration.interpretation, .partition = 0 },
        .operation = identity,
        .kind = .queue,
        .producer = null,
        .rows = 1,
        .payload = s.LogBatch.content(payload),
    };
    const wire = try c.DirectTableProtocol.Binary.encode(allocator, try intent.action.create.schema.encode(&bytes));
    defer allocator.free(wire.base64);
    var saved = try c.DirectWorkloadIntent.create(allocator, connection, .{ .declaration = definition, .schema = wire }, .{ .queue = .{ .work = .{ .enqueue = append }, .payload = encoded } });
    defer saved.deinit();
    const reference = try saved.reference(@splat(1));
    try reference.record.requireSame(try c.DirectRecord.store(catalog.data_objects, reference.record.scope, c.DirectWorkloadIntent.format, saved.bytes));
    return .{ .key = .{ .definition = p.Growth.current_definition, .connection = connection, .account = @splat(1), .token = @splat(1) }, .fingerprint = @splat(2), .intent = .{ .workload = reference }, .budget = .{ .bytes = try reference.reservationBytes() } };
}

fn now(_: *anyopaque) !?s.LogTime.Sample {
    return .exact(100);
}
fn queue(allocator: std.mem.Allocator, catalog: *D, policy: D.Policy, request: c.DirectQueue.Request) !c.DirectQueue.Result {
    var scratch: std.heap.ArenaAllocator = .init(allocator);
    defer scratch.deinit();
    var cached: ?c.DirectQueue.Cached = null;
    defer if (cached) |*value| value.deinit();
    return c.DirectQueue.apply(scratch.allocator(), allocator, catalog, &cached, .{
        .resident_pages = 1,
        .batch_bytes = 8192,
        .key_bytes = 256,
        .tail = .{ .slots = 1, .borrow_slots = 2, .slot_bytes = 8192, .resident_bytes = 16384 },
    }, .{ .clock = .{ .context = catalog, .read = now } }, request, policy);
}
fn inspectQueue(_: *anyopaque, allocator: std.mem.Allocator, catalog: *D, policy: D.Policy, work: c.DirectWorkloadIntent.Work) !c.DirectWorkloadIntent.Reader.Result {
    return .{ .queue = try queue(allocator, catalog, policy, .{ .operation = work.queue.work }) };
}

fn checkCommitted(result: P.OperationState) !void {
    if (result != .committed or result.committed.outcome.matched != 1 or result.committed.outcome.affected != 1) return error.WrongOriginalCounts;
}

// Inspect the stored winner, never the proposed operation, even if the two
// requests have identical SQL. A retry must preserve its data receipt.
fn executeOriginal(allocator: std.mem.Allocator, catalog: *D, policy: D.Policy, receipt: c.DirectClientToken.Receipt) !void {
    var scratch: std.heap.ArenaAllocator = .init(allocator);
    defer scratch.deinit();
    switch (receipt.binding.intent) {
        .table => |reference| {
            const before = try catalog.rowStatus(reference.binding, policy);
            const terminal = try catalog.applySavedRows(scratch.allocator(), reference, policy);
            try checkCommitted(terminal);
            if (before == .committed and !std.meta.eql(before, terminal)) return error.ChangedOriginalOutcome;
        },
        .workload => |reference| {
            var frozen = try c.DirectWorkloadIntent.load(allocator, catalog.data_objects, reference);
            defer frozen.deinit();
            const mutation = frozen.parsed.value.work.queue;
            const result = try queue(allocator, catalog, policy, .{ .mutate = mutation });
            if (result != .operation or result.operation == null or result.operation.? != .enqueue) return error.MissingEnqueue;
            const accepted = result.operation.?.enqueue;
            if (accepted.first != 0 or accepted.next != 1 or !std.meta.eql(accepted.append, mutation.work.enqueue)) return error.WrongEnqueue;
        },
        else => return error.UnexpectedOwner,
    }
}

const RoutingResult = struct {
    replies: [2]u64 = @splat(0),
    refusal: []const u8 = "none",
    keys: [2][2]i64 = @splat(@splat(0)),
    enqueued: u64 = 0,
    history: [2]u64 = @splat(0),
    charged: [2]u64 = @splat(0),
};

fn settleAccount(allocator: std.mem.Allocator, catalog: *D, policy: D.Policy, key: c.DirectClientToken.Key, result: *RoutingResult, used: *usize) !void {
    const scope = key.scope();
    const list = (try catalog.clientProgress(.{ .list = .{ .scope = scope, .after = null, .pending = true } }, policy)).page;
    if (list.next != null) return error.UnexpectedPage;
    for (list.entries) |entry| {
        const state = entry orelse break;
        const receipt = (try catalog.clientToken(.{ .lookup = state.receipt.binding.key }, policy)) orelse return error.MissingWinner;
        if (!std.meta.eql(receipt, state.receipt)) return error.ChangedReference;
        try executeOriginal(allocator, catalog, policy, receipt);
        _ = try catalog.clientProgressWithWorkloads(.{ .update = .{
            .key = receipt.binding.key,
            .expected = state.revision,
            .pending = false,
            .cancel = state.cancel,
            .record = null,
        } }, policy, .{ .context = catalog, .inspect = inspectQueue });
    }
    const after = (try catalog.clientProgress(.{ .list = .{ .scope = scope, .after = null, .pending = true } }, policy)).page;
    if (after.next != null or after.entries[0] != null) return error.StillPending;
    const usage = try catalog.store.clientUsage(catalog.store.root, key);
    var cursor: ?u64 = null;
    var charged: u64 = 0;
    var count: u64 = 0;
    // Resume after every ID, including the last. Never assume consecutive IDs.
    while (true) {
        const page = (try catalog.clientProgress(.{ .list = .{ .scope = scope, .after = cursor, .pending = false } }, policy)).page;
        const state = page.entries[0] orelse break;
        if (used.* >= result.history.len or state.pending or state.id() <= (cursor orelse 0)) return error.UnexpectedHistory;
        const by_id = (try catalog.clientProgress(.{ .operation = .{ .scope = scope, .id = state.id() } }, policy)).state;
        const by_token = try catalog.clientToken(.{ .lookup = state.receipt.binding.key }, policy);
        if (!std.meta.eql(by_id.?, state) or !std.meta.eql(by_token.?, state.receipt)) return error.ChangedReference;
        result.history[used.*] = state.receipt.binding.intent.identity().operation;
        used.* += 1;
        count += 1;
        charged += state.receipt.binding.budget.bytes;
        cursor = state.id();
    }
    if (usage) |actual| {
        if (actual.operations != count or actual.pending != 0 or actual.bytes != charged) return error.UsageMismatch;
        result.charged[key.account[0] - 1] = actual.operations;
    } else if (count != 0) return error.MissingAccount;
}

const Disk = struct { io: std.Io, dir: std.Io.Dir };

fn proposalRequest(proposal: c.DirectClientToken.Binding, joined: bool) c.DirectClientToken.Request {
    if (joined and proposal.intent == .table) return .{ .commit_table = proposal };
    return .{ .bind = proposal };
}

fn replayRouting(allocator: std.mem.Allocator, mode: Event, events: []const Event, disk: ?Disk, out: *std.Io.Writer) !void {
    var wal = if (disk) |fs| try s.LocalWal.LocalWal.openDiskWithOptions(allocator, fs.io, fs.dir, "wal", .{}) else s.LocalWal.LocalWal.initMemory(allocator);
    var wal_live = true;
    defer if (wal_live) wal.deinit();
    var objects = if (disk) |fs| try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(allocator, fs.io, fs.dir, "objects") else s.LocalSegmentStore.LocalSegmentStore.initMemory(allocator);
    var objects_live = true;
    defer if (objects_live) objects.deinit();
    var catalog = try initCatalog(allocator, &wal, &objects);
    var catalog_live = true;
    defer if (catalog_live) catalog.deinit();
    var access: CatAccess = .{};
    const policy = access.policy();
    try catalog.initialize(policy);
    try createCatTable(allocator, &catalog, &access, 1, 10, "table_1");
    try createCatTable(allocator, &catalog, &access, 2, 11, "table_2");
    // Both proposals are frozen before the race. Staging events release them
    // for admission. No scheduling order is inferred from wall time.
    var bindings = [_]c.DirectClientToken.Binding{
        try makeRowTokenBinding(allocator, &catalog, &access, "table_1", 101, .{}),
        switch (mode) {
            .RouteQueue => try makeEnqueue(allocator, &catalog, &access),
            .RouteSame, .RoutePolicy => try makeRowTokenBinding(allocator, &catalog, &access, "table_1", 102, .{}),
            .RouteAccounts => try makeRowTokenBinding(allocator, &catalog, &access, "table_1", 102, .{ .account = 2, .primary_key = 102, .fingerprint = 2 }),
            .RouteTables, .RouteQuota, .RouteDistinct => try makeRowTokenBinding(allocator, &catalog, &access, "table_2", 102, .{
                .token = if (mode == .RouteTables) 1 else 2,
                .primary_key = 102,
                .fingerprint = 2,
            }),
            else => return error.UnknownRoute,
        },
    };
    if (mode == .RouteQuota) for (&bindings) |*item| {
        item.budget.limits.operations = 1;
    };
    var staged: [2]bool = @splat(false);
    var result: RoutingResult = .{};
    var scratch: std.heap.ArenaAllocator = .init(allocator);
    defer scratch.deinit();
    var buffered: ?c.DirectClientToken.Receipt = null;
    for (events, 0..) |event, step| {
        _ = scratch.reset(.retain_capacity);
        switch (event) {
            .Init => if (step != 0) return error.UnexpectedInit,
            .Stage1, .Stage2 => staged[@intFromBool(event == .Stage2)] = true,
            .Admit1, .Admit2, .Duplicate1, .Duplicate2 => {
                const index = @intFromBool(event == .Admit2 or event == .Duplicate2);
                if (!staged[index]) return error.Unstaged;
                const proposal = bindings[index];
                const receipt = catalog.clientToken(proposalRequest(proposal, disk != null), policy) catch |err| switch (err) {
                    error.ClientTokenConflict, error.ClientTokenCapacity, error.StaleWriterEpoch => {
                        result.refusal = @errorName(err);
                        continue;
                    },
                    else => return err,
                };
                result.replies[index] = receipt.?.binding.intent.identity().operation;
            },
            .LoseBinding1, .LoseBinding2 => {
                const index = @intFromBool(event == .LoseBinding2);
                if (!staged[index]) return error.Unstaged;
                const request = proposalRequest(bindings[index], disk != null);
                catalog.store.lose_reply = request == .bind;
                catalog.lose_table_reply = request == .commit_table;
                defer catalog.store.lose_reply = false;
                defer catalog.lose_table_reply = false;
                if (catalog.clientToken(request, policy)) |_| return error.ExpectedLostReply else |err| {
                    if (err != error.LostAcknowledgement) return err;
                }
            },
            .Commit1, .Commit2, .Retry => {
                const key = bindings[@intFromBool(event == .Commit2)].key;
                const receipt = (try catalog.clientToken(.{ .lookup = key }, policy)).?;
                if (receipt.table_result) |result_value| {
                    const original = try catalog.clientToken(.{ .commit_table = receipt.binding }, policy);
                    if (!std.meta.eql(receipt, original.?) or result_value != .committed or result_value.committed.matched != 1 or result_value.committed.affected != 1)
                        return error.ChangedOriginalOutcome;
                } else if (event == .Commit1 and step + 1 < events.len and events[step + 1] == .LoseReply) {
                    catalog.lose_table_reply = true;
                    defer catalog.lose_table_reply = false;
                    if (catalog.applySavedRows(scratch.allocator(), receipt.binding.intent.table, policy)) |_| return error.ExpectedLostReply else |err| if (err != error.LostAcknowledgement) return err;
                } else try executeOriginal(allocator, &catalog, policy, receipt);
            },
            .LoseReply => {
                // Check the durable result before any retry can create it.
                try catalog.recover();
                try checkCommitted(try catalog.rowStatus(bindings[0].intent.table.binding, policy));
            },
            .Replace => {
                buffered = null;
                try wal.fenceEpochs(1, 2, 1);
            },
            .RebuildCatalog => {
                if (disk) |fs| {
                    catalog.deinit();
                    catalog_live = false;
                    objects.deinit();
                    objects_live = false;
                    wal.deinit();
                    wal_live = false;
                    wal = try s.LocalWal.LocalWal.openDiskWithOptions(allocator, fs.io, fs.dir, "wal", .{});
                    wal_live = true;
                    objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(allocator, fs.io, fs.dir, "objects");
                    objects_live = true;
                    catalog = try initCatalog(allocator, &wal, &objects);
                    catalog_live = true;
                } else try catalog.recover();
                if (step == 0) return error.MissingRecoveryCause;
                const prior = events[step - 1];
                if (prior == .LoseBinding1 or prior == .LoseBinding2) {
                    const original = bindings[@intFromBool(prior == .LoseBinding2)];
                    const receipt = (try catalog.clientToken(.{ .lookup = original.key }, policy)) orelse return error.MissingWinner;
                    if (!std.meta.eql(original, receipt.binding)) return error.ChangedReference;
                }
            },
            .LaterInsert => {
                const later = try makeRowTokenBinding(allocator, &catalog, &access, "table_1", 103, .{ .primary_key = 103, .token = 3, .fingerprint = 3 });
                try checkCommitted(try catalog.applySavedRows(scratch.allocator(), later.intent.table, policy));
            },
            .Cancel => try checkCommitted(try catalog.cancelRows(bindings[0].intent.table.binding, policy)),
            .Inspect => buffered = try catalog.clientToken(.{ .lookup = bindings[0].key }, policy),
            .Revoke => access.allowed = false,
            .Respond => {
                const receipt = buffered orelse return error.Unbuffered;
                if (catalog.clientToken(.{ .lookup = receipt.binding.key }, policy)) |_| return error.UnauthorizedDisclosure else |err| {
                    if (err != error.CatalogDenied) return err;
                    result.refusal = @errorName(err);
                }
            },
            else => return error.UnmappedRoutingAction,
        }
    }
    // Reopen from WAL without a live owner's caches or scheduling state.
    // Use a current authorized inspector for the independent final audit.
    var recovered = try initCatalog(allocator, &wal, &objects);
    defer recovered.deinit();
    var auditor: CatAccess = .{ .epoch = 2 };
    var used: usize = 0;
    try settleAccount(allocator, &recovered, auditor.policy(), bindings[0].key, &result, &used);
    if (mode == .RouteAccounts) try settleAccount(allocator, &recovered, auditor.policy(), bindings[1].key, &result, &used);
    for ([_][]const u8{ "table_1", "table_2" }, 0..) |name, index| {
        var view = (try recovered.resolve(allocator, 1, try a.Name.init(name), auditor.policy())).?;
        defer view.deinit();
        var count: usize = 0;
        var after: ?s.TreeStore.pages.Key = null;
        while (true) {
            const page = try view.table.scan(view.table.root, after);
            for (page.entries) |slot| if (slot) |entry| {
                var row = try view.table.readRow(allocator, view.table.root, entry.key, entry.value);
                defer row.deinit();
                const cells = row.row().cells;
                if (cells[1].value.atom.signed != 1 or count >= result.keys[index].len) return error.UnexpectedRow;
                result.keys[index][count] = @intCast(cells[0].value.atom.signed);
                count += 1;
            };
            after = page.next orelse break;
        }
        if (count != view.table.root.live_rows) return error.UnexpectedRowCount;
        std.mem.sort(i64, result.keys[index][0..count], {}, std.sort.asc(i64));
    }
    if (mode == .RouteQueue) {
        var saved = try c.DirectWorkloadIntent.load(allocator, recovered.data_objects, bindings[1].intent.workload);
        defer saved.deinit();
        const observed = try queue(allocator, &recovered, auditor.policy(), .{ .observe = saved.parsed.value.work.target() });
        if (observed != .cut) return error.MissingQueueCut;
        result.enqueued = observed.cut.next;
    }
    try std.json.Stringify.value(result, .{}, out);
    try out.writeByte('\n');
}

// Only this test adapter can stop between the physical WAL append and
// publishing the in-memory index. The parent kills the blocked child.
const Stop = enum { seed, before, absent, durable, rebuild, verify };
const CrashLog = struct {
    io: std.Io,
    underlying: s.TransitLog.Log,
    point: Stop,

    fn log(self: *@This()) s.TransitLog.Log {
        return .{ .context = self, .vtable = &.{ .append = append, .read = read, .tail = tail, .trim = trim, .fence = fence } };
    }
    fn cast(raw: *anyopaque) *@This() {
        return @ptrCast(@alignCast(raw));
    }
    fn stop(self: *@This()) !noreturn {
        try std.Io.File.stdout().writeStreamingAll(self.io, @tagName(self.point));
        while (true) try self.io.sleep(.fromSeconds(1), .awake);
    }
    fn append(raw: *anyopaque, partition: u64, expected: ?u64, writer: u64, policy: u64, kind: s.TransitLog.FrameKind, bytes: []const u8) !s.TransitLog.AppendReceipt {
        const self = cast(raw);
        if (self.point == .before) try self.stop();
        const result = try self.underlying.append(partition, expected, writer, policy, kind, bytes);
        if (self.point == .durable) try self.stop();
        return result;
    }
    fn read(raw: *anyopaque, allocator: std.mem.Allocator, partition: u64, from: u64, count: usize) !s.TransitLog.Log.OwnedBatch {
        const self = cast(raw);
        if (self.point == .rebuild) try self.stop();
        return self.underlying.read(allocator, partition, from, count);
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
const Original = struct {
    binding: c.DirectClientToken.Binding,
    rival: c.DirectClientToken.Binding,
    catalog_tail: u64,
    table_tail: u64,
    partition: u64,
};
fn crashStep(init: std.process.Init, path: []const u8, step: []const u8) !void {
    const point = std.meta.stringToEnum(Stop, step) orelse return error.UnknownCrash;
    const io = init.io;
    const allocator = init.gpa;
    var dir = try std.Io.Dir.cwd().openDir(io, path, .{});
    defer dir.close(io);
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(allocator, io, dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(allocator, io, dir, "objects");
    defer objects.deinit();
    var trap: CrashLog = .{ .io = io, .point = point, .underlying = wal.log() };
    var catalog = try openCatalog(allocator, wal.log(), trap.log(), &objects);
    defer catalog.deinit();
    var access: CatAccess = .{};
    const policy = access.policy();
    if (point == .seed) {
        try catalog.initialize(policy);
        try createCatTable(allocator, &catalog, &access, 1, 10, "events");
        // Recover through a nonempty Table checkpoint with both pending
        // and settled split Catalog work already charged to the same account.
        const settled = try makeRowTokenBinding(allocator, &catalog, &access, "events", 71, .{ .token = 71, .primary_key = 71 });
        const accepted = (try catalog.clientToken(.{ .bind = settled }, policy)).?;
        try executeOriginal(allocator, &catalog, policy, accepted);
        _ = try catalog.clientProgress(.{ .update = .{ .key = settled.key, .expected = accepted.position, .pending = false, .cancel = false, .record = null } }, policy);
        const pending = try makeRowTokenBinding(allocator, &catalog, &access, "events", 72, .{ .token = 72, .primary_key = 72 });
        _ = try catalog.clientToken(.{ .bind = pending }, policy);
        const prior = try makeRowTokenBinding(allocator, &catalog, &access, "events", 73, .{ .token = 73, .primary_key = 73 });
        _ = try catalog.clientToken(.{ .commit_table = prior }, policy);
        {
            var view = (try catalog.resolve(allocator, 1, try a.Name.init("events"), policy)).?;
            defer view.deinit();
            var guard: Access = .{};
            _ = try view.table.checkpoint(.{ .partition = view.table.root.partition, .next_lsn = view.table.root.next_lsn }, guard.guard());
        }
        const proposed = try makeRowTokenBinding(allocator, &catalog, &access, "events", 101, .{});
        const rival = try makeEnqueue(allocator, &catalog, &access);
        var view = (try catalog.resolve(allocator, 1, try a.Name.init("events"), policy)).?;
        defer view.deinit();
        const partition = view.table.root.partition;
        const original: Original = .{ .binding = proposed, .rival = rival, .catalog_tail = try wal.tailLsn(1), .table_tail = try wal.tailLsn(partition), .partition = partition };
        const data = try std.json.Stringify.valueAlloc(init.arena.allocator(), original, .{});
        try dir.writeFile(io, .{ .sub_path = "original.json", .data = data });
        return;
    }
    const data = try dir.readFileAlloc(io, "original.json", allocator, .limited(65536));
    defer allocator.free(data);
    const parsed = try std.json.parseFromSlice(Original, allocator, data, .{});
    defer parsed.deinit();
    const original = parsed.value;
    const key = original.binding.key;
    if (try wal.tailLsn(1) != original.catalog_tail) return error.UnexpectedCatalogDecision;
    if (point == .rebuild) return error.ExpectedInterruption;
    const list = try catalog.store.clientPage(.{ .scope = key.scope(), .after = null, .pending = true });
    if (list.entries[0].?.id() != 2 or list.entries[1] != null or list.next != null) return error.ChangedPending;
    const from_disk = try catalog.clientToken(.{ .lookup = key }, policy);
    if (point == .verify) {
        const receipt = from_disk orelse return error.MissingWinner;
        if (!std.meta.eql(receipt.binding, original.binding) or receipt.operation_id != 4 or
            receipt.position.partition != original.partition or receipt.position.next_lsn != original.table_tail + 1)
            return error.ChangedWinner;
        try checkCommitted(try catalog.rowStatus(original.binding.intent.table.binding, policy));
        if (catalog.clientToken(.{ .bind = original.rival }, policy)) |_| return error.RivalAccepted else |err| if (err != error.ClientTokenConflict) return err;
        const retry = (try catalog.clientToken(.{ .commit_table = original.binding }, policy)).?;
        const charge = (try catalog.store.clientUsage(catalog.store.root, key)).?;
        if (!std.meta.eql(retry, receipt) or charge.operations != 4 or charge.pending != 1 or charge.bytes != 4 * original.binding.budget.bytes or
            try wal.tailLsn(1) != original.catalog_tail or try wal.tailLsn(original.partition) != original.table_tail + 1)
            return error.DuplicateDecision;
        return;
    }
    if (from_disk != null or try wal.tailLsn(original.partition) != original.table_tail) return error.PrematureAcceptance;
    if (point == .absent) {
        try wal.fenceEpochs(1, 2, 1);
        try wal.fenceEpochs(original.partition, 2, 1);
        if (catalog.clientToken(.{ .commit_table = original.binding }, policy)) |_| return error.StaleWriterAccepted else |err| if (err != error.StaleWriterEpoch) return err;
        return;
    }
    if (point == .durable) access.epoch = 2;
    _ = try catalog.clientToken(.{ .commit_table = original.binding }, policy);
    return error.ExpectedInterruption;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len == 4 and std.mem.eql(u8, args[1], "crash")) return crashStep(init, args[2], args[3]);
    if (args.len != 2) return error.ExpectedTracePath;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], init.gpa, .limited(1024 * 1024));
    defer init.gpa.free(bytes);
    var traces = try std.json.parseFromSlice([]const []const Event, init.gpa, bytes, .{});
    defer traces.deinit();
    if (traces.value.len > 128) return error.TooManyTraces;
    var output_buffer: [8192]u8 = undefined;
    var output = std.Io.File.stdout().writerStreaming(init.io, &output_buffer);
    for (traces.value, 0..) |events, ordinal| {
        if (events.len > 128) return error.TraceTooLong;
        if (events.len == 0) return error.EmptyTrace;
        switch (events[0]) {
            .TokenConflict, .TokenIsolation => try replayTokens(init.gpa, events[0] == .TokenIsolation, events[1..], &output.interface),
            .RouteSame, .RouteTables, .RouteQueue, .RouteAccounts, .RouteDistinct, .RouteQuota, .RoutePolicy => try replayRouting(init.gpa, events[0], events[1..], null, &output.interface),
            .Joined => {
                if (events.len < 3) return error.EmptyTrace;
                const dir_name = try std.fmt.allocPrint(init.arena.allocator(), "{s}.disk-{d}", .{ args[1], ordinal });
                const cwd = std.Io.Dir.cwd();
                try cwd.createDir(init.io, dir_name, .default_dir);
                {
                    var dir = try cwd.openDir(init.io, dir_name, .{});
                    defer dir.close(init.io);
                    try replayRouting(init.gpa, events[1], events[2..], .{ .io = init.io, .dir = dir }, &output.interface);
                }
                try cwd.deleteTree(init.io, dir_name);
            },
            else => try replay(init.gpa, events, &output.interface),
        }
    }
    try output.interface.flush();
}
