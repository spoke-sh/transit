//! Bounded host composition over signed database calls. Native process
//! ownership remains the authority. Recovery never invokes a behavior body.
const std = @import("std");
const c = @import("transit_catalog");
const p = c.protocol;
const d = p.DataLifecycle;
const Actor = @import("Actor.zig");
const Turn = @import("Turn.zig");
const Envelope = @import("Envelope.zig");
const Wait = @import("Wait.zig");
const Timer = @import("Timer.zig");
const KV = c.DirectKVClient;
const Transaction = @import("transit_data_client").Transaction;
const Binary = c.DirectTableProtocol.Binary;
const Self = @This();

pub const resident_bytes = 64 * 1024 * 1024;
pub const Failure = enum { block_input, stop };
pub const Handler = struct {
    context: *anyopaque,
    run: *const fn (*anyopaque, *Turn) anyerror!void,
    failure: Failure = .block_input,
};
pub const Result = enum { idle, committed, recovering, blocked };
/// A callback can span host invocations. Only the owning runner can use a
/// scope, and only while its original transaction and allocation arena live.
pub const Scope = struct { handle: [16]u8, declaration: [32]u8, principal: u64, generation: u64, turn: u64 };
pub const Dispatch = union(enum) { result: Result, ready: Scope };
const Active = struct {
    scope: Scope,
    failure: Failure,
    loaded: Loaded,
    journal: Journal,
    transaction: Transaction,
    reader: Reader,
    body: Turn,
};
pub const Point = enum { original, head, begin, claim, input, acquire, dispatch, draft, staged, executed, decision, cleared };
pub const Hook = struct { context: *anyopaque, hit: *const fn (*anyopaque, Point) anyerror!void };

parent: std.mem.Allocator,
memory: *c.fuze.MemoryBudget,
output: std.heap.ArenaAllocator,
scratch: std.heap.ArenaAllocator,
client: c.DirectTableClient,
observed_epoch: ?u64 = null,
actor: Actor.Declaration,
activation: p.Transaction.Execution,
digest: [32]u8,
hook: @import("Faults.zig").Slot(Hook) = @import("Faults.zig").empty,
active: ?*Active = null,
// Local capability only. Never persist a handle in the actor head or transaction.
handle: [16]u8,

pub fn init(parent: std.mem.Allocator, client: c.DirectTableClient, actor: Actor.Declaration, activation: p.Transaction.Execution) !Self {
    try actor.validate();
    try activation.validate();
    var connection = actor.connection;
    connection.principal = client.connection.principal;
    connection.role = client.connection.role;
    if (!std.meta.eql(connection, client.connection) or activation.realm != connection.scope.realm or activation.principal != connection.principal or
        activation.pid != actor.pid or activation.code != actor.code or !actor.workload_policy.allows(actor.workload, activation.workload) or activation.input != null or
        client.delegation != null or client.borrow != null or client.closure != null or client.transaction != null) return error.ActorIdentityConflict;
    const memory = try parent.create(c.fuze.MemoryBudget);
    errdefer parent.destroy(memory);
    memory.* = .{ .parent = parent, .limit = resident_bytes };
    var guarded = client;
    guarded.allocator = memory.allocator();
    guarded.execution = try c.DirectTableClient.Execution.init(activation);
    var handle: [16]u8 = undefined;
    try client.authority.http.io.randomSecure(&handle);
    return .{ .handle = handle, .parent = parent, .memory = memory, .output = .init(memory.allocator()), .scratch = .init(memory.allocator()), .client = guarded, .observed_epoch = client.credential_epoch, .actor = actor, .activation = activation, .digest = try actor.digest(parent) };
}
pub fn deinit(self: *Self) void {
    self.closeScope();
    self.output.deinit();
    self.scratch.deinit();
    self.parent.destroy(self.memory);
    self.* = undefined;
}
fn tableClient(self: *Self) c.DirectTableClient {
    var caller = self.client;
    if (caller.credential_epoch == null) caller.observed_epoch = &self.observed_epoch;
    return caller;
}
fn point(self: *Self, value: Point) !void {
    if (comptime @import("Faults.zig").enabled) if (self.hook) |hook| try hook.hit(hook.context, value);
}
fn closeScope(self: *Self) void {
    const active = self.active orelse return;
    active.reader.deinit();
    active.transaction.deinit();
    self.active = null;
}
fn reset(self: *Self) !void {
    if (self.active != null) return error.ActorScopeActive;
    _ = self.output.reset(.retain_capacity);
    _ = self.scratch.reset(.retain_capacity);
}
fn op(self: *Self, turn: u64, label: []const u8, ordinal: u64) d.Operation {
    return Actor.operation(self.client.connection, self.digest, turn, label, ordinal);
}
// Only callers retaining a complete original operation or a pinned read use this
// predicate. Transport loss carries no evidence that a mutation was rejected.
fn unavailable(err: anyerror) bool {
    return c.client.Client.unavailable(err) and err != error.AuthorityTransportDenied;
}
// A full admission lane cannot drain during a tight burst of identical retries.
fn pauseCapacity(self: *Self, attempt: usize) !void {
    const service = self.client.service;
    if (attempt < 3 and (service.last_rejection == .HttpCapacity or service.last_rejection == .ControlCapacity))
        try service.http.io.sleep(.fromMilliseconds(@as(u32, 100) << @intCast(attempt)), .awake);
}
fn applyKV(self: *Self, output: *std.heap.ArenaAllocator, action: KV.Action) !KV.Result {
    var last_err: anyerror = error.AuthorityUnavailable;
    for (0..4) |attempt| {
        return KV.apply(output, self.tableClient(), action) catch |err| {
            if (!unavailable(err)) return err;
            last_err = err;
            try self.pauseCapacity(attempt);
            continue;
        };
    }
    return last_err;
}
fn applyQueue(self: *Self, output: *std.heap.ArenaAllocator, action: c.DirectQueueClient.Action) !c.DirectQueueClient.Result {
    var last_err: anyerror = error.AuthorityUnavailable;
    for (0..4) |attempt| {
        const response = if (action == .wait) c.DirectQueueClient.apply(output, self.tableClient(), action) else c.DirectQueueClient.applyAfterReplay(output, self.tableClient(), action);
        return response catch |err| {
            if (!unavailable(err)) return err;
            last_err = err;
            try self.pauseCapacity(attempt);
            continue;
        };
    }
    return last_err;
}
fn applyTx(self: *Self, tx: *Transaction, action: Transaction.Action) !Transaction.Result {
    var current = action;
    var last_err: anyerror = error.AuthorityUnavailable;
    for (0..4) |attempt| {
        return tx.apply(self.tableClient(), current) catch |err| {
            if (!unavailable(err)) return err;
            last_err = err;
            try self.pauseCapacity(attempt);
            switch (current) {
                .write, .write_batch, .savepoint, .settle => if (tx.state.hasPendingWork() or tx.state.command != null) {
                    current = .{ .advance = 64 };
                },
                else => {},
            }
            continue;
        };
    }
    return last_err;
}
const Loaded = struct { head: Actor.Head, revision: ?c.fuze.TableRow.Identity };
fn load(self: *Self) !Loaded {
    const read = (try self.applyKV(&self.output, .{ .get = .{ .object = self.actor.control.object, .key = &Actor.key(self.actor.pid) } })).value;
    if (!std.meta.eql(read.interpretation.interpretation, self.actor.control) or !std.meta.eql(read.spec, Actor.spec)) return error.ActorIdentityConflict;
    const value = read.value orelse return .{ .head = Actor.Head.initial(self.digest), .revision = null };
    const bytes = try cellBytes(value);
    if (bytes.len > Actor.max_bytes) return error.TurnCapacity;
    const parsed = try p.Json.parseFromSliceOwned(Actor.Head, self.output.allocator(), bytes);
    try parsed.value.validate(self.actor, self.scratch.allocator());
    return .{ .head = parsed.value, .revision = read.revision orelse return error.ActorIdentityConflict };
}
fn save(self: *Self, loaded: *Loaded) !void {
    try loaded.head.validate(self.actor, self.scratch.allocator());
    const bytes = try p.Json.valueAllocBounded(self.scratch.allocator(), loaded.head, Actor.max_bytes);
    const commitment = try p.Json.hashBounded("transit.station.private.head.v1\x00", .{ .head = loaded.head, .revision = loaded.revision }, Actor.max_bytes + 4096);
    const identity = Actor.operation(self.client.connection, commitment, loaded.head.next_turn, "head", 0);
    const mutation = try KV.prepareMutation(&self.scratch, .{
        .definition = p.Growth.current_definition,
        .identity = identity,
        .target = self.actor.control.object,
        .action = .insert,
        .expected_definition = self.actor.control,
        .expected_data = null,
        .intent = undefined,
    }, Actor.spec, &.{.{ .put = .{ .key = &Actor.key(self.actor.pid), .value = .{ .value = .{ .atom = .{ .bytes = bytes } } }, .expect = if (loaded.revision == null) .absent else .present, .expected_revision = loaded.revision } }});
    const receipt = (try self.applyKV(&self.output, .{ .mutate = mutation })).operation orelse return error.ActorProgressUnresolved;
    loaded.revision = try KV.singlePutRevision(mutation, receipt);
    _ = self.scratch.reset(.retain_capacity);
}

