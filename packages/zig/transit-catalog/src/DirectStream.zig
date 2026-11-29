//! Stream payload composition under the catalog's current native policy. Hosts
//! serialize each partition with declaration edits and own the bounded cache.
//! Request scratch, proofs and private signing/time capabilities are never cached.
const std = @import("std");
const c = @import("root.zig");
const p = c.protocol;
const d = p.DataLifecycle;
const q = p.StreamQueue;
const read = p.StreamRead;
const s = c.storage;
const Stream = s.StreamPartition;
const Mutation = c.DirectStreamMutation;
const w = c.DirectTableProtocol;

/// The pin owner explicitly publishes one positional row for other authorized
/// Stream readers. The authenticator binds the original immutable cut and use.
pub const PublishedRead = struct {
    cursor: read.Cursor,
    purpose: [32]u8,
    authentication: [32]u8,

    pub fn validate(self: PublishedRead) !void {
        try self.cursor.validate();
        const coverage = self.cursor.coverage;
        if (std.mem.allEqual(u8, &self.purpose, 0) or coverage.rows != 0 or
            coverage.through != coverage.from or coverage.until <= coverage.from or
            coverage.until - coverage.from != 1 or coverage.complete) return error.InvalidPublishedStreamRead;
    }

    fn signature(self: PublishedRead, authority: s.LogRead.Authority) ![32]u8 {
        try self.validate();
        try authority.verify(self.cursor);
        const digest = try p.Json.hashBounded("transit.stream.published-row.v1", .{
            .definition = p.Growth.current_definition,
            .cursor = self.cursor,
            .purpose = self.purpose,
        }, 8192);
        var signature_bytes: [32]u8 = undefined;
        std.crypto.auth.hmac.sha2.HmacSha256.create(&signature_bytes, &digest, &authority.secret);
        return signature_bytes;
    }

    fn verify(self: PublishedRead, authority: s.LogRead.Authority) !void {
        if (!std.crypto.timing_safe.eql([32]u8, try self.signature(authority), self.authentication))
            return error.StreamCursorUnauthenticated;
    }
};

const PublishedPage = struct {
    publication: PublishedRead,
    encoded_bytes: u32,

    pub fn page(self: PublishedPage) @FieldType(Request, "page") {
        return .{ .cursor = self.publication.cursor, .limits = .{ .rows = 1, .scanned_rows = 1, .encoded_bytes = self.encoded_bytes } };
    }
};

