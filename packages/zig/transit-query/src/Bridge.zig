//! Owned foreign query operations over the signed shared Zig client. No native
//! handle is recovery state; prepared bytes and cursors belong to the caller.
const std = @import("std");
const c = @import("Values.zig");
pub const q = c.query;
const a = q.fuze.NeutralEncoding;
const m = q.fuze.Unified;
const p = q.protocol;
const Allocator = std.mem.Allocator;
pub const Command = union(enum) {
    initialize,
    begin: p.Value,
    part: struct { namespace: []const u8, ordinal: u32, second: bool, bytes: []const u8 },
    seal: []const u8,
    prepare: []const u8,
    activate: []const u8,
    submit: []const u8,
    cancel: []const u8,
    collect: []const u8,
    retire: []const u8,
    retry_cleanup: struct { namespace: []const u8, authorization: ?q.catalog.DirectReadDelegation.Closure = null },
    pub fn native(self: Command, alloc: Allocator) !q.UnifiedRequest.Command {
        const result: q.UnifiedRequest.Command = switch (self) {
            .initialize => .initialize,
            .begin => |v| .{ .begin = try q.station.PublicationReference.decode(v) },
            .part => |v| .{ .part = .{ .namespace = try c.unsigned(v.namespace), .ordinal = v.ordinal, .second = v.second, .bytes = try c.unhex(alloc, v.bytes, q.UnifiedRequest.part_bytes) } },
            .retry_cleanup => |v| .{ .retry_cleanup = .{ .namespace = try c.unsigned(v.namespace), .authorization = v.authorization } },
            inline else => |v, tag| @unionInit(q.UnifiedRequest.Command, @tagName(tag), try c.unsigned(v)),
        };
        _ = try result.encode();
        return result;
    }
};
pub const Action = union(enum) {
    relational: q.RelationalBridge.Action,
    retained: q.direct.RetainedResultBridge.Action,
    capabilities,
    sql_capabilities,
    describe: c.Source,
    table: struct { namespace: u64, name: []const u8 },
    inspect: q.SqlInspection.Request,
    compile: q.SqlCompilation.Request,
    /// Seal a newly constructed canonical bundle once. Saved/accepted bundles
    /// already carry their proof and must never be resigned during recovery.
    authorize: struct { bundle: []const u8, capture: ?c.Capture = null },
    refresh: struct { template: []const u8, operation: []const u8 },
    cleanup: struct { namespace: []const u8, bundle: []const u8 },
    prepare: Command,
    next: struct { namespace: []const u8, bundle: []const u8, prepare_only: bool = false },
    submit: []const u8,
    observe: u64,
    status: []const u8,
    page: struct { namespace: []const u8, cursor: ?[]const u8 = null },
};
pub const Description = struct {
    capabilities: q.UnifiedClient.Capabilities,
    source: c.Source,
    resource_revision: u64,
    policy_revision: []const u8,
    limits: c.Limits,
    active: ?[]const u8,
};
pub const Table = struct {
    source: c.Source,
    schema: q.catalog.TableValues.Schema,
    expected: struct { partition: []const u8, next_lsn: []const u8 },
};
/// Resolve through the existing direct owner. This inspection acquires no pin
/// and admits no query; capture later checks the exact returned frontier.
fn table(alloc: Allocator, client: *q.UnifiedClient, namespace: u64, name: []const u8) !?Table {
    const direct = client.tables orelse return error.QuerySourceUnavailable;
    const response = try direct.call(.{ .lookup = .{ .namespace = namespace, .name = name } });
    defer response.deinit();
    const definition = response.value.result.lookup orelse return null;
    var source = try q.TableSource.from(alloc, direct.connection, definition);
    defer source.deinit();
    const bytes = try definition.schema.decode(alloc, q.fuze.TableSchema.max_bytes);
    defer alloc.free(bytes);
    var schema = try q.fuze.TableSchema.decode(alloc, bytes);
    defer schema.deinit();
    const result: Table = .{
        .source = try c.Source.fromNative(alloc, .{ .resource = direct.connection.scope.resource, .source = .{ .table = source.source } }),
        .schema = try q.fuze.TableSchemaJson.foreignInto(alloc, schema.schema),
        .expected = .{ .partition = try a.decimal(alloc, definition.position.partition), .next_lsn = try a.decimal(alloc, definition.position.next_lsn) },
    };
    try source.source.checkDefinition(direct);
    return result;
}
pub const Failure = struct {
    code: q.QueryFailure.Code,
    stage: q.QueryFailure.Stage,
    dimension: q.QueryFailure.Dimension,
    limit: []const u8,
    observed: []const u8,
    pub fn fromNative(alloc: Allocator, value: q.QueryFailure) !Failure {
        try value.validate();
        return .{ .code = value.code, .stage = value.stage, .dimension = value.dimension, .limit = try a.decimal(alloc, value.limit), .observed = try a.decimal(alloc, value.observed) };
    }
};
pub const Status = struct {
    reference: p.Value,
    phase: q.UnifiedRequest.Phase,
    correlation: []const u8,
    manifest: ?p.Value,
    collected: bool,
    failure: ?Failure,
    diagnostic: ?p.Diagnostic,
    pub fn fromNative(alloc: Allocator, value: q.UnifiedRequest.Status) !Status {
        return .{ .reference = try value.reference.encode(), .phase = value.phase, .correlation = try a.decimal(alloc, value.correlation), .manifest = if (value.manifest) |ref| try ref.encode() else null, .collected = value.collected, .failure = if (value.failure) |failure| try Failure.fromNative(alloc, failure) else null, .diagnostic = try statusDiagnostic(value) };
    }
};
pub fn statusDiagnostic(value: q.UnifiedRequest.Status) !?p.Diagnostic {
    _ = try value.encode();
    if (value.failure) |failure| return try failure.diagnostic(value.reference.namespace, value.phase);
    if (value.phase != .cancelled and value.phase != .retired) return null;
    var result = try p.Diagnostic.init(if (value.phase == .cancelled) "query.cancelled" else "query.retired", .lifecycle, .control, if (value.phase == .cancelled) .cancelled else .retired, .domain_status, if (value.phase == .cancelled) "The saved query wait was cancelled; previously disclosed results remain disclosed." else "The saved query was retired; its result is no longer available through this request.");
    result.identity = .{ .domain = .query, .id = .init(value.reference.namespace) };
    try result.action(.inspect_status);
    return result;
}
pub const Manifest = struct {
    job: u64,
    source: q.UnifiedRecords.Retention,
    requester: u64,
    correlation: []const u8,
    policy_revision: []const u8,
    request: p.Value,
    basis: q.Basis,
    table_position: ?q.TablePosition,
    plan: [32]u8,
    pages: []const u8,
    scanned: []const u8,
    selected: []const u8,
    value_count: []const u8,
    segments: []const u8,
    rows: []const u8,
    bytes: []const u8,
    sum: ?[]const u8,
    finished: @FieldType(q.fuze.LogicalStream.Progress, "finished"),
    chain: [32]u8,
    pub fn fromNative(alloc: Allocator, value: q.UnifiedRecords.Manifest, basis: q.Basis, table_position: ?q.TablePosition) !Manifest {
        const progress = value.checkpoint.progress;
        return .{ .job = value.job.id, .source = value.job.source, .requester = value.job.destination, .correlation = try a.decimal(alloc, value.job.correlation), .policy_revision = try a.decimal(alloc, value.job.policy_revision), .request = try value.job.request.encode(), .basis = basis, .table_position = table_position, .plan = progress.plan, .pages = try a.decimal(alloc, progress.pages), .scanned = try a.decimal(alloc, progress.counters.scanned), .selected = try a.decimal(alloc, progress.counters.selected), .value_count = try a.decimal(alloc, progress.counters.value_count), .segments = try a.decimal(alloc, progress.segments), .rows = try a.decimal(alloc, progress.rows), .bytes = try a.decimal(alloc, value.checkpoint.bytes), .sum = if (progress.counters.sum) |sum| try a.decimal(alloc, sum) else null, .finished = progress.finished, .chain = value.checkpoint.chain };
    }
};
pub const Page = struct {
    manifest: Manifest,
    columns: []const c.Column,
    ordinal: []const u8,
    rows: u8,
    ipc: []const u8,
    next: ?[]const u8,
};
pub const Result = union(enum) {
    relational: q.RelationalBridge.Result,
    retained: q.direct.RetainedResultBridge.Result,
    capabilities: q.UnifiedClient.Capabilities,
    sql_capabilities: q.SqlCompilation.Capabilities,
    description: Description,
    table: ?Table,
    inspection: q.SqlInspection.Result,
    compiled: q.SqlCompilation.Result,
    authorized: []const u8,
    prepared: ?[]const u8,
    receipt: p.Receipt,
    observation: q.UnifiedClient.Observation,
    status: ?Status,
    page: Page,
};
pub fn prepared(alloc: Allocator, bytes: []const u8) !q.UnifiedClient.Prepared {
    if (bytes.len == 0 or bytes.len > 8192) return error.InvalidQueryRequest;
    const parsed = c.parse(q.UnifiedClient.Prepared, alloc, bytes) catch |err| return if (err == error.OutOfMemory) err else error.InvalidQueryRequest;
    if (!std.mem.eql(u8, bytes, try std.json.Stringify.valueAlloc(alloc, parsed.value, .{}))) return error.InvalidQueryRequest;
    return parsed.value;
}
fn cursor(alloc: Allocator, bytes: []const u8) !q.UnifiedResult.Cursor {
    if (bytes.len == 0 or bytes.len > 4096) return error.InvalidQueryCursor;
    const parsed = c.parse(q.UnifiedResult.Cursor, alloc, bytes) catch |err| return if (err == error.OutOfMemory) err else error.InvalidQueryCursor;
    if (!std.mem.eql(u8, bytes, try std.json.Stringify.valueAlloc(alloc, parsed.value, .{}))) return error.InvalidQueryCursor;
    return parsed.value;
}
pub fn apply(alloc: Allocator, client: *q.UnifiedClient, action: Action) !Result {
    return applyDiagnostic(alloc, client, action, null);
}
pub fn applyDiagnostic(alloc: Allocator, client: *q.UnifiedClient, action: Action, detail: ?*q.fuze.Sql.Binding) !Result {
    if (detail) |value| value.* = .{};
    switch (action) {
        .relational, .retained => return error.QueryInterfaceUnavailable,
        .capabilities => return .{ .capabilities = .{} },
        .table => |request| return .{ .table = try table(alloc, client, request.namespace, request.name) },
        .sql_capabilities => return .{ .sql_capabilities = .{} },
        .inspect => |request| return .{ .inspection = try q.SqlInspection.applyDiagnostic(alloc, client, request, detail) },
        .compile => |request| return .{ .compiled = try q.SqlCompilation.applyDiagnostic(alloc, client, request, detail) },
        .authorize => |request| {
            const description = try q.Bundle.decode(alloc, try c.unhex(alloc, request.bundle, q.Bundle.max_bytes));
            if (description.authorization != null) return error.QueryAlreadyAuthorized;
            const current = try client.describe(description.source);
            if (!current.limits.permits(description.limits)) return error.QueryBudgetExceeded;
            const bundle = if (request.capture) |capture|
                try client.authorizeCapture(description, try capture.native())
            else
                try client.authorizeBundle(description);
            var bytes: [q.Bundle.max_bytes]u8 = undefined;
            return .{ .authorized = try a.hex(alloc, try bundle.encode(&bytes)) };
        },
        .refresh => |request| {
            const bundle = try client.authorizeRefresh(alloc, try c.unsigned(request.template), try c.unsigned(request.operation));
            var bytes: [q.Bundle.max_bytes]u8 = undefined;
            return .{ .authorized = try a.hex(alloc, try bundle.encode(&bytes)) };
        },
        .cleanup => |request| {
            const bundle = try q.Bundle.decode(alloc, try c.unhex(alloc, request.bundle, q.Bundle.max_bytes));
            return .{ .prepared = try std.json.Stringify.valueAlloc(alloc, try client.prepareCleanup(try c.unsigned(request.namespace), bundle), .{}) };
        },
        .describe => |v| {
            const result = try client.describe(try v.native(alloc));
            return .{ .description = .{ .capabilities = result.capabilities, .source = try c.Source.fromNative(alloc, result.definition), .resource_revision = result.resource_revision, .policy_revision = try a.decimal(alloc, result.policy_revision), .limits = try c.Limits.fromNative(alloc, result.limits), .active = if (result.active) |id| try a.decimal(alloc, id) else null } };
        },
        .prepare => |v| return .{ .prepared = try std.json.Stringify.valueAlloc(alloc, try client.prepare(try v.native(alloc)), .{}) },
        .next => |v| {
            const bundle = try q.Bundle.decode(alloc, try c.unhex(alloc, v.bundle, q.Bundle.max_bytes));
            const namespace = try c.unsigned(v.namespace);
            const next = if (v.prepare_only) try client.prepareTemplateNext(namespace, bundle) else try client.prepareNext(namespace, bundle);
            return .{ .prepared = if (next) |value| try std.json.Stringify.valueAlloc(alloc, value, .{}) else null };
        },
        .submit => |v| return .{ .receipt = try client.submit(try prepared(alloc, v)) },
        .observe => |v| return .{ .observation = try client.observe(v) },
        .status => |v| return .{ .status = if (try client.status(try c.unsigned(v))) |value| try Status.fromNative(alloc, value) else null },
        .page => |v| {
            const previous = if (v.cursor) |bytes| try cursor(alloc, bytes) else null;
            const workspace = try alloc.alloc(u8, m.Arrow.working_bytes);
            const output = try alloc.alloc(u8, m.Arrow.segment_bytes);
            var decoded: q.fuze.LogicalInspect.Batch = undefined;
            const result = try client.page(try c.unsigned(v.namespace), previous, alloc, workspace, output, &decoded);
            defer decoded.deinit();
            return .{ .page = .{ .manifest = try Manifest.fromNative(alloc, result.manifest, result.basis, result.table_position), .columns = try c.foreignColumns(alloc, result.schema), .ordinal = try a.decimal(alloc, if (previous) |old| old.ordinal else 0), .rows = @intCast(decoded.rows.len), .ipc = try a.hex(alloc, result.arrow), .next = if (result.next) |value| try std.json.Stringify.valueAlloc(alloc, value, .{}) else null } };
        },
    }
}
