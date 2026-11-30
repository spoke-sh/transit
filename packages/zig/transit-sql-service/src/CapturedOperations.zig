//! Server-managed captured queries reuse the Query owner's upload, execution,
//! cancellation and result contracts. Catalog publication freezes every
//! compiled bundle and signed command before dispatch; token lookup never compiles.
const std = @import("std");
const g = @import("root.zig");
const q = g.query;
const f = g.fuze;
const api = g.session_protocol;
const ops = g.SessionOperations;
const recovery = g.CapturedRecovery;
const saved = q.SavedSubmission;
const Registered = g.RegisteredCapture;

pub fn load(host: *g.Session, id: u64) !ops.External {
    var reader = try host.observer.source();
    const item = try ops.external(host.runtime.execution, &reader, id);
    if (item.kind != .captured or !std.meta.eql(item.binding(), try host.account.database(host.database))) return error.SqlOperationBindingChanged;
    if (Registered.matches(item)) return item;
    const source = host.source orelse return error.UnknownSqlSource;
    if (!std.mem.eql(u8, &item.source, &source.fingerprint)) return error.SqlOperationBindingChanged;
    try source.current();
    return item;
}
pub fn select(host: *g.Session, id: u64) !void {
    var reader = try host.observer.source();
    const item = try ops.external(host.runtime.execution, &reader, id);
    if (item.kind != .captured) return error.InvalidSqlOperationReference;
    if (Registered.matches(item)) return Registered.select(host, item);
    for (host.account.sources) |*source| {
        if (!std.mem.eql(u8, source.database, host.database)) continue;
        const key = try q.wire.readKey(host.allocator, host.io, source.key_file);
        const fingerprint = try g.SourceSession.bindingFingerprint(host.allocator, source, key.public_key.toBytes());
        if (std.mem.eql(u8, &fingerprint, &item.source)) return host.selectSource(source.name);
    }
    try host.selectSource(null);
    return error.SqlOperationBindingChanged;
}
pub fn namespace(item: ops.External) !u64 {
    const id = std.mem.readInt(u64, item.original[0..8], .little);
    if (id == 0 or id > q.protocol.max_counter or !std.mem.allEqual(u8, item.original[8..], 0)) return error.InvalidQueryIdentity;
    return id;
}
fn state(host: *g.Session, id: u64) !recovery.State {
    var reader = try host.observer.source();
    return recovery.state(host.runtime.execution, &reader, id);
}
fn bytes(host: *g.Session, id: u64, record: u64, maximum: usize) ![]u8 {
    var reader = try host.observer.source();
    return recovery.readBytes(host.allocator, &reader, id, record, maximum);
}
fn publish(host: *g.Session, id: u64, record: u64, format: u32, content: []const u8) !void {
    try host.current();
    var reader = try host.observer.source();
    try recovery.publish(&reader, id, record, format, content);
}
pub fn admit(host: *g.Session, prepared: *g.SourceSession.Prepared, values: []const ?f.Types.Values.Atom, token: api.Token, fingerprint: [32]u8) !api.Operation {
    try host.runtime.capture_mutex.lock(host.io);
    defer host.runtime.capture_mutex.unlock(host.io);
    if (try host.fresh(g.ConfigurationOperations.find, .{ host, token, @as(?[32]u8, fingerprint) })) |ref| return status(host, ref.id);
    const selected = host.source orelse return error.UnknownSqlSource;
    const source = try selected.workspace();
    if (prepared.* != .workspace) return error.SqlOperationBindingChanged;
    var bound = try source.bind(&prepared.workspace, values);
    defer bound.deinit();
    var original: [16]u8 = @splat(0);
    for (0..8) |_| {
        try host.io.randomSecure(original[0..8]);
        const id = std.mem.readInt(u64, original[0..8], .little) & q.protocol.max_counter;
        std.mem.writeInt(u64, original[0..8], id, .little);
        if (id != 0 and try host.fresh(q.UnifiedClient.status, .{ &source.client, id }) == null) break;
    } else return error.QueryUploadIdentityConflict;
    // Freeze the explicit Table cut and pin operation before publishing the
    // bundle. Authorization prepares a delegation; the source owns acquisition.
    // Recovery below reads these exact bytes and never captures current data.
    bound.bundle = if (bound.bundle.source.source == .table)
        try source.client.authorizeCurrent(bound.bundle, source.configuration.route.workspace.workspace.executor orelse return error.QuerySourceUnavailable, std.mem.readInt(u64, original[0..8], .little))
    else
        try source.client.authorizeBundle(bound.bundle);
    var buffer: [q.Bundle.max_bytes]u8 = undefined;
    const compiled = try bound.bundle.encode(&buffer);
    var reader = try host.observer.source();
    const body = try g.catalog.DirectRecord.stage(host.table, host.account.execution.account, q.Bundle.format, compiled);
    // A lost bind response can leave work accepted without an observed ID.
    defer host.runtime.notifyExternal();
    const reference = try ops.begin(&reader, .{ .nonce = token, .fingerprint = fingerprint, .kind = .captured, .binding = try host.account.database(host.database), .original = original, .source = selected.fingerprint, .expected_generation = host.account.generation, .reservation = 1024 * 1024 }, body);
    const item = try host.fresh(load, .{ host, reference.id });
    return status(host, item.id);
}
fn terminal(phase: q.UnifiedRequest.Phase) bool {
    return switch (phase) {
        .complete, .cancelled, .denied, .rejected, .retired => true,
        else => false,
    };
}
pub fn status(host: *g.Session, id: u64) !api.Operation {
    const item = try host.fresh(load, .{ host, id });
    // A duplicate SQL submission and a status poll both observe the saved job.
    // A transient capacity refusal can retry this read within the SQL deadline.
    if (Registered.matches(item)) return host.fresh(Registered.inspect, .{ host, item, false });
    const local = try host.fresh(state, .{ host, id });
    const current = try host.fresh(q.UnifiedClient.status, .{ &(try host.source.?.workspace()).client, try namespace(item) });
    const cancelled_before_admission = local.cancel == 1 and local.pending == 0 and local.staging == 0 and current == null;
    const complete = cancelled_before_admission or local.rejected == 1 or (current != null and terminal(current.?.phase));
    const outcome: @FieldType(api.Operation, "outcome") = if (cancelled_before_admission) .cancelled else if (local.rejected == 1) .rejected else if (complete) switch (current.?.phase) {
        .complete => .applied,
        .cancelled, .retired => .cancelled,
        else => .rejected,
    } else null;
    if (item.phase == .terminal and !complete) return error.MissingCapturedQueryOutcome;
    return .{ .command = .capture, .identity = .{ .account = host.account.execution.account, .id = id, .kind = .captured }, .token = item.nonce, .phase = if (complete) .terminal else if (current) |value| switch (value.phase) {
        .uploading => .uploading,
        .sealed => .ready,
        else => .active,
    } else .ready, .blocked = false, .outcome = outcome, .cancellation_requested = local.cancel == 1, .owner_operation = item.original, .diagnostic = if (current) |value| if (value.failure) |failure| try failure.diagnostic(try namespace(item), value.phase) else null else null };
}
fn settle(host: *g.Session, id: u64, local: recovery.State) !void {
    var reader = try host.observer.source();
    var input = local.input;
    if (input == 0) {
        const content = try host.fresh(bytes, .{ host, id, local.pending, @as(usize, saved.max_bytes) });
        defer host.allocator.free(content);
        const pending = try saved.decode(content);
        const source = try host.source.?.workspace();
        try source.client.validate(pending);
        try q.protocol.Ed25519.Signature.fromBytes(pending.signed.signature).verify(&try q.protocol.Growth.digest(pending.signed.request), source.client.key.public_key);
        try host.current();
        input = (try source.client.submit(pending)).position;
        try recovery.receipt(&reader, id, local.pending, input);
    }
    switch (try (try host.source.?.workspace()).client.observe(input)) {
        .pending => {},
        .committed => try recovery.processed(&reader, id, local.pending, 0),
        .rejected => try recovery.processed(&reader, id, local.pending, 1),
    }
}
/// A pass performs at most one native step. No result wait occupies the shared
/// account lane, and bounded indexed recovery proceeds without an HTTP client.
pub fn resumeOperation(host: *g.Session, id: u64) !api.Operation {
    defer if (!host.recovering) host.runtime.notifyExternal();
    // Registered uploads and Queue appends use their saved operation identities.
    // Each progress transition compares the original token revision. No shared
    // submission lock is needed while a registered worker is unavailable.
    const original = try host.fresh(load, .{ host, id });
    if (Registered.matches(original)) return Registered.inspect(host, original, true);
    try host.runtime.capture_mutex.lock(host.io);
    defer host.runtime.capture_mutex.unlock(host.io);
    const item = try host.fresh(load, .{ host, id });
    if (item.phase == .terminal) return status(host, id);
    const local = try host.fresh(state, .{ host, id });
    if (local.pending != 0) {
        try settle(host, id, local);
        return status(host, id);
    }
    const observed = try status(host, id);
    if (observed.phase == .terminal) {
        var reader = try host.observer.source();
        try ops.complete(&reader, id, switch (observed.outcome.?) {
            .applied => .applied,
            .cancelled => .cancelled,
            else => .rejected,
        });
        return observed;
    }
    var reader = try host.observer.source();
    if (try recovery.busy(&reader, item)) return observed;
    const source = try host.source.?.workspace();
    var arena: std.heap.ArenaAllocator = .init(host.allocator);
    defer arena.deinit();
    const content = try host.fresh(bytes, .{ host, id, @as(u64, 1), @as(usize, q.Bundle.max_bytes) });
    defer host.allocator.free(content);
    const bundle = try q.Bundle.decode(arena.allocator(), content);
    if (bundle.source.source == .table and bundle.source.source.table.historical != null) {
        // The saved route still belongs to this account/source policy, while
        // its accepted historical Table is independent of the configured live
        // schema. The bundle signature binds that complete original selection.
        try bundle.source.source.table.requireConnection(source.client.tables orelse return error.QuerySourceUnavailable);
    } else if (!std.mem.eql(u8, &try bundle.source.fingerprint(), &try source.definition.fingerprint())) return error.SqlOperationBindingChanged;
    // Cancellation first settles any published command. Once requested it
    // never resumes the upload or submits a new query execution.
    const pending = if (local.cancel == 1) try source.client.prepare(.{ .cancel = try namespace(item) }) else (try source.client.prepareNext(try namespace(item), bundle)) orelse return observed;
    var storage: [saved.max_bytes]u8 = undefined;
    try publish(host, id, local.records + 1, saved.format, try saved.encode(pending, &storage));
    try settle(host, id, try host.fresh(state, .{ host, id }));
    return status(host, id);
}
pub fn cancel(host: *g.Session, id: u64) !api.Operation {
    const item = try host.fresh(load, .{ host, id });
    if (Registered.matches(item)) try Registered.authorize(host, item);
    try host.fresh(g.DatabaseRuntime.cancel, .{ host.runtime, &host.observer, id });
    return status(host, id);
}

