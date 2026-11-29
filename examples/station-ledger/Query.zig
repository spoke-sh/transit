//! The caller saves the exact delegated Table cut before submitting the SELECT.
//! Replacement uses the same upload, Queue operation and signed result cursor.
const std = @import("std");
const q = @import("transit_query_direct");
const c = q.catalog;
const p = q.protocol;
const d = p.DataLifecycle;
const Queue = q.RetainedTableQueue;
const Access = q.RetainedTableResult.Access;
const statement: q.RetainedTableSelect.Request = .{
    .name = "ledger",
    .sql = "SELECT * FROM ledger WHERE id = 1",
    .limits = .{ .requests = 64, .rows = 2, .result_bytes = 65536 },
};
pub const Prepare = struct {
    definition: p.Growth.Definition,
    url: []const u8,
    seed_file: []const u8,
    connection: c.DirectTableProtocol.Connection,
    endpoint: []const u8,
    namespace: u64,
    table: d.Definition,
    registration: Queue,
    operation: u64,
};
pub const Saved = struct {
    definition: p.Growth.Definition,
    url: []const u8,
    seed_file: []const u8,
    connection: c.DirectTableProtocol.Connection,
    endpoint: []const u8,
    registration: Queue,
    request: Queue.Request,
    enqueue: d.Operation,
    authority: c.DirectReadAuthority,
};

pub fn prepare(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, cfg: Prepare) !Saved {
    try cfg.registration.validate();
    if (cfg.operation == 0 or cfg.operation > p.max_counter - 2) return error.InvalidLedgerBinding;
    const lookup = try client.call(.{ .lookup = .{ .namespace = cfg.namespace, .name = statement.name } });
    defer lookup.deinit();
    const table = lookup.value.result.lookup orelse return error.LedgerDefinitionChanged;
    if (!std.meta.eql(table.interpretation.interpretation, cfg.table)) return error.LedgerDefinitionChanged;
    const job: d.Operation = .{ .scope = cfg.connection.scope, .principal = cfg.connection.principal, .operation = cfg.operation };
    const slot: q.RetainedTableInput.Slot = .{ .definition = cfg.definition, .store = cfg.registration.store, .upload = cfg.registration.upload, .job = job, .source = 0, .request = try statement.commitment(arena.allocator()) };
    var pin_owner = job;
    pin_owner.operation += 1;
    const grant = try c.DirectReadDelegation.prepare(client, .{ .definition = cfg.definition, .connection = client.connection, .executor = cfg.registration.connection.principal, .interpretation = cfg.table, .expected = table.position, .selection = .current, .owner = pin_owner, .retention = .snapshot, .purpose = try slot.purpose() });
    const description = try client.call(.describe);
    defer description.deinit();
    const policy = description.value.result.description.authority;
    var append = job;
    append.operation += 2;
    return .{ .definition = cfg.definition, .connection = cfg.connection, .url = cfg.url, .seed_file = cfg.seed_file, .endpoint = cfg.endpoint, .registration = cfg.registration, .request = .{ .slot = slot, .admission = grant }, .enqueue = append, .authority = .{ .database = policy.database, .schema = policy.initial_schema_authority, .table = table.authorization } };
}

pub fn submit(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, cfg: Saved) !p.StreamQueue.AppendReceipt {
    const slot = cfg.request.slot;
    if (!std.meta.eql(slot.request, try statement.commitment(arena.allocator()))) return error.QueryIdentityMismatch;
    const upload: q.RetainedSelectUpload = .{ .client = client, .store = cfg.registration.upload, .slot = slot };
    _ = try upload.begin(arena, try statement.descriptor());
    _ = try upload.append(arena, 0, statement.sql);
    _ = try upload.seal(arena);
    return cfg.registration.enqueue(arena, client, cfg.enqueue, cfg.request);
}

const Observation = struct { job: d.Operation, basis: [32]u8, rows: u64, balance: ?i64 };

pub fn result(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, cfg: Saved) !Observation {
    const a = arena.allocator();
    const slot = cfg.request.slot;
    var endpoint = c.client.Client.init(client.allocator, client.authority.http.io, cfg.endpoint);
    defer endpoint.deinit();
    endpoint.timeout_ms = 30000;
    const workspace = try a.alloc(u8, q.fuze.LogicalArrow.working_bytes);
    var cursor: Access.Cursor = .{};
    var balance: ?i64 = null;
    // At most one primary-key row and its (possibly empty) terminal page.
    for (0..2) |_| {
        const request: q.RetainedResultService.Request = .{ .slot = slot, .access = try Access.read(client, slot, cursor, cfg.authority, .table), .action = .{ .read = cursor } };
        const response = try request.send(&endpoint);
        defer response.deinit();
        const page = response.value.outcome.page;
        const bytes = try page.decode(a, workspace, slot, cursor);
        var schema = try q.fuze.LogicalInspect.infer(a, bytes, workspace);
        defer schema.deinit();
        var batch = try q.fuze.LogicalInspect.decode(a, schema.descriptor.type, bytes, page.rows, workspace);
        defer batch.deinit();
        for (batch.rows) |row| {
            if (balance != null) return error.InvalidLedgerValue;
            balance = try @import("AccountBehavior.zig").amount(row.cells);
        }
        if (page.total) |total| {
            if (total != @intFromBool(balance != null)) return error.IncompleteQueryResult;
            return .{ .job = slot.job, .basis = page.basis, .rows = total, .balance = balance };
        }
        cursor = page.cursor;
    }
    return error.IncompleteQueryResult;
}
