//! Caller-side request publication, completion and offline transcript replay.
const std = @import("std");
const s = @import("transit_station");
const http = @import("transit_http_exchange");
const grpc = @import("transit_grpc_exchange");
const Capture = http.Capture;
const Handoff = @import("Handoff.zig");
const c = s.catalog;
const p = c.protocol;
const h = c.DirectHostValues;
const Binary = c.DirectTableProtocol.Binary;

pub const Family = enum { http, grpc };
pub const Binding = struct { actor: h.Value(s.Actor.Input), activation: h.Value(p.Transaction.Execution) };
pub const Proposal = struct {
    capture: h.Value(Capture),
    trust_digest: ?h.Value([32]u8),
    request: union(Family) {
        http: struct { route: h.Value(http.Route), metadata: Binary, body: Binary },
        grpc: struct { route: h.Value(grpc.Route), metadata: Binary, batch: Binary },
    },
};
const Config = struct {
    url: []const u8,
    connection: h.Value(c.DirectTableProtocol.Connection),
    seed_file: ?[]const u8 = null,
    bootstrap: ?struct { pid: u64, generation: u64 } = null,
    park_after_result_ms: u32 = 0,
    action: union(enum) {
        initialize: Binding,
        submit: struct { proposal: Proposal, route: h.Value(Handoff.Route) },
        call: struct { binding: Binding, proposal: Proposal, route: h.Value(Handoff.Route), step: Handoff.Step },
        publish: struct { binding: Binding, proposal: Proposal, from_call: h.Value(Handoff.Route) },
        receive: struct { binding: Binding, capture: h.Value(Capture) },
        replay: struct { capture: h.Value(Capture), chain: h.Value([32]u8) },
    },
};
const allocator_limit = 512 * 1024;

