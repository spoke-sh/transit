//! SQL capture over an explicitly registered Queue. The account token owns
//! publication of the compiled statement and its original identities. A worker
//! owns the input, result and closure in its declared KV.
const std = @import("std");
const g = @import("root.zig");
const f = g.fuze;
const c = g.catalog;
const p = c.protocol;
const d = p.DataLifecycle;
const ops = g.SessionOperations;
const api = g.session_protocol;
const Queue = g.direct.RetainedTableQueue;
const Result = g.direct.RetainedTableResult;
const Service = g.direct.RetainedResultService;
const marker = "RTQUERY1";
const format = 0x52545131;
const max_bytes = 64 * 1024;

pub const Route = struct {
    queue: Queue,
    url: []const u8,
    limits: g.direct.DirectTableQuery.Limits,

    pub fn fingerprint(self: Route) ![32]u8 {
        try self.queue.validate();
        try self.limits.validate();
        if (self.url.len == 0 or self.url.len > 4096) return error.InvalidGatewayConfiguration;
        // Deployment may move a result listener or change the limits for future admissions.
        // Recovery follows the original Queue and KV definitions and the saved statement budget.
        return p.Json.hashBounded("transit.sql.retained-query.route.v1", self.queue, 16384);
    }
};

pub const Original = struct {
    definition: p.Growth.Definition,
    append: d.Operation,
    selected: ?struct { name: []const u8, fingerprint: [32]u8 },
    plan: Queue.BoundSelect,
    output_schema: c.DirectTableProtocol.Binary,

    pub fn requester(self: Original, host: *g.Session) !c.DirectTableClient {
        const selection = self.selected orelse return host.table;
        return g.SourceSession.originalRequester(host, selection.name, selection.fingerprint);
    }
    fn routeFingerprint(self: Original, route: Route) ![32]u8 {
        const queue = try route.fingerprint();
        return if (self.selected) |source| p.Json.hashBounded("transit.sql.retained-query.selected-source.v1", .{ queue, source }, 512) else queue;
    }

    fn check(self: Original, host: *g.Session, item: ops.External, caller: c.DirectTableClient) !Route {
        if (self.definition != p.Growth.current_definition or !matches(item)) return error.IncompatibleDefinition;
        const route = try configuration(host);
        const request = self.plan.prepared.request;
        if (!std.meta.eql(try self.routeFingerprint(route), item.source) or !std.meta.eql(item.binding(), try host.account.database(host.database)) or
            !std.meta.eql(caller.connection, request.admission.binding.connection) or !std.meta.eql(route.queue.store, request.slot.store) or
            !std.meta.eql(@as(?d.Definition, route.queue.upload), request.slot.upload) or request.admission.binding.executor != route.queue.connection.principal or
            !std.meta.eql(try self.plan.statement.commitment(host.allocator), request.slot.request) or
            !std.meta.eql(try request.slot.purpose(), request.admission.binding.purpose) or
            request.slot.job.operation != std.mem.readInt(u64, item.original[0..8], .little)) return error.SqlOperationBindingChanged;
        try caller.connection.owner(self.append);
        try request.validate(route.queue, self.append, host.allocator);
        if (request.vector) |vector| {
            if (self.plan.second == null) return error.SqlOperationBindingChanged;
            try vector.requireSelection(self.plan.statement);
        } else {
            if (self.plan.second != null) return error.SqlOperationBindingChanged;
            try self.plan.statement.requireSource(request.admission);
        }
        return route;
    }

    pub fn sources(self: Original) Service.Reader.Sources {
        const first: Result.Access.ReadSource = .{ .authority = self.plan.prepared.authority, .kind = g.direct.RetainedTableInput.kind(self.plan.prepared.request.admission) };
        return if (self.plan.second) |other| .{ .pair = .{ first, .{ .authority = other.authority, .kind = .table } } } else .{ .single = first };
    }

    fn statusProof(self: Original, caller: c.DirectTableClient) !Result.Access {
        const slot = self.plan.prepared.request.slot;
        return switch (self.sources()) {
            .single => |source| Result.Access.status(caller, slot, &.{source}),
            .pair => |pair| Result.Access.status(caller, slot, &pair),
        };
    }
};

