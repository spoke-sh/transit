//! Private transactional gRPC connector adapter over transit_exchange_storage,
//! station_transaction_internal and neutral transit_grpc.
const std = @import("std");

pub const grpc = @import("transit_grpc");
pub const storage = @import("transit_exchange_storage");
pub const station = @import("station_transaction_internal");
pub const Shape = grpc.Shape;

pub const protocol_format: u32 = 2;
pub const Kind = enum(u32) {
    request_metadata = 1,
    request_batch = 2,
    endpoint_policy = 3,
    initial_metadata = 4,
    response_message = 5,
    response_body = 6,
    half_close = 7,
    trailers = 8,
    timing = 9,
    omission = 10,
    completion = 11,
};

pub const Message = struct {
    pub const magic = "GRM1";
    index: u32,
    length: u32,
    digest: [32]u8,
    pub fn validate(self: Message) !void {
        if (self.index >= 64 or self.length > 16384) return error.InvalidGrpcCapture;
    }
};

pub const HalfClose = struct {
    pub const magic = "GRS1";
    messages: u32,
    wire_bytes: u32,
    pub fn validate(self: HalfClose) !void {
        if (self.messages > 64 or self.wire_bytes > 65536 or self.wire_bytes < self.messages * 5)
            return error.InvalidGrpcCapture;
    }
};

pub const Timing = struct {
    pub const magic = "GRT1";
    started_ms: u64,
    elapsed_ns: u64,
    pub fn validate(self: Timing) !void {
        if (self.started_ms == 0) return error.InvalidGrpcCapture;
    }
};

pub const Omission = struct {
    pub const magic = "GRO1";
    response_fields: u32,
    request_secrets: u32,
    pub fn validate(self: Omission) !void {
        if (self.response_fields > 128 or self.request_secrets > 64) return error.InvalidGrpcCapture;
    }
};

pub const Completion = struct {
    pub const magic = "GRC1";
    status: u32,
    sent_messages: u32,
    received_messages: u32,
    sent_bytes: u32,
    received_bytes: u32,
    half_closed: enum(u8) { no = 0, yes = 1 },
    pub fn validate(self: Completion) !void {
        if (self.status > 16 or
            self.sent_messages > 64 or
            self.received_messages > 64 or
            self.sent_bytes > 65536 or
            self.received_bytes > 262144 or
            self.sent_bytes < self.sent_messages * 5 or
            self.received_bytes < self.received_messages * 5)
            return error.InvalidGrpcCapture;
    }
    /// Exchange reserves zero for incomplete capture; RPC OK is status zero.
    pub fn terminalCode(self: Completion) !u32 {
        try self.validate();
        return self.status + 1;
    }
};

pub const codec = @import("codec.zig");
pub const Request = @import("Request.zig");
pub const Batch = @import("Batch.zig");
pub const Metadata = @import("Metadata.zig");
pub const Policy = @import("Policy.zig");
pub const Intent = @import("Intent.zig");
pub const Capture = @import("Capture.zig");
pub const Replay = @import("Replay.zig");
pub const Executor = @import("Executor.zig");

test {
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(codec);
    std.testing.refAllDecls(Request);
    std.testing.refAllDecls(Batch);
    std.testing.refAllDecls(Metadata);
    std.testing.refAllDecls(Policy);
    std.testing.refAllDecls(Intent);
    std.testing.refAllDecls(Capture);
    std.testing.refAllDecls(Replay);
    std.testing.refAllDecls(Executor);
}

