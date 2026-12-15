//! Immutable transactional HTTP intent, completion, secret-redaction and
//! principal-independent active-capture index records.
const std = @import("std");
const root = @import("root.zig");
const http = root.http;
const x = root.storage;
const station = root.station;
const c = x.data.catalog;
const p = c.protocol;
const d = p.DataLifecycle;
const r = x.records;

pub const Credential = struct {
    binding: []const u8,
    version: u64,
    header: []const u8,
    file: []const u8,
};

pub const Scope = struct {
    method: std.http.Method,
    target: []const u8,
    headers: []const []const u8 = &.{},

    pub fn validateRequest(self: Scope, request: http.Request, rendered: []const u8) !void {
        if (self.headers.len > http.Request.maximum_headers) return error.HttpRequestNotGranted;
        if (self.method != request.method) return error.HttpRequestNotGranted;
        const end = std.mem.indexOf(u8, rendered, " HTTP/1.1\r\n") orelse return error.InvalidHttpRequest;
        const start = @tagName(request.method).len + 1;
        if (start > end or !std.mem.eql(u8, self.target, rendered[start..end])) return error.HttpRequestNotGranted;
        for (request.headers) |header| {
            const allowed = for (self.headers) |name| {
                if (std.ascii.eqlIgnoreCase(name, header.name)) break true;
            } else false;
            if (!allowed) return error.HttpRequestNotGranted;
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

    /// Check that every credential header uses a secret reference rather than
    /// literal secret bytes. Caller preparation runs this before capture.
    pub fn validateHeaderReferences(tls_enabled: bool, credentials: []const Credential, request: http.Request) !void {
        if (credentials.len > 16) return error.HttpCredentialCapacity;
        for (request.headers) |header| {
            var credential_header = false;
            for ([_][]const u8{ "authorization", "cookie", "x-api-key" }) |name| {
                if (std.ascii.eqlIgnoreCase(header.name, name)) credential_header = true;
            }
            for (credentials) |credential| {
                if (std.ascii.eqlIgnoreCase(header.name, credential.header)) credential_header = true;
            }
            var has_secret = false;
            for (header.value) |piece| if (piece == .secret) {
                has_secret = true;
                if (!tls_enabled) return error.HttpCredentialRequiresTls;
                if (piece.secret.version == 0 or piece.secret.binding.len == 0) return error.InvalidHttpCredential;
            };
            if (credential_header and !has_secret) return error.HttpCredentialReferenceRequired;
        }
    }

    /// Authoritative connector check against the worker's granted credentials.
    pub fn validateGranted(tls_enabled: bool, credentials: []const Credential, request: http.Request) !void {
        try validateHeaderReferences(tls_enabled, credentials, request);
        for (credentials, 0..) |credential, i| {
            if (credential.version == 0 or credential.binding.len == 0 or credential.file.len == 0)
                return error.InvalidHttpCredential;
            try http.validateHeader(credential.header, "");
            for (credentials[0..i]) |previous| {
                if (std.mem.eql(u8, previous.binding, credential.binding)) return error.DuplicateHttpCredential;
            }
        }
        for (request.headers) |header| for (header.value) |piece| if (piece == .secret) {
            const secret = piece.secret;
            const binding = for (credentials) |credential| {
                if (std.mem.eql(u8, credential.binding, secret.binding) and credential.version == secret.version) break credential;
            } else return error.HttpCredentialNotGranted;
            if (!std.ascii.eqlIgnoreCase(header.name, binding.header)) return error.HttpCredentialNotGranted;
        };
    }

    pub fn resolve(raw: *anyopaque, secret: http.Request.Secret) ![]const u8 {
        const self: *Secrets = @ptrCast(@alignCast(raw));
        for (self.credentials, 0..) |credential, i| {
            if (credential.version == secret.version and std.mem.eql(u8, credential.binding, secret.binding)) {
                if (self.values[i] == null) {
                    self.values[i] = try std.Io.Dir.cwd().readFileAlloc(self.io, credential.file, self.gpa, .limited(4096));
                }
                return self.values[i].?;
            }
        }
        return error.HttpCredentialNotGranted;
    }
};

/// Frozen request template stored at request ordinal 0 (.request_template).
/// Mandatory definition and version prevent silent compatibility defaults.
pub const Prepared = struct {
    definition: p.Growth.Definition,
    version: u32,
    endpoint_revision: u64,
    host: []const u8,
    address: []const u8,
    port: u16,
    tls: bool,
    timeout_ms: u32,
    request_bytes: u64,
    response_bytes: u64,
    response_headers: []const []const u8,
    trust_digest: ?[32]u8,
    request: http.Request,

    pub fn validate(self: Prepared) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        if (self.version != 1 or self.endpoint_revision == 0) return error.InvalidHttpCapture;
        const ep: http.Transport.Endpoint = .{
            .host = self.host,
            .address = self.address,
            .port = self.port,
            .tls = self.tls,
            .timeout_ms = self.timeout_ms,
            .request_bytes = self.request_bytes,
            .response_bytes = self.response_bytes,
            .response_headers = self.response_headers,
        };
        try ep.validate();
        if (self.tls and self.trust_digest == null) return error.HttpExplicitTrustRequired;
        if (!self.tls and self.trust_digest != null) return error.InvalidHttpEndpoint;
        if (self.request.body_bytes > self.request_bytes) return error.HttpRequestTooLarge;
    }

    pub fn verifyEndpoint(self: Prepared, revision: u64, endpoint: http.Transport.Endpoint, actual_trust: ?[32]u8) !void {
        try self.validate();
        if (self.endpoint_revision != revision or
            self.port != endpoint.port or
            self.tls != endpoint.tls or
            !std.mem.eql(u8, self.host, endpoint.host) or
            !std.mem.eql(u8, self.address, endpoint.address) or
            self.timeout_ms != endpoint.timeout_ms or
            self.request_bytes != endpoint.request_bytes or
            self.response_bytes != endpoint.response_bytes or
            self.response_headers.len != endpoint.response_headers.len or
            !std.meta.eql(self.trust_digest, actual_trust))
            return error.HttpEndpointChanged;
        for (self.response_headers, endpoint.response_headers) |frozen, current| {
            if (!std.mem.eql(u8, frozen, current)) return error.HttpEndpointChanged;
        }
    }
};

/// Immutable HTTP intent committed inside the caller actor's outbox Queue.
pub const Record = struct {
    definition: p.Growth.Definition,
    original: r.Original,
    request_seal: r.Seal,
    caller_hold: d.Operation,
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
        try self.reply_inbox.validate();
        if (!std.meta.eql(self.reply_inbox.interpretation.object.scope, self.original.capture.scope))
            return error.DataIdentityConflict;
        if (self.correlation == 0 or self.endpoint_revision == 0 or self.reconcile_before_ms == 0)
            return error.InvalidHttpIntent;
    }

    pub fn encodeAlloc(self: Record, allocator: std.mem.Allocator) ![]u8 {
        try self.validate();
        return p.Json.valueAllocBounded(allocator, self, station.Envelope.max_payload_bytes);
    }

    pub fn decodeOwned(allocator: std.mem.Allocator, bytes: []const u8) !std.json.Parsed(Record) {
        if (bytes.len == 0 or bytes.len > station.Envelope.max_payload_bytes) return error.InvalidHttpIntent;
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
    status: ?u16,
    response_seal: ?r.Seal,
    diagnostic: ?[]const u8,

    pub fn validate(self: Completion) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.capture.validate();
        if (self.correlation == 0) return error.InvalidCorrelation;
        switch (self.disposition) {
            .observed => {
                if (self.effect == null or self.attempt == null or self.status == null or self.response_seal == null or self.diagnostic != null)
                    return error.InvalidHttpOutcome;
                try r.native(self.effect.?);
                try r.native(self.attempt.?);
                if (self.status.? < 200 or self.status.? > 599) return error.InvalidHttpOutcome;
                try self.response_seal.?.validate();
                try r.same(self.response_seal.?.capture, self.capture);
                if (self.response_seal.?.direction != .response) return error.InvalidHttpOutcome;
            },
            .not_dispatched => {
                if (self.attempt != null or self.status != null or self.response_seal != null or self.diagnostic == null or self.diagnostic.?.len == 0)
                    return error.InvalidHttpOutcome;
                if (self.effect) |eff| try r.native(eff);
            },
            .closed_unknown => {
                if (self.effect == null or self.attempt == null or self.status != null or self.response_seal != null or self.diagnostic == null or self.diagnostic.?.len == 0)
                    return error.InvalidHttpOutcome;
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
        if (bytes.len == 0 or bytes.len > station.Envelope.max_payload_bytes) return error.InvalidHttpOutcome;
        const parsed = try p.Json.parseFromSliceOwned(Completion, allocator, bytes);
        errdefer parsed.deinit();
        try parsed.value.validate();
        return parsed;
    }
};

/// Redacted failure record stored at .failure in original.metadata KV.
/// Contains only static error/reason tokens; never secret or payload bytes.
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
    endpoint_revision: u64,
    reconcile_before_ms: u64,
};

/// Record a correlated Wait.Record in the caller's framework state and emit the
/// immutable HTTP intent to the caller's outbox within the same atomic Turn.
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

/// Prefix-scannable principal-independent active-capture directory stored in
/// `original.metadata` KV (`"HTAC"` + 8-byte outbox digest + big-endian `(principal, operation)`).
pub const active_prefix_bytes: usize = 12;
pub const active_key_bytes: usize = 28;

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
    pending_completion_tx: ?PendingCompletionTx,
    completion_attempts: u32,

    pub fn validate(self: ActiveNode) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.intent.validate();
        if (self.pending_completion_tx) |tx_val| try tx_val.validate();
    }
};

