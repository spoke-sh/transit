//! Typed signed direct Table caller. Each explicit call owns its response;
//! operation identities survive retries independently of request credentials.
const std = @import("std");
const c = @import("root.zig");
const p = c.protocol;
const wire = c.client;
const w = c.DirectTableProtocol;
const Self = @This();

allocator: std.mem.Allocator,
authority: *wire.Client,
service: *wire.Client,
connection: w.Connection,
key: p.Ed25519.KeyPair,
/// An already observed signing epoch, never a cached authorization decision.
/// The owner still authenticates the claim and checks current policy on every
/// request. Rotation rejects this epoch; no refresh or replay is implicit.
credential_epoch: ?u64 = null,
/// Optional caller-owned slot populated from the first verified direct response
/// when no explicit epoch, delegation or borrow is active.
observed_epoch: ?*?u64 = null,
/// When present, key authenticates this delegation's executor. The connection
/// still identifies its original caller and selected role.
delegation: ?c.DirectReadDelegation = null,
lease: ?c.DirectClientToken.Lease = null,
transaction: ?c.DirectTransactionRead.Context = null,
/// Optional native execution prerequisite, checked under each publication fence.
/// Requests cannot carry an input claim; keep that transaction-owned payload
/// out of every ordinary caller value and its enclosing service contexts.
execution: ?Execution = null,
/// Current original-caller permission to close a saved delegation. This never
/// renews read authority for the accepted computation.
closure: ?c.DirectReadDelegation.Closure = null,
/// Saved read-only permission for a distinct executor and one exact cut.
borrow: ?c.DirectReadDelegation.Borrow = null,
/// Per-invocation evidence for an embedding caller. Clear it explicitly before
/// starting a new host action; nested reads must not erase a mutation attempt.
attempt: ?*Attempt = null,

/// Owned request prerequisite. The complete condition, including any original
/// input acquisition, remains in the transaction's immutable BEGIN record.
pub const Execution = struct {
    realm: u64,
    pid: u64,
    principal: u64,
    generation: u64,
    code: u32,
    workload: ?[32]u8,

    pub fn init(value: p.Transaction.Execution) !Execution {
        if (value.input != null) return error.InvalidTransactionExecution;
        try value.validate();
        return .{ .realm = value.realm, .pid = value.pid, .principal = value.principal, .generation = value.generation, .code = value.code, .workload = value.workload };
    }

    pub fn condition(self: Execution) p.Transaction.Execution {
        return .{ .realm = self.realm, .pid = self.pid, .principal = self.principal, .generation = self.generation, .code = self.code, .workload = self.workload, .input = null };
    }
};

/// Owns the parsed response arena. Borrowed fields remain valid until deinit;
/// moving this value transfers its single cleanup obligation. Cleanup takes a
/// reference so deferred error paths never copy the wide protocol result union.
pub const OwnedResponse = struct {
    arena: *std.heap.ArenaAllocator,
    value: w.Response,

    /// Transfer a parser's existing arena without allocating or copying slices.
    pub fn init(parsed: std.json.Parsed(w.Response)) OwnedResponse {
        return .{ .arena = parsed.arena, .value = parsed.value };
    }
    pub fn deinit(self: *const OwnedResponse) void {
        // The owner itself may live in the arena that is about to be released.
        const arena = self.arena;
        const allocator = arena.child_allocator;
        arena.deinit();
        allocator.destroy(arena);
    }
};

test "owned direct response may reside inside its parsed arena" {
    const t = std.testing;
    const arena = try t.allocator.create(std.heap.ArenaAllocator);
    errdefer t.allocator.destroy(arena);
    arena.* = .init(t.allocator);
    errdefer arena.deinit();
    const response = try arena.allocator().create(OwnedResponse);
    response.* = .{ .arena = arena, .value = .{
        .definition = p.Growth.current_definition,
        .context = @splat(1),
        .policy_revision = 1,
        .subject = .{ .principal = 101, .login_role = 101, .role = 101, .credential_epoch = 1, .audience = 100, .context = @splat(1) },
        .result = .initialized,
    } };
    response.deinit();
}

