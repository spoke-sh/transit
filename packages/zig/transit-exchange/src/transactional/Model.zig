//! Pure offline transition reducer. Trusted observations are not send permits.
//! The future storage adapter must fence the supplied token prior state and
//! progress together. This bounded value is not an in-memory token directory.
const std = @import("std");
const r = @import("Records.zig");
const d = r.p.DataLifecycle;
const Self = @This();

original: r.Original,
revision: u64,
last_step: ?[32]u8,
request: r.Coverage,
response: r.Coverage,
request_seal: ?r.Seal,
response_seal: ?r.Seal,
pending: ?r.Pending,
admitted: ?r.Admitted,
attempt: ?r.Attempt,
outcome: ?r.Outcome,
acknowledged: bool,
capture_failure: ?d.Content,
completed: bool,
retired: bool,
holds: u64,
caller_holds: u64,
followups: u32,

pub const Event = union(enum) {
    chunk: r.Chunk,
    seal: r.Seal,
    pending: r.Pending,
    admitted: r.Admitted,
    attempt: r.Attempt,
    outcome: r.Outcome,
    hold: struct { before: ?r.Hold, after: r.Hold },
    acknowledge: void,
    close_capture: d.Content,
    complete: void,
    followup: void,
    retire: void,
};
pub const Step = struct {
    expected_revision: u64,
    event: Event,

    pub fn validate(self: Step) !void {
        switch (self.event) {
            inline .chunk, .seal, .pending, .admitted, .attempt, .outcome => |value| try value.validate(),
            .hold => |change| {
                if (change.before) |before| try before.validate();
                try change.after.validate();
            },
            .close_capture => |evidence| try evidence.validate(),
            else => {},
        }
    }
};

pub fn init(original: r.Original) !Self {
    try original.validate();
    return .{
        .original = original,
        .revision = 0,
        .last_step = null,
        .request = try r.Coverage.initial(original, .request),
        .response = try r.Coverage.initial(original, .response),
        .request_seal = null,
        .response_seal = null,
        .pending = null,
        .admitted = null,
        .attempt = null,
        .outcome = null,
        .acknowledged = false,
        .capture_failure = null,
        .completed = false,
        .retired = false,
        .holds = 0,
        .caller_holds = 0,
        .followups = 0,
    };
}

pub fn validate(self: Self) !void {
    try self.original.validate();
    if ((self.revision == 0) != (self.last_step == null) or self.caller_holds > self.holds or
        self.followups > self.original.limits.followups) return error.InvalidExchangeProgress;
    for ([_]r.Coverage{ self.request, self.response }, [_]r.Direction{ .request, .response }) |coverage, direction| {
        if (coverage.chunks > self.original.limits.chunks or coverage.bytes > self.original.limits.bytes)
            return error.ExchangeBudget;
        if (coverage.chunks == 0) try r.same(coverage, try r.Coverage.initial(self.original, direction));
        if (coverage.last) |last| {
            try last.accepted.validate();
            if (last.accepted.next_lsn == 0 or coverage.chunks == 0) return error.InvalidExchangeCoverage;
        } else if (coverage.chunks != 0) return error.InvalidExchangeCoverage;
    }
    const total_bytes = std.math.add(u64, self.request.bytes, self.response.bytes) catch return error.ExchangeOverflow;
    const total_chunks = std.math.add(u64, self.request.chunks, self.response.chunks) catch return error.ExchangeOverflow;
    if (total_bytes > self.original.limits.bytes or total_chunks > self.original.limits.chunks) return error.ExchangeBudget;
    if (self.request_seal) |seal| try seal.require(self.original, .request, self.request);
    if (self.response_seal) |seal| try seal.require(self.original, .response, self.response);
    if (self.pending) |pending| try pending.require(self.original, self.request_seal orelse return error.InvalidExchangeProgress);
    if (self.admitted) |admitted| {
        try admitted.validate();
        try r.same(admitted.pending, try (self.pending orelse return error.InvalidExchangeProgress).hash());
    }
    if (self.attempt) |attempt| {
        try attempt.validate();
        try r.same(attempt.effect, (self.admitted orelse return error.InvalidExchangeProgress).effect);
    }
    if (self.response.chunks > 0 and self.attempt == null) return error.InvalidExchangeProgress;
    if (self.outcome) |outcome| {
        try outcome.validate();
        try r.same(outcome.effect, (self.admitted orelse return error.InvalidExchangeProgress).effect);
        try r.same(outcome.attempt, self.attempt);
        if (outcome.disposition == .observed) try r.same(outcome.seal, self.response_seal);
    }
    if (self.capture_failure) |failure| try failure.validate();
    if ((self.acknowledged and self.admitted == null) or
        (self.capture_failure != null and self.response_seal != null) or
        (self.completed and ((self.pending != null and self.outcome == null) or (self.response_seal == null and self.capture_failure == null))) or
        (self.retired and (!self.completed or self.holds != 0))) return error.InvalidExchangeProgress;
}

