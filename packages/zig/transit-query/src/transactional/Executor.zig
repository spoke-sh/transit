//! Transactional retained Query worker executor: drains pending SOR1/CPR1
//! tokens, claims key_fifo DirectQueue commands (`submit`, `cancel`, `retire`,
//! `retry_cleanup`, `authorize_cleanup`), advances active Table/KV/relational
//! captures via `transit_query_direct.retained`, and delivers atomic STE1
//! `.reply` completions to transactional Station caller inboxes.
const std = @import("std");
const root = @import("root.zig");
const cmd_mod = @import("Command.zig");
const retained = root.direct.retained;
const r = retained.Records;
const Upload = retained.Upload;
const Pin = retained.Pin;
const Capture = retained.Capture;
const Result = retained.Result;
const station = root.station;
const c = r.c;
const f = r.f;
const p = r.p;
const d = r.d;
const g = p.Growth;
const KV = c.DirectKVClient;
const Queue = c.DirectQueueClient;

pub const max_slots: u8 = 16;

pub const Config = struct {
    client: c.DirectTableClient,
    io: std.Io,
    storage: r.Storage,
    work_queue: p.StreamQueue.Partition,
    account: [32]u8,
    worker_pid: u64 = 0,
    generation: u64 = 0,
    code: u32 = 1,
    workload: ?[32]u8 = null,
    lease_ms: u64 = 30000,
    max_active_slots: u8 = 4,
    adapter_budget: usize = r.adapter_memory_bytes,
    arrow_workspace: []u8,
    cancellation: *const f.execution.Cancellation,
    fault: Capture.StepFault = .none,
};

pub const StepOutcome = union(enum) {
    idle,
    command_applied: struct {
        job_id: u64,
        action: std.meta.Tag(cmd_mod.Action),
    },
    job_stepped: struct {
        job_id: u64,
        status: Capture.StepStatus,
    },
};

const ClaimedCommand = struct {
    claim: p.StreamQueue.ClaimReceipt,
    lease: p.StreamQueue.Lease,
    command: cmd_mod.Command,
};

const PendingClaim = struct {
    claim: p.StreamQueue.ClaimReceipt,
    lease: p.StreamQueue.Lease,
    command: cmd_mod.Command,
    closure_buf: [128]u8 = undefined,
    closure_len: u8 = 0,

    fn fromClaimed(claimed: ClaimedCommand) !PendingClaim {
        var out: PendingClaim = .{
            .claim = claimed.claim,
            .lease = claimed.lease,
            .command = claimed.command,
        };
        if (out.command.action == .authorize_cleanup) {
            const b64 = out.command.action.authorize_cleanup.closure.base64;
            if (b64.len > out.closure_buf.len) return error.InvalidReadDelegation;
            @memcpy(out.closure_buf[0..b64.len], b64);
            out.closure_len = @intCast(b64.len);
            out.command.action.authorize_cleanup.closure.base64 = &.{};
        }
        return out;
    }

    fn asClaimed(self: *const PendingClaim) ClaimedCommand {
        var cmd = self.command;
        if (cmd.action == .authorize_cleanup) {
            cmd.action.authorize_cleanup.closure.base64 = self.closure_buf[0..self.closure_len];
        }
        return .{
            .claim = self.claim,
            .lease = self.lease,
            .command = cmd,
        };
    }
};

const Self = @This();

allocator: std.mem.Allocator,
config: Config,
local_counter: u16 = 0,
process_prefix: ?u64 = null,
slots: [max_slots]?u64 = @splat(null),
active_slots: u8 = 0,
peak_active_slots: u8 = 0,
completed_jobs: u64 = 0,
slot_cursor: u8 = 0,
active_cursor: ?u64 = null,
recovery_complete: bool = false,
wrapped_recovery: bool = false,
tokens_recovered: bool = false,
pending_receipt: ?p.StreamQueue.ClaimReceipt = null,
pending_claim: ?PendingClaim = null,

pub fn init(allocator: std.mem.Allocator, config: Config) Self {
    return .{
        .allocator = allocator,
        .config = config,
    };
}

pub fn initChecked(allocator: std.mem.Allocator, config: Config) !Self {
    const self = init(allocator, config);
    try self.validateConfig();
    return self;
}

pub fn validateConfig(self: *const Self) !void {
    if (self.config.max_active_slots == 0 or self.config.max_active_slots > max_slots)
        return error.InvalidActiveSlotBudget;
}