/// Explicit bootstrap retains the immutable declaration before publishing its
/// discoverable row. It registers dependencies without activating a worker.
pub fn bootstrap(self: *Self) !void {
    try self.reset();
    const bytes = try p.Json.valueAllocBounded(self.scratch.allocator(), self.actor, 32 * 1024);
    const key = Actor.token(self.client.connection, self.digest, 0);
    var original = try c.DirectOwnedRecord.stage(self.tableClient(), key, self.actor.namespace, self.op(0, "actor", 0).operation, self.digest, .{ .bytes = 64 * 1024 }, Actor.original_format, bytes);
    if (original.original.?.phase != .retained)
        original = try c.DirectOwnedRecord.call(self.tableClient(), .{ .retain_original = .{ .key = key, .expected = original.revision } });
    if (original.original.?.phase != .retained) return error.ActorProgressUnresolved;
    const control = @import("ControlKV.zig");
    const declaration_key = Actor.declarationKey(self.actor.pid);
    const prior = try control.read(self.actor.control, &self.output, self.tableClient(), &declaration_key);
    if (prior.bytes) |known| {
        if (!std.mem.eql(u8, known, bytes)) return error.ActorIdentityConflict;
    } else {
        try control.write(self.actor.control, &self.scratch, self.tableClient(), &.{control.put(&declaration_key, prior, bytes)});
    }
    try self.point(.original);
    var loaded = try self.load();
    if (loaded.revision == null) try self.save(&loaded);
    if (loaded.head.initialized) return;

    const Edge = struct { definition: d.Definition, privileges: u64 };
    var edges: [Actor.max_targets]Edge = undefined;
    var edge_count: usize = 5;
    edges[0] = .{ .definition = self.actor.state, .privileges = c.KVAuthority.read | c.KVAuthority.write };
    edges[1] = .{ .definition = self.actor.table, .privileges = c.TableAuthority.select | c.TableAuthority.insert | c.TableAuthority.update };
    edges[2] = .{ .definition = self.actor.inbox.interpretation, .privileges = c.LogAuthority.read | c.LogAuthority.acquire | c.LogAuthority.settle | (if (self.actor.protocol == .envelope) c.LogAuthority.append else 0) };
    edges[3] = .{ .definition = self.actor.journal.interpretation, .privileges = c.LogAuthority.append };
    edges[4] = .{ .definition = self.actor.outbox.interpretation, .privileges = c.LogAuthority.append };
    const mergeEdge = struct {
        fn add(list: *[Actor.max_targets]Edge, len: *usize, def: d.Definition, privs: u64) void {
            for (list[0..len.*]) |*existing| if (std.meta.eql(existing.definition.object, def.object)) {
                existing.privileges |= privs;
                return;
            };
            list[len.*] = .{ .definition = def, .privileges = privs };
            len.* += 1;
        }
    }.add;
    if (self.actor.document) |part| mergeEdge(&edges, &edge_count, part.interpretation, c.DirectDependency.document_read_write);
    if (self.actor.timers) |tmr| mergeEdge(&edges, &edge_count, tmr.interpretation, c.LogAuthority.append);
    for (self.actor.mailboxes) |mailbox| mergeEdge(&edges, &edge_count, mailbox.interpretation, c.LogAuthority.append);

    for (edges[0..edge_count], 0..) |edge, i| {
        const response = try self.tableClient().call(.{ .dependency_operation = .{ .binding = .{
            .definition = p.Growth.current_definition,
            .connection = self.client.connection,
            .operation = self.op(0, "dependency", i).operation,
            .edge = .{ .source = edge.definition, .dependent = .{ .kind = .application, .interpretation = self.actor.control }, .privileges = edge.privileges },
            .action = .register,
            .authority = .dependent,
        }, .command = .accept } });
        defer response.deinit();
        const observed = response.value.result.dependency_operation;
        if (observed != .outcome or observed.outcome.phase != .applied) return error.ActorDependencyUnresolved;
    }
    loaded.head.initialized = true;
    try self.save(&loaded);
}