test "owned direct responses unwind retained arenas on a bounded stack" {
    const t = std.testing;
    const count = 32;
    const Worker = struct {
        noinline fn visit(responses: *const [count]OwnedResponse, labels: *const [count][]const u8, closed: *[count]bool, index: usize, stop: usize) !void {
            defer {
                responses[index].deinit();
                closed[index] = true;
            }
            try t.expectEqual(index + 1, responses[index].value.policy_revision);
            try t.expectEqualStrings("retained arena", labels[index]);
            if (index + 1 < count) try visit(responses, labels, closed, index + 1, stop);
            try t.expectEqualStrings("retained arena", labels[index]);
            if (index == stop) return error.ExpectedStop;
        }
        fn run(responses: *const [count]OwnedResponse, labels: *const [count][]const u8, closed: *[count]bool, stop: usize, failure: *?anyerror) void {
            visit(responses, labels, closed, 0, stop) catch |err| {
                failure.* = err;
            };
        }
    };
    const responses = try t.allocator.create([count]OwnedResponse);
    defer t.allocator.destroy(responses);
    // Every failure depth and normal exhaustion must close each original arena
    // exactly once, while outer response fields stay readable through inner calls.
    for (0..count + 1) |stop| {
        var labels: [count][]const u8 = undefined;
        var closed: [count]bool = @splat(false);
        var initialized: usize = 0;
        defer for (0..initialized) |i| if (!closed[i]) responses[i].deinit();
        for (responses, &labels, 0..) |*response, *label, i| {
            const arena = try t.allocator.create(std.heap.ArenaAllocator);
            errdefer t.allocator.destroy(arena);
            arena.* = .init(t.allocator);
            errdefer arena.deinit();
            label.* = try arena.allocator().dupe(u8, "retained arena");
            response.* = OwnedResponse.init(.{ .arena = arena, .value = .{
                .definition = p.Growth.current_definition,
                .context = @splat(1),
                .policy_revision = i + 1,
                .subject = .{ .principal = 101, .login_role = 101, .role = 101, .credential_epoch = 1, .audience = 100, .context = @splat(1) },
                .result = .initialized,
            } });
            initialized += 1;
        }
        var failure: ?anyerror = null;
        // Include the linked catalog test binary's TLS in this bounded stack.
        const thread = try std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, Worker.run, .{ responses, &labels, &closed, stop, &failure });
        thread.join();
        try t.expectEqual(if (stop < count) @as(?anyerror, error.ExpectedStop) else null, failure);
        try t.expect(std.mem.allEqual(bool, &closed, true));
    }
}

