//! Immutable transactional gRPC intent, completion, secret-redaction, followup
//! lineage spec and principal-independent active-capture index records.
const std = @import("std");
const root = @import("root.zig");
const grpc = root.grpc;
const x = root.storage;
const station = root.station;
const c = x.data.catalog;
const p = c.protocol;
const d = p.DataLifecycle;
const r = x.records;

pub const Credential = struct {
    binding: []const u8,
    version: u64,
    metadata: []const u8,
    file: []const u8,

    pub fn policyCredential(self: Credential) root.Policy.Credential {
        return .{
            .binding = self.binding,
            .version = self.version,
            .metadata = self.metadata,
        };
    }
};

pub const Scope = struct {
    method: []const u8,
    shape: grpc.Shape,
    descriptor_digest: [32]u8,
    metadata: []const []const u8 = &.{},

    pub fn validateRequest(self: Scope, request: root.Request) !void {
        if (self.metadata.len > 64) return error.GrpcRequestNotGranted;
        if (!std.mem.eql(u8, self.method, request.method)) return error.GrpcRequestNotGranted;
        if (self.shape != request.shape) return error.GrpcRequestNotGranted;
        if (!std.mem.eql(u8, &self.descriptor_digest, &request.descriptor_digest)) return error.GrpcRequestNotGranted;
        for (request.metadata) |field| {
            const allowed = for (self.metadata) |name| {
                if (std.mem.eql(u8, name, field.name)) break true;
            } else false;
            if (!allowed) return error.GrpcRequestNotGranted;
        }
    }
};

pub const Secrets = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    credentials: []const Credential,
    values: [16]?[]u8 = @splat(null),

    pub fn deinit(self: *Secrets) void {
        for (self.values) |value| if (value) |bytes| {
            std.crypto.secureZero(u8, bytes);
            self.gpa.free(bytes);
        };
    }

    pub fn toPolicyCredentials(credentials: []const Credential, out: *[16]root.Policy.Credential) ![]const root.Policy.Credential {
        if (credentials.len > out.len) return error.GrpcCredentialCapacity;
        for (credentials, 0..) |cred, i| out[i] = cred.policyCredential();
        return out[0..credentials.len];
    }

    pub fn validateMetadataReferences(tls_enabled: bool, credentials: []const Credential, request: root.Request) !void {
        if (credentials.len > 16) return error.GrpcCredentialCapacity;
        for (request.metadata) |field| {
            var credential_field = root.Request.sensitive(field.name);
            for (credentials) |credential| {
                if (std.mem.eql(u8, field.name, credential.metadata)) credential_field = true;
            }
            switch (field.value) {
                .secret => |secret| {
                    if (!tls_enabled) return error.GrpcCredentialRequiresTls;
                    if (secret.version == 0 or secret.binding.len == 0) return error.InvalidGrpcCredential;
                },
                .literal => {
                    if (credential_field) return error.GrpcCredentialReferenceRequired;
                },
            }
        }
    }

    pub fn validateGranted(tls_enabled: bool, credentials: []const Credential, request: root.Request) !void {
        try validateMetadataReferences(tls_enabled, credentials, request);
        for (credentials, 0..) |credential, i| {
            if (credential.version == 0 or credential.binding.len == 0 or credential.file.len == 0 or credential.metadata.len == 0)
                return error.InvalidGrpcCredential;
            for (credentials[0..i]) |previous| {
                if (std.mem.eql(u8, previous.binding, credential.binding)) return error.DuplicateGrpcCredential;
            }
        }
        for (request.metadata) |field| if (field.value == .secret) {
            const secret = field.value.secret;
            const binding = for (credentials) |credential| {
                if (std.mem.eql(u8, credential.binding, secret.binding) and credential.version == secret.version) break credential;
            } else return error.GrpcCredentialNotGranted;
            if (!std.mem.eql(u8, field.name, binding.metadata)) return error.GrpcCredentialNotGranted;
        };
    }

    pub fn resolve(raw: *anyopaque, secret: root.Request.Secret) ![]const u8 {
        const self: *Secrets = @ptrCast(@alignCast(raw));
        for (self.credentials, 0..) |credential, i| {
            if (credential.version == secret.version and std.mem.eql(u8, credential.binding, secret.binding)) {
                if (self.values[i] == null) {
                    self.values[i] = try std.Io.Dir.cwd().readFileAlloc(self.io, credential.file, self.gpa, .limited(4096));
                }
                return self.values[i].?;
            }
        }
        return error.GrpcCredentialNotGranted;
    }
};

