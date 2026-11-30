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
const QueryWorker = struct { principal: u64, role: ?u64 };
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
    query_worker: QueryWorker,
    operator_role: ?u64,
    observer: u64,
    operator: u64,
};
pub const ResourcePlan = struct {
    definition: p.Growth.Definition,
    url: []const u8,
    seed_file: []const u8,
    connection: c.DirectTableProtocol.Connection,
    namespace: u64,
    first_object: u64,
    first_operation: u64,
    owners: struct { ledger: ?u64, requester: ?u64, coordinator: ?u64 },
    query_worker: QueryWorker,
    operator_role: ?u64,
};
pub const Configuration = struct { actor: s.Actor.Input, application: App.Binding };
const Resource = struct { definition: d.Definition, authorization: u64 };
const Log = struct {
    target: p.StreamQueue.Partition,
    authorization: u64,
};
const Resources = struct { control: Resource, state: Resource, table: Resource, inbox: Log, journal: Log, outbox: Log };
pub const Allocated = struct {
    resources: struct { ledger: Resources, requester: Resources, coordinator: Resources },
    timers: Log,
    query: struct { registration: QueryQueue, queue: Log, store: Resource, upload: Resource },
};

pub const Installed = struct {
    declarations: struct { ledger: Configuration, requester: Configuration, coordinator: Configuration },
    resources: @FieldType(Allocated, "resources"),
    timers: Log,
    query: @FieldType(Allocated, "query"),
};

const Self = @This();
client: c.DirectTableClient,
arena: *std.heap.ArenaAllocator,
config: ResourcePlan,
owner: u64,

fn object(self: Self, offset: u64) d.Object {
    return .{ .scope = self.client.connection.scope, .branch = self.client.connection.branch, .object = self.config.first_object + offset };
}

fn operationBinding(self: Self, offset: u64) d.Binding {
    return .{ .definition = self.config.definition, .identity = .{ .scope = self.client.connection.scope, .principal = self.client.connection.principal, .operation = self.config.first_operation + offset }, .target = self.object(offset), .action = .create, .expected_definition = null, .expected_data = null, .intent = undefined };
}

// Each call advances the original admitted creation. A terminal refusal must
// survive a repeated install with the same object and operation identity.
const max_declaration_pages = 16;
fn rejection(reason: anytype) anyerror {
    return switch (reason) {
        .name_conflict => error.LedgerNameConflict,
        .object_conflict => error.LedgerObjectConflict,
        .stale_definition => error.LedgerDefinitionChanged,
        else => error.LedgerDeclarationRejected,
    };
}

fn complete(observation: c.DirectCatalog.Observation) !bool {
    return switch (observation) {
        .committed => true,
        .admitted, .finalizing => false,
        .rejected => |op| rejection(op.reason),
        .cancelled => error.LedgerDeclarationCancelled,
        .not_observed => error.LedgerDeclarationUnresolved,
    };
}

fn kv(self: Self, offset: u64, name: []const u8, owner: u64) !Resource {
    const K = c.DirectKVClient;
    const request = try K.prepareDeclaration(self.arena.allocator(), .{ .binding = self.operationBinding(offset), .namespace = self.config.namespace, .name = try .init(name), .action = .{ .create = .{ .owner = owner, .spec = s.Actor.spec } } });
    _ = try K.apply(self.arena, self.client, .{ .declaration = .{ .declaration = request, .command = .admit, .steps = 1 } });
    for (0..max_declaration_pages) |_| {
        const result = try K.apply(self.arena, self.client, .{ .declaration = .{ .declaration = request, .command = .execute, .steps = 64 } });
        if (try complete(result.declaration.operation)) break;
    } else return error.LedgerDeclarationUnresolved;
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
    const declared = for (0..max_declaration_pages) |_| {
        const result = (try c.DirectLogClient.apply(self.arena, self.client, .{ .operation = .{ .binding = original, .command = .execute, .steps = 64 } })).operation.operation;
        switch (result.phase) {
            .admitted, .initializing => continue,
            .complete => break result.resulting orelse return error.LedgerDefinitionChanged,
            .rejected => return rejection(result.reason),
            .cancelled => return error.LedgerDeclarationCancelled,
        }
    } else return error.LedgerDeclarationUnresolved;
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
    const expected = for (0..max_declaration_pages) |_| {
        const response = try result.table.operation(self.client, .execute, 64);
        defer response.deinit();
        if (try complete(response.value.result.ddl)) break response.value.result.ddl.committed.resulting.interpretation;
    } else return error.LedgerDeclarationUnresolved;
    const found = try self.client.call(.{ .lookup = .{ .namespace = self.config.namespace, .name = name } });
    defer found.deinit();
    const known = found.value.result.lookup orelse return error.LedgerDefinitionChanged;
    if (!std.meta.eql(known.interpretation.interpretation, expected)) return error.LedgerDefinitionChanged;
    return .{ .definition = expected, .authorization = known.authorization };
}