test "transactional gRPC codec matches fixed GRM1 GRS1 GRT1 GRO1 GRC1 wire vectors" {
    const t = std.testing;
    const digest = storage.records.digest("hello");
    const msg = try codec.encode(Message{ .index = 0, .length = 5, .digest = digest });
    try t.expectEqual(@as(usize, 44), msg.len);
    try t.expectEqualSlices(u8, "GRM1\x00\x00\x00\x00\x05\x00\x00\x00", msg.slice()[0..12]);
    try t.expectEqual(@as(u32, 5), (try codec.decode(Message, msg)).length);

    const half = try codec.encode(HalfClose{ .messages = 2, .wire_bytes = 15 });
    try t.expectEqualSlices(u8, "GRS1\x02\x00\x00\x00\x0f\x00\x00\x00", half.slice());

    const timing = try codec.encode(Timing{ .started_ms = 9, .elapsed_ns = 25 });
    try t.expectEqualSlices(u8, "GRT1\x09\x00\x00\x00\x00\x00\x00\x00\x19\x00\x00\x00\x00\x00\x00\x00", timing.slice());

    const omission = try codec.encode(Omission{ .response_fields = 1, .request_secrets = 1 });
    try t.expectEqualSlices(u8, "GRO1\x01\x00\x00\x00\x01\x00\x00\x00", omission.slice());

    const comp: Completion = .{
        .status = 0,
        .sent_messages = 1,
        .received_messages = 1,
        .sent_bytes = 10,
        .received_bytes = 10,
        .half_closed = .yes,
    };
    const encoded_comp = try codec.encode(comp);
    try t.expectEqual(@as(usize, 25), encoded_comp.len);
    try t.expectEqual(@as(u32, 1), try (try codec.decode(Completion, encoded_comp)).terminalCode());
}

test "transactional gRPC replay validator checks all shapes, redaction policy and explicit retry followup" {
    const t = std.testing;
    const p = storage.data.catalog.protocol;
    const desc_digest = storage.records.digest("peer.pb");
    const req: Request = .{
        .method = "/test.Peer/Bidi",
        .shape = .bidi,
        .descriptor_digest = desc_digest,
        .metadata = &.{
            .{ .name = "authorization", .value = .{ .secret = .{ .binding = "api", .version = 1 } } },
            .{ .name = "idempotency-key", .value = .{ .literal = "op-1" } },
            .{ .name = "x-blob-bin", .value = .{ .literal = "\x00\xff" } },
        },
    };
    var meta_buf: [Request.maximum_bytes]u8 = undefined;
    const meta_bytes = try req.provenance(&meta_buf);
    var batch_buf: [Batch.maximum_bytes]u8 = undefined;
    const batch_bytes = try Batch.encode(&.{ "", "ping" }, .bidi, .{}, &batch_buf);
    const trust = storage.records.digest("ca");
    const policy: Policy.Prepared = .{
        .definition = p.Growth.current_definition,
        .version = 1,
        .endpoint_revision = 1,
        .host = "localhost",
        .address = "127.0.0.1",
        .port = 8443,
        .tls = true,
        .timeout_ms = 10000,
        .limits = .{},
        .response_metadata = &.{"x-blob-bin"},
        .credentials = &.{.{ .binding = "api", .version = 1, .metadata = "authorization" }},
        .trust_digest = trust,
        .method = req.method,
        .shape = .bidi,
        .descriptor_digest = desc_digest,
        .metadata_digest = storage.records.digest(meta_bytes),
        .batch_digest = storage.records.digest(batch_bytes),
        .retry_policy = .{ .id = 7, .revision = 1, .key_metadata = "idempotency-key" },
    };
    const policy_bytes = try policy.encodeAlloc(t.allocator);
    defer t.allocator.free(policy_bytes);

    // Explicit retry succeeds; non-retry reasons and changed policy reject.
    const ref = try Policy.followup(t.allocator, .retry, policy, policy, req, meta_bytes, batch_bytes);
    try t.expectEqual(@as(u64, 7), ref.id);
    try t.expectError(error.GrpcFollowupNotGranted, Policy.followup(t.allocator, .redirect, policy, policy, req, meta_bytes, batch_bytes));
    try t.expectError(error.GrpcFollowupNotGranted, Policy.followup(t.allocator, .cancel, policy, policy, req, meta_bytes, batch_bytes));
    var altered = policy;
    altered.timeout_ms = 5000;
    try t.expectError(error.GrpcFollowupChanged, Policy.followup(t.allocator, .retry, policy, altered, req, meta_bytes, batch_bytes));

    var init_buf: [Metadata.maximum_bytes]u8 = undefined;
    const init_block = try Metadata.capture(&.{
        .{ .name = ":status", .value = "200" },
        .{ .name = "content-type", .value = "application/grpc" },
        .{ .name = "x-blob-bin", .value = "AP8=" },
        .{ .name = "set-cookie", .value = "secret-cookie" },
    }, &.{"x-blob-bin"}, false, &init_buf);
    try t.expectEqual(@as(u32, 1), init_block.omitted);

    var trail_buf: [Metadata.maximum_bytes]u8 = undefined;
    const trail_block = try Metadata.capture(&.{
        .{ .name = "grpc-status", .value = "0" },
    }, &.{"x-blob-bin"}, true, &trail_buf);

    const empty_msg = try codec.encode(Message{ .index = 0, .length = 0, .digest = storage.records.digest("") });
    const second_msg = try codec.encode(Message{ .index = 1, .length = 4, .digest = storage.records.digest("pong") });
    const half = try codec.encode(HalfClose{ .messages = 2, .wire_bytes = 14 });
    const timing = try codec.encode(Timing{ .started_ms = 100, .elapsed_ns = 500 });
    const omission = try codec.encode(Omission{ .response_fields = init_block.omitted, .request_secrets = 1 });
    const comp = try codec.encode(Completion{
        .status = 0,
        .sent_messages = 2,
        .received_messages = 2,
        .sent_bytes = 14,
        .received_bytes = 14,
        .half_closed = .yes,
    });

    var captured: Replay.Validator = .{ .terminal_code = 1, .policy = .captured };
    try captured.push(.request_metadata, meta_bytes);
    try captured.push(.request_batch, batch_bytes);
    try captured.push(.endpoint_policy, policy_bytes);
    try captured.push(.initial_metadata, init_block.bytes);
    try captured.push(.response_message, empty_msg.slice());
    try captured.push(.half_close, half.slice());
    try captured.push(.response_message, second_msg.slice());
    try captured.push(.response_body, "pong");
    try captured.push(.trailers, trail_block.bytes);
    try captured.push(.timing, timing.slice());
    try captured.push(.omission, omission.slice());
    try captured.push(.completion, comp.slice());
    const summary = try captured.finish();
    try t.expectEqual(@as(u32, 0), summary.completion.status);
    try t.expectEqualDeep(storage.records.digest("pong"), summary.messages_sha256);

    var strict: Replay.Validator = .{ .terminal_code = 1, .policy = .require_unredacted };
    try strict.push(.request_metadata, meta_bytes);
    try strict.push(.request_batch, batch_bytes);
    try strict.push(.endpoint_policy, policy_bytes);
    try strict.push(.initial_metadata, init_block.bytes);
    try strict.push(.response_message, empty_msg.slice());
    try strict.push(.half_close, half.slice());
    try strict.push(.response_message, second_msg.slice());
    try strict.push(.response_body, "pong");
    try strict.push(.trailers, trail_block.bytes);
    try strict.push(.timing, timing.slice());
    try t.expectError(error.GrpcReplayGap, strict.push(.omission, omission.slice()));
}