pub const FollowupSpec = struct {
    root: r.Original,
    parent: r.Original,
    lineage: r.Lineage,

    pub fn validateForChild(self: FollowupSpec, child: r.Original) !void {
        if (self.root.protocol != root.protocol_format or self.parent.protocol != root.protocol_format)
            return error.WrongExchangeProtocol;
        try self.lineage.requireChild(self.root, self.parent, child);
    }
};

/// Immutable RPC intent committed inside the caller actor's outbox Queue.
pub const Record = struct {
    definition: p.Growth.Definition,
    original: r.Original,
    request_seal: r.Seal,
    caller_hold: d.Operation,
    followup: ?FollowupSpec,
    reply_inbox: p.StreamQueue.Partition,
    correlation: u64,
    endpoint_revision: u64,
    reconcile_before_ms: u64,

    pub fn validate(self: Record) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.original.validate();
        if (self.original.protocol != root.protocol_format) return error.WrongExchangeProtocol;
        try self.request_seal.validate();
        try r.same(self.request_seal.capture, self.original.capture);
        if (self.request_seal.direction != .request) return error.InvalidExchangeWitness;
        try r.scoped(self.caller_hold, self.original.capture.scope);
        if (self.followup) |fw| {
            try fw.validateForChild(self.original);
        } else if (self.original.parent != null) {
            return error.InvalidExchangeLineage;
        }
        try self.reply_inbox.validate();
        if (!std.meta.eql(self.reply_inbox.interpretation.object.scope, self.original.capture.scope))
            return error.DataIdentityConflict;
        if (self.correlation == 0 or self.endpoint_revision == 0 or self.reconcile_before_ms == 0)
            return error.InvalidGrpcIntent;
    }

    pub fn encodeAlloc(self: Record, allocator: std.mem.Allocator) ![]u8 {
        try self.validate();
        return p.Json.valueAllocBounded(allocator, self, station.Envelope.max_payload_bytes);
    }

    pub fn decodeOwned(allocator: std.mem.Allocator, bytes: []const u8) !std.json.Parsed(Record) {
        if (bytes.len == 0 or bytes.len > station.Envelope.max_payload_bytes) return error.InvalidGrpcIntent;
        const parsed = try p.Json.parseFromSliceOwned(Record, allocator, bytes);
        errdefer parsed.deinit();
        try parsed.value.validate();
        return parsed;
    }
};

pub const Disposition = enum {
    observed,
    not_dispatched,
    closed_unknown,
};

/// Correlated completion payload delivered inside an execution-fenced STE1 .reply.
pub const Completion = struct {
    definition: p.Growth.Definition,
    capture: d.Operation,
    correlation: u64,
    disposition: Disposition,
    effect: ?u64,
    attempt: ?u64,
    status: ?u32,
    sent_messages: ?u32,
    received_messages: ?u32,
    half_closed: ?bool,
    response_seal: ?r.Seal,
    diagnostic: ?[]const u8,

    pub fn validate(self: Completion) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.capture.validate();
        if (self.correlation == 0) return error.InvalidCorrelation;
        switch (self.disposition) {
            .observed => {
                if (self.effect == null or self.attempt == null or self.status == null or
                    self.sent_messages == null or self.received_messages == null or self.half_closed == null or
                    self.response_seal == null or self.diagnostic != null)
                    return error.InvalidGrpcOutcome;
                try r.native(self.effect.?);
                try r.native(self.attempt.?);
                if (self.status.? > 16 or self.sent_messages.? > 64 or self.received_messages.? > 64)
                    return error.InvalidGrpcOutcome;
                try self.response_seal.?.validate();
                try r.same(self.response_seal.?.capture, self.capture);
                if (self.response_seal.?.direction != .response) return error.InvalidGrpcOutcome;
            },
            .not_dispatched => {
                if (self.attempt != null or self.status != null or self.sent_messages != null or
                    self.received_messages != null or self.half_closed != null or
                    self.response_seal != null or self.diagnostic == null or self.diagnostic.?.len == 0)
                    return error.InvalidGrpcOutcome;
                if (self.effect) |eff| try r.native(eff);
            },
            .closed_unknown => {
                if (self.effect == null or self.attempt == null or self.status != null or
                    self.sent_messages != null or self.received_messages != null or self.half_closed != null or
                    self.response_seal != null or self.diagnostic == null or self.diagnostic.?.len == 0)
                    return error.InvalidGrpcOutcome;
                try r.native(self.effect.?);
                try r.native(self.attempt.?);
            },
        }
    }

    pub fn encodeAlloc(self: Completion, allocator: std.mem.Allocator) ![]u8 {
        try self.validate();
        return p.Json.valueAllocBounded(allocator, self, station.Envelope.max_payload_bytes);
    }

    pub fn decodeOwned(allocator: std.mem.Allocator, bytes: []const u8) !std.json.Parsed(Completion) {
        if (bytes.len == 0 or bytes.len > station.Envelope.max_payload_bytes) return error.InvalidGrpcOutcome;
        const parsed = try p.Json.parseFromSliceOwned(Completion, allocator, bytes);
        errdefer parsed.deinit();
        try parsed.value.validate();
        return parsed;
    }
};

