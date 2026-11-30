//! Bounded logical sessions. Registry locks protect identities/admission only;
//! each session has one native-client borrower, independent of its HTTP sockets.
const std = @import("std");
const mem = @import("transit_memory");
const g = @import("root.zig");
const api = g.session_protocol;
const f = g.fuze;
const Self = @This();
allocator: std.mem.Allocator,
io: std.Io,
configuration: *const g.Configuration,
runtimes: []const *g.DatabaseRuntime,
instance: api.Instance,
mutex: std.Io.Mutex = .init,
expiry_changed: std.Io.Condition = .init,
slots: []Slot,
recovery_reserve: mem.Slab,
challenges: [16]?Challenge = @splat(null),
authenticating: std.atomic.Value(u16) = .init(0),
recovery: *g.SessionRecovery,
/// Borrowed for the registry lifetime; diagnostic attempts grant no authority.
observer: ?*g.wire.observability.telemetry.Runtime = null,
pub const Peer = struct { uid: ?u32 = null, loopback: bool = false, tls: bool = false };
const Challenge = struct { id: api.Id, account: usize, database: []const u8, source: ?[]const u8, credential: g.Configuration.Credential, scram: g.Authentication.Scram, started: std.Io.Timestamp };
const Statement = struct { id: api.Id, prepared: *g.Session.Prepared };
const Cursor = struct {
    id: api.Id,
    prepared: *g.Session.Prepared,
    owned: bool,
    read: ?*g.Session.Read,
    arena: std.heap.ArenaAllocator,
    batch_arena: std.heap.ArenaAllocator,
    batch: api.Batch = undefined,
    rows: u64 = 0,
    schema: ?[]const u8 = null,
    schema_hash: [32]u8 = undefined,
    observation_hash: [32]u8 = undefined,
    observation: ?g.results.Observation.Value = null,
    disclosure: g.BatchDisclosure = .{},
};
pub const Slot = struct {
    present: bool = false,
    native: bool = true,
    opening: bool = false,
    // Protected by the session borrower. A validation/session-setting failure
    // must not be presented as an uncertain durable admission.
    acceptance_possible: bool = false,
    id: api.Id = @splat(0),
    account: usize = 0,
    mutex: std.Io.Mutex = .init,
    cancellation: std.atomic.Value(bool) = .init(false),
    active: std.atomic.Value(bool) = .init(false),
    memory: g.query.QueryMemory = undefined,
    reserve: mem.Slab = undefined,
    host: ?*g.Session = null,
    last: std.Io.Timestamp = .{ .nanoseconds = 0 },
    // Protected by Registry.mutex. Independent controls borrow immutable
    // identity, and keep this slot from expiring or being reused until joined.
    controls: u16 = 0,
    statements: [api.max_prepared]?Statement = @splat(null),
    cursor: ?Cursor = null,
    fn clearCursor(self: *Slot) void {
        const cursor = if (self.cursor) |*value| value else return;
        if (cursor.read) |read| self.host.?.closeRead(read);
        if (cursor.owned) self.host.?.destroy(cursor.prepared);
        cursor.batch_arena.deinit();
        cursor.arena.deinit();
        self.cursor = null;
    }
    fn clear(self: *Slot) void {
        self.clearCursor();
        for (&self.statements) |*entry| if (entry.*) |value| {
            self.host.?.destroy(value.prepared);
            entry.* = null;
        };
        if (self.host) |host| host.deinit();
        self.host = null;
        std.debug.assert(self.memory.used == 0);
        self.reserve.reset(true) catch unreachable;
        std.crypto.secureZero(u8, &self.id);
    }
};
pub fn init(allocator: std.mem.Allocator, io: std.Io, configuration: *const g.Configuration, runtimes: []const *g.DatabaseRuntime, instance: api.Instance) !Self {
    const slots = try allocator.alloc(Slot, configuration.limits.connections);
    errdefer allocator.free(slots);
    var initialized: usize = 0;
    errdefer for (slots[0..initialized]) |*slot| slot.reserve.deinit();
    for (slots) |*slot| {
        slot.* = .{ .reserve = try .init(allocator, configuration.limits.session_bytes) };
        initialized += 1;
    }
    var reserve: mem.Slab = try .init(allocator, configuration.limits.session_bytes);
    errdefer reserve.deinit();
    return .{ .allocator = allocator, .io = io, .configuration = configuration, .runtimes = runtimes, .instance = instance, .slots = slots, .recovery_reserve = reserve, .recovery = try g.SessionRecovery.init(allocator, io, configuration, runtimes) };
}
/// The supervisor joins every listener/borrower before releasing the registry.
pub fn deinit(self: *Self) void {
    self.recovery.deinit();
    for (self.slots) |*slot| {
        if (slot.present) slot.clear();
        slot.reserve.deinit();
    }
    for (&self.challenges) |*challenge| if (challenge.*) |*value| value.scram.deinit();
    self.allocator.free(self.slots);
    self.recovery_reserve.deinit();
}
/// Accounted backing remains resident-capacity admission even when no session
/// is open. This excludes DatabaseRuntime/source/authority and listener reserves.
pub fn reservedBytes(self: *const Self) usize {
    var bytes = self.slots.len * @sizeOf(Slot) + self.recovery_reserve.buffer.len + @sizeOf(g.SessionRecovery) + self.recovery.clients.len * @sizeOf(g.wire.Client);
    for (self.slots) |slot| bytes += slot.reserve.buffer.len;
    return bytes;
}
pub fn acquireAuthentication(self: *Self) bool {
    var count = self.authenticating.load(.monotonic);
    while (count < self.configuration.limits.authentications) count = self.authenticating.cmpxchgWeak(count, count + 1, .acquire, .monotonic) orelse return true;
    return false;
}
pub fn releaseAuthentication(self: *Self) void {
    std.debug.assert(self.authenticating.fetchSub(1, .release) > 0);
}
fn locate(self: *Self, id: api.Id) !*Slot {
    for (self.slots) |*slot| if (slot.present and !slot.opening and slot.native and std.crypto.timing_safe.eql(api.Id, slot.id, id)) return slot;
    return error.SqlSessionExpired;
}
/// Returns a locked slot, including for a wire connection. All adapters consume
/// the same total/per-account admission budget and the same DatabaseRuntime.
pub fn create(self: *Self, account: usize, credential: g.Configuration.Credential, database: []const u8, dialect: f.Sql.Dialect, native: bool, deadline: ?g.wire.Deadline) !*Slot {
    if (deadline) |cap| cap.check(self.io) catch return error.GatewayDeadline;
    self.sweep();
    try self.mutex.lock(self.io);
    if (deadline) |cap| cap.check(self.io) catch {
        self.mutex.unlock(self.io);
        return error.GatewayDeadline;
    };
    var count: usize = 0;
    var free: ?*Slot = null;
    for (self.slots) |*slot| {
        if (slot.present and slot.account == account) count += 1;
        if (!slot.present and slot.controls == 0 and free == null and slot.mutex.tryLock()) free = slot;
    }
    if (count >= self.configuration.limits.connections_per_account or free == null) {
        if (free) |slot| slot.mutex.unlock(self.io);
        self.mutex.unlock(self.io);
        return error.GatewayConnectionCapacity;
    }
    const slot = free.?;
    slot.present = true;
    slot.opening = true;
    slot.native = native;
    slot.account = account;
    self.mutex.unlock(self.io);
    errdefer {
        self.mutex.lockUncancelable(self.io);
        slot.present = false;
        self.mutex.unlock(self.io);
        slot.mutex.unlock(self.io);
    }
    try self.io.randomSecure(&slot.id);
    slot.memory = .{ .parent = slot.reserve.allocator(), .limit = self.configuration.limits.session_bytes };
    errdefer slot.reserve.reset(true) catch unreachable;
    slot.cancellation.store(false, .release);
    slot.active.store(false, .release);
    slot.host = try g.Session.initOptions(slot.memory.allocator(), self.io, self.configuration, account, self.runtimes[account], credential, database, dialect, &slot.cancellation, &slot.active, .{ .deadline = deadline });
    slot.host.?.wire.observer = self.observer;
    slot.host.?.native_profile = native;
    slot.last = std.Io.Clock.awake.now(self.io);
    self.mutex.lockUncancelable(self.io);
    slot.opening = false;
    self.expiry_changed.broadcast(self.io);
    self.mutex.unlock(self.io);
    return slot;
}
/// Caller holds the slot lock. Remove the published identity before cleanup so
/// control requests cannot race a freed Session or credential.
pub fn remove(self: *Self, slot: *Slot) void {
    self.mutex.lockUncancelable(self.io);
    slot.present = false;
    self.expiry_changed.broadcast(self.io);
    self.mutex.unlock(self.io);
    slot.clear();
}
pub fn sweep(self: *Self) void {
    const now = std.Io.Clock.awake.now(self.io);
    self.mutex.lockUncancelable(self.io);
    for (&self.challenges) |*entry| if (entry.*) |*challenge| if (challenge.started.durationTo(now).toMilliseconds() >= self.configuration.limits.handshake_ms) {
        challenge.scram.deinit();
        entry.* = null;
        self.releaseAuthentication();
    };
    self.mutex.unlock(self.io);
    for (self.slots) |*slot| {
        self.mutex.lockUncancelable(self.io);
        const expired = slot.present and !slot.opening and slot.native and slot.controls == 0 and
            slot.last.durationTo(now).toMilliseconds() >= self.configuration.limits.session_lease_ms and slot.mutex.tryLock();
        if (expired) slot.present = false;
        self.mutex.unlock(self.io);
        if (!expired) continue;
        defer slot.mutex.unlock(self.io);
        slot.clear();
    }
}
/// Wait for the earliest real lease/challenge deadline. An empty registry has
/// no timer. Busy expired sessions are reconsidered when their borrower joins.
pub fn waitExpiry(self: *Self) !void {
    try self.mutex.lock(self.io);
    defer self.mutex.unlock(self.io);
    var minimum: ?i64 = null;
    const now = std.Io.Clock.awake.now(self.io);
    for (self.challenges) |entry| if (entry) |value| {
        const remaining = @as(i64, self.configuration.limits.handshake_ms) - value.started.durationTo(now).toMilliseconds();
        minimum = @min(minimum orelse std.math.maxInt(i64), @max(0, remaining));
    };
    for (self.slots) |*slot| {
        if (!slot.present or slot.opening or !slot.native or slot.controls != 0) continue;
        const remaining = @as(i64, self.configuration.limits.session_lease_ms) - slot.last.durationTo(now).toMilliseconds();
        if (remaining <= 0) {
            if (!slot.mutex.tryLock()) continue;
            slot.mutex.unlock(self.io);
        }
        minimum = @min(minimum orelse std.math.maxInt(i64), @max(0, remaining));
    }
    if (minimum) |milliseconds| {
        self.expiry_changed.waitTimeout(self.io, &self.mutex, .{ .duration = .{ .raw = .fromMilliseconds(milliseconds), .clock = .awake } }) catch |err| switch (err) {
            error.Timeout => {},
            else => return err,
        };
    } else try self.expiry_changed.wait(self.io, &self.mutex);
}
fn borrowerJoined(self: *Self, slot: *Slot) void {
    slot.mutex.unlock(self.io);
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    self.expiry_changed.broadcast(self.io);
}
fn response(self: *Self, allocator: std.mem.Allocator, result: @FieldType(api.Response, "result")) ![]align(api.ResultFrame.alignment) u8 {
    const bytes = try api.encodeResponse(allocator, api.Response{ .version = 1, .definition = api.native.current_definition, .instance = self.instance, .result = result });
    errdefer allocator.free(bytes);
    if (bytes.len > api.max_message_bytes) return error.SqlMessageTooLarge;
    return bytes;
}
pub fn failure(self: *Self, allocator: std.mem.Allocator, err: anyerror) ![]align(api.ResultFrame.alignment) u8 {
    return self.response(allocator, .{ .err = .{ .code = @errorName(err), .sqlstate = switch (err) {
        error.AuthenticationFailed, error.InvalidAuthentication => "28000".*,
        error.GatewayDenied, error.GatewayDatabaseDenied, error.GatewayCatalogDenied, error.CatalogDenied, error.AccessDenied, error.QueryDenied, error.GatewayCredentialChanged => "42501".*,
        error.GatewayConnectionCapacity, error.SqlSessionBusy, error.OutOfMemory => "53000".*,
        error.GatewayDeadline, error.GatewayWaitCancelled, error.AuthorityTimeout => "57014".*,
        else => "HY000".*,
    }, .message = "SQL request failed; inspect the error code and original operation before retrying", .retry = .never } });
}
/// Encodes while the borrower lock remains held. The returned bytes belong to
/// the request allocator and never borrow a result freed by another connection.
/// `working` is independent reusable control storage: freeing a temporary
/// Session must reclaim it even while request JSON/output remains alive.
pub fn request(self: *Self, allocator: std.mem.Allocator, working: std.mem.Allocator, input: api.Request, peer: Peer, parent: ?g.wire.Deadline) ![]align(api.ResultFrame.alignment) u8 {
    const deadline = g.wire.Deadline.init(self.io, self.configuration.limits.command_ms, parent);
    deadline.check(self.io) catch return error.GatewayDeadline;
    return self.requestWithin(allocator, working, input, peer, deadline);
}
/// Consumes the encoded response. Expiry can suppress late data, but cannot
/// replace an admitted execute's recovery guidance with a generic refusal.
/// A session owner remains locked through expiry cleanup. The bounded error
/// still uses the HTTP owner's original output deadline.
fn finishResponse(self: *Self, allocator: std.mem.Allocator, bytes: []align(api.ResultFrame.alignment) u8, deadline: g.wire.Deadline, recover_original: bool, owner: ?*Slot) ![]align(api.ResultFrame.alignment) u8 {
    deadline.check(self.io) catch {
        allocator.free(bytes);
        if (owner) |slot| slot.clearCursor();
        return self.response(allocator, .{ .err = .{ .code = "GatewayDeadline", .sqlstate = "57014".*, .message = "Request wait ended; inspect the original operation before retrying", .retry = if (recover_original) .control else .never } });
    };
    return bytes;
}
fn requestWithin(self: *Self, allocator: std.mem.Allocator, working: std.mem.Allocator, input: api.Request, peer: Peer, deadline: g.wire.Deadline) ![]align(api.ResultFrame.alignment) u8 {
    try input.validate();
    if (input.action == .hello) return self.finishResponse(allocator, try self.response(allocator, .{ .hello = .{ .encoding = api.encoding, .session_lease_ms = self.configuration.limits.session_lease_ms, .maximum_message = api.max_message_bytes, .maximum_batch = api.max_batch_bytes, .maximum_rows = api.max_rows, .capabilities = &.{ "catalog_reads", "table_ddl", "table_dml", "logical_types", "typed_parameters", "finite_relational", "source_bindings", "captured_queries", "settings", "configuration_reload", "operation_recovery", "table_transactions", "transaction_savepoints", "schema_migrations", "historical_catalog_reads" } } }), deadline, false, null);
    if (!std.mem.eql(u8, &input.instance.?, &self.instance)) return error.SqlInstanceChanged;
    if (input.action == .open) return self.finishResponse(allocator, try self.open(allocator, input.action.open, peer, deadline), deadline, false, null);
    if (input.action == .authenticate) return self.finishResponse(allocator, try self.authenticate(allocator, input.action.authenticate, deadline), deadline, false, null);
    if (input.action == .cancel or input.action == .status or input.action == .operations or (input.action == .@"resume" and input.action.@"resume".kind != .workload)) return self.finishResponse(allocator, try self.control(allocator, working, input, deadline), deadline, false, null);
    try self.mutex.lock(self.io);
    deadline.check(self.io) catch {
        self.mutex.unlock(self.io);
        return error.GatewayDeadline;
    };
    const slot = self.locate(input.session.?) catch |err| {
        self.mutex.unlock(self.io);
        return err;
    };
    if (!slot.mutex.tryLock()) {
        self.mutex.unlock(self.io);
        return error.SqlSessionBusy;
    }
    if (slot.controls == 0 and slot.last.durationTo(std.Io.Clock.awake.now(self.io)).toMilliseconds() >= self.configuration.limits.session_lease_ms) {
        slot.present = false;
        self.mutex.unlock(self.io);
        slot.clear();
        slot.mutex.unlock(self.io);
        return error.SqlSessionExpired;
    }
    slot.last = std.Io.Clock.awake.now(self.io);
    self.mutex.unlock(self.io);
    defer self.borrowerJoined(slot);
    defer {
        self.mutex.lockUncancelable(self.io);
        slot.last = std.Io.Clock.awake.now(self.io);
        self.mutex.unlock(self.io);
    }
    const host = slot.host.?;
    var buffered = false;
    errdefer if (!buffered) slot.clearCursor();
    if (input.action == .close) {
        {
            const scope = host.withDeadline(deadline);
            defer scope.restore();
            try host.begin();
            host.end();
        }
        self.remove(slot);
        return self.finishResponse(allocator, try self.response(allocator, .closed), deadline, false, null);
    }
    const scope = host.withDeadline(deadline);
    defer scope.restore();
    const local_release = (input.action == .close_result or input.action == .release) and (slot.cursor == null or slot.cursor.?.read == null);
    if (!local_release) try host.begin();
    defer if (!local_release) host.end();
    host.sql_diagnostic = null;
    host.execution_diagnostic = null;
    var recover_original = false;
    const result = self.action(allocator, slot, input.action) catch |err| {
        slot.clearCursor();
        const info = host.diagnostic(err);
        const diagnostic = if (host.sql_diagnostic) |value| try value.structured() else host.execution_diagnostic;
        const state = if (host.sql_diagnostic) |value| switch (value.kind) {
            .syntax => "42601".*,
            .unsupported, .grammar_only, .interface => "0A000".*,
            // Compiler location is additional evidence. Preserve a specific
            // owner SQLSTATE (including CHECK/NULL failures) during binding.
            .binding => if (std.mem.eql(u8, &info.state, "XX000")) "22023".* else info.state,
            .limit => "54000".*,
        } else info.state;
        recover_original = input.action == .execute and input.action.execute.token != null and slot.acceptance_possible and err != error.SqlTokenConflict and diagnostic == null;
        return self.finishResponse(allocator, try self.response(allocator, .{ .err = .{ .code = @errorName(err), .sqlstate = state, .message = info.message, .diagnostic = diagnostic, .retry = if (recover_original) .control else .never } }), host.deadline.budget, recover_original, slot);
    };
    recover_original = input.action == .execute and input.action.execute.token != null and slot.acceptance_possible;
    // A complete logical batch already owns its ordinal, contents and disclosure
    // evidence. Request encoding failure must not destroy that retained state;
    // repeating the same ordinal still revalidates current rights in action().
    buffered = result == .batch;
    return self.finishResponse(allocator, try self.response(allocator, result), host.deadline.budget, recover_original, slot);
}
fn opened(self: *Self, allocator: std.mem.Allocator, account: usize, credential: g.Configuration.Credential, database: []const u8, source: ?[]const u8, proof: []const u8, deadline: g.wire.Deadline) ![]align(api.ResultFrame.alignment) u8 {
    const slot = try self.create(account, credential, database, .transit, true, deadline);
    defer self.borrowerJoined(slot);
    errdefer self.remove(slot);
    const scope = slot.host.?.withDeadline(deadline);
    defer scope.restore();
    try slot.host.?.selectSource(source);
    return self.response(allocator, .{ .opened = .{ .session = slot.id, .account = self.configuration.accounts[account].execution.account, .database = slot.host.?.database, .proof = proof } });
}
fn open(self: *Self, allocator: std.mem.Allocator, input: @FieldType(api.Action, "open"), peer: Peer, deadline: g.wire.Deadline) ![]align(api.ResultFrame.alignment) u8 {
    self.sweep();
    if (!self.acquireAuthentication()) return error.GatewayConnectionCapacity;
    var retained = false;
    defer if (!retained) self.releaseAuthentication();
    const index = self.configuration.account(input.account) catch return error.AuthenticationFailed;
    const account = &self.configuration.accounts[index];
    _ = try account.database(input.database);
    const source = if (input.source) |name| (try account.source(name, input.database)).name else null;
    const credential = try g.Session.loadCredential(allocator, self.io, account);
    switch (input.authentication) {
        .peer => {
            if (account.authentication != .peer or peer.uid == null or account.peer_uid != peer.uid) return error.AuthenticationFailed;
            return self.opened(allocator, index, credential, input.database, source, "", deadline);
        },
        .trust => {
            if (account.authentication != .trust or !peer.loopback or peer.uid != null) return error.AuthenticationFailed;
            return self.opened(allocator, index, credential, input.database, source, "", deadline);
        },
        .scram => {
            if (account.authentication != .password or !peer.tls or credential.verifier == null) return error.AuthenticationFailed;
            var random: [18]u8 = undefined;
            try self.io.randomSecure(&random);
            const bound = try api.authenticationBinding(allocator, self.instance, account.name, input.database, input.source);
            var scram = try g.Authentication.Scram.initBound(credential.verifier.?, input.first, random, bound);
            errdefer scram.deinit();
            try self.mutex.lock(self.io);
            defer self.mutex.unlock(self.io);
            const now = std.Io.Clock.awake.now(self.io);
            for (self.challenges[0..self.configuration.limits.authentications]) |*entry| {
                if (entry.*) |*old| if (old.started.durationTo(now).toMilliseconds() >= self.configuration.limits.handshake_ms) {
                    old.scram.deinit();
                    entry.* = null;
                    self.releaseAuthentication();
                };
                if (entry.* != null) continue;
                var id: api.Id = undefined;
                try self.io.randomSecure(&id);
                entry.* = .{ .id = id, .account = index, .database = try databaseName(account, input.database), .source = source, .credential = credential, .scram = scram, .started = now };
                self.expiry_changed.broadcast(self.io);
                retained = true;
                return self.response(allocator, .{ .challenge = .{ .id = id, .message = entry.*.?.scram.challenge() } });
            }
            return error.GatewayConnectionCapacity;
        },
    }
}
fn databaseName(account: *const g.Configuration.Account, name: []const u8) ![]const u8 {
    for (account.databases) |database| if (std.mem.eql(u8, database.name, name)) return database.name;
    return error.GatewayDatabaseDenied;
}
fn authenticate(self: *Self, allocator: std.mem.Allocator, input: @FieldType(api.Action, "authenticate"), deadline: g.wire.Deadline) ![]align(api.ResultFrame.alignment) u8 {
    try self.mutex.lock(self.io);
    const found = for (&self.challenges) |*entry| {
        if (entry.*) |value| if (std.crypto.timing_safe.eql(api.Id, value.id, input.challenge)) {
            entry.* = null;
            self.expiry_changed.broadcast(self.io);
            break value;
        };
    } else {
        self.mutex.unlock(self.io);
        return error.AuthenticationFailed;
    };
    self.mutex.unlock(self.io);
    var challenge = found;
    defer self.releaseAuthentication();
    defer challenge.scram.deinit();
    if (challenge.started.durationTo(std.Io.Clock.awake.now(self.io)).toMilliseconds() >= self.configuration.limits.handshake_ms) return error.AuthenticationFailed;
    const credential = try g.Session.loadCredential(allocator, self.io, &self.configuration.accounts[challenge.account]);
    if (!std.meta.eql(credential, challenge.credential)) return error.AuthenticationFailed;
    const proof = try challenge.scram.finish(input.final);
    return self.opened(allocator, challenge.account, credential, challenge.database, challenge.source, &proof, deadline);
}
fn findStatement(slot: *Slot, id: api.Id) !*Statement {
    for (&slot.statements) |*entry| if (entry.*) |*statement| if (std.mem.eql(u8, &statement.id, &id)) return statement;
    return error.SqlStatementExpired;
}
fn describe(allocator: std.mem.Allocator, host: *g.Session, statement: Statement) !api.Description {
    try host.validate(statement.prepared);
    const parameters = try allocator.alloc([]const u8, statement.prepared.parameters().len);
    for (statement.prepared.parameters(), parameters) |kind, *encoded| encoded.* = try api.Codec.descriptor(allocator, kind);
    const fields = statement.prepared.fields();
    return .{ .statement = statement.id, .schema = if (fields.len == 0) null else try api.Codec.schema(allocator, fields), .parameters = parameters, .mutation = !statement.prepared.readOnly() };
}
fn action(self: *Self, allocator: std.mem.Allocator, slot: *Slot, input: api.Action) !@FieldType(api.Response, "result") {
    if (input == .execute) slot.acceptance_possible = false;
    try slot.host.?.deadline.check(self.io);
    const result = try self.actionWithin(allocator, slot, input);
    try slot.host.?.deadline.check(self.io);
    return result;
}
fn actionWithin(self: *Self, allocator: std.mem.Allocator, slot: *Slot, input: api.Action) !@FieldType(api.Response, "result") {
    const host = slot.host.?;
    switch (input) {
        .touch => return .closed,
        .attach_transaction => |attachment| {
            slot.clearCursor();
            try g.SessionTransaction.attach(host, attachment);
            return .{ .attached = attachment };
        },
        .context => {
            const T = @FieldType(@FieldType(api.Response, "result"), "context");
            var sources: std.ArrayList(std.meta.Elem(@FieldType(T, "sources"))) = .empty;
            for (host.account.sources) |*configured| {
                if (!std.mem.eql(u8, configured.database, host.database)) continue;
                const selected = host.fresh(g.SourceSession.init, .{ host, configured }) catch |err| switch (err) {
                    error.QueryDenied, error.AccessDenied, error.SqlSourceIdentityMismatch => continue,
                    else => return err,
                };
                defer selected.deinit();
                const description = host.fresh(g.SourceSession.describe, .{selected}) catch |err| switch (err) {
                    error.QueryDenied, error.AccessDenied, error.CatalogDenied, error.SqlSourceIdentityMismatch => continue,
                    else => return err,
                };
                try sources.append(allocator, description);
            }
            return .{ .context = .{ .account = host.account.execution.account, .database = host.database, .source = host.sourceName(), .transaction = host.transaction.handle, .sources = sources.items } };
        },
        .close => unreachable,
        .reset => {
            slot.clearCursor();
            for (&slot.statements) |*entry| if (entry.*) |value| {
                host.destroy(value.prepared);
                entry.* = null;
            };
            try host.reset();
            return .closed;
        },
        .prepare => |value| {
            const entry = for (slot.statements[0..@min(api.max_prepared, self.configuration.limits.prepared_statements)]) |*candidate| {
                if (candidate.* == null) break candidate;
            } else return error.SqlPreparedCapacity;
            var id: api.Id = undefined;
            try self.io.randomSecure(&id);
            // Do not engage the optional slot until preparation succeeds. Zig's
            // result-location initialization can otherwise leave its tag set
            // around an undefined pointer when preparation returns an error.
            const prepared = try host.prepare(value.sql);
            entry.* = .{ .id = id, .prepared = prepared };
            errdefer {
                host.destroy(entry.*.?.prepared);
                entry.* = null;
            }
            return .{ .described = try describe(allocator, host, entry.*.?) };
        },
        .describe => |id| return .{ .described = try describe(allocator, host, (try findStatement(slot, id)).*) },
        .release => |id| {
            const statement = try findStatement(slot, id);
            if (slot.cursor) |cursor| if (cursor.prepared == statement.prepared) return error.SqlResultActive;
            host.destroy(statement.prepared);
            for (&slot.statements) |*entry| if (entry.*) |value| if (std.mem.eql(u8, &value.id, &id)) {
                entry.* = null;
                break;
            };
            return .closed;
        },
        .execute => |value| return self.execute(allocator, slot, value),
        .@"resume" => |value| {
            if (slot.cursor != null) return error.SqlResultActive;
            if (host.transaction.handle != null) return error.SqlTransactionActive;
            if (value.kind != .workload or !std.mem.eql(u8, &value.account, &host.account.execution.account)) return error.GatewayDenied;
            const reference = try host.fresh(operationReference, .{ host, value.id });
            if (reference.kind != .workload) return error.InvalidSqlOperationReference;
            try host.fresh(selectOperation, .{ host, reference });
            host.operation = value.id;
            return .{ .operation = try host.runtime.resumeWorkload(host.allocator, &host.observer, &host.table, host.namespace, value.id, host.deadline) };
        },
        .result => |value| {
            if (slot.cursor != null) return error.SqlResultActive;
            if ((value.kind != .captured and value.kind != .workload) or !std.mem.eql(u8, &value.account, &host.account.execution.account)) return error.GatewayDenied;
            const prepared = try host.allocator.create(g.Session.Prepared);
            var owned = true;
            errdefer if (owned) host.allocator.destroy(prepared);
            if (value.kind == .workload) {
                prepared.* = try prepareWorkloadResult(host, value.id);
            } else prepared.* = try g.StatementOperations.prepareResult(host, .{ .id = value.id, .kind = .captured, .nonce = @splat(0) });
            errdefer if (owned) switch (prepared.*) {
                .workload => |*body| body.deinit(),
                .captured => |*body| body.deinit(),
                else => unreachable,
            };
            var id: api.Id = undefined;
            try self.io.randomSecure(&id);
            host.fresh_prepared = prepared;
            defer host.fresh_prepared = null;
            const read = try host.openRead(prepared, &.{});
            read.validated_open = true;
            slot.cursor = .{ .id = id, .prepared = prepared, .owned = true, .read = read, .arena = .init(slot.memory.allocator()), .batch_arena = .init(slot.memory.allocator()) };
            owned = false;
            return .{ .batch = try self.batch(slot, 0) };
        },
        .fetch => |value| {
            const cursor = if (slot.cursor) |*current| current else return error.SqlResultIncomplete;
            if (!std.mem.eql(u8, &cursor.id, &value.cursor)) return error.SqlResultIncomplete;
            if (value.batch == cursor.batch.ordinal) {
                try cursor.disclosure.validate(host, cursor.prepared);
                return .{ .batch = cursor.batch };
            }
            if (cursor.batch.completion != null or value.batch != cursor.batch.ordinal + 1) return error.InvalidSqlCursor;
            return .{ .batch = try self.batch(slot, value.batch) };
        },
        .close_result => |id| {
            if (slot.cursor) |cursor| {
                if (!std.mem.eql(u8, &cursor.id, &id)) return error.SqlResultIncomplete;
                slot.clearCursor();
            }
            return .closed;
        },
        .assist => |value| {
            const assistance_request: g.query.Assistance.Request = .{ .sql = value.text, .cursor = std.math.cast(u16, value.cursor) orelse return error.InvalidSqlCursor, .generation = 0, .mode = .console };
            const result = result: {
                if (host.config.settings != null) {
                    if (try g.query.SettingsAssistance.complete(allocator, try @import("SessionSettings.zig").client(host), assistance_request, host.source == null)) |settings| break :result settings;
                }
                if (host.source) |source| break :result try source.assist(allocator, assistance_request);
                break :result try g.query.DirectTableAssistance.complete(allocator, host.table, host.namespace, assistance_request);
            };
            const T = @FieldType(@FieldType(api.Response, "result"), "assistance");
            const items = try allocator.alloc(std.meta.Elem(@FieldType(T, "items")), result.items.len);
            for (result.items, items) |item, *out| out.* = .{ .text = item.text, .kind = switch (item.kind) {
                inline else => |kind| @field(@FieldType(std.meta.Elem(@FieldType(T, "items")), "kind"), @tagName(kind)),
            }, .detail = item.detail };
            return .{ .assistance = .{ .coverage = @fromBackingInt(@intCast(@backingInt(result.coverage))), .status = @fromBackingInt(@intCast(@backingInt(result.status))), .profile = @fromBackingInt(@intCast(@backingInt(result.profile))), .resource = result.resource, .contract = result.contract, .resource_revision = result.resource_revision, .policy_revision = result.policy_revision, .range = result.range, .items = items } };
        },
        .migrate => |value| {
            if (slot.cursor != null) return error.SqlResultActive;
            if (host.transaction.active()) return error.SqlTransactionActive;
            const ns_response = try host.table.call(.{ .namespace = host.namespace });
            defer ns_response.deinit();
            const schema_name = if (ns_response.value.result.namespace) |ns|
                try allocator.dupe(u8, ns.name.slice())
            else
                "public";
            const context: g.MigrationRunner.Context = .{
                .session = host,
                .account_id = host.account.execution.account,
                .account_name = host.account.name,
                .database = host.database,
                .schema = schema_name,
                .namespace = host.namespace,
                .dialect = host.dialect,
            };
            const report = try g.MigrationRunner.execute(
                allocator,
                host.runtime,
                &host.observer,
                &host.table,
                context,
                value,
                host.deadline,
            );
            return .{ .migration = report };
        },
        else => return error.InvalidSqlAction,
    }
}
fn execute(self: *Self, allocator: std.mem.Allocator, slot: *Slot, input: @FieldType(api.Action, "execute")) !@FieldType(api.Response, "result") {
    const host = slot.host.?;
    if (slot.cursor != null) return error.SqlResultActive;
    const digest = if (input.token != null) try api.fingerprint(allocator, self.instance, host.account.execution.account, host.database, host.sourceName(), input) else null;
    if (input.token) |token| {
        // A reused token may already have accepted work even when observation
        // fails. A successful absence check precedes all new preparation.
        slot.acceptance_possible = true;
        if (try host.fresh(g.ConfigurationOperations.find, .{ host, token, digest })) |item| {
            const result = try operationStatus(host, item);
            if (item.kind == .transaction) try g.SessionTransaction.adopt(host, result);
            return .{ .operation = result };
        }
        slot.acceptance_possible = false;
    }
    const prepared = if (input.statement) |id| (try findStatement(slot, id)).prepared else try host.prepare(input.sql.?);
    var owned = input.statement == null;
    defer if (owned) host.destroy(prepared);
    var arena: std.heap.ArenaAllocator = .init(slot.memory.allocator());
    var retained = false;
    defer if (!retained) arena.deinit();
    const a = arena.allocator();
    if (input.parameters.len != prepared.parameters().len) return error.WireParameterCountMismatch;
    const values = try a.alloc(?f.Types.Values.Atom, input.parameters.len);
    for (input.parameters, prepared.parameters(), values) |encoded, kind, *value| {
        var decoded = try api.Codec.decodeParameter(a, encoded);
        defer decoded.deinit();
        if (!try decoded.field.type.eql(kind)) return error.SqlParameterTypeMismatch;
        value.* = switch (decoded.cell) {
            .null => null,
            .value => |cell| if (cell == .atom) try f.Types.Values.cloneAtom(a, cell.atom) else return error.SqlParameterTypeMismatch,
            else => return error.SqlParameterTypeMismatch,
        };
    }
    if (!(owned and prepared.* == .native and prepared.mutation() and host.transaction.handle == null)) {
        try host.bind(prepared, values);
    }
    try g.SessionTransaction.require(host, prepared);
    if (prepared.empty()) {
        try host.validate(prepared);
        return .{ .completion = .{ .kind = .empty, .outcome = .unchanged, .counts = null, .operation = null, .pending_restart = false, .diagnostic = null } };
    }
    if (input.captured and prepared.* == .source) {
        slot.acceptance_possible = true;
        const token = input.token orelse return error.SqlAdmissionTokenRequired;
        return .{ .operation = switch (prepared.source) {
            .workspace => try g.CapturedOperations.admit(host, &prepared.source, values, token, digest.?),
            .kv_prefix => |*kv| try g.RegisteredCapture.admit(host, .{ .kv_prefix = kv }, values, token, digest.?),
            .document_revision => |*revision| try g.RegisteredCapture.admit(host, .{ .document_revision = revision }, values, token, digest.?),
        } };
    }
    if (input.captured and prepared.* == .native and !prepared.mutation()) {
        if ((prepared.native.plan != .select and prepared.native.plan != .document_select and prepared.native.plan != .relational) or host.transaction.active()) return error.CapturedSourceRequired;
        slot.acceptance_possible = true;
        return .{ .operation = try g.RegisteredCapture.admit(host, .{ .native = &prepared.native }, values, input.token orelse return error.SqlAdmissionTokenRequired, digest.?) };
    }
    if (prepared.* == .settings and prepared.settings.plan.statement == .reload) {
        slot.acceptance_possible = true;
        return .{ .operation = try g.ConfigurationOperations.admit(host, input.token orelse return error.SqlAdmissionTokenRequired, digest.?) };
    }
    if (prepared.* == .catalog_view) {
        slot.acceptance_possible = true;
        return .{ .operation = try g.ViewOperations.admit(host, &prepared.catalog_view, input.token orelse return error.SqlAdmissionTokenRequired, digest.?) };
    }
    if (prepared.* == .connector) {
        slot.acceptance_possible = true;
        return .{ .operation = try g.SourceOperations.admit(host, &prepared.connector, input.token orelse return error.SqlAdmissionTokenRequired, digest.?) };
    }
    if (prepared.* == .managed) {
        slot.acceptance_possible = true;
        return .{ .operation = try g.StatementOperations.admit(host, prepared, values, input.token orelse return error.SqlAdmissionTokenRequired, digest.?, &slot.acceptance_possible) };
    }
    if (prepared.mutation()) {
        if (prepared.* == .transaction or host.transaction.handle != null) {
            const token = input.token orelse return error.SqlAdmissionTokenRequired;
            slot.acceptance_possible = true;
            return .{ .operation = try g.SessionTransaction.submit(host, prepared, values, token, digest.?) };
        }
        if (prepared.* == .native) {
            const token = input.token orelse return error.SqlAdmissionTokenRequired;
            return .{ .operation = try g.StatementOperations.admit(host, prepared, values, token, digest.?, &slot.acceptance_possible) };
        }
        const result = try host.write(prepared, values);
        try host.validate(prepared);
        return .{ .completion = result };
    }
    var id: api.Id = undefined;
    try self.io.randomSecure(&id);
    // Finish every fallible acquisition before publishing the cursor. Struct
    // result-location semantics may initialize destination fields before a
    // later `try` fails; request cleanup must never see such a partial owner.
    if (owned) host.fresh_prepared = prepared;
    defer host.fresh_prepared = null;
    const read = try host.openRead(prepared, values);
    read.validated_open = true;
    slot.cursor = .{ .id = id, .prepared = prepared, .owned = owned, .read = read, .arena = arena, .batch_arena = .init(slot.memory.allocator()) };
    retained = true;
    owned = false;
    return .{ .batch = try self.batch(slot, 0) };
}
fn batch(self: *Self, slot: *Slot, ordinal: u64) !api.Batch {
    const cursor = &slot.cursor.?;
    _ = cursor.batch_arena.reset(.free_all);
    const allocator = cursor.batch_arena.allocator();
    const host = slot.host.?;
    if (ordinal > 0) {
        try host.validate(cursor.prepared);
        cursor.read.?.validated_open = true;
    }
    const fields = cursor.prepared.fields();
    const result = try cursor.read.?.nextBatch(@min(api.max_rows, g.ReadBatch.max_rows));
    var rows: [api.max_rows]g.results.Row = undefined;
    for (result.rows[0..result.len], rows[0..result.len]) |source, *row| row.* = source.?;
    const columns = try api.ResultColumns.encode(host.allocator, allocator, fields, .fromRows(rows[0..result.len]));
    cursor.rows = try std.math.add(u64, cursor.rows, result.len);
    const observation = try cursor.read.?.observation(allocator);
    const observation_hash = try g.results.Observation.fingerprint(allocator, observation);
    if (cursor.observation != null) {
        if (!std.mem.eql(u8, &cursor.observation_hash, &observation_hash)) return error.ResultIdentityChanged;
    } else {
        const retained = cursor.arena.allocator();
        cursor.observation = try cursor.read.?.observation(retained);
        cursor.observation_hash = observation_hash;
        const schema: f.Types.Type = .{ .structure = fields };
        var buffer: [f.Types.max_encoding_bytes]u8 = undefined;
        cursor.schema = try retained.dupe(u8, try schema.encode(&buffer));
        cursor.schema_hash = try schema.fingerprint();
    }
    cursor.batch = .{ .instance = self.instance, .cursor = cursor.id, .ordinal = ordinal, .schema = cursor.schema_hash, .observation = cursor.observation_hash, .description = if (ordinal == 0) .{ .schema = cursor.schema.?, .observation = cursor.observation.? } else null, .rows = result.len, .columns = columns, .completion = if (result.complete) try cursor.read.?.completion(cursor.rows) else null };
    cursor.disclosure = cursor.read.?.disclosure;
    // A repeat of the terminal revision batch must still validate its original
    // signed pin. Closing this cursor (or expiring its session) releases it.
    if (result.complete and cursor.disclosure.document_revision == null and cursor.disclosure.kv_prefix == null) {
        host.closeRead(cursor.read.?);
        cursor.read = null;
    }
    return cursor.batch;
}
/// Controls use a separately owned transport, even while the session's read or
/// admission request is stalled. Authentication is checked afresh before any
/// atomic cancellation or protected operation observation.
fn control(self: *Self, allocator: std.mem.Allocator, working: std.mem.Allocator, input: api.Request, deadline: g.wire.Deadline) ![]align(api.ResultFrame.alignment) u8 {
    try self.mutex.lock(self.io);
    deadline.check(self.io) catch {
        self.mutex.unlock(self.io);
        return error.GatewayDeadline;
    };
    const slot = self.locate(input.session.?) catch |err| {
        self.mutex.unlock(self.io);
        return err;
    };
    if (slot.controls == 0 and !slot.active.load(.acquire) and
        slot.last.durationTo(std.Io.Clock.awake.now(self.io)).toMilliseconds() >= self.configuration.limits.session_lease_ms)
    {
        self.mutex.unlock(self.io);
        return error.SqlSessionExpired;
    }
    const account = slot.account;
    const credential = if (slot.host) |host| host.credential else {
        self.mutex.unlock(self.io);
        return error.SqlSessionBusy;
    };
    const database = slot.host.?.database;
    const source_name = slot.host.?.sourceName();
    slot.controls += 1;
    self.mutex.unlock(self.io);
    defer {
        self.mutex.lockUncancelable(self.io);
        slot.last = std.Io.Clock.awake.now(self.io);
        slot.controls -= 1;
        self.expiry_changed.broadcast(self.io);
        self.mutex.unlock(self.io);
    }
    var cancelled: std.atomic.Value(bool) = .init(false);
    var active: std.atomic.Value(bool) = .init(false);
    var budget: g.query.QueryMemory = .{ .parent = working, .limit = self.configuration.limits.session_bytes };
    const host = try g.Session.initOptions(budget.allocator(), self.io, self.configuration, account, self.runtimes[account], credential, database, .transit, &cancelled, &active, .{ .capture_settings = false, .deadline = deadline });
    defer host.deinit();
    const scope = host.withDeadline(deadline);
    defer scope.restore();
    try host.selectSource(source_name);
    try host.begin();
    defer host.end();
    const runtime = host.runtime;
    if (input.action == .operations) {
        const page = try host.fresh(operationPage, .{ host, input.action.operations.after });
        var entries: std.ArrayList(api.Operation) = .empty;
        for (page.entries) |entry| if (entry) |item| {
            host.fresh(selectOperation, .{ host, item }) catch |err| switch (err) {
                error.GatewayDatabaseDenied, error.CatalogDenied, error.GatewayDenied, error.QueryDenied, error.SqlOperationBindingChanged => continue,
                else => return err,
            };
            try entries.append(allocator, try operationStatus(host, item));
        };
        return self.response(allocator, .{ .operations = .{ .entries = entries.items, .next = page.next } });
    }
    const target: api.Target = switch (input.action) {
        .cancel => |value| value,
        .status => |value| value,
        .@"resume" => |value| .{ .operation = value },
        else => unreachable,
    };
    if (target == .query) {
        if (input.action != .cancel) return error.InvalidSqlAction;
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        const current = try self.locate(input.session.?);
        // The all-zero query handle explicitly means the current request in
        // this authenticated session, including execution before its first reply.
        const zero = std.mem.allEqual(u8, &target.query, 0);
        if (!current.mutex.tryLock()) {
            if (!zero) return error.SqlSessionBusy;
            current.cancellation.store(true, .release);
        } else {
            defer current.mutex.unlock(self.io);
            if (!zero and (current.cursor == null or !std.mem.eql(u8, &current.cursor.?.id, &target.query))) return error.SqlResultIncomplete;
            // Cleanup can perform native reads; release the registry lock first.
            self.mutex.unlock(self.io);
            current.clearCursor();
            self.mutex.lockUncancelable(self.io);
        }
        return self.response(allocator, .closed);
    }
    const reference: g.SessionOperations.Reference = switch (target) {
        .operation => |value| blk: {
            if (!std.mem.eql(u8, &value.account, &host.account.execution.account)) return error.GatewayDenied;
            const ref = try host.fresh(operationReference, .{ host, value.id });
            if (!std.mem.eql(u8, @tagName(value.kind), @tagName(ref.kind))) return error.InvalidSqlOperationReference;
            break :blk ref;
        },
        .token => |token| (try host.fresh(g.ConfigurationOperations.find, .{ host, token, @as(?[32]u8, null) })) orelse return error.MissingGatewayOperation,
        .query => unreachable,
    };
    try host.fresh(selectOperation, .{ host, reference });
    if (input.action == .status) return self.response(allocator, .{ .operation = try g.StatementOperations.status(host, reference) });
    if (input.action == .@"resume") return self.response(allocator, .{ .operation = try g.StatementOperations.resumeOperation(host, reference) });
    switch (reference.kind) {
        .dataflow => return error.ManagedControlCancellationUnsupported,
        .configuration => return error.ConfigurationCancellationUnsupported,
        .captured => return self.response(allocator, .{ .operation = try g.CapturedOperations.cancel(host, reference.id) }),
        .catalog_view => return self.response(allocator, .{ .operation = try g.ViewOperations.cancel(host, reference.id) }),
        .connector => return self.response(allocator, .{ .operation = try g.SourceOperations.cancel(host, reference.id) }),
        .table, .transaction, .workload => {
            _ = try operationStatus(host, reference);
            try host.fresh(g.DatabaseRuntime.cancel, .{ runtime, &host.observer, reference.id });
        },
    }
    return self.response(allocator, .{ .operation = try operationStatus(host, reference) });
}
fn selectWorkloadDatabase(host: *g.Session, reference: g.catalog.DirectWorkloadIntent.Reference) !void {
    if (!g.database.WorkloadOperations.supported(reference)) return error.UnsupportedSqlWorkload;
    const connection = reference.connection;
    const database = for (host.account.databases) |candidate| {
        const b = candidate.binding;
        if (b.resource == connection.scope.resource and b.catalog == connection.scope.catalog and b.owner == connection.audience and b.namespace == reference.namespace and b.role == connection.role) break candidate.name;
    } else for (host.account.databases) |candidate| {
        const b = candidate.binding;
        if (b.resource == connection.scope.resource and b.catalog == connection.scope.catalog and b.owner == connection.audience and b.role == connection.role) break candidate.name;
    } else return error.GatewayDatabaseDenied;
    if (!std.mem.eql(u8, host.database, database) or host.source != null) {
        try host.selectDatabase(database);
    }
    if (!std.meta.eql(reference.connection, host.table.connection) or reference.namespace == 0) return error.SqlOperationBindingChanged;
}
fn lookupWorkloadReference(host: *g.Session, id: u64) !g.catalog.DirectWorkloadIntent.Reference {
    var reader = try host.observer.source();
    const state = try reader.operation(id);
    if (state.receipt.binding.intent != .workload) return error.InvalidSqlOperationReference;
    return state.receipt.binding.intent.workload;
}
fn prepareWorkloadResult(host: *g.Session, id: u64) !g.Session.Prepared {
    if (host.takeRetainedWorkload(id)) |retained_value| {
        var retained = retained_value;
        errdefer retained.deinit();
        try selectWorkloadDatabase(host, retained.reference);
        return .{ .workload = try g.database.WorkloadRead.Prepared.initOwned(host.table, retained.reference, retained.intent) };
    }
    const reference = try host.fresh(lookupWorkloadReference, .{ host, id });
    try selectWorkloadDatabase(host, reference);
    return .{ .workload = try g.database.WorkloadRead.Prepared.init(host.table, reference) };
}
fn selectOperation(host: *g.Session, ref: g.SessionOperations.Reference) !void {
    var reader = try host.observer.source();
    const binding: g.DatabaseAccount.Binding = if (ref.kind.database()) blk: {
        const item = try host.runtime.execution.operation(&reader, ref.id);
        break :blk for (host.account.databases) |database| {
            const candidate = database.binding;
            if (candidate.resource == item.resource and candidate.catalog == item.catalog and candidate.owner == item.owner and candidate.namespace == item.namespace and candidate.role == item.selectedRole()) break candidate;
        } else for (host.account.databases) |database| {
            const candidate = database.binding;
            if (candidate.resource == item.resource and candidate.catalog == item.catalog and candidate.owner == item.owner and candidate.role == item.selectedRole()) break candidate;
        } else return error.GatewayDatabaseDenied;
    } else blk: {
        const ext = (try g.SessionOperations.external(host.runtime.execution, &reader, ref.id)).binding();
        break :blk for (host.account.databases) |database| {
            if (std.meta.eql(database.binding, ext)) break database.binding;
        } else for (host.account.databases) |database| {
            if (g.DatabaseAccount.sameCatalog(database.binding, ext)) break database.binding;
        } else return error.GatewayDatabaseDenied;
    };
    const database = for (host.account.databases) |database| {
        if (std.meta.eql(database.binding, binding)) break database.name;
    } else return error.GatewayDatabaseDenied;
    if (!std.mem.eql(u8, host.database, database) or host.source != null) {
        try host.selectDatabase(database);
    }
    if (ref.kind == .captured) try g.CapturedOperations.select(host, ref.id);
}
fn operationReference(host: *g.Session, id: u64) !g.SessionOperations.Reference {
    var source = try host.observer.source();
    return g.SessionOperations.reference(host.runtime.execution, &source, id);
}
fn operationPage(host: *g.Session, after: u64) !g.SessionOperations.Page {
    var source = try host.observer.source();
    return g.SessionOperations.list(host.runtime.execution, &source, after, false);
}
fn operationStatus(host: *g.Session, ref: g.SessionOperations.Reference) !api.Operation {
    return g.StatementOperations.status(host, ref);
}
/// One bounded discovery/recovery turn; false means the worker can park or
/// back off for unresolved work. No idle upstream request is made.
pub fn recover(self: *Self) !bool {
    return self.recovery.step(self);
}

