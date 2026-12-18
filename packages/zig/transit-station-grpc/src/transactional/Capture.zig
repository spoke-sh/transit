//! Durable gRPC request preparation (including explicit retry followup lineage
//! and descendant holds) and streaming response capture over transit_exchange_storage.
const std = @import("std");
const root = @import("root.zig");
const grpc = root.grpc;
const x = root.storage;
const Intent = root.Intent;
const codec = root.codec;
const c = x.data.catalog;
const p = c.protocol;
const d = p.DataLifecycle;
const r = x.records;
const Store = x.Store;
const Holds = x.Holds;
const Reader = x.Reader;

pub const batch_part_bytes = 4096;

pub fn trustDigest(allocator: std.mem.Allocator, io: std.Io, endpoint: grpc.Endpoint) !?[32]u8 {
    if (!endpoint.tls) return null;
    const path = endpoint.ca_file orelse return error.GrpcExplicitTrustRequired;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(1048576));
    defer allocator.free(bytes);
    var out: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &out, .{});
    return out;
}

pub fn requestWitness(original: r.Original, metadata: []const u8, batch: []const u8, policy: []const u8) ![32]u8 {
    return r.hash("transit.station.grpc.request-witness.v1", .{
        .capture = original.capture,
        .metadata_sha256 = r.digest(metadata),
        .batch_bytes = batch.len,
        .batch_sha256 = r.digest(batch),
        .policy_sha256 = r.digest(policy),
    });
}

