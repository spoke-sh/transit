//! One actor-scoped Queue wait and one recoverable connector activation. The
//! Queue retains a selected payload until its exact release. The actor's KV
//! retains the current source across ACK, release, transport and notification.
const std = @import("std");
const Capture = @import("TransactionalCapture.zig");
const s = @import("station_transaction_internal");
const c = s.catalog;
const p = c.protocol;
const Queue = c.DirectQueueClient;
const KV = s.ControlKV;
const Actor = s.Actor;
const Self = @This();

actor: Actor.Declaration,
digest: [32]u8,
predicate: p.QueuePredicate,

const Pending = struct { source: [32]u8, claim: p.StreamQueue.ClaimReceipt, ack: p.StreamQueue.Settlement };
const Head = struct { definition: p.Growth.Definition, declaration: [32]u8, round: u64, pending: ?Pending };
const Loaded = struct { row: KV.Row, head: Head };
pub const Activation = struct { source: [32]u8, round: u64 };

pub fn init(allocator: std.mem.Allocator, actor: Actor.Declaration) !Self {
    const digest = try actor.digest(allocator);
    const fields = [_]c.fuze.WorkloadProjection.Field{ .{ .column = 1 }, .{ .column = 2 } };
    const schema = s.Runner.logSchema(actor.outbox.interpretation.object.object);
    const layout = try c.fuze.WorkloadProjection.schemaLayout(schema, &fields, .claim);
    return .{ .actor = actor, .digest = digest, .predicate = try c.fuze.QueuePredicate.encode(allocator, actor.outbox, schema, &fields, .{
        .schema = layout.typeOf(),
        .source_basis = @splat(0),
        .collations = layout.collations,
        .projection = &.{0},
        .predicate = .{ .compare = .{ .column = 0, .op = .eq, .value = .{ .signed = @intCast(actor.pid) } } },
    }) };
}

pub fn directory(self: Self) Capture.Directory {
    return .{ .control = self.actor.control, .outbox = self.actor.outbox };
}

fn key(self: Self) [12]u8 {
    var bytes: [12]u8 = undefined;
    bytes[0..4].* = "EXW1".*;
    std.mem.writeInt(u64, bytes[4..12], self.actor.pid, .big);
    return bytes;
}

fn claimFor(self: Self, round: u64) p.StreamQueue.Claim {
    return .{ .target = self.actor.outbox, .operation = Actor.operation(self.actor.connection, self.digest, round, "outbox-wait", 0), .maximum = 1, .lease_ms = self.actor.lease_ms, .predicate = self.predicate };
}

