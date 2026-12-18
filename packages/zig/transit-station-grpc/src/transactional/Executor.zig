//! Transactional gRPC worker executor: recovers E2 tokens and active captures,
//! claims actor outbox intents, validates frozen policy and explicit retry
//! followup lineage, admits committed-Queue native effects (E1), executes at
//! most one TLS HTTP/2 RPC batch with WriteGate and cleared private secret
//! resolution, seals response capture, reconciles native authority, and commits
//! one atomic correlated STE1 .reply completion.
const std = @import("std");
const root = @import("root.zig");
const grpc = root.grpc;
const x = root.storage;
const station = root.station;
const Intent = root.Intent;
const Capture = root.Capture;
const codec = root.codec;
const c = x.data.catalog;
const p = c.protocol;
const d = p.DataLifecycle;
const g = p.Growth;
const r = x.records;
const Store = x.Store;
const Reader = x.Reader;
const Admission = x.Admission;
const Lifecycle = x.Lifecycle;
const Holds = x.Holds;
const Retirement = x.Retirement;
const KV = c.DirectKVClient;
const Queue = c.DirectQueueClient;
const Token = c.DirectClientToken;

pub const ObservedWitness = struct {
    pub const magic = "GROB";
    status: u32,
    sent_messages: u32,
    received_messages: u32,
    half_closed: enum(u8) { no = 0, yes = 1 },
    seal_sha256: [32]u8,

    pub fn validate(self: ObservedWitness) !void {
        if (self.status > 16 or self.sent_messages > 64 or self.received_messages > 64)
            return error.InvalidGrpcOutcome;
    }
};

pub const Fault = enum {
    none,
    stop_after_link,
    stop_after_pending,
    stop_after_admit_no_ack,
    stop_after_admit,
    stop_after_dispatch,
    fail_capture_after_first_chunk,
    stop_after_response_seal,
    stop_after_observe,
    stop_after_outcome_before_reply,
};

pub const TransportEvent = struct {
    status: ?u32,
    attempt_position: u64,
    err_name: ?[]const u8,
};

pub const Observer = struct {
    context: *anyopaque,
    on_transport: *const fn (*anyopaque, TransportEvent) void,
};

pub const max_slots: u8 = 16;
const active_scan_original_format: u32 = c.DirectRecord.guarded_bit | 0x47525331;
const active_scan_progress_format: u32 = c.DirectRecord.guarded_bit | 0x47525332;

const ActiveScanSaved = struct {
    definition: g.Definition,
    interpretation: d.Definition,
    owner: d.Operation,
    expected: d.Position,
};

pub const ActiveSlot = struct {
    capture: d.Operation,
    claim: ?p.StreamQueue.ClaimReceipt = null,
    admitted: bool = false,
};

pub const Config = struct {
    client: c.DirectTableClient,
    io: std.Io,
    account: [32]u8,
    namespace: u64,
    caller_pid: u64,
    generation: u64,
    code: u32 = 1,
    workload: ?[32]u8 = null,
    metadata: d.Definition,
    staging: d.Definition,
    stream: c.DirectLog.Definition,
    outbox: p.StreamQueue.Partition,
    reply_inbox: p.StreamQueue.Partition,
    lease_ms: u64 = 30000,
    max_active_slots: u8 = 4,
    endpoint_revision: u64,
    endpoint: grpc.Endpoint,
    response_metadata: []const []const u8 = &.{},
    credentials: []const Intent.Credential = &.{},
    retry_policy: ?root.Policy.Retry = null,
    scope: ?Intent.Scope = null,
    observer: ?Observer = null,
    fault: Fault = .none,
};

pub const OutcomeSummary = struct {
    capture: d.Operation,
    correlation: u64,
    disposition: enum { observed, not_dispatched, closed_unknown, cancelled, paused },
    effect: ?u64,
    attempt: ?u64,
    status: ?u32,
};

pub const StepResult = union(enum) {
    idle,
    paused: OutcomeSummary,
    settled: OutcomeSummary,
};

pub const Self = @This();

allocator: std.mem.Allocator,
config: Config,
local_counter: u16 = 0,
process_prefix: ?u64 = null,
slots: [max_slots]?ActiveSlot = @splat(null),
active_slots: u8 = 0,
peak_active_slots: u8 = 0,
completed_captures: u64 = 0,
slot_cursor: u8 = 0,
active_cursor: ?[Intent.active_key_bytes]u8 = null,
recovery_complete: bool = false,
wrapped_recovery: bool = false,
tokens_recovered: bool = false,
pending_claim: ?p.StreamQueue.ClaimReceipt = null,

pub fn init(allocator: std.mem.Allocator, config: Config) Self {
    return .{ .allocator = allocator, .config = config };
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
    return self.tokens_recovered and self.recovery_complete and self.active_slots == 0 and self.pending_claim == null;
}

pub fn resetRecovery(self: *Self) void {
    self.tokens_recovered = false;
    self.recovery_complete = false;
    self.wrapped_recovery = false;
    self.active_cursor = null;
}

fn findSlot(self: *const Self, capture: d.Operation) ?u8 {
    for (self.slots[0..self.config.max_active_slots], 0..) |maybe_slot, idx| {
        if (maybe_slot) |slot| {
            if (std.meta.eql(slot.capture, capture)) return @intCast(idx);
        }
    }
    return null;
}

fn findFreeSlot(self: *const Self) ?u8 {
    for (self.slots[0..self.config.max_active_slots], 0..) |maybe_slot, idx| {
        if (maybe_slot == null) return @intCast(idx);
    }
    return null;
}

fn insertOrUpdateSlot(self: *Self, capture: d.Operation, claim: ?p.StreamQueue.ClaimReceipt) ?u8 {
    if (self.findSlot(capture)) |existing| {
        if (claim != null) self.slots[existing].?.claim = claim;
        return existing;
    }
    const free_idx = self.findFreeSlot() orelse return null;
    self.slots[free_idx] = .{
        .capture = capture,
        .claim = claim,
        .admitted = false,
    };
    self.active_slots += 1;
    if (self.active_slots > self.peak_active_slots) self.peak_active_slots = self.active_slots;
    return free_idx;
}

fn clearSlot(self: *Self, idx: u8) void {
    if (self.slots[idx] != null) {
        self.slots[idx] = null;
        self.active_slots -= 1;
    }
}

fn nowMs(io: std.Io) u64 {
    return @intCast(std.Io.Clock.real.now(io).toMilliseconds());
}

fn op(self: *const Self, id: u64) d.Operation {
    return .{
        .scope = self.config.client.connection.scope,
        .principal = self.config.client.connection.principal,
        .operation = id,
    };
}