pub const Request = union(enum) {
    observe: q.Partition,
    inspect_group: struct { target: q.Partition, id: u64 },
    mutate: struct { work: Mutation.Request, payload: ?w.Binary },
    operation: Mutation.Request,
    cancel: Mutation.Request,
    group: struct { target: q.Partition, id: u64 },
    cursor: struct { target: q.Partition, read: read.Handle },
    page: struct { cursor: read.Cursor, limits: Stream.ReadLimits },
    publish_read: struct { target: q.Partition, read: read.Handle, purpose: [32]u8 },
    published_page: PublishedPage,
    wait: struct { consume: read.Request, milliseconds: u32 },

    pub fn mutation(self: Request) bool {
        return self == .mutate or self == .wait or self == .cancel;
    }
    pub fn control(self: Request) bool {
        return switch (self) {
            .operation, .cancel => true,
            .mutate => |value| value.work.control(),
            else => false,
        };
    }
    pub fn target(self: Request) q.Partition {
        return switch (self) {
            .inspect_group => |value| value.target,
            .observe => |value| value,
            .mutate => |value| value.work.target(),
            .operation, .cancel => |value| value.target(),
            .page => |value| value.cursor.coverage.cut.target,
            .wait => |value| value.consume.target,
            .published_page => |value| value.publication.cursor.coverage.cut.target,
            inline .group, .cursor, .publish_read => |value| value.target,
        };
    }
    pub fn access(self: Request) c.LogAuthority.Access {
        return switch (self) {
            .mutate => |value| value.work.access(),
            .operation, .cancel => |value| value.access(),
            .group => .acquire,
            .inspect_group, .observe => .inspect,
            .cursor, .page, .publish_read, .published_page => .read,
            .wait => |value| if (value.consume.group != null) .acquire else .read,
        };
    }
    pub fn identity(self: Request) ?d.Operation {
        return switch (self) {
            .mutate => |value| value.work.identity(),
            .operation, .cancel => |value| value.identity(),
            inline .cursor, .publish_read => |value| value.read.owner,
            .page => |value| value.cursor.read.owner,
            .wait => |value| value.consume.operation,
            .inspect_group, .observe, .group, .published_page => null,
        };
    }
    pub fn validate(self: Request, principal: u64, scope: d.Scope) !void {
        try self.target().validate();
        if (!std.meta.eql(self.target().interpretation.object.scope, scope)) return error.CatalogDenied;
        if (self.identity()) |original| {
            try original.validate();
            if (original.principal != principal or !std.meta.eql(original.scope, scope)) return error.CatalogDenied;
        }
        switch (self) {
            .mutate => |value| {
                try value.work.validate();
                if ((value.work == .append) != (value.payload != null)) return error.InvalidStreamPayload;
            },
            .operation, .cancel => |value| try value.validate(),
            .publish_read => |value| {
                try value.read.validate();
                if (std.mem.allEqual(u8, &value.purpose, 0)) return error.InvalidPublishedStreamRead;
            },
            .published_page => |value| {
                try value.publication.validate();
                if (value.encoded_bytes == 0 or value.encoded_bytes > 4 * 1024 * 1024) return error.InvalidStreamReadBudget;
            },
            inline .group, .inspect_group => |value| if (value.id == 0) return error.InvalidLogGroup,
            .cursor => |value| try value.read.validate(),
            .page => |value| {
                try value.cursor.validate();
                if (value.limits.rows == 0 or value.limits.rows > 65536 or value.limits.scanned_rows == 0 or value.limits.scanned_rows > 65536 or value.limits.encoded_bytes == 0 or value.limits.encoded_bytes > 4 * 1024 * 1024) return error.InvalidStreamReadBudget;
            },
            .observe => {},
            .wait => |value| {
                try value.consume.validate();
                if (value.milliseconds == 0 or value.milliseconds > c.client.WaitHint.max_ms) return error.InvalidStreamWait;
            },
        }
    }
};

pub const Receipt = union(enum) {
    append: q.AppendReceipt,
    assign: q.GroupAssignmentReceipt,
    consume: read.Receipt,
    release: read.ReleaseReceipt,
    offset: q.OffsetReceipt,
    closed: p.LogWorkload.Closure,
};
pub const Row = struct {
    offset: u64,
    operation: d.Operation,
    execution: ?p.Transaction.Origin,
    ordinal: u32,
    tombstone: bool,
    encoded: w.Binary,
};
pub const Page = struct {
    pub const json_schema_sequence_bounds = .{ .rows = 65536 };
    source: c.DirectLogProtocol.Definition,
    rows: []const Row,
    cursor: read.Cursor,
    examined: u32,
    encoded_bytes: u32,
};
pub const Result = union(enum) {
    /// Bounded replay has not reached the current accepted frontier. This
    /// result accepts no new mutation and supplies no complete data coverage.
    recovering: Stream.Recovery,
    cut: q.Cut,
    group_inspection: q.GroupInspection,
    operation: ?Receipt,
    group: ?q.GroupProgress,
    cursor: read.Cursor,
    page: Page,
    published: PublishedRead,
    /// The deadline ended waiting. This observation accepts no read and cannot
    /// establish rejection of another concurrent attempt with the same identity.
    timed_out: q.Cut,
    pub fn deinit(self: Result, allocator: std.mem.Allocator) void {
        if (self == .page) {
            allocator.free(self.page.source.schema.base64);
            for (self.page.rows) |row| allocator.free(row.encoded.base64);
            allocator.free(self.page.rows);
        }
    }
};
pub const Cached = struct {
    initialization: s.LogInitialization.Request,
    owner: Stream,
    pub fn deinit(self: *Cached) void {
        self.owner.deinit() catch unreachable; // Public pages own their rows.
        self.* = undefined;
    }
};
pub const Environment = struct {
    authority: s.LogRead.Authority,
    clock: ?s.LogTime.Source,
    recovery_steps: u16 = 256,
    waiting: ?c.DirectLog.Waiting = null,
};
fn authorize(guard: s.PublicationGuard) !void {
    _ = try guard.acquire(guard.context);
    guard.release(guard.context);
}
fn receipt(record: s.LogEvidence.Record) !Receipt {
    return switch (record.outcome) {
        .claim, .settlement, .terminal, .queue_release => error.LogOperationConflict,
        .append => |value| .{ .append = value },
        .assignment => |value| .{ .assign = value },
        .read => |value| .{ .consume = value },
        .release => |value| .{ .release = value },
        .offset => |value| .{ .offset = value.receipt },
        .closed => |value| .{ .closed = value },
    };
}
fn originalReceipt(work: Mutation.Request, record: s.LogEvidence.Record) !Receipt {
    if (record.outcome == .closed) {
        try record.outcome.closed.requireStream(work);
        return .{ .closed = record.outcome.closed };
    }
    switch (work) {
        .append => |value| {
            if (record.outcome != .append) return error.LogOperationConflict;
            try record.outcome.append.requireAppend(value);
        },
        .assign => |value| {
            if (record.outcome != .assignment) return error.LogOperationConflict;
            try record.outcome.assignment.requireAssignment(value);
        },
        .consume => |value| {
            if (record.outcome != .read) return error.LogOperationConflict;
            try record.outcome.read.requireRequest(value);
        },
        .release => |value| {
            if (record.outcome != .release) return error.LogOperationConflict;
            try record.outcome.release.requireRelease(value);
        },
        .offset => |value| {
            if (record.outcome != .offset) return error.LogOperationConflict;
            try record.outcome.offset.receipt.requireCommit(value.commit);
            if (!std.meta.eql(record.outcome.offset.progress, value.progress)) return error.StreamReadConflict;
        },
    }
    return receipt(record);
}

