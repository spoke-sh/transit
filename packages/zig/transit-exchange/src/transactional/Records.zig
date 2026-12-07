//! Offline connector-owned records. No type here authenticates an observation.
const std = @import("std");
pub const p = @import("transit_protocol");
const d = p.DataLifecycle;
const q = p.StreamQueue;
pub const chunk_bytes = 64 * 1024;
pub const record_bytes = 64 * 1024;
pub const scratch_bytes = 1024 * 1024;
pub const output_bytes = 1024 * 1024;
pub const Direction = enum { request, response };

pub fn same(a: anytype, b: @TypeOf(a)) !void {
    if (!std.meta.eql(a, b)) return error.ExchangeConflict;
}
pub fn hash(domain: []const u8, value: anytype) ![32]u8 {
    return p.Json.hashBounded(domain, value, record_bytes);
}
pub fn digest(bytes: []const u8) [32]u8 {
    var result: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &result, .{});
    return result;
}
pub fn native(id: u64) !void {
    if (id == 0 or id > p.max_counter) return error.InvalidExchangeIdentity;
}
pub fn scoped(operation: d.Operation, scope: d.Scope) !void {
    try operation.validate();
    try same(operation.scope, scope);
}

pub const Limits = struct {
    chunk_bytes: u32,
    bytes: u64,
    chunks: u64,
    followups: u32,
    pub fn validate(self: Limits) !void {
        if (self.chunk_bytes == 0 or self.chunk_bytes > chunk_bytes or self.bytes < self.chunk_bytes or self.chunks == 0)
            return error.InvalidExchangeLimits;
    }
};

pub const Original = struct {
    capture: d.Operation,
    caller: u64,
    input: q.RecordIdentity,
    protocol: u32,
    metadata: d.Definition,
    stream: q.Partition,
    outbox: q.Partition,
    destination: d.Definition,
    policy: d.Definition,
    deadline_ms: u64,
    parent: ?d.Operation,
    limits: Limits,

    pub fn validate(self: Original) !void {
        try self.capture.validate();
        try native(self.caller);
        try self.input.validate();
        try same(self.input.operation.scope, self.capture.scope);
        try self.limits.validate();
        try self.stream.validate();
        try self.outbox.validate();
        const definitions = [_]d.Definition{ self.metadata, self.stream.interpretation, self.outbox.interpretation, self.destination, self.policy, self.input.target.interpretation };
        for (definitions, 0..) |definition, i| {
            try definition.validate();
            try same(definition.object.scope, self.capture.scope);
            if (definition.object.branch != 1) return error.UnsupportedTransactionDomain;
            for (definitions[0..i]) |previous| if (std.meta.eql(previous.object, definition.object)) return error.ExchangeConflict;
        }
        if (self.parent) |parent| {
            try scoped(parent, self.capture.scope);
            if (std.meta.eql(parent, self.capture)) return error.ExchangeConflict;
        }
        if (self.protocol == 0 or self.deadline_ms == 0) return error.InvalidExchangeIdentity;
    }
    pub fn commitment(self: Original) ![32]u8 {
        try self.validate();
        return hash("transit.exchange.transactional.original.v1", self);
    }
};

pub const Chunk = struct {
    capture: d.Operation,
    direction: Direction,
    ordinal: u64,
    kind: u32,
    offset: u64,
    length: u32,
    digest: [32]u8,
    record: q.RecordIdentity,
    log_offset: u64,
    cut: q.Cut,

    pub fn validate(self: Chunk) !void {
        try self.capture.validate();
        try self.record.validate();
        try self.cut.validate();
        try self.record.target.requireSame(self.cut.target);
        try same(self.record.operation.scope, self.capture.scope);
        if (self.kind == 0 or self.length > chunk_bytes or self.cut.accepted.next_lsn == 0 or
            self.log_offset < self.cut.retained_from or self.log_offset >= self.cut.next)
            return error.InvalidExchangeChunk;
        _ = std.math.add(u64, self.offset, self.length) catch return error.ExchangeOverflow;
        if (self.length == 0) try same(self.digest, digest(""));
    }
    pub fn verify(self: Chunk, bytes: []const u8) !void {
        try self.validate();
        if (bytes.len != self.length) return error.InvalidExchangeChunk;
        try same(self.digest, digest(bytes));
    }
};