fn stageBase(capture: d.Operation, stage: u16, sub: u32) u64 {
    const digest = r.hash("transit.station.grpc.exec-stage.v1", .{
        .capture = capture,
        .stage = stage,
        .sub = sub,
    }) catch unreachable;
    const prefix: u64 = std.mem.readInt(u32, digest[0..4], .little);
    return (@as(u64, 1) << 48) | (prefix << 8);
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

fn applyKV(self: *const Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, action: KV.Action) !KV.Result {
    return self.retryCall(KV.apply, .{ arena, client, action });
}

fn applyQueue(self: *const Self, arena: *std.heap.ArenaAllocator, action: Queue.Action) !Queue.Result {
    for (0..64) |_| {
        const res = try self.retryCall(Queue.apply, .{ arena, self.config.client, action });
        if (res != .recovering) return res;
    }
    return error.CaptureWorkBudget;
}

fn nextNativeSequence(self: *const Self) !u64 {
    var last_err: anyerror = error.AuthorityUnavailable;
    for (0..16) |attempt| {
        const res = self.config.client.authority.query(.{
            .realm = self.config.client.connection.scope.realm,
            .principal = self.config.client.connection.principal,
            .kind = .{ .authorization = .{ .kind = .identity } },
        }, self.config.client.key) catch |err| {
            if (!self.isTransientTransport(err)) return err;
            last_err = err;
            if (attempt > 0) try self.sleepRetry(attempt);
            continue;
        };
        return res.principal_sequence + 1;
    }
    return last_err;
}

fn submitNative(self: *const Self, cmd: g.Command) !u64 {
    const seq = try self.nextNativeSequence();
    const signed = try g.sign(.{
        .realm = self.config.client.connection.scope.realm,
        .principal = self.config.client.connection.principal,
        .sequence = seq,
        .command = cmd,
    }, self.config.client.key);
    return (try self.retryCapacity(c.client.Client.submit, .{ self.config.client.authority, signed })).position;
}

fn queryEffect(self: *const Self, pid: u64, key: [32]u8, expected_id: ?u64) !?g.Effect {
    var last_err: anyerror = error.AuthorityUnavailable;
    for (0..16) |attempt| {
        const res = self.config.client.authority.query(.{
            .realm = self.config.client.connection.scope.realm,
            .principal = self.config.client.connection.principal,
            .kind = .{ .effect_admission = .{ .pid = pid, .key = key } },
        }, self.config.client.key) catch |err| {
            if (!self.isTransientTransport(err)) return err;
            last_err = err;
            if (attempt > 0) try self.sleepRetry(attempt);
            continue;
        };
        if (res.body.effect_admission) |eff| {
            if (expected_id) |id| if (eff.id != id) return error.EffectSourceConflict;
            return eff;
        }
        return null;
    }
    return last_err;
}

fn queryProcess(self: *const Self, pid: u64) !g.Process {
    var last_err: anyerror = error.AuthorityUnavailable;
    for (0..16) |attempt| {
        const res = self.config.client.authority.query(.{
            .realm = self.config.client.connection.scope.realm,
            .principal = self.config.client.connection.principal,
            .kind = .{ .process = pid },
        }, self.config.client.key) catch |err| {
            if (!self.isTransientTransport(err)) return err;
            last_err = err;
            if (attempt > 0) try self.sleepRetry(attempt);
            continue;
        };
        return res.body.process.process;
    }
    return last_err;
}

fn isProcessTerminal(self: *const Self, proc: g.Process) bool {
    if (proc.lifecycle != .running) return true;
    if (proc.settle_before_ms) |cutoff| {
        if (nowMs(self.config.io) >= cutoff) return true;
    }
    return false;
}

/// A prefix scan cannot discover captures in a linked directory. Refuse its
/// head without decoding or rewriting any progress, even if it appears empty.
pub fn checkActiveDirectory(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, metadata: d.Definition, outbox: p.StreamQueue.Partition) !void {
    try outbox.validate();
    const key = try r.hash("transit.station.grpc.active.head.v1", outbox);
    const read = (try KV.apply(arena, client, .{ .get = .{ .object = metadata.object, .key = &key } })).value;
    try r.same(read.interpretation.interpretation, metadata);
    if (read.value != null) return error.IncompatibleDefinition;
}

pub fn recoverPendingTokens(self: *Self) !void {
    {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        try self.retryCall(checkActiveDirectory, .{ &arena, self.config.client, self.config.metadata, self.config.outbox });
    }
    var store = Store.init(self.allocator, self.config.client);
    defer store.deinit();
    var holds = Holds.init(self.allocator, self.config.client);
    defer holds.deinit();
    var lc = Lifecycle.init(self.allocator, self.config.client);
    defer lc.deinit();
    var ret = Retirement.init(self.allocator, self.config.client);
    defer ret.deinit();
    const tx_client: c.DirectTransactionClient = .{ .catalog = self.config.client };

    var after: ?u64 = null;
    for (0..64) |_| {
        const page = try self.retryCall(Token.list, .{ self.config.client, self.config.account, after, true });
        for (page.entries) |maybe_entry| {
            const prog = maybe_entry orelse continue;
            const key = prog.receipt.binding.key;
            switch (prog.receipt.binding.intent) {
                .external => |ext| {
                    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
                    defer scratch.deinit();
                    if (ext.record.format != c.DirectOwnedRecord.format) continue;
                    const raw = try self.retryCall(c.DirectRecord.read, .{ scratch.allocator(), self.config.client, ext.record });
                    const wrapper = (try p.Json.parseFromSlice(c.DirectOwnedRecord.Envelope, scratch.allocator(), raw)).value;
                    try wrapper.validate(ext.record);
                    if (wrapper.format == Store.original_format) {
                        for (0..128) |_| {
                            const res = self.retryCall(Store.step, .{ &store, key }) catch |err| {
                                if (err == error.ExchangeClosed or err == error.ExchangeRetired) {
                                    const guarded = try c.DirectRecord.encodeGuarded(
                                        scratch.allocator(),
                                        self.config.client.connection,
                                        &.{self.config.metadata.object},
                                        "superseded",
                                    );
                                    _ = try self.retryCapacity(c.DirectProgressRecord.advance, .{ self.config.client, .{
                                        .key = key,
                                        .expected = prog.revision,
                                        .pending = false,
                                        .cancel = true,
                                        .format = Store.progress_format,
                                        .bytes = try c.DirectTableProtocol.Binary.encode(scratch.allocator(), guarded),
                                    } });
                                    break;
                                }
                                return err;
                            };
                            if (res != .pending) break;
                        } else return error.CaptureWorkBudget;
                    } else if (wrapper.format == Holds.original_format) {
                        for (0..64) |_| {
                            if (try self.retryCall(Holds.step, .{ &holds, key }) != .pending) break;
                        } else return error.CaptureWorkBudget;
                    } else if (wrapper.format == Lifecycle.original_format) {
                        for (0..64) |_| {
                            const auth: Lifecycle.Auth = .{
                                .generation = self.config.generation,
                                .sequence = try self.nextNativeSequence(),
                            };
                            const res = self.retryCall(Lifecycle.stepWithAuth, .{ &lc, key, auth }) catch |err| {
                                if (err == error.ExchangeClosed or err == error.ExchangeRetired) {
                                    const guarded = try c.DirectRecord.encodeGuarded(
                                        scratch.allocator(),
                                        self.config.client.connection,
                                        &.{self.config.metadata.object},
                                        "superseded",
                                    );
                                    _ = try self.retryCapacity(c.DirectProgressRecord.advance, .{ self.config.client, .{
                                        .key = key,
                                        .expected = prog.revision,
                                        .pending = false,
                                        .cancel = true,
                                        .format = Lifecycle.progress_format,
                                        .bytes = try c.DirectTableProtocol.Binary.encode(scratch.allocator(), guarded),
                                    } });
                                    break;
                                }
                                return err;
                            };
                            if (res != .pending) break;
                        } else return error.CaptureWorkBudget;
                    } else if (wrapper.format == Retirement.original_format) {
                        for (0..128) |_| {
                            if (try self.retryCall(Retirement.step, .{ &ret, key }) != .pending) break;
                        } else return error.CaptureWorkBudget;
                    } else if (wrapper.format == Reader.original_format) {
                        const unguarded = try store.unguard(try wrapper.bytes.decode(scratch.allocator(), c.DirectRecord.max_bytes), null);
                        const saved_read = (try p.Json.parseFromSlice(Reader.Saved, scratch.allocator(), unguarded)).value;
                        var reader = try Reader.init(self.allocator, self.config.client, saved_read);
                        defer reader.deinit();
                        for (0..16) |_| {
                            if (try self.retryCall(Reader.close, .{&reader})) break;
                        } else return error.CaptureWorkBudget;
                    } else if (wrapper.format == active_scan_original_format) {
                        const envelope = (try p.Json.parseFromSlice(
                            c.DirectRecord.Guarded,
                            scratch.allocator(),
                            try wrapper.bytes.decode(scratch.allocator(), c.DirectRecord.max_bytes),
                        )).value;
                        try envelope.validate(self.config.client.connection);
                        const saved_scan = (try p.Json.parseFromSlice(
                            ActiveScanSaved,
                            scratch.allocator(),
                            try envelope.payload.decode(scratch.allocator(), 4096),
                        )).value;
                        if (saved_scan.definition != g.current_definition) return error.IncompatibleDefinition;
                        const retained_prog = try self.retryCapacity(Store.retainOriginal, .{ self.config.client, prog });
                        var fenced = self.config.client;
                        fenced.lease = try Token.Lease.combine(fenced.lease, .{ .key = key, .revision = retained_prog.revision });
                        try self.retryCall(KV.closeOriginalCapture, .{ fenced, saved_scan.interpretation, saved_scan.owner, saved_scan.expected, null });
                        const closed_guarded = try c.DirectRecord.encodeGuarded(
                            scratch.allocator(),
                            self.config.client.connection,
                            &.{saved_scan.interpretation.object},
                            "closed",
                        );
                        _ = try self.retryCapacity(c.DirectProgressRecord.advance, .{ self.config.client, .{
                            .key = key,
                            .expected = retained_prog.revision,
                            .pending = false,
                            .cancel = false,
                            .format = active_scan_progress_format,
                            .bytes = try c.DirectTableProtocol.Binary.encode(scratch.allocator(), closed_guarded),
                        } });
                    }
                },
                .transaction => |tx_ref| {
                    if (tx_ref.begin.execution) |exec_cond| {
                        const recover_op: d.Operation = .{
                            .scope = key.connection.scope,
                            .principal = key.connection.principal,
                            .operation = tx_ref.begin.identity.begin.operation + 4,
                        };
                        for (0..32) |_| {
                            const rec = try self.retryCall(c.DirectTransactionClient.recover, .{ tx_client, .{
                                .key = key,
                                .execution = exec_cond,
                                .work = .{ .settle = .{ .operation = recover_op, .steps = 64 } },
                                .close_input = false,
                            } });
                            if (rec == null or rec.?.status.cleanup_complete) break;
                        } else return error.CaptureWorkBudget;
                    }
                },
                else => {},
            }
        }
        after = page.next orelse break;
    }
}

const LoadedActiveNode = struct {
    node: Intent.ActiveNode,
    revision: c.fuze.TableRow.Identity,
};

fn readActiveNode(self: *const Self, arena: *std.heap.ArenaAllocator, capture: d.Operation) !?LoadedActiveNode {
    const key = try Intent.activeNodeKey(self.config.outbox, capture);
    const read = (try self.applyKV(arena, self.config.client, .{ .get = .{ .object = self.config.metadata.object, .key = &key } })).value;
    try r.same(read.interpretation.interpretation, self.config.metadata);
    if (read.value) |cell| {
        if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidExchangeProgress;
        const parsed = (try p.Json.parseFromSlice(Intent.ActiveNode, arena.allocator(), cell.value.atom.bytes)).value;
        try parsed.validate();
        try r.same(parsed.intent.original.capture, capture);
        return .{ .node = parsed, .revision = read.revision orelse return error.InvalidExchangeProgress };
    }
    return null;
}

/// Scans at most 8 prefix-scoped `"GRAC"` entries from `metadata` KV using a
/// token-guarded snapshot pin so crash recovery leaves zero leaked pins.
pub fn listActiveCaptures(
    self: *Self,
    arena: *std.heap.ArenaAllocator,
    after: ?[Intent.active_key_bytes]u8,
    out_nodes: *[8]LoadedActiveNode,
    out_keys: *[8][Intent.active_key_bytes]u8,
) !struct { count: usize, has_more: bool } {
    const def = (try self.applyKV(arena, self.config.client, .{ .observe = self.config.metadata.object })).definition;
    try r.same(def.interpretation.interpretation, self.config.metadata);
    if (def.position.next_lsn <= 1) return .{ .count = 0, .has_more = false };

    const base = try self.dynamicOpId(arena);
    const token_key = try Store.key(self.config.client.connection, self.config.account, self.op(base));
    const pin_owner = self.op(base + 1);
    const saved: ActiveScanSaved = .{
        .definition = g.current_definition,
        .interpretation = self.config.metadata,
        .owner = pin_owner,
        .expected = def.position,
    };
    const saved_bytes = try p.Json.valueAllocBounded(arena.allocator(), saved, 4096);
    const guarded = try c.DirectRecord.encodeGuarded(
        arena.allocator(),
        self.config.client.connection,
        &.{self.config.metadata.object},
        saved_bytes,
    );
    var prog = try self.retryCall(c.DirectOwnedRecord.stage, .{
        self.config.client,
        token_key,
        self.config.namespace,
        base,
        r.digest(saved_bytes),
        .{ .bytes = 64 * 1024 },
        active_scan_original_format,
        guarded,
    });
    prog = try self.retryCapacity(Store.retainOriginal, .{ self.config.client, prog });
    var fenced = self.config.client;
    fenced.lease = try Token.Lease.combine(fenced.lease, .{ .key = token_key, .revision = prog.revision });

    const pin_handle = (try self.applyKV(arena, fenced, .{ .capture_pin = .{
        .object = self.config.metadata.object,
        .owner = pin_owner,
        .expected = def.position,
        .selection = .current,
        .interpretation = self.config.metadata,
    } })).pin;

    const prefix = try Intent.activePrefix(self.config.outbox);
    const page = (try self.applyKV(arena, fenced, .{ .scan = .{
        .object = self.config.metadata.object,
        .source = pin_handle,
        .prefix = &prefix,
        .after = if (after) |*cursor_key| cursor_key[0..] else null,
        .limits = .{ .rows = 8, .encoded_bytes = 256 * 1024 },
    } })).page;

    var count: usize = 0;
    for (page.entries) |entry| {
        const expected_cap = try Intent.parseActiveNodeKey(prefix, self.config.client.connection.scope, entry.key);
        if (entry.value != .value or entry.value.value != .atom or entry.value.value.atom != .bytes)
            return error.InvalidExchangeProgress;
        const parsed = (try p.Json.parseFromSlice(Intent.ActiveNode, arena.allocator(), entry.value.value.atom.bytes)).value;
        try parsed.validate();
        try r.same(parsed.intent.original.capture, expected_cap);
        out_keys[count] = entry.key[0..Intent.active_key_bytes].*;
        out_nodes[count] = .{ .node = parsed, .revision = entry.revision };
        count += 1;
    }

    try self.retryCall(KV.closeOriginalCapture, .{ fenced, self.config.metadata, pin_owner, def.position, pin_handle });
    const closed_guarded = try c.DirectRecord.encodeGuarded(
        arena.allocator(),
        self.config.client.connection,
        &.{self.config.metadata.object},
        "closed",
    );
    _ = try self.retryCapacity(c.DirectProgressRecord.advance, .{ self.config.client, .{
        .key = token_key,
        .expected = prog.revision,
        .pending = false,
        .cancel = false,
        .format = active_scan_progress_format,
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), closed_guarded),
    } });
    return .{ .count = count, .has_more = page.next != null };
}

