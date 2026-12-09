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
local_counter: u32 = 1,
process_nonce: ?u16 = null,

pub fn init(allocator: std.mem.Allocator, config: Config) Self {
    return .{ .allocator = allocator, .config = config };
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
    if (self.process_nonce == null) {
        var bytes: [2]u8 = undefined;
        try self.config.io.randomSecure(&bytes);
        self.process_nonce = std.mem.readInt(u16, &bytes, .little);
    }
    const cut = (try Queue.apply(arena, self.config.client, .{ .observe = self.config.outbox })).cut;
    const seq = self.local_counter;
    self.local_counter +%= 64;
    if (self.local_counter == 0) self.local_counter = 64;
    const lsn_part: u64 = cut.accepted.next_lsn & 0xFFF;
    const nonce_part: u64 = self.process_nonce.?;
    return (@as(u64, 2) << 48) | (lsn_part << 32) | (nonce_part << 16) | (@as(u64, seq) & 0xFFFF);
}

fn nextNativeSequence(self: *const Self) !u64 {
    const res = try self.config.client.authority.query(.{
        .realm = self.config.client.connection.scope.realm,
        .principal = self.config.client.connection.principal,
        .kind = .{ .authorization = .{ .kind = .identity } },
    }, self.config.client.key);
    return res.principal_sequence + 1;
}

fn submitNative(self: *const Self, cmd: g.Command) !u64 {
    const seq = try self.nextNativeSequence();
    const signed = try g.sign(.{
        .realm = self.config.client.connection.scope.realm,
        .principal = self.config.client.connection.principal,
        .sequence = seq,
        .command = cmd,
    }, self.config.client.key);
    return (try self.config.client.authority.submit(signed)).position;
}

fn queryEffect(self: *const Self, pid: u64, key: [32]u8, expected_id: ?u64) !?g.Effect {
    const res = try self.config.client.authority.query(.{
        .realm = self.config.client.connection.scope.realm,
        .principal = self.config.client.connection.principal,
        .kind = .{ .effect_admission = .{ .pid = pid, .key = key } },
    }, self.config.client.key);
    if (res.body.effect_admission) |eff| {
        if (expected_id) |id| if (eff.id != id) return error.EffectSourceConflict;
        return eff;
    }
    return null;
}

fn queryProcess(self: *const Self, pid: u64) !g.Process {
    const res = try self.config.client.authority.query(.{
        .realm = self.config.client.connection.scope.realm,
        .principal = self.config.client.connection.principal,
        .kind = .{ .process = pid },
    }, self.config.client.key);
    return res.body.process.process;
}

fn isProcessTerminal(self: *const Self, proc: g.Process) bool {
    if (proc.lifecycle != .running) return true;
    if (proc.settle_before_ms) |cutoff| {
        if (nowMs(self.config.io) >= cutoff) return true;
    }
    return false;
}