test "persisted transactional gRPC records reject missing or foreign compatibility definitions" {
    const t = std.testing;
    const p = storage.data.catalog.protocol;
    const scope: p.DataLifecycle.Scope = .{ .realm = 1, .resource = 2, .catalog = 3 };
    const cap: p.DataLifecycle.Operation = .{ .scope = scope, .principal = 4, .operation = 500 };
    const fail_rec: Intent.FailureRecord = .{
        .definition = p.Growth.current_definition,
        .capture = cap,
        .reason = .not_dispatched,
        .code = "GrpcEndpointChanged",
    };
    const encoded = try p.Json.valueAlloc(t.allocator, fail_rec);
    defer t.allocator.free(encoded);
    const comma = std.mem.indexOfScalar(u8, encoded, ',').?;
    const missing = try std.mem.concat(t.allocator, u8, &.{ "{", encoded[comma + 1 ..] });
    defer t.allocator.free(missing);
    try t.expectError(error.MissingField, p.Json.parseFromSliceOwned(Intent.FailureRecord, t.allocator, missing));

    const foreign = try std.mem.replaceOwned(u8, t.allocator, encoded, @tagName(p.Growth.current_definition), "foreign");
    defer t.allocator.free(foreign);
    try t.expectError(error.InvalidJsonShape, p.Json.parseFromSliceOwned(Intent.FailureRecord, t.allocator, foreign));
}