fn linkActive(self: *Self, arena: *std.heap.ArenaAllocator, intent: Intent.Record) !LoadedActiveNode {
    if (try self.readActiveNode(arena, intent.original.capture)) |existing| {
        try r.same(existing.node.intent, intent);
        return existing;
    }
    const node: Intent.ActiveNode = .{
        .definition = g.current_definition,
        .intent = intent,
        .pending_completion_tx = null,
        .completion_attempts = 0,
    };
    try node.validate();
    const node_key = try arena.allocator().create([Intent.active_key_bytes]u8);
    node_key.* = try Intent.activeNodeKey(self.config.outbox, intent.original.capture);
    const changes = [_]c.storage.KVPartition.Change{
        .{ .put = .{
            .key = node_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), node, r.record_bytes) } } },
            .expect = .absent,
        } },
    };
    const op_id = try self.dynamicOpId(arena);
    const mutation = try KV.prepareMutation(arena, .{
        .definition = g.current_definition,
        .identity = self.op(op_id),
        .target = self.config.metadata.object,
        .action = .insert,
        .expected_definition = self.config.metadata,
        .expected_data = null,
        .intent = undefined,
    }, Store.spec, &changes);
    _ = (try self.applyKV(arena, self.config.client, .{ .mutate = mutation })).operation orelse return error.ExchangePublicationUnresolved;
    return (try self.readActiveNode(arena, intent.original.capture)) orelse error.InvalidExchangeProgress;
}

fn updateActiveNode(self: *Self, arena: *std.heap.ArenaAllocator, loaded: LoadedActiveNode) !LoadedActiveNode {
    const node_key = try arena.allocator().create([Intent.active_key_bytes]u8);
    node_key.* = try Intent.activeNodeKey(self.config.outbox, loaded.node.intent.original.capture);
    const changes = [_]c.storage.KVPartition.Change{
        .{ .put = .{
            .key = node_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), loaded.node, r.record_bytes) } } },
            .expect = .any,
            .expected_revision = loaded.revision,
        } },
    };
    const op_id = try self.dynamicOpId(arena);
    const mutation = try KV.prepareMutation(arena, .{
        .definition = g.current_definition,
        .identity = self.op(op_id),
        .target = self.config.metadata.object,
        .action = .insert,
        .expected_definition = self.config.metadata,
        .expected_data = null,
        .intent = undefined,
    }, Store.spec, &changes);
    _ = (try self.applyKV(arena, self.config.client, .{ .mutate = mutation })).operation orelse return error.ExchangePublicationUnresolved;
    return (try self.readActiveNode(arena, loaded.node.intent.original.capture)) orelse error.InvalidExchangeProgress;
}

fn buildUnlinkChanges(
    self: *const Self,
    arena: *std.heap.ArenaAllocator,
    capture: d.Operation,
    out_changes: *[1]c.storage.KVPartition.Change,
) !usize {
    if ((try self.readActiveNode(arena, capture)) == null) return 0;
    const remove_key = try arena.allocator().create([Intent.active_key_bytes]u8);
    remove_key.* = try Intent.activeNodeKey(self.config.outbox, capture);
    out_changes[0] = .{ .remove = remove_key };
    return 1;
}

fn unlinkActiveDirect(self: *Self, arena: *std.heap.ArenaAllocator, capture: d.Operation) !void {
    var changes: [1]c.storage.KVPartition.Change = undefined;
    const count = try self.buildUnlinkChanges(arena, capture, &changes);
    if (count == 0) return;
    const op_id = try self.dynamicOpId(arena);
    const mutation = try KV.prepareMutation(arena, .{
        .definition = g.current_definition,
        .identity = self.op(op_id),
        .target = self.config.metadata.object,
        .action = .insert,
        .expected_definition = self.config.metadata,
        .expected_data = null,
        .intent = undefined,
    }, Store.spec, changes[0..count]);
    _ = (try self.applyKV(arena, self.config.client, .{ .mutate = mutation })).operation orelse return error.ExchangePublicationUnresolved;
}

const ClaimedRow = struct {
    claim: p.StreamQueue.ClaimReceipt,
    page: Queue.Page,
    cursor: p.QueueRead.Cursor,
    lease: p.StreamQueue.Lease,
    intent: Intent.Record,
};

fn claimOutboxReceipt(self: *Self, arena: *std.heap.ArenaAllocator) !?p.StreamQueue.ClaimReceipt {
    const op_id = try self.dynamicOpId(arena);
    const claim_req: p.StreamQueue.Claim = .{
        .target = self.config.outbox,
        .operation = self.op(op_id),
        .maximum = 1,
        .lease_ms = self.config.lease_ms,
        .predicate = null,
    };
    const res = try self.applyQueue(arena, .{ .mutate = .{ .work = .{ .claim = claim_req } } });
    if (res != .operation or res.operation == null or res.operation.?.claim.rows == 0) return null;
    return res.operation.?.claim;
}

fn loadClaimedRow(self: *const Self, arena: *std.heap.ArenaAllocator, claim: p.StreamQueue.ClaimReceipt) !ClaimedRow {
    const cursor: p.QueueRead.Cursor = .{ .receipt = claim, .next = 0 };
    const page_res = try self.applyQueue(arena, .{ .page = .{
        .cursor = cursor,
        .limits = .{ .rows = 1, .encoded_bytes = 64 * 1024 },
    } });
    if (page_res != .page or page_res.page.rows.len != 1) return error.ActorInputUnavailable;
    const row = page_res.page.rows[0];
    if (row.value.cells.len != 2 or
        row.value.cells[0] != .value or row.value.cells[0].value != .atom or row.value.cells[0].value.atom != .signed or
        row.value.cells[0].value.atom.signed <= 0 or
        @as(u64, @intCast(row.value.cells[0].value.atom.signed)) != self.config.caller_pid)
        return error.ActorIdentityConflict;
    if (row.value.cells[1] != .value or row.value.cells[1].value != .atom or row.value.cells[1].value.atom != .bytes)
        return error.InvalidGrpcIntent;
    const parsed = try Intent.Record.decodeOwned(arena.allocator(), row.value.cells[1].value.atom.bytes);
    if (parsed.value.original.caller != self.config.caller_pid) return error.ActorIdentityConflict;
    try parsed.value.original.outbox.requireSame(self.config.outbox);
    try r.same(parsed.value.original.metadata.object, self.config.metadata.object);
    try parsed.value.reply_inbox.requireSame(self.config.reply_inbox);
    var item_cursor = page_res.page.cursor;
    item_cursor.next = 0;
    return .{
        .claim = claim,
        .page = page_res.page,
        .cursor = item_cursor,
        .lease = row.lease.original,
        .intent = parsed.value,
    };
}

fn claimOutboxOne(self: *Self, arena: *std.heap.ArenaAllocator) !?ClaimedRow {
    if (self.pending_claim == null) {
        self.pending_claim = (try self.claimOutboxReceipt(arena)) orelse return null;
    }
    const cl = try self.loadClaimedRow(arena, self.pending_claim.?);
    self.pending_claim = null;
    return cl;
}

fn releaseClaimReadOnly(self: *Self, arena: *std.heap.ArenaAllocator, claimed: ClaimedRow) !void {
    const base_op = claimed.claim.claim.operation.operation;
    const rel: p.QueueRead.Release = .{ .operation = self.op(base_op + 2), .claim = claimed.claim };
    _ = self.applyQueue(arena, .{ .mutate = .{ .work = .{ .release = rel } } }) catch |err| {
        if (err == error.QueryExpired) return;
        return err;
    };
}

fn settleOutboxClaimOrReclaim(self: *Self, arena: *std.heap.ArenaAllocator, initial_claimed: ?ClaimedRow, capture: d.Operation) !void {
    var current = initial_claimed;
    for (0..16) |_| {
        const cl = current orelse try self.waitClaimOutboxForCapture(arena, capture);
        const base_op = cl.claim.claim.operation.operation;
        const ack: p.StreamQueue.Settlement = .{ .operation = self.op(base_op + 1), .lease = cl.lease, .action = .ack };
        const known_ack = try self.applyQueue(arena, .{ .operation = .{ .settle = ack } });
        var settled = false;
        var expired = false;
        if (known_ack == .operation) {
            if (known_ack.operation) |found| switch (found) {
                .settle => settled = true,
                .closed => expired = true,
                else => {},
            };
        }
        if (!settled and !expired) {
            if (self.applyQueue(arena, .{ .mutate = .{ .work = .{ .settle = ack } } })) |applied| {
                if (applied == .operation) {
                    if (applied.operation) |op_rec| switch (op_rec) {
                        .settle => settled = true,
                        .closed => expired = true,
                        else => {},
                    };
                }
            } else |err| {
                if (self.isClockRefusal(err) or (err == error.Conflict and self.config.client.service.last_rejection == .Conflict)) {
                    expired = true;
                } else {
                    return err;
                }
            }
        }
        try self.releaseClaimReadOnly(arena, cl);
        if (settled) return;
        current = null;
        if (self.config.client.service.local == null) {
            try self.config.io.sleep(.fromMilliseconds(250), .awake);
        }
    }
    return error.QueueClaimTimeout;
}

fn refreshClaimBeforeAdmission(self: *Self, arena: *std.heap.ArenaAllocator, maybe_claimed: ?ClaimedRow) !?ClaimedRow {
    const cl = maybe_claimed orelse return null;
    if (self.config.fault != .none) return cl;
    const now = (try self.applyQueue(arena, .{ .current_time = self.config.outbox })).current_time;
    try now.validate();
    if (now.time.latest_ms >= cl.lease.expires_ms) {
        try self.releaseClaimReadOnly(arena, cl);
        return null;
    }
    const threshold = @min(@as(u64, 6000), self.config.lease_ms * 3 / 4);
    if (now.time.latest_ms +| threshold < cl.lease.expires_ms) return cl;
    const new_expires = @max(cl.lease.expires_ms + 1, now.time.latest_ms +| self.config.lease_ms);
    const ext_op = try self.dynamicOpId(arena);
    const ext: p.StreamQueue.Settlement = .{
        .operation = self.op(ext_op),
        .lease = cl.lease,
        .action = .{ .extend = .{ .expires_ms = new_expires } },
    };
    if (Queue.apply(arena, self.config.client, .{ .mutate = .{ .work = .{ .settle = ext } } })) |res| {
        if (res == .operation and res.operation != null and res.operation.? == .settle) {
            var updated = cl;
            updated.lease.expires_ms = new_expires;
            return updated;
        }
    } else |err| {
        if (!self.isClockRefusal(err) and err != error.Conflict) return err;
    }
    try self.releaseClaimReadOnly(arena, cl);
    return null;
}

