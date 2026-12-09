//! Outbound Arrow Flight call preparation and bounded replay over the
//! transactional gRPC capture boundary (`transit_station_grpc_transactional`).
//! No sockets, credentials, retries or independent persistence live here.
const std = @import("std");
pub const flight = @import("transit_flight");
pub const rpc = @import("transit_station_grpc_transactional");
pub const Replay = @import("Replay.zig");

const c = rpc.storage.data.catalog;
const d = c.protocol.DataLifecycle;
const r = rpc.storage.records;

pub const PrepareCallOptions = struct {
    client: c.DirectTableClient,
    io: std.Io,
    account: [32]u8,
    namespace: u64,
    base: u64,
    stream: c.DirectLog.Definition,
    staging: d.Definition,
    original: r.Original,
    endpoint_revision: u64,
    endpoint: rpc.grpc.Endpoint,
    response_metadata: []const []const u8 = &.{},
    credentials: []const rpc.Intent.Credential = &.{},
    retry_policy: ?rpc.Policy.Retry = null,
    reconcile_before_ms: u64,
    followup: ?rpc.Capture.FollowupOptions = null,
};

pub const Call = struct {
    request: rpc.Request,
    /// Borrows the caller's fixed output buffer until prepareRequest seals capture.
    message: []const u8,

    pub fn prepareRequest(self: Call, allocator: std.mem.Allocator, opts: PrepareCallOptions) !rpc.Intent.PreparedDraft {
        return rpc.Capture.prepareRequest(allocator, .{
            .client = opts.client,
            .io = opts.io,
            .account = opts.account,
            .namespace = opts.namespace,
            .base = opts.base,
            .stream = opts.stream,
            .staging = opts.staging,
            .original = opts.original,
            .endpoint_revision = opts.endpoint_revision,
            .endpoint = opts.endpoint,
            .response_metadata = opts.response_metadata,
            .credentials = opts.credentials,
            .retry_policy = opts.retry_policy,
            .request = self.request,
            .messages = &.{self.message},
            .reconcile_before_ms = opts.reconcile_before_ms,
            .followup = opts.followup,
        });
    }
};

fn encoded(
    descriptor: *const rpc.grpc.Descriptor,
    comptime name: []const u8,
    value: anytype,
    metadata: []const rpc.Request.Entry,
    output: []u8,
) !Call {
    const method = try descriptor.method(flight.method_prefix ++ name);
    const expected: rpc.Shape = if (std.mem.eql(u8, name, "DoGet")) .server_streaming else .unary;
    if (method.shape != expected) return error.InvalidFlightDescriptor;
    const request: rpc.Request = .{
        .method = method.path,
        .shape = method.shape,
        .descriptor_digest = method.descriptor_digest,
        .metadata = metadata,
    };
    try request.validate();
    const size = try flight.grpc.protobuf.encodeInto(output[0..@min(output.len, 16384)], value, .{});
    return .{ .request = request, .message = output[0..size] };
}

pub fn get(
    descriptor: *const rpc.grpc.Descriptor,
    ticket: []const u8,
    metadata: []const rpc.Request.Entry,
    output: []u8,
) !Call {
    if (ticket.len == 0 or ticket.len > 8192) return error.InvalidFlightTicket;
    return encoded(descriptor, "DoGet", flight.Wire.Ticket{ .ticket = ticket }, metadata, output);
}

pub fn info(
    descriptor: *const rpc.grpc.Descriptor,
    command: flight.Wire.FlightDescriptor,
    metadata: []const rpc.Request.Entry,
    output: []u8,
) !Call {
    return encoded(descriptor, "GetFlightInfo", command, metadata, output);
}

pub fn schema(
    descriptor: *const rpc.grpc.Descriptor,
    command: flight.Wire.FlightDescriptor,
    metadata: []const rpc.Request.Entry,
    output: []u8,
) !Call {
    return encoded(descriptor, "GetSchema", command, metadata, output);
}