fn load(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !Loaded {
    if (!std.meta.eql(client.connection, self.actor.connection)) return error.InvalidEffectSource;
    const row = try KV.read(self.actor.control, arena, client, &self.key());
    const empty: Head = .{ .definition = p.Growth.current_definition, .declaration = self.digest, .round = 1, .pending = null };
    const bytes = row.bytes orelse return .{ .row = row, .head = empty };
    if (bytes.len > 32 * 1024) return error.InvalidEffectSource;
    const head = (try p.Json.parseFromSliceOwned(Head, arena.allocator(), bytes)).value;
    if (!p.Json.eqlSlice(bytes, head) or head.definition != p.Growth.current_definition or
        !std.meta.eql(head.declaration, self.digest) or head.round == 0) return error.InvalidEffectSource;
    if (head.pending) |pending| {
        try pending.claim.requireClaim(self.claimFor(head.round));
        try pending.ack.validate();
        if (pending.claim.rows != 1 or pending.ack.action != .ack or
            !std.meta.eql(pending.ack.lease.claim, pending.claim.claim.operation) or
            !std.meta.eql(pending.ack.operation, Actor.operation(client.connection, self.digest, head.round, "outbox-ack", 0))) return error.InvalidEffectSource;
    }
    return .{ .head = head, .row = row };
}

fn save(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, loaded: Loaded) !void {
    const bytes = try p.Json.valueAllocBounded(arena.allocator(), loaded.head, 32 * 1024);
    try KV.write(self.actor.control, arena, client, &.{KV.put(&self.key(), loaded.row, bytes)});
}

/// Observe the current actor, outbox and cursor under the installed identity.
pub fn check(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !void {
    _ = try self.load(arena, client);
    if ((try Queue.apply(arena, client, .{ .observe = self.actor.outbox })) != .cut) return error.ActorProgressUnresolved;
    const auth: c.client.AuthorizationClient = .{ .transport = client.authority, .realm = client.connection.scope.realm, .principal = client.connection.principal, .role = client.connection.role, .key = client.key };
    var guard: p.Authorization.Guard = .{ .subject = try auth.proof(client.connection.audience, self.digest), .requirements = @splat(null) };
    guard.requirements[0] = .{ .object = .{ .kind = .process, .id = self.actor.pid }, .privileges = p.permission(.inspect) | p.permission(.effect) };
    _ = try auth.check(guard);
}

pub fn next(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, milliseconds: u32) !?Activation {
    var loaded = try self.load(arena, client);
    if (loaded.row.bytes == null) {
        try self.save(arena, client, loaded);
        loaded = try self.load(arena, client);
    }
    if (loaded.head.pending == null) {
        const claim = self.claimFor(loaded.head.round);
        const result = try Queue.apply(arena, client, .{ .wait = .{ .claim = claim, .milliseconds = milliseconds } });
        if (result == .timed_out) return null;
        if (result != .operation or result.operation == null) return error.ActorProgressUnresolved;
        const receipt = result.operation.?;
        if (receipt != .claim) return error.InvalidEffectSource;
        try receipt.claim.requireClaim(claim);
        const cursor: p.QueueRead.Cursor = .{ .receipt = receipt.claim, .next = 0 };
        const selected = try Queue.apply(arena, client, .{ .page = .{ .cursor = cursor, .limits = .{ .rows = 1, .encoded_bytes = c.fuze.TableRow.max_bytes } } });
        if (selected != .page) return error.ActorProgressUnresolved;
        const capture = try Capture.selectedIntent(arena, client, self.actor, selected.page);
        const source = try (try selected.page.effectSource(0)).commitment();
        const ack: p.StreamQueue.Settlement = .{ .lease = selected.page.rows[0].lease.original, .operation = Actor.operation(client.connection, self.digest, loaded.head.round, "outbox-ack", 0), .action = .ack };
        const store = self.directory();
        if (try store.lookup(arena, client, source.key)) |entry| {
            if (!std.meta.eql(try entry.original.source().commitment(), source)) return error.EffectSourceConflict;
        } else {
            const current = try client.authority.query(.{ .realm = client.connection.scope.realm, .principal = client.connection.principal, .kind = .{ .process = self.actor.pid } }, client.key);
            const saved = try s.Effect.prepare(self.actor, selected.page, 0, current.body.process.process.generation, try std.math.add(u64, current.principal_sequence, 1), client.key);
            _ = try store.register(arena, client, .{ .saved = saved, .ack = ack });
        }
        try capture.attach(arena, client, store, client, source.key);
        const entry = (try store.lookup(arena, client, source.key)) orelse return error.InvalidEffectSource;
        if (!std.meta.eql(entry.original.ack, ack)) try store.recordRedelivery(arena, client, source.key, cursor, ack);
        loaded.head.pending = .{ .source = source.key, .claim = receipt.claim, .ack = ack };
        // Only this saved handoff permits releasing the Queue payload.
        try self.save(arena, client, loaded);
    }
    return .{ .source = loaded.head.pending.?.source, .round = loaded.head.round };
}

/// Settle scheduling only after the connector has checked its route and rights.
/// Replaying this method after release reads the saved selection from KV.
pub fn acknowledge(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, activation: Activation) !void {
    const loaded = try self.load(arena, client);
    if (activation.round != loaded.head.round or loaded.head.pending == null or
        !std.meta.eql(activation.source, loaded.head.pending.?.source)) return error.ActorProgressConflict;
    const pending = loaded.head.pending.?;
    const store = self.directory();
    const entry = (try store.lookup(arena, client, pending.source)) orelse return error.InvalidEffectSource;
    if (entry.reference == null) return error.MissingExchange;
    const acknowledgment = if (std.meta.eql(entry.original.ack, pending.ack)) store.acknowledge(arena, client, pending.source) else store.acknowledgeRedelivery(arena, client, pending.source, pending.ack);
    if (acknowledgment) |_| {} else |err| switch (err) {
        // A closed original is conclusive. Its verified effect stays scheduled.
        // A later lease has a separate settlement and maps to the same effect.
        error.QueueLeaseFenced, error.QueueLeaseExpired => {},
        else => return err,
    }
    const release: p.QueueRead.Release = .{ .claim = pending.claim, .operation = Actor.operation(client.connection, self.digest, loaded.head.round, "outbox-release", 0) };
    const result = try Queue.apply(arena, client, .{ .mutate = .{ .work = .{ .release = release } } });
    if (result != .operation or result.operation == null or result.operation.? != .release) return error.ActorProgressUnresolved;
    try result.operation.?.release.requireRelease(release);
}

/// A replacement may repeat a completed notification. Advance only past the
/// exact activation whose terminal outcome and caller delivery are recoverable.
pub fn finish(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, activation: Activation) !void {
    var loaded = try self.load(arena, client);
    if (activation.round != loaded.head.round or loaded.head.pending == null or
        !std.meta.eql(activation.source, loaded.head.pending.?.source)) return error.ActorProgressConflict;
    const capture = try Capture.discover(arena, client, self.directory(), activation.source);
    const progress = try capture.inspect(arena, client);
    if (progress.disposition == null) return error.ExchangeStillOpen;
    if (progress.caller_held) _ = try capture.notifyCaller(arena, client);
    loaded.head.round = try std.math.add(u64, loaded.head.round, 1);
    loaded.head.pending = null;
    try self.save(arena, client, loaded);
}
