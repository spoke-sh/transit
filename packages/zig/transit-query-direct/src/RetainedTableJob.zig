//! Drive an explicitly selected finite Table job. No worker state is required
//! to recover an accepted upload, pin, result or closure on a fresh process.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const Input = q.RetainedTableInput;
const Result = q.RetainedTableResult;
pub const Binding = struct {
    connection: c.DirectTableProtocol.Connection,
    slot: Input.Slot,
    page_rows: u8 = q.DirectTableQuery.Batch.max_rows,
};

pub fn run(client: c.DirectTableClient, binding: Binding, admission: ?c.DirectReadDelegation) !Result.Phase {
    _ = try binding.slot.purpose();
    const store = binding.slot.upload orelse return error.MissingQueryUpload;
    try binding.connection.object(binding.slot.store.object);
    try binding.connection.object(store.object);
    if (!std.meta.eql(binding.connection, client.connection) or binding.page_rows == 0 or binding.page_rows > q.DirectTableQuery.Batch.max_rows) return error.InvalidQueryRequest;
    const input: Input = .{ .slot = binding.slot, .worker = client };
    const upload: q.RetainedSelectUpload = .{ .slot = binding.slot, .store = store, .client = client };
    var arena: std.heap.ArenaAllocator = .init(client.allocator);
    defer arena.deinit();
    var phase = try input.inspect(&arena);
    var request: ?q.RetainedTableSelect.Request = null;
    if (phase == null) {
        request = try upload.request(&arena);
        const grant = admission orelse return error.MissingQueryAdmission;
        try request.?.requireSource(grant);
        phase = try input.prepareSource(&arena, grant, if (request.?.document) |doc| doc.acquisition else null);
    } else if (admission) |grant| {
        // Inspect immutable equality locally. A terminal restart does not need
        // a fresh delegation, access to the upload, or renewed source rights.
        try input.requireAdmission(&arena, grant);
    }
    const current = try Result.phase(input, &arena);
    if (current) |result| if (result != .running) return settle(input, &arena, result);
    if (phase == .closing or phase == .closed) return error.IncompleteQueryResult;
    if (request == null) {
        request = try upload.request(&arena);
        try request.?.requireSource(try input.admission(&arena));
    }
    if (phase == .acquiring) _ = input.acquireSource(&arena) catch |err| return resolve(input, &arena, err);
    var writer = Result.Writer.open(input, request.?, binding.page_rows) catch |err| return resolve(input, &arena, err);
    defer writer.deinit();
    while (true) {
        writer.prepare() catch |err| return resolve(input, &arena, err);
        const complete = writer.commit() catch |err| return resolve(input, &arena, err);
        if (complete) return settle(input, &arena, .complete);
    }
}

fn resolve(input: Input, arena: *std.heap.ArenaAllocator, err: anyerror) anyerror!Result.Phase {
    const observed = (Result.phase(input, arena) catch return err) orelse return err;
    if (observed == .running) return err;
    return settle(input, arena, observed);
}

fn settle(input: Input, arena: *std.heap.ArenaAllocator, phase: Result.Phase) !Result.Phase {
    _ = try input.beginClose(arena);
    try input.settle(arena);
    return phase;
}