fn deferNonMatchingClaim(self: *Self, arena: *std.heap.ArenaAllocator, claimed: ClaimedRow) !void {
    const base_op = claimed.claim.claim.operation.operation;
    const nack: p.StreamQueue.Settlement = .{
        .operation = self.op(base_op + 1),
        .lease = claimed.lease,
        .action = .{ .nack = .{ .visible_ms = 2000 } },
    };
    const known_nack = try self.applyQueue(arena, .{ .operation = .{ .settle = nack } });
    if (known_nack != .operation or known_nack.operation == null) {
        _ = try self.applyQueue(arena, .{ .mutate = .{ .work = .{ .settle = nack } } });
    }
    const rel: p.QueueRead.Release = .{ .operation = self.op(base_op + 2), .claim = claimed.claim };
    _ = try self.applyQueue(arena, .{ .mutate = .{ .work = .{ .release = rel } } });
}

fn waitClaimOutboxReceipt(self: *Self, arena: *std.heap.ArenaAllocator, wait_ms: u32) !?p.StreamQueue.ClaimReceipt {
    const op_id = try self.dynamicOpId(arena);
    const claim_req: p.StreamQueue.Claim = .{
        .target = self.config.outbox,
        .operation = self.op(op_id),
        .maximum = 1,
        .lease_ms = self.config.lease_ms,
        .predicate = null,
    };
    const res = Queue.apply(arena, self.config.client, .{ .wait = .{
        .claim = claim_req,
        .milliseconds = @min(c.client.WaitHint.max_ms, @max(@as(u32, 1), wait_ms)),
    } }) catch |err| {
        if (err == error.Conflict or self.isTransientTransport(err)) {
            if (self.config.client.service.local == null) {
                try self.config.io.sleep(.fromMilliseconds(250), .awake);
            }
            return try self.claimOutboxReceipt(arena);
        }
        return err;
    };
    return switch (res) {
        .timed_out => null,
        .recovering => null,
        .operation => |maybe_op| blk: {
            const receipt = maybe_op orelse break :blk null;
            if (receipt == .claim and receipt.claim.rows > 0) break :blk receipt.claim;
            break :blk null;
        },
        else => error.QueueClaimUnavailable,
    };
}

fn waitClaimOutboxForCapture(self: *Self, arena: *std.heap.ArenaAllocator, expected_capture: d.Operation) !ClaimedRow {
    var empty_polls: usize = 0;
    for (0..256) |_| {
        const maybe_claimed: ?ClaimedRow = blk: {
            if (self.pending_claim) |pc| {
                self.pending_claim = null;
                break :blk try self.loadClaimedRow(arena, pc);
            }
            const receipt = (self.waitClaimOutboxReceipt(arena, 500) catch |err| switch (err) {
                error.AuthorityUnavailable => null,
                else => return err,
            }) orelse break :blk null;
            break :blk try self.loadClaimedRow(arena, receipt);
        };
        if (maybe_claimed) |cl| {
            if (std.meta.eql(cl.intent.original.capture, expected_capture)) return cl;
            if (self.findSlot(cl.intent.original.capture)) |existing_idx| {
                self.slots[existing_idx].?.claim = cl.claim;
            } else if (self.findFreeSlot() != null) {
                _ = try self.linkActive(arena, cl.intent);
                _ = self.insertOrUpdateSlot(cl.intent.original.capture, cl.claim);
            } else {
                try self.deferNonMatchingClaim(arena, cl);
                self.recovery_complete = false;
                self.active_cursor = null;
            }
            continue;
        }
        empty_polls += 1;
        if (empty_polls >= 120) break;
    }
    return error.QueueClaimTimeout;
}

const LoadedCapturedRequest = struct {
    request: root.Request,
    metadata_bytes: []const u8,
    batch_bytes: []const u8,
    policy: root.Policy.Prepared,
    policy_bytes: []const u8,
    policy_digest: [32]u8,
};