test "transactional Flight call helper validates DoGet, GetFlightInfo and GetSchema shapes" {
    const t = std.testing;
    const pb = flight.grpc.protobuf;
    const MethodProto = struct {
        name: []const u8 = "",
        input_type: []const u8 = "",
        output_type: []const u8 = "",
        client_streaming: bool = false,
        server_streaming: bool = false,
        pub const pb_fields = .{
            .name = pb.Field{ .number = 1, .kind = .string },
            .input_type = pb.Field{ .number = 2, .kind = .string },
            .output_type = pb.Field{ .number = 3, .kind = .string },
            .client_streaming = pb.Field{ .number = 5, .kind = .bool },
            .server_streaming = pb.Field{ .number = 6, .kind = .bool },
        };
    };
    const ServiceProto = struct {
        name: []const u8 = "",
        method: []const MethodProto = &.{},
        pub const pb_fields = .{
            .name = pb.Field{ .number = 1, .kind = .string },
            .method = pb.Field{ .number = 2, .kind = .message },
        };
    };
    const MessageProto = struct {
        name: []const u8 = "",
        pub const pb_fields = .{ .name = pb.Field{ .number = 1, .kind = .string } };
    };
    const FileProto = struct {
        name: []const u8 = "",
        package: []const u8 = "",
        message: []const MessageProto = &.{},
        service: []const ServiceProto = &.{},
        pub const pb_fields = .{
            .name = pb.Field{ .number = 1, .kind = .string },
            .package = pb.Field{ .number = 2, .kind = .string },
            .message = pb.Field{ .number = 4, .kind = .message },
            .service = pb.Field{ .number = 6, .kind = .message },
        };
    };
    const Set = struct {
        file: []const FileProto = &.{},
        pub const pb_fields = .{ .file = pb.Field{ .number = 1, .kind = .message } };
    };
    const raw = try pb.encodeAlloc(t.allocator, Set{
        .file = &.{.{
            .name = "Flight.proto",
            .package = "arrow.flight.protocol",
            .message = &.{
                .{ .name = "Ticket" },
                .{ .name = "FlightData" },
                .{ .name = "FlightDescriptor" },
                .{ .name = "FlightInfo" },
                .{ .name = "SchemaResult" },
            },
            .service = &.{.{
                .name = "FlightService",
                .method = &.{
                    .{ .name = "DoGet", .input_type = ".arrow.flight.protocol.Ticket", .output_type = ".arrow.flight.protocol.FlightData", .server_streaming = true },
                    .{ .name = "GetFlightInfo", .input_type = ".arrow.flight.protocol.FlightDescriptor", .output_type = ".arrow.flight.protocol.FlightInfo" },
                    .{ .name = "GetSchema", .input_type = ".arrow.flight.protocol.FlightDescriptor", .output_type = ".arrow.flight.protocol.SchemaResult" },
                },
            }},
        }},
    }, .{});
    defer t.allocator.free(raw);
    var descriptor = try rpc.grpc.Descriptor.parse(t.allocator, raw);
    defer descriptor.deinit();
    var out: [512]u8 = undefined;
    const do_get = try get(&descriptor, "ticket-1", &.{}, &out);
    try t.expectEqual(rpc.Shape.server_streaming, do_get.request.shape);
    try t.expect(do_get.message.len > 0);
    try t.expectError(error.InvalidFlightTicket, get(&descriptor, "", &.{}, &out));

    const get_info = try info(&descriptor, .{ .type = .CMD, .cmd = "q" }, &.{}, &out);
    try t.expectEqual(rpc.Shape.unary, get_info.request.shape);

    const get_schema = try schema(&descriptor, .{ .type = .CMD, .cmd = "q" }, &.{}, &out);
    try t.expectEqual(rpc.Shape.unary, get_schema.request.shape);
}

test {
    _ = Replay;
}
