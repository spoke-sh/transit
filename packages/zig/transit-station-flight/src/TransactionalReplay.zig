//! Read a finite Flight response after the remote peer and credentials are gone.
const std = @import("std");
pub const flight = @import("transit_station_flight");
const rpc = @import("transactional_grpc_internal");
const c = rpc.Capture.catalog;
const Self = @This();

transcript: rpc.Transcript,
decoder: flight.Replay.Decoder = .{},

pub fn open(arena: *std.heap.ArenaAllocator, capture: rpc.Capture, reader: c.DirectTableClient) !Self {
    return .{ .transcript = try rpc.Transcript.open(arena, reader, capture, null, .captured) };
}

pub fn next(self: *Self, scratch: *std.heap.ArenaAllocator, workspace: []u8, reader: c.DirectTableClient) !?flight.Replay.Event {
    if (self.decoder.failed) return error.FlightReplayFailed;
    if (self.decoder.done) return null;
    errdefer self.decoder.failed = true;
    while (true) {
        _ = scratch.reset(.retain_capacity);
        const part = try self.transcript.next(scratch, reader);
        switch (part) {
            .member => |member| {
                if (try self.decoder.accept(member.kind, member.bytes, workspace)) |event| {
                    // Decoding can outlive the member's disclosure check.
                    _ = try self.transcript.capture.open(scratch, reader);
                    return event;
                }
            },
            .complete => |verified| {
                const terminal = try self.decoder.finish(verified.terminal);
                _ = try self.transcript.capture.open(scratch, reader);
                return terminal;
            },
        }
    }
}

/// Stage a descriptor-resolved Flight call with the same GRB1 identity and
/// bounded membership as an ordinary transactional RPC request.
pub fn prepareMember(arena: *std.heap.ArenaAllocator, io: std.Io, client: c.DirectTableClient, capture: rpc.Capture, route: rpc.Route, call: flight.Call, ordinal: u32) !bool {
    var bytes: [flight.rpc.Batch.maximum_bytes]u8 = undefined;
    const batch = try flight.rpc.Batch.encode(&.{call.message}, call.request.shape, route.endpoint.limits, &bytes);
    return rpc.prepareMember(arena, io, client, capture, route, call.request, batch, ordinal);
}
