//! Private server child. Durable waits and child intent remain in Station;
//! this runner supplies trusted time, signed access checks and bounded polling.
const std = @import("std");
const q = @import("transit_query");
const tx_station = @import("station_behavior");
const Controller = q.station.Controller;
const Http = @import("transactional_http_internal");
const Rpc = @import("transactional_grpc_internal");
const TxController = tx_station.ServiceController;
const Files = @import("Files.zig");
const telemetry = q.wire.observability.telemetry;

pub const Mode = enum {
    observe,
    lifecycle,
    http_exchange,
    http_outbox,
    rpc_outbox,
    query_queue,
    pub fn controller(self: @This()) !Controller.Mode {
        return switch (self) {
            .observe => .observe,
            .lifecycle => .lifecycle,
            .http_exchange, .http_outbox, .rpc_outbox, .query_queue => error.InvalidController,
        };
    }
};
pub const OutboxRegistration = union(enum) {
    http: Http.OutboxBinding,
    rpc: Rpc.OutboxBinding,

    pub fn from(config: anytype) ?OutboxRegistration {
        if (config.http_outbox) |binding| return .{ .http = binding };
        if (config.rpc_outbox) |binding| return .{ .rpc = binding };
        return null;
    }

    pub fn validate(self: OutboxRegistration) !void {
        switch (self) {
            inline else => |binding| try binding.validate(),
        }
    }

    pub fn actor(self: OutboxRegistration) tx_station.Actor.Declaration {
        return switch (self) {
            inline else => |binding| binding.actor,
        };
    }
};

pub const QueueWorker = union(enum) {
    outbox: struct { selection: Http.Capture.Outbox, binding: OutboxRegistration },
    query: q.direct.RetainedTableQueue,

    pub fn from(allocator: std.mem.Allocator, config: anytype) !?QueueWorker {
        if (config.query_queue) |binding| {
            try binding.validate();
            return .{ .query = binding };
        }
        const registration = OutboxRegistration.from(config) orelse return null;
        try registration.validate();
        return .{ .outbox = .{ .selection = try Http.Capture.Outbox.init(allocator, registration.actor()), .binding = registration } };
    }
    pub fn connection(self: QueueWorker) tx_station.catalog.DirectTableProtocol.Connection {
        return switch (self) {
            .query => |v| v.connection,
            .outbox => |v| v.binding.actor().connection,
        };
    }
    pub fn check(self: QueueWorker, arena: *std.heap.ArenaAllocator, client: tx_station.catalog.DirectTableClient) !void {
        switch (self) {
            .query => |v| try v.check(arena, client),
            .outbox => |v| try v.selection.check(arena, client),
        }
    }
    // Capacity can defer a control read independently of the actor's work. Only
    // recognize an explicit response from this check, including its data call.
    fn checkAvailable(self: QueueWorker, arena: *std.heap.ArenaAllocator, client: tx_station.catalog.DirectTableClient) !bool {
        client.authority.last_rejection = null;
        client.service.last_rejection = null;
        self.check(arena, client) catch |err| {
            if (err == error.AuthorityUnavailable) {
                for ([_]*q.wire.Client{ client.authority, client.service }) |wire| {
                    if (wire.last_rejection == .HttpCapacity or wire.last_rejection == .ControlCapacity) return false;
                }
            }
            return err;
        };
        return true;
    }
    fn step(self: QueueWorker, init: std.process.Init, arena: *std.heap.ArenaAllocator, client: tx_station.catalog.DirectTableClient, wait_ms: u32, workspace: []const u8) !bool {
        return switch (self) {
            .query => |v| (try v.stepIn(arena, client, wait_ms, .{ .io = init.io, .path = workspace })) == .completed,
            .outbox => |v| outboxStep(init, arena, v.selection, client, v.binding, wait_ms),
        };
    }
};

