//! Server-owned Station service processes. Registration describes work; signed
//! public reads and operations remain its authorization and durable authority.
const std = @import("std");
const q = @import("transit_query");
const tx_station = @import("station_transaction_internal");
const tx_http = @import("transit_station_http_transactional");
const tx_query = @import("transit_query_transactional");
const p = q.protocol;
const g = p.Growth;
const Controller = q.station.Controller;
const TxController = tx_station.ServiceController;
const Files = @import("Files.zig");
const Process = @import("Process.zig");
const Role = @import("StationRole.zig");
const Installation = @import("Installation.zig");

pub const Mode = Role.Mode;
pub const HttpWorker = Role.HttpWorker;
pub const GrpcWorker = Role.GrpcWorker;
pub const QueryWorker = Role.QueryWorker;
pub const Worker = Role.Worker;

pub const Service = struct {
    name: []const u8,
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
};

pub const Manifest = struct { version: u8 = 1, definition: g.Definition, realm: u64, services: []const Service };

pub fn txMode(mode: Mode) !TxController.Mode {
    return switch (mode) {
        .observe => .observe,
        .lifecycle => .lifecycle,
        else => error.InvalidController,
    };
}

pub fn legacyMode(mode: Mode) !Controller.Mode {
    return switch (mode) {
        .observe => .observe,
        .lifecycle => .lifecycle,
        else => error.InvalidController,
    };
}

pub fn validate(services: []const Service, limit: usize) !void {
    if (services.len > limit) return error.StationServiceCapacity;
    for (services, 0..) |service, i| {
        try q.wire.Application.name(service.name);
        if (service.principal == 0 or service.principal > p.max_counter or service.principal == Installation.courier or service.principal == Installation.maintenance or service.principal == Installation.board) return error.InvalidController;
        if (!std.fs.path.isAbsolute(service.seed_file) or service.interval_ms == 0 or service.interval_ms > 60000 or service.idle_max_interval_ms > 60000 or service.request_timeout_ms == 0 or service.request_timeout_ms > 60000 or service.lease_ms == 0) return error.InvalidController;
        for (services[0..i]) |old| if (old.principal == service.principal or std.mem.eql(u8, old.name, service.name)) return error.DuplicateStationService;

        if (service.mode.isController()) {
            if (service.worker != null or ((service.watches.len > 0) == (service.transactional.len > 0)))
                return error.InvalidController;
            if (service.watches.len > 0) {
                if (service.watches.len > 4) return error.InvalidController;
                for (service.watches, 0..) |watch, j| {
                    if (watch.pid == 0 or watch.pid > p.max_counter or watch.resource == 0 or watch.resource > p.max_counter) return error.InvalidWatch;
                    if (watch.child) |child| if (child == 0 or child > p.max_counter) return error.InvalidWatch;
                    if (service.mode == .lifecycle and watch.child == null) return error.InvalidWatch;
                    if (service.mode == .lifecycle and watch.child != service.watches[0].child) return error.InvalidWatch;
                    for (service.watches[0..j]) |old| if (std.meta.eql(old, watch)) return error.InvalidWatch;
                }
            } else {
                try TxController.validateWatches(service.principal, service.transactional[0].connection.scope.realm, try txMode(service.mode), service.transactional);
            }
        } else {
            if (service.watches.len != 0 or service.transactional.len != 0) return error.InvalidController;
            const worker = service.worker orelse return error.InvalidController;
            try Role.validateWorker(service.principal, service.mode, worker);
        }
    }
}

