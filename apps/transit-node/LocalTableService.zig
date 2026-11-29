//! Direct Table dispatch inside the local storage owner. The host coordinates
//! catalog DDL/admission and each Table's mutations before entering this helper.
const std = @import("std");
const c = @import("transit_catalog");
const backend = @import("transit_backend_local");
const Policy = @import("LocalCatalogPolicy.zig");
const Runner = @import("LocalCatalogRunner.zig");
const w = c.DirectTableProtocol;
const d = c.protocol.DataLifecycle;
const D = c.DirectCatalog;
const Self = @This();

engine: *backend.DataAuthority.Engine,
configuration: D.Configuration,
registrar: struct { principal: u64, key: c.protocol.Ed25519.KeyPair, role: ?u64 = null },
options: D.Options = .{},
/// Request-owned copy of the live host's validated catalog prefix. It contains
/// no policy, native owner, result buffer, or borrowed request allocation.
recovery_state: ?*D.RecoveryState = null,
resident: ?*Resident = null,
document_sources: ?*c.DirectDocumentSourceService.Runtime = null,
waiting: @FieldType(c.DirectStream.Environment, "waiting") = null,
/// Inject a real authority change after response serialization in fault proofs.
before_reply: ?struct { context: *anyopaque, run: *const fn (*anyopaque, *backend.DataAuthority.Engine) anyerror!void } = null,

