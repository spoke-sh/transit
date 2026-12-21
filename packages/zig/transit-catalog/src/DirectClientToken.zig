//! Database-owned immutable client-token bindings. A binding selects saved
//! work; its catalog position is not the data operation's completion position.
const std = @import("std");
const c = @import("root.zig");
const p = c.protocol;

pub const Key = struct {
    definition: p.Growth.Definition,
    connection: c.DirectTableProtocol.Connection,
    account: [32]u8,
    token: [16]u8,

    pub fn scope(self: Key) c.DirectRecord.Scope {
        return .{ .definition = self.definition, .connection = self.connection, .account = self.account };
    }

    pub fn validate(self: Key) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.connection.validate();
        if (std.mem.allEqual(u8, &self.account, 0)) return error.InvalidClientToken;
    }
    /// Roles, credentials, target names and proposed operations cannot create
    /// another identity for the same principal/account/token in this catalog.
    pub fn digest(self: Key) ![32]u8 {
        try self.validate();
        var hash = std.crypto.hash.sha2.Sha256.init(.{});
        hash.update("transit.catalog.client-token.v1\x00");
        var bytes: [8]u8 = undefined;
        inline for (.{ self.connection.scope.realm, self.connection.scope.resource, self.connection.scope.catalog, self.connection.principal }) |value| {
            std.mem.writeInt(u64, &bytes, value, .little);
            hash.update(&bytes);
        }
        hash.update(&self.account);
        hash.update(&self.token);
        return hash.finalResult();
    }
    pub fn requireSame(self: Key, other: Key) !void {
        try self.validate();
        try other.validate();
        if (!std.meta.eql(self, other)) return error.DataIdentityConflict;
    }
};

/// Optional request fence against a specific Catalog recovery revision. The
/// local host holds shared Catalog access through execution/disclosure; replacing
/// this record requires exclusive access, so stale requests cannot cross it.
pub const Fence = struct {
    key: Key,
    revision: p.DataLifecycle.Position,
    pub fn validate(self: Fence, connection: c.DirectTableProtocol.Connection) !void {
        try self.key.validate();
        try self.revision.validate();
        if (!std.meta.eql(self.key.connection.scope, connection.scope) or self.key.connection.principal != connection.principal or self.key.connection.audience != connection.audience or self.key.connection.branch != connection.branch) return error.InvalidClientToken;
    }
};
/// A service generation and one invocation may fence the same request. Both
/// records are checked under the same Catalog access held through execution.
pub const Lease = struct {
    key: Key,
    revision: p.DataLifecycle.Position,
    additional: ?Fence,

    pub fn primary(self: Lease) Fence {
        return .{ .key = self.key, .revision = self.revision };
    }
    pub fn validate(self: Lease, connection: c.DirectTableProtocol.Connection) !void {
        try self.primary().validate(connection);
        if (self.additional) |value| {
            try value.validate(connection);
            if (std.mem.eql(u8, &try value.key.digest(), &try self.key.digest())) return error.InvalidClientToken;
        }
    }
    pub fn combine(existing: ?Lease, value: Fence) !Lease {
        try value.validate(value.key.connection);
        var result = existing orelse return .{ .key = value.key, .revision = value.revision, .additional = null };
        if (result.additional != null) return error.InvalidClientToken;
        result.additional = value;
        try result.validate(value.key.connection);
        return result;
    }
};