pub fn recoverPendingTokens(self: *Self) !void {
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
        const page = try Token.list(self.config.client, self.config.account, after, true);
        for (page.entries) |maybe_entry| {
            const prog = maybe_entry orelse continue;
            const key = prog.receipt.binding.key;
            switch (prog.receipt.binding.intent) {
                .external => |ext| {
                    var scratch: std.heap.ArenaAllocator = .init(self.allocator);
                    defer scratch.deinit();
                    if (ext.record.format != c.DirectOwnedRecord.format) continue;
                    const raw = try c.DirectRecord.read(scratch.allocator(), self.config.client, ext.record);
                    const wrapper = (try p.Json.parseFromSlice(c.DirectOwnedRecord.Envelope, scratch.allocator(), raw)).value;
                    try wrapper.validate(ext.record);
                    if (wrapper.format == Store.original_format) {
                        for (0..128) |_| {
                            const res = store.step(key) catch |err| {
                                if (err == error.ExchangeClosed or err == error.ExchangeRetired) {
                                    _ = try c.DirectProgressRecord.advance(self.config.client, .{
                                        .key = key,
                                        .expected = prog.revision,
                                        .pending = false,
                                        .cancel = true,
                                        .format = Store.progress_format,
                                        .bytes = try c.DirectTableProtocol.Binary.encode(scratch.allocator(), "superseded"),
                                    });
                                    break;
                                }
                                return err;
                            };
                            if (res != .pending) break;
                        } else return error.CaptureWorkBudget;
                    } else if (wrapper.format == Holds.original_format) {
                        for (0..64) |_| {
                            if (try holds.step(key) != .pending) break;
                        } else return error.CaptureWorkBudget;
                    } else if (wrapper.format == Lifecycle.original_format) {
                        for (0..64) |_| {
                            const auth: Lifecycle.Auth = .{
                                .generation = self.config.generation,
                                .sequence = try self.nextNativeSequence(),
                            };
                            const res = lc.stepWithAuth(key, auth) catch |err| {
                                if (err == error.ExchangeClosed or err == error.ExchangeRetired) {
                                    _ = try c.DirectProgressRecord.advance(self.config.client, .{
                                        .key = key,
                                        .expected = prog.revision,
                                        .pending = false,
                                        .cancel = true,
                                        .format = Lifecycle.progress_format,
                                        .bytes = try c.DirectTableProtocol.Binary.encode(scratch.allocator(), "superseded"),
                                    });
                                    break;
                                }
                                return err;
                            };
                            if (res != .pending) break;
                        } else return error.CaptureWorkBudget;
                    } else if (wrapper.format == Retirement.original_format) {
                        for (0..128) |_| {
                            if (try ret.step(key) != .pending) break;
                        } else return error.CaptureWorkBudget;
                    } else if (wrapper.format == Reader.original_format) {
                        const unguarded = try store.unguard(try wrapper.bytes.decode(scratch.allocator(), c.DirectRecord.max_bytes), null);
                        const saved_read = (try p.Json.parseFromSlice(Reader.Saved, scratch.allocator(), unguarded)).value;
                        var reader = try Reader.init(self.allocator, self.config.client, saved_read);
                        defer reader.deinit();
                        for (0..16) |_| {
                            if (try reader.close()) break;
                        } else return error.CaptureWorkBudget;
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
                            const rec = try tx_client.recover(.{
                                .key = key,
                                .execution = exec_cond,
                                .work = .{ .settle = .{ .operation = recover_op, .steps = 64 } },
                                .close_input = false,
                            });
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

const LoadedActiveHead = struct {
    head: Intent.ActiveHead,
    revision: ?c.fuze.TableRow.Identity,
};

const LoadedActiveNode = struct {
    node: Intent.ActiveNode,
    revision: c.fuze.TableRow.Identity,
};

fn readActiveHead(self: *const Self, arena: *std.heap.ArenaAllocator) !LoadedActiveHead {
    const key = try Intent.activeHeadKey(self.config.outbox);
    const read = (try KV.apply(arena, self.config.client, .{ .get = .{ .object = self.config.metadata.object, .key = &key } })).value;
    try r.same(read.interpretation.interpretation, self.config.metadata);
    if (read.value) |cell| {
        if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidExchangeProgress;
        const parsed = (try p.Json.parseFromSlice(Intent.ActiveHead, arena.allocator(), cell.value.atom.bytes)).value;
        try parsed.validate();
        return .{ .head = parsed, .revision = read.revision orelse return error.InvalidExchangeProgress };
    }
    return .{ .head = .{ .definition = g.current_definition, .head = null }, .revision = null };
}

fn readActiveNode(self: *const Self, arena: *std.heap.ArenaAllocator, capture: d.Operation) !?LoadedActiveNode {
    const key = try Intent.activeNodeKey(self.config.outbox, capture);
    const read = (try KV.apply(arena, self.config.client, .{ .get = .{ .object = self.config.metadata.object, .key = &key } })).value;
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

fn linkActive(self: *Self, arena: *std.heap.ArenaAllocator, intent: Intent.Record) !LoadedActiveNode {
    if (try self.readActiveNode(arena, intent.original.capture)) |existing| {
        try r.same(existing.node.intent, intent);
        return existing;
    }
    const current_head = try self.readActiveHead(arena);
    const node: Intent.ActiveNode = .{
        .definition = g.current_definition,
        .intent = intent,
        .next = current_head.head.head,
        .pending_completion_tx = null,
        .completion_attempts = 0,
    };
    try node.validate();
    const new_head: Intent.ActiveHead = .{
        .definition = g.current_definition,
        .head = intent.original.capture,
    };
    const head_key = try arena.allocator().create([32]u8);
    head_key.* = try Intent.activeHeadKey(self.config.outbox);
    const node_key = try arena.allocator().create([32]u8);
    node_key.* = try Intent.activeNodeKey(self.config.outbox, intent.original.capture);
    const changes = [_]c.storage.KVPartition.Change{
        .{ .put = .{
            .key = node_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), node, r.record_bytes) } } },
            .expect = .absent,
        } },
        .{ .put = .{
            .key = head_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), new_head, r.record_bytes) } } },
            .expect = if (current_head.revision == null) .absent else .any,
            .expected_revision = current_head.revision,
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
    _ = (try KV.apply(arena, self.config.client, .{ .mutate = mutation })).operation orelse return error.ExchangePublicationUnresolved;
    return (try self.readActiveNode(arena, intent.original.capture)) orelse error.InvalidExchangeProgress;
}

