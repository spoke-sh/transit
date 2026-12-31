//! A persistent public client. Parse and report outside the timed interval.
//! Each input line is a whole case so a transaction has no driver round trips.
const std = @import("std");
const sql = @import("transit_sql_client");
const Clock = std.Io.Clock.awake;

const Statement = struct {
    text: []const u8,
    kind: sql.results.Command,
    row: ?[2]i64 = null,
    provisional: bool = false,
};

const Timing = struct {
    ns: i64,
    response_ns: i64,
    cleanup_pending: bool = false,
};

fn validateRows(result: *sql.results.ResultSet, expected: ?[2]i64) !void {
    if (result.schema != .structure or result.schema.structure.len != 2) return error.WrongSchema;
    for (result.schema.structure, [_][]const u8{ "id", "value" }) |field, name| {
        if (field.type != .int64 or !std.mem.eql(u8, field.name, name)) return error.WrongSchema;
    }
    if (expected) |values| {
        const row = try result.nextRow() orelse return error.MissingRow;
        if (row.len != values.len) return error.WrongWidth;
        for (row, values) |cell, value| {
            if (cell != .value or cell.value != .atom or cell.value.atom != .signed or cell.value.atom.signed != value)
                return error.WrongCell;
        }
    }
    if (try result.nextRow() != null) return error.ExcessRows;
    const completion = result.completion() orelse return error.IncompleteCoverage;
    if (completion.rows != @intFromBool(expected != null)) return error.WrongCount;
}

fn run(executor: *sql.Executor, statement: Statement) !Timing {
    const io = executor.client.io;
    const start = Clock.now(io);
    var timing: Timing = undefined;
    {
        const outcome = try executor.execute(statement.text, null, .{});
        defer outcome.deinit();
        timing = .{ .ns = 0, .response_ns = @intCast(start.durationTo(Clock.now(io)).toNanoseconds()) };
        switch (outcome.value) {
            .failure => return error.StatementFailed,
            .unresolved => return error.Unresolved,
            .rows => |*rows| {
                if (statement.kind != .select) return error.UnexpectedRows;
                try validateRows(rows, statement.row);
            },
            .command => |command| {
                try command.validate();
                const expected: sql.results.Outcome = if (statement.provisional) .provisional else .applied;
                if (command.kind != statement.kind or command.outcome != expected) return error.UnexpectedCommand;
                switch (command.kind) {
                    .insert, .update, .delete => {
                        const counts = command.counts orelse return error.MissingCounts;
                        if (counts.matched != 1 or counts.changed != 1) return error.WrongCount;
                    },
                    .begin, .commit, .rollback => {},
                    else => return error.UnexpectedCommand,
                }
                if (command.transaction) |tx| {
                    if (tx.evidence == .decided) timing.cleanup_pending = !tx.evidence.decided.cleanup_complete;
                }
            },
        }
    }
    timing.ns = @intCast(start.durationTo(Clock.now(io)).toNanoseconds());
    return timing;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) return error.ExpectedLocalEndpoint;
    const config: sql.Client.Config = .{ .endpoint = args[1] };
    const created = Clock.now(init.io);
    var data = try sql.Client.init(std.heap.smp_allocator, init.io, config);
    defer data.deinit();
    var control = try sql.Client.init(std.heap.smp_allocator, init.io, config);
    defer control.deinit();
    try data.open(config, null);
    control.instance = data.instance;
    control.account = data.account;
    control.session = data.session;
    var executor: sql.Executor = .{ .client = &data, .control = &control, .config = config };
    const open_ns = created.durationTo(Clock.now(init.io)).toNanoseconds();
    var incoming: [16384]u8 = undefined;
    var outgoing: [4096]u8 = undefined;
    var reader = std.Io.File.stdin().readerStreaming(init.io, &incoming);
    var writer = std.Io.File.stdout().writerStreaming(init.io, &outgoing);
    const out = &writer.interface;
    try out.print("{d}\n", .{open_ns});
    try out.flush();
    var ordinal: usize = 0;
    while (try reader.interface.takeDelimiter('\n')) |input| {
        const parsed = try std.json.parseFromSlice([]const Statement, init.gpa, input, .{});
        defer parsed.deinit();
        var timings: [32]Timing = undefined;
        if (parsed.value.len == 0 or parsed.value.len > timings.len) return error.InvalidCase;
        ordinal += 1;
        const start = Clock.now(init.io);
        for (parsed.value, 0..) |stmt, i| {
            timings[i] = run(&executor, stmt) catch |err| {
                std.debug.print("case {d}, statement {d}: {s}\n", .{ ordinal, i + 1, @errorName(err) });
                return err;
            };
        }
        const elapsed: i64 = @intCast(start.durationTo(Clock.now(init.io)).toNanoseconds());
        try std.json.Stringify.value(.{ .ordinal = ordinal, .ns = elapsed, .steps = timings[0..parsed.value.len] }, .{}, out);
        try out.writeByte('\n');
        try out.flush();
    }
    const closed = try data.call(.close);
    defer closed.deinit();
    if (closed.value.result != .closed) return error.CloseFailed;
}
