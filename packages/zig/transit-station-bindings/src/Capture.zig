//! Signed preparation of an original HTTP or gRPC Exchange before the actor
//! freezes its request in a turn. Preparation never contacts the external peer.
const std = @import("std");
const http = @import("transactional_http_internal");
const grpc = @import("transactional_grpc_internal");
pub const Owner = grpc.Capture;
const c = Owner.catalog;
const host = c.DirectHostValues;
const Binary = c.DirectTableProtocol.Binary;

pub const Declaration = host.Value(Owner);
const Prepare = struct {
    capture: Declaration,
    ordinal: u32,
    trust_digest: ?host.Value([32]u8),
    request: union(enum) {
        http: struct { route: host.Value(http.Route), metadata: Binary, body: Binary },
        grpc: struct { route: host.Value(grpc.Route), metadata: Binary, batch: Binary },
    },
};
pub const Action = union(enum) { create: Declaration, prepare: Prepare, abandon: Declaration, retire: Declaration };
pub const Result = union(enum) {
    done,
    prepared: struct { declaration: host.Value([32]u8), ordinal: u32, last: bool },
};

pub fn apply(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, action: Action) !Result {
    const a = arena.allocator();
    const capture = try host.native(Owner, a, switch (action) {
        inline .create, .abandon, .retire => |v| v,
        .prepare => |v| v.capture,
    });
    try capture.validate();
    switch (action) {
        .create => try capture.create(arena, client),
        .abandon => try capture.abandon(arena, client),
        .retire => try capture.retire(arena, client),
        .prepare => |v| {
            const trust = try host.native(?[32]u8, a, v.trust_digest);
            const last = switch (v.request) {
                .http => |req| blk: {
                    const route = try host.native(http.Route, a, req.route);
                    if (route.endpoint.ca_file != null) return error.InvalidHttpEndpoint;
                    const metadata = try req.metadata.decode(a, http.http.Request.maximum_head_bytes);
                    const request = (try c.protocol.Json.parseFromSliceOwned(http.http.Request, a, metadata)).value;
                    var canonical: [http.http.Request.maximum_head_bytes]u8 = undefined;
                    var writer: std.Io.Writer = .fixed(&canonical);
                    try request.provenance(&writer);
                    if (!std.mem.eql(u8, metadata, writer.buffered())) return error.InvalidHttpRequest;
                    const body = try req.body.decode(a, http.http.RequestRecord.maximum_body_bytes);
                    break :blk try http.prepareDeclaredMember(arena, client, capture, route, trust, request, body, v.ordinal);
                },
                .grpc => |req| blk: {
                    const route = try host.native(grpc.Route, a, req.route);
                    if (route.endpoint.ca_file != null) return error.InvalidGrpcEndpoint;
                    const metadata = try req.metadata.decode(a, grpc.rpc.Request.maximum_bytes);
                    var request = try grpc.rpc.Request.parse(a, metadata);
                    defer request.deinit();
                    const batch = try req.batch.decode(a, grpc.rpc.Batch.maximum_bytes);
                    break :blk try grpc.prepareDeclaredMember(arena, client, capture, route, trust, request.request, batch, v.ordinal);
                },
            };
            return .{ .prepared = .{ .declaration = try host.foreign([32]u8, a, try capture.digest()), .ordinal = v.ordinal, .last = last } };
        },
    }
    return .done;
}
