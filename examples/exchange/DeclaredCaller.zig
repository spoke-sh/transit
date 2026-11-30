//! Caller-side request publication, completion and offline transcript replay.
const std = @import("std");
const s = @import("transit_station");
const http = @import("transit_http_exchange");
const grpc = @import("transit_grpc_exchange");
const Capture = http.Capture;
const c = s.catalog;
const p = c.protocol;
const h = c.DirectHostValues;
const Binary = c.DirectTableProtocol.Binary;

pub const Family = enum { http, grpc };
const Binding = struct { actor: h.Value(s.Actor.Input), activation: h.Value(p.Transaction.Execution) };
const Proposal = struct {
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
        publish: struct { binding: Binding, proposal: Proposal },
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
        .replay => |arg| {
            const capture = try h.native(Capture, allocator, arg.capture);
            const chain = try h.native([32]u8, allocator, arg.chain);
            switch (family) {
                .http => try replay(http.Transcript, &scratch, client, capture, chain, &output.interface),
                .grpc => try replay(grpc.Transcript, &scratch, client, capture, chain, &output.interface),
            }
        },
        .publish, .receive => {
            const binding = switch (cfg.action) {
                .publish => |v| v.binding,
                .receive => |v| v.binding,
                else => unreachable,
            };
            const capture = try h.native(Capture, allocator, switch (cfg.action) {
                .publish => |v| v.proposal.capture,
                .receive => |v| v.capture,
                else => unreachable,
            });
            const actor = try s.Runner.declare(allocator, try h.native(s.Actor.Input, allocator, binding.actor));
            const activation = try h.native(p.Transaction.Execution, allocator, binding.activation);
            if (capture.pid != actor.pid or !std.meta.eql(capture.state, actor.state) or !std.meta.eql(client.connection, actor.connection) or
                capture.protocol != (if (family == .http) http.http.protocol_format else grpc.rpc.protocol_format)) return error.InvalidExchangeRecord;
            var runner = try s.Runner.init(init.gpa, client, actor, activation);
            defer runner.deinit();
            const publishing = cfg.action == .publish;
            if (publishing) {
                if (family != std.meta.activeTag(cfg.action.publish.proposal.request)) return error.WrongExchangeProtocol;
                try prepare(allocator, &scratch, client, capture, cfg.action.publish.proposal);
            }
            var handler: Handler = .{ .capture = capture, .publishing = publishing };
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
    fn apply(context: *anyopaque, turn: *s.Turn) !void {
        const self: *@This() = @ptrCast(@alignCast(context));
        if (self.publishing) {
            try self.capture.freezeRequest(turn);
            try turn.journal("exchange request");
        } else {
            const outcome = try self.capture.completeCaller(turn);
            try turn.put(self.result_key, try p.Json.valueAllocBounded(turn.allocator, outcome, 4096));
        }
    }
};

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

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 3 and args.len != 4) return error.ExpectedConfiguration;
    const family = std.meta.stringToEnum(Family, args[1]) orelse return error.WrongExchangeProtocol;
    if (args.len == 4 and !std.mem.eql(u8, args[2], "--bootstrap-json")) return error.ExpectedConfiguration;
    try run(init, family, args[args.len - 1], args.len == 4);
}