pub const Attempt = struct {
    mutation: ?Mutation = null,
    pub const Mutation = struct { action: std.meta.Tag(w.Action), identity: ?p.DataLifecycle.Operation, effect_source: ?p.EffectAdmission.Source = null, table_token: bool = false };
    fn begin(self: *Attempt, request: *const w.Request) void {
        if (!request.transport().mutation) return;
        self.mutation = .{
            .action = std.meta.activeTag(request.action),
            .table_token = request.action == .client_progress and request.action.client_progress == .commit_table,
            .effect_source = if (request.action == .queue and request.action.queue == .admit_effect) request.action.queue.admit_effect.signed.request.command.admit_effect.source else null,
            .identity = switch (request.action) {
                .source => |value| if (value == .declaration) value.declaration.request.binding.identity else null,
                .descriptor => |value| if (value == .declaration) value.declaration.request.binding.identity else null,
                inline .document_data, .document_source, .stream => |value| value.identity(),
                .capture_read => |value| value.identity(),
                .queue => |value| if (value == .admit_effect) null else value.identity(),
                .kv => |value| value.identity(),
                .kv_declaration => |value| value.declaration.binding.identity,
                .document_declaration => |value| value.declaration.ddl.binding.identity,
                // A raced token may select a different original operation. Never
                // label the proposed operation as the accepted recovery identity.
                .client_token => null,
                .stage => |value| value.intent.work.binding().identity,
                inline .admit_saved, .commit_saved => |value| value.binding.identity,
                inline .admit_ddl, .admit_rows, .admit_statement, .operation, .log_admit, .log_operation, .document_tree_admit, .document_tree_operation => |value| value.binding.identity,
                inline .name_assertion, .namespace_operation, .dependency_operation, .resource_operation => |value| value.binding.identity(),
                inline .pin, .retain_history => |value| value.owner,
                .release => |value| value.handle.owner,
                else => null,
            },
        };
    }
    /// A service denial, conflict, malformed response or output allocation
    /// failure can follow acceptance. Only a validated owner outcome settles
    /// domain work; an error code cannot turn this attempt into rejection.
    pub fn failure(self: Attempt, cause: anyerror, native: ?p.ErrorCode) !?p.Diagnostic {
        const mutation = self.mutation orelse return null;
        if (mutation.effect_source) |source| {
            var result = try p.Diagnostic.init("catalog.direct_outcome_unknown", .unavailable, .submit, .unknown, .saved_intent, "Effect admission is uncertain. Preserve the signed admission and committed Queue source. Inspect the original effect_admission key under current rights; the scheduling claim outcome does not settle this admission.");
            result.cause = try p.Diagnostic.Code.init(@errorName(cause));
            const binding = try source.commitment();
            try result.text(.source_key, .caller, &std.fmt.bytesToHex(binding.key, .lower));
            try result.text(.operation, .caller, "effect_admission");
            if (native) |value| try result.text(.native_cause, .authority, @tagName(value));
            try result.action(.inspect_status);
            try result.validate();
            return result;
        }
        var result = try p.Diagnostic.init("catalog.direct_outcome_unknown", .unavailable, .submit, .unknown, if (mutation.identity != null) .saved_intent else .none, if (mutation.identity != null) "The direct operation outcome is unknown. Preserve its original saved binding and inspect that operation under current rights before deciding how to continue." else if (mutation.action == .historical_catalog) "The historical catalog operation outcome is unknown. Preserve the original selection, account and token. Inspect and resume that original acquisition or release; do not choose a newer cut." else if (mutation.action == .branch) "The branch operation outcome is unknown. Preserve the original account, token and complete request. Inspect that token under current source rights, then resume or cancel the original branch preparation." else if (mutation.action == .transaction) "The transaction control outcome is unknown. Preserve the original account, token, statement and commit operation identities. Inspect that transaction under current rights before resuming its original work." else if (mutation.action == .client_token or mutation.table_token) "The client-token binding outcome is unknown. Preserve the original account, token and request fingerprint. Look up that token under current rights and use only its accepted intent reference." else if (mutation.action == .flush) "The physical flush outcome is unknown. Preserve the original object and exclusive acceptance cut. Inspect current storage coverage or repeat that same target under current rights." else "The catalog initialization outcome is unknown. Inspect the catalog under the original connection and current rights before deciding how to continue.");
        result.cause = try p.Diagnostic.Code.init(@errorName(cause));
        if (mutation.identity) |identity| result.identity = .{ .domain = .catalog, .id = .init(identity.operation), .realm = .init(identity.scope.realm), .resource = .init(identity.scope.resource) };
        try result.text(.operation, .caller, @tagName(mutation.action));
        if (native) |value| try result.text(.native_cause, .authority, @tagName(value));
        try result.action(.inspect_status);
        if (cause == error.AccessDenied or cause == error.CatalogDenied) try result.action(.inspect_scope);
        try result.validate();
        return result;
    }
};

test "Stream wait cancellation retains its original consume identity as unknown work" {
    const t = std.testing;
    const fixture = try p.Json.parseFromSlice(struct { request: w.Request, public_key: [32]u8, intent_digest: [32]u8 }, t.allocator, @embedFile("fixtures/direct-stream-wait-v1.json"));
    defer fixture.deinit();
    var attempt: Attempt = .{};
    attempt.begin(&fixture.value.request);
    const identity = fixture.value.request.action.stream.wait.consume.operation;
    try t.expectEqualDeep(identity, attempt.mutation.?.identity.?);
    const diagnostic = (try attempt.failure(error.Canceled, null)).?;
    try t.expectEqual(.unknown, diagnostic.outcome);
    try t.expectEqual(.saved_intent, diagnostic.evidence);
    try t.expectEqual(identity.operation, try diagnostic.identity.?.id.value());
}

