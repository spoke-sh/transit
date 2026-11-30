//! Private Exchange storage above declared KV and Stream owners. Each method
//! handles at most one member. The caller resets its arena between steps.
const std = @import("std");
const x = @import("exchange_evidence");
const s = @import("station_behavior");
pub const catalog = s.catalog;
pub const Directory = s.EffectDirectory;
pub const Outbox = @import("TransactionalOutbox.zig");
pub const Transcript = @import("Transcript.zig").Reader;
pub const ReplayPolicy = enum { captured, require_unredacted };
const c = catalog;
const p = c.protocol;
const d = p.DataLifecycle;
const KV = s.ControlKV;
const Stream = c.DirectStreamClient;
const Binary = c.DirectTableProtocol.Binary;
const Self = @This();
pub const max_member_bytes = 16 * 1024;
const max_record_bytes = 48 * 1024;

definition: p.Growth.Definition,
namespace: u64,
state: d.Definition,
stream: p.StreamQueue.Partition,
stream_name: c.TableAuthority.Name,
id: u64,
writer: u64,
pid: u64,
input: p.StreamQueue.RecordIdentity,
protocol: u32,
caller_protocol: s.Actor.Protocol,
endpoint: [32]u8,
policy: [32]u8,
deadline_ms: u64,
limits: x.Limits,

pub const Coverage = struct {
    members: u32,
    bytes: u64,
    chain: [32]u8,
    const empty: Coverage = .{ .members = 0, .bytes = 0, .chain = x.Coverage.initial };
};
pub const Intent = struct { capture: Self, request: Coverage };
pub const Phase = enum { preparing, ready, capturing, sealed, complete, unknown, refused, retired };
pub const Terminal = struct { ordinal: u32, kind: u32, code: u32 };
pub const Disposition = enum { observed, closed_unknown, cancelled, abandoned, not_dispatched };
pub const Failure = struct { cause: x.Failure, prefix: Coverage };
pub const Validation = union(enum) {
    http: x.AdmissionRejection.For("HTF1", .http),
    grpc: x.AdmissionRejection.For("GRF1", .grpc),

    fn validate(self: Validation, protocol: u32) !void {
        if (protocol != @as(u32, if (self == .http) 1 else 2)) return error.InvalidPreparationFailure;
        switch (self) {
            inline else => |detail| {
                try detail.validate();
                if (detail.input != 0 or detail.reason == .busy or detail.check == .unrecorded or detail.cause_len == 0) return error.InvalidPreparationFailure;
            },
        }
    }
};
pub const PreparationFailure = struct {
    declaration: Digest,
    input: p.StreamQueue.RecordIdentity,
    proposal: Digest,
    validation: Validation,

    pub fn diagnostic(self: PreparationFailure, capture: Self) !p.Diagnostic {
        if (!std.meta.eql(try capture.digest(), self.declaration) or !std.meta.eql(capture.input, self.input)) return error.InvalidPreparationFailure;
        try self.validation.validate(capture.protocol);
        var value = try p.Diagnostic.init("exchange.preparation_failed", .constraint, .prepare, .not_applicable, .domain_status, "The declared request failed validation before a native effect was created.");
        value.identity = .{ .domain = .exchange, .realm = .init(capture.state.object.scope.realm), .resource = .init(capture.state.object.object), .id = .init(capture.id) };
        switch (self.validation) {
            inline else => |detail| try x.OutcomeDiagnostic.validationFacts(&value, detail),
        }
        try value.validate();
        return value;
    }
};
const RequestPlan = struct { context: Digest, members: u32 };
const Pending = struct { ordinal: u32, kind: u32, bytes: Binary };
const Head = struct {
    capture: Self,
    phase: Phase,
    plan: ?RequestPlan,
    refusal: ?PreparationFailure,
    coverage: Coverage,
    request: ?Coverage,
    pending: ?Pending,
    effect: ?u64,
    attempt: ?u64,
    source: ?p.EffectAdmission.Commitment,
    terminal: ?Terminal,
    failure: ?Failure,
    disposition: ?Disposition,
    caller_held: bool,
    holders: u64,
    collected: u32,
};
const Member = struct {
    capture: [32]u8,
    evidence: x.Member,
    append: p.StreamQueue.AppendReceipt,
    pin: p.StreamRead.Receipt,
    publication: c.DirectStream.PublishedRead,
};
const Loaded = struct { head: Head, row: KV.Row };
const Digest = [32]u8;

pub fn validate(self: Self) !void {
    if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    try self.state.validate();
    try self.stream.validate();
    try self.stream_name.validate();
    try self.input.validate();
    try self.limits.validate();
    if (self.namespace == 0 or self.id == 0 or self.id > std.math.maxInt(i64) or self.pid == 0 or self.writer == 0 or self.protocol == 0 or self.deadline_ms == 0 or
        self.limits.segment_bytes > max_member_bytes or std.mem.allEqual(u8, &self.endpoint, 0) or std.mem.allEqual(u8, &self.policy, 0) or
        !std.meta.eql(self.state.object.scope, self.stream.interpretation.object.scope) or
        !std.meta.eql(self.state.object.scope, self.input.target.interpretation.object.scope) or
        self.state.object.branch != self.stream.interpretation.object.branch or self.state.object.branch != self.input.target.interpretation.object.branch)
        return error.InvalidExchangeRecord;
}

/// Commitment to the complete immutable capture declaration.
pub fn digest(self: Self) !Digest {
    try self.validate();
    return p.Json.hashBounded("transit.exchange.transactional.capture.v1", self, 8192);
}

// The storage key uses the capture's scoped ID. Changing its declaration
// cannot open a second history or reinterpret an existing member.
fn key(self: Self, tag: u8, ordinal: u64) [21]u8 {
    return storageKey(self.id, tag, ordinal);
}
fn storageKey(id: u64, tag: u8, ordinal: u64) [21]u8 {
    var bytes: [21]u8 = undefined;
    bytes[0..4].* = "\x00TXC".*;
    bytes[4] = tag;
    std.mem.writeInt(u64, bytes[5..13], id, .big);
    std.mem.writeInt(u64, bytes[13..21], ordinal, .big);
    return bytes;
}
fn requireWriter(self: Self, client: c.DirectTableClient) !void {
    try self.validate();
    if (client.connection.principal != self.writer) return error.CatalogDenied;
}
fn encode(allocator: std.mem.Allocator, value: anytype) ![]const u8 {
    return p.Json.valueAllocBounded(allocator, value, max_record_bytes);
}
fn parse(comptime T: type, allocator: std.mem.Allocator, bytes: []const u8) !T {
    if (bytes.len > max_record_bytes) return error.InvalidExchangeRecord;
    const value = (try p.Json.parseFromSliceOwned(T, allocator, bytes)).value;
    if (!p.Json.eqlSlice(bytes, value)) return error.InvalidExchangeRecord;
    return value;
}