/// One exclusively borrowed request workspace. Providers and retained owners
/// share this stable allocation; no policy, request scratch or result is kept.
pub const Resident = struct {
    allocator: std.mem.Allocator,
    memory: @import("transit_memory").Budget,
    probe: @import("transit_memory").AllocationProbe,
    control: backend.DataStore,
    data: backend.DataStore,
    catalog: D,
    table: ?D.CachedTable = null,
    extra_tables: [3]?D.CachedTable = @splat(null),
    document: ?c.DirectDocumentData.Cached = null,
    stream: ?c.DirectStream.Cached = null,
    extra_streams: [1]?c.DirectStream.Cached = @splat(null),
    queue: ?c.DirectQueue.Cached = null,
    extra_queues: [1]?c.DirectQueue.Cached = @splat(null),
    next_extra_stream: u1 = 0,
    next_extra_queue: u1 = 0,

    // Cold initialization must not reserve a full catalog on every I/O worker's
    // hot request stack, including requests that already have a resident owner.
    pub noinline fn create(parent: std.mem.Allocator, admission: ?*@import("transit_memory").Quota.Allocator, memory: @import("transit_memory").Budget, owner: *backend.Backend, configuration: D.Configuration, options: D.Options, prior: D.RecoveryState) !*Resident {
        const allocator = if (admission) |adapter| adapter.allocator() else parent;
        const self = if (admission) |adapter| adapter.create(Resident) catch |err| return if (err == error.MemoryBudgetExceeded) error.TableResidentCapacity else err else try parent.create(Resident);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .memory = memory, .probe = .{ .parent = memory.parent }, .control = .{ .backend = owner, .control = true }, .data = .{ .backend = owner }, .catalog = undefined };
        self.memory.parent = self.probe.allocator();
        self.control.scratch_allocator = self.memory.allocator();
        self.data.scratch_allocator = self.memory.allocator();
        var cached_options = options;
        cached_options.routing = null;
        cached_options.routing_gate = null;
        cached_options.table_owner = &self.table;
        cached_options.table_owners = &self.extra_tables;
        self.catalog = D.init(self.memory.allocator(), configuration, self.control.log(), self.control.objects(), self.data.log(), self.data.objects(), cached_options) catch |err| return if (err == error.OutOfMemory and self.memory.exhausted) error.TableResidentCapacity else err;
        errdefer self.catalog.deinit();
        self.catalog.recoverSince(prior) catch |err| return if (err == error.OutOfMemory and self.memory.exhausted) error.TableResidentCapacity else err;
        return self;
    }
    pub fn hasTable(self: *const Resident, object: u64) bool {
        if (self.table) |cached| if (cached.seed.interpretation.object.object == object) return true;
        for (self.extra_tables) |slot| if (slot) |cached| if (cached.seed.interpretation.object.object == object) return true;
        return false;
    }
    pub fn hasObject(self: *const Resident, object: u64) bool {
        if (self.hasTable(object)) return true;
        if (self.document) |cached| if (cached.initialization.declared.declaration.interpretation.object.object == object) return true;
        if (self.stream) |cached| if (cached.initialization.declared.declaration.interpretation.object.object == object) return true;
        for (self.extra_streams) |slot| if (slot) |cached| if (cached.initialization.declared.declaration.interpretation.object.object == object) return true;
        if (self.queue) |cached| if (cached.initialization.declared.declaration.interpretation.object.object == object) return true;
        for (self.extra_queues) |slot| if (slot) |cached| if (cached.initialization.declared.declaration.interpretation.object.object == object) return true;
        return false;
    }
    pub fn streamSlot(self: *Resident, object: u64, ordinal: u32) *?c.DirectStream.Cached {
        if (self.stream) |cached| if (cached.initialization.declared.declaration.interpretation.object.object == object and cached.initialization.ordinal == ordinal) return &self.stream;
        for (&self.extra_streams) |*slot| if (slot.*) |cached| if (cached.initialization.declared.declaration.interpretation.object.object == object and cached.initialization.ordinal == ordinal) return slot;
        if (self.stream == null) return &self.stream;
        for (&self.extra_streams) |*slot| if (slot.* == null) return slot;
        const victim = self.next_extra_stream % self.extra_streams.len;
        self.next_extra_stream +%= 1;
        return &self.extra_streams[victim];
    }
    pub fn queueSlot(self: *Resident, object: u64, ordinal: u32) *?c.DirectQueue.Cached {
        if (self.queue) |cached| if (cached.initialization.declared.declaration.interpretation.object.object == object and cached.initialization.ordinal == ordinal) return &self.queue;
        for (&self.extra_queues) |*slot| if (slot.*) |cached| if (cached.initialization.declared.declaration.interpretation.object.object == object and cached.initialization.ordinal == ordinal) return slot;
        if (self.queue == null) return &self.queue;
        for (&self.extra_queues) |*slot| if (slot.* == null) return slot;
        const victim = self.next_extra_queue % self.extra_queues.len;
        self.next_extra_queue +%= 1;
        return &self.extra_queues[victim];
    }
    pub fn hasTableName(self: *const Resident, namespace: u64, name: []const u8) bool {
        if (self.table) |cached| if (cached.namespace == namespace and cached.name != null and std.mem.eql(u8, cached.name.?.slice(), name)) return true;
        for (self.extra_tables) |slot| if (slot) |cached| if (cached.namespace == namespace and cached.name != null and std.mem.eql(u8, cached.name.?.slice(), name)) return true;
        return false;
    }
    pub fn destroy(self: *Resident) void {
        if (self.document) |*cached| cached.deinit();
        if (self.queue) |*cached| cached.deinit();
        for (&self.extra_queues) |*slot| if (slot.*) |*cached| cached.deinit();
        if (self.stream) |*cached| cached.deinit();
        for (&self.extra_streams) |*slot| if (slot.*) |*cached| cached.deinit();
        if (self.table) |*cached| cached.table.deinit();
        for (&self.extra_tables) |*slot| if (slot.*) |*cached| cached.table.deinit();
        self.catalog.deinit();
        std.debug.assert(self.memory.used == 0);
        const allocator = self.allocator;
        allocator.destroy(self);
    }
};