pub const Config = struct {
    url: []const u8,
    realm: u64,
    principal: u64,
    seed_file: []const u8,
    mode: Mode,
    http_exchange: ?Http.Binding = null,
    http_outbox: ?Http.OutboxBinding = null,
    rpc_outbox: ?Rpc.OutboxBinding = null,
    query_queue: ?q.direct.RetainedTableQueue = null,
    query_result_port: ?u16 = null,
    query_result_container: bool = false,
    watches: []const Controller.Watch = &.{},
    transactional: []const TxController.Watch = &.{},
    lease_ms: u64 = 30000,
    interval_ms: u32 = 100,
    request_timeout_ms: u32 = 2000,
    status_file: []const u8,
    boot: [16]u8,
    local_stop: ?[]const u8 = null,
};

pub const Stop = struct { boot: [16]u8, pid: u64, generation: u64, failure: u64 };

const Gate = struct {
    init: std.process.Init,
    config: Config,
    scratch: std.heap.ArenaAllocator,
    fn stopped(context: *anyopaque, process: q.protocol.Growth.Process) anyerror!bool {
        const self: *Gate = @ptrCast(@alignCast(context));
        defer _ = self.scratch.reset(.retain_capacity);
        const allocator = self.scratch.allocator();
        const request: Stop = .{ .boot = self.config.boot, .pid = process.pid, .generation = process.generation, .failure = process.failure.? };
        const directory = self.config.local_stop.?;
        const response = Files.read(Stop, self.init.io, allocator, try std.fs.path.join(allocator, &.{ directory, "stopped.json" })) catch |err| blk: {
            if (err != error.FileNotFound) return err;
            break :blk null;
        };
        if (response) |value| if (std.meta.eql(value, request)) return true;
        _ = try Files.jsonIfChanged(self.init.io, allocator, try std.fs.path.join(allocator, &.{ directory, "stop.json" }), request);
        return false;
    }
};

pub const Status = struct { boot: [16]u8, ready: bool, completed_passes: u64, observed_ms: i64 = 0, error_name: ?[]const u8 = null };

pub fn main(init: std.process.Init) !void {
    const status = telemetry.runService(init, "transit-station-service", .info, run);
    if (status != 0) std.process.exit(status);
}

fn bootInstance(boot: [16]u8) u64 {
    return std.mem.readInt(u64, boot[0..8], .little) | 1;
}