fn mutate(owner: *Stream, declared: s.LogDeclaration.Stored, request: Mutation.Request, payload: []const u8, environment: Environment, guard: s.PublicationGuard, nonempty: bool) !Receipt {
    _ = nonempty;
    return switch (request) {
        .append => |work| .{ .append = try owner.append(declared, work, payload, guard) },
        .assign => |work| .{ .assign = try owner.assign(declared, work, guard) },
        .consume => |work| .{ .consume = try owner.beginRead(declared, work, guard) },
        .release => |work| .{ .release = try owner.releaseRead(declared, work, guard) },
        .offset => |work| .{ .offset = try owner.commitOffset(declared, work.commit, work.progress, environment.authority, guard) },
    };
}

/// `slot` and its provider/allocator lifetimes belong to the host. The slot
/// bounds active residency, never durable cardinality. Results use output;
/// scratch may reset immediately after this call and must differ from output.
pub fn apply(scratch: std.mem.Allocator, output: std.mem.Allocator, catalog: *c.DirectCatalog, slot: *?Cached, options: Stream.Options, environment: Environment, request: Request, policy: c.DirectCatalog.Policy) !Result {
    try request.validate(policy.subject.principal(), catalog.store.root.configuration.scope);
    if (request == .mutate and request.mutate.work == .append and request.mutate.work.append.capture != null) return error.SourceCaptureOperationRequired;
    if (environment.recovery_steps == 0 or environment.recovery_steps > 256) return error.InvalidLogRecoveryBudget;
    var current = try catalog.logAuthorization(scratch, .stream, request.target(), request.access(), policy);
    const binding: ?Mutation.Binding = switch (request) {
        .mutate => |value| try value.work.binding(scratch),
        .operation, .cancel => |value| try value.binding(scratch),
        .wait => |value| try (Mutation.Request{ .consume = value.consume }).binding(scratch),
        else => null,
    };
    const private_observation: ?c.DirectTransactionLogWork.Work = if (request == .operation) switch (request.operation) {
        .append => |value| .{ .append = value },
        .offset => |value| .{ .stream_offset = value },
        else => null,
    } else null;
    const reserved = if (private_observation) |work| try c.OperationBinding.transactionLogObservation(scratch, catalog.data_objects, work) else false;
    if (!reserved) if (binding) |original| try catalog.verifyStreamBinding(scratch, catalog.data_objects, original);
    const initial = try current.definition.genesis(request.target().partition);
    if (slot.*) |*cached| if (!std.meta.eql(cached.initialization, initial)) {
        cached.deinit();
        slot.* = null;
    };
    if (slot.* == null) {
        var owned_options = options;
        owned_options.clock = null;
        owned_options.control = .{ .log = catalog.store.log, .objects = catalog.store.objects };
        const opened = try Stream.open(catalog.allocator, catalog.data_log, catalog.data_objects, initial, current.guard, owned_options);
        slot.* = .{ .initialization = initial, .owner = opened };
    }
    const owner = &slot.*.?.owner;
    const recovery_slot = catalog.streamRecoverySlot(request.target().interpretation.object.object);
    defer if (recovery_slot) |s_slot| {
        if (owner.recoveryState()) |known| {
            if (s_slot.* == null or !std.meta.eql(s_slot.*.?.root.initialization, known.root.initialization) or s_slot.*.?.root.next_lsn <= known.root.next_lsn)
                s_slot.* = known;
        } else |_| {}
    };
    owner.options.clock = environment.clock;
    defer owner.options.clock = null;
    if (!owner.ready or try owner.log.tail(initial.partition) != owner.root.next_lsn) {
        const prior: ?Stream.RecoveryState = if (recovery_slot) |s_slot|
            if (s_slot.*) |known| (if (std.meta.eql(known.root.initialization, initial)) known else null) else null
        else
            null;
        const recovered = try owner.recoverStepSince(current.guard, environment.recovery_steps, prior);
        if (!recovered.complete) return .{ .recovering = recovered };
    }
    // A retained group pin does not preserve acquire rights. Resolve its real
    // request before deciding whether the current disclosure needs that right;
    // a caller cannot relabel group consumption as an ordinary positional read.
    if (request == .published_page) try request.published_page.publication.verify(environment.authority);
    const handle: ?read.Handle = switch (request) {
        .published_page => |value| value.publication.cursor.read,
        inline .cursor, .publish_read => |value| value.read,
        .page => |value| value.cursor.read,
        else => null,
    };
    if (handle) |retained| {
        const original = try owner.operation(retained.owner, current.guard) orelse return error.StreamReadMissing;
        if (original.outcome != .read or !std.meta.eql(original.outcome.read.handle(), retained)) return error.StreamReadConflict;
        if ((request == .publish_read or request == .published_page) and
            (original.outcome.read.request.group != null or original.outcome.read.request.timestamp != null))
            return error.InvalidPublishedStreamRead;
        if (original.outcome.read.request.group != null)
            current = try catalog.logAuthorization(scratch, .stream, request.target(), .acquire, policy);
    }
    var selected: Request = if (request == .published_page) .{ .page = request.published_page.page() } else request;
    if (request == .wait) {
        const waiting = environment.waiting orelse return error.StreamWaitUnavailable;
        const work: Mutation.Request = .{ .consume = request.wait.consume };
        if (try owner.operation(work.identity(), current.guard) != null) {
            selected = .{ .operation = work };
        } else {
            const input = request.wait.consume;
            if (current.definition.stored.retired) return error.LogDeclarationConflict;
            const cut = try owner.observe(current.definition.stored, current.guard);
            try input.target.requireSame(cut.target);
            if (input.from < cut.retained_from) return error.LogRangeExpired;
            if (input.group) |group| {
                const progress = try owner.group(group.id, current.guard) orelse return error.LogGroupRequired;
                if (!std.meta.eql(progress.group, group)) return error.LogGroupFenced;
                if (progress.next != input.from) return error.LogOffsetConflict;
            }
            const ready = if (input.until) |until| until <= cut.next else input.from < cut.next;
            if (!ready) {
                try authorize(current.guard);
                if (waiting.expired) return .{ .timed_out = cut };
                if (waiting.registrations == 0 or waiting.registrations > current.definition.stored.declaration.limits.waiters) return error.StreamWaitCapacity;
                return error.StreamWaitPending;
            }
            selected = .{ .mutate = .{ .work = work, .payload = null } };
        }
    }
    const result: Result = switch (selected) {
        .wait, .published_page => unreachable,
        .publish_read => |value| blk: {
            const cursor = try owner.readCursor(value.read, environment.authority, current.guard);
            try cursor.coverage.cut.target.requireSame(value.target);
            var publication: PublishedRead = .{ .cursor = cursor, .purpose = value.purpose, .authentication = undefined };
            publication.authentication = try publication.signature(environment.authority);
            break :blk .{ .published = publication };
        },
        .cancel => |value| blk: {
            try authorize(current.guard);
            try catalog.claimStreamBinding(scratch, catalog.store.objects, binding.?);
            break :blk .{ .operation = try originalReceipt(value, try owner.cancel(current.definition.stored, value, current.guard)) };
        },
        .inspect_group => |value| .{ .group_inspection = try owner.inspectGroup(current.definition.stored, value.id, current.guard) },
        .observe => .{ .cut = try owner.observe(current.definition.stored, current.guard) },
        .operation => |value| .{ .operation = if (try owner.operation(value.identity(), current.guard)) |record| try originalReceipt(value, record) else null },
        .group => |value| .{ .group = try owner.group(value.id, current.guard) },
        .cursor => |value| .{ .cursor = try owner.readCursor(value.read, environment.authority, current.guard) },
        .page => |value| blk: {
            var page = try owner.readPage(value.cursor, environment.authority, value.limits, catalog.allocator, current.guard);
            defer page.deinit();
            const original = (try owner.operation(value.cursor.read.owner, current.guard)).?;
            var declaration = try owner.loadDeclaration(catalog.allocator, original.declared);
            defer declaration.deinit();
            var definition = current.definition;
            definition.stored = original.declared;
            definition.properties = try c.DirectCatalog.Properties.decode(scratch, declaration.declaration.definition.properties);
            const schema_buffer = try catalog.allocator.alloc(u8, c.fuze.TableSchema.max_bytes);
            defer catalog.allocator.free(schema_buffer);
            const schema = try w.Binary.encode(output, try declaration.declaration.definition.schema.encode(schema_buffer));
            errdefer output.free(schema.base64);
            const rows = try output.alloc(Row, page.count);
            errdefer output.free(rows);
            var copied: usize = 0;
            errdefer for (rows[0..copied]) |row| output.free(row.encoded.base64);
            for (page.rows(), rows) |source, *row| {
                row.* = .{
                    .offset = source.offset,
                    .operation = source.operation,
                    .execution = source.execution,
                    .ordinal = source.encoded.ordinal,
                    .tombstone = source.encoded.tombstone,
                    .encoded = try w.Binary.encode(output, source.encoded.bytes),
                };
                copied += 1;
            }
            break :blk .{ .page = .{ .source = .{ .declaration = definition, .schema = schema }, .rows = rows, .cursor = page.cursor, .examined = page.examined, .encoded_bytes = page.encoded_bytes } };
        },
        .mutate => |value| blk: {
            // A smaller successor declaration cannot invalidate an already
            // accepted append retry. Storage applies current declaration limits
            // only after original-result lookup; deployment bounds still apply.
            const payload = if (value.payload) |encoded| try encoded.decode(scratch, options.batch_bytes) else &.{};
            if (value.work == .append and !std.meta.eql(s.LogBatch.content(payload), value.work.append.payload)) return error.LogPayloadConflict;
            try authorize(current.guard);
            const objects = if (value.work.control()) catalog.store.objects else catalog.data_objects;
            try catalog.claimStreamBinding(scratch, objects, binding.?);
            const accepted = mutate(owner, current.definition.stored, value.work, payload, environment, current.guard, request == .wait) catch |err| failure: {
                // The mutation owner already checks original success. Only its
                // closed/conflicting path needs another receipt lookup.
                if (err == error.LogOperationConflict) if (try owner.operation(value.work.identity(), current.guard)) |record|
                    break :failure try originalReceipt(value.work, record);
                break :failure try originalReceipt(value.work, try owner.refuse(current.definition.stored, value.work, err, current.guard));
            };
            break :blk .{ .operation = accepted };
        },
    };
    errdefer result.deinit(output);
    try authorize(current.guard);
    return result;
}