/// Redacted failure record stored at .failure in original.metadata KV.
pub const FailureRecord = struct {
    definition: p.Growth.Definition,
    capture: d.Operation,
    reason: enum { not_dispatched, closed_unknown, cancelled },
    code: []const u8,

    pub fn validate(self: FailureRecord) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.capture.validate();
        if (self.code.len == 0 or self.code.len > 128) return error.InvalidExchangeWitness;
    }
};

pub const PreparedDraft = struct {
    original: r.Original,
    request_seal: r.Seal,
    caller_hold: d.Operation,
    followup: ?FollowupSpec,
    endpoint_revision: u64,
    reconcile_before_ms: u64,
};

/// Record a correlated Wait.Record in the caller's framework state and emit the
/// immutable RPC intent to the caller's outbox within the same atomic Turn.
pub fn emitInTurn(turn: *station.Turn, actor: station.Actor.Declaration, draft: PreparedDraft) !Record {
    try actor.validate();
    if (turn.context.actor_pid != actor.pid or draft.original.caller != actor.pid)
        return error.ActorIdentityConflict;
    try actor.outbox.requireSame(draft.original.outbox);
    const correlation = try station.Wait.correlationFor(turn.context.turn_id, turn.calls_issued);
    const wait_key = station.Wait.key(correlation);
    if (try turn.getFramework(&wait_key) != null) return error.CorrelationAlreadyUsed;

    const wait_record: station.Wait.Record = .{
        .definition = p.Growth.current_definition,
        .phase = .waiting,
        .target_pid = actor.pid,
        .target_inbox = actor.outbox,
        .deadline_ms = null,
        .observer = null,
        .created_turn = turn.context.turn_id,
    };
    try turn.putFramework(&wait_key, try wait_record.encodeAlloc(turn.allocator));
    const intent: Record = .{
        .definition = p.Growth.current_definition,
        .original = draft.original,
        .request_seal = draft.request_seal,
        .caller_hold = draft.caller_hold,
        .followup = draft.followup,
        .reply_inbox = actor.inbox,
        .correlation = correlation,
        .endpoint_revision = draft.endpoint_revision,
        .reconcile_before_ms = draft.reconcile_before_ms,
    };
    const encoded = try intent.encodeAlloc(turn.allocator);
    try turn.emit(encoded);
    turn.calls_issued += 1;
    return intent;
}

pub const ActiveHead = struct {
    definition: p.Growth.Definition,
    head: ?d.Operation,

    pub fn validate(self: ActiveHead) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        if (self.head) |op_val| try op_val.validate();
    }
};

pub const PendingCompletionTx = struct {
    key: c.DirectClientToken.Key,
    execution: p.Transaction.Execution,
    recover_settle: d.Operation,

    pub fn validate(self: PendingCompletionTx) !void {
        try self.key.validate();
        try self.execution.validate();
        try self.key.connection.owner(self.recover_settle);
        if (self.execution.realm != self.key.connection.scope.realm or
            self.execution.principal != self.key.connection.principal)
            return error.TransactionIdentityConflict;
    }
};

pub const ActiveNode = struct {
    definition: p.Growth.Definition,
    intent: Record,
    next: ?d.Operation,
    pending_completion_tx: ?PendingCompletionTx,
    completion_attempts: u32,

    pub fn validate(self: ActiveNode) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.intent.validate();
        if (self.next) |op_val| try op_val.validate();
        if (self.pending_completion_tx) |tx_val| try tx_val.validate();
    }
};

pub fn activeHeadKey(outbox: p.StreamQueue.Partition) ![32]u8 {
    try outbox.validate();
    return r.hash("transit.station.grpc.active.head.v1", outbox);
}

pub fn activeNodeKey(outbox: p.StreamQueue.Partition, capture: d.Operation) ![32]u8 {
    try outbox.validate();
    try capture.validate();
    return r.hash("transit.station.grpc.active.node.v1", .{ .outbox = outbox, .capture = capture });
}