pub fn external(init: std.process.Init, installation: *Installation, executable: []const u8) !?*Group {
    const file = installation.config.station.file orelse {
        if (installation.record.station_manifest != null) return error.MissingStationManifest;
        return null;
    };
    var arena = std.heap.ArenaAllocator.init(init.gpa);
    defer arena.deinit();
    const manifest = try Files.read(Manifest, init.io, arena.allocator(), file);
    if (manifest.version != 1 or manifest.definition != g.current_definition or manifest.realm != installation.config.realm) return error.InvalidStationManifest;
    try validate(manifest.services, installation.config.station.max_services);
    for (manifest.services) |service| {
        if (service.transactional.len > 0 and service.transactional[0].connection.scope.realm != manifest.realm)
            return error.InvalidStationManifest;
        if (service.worker) |worker| {
            if (worker.connection().scope.realm != manifest.realm)
                return error.InvalidStationManifest;
        }
    }
    const bytes = try p.Json.valueAlloc(arena.allocator(), manifest);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    if (installation.record.station_manifest) |accepted| {
        if (!std.mem.eql(u8, &accepted, &digest)) return error.StationManifestChanged;
    } else {
        for (manifest.services) |service| {
            var epoch: ?u64 = null;
            try checkAccess(init, installation, service, &epoch, null);
        }
        // Freeze scope before starting any sequencer or migrated worker. A crash
        // after this save requires this same manifest and provisioned identities.
        installation.record.station_manifest = digest;
        try installation.save();
    }
    return Group.create(init, installation, executable, "station", manifest.services, false);
}

fn checkAccess(init: std.process.Init, installation: *Installation, service: Service, observed_epoch: *?u64, probe_step: ?u64) !void {
    if (service.worker) |worker| {
        var key = try q.wire.readKey(init.gpa, init.io, service.seed_file);
        defer std.crypto.secureZero(u8, std.mem.asBytes(&key));
        try Role.checkWorkerAccess(
            init.gpa,
            init.io,
            installation.wire,
            installation.wire,
            observed_epoch,
            installation.config.realm,
            service.principal,
            key,
            worker,
            probe_step,
        );
    } else if (service.watches.len > 0) {
        var controller: Controller = .{
            .client = installation.wire,
            .realm = installation.config.realm,
            .principal = service.principal,
            .key = try q.wire.readKey(init.gpa, init.io, service.seed_file),
            .mode = try legacyMode(service.mode),
            .watches = service.watches,
        };
        defer std.crypto.secureZero(u8, std.mem.asBytes(&controller.key));
        try controller.check();
    } else {
        var controller = try TxController.init(
            init.gpa,
            installation.wire,
            installation.wire,
            installation.config.realm,
            service.principal,
            try q.wire.readKey(init.gpa, init.io, service.seed_file),
            try txMode(service.mode),
            service.transactional,
            service.lease_ms,
            1,
        );
        defer controller.deinit();
        try controller.check();
    }
}

