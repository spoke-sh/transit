//! Private server child. Durable waits and child intent remain in Station;
//! this runner supplies trusted time, signed access checks, bounded QueueWait
//! wakeups, and supervised transactional HTTP, gRPC, and Query worker loops.
const std = @import("std");
const q = @import("transit_query");
const tx_station = @import("station_transaction_internal");
const tx_http = @import("transit_station_http_transactional");
const tx_grpc = @import("transit_station_grpc_transactional");
const tx_query = @import("transit_query_transactional");
const c = tx_station.catalog;
const p = q.protocol;
const d = p.DataLifecycle;
const g = p.Growth;
const Controller = q.station.Controller;
const TxController = tx_station.ServiceController;
const Files = @import("Files.zig");
const telemetry = q.wire.observability.telemetry;

pub const Mode = enum {
    observe,
    lifecycle,
    http_worker,
    grpc_worker,
    query_worker,

    pub fn isController(self: Mode) bool {
        return self == .observe or self == .lifecycle;
    }
};

pub const HttpWorker = struct {
    connection: c.DirectTableProtocol.Connection,
    namespace: u64,
    caller_pid: u64,
    generation: u64,
    code: u32 = 1,
    workload: ?[32]u8 = null,
    metadata: d.Definition,
    staging: d.Definition,
    stream: c.DirectLog.Definition,
    outbox: p.StreamQueue.Partition,
    reply_inbox: p.StreamQueue.Partition,
    endpoint_revision: u64,
    endpoint: tx_http.http.Transport.Endpoint,
    credentials: []const tx_http.Intent.Credential = &.{},
    scope: ?tx_http.Intent.Scope = null,
    max_active_slots: u8 = 4,
};

pub const GrpcWorker = struct {
    connection: c.DirectTableProtocol.Connection,
    namespace: u64,
    caller_pid: u64,
    generation: u64,
    code: u32 = 1,
    workload: ?[32]u8 = null,
    metadata: d.Definition,
    staging: d.Definition,
    stream: c.DirectLog.Definition,
    outbox: p.StreamQueue.Partition,
    reply_inbox: p.StreamQueue.Partition,
    endpoint_revision: u64,
    endpoint: tx_grpc.grpc.Endpoint,
    response_metadata: []const []const u8 = &.{},
    credentials: []const tx_grpc.Intent.Credential = &.{},
    retry_policy: ?tx_grpc.Policy.Retry = null,
    scope: ?tx_grpc.Intent.Scope = null,
    max_active_slots: u8 = 4,
};

pub const QueryWorker = struct {
    connection: c.DirectTableProtocol.Connection,
    storage: tx_query.retained.Records.Storage,
    work_queue: p.StreamQueue.Partition,
    account: [32]u8,
    worker_pid: u64 = 0,
    generation: u64 = 0,
    code: u32 = 1,
    workload: ?[32]u8 = null,
    activation_directory: ?[]const u8 = null,
    adapter_budget: usize = tx_query.retained.Records.adapter_memory_bytes,
    max_active_slots: u8 = 4,
};

pub const Worker = union(enum) {
    http: HttpWorker,
    grpc: GrpcWorker,
    query: QueryWorker,

    pub fn connection(self: Worker) c.DirectTableProtocol.Connection {
        return switch (self) {
            .http => |hw| hw.connection,
            .grpc => |gw| gw.connection,
            .query => |qw| qw.connection,
        };
    }
};

pub const Config = struct {
    url: []const u8,
    realm: u64,
    principal: u64,
    seed_file: []const u8,
    mode: Mode,
    watches: []const Controller.Watch = &.{},
    transactional: []const TxController.Watch = &.{},
    worker: ?Worker = null,
    lease_ms: u64 = 30000,
    interval_ms: u32 = 100,
    idle_max_interval_ms: u32 = 1000,
    request_timeout_ms: u32 = 2000,
    status_file: []const u8,
    boot: [16]u8,
    local_stop: ?[]const u8 = null,
};

pub const Stop = struct { boot: [16]u8, pid: u64, generation: u64, failure: u64 };