pub const Limits = struct {
    operations: u64 = 1_000_000,
    bytes: u64 = 4 * 1024 * 1024 * 1024,
    pending: u64 = 1024,
    pub fn validate(self: Limits) !void {
        if (self.operations == 0 or self.bytes == 0 or self.pending == 0) return error.InvalidClientToken;
    }
};
pub const Budget = struct {
    limits: Limits = .{},
    bytes: u64 = 4608,
    pub fn validate(self: Budget) !void {
        try self.limits.validate();
        if (self.bytes < 512 or self.bytes > self.limits.bytes) return error.InvalidClientToken;
    }
};
/// Sum of admitted transaction ceilings, independent of transient residency.
/// This is retained with the account's token usage and includes every role.
pub const TransactionReservations = struct {
    count: u64,
    resident_bytes: u64,
    workspace_bytes: u64,
    participants: u64,
    statements: u64,
    savepoints: u64,

    pub const empty: TransactionReservations = .{ .count = 0, .resident_bytes = 0, .workspace_bytes = 0, .participants = 0, .statements = 0, .savepoints = 0 };
    pub const defaults: TransactionReservations = .{ .count = 128, .resident_bytes = 64 * 1024 * 1024, .workspace_bytes = 4 * 1024 * 1024 * 1024, .participants = 400_000, .statements = 400_000, .savepoints = 4096 };

    fn transition(self: TransactionReservations, begin: p.Transaction.Begin, add: bool) !TransactionReservations {
        var next = self;
        inline for (@typeInfo(TransactionReservations).@"struct".field_names) |name| {
            const amount = if (comptime std.mem.eql(u8, name, "count")) 1 else @field(begin.limits, name);
            @field(next, name) = if (add) try std.math.add(u64, @field(next, name), amount) else try std.math.sub(u64, @field(next, name), amount);
        }
        return next;
    }
    pub fn requireWithin(self: TransactionReservations, limits: TransactionReservations) !void {
        inline for (@typeInfo(TransactionReservations).@"struct".field_names) |name| {
            if (@field(self, name) > @field(limits, name)) return error.TransactionAccountCapacity;
        }
    }
};

/// Counters share the primary token's account scope, including all login roles.
/// Settlement releases pending capacity; accepted identities and byte charges
/// remain retained. Quota pressure never expires accepted work.
pub const Usage = struct {
    limits: Limits,
    operations: u64 = 0,
    bytes: u64 = 0,
    pending: u64 = 0,
    /// Mandatory on disk: old usage must never silently acquire zero charges.
    transactions: TransactionReservations,
    pub fn initial(limits: Limits) Usage {
        return .{ .limits = limits, .transactions = .empty };
    }
    pub fn transition(self: Usage, before: ?Progress, after: Progress) !Usage {
        var next = self;
        const budget = after.receipt.binding.budget;
        if (!std.meta.eql(self.limits, budget.limits)) return error.ClientBudgetConflict;
        if (before) |prior| {
            if (prior.pending and !after.pending) {
                next.pending = try std.math.sub(u64, next.pending, 1);
                if (after.receipt.binding.intent == .transaction)
                    next.transactions = try next.transactions.transition(after.receipt.binding.intent.transaction.begin, false);
            }
        } else {
            next.operations = try std.math.add(u64, next.operations, 1);
            next.bytes = try std.math.add(u64, next.bytes, budget.bytes);
            if (after.pending) next.pending = try std.math.add(u64, next.pending, 1);
            if (after.receipt.binding.intent == .transaction)
                next.transactions = try next.transactions.transition(after.receipt.binding.intent.transaction.begin, true);
        }
        if (next.operations > next.limits.operations or next.bytes > next.limits.bytes or next.pending > next.limits.pending) return error.ClientTokenCapacity;
        return next;
    }
};
pub fn usageKey(key: Key) !c.storage.TreeStore.pages.Key {
    var account = key;
    account.token = @splat(0);
    return c.storage.TreeStore.pages.Key.init(&try account.digest());
}

pub const Binding = struct {
    key: Key,
    /// Caller-defined commitment to the complete original request, including
    /// parameters and selected database. The catalog does not interpret SQL.
    fingerprint: [32]u8,
    intent: c.DirectIntent.Reference,
    budget: Budget = .{},

    pub fn validate(self: Binding) !void {
        try self.key.validate();
        try self.intent.validate();
        try self.budget.validate();
        if (self.intent == .history and !std.mem.eql(u8, &self.fingerprint, &try self.intent.history.digest())) return error.ClientTokenConflict;
        if (self.intent == .branch and !std.mem.eql(u8, &self.fingerprint, &try self.intent.branch.digest())) return error.ClientTokenConflict;
        if (self.intent == .workload and self.budget.bytes < try self.intent.workload.reservationBytes()) return error.ClientTokenBudget;
        if (self.intent == .transaction_call and self.budget.bytes < c.DirectTransactionCall.reservation_bytes) return error.ClientTokenBudget;
        if (self.intent == .transaction and self.intent.transaction.purpose == .queue_transfer and
            !std.meta.eql(self.key.scope(), self.intent.transaction.purpose.queue_transfer.scope)) return error.DataIdentityConflict;
        if (!std.meta.eql(self.key.connection, self.intent.connection()) or
            std.mem.allEqual(u8, &self.fingerprint, 0)) return error.InvalidClientToken;
        if (self.intent == .external and !std.mem.eql(u8, &self.key.account, &self.intent.external.record.scope.account)) return error.InvalidClientToken;
        if (self.intent == .log and !std.mem.eql(u8, &self.key.account, &self.intent.log.record.scope.account)) return error.InvalidClientToken;
        if (self.intent == .workload and !std.mem.eql(u8, &self.key.account, &self.intent.workload.record.scope.account)) return error.InvalidClientToken;
    }
    /// Racing preparations of the same request may propose different operation
    /// IDs or cuts. Only the originally accepted reference may be dispatched.
    pub fn retry(self: Binding, proposed: Binding) !void {
        try self.validate();
        try proposed.validate();
        try self.key.requireSame(proposed.key);
        if (!std.mem.eql(u8, &self.fingerprint, &proposed.fingerprint)) return error.ClientTokenConflict;
    }
};