pub fn isQuiescent(self: *const Self) bool {
    return self.tokens_recovered and self.recovery_complete and self.active_slots == 0 and self.pending_claim == null and self.pending_receipt == null;
}

pub fn resetRecovery(self: *Self) void {
    self.tokens_recovered = false;
    self.recovery_complete = false;
    self.wrapped_recovery = false;
    self.active_cursor = null;
}

fn findSlot(self: *const Self, job_id: u64) ?u8 {
    for (self.slots[0..self.config.max_active_slots], 0..) |maybe_jid, idx| {
        if (maybe_jid) |jid| if (jid == job_id) return @intCast(idx);
    }
    return null;
}

fn insertSlot(self: *Self, job_id: u64) ?u8 {
    if (self.findSlot(job_id)) |existing| return existing;
    for (self.slots[0..self.config.max_active_slots], 0..) |maybe_jid, idx| {
        if (maybe_jid == null) {
            self.slots[idx] = job_id;
            self.active_slots += 1;
            if (self.active_slots > self.peak_active_slots) self.peak_active_slots = self.active_slots;
            return @intCast(idx);
        }
    }
    return null;
}

fn clearSlot(self: *Self, idx: u8) void {
    if (self.slots[idx] != null) {
        self.slots[idx] = null;
        self.active_slots -= 1;
    }
}

fn op(self: *const Self, id: u64) d.Operation {
    return .{
        .scope = self.config.client.connection.scope,
        .principal = self.config.client.connection.principal,
        .operation = id,
    };
}

fn dynamicOpId(self: *Self, arena: *std.heap.ArenaAllocator) !u64 {
    _ = arena;
    if (self.process_prefix == null or self.local_counter == 0) {
        var bytes: [5]u8 = undefined;
        try self.config.io.randomSecure(&bytes);
        self.process_prefix = std.mem.readInt(u40, &bytes, .little) & 0x7_FFFF_FFFF;
        self.local_counter = 64;
    }
    const seq = self.local_counter;
    self.local_counter +%= 64;
    return (@as(u64, 1) << 51) | (self.process_prefix.? << 16) | @as(u64, seq);
}

fn isCapacityRefusal(self: *const Self, err: anyerror) bool {
    return err == error.AuthorityUnavailable and
        (self.config.client.service.last_rejection == .HttpCapacity or
            self.config.client.service.last_rejection == .ControlCapacity or
            self.config.client.authority.last_rejection == .HttpCapacity or
            self.config.client.authority.last_rejection == .ControlCapacity);
}

fn isClockRefusal(self: *const Self, err: anyerror) bool {
    return err == error.AuthorityUnavailable and
        (self.config.client.service.last_rejection == .ClockUnavailable or
            self.config.client.authority.last_rejection == .ClockUnavailable);
}

fn isTransientTransport(self: *const Self, err: anyerror) bool {
    return self.config.client.service.contended(err) or
        self.config.client.authority.contended(err) or
        self.isCapacityRefusal(err) or
        self.isClockRefusal(err);
}

fn sleepRetry(self: *const Self, attempt: usize) !void {
    if (self.config.client.service.local == null) {
        const ms: u32 = @intCast(@min(@as(usize, 100), 25 * (attempt + 1)));
        try self.config.io.sleep(.fromMilliseconds(ms), .awake);
    }
}

fn retryCall(self: *const Self, comptime func: anytype, args: std.meta.ArgsTuple(@TypeOf(func))) @typeInfo(@TypeOf(func)).@"fn".return_type.? {
    var last_err: anyerror = error.AuthorityUnavailable;
    for (0..32) |attempt| {
        return @call(.auto, func, args) catch |err| {
            if (!self.isTransientTransport(err)) return err;
            last_err = err;
            if (self.isClockRefusal(err)) {
                if (self.config.client.service.local == null) {
                    try self.config.io.sleep(.fromMilliseconds(250), .awake);
                }
            } else if (attempt > 0) {
                try self.sleepRetry(attempt);
            }
            continue;
        };
    }
    return last_err;
}

fn retryCapacity(self: *const Self, comptime func: anytype, args: std.meta.ArgsTuple(@TypeOf(func))) @typeInfo(@TypeOf(func)).@"fn".return_type.? {
    var last_err: anyerror = error.AuthorityUnavailable;
    for (0..16) |attempt| {
        return @call(.auto, func, args) catch |err| {
            if (!self.isCapacityRefusal(err)) return err;
            last_err = err;
            try self.sleepRetry(attempt);
            continue;
        };
    }
    return last_err;
}