/// Temporary results borrow the work arena. The caller owns the separately
/// allocated response and may destroy the arena before sending it. The final
/// fence can still discard that response after a revocation race.
pub fn execute(self: *Self, arena: *std.heap.ArenaAllocator, output_allocator: std.mem.Allocator, request: w.Request) ![]const u8 {
    return self.executeResultRef(.json, arena, output_allocator, &request);
}
pub const Output = enum { json, typed };
pub fn Result(comptime output: Output) type {
    return if (output == .json) []const u8 else w.Response;
}
pub fn executeResult(self: *Self, comptime format: Output, arena: *std.heap.ArenaAllocator, output_allocator: std.mem.Allocator, request: w.Request) !Result(format) {
    return self.executeResultRef(format, arena, output_allocator, &request);
}
pub fn executeResultRef(self: *Self, comptime format: Output, arena: *std.heap.ArenaAllocator, output_allocator: std.mem.Allocator, request: *const w.Request) !Result(format) {
    // An uncertain append, failed recovery or failed disclosure cannot leave a
    // warm Table hint behind. Full replay remains the next request's fallback.
    var discard_recovery = true;
    errdefer if (discard_recovery) {
        if (self.options.table_recovery) |slot| slot.* = null;
        if (self.options.table_recoveries) |slots| @memset(slots, null);
        if (self.options.stream_recovery) |slot| slot.* = null;
        if (self.options.stream_recoveries) |slots| @memset(slots, null);
        if (self.options.queue_recovery) |slot| slot.* = null;
        if (self.options.queue_recoveries) |slots| @memset(slots, null);
    };
    const allocator = arena.allocator();
    try request.validate(allocator);
    if (!request.connection.matches(self.configuration)) return error.CatalogDenied;
    const context = try w.Request.context(request.input(), allocator);
    const original = if (request.closure) |closure|
        try closure.proof(request.delegation.?, allocator)
    else if (request.borrow) |borrow| try borrow.proof(request.delegation.?, allocator) else if (request.delegation) |delegation| delegation.proof else request.proof;
    const original_context = if (request.closure != null or request.borrow != null) original.claim.context else if (request.delegation) |delegation| try delegation.binding.context(allocator) else context;
    var policy = try Policy.init(self.engine, self.configuration, original, original_context, if (request.delegation != null) request.proof else null);
    policy.request_execution = request.execution;
    if (request.action == .queue and request.action.queue == .admit_effect) {
        policy.effect_admission = &request.action.queue.admit_effect.signed;
        _ = try policy.observation();
    }
    policy.paged = request.action == .transaction or request.transaction != null;
    const owner = self.engine.journal.backend;
    var observation = self.engine.journal.observe;
    observation.metrics = .{};
    var request_control: backend.DataStore = .{ .backend = owner, .control = true };
    var request_data: backend.DataStore = .{ .backend = owner };
    const control = if (self.resident) |resident| &resident.control else &request_control;
    const data = if (self.resident) |resident| &resident.data else &request_data;
    if (control.backend != owner or data.backend != owner) return error.InvalidTableOwner;
    control.observe = observation;
    data.observe = observation;
    // These request-owned adapters borrow the lane's trace context, not its
    // counters. Merge their completed attempts even when execution fails.
    defer inline for (@typeInfo(@TypeOf(observation.metrics)).@"struct".field_names) |name| {
        @field(self.engine.journal.observe.metrics, name) +|= @field(control.observe.metrics, name);
        @field(self.engine.journal.observe.metrics, name) +|= @field(data.observe.metrics, name);
    };
    // Recovery, page owners and encoding scratch must actually release their
    // allocations when their scopes end. Only returned values borrow the arena.
    var request_catalog: ?*D = null;
    defer if (request_catalog) |catalog| {
        catalog.deinit();
        arena.child_allocator.destroy(catalog);
    };
    const catalog = if (self.resident) |resident| blk: {
        resident.catalog.options.table_recovery = self.options.table_recovery;
        resident.catalog.options.table_recoveries = self.options.table_recoveries;
        resident.catalog.options.stream_recovery = self.options.stream_recovery;
        resident.catalog.options.stream_recoveries = self.options.stream_recoveries;
        resident.catalog.options.queue_recovery = self.options.queue_recovery;
        resident.catalog.options.queue_recoveries = self.options.queue_recoveries;
        try resident.catalog.store.refreshSince(if (self.recovery_state) |prior| prior.* else null);
        resident.catalog.options.routing = self.options.routing;
        resident.catalog.options.routing_gate = self.options.routing_gate;
        break :blk &resident.catalog;
    } else blk: {
        request_catalog = try self.openRequestCatalog(arena.child_allocator, control, data);
        break :blk request_catalog.?;
    };
    defer if (self.resident) |resident| {
        resident.catalog.options.routing = null;
        resident.catalog.options.routing_gate = null;
    };
    var log_environment: c.DirectTransactionLog.Environment = .{};
    std.debug.assert(catalog.log_environment == null);
    var document_secret: [32]u8 = undefined;
    const check_document = request.action == .check_set and for (request.action.check_set) |item| {
        if (item == .current_document) break true;
    } else false;
    if (check_document or (request.action == .client_progress and request.action.client_progress == .update) or request.action == .transaction or request.transaction != null) {
        self.documentSecret(&document_secret);
        catalog.document_secret = &document_secret;
    }
    defer {
        catalog.document_secret = null;
        std.crypto.secureZero(u8, &document_secret);
    }
    if (request.action == .transaction) {
        log_environment.authority = .{ .secret = undefined };
        self.streamAuthority(&log_environment.authority.?);
        log_environment.clock = if (self.engine.clock != null) .{ .context = self, .read = streamTime } else null;
        catalog.log_environment = &log_environment;
    }
    defer {
        catalog.log_environment = null;
        if (log_environment.authority) |*authority| std.crypto.secureZero(u8, &authority.secret);
    }
    // Preserve fully accepted progress even when final disclosure is denied.
    // An uncertain append leaves recovery required and cannot advance this hint.
    defer if (self.recovery_state) |prior| {
        if (catalog.recoveryState()) |known| prior.* = known else |_| {}
    };
    const needs_routes = request.transaction != null or switch (request.action) {
        .client_token, .client_progress, .transaction, .historical_catalog, .workload_result => true,
        .branch => |value| value != .list,
        .record => |value| value == .stage_transaction,
        .document_source => |value| value == .reserve,
        else => false,
    };
    if (needs_routes and !try catalog.prepareClientRoutes(allocator, policy.policy(), policy.initial_writer_epoch)) {
        discard_recovery = false;
        return error.ClientRoutingPageAdvanced;
    }
    if (request.lease) |lease| try catalog.requireClientLease(lease, policy.policy());
    const execution: c.DirectTableDispatch.Execution = .{ .context = self, .connection = request.connection, .capture_read = executeCaptureRead, .ddl = executeDdl, .namespace = executeNamespace, .resource = executeResource, .log = executeLog, .document_tree = executeDocumentTree, .descriptor = executeDescriptor, .source = executeSource, .document_source = executeDocumentSource, .document_data = executeDocumentData, .stream = executeStream, .queue = executeQueue };
    const result = if (request.transaction) |selected|
        try c.DirectTransactionRead.apply(allocator, catalog, policy.policy(), selected, request.action, execution)
    else
        try c.DirectTableDispatch.apply(allocator, catalog, policy.policy(), request.action, request.delegation, execution);
    var observed = try policy.observation();
    while (true) {
        const response: w.Response = .{ .definition = c.protocol.Growth.current_definition, .context = context, .policy_revision = observed.revision, .subject = observed.subject, .result = result };
        // Both placements finish materialization before the same current-policy
        // fence. Typed outputs own their slices; they borrow neither request nor
        // resident workspace. The typed caller supplies a response arena.
        var output = if (format == .json)
            try c.protocol.Json.valueAllocBounded(output_allocator, response, w.max_response_bytes)
        else
            try c.client.LocalEndpoint.clone(output_allocator, response);
        errdefer if (format == .json) output_allocator.free(output);
        if (self.before_reply) |inject| try inject.run(inject.context, self.engine);
        var confirmed = try policy.observation();
        if (std.meta.eql(confirmed, observed)) return output;
        if (self.before_reply != null or policy.paged) return error.AuthorizationChanged;
        if (format == .json) {
            output_allocator.free(output);
            observed = confirmed;
            continue;
        }
        while (true) {
            observed = confirmed;
            output.policy_revision = observed.revision;
            output.subject = observed.subject;
            const reconfirmed = try policy.observation();
            if (std.meta.eql(reconfirmed, observed)) return output;
            confirmed = reconfirmed;
        }
    }
}