pub fn configuration(host: *g.Session) !Route {
    for (host.account.databases) |database| {
        if (std.mem.eql(u8, database.name, host.database)) return database.retained_queries orelse error.CapturedSourceRequired;
    }
    return error.GatewayDatabaseDenied;
}
pub fn matches(item: ops.External) bool {
    return item.kind == .captured and std.mem.eql(u8, item.original[8..], marker);
}
pub fn itemFor(host: *g.Session, id: u64) !ops.External {
    var reader = try host.observer.source();
    return ops.external(host.runtime.execution, &reader, id);
}
fn readOriginal(host: *g.Session, item: ops.External, allocator: std.mem.Allocator) !Original {
    var reader = try host.observer.source();
    const operation = try reader.operation(item.id);
    const initial = try ops.readInitial(&reader, operation);
    const ref = initial.body orelse return error.InvalidQueryRecord;
    if (ref.format != format or ref.content.bytes > max_bytes) return error.InvalidQueryRecord;
    const bytes = try c.DirectRecord.read(allocator, reader.direct(operation), ref);
    defer allocator.free(bytes);
    return (try p.Json.parseFromSliceOwned(Original, allocator, bytes)).value;
}
pub fn original(host: *g.Session, item: ops.External, allocator: std.mem.Allocator) !Original {
    const saved = try readOriginal(host, item, allocator);
    _ = try saved.check(host, item, try saved.requester(host));
    return saved;
}
pub fn select(host: *g.Session, item: ops.External) !void {
    if (!std.meta.eql(item.binding(), try host.account.database(host.database))) return error.SqlOperationBindingChanged;
    if (std.meta.eql(item.source, try (try configuration(host)).fingerprint())) return host.selectSource(null);
    var arena = std.heap.ArenaAllocator.init(host.allocator);
    defer arena.deinit();
    const saved = try readOriginal(host, item, arena.allocator());
    if (saved.definition != p.Growth.current_definition or !std.meta.eql(item.source, try saved.routeFingerprint(try configuration(host)))) return error.SqlOperationBindingChanged;
    try host.selectSource(if (saved.selected) |source| source.name else null);
    _ = try saved.check(host, item, try saved.requester(host));
}

fn originalOperation(host: *g.Session, caller: c.DirectTableClient, nonce: [16]u8, domain: []const u8) !d.Operation {
    const digest = try p.Json.hashBounded("transit.sql.retained-query.original.v1", .{ host.table.connection, host.account.execution.account, nonce, domain }, 2048);
    return .{ .scope = caller.connection.scope, .principal = caller.connection.principal, .operation = (std.mem.readInt(u64, digest[0..8], .little) & p.max_counter) | 1 };
}

pub const Statement = union(enum) { native: *const g.Statement, document_revision: *const g.direct.DirectRevisionSelect, kv_prefix: *const g.direct.DirectKVSelect };
pub fn admit(host: *g.Session, statement: Statement, values: []const ?f.Types.Values.Atom, token: api.Token, fingerprint: [32]u8) !api.Operation {
    defer host.runtime.notifyExternal();
    return g.StatementOperations.status(host, try bindOperation(host, statement, values, token, fingerprint));
}