fn failHandler(self: *Self, loaded: *Loaded, failure: Failure) !Result {
    loaded.head.pending.?.failed = true;
    try self.save(loaded);
    if (failure == .stop) return error.HandlerStopped;
    return self.recover(loaded);
}

/// One bounded turn or one bounded recovery page. Host cancellation is simply
/// stopping calls: it makes no assertion that accepted work has been rolled back.
pub fn advance(self: *Self, handler: Handler) !Result {
    return self.dispatch(handler, try self.openTurn(handler.failure));
}

/// Wait for this actor’s next signed claim. Recovery and held inputs proceed immediately.
/// A timeout creates no empty claim or actor transaction. The original claim identity
/// follows from the immutable declaration, worker principal and durable next turn.
pub fn advanceWaiting(self: *Self, handler: Handler, milliseconds: u32) !Result {
    if (milliseconds == 0 or milliseconds > c.client.WaitHint.max_ms) return error.InvalidQueueWait;
    return self.dispatch(handler, try self.openWaiting(handler.failure, milliseconds));
}

fn dispatch(self: *Self, handler: Handler, pending: Dispatch) !Result {
    switch (pending) {
        .result => |result| return result,
        .ready => |scope| {
            handler.run(handler.context, try self.turnBody(scope)) catch return self.failTurn(scope);
            return self.finishTurn(scope);
        },
    }
}

/// Advances an original through acquisition. A ready scope runs its behavior
/// once. Another invocation that finds a pending original performs recovery.
pub fn openTurn(self: *Self, failure: Failure) !Dispatch {
    return self.openWaiting(failure, null);
}

fn openWaiting(self: *Self, failure: Failure, milliseconds: ?u32) !Dispatch {
    try self.reset();
    const active = try self.output.allocator().create(Active);
    active.loaded = try self.load();
    const loaded = &active.loaded;
    if (!loaded.head.initialized or loaded.revision == null) return error.ActorNotInitialized;
    if (loaded.head.pending != null) return .{ .result = try self.recover(loaded) };
    if (loaded.head.claim_release != null) _ = try self.finishClaimRelease(loaded);
    if (loaded.head.blocked or loaded.head.retired) return .{ .result = .blocked };
    const turn = loaded.head.next_turn;
    if (milliseconds) |wait_ms| if (loaded.head.held_input == null) {
        const claim = self.inputClaim(turn);
        const waited = try self.applyQueue(&self.scratch, .{ .wait = .{ .claim = claim, .milliseconds = wait_ms } });
        switch (waited) {
            .timed_out => return .{ .result = .idle },
            .recovering => return .{ .result = .recovering },
            .operation => |maybe| {
                const receipt = maybe orelse return error.ActorInputUnavailable;
                if (receipt != .claim) return error.ActorIdentityConflict;
                try receipt.claim.requireClaim(claim);
            },
            else => return error.ActorProgressUnresolved,
        }
    };
    active.scope = .{ .handle = self.handle, .declaration = self.digest, .principal = self.activation.principal, .generation = self.activation.generation, .turn = turn };
    active.failure = failure;
    var target_buf: [Actor.max_targets]p.Transaction.Target = undefined;
    const targets = try self.output.allocator().dupe(p.Transaction.Target, self.actor.targetsInto(&target_buf));
    var execution = self.activation;
    execution.input = if (loaded.head.held_input != null) null else self.inputClaim(turn);
    loaded.head.next_turn = try std.math.add(u64, turn, 1);
    loaded.head.pending = .{
        .begin = .{ .key = Actor.token(self.client.connection, self.digest, turn), .fingerprint = try p.Json.hashBounded("transit.station.private.turn.v1\x00", .{ .actor = self.digest, .turn = turn, .execution = execution }, 32 * 1024), .operation = self.op(turn, "begin", 0), .namespace = self.actor.namespace, .mode = .serializable, .selection = .{ .explicit_objects = targets }, .limits = self.actor.transaction, .deadline = null, .execution = execution, .budget = .{ .bytes = 1024 * 1024 } },
        .commit = self.op(turn, "commit", 0),
        .phase = .beginning,
        .claim = null,
        .source = null,
        .execution_origin = null,
        .lease = null,
        .input = null,
        .draft = null,
        .next_statement = 0,
        .statement = null,
        .batch = null,
        .failed = false,
    };
    active.journal = .{ .runner = self, .loaded = loaded };
    active.transaction = try active.journal.transaction();
    const tx = &active.transaction;
    active.reader = .{ .runner = self, .transaction = tx, .loaded = loaded };
    const reader = &active.reader;
    self.active = active;
    var transferred = false;
    defer if (!transferred) self.closeScope();
    _ = try self.applyTx(tx, .begin);
    try self.point(.begin);

    if (loaded.head.held_input) |held| {
        try self.point(.claim);
        loaded.head.pending.?.claim = held.claim;
        const now = (try self.applyQueue(&self.output, .{ .current_time = self.actor.inbox })).current_time;
        try now.validate();
        if (held.lease.claim.principal != self.client.connection.principal or now.time.latest_ms >= held.lease.expires_ms) {
            // Held lease expired before retry began; release retry state and re-claim cleanly.
            loaded.head.held_input = null;
            loaded.head.conflict_retries = 0;
            loaded.head.pending.?.phase = .reading;
            try self.save(loaded);
            return .{ .result = try self.recover(loaded) };
        }
        loaded.head.pending.?.source = held.source;
        loaded.head.pending.?.execution_origin = held.execution_origin;
        loaded.head.pending.?.lease = held.lease;
        loaded.head.pending.?.input = held.input;
    } else {
        const claim = (try self.applyQueue(&self.output, .{ .mutate = .{ .work = .{ .claim = execution.input.? } } })).operation orelse return error.ActorProgressUnresolved;
        if (claim != .claim) return error.ActorIdentityConflict;
        try self.point(.claim);
        loaded.head.pending.?.claim = claim.claim;
        if (claim.claim.rows == 0) {
            loaded.head.pending.?.phase = .reading;
            try self.save(loaded);
            return .{ .result = try self.recover(loaded) };
        }
        const input = (try self.applyQueue(&self.output, .{ .page = .{ .cursor = .{ .receipt = claim.claim, .next = 0 }, .limits = .{ .rows = 1, .encoded_bytes = @intCast(self.actor.limits.bytes) } } })).page;
        if (input.rows.len != 1 or !input.cursor.complete() or input.rows[0].lease.liveness != .live) return error.ActorInputUnavailable;
        const row = input.rows[0];
        if (row.value.cells.len != 2 or try cellActor(row.value.cells[0]) != self.actor.pid) return error.ActorIdentityConflict;
        loaded.head.pending.?.source = .{ .target = self.actor.inbox, .operation = row.operation, .ordinal = row.ordinal };
        loaded.head.pending.?.execution_origin = row.execution;
        loaded.head.pending.?.lease = row.lease.original;
        loaded.head.pending.?.input = try Binary.encode(self.output.allocator(), try cellBytes(row.value.cells[1]));
    }
    loaded.head.pending.?.phase = .acquiring;
    try self.save(loaded);
    try self.point(.input);
    _ = try self.applyTx(tx, .acquire);
    try self.point(.acquire);
    loaded.head.pending.?.phase = .dispatched;
    try self.point(.dispatch);

    const raw_input = try loaded.head.pending.?.input.?.decode(self.output.allocator(), self.actor.limits.bytes);
    active.body = blk: {
        if (self.actor.protocol == .raw_cast) {
            break :blk try Turn.initWithContext(self.output.allocator(), self.actor.limits, .{ .context = reader, .get = Reader.get, .row = Reader.row, .table = Reader.table, .document_head = Reader.documentHead, .document_write = Reader.documentWrite }, loaded.head.pending.?.source.?, raw_input, .{ .turn_id = turn, .actor_pid = self.actor.pid, .state = self.actor.state });
        }
        const env = Envelope.decode(raw_input) catch return .{ .result = try self.failHandler(loaded, failure) };
        const orig = env.verifyOrigin(loaded.head.pending.?.source.?.operation, loaded.head.pending.?.execution_origin) catch return .{ .result = try self.failHandler(loaded, failure) };
        break :blk try Turn.initWithContext(
            self.output.allocator(),
            self.actor.limits,
            .{ .context = reader, .get = Reader.get, .row = Reader.row, .table = Reader.table, .document_head = Reader.documentHead, .document_write = Reader.documentWrite },
            loaded.head.pending.?.source.?,
            env.payload,
            .{
                .turn_id = turn,
                .actor_pid = self.actor.pid,
                .state = self.actor.state,
                .inbox = self.actor.inbox,
                .mailboxes = self.actor.mailboxes,
                .timers = self.actor.timers,
                .envelope = env,
                .origin = orig,
            },
        );
    };

    const run_handler = self.preprocessTurn(turn, &active.body) catch
        return .{ .result = try self.failTurn(active.scope) };
    if (!run_handler) return .{ .result = try self.finishTurn(active.scope) };
    transferred = true;
    return .{ .ready = active.scope };
}

