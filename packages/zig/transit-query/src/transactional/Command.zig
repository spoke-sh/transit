//! Typed DirectQueue work commands and STE1 .reply completion payloads for
//! transactional retained Query workers.
const std = @import("std");
const root = @import("root.zig");
const retained = root.direct.retained;
const r = retained.Records;
const station = root.station;
const c = r.c;
const p = r.p;
const d = r.d;
const w = r.w;
const Queue = c.DirectQueueClient;

pub const Action = union(enum) {
    submit: struct {
        requester: u64,
        upload_id: u64,
        reply: ?r.ReplyTarget = null,
    },
    cancel: struct {
        requester: u64,
    },
    retire: struct {
        requester: u64,
    },
    retry_cleanup: struct {
        requester: u64,
    },
    authorize_cleanup: struct {
        requester: u64,
        source_ordinal: u32,
        closure: w.Binary,
    },
};

pub const Command = struct {
    definition: p.Growth.Definition,
    job_id: u64,
    action: Action,

    pub fn validate(self: Command, allocator: std.mem.Allocator) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try r.identity(self.job_id);
        switch (self.action) {
            .submit => |sub| {
                try r.identity(sub.requester);
                try r.identity(sub.upload_id);
                if (sub.reply) |rep| try rep.validate();
            },
            .cancel => |can| try r.identity(can.requester),
            .retire => |ret| try r.identity(ret.requester),
            .retry_cleanup => |rc| try r.identity(rc.requester),
            .authorize_cleanup => |ac| {
                try r.identity(ac.requester);
                const raw = try ac.closure.decode(allocator, c.DirectReadDelegation.Closure.encoded_bytes);
                defer allocator.free(raw);
                if (raw.len != c.DirectReadDelegation.Closure.encoded_bytes) return error.InvalidReadDelegation;
                _ = try c.DirectReadDelegation.Closure.decode(raw[0..c.DirectReadDelegation.Closure.encoded_bytes]);
            },
        }
    }
};

pub const Completion = struct {
    definition: p.Growth.Definition,
    job_id: u64,
    correlation: u64,
    phase: r.JobPhase,
    manifest_sha256: ?[32]u8 = null,
    rows: u64 = 0,
    segments: u64 = 0,
    result_bytes: u64 = 0,
    failure: ?r.Failure = null,

    pub fn validate(self: Completion) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try r.identity(self.job_id);
        try r.identity(self.correlation);
        if (!self.phase.terminal()) return error.InvalidQueryRecord;
        if (self.failure) |fail| try fail.validate();
    }
};

pub fn queueSchema(object: u64) r.f.TableSchema.Schema {
    return station.Runner.logSchema(object);
}

/// Appends one `key_fifo` command keyed by `cmd.job_id` to `work_queue`.
pub fn enqueue(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    work_queue: p.StreamQueue.Partition,
    op_id: u64,
    cmd: Command,
) !p.StreamQueue.AppendReceipt {
    try cmd.validate(arena.allocator());
    if (cmd.job_id > std.math.maxInt(i64)) return error.InvalidQueryIdentity;

    const payload_bytes = try p.Json.valueAllocBounded(arena.allocator(), cmd, r.max_record_bytes);
    const cells = [_]r.f.Types.Values.Cell{
        .{ .value = .{ .atom = .{ .signed = @intCast(cmd.job_id) } } },
        .{ .value = .{ .atom = .{ .bytes = payload_bytes } } },
    };
    const op: d.Operation = .{
        .scope = client.connection.scope,
        .principal = client.connection.principal,
        .operation = op_id,
    };
    const batch_buf = try arena.allocator().alloc(u8, 128 * 1024);
    const batch = try r.storage.LogBatch.encode(
        queueSchema(work_queue.interpretation.object.object),
        op,
        .queue,
        &.{.{ .cells = &cells, .visible_ms = 0 }},
        batch_buf,
    );
    const append_req: p.StreamQueue.Append = .{
        .target = work_queue,
        .operation = op,
        .kind = .queue,
        .producer = null,
        .rows = 1,
        .payload = r.storage.LogBatch.content(batch),
    };
    const known = try Queue.apply(arena, client, .{ .operation = .{ .enqueue = append_req } });
    if (known == .operation and known.operation != null and known.operation.? == .enqueue)
        return known.operation.?.enqueue;
    const res = try Queue.apply(arena, client, .{ .mutate = .{
        .work = .{ .enqueue = append_req },
        .payload = batch,
    } });
    if (res != .operation or res.operation == null or res.operation.? != .enqueue)
        return error.QueueAppendUnresolved;
    return res.operation.?.enqueue;
}
