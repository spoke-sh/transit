//! Immutable transactional SOURCE import identity (`SHT1`), saved before
//! acquiring a `.consumer` StreamRead hold on `transit_exchange_storage`.
const std = @import("std");
const root = @import("../transactional.zig");
const c = root.data.catalog;
const p = c.protocol;
const d = p.DataLifecycle;
const r = root.storage.records;

const Self = @This();

pub const format: u32 = 0x53485431; // SHT1, transactional SOURCE HTTP handoff input.
pub const max_bytes = 32 * 1024;
pub const max_transcript_bytes: u64 = 8 * 1024 * 1024;
pub const max_transcript_chunks: u64 = 65536;
pub const max_body_bytes: u64 = 4 * 1024 * 1024;

pub const OriginSpec = struct {
    original: r.Original,
    request_seal: r.Seal,
    response_seal: r.Seal,
    http_status: u16,
    token: d.Operation,
    holder: u64,
    from: u64,
    cut: p.StreamQueue.Cut,
    hold_base: u64,
    read_base: u64,
};

definition: p.Growth.Definition,
key: c.DirectClientToken.Key,
namespace: u64,
operation: d.Operation,
source: p.Source.Definition,
poll: p.Source.Poll,
attempt: d.Operation,
verifier: d.Definition,
observed_at_ms: u64,
origin: OriginSpec,
candidate: struct {
    key: c.DirectClientToken.Key,
    budget: c.DirectClientToken.Budget,
    limits: c.DirectSourceCapture.Limits,
},
publication: struct {
    key: c.DirectClientToken.Key,
    begin: d.Operation,
    append: d.Operation,
    settlement: d.Operation,
    limits: p.Transaction.Limits,
    budget: c.DirectClientToken.Budget,
},
budget: c.DirectClientToken.Budget,
work: struct {
    bytes: u64,
    parts: u64,
},

pub fn totalBytes(self: Self) !u64 {
    return std.math.add(u64, self.origin.request_seal.coverage.bytes, self.origin.response_seal.coverage.bytes);
}

pub fn totalChunks(self: Self) !u64 {
    return std.math.add(u64, self.origin.request_seal.coverage.chunks, self.origin.response_seal.coverage.chunks);
}

pub fn passParts(self: Self) !u64 {
    return std.math.add(u64, try self.totalChunks(), 2);
}

pub fn validate(self: Self) !void {
    if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    try self.key.validate();
    try self.key.connection.owner(self.operation);
    try self.key.connection.owner(self.poll.operation);
    try self.source.validate();
    try self.poll.validate();
    try self.attempt.validate();
    try self.verifier.validate();
    try self.origin.original.validate();
    try self.origin.request_seal.validate();
    try self.origin.response_seal.validate();
    try self.origin.token.validate();
    try self.origin.cut.validate();
    try self.budget.validate();
    try self.candidate.budget.validate();
    try self.candidate.limits.validate();
    try self.publication.budget.validate();
    try self.publication.limits.validate();

    if (!std.meta.eql(self.attempt.scope, self.poll.operation.scope) or
        !std.meta.eql(self.origin.token.scope, self.origin.original.capture.scope) or
        !std.meta.eql(self.origin.request_seal.capture, self.origin.original.capture) or
        !std.meta.eql(self.origin.response_seal.capture, self.origin.original.capture) or
        self.origin.request_seal.direction != .request or
        self.origin.response_seal.direction != .response)
        return error.InvalidSourceHandoff;

    const bytes = self.totalBytes() catch return error.InvalidSourceHandoff;
    const chunks = self.totalChunks() catch return error.InvalidSourceHandoff;
    const parts = self.passParts() catch return error.InvalidSourceHandoff;

    if (self.namespace == 0 or self.origin.holder == 0 or
        self.origin.hold_base == 0 or self.origin.read_base == 0 or
        self.origin.http_status < 100 or self.origin.http_status > 599 or self.origin.http_status == 101 or
        self.origin.cut.next <= self.origin.from or
        self.origin.original.protocol != root.http.protocol_format or
        self.origin.request_seal.coverage.chunks == 0 or
        self.origin.response_seal.coverage.chunks == 0 or
        bytes > max_transcript_bytes or chunks > max_transcript_chunks or
        self.source.http.response_max_bytes > max_body_bytes or
        self.poll.state != .captured or
        !std.meta.eql(self.poll.source, self.source.interpretation) or
        self.observed_at_ms < self.poll.due_ms or
        self.work.bytes < 2 * bytes or self.work.parts < 2 * parts)
        return error.InvalidSourceHandoff;

    const keys = [_]c.DirectClientToken.Key{ self.key, self.candidate.key, self.publication.key };
    for (keys, 0..) |key, i| {
        try key.validate();
        if (!std.meta.eql(key.scope(), self.key.scope())) return error.InvalidSourceHandoff;
        for (keys[0..i]) |previous| {
            if (std.mem.eql(u8, &try key.digest(), &try previous.digest())) return error.InvalidSourceHandoff;
        }
    }

    const operations = [_]d.Operation{
        self.operation,
        self.poll.operation,
        self.publication.begin,
        self.publication.append,
        self.publication.settlement,
    };
    for (operations, 0..) |operation, i| {
        try self.key.connection.owner(operation);
        for (operations[0..i]) |previous| {
            if (std.meta.eql(operation, previous)) return error.InvalidSourceHandoff;
        }
    }
}

