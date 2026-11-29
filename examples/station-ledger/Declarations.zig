//! Reopen the original declarations on a repeated installation. Each resource
//! has an explicit catalog identity and one fixed operation within the installation.
const std = @import("std");
const s = @import("transit_station");
const c = s.catalog;
const p = s.protocol;
const d = p.DataLifecycle;
const QueryQueue = @import("transit_query_direct").RetainedTableQueue;
const App = @import("AccountBehavior.zig");
const Role = @FieldType(App.Binding, "role");
pub const Worker = struct { pid: u64, principal: u64, role: ?u64 = null };
pub const Workers = struct { ledger: Worker, requester: Worker, coordinator: Worker };
pub const Config = struct {
    definition: p.Growth.Definition,
    url: []const u8,
    seed_file: []const u8,
    connection: c.DirectTableProtocol.Connection,
    namespace: u64,
    first_object: u64,
    first_operation: u64,
    placement: s.Actor.WorkloadPolicy,
    workers: Workers,
    query_worker: struct { principal: u64, role: ?u64 },
    operator_role: ?u64,
    observer: u64,
    operator: u64,
};
pub const Configuration = struct { actor: s.Actor.Input, application: App.Binding };
const Resource = struct { definition: d.Definition, authorization: u64 };
const Log = struct {
    target: p.StreamQueue.Partition,
    authorization: u64,
};
const Resources = struct { control: Resource, state: Resource, table: Resource, inbox: Log, journal: Log, outbox: Log };
pub const Installed = struct {
    declarations: struct { ledger: Configuration, requester: Configuration, coordinator: Configuration },
    resources: struct { ledger: Resources, requester: Resources, coordinator: Resources },
    timers: Log,
    query: struct { registration: QueryQueue, queue: Log, store: Resource, upload: Resource },
};

const Self = @This();
client: c.DirectTableClient,
arena: *std.heap.ArenaAllocator,
config: Config,
owner: u64,

fn object(self: Self, offset: u64) d.Object {
    return .{ .scope = self.client.connection.scope, .branch = self.client.connection.branch, .object = self.config.first_object + offset };
}

fn operationBinding(self: Self, offset: u64) d.Binding {
    return .{ .definition = self.config.definition, .identity = .{ .scope = self.client.connection.scope, .principal = self.client.connection.principal, .operation = self.config.first_operation + offset }, .target = self.object(offset), .action = .create, .expected_definition = null, .expected_data = null, .intent = undefined };
}

fn kv(self: Self, offset: u64, name: []const u8, owner: u64) !Resource {
    const K = c.DirectKVClient;
    const request = try K.prepareDeclaration(self.arena.allocator(), .{ .binding = self.operationBinding(offset), .namespace = self.config.namespace, .name = try .init(name), .action = .{ .create = .{ .owner = owner, .spec = s.Actor.spec } } });
    _ = try K.apply(self.arena, self.client, .{ .declaration = .{ .declaration = request, .command = .admit, .steps = 1 } });
    if ((try K.apply(self.arena, self.client, .{ .declaration = .{ .declaration = request, .command = .execute, .steps = 64 } })).declaration.operation != .committed) return error.LedgerDeclarationUnresolved;
    // The installer can SET each declared owner role. Inspect through that
    // role, including on reinstallation after worker credentials rotate.
    var reader = self.client;
    if (owner != self.owner) reader.connection.role = owner;
    const known = (try K.apply(self.arena, reader, .{ .observe = request.binding.target })).definition;
    if (known.retired or !std.mem.eql(u8, known.name.slice(), name) or !std.meta.eql(known.spec, s.Actor.spec)) return error.LedgerDefinitionChanged;
    return .{ .definition = known.interpretation.interpretation, .authorization = known.authorization };
}

fn log(self: Self, offset: u64, name: []const u8, kind: c.DirectLog.Kind, query: bool) !Log {
    var original = self.operationBinding(offset);
    const intent: c.DirectLog.Intent = .{ .kind = kind, .namespace = self.config.namespace, .name = try .init(name), .action = .{ .create = .{
        .owner = self.owner,
        .schema = if (query) QueryQueue.schema(original.target.object) else s.Runner.logSchema(original.target.object),
        .configuration = .{ .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 }, .retention = .{ .max_age_ms = null }, .policy = if (kind == .stream) .{ .stream = .{ .compact_key_column = null, .timestamp_column = null } } else .{ .queue = .{ .ordering = if (query) .unordered else .key_fifo, .key_column = if (query) null else 1, .lease_ms = 300000, .maximum_lease_ms = 300000, .maximum_attempts = 5, .backoff = .{ .initial_ms = 10, .maximum_ms = 1000, .multiplier = 2 }, .dead_letter = null } } },
        .limits = .{ .append_rows = 128, .append_bytes = 1024 * 1024, .claim_rows = 16, .read_rows = 128, .read_bytes = 1024 * 1024, .active_leases = 64, .waiters = 64, .timer_steps = 64 },
    } } };
    original.intent = try intent.digest(self.arena.allocator());
    _ = try c.DirectLogClient.apply(self.arena, self.client, .{ .admit = .{ .intent = intent, .binding = original } });
    const completed = (try c.DirectLogClient.apply(self.arena, self.client, .{ .operation = .{ .binding = original, .command = .execute, .steps = 64 } })).operation.operation;
    if (completed.phase != .complete or completed.resulting == null) return error.LedgerDeclarationUnresolved;
    const declared = completed.resulting.?;
    return .{ .target = .{ .definition = p.Growth.current_definition, .interpretation = declared.stored.declaration.interpretation, .partition = 0 }, .authorization = declared.properties.authorization };
}