pub fn activePrefix(outbox: p.StreamQueue.Partition) ![active_prefix_bytes]u8 {
    try outbox.validate();
    const digest = try r.hash("transit.station.http.active.prefix.v1", outbox);
    var out: [active_prefix_bytes]u8 = undefined;
    out[0..4].* = "HTAC".*;
    out[4..active_prefix_bytes].* = digest[0..8].*;
    return out;
}

pub fn activeNodeKey(outbox: p.StreamQueue.Partition, capture: d.Operation) ![active_key_bytes]u8 {
    try capture.validate();
    const prefix = try activePrefix(outbox);
    var out: [active_key_bytes]u8 = undefined;
    out[0..active_prefix_bytes].* = prefix;
    std.mem.writeInt(u64, out[12..20], capture.principal, .big);
    std.mem.writeInt(u64, out[20..28], capture.operation, .big);
    return out;
}

pub fn parseActiveNodeKey(expected_prefix: [active_prefix_bytes]u8, scope: d.Scope, key: []const u8) !d.Operation {
    if (key.len != active_key_bytes or !std.mem.eql(u8, key[0..active_prefix_bytes], &expected_prefix))
        return error.InvalidExchangeProgress;
    const op_val: d.Operation = .{
        .scope = scope,
        .principal = std.mem.readInt(u64, key[12..20], .big),
        .operation = std.mem.readInt(u64, key[20..28], .big),
    };
    try op_val.validate();
    return op_val;
}