pub fn validateWorker(principal: u64, mode: Mode, worker: Worker) !void {
    const conn = worker.connection();
    try conn.validate();
    if (conn.principal != principal or conn.role != null) return error.InvalidController;

    switch (worker) {
        .http => |hw| {
            if (mode != .http_worker) return error.InvalidController;
            if (hw.namespace == 0 or hw.namespace > p.max_counter or
                hw.caller_pid == 0 or hw.caller_pid > p.max_counter or
                hw.generation == 0 or hw.endpoint_revision == 0 or
                hw.max_active_slots == 0 or hw.max_active_slots > tx_http.Executor.max_slots)
                return error.InvalidController;
            try hw.endpoint.validate();
            if (hw.endpoint.ca_file) |ca| {
                if (!std.fs.path.isAbsolute(ca)) return error.InvalidController;
            }
            if (hw.credentials.len > 16) return error.InvalidController;
            for (hw.credentials, 0..) |cred, i| {
                if (cred.version == 0 or cred.binding.len == 0 or !std.fs.path.isAbsolute(cred.file))
                    return error.InvalidController;
                tx_http.http.validateHeader(cred.header, "") catch return error.InvalidController;
                for (hw.credentials[0..i]) |prev| {
                    if (std.mem.eql(u8, prev.binding, cred.binding)) return error.InvalidController;
                }
            }
            try hw.metadata.validate();
            try conn.object(hw.metadata.object);
            try hw.staging.validate();
            try conn.object(hw.staging.object);
            try hw.stream.validate();
            if (hw.stream.kind() != .stream or hw.stream.properties.namespace != hw.namespace)
                return error.InvalidController;
            try conn.object(hw.stream.stored.declaration.interpretation.object);
            try hw.outbox.validate();
            try conn.object(hw.outbox.interpretation.object);
            try hw.reply_inbox.validate();
            try conn.object(hw.reply_inbox.interpretation.object);
        },
        .grpc => |gw| {
            if (mode != .grpc_worker) return error.InvalidController;
            if (gw.namespace == 0 or gw.namespace > p.max_counter or
                gw.caller_pid == 0 or gw.caller_pid > p.max_counter or
                gw.generation == 0 or gw.endpoint_revision == 0 or
                gw.max_active_slots == 0 or gw.max_active_slots > tx_grpc.Executor.max_slots)
                return error.InvalidController;
            try gw.endpoint.validate();
            if (gw.endpoint.ca_file) |ca| {
                if (!std.fs.path.isAbsolute(ca)) return error.InvalidController;
            }
            if (gw.credentials.len > 16) return error.InvalidController;
            for (gw.credentials, 0..) |cred, i| {
                if (cred.version == 0 or cred.binding.len == 0 or cred.metadata.len == 0 or !std.fs.path.isAbsolute(cred.file))
                    return error.InvalidController;
                for (gw.credentials[0..i]) |prev| {
                    if (std.mem.eql(u8, prev.binding, cred.binding)) return error.InvalidController;
                }
            }
            try gw.metadata.validate();
            try conn.object(gw.metadata.object);
            try gw.staging.validate();
            try conn.object(gw.staging.object);
            try gw.stream.validate();
            if (gw.stream.kind() != .stream or gw.stream.properties.namespace != gw.namespace)
                return error.InvalidController;
            try conn.object(gw.stream.stored.declaration.interpretation.object);
            try gw.outbox.validate();
            try conn.object(gw.outbox.interpretation.object);
            try gw.reply_inbox.validate();
            try conn.object(gw.reply_inbox.interpretation.object);
        },
        .query => |qw| {
            if (mode != .query_worker) return error.InvalidController;
            try qw.storage.validate();
            try qw.work_queue.validate();
            try conn.object(qw.storage.control_kv.object);
            if (qw.storage.staging_kv) |staging| try conn.object(staging.object);
            try conn.object(qw.storage.payload_stream.stored.declaration.interpretation.object);
            try conn.object(qw.work_queue.interpretation.object);
            if (qw.adapter_budget == 0 or qw.adapter_budget > tx_query.retained.Records.adapter_memory_bytes or
                qw.max_active_slots == 0 or qw.max_active_slots > tx_query.Executor.max_slots)
                return error.InvalidController;
            if (qw.worker_pid != 0) {
                if (qw.worker_pid > p.max_counter or qw.generation == 0) return error.InvalidController;
                const dir = qw.activation_directory orelse return error.InvalidController;
                if (!std.fs.path.isAbsolute(dir)) return error.InvalidController;
            } else if (qw.generation != 0) {
                return error.InvalidController;
            }
        },
    }
}

fn verifyReadableFile(gpa: std.mem.Allocator, io: std.Io, path: []const u8, limit: usize, zero_secret: bool) !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(limit));
    defer {
        if (zero_secret) std.crypto.secureZero(u8, bytes);
        gpa.free(bytes);
    }
}

fn isKeepAliveClose(err: anyerror) bool {
    return switch (err) {
        error.HttpConnectionClosing,
        error.EndOfStream,
        error.ConnectionResetByPeer,
        error.ReadFailed,
        error.WriteFailed,
        => true,
        else => false,
    };
}