pub fn run(init: std.process.Init, family: Family, input: []const u8, inline_bootstrap: bool) !void {
    const allocator = init.arena.allocator();
    const bytes = if (inline_bootstrap) input else try std.Io.Dir.cwd().readFileAlloc(init.io, input, allocator, .limited(allocator_limit));
    if (bytes.len > allocator_limit) return error.ConfigurationTooLarge;
    const cfg = (try p.Json.parseFromSliceOwned(Config, allocator, bytes)).value;
    const connection = try h.native(c.DirectTableProtocol.Connection, allocator, cfg.connection);
    try connection.validate();
    if (inline_bootstrap != (cfg.bootstrap != null) or inline_bootstrap == (cfg.seed_file != null) or cfg.park_after_result_ms > 300000 or
        (!inline_bootstrap and cfg.park_after_result_ms != 0)) return error.InvalidConfiguration;

    var wire = c.client.Client.init(init.gpa, init.io, cfg.url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var key = if (cfg.bootstrap) |boot| blk: {
        var seed: [32]u8 = undefined;
        defer std.crypto.secureZero(u8, &seed);
        try init.io.randomSecure(&seed);
        const pair = try p.Ed25519.KeyPair.generateDeterministic(seed);
        try c.client.bootstrap.awaitGrowingOwnership(&wire, .{ .realm = connection.scope.realm, .pid = boot.pid, .principal = connection.principal, .generation = boot.generation, .public_key = pair.public_key.toBytes() }, pair, 120000);
        break :blk pair;
    } else try c.client.readKey(init.gpa, init.io, cfg.seed_file.?);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&key));
    const client: c.DirectTableClient = .{ .authority = &wire, .service = &wire, .connection = connection, .allocator = init.gpa, .key = key };
    var scratch = std.heap.ArenaAllocator.init(init.gpa);
    defer scratch.deinit();
    var buf: [2048]u8 = undefined;
    var output = std.Io.File.stdout().writerStreaming(init.io, &buf);
    switch (cfg.action) {
        .submit => |spec| {
            const capture = try h.native(Capture, allocator, spec.proposal.capture);
            const call = try callBinding(allocator, capture, spec.proposal, spec.route, family);
            try call.route.original.validate();
            const commitment = try call.commitment();
            try Handoff.enqueueCast(&scratch, client, call.route.original, call.route.requester.pid, &commitment);
            try output.interface.print("{{\"commitment\":\"{x}\"}}\n", .{commitment});
        },
        .initialize => |spec| {
            const actor = try s.Runner.declare(allocator, try h.native(s.Actor.Input, allocator, spec.actor));
            if (!std.meta.eql(actor.connection, connection)) return error.InvalidExchangeRoute;
            var runner = try s.Runner.init(init.gpa, client, actor, try h.native(p.Transaction.Execution, allocator, spec.activation));
            defer runner.deinit();
            try runner.bootstrap();
            try output.interface.writeAll("{\"initialized\":true}\n");
        },
        .replay => |arg| {
            const capture = try h.native(Capture, allocator, arg.capture);
            const chain = try h.native([32]u8, allocator, arg.chain);
            switch (family) {
                .http => try replay(http.Transcript, &scratch, client, capture, chain, &output.interface),
                .grpc => try replay(grpc.Transcript, &scratch, client, capture, chain, &output.interface),
            }
        },
        .call, .publish, .receive => actor_action: {
            const binding = switch (cfg.action) {
                .call => |v| v.binding,
                .publish => |v| v.binding,
                .receive => |v| v.binding,
                else => unreachable,
            };
            const capture = try h.native(Capture, allocator, switch (cfg.action) {
                .call => |v| v.proposal.capture,
                .publish => |v| v.proposal.capture,
                .receive => |v| v.capture,
                else => unreachable,
            });
            const actor = try s.Runner.declare(allocator, try h.native(s.Actor.Input, allocator, binding.actor));
            const activation = try h.native(p.Transaction.Execution, allocator, binding.activation);
            if (!std.meta.eql(client.connection, actor.connection) or
                capture.protocol != (if (family == .http) http.http.protocol_format else grpc.rpc.protocol_format)) return error.InvalidExchangeRecord;
            var runner = try s.Runner.init(init.gpa, client, actor, activation);
            defer runner.deinit();
            if (cfg.action == .call) {
                const spec = cfg.action.call;
                const call = try callBinding(allocator, capture, spec.proposal, spec.route, family);
                try call.check(actor, capture, spec.step != .accept);
                // A closed connection can hide an accepted actor turn. Reopen
                // the same ticket and pending turn before attempting to advance.
                for (0..2) |attempt| {
                    runHandoff(allocator, &scratch, client, &runner, actor, call, spec.step, &output.interface) catch |err| {
                        if (attempt == 0 and c.client.Client.connectionClosed(err)) continue;
                        return err;
                    };
                    break;
                }
                break :actor_action;
            }
            if (capture.pid != actor.pid or !std.meta.eql(capture.state, actor.state)) return error.InvalidExchangeRecord;
            const publishing = cfg.action == .publish;
            var handler: Handler = .{ .capture = capture, .publishing = publishing, .call_key = try Handoff.ticketKey(allocator, capture.id) };
            if (publishing) {
                const spec = cfg.action.publish;
                if (family != std.meta.activeTag(spec.proposal.request)) return error.WrongExchangeProtocol;
                const call = try callBinding(allocator, capture, spec.proposal, spec.from_call, family);
                try call.check(actor, capture, false);
                const saved = (try s.ControlKV.read(actor.state, &scratch, client, handler.call_key)).bytes orelse return error.MissingExchangeCall;
                const accepted = try Handoff.ticket(scratch.allocator(), saved, call);
                try Handoff.enqueue(&scratch, client, capture, accepted);
                handler.request = try call.commitment();
                try prepare(allocator, &scratch, client, capture, spec.proposal);
            }
            const selected = try std.fmt.allocPrint(allocator, "exchange-result-{d}", .{capture.id});
            handler.result_key = selected;
            for (0..64) |_| {
                _ = scratch.reset(.retain_capacity);
                const progress = try capture.inspect(&scratch, client);
                if (publishing and progress.request != null) {
                    try output.interface.print("{{\"phase\":\"called\",\"id\":\"{d}\",\"declaration\":\"{x}\",\"request_chain\":\"{x}\"}}\n", .{ capture.id, try capture.digest(), progress.request.?.chain });
                    break;
                }
                if (!publishing and progress.disposition != null and !progress.caller_held) {
                    const saved = (try s.ControlKV.read(actor.state, &scratch, client, selected)).bytes orelse return error.MissingExchangeOutcome;
                    const outcome = (try p.Json.parseFromSliceOwned(Capture.Outcome, scratch.allocator(), saved)).value;
                    if (!std.meta.eql(outcome.capture, try capture.digest()) or outcome.disposition != progress.disposition.? or !std.meta.eql(outcome.coverage, progress.coverage)) return error.InvalidExchangeRecord;
                    var json: std.json.Stringify = .{ .writer = &output.interface };
                    try p.Json.write(outcome, &json);
                    try output.interface.writeByte('\n');
                    break;
                }
                switch (try runner.advance(.{ .context = &handler, .run = Handler.apply })) {
                    .recovering, .committed => {},
                    .blocked => return error.BlockedProcess,
                    .idle => return error.OutcomeNotDelivered,
                }
            } else return error.OriginalTurnUnresolved;
        },
    }
    try output.interface.flush();
    if (cfg.park_after_result_ms != 0) try init.io.sleep(.fromMilliseconds(cfg.park_after_result_ms), .awake);
}