test "direct caller attempt evidence survives reads and service rejection" {
    const t = std.testing;
    const fixture = try p.Json.parseFromSlice(struct { request: w.Request, public_key: [32]u8, edge_digest: [32]u8 }, t.allocator, @embedFile("fixtures/direct-dependency-v1.json"));
    defer fixture.deinit();
    var attempt: Attempt = .{};
    try t.expect(try attempt.failure(error.ConnectionRefused, null) == null);
    attempt.begin(&fixture.value.request);
    var read = fixture.value.request;
    read.action.dependency_operation.command = .inspect;
    attempt.begin(&read);
    for ([_]anyerror{ error.AccessDenied, error.Conflict, error.InvalidTableResponse, error.AuthorityTimeout, error.OutOfMemory }) |cause| {
        const diagnostic = (try attempt.failure(cause, null)).?;
        try t.expectEqual(.unknown, diagnostic.outcome);
        try t.expectEqual(.saved_intent, diagnostic.evidence);
        try t.expectEqual(std.math.maxInt(u64), try diagnostic.identity.?.id.value());
        try t.expectEqual(.inspect_status, diagnostic.actions[0].?.kind);
        for (diagnostic.actions) |slot| if (slot) |action| try t.expect(action.kind == .inspect_status or action.kind == .inspect_scope);
    }
    attempt = .{};
    attempt.begin(&read);
    try t.expect(try attempt.failure(error.AccessDenied, null) == null);
    var wire_client = wire.Client.init(t.allocator, t.io, "http://127.0.0.1:1");
    defer wire_client.deinit();
    wire_client.timeout_ms = 100;
    const caller: Self = .{ .allocator = t.allocator, .authority = &wire_client, .service = &wire_client, .connection = fixture.value.request.connection, .key = try p.Ed25519.KeyPair.generateDeterministic(@splat(1)), .attempt = &attempt };
    if (caller.call(fixture.value.request.action)) |response| {
        response.deinit();
        return error.UnexpectedConnection;
    } else |_| {}
    // Credential inspection failed before entering the direct mutation route.
    try t.expect(attempt.mutation == null);
}

test "Queue wait cancellation retains its original claim identity as unknown work" {
    const t = std.testing;
    const fixture = try p.Json.parseFromSlice(struct { request: w.Request, public_key: [32]u8, intent_digest: [32]u8 }, t.allocator, @embedFile("fixtures/direct-queue-wait-v1.json"));
    defer fixture.deinit();
    var attempt: Attempt = .{};
    attempt.begin(&fixture.value.request);
    const identity = fixture.value.request.action.queue.wait.claim.operation;
    try t.expectEqualDeep(identity, attempt.mutation.?.identity.?);
    const diagnostic = (try attempt.failure(error.Canceled, null)).?;
    try t.expectEqual(.unknown, diagnostic.outcome);
    try t.expectEqual(.saved_intent, diagnostic.evidence);
    try t.expectEqual(identity.operation, try diagnostic.identity.?.id.value());
}

pub const validateResponse = @import("DirectTableResponse.zig").validate;
pub const validateResponseRef = @import("DirectTableResponse.zig").validateRef;