pub const Coverage = struct {
    chunks: u64,
    bytes: u64,
    chain: [32]u8,
    last: ?struct { offset: u64, accepted: d.Position },

    pub fn initial(original: Original, direction: Direction) !Coverage {
        return .{ .chunks = 0, .bytes = 0, .chain = try hash("transit.exchange.transactional.start.v1", .{ .original = try original.commitment(), .direction = direction }), .last = null };
    }
    pub fn append(self: Coverage, original: Original, direction: Direction, chunk: Chunk, bytes: []const u8) !Coverage {
        try original.validate();
        try chunk.verify(bytes);
        try same(chunk.capture, original.capture);
        try same(chunk.direction, direction);
        try chunk.record.target.requireSame(original.stream);
        if (chunk.ordinal != self.chunks or chunk.offset != self.bytes or chunk.length > original.limits.chunk_bytes)
            return error.InvalidExchangeCoverage;
        if (self.last) |last| {
            if (chunk.log_offset <= last.offset or chunk.cut.accepted.partition != last.accepted.partition or
                chunk.cut.accepted.next_lsn < last.accepted.next_lsn) return error.InvalidExchangeCoverage;
        } else if (self.chunks != 0) return error.InvalidExchangeCoverage;
        const count = std.math.add(u64, self.chunks, 1) catch return error.ExchangeOverflow;
        const total = std.math.add(u64, self.bytes, chunk.length) catch return error.ExchangeOverflow;
        if (count > original.limits.chunks or total > original.limits.bytes) return error.ExchangeBudget;
        return .{ .chunks = count, .bytes = total, .chain = try hash("transit.exchange.transactional.chunk.v1", .{ .previous = self.chain, .chunk = chunk }), .last = .{ .offset = chunk.log_offset, .accepted = chunk.cut.accepted } };
    }
};

pub const Seal = struct {
    capture: d.Operation,
    direction: Direction,
    coverage: Coverage,
    witness: d.Content,
    pub fn validate(self: Seal) !void {
        try self.capture.validate();
        try self.witness.validate();
        if (self.coverage.chunks == 0) return error.InvalidExchangeCoverage;
    }
    pub fn require(self: Seal, original: Original, direction: Direction, coverage: Coverage) !void {
        try self.validate();
        try same(self.capture, original.capture);
        try same(self.direction, direction);
        try same(self.coverage, coverage);
    }
};

pub const Pending = struct {
    capture: d.Operation,
    request: Seal,
    source: p.EffectAdmission.Source,
    commitment: p.EffectAdmission.Commitment,
    saved: d.Content,
    pub fn validate(self: Pending) !void {
        try self.capture.validate();
        try self.request.validate();
        try same(self.request.capture, self.capture);
        try same(self.request.direction, .request);
        try self.source.validate();
        try same(self.source.record.operation.scope, self.capture.scope);
        try same(self.commitment, try self.source.commitment());
        try self.saved.validate();
    }
    pub fn require(self: Pending, original: Original, request: Seal) !void {
        try self.validate();
        try same(self.capture, original.capture);
        try same(self.request, request);
        try self.source.record.target.requireSame(original.outbox);
        try same(self.source.execution.pid, original.caller);
    }
    pub fn hash(self: Pending) ![32]u8 {
        try self.validate();
        return p.Json.hashBounded("transit.exchange.transactional.pending.v1", self, record_bytes);
    }
};

pub const Admitted = struct {
    pending: [32]u8,
    effect: u64,
    receipt: d.Content,
    pub fn validate(self: Admitted) !void {
        try native(self.effect);
        try self.receipt.validate();
    }
};
pub const Attempt = struct {
    effect: u64,
    attempt: u64,
    executor: u64,
    generation: u64,
    receipt: d.Content,
    pub fn validate(self: Attempt) !void {
        try native(self.effect);
        try native(self.attempt);
        try native(self.executor);
        try native(self.generation);
        try self.receipt.validate();
    }
};
pub const Outcome = struct {
    effect: u64,
    attempt: ?Attempt,
    disposition: enum { observed, cancelled, closed_unknown },
    receipt: d.Content,
    seal: ?Seal,
    pub fn validate(self: Outcome) !void {
        try native(self.effect);
        try self.receipt.validate();
        if (self.attempt) |attempt| {
            try attempt.validate();
            try same(attempt.effect, self.effect);
        }
        if (self.seal) |seal| {
            try seal.validate();
            try same(seal.direction, .response);
        }
        if ((self.disposition == .observed) != (self.seal != null) or
            (self.disposition == .observed and self.attempt == null) or
            (self.disposition == .cancelled and self.attempt != null)) return error.InvalidExchangeOutcome;
    }
};

