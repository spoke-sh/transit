//! Foreground, explicitly configured local placement. OS liveness grants no authority.
const std = @import("std");
const q = @import("transit_query");
const telemetry = q.wire.observability.telemetry;
const Config = @import("Config.zig");
const Installation = @import("Installation.zig");
const Files = @import("Files.zig");
const Process = @import("Process.zig");
const Board = @import("Board.zig");
const Provider = @import("Provider.zig");
const Sql = @import("Sql.zig");
const Startup = @import("Startup.zig");
const Signals = @import("../Signals.zig");
const StationServices = @import("StationServices.zig");
const Self = @This();
const Diagnostic = @import("../Diagnostic.zig");
const Role = enum { node, source, requester, courier, gateway, board, maintenance, sql, station };
init: std.process.Init,
installation: *Installation,
executable: []const u8,
ui: bool,
diagnostic: *Diagnostic,
diagnostics: *telemetry.Runtime,
startup: *Startup,
config_path: []const u8,
loaded: Config.Loaded,
boot: [16]u8,
processes: [7]Process = @splat(.{}),
active_role: Role = .node,
pub fn run(init: std.process.Init, options: @import("../Options.zig").Options, diagnostic: *Diagnostic) !void {
    const started = std.Io.Clock.awake.now(init.io);
    const loaded = try Config.capture(init, options.path, diagnostic, true);
    const config = loaded.config;
    var diagnostics = telemetry.Runtime.init(init.io, "transit", config.logging.config());
    diagnostics.start();
    defer diagnostics.stop();
    var startup = Startup.init(&diagnostics, started);
    defer startup.finish(.canceled, null);
    startup.next(.configuration);
    startup.span.started = started;
    startup.next(.installation);
    launch(init, options, diagnostic, loaded, &diagnostics, &startup) catch |err| {
        startup.finish(.failed, err);
        return err;
    };
}
fn launch(init: std.process.Init, options: @import("../Options.zig").Options, diagnostic: *Diagnostic, loaded: Config.Loaded, diagnostics: *telemetry.Runtime, startup: *Startup) !void {
    const config = loaded.config;
    const executable = try std.process.executablePathAlloc(init.io, init.arena.allocator());
    const identity = try Startup.measure(startup, .artifact_validation, Config.identities, .{ config, init, executable, diagnostic });
    // The sibling lock also serializes first initialization before the directory exists.
    diagnostic.field = "installation";
    const lock_path = try std.fmt.allocPrint(init.arena.allocator(), "{s}.lock", .{config.installation});
    const lock = try std.Io.Dir.cwd().createFile(init.io, lock_path, .{ .truncate = false, .permissions = .fromMode(0o600) });
    defer lock.close(init.io);
    if (!try lock.tryLock(init.io, .exclusive)) return error.InstallationInUse;
    diagnostic.field = null;
    try config.preflight(init.io, !options.no_ui, diagnostic);
    diagnostic.atFile(config.installation);
    // Preserve path admission before reading any retained record, including
    // rejection of both live and dangling installation-directory symlinks.
    _ = try Installation.directoryState(init.io, config.installation);
    const record_path = try std.fs.path.join(init.arena.allocator(), &.{ config.installation, "installation.json" });
    // A completed directory remains bound to its original publication. An
    // explicit runtime replacement never rewrites that immutable assembly.
    diagnostic.atFile(record_path);
    const retained = Files.read(Installation.Record, init.io, init.arena.allocator(), record_path) catch |err| blk: {
        if (err != error.FileNotFound) return diagnostic.fail(err, "cannot read the retained installation record", "This directory contains data and will not be initialized. Verify the installation path and restore missing data from its recovery source.");
        break :blk null;
    };
    const created = try Installation.prepare(init, config, if (retained) |r| r.identity else identity);
    diagnostic.atFile(record_path);
    const record = Files.read(Installation.Record, init.io, init.arena.allocator(), record_path) catch |err| {
        return diagnostic.fail(err, "cannot read the retained installation record", "This directory contains data and will not be initialized. Verify the installation path and restore missing data from its recovery source.");
    };
    if (record.definition != q.protocol.Growth.current_definition or record.version != 1) return error.InstallationIdentityMismatch;
    try @import("RuntimeSelection.zig").validate(config, record, identity);
    try @import("DirectoryPublication.zig").check(init.io, init.gpa, config.installation, try @import("DirectoryPublication.zig").binding(init.gpa, record.identity));
    if (record.complete and config.external == null) {
        const checkpoint = try std.fs.path.join(init.arena.allocator(), &.{ config.installation, "configuration.json" });
        diagnostic.atFile(checkpoint);
        @import("Configuration.zig").checkRetained(init, checkpoint, try Installation.settingsBinding(record, config.realm)) catch |err| {
            return diagnostic.fail(err, "cannot read the retained configuration checkpoint", "Restore the installation's configuration checkpoint and history together from its recovery source. Startup never recreates missing accepted configuration state.");
        };
    }
    const signals = try Signals.install();
    defer signals.close();
    var wire = q.wire.Client.init(init.gpa, init.io, try Provider.url(init.arena.allocator(), config.ports.node));
    defer wire.deinit();
    wire.timeout_ms = if (config.external) |external| external.request_timeout_ms else 2000;
    var installation: Installation = .{ .init = init, .config = config, .record = record, .record_path = record_path, .wire = &wire, .root = try q.wire.readKey(init.gpa, init.io, try std.fs.path.join(init.arena.allocator(), &.{ config.installation, "root.seed" })), .caller_key = try q.wire.readKey(init.gpa, init.io, try std.fs.path.join(init.arena.allocator(), &.{ config.installation, "caller.seed" })) };
    installation.startup = startup;
    defer {
        std.crypto.secureZero(u8, std.mem.asBytes(&installation.root));
        std.crypto.secureZero(u8, std.mem.asBytes(&installation.caller_key));
    }
    if (!std.mem.eql(u8, &record.root_public, &installation.root.public_key.toBytes())) return error.InstallationIdentityMismatch;
    if (config.external) |external| if (external.root_seed_file) |path| {
        var provided = try q.wire.readKey(init.gpa, init.io, path);
        defer std.crypto.secureZero(u8, std.mem.asBytes(&provided));
        if (!std.mem.eql(u8, &record.root_public, &provided.public_key.toBytes())) return error.InstallationIdentityMismatch;
    };
    startup.next(.storage);
    try installation.checkStorage();
    diagnostics.event(.{ .name = "server.startup", .message = if (created) "creating installation" else if (record.complete) "opening installation" else "resuming installation", .location = config.installation });
    supervise(init, options, diagnostic, loaded, executable, &installation, diagnostics, startup) catch |err| {
        diagnostic.log(diagnostics, "server.failed", err);
        diagnostic.emitted = true;
        return err;
    };
}
fn supervise(init: std.process.Init, options: @import("../Options.zig").Options, diagnostic: *Diagnostic, loaded: Config.Loaded, executable: []const u8, installation: *Installation, diagnostics: *telemetry.Runtime, startup: *Startup) !void {
    const self = try init.gpa.create(Self);
    defer init.gpa.destroy(self);
    var boot: [16]u8 = undefined;
    try init.io.randomSecure(&boot);
    self.* = .{ .loaded = loaded, .boot = boot, .init = init, .installation = installation, .executable = executable, .diagnostic = diagnostic, .diagnostics = diagnostics, .startup = startup, .config_path = options.path orelse "transit.yaml / server defaults", .ui = !options.no_ui };
    defer {
        self.stop();
        if (Signals.interrupted()) diagnostics.event(.{ .name = "server.stopped", .message = "Server stopped" });
    }
    var restarts: u8 = 0;
    while (!Signals.interrupted()) {
        diagnostic.cause = null;
        diagnostic.summary = null;
        diagnostic.next = null;
        diagnostic.role = null;
        diagnostic.port = null;
        diagnostic.field = null;
        self.cycle() catch |err| {
            startup.finish(if (Signals.interrupted() or err == error.ServerStopped) .canceled else .failed, if (Signals.interrupted() or err == error.ServerStopped) null else err);
            self.stop();
            self.transportDiagnostic();
            if (Signals.interrupted() or err == error.ServerStopped) return;
            if (err == error.ChildExited) self.roleDiagnostic();
            diagnostic.role = @tagName(self.active_role);
            if (diagnostic.cause == null) diagnostic.cause = err;
            // Storage identity/rollback, local durability failure and explicit
            // native denials are never repaired by rewriting installation state.
            if (installation.failed or err == error.AuthorityRollback or err == error.StorageIdentityMismatch or err == error.ConfigurationUnavailable or err == error.AccessDenied or err == error.InvalidBoardResponse or err == error.UnsafeBoardPrincipal or err == error.UnsafeCourierPrincipal or err == error.UnsafeControllerPrincipal or err == error.InvalidStationManifest or err == error.StationManifestChanged or err == error.MissingStationManifest or err == error.InstallationSyncFailed or err == error.NoSpaceLeft) return err;
            if (restarts == 3) return error.RestartBudgetExhausted;
            restarts += 1;
            diagnostic.setFailure(err, "server role failed; retrying the same installation", "Wait for a ready record or terminal failure. The server preserves installation history and allows at most three automatic restarts.");
            diagnostic.log(diagnostics, "server.retry", err);
            startup.* = Startup.init(diagnostics, std.Io.Clock.awake.now(init.io));
            startup.next(.retry_delay);
            try init.io.sleep(.fromMilliseconds(@as(u32, restarts) * 250), .awake);
            continue;
        };
        return;
    }
}
fn stop(self: *Self) void {
    var i: usize = self.processes.len;
    while (i > 0) {
        i -= 1;
        self.processes[i].stop(self.init.io);
    }
}
fn allAlive(self: *Self) bool {
    for (&self.processes, 0..) |*process, i| if (process.child != null and !process.alive()) {
        self.active_role = @fromBackingInt(@intCast(i));
        return false;
    };
    return true;
}
fn start(self: *Self, allocator: std.mem.Allocator, role: Role, args: []const []const u8, environment: []const Process.Variable, registration: bool) !void {
    if (Signals.interrupted()) return error.ServerStopped;
    self.active_role = role;
    var child_environment: [16]Process.Variable = undefined;
    if (environment.len > child_environment.len - 2) return error.InvalidChildEnvironment;
    @memcpy(child_environment[0..environment.len], environment);
    @memcpy(child_environment[environment.len..][0..2], &self.installation.config.logging.environment());
    try self.processes[@backingInt(role)].start(self.init, self.executable, try std.fmt.allocPrint(allocator, "{s}/{s}.launch.json", .{ self.installation.config.installation, @tagName(role) }), .{ .argv = args, .environment = child_environment[0 .. environment.len + 2] }, registration);
}
fn ready(self: *Self, address: []const u8) !void {
    const start_time = std.Io.Clock.awake.now(self.init.io);
    while (start_time.durationTo(std.Io.Clock.awake.now(self.init.io)).toMilliseconds() < 30000) {
        if (Signals.interrupted()) return error.ServerStopped;
        if (!self.allAlive()) return error.ChildExited;
        if (Provider.health(self.init, address)) return;
        try self.init.io.sleep(.fromMilliseconds(100), .awake);
    }
    return error.RoleReadinessTimeout;
}
fn provision(self: *Self, comptime operation: fn (*Installation) anyerror!void) !void {
    // These owners persist their exact request before dispatch and resolve it
    // before deriving another. An unavailable reply is not a dead node: keep
    // the live owner and its warm state while replaying that retained request.
    const started = std.Io.Clock.awake.now(self.init.io);
    const wire = self.installation.wire;
    const timeout = wire.timeout_ms;
    defer wire.timeout_ms = timeout;
    while (true) {
        if (Signals.interrupted()) return error.ServerStopped;
        const elapsed = started.durationTo(std.Io.Clock.awake.now(self.init.io)).toMilliseconds();
        wire.timeout_ms = @min(timeout, @as(u32, @intCast(@max(1, 30000 - elapsed))));
        operation(self.installation) catch |err| {
            if (self.installation.failed or !q.wire.Client.unavailable(err) or err == error.AuthorityTransportDenied or !self.allAlive()) return err;
            if (started.durationTo(std.Io.Clock.awake.now(self.init.io)).toMilliseconds() >= 30000) return err;
            try self.init.io.sleep(.fromMilliseconds(100), .awake);
            continue;
        };
        return;
    }
}
fn cycle(self: *Self) !void {
    var arena: std.heap.ArenaAllocator = .init(self.init.gpa);
    defer arena.deinit();
    const allocator = arena.allocator();
    const installation = self.installation;
    const config = installation.config;
    self.diagnostic.atFile(config.installation);
    self.startup.next(.storage);
    try installation.checkStorage();
    self.diagnostic.atFile(self.config_path);
    try config.preflight(self.init.io, self.ui, self.diagnostic);
    self.diagnostic.atFile(config.installation);
    if (config.external != null) return self.externalCycle(allocator);
    const had_tables = @import("Tables.zig").configured(installation);
    self.startup.next(.node);
    try self.node(allocator);
    self.startup.next(.journal_recovery);
    try self.provision(Installation.flush);
    self.active_role = .sql;
    try self.provision(Sql.recover);
    self.startup.next(.application_recovery);
    const applications = if (config.applications != null) try @import("Applications.zig").create(self.init, installation, self.executable) else null;
    defer if (applications) |manager| manager.destroy();
    if (applications) |manager| try manager.recover();
    self.startup.next(.provisioning);
    try self.provision(Installation.provision);
    if (!had_tables) {
        // The initial native bootstrap establishes stable scope and native
        // domains. Restart this owned node once with that exact Table profile
        // before starting workers or exposing SQL admission.
        self.startup.next(.node_restart);
        self.processes[@backingInt(Role.node)].stop(self.init.io);
        try self.node(allocator);
    }
    if (self.ui) {
        self.startup.next(.board_provisioning);
        try self.provision(Installation.provisionBoard);
    }
    self.startup.next(.workers);
    try self.worker(allocator, .source);
    try self.worker(allocator, .requester);
    const connection = installation.connection();
    const courier_config = try installation.path("courier.json");
    const destinations = [_]u64{ connection.source, connection.requester };
    self.active_role = .courier;
    try self.provision(Installation.checkCourier);
    _ = try Files.jsonIfChanged(self.init.io, allocator, courier_config, .{ .url = installation.wire.url, .realm = config.realm, .principal = Installation.courier, .seed_file = try installation.path("courier.seed"), .role = .{ .courier = .{ .destinations = if (applications != null) destinations[0..0] else destinations[0..], .all_destinations = applications != null } }, .interval_ms = 10, .idle_max_interval_ms = 1000, .request_timeout_ms = 2000 });
    try self.start(allocator, .courier, try config.command(allocator, self.executable, .query_host, &.{courier_config}), &.{}, false);
    try installation.initializeBehaviors();
    self.startup.next(.table_readiness);
    const started = std.Io.Clock.awake.now(self.init.io);
    while (true) {
        if (Signals.interrupted()) return error.ServerStopped;
        if (!self.allAlive()) return error.ChildExited;
        @import("Tables.zig").ready(installation) catch |err| {
            if (started.durationTo(std.Io.Clock.awake.now(self.init.io)).toMilliseconds() >= 60000) return err;
            try self.init.io.sleep(.fromMilliseconds(100), .awake);
            continue;
        };
        break;
    }
    // The retained record outlives this cycle, including automatic child
    // restarts. Keep its endpoint in the installation's process arena.
    self.startup.next(.configuration_checkpoint);
    const endpoint = try Provider.url(self.init.arena.allocator(), config.ports.gateway);
    if (!std.mem.eql(u8, installation.record.endpoint, endpoint)) {
        installation.record.endpoint = endpoint;
        try installation.save();
    }
    const configuration = try installation.path("configuration.json");
    const binding = try Installation.settingsBinding(installation.record, config.realm);
    try @import("Configuration.zig").boot(self.init, configuration, binding, self.boot, self.loaded, installation.record.identity, installation.record.complete);
    // Publish completion only after the first settings checkpoint is durable.
    // A crash before this save can resume bootstrap; a completed installation
    // must never replace a missing accepted checkpoint with generation one.
    if (!installation.record.complete) {
        installation.record.complete = true;
        try installation.save();
    }
    self.startup.next(.gateway);
    const gateway_config = try installation.path("gateway.json");
    _ = try Files.jsonIfChanged(self.init.io, allocator, gateway_config, @import("Gateway.zig").Config{ .port = config.ports.gateway, .upstream = installation.wire.url, .allowed_hosts = config.gateway_allowed_hosts, .configuration = .{ .path = configuration, .binding = binding } });
    try self.start(allocator, .gateway, &.{ self.executable, "__transit_gateway_v1", gateway_config }, &.{}, false);
    try self.ready(try std.fmt.allocPrint(allocator, "http://127.0.0.1:{d}/health", .{config.ports.gateway}));
    self.active_role = .sql;
    self.startup.next(.sql_setup);
    const sql = try Sql.create(installation, allocator, self.executable, self.diagnostics);
    defer if (sql) |manager| manager.destroy();
    var board_awaiting_local = false;
    if (self.ui) {
        self.startup.next(.board);
        board_awaiting_local = try self.startBoard(allocator, sql);
    }
    const report = try std.json.Stringify.valueAlloc(allocator, .{
        .ready = true,
        .profile = if (applications != null) "local_applications_v1" else "local_table_v1",
        .installation = config.installation,
        .management_config = if (applications != null) try installation.path("management.yaml") else null,
        .gateway_url = try Provider.url(allocator, config.ports.gateway),
        .allowed_hosts = try @import("Hosts.zig").list(allocator, config.ports.gateway, config.gateway_allowed_hosts),
        .board_url = if (self.ui) config.board.?.public_origin else null,
        .ui = if (self.ui) "ready" else "disabled",
        .sql = if (sql) |manager| try manager.report(allocator) else null,
    }, .{});
    self.startup.next(.sql_readiness);
    var announced_ready = !config.sql.native.local or (sql != null and sql.?.localReady());
    if (announced_ready) self.announceReady() else self.diagnostics.event(.{ .name = "server.core_ready", .message = "Core services are ready; waiting for local SQL", .endpoint = installation.record.endpoint, .location = config.installation });
    if (self.ui) self.diagnostics.event(.{ .name = "board.ready", .message = "Board is ready", .endpoint = config.board.?.public_origin });
    // Readiness receipts belong to stdout consumers; interactive users see the
    // same lifecycle events as every other executable on stderr.
    if (!(std.Io.File.stdout().isTty(self.init.io) catch false)) {
        var output_buffer: [1024]u8 = undefined;
        var output = std.Io.File.stdout().writerStreaming(self.init.io, &output_buffer);
        try @import("../Output.zig").write(self.init, &output.interface, try std.fmt.allocPrint(allocator, "{s}\n", .{report}));
    }
    var last = std.Io.Clock.awake.now(self.init.io);
    var unavailable_probes: u8 = 0;
    var unavailable_courier_probes: u8 = 0;
    while (!Signals.interrupted()) {
        if (!self.allAlive()) return error.ChildExited;
        if (sql) |manager| {
            self.active_role = .sql;
            try manager.tick();
            if (board_awaiting_local and manager.localAccount() != null) {
                // Account initialization is a one-time lifecycle transition.
                // Operations was available while SQL enrolled; activate its
                // data binding once, without watching files or restarting on
                // subsequent transport failures or authorization changes.
                board_awaiting_local = try self.startBoard(allocator, manager);
            }
            if (!announced_ready and manager.localReady()) {
                self.announceReady();
                announced_ready = true;
            }
        }
        if (sql == null or !sql.?.hasPending()) {
            if (applications) |manager| try manager.tick();
        }
        const now = std.Io.Clock.awake.now(self.init.io);
        if (last.durationTo(now).toMilliseconds() >= 1000) {
            self.active_role = .node;
            _ = installation.query(.{ .capabilities = {} }) catch |err| {
                // One unavailable read does not establish process death. Keep
                // exact pending work and live owners while the next scheduled
                // observation checks availability. Denial/corruption still
                // fails immediately; persistent outage remains bounded.
                if (!q.wire.Client.unavailable(err) or err == error.AuthorityTransportDenied) return err;
                // Explicit admission pressure is not evidence of a dead owner.
                // Restarting every child here amplifies load and fences work
                // that is still making progress. Keep the next probe bounded;
                // ordinary transport outages retain their finite restart gate.
                if (installation.wire.last_rejection != .HttpCapacity and installation.wire.last_rejection != .ControlCapacity) {
                    if (unavailable_probes == 2) return err;
                    unavailable_probes += 1;
                }
                last = std.Io.Clock.awake.now(self.init.io);
                try self.init.io.sleep(.fromMilliseconds(100), .awake);
                continue;
            };
            unavailable_probes = 0;
            self.active_role = .courier;
            installation.checkCourier() catch |err| {
                if (!q.wire.Client.unavailable(err) or err == error.AuthorityTransportDenied) return err;
                if (installation.wire.last_rejection != .HttpCapacity and installation.wire.last_rejection != .ControlCapacity) {
                    if (unavailable_courier_probes == 2) return err;
                    unavailable_courier_probes += 1;
                }
                last = std.Io.Clock.awake.now(self.init.io);
                try self.init.io.sleep(.fromMilliseconds(100), .awake);
                continue;
            };
            unavailable_courier_probes = 0;
            if (self.ui) {
                self.active_role = .board;
                try Board.check(installation);
            }
            last = now;
        }
        try self.init.io.sleep(.fromMilliseconds(100), .awake);
    }
}
fn startBoard(self: *Self, allocator: std.mem.Allocator, sql: ?*const Sql) !bool {
    self.active_role = .board;
    const installation = self.installation;
    const config = try Board.configuration(installation, allocator, sql);
    self.processes[@backingInt(Role.board)].stop(self.init.io);
    try self.start(allocator, .board, try installation.config.command(allocator, self.executable, .board, &.{config.path}), &.{}, false);
    const started = std.Io.Clock.awake.now(self.init.io);
    while (true) {
        if (Signals.interrupted()) return error.ServerStopped;
        if (!self.allAlive()) return error.ChildExited;
        Board.ready(installation) catch |err| {
            if (err == error.AccessDenied or err == error.UnsafeBoardPrincipal or err == error.InvalidBoardResponse or started.durationTo(std.Io.Clock.awake.now(self.init.io)).toMilliseconds() >= 30000) return err;
            try self.init.io.sleep(.fromMilliseconds(100), .awake);
            continue;
        };
        return config.awaiting_local;
    }
}
fn announceReady(self: *Self) void {
    self.startup.finish(.ok, null);
    self.diagnostics.event(.{ .name = "server.ready", .message = "Server is ready", .endpoint = self.installation.record.endpoint, .location = self.installation.config.installation });
}
fn externalCycle(self: *Self, allocator: std.mem.Allocator) !void {
    const installation = self.installation;
    const config = installation.config;
    // Recheck the approved artifact on every recovery cycle before starting
    // roles. Only this validated identity can become the accepted selection.
    const identity = try Config.identities(config, self.init, self.executable, self.diagnostic);
    try @import("RuntimeSelection.zig").validate(config, installation.record, identity);
    const readiness = try installation.path("server-ready");
    std.Io.Dir.cwd().deleteFile(self.init.io, readiness) catch |err| if (err != error.FileNotFound) return err;
    defer std.Io.Dir.cwd().deleteFile(self.init.io, readiness) catch {};
    self.startup.next(.node);
    try self.node(allocator);
    self.startup.next(.journal_recovery);
    try self.provision(Installation.flush);
    self.startup.next(.provisioning);
    try self.provision(Installation.provisionExternal);
    if (Installation.courierEnabled(config)) {
        self.active_role = .courier;
        try self.provision(Installation.checkCourier);
        const courier_config = try installation.path("courier.json");
        _ = try Files.jsonIfChanged(self.init.io, allocator, courier_config, .{
            .url = installation.wire.url,
            .realm = config.realm,
            .principal = Installation.courier,
            .seed_file = try installation.path("courier.seed"),
            .role = .{ .courier = .{ .all_destinations = true } },
            .interval_ms = 10,
            .idle_max_interval_ms = 1000,
            .request_timeout_ms = 2000,
        });
        try self.start(allocator, .courier, try config.command(allocator, self.executable, .query_host, &.{courier_config}), &.{}, false);
    }
    if (self.ui) {
        self.startup.next(.board_provisioning);
        try self.provision(Installation.provisionBoard);
        _ = try self.startBoard(allocator, null);
    }
    if (!self.allAlive()) return error.ChildExited;
    // Commit the replacement only after opening compatible native history and
    // checking the original grants. Failure before this point leaves the old
    // selection and explicit replacement intent available for exact recovery.
    self.active_role = .station;
    const station = try StationServices.external(self.init, installation, self.executable);
    defer if (station) |services| services.destroy();
    const previous = if (installation.record.runtime) |runtime| runtime.identity else installation.record.identity;
    if (!std.meta.eql(previous, identity)) installation.record.runtime = .{ .previous = previous.cli, .identity = identity };
    installation.record.endpoint = installation.wire.url;
    installation.record.complete = true;
    try installation.save();
    _ = try Files.jsonIfChanged(self.init.io, allocator, readiness, true);
    self.announceReady();
    var output_buffer: [1024]u8 = undefined;
    var output = std.Io.File.stdout().writerStreaming(self.init.io, &output_buffer);
    try @import("../Output.zig").write(self.init, &output.interface, try std.fmt.allocPrint(allocator, "{f}\n", .{std.json.fmt(.{
        .ready = true,
        .profile = "external_workers_v1",
        .installation = config.installation,
        .native_url = installation.wire.url,
        .board_url = if (self.ui) config.board.?.public_origin else null,
        .ui = if (self.ui) "ready" else "disabled",
    }, .{})}));
    var unavailable: u8 = 0;
    while (!Signals.interrupted()) {
        if (!self.allAlive()) return error.ChildExited;
        const services_ready = self.externalHealth(station) catch |err| {
            std.Io.Dir.cwd().deleteFile(self.init.io, readiness) catch |failure| if (failure != error.FileNotFound) return failure;
            const contended = installation.wire.contended(err);
            if ((!q.wire.Client.unavailable(err) and !contended) or err == error.AuthorityTransportDenied) return err;
            if (!isKeepAliveClose(err) and !contended and installation.wire.last_rejection != .HttpCapacity and installation.wire.last_rejection != .ControlCapacity) {
                if (unavailable == 2) return err;
                unavailable += 1;
            }
            try self.init.io.sleep(.fromMilliseconds(1000), .awake);
            continue;
        };
        unavailable = 0;
        if (!services_ready) {
            std.Io.Dir.cwd().deleteFile(self.init.io, readiness) catch |err| if (err != error.FileNotFound) return err;
            try self.init.io.sleep(.fromMilliseconds(1000), .awake);
            continue;
        }
        _ = try Files.jsonIfChanged(self.init.io, self.init.gpa, readiness, true);
        try self.init.io.sleep(.fromMilliseconds(1000), .awake);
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
fn externalHealth(self: *Self, station: ?*StationServices.Group) !bool {
    var last_err: anyerror = error.EndOfStream;
    for (0..2) |_| {
        return self.externalHealthOnce(station) catch |err| {
            if (!isKeepAliveClose(err)) return err;
            last_err = err;
            continue;
        };
    }
    return last_err;
}
fn externalHealthOnce(self: *Self, station: ?*StationServices.Group) !bool {
    self.active_role = .node;
    _ = try self.installation.query(.{ .capabilities = {} });
    if (Installation.courierEnabled(self.installation.config)) {
        self.active_role = .courier;
        try self.installation.checkCourier();
    }
    if (self.ui) {
        self.active_role = .board;
        try Board.check(self.installation);
    }
    if (station) |services| {
        self.active_role = .station;
        return services.check();
    }
    return true;
}
fn node(self: *Self, allocator: std.mem.Allocator) !void {
    const installation = self.installation;
    const config = installation.config;
    // Drop stale connections only after joining the old node. Retained signed
    // provisioning requests belong to Installation, independently of transport.
    const address = installation.wire.url;
    const timeout = installation.wire.timeout_ms;
    installation.wire.deinit();
    installation.wire.* = q.wire.Client.init(self.init.gpa, self.init.io, address);
    installation.wire.timeout_ms = timeout;
    // Keep native refusal codes and attempt timings visible through startup
    // and every replacement; a generic supervisor failure loses that context.
    installation.wire.observer = self.diagnostics;
    const node_config = try installation.path("node.json");
    if (config.external != null) {
        try @import("External.zig").node(installation, allocator, node_config);
    } else {
        const table = try @import("Tables.zig").node(installation);
        var storage = config.storage;
        // Native bootstrap first publishes the catalog's scope and grants. The
        // owned restart in cycle() activates the Table host and its physical policies
        // together, before workers or SQL can accept data. There is no Table to
        // maintain during that initial native-only bootstrap.
        if (table == null) {
            storage.maintenance.flush.enabled = false;
            storage.maintenance.archive.enabled = false;
            storage.maintenance.compact = false;
        }
        _ = try Files.jsonIfChanged(self.init.io, allocator, node_config, .{ .profile = "native_v1", .genesis = .{ .realm = config.realm, .root_key = installation.record.root_public, .max_clock_error_ms = 10000, .admission_ceiling = config.admission_ceiling, .control_reserve = config.control_reserve }, .local_directory = try installation.path("data/native"), .browser = config.browser, .sql_control = @import("transit_sql_host").Deployment.Config{ .socket = try @import("transit_sql_host").Deployment.socketPath(allocator, self.init.io, self.init.environ_map.get("XDG_RUNTIME_DIR"), config.installation), .crypto_capacity = if ((config.sql.wireListening() and config.sql.tls.mode != .disabled) or (config.sql.native.http != null and config.sql.native.http.?.tls)) (16 + @as(usize, if (config.sql.wireListening() and config.sql.tls.mode != .disabled) config.sql.connections else 0) + @as(usize, if (config.sql.native.http != null and config.sql.native.http.?.tls) 16 else 0)) * 1024 * 1024 else 0 }, .port = config.ports.node, .resident_pages = 512, .request_timeout_ms = 2000, .storage = storage, .table = table, .maintenance = .{ .principal = Installation.maintenance, .seed_file = try installation.path("maintenance.seed"), .interval_ms = 1000, .operation_timeout_ms = 2000 } });
    }
    const node_args = [_][]const u8{ node_config, "--bootstrap" };
    try self.start(allocator, .node, try config.command(allocator, self.executable, .node, node_args[0..if (installation.record.genesis_observed) @as(usize, 1) else 2]), &.{}, false);
    const node_health = try std.fmt.allocPrint(allocator, "http://127.0.0.1:{d}/health", .{config.ports.node});
    if (config.external != null) {
        // Native control stays available during service bootstrap; public
        // health remains withdrawn until required services pass signed checks.
        const started = std.Io.Clock.awake.now(self.init.io);
        while (true) {
            if (Signals.interrupted()) return error.ServerStopped;
            if (!self.allAlive()) return error.ChildExited;
            _ = installation.query(.{ .capabilities = {} }) catch |err| {
                if (!q.wire.Client.unavailable(err) or started.durationTo(std.Io.Clock.awake.now(self.init.io)).toMilliseconds() >= 30000) return err;
                try self.init.io.sleep(.fromMilliseconds(100), .awake);
                continue;
            };
            break;
        }
    } else try self.ready(node_health);
    _ = try installation.query(.{ .capabilities = {} });
}
fn worker(self: *Self, allocator: std.mem.Allocator, role: Role) !void {
    const installation = self.installation;
    const connection = installation.connection();
    const pid = if (role == .source) connection.source else connection.requester;
    const principal: u64 = if (role == .source) Installation.source else Installation.requester;
    const process = (try installation.query(.{ .process = pid })).body.process.process;
    if (process.lifecycle != .running or process.failure != null) return error.ProcessUnavailable;
    const generation = try std.math.add(u64, process.generation, 1);
    const Common = struct { tables: ?q.UnifiedBehavior.TableEndpoint = null, url: []const u8, realm: u64, principal: u64, pid: u64, generation: u64, activation_directory: []const u8, interval_ms: u32 = 10, idle_max_interval_ms: u32 = 1000, request_timeout_ms: u32 = 2000, role: union(enum) { unified_source: struct { peer: u64, initializer: u64 }, unified_requester: q.UnifiedBehavior.Requester } };
    const tables = installation.directCatalog();
    const config: Common = .{ .tables = if (role == .source) .{ .url = installation.wire.url, .scope = tables.scope, .branch = tables.branch, .audience = tables.audience } else null, .url = installation.wire.url, .realm = connection.realm, .principal = principal, .pid = pid, .generation = generation, .activation_directory = try installation.path("activations"), .role = if (role == .source) .{ .unified_source = .{ .peer = connection.requester, .initializer = Installation.caller } } else .{ .unified_requester = .{ .principal = Installation.caller, .source = connection.source } } };
    const json = try std.json.Stringify.valueAlloc(allocator, config, .{});
    try Startup.measure(self.startup, .worker_spawn, Self.start, .{ self, allocator, role, try installation.config.command(allocator, self.executable, .query_host, &.{ "--bootstrap-json", json }), @as([]const Process.Variable, &.{}), true });
    var bytes: [1024]u8 = undefined;
    const registration = try Startup.measure(self.startup, .worker_registration, Process.registration, .{ &self.processes[@backingInt(role)], self.init.io, @as([]u8, &bytes) });
    const parsed = try std.json.parseFromSlice(struct { growing_bootstrap: q.wire.bootstrap.GrowingRegistration }, allocator, registration, .{});
    const observed = parsed.value.growing_bootstrap;
    if (observed.version != 1 or observed.realm != connection.realm or observed.pid != pid or observed.principal != principal or observed.generation != generation) return error.InvalidRegistration;
    try installation.activate(observed);
}

fn roleDiagnostic(self: *Self) void {
    const index = @backingInt(self.active_role);
    if (index >= self.processes.len) return;
    const log = &self.processes[index].stderr;
    const json = self.installation.config.logging.format == .json;
    const event = if (json) "\"name\":\"service.failed\"" else " service.failed ";
    const prefix = if (json) "\"error_type\":\"" else "error_type=\"";
    var lines = std.mem.splitScalar(u8, log.bytes[0..log.length], '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, event) == null) continue;
        const offset = std.mem.indexOf(u8, line, prefix) orelse continue;
        const tail = line[offset + prefix.len ..];
        const end = std.mem.indexOfScalar(u8, tail, '"') orelse continue;
        if (end == 0 or end > 64) continue;
        for (tail[0..end]) |byte| if (!std.ascii.isAlphanumeric(byte)) return;
        // Only a bounded error name from the joined role's terminal event is
        // reported. Child output is diagnostic evidence, never authority.
        self.diagnostics.event(.{ .name = "server.role.failed", .level = .err, .role = @tagName(self.active_role), .outcome = .failed, .error_type = tail[0..end] });
        return;
    }
}

fn transportDiagnostic(self: *Self) void {
    const log = &self.processes[@backingInt(Role.gateway)].stderr;
    const prefix = if (self.installation.config.logging.format == .json) "\"error_type\":\"" else "error_type=\"";
    const offset = std.mem.lastIndexOf(u8, log.bytes[0..log.length], prefix) orelse return;
    const tail = log.bytes[offset + prefix.len .. log.length];
    const end = std.mem.indexOfScalar(u8, tail, '"') orelse return;
    if (end == 0 or end > 64) return;
    for (tail[0..end]) |byte| if (!std.ascii.isAlphanumeric(byte)) return;
    self.diagnostics.event(.{ .name = "gateway.transport", .level = .warn, .outcome = .failed, .error_type = tail[0..end] });
}