fn table(self: Self, offset: u64, name: []const u8, ledger: bool) !Resource {
    const columns = if (ledger) "id BIGINT PRIMARY KEY, amount BIGINT NOT NULL" else "id BIGINT PRIMARY KEY";
    const sql = try std.fmt.allocPrint(self.arena.allocator(), "CREATE TABLE {s} ({s})", .{ name, columns });
    var prepared = try c.DirectTablePreparedDdl.prepare(self.client.allocator, self.client, self.config.namespace, sql, .transit, null);
    defer prepared.deinit();
    var result = try prepared.bind(self.client.allocator, self.client, self.config.first_operation + offset, self.object(offset).object);
    defer result.deinit();
    (try result.table.admit(self.client)).deinit();
    const completed = try result.table.operation(self.client, .execute, 64);
    defer completed.deinit();
    if (completed.value.result.ddl != .committed) return error.LedgerDeclarationUnresolved;
    const expected = completed.value.result.ddl.committed.resulting.interpretation;
    const found = try self.client.call(.{ .lookup = .{ .namespace = self.config.namespace, .name = name } });
    defer found.deinit();
    const known = found.value.result.lookup orelse return error.LedgerDefinitionChanged;
    if (!std.meta.eql(known.interpretation.interpretation, expected)) return error.LedgerDefinitionChanged;
    return .{ .definition = expected, .authorization = known.authorization };
}

pub fn install(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, config: Config) !Installed {
    if (config.definition != p.Growth.current_definition or config.first_operation == 0 or config.first_object == 0 or
        config.first_operation > p.max_counter - 32 or config.first_object > p.max_counter - 32) return error.InvalidLedgerBinding;
    try c.Model.nativeId(config.namespace);
    const owner = try client.require(.{ .namespace = config.namespace, .target = null, .access = .create_table });
    const self: Self = .{ .arena = arena, .client = client, .config = config, .owner = owner.role };
    var installed: Installed = undefined;
    var binding: App.Binding = .{ .role = .ledger, .ledger = undefined, .requester = undefined, .coordinator = undefined, .observer = config.observer, .operator = config.operator };
    inline for (.{ "ledger", "requester", "coordinator" }, 0..) |role, i| {
        const offset = 8 * i;
        const worker = @field(config.workers, role);
        try c.Model.nativeId(worker.pid);
        try c.Model.nativeId(worker.principal);
        const r = &@field(installed.resources, role);
        r.control = try self.kv(offset, role ++ "_control", worker.role orelse self.owner);
        r.state = try self.kv(offset + 1, role ++ "_state", self.owner);
        r.table = try self.table(offset + 2, if (i == 0) "ledger" else role ++ "_rows", i == 0);
        r.inbox = try self.log(offset + 3, role ++ "_inbox", .queue, false);
        r.outbox = try self.log(offset + 4, role ++ "_outbox", .queue, false);
        r.journal = try self.log(offset + 5, role ++ "_journal", .stream, false);
        @field(binding, role) = .{ .pid = worker.pid, .inbox = r.inbox.target };
    }
    installed.timers = try self.log(24, "ledger_timers", .queue, false);
    try c.Model.nativeId(config.query_worker.principal);
    const store = try self.kv(25, "ledger_query_results", config.query_worker.role orelse self.owner);
    const upload = try self.kv(26, "ledger_query_uploads", config.operator_role orelse self.owner);
    const queue = try self.log(27, "ledger_queries", .queue, true);
    var query_connection = client.connection;
    query_connection.principal = config.query_worker.principal;
    query_connection.role = config.query_worker.role;
    installed.query = .{
        .store = store,
        .upload = upload,
        .queue = queue,
        .registration = .{ .connection = query_connection, .store = store.definition, .upload = upload.definition, .queue = queue.target, .lease_ms = 300000, .page_rows = 8 },
    };
    try installed.query.registration.validate();
    inline for (.{ "ledger", "requester", "coordinator" }, 0..) |role, i| {
        binding.role = @field(Role, role);
        const r = @field(installed.resources, role);
        const worker = @field(config.workers, role);
        var connection = client.connection;
        connection.principal = worker.principal;
        connection.role = worker.role;
        const destinations = if (i == 1) &[_]p.StreamQueue.Partition{ binding.ledger.inbox, binding.coordinator.inbox } else &[_]p.StreamQueue.Partition{binding.requester.inbox};
        const actor: s.Actor.Declaration = .{
            .definition = config.definition,
            .connection = connection,
            .namespace = config.namespace,
            .pid = worker.pid,
            .code = 1,
            .workload = null,
            .workload_policy = config.placement,
            .behavior = try binding.identity(),
            .control = r.control.definition,
            .state = r.state.definition,
            .table = r.table.definition,
            .table_name = try .init(if (i == 0) "ledger" else role ++ "_rows"),
            .inbox = r.inbox.target,
            .outbox = r.outbox.target,
            .journal = r.journal.target,
            .predicate = try s.Runner.mailboxPredicate(arena.allocator(), r.inbox.target, worker.pid),
            .lease_ms = 300000,
            .limits = .{},
            .transaction = c.DirectTransaction.default_limits,
            .protocol = .envelope,
            .mailboxes = try arena.allocator().dupe(p.StreamQueue.Partition, destinations),
            .timers = if (i == 0) null else installed.timers.target,
        };
        try actor.validate();
        @field(installed.declarations, role) = .{ .actor = actor.input(), .application = binding };
    }
    return installed;
}