fn requireScope(self: *Self, scope: Scope) !*Active {
    const active = self.active orelse return error.ActorScopeClosed;
    if (!std.meta.eql(scope, active.scope)) return error.ActorScopeMismatch;
    return active;
}

/// The body and everything borrowed from it expire on settlement or deinit.
pub fn turnBody(self: *Self, scope: Scope) !*Turn {
    return &(try self.requireScope(scope)).body;
}

/// The claim may have been acquired on an earlier turn if a transaction
/// conflict kept its input for another attempt.
pub fn claimTurn(self: *Self, scope: Scope) !u64 {
    const active = try self.requireScope(scope);
    return if (active.loaded.head.held_input) |held| held.claim_turn else scope.turn;
}

pub fn failTurn(self: *Self, scope: Scope) !Result {
    const active = try self.requireScope(scope);
    defer self.closeScope();
    active.reader.deinit();
    if (active.reader.conflict_detected) return self.abortConflict(&active.loaded, &active.transaction);
    return self.failHandler(&active.loaded, active.failure);
}

pub fn finishTurn(self: *Self, scope: Scope) !Result {
    const active = try self.requireScope(scope);
    defer self.closeScope();
    const loaded = &active.loaded;
    const tx = &active.transaction;
    active.reader.deinit();
    if (active.reader.conflict_detected) return self.abortConflict(loaded, tx);
    const draft = active.body.finish() catch return self.failHandler(loaded, active.failure);
    loaded.head.pending.?.draft = draft;
    loaded.head.pending.?.phase = .staging;
    try self.save(loaded);
    try self.point(.draft);
    switch (try self.publish(loaded, tx)) {
        .provisional => {},
        .conflict => return self.abortConflict(loaded, tx),
    }
    const status = (try self.applyTx(tx, .{ .settle = .{ .command = .commit, .steps = 64 } })).status;
    try self.point(.decision);
    if (!status.cleanup_complete) return .recovering;
    return self.finish(loaded, status, true);
}

fn abortConflict(self: *Self, loaded: *Loaded, tx: *Transaction) !Result {
    const status = (try self.applyTx(tx, .{ .settle = .{ .command = .abort, .steps = 64 } })).status;
    try self.point(.decision);
    if (!status.cleanup_complete) return .recovering;
    return self.finish(loaded, status, true);
}

fn preprocessTurn(self: *Self, turn: u64, body: *Turn) !bool {
    if (self.actor.protocol == .raw_cast) return true;
    const env = body.context.envelope.?;
    const orig = body.context.origin.?;
    switch (env.kind) {
        .cast, .call, .cancel => return true,
        .reply => {
            var wait = (try body.waiting(env.correlation)) orelse return error.UnknownCorrelation;
            if (orig != .actor or orig.actor.pid != wait.target_pid) return error.UnexpectedReplySource;
            if (wait.phase != .waiting) {
                try body.putFramework(Wait.disposition_key, Wait.closed_reply_disposition);
                try body.journal("closed-reply");
                return false;
            }
            wait.phase = .replied;
            wait.resolution_turn = turn;
            const wait_key = Wait.key(env.correlation);
            try body.putFramework(&wait_key, try wait.encodeAlloc(body.allocator));
            return true;
        },
        .timeout => {
            const obs = try Timer.Observation.decode(env.payload);
            var wait = (try body.waiting(env.correlation)) orelse return error.UnknownCorrelation;
            if (wait.observer == null or wait.deadline_ms == null or orig != .observer or
                orig.observer != wait.observer.? or obs.observed_ms < wait.deadline_ms.?)
                return error.UnexpectedTimeoutSource;
            if (wait.phase != .waiting) {
                try body.putFramework(Wait.disposition_key, Wait.closed_timeout_disposition);
                try body.journal("closed-timeout");
                return false;
            }
            wait.phase = .timed_out;
            wait.resolution_turn = turn;
            const wait_key = Wait.key(env.correlation);
            try body.putFramework(&wait_key, try wait.encodeAlloc(body.allocator));
            return true;
        },
    }
}

