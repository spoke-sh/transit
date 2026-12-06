//! Storage publication, separate from native admission and application holds.
//! A prepared member has no offset or read cut and grants no visible coverage.
const std = @import("std");
const r = @import("Records.zig");
const d = r.p.DataLifecycle;

pub const Preparation = struct {
    capture: d.Operation,
    append: d.Operation,
    direction: r.Direction,
    ordinal: u64,
    kind: u32,
    offset: u64,
    length: u32,
    digest: [32]u8,
    attempt: ?r.Attempt,

    pub fn validate(self: Preparation) !void {
        try self.capture.validate();
        try r.scoped(self.append, self.capture.scope);
        if (std.meta.eql(self.capture, self.append) or self.kind == 0 or self.length > r.chunk_bytes)
            return error.InvalidExchangePreparation;
        _ = std.math.add(u64, self.offset, self.length) catch return error.ExchangeOverflow;
        if (self.length == 0) try r.same(self.digest, r.digest(""));
        if (self.attempt) |attempt| try attempt.validate();
        if ((self.direction == .response) != (self.attempt != null)) return error.InvalidExchangePreparation;
    }
    pub fn requireChunk(self: Preparation, chunk: r.Chunk) !void {
        try self.validate();
        try chunk.validate();
        try r.same(self.capture, chunk.capture);
        try r.same(self.append, chunk.record.operation);
        if (chunk.record.ordinal != 0) return error.InvalidExchangeChunk;
        try r.same(self.direction, chunk.direction);
        try r.same(self.ordinal, chunk.ordinal);
        try r.same(self.kind, chunk.kind);
        try r.same(self.offset, chunk.offset);
        try r.same(self.length, chunk.length);
        try r.same(self.digest, chunk.digest);
    }
};

pub const Head = struct {
    definition: r.p.Growth.Definition,
    original: r.Original,
    revision: u64,
    request: r.Coverage,
    response: r.Coverage,
    request_seal: ?r.Seal,
    response_seal: ?r.Seal,
    prepared: ?Preparation,
    /// Attribution supplied by the trusted connector. This is not a permit.
    attempt: ?r.Attempt,

    pub fn init(original: r.Original) !Head {
        try original.validate();
        return .{ .definition = r.p.Growth.current_definition, .original = original, .revision = 0, .request = try r.Coverage.initial(original, .request), .response = try r.Coverage.initial(original, .response), .request_seal = null, .response_seal = null, .prepared = null, .attempt = null };
    }
    pub fn coverage(self: Head, direction: r.Direction) r.Coverage {
        return if (direction == .request) self.request else self.response;
    }
    pub fn sealed(self: Head, direction: r.Direction) ?r.Seal {
        return if (direction == .request) self.request_seal else self.response_seal;
    }
    pub fn validate(self: Head) !void {
        if (self.definition != r.p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.original.validate();
        for ([_]r.Direction{ .request, .response }) |direction| {
            const value = self.coverage(direction);
            if (value.chunks == 0) try r.same(value, try r.Coverage.initial(self.original, direction));
            if (value.last) |last| {
                try last.accepted.validate();
                if (value.chunks == 0 or last.accepted.next_lsn == 0) return error.InvalidExchangeCoverage;
            } else if (value.chunks != 0) return error.InvalidExchangeCoverage;
            if (self.sealed(direction)) |value_seal| try value_seal.require(self.original, direction, value);
        }
        var bytes = try std.math.add(u64, self.request.bytes, self.response.bytes);
        var chunks = try std.math.add(u64, self.request.chunks, self.response.chunks);
        if (self.attempt) |attempt| try attempt.validate();
        if (self.response.chunks != 0 and (self.attempt == null or self.request_seal == null)) return error.InvalidExchangePreparation;
        if (self.prepared) |prepared| {
            try prepared.validate();
            try r.same(prepared.capture, self.original.capture);
            const value = self.coverage(prepared.direction);
            if (prepared.ordinal != value.chunks or prepared.offset != value.bytes or self.sealed(prepared.direction) != null or
                prepared.length > self.original.limits.chunk_bytes) return error.InvalidExchangePreparation;
            if (prepared.direction == .response) {
                if (self.request_seal == null) return error.InvalidExchangePreparation;
                try r.same(self.attempt, prepared.attempt);
            }
            bytes = try std.math.add(u64, bytes, prepared.length);
            chunks = try std.math.add(u64, chunks, 1);
        }
        if (bytes > self.original.limits.bytes or chunks > self.original.limits.chunks) return error.ExchangeBudget;
    }
    pub fn prepare(self: Head, member: Preparation, bytes: []const u8) !Head {
        try self.validate();
        try member.validate();
        if (bytes.len != member.length) return error.InvalidExchangeChunk;
        try r.same(member.digest, r.digest(bytes));
        if (self.prepared != null) return error.ExchangePreparationPending;
        var next = self;
        next.prepared = member;
        if (member.direction == .response) {
            if (self.attempt) |attempt| try r.same(@as(?r.Attempt, attempt), member.attempt);
            next.attempt = member.attempt;
        }
        next.revision = try std.math.add(u64, self.revision, 1);
        try next.validate();
        return next;
    }
    pub fn finalize(self: Head, chunk: r.Chunk, bytes: []const u8) !Head {
        try self.validate();
        try (self.prepared orelse return error.ExchangePreparationMissing).requireChunk(chunk);
        const value = try self.coverage(chunk.direction).append(self.original, chunk.direction, chunk, bytes);
        var next = self;
        if (chunk.direction == .request) next.request = value else next.response = value;
        next.prepared = null;
        next.revision = try std.math.add(u64, self.revision, 1);
        try next.validate();
        return next;
    }
    pub fn seal(self: Head, direction: r.Direction, witness: []const u8) !Head {
        try self.validate();
        if (self.prepared != null) return error.ExchangePreparationPending;
        if (witness.len == 0 or witness.len > r.record_bytes) return error.InvalidExchangeWitness;
        const value: r.Seal = .{ .capture = self.original.capture, .direction = direction, .coverage = self.coverage(direction), .witness = .{ .bytes = witness.len, .sha256 = r.digest(witness) } };
        try value.validate();
        if (self.sealed(direction)) |previous| {
            try r.same(previous, value);
            return self;
        }
        var next = self;
        if (direction == .request) next.request_seal = value else next.response_seal = value;
        next.revision = try std.math.add(u64, self.revision, 1);
        try next.validate();
        return next;
    }
};