// Keep cold recovery and its large value temporaries off resident request
// stacks. The fallback owns its catalog through the request's bounded allocator.
noinline fn openRequestCatalog(self: *Self, allocator: std.mem.Allocator, control: *backend.DataStore, data: *backend.DataStore) !*D {
    const catalog = try allocator.create(D);
    errdefer allocator.destroy(catalog);
    catalog.* = try D.init(allocator, self.configuration, control.log(), control.objects(), data.log(), data.objects(), self.options);
    errdefer catalog.deinit();
    if (self.recovery_state) |prior| try catalog.recoverSince(prior.*) else try catalog.recover();
    return catalog;
}

fn streamTime(raw: *anyopaque) !?c.storage.LogTime.Sample {
    const self: *Self = @ptrCast(@alignCast(raw));
    const source = @import("LocalLogClock.zig").source(self.engine);
    return source.read(source.context);
}

fn streamAuthority(self: *Self, output: *c.storage.LogRead.Authority) void {
    var seed = self.registrar.key.secret_key.seed();
    defer std.crypto.secureZero(u8, &seed);
    std.crypto.auth.hmac.sha2.HmacSha256.create(&output.secret, "transit.catalog.stream.cursor.v1\x00", &seed);
}

fn documentSecret(self: *Self, secret: *[32]u8) void {
    var seed = self.registrar.key.secret_key.seed();
    defer std.crypto.secureZero(u8, &seed);
    std.crypto.auth.hmac.sha2.HmacSha256.create(secret, "transit.catalog.document.cursor.v1\x00", &seed);
}