pub const TableResult = union(enum) {
    committed: c.storage.TablePartition.Outcome,
    rejected: @FieldType(c.storage.TablePartition.Operation, "reason"),
};

pub const Receipt = struct {
    /// Ordered within the principal's account across all durable owners.
    operation_id: u64,
    /// Present exactly when this receipt and terminal DML share a Table record.
    table_result: ?TableResult,
    binding: Binding,
    position: p.DataLifecycle.Position,
    /// Catalog-reserved transaction decision partition, never a commit LSN.
    /// Mandatory even when null so older receipts cannot gain a default owner.
    coordination: ?u64,
    pub fn validate(self: Receipt) !void {
        try self.binding.validate();
        try self.position.validate();
        if (self.position.next_lsn < 2 or self.operation_id == 0 or self.operation_id > p.max_counter) return error.InvalidClientToken;
        if (self.table_result) |result| {
            try requireDml(self.binding);
            switch (result) {
                .committed => |value| {
                    if (!std.meta.eql(value.position, self.position) or value.affected > value.matched) return error.InvalidClientToken;
                    if (self.binding.intent.table.binding.action == .truncate and
                        (value.live_rows != 0 or value.affected != value.matched)) return error.InvalidClientToken;
                    if (self.binding.intent.table.binding.expected_data) |cut| {
                        if (cut.partition != self.position.partition or cut.next_lsn >= self.position.next_lsn) return error.InvalidClientToken;
                    }
                },
                .rejected => |reason| if (reason == .none) return error.InvalidClientToken,
            }
        }
        if ((self.binding.intent == .transaction) != (self.coordination != null)) return error.InvalidClientToken;
        if (self.coordination) |partition| {
            if (partition <= self.position.partition or partition == std.math.maxInt(u64)) return error.InvalidClientToken;
        }
    }
};

