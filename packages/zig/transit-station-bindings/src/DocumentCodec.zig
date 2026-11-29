//! Local conversion of canonical proposals for a catalogued Document.
const std = @import("std");
const c = @import("transit_catalog");
const base = @import("Abi.zig");
const changes = c.DirectCatalogDocuments.Changes;

pub const maximum_json_bytes = 512 * 1024;
pub const Action = union(enum) {
    prepare: changes.Input,
    decode: struct { proposal: changes.Prepared, byte_limit: u32 },
};
pub const Result = union(enum) { prepared: changes.Prepared, change: changes.Input };

pub fn codec(json: [*]const u8, len: usize, out: *?*base.Buffer) callconv(.c) base.Status {
    out.* = null;
    if (len == 0 or len > maximum_json_bytes) return .invalid_argument;
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    c.fuze.Types.Json.preflight(json[0..len], .{ .bytes = maximum_json_bytes, .depth = 96, .tokens = 128 * 1024, .fields = 128 }) catch |err| return base.failure(err, out);
    const parsed = c.protocol.Json.parseFromSlice(Action, a, json[0..len]) catch |err| return base.failure(err, out);
    const result: Result = switch (parsed.value) {
        .prepare => |input| .{ .prepared = changes.prepare(&arena, a, input) catch |err| return base.failure(err, out) },
        .decode => |input| .{ .change = changes.decode(&arena, input.proposal, input.byte_limit) catch |err| return base.failure(err, out) },
    };
    base.output(result, out) catch |err| return base.status(err);
    return .ok;
}