fn executeDocumentSource(raw: *anyopaque, output: std.mem.Allocator, catalog: *D, policy: D.Policy, request: c.DirectDocumentSourceService.Request) !c.DirectDocumentSourceService.Result {
    const self: *Self = @ptrCast(@alignCast(raw));
    const runtime = self.document_sources orelse return error.DocumentServiceUnavailable;
    var secret: [32]u8 = undefined;
    self.documentSecret(&secret);
    defer std.crypto.secureZero(u8, &secret);
    var temporary: ?c.DirectDocumentData.Cached = null;
    defer if (temporary) |*cached| cached.deinit();
    return c.DirectDocumentSourceService.apply(output, self.engine.journal.backend.allocator, runtime, catalog, if (self.resident) |resident| &resident.document else &temporary, secret, policy, request);
}

fn executeDocumentData(raw: *anyopaque, output: std.mem.Allocator, catalog: *D, policy: D.Policy, delegation: ?c.DirectReadDelegation, request: c.DirectDocumentData.Request) !c.DirectDocumentData.Result {
    const self: *Self = @ptrCast(@alignCast(raw));
    var scratch: std.heap.ArenaAllocator = .init(catalog.allocator);
    defer scratch.deinit();
    var secret: [32]u8 = undefined;
    self.documentSecret(&secret);
    defer std.crypto.secureZero(u8, &secret);
    var temporary: ?c.DirectDocumentData.Cached = null;
    defer if (temporary) |*cached| cached.deinit();
    return c.DirectDocumentData.execute(scratch.allocator(), output, catalog, if (self.resident) |resident| &resident.document else &temporary, secret, policy, delegation, request);
}

fn executeStream(raw: *anyopaque, output: std.mem.Allocator, catalog: *D, policy: D.Policy, request: c.DirectStream.Request) !c.DirectStream.Result {
    const self: *Self = @ptrCast(@alignCast(raw));
    const resident = self.resident orelse return self.executeStreamCold(output, catalog, policy, request);
    var scratch: std.heap.ArenaAllocator = .init(catalog.allocator);
    defer scratch.deinit();
    var authority: c.storage.LogRead.Authority = undefined;
    self.streamAuthority(&authority);
    defer std.crypto.secureZero(u8, &authority.secret);
    const target_partition = request.target();
    return c.DirectStream.apply(scratch.allocator(), output, catalog, resident.streamSlot(target_partition.interpretation.object.object, target_partition.partition), catalog.options.logs.stream, .{
        .authority = authority,
        .clock = if (self.engine.clock != null) .{ .context = self, .read = streamTime } else null,
        .waiting = self.waiting,
    }, request, policy);
}
noinline fn executeStreamCold(self: *Self, output: std.mem.Allocator, catalog: *D, policy: D.Policy, request: c.DirectStream.Request) !c.DirectStream.Result {
    var scratch: std.heap.ArenaAllocator = .init(catalog.allocator);
    defer scratch.deinit();
    var temporary: ?c.DirectStream.Cached = null;
    defer if (temporary) |*cached| cached.deinit();
    var authority: c.storage.LogRead.Authority = undefined;
    self.streamAuthority(&authority);
    defer std.crypto.secureZero(u8, &authority.secret);
    return c.DirectStream.apply(scratch.allocator(), output, catalog, &temporary, catalog.options.logs.stream, .{
        .authority = authority,
        .clock = if (self.engine.clock != null) .{ .context = self, .read = streamTime } else null,
        .waiting = self.waiting,
    }, request, policy);
}