/// Recovery bookkeeping is distinct from an operation's authoritative outcome.
/// The original receipt never changes. A settled entry cannot become pending.
pub const Progress = struct {
    receipt: Receipt,
    revision: p.DataLifecycle.Position,
    pending: bool,
    cancel: bool,
    record: ?c.DirectRecord.Reference,
    /// Mandatory durable reservation; null is distinct from an omitted old format.
    staged: ?c.DirectProgressRecord.Pending,
    /// Mandatory original payload lifetime, independent of permanent retry identity.
    original: ?c.DirectOwnedRecord.State,
    /// Mandatory typed source owner; generic progress cannot replace this state.
    source: ?c.DirectDocumentSource.State,
    /// Mandatory capture owner; generic progress cannot replace it.
    capture: ?c.DirectSourceCapture.State,
    pub fn initial(receipt: Receipt) Progress {
        return .{ .receipt = receipt, .revision = receipt.position, .pending = receipt.table_result == null, .cancel = false, .record = null, .staged = null, .source = null, .capture = null, .original = if (receipt.binding.intent == .external and receipt.binding.intent.external.record.format == c.DirectOwnedRecord.format) .initial() else null };
    }
    pub fn validate(self: Progress) !void {
        try self.receipt.validate();
        if (self.receipt.table_result != null and !std.meta.eql(self, initial(self.receipt))) return error.InvalidClientToken;
        try self.revision.validate();
        if (self.revision.partition != self.receipt.position.partition or self.revision.next_lsn < self.receipt.position.next_lsn) return error.InvalidClientToken;
        if (self.record) |value| {
            try value.validate();
            if (!std.meta.eql(value.scope, self.receipt.binding.key.scope())) return error.DataIdentityConflict;
        }
        if (self.staged) |value| {
            try value.reference.validate();
            try value.expected.validate();
            if (!self.pending or self.receipt.binding.intent != .external or
                value.reference.format != c.DirectProgressRecord.format or
                !std.meta.eql(value.reference.scope, self.receipt.binding.key.scope()) or
                value.expected.partition != self.revision.partition or value.expected.next_lsn < self.receipt.position.next_lsn or
                value.expected.next_lsn >= self.revision.next_lsn or (self.cancel and !value.cancel)) return error.InvalidClientToken;
        }
        if (self.record) |value| if (value.format == c.DirectProgressRecord.format and self.receipt.binding.intent != .external) return error.InvalidClientToken;
        const owned = self.receipt.binding.intent == .external and self.receipt.binding.intent.external.record.format == c.DirectOwnedRecord.format;
        if (owned != (self.original != null)) return error.InvalidOwnedRecord;
        if (self.original) |original| {
            try original.validate();
            if (original.phase == .closed and self.pending) return error.InvalidOwnedRecord;
            if (original.attachment) |binding| try self.receipt.binding.key.connection.binding(binding);
        }
        if (self.source) |source| {
            try source.validate();
            try source.descriptor.requireBinding(self.receipt.binding);
            const original = self.original orelse return error.InvalidDocumentSourceState;
            if (self.record != null or self.staged != null or original.attachment != null or
                (original.phase != .reserved and original.phase != .ready and original.phase != .closed) or
                (original.phase == .closed) != (source.phase == .closed) or
                (original.phase == .reserved and !std.meta.eql(source, c.DirectDocumentSource.State.initial(source.descriptor)))) return error.InvalidDocumentSourceState;
        }
        if (self.capture) |capture| {
            try capture.validate();
            try capture.descriptor.requireBinding(self.receipt.binding);
            const original = self.original orelse return error.InvalidSourceCaptureState;
            if (self.source != null or self.record != null or self.staged != null or original.attachment != null or
                (original.phase != .reserved and original.phase != .ready and original.phase != .closed) or
                (original.phase == .closed) != (capture.phase == .closed) or
                (original.phase == .reserved and !std.meta.eql(capture, c.DirectSourceCapture.State.initial(capture.descriptor)))) return error.InvalidSourceCaptureState;
        }
        const original_bytes = if (self.original) |original| (if (original.phase == .closed) 0 else self.receipt.binding.intent.external.record.content.bytes) else 0;
        const current_bytes = if (self.record) |value| (if (value.format == c.DirectProgressRecord.format) value.content.bytes else 0) else 0;
        const staged_bytes = if (self.staged) |value| value.reference.content.bytes else 0;
        if ((original_bytes != 0 or current_bytes != 0 or staged_bytes != 0) and
            try std.math.add(u64, try std.math.add(u64, try std.math.add(u64, current_bytes, staged_bytes), original_bytes), 512) > self.receipt.binding.budget.bytes) return error.ClientTokenBudget;
    }
    pub fn id(self: Progress) u64 {
        return self.receipt.operation_id;
    }
};
pub const Update = struct {
    key: Key,
    expected: p.DataLifecycle.Position,
    pending: bool,
    cancel: bool,
    record: ?c.DirectRecord.Reference,
    pub fn validate(self: Update) !void {
        try self.key.validate();
        try self.expected.validate();
        if (self.expected.next_lsn < 2) return error.InvalidClientToken;
        if (self.record) |value| {
            try value.validate();
            if (!std.meta.eql(value.scope, self.key.scope())) return error.DataIdentityConflict;
        }
    }
};
pub const Selection = struct {
    scope: c.DirectRecord.Scope,
    after: ?u64,
    pending: bool,
};
pub const Page = struct { entries: [8]?Progress = @splat(null), next: ?u64 = null };
pub const ProgressRequest = union(enum) {
    inspect: Key,
    operation: struct { scope: c.DirectRecord.Scope, id: u64 },
    list: Selection,
    update: Update,
    advance: c.DirectProgressRecord.Advance,
    stage_original: c.DirectOwnedRecord.Stage,
    retain_original: c.DirectOwnedRecord.Control,
    attach_original: c.DirectOwnedRecord.Attach,
    close_original: c.DirectOwnedRecord.Control,
    pub fn mutation(self: ProgressRequest) bool {
        return self != .inspect and self != .operation and self != .list;
    }
    pub fn scope(self: ProgressRequest) c.DirectRecord.Scope {
        return switch (self) {
            .inspect => |value| value.scope(),
            inline .update, .advance, .retain_original, .attach_original, .close_original => |value| value.key.scope(),
            .stage_original => |value| value.binding.key.scope(),
            inline .operation, .list => |value| value.scope,
        };
    }
    pub fn validate(self: ProgressRequest) !void {
        try self.scope().validate();
        switch (self) {
            .inspect => |value| try value.validate(),
            inline .update, .advance, .stage_original, .retain_original, .attach_original, .close_original => |value| try value.validate(),
            .operation => |value| if (value.id == 0 or value.id > p.max_counter) return error.InvalidClientToken,
            .list => {},
        }
    }
};
pub const ProgressResult = union(enum) { state: ?Progress, page: Page };