const Reader = struct {
    runner: *Self,
    transaction: *Transaction,
    loaded: *Loaded,
    cached_table: ?struct { reader: Transaction.Read.TableReader, statement_basis: u64 } = null,
    conflict_detected: bool = false,
    fn deinit(self: *@This()) void {
        if (self.cached_table) |*cached| {
            cached.reader.deinit();
            self.cached_table = null;
        }
    }
    // A signed read can encounter ordinary pre-dispatch lane pressure while
    // the application callback is active. Spend one existing client budget on
    // the same read basis. Re-entering the callback would repeat user code.
    const ReadBudget = struct {
        client: c.DirectTableClient,
        service_parent: ?c.client.Deadline,
        authority_parent: ?c.client.Deadline,
        cap: c.client.Deadline,
        attempts: u8 = 0,

        fn begin(client: c.DirectTableClient) ReadBudget {
            const service = client.service;
            const authority = client.authority;
            const cap = c.client.Deadline.init(service.http.io, service.timeout_ms, service.deadline)
                .limit(c.client.Deadline.init(authority.http.io, authority.timeout_ms, authority.deadline));
            const budget: ReadBudget = .{ .client = client, .service_parent = service.deadline, .authority_parent = authority.deadline, .cap = cap };
            service.deadline = cap;
            authority.deadline = cap;
            budget.clearRejections();
            return budget;
        }
        fn deinit(self: ReadBudget) void {
            self.client.service.deadline = self.service_parent;
            self.client.authority.deadline = self.authority_parent;
        }
        fn clearRejections(self: ReadBudget) void {
            self.client.service.last_rejection = null;
            self.client.authority.last_rejection = null;
        }
        fn capacity(client: *c.client.Client) bool {
            return client.last_rejection == .HttpCapacity or client.last_rejection == .ControlCapacity;
        }
        fn retry(self: *ReadBudget, err: anyerror) !void {
            if (!unavailable(err)) return err;
            const io = self.client.service.http.io;
            try self.cap.check(io);
            const pressure = err == error.AuthorityUnavailable and (capacity(self.client.service) or capacity(self.client.authority));
            if (!pressure and self.attempts >= 3) return err;
            if (pressure) {
                const ms = @as(u32, 100) << @intCast(@min(self.attempts, 2));
                const wake = c.client.Deadline.init(io, ms, self.cap);
                try wake.until.wait(io);
                try self.cap.check(io);
            }
            self.clearRejections();
            self.attempts +|= 1;
        }
    };
    fn pointRead(self: *@This(), action: Transaction.Read.Action) !Transaction.Read.Result {
        const runner = self.runner;
        const client = runner.tableClient();
        var budget = ReadBudget.begin(client);
        defer budget.deinit();
        while (true) {
            return self.transaction.read(client, &runner.output, action) catch |err| {
                if (err == error.TransactionConflict) self.conflict_detected = true;
                try budget.retry(err);
                continue;
            };
        }
    }
    fn get(raw: *anyopaque, allocator: std.mem.Allocator, key: []const u8) !?[]const u8 {
        const self: *@This() = @ptrCast(@alignCast(raw));
        const runner = self.runner;
        const read = (try self.pointRead(.{ .kv = .{ .object = runner.actor.state.object, .key = key, .expected = runner.actor.state } })).kv;
        if (read.workspace == null or !std.meta.eql(read.interpretation.interpretation, runner.actor.state)) return error.ActorIdentityConflict;
        return if (read.value) |value| try allocator.dupe(u8, try cellBytes(value)) else null;
    }
    fn documentHead(raw: *anyopaque, id: [16]u8) !?c.storage.DocumentPartition.DocumentHead {
        const self: *@This() = @ptrCast(@alignCast(raw));
        const runner = self.runner;
        const partition = runner.actor.document orelse return error.UndeclaredActorDocument;
        const result = try self.pointRead(.{ .document_head = .{ .partition = partition, .document = id } });
        return result.document_head;
    }
    fn documentWrite(raw: *anyopaque, input: Turn.DocumentWrite) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        self.deinit();
        const runner = self.runner;
        const partition = runner.actor.document orelse return error.UndeclaredActorDocument;
        const operation = runner.op(self.loaded.head.next_turn - 1, "statement", self.loaded.head.pending.?.next_statement);
        const work: c.storage.DocumentTransaction.Change = switch (input) {
            .mutate => |m| .{ .mutation = .{ .target = .{ .partition = partition, .document = m.document }, .operation = operation, .lineage = m.lineage, .operations = m.operations, .payload = c.storage.LogBatch.content(m.payload) } },
            .delete => |cut| deleted: {
                try partition.requireSame(cut.target.partition);
                break :deleted .{ .deletion = .{ .operation = operation, .expected = cut } };
            },
        };
        try work.validate();
        const payload = if (input == .mutate) try c.DirectTableProtocol.Binary.encode(runner.output.allocator(), input.mutate.payload) else null;
        try self.write(.{ .document = .{ .work = work, .payload = payload } });
    }
    fn table(raw: *anyopaque, statement: Turn.Table) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        self.deinit();
        const runner = self.runner;
        const client = try self.transaction.privateClient(runner.tableClient());
        // Preparation reads only the current transaction's bound metadata and grant.
        var prepared = prepare: {
            var budget = ReadBudget.begin(client);
            defer budget.deinit();
            while (true) {
                break :prepare c.DirectTablePreparedDml.prepare(runner.memory.allocator(), client, runner.actor.namespace, statement.sql, .transit, null) catch |err| {
                    try budget.retry(err);
                    continue;
                };
            }
        };
        defer prepared.deinit();
        var work = try prepared.bindPrepared(runner.memory.allocator(), client, runner.op(self.loaded.head.next_turn - 1, "statement", self.loaded.head.pending.?.next_statement).operation, statement.parameters, .bulk, null, true);
        defer work.deinit();
        if (!std.meta.eql(work.parsed.value.work.binding().target, runner.actor.table.object) or !std.meta.eql(work.parsed.value.work.binding().expected_definition, @as(?d.Definition, runner.actor.table))) return error.ActorIdentityConflict;
        try self.write(.{ .table = work.parsed.value.work });
    }
    fn write(self: *@This(), work: c.DirectTransactionRequest.BatchWrite) !void {
        const result = try self.runner.applyTx(self.transaction, .{ .write = work });
        if (result == .checkpoint_failed) return result.checkpoint_failed.cause;
        switch (result.statement) {
            .state => |value| switch (value.outcome) {
                .provisional => {},
                .rejected => |rejected| {
                    if (rejected.reason == .data_changed) {
                        self.conflict_detected = true;
                        return error.TransactionConflict;
                    }
                    return error.ActorStatementRefused;
                },
            },
            inline .log, .document => |value| switch (value.outcome) {
                .provisional => {},
                .rejected => |rejected| {
                    if (rejected.reason == .conflict) {
                        self.conflict_detected = true;
                        return error.TransactionConflict;
                    }
                    return error.ActorStatementRefused;
                },
            },
        }
    }
    fn row(raw: *anyopaque, keys: []const c.fuze.Types.Values.Cell) !?Turn.Row {
        const self: *@This() = @ptrCast(@alignCast(raw));
        const runner = self.runner;
        const current_basis = self.transaction.state.last_statement;
        if (self.cached_table == null or self.cached_table.?.statement_basis != current_basis) {
            self.deinit();
            const opened = (try self.pointRead(.{ .open_table = .{
                .allocator = runner.memory.allocator(),
                .table = .{ .namespace = runner.actor.namespace, .name = runner.actor.table_name, .expected = runner.actor.table },
            } })).opened;
            self.cached_table = .{ .reader = opened, .statement_basis = current_basis };
        }
        const table_reader = &self.cached_table.?.reader;
        const schema = table_reader.native.reader.schema.schema;
        const result = (try self.pointRead(.{ .table = .{ .reader = table_reader, .command = .{ .key = keys } } })).row orelse return null;
        const scratch_buf = try runner.scratch.allocator().alloc(u8, runner.actor.limits.bytes);
        defer _ = runner.scratch.reset(.retain_capacity);
        const bytes = try result.row().encode(schema, scratch_buf);
        return .{ .cells = result.row().cells, .columns = schema.columns, .encoded_bytes = bytes.len };
    }
};
// Station owns only the actor checkpoint representation and fault hooks. The
// shared database API owns sequencing, saved requests and transaction control.
const Journal = struct {
    runner: *Self,
    loaded: *Loaded,
    original_saved: bool = false,
    fn transaction(self: *@This()) !Transaction {
        const pending = self.loaded.head.pending.?;
        return Transaction.borrowed(.{
            .begin = pending.begin,
            .settlement = pending.commit,
            .last_statement = pending.next_statement,
            .statement = pending.statement,
            .batch = pending.batch,
            .command = switch (pending.phase) {
                .committing => .commit,
                .aborting => .abort,
                else => null,
            },
        }, .{ .context = self, .save = Journal.save });
    }
    fn save(raw: *anyopaque, previous: Transaction.State, state: Transaction.State, event: Transaction.Event) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        // A lost BEGIN reply resumes that BEGIN without issuing a second
        // head mutation. A failed initial checkpoint must complete first.
        if (event == .original and self.original_saved) return;
        const pending = self.loaded.head.pending.?;
        if (pending.next_statement != previous.last_statement or !std.meta.eql(pending.statement, previous.statement) or !std.meta.eql(pending.batch, previous.batch))
            return error.ActorProgressConflict;
        switch (event) {
            .original => {},
            .statement, .batch => self.loaded.head.pending.?.phase = .executing,
            .statement_complete, .batch_complete => {
                try self.runner.point(.executed);
                self.loaded.head.pending.?.phase = .staging;
            },
            .settlement => self.loaded.head.pending.?.phase = if (state.command == .abort) .aborting else .committing,
            .control, .control_complete => return error.ActorSavepointUnsupported,
        }
        self.loaded.head.pending.?.next_statement = std.math.cast(u16, state.last_statement) orelse return error.TurnCapacity;
        self.loaded.head.pending.?.statement = state.statement;
        self.loaded.head.pending.?.batch = state.batch;
        try self.runner.save(self.loaded);
        if (event == .original) {
            try self.runner.point(.head);
            self.original_saved = true;
        }
        if (event == .statement or event == .batch) try self.runner.point(.staged);
    }
};
fn isOptimisticConflict(rejected: c.DirectTransactionRequest.BatchRejection) bool {
    return switch (rejected.reason) {
        inline .log, .document => |reason| reason == .conflict,
        .state => |reason| reason == .data_changed,
    };
}
const PublishOutcome = enum { provisional, conflict };
fn publish(self: *Self, loaded: *Loaded, tx: *Transaction) !PublishOutcome {
    const pending = loaded.head.pending.?;
    const draft = pending.draft.?;
    const turn = loaded.head.next_turn - 1;
    const total = draft.puts.len + 1 + draft.outputs.len + draft.messages.len + 1;
    const writes = try self.output.allocator().alloc(Transaction.Write, total);
    var ordinal: u64 = pending.next_statement;
    var count: usize = 0;
    for (draft.puts) |put| {
        const identity = self.op(turn, "statement", ordinal);
        ordinal += 1;
        const decoded_key = try put.key.decode(self.output.allocator(), c.storage.KVPartition.max_key_bytes);
        const change: c.storage.KVPartition.Change = if (put.value) |val|
            .{ .put = .{ .key = decoded_key, .value = .{ .value = .{ .atom = .{ .bytes = try val.decode(self.output.allocator(), self.actor.limits.bytes) } } }, .expect = .any } }
        else
            .{ .remove = decoded_key };
        const changes = [_]c.storage.KVPartition.Change{change};
        const mutation = try KV.prepareMutation(&self.output, .{ .definition = p.Growth.current_definition, .identity = identity, .target = self.actor.state.object, .action = .insert, .expected_definition = self.actor.state, .expected_data = null, .intent = undefined }, Actor.spec, &changes);
        writes[count] = .{ .kv = mutation };
        count += 1;
    }
    const journal = try p.Json.valueAllocBounded(self.output.allocator(), .{ .definition = self.digest, .transaction = pending.begin.operation, .input = pending.source.?, .body = draft.journal }, 96 * 1024);
    writes[count] = try self.prepareAppend(turn, ordinal, self.actor.journal, .stream, self.actor.pid, 0, journal);
    ordinal += 1;
    count += 1;
    for (draft.outputs) |output| {
        writes[count] = try self.prepareAppend(turn, ordinal, self.actor.outbox, .queue, self.actor.pid, 0, try output.decode(self.output.allocator(), self.actor.limits.bytes));
        ordinal += 1;
        count += 1;
    }
    for (draft.messages) |message| {
        writes[count] = try self.prepareAppend(turn, ordinal, message.target, .queue, message.pid, message.visible_ms, try message.body.decode(self.output.allocator(), self.actor.limits.bytes));
        ordinal += 1;
        count += 1;
    }
    writes[count] = .{ .log = .{ .work = .{ .queue_ack = .{ .operation = self.op(turn, "statement", ordinal), .lease = pending.lease.?, .action = .ack } } } };
    count += 1;
    std.debug.assert(count == total);
    var offset: usize = 0;
    while (offset < writes.len) {
        const end = @min(offset + c.DirectTransactionRequest.max_batch, writes.len);
        const result = try self.applyTx(tx, .{ .write_batch = writes[offset..end] });
        if (result == .checkpoint_failed) return result.checkpoint_failed.cause;
        if (result.batch.rejection) |rejected| {
            if (isOptimisticConflict(rejected)) return .conflict;
            return error.ActorStatementRefused;
        }
        if (result.batch.provisional_count != end - offset) return error.ActorStatementRefused;
        offset = end;
    }
    return .provisional;
}
fn prepareAppend(self: *Self, turn: u64, ordinal: u64, target: p.StreamQueue.Partition, kind: p.StreamQueueDeclaration.Kind, pid: u64, visible_ms: u64, bytes: []const u8) !Transaction.Write {
    const identity = self.op(turn, "statement", ordinal);
    const cells = [_]c.fuze.Types.Values.Cell{ .{ .value = .{ .atom = .{ .signed = @intCast(pid) } } }, .{ .value = .{ .atom = .{ .bytes = bytes } } } };
    const buffer = try self.scratch.allocator().alloc(u8, 256 * 1024);
    defer _ = self.scratch.reset(.retain_capacity);
    const payload = try c.storage.LogBatch.encode(logSchema(target.interpretation.object.object), identity, kind, &.{.{ .cells = &cells, .visible_ms = visible_ms }}, buffer);
    return .{ .log = .{
        .work = .{ .append = .{ .target = target, .operation = identity, .kind = if (kind == .stream) .stream else .queue, .producer = null, .rows = 1, .payload = c.storage.LogBatch.content(payload) } },
        .payload = try Binary.encode(self.output.allocator(), payload),
    } };
}
fn recover(self: *Self, loaded: *Loaded) !Result {
    const pending = loaded.head.pending.?;
    var journal: Journal = .{ .runner = self, .loaded = loaded };
    var tx = try journal.transaction();
    defer tx.deinit();
    const observed = (try self.applyTx(&tx, .{ .recover = .{ .steps = 64, .close_input = pending.begin.execution.?.input != null } })).recovered;
    if (observed) |recovery| {
        if (!recovery.status.cleanup_complete) return .recovering;
        return self.finish(loaded, recovery.status, false);
    }
    // Absence is not cancellation while this activation could still publish a
    // delayed BEGIN. A new native generation fences every old request first.
    const original = pending.begin.execution.?;
    if (original.principal == self.activation.principal and original.generation == self.activation.generation) return .recovering;
    const should_block = pending.failed or pending.source != null;
    loaded.head.blocked = should_block;
    if (should_block) {
        loaded.head.failure = loaded.head.next_turn - 1;
        loaded.head.blocked_generation = original.generation;
        if (pending.claim != null and pending.source != null and pending.lease != null and pending.input != null) {
            const claim_turn = if (loaded.head.held_input) |held| held.claim_turn else (loaded.head.next_turn - 1);
            loaded.head.blocked_input = .{
                .claim_turn = claim_turn,
                .claim = pending.claim.?,
                .source = pending.source.?,
                .execution_origin = pending.execution_origin,
                .lease = pending.lease.?,
                .input = pending.input.?,
            };
        } else {
            loaded.head.blocked_input = null;
        }
    } else {
        loaded.head.blocked_input = null;
    }
    loaded.head.held_input = null;
    loaded.head.pending = null;
    try self.save(loaded);
    return if (loaded.head.blocked) .blocked else .idle;
}
fn finish(self: *Self, loaded: *Loaded, status: c.DirectTransactionControl.Status, allow_conflict_retry: bool) !Result {
    if (!status.cleanup_complete or status.observation != .decided) return error.ActorProgressUnresolved;
    const committed = status.observation.decided.outcome == .committed;
    const pending = loaded.head.pending.?;
    if (committed and (pending.source == null or pending.draft == null)) return error.ActorIdentityConflict;
    if (committed) {
        loaded.head.completed += 1;
        loaded.head.conflict_retries = 0;
        loaded.head.held_input = null;
        loaded.head.blocked_input = null;
        loaded.head.pending = null;
        try self.save(loaded);
        try self.point(.cleared);
        return .committed;
    }
    if (allow_conflict_retry and !pending.failed and pending.claim != null and
        loaded.head.conflict_retries < self.actor.max_conflict_retries)
    {
        const claim_turn = if (loaded.head.held_input) |held| held.claim_turn else (loaded.head.next_turn - 1);
        loaded.head.held_input = .{
            .claim_turn = claim_turn,
            .claim = pending.claim.?,
            .source = pending.source.?,
            .execution_origin = pending.execution_origin,
            .lease = pending.lease.?,
            .input = pending.input.?,
        };
        loaded.head.conflict_retries += 1;
        loaded.head.pending = null;
        try self.save(loaded);
        try self.point(.cleared);
        return .recovering;
    }
    const should_block = pending.failed or pending.source != null;
    loaded.head.blocked = should_block;
    if (should_block) {
        loaded.head.failure = loaded.head.next_turn - 1;
        loaded.head.blocked_generation = self.activation.generation;
        if (pending.claim != null and pending.source != null and pending.lease != null and pending.input != null) {
            const claim_turn = if (loaded.head.held_input) |held| held.claim_turn else (loaded.head.next_turn - 1);
            loaded.head.blocked_input = .{
                .claim_turn = claim_turn,
                .claim = pending.claim.?,
                .source = pending.source.?,
                .execution_origin = pending.execution_origin,
                .lease = pending.lease.?,
                .input = pending.input.?,
            };
        } else {
            loaded.head.blocked_input = null;
        }
    } else {
        loaded.head.blocked_input = null;
    }
    loaded.head.held_input = null;
    loaded.head.pending = null;
    try self.save(loaded);
    try self.point(.cleared);
    return if (loaded.head.blocked) .blocked else .idle;
}
fn inputClaim(self: *Self, turn: u64) p.StreamQueue.Claim {
    return .{
        .target = self.actor.inbox,
        .operation = self.op(turn, "claim", 0),
        .maximum = 1,
        .lease_ms = self.actor.lease_ms,
        .predicate = self.actor.predicate,
    };
}