fn executeCaptureRead(raw: *anyopaque, output: std.mem.Allocator, catalog: *D, policy: D.Policy, connection: w.Connection, request: c.DirectSourceRead.Request) !c.DirectSourceRead.Result {
    const self: *Self = @ptrCast(@alignCast(raw));
    const resident = self.resident orelse return self.executeCaptureReadCold(output, catalog, policy, connection, request);
    var scratch: std.heap.ArenaAllocator = .init(catalog.allocator);
    defer scratch.deinit();
    var authority: c.storage.LogRead.Authority = undefined;
    self.streamAuthority(&authority);
    defer std.crypto.secureZero(u8, &authority.secret);
    return c.DirectSourceRead.apply(scratch.allocator(), output, catalog, resident.streamSlot(request.reference().destination.object.object, 0), catalog.options.logs.stream, .{
        .authority = authority,
        .clock = if (self.engine.clock != null) .{ .context = self, .read = streamTime } else null,
        .waiting = self.waiting,
    }, connection, request, policy);
}
noinline fn executeCaptureReadCold(self: *Self, output: std.mem.Allocator, catalog: *D, policy: D.Policy, connection: w.Connection, request: c.DirectSourceRead.Request) !c.DirectSourceRead.Result {
    var scratch: std.heap.ArenaAllocator = .init(catalog.allocator);
    defer scratch.deinit();
    var temporary: ?c.DirectStream.Cached = null;
    defer if (temporary) |*cached| cached.deinit();
    var authority: c.storage.LogRead.Authority = undefined;
    self.streamAuthority(&authority);
    defer std.crypto.secureZero(u8, &authority.secret);
    return c.DirectSourceRead.apply(scratch.allocator(), output, catalog, &temporary, catalog.options.logs.stream, .{
        .authority = authority,
        .clock = if (self.engine.clock != null) .{ .context = self, .read = streamTime } else null,
        .waiting = self.waiting,
    }, connection, request, policy);
}

fn executeDdl(raw: *anyopaque, catalog: *D, binding: d.Binding, policy: D.Policy, steps: u16) !D.Observation {
    const self: *Self = @ptrCast(@alignCast(raw));
    var runner: Runner = .{ .engine = self.engine, .principal = self.registrar.principal, .key = self.registrar.key, .role = self.registrar.role };
    return (try runner.run(catalog, binding, policy, steps)).observation;
}
fn executeQueue(raw: *anyopaque, output: std.mem.Allocator, catalog: *D, policy: D.Policy, request: c.DirectQueue.Request) anyerror!c.DirectQueue.Result {
    const self: *Self = @ptrCast(@alignCast(raw));
    if (request == .admit_effect) return self.admitQueueEffect(output, catalog, policy, request);
    const resident = self.resident orelse return self.executeQueueCold(output, catalog, policy, request);
    var scratch: std.heap.ArenaAllocator = .init(catalog.allocator);
    defer scratch.deinit();
    const target_partition = request.target();
    return c.DirectQueue.apply(scratch.allocator(), output, catalog, resident.queueSlot(target_partition.interpretation.object.object, target_partition.partition), catalog.options.logs.queue, .{
        .waiting = self.waiting,
        .clock = if (self.engine.clock != null) .{ .context = self, .read = streamTime } else null,
    }, request, policy);
}
/// Source verification belongs to this installed composition, not the client,
/// deterministic kernel, or a Station handler. The native CAS fences every
/// policy change between the Queue read and admission. No transport is invoked.
fn admitQueueEffect(self: *Self, output: std.mem.Allocator, catalog: *D, policy: D.Policy, request: c.DirectQueue.Request) !c.DirectQueue.Result {
    try request.validate(policy.subject.principal(), self.configuration.scope);
    const intent = request.admit_effect;
    const command = intent.signed.request.command.admit_effect;
    const position = try self.engine.journal.tail();
    const result = try executeQueue(self, output, catalog, policy, .{ .page = .{ .cursor = intent.cursor, .limits = .{ .rows = 1, .encoded_bytes = 4 * 1024 * 1024 } } });
    if (result == .recovering) return result;
    defer result.deinit(output);
    if (result != .page or result.page.rows.len != 1) return error.InvalidEffectSource;
    const row = result.page.rows[0];
    const execution = row.execution orelse return error.UnverifiedEffectIntent;
    var scratch: std.heap.ArenaAllocator = .init(catalog.allocator);
    defer scratch.deinit();
    const bytes = try row.encoded.decode(scratch.allocator(), 4 * 1024 * 1024);
    var row_digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &row_digest, .{});
    const source: c.protocol.EffectAdmission.Source = .{
        .record = .{ .target = intent.cursor.receipt.claim.target, .operation = row.operation, .ordinal = row.ordinal },
        .offset = row.lease.original.offset,
        .execution = execution,
        .row_sha256 = row_digest,
    };
    if (!std.meta.eql(source, command.source)) return error.InvalidEffectSource;
    // Lease liveness schedules consumers; it is deliberately not execution
    // authority. Immutable original selection and current rights are required.
    _ = try self.engine.admitCommittedEffect(intent.signed, .{ .position = position, .source = source });
    const commitment = try source.commitment();
    const effect = try self.engine.effectAdmission(command.pid, commitment.key) orelse return error.InvalidHistory;
    return .{ .effect_admission = .{ .effect = effect, .position = self.engine.head.position } };
}

