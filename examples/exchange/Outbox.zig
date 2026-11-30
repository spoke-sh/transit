//! Select an original actor outbox record and advance its scheduling receipt.
const std = @import("std");
const s = @import("transit_station");
const http = @import("transit_http_exchange");
const grpc = @import("transit_grpc_exchange");
const Caller = @import("DeclaredCaller.zig");
const Installer = @import("HttpInstallation.zig");
const c = s.catalog;
const p = c.protocol;
const h = c.DirectHostValues;
const Capture = http.Capture;

fn Schedule(comptime family: Caller.Family) type {
    return struct {
        definition: p.Growth.Definition,
        url: []const u8,
        seed_file: []const u8,
        actor: h.Value(s.Actor.Input),
        capture: h.Value(Capture),
        route: if (family == .http) http.Route else grpc.Route,
        files: []const (if (family == .http) http.http.Credentials.File else grpc.File) = &.{},
        activation: ?Capture.Outbox.Activation = null,
    };
}

pub fn run(comptime family: Caller.Family, init: std.process.Init, path: []const u8, closing: bool) !void {
    const spec = try Installer.read(Schedule(family), init, path);
    const a = init.arena.allocator();
    const actor = try s.Runner.declare(a, try h.native(s.Actor.Input, a, spec.actor));
    const capture = try h.native(Capture, a, spec.capture);
    const registration: if (family == .http) http.OutboxBinding else grpc.OutboxBinding = .{ .actor = actor, .route = spec.route, .files = spec.files };
    try registration.validate();
    var wire = c.client.Client.init(init.gpa, init.io, spec.url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var key = try c.client.readKey(init.gpa, init.io, spec.seed_file);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&key));
    const client: c.DirectTableClient = .{ .connection = actor.connection, .allocator = init.gpa, .authority = &wire, .service = &wire, .key = key };
    var arena = std.heap.ArenaAllocator.init(init.gpa);
    defer arena.deinit();
    const outbox = try Capture.Outbox.init(a, actor);
    if (closing != (spec.activation != null)) return error.InvalidExchangeRoute;
    const selected = spec.activation orelse (try outbox.next(&arena, client, 1000) orelse return error.MissingExchangeCall);
    const saved = try Capture.discover(&arena, client, outbox.directory(), selected.source);
    if (!std.meta.eql(saved, capture)) return error.ExchangeCallChanged;
    if (closing) {
        try outbox.finish(&arena, client, selected);
        return Installer.emit(init, .{ .finished = true });
    }
    const worker = if (family == .http) blk: {
        if (!std.meta.eql(capture.policy, try spec.route.policy()) or
            !std.meta.eql(capture.endpoint, try http.endpointDigest(a, init.io, spec.route.endpoint, spec.route.revision))) return error.ExchangeCallChanged;
        break :blk http.Config{ .definition = spec.definition, .url = spec.url, .seed_file = spec.seed_file, .binding = try registration.select(&arena, client, selected.source) };
    } else blk: {
        var trust = try spec.route.trust(a, init.io);
        defer trust.deinit(a);
        if (!std.meta.eql(capture.policy, try spec.route.policyDigest()) or !std.meta.eql(capture.endpoint, try spec.route.endpointDigest(&trust))) return error.ExchangeCallChanged;
        break :blk grpc.Config{ .definition = spec.definition, .url = spec.url, .seed_file = spec.seed_file, .binding = registration.binding(selected.source), .files = spec.files };
    };
    try outbox.acknowledge(&arena, client, selected);
    try Installer.emit(init, .{ .activation = selected, .worker = worker });
}