fn applyKV(self: *const Self, arena: *std.heap.ArenaAllocator, action: KV.Action) !KV.Result {
    return self.retryCall(KV.apply, .{ arena, self.config.client, action });
}

fn applyQueue(self: *const Self, arena: *std.heap.ArenaAllocator, action: Queue.Action) !Queue.Result {
    for (0..64) |_| {
        const res = try self.retryCall(Queue.apply, .{ arena, self.config.client, action });
        if (res != .recovering) return res;
    }
    return error.QueryStepBudget;
}

pub fn verifyWorkerFence(self: *const Self) !void {
    if (self.config.worker_pid == 0) return;
    if (self.config.generation == 0) return error.MissingActivation;
    const res = blk: {
        var last_err: anyerror = error.AuthorityUnavailable;
        for (0..16) |attempt| {
            break :blk self.config.client.authority.query(.{
                .realm = self.config.client.connection.scope.realm,
                .principal = self.config.client.connection.principal,
                .kind = .{ .process = self.config.worker_pid },
            }, self.config.client.key) catch |err| {
                if (!self.isTransientTransport(err)) return err;
                last_err = err;
                if (attempt > 0) try self.sleepRetry(attempt);
                continue;
            };
        }
        return last_err;
    };
    const proc = res.body.process.process;
    if (proc.lifecycle != .running or
        proc.owner != self.config.client.connection.principal or
        proc.generation != self.config.generation)
        return error.StaleActivation;
    if (proc.settle_before_ms) |cutoff| {
        const now_ms: u64 = @intCast(std.Io.Clock.real.now(self.config.io).toMilliseconds());
        if (now_ms >= cutoff) return error.StaleActivation;
    }
}

fn executionPrerequisite(self: *const Self) ?p.Transaction.Execution {
    if (self.config.worker_pid == 0) return null;
    return .{
        .realm = self.config.client.connection.scope.realm,
        .pid = self.config.worker_pid,
        .principal = self.config.client.connection.principal,
        .generation = self.config.generation,
        .code = self.config.code,
        .workload = self.config.workload,
        .input = null,
    };
}

fn loadClaimedCommand(self: *const Self, arena: *std.heap.ArenaAllocator, claim: p.StreamQueue.ClaimReceipt) !ClaimedCommand {
    const cursor: p.QueueRead.Cursor = .{ .receipt = claim, .next = 0 };
    const page_res = try self.applyQueue(arena, .{ .page = .{
        .cursor = cursor,
        .limits = .{ .rows = 1, .encoded_bytes = 64 * 1024 },
    } });
    if (page_res != .page or page_res.page.rows.len != 1) return error.QueueClaimUnavailable;
    const row = page_res.page.rows[0];
    if (row.value.cells.len != 2 or
        row.value.cells[0] != .value or row.value.cells[0].value != .atom or row.value.cells[0].value.atom != .signed or
        row.value.cells[0].value.atom.signed <= 0 or
        row.value.cells[1] != .value or row.value.cells[1].value != .atom or row.value.cells[1].value.atom != .bytes)
        return error.InvalidQueueCommand;
    const key_job_id: u64 = @intCast(row.value.cells[0].value.atom.signed);
    const cmd = (try p.Json.parseFromSlice(cmd_mod.Command, arena.allocator(), row.value.cells[1].value.atom.bytes)).value;
    try cmd.validate(arena.allocator());
    if (cmd.job_id != key_job_id) return error.InvalidQueueCommand;
    return .{
        .claim = claim,
        .lease = row.lease.original,
        .command = cmd,
    };
}

fn claimOneCommand(self: *Self, arena: *std.heap.ArenaAllocator) !?ClaimedCommand {
    if (self.pending_receipt == null) {
        const op_id = try self.dynamicOpId(arena);
        const claim_req: p.StreamQueue.Claim = .{
            .target = self.config.work_queue,
            .operation = self.op(op_id),
            .maximum = 1,
            .lease_ms = self.config.lease_ms,
            .predicate = null,
        };
        const res = try self.applyQueue(arena, .{ .mutate = .{ .work = .{ .claim = claim_req } } });
        if (res != .operation or res.operation == null or res.operation.?.claim.rows == 0) return null;
        self.pending_receipt = res.operation.?.claim;
    }
    const loaded = try self.loadClaimedCommand(arena, self.pending_receipt.?);
    self.pending_receipt = null;
    return loaded;
}