pub const Hold = struct {
    capture: d.Operation,
    token: d.Operation,
    holder: u64,
    purpose: enum { caller, consumer, descendant },
    cut: q.Cut,
    acquire: d.Operation,
    release: ?d.Operation,
    phase: enum { pending, held, releasing, released },
    acquired: ?d.Content,
    released: ?d.Content,

    pub fn validate(self: Hold) !void {
        try self.capture.validate();
        try scoped(self.token, self.capture.scope);
        try scoped(self.acquire, self.capture.scope);
        try native(self.holder);
        try self.cut.validate();
        try same(self.cut.target.interpretation.object.scope, self.capture.scope);
        if (self.release) |release| {
            try scoped(release, self.capture.scope);
            if (std.meta.eql(release, self.acquire)) return error.ExchangeConflict;
        }
        if (self.acquired) |receipt| try receipt.validate();
        if (self.released) |receipt| try receipt.validate();
        if ((self.phase == .releasing or self.phase == .released) != (self.release != null) or
            (self.phase != .pending) != (self.acquired != null) or
            (self.phase == .released) != (self.released != null)) return error.InvalidExchangeHold;
    }
    pub fn transition(before: ?Hold, after: Hold) !void {
        try after.validate();
        const previous = before orelse {
            if (after.phase != .pending) return error.InvalidExchangeHold;
            return;
        };
        try previous.validate();
        if (std.meta.eql(previous, after)) return;
        var frozen = after;
        frozen.phase = previous.phase;
        frozen.release = previous.release;
        frozen.acquired = previous.acquired;
        frozen.released = previous.released;
        try same(frozen, previous);
        if (previous.acquired) |receipt| try same(@as(?d.Content, receipt), after.acquired);
        if (previous.released) |receipt| try same(@as(?d.Content, receipt), after.released);
        const next = switch (previous.phase) {
            .pending => after.phase == .held,
            .held => after.phase == .releasing,
            .releasing => after.phase == .released and std.meta.eql(previous.release, after.release),
            .released => false,
        };
        if (!next) return error.InvalidExchangeHold;
    }
};

pub const FollowupReason = enum { retry, redirect, reconcile, cancel };
pub const Lineage = struct {
    root: d.Operation,
    parent: d.Operation,
    child: d.Operation,
    hold: d.Operation,
    ordinal: u32,
    reason: FollowupReason,
    policy: d.Definition,
    context: ?d.Content,

    pub fn validate(self: Lineage) !void {
        try self.root.validate();
        try scoped(self.parent, self.root.scope);
        try scoped(self.child, self.root.scope);
        try scoped(self.hold, self.root.scope);
        try self.policy.validate();
        try same(self.policy.object.scope, self.root.scope);
        if (self.policy.object.branch != 1) return error.UnsupportedTransactionDomain;
        if (self.ordinal == 0 or std.meta.eql(self.root, self.child) or std.meta.eql(self.parent, self.child) or
            std.meta.eql(self.hold, self.child) or std.meta.eql(self.hold, self.root))
            return error.InvalidExchangeLineage;
        if (self.context) |context| {
            try context.validate();
            if (context.bytes > record_bytes) return error.InvalidExchangeLineage;
        }
    }
    pub fn requireChild(self: Lineage, root_original: Original, parent_original: Original, child_original: Original) !void {
        try self.validate();
        try root_original.validate();
        try parent_original.validate();
        try child_original.validate();
        if (root_original.parent != null) return error.InvalidExchangeLineage;
        try same(self.root, root_original.capture);
        try same(self.parent, parent_original.capture);
        try same(self.child, child_original.capture);
        try same(child_original.parent, @as(?d.Operation, self.parent));
        try same(child_original.caller, root_original.caller);
        try same(child_original.input, root_original.input);
        try same(child_original.protocol, root_original.protocol);
        try same(child_original.deadline_ms, root_original.deadline_ms);
        if (self.ordinal > root_original.limits.followups) return error.ExchangeBudget;
    }
};
