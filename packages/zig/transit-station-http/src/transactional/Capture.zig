//! Durable HTTP request preparation and response capture over transit_exchange_storage.
const std = @import("std");
const root = @import("root.zig");
const http = root.http;
const x = root.storage;
const Intent = root.Intent;
const codec = root.codec;
const c = x.data.catalog;
const p = c.protocol;
const d = p.DataLifecycle;
const r = x.records;
const Store = x.Store;
const Holds = x.Holds;

pub fn trustDigest(allocator: std.mem.Allocator, io: std.Io, endpoint: http.Transport.Endpoint) !?[32]u8 {
    if (!endpoint.tls) return null;
    const path = endpoint.ca_file orelse return error.HttpExplicitTrustRequired;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(1048576));
    defer allocator.free(bytes);
    var out: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &out, .{});
    return out;
}

pub fn requestWitness(original: r.Original, template: []const u8, head: []const u8, body: []const u8) ![32]u8 {
    return r.hash("transit.station.http.request-witness.v1", .{
        .capture = original.capture,
        .template_sha256 = r.digest(template),
        .head_sha256 = r.digest(head),
        .body_bytes = body.len,
        .body_sha256 = r.digest(body),
    });
}

pub fn responseWitness(original: r.Original, completion: http.Completion) ![32]u8 {
    return r.hash("transit.station.http.response-witness.v1", .{
        .capture = original.capture,
        .status = completion.status,
        .request_bytes = completion.request_bytes,
        .response_bytes = completion.response_bytes,
        .heads = completion.heads,
        .framing = completion.framing,
    });
}

pub fn opFor(client: c.DirectTableClient, id: u64) d.Operation {
    return .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = id };
}

fn isTransient(client: c.DirectTableClient, err: anyerror) bool {
    return err == error.AuthorityUnavailable or
        client.service.contended(err) or
        client.authority.contended(err) or
        (c.client.Client.unavailable(err) and err != error.AuthorityTransportDenied);
}

fn sleepTransient(client: c.DirectTableClient, attempt: usize) !void {
    if (client.service.local == null) {
        const ms: u32 = @min(@as(u32, 200), 25 + @as(u32, @intCast(attempt)) * 15);
        try client.service.http.io.sleep(.fromMilliseconds(ms), .awake);
    }
}

fn observeStreamWithRetry(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, target: p.StreamQueue.Partition) !p.StreamQueue.Cut {
    for (0..256) |_| {
        var last_err: anyerror = error.AuthorityUnavailable;
        const res = blk: {
            for (0..64) |attempt| {
                break :blk c.DirectStreamClient.apply(arena, client, .{ .observe = target }) catch |err| {
                    if (!isTransient(client, err)) return err;
                    last_err = err;
                    try sleepTransient(client, attempt);
                    continue;
                };
            }
            return last_err;
        };
        if (res == .recovering) continue;
        return res.cut;
    }
    return error.CaptureWorkBudget;
}

fn snapshotWithRetry(store: *Store, original: r.Original) !?Store.Snapshot {
    var last_err: anyerror = error.AuthorityUnavailable;
    for (0..64) |attempt| {
        return store.snapshot(original) catch |err| {
            if (!isTransient(store.client, err)) return err;
            last_err = err;
            try sleepTransient(store.client, attempt);
            continue;
        };
    }
    return last_err;
}

fn nextStoreRetryBase(store: *Store) !u64 {
    var bytes: [4]u8 = undefined;
    try store.client.service.http.io.randomSecure(&bytes);
    const rand32: u64 = std.mem.readInt(u32, &bytes, .little);
    return (@as(u64, 3) << 48) | (rand32 << 8);
}

