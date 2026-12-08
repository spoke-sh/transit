//! Private transactional HTTP connector adapter over transit_exchange_storage,
//! station_transaction_internal and neutral transit_http.
const std = @import("std");

pub const http = @import("transit_http");
pub const storage = @import("transit_exchange_storage");
pub const station = @import("station_transaction_internal");

pub const protocol_format: u32 = 1;
pub const Kind = enum(u32) {
    request_template = 1,
    request_head = 2,
    request_body = 3,
    response_head = 4,
    response_body = 5,
    response_trailers = 6,
    timing = 7,
    omission = 8,
    completion = 9,
};

pub const codec = @import("codec.zig");
pub const Intent = @import("Intent.zig");
pub const Capture = @import("Capture.zig");
pub const Replay = @import("Replay.zig");
pub const Executor = @import("Executor.zig");

test {
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(codec);
    std.testing.refAllDecls(Intent);
    std.testing.refAllDecls(Capture);
    std.testing.refAllDecls(Replay);
    std.testing.refAllDecls(Executor);
}

test "transactional HTTP codec matches fixed HTT1 HTO1 HTC1 wire vectors" {
    const t = std.testing;
    const timing = try codec.encode(http.Timing{ .started_ms = 7, .elapsed_ns = 19 });
    const omission = try codec.encode(http.Omission{ .response_headers = 1, .request_secrets = 2 });
    const completion = try codec.encode(http.Completion{
        .status = 200,
        .request_bytes = 4,
        .response_bytes = 513,
        .heads = 2,
        .framing = .length,
    });
    try t.expectEqualSlices(u8, "HTT1\x07\x00\x00\x00\x00\x00\x00\x00\x13\x00\x00\x00\x00\x00\x00\x00", timing.slice());
    try t.expectEqualSlices(u8, "HTO1\x01\x00\x00\x00\x02\x00\x00\x00", omission.slice());
    try t.expectEqualSlices(u8, "HTC1\xc8\x00\x04\x00\x00\x00\x00\x00\x00\x00\x01\x02\x00\x00\x00\x00\x00\x00\x02\x02", completion.slice());
    try t.expectEqual(@as(u16, 200), (try codec.decode(http.Completion, completion)).status);
}

test "transactional HTTP replay validator enforces redaction policy and complete framing" {
    const t = std.testing;
    const tmpl = "{\"definition\":\"v1\",\"version\":1}";
    const req_head = "POST /items HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer {{secrets.api@1}}\r\nContent-Length: 4\r\n\r\n";
    const req_body = "ping";
    const resp_head = "HTTP/1.1 200 OK\r\nContent-Length: 4\r\nSet-Cookie: {{omitted}}\r\n\r\n";
    const resp_body = "pong";
    const timing = try codec.encode(http.Timing{ .started_ms = 100, .elapsed_ns = 500 });
    const omission = try codec.encode(http.Omission{ .response_headers = 1, .request_secrets = 1 });
    const completion = try codec.encode(http.Completion{
        .status = 200,
        .request_bytes = 4,
        .response_bytes = 4,
        .heads = 1,
        .framing = .length,
    });

    var captured: Replay.Validator = .{ .terminal_status = 200, .policy = .captured };
    try captured.push(.request_template, tmpl);
    try captured.push(.request_head, req_head);
    try captured.push(.request_body, req_body);
    try captured.push(.response_head, resp_head);
    try captured.push(.response_body, resp_body);
    try captured.push(.timing, timing.slice());
    try captured.push(.omission, omission.slice());
    try captured.push(.completion, completion.slice());
    const summary = try captured.finish();
    try t.expectEqual(@as(u16, 200), summary.completion.status);
    try t.expectEqual(@as(u64, 4), summary.response_body_bytes);
    try t.expectEqualDeep(storage.records.digest("pong"), summary.response_body_sha256);

    var strict: Replay.Validator = .{ .terminal_status = 200, .policy = .require_unredacted };
    try strict.push(.request_template, tmpl);
    try strict.push(.request_head, req_head);
    try strict.push(.request_body, req_body);
    try strict.push(.response_head, resp_head);
    try strict.push(.response_body, resp_body);
    try strict.push(.timing, timing.slice());
    try strict.push(.omission, omission.slice());
    try strict.push(.completion, completion.slice());
    try t.expectError(error.HttpReplayGap, strict.finish());
}

test "persisted transactional HTTP records require explicit compatibility definition" {
    const t = std.testing;
    const p = storage.data.catalog.protocol;
    const scope: p.DataLifecycle.Scope = .{ .realm = 1, .resource = 2, .catalog = 3 };
    const cap: p.DataLifecycle.Operation = .{ .scope = scope, .principal = 4, .operation = 500 };
    const fail_rec: Intent.FailureRecord = .{
        .definition = p.Growth.current_definition,
        .capture = cap,
        .reason = .not_dispatched,
        .code = "HttpEndpointChanged",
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
