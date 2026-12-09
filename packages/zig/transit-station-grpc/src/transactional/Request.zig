//! Canonical RPC request metadata provenance without interpolated secrets or
//! legacy GenServer/Publication dependencies.
const std = @import("std");
const root = @import("root.zig");
const grpc = root.grpc;
const Self = @This();

pub const maximum_bytes = 8192;
pub const Secret = struct { binding: []const u8, version: u64 };
pub const Value = union(enum) { literal: []const u8, secret: Secret };
pub const Entry = struct { name: []const u8, value: Value };
pub const Resolver = struct {
    context: *anyopaque,
    resolve: *const fn (*anyopaque, Secret) anyerror![]const u8,
};

method: []const u8,
shape: grpc.Shape,
descriptor_digest: [32]u8,
metadata: []const Entry = &.{},

pub fn sensitive(name: []const u8) bool {
    for ([_][]const u8{ "authorization", "cookie", "set-cookie", "x-api-key", "proxy-authorization" }) |key| {
        if (std.ascii.eqlIgnoreCase(name, key)) return true;
    }
    return false;
}

pub fn validate(self: Self) !void {
    if (self.metadata.len > 64) return error.InvalidGrpcMetadata;
    var fields: [64]grpc.Entry = undefined;
    for (self.metadata, 0..) |entry, index| {
        if (entry.value == .literal and sensitive(entry.name)) return error.GrpcCredentialReferenceRequired;
        fields[index] = .{
            .name = entry.name,
            .value = switch (entry.value) {
                .literal => |bytes| bytes,
                .secret => |secret| blk: {
                    if (secret.binding.len == 0 or secret.binding.len > 128 or secret.version == 0)
                        return error.InvalidGrpcSecret;
                    for (secret.binding) |byte| {
                        if (!std.ascii.isAlphanumeric(byte) and byte != '_' and byte != '-' and byte != '.')
                            return error.InvalidGrpcSecret;
                    }
                    break :blk "";
                },
            },
        };
    }
    try (grpc.Request{
        .method = self.method,
        .shape = self.shape,
        .messages = if (self.shape == .unary or self.shape == .server_streaming) &.{""} else &.{},
        .metadata = fields[0..self.metadata.len],
    }).validate(.{});
}

pub fn provenance(self: Self, buffer: []u8) ![]const u8 {
    try self.validate();
    var out: std.Io.Writer = .fixed(buffer[0..@min(buffer.len, maximum_bytes)]);
    try out.writeAll("{\"version\":1,\"method\":");
    try std.json.Stringify.value(self.method, .{}, &out);
    try out.print(",\"shape\":\"{s}\",\"descriptor_digest\":\"{x}\",\"metadata\":[", .{ @tagName(self.shape), &self.descriptor_digest });
    for (self.metadata, 0..) |entry, index| {
        if (index != 0) try out.writeByte(',');
        try out.writeAll("{\"name\":");
        try std.json.Stringify.value(entry.name, .{}, &out);
        try out.writeAll(",\"value\":{");
        switch (entry.value) {
            .literal => |bytes| try out.print("\"literal_hex\":\"{x}\"", .{bytes}),
            .secret => |secret| {
                try out.writeAll("\"secret\":");
                try std.json.Stringify.value(secret, .{}, &out);
            },
        }
        try out.writeAll("}}");
    }
    try out.writeAll("]}");
    return out.buffered();
}

const Wire = struct {
    version: u32,
    method: []const u8,
    shape: grpc.Shape,
    descriptor_digest: []const u8,
    metadata: []const struct {
        name: []const u8,
        value: union(enum) { literal_hex: []const u8, secret: Secret },
    },
};

pub const Owned = struct {
    arena: std.heap.ArenaAllocator,
    request: Self,
    pub fn deinit(self: *Owned) void {
        self.arena.deinit();
    }
};

pub fn parse(gpa: std.mem.Allocator, bytes: []const u8) !Owned {
    if (bytes.len == 0 or bytes.len > maximum_bytes) return error.InvalidGrpcRequest;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const wire = std.json.parseFromSliceLeaky(Wire, a, bytes, .{ .allocate = .alloc_always }) catch |err| {
        if (err == error.OutOfMemory) return err;
        return error.InvalidGrpcRequest;
    };
    if (wire.version != 1 or wire.descriptor_digest.len != 64) return error.InvalidGrpcRequest;
    if (wire.metadata.len > 64) return error.InvalidGrpcMetadata;
    var request: Self = .{ .method = wire.method, .shape = wire.shape, .descriptor_digest = undefined };
    _ = std.fmt.hexToBytes(&request.descriptor_digest, wire.descriptor_digest) catch return error.InvalidGrpcRequest;
    const entries = try a.alloc(Entry, wire.metadata.len);
    for (entries, wire.metadata) |*entry, field| {
        entry.* = .{
            .name = field.name,
            .value = switch (field.value) {
                .secret => |secret| .{ .secret = secret },
                .literal_hex => |hex| blk: {
                    if (hex.len % 2 != 0) return error.InvalidGrpcMetadata;
                    const literal = try a.alloc(u8, hex.len / 2);
                    _ = std.fmt.hexToBytes(literal, hex) catch return error.InvalidGrpcMetadata;
                    break :blk .{ .literal = literal };
                },
            },
        };
    }
    request.metadata = entries;
    try request.validate();
    var canonical: [maximum_bytes]u8 = undefined;
    const encoded = try request.provenance(&canonical);
    if (!std.mem.eql(u8, bytes, encoded)) return error.NonCanonicalGrpcRequest;
    return .{ .arena = arena, .request = request };
}

pub fn render(
    self: Self,
    messages: []const []const u8,
    fields: []grpc.Entry,
    resolver: ?Resolver,
    limits: grpc.Limits,
) !grpc.Request {
    try self.validate();
    if (fields.len < self.metadata.len) return error.GrpcMetadataCapacity;
    for (self.metadata, 0..) |field, index| {
        fields[index] = .{
            .name = field.name,
            .value = switch (field.value) {
                .literal => |bytes| bytes,
                .secret => |secret| if (resolver) |res| try res.resolve(res.context, secret) else return error.GrpcSecretUnresolved,
            },
        };
    }
    const result: grpc.Request = .{
        .method = self.method,
        .shape = self.shape,
        .messages = messages,
        .metadata = fields[0..self.metadata.len],
    };
    try result.validate(limits);
    return result;
}