// The token's first binding selects random original operations. Serialize just
// their selection and publication. Reading remote job status can wait on a
// stopped worker and must not hold up an independent submission.
fn bindOperation(host: *g.Session, statement: Statement, values: []const ?f.Types.Values.Atom, token: api.Token, fingerprint: [32]u8) !ops.Reference {
    try host.runtime.capture_mutex.lock(host.io);
    defer host.runtime.capture_mutex.unlock(host.io);
    try host.current();
    if (try g.ConfigurationOperations.find(host, token, fingerprint)) |ref| return ref;
    const selected = if (statement != .native) host.source orelse return error.UnknownSqlSource else null;
    const caller = if (selected) |source| try source.currentRequester() else host.table;
    const route = try configuration(host);
    var arena = std.heap.ArenaAllocator.init(host.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var nonce: [16]u8 = undefined;
    try host.io.randomSecure(&nonce);
    const job = try originalOperation(host, caller, nonce, "job");
    const pin = try originalOperation(host, caller, nonce, "pin");
    const append = try originalOperation(host, caller, nonce, "enqueue");
    if (std.meta.eql(append, job) or std.meta.eql(append, pin)) return error.QueryIdentityMismatch;
    const plan = switch (statement) {
        .kv_prefix => |template| try template.bind(&arena, caller, selected.?.configuration.route.kv_prefix.source, job, pin, route.queue, values),
        .document_revision => |template| revision: {
            const release = try originalOperation(host, caller, nonce, "release");
            if (std.meta.eql(append, release)) return error.QueryIdentityMismatch;
            break :revision try route.queue.prepareRevision(&arena, caller, template, selected.?.configuration.route.document_revision.source, job, pin, release, values);
        },
        .native => |native| switch (native.plan) {
            .select => |*template| try route.queue.prepareBoundTable(a, host.table, .{ .definition = p.Growth.current_definition, .namespace = template.binding.namespace, .table = template.binding.interpretation.interpretation, .job = job, .pin = pin }, template, values, route.limits),
            .relational => |template| pair: {
                const second = try originalOperation(host, caller, nonce, "second-pin");
                if (std.meta.eql(append, second)) return error.QueryIdentityMismatch;
                var options = host.readOptions();
                options.dialect = host.dialect;
                options.consistency = .per_resource_snapshot_vector;
                options.requests = @min(options.requests, route.limits.requests);
                options.budgets.output_rows = @min(options.budgets.output_rows, route.limits.rows);
                options.budgets.result_bytes = @min(options.budgets.result_bytes, route.limits.result_bytes);
                break :pair try route.queue.prepareBoundTables(a, host.table, template, native.text, values, job, .{ pin, second }, options);
            },
            .document_select => |*template| doc: {
                const release = try originalOperation(host, caller, nonce, "release");
                if (std.meta.eql(append, release)) return error.QueryIdentityMismatch;
                break :doc try route.queue.prepareBoundDocument(a, host.table, template, job, pin, release, values, route.limits);
            },
            else => return error.CapturedSourceRequired,
        },
    };
    const output_type = switch (statement) {
        .native => |native| (native.output orelse return error.MissingResultObservation).type,
        inline .kv_prefix, .document_revision => |template| template.output.type,
    };
    var buffer: [f.Types.max_encoding_bytes]u8 = undefined;
    const data: Original = .{ .definition = p.Growth.current_definition, .append = append, .selected = if (selected) |source| .{ .name = source.configuration.name, .fingerprint = source.fingerprint } else null, .plan = plan, .output_schema = try .encode(a, try output_type.encode(&buffer)) };
    var identity: [16]u8 = undefined;
    std.mem.writeInt(u64, identity[0..8], job.operation, .little);
    identity[8..].* = marker.*;
    const body = try c.DirectRecord.stage(host.table, host.account.execution.account, format, try p.Json.valueAllocBounded(a, data, max_bytes));
    try host.current();
    var reader = try host.observer.source();
    return ops.begin(&reader, .{ .nonce = token, .fingerprint = fingerprint, .kind = .captured, .binding = try host.account.database(host.database), .original = identity, .source = try data.routeFingerprint(route), .expected_generation = host.account.generation, .reservation = max_bytes }, body);
}

fn remote(host: *g.Session, caller: c.DirectTableClient, route: Route, value: Original, cancel: bool) !?Result.Phase {
    const slot = value.plan.prepared.request.slot;
    var endpoint = c.client.Client.init(host.allocator, host.io, route.url);
    defer endpoint.deinit();
    endpoint.timeout_ms = host.config.request_timeout_ms;
    const req: Service.Request = .{ .slot = slot, .action = if (cancel) .cancel else .status, .access = if (cancel) try Result.Access.cancel(caller, slot, value.plan.prepared.authority.database) else try value.statusProof(caller) };
    const response = req.send(&endpoint) catch |err| switch (err) {
        error.NotFound => return null,
        error.Conflict => if (endpoint.contended(err)) return null else return err,
        else => return err,
    };
    defer response.deinit();
    return response.value.outcome.phase;
}

/// The SQL account can persist a cancellation request while the result worker
/// is offline. The cancellation winner still comes from the original job.
pub fn authorize(host: *g.Session, item: ops.External) !void {
    try host.current();
    var arena = std.heap.ArenaAllocator.init(host.allocator);
    defer arena.deinit();
    const value = try readOriginal(host, item, arena.allocator());
    const caller = try value.requester(host);
    _ = try value.check(host, item, caller);
    const access = try value.statusProof(caller);
    try access.check(caller.authority, value.plan.prepared.request.slot, .status);
}

pub fn inspect(host: *g.Session, item: ops.External, advance: bool) !api.Operation {
    try host.current();
    var arena = std.heap.ArenaAllocator.init(host.allocator);
    defer arena.deinit();
    const value = try readOriginal(host, item, arena.allocator());
    const caller = try value.requester(host);
    const route = try value.check(host, item, caller);
    const slot = value.plan.prepared.request.slot;
    const access = try value.statusProof(caller);
    try access.check(caller.authority, slot, .status);
    var source = try host.observer.source();
    const state = try source.operation(item.id);
    var progress = try ops.progress(&source, state);
    var phase: @FieldType(api.Operation, "phase") = .ready;
    var outcome: @FieldType(api.Operation, "outcome") = null;
    if (!state.pending) {
        outcome = switch (progress.summary) {
            .applied => .applied,
            .cancelled => .cancelled,
            .rejected => .rejected,
            else => return error.InvalidQueryRecord,
        };
        phase = .terminal;
    } else switch (progress.dispatched) {
        .ready => if (advance) {
            if (state.cancel) {
                progress.summary = .cancelled;
            } else progress.dispatched = .sending;
            _ = try ops.save(&source, state, progress, !state.cancel, state.cancel);
            if (state.cancel) {
                phase = .terminal;
                outcome = .cancelled;
            }
        },
        .sending => {
            phase = .uploading;
            if (advance) {
                // The saved dispatch won its CAS before a concurrent cancel.
                // Reconcile this exact publication even if its reply was lost.
                _ = try route.queue.submitSelect(&arena, caller, value.append, value.plan.prepared.request, value.plan.statement);
                progress.dispatched = .enqueued;
                _ = try ops.save(&source, state, progress, true, state.cancel);
            }
        },
        .enqueued => {
            phase = .active;
            if (try remote(host, caller, route, value, advance and state.cancel)) |observed| {
                if (observed != .running) {
                    outcome = switch (observed) {
                        .complete => .applied,
                        .cancelled => .cancelled,
                        .rejected => .rejected,
                        .running => unreachable,
                    };
                    phase = .terminal;
                    if (advance) {
                        progress.summary = switch (observed) {
                            .complete => .applied,
                            .cancelled => .cancelled,
                            .rejected => .rejected,
                            .running => unreachable,
                        };
                        _ = try ops.save(&source, state, progress, false, state.cancel);
                    }
                }
            }
        },
    }
    try access.check(caller.authority, slot, .status);
    return .{ .command = .capture, .identity = .{ .account = host.account.execution.account, .id = item.id, .kind = .captured }, .token = item.nonce, .phase = phase, .blocked = false, .outcome = outcome, .cancellation_requested = state.cancel, .owner_operation = item.original };
}