pub const Group = struct {
    const Slot = struct {
        process: Process = .{},
        config: Role.Config,
        ready: bool = false,
        completed_passes: u64 = 0,
        observed_epoch: ?u64 = null,
        probe_step: u64 = 0,
        checked: ?std.Io.Timestamp = null,
    };
    init: std.process.Init,
    installation: *Installation,
    arena: std.heap.ArenaAllocator,
    scratch: std.heap.ArenaAllocator,
    slots: []Slot,
    active: bool = false,

    pub fn create(init: std.process.Init, installation: *Installation, executable: []const u8, namespace: []const u8, services: []const Service, local_workers: bool) !*Group {
        try validate(services, installation.config.station.max_services);
        const self = try init.gpa.create(Group);
        self.* = .{ .init = init, .installation = installation, .arena = .init(init.gpa), .scratch = .init(init.gpa), .slots = &.{} };
        errdefer self.destroy();
        const allocator = self.arena.allocator();
        const encoded = try p.Json.valueAlloc(allocator, services);
        const owned = try std.json.parseFromSliceLeaky([]const Service, allocator, encoded, .{ .allocate = .alloc_always });
        const slots = try allocator.alloc(Slot, owned.len);
        var boot: [16]u8 = undefined;
        try init.io.randomSecure(&boot);
        for (owned, 0..) |service, i| {
            const directory = try std.fs.path.join(allocator, &.{ installation.config.installation, namespace, service.name });
            try std.Io.Dir.cwd().createDirPath(init.io, directory);
            slots[i] = .{ .config = .{
                .url = installation.wire.url,
                .realm = installation.config.realm,
                .principal = service.principal,
                .seed_file = service.seed_file,
                .mode = service.mode,
                .watches = service.watches,
                .transactional = service.transactional,
                .worker = service.worker,
                .lease_ms = service.lease_ms,
                .interval_ms = service.interval_ms,
                .idle_max_interval_ms = service.idle_max_interval_ms,
                .request_timeout_ms = service.request_timeout_ms,
                .status_file = try std.fs.path.join(allocator, &.{ directory, "status.json" }),
                .boot = boot,
            } };
            self.slots = slots[0 .. i + 1];
            if (local_workers and service.mode == .lifecycle) slots[i].config.local_stop = directory;
            try self.access(&slots[i], null);
            slots[i].checked = std.Io.Clock.awake.now(init.io);
            const config_path = try std.fs.path.join(allocator, &.{ directory, "config.json" });
            try Files.json(init.io, allocator, config_path, slots[i].config);
            const arguments = try @import("../RuntimeRole.zig").arguments(allocator, executable, null, .station, &.{config_path});
            try slots[i].process.start(init, executable, try std.fs.path.join(allocator, &.{ directory, "launch.json" }), .{ .argv = arguments, .environment = &installation.config.logging.environment() }, false);
        }
        const started = std.Io.Clock.awake.now(init.io);
        while (true) {
            const ready = self.check() catch |err| blk: {
                const capacity_refusal = (err == error.AuthorityUnavailable or q.wire.Client.unavailable(err)) and
                    (installation.wire.last_rejection == .HttpCapacity or installation.wire.last_rejection == .ControlCapacity);
                if (!capacity_refusal) return err;
                break :blk false;
            };
            if (ready) break;
            if (@import("../Signals.zig").interrupted()) return error.ServerStopped;
            if (started.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds() >= 30000) return error.StationReadinessTimeout;
            try init.io.sleep(.fromMilliseconds(100), .awake);
        }
        self.active = true;
        return self;
    }

    pub fn destroy(self: *Group) void {
        for (self.slots) |*slot| slot.process.stop(self.init.io);
        self.scratch.deinit();
        self.arena.deinit();
        self.init.gpa.destroy(self);
    }

    fn access(self: *Group, slot: *Slot, probe_step: ?u64) !void {
        const config = slot.config;
        try checkAccess(self.init, self.installation, .{
            .name = "slot",
            .principal = config.principal,
            .seed_file = config.seed_file,
            .mode = config.mode,
            .watches = config.watches,
            .transactional = config.transactional,
            .worker = config.worker,
            .lease_ms = config.lease_ms,
            .interval_ms = config.interval_ms,
            .idle_max_interval_ms = config.idle_max_interval_ms,
            .request_timeout_ms = config.request_timeout_ms,
        }, &slot.observed_epoch, probe_step);
    }

    pub fn check(self: *Group) !bool {
        defer _ = self.scratch.reset(.retain_capacity);
        var ready = true;
        const now = std.Io.Clock.awake.now(self.init.io);
        for (self.slots, 0..) |*slot, idx| {
            if (!slot.process.alive()) {
                if (self.installation.wire.observer) |obs| {
                    const last_status = Files.read(Role.Status, self.init.io, self.scratch.allocator(), slot.config.status_file) catch null;
                    obs.event(.{
                        .name = "station.service.exited",
                        .operation = @tagName(slot.config.mode),
                        .level = .warn,
                        .outcome = .failed,
                        .error_type = if (last_status) |st| st.error_name else null,
                        .realm = slot.config.realm,
                        .pid = slot.config.principal,
                    });
                }
                return error.StationServiceExited;
            }
            slot.ready = false;
            const period_ms: i64 = if (slot.config.worker != null)
                3000 + @as(i64, @intCast((idx * 550) % 2000))
            else
                1200 + @as(i64, @intCast((idx * 350) % 700));
            if (slot.checked == null or slot.checked.?.durationTo(now).toMilliseconds() >= period_ms) {
                const probe: ?u64 = if (slot.checked == null) null else slot.probe_step;
                try self.access(slot, probe);
                slot.probe_step +%= 1;
                slot.checked = now;
            }
            const status = Files.read(Role.Status, self.init.io, self.scratch.allocator(), slot.config.status_file) catch |err| {
                if (err != error.FileNotFound) return err;
                if (self.active) return error.StationServiceUnavailable;
                ready = false;
                continue;
            };
            const age = std.Io.Clock.awake.now(self.init.io).toMilliseconds() - status.observed_ms;
            const worker_endpoint_ms: i128 = if (slot.config.worker) |w| switch (w) {
                .http => |hw| hw.endpoint.timeout_ms,
                .grpc => |gw| gw.endpoint.timeout_ms,
                .query => 0,
            } else 0;
            const grace: i128 = @as(i128, slot.config.interval_ms) +
                @max(@as(i128, slot.config.request_timeout_ms) * 3 + worker_endpoint_ms, @as(i128, @intCast(slot.config.lease_ms))) +
                5000;
            const fresh = std.mem.eql(u8, &status.boot, &slot.config.boot) and age >= 0 and age <= grace;
            if (self.active and !fresh) {
                if (self.installation.wire.observer) |obs| {
                    obs.event(.{
                        .name = "station.service.unavailable",
                        .operation = @tagName(slot.config.mode),
                        .level = .warn,
                        .outcome = .failed,
                        .error_type = status.error_name,
                        .realm = slot.config.realm,
                        .pid = slot.config.principal,
                    });
                }
                return error.StationServiceUnavailable;
            }
            slot.ready = fresh and status.ready;
            slot.completed_passes = status.completed_passes;
            if (!slot.ready) ready = false;
        }
        return ready;
    }

    pub const Progress = struct { ready: bool, completed_passes: u64 };
    pub fn progress(self: *const Group, index: usize) Progress {
        return .{ .ready = self.slots[index].ready, .completed_passes = self.slots[index].completed_passes };
    }

    /// Only the local worker owner acknowledges a joined stop. Boot and native
    /// or transactional failure identity bind that evidence to this runner and retry.
    pub fn joinStops(self: *Group, context: anytype, join: anytype) !void {
        defer _ = self.scratch.reset(.retain_capacity);
        const allocator = self.scratch.allocator();
        for (self.slots) |slot| {
            const directory = slot.config.local_stop orelse continue;
            const request = Files.read(Role.Stop, self.init.io, allocator, try std.fs.path.join(allocator, &.{ directory, "stop.json" })) catch |err| {
                if (err == error.FileNotFound) continue;
                return err;
            };
            const expected_pid = if (slot.config.watches.len > 0)
                slot.config.watches[0].child.?
            else if (slot.config.transactional.len > 0)
                slot.config.transactional[0].child.?.pid
            else
                continue;
            if (!std.mem.eql(u8, &request.boot, &slot.config.boot) or request.pid != expected_pid) continue;
            const process = (try self.installation.query(.{ .process = request.pid })).body.process.process;
            if (process.generation != request.generation) continue;
            if (slot.config.watches.len > 0) {
                if (process.failure != request.failure) continue;
            } else if (process.failure != request.failure) {
                var data_wire = q.wire.Client.init(self.init.gpa, self.init.io, self.installation.wire.url);
                defer data_wire.deinit();
                data_wire.timeout_ms = slot.config.request_timeout_ms;
                var inspector = try TxController.init(
                    self.init.gpa,
                    self.installation.wire,
                    &data_wire,
                    slot.config.realm,
                    slot.config.principal,
                    try q.wire.readKey(self.init.gpa, self.init.io, slot.config.seed_file),
                    .lifecycle,
                    slot.config.transactional,
                    slot.config.lease_ms,
                    1,
                );
                defer inspector.deinit();
                const blocked = (try inspector.inspectBlockedFailure(slot.config.transactional[0], request.pid)) orelse continue;
                if (blocked.generation != request.generation or blocked.failure != request.failure) continue;
            }
            try join(context, request.pid);
            _ = try Files.jsonIfChanged(self.init.io, allocator, try std.fs.path.join(allocator, &.{ directory, "stopped.json" }), request);
        }
    }
};