fn openPinnedReader(self: *Self, arena: *std.heap.ArenaAllocator, store: *Store, original: r.Original, direction: r.Direction) !Reader {
    for (0..8) |_| {
        const current_snap = (try self.retryCall(Store.snapshot, .{ store, original })) orelse return error.ExchangeUnavailable;
        const read_base = try self.dynamicOpId(arena);
        const saved = try Reader.prepare(store, current_snap, direction, self.config.namespace, self.config.account, read_base);
        var reader = try Reader.init(self.allocator, self.config.client, saved);
        errdefer reader.deinit();
        try self.retryCall(Reader.stage, .{&reader});
        var conflicted = false;
        for (0..16) |_| {
            const opened = reader.open() catch |err| {
                if (self.isCapacityRefusal(err)) {
                    try self.sleepRetry(1);
                    continue;
                }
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
            if (try self.retryCall(Reader.close, .{&reader})) break;
        }
        reader.deinit();
    }
    return error.Conflict;
}

fn readNextPage(self: *const Self, reader: *Reader, alloc: std.mem.Allocator) !Reader.Page {
    var last_err: anyerror = error.AuthorityUnavailable;
    for (0..256) |attempt| {
        if (reader.next(alloc)) |page| return page else |err| {
            if (err == error.ExchangeReadUnresolved or self.isTransientTransport(err)) {
                reader.failed = false;
                last_err = err;
                if (err != error.ExchangeReadUnresolved and attempt > 0) try self.sleepRetry(attempt);
                continue;
            }
            return err;
        }
    }
    return last_err;
}

fn loadCapturedRequest(self: *Self, arena: *std.heap.ArenaAllocator, store: *Store, original: r.Original) !LoadedCapturedRequest {
    var reader = try self.openPinnedReader(arena, store, original, .request);
    defer reader.deinit();

    var metadata_bytes: ?[]const u8 = null;
    var policy_bytes: ?[]const u8 = null;
    var batch_list: std.ArrayList(u8) = .empty;
    var expected_ordinal: u32 = 0;
    while (true) {
        const page = try self.readNextPage(&reader, arena.allocator());
        if (page.member) |member| {
            if (member.ordinal != expected_ordinal) return error.GrpcReplayGap;
            expected_ordinal += 1;
            const kind = std.enums.fromInt(root.Kind, member.kind) orelse return error.InvalidGrpcCapture;
            switch (kind) {
                .request_metadata => {
                    if (member.ordinal != 0 or metadata_bytes != null) return error.InvalidGrpcCapture;
                    metadata_bytes = page.bytes;
                },
                .request_batch => {
                    if (member.ordinal == 0 or policy_bytes != null or page.bytes.len == 0 or page.bytes.len > Capture.batch_part_bytes)
                        return error.InvalidGrpcCapture;
                    try batch_list.appendSlice(arena.allocator(), page.bytes);
                },
                .endpoint_policy => {
                    if (member.ordinal < 2 or policy_bytes != null) return error.InvalidGrpcCapture;
                    policy_bytes = page.bytes;
                },
                else => return error.InvalidGrpcCapture,
            }
        }
        if (page.complete) break;
    }
    for (0..16) |_| {
        if (try self.retryCall(Reader.close, .{&reader})) break;
    } else return error.CaptureWorkBudget;

    const raw_meta = metadata_bytes orelse return error.GrpcReplayGap;
    const raw_policy = policy_bytes orelse return error.GrpcReplayGap;
    if (batch_list.items.len == 0 or expected_ordinal < 3) return error.GrpcReplayGap;
    const parsed_req = try root.Request.parse(arena.allocator(), raw_meta);
    const parsed_policy = try root.Policy.parseOwned(arena.allocator(), raw_policy);
    return .{
        .request = parsed_req.request,
        .metadata_bytes = raw_meta,
        .batch_bytes = batch_list.items,
        .policy = parsed_policy.value,
        .policy_bytes = raw_policy,
        .policy_digest = r.digest(raw_policy),
    };
}

fn isPreAdmissionRejection(err: anyerror) bool {
    return switch (err) {
        error.ExpiredReconciliation,
        error.GrpcEndpointChanged,
        error.GrpcExplicitTrustRequired,
        error.GrpcRequestTooLarge,
        error.GrpcRequestNotGranted,
        error.GrpcRequestChanged,
        error.GrpcCredentialCapacity,
        error.GrpcCredentialRequiresTls,
        error.GrpcCredentialReferenceRequired,
        error.GrpcCredentialNotGranted,
        error.GrpcCredentialCaptureForbidden,
        error.GrpcFollowupNotGranted,
        error.GrpcFollowupNotSettled,
        error.GrpcFollowupChanged,
        error.GrpcBudgetExceeded,
        error.InvalidGrpcIdempotencyKey,
        error.InvalidGrpcCredential,
        error.DuplicateGrpcCredential,
        error.InvalidGrpcMetadata,
        error.InvalidGrpcRequest,
        error.InvalidGrpcSecret,
        error.InvalidGrpcBatch,
        error.InvalidGrpcShape,
        error.InvalidGrpcPolicy,
        error.InvalidGrpcEndpoint,
        error.InvalidGrpcLimits,
        error.InvalidGrpcCapture,
        error.NonCanonicalGrpcRequest,
        error.NonCanonicalGrpcPolicy,
        error.InvalidExchangeLineage,
        error.FileNotFound,
        => true,
        else => false,
    };
}

fn validateCapturedRequest(self: *Self, arena: *std.heap.ArenaAllocator, store: *Store, intent: Intent.Record, req: LoadedCapturedRequest) !void {
    if (nowMs(self.config.io) >= intent.reconcile_before_ms) return error.ExpiredReconciliation;
    if (intent.endpoint_revision != self.config.endpoint_revision) return error.GrpcEndpointChanged;
    try Intent.Secrets.validateGranted(self.config.endpoint.tls, self.config.credentials, req.request);
    const actual_trust = try Capture.trustDigest(arena.allocator(), self.config.io, self.config.endpoint);
    var policy_creds: [16]root.Policy.Credential = undefined;
    const creds_slice = try Intent.Secrets.toPolicyCredentials(self.config.credentials, &policy_creds);
    try req.policy.verifyEndpoint(
        self.config.endpoint_revision,
        self.config.endpoint,
        self.config.response_metadata,
        creds_slice,
        self.config.retry_policy,
        actual_trust,
    );
    try req.policy.validateRequest(req.request, req.metadata_bytes, req.batch_bytes);

    var check_secrets: Intent.Secrets = .{
        .gpa = self.allocator,
        .io = self.config.io,
        .credentials = self.config.credentials,
    };
    defer check_secrets.deinit();
    for (req.request.metadata) |field| if (field.value == .secret) {
        _ = try Intent.Secrets.resolve(&check_secrets, field.value.secret);
    };

    if (self.config.scope) |scope| {
        try scope.validateRequest(req.request);
    }

    if (intent.followup) |fw| {
        try fw.validateForChild(intent.original);
        const saved_lineage = (try self.retryCall(Holds.readLineage, .{ arena, self.config.client, fw.root, fw.lineage.ordinal })) orelse return error.InvalidExchangeLineage;
        try r.same(saved_lineage, fw.lineage);
        const parent_state = (try self.retryCall(Store.stateSnapshot, .{ store, fw.parent })) orelse return error.ExchangeUnavailable;
        if (!parent_state.state.model.completed or parent_state.state.model.outcome == null or
            parent_state.state.model.outcome.?.disposition != .closed_unknown)
            return error.GrpcFollowupNotSettled;
        const parent_req = try self.loadCapturedRequest(arena, store, fw.parent);
        _ = try root.Policy.followup(
            arena.allocator(),
            fw.lineage.reason,
            parent_req.policy,
            req.policy,
            req.request,
            req.metadata_bytes,
            req.batch_bytes,
        );
    }
}

const GateContext = struct {
    executor: *const Self,
    caller_pid: u64,
    commitment_key: [32]u8,
    effect_id: u64,
    attempt_id: u64,
    reconcile_before_ms: u64,
    expected_policy_digest: [32]u8,
    actual_policy_digest: [32]u8,

    fn check(raw: *anyopaque) !void {
        const self: *const GateContext = @ptrCast(@alignCast(raw));
        if (!std.mem.eql(u8, &self.expected_policy_digest, &self.actual_policy_digest))
            return error.GrpcEndpointChanged;
        if (nowMs(self.executor.config.io) >= self.reconcile_before_ms)
            return error.ExpiredReconciliation;
        const proc = try self.executor.queryProcess(self.caller_pid);
        if (self.executor.isProcessTerminal(proc)) return error.ProcessTerminated;
        if (proc.owner != self.executor.config.client.connection.principal or proc.generation != self.executor.config.generation)
            return error.StaleGeneration;
        const eff = (try self.executor.queryEffect(self.caller_pid, self.commitment_key, self.effect_id)) orelse return error.EffectSourceConflict;
        if (eff.phase != .authorized or eff.attempt != self.attempt_id or eff.executor != self.executor.config.client.connection.principal)
            return error.InvalidExchangeAttempt;
    }
};

fn runLifecycleStage(self: *const Self, lc: *Lifecycle, req: Lifecycle.Request) !void {
    const k = try self.retryCall(Lifecycle.stage, .{ lc, req });
    for (0..64) |_| {
        const auth: Lifecycle.Auth = .{
            .generation = self.config.generation,
            .sequence = try self.nextNativeSequence(),
        };
        switch (try self.retryCall(Lifecycle.stepWithAuth, .{ lc, k, auth })) {
            .pending => {},
            .complete => return,
            .aborted => return error.ExchangePublicationAborted,
        }
    }
    return error.CaptureWorkBudget;
}

fn commitCorrelatedCompletion(
    self: *Self,
    arena: *std.heap.ArenaAllocator,
    initial_loaded_node: LoadedActiveNode,
    completion: Intent.Completion,
) !void {
    try completion.validate();
    const intent = initial_loaded_node.node.intent;
    const tx_client: c.DirectTransactionClient = .{ .catalog = self.config.client };

    var loaded_node = initial_loaded_node;
    for (0..8) |conflict_attempt| {
        if (loaded_node.node.pending_completion_tx) |prev_tx| {
            for (0..32) |_| {
                const rec = try self.retryCall(c.DirectTransactionClient.recover, .{ tx_client, .{
                    .key = prev_tx.key,
                    .execution = prev_tx.execution,
                    .work = .{ .settle = .{ .operation = prev_tx.recover_settle, .steps = 64 } },
                    .close_input = false,
                } });
                if (rec == null or rec.?.status.cleanup_complete) break;
            } else return error.CaptureWorkBudget;
        }

        const cur_state = (try self.retryCall(Store.readState, .{ arena, self.config.client, intent.original, null })) orelse return error.InvalidExchangeProgress;
        if (cur_state.state.model.completed) {
            try self.unlinkActiveDirect(arena, intent.original.capture);
            return;
        }

        const attempt_seq = loaded_node.node.completion_attempts + 1;
        const tx_base = stageBase(intent.original.capture, 0x70, attempt_seq);
        const begin_op = self.op(tx_base);
        const kv_op = self.op(tx_base + 1);
        const log_op = self.op(tx_base + 2);
        const settle_op = self.op(tx_base + 3);
        const recover_op = self.op(tx_base + 4);
        const tx_key = try Store.key(self.config.client.connection, self.config.account, begin_op);
        const execution: p.Transaction.Execution = .{
            .realm = self.config.client.connection.scope.realm,
            .pid = intent.original.caller,
            .principal = self.config.client.connection.principal,
            .generation = self.config.generation,
            .code = self.config.code,
            .workload = self.config.workload,
            .input = null,
        };

        var updated_node = loaded_node;
        updated_node.node.pending_completion_tx = .{
            .key = tx_key,
            .execution = execution,
            .recover_settle = recover_op,
        };
        updated_node.node.completion_attempts = attempt_seq;
        loaded_node = try self.updateActiveNode(arena, updated_node);

        const fresh_state = (try self.retryCall(Store.readState, .{ arena, self.config.client, intent.original, null })) orelse return error.InvalidExchangeProgress;
        if (fresh_state.state.model.completed) {
            try self.unlinkActiveDirect(arena, intent.original.capture);
            return;
        }

        var targets = [2]p.Transaction.Target{
            .{ .object = intent.original.metadata.object, .kind = .kv, .partition = null },
            .{ .object = intent.reply_inbox.interpretation.object, .kind = .queue, .partition = intent.reply_inbox.partition },
        };
        if (targets[1].order(targets[0]) == .lt) {
            std.mem.swap(p.Transaction.Target, &targets[0], &targets[1]);
        }
        _ = try self.retryCall(c.DirectTransactionClient.begin, .{ tx_client, .{
            .key = tx_key,
            .fingerprint = try r.hash("transit.station.grpc.completion-tx.v1", .{
                .capture = intent.original.capture,
                .attempt = attempt_seq,
            }),
            .operation = begin_op,
            .namespace = self.config.namespace,
            .mode = .serializable,
            .selection = .{ .explicit_objects = &targets },
            .limits = c.DirectTransaction.default_limits,
            .deadline = null,
            .execution = execution,
            .budget = .{},
        } });
        _ = try self.retryCall(c.DirectTransactionClient.acquire, .{ tx_client, tx_key });
        const status_1 = try self.retryCall(c.DirectTransactionClient.inspect, .{ tx_client, tx_key });

        var next_stored = fresh_state.state;
        next_stored.model = try next_stored.model.apply(.{
            .expected_revision = next_stored.model.revision,
            .event = .complete,
        }, "");
        try next_stored.validate();

        const state_key = try arena.allocator().create([32]u8);
        state_key.* = try Store.manifestKey(intent.original, .state, .request, 0);
        var kv_changes: [2]c.storage.KVPartition.Change = undefined;
        kv_changes[0] = .{ .put = .{
            .key = state_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_stored, r.record_bytes) } } },
            .expect = .any,
            .expected_revision = fresh_state.revision,
        } };
        var unlink_changes: [1]c.storage.KVPartition.Change = undefined;
        const unlink_count: usize = if (intent.followup == null)
            try self.buildUnlinkChanges(arena, intent.original.capture, &unlink_changes)
        else
            0;
        for (0..unlink_count) |idx| kv_changes[1 + idx] = unlink_changes[idx];

        const kv_mutation = try KV.prepareMutation(arena, .{
            .definition = g.current_definition,
            .identity = kv_op,
            .target = intent.original.metadata.object,
            .action = .insert,
            .expected_definition = intent.original.metadata,
            .expected_data = null,
            .intent = undefined,
        }, Store.spec, kv_changes[0 .. 1 + unlink_count]);
        const staged_kv = try self.retryCapacity(c.DirectTransactionClient.stageKV, .{ tx_client, tx_key, status_1.revision, 1, kv_mutation });
        _ = try self.retryCall(c.DirectTransactionClient.execute, .{ tx_client, tx_key, staged_kv });

        const status_2 = try self.retryCall(c.DirectTransactionClient.inspect, .{ tx_client, tx_key });
        const comp_bytes = try completion.encodeAlloc(arena.allocator());
        const env: station.Envelope = .{
            .kind = .reply,
            .correlation = intent.correlation,
            .payload = comp_bytes,
        };
        const env_bytes = try env.encodeAlloc(arena.allocator());
        const cells = [_]c.fuze.Types.Values.Cell{
            .{ .value = .{ .atom = .{ .signed = @intCast(intent.original.caller) } } },
            .{ .value = .{ .atom = .{ .bytes = env_bytes } } },
        };
        const batch_buf = try arena.allocator().alloc(u8, 128 * 1024);
        const batch = try c.storage.LogBatch.encode(
            station.Runner.logSchema(intent.reply_inbox.interpretation.object.object),
            log_op,
            .queue,
            &.{.{ .cells = &cells, .visible_ms = 0 }},
            batch_buf,
        );
        const staged_log = try self.retryCapacity(c.DirectTransactionClient.stageLog, .{
            tx_client,
            tx_key,
            status_2.revision,
            2,
            .{ .append = .{
                .target = intent.reply_inbox,
                .operation = log_op,
                .kind = .queue,
                .producer = null,
                .rows = 1,
                .payload = c.storage.LogBatch.content(batch),
            } },
            try c.DirectTableProtocol.Binary.encode(arena.allocator(), batch),
        });
        _ = try self.retryCall(c.DirectTransactionClient.executeLog, .{ tx_client, tx_key, staged_log });

        var aborted = false;
        for (0..32) |_| {
            const settled = try self.retryCall(c.DirectTransactionClient.settle, .{ tx_client, tx_key, settle_op, .commit, 32 });
            if (settled.cleanup_complete) {
                if (settled.observation != .decided or settled.observation.decided.outcome != .committed) {
                    aborted = true;
                    break;
                }
                return;
            }
        }
        if (!aborted) return error.CaptureWorkBudget;
        if (conflict_attempt == 7) return error.TransactionAborted;
        try self.sleepRetry(conflict_attempt);
        loaded_node = (try self.readActiveNode(arena, intent.original.capture)) orelse return;
    }
    return error.TransactionAborted;
}

fn extractSealedResponseCompletion(self: *Self, arena: *std.heap.ArenaAllocator, store: *Store, snap: Store.Snapshot) !root.Completion {
    var reader = try self.openPinnedReader(arena, store, snap.head.original, .response);
    defer reader.deinit();
    var completion: ?root.Completion = null;
    while (true) {
        const page = try self.readNextPage(&reader, arena.allocator());
        if (page.member) |member| {
            const kind = std.enums.fromInt(root.Kind, member.kind) orelse return error.InvalidGrpcCapture;
            if (kind == .completion) {
                completion = try codec.decode(root.Completion, try p.Value.init(page.bytes));
            }
        }
        if (page.complete) break;
    }
    for (0..16) |_| {
        if (try self.retryCall(Reader.close, .{&reader})) break;
    } else return error.CaptureWorkBudget;
    return completion orelse error.GrpcReplayGap;
}

fn maybeReleaseFollowupHold(self: *Self, intent: Intent.Record) !void {
    const fw = intent.followup orelse return;
    const rel_base = stageBase(intent.original.capture, 0x70, 0);
    _ = try self.retryCall(Capture.releaseFollowupHold, .{
        self.allocator,
        self.config.client,
        self.config.account,
        self.config.namespace,
        rel_base,
        intent.original,
        fw,
    });
}