pub fn encode(self: Self, allocator: std.mem.Allocator) ![]u8 {
    try self.validate();
    return p.Json.valueAllocBounded(allocator, self, max_bytes);
}

pub fn load(allocator: std.mem.Allocator, bytes: []const u8) !std.json.Parsed(Self) {
    if (bytes.len == 0 or bytes.len > max_bytes) return error.InvalidSourceHandoff;
    const parsed = try p.Json.parseFromSlice(Self, allocator, bytes);
    errdefer parsed.deinit();
    const canonical = try parsed.value.encode(allocator);
    defer allocator.free(canonical);
    if (!std.mem.eql(u8, canonical, bytes)) return error.InvalidSourceHandoff;
    return parsed;
}

pub fn evidence(
    self: Self,
    allocator: std.mem.Allocator,
    completion: root.http.http.Completion,
    body: p.SourceCapture.Body,
) !p.SourceCapture.Evidence {
    const exchange_json = try p.Json.valueAllocBounded(allocator, .{
        .definition = p.Growth.current_definition,
        .original = self.origin.original,
        .request_seal = self.origin.request_seal,
        .response_seal = self.origin.response_seal,
    }, max_bytes);
    defer allocator.free(exchange_json);
    const terminal = try root.http.codec.encode(completion);
    const result: p.SourceCapture.Evidence = .{
        .definition = p.Growth.current_definition,
        .poll = self.poll,
        .connection = self.source.connection,
        .destination = self.source.destination,
        .columns = self.source.columns,
        .attempt = self.attempt,
        .exchange = c.storage.LogBatch.content(exchange_json),
        .terminal = c.storage.LogBatch.content(terminal.slice()),
        .verifier = self.verifier,
        .observed_at_ms = self.observed_at_ms,
        .http_status = completion.status,
        .body = body,
    };
    try result.requireSource(self.source);
    return result;
}

pub fn descriptor(self: Self, evidence_value: p.SourceCapture.Evidence) !c.DirectSourceCapture.Descriptor {
    try evidence_value.requireSource(self.source);
    const result: c.DirectSourceCapture.Descriptor = .{
        .key = self.candidate.key,
        .operation = self.poll.operation,
        .namespace = self.namespace,
        .evidence = evidence_value,
        .budget = self.candidate.budget,
        .limits = self.candidate.limits,
    };
    try result.validate();
    return result;
}

pub fn plan(self: Self, manifest: d.Content) !c.DirectSourcePublication {
    const result: c.DirectSourcePublication = .{
        .definition = p.Growth.current_definition,
        .candidate = self.candidate.key,
        .key = self.publication.key,
        .reference = .{
            .definition = p.Growth.current_definition,
            .candidate = try self.candidate.key.digest(),
            .destination = self.source.destination,
            .manifest = manifest,
        },
        .namespace = self.namespace,
        .operation = self.publication.begin,
        .append = self.publication.append,
        .settlement = self.publication.settlement,
        .limits = self.publication.limits,
        .budget = self.publication.budget,
    };
    try result.validate();
    return result;
}