fn testStreamDef(scope: p.DataLifecycle.Scope, object_id: u64, max_age_ms: ?u64) tx_station.catalog.DirectLog.Definition {
    const c = tx_station.catalog;
    const interp: p.DataLifecycle.Definition = .{
        .object = .{ .scope = scope, .branch = 1, .object = object_id },
        .revision = 1,
        .digest = @splat(0x22),
    };
    return .{
        .stored = .{
            .declaration = .{
                .interpretation = interp,
                .configuration = .{
                    .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 },
                    .retention = .{ .max_age_ms = max_age_ms },
                    .policy = .{ .stream = .{ .compact_key_column = null, .timestamp_column = null } },
                },
                .limits = .{
                    .append_rows = 16,
                    .append_bytes = 256 * 1024,
                    .claim_rows = 1,
                    .read_rows = 32,
                    .read_bytes = 256 * 1024,
                    .active_leases = 32,
                    .waiters = 32,
                    .timer_steps = 32,
                },
            },
            .schema_fingerprint = @splat(0x33),
            .retired = false,
        },
        .properties = .{
            .namespace = 1,
            .name = c.TableAuthority.Name.init("stream_obj") catch unreachable,
            .authorization = 10,
        },
        .partitions = &.{.{ .ordinal = 0, .partition = object_id }},
        .position = .{ .partition = 1, .next_lsn = 2 },
        .changed_lsn = 1,
    };
}