/// Look up the exact accepted selection from the original claim turn. A caller
/// need only persist the binding and claim turn to repeat an uncertain release.
pub fn releaseInputRead(self: *Self, turn: u64) !p.QueueRead.ReleaseReceipt {
    try self.reset();
    if (turn == 0) return error.InvalidQueueReadRelease;
    const expected = self.inputClaim(turn);
    const found = (try self.applyQueue(&self.output, .{ .operation = .{ .claim = expected } })).operation orelse return error.ActorInputUnavailable;
    if (found != .claim) return error.ActorIdentityConflict;
    // ClaimReceipt and its compiled selector own all fields across reset.
    return self.releaseClaimRead(turn, found.claim);
}

/// Explicitly close a settled turn's inbox claim payload-read dependency after
/// any post-turn payload inspection has finished. Persists the release identity
/// before Queue dispatch so uncertain replies resume without inventing an ID.
pub fn releaseClaimRead(self: *Self, turn: u64, claim: p.StreamQueue.ClaimReceipt) !p.QueueRead.ReleaseReceipt {
    try self.reset();
    if (turn == 0) return error.InvalidQueueReadRelease;
    var loaded = try self.load();
    if (loaded.head.pending != null or loaded.head.retired or turn >= loaded.head.next_turn) return error.ActorProgressUnresolved;
    const release: p.QueueRead.Release = .{
        .operation = self.op(turn, "claim-release", 0),
        .claim = claim,
    };
    try release.validate();
    if (!std.meta.eql(claim.claim, self.inputClaim(turn))) return error.ActorIdentityConflict;
    if (loaded.head.held_input) |held| if (held.claim_turn == turn) return error.ActorProgressUnresolved;
    if (loaded.head.blocked_input) |blocked| if (blocked.claim_turn == turn) return error.ActorProgressUnresolved;
    if (loaded.head.claim_release) |saved| {
        if (!std.meta.eql(saved, release)) return error.ActorProgressConflict;
    } else {
        loaded.head.claim_release = release;
        try self.save(&loaded);
    }
    return self.finishClaimRelease(&loaded);
}
fn finishClaimRelease(self: *Self, loaded: *Loaded) !p.QueueRead.ReleaseReceipt {
    const release = loaded.head.claim_release orelse return error.ActorProgressUnresolved;
    const caller = self.tableClient();
    const observed = (try c.DirectQueueClient.applyAfterReplay(&self.output, caller, .{ .operation = .{ .release = release } })).operation;
    const receipt = if (observed) |known| known else ((try c.DirectQueueClient.applyAfterReplay(&self.output, caller, .{ .mutate = .{ .work = .{ .release = release } } })).operation orelse return error.ActorProgressUnresolved);
    if (receipt != .release) return error.ActorProgressConflict;
    try receipt.release.requireRelease(release);
    loaded.head.claim_release = null;
    try self.save(loaded);
    return receipt.release;
}
/// Attach a pre-claimed shared-inbox message from a multiplexed Pool slot.
/// Refuses without mutating actor state if the actor is pending, blocked, retired
/// or already holding a retry input.
pub fn acceptPoolInput(self: *Self, claim: p.StreamQueue.ClaimReceipt, row: c.DirectQueueClient.Row) !bool {
    try self.reset();
    var loaded = try self.load();
    if (!loaded.head.initialized or loaded.revision == null) return error.ActorNotInitialized;
    while (loaded.head.pending != null) {
        const rec = try self.recover(&loaded);
        if (rec == .recovering) return false;
    }
    if (loaded.head.claim_release != null) _ = try self.finishClaimRelease(&loaded);
    if (loaded.head.blocked or loaded.head.retired or loaded.head.held_input != null) return false;
    if (!std.meta.eql(claim.claim.target, self.actor.inbox) or claim.claim.maximum != 1 or
        claim.claim.operation.principal != self.activation.principal) return error.ActorIdentityConflict;
    if (row.value.cells.len != 2 or try cellActor(row.value.cells[0]) != self.actor.pid) return error.ActorIdentityConflict;
    loaded.head.held_input = .{
        .claim_turn = loaded.head.next_turn,
        .claim = claim,
        .source = .{ .target = self.actor.inbox, .operation = row.operation, .ordinal = row.ordinal },
        .execution_origin = row.execution,
        .lease = row.lease.original,
        .input = try Binary.encode(self.output.allocator(), try cellBytes(row.value.cells[1])),
    };
    loaded.head.conflict_retries = 0;
    try self.save(&loaded);
    return true;
}
/// Explicit retry is a separate authorized decision after original settlement.
pub fn retryBlocked(self: *Self) !void {
    try self.reset();
    var loaded = try self.load();
    if (loaded.head.pending != null or loaded.head.retired) return error.ActorProgressUnresolved;
    loaded.head.blocked = false;
    loaded.head.failure = 0;
    loaded.head.blocked_generation = 0;
    loaded.head.conflict_retries = 0;
    loaded.head.blocked_input = null;
    try self.save(&loaded);
}
pub fn inspect(self: *Self) !Actor.Head {
    try self.reset();
    return (try self.load()).head;
}
const log_columns = [_]c.fuze.TableSchema.Column{
    .{ .id = 1, .name = "actor", .type = .int64, .nullable = false },
    .{ .id = 2, .name = "body", .type = .binary, .nullable = false },
};
pub fn logSchema(object: u64) c.fuze.TableSchema.Schema {
    return .{ .object = object, .revision = 1, .next_column = 3, .columns = &log_columns, .primary_key = &.{} };
}
pub fn mailboxPredicate(allocator: std.mem.Allocator, inbox: p.StreamQueue.Partition, pid: u64) !p.QueuePredicate {
    try inbox.validate();
    if (pid == 0 or pid > std.math.maxInt(i64)) return error.InvalidActorDeclaration;
    const fields = [_]c.fuze.WorkloadProjection.Field{ .{ .column = 1 }, .{ .column = 2 } };
    const schema = logSchema(inbox.interpretation.object.object);
    const layout = try c.fuze.WorkloadProjection.schemaLayout(schema, &fields, .claim);
    return c.fuze.QueuePredicate.encode(allocator, inbox, schema, &fields, .{
        .schema = layout.typeOf(),
        .source_basis = @splat(0),
        .collations = layout.collations,
        .projection = &.{0},
        .predicate = .{ .compare = .{ .column = 0, .op = .eq, .value = .{ .signed = @intCast(pid) } } },
    });
}

pub fn declare(allocator: std.mem.Allocator, input: Actor.Input) !Actor.Declaration {
    var actor: Actor.Declaration = undefined;
    inline for (@typeInfo(Actor.Input).@"struct".field_names) |name| @field(actor, name) = @field(input, name);
    actor.predicate = try mailboxPredicate(allocator, input.inbox, input.pid);
    try actor.validate();
    return actor;
}
fn cellBytes(value: c.fuze.Types.Values.Cell) ![]const u8 {
    if (value != .value or value.value != .atom or value.value.atom != .bytes) return error.ActorIdentityConflict;
    return value.value.atom.bytes;
}
fn cellActor(value: c.fuze.Types.Values.Cell) !u64 {
    if (value != .value or value.value != .atom or value.value.atom != .signed or value.value.atom.signed <= 0) return error.ActorIdentityConflict;
    return @intCast(value.value.atom.signed);
}

test "private transactional runner declarations compile" {
    std.testing.refAllDecls(Self);
}
