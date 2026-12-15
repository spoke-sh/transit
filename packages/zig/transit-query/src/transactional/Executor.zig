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
local_counter: u32 = 1,
process_nonce: ?u16 = null,
active_cursor: ?u64 = null,
pending_claim: ?PendingClaim = null,

pub fn init(allocator: std.mem.Allocator, config: Config) Self {
    return .{
        .allocator = allocator,
        .config = config,
    };
}

fn op(self: *const Self, id: u64) d.Operation {
    return .{
        .scope = self.config.client.connection.scope,
        .principal = self.config.client.connection.principal,
        .operation = id,
    };
}

fn dynamicOpId(self: *Self, arena: *std.heap.ArenaAllocator) !u64 {
    if (self.process_nonce == null) {
        var bytes: [2]u8 = undefined;
        try self.config.io.randomSecure(&bytes);
        self.process_nonce = std.mem.readInt(u16, &bytes, .little);
    }
    const cut = (try Queue.apply(arena, self.config.client, .{ .observe = self.config.work_queue })).cut;
    const seq = self.local_counter;
    self.local_counter +%= 64;
    if (self.local_counter == 0) self.local_counter = 64;
    const lsn_part: u64 = cut.accepted.next_lsn & 0xFFF;
    const nonce_part: u64 = self.process_nonce.?;
    return (@as(u64, 2) << 48) | (lsn_part << 32) | (nonce_part << 16) | (@as(u64, seq) & 0xFFFF);
}