test "Station service registration validates controller and migrated HTTP/gRPC/Query worker manifests" {
    const t = std.testing;
    const service: Service = .{ .name = "observer", .principal = 101, .seed_file = "/private/seed", .mode = .observe, .watches = &.{.{ .pid = 3, .resource = 4 }} };
    try validate(&.{service}, 1);
    try t.expectError(error.DuplicateStationService, validate(&.{ service, service }, 2));
    var lifecycle = service;
    lifecycle.mode = .lifecycle;
    try t.expectError(error.InvalidWatch, validate(&.{lifecycle}, 1));
    try t.expectError(error.StationServiceCapacity, validate(&.{service}, 0));

    const scope: p.DataLifecycle.Scope = .{ .realm = 42, .resource = 2, .catalog = 3 };
    const conn_obs: tx_station.catalog.DirectTableProtocol.Connection = .{ .scope = scope, .branch = 1, .audience = 4, .principal = 101, .role = null };
    const timers: p.StreamQueue.Partition = .{
        .definition = g.current_definition,
        .interpretation = .{ .object = .{ .scope = scope, .branch = 1, .object = 8 }, .revision = 1, .digest = @splat(1) },
        .partition = 0,
    };
    const tx_service: Service = .{ .name = "tx-observer", .principal = 101, .seed_file = "/private/seed", .mode = .observe, .transactional = &.{.{ .connection = conn_obs, .timers = timers }} };
    try validate(&.{tx_service}, 1);
    var both = tx_service;
    both.watches = &.{.{ .pid = 3, .resource = 4 }};
    try t.expectError(error.InvalidController, validate(&.{both}, 1));

    const defFor = struct {
        fn make(sc: p.DataLifecycle.Scope, id: u64) p.DataLifecycle.Definition {
            return .{ .object = .{ .scope = sc, .branch = 1, .object = id }, .revision = 1, .digest = @splat(@intCast(id & 0xff)) };
        }
    }.make;
    const partFor = struct {
        fn make(sc: p.DataLifecycle.Scope, id: u64) p.StreamQueue.Partition {
            return .{
                .definition = g.current_definition,
                .interpretation = .{ .object = .{ .scope = sc, .branch = 1, .object = id }, .revision = 1, .digest = @splat(@intCast(id & 0xff)) },
                .partition = 0,
            };
        }
    }.make;

    const conn_http: tx_station.catalog.DirectTableProtocol.Connection = .{ .scope = scope, .branch = 1, .audience = 4, .principal = 201, .role = null };
    const http_svc: Service = .{
        .name = "http-worker",
        .principal = 201,
        .seed_file = "/private/http.seed",
        .mode = .http_worker,
        .worker = .{ .http = .{
            .connection = conn_http,
            .namespace = 1,
            .caller_pid = 11,
            .generation = 1,
            .metadata = defFor(scope, 50),
            .staging = defFor(scope, 51),
            .stream = testStreamDef(scope, 52, null),
            .outbox = partFor(scope, 53),
            .reply_inbox = partFor(scope, 54),
            .endpoint_revision = 1,
            .endpoint = .{
                .host = "localhost",
                .address = "127.0.0.1",
                .port = 8443,
                .tls = true,
                .ca_file = "/private/ca.pem",
                .timeout_ms = 5000,
                .request_bytes = 65536,
                .response_bytes = 65536,
                .response_headers = &.{"content-type"},
            },
            .credentials = &.{.{ .binding = "api", .version = 1, .header = "Authorization", .file = "/private/api.secret" }},
            .max_active_slots = 4,
        } },
    };

    const conn_grpc: tx_station.catalog.DirectTableProtocol.Connection = .{ .scope = scope, .branch = 1, .audience = 4, .principal = 202, .role = null };
    const grpc_svc: Service = .{
        .name = "grpc-worker",
        .principal = 202,
        .seed_file = "/private/grpc.seed",
        .mode = .grpc_worker,
        .worker = .{ .grpc = .{
            .connection = conn_grpc,
            .namespace = 1,
            .caller_pid = 12,
            .generation = 1,
            .metadata = defFor(scope, 60),
            .staging = defFor(scope, 61),
            .stream = testStreamDef(scope, 62, null),
            .outbox = partFor(scope, 63),
            .reply_inbox = partFor(scope, 64),
            .endpoint_revision = 1,
            .endpoint = .{
                .host = "localhost",
                .address = "127.0.0.1",
                .port = 9443,
                .tls = true,
                .ca_file = "/private/ca.pem",
                .timeout_ms = 5000,
            },
            .credentials = &.{.{ .binding = "rpc", .version = 1, .metadata = "authorization", .file = "/private/rpc.secret" }},
            .max_active_slots = 4,
        } },
    };

    const conn_query: tx_station.catalog.DirectTableProtocol.Connection = .{ .scope = scope, .branch = 1, .audience = 4, .principal = 203, .role = null };
    const query_svc: Service = .{
        .name = "query-worker",
        .principal = 203,
        .seed_file = "/private/query.seed",
        .mode = .query_worker,
        .worker = .{ .query = .{
            .connection = conn_query,
            .storage = .{
                .definition = g.current_definition,
                .namespace = 1,
                .control_kv = defFor(scope, 70),
                .staging_kv = defFor(scope, 71),
                .payload_stream = testStreamDef(scope, 72, null),
            },
            .work_queue = partFor(scope, 73),
            .account = @splat(0x77),
            .worker_pid = 13,
            .generation = 1,
            .activation_directory = "/private/activations",
            .max_active_slots = 4,
        } },
    };

    try validate(&.{ tx_service, http_svc, grpc_svc, query_svc }, 8);

    // Reject mode/worker mismatch, watches attached to workers, out-of-range slots,
    // relative credential/activation paths, principal mismatch, and expiring query stream.
    var wrong_mode = http_svc;
    wrong_mode.mode = .grpc_worker;
    try t.expectError(error.InvalidController, validate(&.{wrong_mode}, 2));

    var worker_with_watches = http_svc;
    worker_with_watches.watches = &.{.{ .pid = 3, .resource = 4 }};
    try t.expectError(error.InvalidController, validate(&.{worker_with_watches}, 2));

    var bad_slots = grpc_svc;
    bad_slots.worker.?.grpc.max_active_slots = 17;
    try t.expectError(error.InvalidController, validate(&.{bad_slots}, 2));

    var rel_cred = http_svc;
    rel_cred.worker.?.http.credentials = &.{.{ .binding = "api", .version = 1, .header = "Authorization", .file = "relative/api.secret" }};
    try t.expectError(error.InvalidController, validate(&.{rel_cred}, 2));

    var wrong_principal = grpc_svc;
    wrong_principal.principal = 299;
    try t.expectError(error.InvalidController, validate(&.{wrong_principal}, 2));

    var missing_act_dir = query_svc;
    missing_act_dir.worker.?.query.activation_directory = null;
    try t.expectError(error.InvalidController, validate(&.{missing_act_dir}, 2));

    var expiring_query = query_svc;
    expiring_query.worker.?.query.storage.payload_stream = testStreamDef(scope, 72, 5000);
    try t.expectError(error.UnsupportedQueryStorage, validate(&.{expiring_query}, 2));

    _ = tx_http;
    _ = tx_query;
}