pub fn runStoreStep(store: *Store, initial_req: Store.Request) !void {
    var req = initial_req;
    for (0..16) |conflict_attempt| {
        const k = blk: {
            var last_err: anyerror = error.AuthorityUnavailable;
            for (0..64) |attempt| {
                break :blk store.stage(req) catch |err| {
                    if (!isTransient(store.client, err)) return err;
                    last_err = err;
                    try sleepTransient(store.client, attempt);
                    continue;
                };
            } else return last_err;
        };
        var aborted = false;
        for (0..128) |_| {
            const res = step_blk: {
                var step_err: anyerror = error.AuthorityUnavailable;
                for (0..64) |attempt| {
                    break :step_blk store.step(k) catch |err| {
                        if (!isTransient(store.client, err)) return err;
                        step_err = err;
                        try sleepTransient(store.client, attempt);
                        continue;
                    };
                }
                return step_err;
            };
            switch (res) {
                .pending => {},
                .complete => return,
                .aborted => {
                    _ = store.step(k) catch {};
                    aborted = true;
                    break;
                },
            }
        }
        if (!aborted) return error.CaptureWorkBudget;
        if (conflict_attempt == 15) return error.ExchangePublicationAborted;

        try sleepTransient(store.client, conflict_attempt);
        const snap = try snapshotWithRetry(store, req.original);
        switch (req.work) {
            .create, .create_lifecycle => {
                if (snap != null) return;
                req.before = null;
            },
            .append => |*prepared| {
                const cur = snap orelse return error.InvalidExchangeHead;
                const dir_chunks = if (prepared.direction == .request) cur.head.request.chunks else cur.head.response.chunks;
                if (dir_chunks > prepared.ordinal) return;
                if (dir_chunks != prepared.ordinal) return error.ExchangePublicationAborted;
                req.before = cur;
            },
            .append_staged => |*value| {
                const cur = snap orelse return error.InvalidExchangeHead;
                const dir_chunks = if (value.prepared.direction == .request) cur.head.request.chunks else cur.head.response.chunks;
                if (dir_chunks > value.prepared.ordinal) return;
                if (dir_chunks != value.prepared.ordinal) return error.ExchangePublicationAborted;
                req.before = cur;
            },
            .seal => |direction| {
                const cur = snap orelse return error.InvalidExchangeHead;
                const sealed = if (direction == .request) cur.head.request_seal != null else cur.head.response_seal != null;
                if (sealed) return;
                req.before = cur;
            },
        }
        const retry_base = try nextStoreRetryBase(store);
        req.base = retry_base;
        req.key = try Store.key(store.client.connection, req.key.account, opFor(store.client, retry_base));
        switch (req.work) {
            .append => |*prepared| prepared.append = opFor(store.client, retry_base + 4),
            .append_staged => |*value| value.prepared.append = opFor(store.client, retry_base + 4),
            else => {},
        }
    }
    return error.ExchangePublicationAborted;
}

pub fn runHoldStep(holds: *Holds, req: Holds.Request) !void {
    const k = blk: {
        var last_err: anyerror = error.AuthorityUnavailable;
        for (0..64) |attempt| {
            break :blk holds.stage(req) catch |err| {
                if (!isTransient(holds.store.client, err)) return err;
                last_err = err;
                try sleepTransient(holds.store.client, attempt);
                continue;
            };
        } else return last_err;
    };
    for (0..64) |_| {
        const res = step_blk: {
            var step_err: anyerror = error.AuthorityUnavailable;
            for (0..64) |attempt| {
                break :step_blk holds.step(k) catch |err| {
                    if (!isTransient(holds.store.client, err)) return err;
                    step_err = err;
                    try sleepTransient(holds.store.client, attempt);
                    continue;
                };
            }
            return step_err;
        };
        switch (res) {
            .pending => {},
            .complete => return,
            .aborted => return error.ExchangePublicationAborted,
        }
    }
    return error.CaptureWorkBudget;
}

pub const PrepareOptions = struct {
    client: c.DirectTableClient,
    io: std.Io,
    account: [32]u8,
    namespace: u64,
    base: u64,
    stream: c.DirectLog.Definition,
    staging: d.Definition,
    original: r.Original,
    endpoint_revision: u64,
    endpoint: http.Transport.Endpoint,
    credentials: []const Intent.Credential = &.{},
    request: http.Request,
    body: []const u8,
    reconcile_before_ms: u64,
};