pub fn accountPrefix(scope: c.DirectRecord.Scope) ![24]u8 {
    try scope.validate();
    var buffer: [2048]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var encoder: std.json.Stringify = .{ .writer = &writer };
    try p.Json.write(scope, &encoder);
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(writer.buffered(), &hash, .{});
    return hash[0..24].*;
}
pub fn accountKey(scope: c.DirectRecord.Scope, id: u64) !c.storage.TreeStore.pages.Key {
    var bytes: [32]u8 = undefined;
    bytes[0..24].* = try accountPrefix(scope);
    std.mem.writeInt(u64, bytes[24..32], id, .big);
    return c.storage.TreeStore.pages.Key.init(&bytes);
}

pub fn inspect(client: c.DirectTableClient, key: Key) !?Progress {
    const response = try client.call(.{ .client_progress = .{ .inspect = key } });
    defer response.deinit();
    return response.value.result.client_progress.state;
}
pub fn operation(client: c.DirectTableClient, account: [32]u8, id: u64) !?Progress {
    const response = try client.call(.{ .client_progress = .{ .operation = .{ .scope = .{ .definition = p.Growth.current_definition, .connection = client.connection, .account = account }, .id = id } } });
    defer response.deinit();
    return response.value.result.client_progress.state;
}
pub fn list(client: c.DirectTableClient, account: [32]u8, after: ?u64, pending: bool) !Page {
    const response = try client.call(.{ .client_progress = .{ .list = .{ .scope = .{ .definition = p.Growth.current_definition, .connection = client.connection, .account = account }, .after = after, .pending = pending } } });
    defer response.deinit();
    return response.value.result.client_progress.page;
}
pub fn update(client: c.DirectTableClient, value: Update) !Progress {
    const response = try client.call(.{ .client_progress = .{ .update = value } });
    defer response.deinit();
    return response.value.result.client_progress.state orelse error.InvalidTableResponse;
}
fn requireDml(binding: Binding) !void {
    if (binding.intent != .table) return error.InvalidClientToken;
    switch (binding.intent.table.binding.action) {
        .insert, .update, .delete, .truncate => {},
        else => return error.InvalidClientToken,
    }
}

pub const Request = union(enum) {
    commit_table: Binding,
    lookup: Key,
    bind: Binding,
    pub fn key(self: Request) Key {
        return switch (self) {
            .lookup => |value| value,
            .bind, .commit_table => |value| value.key,
        };
    }
    pub fn validate(self: Request) !void {
        if (self == .commit_table) try requireDml(self.commit_table);
        switch (self) {
            inline else => |value| try value.validate(),
        }
    }
};

/// A lookup is observation only. No automatic retry or data admission occurs.
pub fn lookup(client: c.DirectTableClient, key: Key) !?Receipt {
    const response = try client.call(.{ .client_token = .{ .lookup = key } });
    defer response.deinit();
    return response.value.result.client_token;
}
/// Save the key before calling. A missing reply requires lookup or the same
/// binding attempt; dispatch only the reference in the returned receipt.
pub fn commitTable(client: c.DirectTableClient, binding: Binding) !Receipt {
    const response = try client.call(.{ .client_token = .{ .commit_table = binding } });
    defer response.deinit();
    return response.value.result.client_token orelse error.InvalidTableResponse;
}

pub fn bind(client: c.DirectTableClient, binding: Binding) !Receipt {
    const response = try client.call(.{ .client_token = .{ .bind = binding } });
    defer response.deinit();
    return response.value.result.client_token orelse error.InvalidTableResponse;
}