pub fn checkWorkerAccess(
    gpa: std.mem.Allocator,
    io: std.Io,
    native: *q.wire.Client,
    data: *q.wire.Client,
    observed_epoch: *?u64,
    realm: u64,
    principal: u64,
    key: p.Ed25519.KeyPair,
    worker: Worker,
    probe_step: ?u64,
) !void {
    var last_err: anyerror = error.EndOfStream;
    for (0..6) |attempt| {
        return checkWorkerAccessOnce(gpa, io, native, data, observed_epoch, realm, principal, key, worker, probe_step) catch |err| {
            const capacity = ((err == error.AuthorityUnavailable or q.wire.Client.unavailable(err)) and
                err != error.AuthorityTransportDenied and
                (native.last_rejection == .HttpCapacity or
                    native.last_rejection == .ControlCapacity or
                    data.last_rejection == .HttpCapacity or
                    data.last_rejection == .ControlCapacity));
            const retryable = isKeepAliveClose(err) or native.contended(err) or data.contended(err) or capacity;
            if (!retryable) return err;
            last_err = err;
            if (attempt > 0 or capacity) {
                try io.sleep(.fromMilliseconds(25), .awake);
            }
            continue;
        };
    }
    return last_err;
}

fn writeStatus(io: std.Io, allocator: std.mem.Allocator, path: []const u8, status: Status) !void {
    const bytes = try p.Json.valueAlloc(allocator, status);
    defer allocator.free(bytes);
    if (bytes.len > 65536) return error.InstallationRecordTooLarge;
    const directory = try std.Io.Dir.cwd().openDir(io, std.fs.path.dirname(path) orelse ".", .{ .iterate = true });
    defer directory.close(io);
    var file = try directory.createFileAtomic(io, std.fs.path.basename(path), .{ .replace = true, .permissions = .fromMode(0o600) });
    defer file.deinit(io);
    try file.file.writeStreamingAll(io, bytes);
    try file.replace(io);
}

fn observeStream(
    arena: *std.heap.ArenaAllocator,
    table_client: c.DirectTableClient,
    target: p.StreamQueue.Partition,
) !p.StreamQueue.Cut {
    for (0..256) |_| {
        const res = try c.DirectStreamClient.apply(arena, table_client, .{ .observe = target });
        if (res == .recovering) continue;
        return res.cut;
    }
    return error.AuthorityUnavailable;
}

fn observeQueue(
    arena: *std.heap.ArenaAllocator,
    table_client: c.DirectTableClient,
    target: p.StreamQueue.Partition,
) !p.StreamQueue.Cut {
    for (0..256) |_| {
        const res = try c.DirectQueueClient.apply(arena, table_client, .{ .observe = target });
        if (res == .recovering) continue;
        return res.cut;
    }
    return error.AuthorityUnavailable;
}

