//! Two-phase SOR1/CPR1 DirectStream chunk append, StreamRead pin acquisition,
//! and revision-fenced DirectKV publication shared by bundle uploads and Arrow
//! result segments. Zero Station or transit_data_client dependencies.
const std = @import("std");
const r = @import("Records.zig");
const c = r.c;
const f = r.f;
const p = r.p;
const d = r.d;
const w = r.w;
const KV = c.DirectKVClient;
const Stream = c.DirectStreamClient;
const Token = c.DirectClientToken;

const Self = @This();

pub const original_format: u32 = c.DirectRecord.guarded_bit | 0x51535431; // QST1
pub const progress_format: u32 = c.DirectRecord.guarded_bit | 0x51535031; // QSP1

pub const Work = union(enum) {
    upload_part: struct {
        requester: u64,
        upload_id: u64,
        ordinal: u64,
        expected_upload: r.UploadRecord,
        expected_revision: f.TableRow.Identity,
    },
    result_segment: struct {
        job_id: u64,
        ordinal: u64,
        row_start: u64,
        rows: u8,
        expected_job: r.JobRecord,
        expected_job_revision: f.TableRow.Identity,
        expected_checkpoint: r.CheckpointRecord,
        expected_checkpoint_revision: f.TableRow.Identity,
        next_checkpoint: r.CheckpointRecord,
        mark_captured: bool,
    },
};

pub const Request = struct {
    definition: p.Growth.Definition,
    storage: r.Storage,
    key: Token.Key,
    /// Caller reserves [base, base + 32) exclusively for this chunk/segment.
    base: u64,
    work: Work,
    payload: w.Binary,

    pub fn operation(self: Request, slot: u8) d.Operation {
        std.debug.assert(slot < 32);
        return .{
            .scope = self.key.connection.scope,
            .principal = self.key.connection.principal,
            .operation = self.base + slot,
        };
    }

    pub fn validate(self: Request, allocator: std.mem.Allocator) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.storage.validate();
        try self.key.validate();
        if (self.base == 0) return error.InvalidQueryRecord;
        _ = try std.math.add(u64, self.base, 31);
        const expected_key = try r.tokenKey(self.key.connection, self.key.account, self.operation(0));
        if (!std.meta.eql(self.key, expected_key)) return error.DataIdentityConflict;
        const decoded = try self.payload.decode(allocator, r.max_chunk_bytes);
        defer allocator.free(decoded);
        if (decoded.len == 0 or decoded.len > r.max_chunk_bytes) return error.InvalidUploadChunk;
        switch (self.work) {
            .upload_part => |up| {
                try r.identity(up.requester);
                try r.identity(up.upload_id);
                try up.expected_upload.validate();
                try up.expected_revision.validate();
                if (up.expected_upload.phase != .uploading or
                    up.expected_upload.parts != up.ordinal or
                    up.expected_upload.written_bytes + decoded.len > up.expected_upload.total_bytes)
                    return error.InvalidUploadRecord;
            },
            .result_segment => |seg| {
                try r.identity(seg.job_id);
                if (seg.rows > f.LogicalArrow.max_rows) return error.InvalidResultSegment;
                try seg.expected_job.validate();
                try seg.expected_job_revision.validate();
                try seg.expected_checkpoint.validate();
                try seg.expected_checkpoint_revision.validate();
                try seg.next_checkpoint.validate();
                if (seg.expected_job.phase != .capturing or
                    seg.expected_checkpoint.segments != seg.ordinal or
                    seg.next_checkpoint.segments != seg.ordinal + 1)
                    return error.InvalidQueryRecord;
            },
        }
    }
};

pub const Progress = struct {
    definition: p.Growth.Definition,
    phase: enum { writing, retaining, finalizing, publishing, releasing_aborted, complete, aborted },
    publication: ?c.DirectKV.Mutation = null,
    appended: ?p.StreamQueue.AppendReceipt = null,
    retained: ?p.StreamRead.Receipt = null,

    pub const initial: Progress = .{
        .definition = p.Growth.current_definition,
        .phase = .writing,
    };
};

pub const StepOutcome = enum { pending, complete, aborted };

allocator: std.mem.Allocator,
client: c.DirectTableClient,
arena: std.heap.ArenaAllocator,
request: ?Request = null,
token: ?Token.Progress = null,
progress: Progress = Progress.initial,

pub fn init(allocator: std.mem.Allocator, client: c.DirectTableClient) Self {
    return .{ .allocator = allocator, .client = client, .arena = .init(allocator) };
}