fn updateActiveNode(self: *Self, arena: *std.heap.ArenaAllocator, loaded: LoadedActiveNode) !LoadedActiveNode {
    const node_key = try arena.allocator().create([32]u8);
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
    _ = (try KV.apply(arena, self.config.client, .{ .mutate = mutation })).operation orelse return error.ExchangePublicationUnresolved;
    return (try self.readActiveNode(arena, loaded.node.intent.original.capture)) orelse error.InvalidExchangeProgress;
}

fn buildUnlinkChanges(
    self: *const Self,
    arena: *std.heap.ArenaAllocator,
    capture: d.Operation,
    out_changes: *[2]c.storage.KVPartition.Change,
) !usize {
    const head_loaded = try self.readActiveHead(arena);
    const first = head_loaded.head.head orelse return 0;
    const target_node = (try self.readActiveNode(arena, capture)) orelse return 0;
    const remove_key = try arena.allocator().create([32]u8);
    remove_key.* = try Intent.activeNodeKey(self.config.outbox, capture);

    if (std.meta.eql(first, capture)) {
        const head_key = try arena.allocator().create([32]u8);
        head_key.* = try Intent.activeHeadKey(self.config.outbox);
        const updated_head: Intent.ActiveHead = .{
            .definition = g.current_definition,
            .head = target_node.node.next,
        };
        out_changes[0] = .{ .put = .{
            .key = head_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), updated_head, r.record_bytes) } } },
            .expect = .any,
            .expected_revision = head_loaded.revision,
        } };
        out_changes[1] = .{ .remove = remove_key };
        return 2;
    }

    var cursor_cap = first;
    for (0..256) |_| {
        const prev = (try self.readActiveNode(arena, cursor_cap)) orelse return 0;
        const next_cap = prev.node.next orelse return 0;
        if (std.meta.eql(next_cap, capture)) {
            var updated_prev = prev.node;
            updated_prev.next = target_node.node.next;
            const prev_key = try arena.allocator().create([32]u8);
            prev_key.* = try Intent.activeNodeKey(self.config.outbox, cursor_cap);
            out_changes[0] = .{ .put = .{
                .key = prev_key,
                .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), updated_prev, r.record_bytes) } } },
                .expect = .any,
                .expected_revision = prev.revision,
            } };
            out_changes[1] = .{ .remove = remove_key };
            return 2;
        }
        cursor_cap = next_cap;
    }
    return error.CaptureWorkBudget;
}

fn unlinkActiveDirect(self: *Self, arena: *std.heap.ArenaAllocator, capture: d.Operation) !void {
    var changes: [2]c.storage.KVPartition.Change = undefined;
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
    _ = (try KV.apply(arena, self.config.client, .{ .mutate = mutation })).operation orelse return error.ExchangePublicationUnresolved;
}

