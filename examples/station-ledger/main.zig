//! Run one declared Station behavior under its current signed activation.
const std = @import("std");
const station = @import("transit_station");
const wire = station.catalog.client;
const p = station.protocol;
const telemetry = wire.observability.telemetry;
const Application = @import("AccountBehavior.zig");
const Declarations = @import("Declarations.zig");
const Configuration = Declarations.Configuration;
const Config = struct {
    url: []const u8,
    realm: u64,
    principal: u64,
    pid: u64,
    generation: u64 = 0,
    seed_file: ?[]const u8 = null,
    activation_directory: ?[]const u8 = null,
    declaration: Configuration,
};

pub fn main(init: std.process.Init) !void {
    var diagnostics = telemetry.Runtime.init(init.io, "example-station-ledger", try telemetry.Config.environment(init.environ_map));
    diagnostics.start();
    defer diagnostics.stop();
    diagnostics.event(.{ .name = "service.starting", .level = .info });
    defer diagnostics.event(.{ .name = "service.stopped", .level = .info });
    run(init, &diagnostics) catch |err| {
        diagnostics.event(.{ .name = "service.failed", .level = .err, .outcome = .failed, .error_type = @errorName(err) });
        return err;
    };
}

fn run(init: std.process.Init, diagnostics: *telemetry.Runtime) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    const Commands = @import("Commands.zig");
    if (args.len == 3) {
        if (std.mem.eql(u8, args[1], "--provision-data")) return Commands.run(init, args[2], .command, Declarations.ResourcePlan, Declarations.provision);
        if (std.mem.eql(u8, args[1], "--declare-resources")) return Commands.run(init, args[2], .command, Declarations.Config, Declarations.install);
        if (std.mem.eql(u8, args[1], "--enqueue")) return Commands.run(init, args[2], .command, Commands.Enqueue, Commands.enqueue);
        const Query = @import("Query.zig");
        if (std.mem.eql(u8, args[1], "--prepare-query")) return Commands.run(init, args[2], .command, Query.Prepare, Query.prepare);
        if (std.mem.eql(u8, args[1], "--submit-query")) return Commands.run(init, args[2], .command, Query.Saved, Query.submit);
        if (std.mem.eql(u8, args[1], "--query-result")) return Commands.run(init, args[2], .read, Query.Saved, Query.result);
        if (std.mem.eql(u8, args[1], "--inspect")) return Commands.run(init, args[2], .read, Commands.Inspect, Commands.inspect);
    }
    const once = args.len == 3 and std.mem.eql(u8, args[1], "--once");
    const declare = args.len == 3 and std.mem.eql(u8, args[1], "--declare");
    const local = args.len == 3 and std.mem.eql(u8, args[1], "--transit-bootstrap-v1");
    const placed = args.len >= 3 and std.mem.eql(u8, args[1], "--bootstrap-json");
    if (args.len != 2 and !once and !declare and !local and !placed) return error.ExpectedConfiguration;
    const bytes = if (placed) body: {
        var json: std.Io.Writer.Allocating = .init(allocator);
        for (args[2..]) |part| {
            if (part.len > wire.max_body - json.written().len) return error.InvalidBootstrap;
            try json.writer.writeAll(part);
        }
        break :body json.written();
    } else try std.Io.Dir.cwd().readFileAlloc(init.io, args[args.len - 1], allocator, .limited(wire.max_body));
    var config = if (local) parsed: {
        const supplied = (try p.Json.parseFromSlice(wire.Application.Bootstrap, allocator, bytes)).value;
        try supplied.validate();
        if (!std.mem.eql(u8, supplied.contract, "station-ledger-v1")) return error.UnsupportedApplicationContract;
        break :parsed Config{ .url = supplied.url, .realm = supplied.realm, .principal = supplied.principal, .pid = supplied.pid, .generation = supplied.generation, .activation_directory = supplied.activation_directory, .declaration = try (try p.Json.parseFromSlice(Declarations.Local, allocator, supplied.configuration)).value.resolve(allocator, supplied) };
    } else (try p.Json.parseFromSlice(Config, allocator, bytes)).value;
    if ((local or placed) == (config.seed_file != null) or (placed and config.generation != 0)) return error.InvalidBootstrap;
    const actor = try station.Runner.declare(allocator, config.declaration.actor);
    if (actor.pid != config.pid or actor.connection.scope.realm != config.realm) return error.InvalidLedgerBinding;
    var application = try Application.init(config.declaration.application, actor, diagnostics);
    var key = if (config.seed_file) |path| try wire.readKey(init.gpa, init.io, path) else key: {
        var seed: [32]u8 = undefined;
        defer std.crypto.secureZero(u8, &seed);
        try init.io.randomSecure(&seed);
        break :key try p.Ed25519.KeyPair.generateDeterministic(seed);
    };
    defer std.crypto.secureZero(u8, std.mem.asBytes(&key));
    var transport = wire.Client.init(init.gpa, init.io, config.url);
    defer transport.deinit();
    transport.observer = diagnostics;
    transport.timeout_ms = 30000;
    if (local) try wire.bootstrap.awaitGrowingOwnership(&transport, .{ .realm = config.realm, .principal = config.principal, .pid = config.pid, .generation = config.generation, .public_key = key.public_key.toBytes() }, key, 120000);
    var workload = actor.workload;
    if (placed) {
        const process = try wire.bootstrap.awaitActivationProcess(&transport, config.realm, config.pid, config.principal, key);
        config.generation = process.generation;
        workload = process.binding.?.workload;
        if (process.code != actor.code) return error.StaleActivation;
    }
    var connection = actor.connection;
    connection.principal = config.principal;
    const client: station.catalog.DirectTableClient = .{ .allocator = init.gpa, .authority = &transport, .service = &transport, .connection = connection, .key = key };
    const activation: p.Transaction.Execution = .{ .realm = config.realm, .pid = config.pid, .principal = config.principal, .generation = config.generation, .code = actor.code, .workload = workload, .input = null };
    var runner = try station.Runner.init(init.gpa, client, actor, activation);
    defer runner.deinit();
    const start = std.Io.Clock.awake.now(init.io);
    while (true) {
        ready(&runner, !once, declare) catch |err| {
            if (!retryable(&transport, err) or start.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds() >= 120000) return err;
            try init.io.sleep(.fromMilliseconds(100), .awake);
            continue;
        };
        break;
    }
    if (declare) return;
    if (config.activation_directory) |directory| {
        const marker = try std.fmt.allocPrint(allocator, "{s}/{d}-{d}-{d}.activation", .{ directory, config.realm, config.pid, config.generation });
        const file = try std.Io.Dir.cwd().createFile(init.io, marker, .{ .exclusive = true });
        file.close(init.io);
    }
    while (true) {
        const result = runner.advanceWaiting(application.handler(), wire.WaitHint.max_ms) catch |err| {
            if (!retryable(&transport, err)) return err;
            try init.io.sleep(.fromMilliseconds(100), .awake);
            continue;
        };
        switch (result) {
            .idle => if (once) return error.NoPendingInput,
            .recovering => {},
            .blocked => return error.BlockedProcess,
            .committed => {
                diagnostics.event(.{ .name = "station.turn", .level = .info, .outcome = .ok });
                if (once) return;
            },
        }
    }
}

fn ready(runner: *station.Runner, bootstrap: bool, declare: bool) !void {
    if (bootstrap) try runner.bootstrap();
    if (!declare and !(try runner.inspect()).initialized) return error.ActorNotInitialized;
}

fn retryable(transport: *wire.Client, err: anyerror) bool {
    return (wire.Client.unavailable(err) and err != error.AuthorityTransportDenied) or transport.contended(err);
}