pub fn provision(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, config: ResourcePlan) !Allocated {
    if (config.definition != p.Growth.current_definition or config.first_operation == 0 or config.first_object == 0 or
        config.first_operation > p.max_counter - 32 or config.first_object > p.max_counter - 32) return error.InvalidLedgerBinding;
    try c.Model.nativeId(config.namespace);
    const owner = try client.require(.{ .namespace = config.namespace, .target = null, .access = .create_table });
    const self: Self = .{ .arena = arena, .client = client, .config = config, .owner = owner.role };
    var installed: Allocated = undefined;
    inline for (.{ "ledger", "requester", "coordinator" }, 0..) |role, i| {
        const offset = 8 * i;
        const r = &@field(installed.resources, role);
        r.control = try self.kv(offset, role ++ "_control", @field(config.owners, role) orelse self.owner);
        r.state = try self.kv(offset + 1, role ++ "_state", self.owner);
        r.table = try self.table(offset + 2, if (i == 0) "ledger" else role ++ "_rows", i == 0);
        r.inbox = try self.log(offset + 3, role ++ "_inbox", .queue, false);
        r.outbox = try self.log(offset + 4, role ++ "_outbox", .queue, false);
        r.journal = try self.log(offset + 5, role ++ "_journal", .stream, false);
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
    return installed;
}

pub fn install(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, config: Config) !Installed {
    inline for (.{ config.workers.ledger, config.workers.requester, config.workers.coordinator }) |worker| {
        try c.Model.nativeId(worker.pid);
        try c.Model.nativeId(worker.principal);
    }
    const data = try provision(arena, client, .{
        .definition = config.definition,
        .url = config.url,
        .seed_file = config.seed_file,
        .connection = config.connection,
        .namespace = config.namespace,
        .first_object = config.first_object,
        .first_operation = config.first_operation,
        .query_worker = config.query_worker,
        .operator_role = config.operator_role,
        .owners = .{ .ledger = config.workers.ledger.role, .requester = config.workers.requester.role, .coordinator = config.workers.coordinator.role },
    });
    var installed: Installed = .{ .declarations = undefined, .resources = data.resources, .query = data.query, .timers = data.timers };
    var binding: App.Binding = .{ .role = .ledger, .ledger = undefined, .requester = undefined, .coordinator = undefined, .observer = config.observer, .operator = config.operator };
    inline for (.{ "ledger", "requester", "coordinator" }) |role| {
        @field(binding, role) = .{ .pid = @field(config.workers, role).pid, .inbox = @field(data.resources, role).inbox.target };
    }
    inline for (.{ "ledger", "requester", "coordinator" }) |role| {
        binding.role = @field(Role, role);
        const r = @field(installed.resources, role);
        const worker = @field(config.workers, role);
        var connection = client.connection;
        connection.principal = worker.principal;
        connection.role = worker.role;
        @field(installed.declarations, role) = try configuration(arena.allocator(), binding, connection, config.namespace, config.placement, r, installed.timers.target);
    }
    return installed;
}

fn configuration(allocator: std.mem.Allocator, binding: App.Binding, connection: c.DirectTableProtocol.Connection, namespace: u64, placement: s.Actor.WorkloadPolicy, r: Resources, timers: p.StreamQueue.Partition) !Configuration {
    const destinations = if (binding.role == .requester) &[_]p.StreamQueue.Partition{ binding.ledger.inbox, binding.coordinator.inbox } else &[_]p.StreamQueue.Partition{binding.requester.inbox};
    const actor: s.Actor.Declaration = .{
        .definition = p.Growth.current_definition,
        .connection = connection,
        .namespace = namespace,
        .pid = binding.local().pid,
        .code = 1,
        .workload = null,
        .workload_policy = placement,
        .behavior = try binding.identity(),
        .control = r.control.definition,
        .state = r.state.definition,
        .table = r.table.definition,
        .table_name = try .init(switch (binding.role) {
            .ledger => "ledger",
            .coordinator => "coordinator_rows",
            .requester => "requester_rows",
        }),
        .inbox = r.inbox.target,
        .outbox = r.outbox.target,
        .journal = r.journal.target,
        .predicate = try s.Runner.mailboxPredicate(allocator, r.inbox.target, binding.local().pid),
        .lease_ms = 300000,
        .limits = .{},
        .transaction = c.DirectTransaction.default_limits,
        .protocol = .envelope,
        .mailboxes = try allocator.dupe(p.StreamQueue.Partition, destinations),
        .timers = if (binding.role == .ledger) null else timers,
    };
    try actor.validate();
    return .{ .actor = actor.input(), .application = binding };
}

/// The installer allocates native PIDs independently of the declared data objects.
/// Resolve those names after placement and before signing the actor declaration.
pub const Local = struct {
    definition: p.Growth.Definition,
    namespace: u64,
    audience: u64,
    data_role: u64,
    resources: Resources,
    inboxes: struct { ledger: p.StreamQueue.Partition, requester: p.StreamQueue.Partition, coordinator: p.StreamQueue.Partition },
    timers: p.StreamQueue.Partition,
    observer: []const u8,
    operator: u64,

    pub fn resolve(self: Local, allocator: std.mem.Allocator, bootstrap: c.client.Application.Bootstrap) !Configuration {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        const role = std.meta.stringToEnum(Role, bootstrap.role) orelse return error.InvalidLedgerBinding;
        const scope = self.resources.control.definition.object.scope;
        if (scope.realm != bootstrap.realm) return error.InvalidLedgerBinding;
        var binding: App.Binding = .{ .role = role, .ledger = undefined, .requester = undefined, .coordinator = undefined, .operator = self.operator, .observer = try c.client.Application.binding(bootstrap.services, self.observer) };
        inline for (.{ "ledger", "requester", "coordinator" }) |peer| {
            @field(binding, peer) = .{ .pid = try c.client.Application.binding(bootstrap.roles, peer), .inbox = @field(self.inboxes, peer) };
        }
        if (binding.local().pid != bootstrap.pid or !std.meta.eql(binding.local().inbox, self.resources.inbox.target)) return error.InvalidLedgerBinding;
        return configuration(allocator, binding, .{ .scope = scope, .branch = self.resources.control.definition.object.branch, .audience = self.audience, .principal = bootstrap.principal, .role = self.data_role }, self.namespace, .fixed, self.resources, self.timers);
    }
};
