//! Reopen the original declarations on a repeated installation. Each resource
//! has an explicit catalog identity and one fixed operation within the installation.
const std = @import("std");
const s = @import("transit_station");
const c = s.catalog;
const p = s.protocol;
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
const Resource = s.ResourceInstaller.Resource;
const Log = s.ResourceInstaller.Log;
const Resources = s.ResourceInstaller.Resources;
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

pub fn provision(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, config: ResourcePlan) !Allocated {
    if (config.definition != p.Growth.current_definition or config.first_operation == 0 or config.first_object == 0 or
        config.first_operation > p.max_counter - 32 or config.first_object > p.max_counter - 32) return error.InvalidLedgerBinding;
    const self = try s.ResourceInstaller.init(arena, client, config.namespace, config.first_object, config.first_operation);
    var installed: Allocated = undefined;
    inline for (.{ "ledger", "requester", "coordinator" }, 0..) |role, i| {
        const offset = 8 * i;
        const r = &@field(installed.resources, role);
        r.control = try self.kv(offset, role ++ "_control", @field(config.owners, role) orelse self.owner);
        r.state = try self.kv(offset + 1, role ++ "_state", self.owner);
        r.table = try self.table(offset + 2, if (i == 0) "ledger" else role ++ "_rows", if (i == 0) "id BIGINT PRIMARY KEY, amount BIGINT NOT NULL" else "id BIGINT PRIMARY KEY");
        r.inbox = try self.log(offset + 3, role ++ "_inbox", .queue, null);
        r.outbox = try self.log(offset + 4, role ++ "_outbox", .queue, null);
        r.journal = try self.log(offset + 5, role ++ "_journal", .stream, null);
    }
    installed.timers = try self.log(24, "ledger_timers", .queue, null);
    try c.Model.nativeId(config.query_worker.principal);
    const store = try self.kv(25, "ledger_query_results", config.query_worker.role orelse self.owner);
    const upload = try self.kv(26, "ledger_query_uploads", config.operator_role orelse self.owner);
    const queue = try self.log(27, "ledger_queries", .queue, QueryQueue.schema(config.first_object + 27));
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
