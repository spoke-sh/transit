//! Finite HTTP example provisioning and scheduling through ordinary signed clients.
const std = @import("std");
const s = @import("transit_station");
const http = @import("transit_http_exchange");
const Handoff = @import("Handoff.zig");
const Caller = @import("DeclaredCaller.zig");
const c = s.catalog;
const h = c.DirectHostValues;
const p = s.protocol;
const Capture = http.Capture;
const Installer = s.ResourceInstaller;

const Worker = struct { pid: u64, principal: u64, role: u64, generation: u64 };
const Plan = struct {
    definition: p.Growth.Definition,
    url: []const u8,
    seed_file: []const u8,
    connection: c.DirectTableProtocol.Connection,
    namespace: u64,
    first_object: u64,
    first_operation: u64,
    requester: Worker,
    connector: Worker,
    route: http.Route,
    request: http.http.Request,
    body_file: []const u8,
    deadline_ms: u64,
};

pub fn read(comptime T: type, init: std.process.Init, path: []const u8) !T {
    const a = init.arena.allocator();
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, path, a, .limited(512 * 1024));
    const config = (try p.Json.parseFromSliceOwned(T, a, bytes)).value;
    if (config.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    return config;
}
pub fn emit(init: std.process.Init, value: anytype) !void {
    var buffer: [4096]u8 = undefined;
    var output = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    var encoder: std.json.Stringify = .{ .writer = &output.interface };
    try p.Json.write(value, &encoder);
    try output.interface.writeByte('\n');
    try output.interface.flush();
}

fn resources(installer: Installer, base: u64, prefix: []const u8, worker: Worker) !Installer.Resources {
    const a = installer.arena.allocator();
    return .{
        .control = try installer.kv(base, try std.fmt.allocPrint(a, "{s}_control", .{prefix}), worker.role),
        .state = try installer.kv(base + 1, try std.fmt.allocPrint(a, "{s}_state", .{prefix}), installer.owner),
        .table = try installer.table(base + 2, try std.fmt.allocPrint(a, "{s}_rows", .{prefix}), "id BIGINT PRIMARY KEY"),
        .inbox = try installer.log(base + 3, try std.fmt.allocPrint(a, "{s}_inbox", .{prefix}), .queue, null),
        .journal = try installer.log(base + 4, try std.fmt.allocPrint(a, "{s}_journal", .{prefix}), .stream, null),
        .outbox = try installer.log(base + 5, try std.fmt.allocPrint(a, "{s}_outbox", .{prefix}), .queue, null),
    };
}

fn binding(a: std.mem.Allocator, plan: Plan, worker: Worker, group: Installer.Resources, prefix: []const u8, peer: p.StreamQueue.Partition) !Caller.Binding {
    var connection = plan.connection;
    connection.principal = worker.principal;
    connection.role = null;
    const actor: s.Actor.Declaration = .{
        .definition = plan.definition,
        .connection = connection,
        .namespace = plan.namespace,
        .pid = worker.pid,
        .code = 1,
        .workload = null,
        .behavior = try p.Json.hashBounded("transit.example.http.behavior.v1", prefix, 2048),
        .control = group.control.definition,
        .state = group.state.definition,
        .table = group.table.definition,
        .table_name = try .init(try std.fmt.allocPrint(a, "{s}_rows", .{prefix})),
        .inbox = group.inbox.target,
        .journal = group.journal.target,
        .outbox = group.outbox.target,
        .predicate = try s.Runner.mailboxPredicate(a, group.inbox.target, worker.pid),
        .lease_ms = 300000,
        .limits = .{},
        .transaction = c.DirectTransaction.default_limits,
        .protocol = .envelope,
        .mailboxes = &.{peer},
    };
    try actor.validate();
    const execution: p.Transaction.Execution = .{ .realm = connection.scope.realm, .pid = worker.pid, .principal = worker.principal, .generation = worker.generation, .code = actor.code, .workload = actor.workload, .input = null };
    return .{ .actor = try h.foreign(s.Actor.Input, a, actor.input()), .activation = try h.foreign(p.Transaction.Execution, a, execution) };
}

