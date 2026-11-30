//! Signed operator operations for the declared account. Persist the queue
//! operation and destination before calling enqueue again after a lost reply.
const std = @import("std");
const station = @import("transit_station");
const c = station.catalog;
const p = station.protocol;
const wire = c.client;
const App = @import("AccountBehavior.zig");

pub fn run(init: std.process.Init, path: []const u8, comptime access: enum { read, command }, comptime Config: type, comptime perform: anytype) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, path, arena.allocator(), .limited(wire.max_body));
    const config = (try p.Json.parseFromSlice(Config, arena.allocator(), bytes)).value;
    if (config.definition != p.Growth.current_definition) return error.IncompatibleContract;
    var key = try wire.readKey(init.gpa, init.io, config.seed_file);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&key));
    var transport = wire.Client.init(init.gpa, init.io, config.url);
    defer transport.deinit();
    transport.timeout_ms = 30000;
    const client: c.DirectTableClient = .{ .allocator = init.gpa, .authority = &transport, .service = &transport, .connection = config.connection, .key = key };
    if (Config == @import("Declarations.zig").Config or Config == @import("Declarations.zig").ResourcePlan) (try client.call(.initialize)).deinit();
    // These two commands only observe their original definitions or saved job.
    // A refused read can restart from the beginning before anything is printed.
    if (access == .read) {
        const io = init.io;
        var output: std.heap.ArenaAllocator = .init(init.gpa);
        defer output.deinit();
        var attempt: u2 = 0;
        while (true) {
            _ = output.reset(.retain_capacity);
            const observed = perform(&output, client, config) catch |err| {
                const unavailable = err == error.LedgerPositionChanged or (wire.Client.unavailable(err) and err != error.AuthorityTransportDenied);
                const retry = err == error.LedgerPositionChanged or (err == error.AuthorityUnavailable and
                    (transport.last_rejection == .HttpCapacity or transport.last_rejection == .ControlCapacity));
                if (attempt == 3 or !retry) return if (unavailable) error.LedgerObservationUnavailable else err;
                try io.sleep(.fromMilliseconds(@as(u32, 100) << attempt), .awake);
                attempt += 1;
                continue;
            };
            // Keep the observation alive until serialization completes.
            return print(io, observed);
        }
    }
    try print(init.io, try perform(&arena, client, config));
}
fn print(io: std.Io, result: anytype) !void {
    var buffer: [8192]u8 = undefined;
    var output = std.Io.File.stdout().writer(io, &buffer);
    var encoded: std.json.Stringify = .{ .writer = &output.interface };
    try p.Json.write(result, &encoded);
    try output.interface.writeByte('\n');
    try output.interface.flush();
}

pub const Enqueue = struct {
    definition: p.Growth.Definition,
    url: []const u8,
    seed_file: []const u8,
    connection: c.DirectTableProtocol.Connection,
    destination: App.Mailbox,
    operation: u64,
    payload: []const u8,
};

