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

pub const Workspace = struct { io: std.Io, path: []const u8 };
pub const VectorAdmission = struct {
    members: []const Input.Admission,
    access: Input.Vector.Access,

    pub fn requireSelection(self: VectorAdmission, request: q.RetainedTableSelect.Request) !void {
        const selected = request.vector orelse return error.QueryIdentityMismatch;
        if (selected.sources.len != self.members.len) return error.InvalidRelationalSources;
        for (selected.sources, self.members) |source, member| {
            const prefix: ?[32]u8 = if (source.prefix) |value| try c.DirectKV.Prefix.signedPrefix(value) else null;
            if (member.document != null or member.grant.binding.document != null or
                !std.meta.eql(member.grant.binding.kv_prefix, prefix)) return error.QueryIdentityMismatch;
        }
    }
};

pub fn run(client: c.DirectTableClient, binding: Binding, admission: ?c.DirectReadDelegation) !Result.Phase {
    return runIn(client, binding, admission, null, null);
}

pub fn runIn(client: c.DirectTableClient, binding: Binding, admission: ?c.DirectReadDelegation, additional: ?VectorAdmission, workspace: ?Workspace) !Result.Phase {
    _ = try binding.slot.purpose();
    const store = binding.slot.upload orelse return error.MissingQueryUpload;
    try binding.connection.object(binding.slot.store.object);
    try binding.connection.object(store.object);
    if (!std.meta.eql(binding.connection, client.connection) or binding.page_rows == 0 or binding.page_rows > q.DirectTableQuery.Batch.max_rows) return error.InvalidQueryRequest;
    const input: Input = .{ .slot = binding.slot, .worker = client };
    const upload: q.RetainedSelectUpload = .{ .slot = binding.slot, .store = store, .client = client };
    var arena: std.heap.ArenaAllocator = .init(client.allocator);
    defer arena.deinit();
    var admitted = try input.vectorOf(&arena);
    if (additional) |source_set| {
        if (source_set.members.len < 2 or source_set.members.len > q.fuze.Relational.max_sources or
            (admission != null and !std.meta.eql(admission.?, source_set.members[0].grant))) return error.QueryIdentityMismatch;
        const vector: Input.Vector = .{ .first = input };
        if (admitted == null) {
            const request = try upload.request(&arena);
            try source_set.requireSelection(request);
        }
        try vector.prepare(&arena, source_set.members, source_set.access);
        admitted = vector;
    }
    if (admitted) |vector| return runVector(vector, upload, binding.page_rows, admission, workspace, &arena);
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
    if (phase == .acquiring) _ = input.acquireSource(&arena) catch |err| {
        if (err == error.SourceChanged) {
            if (try Result.rejectMissedPin(input, null, 0, &arena)) |terminal| return settle(input, &arena, terminal);
        }
        return resolve(input, &arena, err);
    };
    var writer = Result.Writer.open(input, request.?, binding.page_rows) catch |err| return resolve(input, &arena, err);
    defer writer.deinit();
    while (true) {
        writer.prepare() catch |err| return resolve(input, &arena, err);
        const complete = writer.commit() catch |err| return resolve(input, &arena, err);
        if (complete) return settle(input, &arena, .complete);
    }
}

fn exhausted(err: anyerror) ?Result.Budget {
    return switch (err) {
        error.QueryPageBudget => .requests,
        error.QueryResultBudget => .result,
        error.RelationalResidentBudget => .resident,
        else => null,
    };
}
fn resolve(input: Input, arena: *std.heap.ArenaAllocator, err: anyerror) anyerror!Result.Phase {
    if (exhausted(err)) |budget| return settle(input, arena, try Result.rejectBudget(input, arena, budget));
    const observed = (Result.phase(input, arena) catch return err) orelse return err;
    if (observed == .running) return err;
    return settle(input, arena, observed);
}

fn settle(input: Input, arena: *std.heap.ArenaAllocator, phase: Result.Phase) !Result.Phase {
    _ = try input.beginClose(arena);
    try input.settle(arena);
    return phase;
}

fn runVector(vector: Input.Vector, upload: q.RetainedSelectUpload, width: u8, admission: ?c.DirectReadDelegation, workspace: ?Workspace, arena: *std.heap.ArenaAllocator) !Result.Phase {
    const input = vector.first;
    if (admission) |grant| try input.requireAdmission(arena, grant);
    if (try Result.phase(input, arena)) |phase| if (phase != .running) return settleVector(vector, arena, phase);
    const request = try upload.request(arena);
    const selection = request.vector orelse return error.QueryIdentityMismatch;
    const space = workspace orelse return error.MissingRelationalWorkspace;
    var dir = try std.Io.Dir.cwd().openDir(space.io, space.path, .{});
    defer dir.close(space.io);
    var suffix: [16]u8 = undefined;
    try space.io.randomSecure(&suffix);
    const name = try std.fmt.allocPrint(arena.allocator(), "retained-{x}", .{&suffix});
    const phase = executeVector(vector, arena, space.io, dir, name, .{ .sql = request.sql, .sources = selection.sources, .operands = selection.operands, .options = selection.options }, width) catch |err| blk: {
        if (exhausted(err)) |budget| break :blk try Result.rejectBudget(input, arena, budget);
        const actual = (Result.phase(input, arena) catch return err) orelse return err;
        if (actual == .running) return err;
        break :blk actual;
    };
    return settleVector(vector, arena, phase);
}

fn executeVector(vector: Input.Vector, arena: *std.heap.ArenaAllocator, io: std.Io, directory: std.Io.Dir, name: []const u8, request: q.DirectRelationalQuery.VectorRequest, width: u8) !Result.Phase {
    for (0..try vector.count(arena)) |i| {
        _ = vector.member(i).acquireSource(arena) catch |err| {
            if (err == error.SourceChanged) {
                if (try Result.rejectMissedPin(vector.first, vector, i, arena)) |terminal| return terminal;
            }
            return err;
        };
    }
    var writer = try Result.Writer.openVector(io, directory, name, vector, request, width);
    defer writer.deinit();
    while (true) {
        try writer.prepare();
        if (try writer.commit()) return .complete;
    }
}

fn settleVector(vector: Input.Vector, arena: *std.heap.ArenaAllocator, phase: Result.Phase) !Result.Phase {
    try vector.beginClose(arena);
    try vector.settle(arena);
    return phase;
}