fn run(init: std.process.Init, diagnostics: *telemetry.Runtime) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) return error.ExpectedConfig;
    const config = try Files.read(Config, init.io, init.arena.allocator(), args[1]);
    if (config.interval_ms == 0 or config.interval_ms > 60000 or config.request_timeout_ms == 0 or config.request_timeout_ms > 60000 or
        config.lease_ms == 0 or (config.mode == .http_exchange) != (config.http_exchange != null) or
        (config.mode == .http_outbox) != (config.http_outbox != null) or
        (config.mode == .rpc_outbox) != (config.rpc_outbox != null) or
        (config.mode == .query_queue) != (config.query_queue != null))
        return error.InvalidConfiguration;

    if (config.query_result_container and config.query_result_port == null) return error.InvalidConfiguration;
    if (config.query_result_port) |port| if (port == 0 or config.query_queue == null) return error.InvalidConfiguration;

    var client = q.wire.Client.init(init.gpa, init.io, config.url);
    defer client.deinit();
    client.observer = diagnostics;
    client.timeout_ms = config.request_timeout_ms;

    var data_client = q.wire.Client.init(init.gpa, init.io, config.url);
    defer data_client.deinit();
    data_client.observer = diagnostics;
    data_client.timeout_ms = config.request_timeout_ms;

    const registered = try QueueWorker.from(init.gpa, config);
    if (registered != null and config.request_timeout_ms <= @min(config.interval_ms, 1000)) return error.InvalidConfiguration;
    if (config.http_exchange != null or registered != null) {
        const connection = if (config.http_exchange) |binding| binding.connection else registered.?.connection();
        if (config.watches.len != 0 or config.transactional.len != 0 or config.local_stop != null or
            connection.principal != config.principal or connection.scope.realm != config.realm) return error.InvalidController;
        var key = try q.wire.readKey(init.gpa, init.io, config.seed_file);
        defer std.crypto.secureZero(u8, std.mem.asBytes(&key));
        const data: tx_station.catalog.DirectTableClient = .{ .allocator = init.gpa, .authority = &client, .service = &data_client, .connection = connection, .key = key };
        if (registered) |worker| return runQueue(init, config, worker, data);
        return runHttp(init, config, config.http_exchange.?, data);
    }
    if ((config.watches.len > 0) == (config.transactional.len > 0)) return error.InvalidController;
    var gate: Gate = .{ .init = init, .config = config, .scratch = .init(init.gpa) };
    defer gate.scratch.deinit();

    const is_tx = config.transactional.len > 0;
    var legacy_controller: ?Controller = if (!is_tx) .{
        .client = &client,
        .realm = config.realm,
        .principal = config.principal,
        .key = try q.wire.readKey(init.gpa, init.io, config.seed_file),
        .mode = try config.mode.controller(),
        .watches = config.watches,
    } else null;
    defer if (legacy_controller) |*ctrl| std.crypto.secureZero(u8, std.mem.asBytes(&ctrl.key));

    var tx_controller: ?TxController = if (is_tx) try TxController.init(
        init.gpa,
        &client,
        &data_client,
        config.realm,
        config.principal,
        try q.wire.readKey(init.gpa, init.io, config.seed_file),
        switch (try config.mode.controller()) {
            .observe => .observe,
            .lifecycle => .lifecycle,
        },
        config.transactional,
        config.lease_ms,
        bootInstance(config.boot),
    ) else null;
    defer if (tx_controller) |*ctrl| ctrl.deinit();

    if (config.local_stop != null) {
        if (legacy_controller) |*ctrl| ctrl.retry_gate = .{ .context = &gate, .stopped = Gate.stopped };
        if (tx_controller) |*ctrl| ctrl.retry_gate = .{ .context = &gate, .stopped = Gate.stopped };
    }

    var status: Status = .{ .boot = config.boot, .ready = false, .completed_passes = 0 };
    try Files.json(init.io, init.gpa, config.status_file, status);
    defer {
        status.ready = false;
        Files.json(init.io, init.gpa, config.status_file, status) catch {};
    }

    var checked: ?std.Io.Timestamp = null;
    var failures: u8 = 0;
    var published: ?std.Io.Timestamp = null;
    const pure_timer_wait = is_tx and config.mode == .observe and config.transactional.len == 1 and
        config.transactional[0].timers != null and config.transactional[0].child == null;

    while (true) {
        const now = std.Io.Clock.awake.now(init.io);
        const progress = advance(init, if (legacy_controller) |*c_ref| c_ref else null, if (tx_controller) |*t_ref| t_ref else null, config.interval_ms, &checked, now) catch |err| {
            status.ready = false;
            status.error_name = @errorName(err);
            status.observed_ms = @intCast(std.Io.Clock.awake.now(init.io).toMilliseconds());
            _ = try Files.jsonIfChanged(init.io, init.gpa, config.status_file, status);
            diagnostics.event(.{ .name = "station.controller.retry", .level = .warn, .error_type = @errorName(err), .outcome = .failed });
            const transient = (q.wire.Client.unavailable(err) or err == error.AuthorityUnavailable) and err != error.AuthorityTransportDenied;
            if (!transient) return err;
            // Admission pressure establishes neither owner failure nor an
            // outcome for a pending mutation. Keep its exact signed request.
            const capacity_refusal = client.last_rejection == .HttpCapacity or client.last_rejection == .ControlCapacity or
                data_client.last_rejection == .HttpCapacity or data_client.last_rejection == .ControlCapacity;
            if (!capacity_refusal) {
                if (failures == 2) return err;
                failures += 1;
            }
            checked = null;
            try init.io.sleep(.fromMilliseconds(config.interval_ms), .awake);
            continue;
        };
        failures = 0;
        const recovered = !status.ready;
        status.ready = true;
        status.error_name = null;
        if (recovered or published == null or published.?.durationTo(now).toMilliseconds() >= 1000) {
            status.completed_passes = if (legacy_controller) |ctrl| ctrl.completed_passes else tx_controller.?.completed_passes;
            status.observed_ms = @intCast(now.toMilliseconds());
            _ = try Files.jsonIfChanged(init.io, init.gpa, config.status_file, status);
            published = now;
        }
        if (!progress and !pure_timer_wait) try init.io.sleep(.fromMilliseconds(config.interval_ms), .awake);
    }
}