pub fn enqueue(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, config: Enqueue) !p.StreamQueue.AppendReceipt {
    const destination = config.destination;
    try c.Model.nativeId(destination.pid);
    try destination.inbox.validate();
    const operation: p.DataLifecycle.Operation = .{ .scope = config.connection.scope, .principal = config.connection.principal, .operation = config.operation };
    try operation.validate();
    const envelope: station.Envelope = .{ .kind = .cast, .payload = config.payload };
    const bytes = try envelope.encodeAlloc(arena.allocator());
    const cells = [_]c.fuze.Types.Values.Cell{ .{ .value = .{ .atom = .{ .signed = destination.pid } } }, .{ .value = .{ .atom = .{ .bytes = bytes } } } };
    const buffer = try arena.allocator().alloc(u8, c.storage.LogBatch.header_bytes + c.storage.LogBatch.row_header_bytes + c.fuze.TableRow.max_bytes);
    const payload = try c.storage.LogBatch.encode(station.Runner.logSchema(destination.inbox.interpretation.object.object), operation, .queue, &.{.{ .cells = &cells }}, buffer);
    const append: p.StreamQueue.Append = .{ .target = destination.inbox, .operation = operation, .kind = .queue, .producer = null, .rows = 1, .payload = c.storage.LogBatch.content(payload) };
    const work: c.DirectQueueMutation.Request = .{ .enqueue = append };
    const submit: c.DirectQueueClient.Action = .{ .mutate = .{ .work = work, .payload = payload } };
    var action = submit;
    var attempt: u2 = 0;
    while (true) {
        const result = c.DirectQueueClient.applyAfterReplay(arena, client, action) catch |err| {
            if (attempt == 3 or !wire.Client.unavailable(err) or err == error.AuthorityTransportDenied) return err;
            try client.service.http.io.sleep(.fromMilliseconds(@as(u32, 100) << attempt), .awake);
            attempt += 1;
            action = .{ .operation = work };
            continue;
        };
        if (result != .operation) return error.LedgerEnqueueUnresolved;
        const original = result.operation orelse {
            if (action != .operation) return error.LedgerEnqueueUnresolved;
            action = submit;
            continue;
        };
        if (original != .enqueue) return error.LedgerEnqueueUnresolved;
        try original.enqueue.requireAppend(append);
        return original.enqueue;
    }
}

pub const Inspect = struct {
    definition: p.Growth.Definition,
    url: []const u8,
    seed_file: []const u8,
    connection: c.DirectTableProtocol.Connection,
    namespace: u64,
    table: p.DataLifecycle.Definition,
    requester_state: p.DataLifecycle.Definition,
    coordinator_state: p.DataLifecycle.Definition,
    ledger_pid: u64,
};

const Observation = struct {
    table: p.DataLifecycle.Definition,
    position: p.DataLifecycle.Position,
    balance: ?i64,
    answer: ?[]const u8,
    route: ?station.Registry.Binding,
    child: ?station.Supervisor.Child,
};

pub fn inspect(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, config: Inspect) !Observation {
    const a = arena.allocator();
    const lookup = try client.call(.{ .lookup = .{ .namespace = config.namespace, .name = "ledger" } });
    defer lookup.deinit();
    const table = lookup.value.result.lookup orelse return error.LedgerDefinitionChanged;
    if (!std.meta.eql(table.interpretation.interpretation, config.table)) return error.LedgerDefinitionChanged;
    var schema = try c.CatalogDefinition.decodeSchema(a, table.schema);
    defer schema.deinit();
    var buffer: [c.fuze.Collation.max_sort_key_bytes]u8 = undefined;
    const key = try c.DirectTransactionReader.encodeKey(schema.schema, &.{.{ .value = .{ .atom = .{ .signed = 1 } } }}, &buffer);
    const response = client.call(.{ .read_current = .{ .namespace = config.namespace, .interpretation = config.table, .expected = table.position, .selection = .{ .key = try c.DirectTableProtocol.Binary.encode(a, key) } } }) catch |err| {
        // The point read checks the observed Table position. A concurrent
        // accepted update requires a fresh lookup before reading the balance.
        if (err == error.Conflict) return error.LedgerPositionChanged;
        return err;
    };
    defer response.deinit();
    const balance = if (response.value.result.current_read.selection.key) |row| value: {
        var decoded = try c.fuze.TableRow.decode(a, schema.schema, try row.decode(a, c.fuze.TableRow.max_bytes));
        defer decoded.deinit();
        break :value try App.amount(decoded.row().cells);
    } else null;
    const KV = c.DirectKVClient;
    const answer = try KV.readBinaryRow(arena, client, config.requester_state, "answer");
    const route = try KV.readBinaryRow(arena, client, config.requester_state, "last-route");
    const child = try KV.readBinaryRow(arena, client, config.coordinator_state, &station.Supervisor.key(config.ledger_pid));
    return .{
        .table = config.table,
        .position = table.position,
        .balance = balance,
        .answer = answer.bytes,
        .route = if (route.bytes) |bytes| try station.Registry.Binding.decode(bytes) else null,
        .child = if (child.bytes) |bytes| try station.Supervisor.Child.decode(bytes) else null,
    };
}