test "HTAC active directory keys preserve big-endian lexicographic order and outbox prefix isolation" {
    const t = std.testing;
    const scope: d.Scope = .{ .realm = 7, .resource = 3, .catalog = 2 };
    const outbox_a: p.StreamQueue.Partition = .{
        .definition = p.Growth.current_definition,
        .interpretation = .{ .object = .{ .scope = scope, .branch = 1, .object = 11 }, .revision = 1, .digest = @splat(0x11) },
        .partition = 0,
    };
    const outbox_b: p.StreamQueue.Partition = .{
        .definition = p.Growth.current_definition,
        .interpretation = .{ .object = .{ .scope = scope, .branch = 1, .object = 12 }, .revision = 1, .digest = @splat(0x22) },
        .partition = 0,
    };
    const prefix_a = try activePrefix(outbox_a);
    const prefix_b = try activePrefix(outbox_b);
    try t.expectEqualSlices(u8, "HTAC", prefix_a[0..4]);
    try t.expect(!std.mem.eql(u8, &prefix_a, &prefix_b));

    const cap_1: d.Operation = .{ .scope = scope, .principal = 9, .operation = 255 };
    const cap_2: d.Operation = .{ .scope = scope, .principal = 9, .operation = 256 };
    const cap_3: d.Operation = .{ .scope = scope, .principal = 10, .operation = 1 };

    const key_1 = try activeNodeKey(outbox_a, cap_1);
    const key_2 = try activeNodeKey(outbox_a, cap_2);
    const key_3 = try activeNodeKey(outbox_a, cap_3);
    const key_b = try activeNodeKey(outbox_b, cap_1);

    try t.expectEqual(std.math.Order.lt, std.mem.order(u8, &key_1, &key_2));
    try t.expectEqual(std.math.Order.lt, std.mem.order(u8, &key_2, &key_3));
    try t.expect(std.mem.startsWith(u8, &key_1, &prefix_a));
    try t.expect(!std.mem.startsWith(u8, &key_b, &prefix_a));
    try t.expectEqualDeep(cap_2, try parseActiveNodeKey(prefix_a, scope, &key_2));
    try t.expectError(error.InvalidExchangeProgress, parseActiveNodeKey(prefix_a, scope, &key_b));
}