// One attempt can remain blocked at its peer while a separate, read-only
// client verifies the actor, Queue and control KV for the supervisor.
const QueueProgress = struct {
    completed: std.atomic.Value(u64) = .init(0),
    retry_error: std.atomic.Value(u16) = .init(0),
};

fn runQueue(init: std.process.Init, config: Config, worker: QueueWorker, client: tx_station.catalog.DirectTableClient) !void {
    var progress: QueueProgress = .{};
    var status: Status = .{ .boot = config.boot, .ready = false, .completed_passes = 0 };
    try Files.json(init.io, init.gpa, config.status_file, status);
    var failure: ?anyerror = null;
    errdefer {
        status.ready = false;
        if (failure) |err| status.error_name = @errorName(err);
        status.completed_passes = progress.completed.load(.acquire);
        status.observed_ms = @intCast(std.Io.Clock.awake.now(init.io).toMilliseconds());
        Files.json(init.io, init.gpa, config.status_file, status) catch {};
    }

    // Installation credentials are shared, connection state and buffers are
    // not. Only the data task can submit claims, settlements or effects.
    var authority = q.wire.Client.init(init.gpa, init.io, config.url);
    defer authority.deinit();
    authority.timeout_ms = config.request_timeout_ms;
    authority.observer = client.authority.observer;
    var service = q.wire.Client.init(init.gpa, init.io, config.url);
    defer service.deinit();
    service.timeout_ms = config.request_timeout_ms;
    service.observer = client.service.observer;
    var reader = client;
    reader.authority = &authority;
    reader.service = &service;
    var scratch: std.heap.ArenaAllocator = .init(init.gpa);
    defer scratch.deinit();
    while (!(worker.checkAvailable(&scratch, reader) catch |err| {
        failure = err;
        return err;
    })) {
        _ = scratch.reset(.retain_capacity);
        try init.io.sleep(.fromMilliseconds(@min(config.interval_ms, 1000)), .awake);
    }
    // Bind the result listener before reporting this activation ready.
    var listener: ?std.Io.net.Server = if (config.query_result_port) |port| try (try std.Io.net.IpAddress.parseIp4(if (config.query_result_container) "0.0.0.0" else "127.0.0.1", port)).listen(init.io, .{ .reuse_address = true }) else null;
    defer if (listener) |*opened| opened.deinit(init.io);
    const Task = union(enum) { work: anyerror!void, control: anyerror!void, results: anyerror!void };
    var events: [3]Task = undefined;
    var tasks: std.Io.Select(Task) = .init(init.io, &events);
    defer tasks.cancelDiscard();
    if (listener) |*opened| try tasks.concurrent(.results, @import("QueryResults.zig").serve, .{ init, config.query_result_port.?, opened, config.query_queue.?, client });
    try tasks.concurrent(.control, queueControl, .{ init, config, worker, reader, &progress, &scratch, &status });
    try tasks.concurrent(.work, queueWork, .{ init, config, worker, client, &progress });
    switch (try tasks.await()) {
        inline else => |result| result catch |err| {
            failure = err;
            return err;
        },
    }
}

fn queueControl(init: std.process.Init, config: Config, worker: QueueWorker, client: tx_station.catalog.DirectTableClient, progress: *QueueProgress, scratch: *std.heap.ArenaAllocator, status: *Status) !void {
    var available = true;
    while (true) {
        // The first check ran before either task started.
        const failure = progress.retry_error.load(.acquire);
        status.ready = available and failure == 0;
        status.error_name = if (failure != 0) @errorName(@errorFromInt(failure)) else if (!available) "AuthorityUnavailable" else null;
        status.completed_passes = progress.completed.load(.acquire);
        status.observed_ms = @intCast(std.Io.Clock.awake.now(init.io).toMilliseconds());
        try Files.json(init.io, init.gpa, config.status_file, status.*);
        try init.io.sleep(.fromMilliseconds(1000), .awake);
        _ = scratch.reset(.retain_capacity);
        available = try worker.checkAvailable(scratch, client);
    }
}