fn settleAndReleaseClaim(self: *Self, arena: *std.heap.ArenaAllocator, claimed: ClaimedCommand) !void {
    const base_op = claimed.claim.claim.operation.operation;
    const ack: p.StreamQueue.Settlement = .{
        .operation = self.op(base_op + 1),
        .lease = claimed.lease,
        .action = .ack,
    };
    const known_ack = try self.applyQueue(arena, .{ .operation = .{ .settle = ack } });
    if (known_ack != .operation or known_ack.operation == null) {
        _ = try self.applyQueue(arena, .{ .mutate = .{ .work = .{ .settle = ack } } });
    }
    const rel: p.QueueRead.Release = .{
        .operation = self.op(base_op + 2),
        .claim = claimed.claim,
    };
    _ = try self.applyQueue(arena, .{ .mutate = .{ .work = .{ .release = rel } } });
}

fn recordAdmissionFailure(
    self: *Self,
    arena: *std.heap.ArenaAllocator,
    op_id: u64,
    job_id: u64,
    requester: u64,
    upload_id: u64,
    reply: ?r.ReplyTarget,
    failure: r.Failure,
) !void {
    if (try Capture.inspectJob(arena, self.config.client, self.config.storage, job_id) != null) {
        _ = try self.deliverReplyIfNeeded(arena, job_id);
        return;
    }
    const up_snap = (try Upload.inspect(arena, self.config.client, self.config.storage, requester, upload_id)) orelse return;
    var correlation: u64 = job_id;
    if (Upload.readBundleBounded(self.allocator, self.config.client, self.config.storage, requester, upload_id, self.config.adapter_budget)) |loaded| {
        var b = loaded;
        defer b.arena.deinit();
        correlation = b.bundle.correlation;
    } else |_| {}

    const job_rec: r.JobRecord = .{
        .definition = g.current_definition,
        .job_id = job_id,
        .requester = requester,
        .upload_id = upload_id,
        .bundle_bytes = up_snap.record.total_bytes,
        .bundle_sha256 = up_snap.record.expected_sha256,
        .correlation = correlation,
        .policy_revision = 1,
        .source_count = 1,
        .unique_pins = 1,
        .acquired_pins = 0,
        .phase = if (failure.denied()) .denied else .failed,
        .failure = failure,
        .reply = reply,
    };
    try job_rec.validate();

    const j_tomb_key = try arena.allocator().create([32]u8);
    j_tomb_key.* = r.jobTombstoneKey(job_id);
    const j_key = try arena.allocator().create([32]u8);
    j_key.* = r.jobKey(job_id);

    const mutation = try KV.prepareMutation(arena, .{
        .definition = g.current_definition,
        .identity = self.op(op_id),
        .target = self.config.storage.control_kv.object,
        .action = .insert,
        .expected_definition = self.config.storage.control_kv,
        .expected_data = null,
        .intent = undefined,
    }, r.control_spec, &.{
        .{ .put = .{
            .key = j_tomb_key,
            .value = .{ .value = .{ .atom = .{ .bytes = "tombstone" } } },
            .expect = .any,
        } },
        .{ .put = .{
            .key = j_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), job_rec, r.max_record_bytes) } } },
            .expect = .absent,
        } },
    });
    const known = (try self.applyKV(arena, .{ .operation = mutation.binding })).operation;
    if (known == null) {
        _ = try self.applyKV(arena, .{ .mutate = mutation });
    }
    _ = try self.deliverReplyIfNeeded(arena, job_id);
}