test "request execution owns its condition and cannot discard a transaction claim" {
    const t = std.testing;
    const fixture = try p.Json.parseFromSlice(struct { request: w.Request, public_key: [32]u8, edge_digest: [32]u8 }, t.allocator, @embedFile("fixtures/direct-dependency-v1.json"));
    defer fixture.deinit();
    const connection = fixture.value.request.connection;
    const activation: p.Transaction.Execution = .{ .realm = connection.scope.realm, .pid = 7, .principal = connection.principal, .generation = 3, .code = 1, .workload = @as([32]u8, @splat(9)), .input = null };
    var transport = wire.Client.init(t.allocator, t.io, "http://127.0.0.1:1");
    defer transport.deinit();
    const key = try p.Ed25519.KeyPair.generateDeterministic(@splat(1));
    var caller: Self = .{ .allocator = t.allocator, .authority = &transport, .service = &transport, .connection = connection, .key = key, .credential_epoch = 7, .execution = try Execution.init(activation) };
    const request = try caller.signed(.describe, @splat(5));
    try request.proof.verify(key.public_key.toBytes());
    try t.expectEqualDeep(activation, request.execution.?);
    var expected = request.input();
    expected.execution = activation;
    try t.expectEqual(try w.Request.context(expected, t.allocator), request.proof.claim.context);
    // Neither a moved caller nor a later activation may alter the saved request.
    var moved = caller;
    caller.execution = null;
    moved.execution.?.generation += 1;
    const next = try moved.signed(.describe, @splat(5));
    try t.expectEqualDeep(activation, request.execution.?);
    try t.expect(!std.meta.eql(request.proof.claim.context, next.proof.claim.context));
    var changed = request;
    changed.execution = next.execution;
    if (changed.validate(t.allocator)) |_| return error.UnboundRequest else |_| {}
    moved.execution.?.generation = 0;
    try t.expectError(error.InvalidTransactionExecution, moved.signed(.describe, @splat(5)));
    var claimed = activation;
    claimed.input = .{
        .target = .{ .definition = p.Growth.current_definition, .interpretation = fixture.value.request.action.dependency_operation.binding.edge.source, .partition = 0 },
        .operation = .{ .scope = connection.scope, .principal = connection.principal, .operation = 7 },
        .maximum = 1,
        .lease_ms = 1000,
        .predicate = null,
    };
    try claimed.validate();
    try t.expectError(error.InvalidTransactionExecution, Execution.init(claimed));
}