fn queueWork(init: std.process.Init, config: Config, worker: QueueWorker, client: tx_station.catalog.DirectTableClient, progress: *QueueProgress) !void {
    var scratch: std.heap.ArenaAllocator = .init(init.gpa);
    defer scratch.deinit();
    const wait_ms = @min(config.interval_ms, 1000);
    while (true) {
        _ = scratch.reset(.retain_capacity);
        const progressed = worker.step(init, &scratch, client, wait_ms, std.fs.path.dirname(config.status_file) orelse ".") catch |err| {
            // Recover the durable round before submitting an original again.
            if ((!q.wire.Client.unavailable(err) or err == error.AuthorityTransportDenied) and
                err != error.ActorProgressUnresolved and err != error.QueryQueueUnresolved and err != error.TransactionConflict) return err;
            progress.retry_error.store(@intFromError(err), .release);
            try init.io.sleep(.fromMilliseconds(wait_ms), .awake);
            continue;
        };
        if (progressed) _ = progress.completed.fetchAdd(1, .release);
        progress.retry_error.store(0, .release);
    }
}

fn outboxStep(init: std.process.Init, scratch: *std.heap.ArenaAllocator, outbox: Http.Capture.Outbox, client: tx_station.catalog.DirectTableClient, registration: OutboxRegistration, milliseconds: u32) !bool {
    const activation = (try outbox.next(scratch, client, milliseconds)) orelse return false;
    switch (registration) {
        .http => |http| {
            const binding = try http.select(scratch, client, activation.source);
            _ = try Http.checked(scratch, init.io, client, binding);
            try outbox.acknowledge(scratch, client, activation);
            _ = try Http.advance(init.gpa, init.io, client, binding);
        },
        .rpc => |rpc| {
            const binding = rpc.binding(activation.source);
            _ = try Rpc.checked(scratch, init.io, client, binding, rpc.files);
            try outbox.acknowledge(scratch, client, activation);
            _ = try Rpc.advance(init.gpa, init.io, client, binding, rpc.files);
        },
    }
    try outbox.finish(scratch, client, activation);
    return true;
}

fn runHttp(init: std.process.Init, config: Config, binding: Http.Binding, client: tx_station.catalog.DirectTableClient) !void {
    var scratch: std.heap.ArenaAllocator = .init(init.gpa);
    defer scratch.deinit();
    var status: Status = .{ .boot = config.boot, .ready = false, .completed_passes = 0 };
    try Files.json(init.io, init.gpa, config.status_file, status);
    errdefer {
        status.ready = false;
        Files.json(init.io, init.gpa, config.status_file, status) catch {};
    }
    while (true) {
        _ = scratch.reset(.retain_capacity);
        _ = Http.checked(&scratch, init.io, client, binding) catch |err| {
            status.error_name = @errorName(err);
            return err;
        };
        status.ready = true;
        status.observed_ms = @intCast(std.Io.Clock.awake.now(init.io).toMilliseconds());
        try Files.json(init.io, init.gpa, config.status_file, status);
        if (status.completed_passes == 0) {
            _ = Http.advance(init.gpa, init.io, client, binding) catch |err| {
                status.error_name = @errorName(err);
                return err;
            };
            status.completed_passes = 1;
            continue;
        }
        try init.io.sleep(.fromMilliseconds(@max(config.interval_ms, 1000)), .awake);
    }
}

fn advance(
    init: std.process.Init,
    legacy: ?*Controller,
    transactional: ?*TxController,
    interval_ms: u32,
    checked: *?std.Io.Timestamp,
    now: std.Io.Timestamp,
) !bool {
    if (checked.* == null or checked.*.?.durationTo(now).toMilliseconds() >= 1000) {
        if (legacy) |ctrl| try ctrl.check();
        if (transactional) |ctrl| try ctrl.check();
        checked.* = now;
    }
    if (legacy) |ctrl| {
        const wall = std.Io.Clock.real.now(init.io).toMilliseconds();
        if (wall <= 0 or wall > std.math.maxInt(u64)) return error.InvalidClock;
        return ctrl.step(@intCast(wall));
    }
    const wait_ms: u32 = @min(interval_ms, 1000);
    return transactional.?.step(wait_ms);
}
