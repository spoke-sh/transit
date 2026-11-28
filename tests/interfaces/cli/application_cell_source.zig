//! Test-only logical read source. Execute the supplied ordinary program using
//! the production evaluator and saved environment. The fixture owns the read
//! result and observes proposed appends and the program's commit boundary.
const std = @import("std");
const service = @import("transit_sql_service");
const f = service.fuze;
const a = f.ApplicationProgram;
const Cell = f.Types.Values.Cell;
const Value = a.Values.Value;
const t = std.testing;
const code: f.Types.Field = .{ .name = "code", .type = .int64, .optional = true, .nullable = true };
const payload: f.Types.Field = .{ .name = "payload", .type = .{ .structure = &.{code} } };
const cases = [_]Cell{
    .{ .value = .{ .atom = .{ .signed = 7 } } },
    .null,
    .missing,
    .{ .type_error = .utf8 },
    .{ .conflict = &.{
        .{ .replica = 1, .counter = 7, .value = .null },
        .{ .replica = 2, .counter = 9, .value = .{ .type_error = .boolean } },
    } },
};
const Mode = enum { inspect, strict, nullable };

pub fn run(init: std.process.Init, path: []const u8) !void {
    const alloc = init.arena.allocator();
    const sql = try std.Io.Dir.cwd().readFileAlloc(init.io, path, alloc, .limited(f.SqlScript.max_source_bytes));
    var programs: usize = 0;
    for (try service.MigrationRunner.splitStatements(alloc, sql)) |statement| {
        if (!std.ascii.startsWithIgnoreCase(statement.sql, "CREATE DATAFLOW")) continue;
        var parsed = try a.parse(alloc, statement.sql, null);
        defer parsed.deinit();
        var bound = try a.Types.bind(alloc, parsed.program, &.{
            .{ .name = "jobs", .kind = .queue, .fields = &.{
                .{ .name = "extract", .value = .{ .kind = .boolean } }, .{ .name = "strict", .value = .{ .kind = .boolean } },
            } },
            .{ .name = "items", .kind = .table, .fields = &.{.{ .name = "payload", .value = try a.Schema.bindField(alloc, payload) }} },
            .{ .name = "states", .kind = .stream, .fields = &.{.{ .name = "state", .value = .{ .kind = .text } }} },
            .{ .name = "numbers", .kind = .stream, .fields = &.{.{ .name = "code", .value = .{ .kind = .integer, .nullable = true } }} },
        }, null);
        defer bound.deinit();
        var index = try a.Cursor.Index.init(alloc, &parsed.program);
        defer index.deinit();
        for (cases) |cell| for ([_]Mode{ .inspect, .strict, .nullable }) |mode| {
            var arena: std.heap.ArenaAllocator = .init(init.gpa);
            defer arena.deinit();
            try exercise(arena.allocator(), init.io, bound, index, cell, mode);
        };
        programs += 1;
    }
    try t.expectEqual(1, programs);
    std.debug.print("Captured cells: five logical states, three extraction modes and exact restored payloads passed.\n", .{});
}

fn exercise(alloc: std.mem.Allocator, io: std.Io, bound: a.Types.Bound, index: a.Cursor.Index, cell: Cell, mode: Mode) !void {
    const expected: ?anyerror = if (mode == .inspect) null else switch (cell) {
        .value => null,
        .null => if (mode == .nullable) null else error.CapturedFieldNull,
        .missing => error.CapturedFieldMissing,
        .type_error => error.CapturedFieldTypeError,
        .conflict => error.CapturedFieldConflict,
    };
    var environment = try a.Environment.init(alloc, index, bound, .{ .record = &.{
        .{ .name = "extract", .value = .{ .boolean = mode != .inspect } },
        .{ .name = "strict", .value = .{ .boolean = mode == .strict } },
    } });
    defer environment.deinit();
    var host: service.direct.ApplicationHost = .{ .scratch = alloc, .io = io };
    var driver: a.Step = .{ .environment = &environment, .bound = bound, .index = index, .scratch = alloc, .native = host.host() };
    var checkpoint: ?a.Environment.Owned = null;
    defer if (checkpoint) |*owner| owner.deinit();
    var reads: usize = 0;
    var states: usize = 0;
    var numbers: usize = 0;
    var committed = false;
    while (true) {
        const step = driver.prepare() catch |err| {
            try t.expectEqual(expected orelse return err, err);
            try t.expectEqual(1, reads);
            try t.expectEqual(1, states);
            try t.expectEqual(0, numbers);
            try t.expect(!committed and environment.cursor.atomic() != null);
            return;
        };
        switch (step.action) {
            .select => |select| {
                try t.expect(select.cells and select.many == null and select.predicate == null);
                try t.expectEqualStrings("items", select.target);
                try t.expectEqual(1, select.columns.?.len);
                try t.expectEqualStrings("payload", select.columns.?[0]);
                const captured = try @FieldType(Value, "cell").capture(alloc, payload, .{ .value = .{ .structure = &.{cell} } });
                try driver.finish(step, .{ .value = .{ .record = &.{.{ .name = "payload", .value = .{ .cell = captured } }} } });
                const digest: [32]u8 = @splat(1);
                const wire = try a.Environment.encode(alloc, index, bound, digest, environment.snapshot(digest));
                try t.expect(checkpoint == null);
                checkpoint = try a.Environment.decode(alloc, index, bound, digest, wire);
                const saved = checkpoint.?.snapshot;
                // The restored cursor borrows the decoded cells for the rest of this turn.
                const successor = try a.Environment.restore(alloc, index, bound, digest, saved);
                environment.deinit();
                environment = successor;
                const restored = saved.values[saved.values.len - 1].value.record[0].value.cell;
                const logical = try restored.decode(alloc);
                try t.expect(try logical.field.type.eql(payload.type));
                try t.expectEqualDeep(cell, logical.cell.value.structure[0]);
                reads += 1;
                continue;
            },
            .append => |append| {
                try t.expect(environment.cursor.atomic() != null and !committed);
                try t.expectEqual(1, append.values.len);
                if (std.mem.eql(u8, append.target, "states")) {
                    try t.expectEqualStrings(@tagName(cell), append.values[0].text);
                    states += 1;
                } else {
                    try t.expectEqualStrings("numbers", append.target);
                    const number: Value = if (cell == .null) .null else .{ .integer = 7 };
                    try t.expectEqualDeep(number, append.values[0]);
                    numbers += 1;
                }
            },
            .commit => {
                try t.expect(!committed and expected == null);
                committed = true;
            },
            .complete => break,
            .advance, .begin, .bind => {},
            else => return error.UnexpectedProgramAction,
        }
        try driver.finish(step, .applied);
    }
    try t.expect(committed and expected == null);
    try t.expectEqual(1, reads);
    try t.expectEqual(1, states);
    try t.expectEqual(@intFromBool(mode != .inspect), numbers);
}