const Handler = struct {
    capture: Capture,
    publishing: bool,
    result_key: []const u8 = "",
    call_key: []const u8,
    request: ?[32]u8 = null,
    fn apply(context: *anyopaque, turn: *s.Turn) !void {
        const self: *@This() = @ptrCast(@alignCast(context));
        if (self.publishing) {
            const commitment = self.request orelse return error.MissingExchangeCall;
            const origin = turn.context.origin orelse return error.InvalidExchangeOrigin;
            if (origin != .external or origin.external != self.capture.writer or
                !std.mem.eql(u8, turn.input, &commitment)) return error.InvalidExchangeOrigin;
            try self.capture.freezeRequest(turn);
            try turn.journal("exchange request");
        } else {
            const outcome = try self.capture.completeCaller(turn);
            const bytes = try p.Json.valueAllocBounded(turn.allocator, outcome, 4096);
            const value = (try turn.get(self.call_key)) orelse return error.MissingExchangeCall;
            const saved = (try p.Json.parseFromSliceOwned(Handoff.Ticket, turn.allocator, value)).value;
            if (saved.correlation == 0 or saved.call.id != self.capture.id or saved.call.route.connector.pid != self.capture.pid or
                !std.meta.eql(saved.call.capture, outcome.capture)) return error.ExchangeCallChanged;
            try Handoff.reply(turn, saved, bytes);
            try turn.put(self.result_key, bytes);
        }
    }
};

pub fn callBinding(a: std.mem.Allocator, capture: Capture, proposal: Proposal, route: h.Value(Handoff.Route), family: Family) !Handoff.Call {
    if (std.meta.activeTag(proposal.request) != family) return error.WrongExchangeProtocol;
    return .{
        .route = try h.native(Handoff.Route, a, route),
        .capture = try capture.digest(),
        .proposal = try p.Json.hashBounded("transit.example.exchange.proposal.v1", proposal, allocator_limit),
        .id = capture.id,
    };
}

fn runHandoff(a: std.mem.Allocator, scratch: *std.heap.ArenaAllocator, client: c.DirectTableClient, runner: *s.Runner, actor: s.Actor.Declaration, call: Handoff.Call, step: Handoff.Step, output: *std.Io.Writer) !void {
    var handler: Handoff = .{ .step = step, .call = call, .key = try Handoff.ticketKey(a, call.id), .result_key = try Handoff.resultKey(a, call.id) };
    for (0..64) |_| {
        _ = scratch.reset(.retain_capacity);
        const row = try s.ControlKV.read(actor.state, scratch, client, handler.key);
        if (row.bytes) |value| {
            const saved = try Handoff.ticket(scratch.allocator(), value, call);
            if (step != .finish) {
                try output.print("{{\"correlation\":\"{d}\",\"commitment\":\"{x}\"}}\n", .{ saved.correlation, try call.commitment() });
                return;
            }
            if ((try s.ControlKV.read(actor.state, scratch, client, handler.result_key)).bytes) |bytes| {
                _ = try Handoff.outcome(scratch.allocator(), bytes, call);
                try output.writeAll(bytes);
                try output.writeByte('\n');
                return;
            }
        } else if (step == .finish) return error.MissingExchangeCall;
        switch (try runner.advanceWaiting(.{ .context = &handler, .run = Handoff.handler }, 20)) {
            .recovering, .committed => {},
            .blocked => return error.BlockedProcess,
            .idle => return error.OutcomeNotDelivered,
        }
    }
    return error.OriginalTurnUnresolved;
}