fn admitNode(self: *Self, arena: *std.heap.ArenaAllocator, initial_node: LoadedActiveNode, initial_claim: ?ClaimedRow) !?StepResult {
    var claimed = initial_claim;
    const intent = initial_node.node.intent;

    if (initial_node.node.pending_completion_tx) |prev_tx| {
        const tx_client: c.DirectTransactionClient = .{ .catalog = self.config.client };
        for (0..32) |_| {
            const rec = try self.retryCall(c.DirectTransactionClient.recover, .{ tx_client, .{
                .key = prev_tx.key,
                .execution = prev_tx.execution,
                .work = .{ .settle = .{ .operation = prev_tx.recover_settle, .steps = 64 } },
                .close_input = false,
            } });
            if (rec == null or rec.?.status.cleanup_complete) break;
        } else return error.CaptureWorkBudget;
    }

    var store = Store.init(self.allocator, self.config.client);
    defer store.deinit();
    var lc = Lifecycle.init(self.allocator, self.config.client);
    defer lc.deinit();

    var state = (try self.retryCall(Store.stateSnapshot, .{ &store, intent.original })) orelse return error.ExchangeUnavailable;
    const snap = (try self.retryCall(Store.snapshot, .{ &store, intent.original })) orelse return error.ExchangeUnavailable;

    if (state.state.model.completed) {
        if (claimed) |cl| try self.settleOutboxClaimOrReclaim(arena, cl, intent.original.capture);
        try self.maybeReleaseFollowupHold(intent);
        try self.unlinkActiveDirect(arena, intent.original.capture);
        const disp: @FieldType(OutcomeSummary, "disposition") = if (state.state.model.outcome) |out| switch (out.disposition) {
            .observed => .observed,
            .closed_unknown => .closed_unknown,
            .cancelled => .cancelled,
        } else .not_dispatched;
        return .{ .settled = .{
            .capture = intent.original.capture,
            .correlation = intent.correlation,
            .disposition = disp,
            .effect = if (state.state.model.admitted) |adm| adm.effect else null,
            .attempt = if (state.state.model.attempt) |att| att.attempt else null,
            .status = null,
        } };
    }

    // 1. Pre-admission & E1 admission / scheduling ACK settlement.
    if (state.state.model.pending == null and state.state.model.admitted == null and state.state.model.capture_failure == null) {
        try r.same(snap.head.request_seal orelse return error.IncompleteExchange, intent.request_seal);
        const loaded_req = try self.loadCapturedRequest(arena, &store, intent.original);
        if (self.validateCapturedRequest(arena, &store, intent, loaded_req)) |_| {} else |err| {
            if (!isPreAdmissionRejection(err)) return err;
            const fail_rec: Intent.FailureRecord = .{
                .definition = g.current_definition,
                .capture = intent.original.capture,
                .reason = .not_dispatched,
                .code = @errorName(err),
            };
            const fail_bytes = try p.Json.valueAllocBounded(arena.allocator(), fail_rec, r.record_bytes);
            const close_sub = std.mem.readInt(u32, r.digest(fail_bytes)[0..4], .little);
            const close_base = stageBase(intent.original.capture, 0x10, close_sub);
            try self.runLifecycleStage(&lc, .{
                .definition = g.current_definition,
                .original = intent.original,
                .key = try Store.key(self.config.client.connection, self.config.account, self.op(close_base)),
                .namespace = self.config.namespace,
                .base = close_base,
                .work = .{ .close_capture = .{
                    .failure = try c.DirectTableProtocol.Binary.encode(arena.allocator(), fail_bytes),
                    .complete = false,
                } },
            });
            try self.settleOutboxClaimOrReclaim(arena, claimed, intent.original.capture);
            claimed = null;
            state = (try self.retryCall(Store.stateSnapshot, .{ &store, intent.original })).?;
        }
    }

    if (state.state.model.capture_failure == null and (state.state.model.admitted == null or !state.state.model.acknowledged)) {
        const existing_pending = try self.retryCall(Lifecycle.readPending, .{ arena, self.config.client, intent.original });
        var can_reuse_stored = false;
        if (existing_pending) |sp| {
            if (!sp.value.claim_released and
                sp.value.claim.claim.operation.principal == self.config.client.connection.principal and
                sp.value.lease.claim.principal == self.config.client.connection.principal)
            {
                const now = (try self.applyQueue(arena, .{ .current_time = self.config.outbox })).current_time;
                try now.validate();
                can_reuse_stored = now.time.latest_ms < sp.value.lease.expires_ms;
            }
        }
        claimed = try self.refreshClaimBeforeAdmission(arena, claimed);
        if (claimed == null and !can_reuse_stored) {
            claimed = try self.waitClaimOutboxForCapture(arena, intent.original.capture);
        }

        const admit_work: Lifecycle.AdmitWork = blk: {
            if (existing_pending) |sp| {
                if (claimed) |cl| {
                    break :blk .{
                        .pending = sp.value.pending,
                        .admission = sp.value.admission,
                        .cursor = cl.cursor,
                        .claim = cl.claim,
                        .lease = cl.lease,
                        .settle_ack = self.config.fault != .stop_after_admit_no_ack,
                        .release_claim_read = self.config.fault != .stop_after_admit_no_ack,
                    };
                }
                break :blk .{
                    .pending = sp.value.pending,
                    .admission = sp.value.admission,
                    .cursor = .{ .receipt = sp.value.claim, .next = 0 },
                    .claim = sp.value.claim,
                    .lease = sp.value.lease,
                    .settle_ack = !state.state.model.acknowledged and self.config.fault != .stop_after_admit_no_ack,
                    .release_claim_read = self.config.fault != .stop_after_admit_no_ack,
                };
            }
            const cl = claimed orelse return error.InvalidExchangeProgress;
            const saved_adm = try Admission.prepare(
                self.config.client.connection,
                self.config.outbox,
                self.config.caller_pid,
                cl.page,
                0,
                self.config.generation,
                try self.nextNativeSequence(),
                self.config.client.key,
            );
            const adm_bytes = try saved_adm.encode(arena.allocator());
            const pend: r.Pending = .{
                .capture = intent.original.capture,
                .request = intent.request_seal,
                .source = saved_adm.source(),
                .commitment = try saved_adm.source().commitment(),
                .saved = .{ .bytes = adm_bytes.len, .sha256 = r.digest(adm_bytes) },
            };
            break :blk .{
                .pending = pend,
                .admission = try c.DirectTableProtocol.Binary.encode(arena.allocator(), adm_bytes),
                .cursor = cl.cursor,
                .claim = cl.claim,
                .lease = cl.lease,
                .settle_ack = self.config.fault != .stop_after_admit_no_ack,
                .release_claim_read = self.config.fault != .stop_after_admit_no_ack,
            };
        };

        const admit_hash = try r.hash("transit.station.grpc.admit-stage.v1", .{
            .claim = admit_work.claim.claim.operation,
            .ack = admit_work.settle_ack,
            .rel = admit_work.release_claim_read,
        });
        const admit_sub = std.mem.readInt(u32, admit_hash[0..4], .little);
        const admit_base = stageBase(intent.original.capture, 0x20, admit_sub);
        const admit_req: Lifecycle.Request = .{
            .definition = g.current_definition,
            .original = intent.original,
            .key = try Store.key(self.config.client.connection, self.config.account, self.op(admit_base)),
            .namespace = self.config.namespace,
            .base = admit_base,
            .work = .{ .admit = admit_work },
        };
        const admit_key = try self.retryCall(Lifecycle.stage, .{ &lc, admit_req });
        if (self.config.fault == .stop_after_pending) {
            _ = try self.retryCall(Lifecycle.step, .{ &lc, admit_key });
            _ = try self.retryCall(Lifecycle.step, .{ &lc, admit_key });
            return .{ .paused = .{
                .capture = intent.original.capture,
                .correlation = intent.correlation,
                .disposition = .paused,
                .effect = null,
                .attempt = null,
                .status = null,
            } };
        }
        for (0..64) |_| {
            const auth: Lifecycle.Auth = .{
                .generation = self.config.generation,
                .sequence = try self.nextNativeSequence(),
            };
            switch (try self.retryCall(Lifecycle.stepWithAuth, .{ &lc, admit_key, auth })) {
                .pending => {},
                .complete => break,
                .aborted => return error.ExchangePublicationAborted,
            }
        } else return error.CaptureWorkBudget;
        claimed = null;
        state = (try self.retryCall(Store.stateSnapshot, .{ &store, intent.original })).?;

        if (self.config.fault == .stop_after_admit_no_ack or self.config.fault == .stop_after_admit) {
            return .{ .paused = .{
                .capture = intent.original.capture,
                .correlation = intent.correlation,
                .disposition = .paused,
                .effect = state.state.model.admitted.?.effect,
                .attempt = null,
                .status = null,
            } };
        }
    } else if (claimed) |cl| {
        try self.settleOutboxClaimOrReclaim(arena, cl, intent.original.capture);
        claimed = null;
    }

    return null;
}