/// Prepare and seal an HTTP request capture in transit_exchange_storage and pin
/// it with a durable .caller Hold before the caller commits its outbox turn.
/// Secret values are never read or persisted; only {{secrets.name@version}}
/// references enter request_template and request_head.
pub fn prepareRequest(allocator: std.mem.Allocator, opts: PrepareOptions) !Intent.PreparedDraft {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    try opts.original.validate();
    if (opts.original.protocol != root.protocol_format) return error.WrongExchangeProtocol;
    try opts.endpoint.validate();
    if (opts.request.body_bytes != opts.body.len) return error.InvalidHttpBodyLength;
    if (opts.body.len > opts.endpoint.request_bytes or opts.body.len > opts.original.limits.bytes)
        return error.HttpRequestTooLarge;
    try Intent.Secrets.validateHeaderReferences(opts.endpoint.tls, opts.credentials, opts.request);

    var head_buf: [http.Request.maximum_head_bytes]u8 = undefined;
    const rendered_head = try opts.request.render(opts.endpoint.host, opts.endpoint.port, &head_buf, null, false);
    const prepared_meta: Intent.Prepared = .{
        .definition = p.Growth.current_definition,
        .version = 1,
        .endpoint_revision = opts.endpoint_revision,
        .host = opts.endpoint.host,
        .address = opts.endpoint.address,
        .port = opts.endpoint.port,
        .tls = opts.endpoint.tls,
        .timeout_ms = opts.endpoint.timeout_ms,
        .request_bytes = opts.endpoint.request_bytes,
        .response_bytes = opts.endpoint.response_bytes,
        .response_headers = opts.endpoint.response_headers,
        .trust_digest = try trustDigest(arena.allocator(), opts.io, opts.endpoint),
        .request = opts.request,
    };
    try prepared_meta.validate();
    const template_json = try p.Json.valueAllocBounded(arena.allocator(), prepared_meta, http.Request.maximum_head_bytes);

    var store = Store.init(allocator, opts.client);
    defer store.deinit();
    var holds = Holds.init(allocator, opts.client);
    defer holds.deinit();

    var cur_base = opts.base;
    if ((try store.snapshot(opts.original)) == null) {
        try runStoreStep(&store, .{
            .definition = p.Growth.current_definition,
            .original = opts.original,
            .stream = opts.stream,
            .key = try Store.key(opts.client.connection, opts.account, opFor(opts.client, cur_base)),
            .namespace = opts.namespace,
            .base = cur_base,
            .before = null,
            .work = .create_lifecycle,
            .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), ""),
        });
    }
    cur_base += 32;

    var offset: u64 = 0;
    var ordinal: u32 = 0;
    const prefix_parts = [_]struct { kind: root.Kind, bytes: []const u8 }{
        .{ .kind = .request_template, .bytes = template_json },
        .{ .kind = .request_head, .bytes = rendered_head },
    };
    for (prefix_parts) |part| {
        const snap = (try store.snapshot(opts.original)).?;
        if (snap.head.request.chunks <= ordinal) {
            try runStoreStep(&store, .{
                .definition = p.Growth.current_definition,
                .original = opts.original,
                .stream = opts.stream,
                .key = try Store.key(opts.client.connection, opts.account, opFor(opts.client, cur_base)),
                .namespace = opts.namespace,
                .base = cur_base,
                .before = snap,
                .work = .{ .append_staged = .{
                    .prepared = .{
                        .capture = opts.original.capture,
                        .append = opFor(opts.client, cur_base + 4),
                        .direction = .request,
                        .ordinal = ordinal,
                        .kind = @backingInt(part.kind),
                        .offset = offset,
                        .length = @intCast(part.bytes.len),
                        .digest = r.digest(part.bytes),
                        .attempt = null,
                    },
                    .staging = opts.staging,
                } },
                .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), part.bytes),
            });
        }
        offset += part.bytes.len;
        ordinal += 1;
        cur_base += 32;
    }

    const chunk_max: usize = @min(@as(usize, opts.original.limits.chunk_bytes), http.Transport.segment_bytes);
    if (opts.body.len == 0) {
        const snap = (try store.snapshot(opts.original)).?;
        if (snap.head.request.chunks <= ordinal) {
            try runStoreStep(&store, .{
                .definition = p.Growth.current_definition,
                .original = opts.original,
                .stream = opts.stream,
                .key = try Store.key(opts.client.connection, opts.account, opFor(opts.client, cur_base)),
                .namespace = opts.namespace,
                .base = cur_base,
                .before = snap,
                .work = .{ .append_staged = .{
                    .prepared = .{
                        .capture = opts.original.capture,
                        .append = opFor(opts.client, cur_base + 4),
                        .direction = .request,
                        .ordinal = ordinal,
                        .kind = @backingInt(root.Kind.request_body),
                        .offset = offset,
                        .length = 0,
                        .digest = r.digest(""),
                        .attempt = null,
                    },
                    .staging = opts.staging,
                } },
                .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), ""),
            });
        }
        ordinal += 1;
        cur_base += 32;
    } else {
        var body_pos: usize = 0;
        while (body_pos < opts.body.len) {
            const end = body_pos + @min(chunk_max, opts.body.len - body_pos);
            const slice = opts.body[body_pos..end];
            const snap = (try store.snapshot(opts.original)).?;
            if (snap.head.request.chunks <= ordinal) {
                try runStoreStep(&store, .{
                    .definition = p.Growth.current_definition,
                    .original = opts.original,
                    .stream = opts.stream,
                    .key = try Store.key(opts.client.connection, opts.account, opFor(opts.client, cur_base)),
                    .namespace = opts.namespace,
                    .base = cur_base,
                    .before = snap,
                    .work = .{ .append_staged = .{
                        .prepared = .{
                            .capture = opts.original.capture,
                            .append = opFor(opts.client, cur_base + 4),
                            .direction = .request,
                            .ordinal = ordinal,
                            .kind = @backingInt(root.Kind.request_body),
                            .offset = offset,
                            .length = @intCast(slice.len),
                            .digest = r.digest(slice),
                            .attempt = null,
                        },
                        .staging = opts.staging,
                    } },
                    .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), slice),
                });
            }
            offset += slice.len;
            body_pos = end;
            ordinal += 1;
            cur_base += 32;
        }
    }

    const first_desc = try store.descriptor(opts.original, .request, 0, null);
    const stream_cut = try observeStreamWithRetry(&arena, opts.client, opts.original.stream);
    const hold_token = opFor(opts.client, cur_base + 31);
    const cur_state = (try store.stateSnapshot(opts.original)).?.state.model;
    if (cur_state.caller_holds == 0) {
        try runHoldStep(&holds, .{
            .definition = p.Growth.current_definition,
            .original = opts.original,
            .key = try Store.key(opts.client.connection, opts.account, opFor(opts.client, cur_base)),
            .namespace = opts.namespace,
            .base = cur_base,
            .work = .{ .acquire = .{
                .token = hold_token,
                .holder = opts.original.caller,
                .purpose = .caller,
                .from = first_desc.read.request.from,
                .cut = stream_cut,
            } },
        });
    }
    cur_base += 32;

    var final_snap = (try store.snapshot(opts.original)).?;
    if (final_snap.head.request_seal == null) {
        const witness = try requestWitness(opts.original, template_json, rendered_head, opts.body);
        try runStoreStep(&store, .{
            .definition = p.Growth.current_definition,
            .original = opts.original,
            .stream = opts.stream,
            .key = try Store.key(opts.client.connection, opts.account, opFor(opts.client, cur_base)),
            .namespace = opts.namespace,
            .base = cur_base,
            .before = final_snap,
            .work = .{ .seal = .request },
            .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), &witness),
        });
        final_snap = (try store.snapshot(opts.original)).?;
    }

    return .{
        .original = opts.original,
        .request_seal = final_snap.head.request_seal.?,
        .caller_hold = hold_token,
        .endpoint_revision = opts.endpoint_revision,
        .reconcile_before_ms = opts.reconcile_before_ms,
    };
}