noinline fn executeQueueCold(self: *Self, output: std.mem.Allocator, catalog: *D, policy: D.Policy, request: c.DirectQueue.Request) !c.DirectQueue.Result {
    var scratch: std.heap.ArenaAllocator = .init(catalog.allocator);
    defer scratch.deinit();
    var temporary: ?c.DirectQueue.Cached = null;
    defer if (temporary) |*cached| cached.deinit();
    return c.DirectQueue.apply(scratch.allocator(), output, catalog, &temporary, catalog.options.logs.queue, .{
        .waiting = self.waiting,
        .clock = if (self.engine.clock != null) .{ .context = self, .read = streamTime } else null,
    }, request, policy);
}
fn executeNamespace(raw: *anyopaque, catalog: *D, binding: c.DirectNamespace.Binding, policy: D.Policy, steps: u16) !c.DirectNamespace.Observation {
    const self: *Self = @ptrCast(@alignCast(raw));
    var runner: Runner = .{ .engine = self.engine, .principal = self.registrar.principal, .key = self.registrar.key, .role = self.registrar.role };
    return (try runner.runNamespace(catalog, binding, policy, steps)).observation;
}

fn executeResource(raw: *anyopaque, catalog: *D, binding: c.DirectResource.Binding, policy: D.Policy, command: c.DirectResource.Command, steps: u16, signed_allocation: ?c.DirectResource.SignedAllocation) !c.DirectResource.Observation {
    const self: *Self = @ptrCast(@alignCast(raw));
    var runner: Runner = .{ .engine = self.engine, .principal = self.registrar.principal, .key = self.registrar.key, .role = self.registrar.role };
    return (try runner.runResource(catalog, binding, policy, command, steps, signed_allocation)).observation;
}
fn executeLog(raw: *anyopaque, catalog: *D, binding: d.Binding, policy: D.Policy, steps: u16) !c.DirectLog.Observation {
    const self: *Self = @ptrCast(@alignCast(raw));
    var runner: Runner = .{ .engine = self.engine, .principal = self.registrar.principal, .key = self.registrar.key, .role = self.registrar.role };
    return runner.runLog(catalog, binding, policy, steps);
}
fn executeDocumentTree(raw: *anyopaque, catalog: *D, binding: d.Binding, policy: D.Policy, steps: u16) !c.DirectDocumentTree.Observation {
    const self: *Self = @ptrCast(@alignCast(raw));
    var runner: Runner = .{ .engine = self.engine, .principal = self.registrar.principal, .key = self.registrar.key, .role = self.registrar.role };
    return runner.runPartition(c.DirectDocumentTree, catalog, binding, policy, steps);
}

fn executeDescriptor(raw: *anyopaque, catalog: *D, request: c.DirectDefinition.Request, policy: D.Policy, steps: u16) !c.DirectDefinition.Observation {
    const self: *Self = @ptrCast(@alignCast(raw));
    var runner: Runner = .{ .engine = self.engine, .principal = self.registrar.principal, .key = self.registrar.key, .role = self.registrar.role };
    return runner.runDefinition(catalog, request, policy, steps);
}

fn executeSource(raw: *anyopaque, catalog: *D, request: c.DirectSource.Request, policy: D.Policy, steps: u16) !c.DirectSource.Observation {
    const self: *Self = @ptrCast(@alignCast(raw));
    var runner: Runner = .{ .engine = self.engine, .principal = self.registrar.principal, .key = self.registrar.key, .role = self.registrar.role };
    return runner.runSource(catalog, request, policy, steps);
}