fn checkWorkerAccessOnce(
    gpa: std.mem.Allocator,
    io: std.Io,
    native: *q.wire.Client,
    data: *q.wire.Client,
    observed_epoch: *?u64,
    realm: u64,
    principal: u64,
    key: p.Ed25519.KeyPair,
    worker: Worker,
    probe_step: ?u64,
) !void {
    const conn = worker.connection();
    if (conn.scope.realm != realm or conn.principal != principal) return error.InvalidController;

    _ = try native.query(.{
        .realm = realm,
        .principal = principal,
        .kind = .{ .authorization = .{ .kind = .identity } },
    }, key);

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const table_client: c.DirectTableClient = .{
        .allocator = gpa,
        .authority = native,
        .service = data,
        .connection = conn,
        .key = key,
        .observed_epoch = observed_epoch,
    };

    switch (worker) {
        .http => |hw| {
            if (probe_step == null) {
                if (hw.endpoint.tls) {
                    const ca = hw.endpoint.ca_file orelse return error.HttpExplicitTrustRequired;
                    try verifyReadableFile(gpa, io, ca, 1048576, false);
                }
                for (hw.credentials) |cred| try verifyReadableFile(gpa, io, cred.file, 4096, true);
            }
            const proc = (try native.query(.{
                .realm = realm,
                .principal = principal,
                .kind = .{ .process = hw.caller_pid },
            }, key)).body.process.process;
            if (proc.lifecycle == .running and (proc.owner != principal or proc.generation != hw.generation))
                return error.StaleGeneration;

            if (probe_step != null) {
                _ = try observeQueue(&arena, table_client, hw.outbox);
            } else {
                const stream_target: p.StreamQueue.Partition = .{
                    .definition = g.current_definition,
                    .interpretation = hw.stream.stored.declaration.interpretation,
                    .partition = 0,
                };
                _ = (try c.DirectKVClient.apply(&arena, table_client, .{ .observe = hw.metadata.object })).definition;
                try tx_http.Executor.checkActiveDirectory(&arena, table_client, hw.metadata, hw.outbox);
                _ = (try c.DirectKVClient.apply(&arena, table_client, .{ .observe = hw.staging.object })).definition;
                _ = try observeStream(&arena, table_client, stream_target);
                _ = try observeQueue(&arena, table_client, hw.outbox);
                _ = try observeQueue(&arena, table_client, hw.reply_inbox);
            }
        },
        .grpc => |gw| {
            if (probe_step == null) {
                if (gw.endpoint.tls) {
                    const ca = gw.endpoint.ca_file orelse return error.GrpcExplicitTrustRequired;
                    try verifyReadableFile(gpa, io, ca, 1048576, false);
                }
                for (gw.credentials) |cred| try verifyReadableFile(gpa, io, cred.file, 4096, true);
            }
            const proc = (try native.query(.{
                .realm = realm,
                .principal = principal,
                .kind = .{ .process = gw.caller_pid },
            }, key)).body.process.process;
            if (proc.lifecycle == .running and (proc.owner != principal or proc.generation != gw.generation))
                return error.StaleGeneration;

            if (probe_step != null) {
                _ = try observeQueue(&arena, table_client, gw.outbox);
            } else {
                const stream_target: p.StreamQueue.Partition = .{
                    .definition = g.current_definition,
                    .interpretation = gw.stream.stored.declaration.interpretation,
                    .partition = 0,
                };
                _ = (try c.DirectKVClient.apply(&arena, table_client, .{ .observe = gw.metadata.object })).definition;
                try tx_grpc.Executor.checkActiveDirectory(&arena, table_client, gw.metadata, gw.outbox);
                _ = (try c.DirectKVClient.apply(&arena, table_client, .{ .observe = gw.staging.object })).definition;
                _ = try observeStream(&arena, table_client, stream_target);
                _ = try observeQueue(&arena, table_client, gw.outbox);
                _ = try observeQueue(&arena, table_client, gw.reply_inbox);
            }
        },
        .query => |qw| {
            if (qw.worker_pid != 0) {
                const proc = (try native.query(.{
                    .realm = realm,
                    .principal = principal,
                    .kind = .{ .process = qw.worker_pid },
                }, key)).body.process.process;
                if (proc.lifecycle != .running or proc.owner != principal or proc.generation != qw.generation)
                    return error.StaleActivation;
                if (proc.settle_before_ms) |cutoff| {
                    const now_ms: u64 = @intCast(std.Io.Clock.real.now(io).toMilliseconds());
                    if (now_ms >= cutoff) return error.StaleActivation;
                }
            }
            if (probe_step != null) {
                _ = try observeQueue(&arena, table_client, qw.work_queue);
            } else {
                try qw.storage.requireDeclared(&arena, table_client);
                _ = try observeQueue(&arena, table_client, qw.work_queue);
            }
        },
    }
}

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
    if (config.interval_ms == 0 or config.interval_ms > 60000 or
        config.idle_max_interval_ms > 60000 or
        config.request_timeout_ms == 0 or config.request_timeout_ms > 60000 or
        config.lease_ms == 0)
        return error.InvalidConfiguration;

    if (config.worker) |worker| {
        if (config.watches.len != 0 or config.transactional.len != 0 or config.mode.isController())
            return error.InvalidConfiguration;
        try validateWorker(config.principal, config.mode, worker);
        return runWorker(init, diagnostics, config, worker);
    }

    if (!config.mode.isController() or ((config.watches.len > 0) == (config.transactional.len > 0)))
        return error.InvalidConfiguration;

    var client = q.wire.Client.init(init.gpa, init.io, config.url);
    defer client.deinit();
    client.observer = diagnostics;
    client.timeout_ms = config.request_timeout_ms;

    var gate: Gate = .{ .init = init, .config = config, .scratch = .init(init.gpa) };
    defer gate.scratch.deinit();

    const legacy_mode: Controller.Mode = switch (config.mode) {
        .observe => .observe,
        .lifecycle => .lifecycle,
        else => return error.InvalidConfiguration,
    };
    const is_tx = config.transactional.len > 0;
    var legacy_controller: ?Controller = if (!is_tx) .{
        .client = &client,
        .realm = config.realm,
        .principal = config.principal,
        .key = try q.wire.readKey(init.gpa, init.io, config.seed_file),
        .mode = legacy_mode,
        .watches = config.watches,
    } else null;
    defer if (legacy_controller) |*ctrl| std.crypto.secureZero(u8, std.mem.asBytes(&ctrl.key));

    var tx_controller: ?TxController = if (is_tx) try TxController.init(
        init.gpa,
        &client,
        &client,
        config.realm,
        config.principal,
        try q.wire.readKey(init.gpa, init.io, config.seed_file),
        switch (legacy_mode) {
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

    var status: Status = .{
        .boot = config.boot,
        .ready = false,
        .completed_passes = 0,
        .observed_ms = @intCast(std.Io.Clock.awake.now(init.io).toMilliseconds()),
    };
    try writeStatus(init.io, init.gpa, config.status_file, status);
    defer {
        status.ready = false;
        status.observed_ms = @intCast(std.Io.Clock.awake.now(init.io).toMilliseconds());
        writeStatus(init.io, init.gpa, config.status_file, status) catch {};
    }

    var checked: ?std.Io.Timestamp = null;
    var failures: u8 = 0;
    var published: ?std.Io.Timestamp = null;
    const check_period_ms: i64 = 1000 + @as(i64, @intCast((config.principal *% 137) % 250));
    const has_timer_wait = is_tx and config.mode == .observe and config.transactional.len == 1 and
        config.transactional[0].timers != null;

    while (true) {
        const now = std.Io.Clock.awake.now(init.io);
        client.last_rejection = null;
        const progress = advance(init, if (legacy_controller) |*c_ref| c_ref else null, if (tx_controller) |*t_ref| t_ref else null, config.interval_ms, check_period_ms, &checked, now) catch |err| {
            const contended = client.contended(err);
            if (isKeepAliveClose(err) or contended) {
                status.observed_ms = @intCast(std.Io.Clock.awake.now(init.io).toMilliseconds());
                try writeStatus(init.io, init.gpa, config.status_file, status);
                try init.io.sleep(.fromMilliseconds(@min(config.interval_ms, 50)), .awake);
                continue;
            }
            status.ready = false;
            status.error_name = @errorName(err);
            status.observed_ms = @intCast(std.Io.Clock.awake.now(init.io).toMilliseconds());
            try writeStatus(init.io, init.gpa, config.status_file, status);
            diagnostics.event(.{ .name = "station.controller.retry", .level = .warn, .error_type = @errorName(err), .outcome = .failed });
            const transient = (q.wire.Client.unavailable(err) or err == error.AuthorityUnavailable) and err != error.AuthorityTransportDenied;
            if (!transient) return err;
            // Admission pressure establishes neither owner failure nor an
            // outcome for a pending mutation. Keep its exact signed request.
            const capacity_refusal = client.last_rejection == .HttpCapacity or client.last_rejection == .ControlCapacity;
            if (!capacity_refusal) {
                if (failures == 2) return err;
                failures += 1;
                checked = null;
            }
            const retry_ms: u32 = if (capacity_refusal) @min(config.interval_ms, 100) else config.interval_ms;
            try init.io.sleep(.fromMilliseconds(retry_ms), .awake);
            continue;
        };
        const wait_saturated = client.last_rejection == .HttpCapacity or client.last_rejection == .ControlCapacity;
        failures = 0;
        const recovered = !status.ready;
        status.ready = true;
        status.error_name = null;
        const after_advance = std.Io.Clock.awake.now(init.io);
        if (recovered or published == null or published.?.durationTo(after_advance).toMilliseconds() >= 1000) {
            status.completed_passes = if (legacy_controller) |ctrl| ctrl.completed_passes else tx_controller.?.completed_passes;
            status.observed_ms = @intCast(after_advance.toMilliseconds());
            try writeStatus(init.io, init.gpa, config.status_file, status);
            published = after_advance;
        }
        if (!progress and (!has_timer_wait or wait_saturated)) try init.io.sleep(.fromMilliseconds(config.interval_ms), .awake);
    }
}

const TransportTelemetry = struct {
    diag: *telemetry.Runtime,
    io: std.Io,
    gpa: std.mem.Allocator,
    status_file: []const u8,
    status: *Status,
    realm_id: u64,
    pid_id: u64,
    gen_id: u64,

    fn touchStatus(self: *const @This()) void {
        self.status.observed_ms = @intCast(std.Io.Clock.awake.now(self.io).toMilliseconds());
        writeStatus(self.io, self.gpa, self.status_file, self.status.*) catch {};
    }

    fn onHttp(raw: *anyopaque, ev: tx_http.Executor.TransportEvent) void {
        const self: *const @This() = @ptrCast(@alignCast(raw));
        self.touchStatus();
        var span = self.diag.begin(.application, null);
        if (ev.status) |code| {
            span.finish(.{
                .name = "http.transport.completed",
                .operation = "execute",
                .status = code,
                .realm = self.realm_id,
                .pid = self.pid_id,
                .generation = self.gen_id,
                .position = ev.attempt_position,
            });
        } else {
            span.finish(.{
                .name = "http.transport.completed",
                .operation = "execute",
                .level = .warn,
                .outcome = .uncertain,
                .error_type = ev.err_name orelse "TransportError",
                .realm = self.realm_id,
                .pid = self.pid_id,
                .generation = self.gen_id,
                .position = ev.attempt_position,
            });
        }
    }

    fn onGrpc(raw: *anyopaque, ev: tx_grpc.Executor.TransportEvent) void {
        const self: *const @This() = @ptrCast(@alignCast(raw));
        self.touchStatus();
        var span = self.diag.begin(.application, null);
        if (ev.status) |code| {
            span.finish(.{
                .name = "grpc.transport.completed",
                .operation = "execute",
                .status = @intCast(code),
                .realm = self.realm_id,
                .pid = self.pid_id,
                .generation = self.gen_id,
                .position = ev.attempt_position,
            });
        } else {
            span.finish(.{
                .name = "grpc.transport.completed",
                .operation = "execute",
                .level = .warn,
                .outcome = .uncertain,
                .error_type = ev.err_name orelse "TransportError",
                .realm = self.realm_id,
                .pid = self.pid_id,
                .generation = self.gen_id,
                .position = ev.attempt_position,
            });
        }
    }
};

const WorkerRuntime = union(enum) {
    http: tx_http.Executor,
    grpc: tx_grpc.Executor,
    query: tx_query.Executor,

    fn stepOnce(self: *WorkerRuntime) !bool {
        return switch (self.*) {
            .http => |*exec| switch (try exec.stepOnce()) {
                .idle => false,
                .settled => true,
                .paused => error.WorkerFaultPaused,
            },
            .grpc => |*exec| switch (try exec.stepOnce()) {
                .idle => false,
                .settled => true,
                .paused => error.WorkerFaultPaused,
            },
            .query => |*exec| switch (try exec.step()) {
                .idle => false,
                .command_applied => true,
                .job_stepped => |js| if (js.status == .paused_fault) error.WorkerFaultPaused else true,
            },
        };
    }

    fn isQuiescent(self: *const WorkerRuntime) bool {
        return switch (self.*) {
            .http => |*exec| exec.isQuiescent(),
            .grpc => |*exec| exec.isQuiescent(),
            .query => |*exec| exec.isQuiescent(),
        };
    }

    fn resetRecovery(self: *WorkerRuntime) void {
        switch (self.*) {
            .http => |*exec| exec.resetRecovery(),
            .grpc => |*exec| exec.resetRecovery(),
            .query => |*exec| exec.resetRecovery(),
        }
    }

    fn waitForWork(self: *WorkerRuntime, wait_ms: u32) !bool {
        return switch (self.*) {
            .http => |*exec| exec.waitForWork(wait_ms),
            .grpc => |*exec| exec.waitForWork(wait_ms),
            .query => |*exec| exec.waitForWork(wait_ms),
        };
    }
};

fn runWorker(init: std.process.Init, diagnostics: *telemetry.Runtime, config: Config, worker: Worker) !void {
    var key = try q.wire.readKey(init.gpa, init.io, config.seed_file);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&key));

    var client = q.wire.Client.init(init.gpa, init.io, config.url);
    defer client.deinit();
    client.observer = diagnostics;
    client.timeout_ms = config.request_timeout_ms;

    var observed_epoch: ?u64 = null;

    var status: Status = .{
        .boot = config.boot,
        .ready = false,
        .completed_passes = 0,
        .observed_ms = @intCast(std.Io.Clock.awake.now(init.io).toMilliseconds()),
    };
    try writeStatus(init.io, init.gpa, config.status_file, status);
    defer {
        status.ready = false;
        status.observed_ms = @intCast(std.Io.Clock.awake.now(init.io).toMilliseconds());
        writeStatus(init.io, init.gpa, config.status_file, status) catch {};
    }

    const starting = std.Io.Clock.awake.now(init.io);
    while (true) {
        checkWorkerAccess(init.gpa, init.io, &client, &client, &observed_epoch, config.realm, config.principal, key, worker, null) catch |err| {
            const transient = ((q.wire.Client.unavailable(err) or err == error.AuthorityUnavailable or client.contended(err)) and err != error.AuthorityTransportDenied);
            if (!transient or starting.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds() >= config.request_timeout_ms)
                return err;
            try init.io.sleep(.fromMilliseconds(config.interval_ms), .awake);
            continue;
        };
        break;
    }

    if (worker == .query and worker.query.worker_pid != 0) {
        const qw = worker.query;
        const marker = try std.fmt.allocPrint(init.gpa, "{s}/{d}-{d}-{d}.activation", .{
            qw.activation_directory.?,
            config.realm,
            qw.worker_pid,
            qw.generation,
        });
        defer init.gpa.free(marker);
        const file = std.Io.Dir.cwd().createFile(init.io, marker, .{ .exclusive = true }) catch |err| {
            if (err == error.PathAlreadyExists) return error.FreshOwnershipRequired;
            return err;
        };
        file.close(init.io);
    }

    const table_client: c.DirectTableClient = .{
        .allocator = init.gpa,
        .authority = &client,
        .service = &client,
        .connection = worker.connection(),
        .key = key,
        .observed_epoch = &observed_epoch,
    };

    const arrow_workspace: []u8 = if (worker == .query)
        try init.gpa.alloc(u8, q.fuze.LogicalArrow.working_bytes)
    else
        &.{};
    defer if (worker == .query) init.gpa.free(arrow_workspace);
    const cancellation = q.fuze.execution.Cancellation.init(false);

    var transport_obs: TransportTelemetry = .{
        .diag = diagnostics,
        .io = init.io,
        .gpa = init.gpa,
        .status_file = config.status_file,
        .status = &status,
        .realm_id = config.realm,
        .pid_id = switch (worker) {
            .http => |hw| hw.caller_pid,
            .grpc => |gw| gw.caller_pid,
            .query => |qw| qw.worker_pid,
        },
        .gen_id = switch (worker) {
            .http => |hw| hw.generation,
            .grpc => |gw| gw.generation,
            .query => |qw| qw.generation,
        },
    };

    var runtime: WorkerRuntime = switch (worker) {
        .http => |hw| .{ .http = try tx_http.Executor.initChecked(init.gpa, .{
            .client = table_client,
            .io = init.io,
            .account = try tx_http.storage.records.hash("transit.station.http.worker.account.v1", .{
                .scope = hw.connection.scope,
                .caller_pid = hw.caller_pid,
                .principal = hw.connection.principal,
            }),
            .namespace = hw.namespace,
            .caller_pid = hw.caller_pid,
            .generation = hw.generation,
            .code = hw.code,
            .workload = hw.workload,
            .metadata = hw.metadata,
            .staging = hw.staging,
            .stream = hw.stream,
            .outbox = hw.outbox,
            .reply_inbox = hw.reply_inbox,
            .lease_ms = config.lease_ms,
            .max_active_slots = hw.max_active_slots,
            .endpoint_revision = hw.endpoint_revision,
            .endpoint = hw.endpoint,
            .credentials = hw.credentials,
            .scope = hw.scope,
            .observer = .{ .context = &transport_obs, .on_transport = TransportTelemetry.onHttp },
        }) },
        .grpc => |gw| .{ .grpc = try tx_grpc.Executor.initChecked(init.gpa, .{
            .client = table_client,
            .io = init.io,
            .account = try tx_grpc.storage.records.hash("transit.station.grpc.worker.account.v1", .{
                .scope = gw.connection.scope,
                .caller_pid = gw.caller_pid,
                .principal = gw.connection.principal,
            }),
            .namespace = gw.namespace,
            .caller_pid = gw.caller_pid,
            .generation = gw.generation,
            .code = gw.code,
            .workload = gw.workload,
            .metadata = gw.metadata,
            .staging = gw.staging,
            .stream = gw.stream,
            .outbox = gw.outbox,
            .reply_inbox = gw.reply_inbox,
            .lease_ms = config.lease_ms,
            .max_active_slots = gw.max_active_slots,
            .endpoint_revision = gw.endpoint_revision,
            .endpoint = gw.endpoint,
            .response_metadata = gw.response_metadata,
            .credentials = gw.credentials,
            .retry_policy = gw.retry_policy,
            .scope = gw.scope,
            .observer = .{ .context = &transport_obs, .on_transport = TransportTelemetry.onGrpc },
        }) },
        .query => |qw| .{ .query = try tx_query.Executor.initChecked(init.gpa, .{
            .client = table_client,
            .io = init.io,
            .storage = qw.storage,
            .work_queue = qw.work_queue,
            .account = qw.account,
            .worker_pid = qw.worker_pid,
            .generation = qw.generation,
            .code = qw.code,
            .workload = qw.workload,
            .lease_ms = config.lease_ms,
            .max_active_slots = qw.max_active_slots,
            .adapter_budget = qw.adapter_budget,
            .arrow_workspace = arrow_workspace,
            .cancellation = &cancellation,
        }) },
    };

    diagnostics.event(.{
        .name = "service.ready",
        .operation = @tagName(config.mode),
        .realm = config.realm,
        .pid = transport_obs.pid_id,
        .generation = transport_obs.gen_id,
    });

    const ready_now = std.Io.Clock.awake.now(init.io);
    status.ready = true;
    status.error_name = null;
    status.observed_ms = @intCast(ready_now.toMilliseconds());
    try writeStatus(init.io, init.gpa, config.status_file, status);

    var checked: ?std.Io.Timestamp = ready_now;
    var published: ?std.Io.Timestamp = null;
    var failures: u8 = 0;
    var passes: u64 = 0;
    var probe_step: u64 = 0;
    var idle_ms: u32 = config.interval_ms;
    var last_woke = false;
    const check_period_ms: i64 = 2000 + @as(i64, @intCast((config.principal *% 173) % 500));

    while (true) {
        const now = std.Io.Clock.awake.now(init.io);
        const progressed = blk: {
            if (checked == null or checked.?.durationTo(now).toMilliseconds() >= check_period_ms) {
                const probe: ?u64 = if (checked == null) null else probe_step;
                checkWorkerAccess(init.gpa, init.io, &client, &client, &observed_epoch, config.realm, config.principal, key, worker, probe) catch |err| break :blk @as(anyerror!bool, err);
                probe_step +%= 1;
                checked = now;
            }
            if (published != null and published.?.durationTo(now).toMilliseconds() >= 1000) {
                status.completed_passes = passes;
                status.observed_ms = @intCast(now.toMilliseconds());
                try writeStatus(init.io, init.gpa, config.status_file, status);
                published = now;
            }
            if (!last_woke and runtime.isQuiescent()) break :blk false;
            last_woke = false;
            break :blk runtime.stepOnce();
        } catch |err| {
            last_woke = true;
            runtime.resetRecovery();
            const contended = client.contended(err);
            if (isKeepAliveClose(err) or contended) {
                status.observed_ms = @intCast(std.Io.Clock.awake.now(init.io).toMilliseconds());
                try writeStatus(init.io, init.gpa, config.status_file, status);
                try init.io.sleep(.fromMilliseconds(@min(config.interval_ms, 50)), .awake);
                continue;
            }
            status.ready = false;
            status.error_name = @errorName(err);
            status.observed_ms = @intCast(std.Io.Clock.awake.now(init.io).toMilliseconds());
            try writeStatus(init.io, init.gpa, config.status_file, status);
            diagnostics.event(.{
                .name = "station.worker.retry",
                .operation = @tagName(config.mode),
                .level = .warn,
                .error_type = @errorName(err),
                .outcome = .failed,
            });
            const transient = ((q.wire.Client.unavailable(err) or err == error.AuthorityUnavailable) and err != error.AuthorityTransportDenied);
            if (!transient) return err;
            const capacity_refusal = client.last_rejection == .HttpCapacity or client.last_rejection == .ControlCapacity;
            if (!capacity_refusal) {
                if (failures == 2) return err;
                failures += 1;
                checked = null;
            }
            const retry_ms: u32 = if (capacity_refusal) @min(config.interval_ms, 100) else config.interval_ms;
            try init.io.sleep(.fromMilliseconds(retry_ms), .awake);
            continue;
        };

        failures = 0;
        passes +%= 1;
        const after_step = std.Io.Clock.awake.now(init.io);
        const recovered = !status.ready;
        status.ready = true;
        status.error_name = null;
        if (recovered or published == null or published.?.durationTo(after_step).toMilliseconds() >= 1000) {
            status.completed_passes = passes;
            status.observed_ms = @intCast(after_step.toMilliseconds());
            try writeStatus(init.io, init.gpa, config.status_file, status);
            published = after_step;
        }

        if (progressed) {
            idle_ms = config.interval_ms;
            continue;
        }

        const wait_ms = @min(q.wire.WaitHint.max_ms, idle_ms);
        if (wait_ms == 0) {
            try init.io.sleep(.fromMilliseconds(config.interval_ms), .awake);
            continue;
        }
        client.last_rejection = null;
        const woke = blk_wait: {
            for (0..2) |wait_attempt| {
                const res = runtime.waitForWork(wait_ms) catch |wait_err| {
                    if (isKeepAliveClose(wait_err) or wait_err == error.Conflict) {
                        if (wait_attempt == 0) continue;
                        if (wait_err == error.Conflict) try init.io.sleep(.fromMilliseconds(wait_ms), .awake);
                        break :blk_wait false;
                    }
                    const capacity_refusal = client.last_rejection == .HttpCapacity or client.last_rejection == .ControlCapacity;
                    if (capacity_refusal and (wait_err == error.AuthorityUnavailable or q.wire.Client.unavailable(wait_err))) {
                        // Bounded wait-lane or connection saturation on an optional idle
                        // notification wait falls back to exponential idle sleep without
                        // withdrawing readiness or triggering mutating claim churn.
                        try init.io.sleep(.fromMilliseconds(wait_ms), .awake);
                        break :blk_wait false;
                    }
                    const transient = ((q.wire.Client.unavailable(wait_err) or wait_err == error.AuthorityUnavailable or client.contended(wait_err)) and wait_err != error.AuthorityTransportDenied);
                    status.ready = false;
                    status.error_name = @errorName(wait_err);
                    status.observed_ms = @intCast(std.Io.Clock.awake.now(init.io).toMilliseconds());
                    try writeStatus(init.io, init.gpa, config.status_file, status);
                    if (!transient) return wait_err;
                    if (failures == 2) return wait_err;
                    failures += 1;
                    checked = null;
                    last_woke = true;
                    try init.io.sleep(.fromMilliseconds(config.interval_ms), .awake);
                    break :blk_wait false;
                };
                break :blk_wait res;
            }
            break :blk_wait false;
        };
        if (woke) {
            idle_ms = config.interval_ms;
            last_woke = true;
        } else {
            idle_ms = @min(@max(config.interval_ms, config.idle_max_interval_ms), idle_ms * 2);
            last_woke = false;
        }
        const after_wait = std.Io.Clock.awake.now(init.io);
        if (status.ready and (published == null or published.?.durationTo(after_wait).toMilliseconds() >= 1000)) {
            status.completed_passes = passes;
            status.observed_ms = @intCast(after_wait.toMilliseconds());
            try writeStatus(init.io, init.gpa, config.status_file, status);
            published = after_wait;
        }
    }
}

fn advance(
    init: std.process.Init,
    legacy: ?*Controller,
    transactional: ?*TxController,
    interval_ms: u32,
    check_period_ms: i64,
    checked: *?std.Io.Timestamp,
    now: std.Io.Timestamp,
) !bool {
    if (checked.* == null or checked.*.?.durationTo(now).toMilliseconds() >= check_period_ms) {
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