test "direct client token signing and key identity match independent fixtures" {
    const t = std.testing;
    const w = c.DirectTableProtocol;
    const Fixture = struct { request: w.Request, public_key: [32]u8, key_digest: [32]u8 };
    const parsed = try p.Json.parseFromSlice(Fixture, t.allocator, @embedFile("fixtures/direct-client-token-v1.json"));
    defer parsed.deinit();
    const fixture = parsed.value;
    try fixture.request.validate(t.allocator);
    try fixture.request.proof.verify(fixture.public_key);
    const binding = fixture.request.action.client_token.bind;
    try t.expectEqualDeep(fixture.key_digest, try binding.key.digest());
    try t.expectEqual(std.math.maxInt(u64), binding.intent.table.binding.identity.operation);
    var changed_key = binding.key;
    changed_key.connection.role = 12;
    try t.expectEqualDeep(fixture.key_digest, try changed_key.digest());
    try t.expectError(error.DataIdentityConflict, binding.key.requireSame(changed_key));
    var changed = fixture.request;
    changed.action.client_token.bind.fingerprint[0] ^= 1;
    try t.expectError(error.InvalidAuthorizationCredential, changed.validate(t.allocator));
    try t.expect(fixture.request.transport().mutation);
    changed.action = .{ .client_token = .{ .lookup = binding.key } };
    try t.expect(!changed.transport().mutation);

    const response: w.Response = .{ .definition = p.Growth.current_definition, .context = fixture.request.proof.claim.context, .policy_revision = 1, .subject = .{ .principal = 4, .login_role = 4, .role = 4, .credential_epoch = 1, .audience = 5, .context = fixture.request.proof.claim.context }, .result = .{ .client_token = .{ .binding = binding, .operation_id = 1, .table_result = null, .coordination = null, .position = .{ .partition = 1, .next_lsn = 2 } } } };
    try c.DirectTableClient.validateResponse(t.allocator, fixture.request, response);
    var damaged = response;
    damaged.result.client_token = null;
    try t.expectError(error.InvalidTableResponse, c.DirectTableClient.validateResponse(t.allocator, fixture.request, damaged));
    damaged = response;
    damaged.result.client_token.?.binding.key.account[0] ^= 1;
    try t.expectError(error.DataIdentityConflict, c.DirectTableClient.validateResponse(t.allocator, fixture.request, damaged));
    damaged = response;
    damaged.result.client_token.?.binding.fingerprint[0] ^= 1;
    try t.expectError(error.ClientTokenConflict, c.DirectTableClient.validateResponse(t.allocator, fixture.request, damaged));
    damaged = response;
    damaged.result.client_token.?.position.next_lsn = 0;
    try t.expectError(error.InvalidClientToken, c.DirectTableClient.validateResponse(t.allocator, fixture.request, damaged));
}