pub fn deinit(self: *Self) void {
    self.arena.deinit();
    self.* = undefined;
}

pub fn reset(self: *Self) void {
    self.request = null;
    self.token = null;
    self.progress = Progress.initial;
    _ = self.arena.reset(.{ .retain_with_limit = 2 * 1024 * 1024 });
}

fn encodeJson(self: *Self, value: anytype) ![]u8 {
    return p.Json.valueAllocBounded(self.arena.allocator(), value, r.max_record_bytes);
}

pub fn stage(self: *Self, request: Request) !Token.Key {
    self.reset();
    try request.validate(self.arena.allocator());
    if (!std.meta.eql(request.key.connection, self.client.connection)) return error.CatalogIdentityConflict;
    try request.storage.requireDeclared(&self.arena, self.client);
    const encoded = try self.encodeJson(request);
    const guarded = try request.storage.guardPayload(self.arena.allocator(), self.client.connection, encoded);
    _ = try c.DirectOwnedRecord.stage(
        self.client,
        request.key,
        request.storage.namespace,
        request.base,
        r.sha256(encoded),
        .{ .bytes = 4 * 1024 * 1024 },
        original_format,
        guarded,
    );
    return request.key;
}

pub fn runToCompletion(self: *Self, selected: Token.Key) !StepOutcome {
    for (0..64) |_| {
        const out = try self.step(selected);
        if (out != .pending) return out;
    }
    return error.QueryStagingUnresolved;
}

/// Inspects a pending token from `DirectClientToken.list` and returns true iff
/// its outer `SOR1` envelope belongs to `StreamStaging.original_format`.
pub fn ownsToken(self: *Self, prog: Token.Progress) !bool {
    self.reset();
    if (prog.receipt.binding.intent != .external) return false;
    const ref = prog.receipt.binding.intent.external.record;
    if (ref.format != c.DirectOwnedRecord.format) return false;
    if (prog.original) |orig_state| {
        if (orig_state.phase == .closed) {
            const p_ref = prog.record orelse return false;
            if (p_ref.format != c.DirectProgressRecord.format) return false;
            const p_bytes = try c.DirectRecord.read(self.arena.allocator(), self.client, p_ref);
            const env = (try p.Json.parseFromSlice(c.DirectProgressRecord.Envelope, self.arena.allocator(), p_bytes)).value;
            return env.advance.format == progress_format;
        }
    }
    const raw = try c.DirectRecord.read(self.arena.allocator(), self.client, ref);
    const wrapper = (try p.Json.parseFromSlice(c.DirectOwnedRecord.Envelope, self.arena.allocator(), raw)).value;
    return wrapper.format == original_format;
}

fn retainOrAttachOriginal(self: *Self, request: Request, state: Token.Progress) !Token.Progress {
    const orig = state.original orelse return error.InvalidOwnedRecord;
    if (request.storage.staging_kv) |staging| {
        return switch (orig.phase) {
            .ready, .attaching => blk: {
                const marker_key = try self.arena.allocator().create([32]u8);
                marker_key.* = r.stagingMarkerKey(request.base);
                const changes = [_]r.storage.KVPartition.Change{
                    .{ .put = .{
                        .key = marker_key,
                        .value = .{ .value = .{ .atom = .{ .bytes = "staged" } } },
                        .expect = .absent,
                    } },
                };
                const mutation = try KV.prepareMutation(&self.arena, .{
                    .definition = p.Growth.current_definition,
                    .identity = request.operation(7),
                    .target = staging.object,
                    .action = .insert,
                    .expected_definition = staging,
                    .expected_data = null,
                    .intent = undefined,
                }, r.control_spec, &changes);
                break :blk try c.DirectOwnedRecord.call(self.client, .{
                    .attach_original = .{
                        .key = state.receipt.binding.key,
                        .expected = state.revision,
                        .mutation = mutation,
                    },
                });
            },
            .attached => state,
            else => error.InvalidOwnedRecord,
        };
    }
    return switch (orig.phase) {
        .ready => c.DirectOwnedRecord.call(self.client, .{
            .retain_original = .{
                .key = state.receipt.binding.key,
                .expected = state.revision,
            },
        }),
        .retained => state,
        else => error.InvalidOwnedRecord,
    };
}

