//! Network-free and secret-free transactional gRPC replay over
//! transit_exchange_storage.Reader, providing both bounded chunk streaming
//! (for outbound Flight and callers) and full-transcript summary validation.
const std = @import("std");
const root = @import("root.zig");
const grpc = root.grpc;
const x = root.storage;
const codec = root.codec;
const c = x.data.catalog;
const p = c.protocol;
const r = x.records;
const Store = x.Store;
const Reader = x.Reader;

pub const Policy = enum {
    captured,
    require_unredacted,
};

pub const Part = struct {
    kind: root.Kind,
    bytes: []const u8,
    complete: bool,
};

pub const Summary = struct {
    shape: grpc.Shape,
    timing: root.Timing,
    omission: root.Omission,
    completion: root.Completion,
    messages_sha256: [32]u8,
};

pub const Validator = struct {
    terminal_code: u32,
    policy: Policy = .captured,
    stage: enum { metadata, batch, endpoint, response, omission, completion, done } = .metadata,
    buffer: [root.Batch.maximum_bytes]u8 = undefined,
    used: usize = 0,
    shape: grpc.Shape = .unary,
    descriptor_digest: [32]u8 = undefined,
    request_secrets: u32 = 0,
    metadata_digest: [32]u8 = undefined,
    metadata_record: [root.Request.maximum_bytes]u8 = undefined,
    metadata_length: usize = 0,
    limits: grpc.Limits = .{},
    allowed_metadata: [64][32]u8 = undefined,
    allowed_count: usize = 0,
    batch_digest: [32]u8 = undefined,
    planned_count: u32 = 0,
    planned_prefix: [65]u32 = @splat(0),
    initial: bool = false,
    status: ?u32 = null,
    half_closed: bool = false,
    pending: ?root.Message = null,
    message_bytes: u32 = 0,
    hash: std.crypto.hash.sha2.Sha256 = undefined,
    all_messages_hash: std.crypto.hash.sha2.Sha256 = .init(.{}),
    received: u32 = 0,
    received_bytes: u32 = 0,
    timing: ?root.Timing = null,
    omission: ?root.Omission = null,
    completion: ?root.Completion = null,
    failed: bool = false,

    /// Push one complete transactional Exchange chunk (request_batch and
    /// response_body chunks are <= 4096 bytes; metadata/policy/control chunks
    /// are <= 8192 bytes).
    pub fn push(self: *Validator, kind: root.Kind, bytes: []const u8) !void {
        if (self.failed) return error.GrpcReplayFailed;
        errdefer self.failed = true;
        if (self.stage == .done) return error.InvalidGrpcCapture;
        if (bytes.len > (if (kind == .request_batch or kind == .response_body) @as(usize, 4096) else 8192))
            return error.InvalidGrpcCapture;

        if (self.stage == .batch and kind == .endpoint_policy) {
            if (self.used == 0) return error.GrpcReplayGap;
            const batch = try root.Batch.decode(self.buffer[0..self.used], self.shape, .{});
            self.batch_digest = r.digest(self.buffer[0..self.used]);
            self.planned_count = @intCast(batch.count);
            for (batch.messages(), 0..) |message, index| {
                self.planned_prefix[index + 1] = self.planned_prefix[index] + @as(u32, @intCast(message.len)) + 5;
            }
            self.used = 0;
            self.stage = .endpoint;
        }

        if (self.pending != null and kind != .response_body) return error.GrpcReplayGap;

        switch (kind) {
            .request_metadata => {
                if (self.stage != .metadata) return error.GrpcReplayGap;
                var memory: [131072]u8 = undefined;
                var arena: std.heap.FixedBufferAllocator = .init(&memory);
                var owned = try root.Request.parse(arena.allocator(), bytes);
                defer owned.deinit();
                self.metadata_length = bytes.len;
                @memcpy(self.metadata_record[0..bytes.len], bytes);
                self.metadata_digest = r.digest(bytes);
                self.shape = owned.request.shape;
                self.descriptor_digest = owned.request.descriptor_digest;
                for (owned.request.metadata) |field| {
                    if (field.value == .secret) self.request_secrets += 1;
                }
                self.used = 0;
                self.stage = .batch;
            },
            .request_batch => {
                if (self.stage != .batch or bytes.len == 0) return error.GrpcReplayGap;
                if (bytes.len > self.buffer.len - self.used) return error.InvalidGrpcCapture;
                @memcpy(self.buffer[self.used..][0..bytes.len], bytes);
                self.used += bytes.len;
            },
            .endpoint_policy => {
                if (self.stage != .endpoint or bytes.len == 0 or bytes.len > 8192) return error.GrpcReplayGap;
                var memory: [131072]u8 = undefined;
                var arena: std.heap.FixedBufferAllocator = .init(&memory);
                const policy_parsed = try root.Policy.parseOwned(arena.allocator(), bytes);
                const policy = policy_parsed.value;
                var request = try root.Request.parse(arena.allocator(), self.metadata_record[0..self.metadata_length]);
                defer request.deinit();
                // Validate request metadata and frozen digests without re-holding batch bytes.
                try policy.validate();
                if (!std.mem.eql(u8, policy.method, request.request.method) or
                    policy.shape != self.shape or
                    !std.mem.eql(u8, &policy.descriptor_digest, &self.descriptor_digest) or
                    !std.mem.eql(u8, &policy.metadata_digest, &self.metadata_digest) or
                    !std.mem.eql(u8, &policy.batch_digest, &self.batch_digest))
                    return error.GrpcReplayGap;
                self.limits = policy.limits;
                if (self.planned_count > self.limits.request_messages or self.planned_prefix[self.planned_count] > self.limits.request_bytes)
                    return error.GrpcReplayGap;
                for (0..self.planned_count) |index| {
                    if (self.planned_prefix[index + 1] - self.planned_prefix[index] - 5 > self.limits.message_bytes)
                        return error.GrpcReplayGap;
                }
                self.allowed_count = policy.response_metadata.len;
                for (policy.response_metadata, 0..) |name, index| {
                    std.crypto.hash.sha2.Sha256.hash(name, &self.allowed_metadata[index], .{});
                }
                self.stage = .response;
            },
            .initial_metadata => {
                if (self.stage != .response or self.initial) return error.GrpcReplayGap;
                self.status = (try self.checkMetadata(bytes, false)).status;
                self.initial = true;
            },
            .response_message => {
                if (self.stage != .response or !self.initial or self.status != null) return error.GrpcReplayGap;
                const header = try codec.decode(root.Message, try p.Value.init(bytes));
                if (header.index != self.received or self.received >= self.limits.response_messages or header.length > self.limits.message_bytes)
                    return error.GrpcReplayGap;
                self.pending = header;
                self.message_bytes = 0;
                self.hash = .init(.{});
                try self.maybeCompleteMessage();
            },
            .response_body => {
                if (self.stage != .response or bytes.len == 0) return error.GrpcReplayGap;
                const pending = self.pending orelse return error.GrpcReplayGap;
                if (bytes.len > pending.length - self.message_bytes) return error.GrpcReplayGap;
                self.hash.update(bytes);
                self.all_messages_hash.update(bytes);
                self.message_bytes += @intCast(bytes.len);
                try self.maybeCompleteMessage();
            },
            .half_close => {
                if (self.stage != .response or self.half_closed or self.status != null) return error.GrpcReplayGap;
                const half = try codec.decode(root.HalfClose, try p.Value.init(bytes));
                if (half.messages != self.planned_count or half.wire_bytes != self.planned_prefix[self.planned_count])
                    return error.GrpcReplayGap;
                self.half_closed = true;
            },
            .trailers => {
                if (self.stage != .response or !self.initial or self.status != null) return error.GrpcReplayGap;
                self.status = (try self.checkMetadata(bytes, true)).status;
            },
            .timing => {
                if (self.stage != .response or self.status == null) return error.GrpcReplayGap;
                self.timing = try codec.decode(root.Timing, try p.Value.init(bytes));
                self.stage = .omission;
            },
            .omission => {
                if (self.stage != .omission) return error.GrpcReplayGap;
                const om = try codec.decode(root.Omission, try p.Value.init(bytes));
                if (om.request_secrets != self.request_secrets or
                    (self.policy == .require_unredacted and (om.request_secrets != 0 or om.response_fields != 0)))
                    return error.GrpcReplayGap;
                self.omission = om;
                self.stage = .completion;
            },
            .completion => {
                if (self.stage != .completion) return error.GrpcReplayGap;
                const done = try codec.decode(root.Completion, try p.Value.init(bytes));
                if (done.status != self.status or
                    try done.terminalCode() != self.terminal_code or
                    done.received_messages != self.received or
                    done.received_bytes != self.received_bytes or
                    (done.half_closed == .yes) != self.half_closed or
                    done.sent_messages > self.planned_count)
                    return error.GrpcReplayGap;
                const prefix = self.planned_prefix[done.sent_messages];
                if (done.sent_bytes < prefix or
                    (done.sent_messages == self.planned_count and done.sent_bytes != prefix) or
                    (done.sent_messages < self.planned_count and done.sent_bytes >= self.planned_prefix[done.sent_messages + 1]))
                    return error.GrpcReplayGap;
                if (self.half_closed and done.sent_messages != self.planned_count) return error.GrpcReplayGap;
                if ((self.shape == .unary or self.shape == .client_streaming) and (self.received > 1 or (done.status == 0 and self.received != 1)))
                    return error.InvalidGrpcShape;
                self.completion = done;
                self.stage = .done;
            },
        }
    }

    fn maybeCompleteMessage(self: *Validator) !void {
        const header = self.pending.?;
        if (header.length != self.message_bytes) return;
        if (!std.mem.eql(u8, &self.hash.finalResult(), &header.digest)) return error.GrpcReplayGap;
        self.received += 1;
        self.received_bytes += header.length + 5;
        if (self.received_bytes > self.limits.response_bytes) return error.InvalidGrpcCapture;
        self.pending = null;
    }

    fn checkMetadata(self: *Validator, bytes: []const u8, trailers: bool) !root.Metadata.Block {
        if (bytes.len > self.limits.metadata_bytes) return error.GrpcReplayGap;
        const block = try root.Metadata.decode(bytes, trailers);
        for (block.entries()) |field| {
            if (root.Metadata.required(field.name)) continue;
            var digest: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(field.name, &digest, .{});
            const allowed = for (self.allowed_metadata[0..self.allowed_count]) |candidate| {
                if (std.mem.eql(u8, &candidate, &digest)) break true;
            } else false;
            if (!allowed) return error.GrpcReplayGap;
        }
        return block;
    }

    pub fn finish(self: *Validator) !Summary {
        if (self.failed) return error.GrpcReplayFailed;
        if (self.stage != .done or self.pending != null) return error.GrpcReplayGap;
        const comp = self.completion orelse return error.GrpcReplayGap;
        const timed = self.timing orelse return error.GrpcReplayGap;
        const omitted = self.omission orelse return error.GrpcReplayGap;
        var hasher_copy = self.all_messages_hash;
        return .{
            .shape = self.shape,
            .timing = timed,
            .omission = omitted,
            .completion = comp,
            .messages_sha256 = hasher_copy.finalResult(),
        };
    }
};