test "observed signing epoch needs no identity round trip and binds the complete request" {
    const t = std.testing;
    const fixture = try p.Json.parseFromSlice(struct { request: w.Request, public_key: [32]u8, edge_digest: [32]u8 }, t.allocator, @embedFile("fixtures/direct-dependency-v1.json"));
    defer fixture.deinit();
    // No server: preparing the claim must not perform an identity request.
    var transport = wire.Client.init(t.allocator, t.io, "http://127.0.0.1:1");
    defer transport.deinit();
    const key = try p.Ed25519.KeyPair.generateDeterministic(@splat(1));
    var caller: Self = .{ .allocator = t.allocator, .authority = &transport, .service = &transport, .connection = fixture.value.request.connection, .key = key, .credential_epoch = 7 };
    const first = try caller.signed(.describe, @splat(5));
    try first.proof.verify(key.public_key.toBytes());
    try t.expectEqual(7, first.proof.claim.credential_epoch);
    try t.expectEqual(caller.connection.principal, first.proof.claim.principal);
    try t.expectEqual(caller.connection.role, first.proof.claim.role);
    caller.credential_epoch = 8;
    const rotated = try caller.signed(.describe, @splat(5));
    try t.expect(!std.meta.eql(first.proof, rotated.proof));
    var changed = first;
    changed.nonce[0] ^= 1;
    if (changed.validate(t.allocator)) |_| return error.UnboundRequest else |_| {}
}
/// Current rights and exact interpretation only. This prepares no mutation or
/// snapshot, and the returned subject does not authorize a later operation.
pub fn require(self: Self, requested: c.DirectCatalog.AccessRequest) !p.Authorization.Verified {
    const response = try self.call(.{ .check = requested });
    defer response.deinit();
    return response.value.subject;
}
/// Resolve an optional SQL schema qualifier without issuing any RPC when the
/// statement leaves its target unqualified.
pub fn resolveSchema(self: Self, schema_name: ?[]const u8, fallback: u64) !u64 {
    const name = schema_name orelse return fallback;
    _ = try c.TableAuthority.Name.init(name);
    var after: ?u64 = null;
    var position: ?p.DataLifecycle.Position = null;
    var pages: u32 = 0;
    while (pages < 128) : (pages += 1) {
        const response = try self.call(.{ .namespaces = .{ .after = after } });
        defer response.deinit();
        const page = response.value.result.namespaces;
        if (position) |expected| if (!std.meta.eql(expected, page.directory_position)) return error.CatalogCursorChanged;
        position = page.directory_position;
        for (page.entries) |entry| if (entry) |found| {
            if (!found.retired and std.mem.eql(u8, found.name.slice(), name)) return found.id;
        };
        after = page.next orelse return error.CatalogSchemaMissing;
    }
    return error.QueryPageBudget;
}
pub fn signed(self: Self, action: w.Action, nonce: [16]u8) !w.Request {
    try self.connection.validate();
    if (self.delegation) |delegation| {
        try delegation.validate(self.allocator);
        if (!std.meta.eql(delegation.binding.connection, self.connection)) return error.InvalidTableDelegation;
        try delegation.allow(action);
    }
    if (self.borrow) |borrow| {
        if (self.delegation == null or self.closure != null) return error.InvalidTableDelegation;
        _ = try borrow.proof(self.delegation.?, self.allocator);
        try borrow.allow(action);
    }
    if (self.closure != null) {
        if (self.delegation == null) return error.InvalidTableDelegation;
        try c.DirectReadDelegation.Closure.allow(action);
    }
    const input: w.Request.Input = .{ .definition = p.Growth.current_definition, .connection = self.connection, .nonce = nonce, .action = action, .delegation = self.delegation, .closure = self.closure, .borrow = self.borrow, .lease = self.lease, .transaction = self.transaction, .execution = if (self.execution) |value| value.condition() else null };
    const authority: wire.AuthorizationClient = .{ .transport = self.authority, .realm = self.connection.scope.realm, .principal = if (self.borrow) |borrow| borrow.binding.executor else if (self.delegation) |delegation| delegation.binding.executor else self.connection.principal, .role = if (self.delegation != null) null else self.connection.role, .key = self.key };
    const context = try w.Request.context(input, self.allocator);
    const known_epoch = self.credential_epoch orelse if (self.delegation == null and self.borrow == null and self.observed_epoch != null) self.observed_epoch.?.* else null;
    const proof = if (known_epoch) |epoch|
        try p.Authorization.Proof.sign(.{ .definition = p.Growth.current_definition, .realm = authority.realm, .principal = authority.principal, .credential_epoch = epoch, .role = authority.role, .audience = self.connection.audience, .context = context }, self.key)
    else
        (try authority.proof(self.connection.audience, context)).signed;
    const request: w.Request = .{ .definition = input.definition, .connection = input.connection, .nonce = input.nonce, .action = input.action, .delegation = input.delegation, .closure = input.closure, .borrow = input.borrow, .lease = input.lease, .transaction = input.transaction, .execution = input.execution, .proof = proof };
    try request.validate(self.allocator);
    return request;
}
/// No retry, resubmission, pin renewal or settlement is implicit. A timeout can
/// leave accepted work; inspect or resume its original binding explicitly.
pub fn call(self: Self, action: w.Action) !OwnedResponse {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    var temporary = self;
    temporary.allocator = arena.allocator();
    var nonce: [16]u8 = undefined;
    try self.authority.http.io.randomSecure(&nonce);
    const request = try temporary.signed(action, nonce);
    // Local signing and request validation have succeeded. Entering the
    // mutating transport is conservative evidence of possible acceptance,
    // including failure before a response can prove what actually happened.
    if (self.attempt) |attempt| attempt.begin(&request);
    var parsed: std.json.Parsed(w.Response) = undefined;
    try self.service.callOwnedInto(w.Response, "/table/v1", &request, .{ .request_bytes = w.max_request_bytes, .response_bytes = w.max_response_bytes }, &parsed);
    const response = OwnedResponse.init(parsed);
    errdefer response.deinit();
    try validateResponseRef(arena.allocator(), &request, &response.value);
    if (self.credential_epoch == null and self.delegation == null and self.borrow == null) {
        if (self.observed_epoch) |slot| slot.* = response.value.subject.credential_epoch;
    }
    return response;
}