test "combined client token binds the independent saved INSERT and terminal Table receipt" {
    const t = std.testing;
    const w = c.DirectTableProtocol;
    const parsed = try p.Json.parseFromSlice(CommitFixture, t.allocator, @embedFile("fixtures/direct-commit-table-v1.json"));
    defer parsed.deinit();
    const fixture = parsed.value;
    try fixture.request.validate(t.allocator);
    try fixture.request.proof.verify(fixture.public_key);
    const binding = fixture.request.action.client_token.commit_table;
    try t.expectEqualDeep(fixture.key_digest, try binding.key.digest());
    const bytes = try fixture.saved.decode(t.allocator, c.DirectTableIntent.max_bytes);
    defer t.allocator.free(bytes);
    var saved = try c.DirectTableIntent.restore(t.allocator, bytes);
    defer saved.deinit();
    const reference = try saved.reference(1);
    try t.expectEqualDeep(reference, binding.intent.table);
    try t.expectEqualDeep(reference.content.sha256, binding.fingerprint);
    try t.expectEqual(.insert, saved.binding().action);
    try t.expectEqual(12, saved.binding().identity.operation);
    try t.expectEqual(1, saved.parsed.value.work.rows.changes.len);
    var changed = fixture.request;
    changed.action.client_token.commit_table.fingerprint[0] ^= 1;
    try t.expectError(error.InvalidAuthorizationCredential, changed.validate(t.allocator));
    changed = fixture.request;
    changed.action.client_token.commit_table.intent.table.content.sha256[0] ^= 1;
    try t.expectError(error.InvalidAuthorizationCredential, changed.validate(t.allocator));

    const position: p.DataLifecycle.Position = .{ .partition = 9, .next_lsn = 11 };
    const context = fixture.request.proof.claim.context;
    const response: w.Response = .{
        .definition = p.Growth.current_definition,
        .context = context,
        .policy_revision = 1,
        .subject = .{ .principal = 4, .login_role = 4, .role = 4, .credential_epoch = 1, .audience = 5, .context = context },
        .result = .{ .client_token = .{
            .binding = binding,
            .operation_id = 31,
            .position = position,
            .coordination = null,
            .table_result = .{ .committed = .{ .position = position, .matched = 1, .affected = 1, .live_rows = 3 } },
        } },
    };
    try c.DirectTableClient.validateResponse(t.allocator, fixture.request, response);
    const receipt = response.result.client_token.?;
    try t.expect(!Progress.initial(receipt).pending);
    var alternate = response;
    alternate.result.client_token.?.table_result = .{ .rejected = .duplicate_key };
    try c.DirectTableClient.validateResponse(t.allocator, fixture.request, alternate);
    try t.expect(!Progress.initial(alternate.result.client_token.?).pending);
    alternate.result.client_token.?.table_result = .{ .rejected = .none };
    try t.expectError(error.InvalidClientToken, c.DirectTableClient.validateResponse(t.allocator, fixture.request, alternate));
    alternate = response;
    alternate.result.client_token.?.position.next_lsn += 1;
    try t.expectError(error.InvalidClientToken, c.DirectTableClient.validateResponse(t.allocator, fixture.request, alternate));

    // A required nullable field cannot be silently filled in for an old receipt.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const encoded = try p.Json.valueAlloc(a, receipt);
    for ([_][]const u8{ "operation_id", "table_result", "position", "coordination" }) |field| {
        var raw = try std.json.parseFromSliceLeaky(std.json.Value, a, encoded, .{});
        try t.expect(raw.object.orderedRemove(field));
        const invalid = try std.json.Stringify.valueAlloc(a, raw, .{});
        try t.expectError(error.MissingField, p.Json.parseFromSlice(Receipt, a, invalid));
    }
}

const CommitFixture = struct {
    request: c.DirectTableProtocol.Request,
    public_key: [32]u8,
    key_digest: [32]u8,
    saved: c.DirectTableProtocol.Binary,
};

test "client token saved INSERT requires matching header, intent and row binding definitions" {
    const t = std.testing;
    const Intent = c.DirectTableIntent;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fixture = try p.Json.parseFromSlice(CommitFixture, a, @embedFile("fixtures/direct-commit-table-v1.json"));
    const bytes = try fixture.value.saved.decode(a, Intent.max_bytes);
    const retired = "cd12a1e21afce782c2926a900dfe473fe96bcee962a98cb8670d06dfbed3aa89";
    const damaged = try a.dupe(u8, bytes);
    _ = try std.fmt.hexToBytes(damaged[4..Intent.prefix_bytes], retired);
    try t.expectError(error.IncompatibleDefinition, Intent.restore(a, damaged));
    const prefix = bytes[0..Intent.prefix_bytes];
    for ([_]bool{ false, true }) |nested| {
        // Confirm that the unmodified JSON round-trips exactly before changing one field.
        var raw = try std.json.parseFromSliceLeaky(std.json.Value, a, bytes[Intent.prefix_bytes..], .{});
        try t.expectEqualStrings(bytes[Intent.prefix_bytes..], try std.json.Stringify.valueAlloc(a, raw, .{}));
        const target = if (nested) raw.object.getPtr("work").?.object.getPtr("rows").?.object.getPtr("binding").? else &raw;
        target.object.getPtr("definition").?.* = .{ .string = retired };
        const foreign = try std.mem.concat(a, u8, &.{ prefix, try std.json.Stringify.valueAlloc(a, raw, .{}) });
        try t.expectError(error.InvalidJsonShape, Intent.restore(a, foreign));
        try t.expect(target.object.orderedRemove("definition"));
        const missing = try std.mem.concat(a, u8, &.{ prefix, try std.json.Stringify.valueAlloc(a, raw, .{}) });
        try t.expectError(error.MissingField, Intent.restore(a, missing));
    }
}