fn load(self: *Self, selected: Token.Key) !void {
    const observed = try self.client.call(.{ .client_progress = .{ .inspect = selected } });
    defer observed.deinit();
    self.token = observed.value.result.client_progress.state orelse return error.QueryStagingMissing;
    if (self.token.?.receipt.binding.intent != .external) return error.InvalidQueryRecord;
    const orig_ref = self.token.?.receipt.binding.intent.external.record;
    if (orig_ref.format != c.DirectOwnedRecord.format) return error.InvalidQueryRecord;

    if (self.token.?.original) |owned_state| {
        if (owned_state.phase == .closed) {
            const p_ref = self.token.?.record orelse return error.InvalidQueryRecord;
            if (p_ref.format != c.DirectProgressRecord.format) return error.InvalidQueryRecord;
            const saved = (try p.Json.parseFromSlice(
                c.DirectProgressRecord.Envelope,
                self.arena.allocator(),
                try c.DirectRecord.read(self.arena.allocator(), self.client, p_ref),
            )).value;
            try saved.validate(p_ref);
            if (saved.advance.format != progress_format) return error.InvalidQueryRecord;
            const guarded_prog = try saved.advance.bytes.decode(self.arena.allocator(), c.DirectRecord.max_bytes);
            const env = (try p.Json.parseFromSlice(c.DirectRecord.Guarded, self.arena.allocator(), guarded_prog)).value;
            try env.validate(self.client.connection);
            const unguarded = try env.payload.decode(self.arena.allocator(), r.max_record_bytes);
            self.progress = (try p.Json.parseFromSlice(Progress, self.arena.allocator(), unguarded)).value;
            if (self.progress.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
            if (self.progress.phase != .complete and self.progress.phase != .aborted) return error.InvalidQueryRecord;
            return;
        }
    }

    const bytes = try c.DirectRecord.read(self.arena.allocator(), self.client, orig_ref);
    const wrapper = (try p.Json.parseFromSlice(c.DirectOwnedRecord.Envelope, self.arena.allocator(), bytes)).value;
    try wrapper.validate(orig_ref);
    if (wrapper.format != original_format) return error.InvalidQueryRecord;
    const guarded = try wrapper.bytes.decode(self.arena.allocator(), c.DirectRecord.max_bytes);
    const env = (try p.Json.parseFromSlice(c.DirectRecord.Guarded, self.arena.allocator(), guarded)).value;
    try env.validate(self.client.connection);
    const req_bytes = try env.payload.decode(self.arena.allocator(), r.max_record_bytes);
    const request = (try p.Json.parseFromSlice(Request, self.arena.allocator(), req_bytes)).value;
    try request.validate(self.arena.allocator());
    _ = try request.storage.unguardPayload(self.arena.allocator(), self.client.connection, guarded, true);
    if (!std.meta.eql(request.key, selected)) return error.DataIdentityConflict;
    self.request = request;
    self.token = try self.retainOrAttachOriginal(request, self.token.?);

    if (self.token.?.record) |p_ref| {
        if (p_ref.format != c.DirectProgressRecord.format) return error.InvalidQueryRecord;
        const saved = (try p.Json.parseFromSlice(
            c.DirectProgressRecord.Envelope,
            self.arena.allocator(),
            try c.DirectRecord.read(self.arena.allocator(), self.client, p_ref),
        )).value;
        try saved.validate(p_ref);
        if (saved.advance.format != progress_format) return error.InvalidQueryRecord;
        const p_guarded = try saved.advance.bytes.decode(self.arena.allocator(), c.DirectRecord.max_bytes);
        const p_bytes = try request.storage.unguardPayload(self.arena.allocator(), self.client.connection, p_guarded, true);
        self.progress = (try p.Json.parseFromSlice(Progress, self.arena.allocator(), p_bytes)).value;
        if (self.progress.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    }
}

fn checkpoint(self: *Self) !void {
    const request = self.request.?;
    const is_pending = self.progress.phase != .complete and self.progress.phase != .aborted;
    if (!is_pending and request.storage.staging_kv != null) self.progress.publication = null;
    const guarded = try request.storage.guardPayload(
        self.arena.allocator(),
        self.client.connection,
        try self.encodeJson(self.progress),
    );
    self.token = try c.DirectProgressRecord.advance(self.client, .{
        .key = request.key,
        .expected = self.token.?.revision,
        .pending = is_pending,
        .cancel = false,
        .format = progress_format,
        .bytes = try w.Binary.encode(self.arena.allocator(), guarded),
    });
    if (!is_pending) {
        if (request.storage.staging_kv) |staging| {
            const marker_key = try self.arena.allocator().create([32]u8);
            marker_key.* = r.stagingMarkerKey(request.base);
            const cleanup = try KV.prepareMutation(&self.arena, .{
                .definition = p.Growth.current_definition,
                .identity = request.operation(8),
                .target = staging.object,
                .action = .insert,
                .expected_definition = staging,
                .expected_data = null,
                .intent = undefined,
            }, r.control_spec, &.{
                .{ .remove = marker_key },
            });
            const known = (try KV.apply(&self.arena, self.client, .{ .operation = cleanup.binding })).operation;
            if (known == null) {
                _ = try KV.apply(&self.arena, self.client, .{ .mutate = cleanup });
            }
            if (self.token.?.original.?.phase != .closed) {
                self.token = try c.DirectOwnedRecord.call(self.client, .{
                    .close_original = .{
                        .key = request.key,
                        .expected = self.token.?.revision,
                    },
                });
            }
        }
    }
}

pub fn step(self: *Self, selected: Token.Key) !StepOutcome {
    self.reset();
    try self.load(selected);
    if (self.progress.phase == .complete or self.progress.phase == .aborted) {
        if (self.request) |request| {
            if (request.storage.staging_kv != null and self.token.?.original.?.phase == .attached) {
                self.token = try c.DirectOwnedRecord.call(self.client, .{
                    .close_original = .{
                        .key = request.key,
                        .expected = self.token.?.revision,
                    },
                });
            }
        }
        return if (self.progress.phase == .complete) .complete else .aborted;
    }

    const request = self.request.?;
    switch (self.progress.phase) {
        .complete, .aborted => unreachable,
        .writing => {
            try request.storage.requireDeclared(&self.arena, self.client);
            const known_append = try self.encodeAppend(request);
            const observed = try Stream.apply(&self.arena, self.client, .{ .operation = .{ .append = known_append.req } });
            if (observed == .recovering) return .pending;
            if (observed != .operation) return error.InvalidQueryRecord;
            const receipt_app: p.StreamQueue.AppendReceipt = if (observed.operation) |existing| blk: {
                if (existing != .append or !std.meta.eql(existing.append.append, known_append.req))
                    return error.QueryAppendUnresolved;
                break :blk existing.append;
            } else blk: {
                if (!try self.matchesExpected(self.client, request)) {
                    self.progress.phase = .aborted;
                    try self.checkpoint();
                    return .aborted;
                }
                const appended = try Stream.apply(&self.arena, self.client, .{ .mutate = .{
                    .work = .{ .append = known_append.req },
                    .payload = known_append.batch,
                } });
                if (appended == .recovering) return .pending;
                if (appended != .operation) return error.InvalidQueryRecord;
                const receipt = appended.operation orelse return error.QueryAppendUnresolved;
                if (receipt != .append or !std.meta.eql(receipt.append.append, known_append.req))
                    return error.QueryAppendUnresolved;
                break :blk receipt.append;
            };
            self.progress.appended = receipt_app;

            // Immediately acquire the idempotent StreamRead pin (`operation(5)`)
            // before checkpointing so no intermediate CPR1 round-trip separates
            // `.append` from `.consume` on finite-retention Streams.
            const stream_target = try request.storage.streamTarget();
            const read_req: p.StreamRead.Request = .{
                .target = stream_target,
                .operation = request.operation(5),
                .group = null,
                .from = receipt_app.first,
                .until = receipt_app.next,
                .timestamp = null,
            };
            const retained = try Stream.apply(&self.arena, self.client, .{ .mutate = .{ .work = .{ .consume = read_req } } });
            if (retained == .recovering) {
                self.progress.phase = .retaining;
                try self.checkpoint();
                return .pending;
            }
            if (retained != .operation) return error.InvalidQueryRecord;
            const acquired = retained.operation orelse return error.QueryReadUnresolved;
            if (acquired != .consume) return error.QueryReadUnresolved;
            try acquired.consume.requireRequest(read_req);
            self.progress.retained = acquired.consume;
            self.progress.phase = .finalizing;
            try self.checkpoint();
        },
        .retaining => {
            const receipt_app = self.progress.appended orelse blk: {
                const known_append = try self.encodeAppend(request);
                const observed = try Stream.apply(&self.arena, self.client, .{ .operation = .{ .append = known_append.req } });
                if (observed == .recovering) return .pending;
                if (observed != .operation) return error.InvalidQueryRecord;
                const r_op = observed.operation orelse return error.QueryAppendUnresolved;
                if (r_op != .append or !std.meta.eql(r_op.append.append, known_append.req))
                    return error.QueryAppendUnresolved;
                self.progress.appended = r_op.append;
                break :blk r_op.append;
            };

            const stream_target = try request.storage.streamTarget();
            const read_req: p.StreamRead.Request = .{
                .target = stream_target,
                .operation = request.operation(5),
                .group = null,
                .from = receipt_app.first,
                .until = receipt_app.next,
                .timestamp = null,
            };
            const retained = try Stream.apply(&self.arena, self.client, .{ .mutate = .{ .work = .{ .consume = read_req } } });
            if (retained == .recovering) return .pending;
            if (retained != .operation) return error.InvalidQueryRecord;
            const acquired = retained.operation orelse return error.QueryReadUnresolved;
            if (acquired != .consume) return error.QueryReadUnresolved;
            try acquired.consume.requireRequest(read_req);
            self.progress.retained = acquired.consume;
            self.progress.phase = .finalizing;
            try self.checkpoint();
        },
        .finalizing => {
            try request.storage.requireDeclared(&self.arena, self.client);
            if (try self.buildFinalPublication(request)) |mutation| {
                self.progress.publication = mutation;
                self.progress.phase = .publishing;
                try self.checkpoint();
            } else {
                self.progress.phase = .releasing_aborted;
                try self.checkpoint();
            }
        },
        .releasing_aborted => {
            if (self.progress.retained) |pin_receipt| {
                const stream_target = try request.storage.streamTarget();
                const rel_req: p.StreamRead.Release = .{
                    .target = stream_target,
                    .operation = request.operation(9),
                    .read = pin_receipt.handle(),
                };
                const result = try Stream.apply(&self.arena, self.client, .{ .mutate = .{ .work = .{ .release = rel_req } } });
                if (result == .recovering) return .pending;
                if (result != .operation) return error.InvalidQueryRecord;
                const rel_receipt = result.operation orelse return error.QueryReadUnresolved;
                if (rel_receipt != .release) return error.QueryReadUnresolved;
                try rel_receipt.release.requireRelease(rel_req);
            }
            self.progress.phase = .aborted;
            try self.checkpoint();
        },
        .publishing => {
            const mutation = self.progress.publication orelse return error.InvalidQueryRecord;
            const known = (try KV.apply(&self.arena, self.client, .{ .operation = mutation.binding })).operation;
            if (known == null) {
                _ = KV.apply(&self.arena, self.client, .{ .mutate = mutation }) catch |err| {
                    if (err == error.KeyConflict or err == error.KeyRevisionConflict) {
                        self.progress.publication = null;
                        self.progress.phase = .finalizing;
                        try self.checkpoint();
                        return .pending;
                    }
                    return err;
                };
            }
            const verified = (try KV.apply(&self.arena, self.client, .{ .operation = mutation.binding })).operation orelse return error.QueryPublicationUnresolved;
            if (!std.meta.eql(verified.binding, mutation.binding) or
                !std.meta.eql(verified.resulting.interpretation, request.storage.control_kv) or
                verified.transaction != null or
                verified.outcome.affected != mutation.changes.len)
                return error.InvalidQueryRecord;
            self.progress.phase = .complete;
            try self.checkpoint();
        },
    }
    return switch (self.progress.phase) {
        .complete => .complete,
        .aborted => .aborted,
        else => .pending,
    };
}

const EncodedAppend = struct {
    req: p.StreamQueue.Append,
    batch: []const u8,
};

fn encodeAppend(self: *Self, request: Request) !EncodedAppend {
    const raw_payload = try request.payload.decode(self.arena.allocator(), r.max_chunk_bytes);
    const member_info = switch (request.work) {
        .upload_part => |up| try self.encodeJson(.{
            .kind = "upload_part",
            .requester = up.requester,
            .upload_id = up.upload_id,
            .ordinal = up.ordinal,
        }),
        .result_segment => |seg| try self.encodeJson(.{
            .kind = "result_segment",
            .job_id = seg.job_id,
            .ordinal = seg.ordinal,
            .row_start = seg.row_start,
            .rows = seg.rows,
        }),
    };
    const cells = [_]f.Types.Values.Cell{
        .{ .value = .{ .atom = .{ .bytes = member_info } } },
        .{ .value = .{ .atom = .{ .bytes = raw_payload } } },
    };
    const stream_target = try request.storage.streamTarget();
    const buffer = try self.arena.allocator().alloc(u8, 256 * 1024);
    const batch_bytes = try r.storage.LogBatch.encode(
        r.streamSchema(stream_target.interpretation.object.object),
        request.operation(4),
        .stream,
        &.{.{ .cells = &cells }},
        buffer,
    );
    return .{
        .req = .{
            .target = stream_target,
            .operation = request.operation(4),
            .kind = .stream,
            .producer = null,
            .rows = 1,
            .payload = r.storage.LogBatch.content(batch_bytes),
        },
        .batch = batch_bytes,
    };
}

fn matchesExpected(self: *Self, priv: c.DirectTableClient, request: Request) !bool {
    switch (request.work) {
        .upload_part => |up| {
            const key = r.uploadKey(up.requester, up.upload_id);
            const read = (try KV.apply(&self.arena, priv, .{ .get = .{
                .object = request.storage.control_kv.object,
                .key = &key,
            } })).value;
            if (!std.meta.eql(read.revision, @as(?f.TableRow.Identity, up.expected_revision))) return false;
            const cell = read.value orelse return false;
            if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidUploadRecord;
            const current = (try p.Json.parseFromSlice(r.UploadRecord, self.arena.allocator(), cell.value.atom.bytes)).value;
            try current.validate();
            return std.mem.eql(u8, &try r.hash("transit.query.direct.upload", current), &try r.hash("transit.query.direct.upload", up.expected_upload));
        },
        .result_segment => |seg| {
            const j_key = r.jobKey(seg.job_id);
            const j_read = (try KV.apply(&self.arena, priv, .{ .get = .{
                .object = request.storage.control_kv.object,
                .key = &j_key,
            } })).value;
            if (!std.meta.eql(j_read.revision, @as(?f.TableRow.Identity, seg.expected_job_revision))) return false;
            const j_cell = j_read.value orelse return false;
            if (j_cell != .value or j_cell.value != .atom or j_cell.value.atom != .bytes) return error.InvalidQueryRecord;
            const current_job = (try p.Json.parseFromSlice(r.JobRecord, self.arena.allocator(), j_cell.value.atom.bytes)).value;
            try current_job.validate();
            if (!std.mem.eql(u8, &try r.hash("transit.query.direct.job", current_job), &try r.hash("transit.query.direct.job", seg.expected_job))) return false;

            const c_key = r.jobCheckpointKey(seg.job_id);
            const c_read = (try KV.apply(&self.arena, priv, .{ .get = .{
                .object = request.storage.control_kv.object,
                .key = &c_key,
            } })).value;
            if (!std.meta.eql(c_read.revision, @as(?f.TableRow.Identity, seg.expected_checkpoint_revision))) return false;
            const c_cell = c_read.value orelse return false;
            if (c_cell != .value or c_cell.value != .atom or c_cell.value.atom != .bytes) return error.InvalidQueryRecord;
            const current_ckpt = (try p.Json.parseFromSlice(r.CheckpointRecord, self.arena.allocator(), c_cell.value.atom.bytes)).value;
            try current_ckpt.validate();
            return std.mem.eql(u8, &try r.hash("transit.query.direct.ckpt", current_ckpt), &try r.hash("transit.query.direct.ckpt", seg.expected_checkpoint));
        },
    }
}

fn buildFinalPublication(self: *Self, request: Request) !?c.DirectKV.Mutation {
    const raw_payload = try request.payload.decode(self.arena.allocator(), r.max_chunk_bytes);
    const appended = self.progress.appended orelse return error.InvalidQueryRecord;
    const retained = self.progress.retained orelse return error.InvalidQueryRecord;
    const stream_target = try request.storage.streamTarget();

    switch (request.work) {
        .upload_part => |up| {
            const h_key = try self.arena.allocator().create([32]u8);
            h_key.* = r.uploadKey(up.requester, up.upload_id);
            const read = (try KV.apply(&self.arena, self.client, .{ .get = .{
                .object = request.storage.control_kv.object,
                .key = h_key,
            } })).value;
            const cell = read.value orelse return null;
            if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidUploadRecord;
            const current = (try p.Json.parseFromSlice(r.UploadRecord, self.arena.allocator(), cell.value.atom.bytes)).value;
            try current.validate();
            if (current.phase != .uploading or current.parts != up.ordinal) return null;

            const part_desc: r.PartDescriptor = .{
                .definition = p.Growth.current_definition,
                .requester = up.requester,
                .upload_id = up.upload_id,
                .ordinal = up.ordinal,
                .bytes = @intCast(raw_payload.len),
                .sha256 = r.sha256(raw_payload),
                .appended = appended,
                .read = retained,
            };
            try part_desc.validate(stream_target);

            var next_up = current;
            next_up.parts += 1;
            next_up.written_bytes += raw_payload.len;
            try next_up.validate();

            const p_key = try self.arena.allocator().create([32]u8);
            p_key.* = r.uploadPartKey(up.requester, up.upload_id, up.ordinal);

            const changes = [_]r.storage.KVPartition.Change{
                .{ .put = .{
                    .key = p_key,
                    .value = .{ .value = .{ .atom = .{ .bytes = try self.encodeJson(part_desc) } } },
                    .expect = .absent,
                } },
                .{ .put = .{
                    .key = h_key,
                    .value = .{ .value = .{ .atom = .{ .bytes = try self.encodeJson(next_up) } } },
                    .expect = .any,
                    .expected_revision = read.revision.?,
                } },
            };
            return try KV.prepareMutation(&self.arena, .{
                .definition = p.Growth.current_definition,
                .identity = request.operation(6),
                .target = request.storage.control_kv.object,
                .action = .insert,
                .expected_definition = request.storage.control_kv,
                .expected_data = null,
                .intent = undefined,
            }, r.control_spec, &changes);
        },
        .result_segment => |seg| {
            const j_key = try self.arena.allocator().create([32]u8);
            j_key.* = r.jobKey(seg.job_id);
            const j_read = (try KV.apply(&self.arena, self.client, .{ .get = .{
                .object = request.storage.control_kv.object,
                .key = j_key,
            } })).value;
            const j_cell = j_read.value orelse return null;
            if (j_cell != .value or j_cell.value != .atom or j_cell.value.atom != .bytes) return error.InvalidQueryRecord;
            const current_job = (try p.Json.parseFromSlice(r.JobRecord, self.arena.allocator(), j_cell.value.atom.bytes)).value;
            try current_job.validate();
            if (current_job.phase != .capturing) return null;

            const c_key = try self.arena.allocator().create([32]u8);
            c_key.* = r.jobCheckpointKey(seg.job_id);
            const c_read = (try KV.apply(&self.arena, self.client, .{ .get = .{
                .object = request.storage.control_kv.object,
                .key = c_key,
            } })).value;
            const c_cell = c_read.value orelse return null;
            if (c_cell != .value or c_cell.value != .atom or c_cell.value.atom != .bytes) return error.InvalidQueryRecord;
            const current_ckpt = (try p.Json.parseFromSlice(r.CheckpointRecord, self.arena.allocator(), c_cell.value.atom.bytes)).value;
            try current_ckpt.validate();
            if (current_ckpt.segments != seg.ordinal) return null;

            const arrow_digest = r.sha256(raw_payload);
            const new_chain = r.SegmentRecord.computeChain(
                current_ckpt.chain,
                seg.job_id,
                seg.ordinal,
                seg.row_start,
                seg.rows,
                @intCast(raw_payload.len),
                arrow_digest,
            );
            const seg_rec: r.SegmentRecord = .{
                .definition = p.Growth.current_definition,
                .job_id = seg.job_id,
                .ordinal = seg.ordinal,
                .row_start = seg.row_start,
                .rows = seg.rows,
                .bytes = @intCast(raw_payload.len),
                .arrow_digest = arrow_digest,
                .appended = appended,
                .read = retained,
                .chain = new_chain,
            };
            try seg_rec.validate(stream_target);

            var next_ckpt = seg.next_checkpoint;
            next_ckpt.chain = new_chain;
            try next_ckpt.validate();

            const s_key = try self.arena.allocator().create([32]u8);
            s_key.* = r.jobSegmentKey(seg.job_id, seg.ordinal);

            if (seg.mark_captured) {
                var next_job = current_job;
                next_job.phase = .captured;
                try next_job.validate();
                const changes = [_]r.storage.KVPartition.Change{
                    .{ .put = .{
                        .key = s_key,
                        .value = .{ .value = .{ .atom = .{ .bytes = try self.encodeJson(seg_rec) } } },
                        .expect = .absent,
                    } },
                    .{ .put = .{
                        .key = c_key,
                        .value = .{ .value = .{ .atom = .{ .bytes = try self.encodeJson(next_ckpt) } } },
                        .expect = .any,
                        .expected_revision = c_read.revision.?,
                    } },
                    .{ .put = .{
                        .key = j_key,
                        .value = .{ .value = .{ .atom = .{ .bytes = try self.encodeJson(next_job) } } },
                        .expect = .any,
                        .expected_revision = j_read.revision.?,
                    } },
                };
                return try KV.prepareMutation(&self.arena, .{
                    .definition = p.Growth.current_definition,
                    .identity = request.operation(6),
                    .target = request.storage.control_kv.object,
                    .action = .insert,
                    .expected_definition = request.storage.control_kv,
                    .expected_data = null,
                    .intent = undefined,
                }, r.control_spec, &changes);
            } else {
                const changes = [_]r.storage.KVPartition.Change{
                    .{ .put = .{
                        .key = s_key,
                        .value = .{ .value = .{ .atom = .{ .bytes = try self.encodeJson(seg_rec) } } },
                        .expect = .absent,
                    } },
                    .{ .put = .{
                        .key = c_key,
                        .value = .{ .value = .{ .atom = .{ .bytes = try self.encodeJson(next_ckpt) } } },
                        .expect = .any,
                        .expected_revision = c_read.revision.?,
                    } },
                };
                return try KV.prepareMutation(&self.arena, .{
                    .definition = p.Growth.current_definition,
                    .identity = request.operation(6),
                    .target = request.storage.control_kv.object,
                    .action = .insert,
                    .expected_definition = request.storage.control_kv,
                    .expected_data = null,
                    .intent = undefined,
                }, r.control_spec, &changes);
            }
        },
    }
}

/// Reads back the raw payload bytes of a committed upload part or result segment
/// from `payload_stream` using its retained `StreamRead.Receipt`. When the
/// caller's principal differs from the pin owner (e.g., worker reading an
/// uploaded bundle or requester reading a result segment), acquires and releases
/// a short-lived `StreamRead` over the pinned `[from, until)` range.
pub fn readChunkPayload(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    read_receipt: p.StreamRead.Receipt,
    expected_sha256: [32]u8,
    expected_bytes: u32,
) ![]const u8 {
    try read_receipt.validate();
    var temp_rel: ?p.StreamRead.Release = null;
    defer if (temp_rel) |rel| {
        _ = Stream.apply(arena, client, .{ .mutate = .{
            .work = .{ .release = rel },
            .payload = null,
        } }) catch {};
    };

    const read_handle: p.StreamRead.Handle = if (read_receipt.request.operation.principal == client.connection.principal)
        read_receipt.handle()
    else blk: {
        var rand_bytes: [6]u8 = undefined;
        try client.authority.http.io.randomSecure(&rand_bytes);
        const low48 = std.mem.readInt(u48, &rand_bytes, .little);
        const base_op: u64 = (@as(u64, 3) << 56) | (@as(u64, low48) << 1);
        const consume_req: p.StreamRead.Request = .{
            .target = read_receipt.request.target,
            .operation = .{
                .scope = client.connection.scope,
                .principal = client.connection.principal,
                .operation = base_op,
            },
            .group = null,
            .from = read_receipt.request.from,
            .until = read_receipt.until,
            .timestamp = null,
        };
        const c_res = try Stream.apply(arena, client, .{ .mutate = .{
            .work = .{ .consume = consume_req },
            .payload = null,
        } });
        if (c_res != .operation or c_res.operation == null or c_res.operation.? != .consume)
            return error.MissingStreamChunk;
        const h = c_res.operation.?.consume.handle();
        temp_rel = .{
            .target = read_receipt.request.target,
            .operation = .{
                .scope = client.connection.scope,
                .principal = client.connection.principal,
                .operation = base_op + 1,
            },
            .read = h,
        };
        break :blk h;
    };

    const cur_res = try Stream.apply(arena, client, .{ .cursor = .{
        .target = read_receipt.request.target,
        .read = read_handle,
    } });
    if (cur_res != .cursor) return error.MissingStreamChunk;
    const res = try Stream.apply(arena, client, .{ .page = .{
        .cursor = cur_res.cursor,
        .limits = .{ .rows = 1, .encoded_bytes = @max(@as(u32, 4096), expected_bytes + 4096) },
    } });
    if (res != .page or res.page.rows.len != 1) return error.MissingStreamChunk;
    const row = res.page.rows[0];
    if (row.offset != read_receipt.request.from or row.tombstone or row.value.cells.len != 2)
        return error.InvalidStreamChunk;
    const payload_cell = row.value.cells[1];
    if (payload_cell != .value or payload_cell.value != .atom or payload_cell.value.atom != .bytes)
        return error.InvalidStreamChunk;
    const bytes = payload_cell.value.atom.bytes;
    if (bytes.len != expected_bytes or !std.mem.eql(u8, &r.sha256(bytes), &expected_sha256))
        return error.InvalidResultDigest;
    return bytes;
}