pub fn verifyWorkerFence(self: *const Self) !void {
    if (self.config.worker_pid == 0) return;
    if (self.config.generation == 0) return error.MissingActivation;
    const res = try self.config.client.authority.query(.{
        .realm = self.config.client.connection.scope.realm,
        .principal = self.config.client.connection.principal,
        .kind = .{ .process = self.config.worker_pid },
    }, self.config.client.key);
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

fn claimOneCommand(self: *Self, arena: *std.heap.ArenaAllocator) !?ClaimedCommand {
    const op_id = try self.dynamicOpId(arena);
    const claim_req: p.StreamQueue.Claim = .{
        .target = self.config.work_queue,
        .operation = self.op(op_id),
        .maximum = 1,
        .lease_ms = self.config.lease_ms,
        .predicate = null,
    };
    const res = try Queue.apply(arena, self.config.client, .{ .mutate = .{ .work = .{ .claim = claim_req } } });
    if (res != .operation or res.operation == null or res.operation.?.claim.rows == 0) return null;
    const claim = res.operation.?.claim;
    const cursor: p.QueueRead.Cursor = .{ .receipt = claim, .next = 0 };
    const page_res = try Queue.apply(arena, self.config.client, .{ .page = .{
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

fn settleAndReleaseClaim(self: *Self, arena: *std.heap.ArenaAllocator, claimed: ClaimedCommand) !void {
    const base_op = claimed.claim.claim.operation.operation;
    const ack: p.StreamQueue.Settlement = .{
        .operation = self.op(base_op + 1),
        .lease = claimed.lease,
        .action = .ack,
    };
    const known_ack = try Queue.apply(arena, self.config.client, .{ .operation = .{ .settle = ack } });
    if (known_ack != .operation or known_ack.operation == null) {
        _ = try Queue.apply(arena, self.config.client, .{ .mutate = .{ .work = .{ .settle = ack } } });
    }
    const rel: p.QueueRead.Release = .{
        .operation = self.op(base_op + 2),
        .claim = claimed.claim,
    };
    _ = try Queue.apply(arena, self.config.client, .{ .mutate = .{ .work = .{ .release = rel } } });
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
    const known = (try KV.apply(arena, self.config.client, .{ .operation = mutation.binding })).operation;
    if (known == null) {
        _ = try KV.apply(arena, self.config.client, .{ .mutate = mutation });
    }
    _ = try self.deliverReplyIfNeeded(arena, job_id);
}

fn deliverReplyIfNeeded(self: *Self, arena: *std.heap.ArenaAllocator, job_id: u64) !bool {
    const j_snap = (try Capture.inspectJob(arena, self.config.client, self.config.storage, job_id)) orelse return false;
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
        const mf = try Result.readManifest(arena, self.config.client, self.config.storage, job_id);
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

        _ = try tx_client.begin(.{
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
        });

        const inspect_0 = try tx_client.inspect(tx_key);
        if (inspect_0.observation != .decided) {
            if (!inspect_0.acquired) {
                _ = try tx_client.acquire(tx_key);
            }
            const status_1 = try tx_client.inspect(tx_key);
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
                const staged_log = try tx_client.stageLog(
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
                );
                _ = try tx_client.executeLog(tx_key, staged_log);
            }
        }

        var decided_committed: ?bool = if (inspect_0.observation == .decided)
            (inspect_0.observation.decided.outcome == .committed)
        else
            null;
        var cleaned = inspect_0.observation == .decided and inspect_0.cleanup_complete;

        if (!cleaned) {
            for (0..32) |_| {
                const settled = try tx_client.settle(tx_key, settle_op, .commit, 32);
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
    const known_kv = (try KV.apply(arena, self.config.client, .{ .operation = kv_mutation.binding })).operation;
    if (known_kv == null) {
        _ = try KV.apply(arena, self.config.client, .{ .mutate = kv_mutation });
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

pub fn step(self: *Self) !StepOutcome {
    try self.verifyWorkerFence();
    try Capture.recoverPendingStagingTokens(self.allocator, self.config.client, self.config.account);

    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();

    // 1. Resume any in-flight claimed command across transient retries, or check
    // `work_queue` first so urgent `cancel`/`authorize_cleanup` commands apply
    // immediately without waiting for active multi-page scans to finish.
    if (self.pending_claim == null) {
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
        return .{ .command_applied = .{ .job_id = jid, .action = tag } };
    }

    // 2. Advance one active job from the paged `ActiveHead` recovery directory.
    var active_buf: [8]u64 = undefined;
    var active_jobs = try Capture.listActiveJobs(&arena, self.config.client, self.config.storage, self.active_cursor, &active_buf);
    if (active_jobs.len == 0 and self.active_cursor != null) {
        self.active_cursor = null;
        active_jobs = try Capture.listActiveJobs(&arena, self.config.client, self.config.storage, null, &active_buf);
    }
    if (active_jobs.len == 0) return .idle;

    const job_id = active_jobs[0];
    self.active_cursor = job_id;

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
    const status = try Capture.stepJob(&cap_ctx, job_id);
    if (status != .paused_fault and try self.deliverReplyIfNeeded(&arena, job_id)) {
        try Capture.unlinkActive(&arena, self.config.client, self.config.storage, Capture.stepOpBase(job_id, 960, 0), job_id);
    }
    return .{ .job_stepped = .{ .job_id = job_id, .status = status } };
}

/// Performs a bounded long-poll `DirectQueue` wait on `work_queue` so idle
/// workers wake immediately on enqueue without native `courier` polling.
pub fn waitForWork(self: *Self, wait_ms: u32) !void {
    if (wait_ms == 0 or self.pending_claim != null) return;
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();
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
        .milliseconds = wait_ms,
    } });
    if (res == .operation) {
        if (res.operation) |receipt| {
            if (receipt == .claim) {
                if (receipt.claim.rows > 0) {
                    const cursor: p.QueueRead.Cursor = .{ .receipt = receipt.claim, .next = 0 };
                    const page_res = try Queue.apply(&arena, self.config.client, .{ .page = .{
                        .cursor = cursor,
                        .limits = .{ .rows = 1, .encoded_bytes = 64 * 1024 },
                    } });
                    if (page_res == .page and page_res.page.rows.len == 1) {
                        const row = page_res.page.rows[0];
                        const cmd = (try p.Json.parseFromSlice(cmd_mod.Command, arena.allocator(), row.value.cells[1].value.atom.bytes)).value;
                        try cmd.validate(arena.allocator());
                        const claimed: ClaimedCommand = .{
                            .claim = receipt.claim,
                            .lease = row.lease.original,
                            .command = cmd,
                        };
                        self.pending_claim = try PendingClaim.fromClaimed(claimed);
                        try self.applyCommand(&arena, self.pending_claim.?.asClaimed());
                        self.pending_claim = null;
                        return;
                    }
                }
                const rel_op = receipt.claim.claim.operation.operation + 2;
                _ = try Queue.apply(&arena, self.config.client, .{ .mutate = .{ .work = .{ .release = .{
                    .operation = self.op(rel_op),
                    .claim = receipt.claim,
                } } } });
            }
        }
    }
}