pub fn install(init: std.process.Init, path: []const u8) !void {
    const plan = try read(Plan, init, path);
    try plan.connection.validate();
    if (plan.first_operation > p.max_counter - 32 or plan.first_object > p.max_counter - 32 or
        plan.requester.pid == plan.connector.pid or plan.requester.principal == plan.connector.principal or
        plan.requester.role == plan.connector.role) return error.InvalidExchangeRoute;
    try plan.route.validate();
    const a = init.arena.allocator();
    const body = try std.Io.Dir.cwd().readFileAlloc(init.io, plan.body_file, a, .limited(http.http.RequestRecord.maximum_body_bytes));
    if (body.len != plan.request.body_bytes) return error.InvalidHttpRequest;
    var metadata: [http.http.Request.maximum_head_bytes]u8 = undefined;
    var metadata_writer: std.Io.Writer = .fixed(&metadata);
    try plan.request.provenance(&metadata_writer);
    const trust = if (plan.route.endpoint.tls) blk: {
        var anchors = try http.http.Transport.Trust.load(a, init.io, plan.route.endpoint.ca_file orelse return error.HttpExplicitTrustRequired);
        defer anchors.deinit(a);
        break :blk anchors.digest();
    } else null;
    const endpoint = try http.endpointCommitment(plan.route.endpoint, plan.route.revision, trust);
    var key = try c.client.readKey(init.gpa, init.io, plan.seed_file);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&key));
    var owner: ?u64 = null;
    for (0..2) |attempt| {
        var arena = std.heap.ArenaAllocator.init(init.gpa);
        defer arena.deinit();
        const installed = installOnce(init, &arena, plan, key, &owner, endpoint, trust, metadata_writer.buffered(), body) catch |err| {
            if (attempt == 0 and c.client.Client.connectionClosed(err)) continue;
            return err;
        };
        return emit(init, installed);
    }
    unreachable;
}

const Installed = struct {
    requester: Caller.Binding,
    connector: Caller.Binding,
    resources: struct { requester: Installer.Resources, connector: Installer.Resources, members: Installer.Log },
    route: h.Value(Handoff.Route),
    proposal: Caller.Proposal,
};

// All declarations and the inbox append use original operation identities.
// Freeze the inputs once, including the trust roots and the resolved owner.
fn installOnce(init: std.process.Init, arena: *std.heap.ArenaAllocator, plan: Plan, key: p.Ed25519.KeyPair, owner: *?u64, endpoint: [32]u8, trust: ?[32]u8, metadata: []const u8, body: []const u8) !Installed {
    const a = arena.allocator();
    var wire = c.client.Client.init(init.gpa, init.io, plan.url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    const client: c.DirectTableClient = .{ .allocator = init.gpa, .authority = &wire, .service = &wire, .key = key, .connection = plan.connection };
    const installer = try Installer.init(arena, client, plan.namespace, plan.first_object, plan.first_operation);
    if (owner.*) |original| {
        if (installer.owner != original) return error.ActorResourceDefinitionChanged;
    } else owner.* = installer.owner;
    const req_name = try std.fmt.allocPrint(a, "exchange_{d}_requester", .{plan.first_object});
    const con_name = try std.fmt.allocPrint(a, "exchange_{d}_connector", .{plan.first_object});
    const requester = try resources(installer, 0, req_name, plan.requester);
    const connector = try resources(installer, 8, con_name, plan.connector);
    const name = try std.fmt.allocPrint(a, "{s}_members", .{con_name});
    const members = try installer.log(16, name, .stream, null);
    const original: p.StreamQueue.RecordIdentity = .{ .target = requester.inbox.target, .ordinal = 0, .operation = .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = plan.first_operation + 17 } };
    const route: Handoff.Route = .{ .original = original, .requester = .{ .pid = plan.requester.pid, .inbox = requester.inbox.target }, .connector = .{ .pid = plan.connector.pid, .inbox = connector.inbox.target } };
    const capture: Capture = .{ .definition = plan.definition, .namespace = plan.namespace, .state = connector.state.definition, .stream = members.target, .stream_name = try .init(name), .id = plan.first_object, .writer = plan.connector.principal, .pid = plan.connector.pid, .protocol = http.http.protocol_format, .caller_protocol = .envelope, .input = .{ .target = connector.inbox.target, .ordinal = 0, .operation = .{ .scope = client.connection.scope, .principal = plan.connector.principal, .operation = plan.first_operation + 18 } }, .endpoint = endpoint, .policy = try plan.route.policy(), .deadline_ms = plan.deadline_ms, .limits = .{ .segment_bytes = 8192, .capture_bytes = 262144, .segments = 256 } };
    try capture.validate();
    var public_route = plan.route;
    public_route.endpoint.ca_file = null;
    const proposal: Caller.Proposal = .{ .capture = try h.foreign(Capture, a, capture), .trust_digest = try h.foreign(?[32]u8, a, trust), .request = .{ .http = .{ .route = try h.foreign(http.Route, a, public_route), .metadata = try c.DirectTableProtocol.Binary.encode(a, metadata), .body = try c.DirectTableProtocol.Binary.encode(a, body) } } };
    const call = try Caller.callBinding(a, capture, proposal, try h.foreign(Handoff.Route, a, route), .http);
    const commitment = try call.commitment();
    try Handoff.enqueueCast(arena, client, original, plan.requester.pid, &commitment);
    return .{ .requester = try binding(a, plan, plan.requester, requester, req_name, connector.inbox.target), .connector = try binding(a, plan, plan.connector, connector, con_name, requester.inbox.target), .resources = .{ .requester = requester, .connector = connector, .members = members }, .route = try h.foreign(Handoff.Route, a, route), .proposal = proposal };
}