fn prepare(a: std.mem.Allocator, scratch: *std.heap.ArenaAllocator, client: c.DirectTableClient, capture: Capture, proposal: Proposal) !void {
    const trust = try h.native(?[32]u8, a, proposal.trust_digest);
    // A changed request always goes back through the original binding, even
    // when its request turn already committed before caller replacement.
    try capture.create(scratch, client);
    switch (proposal.request) {
        .http => |spec| {
            const route = try h.native(http.Route, a, spec.route);
            if (route.endpoint.ca_file != null) return error.InvalidHttpEndpoint;
            const metadata = try spec.metadata.decode(a, http.http.Request.maximum_head_bytes);
            const request = try http.parseDeclaredRequest(a, metadata);
            const body = try spec.body.decode(a, http.http.RequestRecord.maximum_body_bytes);
            for (0..capture.limits.segments) |ordinal| {
                _ = scratch.reset(.retain_capacity);
                if (try http.prepareDeclaredMember(scratch, client, capture, route, trust, request, body, @intCast(ordinal))) return;
            }
        },
        .grpc => |spec| {
            const route = try h.native(grpc.Route, a, spec.route);
            if (route.endpoint.ca_file != null) return error.InvalidGrpcEndpoint;
            const metadata = try spec.metadata.decode(a, grpc.rpc.Request.maximum_bytes);
            var request = try grpc.rpc.Request.parse(a, metadata);
            defer request.deinit();
            const batch = try spec.batch.decode(a, grpc.rpc.Batch.maximum_bytes);
            for (0..capture.limits.segments) |ordinal| {
                _ = scratch.reset(.retain_capacity);
                if (try grpc.prepareDeclaredMember(scratch, client, capture, route, trust, request.request, batch, @intCast(ordinal))) return;
            }
        },
    }
    return error.IncompleteExchange;
}

fn replay(comptime Transcript: type, scratch: *std.heap.ArenaAllocator, client: c.DirectTableClient, capture: Capture, chain: [32]u8, output: *std.Io.Writer) !void {
    var transcript = try Transcript.open(scratch, client, capture, chain, .captured);
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    var count: u64 = 0;
    while (true) {
        _ = scratch.reset(.retain_capacity);
        switch (try transcript.next(scratch, client)) {
            .member => |part| if (part.kind == .response_body) {
                hash.update(part.bytes);
                count = try std.math.add(u64, count, part.bytes.len);
            },
            .complete => |end| {
                try output.print("{{\"phase\":\"replayed\",\"status\":{d},\"members\":{d},\"body_bytes\":{d},\"sha256\":\"{x}\"}}\n", .{ end.terminal.status, end.coverage.members, count, hash.finalResult() });
                return;
            },
        }
    }
}

fn bootstrapConfig(a: std.mem.Allocator, fragments: []const [:0]const u8) ![]const u8 {
    var bytes: usize = 0;
    for (fragments) |part| {
        if (part.len == 0 or part.len > allocator_limit - bytes) return error.ConfigurationTooLarge;
        bytes += part.len;
    }
    const config = try a.alloc(u8, bytes);
    var offset: usize = 0;
    for (fragments) |part| {
        @memcpy(config[offset..][0..part.len], part);
        offset += part.len;
    }
    return config;
}

pub fn fixedMain(init: std.process.Init, comptime family: Family) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (family == .http and args.len == 3 and std.mem.eql(u8, args[1], "--install")) return @import("HttpInstallation.zig").install(init, args[2]);
    if (args.len == 3 and std.mem.eql(u8, args[1], "--select-outbox")) return @import("Outbox.zig").run(family, init, args[2], false);
    if (args.len == 3 and std.mem.eql(u8, args[1], "--finish-outbox")) return @import("Outbox.zig").run(family, init, args[2], true);
    if (args.len == 2) return run(init, family, args[1], false);
    if (args.len >= 3 and std.mem.eql(u8, args[1], "--bootstrap-json")) return run(init, family, try bootstrapConfig(init.arena.allocator(), args[2..]), true);
    return error.ExpectedConfiguration;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 3 and args.len != 4) return error.ExpectedConfiguration;
    const family = std.meta.stringToEnum(Family, args[1]) orelse return error.WrongExchangeProtocol;
    if (args.len == 4 and !std.mem.eql(u8, args[2], "--bootstrap-json")) return error.ExpectedConfiguration;
    try run(init, family, args[args.len - 1], args.len == 4);
}
