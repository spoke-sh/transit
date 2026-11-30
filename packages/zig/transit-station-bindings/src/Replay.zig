//! One bounded, read-only transcript cursor per catalog handle. A fresh cursor
//! always starts at the beginning of the referenced capture under current grants.
const std = @import("std");
const http_owner = @import("transactional_http_internal");
const rpc_owner = @import("transactional_grpc_internal");
const http = @import("transit_station_http");
const rpc = @import("transit_station_grpc");
const Capture = rpc_owner.Capture;
const c = Capture.catalog;
const host = c.DirectHostValues;
const Binary = c.DirectTableProtocol.Binary;
const Self = @This();

pub const Open = struct {
    capture: host.Value(Capture),
    chain: host.Value([32]u8),
    policy: Capture.ReplayPolicy,
};
pub const Action = union(enum) { open: Open, next: []const u8, close: []const u8 };
const Kind = union(enum) { http: http.Kind, grpc: rpc.Kind };
const Terminal = union(enum) { http: host.Value(http.Completion), grpc: host.Value(rpc.Capture.Completion) };
pub const Result = union(enum) {
    opened: struct { scope: []const u8, coverage: host.Value(Capture.Coverage) },
    member: struct { ordinal: u32, kind: Kind, bytes: Binary },
    complete: struct { coverage: host.Value(Capture.Coverage), terminal: Terminal },
    closed,
};

scope: u64,
transcript: union(enum) { http: http_owner.Transcript, grpc: rpc_owner.Transcript },

pub fn open(arena: *std.heap.ArenaAllocator, reader: c.DirectTableClient, scope: u64, input: Open) !Self {
    const a = arena.allocator();
    const capture = try host.native(Capture, a, input.capture);
    const chain = try host.native([32]u8, a, input.chain);
    return .{ .scope = scope, .transcript = switch (capture.protocol) {
        http.protocol_format => .{ .http = try http_owner.Transcript.open(arena, reader, capture, chain, input.policy) },
        rpc.protocol_format => .{ .grpc = try rpc_owner.Transcript.open(arena, reader, capture, chain, input.policy) },
        else => {
            _ = try capture.observedCursor(arena, reader, chain);
            return error.WrongExchangeProtocol;
        },
    } };
}
pub fn opened(self: *const Self, a: std.mem.Allocator) !Result {
    const coverage = switch (self.transcript) {
        inline else => |*active| active.cursor.basis,
    };
    return .{ .opened = .{ .scope = try host.foreign(u64, a, self.scope), .coverage = try host.foreign(Capture.Coverage, a, coverage) } };
}

pub fn requireScope(self: *const Self, scope: []const u8) !void {
    if (try c.TableValues.unsigned(scope) != self.scope) return error.InvalidExchangeCursor;
}

pub fn next(self: *Self, arena: *std.heap.ArenaAllocator, reader: c.DirectTableClient) !Result {
    return switch (self.transcript) {
        inline else => |*active, tag| active.nextAs(arena, reader, Result, struct {
            fn encode(a: std.mem.Allocator, page: @TypeOf(active.*).Page) !Result {
                return switch (page) {
                    .member => |v| .{ .member = .{ .ordinal = v.ordinal, .kind = @unionInit(Kind, @tagName(tag), v.kind), .bytes = try Binary.encode(a, v.bytes) } },
                    .complete => |v| .{ .complete = .{ .coverage = try host.foreign(Capture.Coverage, a, v.coverage), .terminal = @unionInit(Terminal, @tagName(tag), try host.foreign(@TypeOf(v.terminal), a, v.terminal)) } },
                };
            }
        }.encode),
    };
}