fn decodeHead(self: Self, allocator: std.mem.Allocator, bytes: []const u8) !Head {
    const head = try parse(Head, allocator, bytes);
    if (!std.meta.eql(head.capture, self) or head.coverage.members > self.limits.segments or head.coverage.bytes > self.limits.capture_bytes or
        head.collected > head.coverage.members or (head.collected != 0 and head.phase != .retired) or
        (head.phase == .preparing and head.request != null) or
        ((head.phase == .ready or head.phase == .capturing or head.phase == .sealed or head.phase == .complete) and head.request == null) or
        (head.effect == null) != (head.source == null) or (head.attempt != null and head.effect == null) or
        ((head.phase == .capturing or head.phase == .sealed or head.phase == .complete) and head.attempt == null) or
        ((head.phase == .sealed or head.phase == .complete) and head.terminal == null) or
        ((head.phase == .complete or head.phase == .unknown or head.phase == .refused or head.phase == .retired) != (head.disposition != null)) or
        (head.phase == .complete and head.disposition != .observed)) return error.InvalidExchangeRecord;
    if (head.plan) |plan| {
        if (plan.members == 0 or plan.members > self.limits.segments or (head.phase == .preparing and head.coverage.members > plan.members) or
            (head.request != null and head.request.?.members != plan.members)) return error.InvalidExchangeRecord;
    }
    if (head.refusal) |refusal| {
        try refusal.validation.validate(self.protocol);
        if (!std.meta.eql(refusal.input, self.input) or !std.meta.eql(refusal.declaration, try self.digest()) or
            head.plan != null or head.pending != null or head.coverage.members != 0 or head.effect != null or head.request != null or
            head.caller_held or (head.phase != .preparing and head.disposition != .not_dispatched)) return error.InvalidPreparationFailure;
    } else if (head.phase == .refused or head.disposition == .not_dispatched) return error.InvalidPreparationFailure;
    if (head.disposition == .not_dispatched and head.phase != .refused and head.phase != .retired) return error.InvalidPreparationFailure;
    if (head.terminal) |terminal| if (terminal.kind == 0 or terminal.code == 0 or terminal.ordinal >= head.coverage.members or
        terminal.ordinal + 1 != head.coverage.members) return error.InvalidExchangeRecord;
    if (head.failure) |failure| {
        try failure.cause.validate();
        if (failure.prefix.members > head.coverage.members or failure.prefix.bytes > head.coverage.bytes or head.phase == .complete) return error.InvalidExchangeRecord;
    }
    if (head.request) |basis| if (basis.members == 0 or basis.members > head.coverage.members or basis.bytes > head.coverage.bytes) return error.InvalidExchangeRecord;
    if (head.pending) |pending| if ((head.phase != .preparing and head.phase != .capturing) or pending.kind == 0 or pending.ordinal != head.coverage.members) return error.InvalidExchangeRecord;
    return head;
}
fn load(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !Loaded {
    try self.validate();
    const row = try KV.read(self.state, arena, client, &self.key('d', 0));
    return .{ .row = row, .head = try self.decodeHead(arena.allocator(), row.bytes orelse return error.MissingExchange) };
}
fn save(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, loaded: Loaded) !void {
    try self.requireWriter(client);
    const k = self.key('d', 0);
    try KV.write(self.state, arena, client, &.{KV.put(&k, loaded.row, try encode(arena.allocator(), loaded.head))});
}
pub fn create(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !void {
    try self.requireWriter(client);
    const meta = (try c.DirectLogClient.apply(arena, client, .{ .lookup = .{ .namespace = self.namespace, .name = self.stream_name.slice() } })).lookup orelse return error.MissingExchangeStream;
    const declared = meta.declaration.stored.declaration;
    const config = declared.configuration;
    if (meta.declaration.stored.retired or !std.meta.eql(declared.interpretation, self.stream.interpretation) or config.policy != .stream or
        config.policy.stream.compact_key_column != null or config.retention.max_age_ms != null or
        !std.meta.eql(try meta.schema.fingerprint(), try s.Runner.logSchema(self.stream.interpretation.object.object).fingerprint()) or self.stream.partition >= meta.declaration.count())
        return error.InvalidExchangeStream;
    const row = try KV.read(self.state, arena, client, &self.key('d', 0));
    if (row.bytes) |bytes| {
        _ = try self.decodeHead(arena.allocator(), bytes);
        return;
    }
    try self.save(arena, client, .{ .row = row, .head = self.initial() });
}
fn initial(self: Self) Head {
    return .{ .capture = self, .phase = .preparing, .plan = null, .refusal = null, .coverage = Coverage.empty, .pending = null, .request = null, .effect = null, .attempt = null, .source = null, .terminal = null, .failure = null, .disposition = null, .caller_held = false, .holders = 0, .collected = 0 };
}
/// A decision identifies the adapter policy and binds the exact routing context
/// it approved. Credentials are resolved only when the child is dispatched.
pub const Decision = struct {
    reason: x.FollowupReason,
    policy: u64,
    revision: u64,
    context: Digest,
};
pub const Lineage = struct {
    root: u64,
    root_digest: Digest,
    root_input: p.StreamQueue.RecordIdentity,
    parent: u64,
    parent_digest: Digest,
    child: u64,
    child_digest: Digest,
    ordinal: u32,
    decision: Decision,
};
const Budget = struct {
    root_digest: Digest,
    attempts: x.AttemptBudget,
    retired: bool,
};
const BudgetRow = struct { key: [21]u8, row: KV.Row, value: Budget };
fn readBudget(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, root: u64, root_digest: Digest) !?BudgetRow {
    const k = storageKey(root, 'b', 0);
    const row = try KV.read(self.state, arena, client, &k);
    const value = try parse(Budget, arena.allocator(), row.bytes orelse return null);
    try value.attempts.validate();
    if (!std.meta.eql(value.root_digest, root_digest) or (value.retired and value.attempts.unsettled != 0)) return error.InvalidExchangeBudget;
    return .{ .key = k, .row = row, .value = value };
}
fn readLineage(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !?Lineage {
    const row = try KV.read(self.state, arena, client, &self.key('l', 0));
    const link = try parse(Lineage, arena.allocator(), row.bytes orelse return null);
    if (link.child != self.id or !std.meta.eql(link.child_digest, try self.digest()) or link.root == 0 or link.root == self.id or link.parent == 0 or
        link.parent == self.id or link.ordinal < 2 or link.decision.policy == 0 or link.decision.revision == 0) return error.InvalidExchangeLineage;
    try link.root_input.validate();
    return link;
}
/// Verify the adapter's recomputed commitment to the complete proposed child
/// request. A subsequent prepare or send cannot substitute another body.
pub fn requireRequest(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, context: Digest) !void {
    try self.requireWriter(client);
    const head = (try self.load(arena, client)).head;
    if (head.plan) |plan| if (!std.meta.eql(plan.context, context)) return error.ExchangeMemberConflict;
    if (try self.readLineage(arena, client)) |link| {
        if (!std.meta.eql(link.decision.context, context)) return error.ExchangeMemberConflict;
    }
}
/// Bind every request member, including the final member count, before staging
/// the first byte. Replacement cannot splice two independently valid proposals.
/// Return the original coverage when a caller resumes after its turn has
/// frozen the request. Reopening that binding never stages response members.
pub fn bindRequest(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, context: Digest, members: u32) !?Coverage {
    try self.requireRequest(arena, client, context);
    var loaded = try self.load(arena, client);
    if (loaded.head.phase == .retired or loaded.head.disposition == .abandoned or loaded.head.refusal != null) return error.InvalidExchangePhase;
    const plan: RequestPlan = .{ .context = context, .members = members };
    if (loaded.head.plan) |prior| {
        if (!std.meta.eql(prior, plan)) return error.ExchangeMemberConflict;
        if (loaded.head.request) |frozen| if (frozen.members != members) return error.InvalidExchangeRecord;
        return loaded.head.request;
    }
    if (members == 0 or members > self.limits.segments or loaded.head.phase != .preparing or loaded.head.refusal != null or
        loaded.head.pending != null or loaded.head.coverage.members != 0) return error.InvalidExchangePhase;
    loaded.head.plan = plan;
    try self.save(arena, client, loaded);
    return null;
}

/// Only the deterministic validator for an admitted root may attach evidence.
/// Child allocation already validates the complete request before charging it.
pub fn refusePreparation(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, proposal: Digest, detail: Validation) !void {
    try self.requireWriter(client);
    try detail.validate(self.protocol);
    if (try self.readLineage(arena, client) != null) return error.ExchangeMemberConflict;
    var loaded = try self.load(arena, client);
    const witness: PreparationFailure = .{ .declaration = try self.digest(), .input = self.input, .proposal = proposal, .validation = detail };
    if (loaded.head.refusal) |original| {
        if (!std.meta.eql(witness, original)) return error.ExchangeMemberConflict;
        return;
    }
    if (loaded.head.phase != .preparing or loaded.head.plan != null or loaded.head.pending != null or loaded.head.coverage.members != 0)
        return error.ExchangeMemberConflict;
    loaded.head.refusal = witness;
    try self.save(arena, client, loaded);
}
pub fn preparationFailure(self: Self, arena: *std.heap.ArenaAllocator, reader: c.DirectTableClient) !?PreparationFailure {
    return (try self.checkRead(arena, reader)).head.refusal;
}

/// The same decision consumes the original input, records its local outcome and
/// commits the application's state. It produces no outbox row or native intent.
pub fn completePreparation(self: Self, turn: *s.Turn) !PreparationFailure {
    errdefer turn.poisoned = true;
    try self.validate();
    if (turn.context.actor_pid != self.pid or !std.meta.eql(turn.context.state orelse return error.WrongExchangeHolder, self.state) or
        !std.meta.eql(turn.source, self.input)) return error.WrongExchangeHolder;
    const path = self.key('d', 0);
    var head = try self.decodeHead(turn.allocator, (try turn.getFramework(&path)) orelse return error.MissingExchange);
    const original = head.refusal orelse return error.InvalidExchangePhase;
    if (head.phase != .preparing) return error.InvalidExchangePhase;
    head.phase = .refused;
    head.disposition = .not_dispatched;
    try turn.putFramework(&path, try encode(turn.allocator, head));
    return original;
}

pub fn configureAttempts(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, limit: u32) !void {
    try self.requireWriter(client);
    const loaded = try self.load(arena, client);
    const value: Budget = .{ .root_digest = try self.digest(), .attempts = .{ .limit = limit }, .retired = false };
    try value.attempts.validate();
    if (try self.readLineage(arena, client) != null) return error.NotRootExchange;
    const k = self.key('b', 0);
    const prior = try KV.read(self.state, arena, client, &k);
    if (prior.bytes) |bytes| {
        const saved = try parse(Budget, arena.allocator(), bytes);
        try saved.attempts.validate();
        if (!std.meta.eql(saved.root_digest, value.root_digest) or saved.attempts.limit != limit) return error.ExchangePolicyChanged;
        return;
    }
    if (loaded.head.phase != .preparing or loaded.head.refusal != null) return error.ExchangePolicyChanged;
    // Fence request freeze against late policy publication.
    const head_key = self.key('d', 0);
    try KV.write(self.state, arena, client, &.{
        KV.put(&head_key, loaded.row, loaded.row.bytes.?),
        KV.put(&k, prior, try encode(arena.allocator(), value)),
    });
}

/// Called after adapter policy validation. The child's input is the new turn
/// that will freeze it. Its lineage preserves the first accepted input and deadline.
pub fn followup(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, child: Self, decision: Decision) !Lineage {
    try self.requireWriter(client);
    try child.requireWriter(client);
    if (self.id == child.id or self.namespace != child.namespace or self.pid != child.pid or self.protocol != child.protocol or
        self.caller_protocol != child.caller_protocol or self.deadline_ms != child.deadline_ms or !std.meta.eql(self.state, child.state) or
        !std.meta.eql(self.stream, child.stream) or !std.meta.eql(self.stream_name, child.stream_name) or
        !std.meta.eql(self.input.target, child.input.target) or decision.policy == 0 or decision.revision == 0 or
        std.mem.allEqual(u8, &decision.context, 0)) return error.InvalidExchangeLineage;
    const parent = try self.authorized(arena, client);
    if (parent.head.disposition == null or parent.head.disposition == .abandoned or parent.head.effect == null) return error.UnsettledExchange;
    const effect = try self.native(client, parent.head);
    switch (parent.head.disposition.?) {
        .observed => if (effect.phase != .observed or effect.result == null or !effect.result.?.eql(try self.resultValue(parent.head))) return error.InvalidExchangeAttempt,
        .cancelled => if (effect.phase != .cancelled) return error.InvalidExchangeAttempt,
        .closed_unknown => if (effect.phase != .closed_unknown) return error.InvalidExchangeAttempt,
        .abandoned, .not_dispatched => unreachable,
    }
    const parent_link = try self.readLineage(arena, client);
    const parent_digest = try self.digest();
    var link: Lineage = .{
        .root = if (parent_link) |v| v.root else self.id,
        .root_digest = if (parent_link) |v| v.root_digest else parent_digest,
        .root_input = if (parent_link) |v| v.root_input else self.input,
        .parent = self.id,
        .parent_digest = parent_digest,
        .child = child.id,
        .child_digest = try child.digest(),
        .ordinal = undefined,
        .decision = decision,
    };
    if (link.root == child.id) return error.ExchangeIdentityConflict;
    var budget = try self.readBudget(arena, client, link.root, link.root_digest) orelse return error.ExchangeAttemptBudgetExceeded;
    if (budget.value.retired) return error.ExchangeUnavailable;
    const child_key = child.key('d', 0);
    const child_row = try KV.read(self.state, arena, client, &child_key);
    const link_key = child.key('l', 0);
    const link_row = try KV.read(self.state, arena, client, &link_key);
    if (link_row.bytes) |bytes| {
        const saved = try parse(Lineage, arena.allocator(), bytes);
        link.ordinal = saved.ordinal;
        if (link.ordinal < 2 or link.ordinal > budget.value.attempts.used or !std.meta.eql(saved, link)) return error.ExchangeIdentityConflict;
        const existing = try child.decodeHead(arena.allocator(), child_row.bytes orelse return error.InvalidExchangeLineage);
        if (existing.phase == .retired) return error.ExchangeUnavailable;
        return link;
    }
    if (child_row.bytes != null) return error.ExchangeIdentityConflict;
    if (budget.value.attempts.used == budget.value.attempts.limit) return error.ExchangeAttemptBudgetExceeded;
    budget.value.attempts.used += 1;
    budget.value.attempts.unsettled += 1;
    link.ordinal = budget.value.attempts.used;
    const parent_key = self.key('d', 0);
    try KV.write(self.state, arena, client, &.{
        KV.put(&parent_key, parent.row, parent.row.bytes.?),
        KV.put(&budget.key, budget.row, try encode(arena.allocator(), budget.value)),
        KV.put(&child_key, child_row, try encode(arena.allocator(), child.initial())),
        KV.put(&link_key, link_row, try encode(arena.allocator(), link)),
    });
    return link;
}
/// A retry of settlement observes the already-terminal child. Each allocated
/// slot stays consumed for the lifetime of the root, including abandoned children.
fn saveDisposition(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, loaded: Loaded) !void {
    const link = try self.readLineage(arena, client) orelse return self.save(arena, client, loaded);
    var budget = try self.readBudget(arena, client, link.root, link.root_digest) orelse return error.InvalidExchangeBudget;
    if (budget.value.retired or budget.value.attempts.unsettled == 0 or budget.value.attempts.used < link.ordinal) return error.InvalidExchangeBudget;
    budget.value.attempts.unsettled -= 1;
    const k = self.key('d', 0);
    try KV.write(self.state, arena, client, &.{
        KV.put(&k, loaded.row, try encode(arena.allocator(), loaded.head)),
        KV.put(&budget.key, budget.row, try encode(arena.allocator(), budget.value)),
    });
}
fn operation(self: Self, client: c.DirectTableClient, ordinal: u32, label: []const u8) !d.Operation {
    return s.Actor.operation(client.connection, try self.digest(), self.id, label, ordinal);
}

pub fn stage(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, ordinal: u32, kind: u32, bytes: []const u8) !void {
    try self.requireWriter(client);
    if (kind == 0 or bytes.len > self.limits.segment_bytes) return error.InvalidExchangeRecord;
    var loaded = try self.load(arena, client);
    if (loaded.head.refusal != null or (loaded.head.phase == .preparing and loaded.head.plan != null and ordinal >= loaded.head.plan.?.members)) return error.InvalidExchangePhase;
    if (loaded.head.phase != .preparing and loaded.head.phase != .capturing) return error.InvalidExchangePhase;
    if (loaded.head.phase == .capturing) _ = try self.active(client, loaded.head);
    if (ordinal < loaded.head.coverage.members) {
        const prior = try self.member(arena, client, ordinal);
        if (prior.evidence.kind != kind or !std.meta.eql(prior.evidence.spec(), try x.Publication.Digest.of(self.protocol, bytes))) return error.ExchangeMemberConflict;
        return;
    }
    if (ordinal != loaded.head.coverage.members or ordinal >= self.limits.segments or bytes.len > self.limits.capture_bytes - loaded.head.coverage.bytes) return error.InvalidExchangeRecord;
    const pending: Pending = .{ .ordinal = ordinal, .kind = kind, .bytes = try Binary.encode(arena.allocator(), bytes) };
    if (loaded.head.pending) |actual| {
        if (actual.ordinal != ordinal or actual.kind != kind or !std.mem.eql(u8, actual.bytes.base64, pending.bytes.base64)) return error.ExchangeMemberConflict;
        return;
    }
    loaded.head.pending = pending;
    try self.save(arena, client, loaded);
}

/// Resume from the descriptor alone, including after an append/consume reply
/// was lost. The finite Stream read protects the bytes through collection.
pub fn publishMember(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !void {
    try self.requireWriter(client);
    var loaded = try self.load(arena, client);
    const pending = loaded.head.pending orelse return;
    const bytes = try pending.bytes.decode(arena.allocator(), self.limits.segment_bytes);
    const spec = try x.Publication.Digest.of(self.protocol, bytes);
    const cells = [_]c.fuze.Types.Values.Cell{ .{ .value = .{ .atom = .{ .signed = self.id } } }, .{ .value = .{ .atom = .{ .bytes = bytes } } } };
    const op = try self.operation(client, pending.ordinal, "append");
    const batch_buffer = try arena.allocator().alloc(u8, max_member_bytes + 2048);
    const payload = try c.storage.LogBatch.encode(s.Runner.logSchema(self.stream.interpretation.object.object), op, .stream, &.{.{ .cells = &cells }}, batch_buffer);
    const append: p.StreamQueue.Append = .{ .target = self.stream, .operation = op, .kind = .stream, .rows = 1, .producer = null, .payload = c.storage.LogBatch.content(payload) };
    const appended = try Stream.apply(arena, client, .{ .mutate = .{ .work = .{ .append = append }, .payload = payload } });
    const receipt = (try streamReceipt(appended, .append)).append;
    try receipt.requireAppend(append);
    const read: p.StreamRead.Request = .{ .target = self.stream, .operation = try self.operation(client, pending.ordinal, "pin"), .group = null, .from = receipt.first, .until = receipt.next, .timestamp = null };
    const pinned = try Stream.apply(arena, client, .{ .mutate = .{ .work = .{ .consume = read } } });
    const pin = (try streamReceipt(pinned, .consume)).consume;
    try pin.requireRequest(read);
    const chain = x.Coverage.next(loaded.head.coverage.chain, pending.ordinal, pending.kind, spec);
    const digest_value = try self.digest();
    const published = try Stream.apply(arena, client, .{ .publish_read = .{ .target = self.stream, .read = pin.handle(), .purpose = digest_value } });
    if (published != .published) return error.ActorProgressUnresolved;
    const record: Member = .{ .capture = digest_value, .publication = published.published, .evidence = .{ .ordinal = pending.ordinal, .kind = pending.kind, .format = self.protocol, .length = spec.length, .digest = spec.digest, .chain = chain }, .append = receipt, .pin = pin };
    // Verify the original selection, including compaction/retention gaps,
    // before the first durable member reference is made visible.
    _ = try self.readPinned(arena, client, record);
    loaded.head.pending = null;
    loaded.head.coverage = .{ .members = try std.math.add(u32, pending.ordinal, 1), .bytes = try std.math.add(u64, loaded.head.coverage.bytes, bytes.len), .chain = chain };
    const head_key = self.key('d', 0);
    const member_key = self.key('m', pending.ordinal);
    try KV.write(self.state, arena, client, &.{
        KV.put(&head_key, loaded.row, try encode(arena.allocator(), loaded.head)),
        KV.put(&member_key, .{ .bytes = null, .revision = null }, try encode(arena.allocator(), record)),
    });
}
fn streamReceipt(result: Stream.Result, tag: std.meta.Tag(c.DirectStream.Receipt)) !c.DirectStream.Receipt {
    if (result == .recovering) return error.ActorProgressUnresolved;
    if (result != .operation or result.operation == null or result.operation.? != tag) return error.InvalidExchangeRecord;
    return result.operation.?;
}
fn member(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, ordinal: u32) !Member {
    const row = try KV.read(self.state, arena, client, &self.key('m', ordinal));
    const m = try parse(Member, arena.allocator(), row.bytes orelse return error.MissingExchangeMember);
    try m.evidence.validate();
    try m.append.validate();
    try m.pin.validate();
    try self.stream.requireSame(m.append.append.target);
    try self.stream.requireSame(m.pin.request.target);
    try m.publication.validate();
    try m.publication.cursor.requireReceipt(m.pin);
    if (!std.meta.eql(m.publication.purpose, m.capture)) return error.InvalidExchangeRecord;
    if (!std.meta.eql(m.capture, try self.digest()) or ordinal != m.evidence.ordinal or m.evidence.format != self.protocol or m.evidence.length > self.limits.segment_bytes or m.append.append.rows != 1 or
        m.pin.request.from != m.append.first or m.pin.until != m.append.next) return error.InvalidExchangeRecord;
    return m;
}
fn readPinned(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, m: Member) ![]const u8 {
    const result = try Stream.apply(arena, client, .{ .published_page = .{ .publication = m.publication, .encoded_bytes = self.limits.segment_bytes + 2048 } });
    if (result != .page or result.page.rows.len != 1 or !result.page.cursor.coverage.complete) return error.MissingExchangeMember;
    const row = result.page.rows[0];
    if (row.tombstone or row.offset != m.append.first or !std.meta.eql(row.operation, m.append.append.operation) or row.value.cells.len != 2) return error.InvalidExchangeRecord;
    const id = row.value.cells[0];
    const data = row.value.cells[1];
    if (id != .value or id.value != .atom or id.value.atom != .signed or id.value.atom.signed != self.id or data != .value or data.value != .atom or data.value.atom != .bytes) return error.InvalidExchangeRecord;
    const bytes = data.value.atom.bytes;
    if (!std.meta.eql(try x.Publication.Digest.of(self.protocol, bytes), m.evidence.spec())) return error.ExchangeMemberConflict;
    return bytes;
}

/// This private method is called inside the actor's ordinary transaction.
pub fn freezeRequest(self: Self, turn: *s.Turn) !void {
    errdefer turn.poisoned = true;
    try self.validate();
    if (turn.context.actor_pid != self.pid or !std.meta.eql(turn.context.state orelse return error.InvalidExchangeRecord, self.state) or !std.meta.eql(turn.source, self.input)) return error.InvalidExchangeRecord;
    const k = self.key('d', 0);
    var head = try self.decodeHead(turn.allocator, (try turn.getFramework(&k)) orelse return error.MissingExchange);
    if (head.phase != .preparing or head.refusal != null or head.pending != null or head.coverage.members == 0 or
        (head.plan != null and head.coverage.members != head.plan.?.members)) return error.InvalidExchangePhase;
    head.phase = .ready;
    head.request = head.coverage;
    head.caller_held = true;
    try turn.putFramework(&k, try encode(turn.allocator, head));
    try turn.emit(try encode(turn.allocator, Intent{ .capture = self, .request = head.coverage }));
}

/// Interpret a selected outbox row only when it names this declared actor and
/// agrees with the request the turn froze in its state transaction.
pub fn selectedIntent(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, actor: s.Actor.Declaration, page: c.DirectQueueClient.Page) !Self {
    if (page.rows.len != 1 or page.rows[0].value.cells.len != 2) return error.InvalidExchangeRecord;
    const source = try page.effectSource(0);
    const owner = page.rows[0].value.cells[0];
    const body = page.rows[0].value.cells[1];
    if (owner != .value or owner.value != .atom or owner.value.atom != .signed or owner.value.atom.signed != actor.pid or
        source.execution.pid != actor.pid or source.execution.code != actor.code or !std.meta.eql(source.execution.workload, actor.workload) or
        body != .value or body.value != .atom or body.value.atom != .bytes) return error.InvalidExchangeRecord;
    const intent = try parse(Intent, arena.allocator(), body.value.atom.bytes);
    const capture = intent.capture;
    try capture.validate();
    try capture.requireWriter(client);
    if (capture.pid != actor.pid or capture.namespace != actor.namespace or capture.caller_protocol != actor.protocol or
        !std.meta.eql(capture.state, actor.state) or !std.meta.eql(capture.input.target, actor.inbox)) return error.InvalidExchangeRecord;
    const loaded = try capture.load(arena, client);
    if (!std.meta.eql(loaded.head.request orelse return error.InvalidExchangePhase, intent.request)) return error.ExchangeMemberConflict;
    return capture;
}

/// The selected row, native source commitment and frozen request must agree
/// before the consumer releases its original Queue payload read.
pub fn attach(self: Self, arena: *std.heap.ArenaAllocator, writer_client: c.DirectTableClient, directory: s.EffectDirectory, admission_client: c.DirectTableClient, source_key: Digest) !void {
    try self.requireWriter(writer_client);
    var loaded = try self.load(arena, writer_client);
    const entry = (try directory.lookup(arena, admission_client, source_key)) orelse return error.MissingExchange;
    const effect = try directory.resolve(arena, admission_client, source_key);
    const source = entry.original.source();
    const binding = try source.commitment();
    if (source.execution.pid != self.pid or effect.pid != self.pid or !std.meta.eql(effect.source, @as(?p.EffectAdmission.Commitment, binding))) return error.InvalidExchangeAttempt;
    const reference: Directory.Reference = .{ .state = self.state, .id = self.id, .declaration = try self.digest() };
    if (loaded.head.effect) |id| {
        if (id != effect.id or !std.meta.eql(loaded.head.source.?, binding)) return error.InvalidExchangeAttempt;
        return directory.link(arena, admission_client, source_key, id, reference);
    }
    if (loaded.head.phase != .ready) return error.InvalidExchangePhase;
    const row = try entry.original.selected(arena, admission_client);
    if (row.value.cells.len != 2) return error.InvalidExchangeRecord;
    const body = row.value.cells[1];
    if (body != .value or body.value != .atom or body.value.atom != .bytes) return error.InvalidExchangeRecord;
    const frozen = Intent{ .capture = self, .request = loaded.head.request.? };
    if (!std.mem.eql(u8, body.value.atom.bytes, try encode(arena.allocator(), frozen))) return error.ExchangeMemberConflict;
    loaded.head.effect = effect.id;
    loaded.head.source = binding;
    try self.save(arena, writer_client, loaded);
    try directory.link(arena, admission_client, source_key, effect.id, reference);
}

pub fn discover(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, directory: Directory, source_key: Digest) !Self {
    const entry = (try directory.lookup(arena, client, source_key)) orelse return error.MissingExchange;
    const reference = entry.reference orelse return error.MissingExchange;
    const path = storageKey(reference.id, 'd', 0);
    const row = try KV.read(reference.state, arena, client, &path);
    const bytes = row.bytes orelse return error.MissingExchange;
    const saved = try parse(Head, arena.allocator(), bytes);
    const head = try saved.capture.decodeHead(arena.allocator(), bytes);
    if (saved.capture.id != reference.id or !std.meta.eql(saved.capture.state, reference.state) or !std.meta.eql(try saved.capture.digest(), reference.declaration) or
        head.effect != entry.effect or head.source == null or !std.meta.eql(head.source.?, try entry.original.source().commitment())) return error.InvalidExchangeAttempt;
    return saved.capture;
}

const NativeObservation = struct { effect: p.Growth.Effect, position: u64 };
fn nativeObservation(self: Self, client: c.DirectTableClient, head: Head) !NativeObservation {
    const source = head.source orelse return error.InvalidExchangeAttempt;
    const response = try client.authority.query(.{ .realm = self.state.object.scope.realm, .principal = client.connection.principal, .kind = .{ .effect_admission = .{ .pid = self.pid, .key = source.key } } }, client.key);
    const effect = response.body.effect_admission orelse return error.MissingExchangeEffect;
    if (head.effect != effect.id or self.pid != effect.pid or effect.source == null or !std.meta.eql(effect.source.?, source) or
        (head.attempt != null and head.attempt != effect.attempt) or
        (effect.attempt != null and (effect.executor != self.writer or effect.reconcile_before_ms != self.deadline_ms))) return error.InvalidExchangeAttempt;
    return .{ .effect = effect, .position = response.position };
}
fn native(self: Self, client: c.DirectTableClient, head: Head) !p.Growth.Effect {
    return (try self.nativeObservation(client, head)).effect;
}
fn active(self: Self, client: c.DirectTableClient, head: Head) !p.Growth.Effect {
    const effect = try self.native(client, head);
    if (effect.phase != .authorized or effect.attempt == null) return error.InvalidExchangeAttempt;
    return effect;
}
const OriginalCommand = struct { capture: Digest, nonce: [16]u8, signed: p.Growth.SignedRequest };
const Reserved = struct { original: OriginalCommand, fresh: bool };

fn reserve(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, tag: u8, command: p.Growth.Command) !Reserved {
    try self.requireWriter(client);
    const path = self.key(tag, 0);
    const prior = try KV.read(self.state, arena, client, &path);
    const identity = try self.digest();
    if (prior.bytes) |bytes| {
        const original = try parse(OriginalCommand, arena.allocator(), bytes);
        const req = original.signed.request;
        if (!std.meta.eql(identity, original.capture) or req.definition != self.definition or req.realm != self.state.object.scope.realm or
            req.principal != self.writer or !std.meta.eql(command, req.command)) return error.InvalidExchangeAttempt;
        try p.Growth.validate(req);
        return .{ .original = original, .fresh = false };
    }
    const process = try client.authority.query(.{ .realm = self.state.object.scope.realm, .principal = self.writer, .kind = .{ .process = self.pid } }, client.key);
    const signed = try p.Growth.sign(.{ .realm = process.realm, .principal = self.writer, .sequence = try std.math.add(u64, process.principal_sequence, 1), .command = command }, client.key);
    var nonce: [16]u8 = undefined;
    try client.authority.http.io.randomSecure(&nonce);
    // Distinct contenders must not share an idempotent KV write original.
    const original: OriginalCommand = .{ .capture = identity, .nonce = nonce, .signed = signed };
    try KV.write(self.state, arena, client, &.{KV.put(&path, prior, try encode(arena.allocator(), original))});
    return .{ .original = original, .fresh = true };
}

/// A persisted dispatch reservation is permanent. A replacement may submit
/// that signed original but can never receive its external send permission.
pub fn dispatchReserved(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !bool {
    try self.requireWriter(client);
    const path = self.key('a', 0);
    return (try KV.read(self.state, arena, client, &path)).bytes != null;
}

/// Only the activation which first persisted the dispatch and observed its
/// receipt can receive an attempt to send. A replay may settle Transit work.
pub fn authorize(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !?u64 {
    try self.requireWriter(client);
    var loaded = try self.load(arena, client);
    if (loaded.head.phase != .ready and loaded.head.phase != .capturing) return error.InvalidExchangePhase;
    var effect = try self.native(client, loaded.head);
    var granted: ?u64 = null;
    if (effect.phase == .pending) {
        const reservation = try self.reserve(arena, client, 'a', .{ .dispatch = .{ .pid = self.pid, .effect = effect.id, .reconcile_before_ms = self.deadline_ms, .max_observations = 1 } });
        const receipt = try client.authority.submit(reservation.original.signed);
        effect = try self.active(client, loaded.head);
        if (effect.attempt != receipt.position) return error.InvalidExchangeAttempt;
        if (reservation.fresh) granted = receipt.position;
    }
    if (effect.phase != .authorized) return null;
    if (loaded.head.phase == .ready) {
        loaded.head.attempt = effect.attempt;
        loaded.head.phase = .capturing;
        try self.save(arena, client, loaded);
    }
    return granted;
}

pub fn seal(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, terminal: Terminal) !void {
    try self.requireWriter(client);
    var loaded = try self.load(arena, client);
    if (loaded.head.terminal) |saved| {
        if (!std.meta.eql(saved, terminal)) return error.ExchangeMemberConflict;
        return;
    }
    if (loaded.head.phase != .capturing or loaded.head.failure != null or loaded.head.pending != null or terminal.code == 0 or
        terminal.ordinal < loaded.head.request.?.members or terminal.ordinal >= loaded.head.coverage.members or terminal.ordinal + 1 != loaded.head.coverage.members)
        return error.InvalidExchangePhase;
    _ = try self.active(client, loaded.head);
    const last = try self.member(arena, client, terminal.ordinal);
    if (last.evidence.kind != terminal.kind or !std.meta.eql(last.evidence.chain, loaded.head.coverage.chain)) return error.InvalidExchangeRecord;
    loaded.head.terminal = terminal;
    loaded.head.phase = .sealed;
    try self.save(arena, client, loaded);
}
fn resultValue(self: Self, head: Head) !p.Value {
    const hash = try p.Json.hashBounded("transit.exchange.transactional.observation.v1", .{
        .capture = try self.digest(),
        .source = head.source.?,
        .effect = head.effect.?,
        .attempt = head.attempt.?,
        .coverage = head.coverage,
        .terminal = head.terminal orelse return error.InvalidExchangeRecord,
    }, 4096);
    return p.Value.init(&hash);
}

/// Keep the first reported failure and the exact prefix the writer saw. A
/// replacement which cannot know the transport cause records recovery instead.
pub fn fail(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, cause: x.Failure) !void {
    try self.requireWriter(client);
    try cause.validate();
    var loaded = try self.load(arena, client);
    if (loaded.head.failure != null) return;
    if (loaded.head.phase != .capturing) return error.InvalidExchangePhase;
    loaded.head.failure = .{ .cause = cause, .prefix = loaded.head.coverage };
    try self.save(arena, client, loaded);
}

/// Replacement resolves the original native disposition. An incomplete attempt
/// closes unknown. The caller can drain an already staged member before closure.
pub fn settle(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !Disposition {
    try self.requireWriter(client);
    var loaded = try self.load(arena, client);
    if (loaded.head.pending != null) return error.ExchangeMemberPending;
    var effect = try self.native(client, loaded.head);
    if (effect.phase == .authorized or effect.phase == .unknown) {
        const attempt = effect.attempt orelse return error.InvalidExchangeAttempt;
        const command: p.Growth.Command = if (loaded.head.phase == .sealed)
            .{ .observe = .{ .pid = self.pid, .effect = effect.id, .attempt = attempt, .result = try self.resultValue(loaded.head) } }
        else
            .{ .close_effect = .{ .pid = self.pid, .effect = effect.id, .attempt = attempt } };
        const reservation = try self.reserve(arena, client, 'o', command);
        _ = try client.authority.submit(reservation.original.signed);
        effect = try self.native(client, loaded.head);
    }
    const outcome: Disposition = switch (effect.phase) {
        .observed => if (effect.result != null and effect.result.?.eql(try self.resultValue(loaded.head))) .observed else return error.InvalidExchangeAttempt,
        .closed_unknown => .closed_unknown,
        .cancelled => .cancelled,
        else => return error.ExchangeStillOpen,
    };
    if (loaded.head.disposition) |saved| {
        if (saved != outcome) return error.InvalidExchangeAttempt;
        return saved;
    }
    if (outcome == .closed_unknown and loaded.head.failure == null) loaded.head.failure = .{ .cause = .{ .reason = .recovered_incomplete }, .prefix = loaded.head.coverage };
    loaded.head.disposition = outcome;
    loaded.head.attempt = effect.attempt;
    loaded.head.phase = if (outcome == .observed) .complete else .unknown;
    try self.saveDisposition(arena, client, loaded);
    return outcome;
}

pub const Outcome = struct {
    capture: Digest,
    effect: ?u64,
    attempt: ?u64,
    disposition: Disposition,
    coverage: Coverage,
    terminal: ?Terminal,
    failure: ?Failure,
};
fn callerOutcome(self: Self, head: Head) !Outcome {
    return .{ .capture = try self.digest(), .effect = head.effect, .attempt = head.attempt, .disposition = head.disposition orelse return error.ExchangeStillOpen, .coverage = head.coverage, .terminal = head.terminal, .failure = head.failure };
}

/// Bind a completed capture to the actual observed native attempt for a trusted
/// downstream consumer. Both the data reader and native observer authenticate.
pub const Observed = struct {
    declaration: Digest,
    source: p.EffectAdmission.Commitment,
    effect: u64,
    attempt: u64,
    coverage: Coverage,
    terminal: Terminal,
};
pub fn observed(self: Self, arena: *std.heap.ArenaAllocator, writer_client: c.DirectTableClient, reader: c.DirectTableClient) !Observed {
    try self.requireWriter(writer_client);
    const head = (try self.authorized(arena, reader)).head;
    if (head.phase != .complete or head.disposition != .observed) return error.ExchangeStillOpen;
    const effect = try self.native(writer_client, head);
    if (effect.phase != .observed or effect.result == null or !effect.result.?.eql(try self.resultValue(head))) return error.InvalidExchangeAttempt;
    return .{
        .declaration = try self.digest(),
        .source = head.source.?,
        .effect = effect.id,
        .attempt = effect.attempt orelse return error.InvalidExchangeAttempt,
        .coverage = head.coverage,
        .terminal = head.terminal.?,
    };
}

pub fn notifyCaller(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !p.StreamQueue.AppendReceipt {
    try self.requireWriter(client);
    const head = (try self.load(arena, client)).head;
    if (head.request == null or head.phase == .retired) return error.InvalidExchangePhase;
    const message = try encode(arena.allocator(), try self.callerOutcome(head));
    const body = if (self.caller_protocol == .raw_cast) message else try (s.Envelope{ .kind = .cast, .payload = message }).encodeAlloc(arena.allocator());
    const op = try self.operation(client, 0, "notify");
    const target = self.input.target;
    const cells = [_]c.fuze.Types.Values.Cell{ .{ .value = .{ .atom = .{ .signed = self.pid } } }, .{ .value = .{ .atom = .{ .bytes = body } } } };
    const storage = try arena.allocator().alloc(u8, max_record_bytes);
    const batch = try c.storage.LogBatch.encode(s.Runner.logSchema(target.interpretation.object.object), op, .queue, &.{.{ .cells = &cells }}, storage);
    const append: p.StreamQueue.Append = .{ .target = target, .operation = op, .kind = .queue, .rows = 1, .producer = null, .payload = c.storage.LogBatch.content(batch) };
    const result = try c.DirectQueueClient.apply(arena, client, .{ .mutate = .{ .work = .{ .enqueue = append }, .payload = batch } });
    if (result != .operation or result.operation == null or result.operation.? != .enqueue) return error.ActorProgressUnresolved;
    const receipt = result.operation.?.enqueue;
    try receipt.requireAppend(append);
    return receipt;
}

/// Apply the outcome and discharge the caller hold in the actor transaction
/// that consumes the notification. An abort preserves both obligations.
pub fn completeCaller(self: Self, turn: *s.Turn) !Outcome {
    errdefer turn.poisoned = true;
    try self.validate();
    if (turn.context.actor_pid != self.pid or !std.meta.eql(turn.context.state orelse return error.InvalidExchangeRecord, self.state)) return error.WrongExchangeHolder;
    const path = self.key('d', 0);
    var head = try self.decodeHead(turn.allocator, (try turn.getFramework(&path)) orelse return error.MissingExchange);
    const accepted = try self.callerOutcome(head);
    const expected_op = s.Actor.scopedOperation(self.state.object.scope, self.writer, try self.digest(), self.id, "notify", 0);
    if (turn.source.ordinal != 0 or !std.meta.eql(turn.source.target, self.input.target) or !std.meta.eql(turn.source.operation, expected_op) or
        !std.mem.eql(u8, try encode(turn.allocator, accepted), turn.input)) return error.InvalidExchangeRecord;
    if (head.phase == .retired or !head.caller_held) return error.ExchangeDependencyReleased;
    head.caller_held = false;
    try turn.putFramework(&path, try encode(turn.allocator, head));
    return accepted;
}

/// A preparation can be explicitly abandoned before any intent is visible.
/// Drain a staged append with its original identity first so no pin is orphaned.
pub fn abandon(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !void {
    try self.requireWriter(client);
    var loaded = try self.load(arena, client);
    if (loaded.head.disposition == .abandoned) return;
    if (loaded.head.phase != .preparing or loaded.head.refusal != null or loaded.head.pending != null) return error.InvalidExchangePhase;
    loaded.head.phase = .unknown;
    loaded.head.disposition = .abandoned;
    try self.saveDisposition(arena, client, loaded);
}

pub const Holder = struct { token: u64, principal: u64, purpose: enum { descendant, source }, object: d.Definition };
const Held = struct { capture: Digest, holder: Holder, released: bool, coverage: Coverage };

/// Capture writer registers a permanent token after checking current holder
/// rights. Hand the frozen reference to the consumer only after this returns.
/// Release is acknowledged under the same authenticated holder principal.
pub fn hold(self: Self, arena: *std.heap.ArenaAllocator, writer_client: c.DirectTableClient, holder_client: c.DirectTableClient, holder: Holder, release: bool) !Coverage {
    try self.requireWriter(writer_client);
    try holder.object.validate();
    try holder_client.connection.object(holder.object.object);
    if (holder.token == 0 or holder.principal != holder_client.connection.principal or !std.meta.eql(holder.object.object.scope, self.state.object.scope) or
        holder.object.object.branch != self.state.object.branch) return error.WrongExchangeHolder;
    var loaded = try self.checkRead(arena, holder_client);
    const path = self.key('h', holder.token);
    const prior = try KV.read(self.state, arena, writer_client, &path);
    var held: Held = .{ .capture = try self.digest(), .holder = holder, .released = release, .coverage = loaded.head.coverage };
    if (prior.bytes) |bytes| {
        held = try parse(Held, arena.allocator(), bytes);
        if (!std.meta.eql(held.holder, holder) or !std.meta.eql(held.capture, try self.digest())) return error.WrongExchangeHolder;
        if (held.released and !release) return error.ExchangeDependencyReleased;
        if (held.released == release) return held.coverage;
        held.released = true;
    } else if (release) return error.UnknownExchangeDependency;
    if (loaded.head.disposition == null or loaded.head.phase == .retired) return error.InvalidExchangePhase;
    loaded.head.holders = if (release) try std.math.sub(u64, loaded.head.holders, 1) else try std.math.add(u64, loaded.head.holders, 1);
    const head_key = self.key('d', 0);
    try KV.write(self.state, arena, writer_client, &.{
        KV.put(&path, prior, try encode(arena.allocator(), held)),
        KV.put(&head_key, loaded.row, try encode(arena.allocator(), loaded.head)),
    });
    return held.coverage;
}
pub fn retire(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !void {
    try self.requireWriter(client);
    var loaded = try self.load(arena, client);
    if (loaded.head.phase == .retired) return;
    if (loaded.head.disposition == null or loaded.head.holders != 0 or loaded.head.caller_held or loaded.head.pending != null) return error.ExchangeStillHeld;
    const link = try self.readLineage(arena, client);
    const root = if (link) |v| v.root else self.id;
    const digest_value = if (link) |v| v.root_digest else try self.digest();
    loaded.head.phase = .retired;
    if (try self.readBudget(arena, client, root, digest_value)) |found| {
        var budget = found.value;
        if (budget.attempts.unsettled != 0 and loaded.head.disposition != .abandoned) return error.ExchangeStillHeld;
        if (link == null) budget.retired = true;
        const k = self.key('d', 0);
        try KV.write(self.state, arena, client, &.{
            KV.put(&k, loaded.row, try encode(arena.allocator(), loaded.head)),
            KV.put(&found.key, found.row, try encode(arena.allocator(), budget)),
        });
    } else {
        if (link != null) return error.InvalidExchangeBudget;
        try self.save(arena, client, loaded);
    }
}
/// Release at most one member's original read. Physical cleanup remains with
/// Stream retention and collection. A lost release reply repeats the same work.
pub fn collect(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !bool {
    try self.requireWriter(client);
    var loaded = try self.load(arena, client);
    if (loaded.head.phase != .retired) return error.ExchangeStillHeld;
    const ordinal = loaded.head.collected;
    if (ordinal == loaded.head.coverage.members) return true;
    const m = try self.member(arena, client, ordinal);
    const release: p.StreamRead.Release = .{ .target = self.stream, .operation = try self.operation(client, ordinal, "release"), .read = m.pin.handle() };
    const result = try Stream.apply(arena, client, .{ .mutate = .{ .work = .{ .release = release } } });
    try (try streamReceipt(result, .release)).release.requireRelease(release);
    loaded.head.collected += 1;
    try self.save(arena, client, loaded);
    return loaded.head.collected == loaded.head.coverage.members;
}

fn checkRead(self: Self, arena: *std.heap.ArenaAllocator, reader: c.DirectTableClient) !Loaded {
    const loaded = try self.load(arena, reader);
    const check = try reader.call(.{ .check = .{ .namespace = self.namespace, .target = self.stream.interpretation, .access = .read } });
    defer check.deinit();
    if (check.value.policy_revision != loaded.row.policy_revision) return error.CatalogDenied;
    return loaded;
}
fn authorized(self: Self, arena: *std.heap.ArenaAllocator, reader: c.DirectTableClient) !Loaded {
    const loaded = try self.checkRead(arena, reader);
    if (loaded.head.phase == .retired) return error.ExchangeUnavailable;
    return loaded;
}

pub const Cursor = struct { principal: u64, capture: Digest, through: Coverage, basis: Coverage, disposition: ?Disposition, terminal: ?Terminal };
pub fn open(self: Self, arena: *std.heap.ArenaAllocator, reader: c.DirectTableClient) !Cursor {
    const loaded = try self.authorized(arena, reader);
    return .{ .principal = reader.connection.principal, .capture = try self.digest(), .through = Coverage.empty, .basis = loaded.head.coverage, .disposition = loaded.head.disposition, .terminal = loaded.head.terminal };
}
/// Select an exact completed transcript under the reader's current grants.
pub fn observedCursor(self: Self, arena: *std.heap.ArenaAllocator, reader: c.DirectTableClient, chain: ?Digest) !Cursor {
    const cursor = try self.open(arena, reader);
    if (chain) |expected| if (!std.meta.eql(cursor.basis.chain, expected)) return error.ExchangeMemberConflict;
    if (cursor.terminal == null or cursor.disposition != .observed) return error.ExchangeStillOpen;
    return cursor;
}
pub const Page = union(enum) {
    member: struct { evidence: x.Member, bytes: []const u8 },
    end: struct { coverage: Coverage, disposition: ?Disposition, terminal: ?Terminal },
};
/// A host may buffer one member under the writer's retained pin. The host
/// discloses it only after rechecking both object rights under one policy epoch.
pub const Buffered = struct {
    before: Cursor,
    next: Coverage,
    data: Page,

    pub fn disclose(buffered: Buffered, capture: Self, arena: *std.heap.ArenaAllocator, reader: c.DirectTableClient, cursor: *Cursor) !Page {
        if (!std.meta.eql(cursor.*, buffered.before) or cursor.principal != reader.connection.principal or !std.meta.eql(cursor.capture, try capture.digest())) return error.InvalidExchangeCursor;
        _ = try capture.authorized(arena, reader);
        cursor.through = buffered.next;
        return buffered.data;
    }
};
pub fn buffer(self: Self, arena: *std.heap.ArenaAllocator, reader: c.DirectTableClient, cursor: Cursor) !Buffered {
    if (!std.meta.eql(cursor.capture, try self.digest()) or cursor.principal != reader.connection.principal or cursor.through.members > cursor.basis.members) return error.InvalidExchangeCursor;
    const loaded = try self.authorized(arena, reader);
    if (cursor.basis.members > loaded.head.coverage.members) return error.MissingExchangeMember;
    if (cursor.through.members == cursor.basis.members) {
        if (!std.meta.eql(cursor.through, cursor.basis)) return error.ExchangeMemberConflict;
        return .{ .before = cursor, .next = cursor.through, .data = .{ .end = .{ .coverage = cursor.basis, .disposition = cursor.disposition, .terminal = cursor.terminal } } };
    }
    const m = try self.member(arena, reader, cursor.through.members);
    const chain = x.Coverage.next(cursor.through.chain, m.evidence.ordinal, m.evidence.kind, m.evidence.spec());
    if (!std.meta.eql(chain, m.evidence.chain)) return error.ExchangeMemberConflict;
    const bytes = try self.readPinned(arena, reader, m);
    return .{ .before = cursor, .next = .{ .members = cursor.through.members + 1, .bytes = try std.math.add(u64, cursor.through.bytes, bytes.len), .chain = chain }, .data = .{ .member = .{ .evidence = m.evidence, .bytes = bytes } } };
}

pub const Progress = struct { phase: Phase, request: ?Coverage, coverage: Coverage, pending: bool, caller_held: bool, disposition: ?Disposition };
pub fn inspect(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !Progress {
    try self.requireWriter(client);
    const head = (try self.checkRead(arena, client)).head;
    return .{ .phase = head.phase, .request = head.request, .coverage = head.coverage, .pending = head.pending != null, .caller_held = head.caller_held, .disposition = head.disposition };
}
/// Read the same capture and native effect that execution records. A reader
/// supplies its own catalog and process grants. The two observation positions
/// retain their respective owners.
pub const Inspection = struct {
    declaration: Digest,
    capture_id: u64,
    pid: u64,
    protocol: u32,
    phase: Phase,
    coverage: Coverage,
    request: ?Coverage,
    disposition: ?Disposition,
    terminal: ?Terminal,
    caller_held: bool,
    pending_member: ?u32,
    preparation: ?struct { proposal: Digest, reason: x.AdmissionRejection.Reason, check: x.AdmissionRejection.Check, field: []const u8, field_truncated: bool, cause: []const u8, cause_truncated: bool },
    failure: ?struct { reason: x.Failure.Reason, operation: x.Failure.Operation, prefix: Coverage },
    native: ?struct {
        id: u64,
        source: Digest,
        phase: @FieldType(p.Growth.Effect, "phase"),
        attempt: ?u64,
        executor: ?u64,
        reconcile_before_ms: ?u64,
        observations: u16,
        position: u64,
    },
    head_revision: c.fuze.TableRow.Identity,
    policy_revision: u64,
};

pub fn inspectOutcome(arena: *std.heap.ArenaAllocator, reader: c.DirectTableClient, pid: u64, state: d.Definition, id: u64, expected: ?Digest) !Inspection {
    if (pid == 0 or pid > p.max_counter or id == 0) return error.InvalidExchangeRecord;
    const subject = try p.Json.hashBounded("transit.exchange.inspect.v1", .{ .pid = pid, .state = state, .id = id, .expected = expected }, 4096);
    const revision = try s.Inspection.processGuard(reader, pid, subject);
    const row = try KV.read(state, arena, reader, &storageKey(id, 'd', 0));
    if (row.policy_revision != revision) return error.CatalogDenied;
    const bytes = row.bytes orelse return error.MissingExchange;
    const capture = (try parse(Head, arena.allocator(), bytes)).capture;
    const declaration = try capture.digest();
    if (capture.id != id or capture.pid != pid or !std.meta.eql(capture.state, state)) return error.InvalidExchangeRecord;
    if (expected) |selected| if (!std.meta.eql(declaration, selected)) return error.InvalidExchangeRecord;
    const loaded = try capture.checkRead(arena, reader);
    if (loaded.row.policy_revision != revision) return error.CatalogDenied;
    const head = loaded.head;
    const native_cut = if (head.source == null) null else try capture.nativeObservation(reader, head);
    if (head.disposition == .observed) {
        const effect = (native_cut orelse return error.InvalidExchangeAttempt).effect;
        if (effect.phase != .observed or effect.result == null or !effect.result.?.eql(try capture.resultValue(head))) return error.InvalidExchangeAttempt;
    }
    const latest = try capture.checkRead(arena, reader);
    if (latest.row.policy_revision != revision or try s.Inspection.processGuard(reader, pid, subject) != revision) return error.CatalogDenied;
    if (!std.meta.eql(latest.row.revision, loaded.row.revision)) return error.Conflict;
    return .{
        .declaration = declaration,
        .capture_id = capture.id,
        .pid = pid,
        .protocol = capture.protocol,
        .phase = head.phase,
        .coverage = head.coverage,
        .request = head.request,
        .disposition = head.disposition,
        .terminal = head.terminal,
        .caller_held = head.caller_held,
        .preparation = if (head.refusal) |refusal| switch (refusal.validation) {
            inline else => |detail| .{
                .proposal = refusal.proposal,
                .reason = detail.reason,
                .check = detail.check,
                .field = try arena.allocator().dupe(u8, detail.field[0..detail.field_len]),
                .field_truncated = detail.field_truncated != 0,
                .cause = try arena.allocator().dupe(u8, detail.cause[0..detail.cause_len]),
                .cause_truncated = detail.cause_truncated != 0,
            },
        } else null,
        .pending_member = if (head.pending) |staged| staged.ordinal else null,
        .failure = if (head.failure) |failure| .{ .reason = failure.cause.reason, .operation = failure.cause.operation, .prefix = failure.prefix } else null,
        .native = if (native_cut) |item| .{ .id = item.effect.id, .source = head.source.?.key, .phase = item.effect.phase, .attempt = item.effect.attempt, .executor = item.effect.executor, .reconcile_before_ms = item.effect.reconcile_before_ms, .observations = item.effect.observations, .position = item.position } else null,
        .head_revision = loaded.row.revision orelse return error.InvalidExchangeRecord,
        .policy_revision = revision,
    };
}
pub fn openRequest(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !Cursor {
    const head = (try self.authorized(arena, client)).head;
    return .{ .capture = try self.digest(), .principal = client.connection.principal, .basis = head.request orelse return error.InvalidExchangePhase, .through = Coverage.empty, .disposition = null, .terminal = null };
}

fn checkEffectGrant(self: Self, client: c.DirectTableClient) !void {
    const auth: c.client.AuthorizationClient = .{ .transport = client.authority, .realm = self.state.object.scope.realm, .principal = self.writer, .role = client.connection.role, .key = client.key };
    var guard: p.Authorization.Guard = .{ .subject = try auth.proof(client.connection.audience, try self.digest()), .requirements = @splat(null) };
    guard.requirements[0] = .{ .object = .{ .kind = .process, .id = self.pid }, .privileges = p.permission(.effect) };
    _ = try auth.check(guard);
}

/// Hosts check the attached native effect and current executor privileges when
/// establishing or renewing readiness for this finite activation.
pub fn checkExecutor(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !void {
    try self.requireWriter(client);
    const head = (try self.checkRead(arena, client)).head;
    _ = try self.native(client, head);
    try self.checkEffectGrant(client);
}

/// Recheck the live native grant, admitted attempt, capture rights and owner
/// clock immediately before the adapter discloses application bytes to a peer.
pub fn checkSend(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, attempt: u64) !void {
    try self.requireWriter(client);
    const head = (try self.authorized(arena, client)).head;
    if (head.phase != .capturing or head.attempt != attempt or head.pending != null) return error.InvalidExchangeAttempt;
    try self.checkEffectGrant(client);
    const now = try c.DirectQueueClient.apply(arena, client, .{ .current_time = self.input.target });
    if (now != .current_time or now.current_time.time.latest_ms >= self.deadline_ms) return error.ExpiredReconciliation;
    _ = try self.active(client, head);
}