fn deliverReplyIfNeeded(self: *Self, arena: *std.heap.ArenaAllocator, job_id: u64) !bool {
    const j_snap = (try self.retryCall(Capture.inspectJob, .{ arena, self.config.client, self.config.storage, job_id })) orelse return false;
    const job = j_snap.record;
    if (!job.phase.terminal()) return false;
    if (job.phase == .retired or job.reply == null or job.reply_sent) return true;
    const reply = job.reply.?;

    var comp: cmd_mod.Completion = .{
        .definition = g.current_definition,
        .job_id = job.job_id,
        .correlation = reply.correlation,
        .phase = job.phase,
        .failure = job.failure,
    };
    if (job.phase == .complete) {
        const mf = try self.retryCall(Result.readManifest, .{ arena, self.config.client, self.config.storage, job_id });
        comp.manifest_sha256 = try mf.fingerprint();
        comp.rows = mf.rows;
        comp.segments = mf.segments;
        comp.result_bytes = mf.result_bytes;
    }
    try comp.validate();

    const tx_client: c.DirectTransactionClient = .{ .catalog = self.config.client };
    const kv_op = self.op(Capture.stepOpBase(job_id, 950, @backingInt(job.phase)) + 3);
    var targets = [1]p.Transaction.Target{
        .{ .object = reply.queue.interpretation.object, .kind = .queue, .partition = reply.queue.partition },
    };

    var reply_committed = false;
    for (0..16) |attempt| {
        const sub_key = (@as(u64, @backingInt(job.phase)) << 8) | @as(u64, @intCast(attempt));
        const base_op = Capture.stepOpBase(job_id, 951, sub_key);
        const begin_op = self.op(base_op + 1);
        const settle_op = self.op(base_op + 2);
        const log_op = self.op(base_op + 4);
        const tx_key = try r.tokenKey(self.config.client.connection, self.config.account, begin_op);

        _ = try self.retryCall(c.DirectTransactionClient.begin, .{ tx_client, .{
            .key = tx_key,
            .fingerprint = try r.hash("transit.query.direct.reply-tx.v1", .{
                .job_id = job_id,
                .phase = job.phase,
                .attempt = attempt,
            }),
            .operation = begin_op,
            .namespace = self.config.storage.namespace,
            .mode = .serializable,
            .selection = .{ .explicit_objects = &targets },
            .limits = c.DirectTransaction.default_limits,
            .deadline = null,
            .execution = self.executionPrerequisite(),
            .budget = .{},
        } });

        const inspect_0 = try self.retryCall(c.DirectTransactionClient.inspect, .{ tx_client, tx_key });
        if (inspect_0.observation != .decided) {
            if (!inspect_0.acquired) {
                _ = try self.retryCall(c.DirectTransactionClient.acquire, .{ tx_client, tx_key });
            }
            const status_1 = try self.retryCall(c.DirectTransactionClient.inspect, .{ tx_client, tx_key });
            if (status_1.last_statement == 0) {
                const comp_bytes = try p.Json.valueAllocBounded(arena.allocator(), comp, r.max_record_bytes);
                const env: station.Envelope = .{
                    .kind = .reply,
                    .correlation = reply.correlation,
                    .payload = comp_bytes,
                };
                const env_bytes = try env.encodeAlloc(arena.allocator());
                const cells = [_]f.Types.Values.Cell{
                    .{ .value = .{ .atom = .{ .signed = @intCast(reply.caller_pid) } } },
                    .{ .value = .{ .atom = .{ .bytes = env_bytes } } },
                };
                const batch_buf = try arena.allocator().alloc(u8, 128 * 1024);
                const batch = try r.storage.LogBatch.encode(
                    station.Runner.logSchema(reply.queue.interpretation.object.object),
                    log_op,
                    .queue,
                    &.{.{ .cells = &cells, .visible_ms = 0 }},
                    batch_buf,
                );
                const staged_log = try self.retryCapacity(c.DirectTransactionClient.stageLog, .{
                    tx_client,
                    tx_key,
                    status_1.revision,
                    1,
                    .{ .append = .{
                        .target = reply.queue,
                        .operation = log_op,
                        .kind = .queue,
                        .producer = null,
                        .rows = 1,
                        .payload = r.storage.LogBatch.content(batch),
                    } },
                    try c.DirectTableProtocol.Binary.encode(arena.allocator(), batch),
                });
                _ = try self.retryCall(c.DirectTransactionClient.executeLog, .{ tx_client, tx_key, staged_log });
            }
        }

        var decided_committed: ?bool = if (inspect_0.observation == .decided)
            (inspect_0.observation.decided.outcome == .committed)
        else
            null;
        var cleaned = inspect_0.observation == .decided and inspect_0.cleanup_complete;

        if (!cleaned) {
            for (0..32) |_| {
                const settled = try self.retryCall(c.DirectTransactionClient.settle, .{ tx_client, tx_key, settle_op, .commit, 32 });
                if (settled.observation == .decided) {
                    decided_committed = settled.observation.decided.outcome == .committed;
                }
                if (settled.cleanup_complete) {
                    cleaned = true;
                    break;
                }
            }
        }
        if (!cleaned or decided_committed == null) return error.QueryReplyUnresolved;
        if (decided_committed.?) {
            reply_committed = true;
            break;
        }
        // Proved `.aborted` (e.g. concurrent reply appended to `reply.queue`
        // between `acquire` and `settle`): retry cleanly with `attempt + 1`.
    }
    if (!reply_committed) return error.TransactionAborted;

    // Mark `reply_sent = true` on `control_kv` only AFTER `reply.queue`'s
    // transaction barrier has reached `cleanup_complete`, keeping `control_kv`
    // free of transaction preparation barriers during concurrent uploads/reads.
    var next_job = job;
    next_job.reply_sent = true;
    try next_job.validate();

    const j_key = try arena.allocator().create([32]u8);
    j_key.* = r.jobKey(job_id);
    const kv_mutation = try KV.prepareMutation(arena, .{
        .definition = g.current_definition,
        .identity = kv_op,
        .target = self.config.storage.control_kv.object,
        .action = .insert,
        .expected_definition = self.config.storage.control_kv,
        .expected_data = null,
        .intent = undefined,
    }, r.control_spec, &.{
        .{ .put = .{
            .key = j_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_job, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = j_snap.revision,
        } },
    });
    const known_kv = (try self.applyKV(arena, .{ .operation = kv_mutation.binding })).operation;
    if (known_kv == null) {
        _ = try self.applyKV(arena, .{ .mutate = kv_mutation });
    }
    return true;
}

