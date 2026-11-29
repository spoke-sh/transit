//! One bounded, read-only transcript cursor per catalog handle. A fresh cursor
//! always starts at the beginning of the referenced capture under current grants.
const std = @import("std");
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
    policy: enum { captured, require_unredacted },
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
capture: Capture,
cursor: Capture.Cursor,
validator: union(enum) { http: http.Replay.Validator, grpc: rpc.Replay.Validator },
finished: bool = false,

pub fn open(arena: *std.heap.ArenaAllocator, reader: c.DirectTableClient, scope: u64, input: Open) !Self {
    const a = arena.allocator();
    const capture = try host.native(Capture, a, input.capture);
    const cursor = try capture.open(arena, reader);
    if (!std.meta.eql(cursor.basis.chain, try host.native([32]u8, a, input.chain))) return error.ExchangeMemberConflict;
    const terminal = cursor.terminal orelse return error.ExchangeStillOpen;
    if (cursor.disposition != .observed) return error.ExchangeStillOpen;
    return .{
        .scope = scope,
        .capture = capture,
        .cursor = cursor,
        .validator = switch (capture.protocol) {
            http.protocol_format => if (terminal.kind == @backingInt(http.Kind.completion))
                .{ .http = .{ .terminal_status = terminal.code, .policy = if (input.policy == .captured) .captured else .require_unredacted } }
            else
                return error.InvalidHttpCapture,
            rpc.protocol_format => if (terminal.kind == @backingInt(rpc.Kind.completion))
                .{ .grpc = .{ .terminal_code = terminal.code, .policy = if (input.policy == .captured) .captured else .require_unredacted } }
            else
                return error.InvalidGrpcCapture,
            else => return error.WrongExchangeProtocol,
        },
    };
}
pub fn opened(self: *const Self, a: std.mem.Allocator) !Result {
    return .{ .opened = .{ .scope = try host.foreign(u64, a, self.scope), .coverage = try host.foreign(Capture.Coverage, a, self.cursor.basis) } };
}

pub fn requireScope(self: *const Self, scope: []const u8) !void {
    if (try c.TableValues.unsigned(scope) != self.scope) return error.InvalidExchangeCursor;
}

pub fn next(self: *Self, arena: *std.heap.ArenaAllocator, reader: c.DirectTableClient) !Result {
    if (self.finished) return error.ExchangeReplayComplete;
    const a = arena.allocator();
    const buffered = try self.capture.buffer(arena, reader, self.cursor);
    var next_cursor = self.cursor;
    var next_validator = self.validator;
    const part = buffered.data;
    const result: Result = switch (part) {
        .member => |member| member: {
            const kind: Kind = switch (next_validator) {
                .http => |*validator| http_part: {
                    const kind = std.enums.fromInt(http.Kind, member.evidence.kind) orelse return error.InvalidHttpCapture;
                    try validator.push(kind, member.bytes);
                    break :http_part .{ .http = kind };
                },
                .grpc => |*validator| rpc_part: {
                    const kind = std.enums.fromInt(rpc.Kind, member.evidence.kind) orelse return error.InvalidGrpcCapture;
                    try validator.push(kind, member.bytes, true);
                    break :rpc_part .{ .grpc = kind };
                },
            };
            break :member .{ .member = .{ .ordinal = member.evidence.ordinal, .kind = kind, .bytes = try Binary.encode(a, member.bytes) } };
        },
        .end => |end| .{ .complete = .{
            .coverage = try host.foreign(Capture.Coverage, a, end.coverage),
            .terminal = switch (next_validator) {
                .http => |*validator| .{ .http = try host.foreign(http.Completion, a, try validator.finish()) },
                .grpc => |*validator| .{ .grpc = try host.foreign(rpc.Capture.Completion, a, try validator.finish()) },
            },
        } },
    };
    _ = try buffered.disclose(self.capture, arena, reader, &next_cursor);
    self.cursor = next_cursor;
    self.validator = next_validator;
    self.finished = result == .complete;
    return result;
}