pub fn openDirectionReader(
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    store: *Store,
    original: r.Original,
    direction: r.Direction,
    namespace: u64,
    account: [32]u8,
    base: u64,
) !Reader {
    for (0..8) |attempt| {
        const snap = (try store.snapshot(original)) orelse return error.ExchangeUnavailable;
        if (snap.head.request_seal == null or snap.head.response_seal == null) return error.IncompleteExchange;
        const saved = try Reader.prepare(store, snap, direction, namespace, account, base + attempt * 32);
        var reader = try Reader.init(allocator, client, saved);
        errdefer reader.deinit();
        try reader.stage();
        var conflicted = false;
        for (0..16) |_| {
            const opened = reader.open() catch |err| {
                if (err == error.Conflict) {
                    conflicted = true;
                    break;
                }
                return err;
            };
            if (opened) return reader;
        }
        if (!conflicted) return error.CaptureWorkBudget;
        for (0..16) |_| {
            if (try reader.close()) break;
        }
        reader.deinit();
    }
    return error.Conflict;
}

/// Incremental bounded transcript reader over request + response Reader cursors.
/// Part slices borrow `part_buffer` until the next `next()` or `deinit()` call.
pub const Stream = struct {
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    store: Store,
    original: r.Original,
    account: [32]u8,
    namespace: u64,
    response_base: u64,
    direction: r.Direction = .request,
    reader: ?Reader = null,
    validator: Validator,
    part_buffer: [8192]u8 = undefined,
    done: bool = false,
    failed: bool = false,

    pub fn open(
        allocator: std.mem.Allocator,
        client: c.DirectTableClient,
        account: [32]u8,
        namespace: u64,
        base: u64,
        original: r.Original,
        expected_status: u32,
        policy: Policy,
    ) !Stream {
        if (original.protocol != root.protocol_format) return error.WrongExchangeProtocol;
        if (expected_status > 16) return error.InvalidGrpcOutcome;
        var store = Store.init(allocator, client);
        errdefer store.deinit();
        const state = (try store.stateSnapshot(original)) orelse return error.ExchangeUnavailable;
        if (state.state.model.retired) return error.ExchangeRetired;
        if (state.state.model.outcome == null or state.state.model.outcome.?.disposition != .observed)
            return error.IncompleteExchange;
        const req_reader = try openDirectionReader(allocator, client, &store, original, .request, namespace, account, base);
        return .{
            .allocator = allocator,
            .client = client,
            .store = store,
            .original = original,
            .account = account,
            .namespace = namespace,
            .response_base = base + 256,
            .direction = .request,
            .reader = req_reader,
            .validator = .{ .terminal_code = expected_status + 1, .policy = policy },
        };
    }

    fn closeActiveReader(self: *Stream) !void {
        if (self.reader) |*rd| {
            defer {
                rd.deinit();
                self.reader = null;
            }
            for (0..16) |_| {
                if (try rd.close()) return;
            }
            return error.CaptureWorkBudget;
        }
    }

    pub fn deinit(self: *Stream) void {
        if (self.reader) |*rd| {
            for (0..16) |_| {
                if (rd.close() catch false) break;
            }
            rd.deinit();
            self.reader = null;
        }
        self.store.deinit();
    }

    pub fn next(self: *Stream) !?Part {
        if (self.failed) return error.GrpcReplayFailed;
        if (self.done) return null;
        errdefer self.failed = true;

        while (true) {
            if (self.reader == null) {
                if (self.direction == .request) {
                    self.direction = .response;
                    self.reader = try openDirectionReader(
                        self.allocator,
                        self.client,
                        &self.store,
                        self.original,
                        .response,
                        self.namespace,
                        self.account,
                        self.response_base,
                    );
                } else {
                    _ = try self.validator.finish();
                    self.done = true;
                    return null;
                }
            }

            const page = try self.reader.?.next(self.allocator);
            defer self.allocator.free(page.bytes);
            const dir_complete = page.complete;
            const member = page.member;
            if (dir_complete) {
                try self.closeActiveReader();
            }

            if (member) |m| {
                const kind = std.enums.fromInt(root.Kind, m.kind) orelse return error.InvalidGrpcCapture;
                if (page.bytes.len > self.part_buffer.len) return error.InvalidGrpcCapture;
                @memcpy(self.part_buffer[0..page.bytes.len], page.bytes);
                const slice = self.part_buffer[0..page.bytes.len];
                try self.validator.push(kind, slice);
                const is_final = dir_complete and self.direction == .response;
                if (is_final) {
                    _ = try self.validator.finish();
                    self.done = true;
                }
                return .{
                    .kind = kind,
                    .bytes = slice,
                    .complete = is_final,
                };
            }
        }
    }
};

pub fn readExchange(
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    account: [32]u8,
    namespace: u64,
    base: u64,
    original: r.Original,
    expected_status: u32,
    policy: Policy,
) !Summary {
    var stream = try Stream.open(allocator, client, account, namespace, base, original, expected_status, policy);
    defer stream.deinit();
    while (try stream.next()) |_| {}
    return stream.validator.finish();
}