fn applyCommand(self: *Self, arena: *std.heap.ArenaAllocator, claimed: ClaimedCommand) !void {
    const cmd = claimed.command;
    const base_op = claimed.claim.claim.operation.operation;
    switch (cmd.action) {
        .submit => |sub| {
            _ = Capture.submit(
                self.allocator,
                self.config.client,
                self.config.storage,
                base_op + 3,
                cmd.job_id,
                sub.requester,
                sub.upload_id,
                sub.reply,
                self.config.adapter_budget,
            ) catch |err| {
                if (c.client.Client.unavailable(err)) return err;
                if (r.Failure.fromError(err, .admission)) |fail| {
                    try self.recordAdmissionFailure(arena, base_op + 4, cmd.job_id, sub.requester, sub.upload_id, sub.reply, fail);
                    try self.settleAndReleaseClaim(arena, claimed);
                    return;
                }
                return err;
            };
            _ = try self.deliverReplyIfNeeded(arena, cmd.job_id);
            try self.settleAndReleaseClaim(arena, claimed);
        },
        .cancel => {
            _ = Capture.cancel(arena, self.config.client, self.config.storage, base_op + 3, cmd.job_id) catch |err| switch (err) {
                error.QueryAlreadyTerminal, error.QueryNotFound => {},
                else => return err,
            };
            _ = try self.deliverReplyIfNeeded(arena, cmd.job_id);
            try self.settleAndReleaseClaim(arena, claimed);
        },
        .retire => {
            _ = try Capture.retire(arena, self.config.client, self.config.storage, base_op + 3, cmd.job_id);
            _ = try Capture.retryCleanup(arena, self.config.client, self.config.storage, base_op + 4, cmd.job_id);
            for (0..20) |drain_i| {
                const drained = try Capture.drainRetired(
                    arena,
                    self.config.client,
                    self.config.storage,
                    base_op + 40 + drain_i,
                    cmd.job_id,
                );
                if (drained) break;
            }
            try self.settleAndReleaseClaim(arena, claimed);
        },
        .retry_cleanup => {
            _ = try Capture.retryCleanup(
                arena,
                self.config.client,
                self.config.storage,
                base_op + 3,
                cmd.job_id,
            );
            try self.settleAndReleaseClaim(arena, claimed);
        },
        .authorize_cleanup => |ac| {
            const raw = try ac.closure.decode(arena.allocator(), c.DirectReadDelegation.Closure.encoded_bytes);
            const closure = try c.DirectReadDelegation.Closure.decode(raw[0..c.DirectReadDelegation.Closure.encoded_bytes]);
            _ = try Pin.authorizeCleanup(
                arena,
                self.config.client,
                self.config.storage,
                base_op + 3,
                cmd.job_id,
                ac.source_ordinal,
                closure,
            );
            _ = try Capture.retryCleanup(
                arena,
                self.config.client,
                self.config.storage,
                base_op + 4,
                cmd.job_id,
            );
            try self.settleAndReleaseClaim(arena, claimed);
        },
    }
}