pub fn apply(self: Self, step: Step, bytes: []const u8) !Self {
    try self.validate();
    try step.validate();
    if (step.event == .chunk) try step.event.chunk.verify(bytes) else if (bytes.len != 0) return error.InvalidExchangeChunk;
    const commitment = try r.hash("transit.exchange.transactional.step.v1", step);
    if (step.expected_revision != self.revision) {
        if (self.revision > 0 and step.expected_revision == self.revision - 1 and
            std.meta.eql(self.last_step, @as(?[32]u8, commitment))) return self;
        return error.ExchangeStaleRevision;
    }
    if (self.retired) return error.ExchangeRetired;
    var next = self;
    switch (step.event) {
        .chunk => |chunk| {
            if (self.capture_failure != null) return error.ExchangeClosed;
            switch (chunk.direction) {
                .request => {
                    if (self.request_seal != null or self.pending != null) return error.ExchangeClosed;
                    next.request = try self.request.append(self.original, .request, chunk, bytes);
                },
                .response => {
                    if (self.attempt == null or self.response_seal != null) return error.ExchangeClosed;
                    next.response = try self.response.append(self.original, .response, chunk, bytes);
                },
            }
        },
        .seal => |seal| switch (seal.direction) {
            .request => {
                if (self.caller_holds == 0 or self.capture_failure != null) return error.ExchangeDependency;
                try seal.require(self.original, .request, self.request);
                if (self.request_seal) |previous| try r.same(previous, seal);
                next.request_seal = seal;
            },
            .response => {
                if (self.attempt == null or self.capture_failure != null) return error.ExchangeClosed;
                try seal.require(self.original, .response, self.response);
                if (self.response_seal) |previous| try r.same(previous, seal);
                next.response_seal = seal;
            },
        },
        .pending => |pending| {
            if (self.capture_failure != null or self.completed) return error.ExchangeClosed;
            if (self.caller_holds == 0) return error.ExchangeDependency;
            try pending.require(self.original, self.request_seal orelse return error.InvalidExchangeProgress);
            if (self.pending) |previous| try r.same(previous, pending);
            next.pending = pending;
        },
        .admitted => |admitted| {
            try admitted.validate();
            try r.same(admitted.pending, try (self.pending orelse return error.InvalidExchangeProgress).hash());
            if (self.admitted) |previous| try r.same(previous, admitted);
            next.admitted = admitted;
        },
        .attempt => |attempt| {
            try attempt.validate();
            if (self.outcome != null) return error.ExchangeClosed;
            try r.same(attempt.effect, (self.admitted orelse return error.InvalidExchangeProgress).effect);
            if (self.attempt) |previous| try r.same(previous, attempt);
            next.attempt = attempt;
        },
        .outcome => |outcome| {
            try outcome.validate();
            try r.same(outcome.effect, (self.admitted orelse return error.InvalidExchangeProgress).effect);
            if (self.outcome) |previous| try r.same(previous, outcome);
            if (self.attempt) |previous| try r.same(@as(?r.Attempt, previous), outcome.attempt);
            if (outcome.disposition == .observed) {
                if (self.response_seal == null) return error.InvalidExchangeOutcome;
                try r.same(outcome.seal, self.response_seal);
            }
            next.attempt = outcome.attempt;
            next.outcome = outcome;
        },
        .hold => |change| {
            try r.Hold.transition(change.before, change.after);
            try r.same(change.after.capture, self.original.capture);
            try change.after.cut.target.requireSame(self.original.stream);
            if (change.after.purpose == .caller) try r.same(change.after.holder, self.original.caller);
            if (change.before) |before| {
                if (std.meta.eql(before, change.after)) return self;
                if (before.phase == .pending) {
                    if (change.after.purpose == .caller) next.caller_holds = std.math.add(u64, self.caller_holds, 1) catch return error.ExchangeOverflow;
                } else if (before.phase == .held and change.after.purpose == .caller) {
                    if (!self.completed or self.caller_holds == 0) return error.ExchangeDependency;
                    next.caller_holds -= 1;
                } else if (before.phase == .releasing) {
                    if (self.holds == 0) return error.ExchangeDependency;
                    next.holds -= 1;
                }
            } else next.holds = std.math.add(u64, self.holds, 1) catch return error.ExchangeOverflow;
        },
        .acknowledge => {
            if (self.admitted == null) return error.InvalidExchangeProgress;
            next.acknowledged = true;
        },
        .close_capture => |evidence| {
            try evidence.validate();
            if (self.response_seal != null) return error.ExchangeClosed;
            if (self.capture_failure) |previous| try r.same(previous, evidence);
            next.capture_failure = evidence;
        },
        .complete => {
            if ((self.pending != null and self.outcome == null) or (self.response_seal == null and self.capture_failure == null)) return error.InvalidExchangeOutcome;
            next.completed = true;
        },
        .followup => {
            if (!self.completed or self.outcome == null) return error.InvalidExchangeOutcome;
            if (self.followups == self.original.limits.followups) return error.ExchangeBudget;
            next.followups = std.math.add(u32, self.followups, 1) catch return error.ExchangeOverflow;
        },
        .retire => {
            if (!self.completed or self.holds != 0) return error.ExchangeDependency;
            next.retired = true;
        },
    }
    if (step.event != .hold and std.meta.eql(self, next)) return self;
    next.revision = std.math.add(u64, self.revision, 1) catch return error.ExchangeOverflow;
    next.last_step = commitment;
    try next.validate();
    return next;
}