pub const Prepared = struct {
    id: u64,
    namespace: u64,
    arena: std.heap.ArenaAllocator,
    source: union(enum) { unified: q.Bundle, registered: Registered.Original },
    output: f.Types.Decoded,
    pub fn deinit(self: *Prepared) void {
        self.output.deinit();
        self.arena.deinit();
    }
};
pub fn prepareResult(host: *g.Session, id: u64) !Prepared {
    const item = try host.fresh(load, .{ host, id });
    const observed = try status(host, id);
    if (observed.phase != .terminal or observed.outcome != .applied) return error.IncompleteResult;
    var arena: std.heap.ArenaAllocator = .init(host.allocator);
    errdefer arena.deinit();
    if (Registered.matches(item)) {
        const original = try Registered.original(host, item, arena.allocator());
        const schema = try original.output_schema.decode(arena.allocator(), f.Types.max_encoding_bytes);
        const output = try f.Types.decode(host.allocator, schema);
        return .{ .id = id, .namespace = original.plan.prepared.request.slot.job.operation, .arena = arena, .source = .{ .registered = original }, .output = output };
    }
    const content = try host.fresh(bytes, .{ host, id, @as(u64, 1), @as(usize, q.Bundle.max_bytes) });
    defer host.allocator.free(content);
    const bundle = try q.Bundle.decode(arena.allocator(), content);
    var fields: [q.SourceDefinition.max_columns]f.Types.Field = undefined;
    return .{ .id = id, .namespace = try namespace(item), .arena = arena, .source = .{ .unified = bundle }, .output = try (try bundle.plan.outputSchema(&fields)).clone(host.allocator) };
}
pub fn validateResult(host: *g.Session, prepared: *Prepared) !void {
    _ = try host.fresh(load, .{ host, prepared.id });
    if (prepared.source == .unified) _ = try host.fresh(q.UnifiedClient.authorize, .{ &(try host.source.?.workspace()).client, prepared.source.unified.source });
    const observed = try status(host, prepared.id);
    if (observed.phase != .terminal or observed.outcome != .applied) return error.IncompleteResult;
}
pub const Read = struct {
    host: *g.Session,
    prepared: *Prepared,
    arena: std.heap.ArenaAllocator,
    page_arena: std.heap.ArenaAllocator,
    workspace: []u8,
    arrow: []u8,
    decoded: ?f.LogicalInspect.Batch = null,
    index: usize = 0,
    cursor: ?q.UnifiedResult.Cursor = null,
    registered_cursor: q.direct.RetainedTableResult.Access.Cursor = .{},
    complete: bool = false,
    basis: ?q.Basis = null,
    table_basis: ?q.TableSource.Basis = null,
    pair_basis: ?[2]f.Relational.Cut = null,
    document_basis: ?g.catalog.DirectDocumentData.ReadReceipt = null,
    kv_basis: ?g.results.Observation.KVPrefix = null,
    pub fn init(host: *g.Session, prepared: *Prepared) !Read {
        try validateResult(host, prepared);
        var arena: std.heap.ArenaAllocator = .init(host.allocator);
        errdefer arena.deinit();
        const workspace = try arena.allocator().alloc(u8, f.LogicalArrow.working_bytes);
        const arrow = try arena.allocator().alloc(u8, f.LogicalArrow.segment_bytes);
        return .{ .host = host, .prepared = prepared, .arena = arena, .page_arena = .init(host.allocator), .workspace = workspace, .arrow = arrow };
    }
    pub fn deinit(self: *Read) void {
        if (self.decoded) |*decoded| decoded.deinit();
        self.page_arena.deinit();
        self.arena.deinit();
    }
    fn page(self: *Read) !q.UnifiedResult.Page {
        // A retained page is addressed by the original manifest and cursor.
        // Repeating its reads cannot execute SQL or advance that cursor. Drop
        // all failed-attempt allocations before retrying current authorization
        // and the same immutable page; publish progress only after validation.
        _ = self.page_arena.reset(.free_all);
        self.decoded = @as(f.LogicalInspect.Batch, undefined);
        return (try self.host.source.?.workspace()).client.page(self.prepared.namespace, self.cursor, self.page_arena.allocator(), self.workspace, self.arrow, &self.decoded.?) catch |err| {
            // page owns error cleanup; only a successful decode is live.
            self.decoded = null;
            return err;
        };
    }
    fn registeredPage(self: *Read) !void {
        _ = self.page_arena.reset(.retain_capacity);
        const host = self.host;
        const route = try Registered.configuration(host);
        const original = self.prepared.source.registered;
        const caller = try original.requester(host);
        const job = original.plan.prepared;
        var reader: q.direct.RetainedResultService.Reader = .{ .slot = job.request.slot, .sources = original.sources(), .cursor = self.registered_cursor };
        var endpoint = q.wire.Client.init(host.allocator, host.io, route.url);
        defer endpoint.deinit();
        endpoint.timeout_ms = host.config.request_timeout_ms;
        const acquired = try reader.next(caller, &endpoint, self.page_arena.allocator(), self.workspace);
        if (!std.meta.eql(try self.prepared.output.type.fingerprint(), acquired.schema)) return error.SourceChanged;
        if (job.request.vector) |vector| {
            const commitments = acquired.commitments orelse return error.MissingResultObservation;
            const schemas = [2][32]u8{ original.plan.source_schema, (original.plan.second orelse return error.SourceChanged).schema };
            var cuts: [2]f.Relational.Cut = undefined;
            for (&cuts, vector.members, commitments, schemas) |*cut, member, commitment, schema| {
                const binding = member.grant.binding;
                if (binding.selection != .exact or binding.kv_prefix != null or binding.document != null) return error.SourceChanged;
                const object = binding.interpretation.object;
                cut.* = .{ .domain = .{ .table_partition = .{ .branch = object.branch, .object = object.object, .partition = binding.expected.partition } }, .resource = object.scope.resource, .revision = binding.expected.next_lsn, .commitment = commitment, .schema = schema };
            }
            self.pair_basis = cuts;
        } else if (original.plan.statement.document) |document| {
            // Original-outcome lookup also works after release. Reopening a new
            // pin here could silently substitute a later Document cut.
            const response = try q.direct.DirectDocumentRetention.call(caller, .{ .original = document.acquisition.work() });
            defer response.deinit();
            const receipt = response.value.result.document_data.receipt orelse return error.MissingResultObservation;
            const retained: q.direct.DirectDocumentRetention.Retained = .{ .receipt = try g.catalog.DirectDocumentData.ReadReceipt.fromOriginal(document.acquisition.work(), receipt), .authority = job.authority };
            if (!std.meta.eql(try retained.fingerprint(job.request.admission), acquired.basis)) return error.SourceChanged;
            self.document_basis = retained.receipt;
        } else if (job.request.admission.binding.kv_prefix) |prefix| {
            const grant = job.request.admission.binding;
            self.kv_basis = .{ .interpretation = grant.interpretation, .accepted = grant.expected, .prefix = prefix, .schema = original.plan.source_schema, .commitment = acquired.basis };
        } else {
            const grant = job.request.admission.binding;
            self.basis = .{ .cut = .{ .kind = .table, .resource = grant.interpretation.object.scope.resource, .position = .{ .table = acquired.basis } }, .contract = grant.interpretation.digest, .schema = original.plan.source_schema };
        }
        self.decoded = try f.LogicalInspect.decode(self.page_arena.allocator(), self.prepared.output.type, acquired.arrow, acquired.rows, self.workspace);
        self.registered_cursor = reader.cursor;
        self.complete = reader.cursor.done;
    }

    pub fn next(self: *Read, maximum: u8) !g.ReadBatch {
        try validateResult(self.host, self.prepared);
        var result: g.ReadBatch = .{};
        while (self.decoded == null or self.index == self.decoded.?.rows.len) {
            if (self.decoded) |*decoded| decoded.deinit();
            self.decoded = null;
            self.index = 0;
            _ = self.page_arena.reset(.free_all);
            if (self.complete) {
                result.complete = true;
                return result;
            }
            if (self.prepared.source == .registered) {
                try self.host.fresh(registeredPage, .{self});
            } else {
                const acquired = try self.host.fresh(page, .{self});
                self.cursor = acquired.next;
                self.basis = acquired.basis;
                self.table_basis = acquired.table_basis;
                self.complete = acquired.next == null;
            }
        }
        const count = @min(maximum, self.decoded.?.rows.len - self.index);
        for (result.rows[0..count], self.decoded.?.rows[self.index..][0..count]) |*to, row| to.* = row.cells;
        self.index += count;
        result.len = @intCast(count);
        result.complete = self.complete and self.index == self.decoded.?.rows.len;
        return result;
    }
};
