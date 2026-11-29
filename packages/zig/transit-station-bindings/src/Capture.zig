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
        http: struct { route: host.Value(http.Route), template: host.Value(http.http.Request), body: Binary },
        grpc: struct { route: host.Value(grpc.Route), template: host.Value(grpc.rpc.Request), batch: Binary },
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
                    const request = try host.native(http.http.Request, a, req.template);
                    const body = try req.body.decode(a, http.http.RequestRecord.maximum_body_bytes);
                    break :blk try http.prepareDeclaredMember(arena, client, capture, route, trust, request, body, v.ordinal);
                },
                .grpc => |req| blk: {
                    const route = try host.native(grpc.Route, a, req.route);
                    if (route.endpoint.ca_file != null) return error.InvalidGrpcEndpoint;
                    const request = try host.native(grpc.rpc.Request, a, req.template);
                    const batch = try req.batch.decode(a, grpc.rpc.Batch.maximum_bytes);
                    break :blk try grpc.prepareDeclaredMember(arena, client, capture, route, trust, request, batch, v.ordinal);
                },
            };
            return .{ .prepared = .{ .declaration = try host.foreign([32]u8, a, try capture.digest()), .ordinal = v.ordinal, .last = last } };
        },
    }
    return .done;
}