const reserve_configuration: g.Configuration = .{
    .version = 1,
    .definition = g.session_protocol.native.current_definition,
    .native_url = "http://127.0.0.1:1",
    .certificate_file = "unused",
    .certificate_key_file = "unused",
    .activation_directory = "unused",
    .spill_directory = "unused",
    .accounts = &.{},
    .limits = .{ .connections = 2, .connections_per_account = 2, .authentications = 1, .frame_bytes = 8192, .cycle_bytes = 8192, .session_bytes = 8192 },
};
fn reserveFailures(allocator: std.mem.Allocator) !void {
    var registry = try init(allocator, std.testing.io, &reserve_configuration, &.{}, @splat(1));
    defer registry.deinit();
}
test "registry reserve admission rolls back every partial initialization" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, reserveFailures, .{});
}
test "expired request and authentication budgets do not borrow slots and the registry remains reusable" {
    const t = std.testing;
    var registry = try init(t.allocator, t.io, &reserve_configuration, &.{}, @splat(1));
    defer registry.deinit();
    const expired = g.wire.Deadline.init(t.io, 0, null);
    // Deliberately absent account/runtime: an expired admission must return
    // before looking up either or reserving a foreground session.
    try t.expectError(error.GatewayDeadline, registry.create(0, undefined, "data", .transit, true, expired));
    const hello: api.Request = .{ .version = 1, .definition = api.native.current_definition, .action = .hello };
    try t.expectError(error.GatewayDeadline, registry.request(t.allocator, t.allocator, hello, .{}, expired));
    for (registry.slots) |slot| try t.expect(!slot.present);
    var host: g.Session = undefined;
    host.deadline = .{ .budget = expired };
    var expired_slot: Slot = undefined;
    expired_slot.host = &host;
    expired_slot.acceptance_possible = true; // A prior command's observation.
    try t.expectError(error.GatewayDeadline, registry.action(t.allocator, &expired_slot, .{ .execute = .{ .sql = "SELECT 1" } }));
    try t.expect(!expired_slot.acceptance_possible);
    const bytes = try registry.request(t.allocator, t.allocator, hello, .{}, null);
    defer t.allocator.free(bytes);
    try t.expect(bytes.len != 0);
}
test "expiry after response encoding preserves original recovery and frees late output" {
    const t = std.testing;
    var registry = try init(t.allocator, t.io, &reserve_configuration, &.{}, @splat(1));
    defer registry.deinit();
    const expired = g.wire.Deadline.init(t.io, 0, null);
    for ([_]bool{ false, true }) |recover_original| {
        var expired_slot: Slot = undefined;
        var cursor: Cursor = undefined;
        cursor.read = null;
        cursor.owned = false;
        cursor.arena = .init(t.allocator);
        cursor.batch_arena = .init(t.allocator);
        _ = try cursor.arena.allocator().alloc(u8, 37);
        _ = try cursor.batch_arena.allocator().alloc(u8, 53);
        expired_slot.cursor = cursor;
        defer expired_slot.clearCursor();
        const encoded = try registry.response(t.allocator, .closed);
        const bytes = try registry.finishResponse(t.allocator, encoded, expired, recover_original, &expired_slot);
        defer t.allocator.free(bytes);
        try t.expect(expired_slot.cursor == null);
        var decoded = try api.parse(api.Response, t.allocator, bytes);
        defer decoded.deinit();
        try t.expectEqualStrings("GatewayDeadline", decoded.value.result.err.code);
        try t.expectEqualStrings("57014", &decoded.value.result.err.sqlstate);
        const expected: @FieldType(api.Error, "retry") = if (recover_original) .control else .never;
        try t.expectEqual(expected, decoded.value.result.err.retry);
    }
    // Failure to allocate the diagnostic must still release the original bytes.
    const late = try registry.response(t.allocator, .closed);
    var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, registry.finishResponse(failing.allocator(), late, expired, true, null));
}
test "session slot reserves and recovery capacity remain independent across reassignment" {
    const t = std.testing;
    var probe: mem.AllocationProbe = .{ .parent = t.allocator };
    var registry = try init(probe.allocator(), t.io, &reserve_configuration, &.{}, @splat(1));
    defer registry.deinit();
    try t.expectEqual(registry.reservedBytes(), probe.live_bytes);
    const retained_allocator = registry.slots[0].reserve.allocator();
    const retained = try retained_allocator.dupe(u8, "independent cursor storage");
    defer retained_allocator.free(retained);
    probe.begin(true);
    for (0..100) |_| {
        const reserve = &registry.slots[1].reserve;
        const a = reserve.allocator();
        const bytes = try a.alloc(u8, reserve.buffer.len - mem.Slab.granule);
        @memset(bytes, 0xa5);
        try t.expectError(error.OutOfMemory, a.alloc(u8, 1));
        const recovery_allocator = registry.recovery_reserve.allocator();
        const admitted = try recovery_allocator.dupe(u8, "recovery continues");
        recovery_allocator.free(admitted);
        a.free(bytes);
        try reserve.reset(true);
        try t.expect(std.mem.allEqual(u8, reserve.buffer[mem.Slab.granule..], 0));
        try t.expectEqualStrings("independent cursor storage", retained);
    }
    try probe.verify();
}