const ClaimedRow = struct {
    claim: p.StreamQueue.ClaimReceipt,
    page: Queue.Page,
    cursor: p.QueueRead.Cursor,
    lease: p.StreamQueue.Lease,
    intent: Intent.Record,
};

fn claimOutboxOne(self: *Self, arena: *std.heap.ArenaAllocator) !?ClaimedRow {
    const op_id = try self.dynamicOpId(arena);
    const claim_req: p.StreamQueue.Claim = .{
        .target = self.config.outbox,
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

fn settleAndReleaseClaim(self: *Self, arena: *std.heap.ArenaAllocator, claimed: ClaimedRow) !void {
    const ack_op = try self.dynamicOpId(arena);
    const ack: p.StreamQueue.Settlement = .{ .operation = self.op(ack_op), .lease = claimed.lease, .action = .ack };
    _ = try Queue.apply(arena, self.config.client, .{ .mutate = .{ .work = .{ .settle = ack } } });
    const rel_op = try self.dynamicOpId(arena);
    const rel: p.QueueRead.Release = .{ .operation = self.op(rel_op), .claim = claimed.claim };
    _ = try Queue.apply(arena, self.config.client, .{ .mutate = .{ .work = .{ .release = rel } } });
}

fn waitClaimOutboxForCapture(self: *Self, arena: *std.heap.ArenaAllocator, expected_capture: d.Operation) !ClaimedRow {
    for (0..100) |_| {
        const maybe_claimed = self.claimOutboxOne(arena) catch |err| switch (err) {
            error.AuthorityUnavailable => null,
            else => return err,
        };
        if (maybe_claimed) |cl| {
            if (std.meta.eql(cl.intent.original.capture, expected_capture)) return cl;
            _ = try self.linkActive(arena, cl.intent);
        }
        try self.config.io.sleep(.fromMilliseconds(500), .awake);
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
        const current_snap = (try store.snapshot(original)) orelse return error.ExchangeUnavailable;
        const read_base = try self.dynamicOpId(arena);
        const saved = try Reader.prepare(store, current_snap, direction, self.config.namespace, self.config.account, read_base);
        var reader = try Reader.init(self.allocator, self.config.client, saved);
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

fn loadCapturedRequest(self: *Self, arena: *std.heap.ArenaAllocator, store: *Store, original: r.Original) !LoadedCapturedRequest {
    var reader = try self.openPinnedReader(arena, store, original, .request);
    defer reader.deinit();

    var metadata_bytes: ?[]const u8 = null;
    var policy_bytes: ?[]const u8 = null;
    var batch_list: std.ArrayList(u8) = .empty;
    var expected_ordinal: u32 = 0;
    while (true) {
        const page = try reader.next(arena.allocator());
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
        if (try reader.close()) break;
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
        const saved_lineage = (try Holds.readLineage(arena, self.config.client, fw.root, fw.lineage.ordinal)) orelse return error.InvalidExchangeLineage;
        try r.same(saved_lineage, fw.lineage);
        const parent_state = (try store.stateSnapshot(fw.parent)) orelse return error.ExchangeUnavailable;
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
    const k = try lc.stage(req);
    for (0..64) |_| {
        const auth: Lifecycle.Auth = .{
            .generation = self.config.generation,
            .sequence = try self.nextNativeSequence(),
        };
        switch (try lc.stepWithAuth(k, auth)) {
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
    loaded_node: LoadedActiveNode,
    completion: Intent.Completion,
) !void {
    try completion.validate();
    const intent = loaded_node.node.intent;
    const tx_client: c.DirectTransactionClient = .{ .catalog = self.config.client };

    if (loaded_node.node.pending_completion_tx) |prev_tx| {
        for (0..32) |_| {
            const rec = try tx_client.recover(.{
                .key = prev_tx.key,
                .execution = prev_tx.execution,
                .work = .{ .settle = .{ .operation = prev_tx.recover_settle, .steps = 64 } },
                .close_input = false,
            });
            if (rec == null or rec.?.status.cleanup_complete) break;
        } else return error.CaptureWorkBudget;
    }

    const cur_state = (try Store.readState(arena, self.config.client, intent.original, null)) orelse return error.InvalidExchangeProgress;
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
    _ = try self.updateActiveNode(arena, updated_node);

    const fresh_state = (try Store.readState(arena, self.config.client, intent.original, null)) orelse return error.InvalidExchangeProgress;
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
    _ = try tx_client.begin(.{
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
    });
    _ = try tx_client.acquire(tx_key);
    const status_1 = try tx_client.inspect(tx_key);

    var next_stored = fresh_state.state;
    next_stored.model = try next_stored.model.apply(.{
        .expected_revision = next_stored.model.revision,
        .event = .complete,
    }, "");
    try next_stored.validate();

    const state_key = try arena.allocator().create([32]u8);
    state_key.* = try Store.manifestKey(intent.original, .state, .request, 0);
    var kv_changes: [3]c.storage.KVPartition.Change = undefined;
    kv_changes[0] = .{ .put = .{
        .key = state_key,
        .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_stored, r.record_bytes) } } },
        .expect = .any,
        .expected_revision = fresh_state.revision,
    } };
    var unlink_changes: [2]c.storage.KVPartition.Change = undefined;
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
    const staged_kv = try tx_client.stageKV(tx_key, status_1.revision, 1, kv_mutation);
    _ = try tx_client.execute(tx_key, staged_kv);

    const status_2 = try tx_client.inspect(tx_key);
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
    const staged_log = try tx_client.stageLog(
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
    );
    _ = try tx_client.executeLog(tx_key, staged_log);

    for (0..32) |_| {
        const settled = try tx_client.settle(tx_key, settle_op, .commit, 32);
        if (settled.cleanup_complete) {
            if (settled.observation != .decided or settled.observation.decided.outcome != .committed)
                return error.TransactionAborted;
            return;
        }
    }
    return error.CaptureWorkBudget;
}

fn extractSealedResponseCompletion(self: *Self, arena: *std.heap.ArenaAllocator, store: *Store, snap: Store.Snapshot) !root.Completion {
    var reader = try self.openPinnedReader(arena, store, snap.head.original, .response);
    defer reader.deinit();
    var completion: ?root.Completion = null;
    while (true) {
        const page = try reader.next(arena.allocator());
        if (page.member) |member| {
            const kind = std.enums.fromInt(root.Kind, member.kind) orelse return error.InvalidGrpcCapture;
            if (kind == .completion) {
                completion = try codec.decode(root.Completion, try p.Value.init(page.bytes));
            }
        }
        if (page.complete) break;
    }
    for (0..16) |_| {
        if (try reader.close()) break;
    } else return error.CaptureWorkBudget;
    return completion orelse error.GrpcReplayGap;
}

fn maybeReleaseFollowupHold(self: *Self, intent: Intent.Record) !void {
    const fw = intent.followup orelse return;
    const rel_base = stageBase(intent.original.capture, 0x70, 0);
    _ = try Capture.releaseFollowupHold(
        self.allocator,
        self.config.client,
        self.config.account,
        self.config.namespace,
        rel_base,
        intent.original,
        fw,
    );
}

fn processNode(self: *Self, arena: *std.heap.ArenaAllocator, initial_node: LoadedActiveNode, initial_claim: ?ClaimedRow) !StepResult {
    var loaded_node = initial_node;
    var claimed = initial_claim;
    const intent = loaded_node.node.intent;

    if (loaded_node.node.pending_completion_tx) |prev_tx| {
        const tx_client: c.DirectTransactionClient = .{ .catalog = self.config.client };
        for (0..32) |_| {
            const rec = try tx_client.recover(.{
                .key = prev_tx.key,
                .execution = prev_tx.execution,
                .work = .{ .settle = .{ .operation = prev_tx.recover_settle, .steps = 64 } },
                .close_input = false,
            });
            if (rec == null or rec.?.status.cleanup_complete) break;
        } else return error.CaptureWorkBudget;
    }

    var store = Store.init(self.allocator, self.config.client);
    defer store.deinit();
    var lc = Lifecycle.init(self.allocator, self.config.client);
    defer lc.deinit();

    var state = (try store.stateSnapshot(intent.original)) orelse return error.ExchangeUnavailable;
    var snap = (try store.snapshot(intent.original)) orelse return error.ExchangeUnavailable;

    if (state.state.model.completed) {
        if (claimed) |cl| try self.settleAndReleaseClaim(arena, cl);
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
            const to_ack = claimed orelse try self.waitClaimOutboxForCapture(arena, intent.original.capture);
            try self.settleAndReleaseClaim(arena, to_ack);
            claimed = null;
            state = (try store.stateSnapshot(intent.original)).?;
        }
    }

    if (state.state.model.capture_failure == null and (state.state.model.admitted == null or !state.state.model.acknowledged)) {
        const existing_pending = try Lifecycle.readPending(arena, self.config.client, intent.original);
        var can_reuse_stored = false;
        if (existing_pending) |sp| {
            if (!sp.value.claim_released and
                sp.value.claim.claim.operation.principal == self.config.client.connection.principal and
                sp.value.lease.claim.principal == self.config.client.connection.principal)
            {
                const now = (try Queue.apply(arena, self.config.client, .{ .current_time = self.config.outbox })).current_time;
                try now.validate();
                can_reuse_stored = now.time.latest_ms < sp.value.lease.expires_ms;
            }
        }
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
        const admit_key = try lc.stage(admit_req);
        if (self.config.fault == .stop_after_pending) {
            _ = try lc.step(admit_key);
            _ = try lc.step(admit_key);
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
            switch (try lc.stepWithAuth(admit_key, auth)) {
                .pending => {},
                .complete => break,
                .aborted => return error.ExchangePublicationAborted,
            }
        } else return error.CaptureWorkBudget;
        claimed = null;
        state = (try store.stateSnapshot(intent.original)).?;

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
        try self.settleAndReleaseClaim(arena, cl);
        claimed = null;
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
                state = (try store.stateSnapshot(intent.original)).?;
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

                state = (try store.stateSnapshot(intent.original)).?;
                snap = (try store.snapshot(intent.original)).?;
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
        state = (try store.stateSnapshot(intent.original)).?;
        snap = (try store.snapshot(intent.original)).?;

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
            state = (try store.stateSnapshot(intent.original)).?;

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
    state = (try store.stateSnapshot(intent.original)).?;
    snap = (try store.snapshot(intent.original)).?;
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
                    const fail_code = if (try Lifecycle.readFailure(arena, self.config.client, intent.original)) |raw| code_blk: {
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
            const raw_fail = (try Lifecycle.readFailure(arena, self.config.client, intent.original)) orelse return error.InvalidExchangeOutcome;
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

fn stepOnceAttempt(self: *Self) !StepResult {
    try self.recoverPendingTokens();
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();

    const active_head = try self.readActiveHead(&arena);
    if (active_head.head.head) |active_capture| {
        if (try self.readActiveNode(&arena, active_capture)) |loaded_node| {
            return self.processNode(&arena, loaded_node, null);
        }
    }

    const claimed = (try self.claimOutboxOne(&arena)) orelse return .idle;
    const linked = try self.linkActive(&arena, claimed.intent);
    if (self.config.fault == .stop_after_link) {
        return .{ .paused = .{
            .capture = claimed.intent.original.capture,
            .correlation = claimed.intent.correlation,
            .disposition = .paused,
            .effect = null,
            .attempt = null,
            .status = null,
        } };
    }
    return self.processNode(&arena, linked, claimed);
}

pub fn stepOnce(self: *Self) !StepResult {
    var last_err: anyerror = error.AuthorityUnavailable;
    for (0..4) |_| {
        return self.stepOnceAttempt() catch |err| {
            if (err != error.AuthorityUnavailable) return err;
            last_err = err;
            try self.config.io.sleep(.fromMilliseconds(50), .awake);
            continue;
        };
    }
    return last_err;
}