pub fn responseWitness(original: r.Original, completion: root.Completion) ![32]u8 {
    return r.hash("transit.station.grpc.response-witness.v1", .{
        .capture = original.capture,
        .terminal_code = try completion.terminalCode(),
        .status = completion.status,
        .sent_messages = completion.sent_messages,
        .received_messages = completion.received_messages,
        .sent_bytes = completion.sent_bytes,
        .received_bytes = completion.received_bytes,
        .half_closed = @backingInt(completion.half_closed),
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

/// Releases the followup child's `.descendant` hold on `followup.root_original`
/// once `child` has reached `Model.completed == true`. Refuses with
/// `error.ExchangeStillOpen` while `child` is still unfinished, and returns
/// `false` if the hold was acquired by a different principal (which must release
/// its own `StreamRead` pin with the same helper).
pub fn releaseFollowupHold(
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    account: [32]u8,
    namespace: u64,
    base: u64,
    child: r.Original,
    followup: Intent.FollowupSpec,
) !bool {
    try followup.validateForChild(child);
    var store = Store.init(allocator, client);
    defer store.deinit();
    const child_state = (try store.stateSnapshot(child)) orelse return error.ExchangeUnavailable;
    if (!child_state.state.model.completed) return error.ExchangeStillOpen;
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const row = (try Holds.readHold(&arena, client, followup.root, followup.lineage.hold)) orelse return false;
    if (row.value.hold.phase == .released) return true;
    if (row.value.hold.acquire.principal != client.connection.principal) return false;
    var holds = Holds.init(allocator, client);
    defer holds.deinit();
    try runHoldStep(&holds, .{
        .definition = p.Growth.current_definition,
        .original = followup.root,
        .key = try Store.key(client.connection, account, opFor(client, base)),
        .namespace = namespace,
        .base = base,
        .work = .{ .release = .{
            .token = followup.lineage.hold,
            .holder = followup.root.caller,
        } },
    });
    return true;
}

pub fn loadParentPolicy(
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    account: [32]u8,
    namespace: u64,
    base: u64,
    parent: r.Original,
) !std.json.Parsed(root.Policy.Prepared) {
    var store = Store.init(allocator, client);
    defer store.deinit();
    var reader = blk: {
        for (0..8) |attempt| {
            const snap = (try store.snapshot(parent)) orelse return error.ExchangeUnavailable;
            if (snap.head.request_seal == null) return error.IncompleteExchange;
            const saved = try Reader.prepare(&store, snap, .request, namespace, account, base + attempt * 32);
            var rd = try Reader.init(allocator, client, saved);
            errdefer rd.deinit();
            try rd.stage();
            var conflicted = false;
            for (0..16) |_| {
                const opened = rd.open() catch |err| {
                    if (err == error.Conflict) {
                        conflicted = true;
                        break;
                    }
                    return err;
                };
                if (opened) break :blk rd;
            }
            if (!conflicted) return error.CaptureWorkBudget;
            for (0..16) |_| {
                if (try rd.close()) break;
            }
            rd.deinit();
        }
        return error.Conflict;
    };
    defer reader.deinit();

    var policy_bytes: ?[]const u8 = null;
    defer if (policy_bytes) |b| allocator.free(b);
    while (true) {
        const page = try reader.next(allocator);
        if (page.member) |member| {
            const kind = std.enums.fromInt(root.Kind, member.kind) orelse {
                allocator.free(page.bytes);
                return error.InvalidGrpcCapture;
            };
            if (kind == .endpoint_policy) {
                if (policy_bytes != null) {
                    allocator.free(page.bytes);
                    return error.InvalidGrpcCapture;
                }
                policy_bytes = page.bytes;
            } else {
                allocator.free(page.bytes);
            }
        } else {
            allocator.free(page.bytes);
        }
        if (page.complete) break;
    }
    for (0..16) |_| {
        if (try reader.close()) break;
    } else return error.CaptureWorkBudget;

    const raw = policy_bytes orelse return error.GrpcReplayGap;
    return root.Policy.parseOwned(allocator, raw);
}

pub const FollowupOptions = struct {
    root: r.Original,
    parent: r.Original,
    ordinal: u32,
    reason: r.FollowupReason,
    policy_definition: d.Definition,
    validate_policy: bool = true,
};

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
    endpoint: grpc.Endpoint,
    response_metadata: []const []const u8 = &.{},
    credentials: []const Intent.Credential = &.{},
    retry_policy: ?root.Policy.Retry = null,
    request: root.Request,
    messages: []const []const u8,
    reconcile_before_ms: u64,
    followup: ?FollowupOptions = null,
};

pub fn prepareRequest(allocator: std.mem.Allocator, opts: PrepareOptions) !Intent.PreparedDraft {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    try opts.original.validate();
    if (opts.original.protocol != root.protocol_format) return error.WrongExchangeProtocol;
    try opts.endpoint.validate();
    try Intent.Secrets.validateMetadataReferences(opts.endpoint.tls, opts.credentials, opts.request);

    var meta_buf: [root.Request.maximum_bytes]u8 = undefined;
    const metadata_bytes = try opts.request.provenance(&meta_buf);
    var batch_buf: [root.Batch.maximum_bytes]u8 = undefined;
    const batch_bytes = try root.Batch.encode(opts.messages, opts.request.shape, opts.endpoint.limits, &batch_buf);
    if (metadata_bytes.len + batch_bytes.len > opts.original.limits.bytes)
        return error.GrpcRequestTooLarge;

    var policy_creds: [16]root.Policy.Credential = undefined;
    const creds_slice = try Intent.Secrets.toPolicyCredentials(opts.credentials, &policy_creds);
    const prepared_policy: root.Policy.Prepared = .{
        .definition = p.Growth.current_definition,
        .version = 1,
        .endpoint_revision = opts.endpoint_revision,
        .host = opts.endpoint.host,
        .address = opts.endpoint.address,
        .port = opts.endpoint.port,
        .tls = opts.endpoint.tls,
        .timeout_ms = opts.endpoint.timeout_ms,
        .limits = opts.endpoint.limits,
        .response_metadata = opts.response_metadata,
        .credentials = creds_slice,
        .trust_digest = try trustDigest(arena.allocator(), opts.io, opts.endpoint),
        .method = opts.request.method,
        .shape = opts.request.shape,
        .descriptor_digest = opts.request.descriptor_digest,
        .metadata_digest = r.digest(metadata_bytes),
        .batch_digest = r.digest(batch_bytes),
        .retry_policy = opts.retry_policy,
    };
    try prepared_policy.validateRequest(opts.request, metadata_bytes, batch_bytes);
    const policy_bytes = try prepared_policy.encodeAlloc(arena.allocator());

    var store = Store.init(allocator, opts.client);
    defer store.deinit();
    var holds = Holds.init(allocator, opts.client);
    defer holds.deinit();

    var cur_base = opts.base;
    var followup_spec: ?Intent.FollowupSpec = null;
    if (opts.followup) |fw| {
        const parent_state = (try store.stateSnapshot(fw.parent)) orelse return error.ExchangeUnavailable;
        if (!parent_state.state.model.completed or parent_state.state.model.outcome == null)
            return error.GrpcFollowupNotSettled;
        if (fw.validate_policy) {
            if (parent_state.state.model.outcome.?.disposition != .closed_unknown)
                return error.GrpcFollowupNotSettled;
            const now_ms: u64 = @intCast(std.Io.Clock.real.now(opts.io).toMilliseconds());
            if (now_ms >= fw.parent.deadline_ms) return error.ExpiredReconciliation;
            const parent_policy = try loadParentPolicy(allocator, opts.client, opts.account, opts.namespace, cur_base, fw.parent);
            defer parent_policy.deinit();
            cur_base += 256;
            _ = try root.Policy.followup(
                arena.allocator(),
                fw.reason,
                parent_policy.value,
                prepared_policy,
                opts.request,
                metadata_bytes,
                batch_bytes,
            );
        }
        const root_first = try store.descriptor(fw.root, .request, 0, null);
        const root_cut = try observeStreamWithRetry(&arena, opts.client, fw.root.stream);
        const descendant_token = opFor(opts.client, cur_base + 31);
        const lineage: r.Lineage = .{
            .root = fw.root.capture,
            .parent = fw.parent.capture,
            .child = opts.original.capture,
            .hold = descendant_token,
            .ordinal = fw.ordinal,
            .reason = fw.reason,
            .policy = fw.policy_definition,
            .context = null,
        };
        try lineage.requireChild(fw.root, fw.parent, opts.original);
        if (try Holds.readLineage(&arena, opts.client, fw.root, fw.ordinal) == null) {
            try runHoldStep(&holds, .{
                .definition = p.Growth.current_definition,
                .original = fw.root,
                .key = try Store.key(opts.client.connection, opts.account, opFor(opts.client, cur_base)),
                .namespace = opts.namespace,
                .base = cur_base,
                .work = .{ .followup = .{
                    .parent = fw.parent,
                    .child = opts.original,
                    .lineage = lineage,
                    .from = root_first.read.request.from,
                    .cut = root_cut,
                } },
            });
        }
        cur_base += 32;
        followup_spec = .{
            .root = fw.root,
            .parent = fw.parent,
            .lineage = lineage,
        };
    }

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

    // Ordinal 0: request_metadata
    {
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
                        .kind = @backingInt(root.Kind.request_metadata),
                        .offset = offset,
                        .length = @intCast(metadata_bytes.len),
                        .digest = r.digest(metadata_bytes),
                        .attempt = null,
                    },
                    .staging = opts.staging,
                } },
                .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), metadata_bytes),
            });
        }
        offset += metadata_bytes.len;
        ordinal += 1;
        cur_base += 32;
    }

    // Ordinals 1..k: request_batch parts (<= 4096 bytes each)
    const part_max: usize = @min(@as(usize, opts.original.limits.chunk_bytes), batch_part_bytes);
    var batch_pos: usize = 0;
    while (batch_pos < batch_bytes.len) {
        const end = batch_pos + @min(part_max, batch_bytes.len - batch_pos);
        const slice = batch_bytes[batch_pos..end];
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
                        .kind = @backingInt(root.Kind.request_batch),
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
        batch_pos = end;
        ordinal += 1;
        cur_base += 32;
    }

    // Final request ordinal: endpoint_policy
    {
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
                        .kind = @backingInt(root.Kind.endpoint_policy),
                        .offset = offset,
                        .length = @intCast(policy_bytes.len),
                        .digest = r.digest(policy_bytes),
                        .attempt = null,
                    },
                    .staging = opts.staging,
                } },
                .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), policy_bytes),
            });
        }
        offset += policy_bytes.len;
        ordinal += 1;
        cur_base += 32;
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
        const witness = try requestWitness(opts.original, metadata_bytes, batch_bytes, policy_bytes);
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
        .followup = followup_spec,
        .endpoint_revision = opts.endpoint_revision,
        .reconcile_before_ms = opts.reconcile_before_ms,
    };
}

