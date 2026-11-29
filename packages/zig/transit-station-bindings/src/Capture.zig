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
pub const FailureEvidence = struct {
    declaration: host.Value([32]u8),
    proposal: host.Value([32]u8),
    input: host.Value(c.protocol.StreamQueue.RecordIdentity),
    diagnostic: c.protocol.Diagnostic,

    pub fn from(a: std.mem.Allocator, capture: Owner, failure: Owner.PreparationFailure) !FailureEvidence {
        return .{
            .declaration = try host.foreign([32]u8, a, failure.declaration),
            .proposal = try host.foreign([32]u8, a, failure.proposal),
            .input = try host.foreign(c.protocol.StreamQueue.RecordIdentity, a, failure.input),
            .diagnostic = try failure.diagnostic(capture),
        };
    }
};
const Prepare = struct {
    capture: Declaration,
    ordinal: u32,
    trust_digest: ?host.Value([32]u8),
    request: union(enum) {
        http: struct { route: host.Value(http.Route), metadata: Binary, body: Binary },
        grpc: struct { route: host.Value(grpc.Route), metadata: Binary, batch: Binary },
    },
};
const Followup = struct {
    parent: Declaration,
    reason: http.http.Policy.Reason,
    // HTTP may select a different declared target. An RPC retry uses the
    // identical route for both attempts.
    parent_http_route: ?host.Value(http.Route),
    first: Prepare,
};
pub const Action = union(enum) {
    create: Declaration,
    attempts: struct { capture: Declaration, limit: u32 },
    prepare: Prepare,
    preparation_failure: Declaration,
    followup: Followup,
    abandon: Declaration,
    retire: Declaration,
};
pub const Result = union(enum) {
    done,
    lineage: host.Value(Owner.Lineage),
    preparation_failure: ?FailureEvidence,
    prepared: struct { declaration: host.Value([32]u8), ordinal: u32, last: bool },
};

pub fn apply(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, action: Action) !Result {
    const a = arena.allocator();
    const capture = try host.native(Owner, a, switch (action) {
        inline .create, .abandon, .retire, .preparation_failure => |v| v,
        inline .prepare, .attempts => |v| v.capture,
        .followup => |v| v.first.capture,
    });
    try capture.validate();
    switch (action) {
        .preparation_failure => return readFailure(capture, arena, client),
        .create => try capture.create(arena, client),
        .attempts => |v| try capture.configureAttempts(arena, client, v.limit),
        .abandon => try capture.abandon(arena, client),
        .retire => try capture.retire(arena, client),
        .prepare, .followup => {
            const v = if (action == .prepare) action.prepare else action.followup.first;
            const selected = if (action == .followup) action.followup else null;
            if (selected != null and v.ordinal != 0) return error.InvalidExchangeLineage;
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
                    if (selected) |child| {
                        const parent = try host.native(Owner, a, child.parent);
                        const before = try host.native(http.Route, a, child.parent_http_route orelse return error.InvalidHttpEndpoint);
                        if (before.endpoint.ca_file != null) return error.InvalidHttpEndpoint;
                        const lineage = try http.followup(arena, client, parent, capture, child.reason, before, route, trust, request, body);
                        return .{ .lineage = try host.foreign(Owner.Lineage, a, lineage) };
                    }
                    break :blk http.prepareDeclaredMember(arena, client, capture, route, trust, request, body, v.ordinal) catch |err| {
                        if (err == error.ExchangePreparationRefused) return readFailure(capture, arena, client);
                        return err;
                    };
                },
                .grpc => |req| blk: {
                    const route = try host.native(grpc.Route, a, req.route);
                    if (route.endpoint.ca_file != null) return error.InvalidGrpcEndpoint;
                    const metadata = try req.metadata.decode(a, grpc.rpc.Request.maximum_bytes);
                    var request = try grpc.rpc.Request.parse(a, metadata);
                    defer request.deinit();
                    const batch = try req.batch.decode(a, grpc.rpc.Batch.maximum_bytes);
                    if (selected) |child| {
                        if (child.parent_http_route != null) return error.InvalidGrpcEndpoint;
                        const parent = try host.native(Owner, a, child.parent);
                        const lineage = try grpc.followup(arena, client, parent, capture, child.reason, route, trust, request.request, batch);
                        return .{ .lineage = try host.foreign(Owner.Lineage, a, lineage) };
                    }
                    break :blk grpc.prepareDeclaredMember(arena, client, capture, route, trust, request.request, batch, v.ordinal) catch |err| {
                        if (err == error.ExchangePreparationRefused) return readFailure(capture, arena, client);
                        return err;
                    };
                },
            };
            return .{ .prepared = .{ .declaration = try host.foreign([32]u8, a, try capture.digest()), .ordinal = v.ordinal, .last = last } };
        },
    }
    return .done;
}

fn readFailure(capture: Owner, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !Result {
    const failure = try capture.preparationFailure(arena, client);
    return .{ .preparation_failure = if (failure) |original| try FailureEvidence.from(arena.allocator(), capture, original) else null };
}