fn executeAndCompleteNode(self: *Self, arena: *std.heap.ArenaAllocator, initial_node: LoadedActiveNode) !StepResult {
    var loaded_node = initial_node;
    const intent = loaded_node.node.intent;

    var store = Store.init(self.allocator, self.config.client);
    defer store.deinit();
    var lc = Lifecycle.init(self.allocator, self.config.client);
    defer lc.deinit();

    var state = (try self.retryCall(Store.stateSnapshot, .{ &store, intent.original })) orelse return error.ExchangeUnavailable;
    var snap = (try self.retryCall(Store.snapshot, .{ &store, intent.original })) orelse return error.ExchangeUnavailable;

    if (state.state.model.completed) {
        try self.maybeReleaseFollowupHold(intent);
        try self.unlinkActiveDirect(arena, intent.original.capture);
        const disp: @FieldType(OutcomeSummary, "disposition") = if (state.state.model.outcome) |out| switch (out.disposition) {
            .observed => .observed,
            .closed_unknown => .closed_unknown,
            .cancelled => .cancelled,
        } else .not_dispatched;
        return .{ .settled = .{
            .capture = intent.original.capture,
            .correlation = intent.correlation,
            .disposition = disp,
            .effect = if (state.state.model.admitted) |adm| adm.effect else null,
            .attempt = if (state.state.model.attempt) |att| att.attempt else null,
            .status = null,
        } };
    }

    // 2. Dispatch, capture, observe / close_effect / cancel_effect, and Lifecycle .outcome.
    var transport_failure_code: ?[]const u8 = null;
    var observed_rpc_completion: ?root.Completion = null;
    if (state.state.model.admitted != null and state.state.model.outcome == null) {
        const pending = state.state.model.pending orelse return error.InvalidExchangeProgress;
        const effect_id = state.state.model.admitted.?.effect;
        var effect = (try self.queryEffect(intent.original.caller, pending.commitment.key, effect_id)) orelse return error.EffectSourceConflict;

        if (effect.phase == .pending) {
            const proc = try self.queryProcess(intent.original.caller);
            if (self.isProcessTerminal(proc)) {
                if (self.submitNative(.{ .cancel_effect = .{ .pid = intent.original.caller, .effect = effect.id } })) |_| {} else |cancel_err| {
                    if (!(cancel_err == error.Rejected and self.config.client.authority.last_rejection == .AttemptAlreadyAuthorized))
                        return cancel_err;
                }
                effect = (try self.queryEffect(intent.original.caller, pending.commitment.key, effect_id)).?;
            } else {
                const loaded_req = try self.loadCapturedRequest(arena, &store, intent.original);
                try self.validateCapturedRequest(arena, &store, intent, loaded_req);

                const attempt_pos = try self.submitNative(.{ .dispatch = .{
                    .pid = intent.original.caller,
                    .effect = effect.id,
                    .reconcile_before_ms = intent.reconcile_before_ms,
                    .max_observations = 1,
                } });
                effect = (try self.queryEffect(intent.original.caller, pending.commitment.key, effect_id)).?;
                if (effect.attempt != attempt_pos or effect.executor != self.config.client.connection.principal)
                    return error.InvalidExchangeAttempt;

                const att_base = stageBase(intent.original.capture, 0x30, @truncate(self.config.generation));
                try self.runLifecycleStage(&lc, .{
                    .definition = g.current_definition,
                    .original = intent.original,
                    .key = try Store.key(self.config.client.connection, self.config.account, self.op(att_base)),
                    .namespace = self.config.namespace,
                    .base = att_base,
                    .work = .{ .attempt = .{ .effect = effect.id, .generation = self.config.generation } },
                });
                state = (try self.retryCall(Store.stateSnapshot, .{ &store, intent.original })).?;
                const attempt_rec = state.state.model.attempt.?;

                if (self.config.fault == .stop_after_dispatch) {
                    return .{ .paused = .{
                        .capture = intent.original.capture,
                        .correlation = intent.correlation,
                        .disposition = .paused,
                        .effect = effect.id,
                        .attempt = attempt_rec.attempt,
                        .status = null,
                    } };
                }

                const decoded_batch = try root.Batch.decode(loaded_req.batch_bytes, loaded_req.request.shape, self.config.endpoint.limits);
                var secrets: Intent.Secrets = .{
                    .gpa = self.allocator,
                    .io = self.config.io,
                    .credentials = self.config.credentials,
                };
                defer secrets.deinit();
                var fields: [64]grpc.Entry = undefined;
                const rendered_req = try loaded_req.request.render(
                    decoded_batch.messages(),
                    &fields,
                    .{ .context = &secrets, .resolve = Intent.Secrets.resolve },
                    self.config.endpoint.limits,
                );
                var secret_count: u32 = 0;
                for (loaded_req.request.metadata) |field| {
                    if (field.value == .secret) secret_count += 1;
                }
                var sink: Capture.ResponseSink = .{
                    .allocator = self.allocator,
                    .store = &store,
                    .account = self.config.account,
                    .namespace = self.config.namespace,
                    .next_base = stageBase(intent.original.capture, 0x40, 0),
                    .original = intent.original,
                    .stream = self.config.stream,
                    .staging = self.config.staging,
                    .attempt = attempt_rec,
                    .allowlist = self.config.response_metadata,
                    .planned = .{ .messages = @intCast(decoded_batch.count), .wire_bytes = decoded_batch.wire_bytes },
                    .request_secrets = secret_count,
                    .fail_after_chunks = if (self.config.fault == .fail_capture_after_first_chunk) 1 else null,
                };
                var gate_ctx: GateContext = .{
                    .executor = self,
                    .caller_pid = intent.original.caller,
                    .commitment_key = pending.commitment.key,
                    .effect_id = effect.id,
                    .attempt_id = attempt_rec.attempt,
                    .reconcile_before_ms = intent.reconcile_before_ms,
                    .expected_policy_digest = loaded_req.policy_digest,
                    .actual_policy_digest = loaded_req.policy_digest,
                };
                var ep = self.config.endpoint;
                const remaining = intent.reconcile_before_ms -| nowMs(self.config.io);
                ep.timeout_ms = @intCast(@max(@as(u64, 1), @min(@as(u64, ep.timeout_ms), remaining)));

                const started_awake = std.Io.Clock.awake.now(self.config.io);
                const started_ms = nowMs(self.config.io);
                const rpc_res = if (remaining == 0)
                    @as(anyerror!grpc.Result, error.ExpiredReconciliation)
                else
                    grpc.executeWithGate(
                        self.allocator,
                        self.config.io,
                        ep,
                        rendered_req,
                        sink.transportCapture(),
                        .{ .context = &gate_ctx, .check = GateContext.check },
                    );

                if (rpc_res) |resp| {
                    if (self.config.observer) |obs| {
                        obs.on_transport(obs.context, .{ .status = resp.status, .attempt_position = attempt_pos, .err_name = null });
                    }
                    const elapsed_ns: u64 = @intCast(started_awake.durationTo(std.Io.Clock.awake.now(self.config.io)).toNanoseconds());
                    if (sink.finish(resp, .{ .started_ms = started_ms, .elapsed_ns = elapsed_ns })) |comp| {
                        if (sink.sealResponse()) |_| {
                            observed_rpc_completion = comp;
                        } else |seal_err| {
                            transport_failure_code = @errorName(seal_err);
                            try self.recoverPendingTokens();
                        }
                    } else |fin_err| {
                        transport_failure_code = @errorName(fin_err);
                        try self.recoverPendingTokens();
                    }
                } else |err| {
                    if (self.config.observer) |obs| {
                        obs.on_transport(obs.context, .{ .status = null, .attempt_position = attempt_pos, .err_name = @errorName(err) });
                    }
                    transport_failure_code = @errorName(err);
                    try self.recoverPendingTokens();
                }

                state = (try self.retryCall(Store.stateSnapshot, .{ &store, intent.original })).?;
                snap = (try self.retryCall(Store.snapshot, .{ &store, intent.original })).?;
                if (self.config.fault == .stop_after_response_seal and state.state.model.response_seal != null) {
                    return .{ .paused = .{
                        .capture = intent.original.capture,
                        .correlation = intent.correlation,
                        .disposition = .paused,
                        .effect = effect.id,
                        .attempt = attempt_rec.attempt,
                        .status = if (observed_rpc_completion) |c_val| c_val.status else null,
                    } };
                }
            }
        }

        effect = (try self.queryEffect(intent.original.caller, pending.commitment.key, effect_id)).?;
        state = (try self.retryCall(Store.stateSnapshot, .{ &store, intent.original })).?;
        snap = (try self.retryCall(Store.snapshot, .{ &store, intent.original })).?;

        if (effect.phase == .authorized or effect.phase == .unknown) {
            if (state.state.model.response_seal) |resp_seal| {
                const comp = observed_rpc_completion orelse try self.extractSealedResponseCompletion(arena, &store, snap);
                observed_rpc_completion = comp;
                const witness_val = try codec.encode(ObservedWitness{
                    .status = comp.status,
                    .sent_messages = comp.sent_messages,
                    .received_messages = comp.received_messages,
                    .half_closed = switch (comp.half_closed) {
                        .no => .no,
                        .yes => .yes,
                    },
                    .seal_sha256 = resp_seal.witness.sha256,
                });
                const obs_res = self.submitNative(.{ .observe = .{
                    .pid = intent.original.caller,
                    .effect = effect.id,
                    .attempt = effect.attempt.?,
                    .result = witness_val,
                } });
                if (obs_res) |_| {} else |obs_err| {
                    if (obs_err == error.Rejected and self.config.client.authority.last_rejection == .DeadlineExpired) {
                        if (self.submitNative(.{ .close_effect = .{
                            .pid = intent.original.caller,
                            .effect = effect.id,
                            .attempt = effect.attempt.?,
                            .reason = .deadline,
                        } })) |_| {} else |close_err| {
                            if (!(close_err == error.Rejected and self.config.client.authority.last_rejection == .ReconciliationClosed))
                                return close_err;
                        }
                    } else if (!(obs_err == error.Rejected and self.config.client.authority.last_rejection == .ReconciliationClosed)) {
                        return obs_err;
                    }
                }
            } else {
                if (self.submitNative(.{ .close_effect = .{
                    .pid = intent.original.caller,
                    .effect = effect.id,
                    .attempt = effect.attempt.?,
                    .reason = .abandoned,
                } })) |_| {} else |close_err| {
                    if (!(close_err == error.Rejected and self.config.client.authority.last_rejection == .ReconciliationClosed))
                        return close_err;
                }
            }
            effect = (try self.queryEffect(intent.original.caller, pending.commitment.key, effect_id)).?;
        }

        if (self.config.fault == .stop_after_observe and effect.phase == .observed) {
            return .{ .paused = .{
                .capture = intent.original.capture,
                .correlation = intent.correlation,
                .disposition = .paused,
                .effect = effect.id,
                .attempt = effect.attempt,
                .status = if (observed_rpc_completion) |c_val| c_val.status else null,
            } };
        }

        if (effect.phase == .observed or effect.phase == .closed_unknown or effect.phase == .cancelled) {
            const need_failure = state.state.model.response_seal == null and state.state.model.capture_failure == null;
            const fail_bin: ?c.DirectTableProtocol.Binary = if (need_failure) blk: {
                const fail_rec: Intent.FailureRecord = .{
                    .definition = g.current_definition,
                    .capture = intent.original.capture,
                    .reason = if (effect.phase == .cancelled) .cancelled else .closed_unknown,
                    .code = if (effect.phase == .cancelled) "GrpcEffectCancelled" else (transport_failure_code orelse "RecoveredIncompleteAttempt"),
                };
                const raw = try p.Json.valueAllocBounded(arena.allocator(), fail_rec, r.record_bytes);
                break :blk try c.DirectTableProtocol.Binary.encode(arena.allocator(), raw);
            } else null;

            const is_cancelled = effect.phase == .cancelled;
            const out_hash = try r.hash("transit.station.grpc.outcome-stage.v1", .{
                .gen = self.config.generation,
                .fail = fail_bin,
                .complete = is_cancelled,
            });
            const out_sub = std.mem.readInt(u32, out_hash[0..4], .little);
            const out_base = stageBase(intent.original.capture, 0x50, out_sub);
            try self.runLifecycleStage(&lc, .{
                .definition = g.current_definition,
                .original = intent.original,
                .key = try Store.key(self.config.client.connection, self.config.account, self.op(out_base)),
                .namespace = self.config.namespace,
                .base = out_base,
                .work = .{ .outcome = .{
                    .effect = effect.id,
                    .generation = self.config.generation,
                    .failure = fail_bin,
                    .complete = is_cancelled,
                } },
            });
            state = (try self.retryCall(Store.stateSnapshot, .{ &store, intent.original })).?;

            if (is_cancelled) {
                try self.maybeReleaseFollowupHold(intent);
                try self.unlinkActiveDirect(arena, intent.original.capture);
                return .{ .settled = .{
                    .capture = intent.original.capture,
                    .correlation = intent.correlation,
                    .disposition = .cancelled,
                    .effect = effect.id,
                    .attempt = null,
                    .status = null,
                } };
            }
            if (self.config.fault == .stop_after_outcome_before_reply) {
                return .{ .paused = .{
                    .capture = intent.original.capture,
                    .correlation = intent.correlation,
                    .disposition = .paused,
                    .effect = effect.id,
                    .attempt = effect.attempt,
                    .status = if (observed_rpc_completion) |c_val| c_val.status else null,
                } };
            }
        }
    }

    // 3. Build correlated Completion and commit atomic .reply + Model.completed = true transaction.
    state = (try self.retryCall(Store.stateSnapshot, .{ &store, intent.original })) orelse return error.ExchangeUnavailable;
    snap = (try self.retryCall(Store.snapshot, .{ &store, intent.original })) orelse return error.ExchangeUnavailable;
    if (state.state.model.outcome) |out| {
        if (out.disposition == .cancelled) {
            try self.maybeReleaseFollowupHold(intent);
            try self.unlinkActiveDirect(arena, intent.original.capture);
            return .{ .settled = .{
                .capture = intent.original.capture,
                .correlation = intent.correlation,
                .disposition = .cancelled,
                .effect = out.effect,
                .attempt = null,
                .status = null,
            } };
        }
    }

    const completion: Intent.Completion = blk: {
        if (state.state.model.outcome) |out| {
            switch (out.disposition) {
                .observed => {
                    const pending = state.state.model.pending.?;
                    const eff = (try self.queryEffect(intent.original.caller, pending.commitment.key, out.effect)).?;
                    const witness = try codec.decode(ObservedWitness, eff.result orelse return error.InvalidExchangeOutcome);
                    try r.same(witness.seal_sha256, out.seal.?.witness.sha256);
                    break :blk .{
                        .definition = g.current_definition,
                        .capture = intent.original.capture,
                        .correlation = intent.correlation,
                        .disposition = .observed,
                        .effect = out.effect,
                        .attempt = out.attempt.?.attempt,
                        .status = witness.status,
                        .sent_messages = witness.sent_messages,
                        .received_messages = witness.received_messages,
                        .half_closed = witness.half_closed == .yes,
                        .response_seal = out.seal.?,
                        .diagnostic = null,
                    };
                },
                .closed_unknown => {
                    const fail_code = if (try self.retryCall(Lifecycle.readFailure, .{ arena, self.config.client, intent.original })) |raw| code_blk: {
                        const parsed = (try p.Json.parseFromSlice(Intent.FailureRecord, arena.allocator(), raw)).value;
                        try parsed.validate();
                        break :code_blk parsed.code;
                    } else "ClosedUnknown";
                    break :blk .{
                        .definition = g.current_definition,
                        .capture = intent.original.capture,
                        .correlation = intent.correlation,
                        .disposition = .closed_unknown,
                        .effect = out.effect,
                        .attempt = out.attempt.?.attempt,
                        .status = null,
                        .sent_messages = null,
                        .received_messages = null,
                        .half_closed = null,
                        .response_seal = null,
                        .diagnostic = fail_code,
                    };
                },
                .cancelled => unreachable,
            }
        } else {
            const raw_fail = (try self.retryCall(Lifecycle.readFailure, .{ arena, self.config.client, intent.original })) orelse return error.InvalidExchangeOutcome;
            const parsed = (try p.Json.parseFromSlice(Intent.FailureRecord, arena.allocator(), raw_fail)).value;
            try parsed.validate();
            break :blk .{
                .definition = g.current_definition,
                .capture = intent.original.capture,
                .correlation = intent.correlation,
                .disposition = .not_dispatched,
                .effect = null,
                .attempt = null,
                .status = null,
                .sent_messages = null,
                .received_messages = null,
                .half_closed = null,
                .response_seal = null,
                .diagnostic = parsed.code,
            };
        }
    };

    if (try self.readActiveNode(arena, intent.original.capture)) |current_node| {
        loaded_node = current_node;
        try self.commitCorrelatedCompletion(arena, loaded_node, completion);
        if (intent.followup != null) {
            try self.maybeReleaseFollowupHold(intent);
            try self.unlinkActiveDirect(arena, intent.original.capture);
        }
    }

    return .{ .settled = .{
        .capture = intent.original.capture,
        .correlation = intent.correlation,
        .disposition = switch (completion.disposition) {
            .observed => .observed,
            .not_dispatched => .not_dispatched,
            .closed_unknown => .closed_unknown,
        },
        .effect = completion.effect,
        .attempt = completion.attempt,
        .status = completion.status,
    } };
}