fn fillRecoverySlots(self: *Self, arena: *std.heap.ArenaAllocator) !void {
    var active_buf: [8]u64 = undefined;
    while (!self.recovery_complete and self.active_slots < self.config.max_active_slots) {
        const start_cursor = self.active_cursor;
        const active_jobs = try Capture.listActiveJobs(arena, self.config.client, self.config.storage, start_cursor, &active_buf);
        const has_more = active_jobs.len == active_buf.len;
        var inserted_any = false;
        var exhausted_slots = false;
        var idx: usize = 0;
        while (idx < active_jobs.len) : (idx += 1) {
            const jid = active_jobs[idx];
            if (self.findSlot(jid) != null) continue;
            _ = self.insertSlot(jid) orelse unreachable;
            inserted_any = true;
            if (self.active_slots == self.config.max_active_slots) {
                if (idx + 1 < active_jobs.len or has_more) {
                    self.active_cursor = jid;
                    exhausted_slots = true;
                }
                break;
            }
        }
        if (exhausted_slots) break;
        if (has_more) {
            self.active_cursor = active_jobs[active_jobs.len - 1];
            continue;
        }
        if (start_cursor == null) {
            self.recovery_complete = true;
            self.wrapped_recovery = false;
            break;
        }
        self.active_cursor = null;
        if (self.wrapped_recovery and !inserted_any) {
            self.recovery_complete = true;
            self.wrapped_recovery = false;
            break;
        }
        self.wrapped_recovery = true;
    }
}

pub fn step(self: *Self) !StepOutcome {
    try self.validateConfig();
    var last_err: anyerror = error.AuthorityUnavailable;
    for (0..6) |_| {
        return self.stepAttempt() catch |err| {
            if (!self.isTransientTransport(err)) return err;
            last_err = err;
            if (self.config.client.service.local == null) {
                try self.config.io.sleep(.fromMilliseconds(50), .awake);
            }
            continue;
        };
    }
    return last_err;
}

fn stepAttempt(self: *Self) !StepOutcome {
    try self.validateConfig();
    errdefer self.tokens_recovered = false;
    try self.verifyWorkerFence();
    if (!self.tokens_recovered) {
        try self.retryCall(Capture.recoverPendingStagingTokens, .{ self.allocator, self.config.client, self.config.account });
        self.tokens_recovered = true;
    }

    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();

    try self.fillRecoverySlots(&arena);

    // 1. Resume any in-flight claimed command across transient retries, or check
    // `work_queue` while active slot capacity remains (`active_slots < max_active_slots`).
    // When all active slots are saturated, new queue claims are suppressed until a slot settles.
    if (self.pending_claim == null and (self.pending_receipt != null or self.active_slots < self.config.max_active_slots)) {
        if (try self.claimOneCommand(&arena)) |claimed| {
            self.pending_claim = try PendingClaim.fromClaimed(claimed);
        }
    }
    if (self.pending_claim) |*pending| {
        const claimed = pending.asClaimed();
        const tag = std.meta.activeTag(claimed.command.action);
        const jid = claimed.command.job_id;
        try self.applyCommand(&arena, claimed);
        self.pending_claim = null;
        switch (tag) {
            .submit => {
                if ((try Capture.inspectActiveNode(&arena, self.config.client, self.config.storage, jid)) != null) {
                    if (self.insertSlot(jid) == null) {
                        self.recovery_complete = false;
                        self.active_cursor = null;
                    }
                } else {
                    self.completed_jobs += 1;
                }
            },
            .cancel, .retire, .retry_cleanup, .authorize_cleanup => {
                if (self.findSlot(jid)) |slot_idx| {
                    if ((try Capture.inspectActiveNode(&arena, self.config.client, self.config.storage, jid)) == null) {
                        self.clearSlot(slot_idx);
                        self.completed_jobs += 1;
                    }
                }
            },
        }
        return .{ .command_applied = .{ .job_id = jid, .action = tag } };
    }

    // 2. Advance one occupied active job slot in round-robin order.
    while (true) {
        try self.fillRecoverySlots(&arena);
        if (self.active_slots == 0) return .idle;

        var chosen_idx: ?u8 = null;
        for (0..self.config.max_active_slots) |offset| {
            const idx: u8 = @intCast((@as(usize, self.slot_cursor) + offset) % self.config.max_active_slots);
            if (self.slots[idx] != null) {
                chosen_idx = idx;
                self.slot_cursor = @intCast((@as(usize, idx) + 1) % self.config.max_active_slots);
                break;
            }
        }
        const idx = chosen_idx orelse return .idle;
        const job_id = self.slots[idx].?;
        if ((try Capture.inspectActiveNode(&arena, self.config.client, self.config.storage, job_id)) == null) {
            self.clearSlot(idx);
            continue;
        }

        const cap_ctx: Capture.Context = .{
            .allocator = self.allocator,
            .client = self.config.client,
            .storage = self.config.storage,
            .account = self.config.account,
            .adapter_budget = self.config.adapter_budget,
            .arrow_workspace = self.config.arrow_workspace,
            .cancellation = self.config.cancellation,
            .fault = self.config.fault,
        };
        const status = try self.retryCall(Capture.stepJob, .{ &cap_ctx, job_id });
        if (status != .paused_fault and try self.deliverReplyIfNeeded(&arena, job_id)) {
            try self.retryCall(Capture.unlinkActive, .{ &arena, self.config.client, self.config.storage, Capture.stepOpBase(job_id, 960, 0), job_id });
            self.clearSlot(idx);
            self.completed_jobs += 1;
        } else if (status != .paused_fault and (try self.retryCall(Capture.inspectActiveNode, .{ &arena, self.config.client, self.config.storage, job_id })) == null) {
            self.clearSlot(idx);
            self.completed_jobs += 1;
        } else if (status == .paused_fault) {
            self.clearSlot(idx);
        }
        return .{ .job_stepped = .{ .job_id = job_id, .status = status } };
    }
}

