//! Bind an application's call to a separately owned connector actor. Only a
//! committed, authenticated Station call can start the connector's Exchange.
const std = @import("std");
const s = @import("transit_station");
const Capture = @import("transit_http_exchange").Capture;
const c = s.catalog;
const p = c.protocol;

pub const Endpoint = struct { pid: u64, inbox: p.StreamQueue.Partition };
pub const Route = struct { requester: Endpoint, connector: Endpoint, original: p.StreamQueue.RecordIdentity };
pub const Call = struct {
    route: Route,
    capture: [32]u8,
    proposal: [32]u8,
    id: u64,

    pub fn check(self: Call, actor: s.Actor.Declaration, capture: Capture, requester: bool) !void {
        const route = self.route;
        try route.original.validate();
        try route.requester.inbox.validate();
        try route.connector.inbox.validate();
        if (route.requester.pid == 0 or route.connector.pid == 0 or route.requester.pid == route.connector.pid or
            std.meta.eql(route.requester.inbox, route.connector.inbox) or !std.meta.eql(route.original.target, route.requester.inbox) or
            !std.meta.eql(capture.input.target, route.connector.inbox) or capture.pid != route.connector.pid or capture.caller_protocol != .envelope or
            capture.id != self.id or !std.meta.eql(try capture.digest(), self.capture)) return error.InvalidExchangeRoute;
        const local = if (requester) route.requester else route.connector;
        const peer = if (requester) route.connector else route.requester;
        if (actor.pid != local.pid or actor.protocol != .envelope or !std.meta.eql(actor.inbox, local.inbox) or
            !actor.canDeliverTo(peer.inbox)) return error.InvalidExchangeRoute;
    }
    pub fn commitment(self: Call) ![32]u8 {
        return p.Json.hashBounded("transit.example.exchange.call.v1", self, 8192);
    }
};
pub const Ticket = struct { call: Call, correlation: u64 };
pub const Step = enum { request, accept, finish };
const Self = @This();

step: Step,
call: Call,
key: []const u8,
result_key: []const u8,

pub fn ticketKey(a: std.mem.Allocator, id: u64) ![]const u8 {
    return std.fmt.allocPrint(a, "exchange-call-{d}", .{id});
}
pub fn resultKey(a: std.mem.Allocator, id: u64) ![]const u8 {
    return std.fmt.allocPrint(a, "exchange-answer-{d}", .{id});
}
pub fn ticket(a: std.mem.Allocator, bytes: []const u8, expected: Call) !Ticket {
    const saved = (try p.Json.parseFromSliceOwned(Ticket, a, bytes)).value;
    if (saved.correlation == 0 or !std.meta.eql(saved.call, expected)) return error.ExchangeCallChanged;
    return saved;
}
pub fn outcome(a: std.mem.Allocator, bytes: []const u8, call: Call) !Capture.Outcome {
    const accepted = (try p.Json.parseFromSliceOwned(Capture.Outcome, a, bytes)).value;
    if (!std.meta.eql(accepted.capture, call.capture)) return error.ExchangeCallChanged;
    return accepted;
}
pub fn handler(raw: *anyopaque, turn: *s.Turn) !void {
    const self: *Self = @ptrCast(@alignCast(raw));
    const route = self.call.route;
    const frame = turn.context.envelope orelse return error.InvalidExchangeRoute;
    const origin = turn.context.origin orelse return error.InvalidExchangeRoute;
    const digest = try self.call.commitment();
    const correlation = switch (self.step) {
        .request => issued: {
            if (frame.kind != .cast or origin != .external or !std.meta.eql(turn.source, route.original) or
                !std.mem.eql(u8, frame.payload, &digest)) return error.InvalidExchangeOrigin;
            break :issued try turn.call(route.connector.inbox, route.connector.pid, &digest);
        },
        .accept => accepted: {
            if (frame.kind != .call or origin != .actor or origin.actor.pid != route.requester.pid or
                !std.mem.eql(u8, &digest, frame.payload)) return error.InvalidExchangeOrigin;
            break :accepted frame.correlation;
        },
        .finish => {
            const saved = try ticket(turn.allocator, (try turn.get(self.key)) orelse return error.MissingExchangeCall, self.call);
            if (frame.kind != .reply or origin != .actor or origin.actor.pid != route.connector.pid or
                frame.correlation != saved.correlation) return error.InvalidExchangeOrigin;
            _ = try outcome(turn.allocator, frame.payload, self.call);
            return turn.put(self.result_key, frame.payload);
        },
    };
    const value: Ticket = .{ .call = self.call, .correlation = correlation };
    if (try turn.get(self.key) != null) return error.ExchangeCallChanged;
    try turn.put(self.key, try p.Json.valueAllocBounded(turn.allocator, value, 8192));
}

/// Enqueue the exact input retained in the proposed capture after verifying
/// the connector's committed call. Repeating it reuses the producer's receipt.
pub fn enqueue(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, capture: Capture, accepted: Ticket) !void {
    const input = capture.input;
    if (input.ordinal != 0 or input.operation.principal != client.connection.principal or
        !std.meta.eql(input.target, accepted.call.route.connector.inbox) or capture.pid != accepted.call.route.connector.pid or
        !std.meta.eql(accepted.call.capture, try capture.digest())) return error.InvalidExchangeRoute;
    const digest = try accepted.call.commitment();
    try enqueueCast(arena, client, input, capture.pid, &digest);
}

pub fn enqueueCast(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, input: p.StreamQueue.RecordIdentity, pid: u64, message: []const u8) !void {
    if (input.ordinal != 0 or input.operation.principal != client.connection.principal) return error.InvalidExchangeRoute;
    const env: s.Envelope = .{ .kind = .cast, .payload = message };
    const cells = [_]c.fuze.Types.Values.Cell{
        .{ .value = .{ .atom = .{ .signed = @intCast(pid) } } },
        .{ .value = .{ .atom = .{ .bytes = try env.encodeAlloc(arena.allocator()) } } },
    };
    var buf: [1024]u8 = undefined;
    const payload = try c.storage.LogBatch.encode(s.Runner.logSchema(input.target.interpretation.object.object), input.operation, .queue, &.{.{ .cells = &cells }}, &buf);
    const request: p.StreamQueue.Append = .{ .target = input.target, .operation = input.operation, .kind = .queue, .rows = 1, .producer = null, .payload = c.storage.LogBatch.content(payload) };
    const result = try c.DirectQueueClient.applyAfterReplay(arena, client, .{ .mutate = .{ .work = .{ .enqueue = request }, .payload = payload } });
    if (result != .operation) return error.InvalidExchangeRoute;
    const receipt = result.operation orelse return error.OriginalTurnUnresolved;
    if (receipt != .enqueue) return error.InvalidExchangeRoute;
    try receipt.enqueue.requireAppend(request);
}
pub fn reply(turn: *s.Turn, saved: Ticket, bytes: []const u8) !void {
    const destination = saved.call.route.requester;
    try turn.sendEnvelope(destination.inbox, destination.pid, .{ .kind = .reply, .correlation = saved.correlation, .payload = bytes });
}