fn claimAndAdmitOneSlot(self: *Self, arena: *std.heap.ArenaAllocator, receipt: p.StreamQueue.ClaimReceipt) !?StepResult {
    const claimed = try self.loadClaimedRow(arena, receipt);
    const linked = try self.linkActive(arena, claimed.intent);
    const slot_idx = self.insertOrUpdateSlot(claimed.intent.original.capture, claimed.claim) orelse return error.InvalidActiveSlotBudget;
    self.pending_claim = null;
    if (self.config.fault == .stop_after_link) {
        self.clearSlot(slot_idx);
        return .{ .paused = .{
            .capture = claimed.intent.original.capture,
            .correlation = claimed.intent.correlation,
            .disposition = .paused,
            .effect = null,
            .attempt = null,
            .status = null,
        } };
    }
    if (try self.admitNode(arena, linked, claimed)) |early| {
        self.clearSlot(slot_idx);
        if (early == .settled) self.completed_captures += 1;
        return early;
    }
    self.slots[slot_idx].?.claim = null;
    self.slots[slot_idx].?.admitted = true;
    return null;
}

fn fillRecoverySlots(self: *Self, arena: *std.heap.ArenaAllocator) !void {
    var nodes_buf: [8]LoadedActiveNode = undefined;
    var keys_buf: [8][Intent.active_key_bytes]u8 = undefined;
    while (!self.recovery_complete and self.active_slots < self.config.max_active_slots) {
        if (self.config.fault != .none and self.active_slots > 0) break;
        const start_cursor = self.active_cursor;
        const scan = try self.listActiveCaptures(arena, start_cursor, &nodes_buf, &keys_buf);
        var inserted_any = false;
        var exhausted_slots = false;
        var idx: usize = 0;
        while (idx < scan.count) : (idx += 1) {
            const cap = nodes_buf[idx].node.intent.original.capture;
            if (self.findSlot(cap) != null) continue;
            _ = self.insertOrUpdateSlot(cap, null) orelse unreachable;
            inserted_any = true;
            if (self.active_slots == self.config.max_active_slots or self.config.fault != .none) {
                if (idx + 1 < scan.count or scan.has_more) {
                    self.active_cursor = keys_buf[idx];
                    exhausted_slots = true;
                }
                break;
            }
        }
        if (exhausted_slots) break;
        if (scan.has_more) {
            self.active_cursor = keys_buf[scan.count - 1];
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

fn stepOnceAttempt(self: *Self) !StepResult {
    try self.validateConfig();
    errdefer self.tokens_recovered = false;
    if (!self.tokens_recovered) {
        try self.recoverPendingTokens();
        self.tokens_recovered = true;
    }
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();

    if (self.pending_claim) |receipt| {
        if (self.findFreeSlot() != null) {
            if (try self.claimAndAdmitOneSlot(&arena, receipt)) |early| return early;
        }
    }

    try self.fillRecoverySlots(&arena);

    while (self.active_slots < self.config.max_active_slots) {
        if (self.config.fault != .none and self.active_slots > 0) break;
        if (self.pending_claim == null) {
            self.pending_claim = (try self.claimOutboxReceipt(&arena)) orelse break;
        }
        if (try self.claimAndAdmitOneSlot(&arena, self.pending_claim.?)) |early| return early;
    }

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
        const slot = self.slots[idx].?;
        var loaded_node = (try self.readActiveNode(&arena, slot.capture)) orelse {
            self.clearSlot(idx);
            continue;
        };
        if (!slot.admitted) {
            const maybe_cl = if (slot.claim) |cr| try self.loadClaimedRow(&arena, cr) else null;
            if (try self.admitNode(&arena, loaded_node, maybe_cl)) |early| {
                self.clearSlot(idx);
                if (early == .settled) self.completed_captures += 1;
                return early;
            }
            self.slots[idx].?.claim = null;
            self.slots[idx].?.admitted = true;
            loaded_node = (try self.readActiveNode(&arena, slot.capture)) orelse {
                self.clearSlot(idx);
                continue;
            };
        }

        const res = try self.executeAndCompleteNode(&arena, loaded_node);
        self.clearSlot(idx);
        if (res == .settled) self.completed_captures += 1;
        return res;
    }
}

pub fn stepOnce(self: *Self) !StepResult {
    try self.validateConfig();
    var last_err: anyerror = error.AuthorityUnavailable;
    for (0..6) |_| {
        return self.stepOnceAttempt() catch |err| {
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

/// Performs a bounded `DirectQueue` `WAIT` (`1..1000 ms`) on `outbox` when all
/// active slots are idle and recovery discovery is complete. Returns `true`
/// when an intent claim receipt was accepted into `pending_claim`.
pub fn waitForWork(self: *Self, wait_ms: u32) !bool {
    try self.validateConfig();
    if (wait_ms == 0 or self.active_slots > 0 or self.pending_claim != null or !self.recovery_complete)
        return false;
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();
    const clamped_ms = @min(c.client.WaitHint.max_ms, wait_ms);
    const op_id = try self.dynamicOpId(&arena);
    const claim_req: p.StreamQueue.Claim = .{
        .target = self.config.outbox,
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
                self.pending_claim = receipt.claim;
                return true;
            }
            return false;
        },
        else => return error.QueueClaimUnavailable,
    }
}

test "transactional gRPC executor enforces 1..16 active slot bounds and suppresses QueueWait while occupied" {
    const t = std.testing;
    const scope: d.Scope = .{ .realm = 1, .resource = 2, .catalog = 3 };
    const def: d.Definition = .{
        .object = .{ .scope = scope, .branch = 1, .object = 20 },
        .revision = 1,
        .digest = @splat(0xbb),
    };
    const part: p.StreamQueue.Partition = .{
        .definition = g.current_definition,
        .interpretation = def,
        .partition = 0,
    };
    const dummy_cfg: Config = .{
        .client = undefined,
        .io = undefined,
        .account = @splat(2),
        .namespace = 1,
        .caller_pid = 1,
        .generation = 1,
        .metadata = def,
        .staging = def,
        .stream = undefined,
        .outbox = part,
        .reply_inbox = part,
        .endpoint_revision = 1,
        .endpoint = .{
            .host = "localhost",
            .address = "127.0.0.1",
            .port = 9443,
            .tls = true,
            .timeout_ms = 1000,
        },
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
    _ = exec.insertOrUpdateSlot(.{ .scope = scope, .principal = 6, .operation = 1 }, null);
    _ = exec.insertOrUpdateSlot(.{ .scope = scope, .principal = 6, .operation = 2 }, null);
    try t.expectEqual(@as(u8, 2), exec.active_slots);
    try t.expectEqual(@as(u8, 2), exec.peak_active_slots);
    try t.expectEqual(@as(?u8, null), exec.insertOrUpdateSlot(.{ .scope = scope, .principal = 6, .operation = 3 }, null));
    try t.expect(!(try exec.waitForWork(500)));
}