/// Streaming response capture sink passed to transit_grpc.executeWithGate.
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
    allowlist: []const []const u8 = &.{},
    planned: root.HalfClose,
    request_secrets: u32 = 0,
    next_ordinal: u32 = 0,
    next_offset: u64 = 0,
    received: u32 = 0,
    received_bytes: u32 = 0,
    omitted: u32 = 0,
    half_closed: bool = false,
    initial: bool = false,
    terminal: ?u32 = null,
    failed: bool = false,
    completion: ?root.Completion = null,
    fail_after_chunks: ?u32 = null,

    pub fn transportCapture(self: *ResponseSink) grpc.Capture {
        return .{ .context = self, .emit = emitEvent };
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

    fn emitEvent(raw: *anyopaque, event: grpc.Event) !void {
        const self: *ResponseSink = @ptrCast(@alignCast(raw));
        if (self.failed or self.completion != null) return error.GrpcCaptureClosed;
        errdefer self.failed = true;
        switch (event) {
            .initial_metadata, .trailers => |fields| {
                const is_trailers = event == .trailers;
                if ((is_trailers and (!self.initial or self.terminal != null)) or (!is_trailers and self.initial))
                    return error.InvalidGrpcCapture;
                var buffer: [root.Metadata.maximum_bytes]u8 = undefined;
                const block = try root.Metadata.capture(fields, self.allowlist, is_trailers, &buffer);
                const parsed = try root.Metadata.decode(block.bytes, is_trailers);
                try self.appendKind(if (is_trailers) .trailers else .initial_metadata, block.bytes);
                self.omitted += block.omitted;
                self.initial = true;
                self.terminal = parsed.status;
            },
            .message => |bytes| {
                if (!self.initial or self.terminal != null or self.received >= 64 or bytes.len > 16384 or bytes.len + 5 > 262144 -| self.received_bytes)
                    return error.InvalidGrpcCapture;
                var digest: [32]u8 = undefined;
                std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
                const header = try codec.encode(root.Message{
                    .index = self.received,
                    .length = @intCast(bytes.len),
                    .digest = digest,
                });
                try self.appendKind(.response_message, header.slice());
                var pos: usize = 0;
                while (pos < bytes.len) {
                    const part = bytes[pos..][0..@min(batch_part_bytes, bytes.len - pos)];
                    try self.appendKind(.response_body, part);
                    pos += part.len;
                }
                self.received += 1;
                self.received_bytes += @intCast(bytes.len + 5);
            },
            .half_close => {
                if (self.half_closed or self.terminal != null) return error.InvalidGrpcCapture;
                const record = try codec.encode(self.planned);
                try self.appendKind(.half_close, record.slice());
                self.half_closed = true;
            },
        }
    }

    pub fn finish(self: *ResponseSink, result: grpc.Result, timing: root.Timing) !root.Completion {
        if (self.failed or self.completion != null) return error.GrpcCaptureClosed;
        errdefer self.failed = true;
        if (self.terminal != result.status or
            self.received != result.received_messages or
            self.received_bytes != result.received_bytes or
            self.half_closed != result.half_closed or
            result.sent_messages > self.planned.messages or
            result.sent_bytes > self.planned.wire_bytes or
            (self.half_closed and (result.sent_messages != self.planned.messages or result.sent_bytes != self.planned.wire_bytes)))
            return error.InvalidGrpcCapture;
        const comp: root.Completion = .{
            .status = result.status,
            .sent_messages = result.sent_messages,
            .received_messages = result.received_messages,
            .sent_bytes = result.sent_bytes,
            .received_bytes = result.received_bytes,
            .half_closed = if (result.half_closed) .yes else .no,
        };
        const time_val = try codec.encode(timing);
        const omission_val = try codec.encode(root.Omission{
            .response_fields = self.omitted,
            .request_secrets = self.request_secrets,
        });
        const comp_val = try codec.encode(comp);
        try self.appendKind(.timing, time_val.slice());
        try self.appendKind(.omission, omission_val.slice());
        try self.appendKind(.completion, comp_val.slice());
        self.completion = comp;
        return comp;
    }

    pub fn sealResponse(self: *ResponseSink) !r.Seal {
        const comp = self.completion orelse return error.GrpcCaptureIncomplete;
        var scratch: std.heap.ArenaAllocator = .init(self.allocator);
        defer scratch.deinit();
        var snap = (try snapshotWithRetry(self.store, self.original)) orelse return error.InvalidExchangeHead;
        if (snap.head.response_seal == null) {
            const witness = try responseWitness(self.original, comp);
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