/// Explicitly reconcile closure of one original acquisition, including an
/// uncertain pin/release reply. The caller must durably record its decision to
/// close before entry, retain it on error, and never invoke this for live work.
/// At most three signed exchanges occur; no new cut or pin owner is substituted.
/// A delegated client keeps its original grant and authenticates its executor.
pub fn closeOriginalPin(self: Self, object: p.DataLifecycle.Object, owner: p.DataLifecycle.Operation, expected: p.DataLifecycle.Position, known: ?c.storage.TablePartition.SnapshotHandle) !void {
    return self.closeOriginal(object, owner, expected, known, if (self.delegation) |grant| grant.binding.retention else .snapshot, null, null);
}
pub fn closeOriginalCapture(self: Self, interpretation: p.DataLifecycle.Definition, owner: p.DataLifecycle.Operation, expected: p.DataLifecycle.Position, known: ?c.storage.TablePartition.SnapshotHandle) !void {
    try interpretation.validate();
    return self.closeOriginal(interpretation.object, owner, expected, known, .snapshot, interpretation, .current);
}
pub fn closeOriginalHistory(self: Self, object: p.DataLifecycle.Object, owner: p.DataLifecycle.Operation, expected: p.DataLifecycle.Position, known: ?c.storage.TablePartition.SnapshotHandle) !void {
    return self.closeOriginal(object, owner, expected, known, .history, null, null);
}
fn closeOriginal(self: Self, object: p.DataLifecycle.Object, owner: p.DataLifecycle.Operation, expected: p.DataLifecycle.Position, known: ?c.storage.TablePartition.SnapshotHandle, retention: c.storage.TablePartition.Retention, explicit_interpretation: ?p.DataLifecycle.Definition, explicit_selection: ?w.CaptureSelection) !void {
    const selection = if (self.delegation) |grant| grant.binding.selection else explicit_selection orelse .exact;
    const interpretation = if (self.delegation) |grant| grant.binding.interpretation else explicit_interpretation;
    const copying = if (self.delegation) |grant| grant.binding.copied_from != null else false;
    try self.connection.object(object);
    try self.connection.owner(owner);
    try expected.validate();
    if (expected.next_lsn == 0) return error.InvalidTableResponse;
    if (known) |handle| {
        try handle.content.validate();
        if (!std.meta.eql(handle.owner, owner)) return error.InvalidTableResponse;
    }
    const response = try self.call(.{ .pin_status = .{ .object = object, .owner = owner } });
    defer response.deinit();
    const state = response.value.result.pin_state;
    if (state.position.partition != expected.partition) return error.InvalidTableResponse;
    if (known) |handle| {
        if (state.handle == null or !std.meta.eql(handle, state.handle.?)) return error.InvalidTableResponse;
    }
    if (state.released) return;
    var handle = state.handle;
    if (handle == null or known == null) {
        // A delayed original request can no longer match a retired/later
        // monotone frontier. Otherwise create its tombstone by pinning and
        // releasing that exact frontier, so an in-flight retry cannot reopen it.
        if (handle == null and !copying) {
            if (state.retired) return;
            if (selection == .exact and state.position.next_lsn > expected.next_lsn) return;
            if (state.position.next_lsn < expected.next_lsn) return error.InvalidTableResponse;
            if (interpretation) |original| {
                // Definitions advance monotonically. With no accepted pin,
                // a later definition permanently excludes this acquisition,
                // even when its selection allowed a later data frontier.
                if (state.interpretation.revision > original.revision) return;
                if (!std.meta.eql(state.interpretation, original)) return error.InvalidTableResponse;
            }
        }
        // An unknown handle must be recovered through the original acquisition
        // to verify its retained frontier. A matching owner alone is not enough.
        const acquisition: w.Acquisition = .{ .object = object, .owner = owner, .expected = expected, .selection = selection, .interpretation = explicit_interpretation };
        const pinned = self.call(if (retention == .history) .{ .retain_history = acquisition } else .{ .pin = acquisition }) catch |err| {
            // A typed released-pin response proves that no delayed copy can
            // reopen this operation: either its source or destination is closed.
            // Unavailable/ambiguous replies retain the original cleanup intent.
            if (copying and (err == error.Conflict or err == error.Rejected) and self.service.last_rejection == .QueryExpired) return;
            return err;
        };
        defer pinned.deinit();
        if (handle) |observed| if (!std.meta.eql(observed, pinned.value.result.pin)) return error.InvalidTableResponse;
        handle = pinned.value.result.pin;
    }
    const released = try self.call(.{ .release = .{ .object = object, .handle = handle.? } });
    defer released.deinit();
}