/// Performs a bounded long-poll `DirectQueue` wait (`1..1000 ms`) on `work_queue`
/// when all active slots are idle. Returns `true` when a command was claimed into
/// `pending_claim` so callers reset idle backoff immediately on wakeup.
pub fn waitForWork(self: *Self, wait_ms: u32) !bool {
    try self.validateConfig();
    if (wait_ms == 0 or self.active_slots > 0 or self.pending_claim != null or self.pending_receipt != null or !self.recovery_complete)
        return false;
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();
    const clamped_ms = @min(c.client.WaitHint.max_ms, wait_ms);
    const op_id = try self.dynamicOpId(&arena);
    const claim_req: p.StreamQueue.Claim = .{
        .target = self.config.work_queue,
        .operation = self.op(op_id),
        .maximum = 1,
        .lease_ms = self.config.lease_ms,
        .predicate = null,
    };
    const res = try Queue.apply(&arena, self.config.client, .{ .wait = .{
        .claim = claim_req,
        .milliseconds = clamped_ms,
    } });
    switch (res) {
        .timed_out => return false,
        .recovering => return true,
        .operation => |maybe_op| {
            const receipt = maybe_op orelse return false;
            if (receipt == .claim and receipt.claim.rows > 0) {
                self.pending_receipt = receipt.claim;
                const claimed = try self.loadClaimedCommand(&arena, receipt.claim);
                self.pending_claim = try PendingClaim.fromClaimed(claimed);
                self.pending_receipt = null;
                return true;
            }
            return false;
        },
        else => return error.QueueClaimUnavailable,
    }
}

test "transactional Query executor enforces 1..16 active slot bounds and suppresses QueueWait while occupied" {
    const t = std.testing;
    const cancellation = f.execution.Cancellation.init(false);
    var workspace: [16]u8 = @splat(0);
    const scope: d.Scope = .{ .realm = 1, .resource = 2, .catalog = 3 };
    const def: d.Definition = .{
        .object = .{ .scope = scope, .branch = 1, .object = 30 },
        .revision = 1,
        .digest = @splat(0xcc),
    };
    const dummy_cfg: Config = .{
        .client = undefined,
        .io = undefined,
        .storage = undefined,
        .work_queue = .{
            .definition = g.current_definition,
            .interpretation = def,
            .partition = 0,
        },
        .account = @splat(3),
        .arrow_workspace = &workspace,
        .cancellation = &cancellation,
    };

    var zero_cfg = dummy_cfg;
    zero_cfg.max_active_slots = 0;
    try t.expectError(error.InvalidActiveSlotBudget, initChecked(t.allocator, zero_cfg));

    var over_cfg = dummy_cfg;
    over_cfg.max_active_slots = 17;
    try t.expectError(error.InvalidActiveSlotBudget, initChecked(t.allocator, over_cfg));

    var valid_cfg = dummy_cfg;
    valid_cfg.max_active_slots = 2;
    var exec = try initChecked(t.allocator, valid_cfg);
    exec.recovery_complete = true;
    _ = exec.insertSlot(101);
    _ = exec.insertSlot(102);
    try t.expectEqual(@as(u8, 2), exec.active_slots);
    try t.expectEqual(@as(u8, 2), exec.peak_active_slots);
    try t.expectEqual(@as(?u8, null), exec.insertSlot(103));
    try t.expect(!(try exec.waitForWork(500)));
}