/// Streaming response capture sink passed to transit_http.Transport.execute.
/// Every chunk is durably appended via Store (.append_staged) before returning.
pub const ResponseSink = struct {
    allocator: std.mem.Allocator,
    store: *Store,
    account: [32]u8,
    namespace: u64,
    next_base: u64,
    original: r.Original,
    stream: c.DirectLog.Definition,
    staging: d.Definition,
    attempt: r.Attempt,
    next_ordinal: u32 = 0,
    next_offset: u64 = 0,
    report: ?http.Transport.Report = null,
    report_appended: bool = false,
    fail_after_chunks: ?u32 = null,

    pub fn transportCapture(self: *ResponseSink) http.Transport.Capture {
        return .{ .context = self, .segment = emitSegment, .complete = emitComplete };
    }

    fn appendKind(self: *ResponseSink, kind: root.Kind, bytes: []const u8) !void {
        if (self.fail_after_chunks) |limit| {
            if (self.next_ordinal >= limit) return error.InjectedCaptureFailure;
        }
        var scratch: std.heap.ArenaAllocator = .init(self.allocator);
        defer scratch.deinit();
        const snap = (try snapshotWithRetry(self.store, self.original)) orelse return error.InvalidExchangeHead;
        const base = self.next_base;
        self.next_base += 32;
        try runStoreStep(self.store, .{
            .definition = p.Growth.current_definition,
            .original = self.original,
            .stream = self.stream,
            .key = try Store.key(self.store.client.connection, self.account, opFor(self.store.client, base)),
            .namespace = self.namespace,
            .base = base,
            .before = snap,
            .work = .{ .append_staged = .{
                .prepared = .{
                    .capture = self.original.capture,
                    .append = opFor(self.store.client, base + 4),
                    .direction = .response,
                    .ordinal = self.next_ordinal,
                    .kind = @backingInt(kind),
                    .offset = self.next_offset,
                    .length = @intCast(bytes.len),
                    .digest = r.digest(bytes),
                    .attempt = self.attempt,
                },
                .staging = self.staging,
            } },
            .bytes = try c.DirectTableProtocol.Binary.encode(scratch.allocator(), bytes),
        });
        self.next_ordinal += 1;
        self.next_offset += bytes.len;
    }

    fn emitSegment(raw: *anyopaque, kind: http.Transport.Kind, bytes: []const u8) !void {
        const self: *ResponseSink = @ptrCast(@alignCast(raw));
        const mapped: root.Kind = switch (kind) {
            .response_head => .response_head,
            .response_body => .response_body,
            .response_trailers => .response_trailers,
        };
        try self.appendKind(mapped, bytes);
    }

    fn emitComplete(raw: *anyopaque, report: http.Transport.Report) !void {
        const self: *ResponseSink = @ptrCast(@alignCast(raw));
        self.report = report;
    }

    pub fn sealResponse(self: *ResponseSink) !r.Seal {
        const rep = self.report orelse return error.HttpCaptureIncomplete;
        if (!self.report_appended) {
            inline for (.{
                .{ root.Kind.timing, rep.timing },
                .{ root.Kind.omission, rep.omission },
                .{ root.Kind.completion, rep.completion },
            }) |entry| {
                const encoded = try codec.encode(entry[1]);
                try self.appendKind(entry[0], encoded.slice());
            }
            self.report_appended = true;
        }
        var scratch: std.heap.ArenaAllocator = .init(self.allocator);
        defer scratch.deinit();
        var snap = (try snapshotWithRetry(self.store, self.original)) orelse return error.InvalidExchangeHead;
        if (snap.head.response_seal == null) {
            const witness = try responseWitness(self.original, rep.completion);
            const base = self.next_base;
            self.next_base += 32;
            try runStoreStep(self.store, .{
                .definition = p.Growth.current_definition,
                .original = self.original,
                .stream = self.stream,
                .key = try Store.key(self.store.client.connection, self.account, opFor(self.store.client, base)),
                .namespace = self.namespace,
                .base = base,
                .before = snap,
                .work = .{ .seal = .response },
                .bytes = try c.DirectTableProtocol.Binary.encode(scratch.allocator(), &witness),
            });
            snap = (try snapshotWithRetry(self.store, self.original)).?;
        }
        return snap.head.response_seal.?;
    }
};
