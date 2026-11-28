const std = @import("std");
const r = @import("transit_sql_frontend").Relational;
const e = @import("RelationalExecution.zig");
const table = @import("transit_sql_frontend").TableSchema;
const t = std.testing;
const columns = [_]table.Column{
    .{ .id = 1, .name = "key", .type = .int64 },
    .{ .id = 2, .name = "value", .type = .int64 },
};
const sources = [_]r.Source{
    .{ .alias = "l", .realm = 1, .resource = 101, .catalog = 9, .owner = 7, .schema = .{ .object = 11, .revision = 1, .next_column = 3, .columns = &columns } },
    .{ .alias = "r", .realm = 1, .resource = 202, .catalog = 9, .owner = 7, .schema = .{ .object = 22, .revision = 1, .next_column = 3, .columns = &columns } },
};
const Fixture = struct { cases: []const Case };
const Predicate = struct { column: []const u8, op: []const u8, value: i64 = 0 };
const Case = struct {
    name: []const u8,
    join: []const u8,
    left: []const [3]?i64,
    right: []const [3]?i64,
    outputs: []const []const []const u8,
    group_by: []const []const u8 = &.{},
    left_filter: ?Predicate = null,
    right_filter: ?Predicate = null,
    filter: ?Predicate = null,
    expected: struct {
        rows: []const struct { identity: []const ?i64, values: []const ?i64 },
        @"error": ?struct { code: []const u8, identity: [2]?i64, output: u8, group: []const ?i64 },
    },
};
const Input = struct {
    rows: [2][]const [3]?i64,
    denied: bool = false,
    reads: u64 = 0,
    fail_at: ?u64 = null,
    validations: u64 = 0,
    pub fn validate(self: *Input, bound: r.Bound) !void {
        try bound.validate();
        self.validations += 1;
        if (self.denied) return error.AccessDenied;
    }
    pub fn next(self: *Input, source: u8, after: ?r.RowIdentity) !?e.Row {
        if (self.fail_at == self.reads) return error.SourceUnavailable;
        self.reads += 1;
        var selected: ?[3]?i64 = null;
        for (self.rows[source]) |row| {
            if (after) |id| if (row[0].? <= id.operation) continue;
            if (selected == null or row[0].? < selected.?[0].?) selected = row;
        }
        if (selected) |row| {
            var result: e.Row = .{ .identity = .{ .origin = 1, .operation = @intCast(row[0].?), .ordinal = 0 } };
            result.values[0] = scalar(row[1]);
            result.values[1] = scalar(row[2]);
            return result;
        }
        return null;
    }
};
// Deliberately materialized reference storage for small semantic fixtures only.
const Groups = struct {
    plan: r.Plan = base(),
    items: std.ArrayList(e.Group) = .empty,
    writes: u64 = 0,
    fail_at: ?u64 = null,
    pub fn get(self: *Groups, key: e.Key) !?e.Group {
        for (self.items.items) |group| if (try group.key.order(key, self.plan) == .eq) return group;
        return null;
    }
    pub fn put(self: *Groups, group: e.Group) !void {
        if (self.fail_at == self.writes) return error.StoreUnavailable;
        self.writes += 1;
        for (self.items.items) |*existing| if (try existing.key.order(group.key, self.plan) == .eq) {
            existing.* = group;
            return;
        };
        try self.items.append(t.allocator, group);
    }
    pub fn next(self: *Groups, after: ?e.Key) !?e.Group {
        var result: ?e.Group = null;
        for (self.items.items) |group| {
            if (group.key.sorted) continue;
            if (after) |key| if (try group.key.order(key, self.plan) != .gt) continue;
            if (result == null or try group.key.order(result.?.key, self.plan) == .lt) result = group;
        }
        return result;
    }
    pub fn nextSorted(self: *Groups, after: ?e.Key) !?e.Group {
        var result: ?e.Group = null;
        for (self.items.items) |group| {
            if (!group.key.sorted) continue;
            if (after) |key| if (try group.key.order(key, self.plan) != .gt) continue;
            if (result == null or try group.key.order(result.?.key, self.plan) == .lt) result = group;
        }
        return result;
    }
    fn deinit(self: *Groups) void {
        self.items.deinit(t.allocator);
    }
};
const Run = e.Execution(*Input, *Groups);
fn column(name: []const u8) r.Column {
    return .{ .source = if (name[0] == 'l') 0 else 1, .id = if (std.mem.endsWith(u8, name, ".key")) 1 else 2 };
}
fn predicate(value: ?Predicate, instruction: *[1]r.Instruction) r.Predicate {
    const pred = value orelse return .{};
    instruction[0] = if (std.mem.eql(u8, pred.op, "is_null")) .{ .is_null = column(pred.column) } else if (std.mem.eql(u8, pred.op, "is_not_null")) .{ .is_not_null = column(pred.column) } else .{ .compare = .{ .column = column(pred.column), .op = if (std.mem.eql(u8, pred.op, "gt")) .greater else if (std.mem.eql(u8, pred.op, "lt")) .less else .equal, .value = .{ .integer = pred.value } } };
    return .{ .instructions = instruction };
}
fn cuts() ![2]r.Cut {
    return .{
        .{ .domain = .native_resource, .resource = 101, .revision = 7, .commitment = @splat(17), .schema = try sources[0].schema.fingerprint() },
        .{ .domain = .native_resource, .resource = 202, .revision = 12, .commitment = @splat(34), .schema = try sources[1].schema.fingerprint() },
    };
}
fn base() r.Plan {
    return .{ .sources = sources[0..1], .outputs = &.{.{ .name = "n", .expression = .count_all }}, .lifetime = .interactive, .budgets = .{ .resident_bytes = Run.residentBytes, .spill_bytes = 1024 * 1024, .result_bytes = 1024 * 1024, .output_rows = 1000, .work_steps = 100000, .source_pins = 2 } };
}
fn rebatch(bound: r.Bound, input: *Input, partitions: u64, batch: u8, retained: *[2]std.ArrayList([3]?i64)) !void {
    const x = @import("RelationalExchange.zig");
    for (0..bound.plan.sources.len) |source_index| {
        const source: u8 = @intCast(source_index);
        // Arrival order deliberately disagrees with logical source order.
        for (0..partitions) |step| {
            const partition = partitions - step - 1;
            var after: ?r.RowIdentity = null;
            var segment: x.Segment = .{ .exchange = 7, .source = source, .partitions = partitions, .partition = partition, .epoch = 3, .sequence = 0, .terminal = false };
            while (true) {
                while (segment.len < batch) {
                    const value = (try input.next(source, after)) orelse {
                        segment.terminal = true;
                        break;
                    };
                    after = value.identity;
                    if (try x.route(bound.plan, source, partitions, value) != partition) continue;
                    segment.rows[segment.len] = value;
                    segment.len += 1;
                }
                var bytes: [x.fixed_bytes]u8 = undefined;
                const decoded = try x.Segment.decode(t.allocator, bound, try segment.encode(bound, &bytes));
                for (decoded.rows[0..decoded.len]) |value| try retained[source].append(t.allocator, .{ @intCast(value.identity.operation), number(value.values[0]), number(value.values[1]) });
                if (decoded.terminal) break;
                segment.len = 0;
                segment.sequence += 1;
            }
        }
    }
    input.rows = .{ retained[0].items, retained[1].items };
}
test "bounded relational executor agrees with independent bags groups nulls and first errors" {
    const parsed = try std.json.parseFromSlice(Fixture, t.allocator, @embedFile("fixtures/relational.json"), .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    const Mode = enum { memory, durable, partitions_1_batch_1, partitions_7_batch_4 };
    inline for (std.enums.values(Mode)) |mode| {
        const durable = mode != .memory;
        const GroupStore = if (durable) ImmutableGroups else Groups;
        const Engine = e.Execution(*Input, *GroupStore);
        for (parsed.value.cases) |case| {
            var plan = base();
            if (durable) {
                plan.lifetime = .captured;
                plan.budgets.resident_bytes = 4 * 1024 * 1024;
            }
            if (!std.mem.eql(u8, case.join, "none")) {
                plan.sources = &sources;
                plan.join = .{ .kind = if (std.mem.eql(u8, case.join, "left")) .left else .inner, .left = .{ .source = 0, .id = 1 }, .right = .{ .source = 1, .id = 1 } };
            }
            var outputs: [r.max_outputs]r.Output = undefined;
            for (case.outputs, 0..) |output, i| outputs[i] = .{ .name = output[0], .expression = if (std.mem.eql(u8, output[1], "count_all")) .count_all else if (std.mem.eql(u8, output[1], "count")) .{ .count = column(output[2]) } else if (std.mem.eql(u8, output[1], "sum")) .{ .sum = column(output[2]) } else .{ .column = column(output[2]) } };
            plan.outputs = outputs[0..case.outputs.len];
            var keys: [r.max_groups]r.Column = undefined;
            for (case.group_by, 0..) |key, i| keys[i] = column(key);
            plan.group_by = keys[0..case.group_by.len];
            var instructions: [3][1]r.Instruction = undefined;
            plan.source_filters[0] = predicate(case.left_filter, &instructions[0]);
            plan.source_filters[1] = predicate(case.right_filter, &instructions[1]);
            plan.filter = predicate(case.filter, &instructions[2]);
            const basis = try cuts();
            var input: Input = .{ .rows = .{ case.left, case.right } };
            const bound: r.Bound = .{ .plan = plan, .cuts = basis[0..plan.sources.len] };
            var exchanged: [2]std.ArrayList([3]?i64) = .{ .empty, .empty };
            defer for (&exchanged) |*rows| rows.deinit(t.allocator);
            if (mode == .partitions_1_batch_1 or mode == .partitions_7_batch_4) try rebatch(bound, &input, if (mode == .partitions_1_batch_1) 1 else 7, if (mode == .partitions_1_batch_1) 1 else 4, &exchanged);
            var groups: GroupStore = if (durable) .{ .tree = try Index.init(t.allocator, bound, null) } else .{ .plan = plan };
            defer groups.deinit();
            var run = try Engine.init(t.allocator, bound, &input, &groups);
            var rows: usize = 0;
            while (true) {
                if (durable) try restart(Engine, &run, &input, &groups);
                const event = run.step() catch |err| {
                    const expected = case.expected.@"error" orelse return err;
                    try t.expectEqualStrings(expected.code, @errorName(err));
                    const failure = run.failure.?;
                    try t.expectEqual(@as(u64, @intCast(expected.identity[0].?)), failure.pair.left.operation);
                    try t.expectEqual(expected.identity[1], if (failure.pair.right) |right| @as(?i64, @intCast(right.operation)) else null);
                    try t.expectEqual(expected.output, failure.output);
                    try expectNumbers(expected.group, failure.group.values[0..failure.group.len]);
                    try t.expectEqual(@as(usize, 0), rows);
                    if (durable) try restart(Engine, &run, &input, &groups);
                    try t.expectError(error.FailedRelationalQuery, run.step());
                    break;
                };
                switch (event) {
                    .progress => {},
                    .complete => {
                        try t.expect(case.expected.@"error" == null);
                        try t.expectEqual(case.expected.rows.len, rows);
                        if (durable) {
                            try restart(Engine, &run, &input, &groups);
                            try t.expectEqual(.complete, try run.step());
                        }
                        break;
                    },
                    .row => |row| {
                        if (durable) {
                            const Record = @import("RelationalOutput.zig");
                            var bytes: [Record.fixed_bytes]u8 = undefined;
                            const record: Record = .{ .binding = try bound.fingerprint(), .ordinal = rows, .row = row };
                            const encoded = try record.encode(bound, &bytes);
                            const restored = try Record.decode(t.allocator, bound, encoded);
                            try t.expect(std.meta.eql(record, restored));
                            if (rows == 0) {
                                for (0..encoded.len) |prefix| {
                                    if (Record.decode(t.allocator, bound, encoded[0..prefix])) |_| return error.AcceptedIncompleteOutput else |_| {}
                                }
                                bytes[4] ^= 1;
                                try t.expectError(error.IncompatibleDefinition, Record.decode(t.allocator, bound, encoded));
                                bytes[4] ^= 1;
                                bytes[36] ^= 1;
                                try t.expectError(error.RelationalSourceChanged, Record.decode(t.allocator, bound, encoded));
                                bytes[36] ^= 1;
                                std.mem.writeInt(u64, bytes[68..76], bound.plan.budgets.output_rows, .little);
                                try t.expectError(error.InvalidRelationalOutput, Record.decode(t.allocator, bound, encoded));
                            }
                        }
                        try t.expect(rows < case.expected.rows.len);
                        const expected = case.expected.rows[rows];
                        switch (row.identity) {
                            .pair => |pair| {
                                try t.expectEqual(@as(u64, @intCast(expected.identity[0].?)), pair.left.operation);
                                try t.expectEqual(expected.identity[1], if (pair.right) |right| @as(?i64, @intCast(right.operation)) else null);
                            },
                            .group => |key| try expectNumbers(expected.identity, key.values[0..key.len]),
                        }
                        try t.expectEqual(expected.values.len, row.len);
                        for (expected.values, row.cells[0..row.len]) |value, actual| {
                            const integer: ?i64 = if (actual == .null) null else switch (actual.value.atom) {
                                .signed => |v| @intCast(v),
                                .unsigned => |v| @intCast(v),
                                else => return error.UnexpectedCell,
                            };
                            try t.expectEqual(value, integer);
                        }
                        rows += 1;
                    },
                }
            }
        }
    }
}

test "mixed signed width joins preserve values nulls and matches across checkpoints" {
    var left_columns = columns;
    left_columns[0].type = .int32;
    var inputs = sources;
    inputs[0].schema.columns = &left_columns;
    var basis = try cuts();
    basis[0].schema = try inputs[0].schema.fingerprint();
    for ([_][]const u8{ "JOIN", "LEFT JOIN" }) |join| {
        var text: [256]u8 = undefined;
        var syntax = try @import("transit_sql_frontend").RelationalSql.parse(t.allocator, try std.fmt.bufPrint(&text, "SELECT * FROM lefts l {s} rights r ON r.key = l.key", .{join}), null);
        defer syntax.deinit();
        const plan = try syntax.bind(&inputs, .captured, base().budgets, null);
        const bound: r.Bound = .{ .plan = plan, .cuts = &basis };
        var input: Input = .{ .rows = .{
            &.{ .{ 1, -2147483648, 10 }, .{ 2, 1, 20 }, .{ 3, null, 30 }, .{ 4, 2147483647, 40 } },
            &.{ .{ 1, -2147483648, 100 }, .{ 2, 1, 200 }, .{ 3, 4294967297, 300 }, .{ 4, null, 400 }, .{ 5, 2147483647, 500 }, .{ 6, 1, 201 } },
        } };
        const expected = [_][4]?i64{
            .{ -2147483648, 10, -2147483648, 100 },
            .{ 1, 20, 1, 200 },
            .{ 1, 20, 1, 201 },
            .{ null, 30, null, null },
            .{ 2147483647, 40, 2147483647, 500 },
        };
        const Engine = e.Execution(*Input, *ImmutableGroups);
        var groups: ImmutableGroups = .{ .tree = try Index.init(t.allocator, bound, null) };
        defer groups.deinit();
        var run = try Engine.init(t.allocator, bound, &input, &groups);
        defer run.deinit();
        var count: usize = 0;
        while (true) {
            try restart(Engine, &run, &input, &groups);
            switch (try run.step()) {
                .progress => {},
                .complete => break,
                .row => |row| {
                    const index = if (plan.join.?.kind == .inner and count >= 3) count + 1 else count;
                    try t.expect(index < expected.len);
                    for (expected[index], row.cells[0..row.len]) |want, actual| {
                        try t.expectEqual(want, if (actual == .null) null else @as(?i64, @intCast(actual.value.atom.signed)));
                    }
                    count += 1;
                },
            }
        }
        try t.expectEqual(@as(usize, if (plan.join.?.kind == .left) 5 else 4), count);
    }
}

test "source and store failure terminally reject without complete publication" {
    const basis = try cuts();
    for (0..5) |fail| {
        var input: Input = .{ .rows = .{ &.{ .{ 1, 7, 3 }, .{ 2, 7, 4 } }, &.{} }, .fail_at = if (fail < 3) fail else null };
        var groups: Groups = .{ .fail_at = if (fail >= 3) fail - 3 else null };
        defer groups.deinit();
        var run = try Run.init(t.allocator, .{ .plan = base(), .cuts = basis[0..1] }, &input, &groups);
        var failed = false;
        for (0..20) |_| {
            const event = run.step() catch |err| {
                try t.expect(err == error.SourceUnavailable or err == error.StoreUnavailable);
                failed = true;
                break;
            };
            try t.expect(event != .complete and event != .row);
        }
        try t.expect(failed);
        try t.expectError(error.FailedRelationalQuery, run.step());
    }
}

test "empty and completed relations still validate all source rights and budgets" {
    const basis = try cuts();
    var input: Input = .{ .rows = .{ &.{}, &.{} } };
    var groups: Groups = .{};
    defer groups.deinit();
    var plan = base();
    plan.budgets.resident_bytes = Run.residentBytes - 1;
    try t.expectError(error.RelationalResidentBudget, Run.init(t.allocator, .{ .plan = plan, .cuts = basis[0..1] }, &input, &groups));
    plan = base();
    plan.budgets.work_steps = 1;
    var run = try Run.init(t.allocator, .{ .plan = plan, .cuts = basis[0..1] }, &input, &groups);
    _ = try run.step();
    try t.expectError(error.RelationalWorkBudget, run.step());
    plan = base();
    plan.budgets.output_rows = 0;
    run = try Run.init(t.allocator, .{ .plan = plan, .cuts = basis[0..1] }, &input, &groups);
    _ = try run.step();
    try t.expectError(error.RelationalResultBudget, run.step());
    run = try Run.init(t.allocator, .{ .plan = base(), .cuts = basis[0..1] }, &input, &groups);
    input.denied = true;
    try t.expectError(error.AccessDenied, run.step());
    input.denied = false;
    run = try Run.init(t.allocator, .{ .plan = base(), .cuts = basis[0..1] }, &input, &groups);
    while (try run.step() != .complete) {}
    input.denied = true;
    try t.expectError(error.AccessDenied, run.step());
}

const Index = @import("RelationalIndex.zig");
const Checkpoint = @import("RelationalCheckpoint.zig");
const ImmutableGroups = struct {
    tree: Index,
    store: @import("relational_index_test.zig").Store = .{},
    pub fn get(self: *ImmutableGroups, key: e.Key) !?e.Group {
        return self.tree.get(&self.store, key);
    }
    pub fn put(self: *ImmutableGroups, group: e.Group) !void {
        return self.tree.put(&self.store, group);
    }
    pub fn next(self: *ImmutableGroups, after: ?e.Key) !?e.Group {
        return self.tree.next(&self.store, after);
    }
    pub fn nextSorted(self: *ImmutableGroups, after: ?e.Key) !?e.Group {
        return self.tree.nextSorted(&self.store, after);
    }
    fn deinit(self: *ImmutableGroups) void {
        self.store.deinit();
    }
};
fn restart(comptime Engine: type, run: *Engine, input: anytype, groups: *ImmutableGroups) !void {
    var bytes: [Checkpoint.fixed_bytes]u8 = undefined;
    const saved = try run.checkpoint(groups.tree.root);
    const decoded = try Checkpoint.decode(t.allocator, run.bound, try saved.encode(run.bound, &bytes));
    try t.expect(std.meta.eql(saved, decoded));
    groups.tree = try Index.init(t.allocator, run.bound, decoded.root);
    run.* = try Engine.restore(t.allocator, run.bound, input, groups, decoded);
}

test "checkpoint admission rejects changed cuts corrupt counters truncation and revoked sources" {
    var basis = try cuts();
    var plan = base();
    plan.lifetime = .captured;
    plan.budgets.resident_bytes = 4 * 1024 * 1024;
    const bound: r.Bound = .{ .plan = plan, .cuts = basis[0..1] };
    var input: Input = .{ .rows = .{ &.{}, &.{} } };
    var groups: ImmutableGroups = .{ .tree = try Index.init(t.allocator, bound, null) };
    defer groups.deinit();
    const Engine = e.Execution(*Input, *ImmutableGroups);
    var run = try Engine.init(t.allocator, bound, &input, &groups);
    _ = try run.step();
    const saved = try run.checkpoint(groups.tree.root);
    var bytes: [Checkpoint.fixed_bytes]u8 = undefined;
    const encoded = try saved.encode(bound, &bytes);
    for (0..encoded.len) |size| {
        if (Checkpoint.decode(t.allocator, bound, encoded[0..size])) |_| return error.AcceptedIncompleteCheckpoint else |_| {}
    }
    bytes[4] ^= 1;
    try t.expectError(error.IncompatibleDefinition, Checkpoint.decode(t.allocator, bound, encoded));
    bytes[4] ^= 1;
    basis[0].revision += 1;
    try t.expectError(error.RelationalSourceChanged, Checkpoint.decode(t.allocator, bound, encoded));
    basis[0].revision -= 1;
    var invalid = saved;
    invalid.group_count += 1;
    try t.expectError(error.InvalidRelationalCheckpoint, invalid.validate(bound));
    invalid = saved;
    invalid.result_bytes = 0;
    try t.expectError(error.InvalidRelationalCheckpoint, invalid.validate(bound));
    input.denied = true;
    try t.expectError(error.AccessDenied, Engine.restore(t.allocator, bound, &input, &groups, saved));
}

test "grouped HAVING ORDER BY and LIMIT survive checkpoint restarts across durable AVL spill" {
    const basis = try cuts();
    var plan = base();
    plan.lifetime = .captured;
    plan.budgets.resident_bytes = 4 * 1024 * 1024;
    plan.sources = &sources;
    plan.join = .{ .kind = .left, .left = .{ .source = 0, .id = 1 }, .right = .{ .source = 1, .id = 1 } };
    plan.group_by = &.{.{ .source = 0, .id = 1 }};
    const having_instructions = [_]r.HavingInstruction{
        .{ .compare = .{ .expression = .count_all, .op = .greater_equal, .value = .{ .integer = 1 } } },
        .{ .compare = .{ .expression = .{ .column = .{ .source = 0, .id = 1 } }, .op = .not_equal, .value = .{ .integer = 99 } } },
        .conjunction,
    };
    plan.having = .{ .instructions = &having_instructions };
    plan.outputs = &.{
        .{ .name = "key", .expression = .{ .column = .{ .source = 0, .id = 1 } } },
        .{ .name = "total", .expression = .{ .sum = .{ .source = 1, .id = 2 } } },
    };
    plan.order_by = &.{
        .{ .expression = .{ .sum = .{ .source = 1, .id = 2 } }, .direction = .desc, .nulls = .last },
        .{ .expression = .{ .column = .{ .source = 0, .id = 1 } }, .direction = .asc, .nulls = .first },
    };
    plan.limit = 3;
    const bound: r.Bound = .{ .plan = plan, .cuts = &basis };
    var input: Input = .{ .rows = .{
        &.{ .{ 1, 10, 1 }, .{ 2, 20, 1 }, .{ 3, 30, 1 }, .{ 4, 40, 1 }, .{ 5, 99, 1 } },
        &.{ .{ 1, 10, 5 }, .{ 2, 20, 50 }, .{ 3, 20, 25 }, .{ 4, 30, 5 }, .{ 5, 99, 1000 } },
    } };
    var groups: ImmutableGroups = .{ .tree = try Index.init(t.allocator, bound, null) };
    defer groups.deinit();
    const Engine = e.Execution(*Input, *ImmutableGroups);
    var run = try Engine.init(t.allocator, bound, &input, &groups);
    const expected = [_][2]?i64{
        .{ 20, 75 },
        .{ 10, 5 },
        .{ 30, 5 },
    };
    var seen: usize = 0;
    while (true) {
        try restart(Engine, &run, &input, &groups);
        switch (try run.step()) {
            .progress => {},
            .row => |row| {
                try t.expect(seen < expected.len);
                try t.expectEqual(expected[seen][0].?, @as(i64, @intCast(row.cells[0].value.atom.signed)));
                const total: ?i64 = if (row.cells[1] == .null) null else @intCast(row.cells[1].value.atom.signed);
                try t.expectEqual(expected[seen][1], total);
                seen += 1;
            },
            .complete => break,
        }
    }
    try t.expectEqual(expected.len, seen);
}

test "ungrouped ORDER BY with NULLS FIRST LAST and LIMIT preserves pair tiebreaking across restarts" {
    const basis = try cuts();
    var plan = base();
    plan.lifetime = .captured;
    plan.budgets.resident_bytes = 4 * 1024 * 1024;
    plan.outputs = &.{
        .{ .name = "key", .expression = .{ .column = .{ .source = 0, .id = 1 } } },
    };
    plan.order_by = &.{
        .{ .expression = .{ .column = .{ .source = 0, .id = 2 } }, .direction = .desc, .nulls = .last },
    };
    plan.limit = 4;
    const bound: r.Bound = .{ .plan = plan, .cuts = basis[0..1] };
    var input: Input = .{ .rows = .{
        &.{ .{ 1, 100, null }, .{ 2, 200, 10 }, .{ 3, 300, 20 }, .{ 4, 400, 10 }, .{ 5, 500, 5 } },
        &.{},
    } };
    var groups: ImmutableGroups = .{ .tree = try Index.init(t.allocator, bound, null) };
    defer groups.deinit();
    const Engine = e.Execution(*Input, *ImmutableGroups);
    var run = try Engine.init(t.allocator, bound, &input, &groups);
    // Ordered by value DESC NULLS LAST, with equal value=10 broken by row identity (op 2 -> 200 before op 4 -> 400).
    const expected_keys = [_]i64{ 300, 200, 400, 500 };
    const expected_ops = [_]u64{ 3, 2, 4, 5 };
    var seen: usize = 0;
    while (true) {
        try restart(Engine, &run, &input, &groups);
        switch (try run.step()) {
            .progress => {},
            .row => |row| {
                try t.expect(seen < expected_keys.len);
                try t.expectEqual(expected_ops[seen], row.identity.pair.left.operation);
                try t.expectEqual(expected_keys[seen], row.cells[0].value.atom.signed);
                seen += 1;
            },
            .complete => break,
        }
    }
    try t.expectEqual(expected_keys.len, seen);
}

fn scalar(value: ?i64) @import("transit_sql_frontend").RelationalValues.Value {
    return if (value) |integer| .{ .integer = integer } else null;
}

test "relational scalar groups decimal sums and ordered records survive every checkpoint" {
    const v = @import("transit_sql_frontend").RelationalValues;
    const ScalarInput = struct {
        rows: []const e.Row,
        pub fn validate(_: *@This(), bound: r.Bound) !void {
            try bound.validate();
        }
        pub fn next(self: *@This(), _: u8, after: ?r.RowIdentity) !?e.Row {
            for (self.rows) |row| {
                if (after) |id| if (e.identityOrder(row.identity, id) != .gt) continue;
                return try row.clone(t.allocator);
            }
            return null;
        }
    };
    const cases = [_]struct { kind: @import("transit_sql_frontend").Types.Type, first: v.Literal, second: v.Literal }{
        .{ .kind = .boolean, .first = .{ .boolean = false }, .second = .{ .boolean = true } },
        .{ .kind = .uint64, .first = .{ .unsigned = 9223372036854775808 }, .second = .{ .unsigned = std.math.maxInt(u64) } },
        .{ .kind = .float64, .first = .{ .float = -1.25 }, .second = .{ .float = 2.5 } },
        .{ .kind = .{ .decimal = .{ .precision = 38, .scale = 2 } }, .first = .{ .decimal = -9223372036854775809 }, .second = .{ .decimal = 9223372036854775809 } },
        .{ .kind = .date, .first = .{ .date = -1 }, .second = .{ .date = 1 } },
        .{ .kind = .time, .first = .{ .time = 0 }, .second = .{ .time = 86399999999999 } },
        .{ .kind = .{ .timestamp = .utc }, .first = .{ .timestamp = -1 }, .second = .{ .timestamp = 1 } },
        .{ .kind = .uuid, .first = .{ .uuid = @splat(0) }, .second = .{ .uuid = @splat(255) } },
        .{ .kind = .binary, .first = .{ .binary = "\x00\xff" }, .second = .{ .binary = "\xff\x00" } },
    };
    for (cases) |case| {
        var cols = columns;
        cols[0].type = case.kind;
        cols[1].type = .{ .decimal = .{ .precision = 38, .scale = 2 } };
        var inputs = sources;
        inputs[0].schema.columns = &cols;
        var plan = base();
        plan.sources = inputs[0..1];
        plan.lifetime = .captured;
        plan.budgets.resident_bytes = 8 * 1024 * 1024;
        plan.group_by = &.{.{ .source = 0, .id = 1 }};
        plan.outputs = &.{ .{ .name = "key", .expression = .{ .column = .{ .source = 0, .id = 1 } } }, .{ .name = "total", .expression = .{ .sum = .{ .source = 0, .id = 2 } } } };
        plan.order_by = &.{.{ .expression = .{ .sum = .{ .source = 0, .id = 2 } }, .direction = .desc, .nulls = .last }};
        plan.having = .{ .instructions = &.{.{ .compare = .{ .expression = .{ .sum = .{ .source = 0, .id = 2 } }, .op = .greater, .value = .{ .decimal = 1 } } }} };
        var basis = try cuts();
        basis[0].schema = try inputs[0].schema.fingerprint();
        const bound: r.Bound = .{ .plan = plan, .cuts = basis[0..1] };
        var rows: [3]e.Row = undefined;
        for (&rows, 0..) |*row, i| {
            row.* = .{ .identity = .{ .origin = 1, .operation = i + 1, .ordinal = 0 } };
            row.values[0] = if (i == 1) case.second else case.first;
            row.values[1] = .{ .decimal = if (i == 1) 5 else 9223372036854775809 };
        }
        var input: ScalarInput = .{ .rows = &rows };
        var groups: ImmutableGroups = .{ .tree = try Index.init(t.allocator, bound, null) };
        defer groups.deinit();
        const Engine = e.Execution(*ScalarInput, *ImmutableGroups);
        var run = try Engine.init(t.allocator, bound, &input, &groups);
        defer run.deinit();
        var seen: usize = 0;
        while (true) {
            // Clone encoded progress before releasing its current owned buffers.
            const saved = try run.checkpoint(groups.tree.root);
            const encoded = try saved.encodeAlloc(t.allocator, bound);
            defer t.allocator.free(encoded);
            var decoded = try Checkpoint.decode(t.allocator, bound, encoded);
            defer decoded.deinit();
            run.deinit();
            run = try Engine.restore(t.allocator, bound, &input, &groups, decoded);
            switch (try run.step()) {
                .progress => {},
                .complete => break,
                .row => |owned| {
                    var row = owned;
                    defer row.deinit();
                    try t.expect(seen < 2);
                    try t.expectEqual(@as(i128, if (seen == 0) 18446744073709551618 else 5), row.cells[1].value.atom.decimal);
                    try t.expectEqual(std.math.Order.eq, try v.order(if (seen == 0) case.first else case.second, try v.fromCell(row.cells[0], cols[0]), cols[0]));
                    const Record = @import("RelationalOutput.zig");
                    const record: Record = .{ .binding = try bound.fingerprint(), .ordinal = seen, .row = row };
                    const bytes = try record.encodeAlloc(t.allocator, bound);
                    defer t.allocator.free(bytes);
                    var readback = try Record.decode(t.allocator, bound, bytes);
                    defer readback.deinit();
                    try t.expectEqual(std.math.Order.eq, try Record.order(row, readback.row, plan));
                    seen += 1;
                },
            }
        }
        try t.expectEqual(@as(usize, 2), seen);
        try t.expectEqual(@as(u64, 2), run.sorted_count);
        try t.expectEqual(@as(u64, 4), groups.tree.root.?.entries);
    }
}

test "relational scalar projection sorts after filtering and retains the source failure frontier" {
    const types = @import("transit_sql_frontend").Types;
    const sql = @import("transit_sql_frontend").RelationalSql;
    const cols = [_]@import("transit_sql_frontend").TableSchema.Column{
        .{ .id = 1, .name = "keep", .type = .boolean },
        .{ .id = 2, .name = "a", .type = .{ .decimal = .{ .precision = 8, .scale = 2 } } },
        .{ .id = 3, .name = "b", .type = .{ .decimal = .{ .precision = 8, .scale = 2 } } },
    };
    var source = sources[0];
    source.schema.columns = &cols;
    source.schema.next_column = 4;
    var syntax = try sql.parse(t.allocator, "SELECT DECIMAL_DIVIDE(a,b,8,2,HALF_EVEN) AS q FROM items l WHERE keep = TRUE ORDER BY q DESC LIMIT 1", null);
    defer syntax.deinit();
    var plan = try syntax.bind(&.{source}, .captured, base().budgets, null);
    plan.budgets.resident_bytes = 8 * 1024 * 1024;
    var basis = try cuts();
    basis[0].schema = try source.schema.fingerprint();
    const bound: r.Bound = .{ .plan = plan, .cuts = basis[0..1] };
    const ProjectedInput = struct {
        projection: e.Projection,
        include_failure: bool,
        reads: u64 = 0,
        pub fn validate(_: *@This(), value: r.Bound) !void {
            try value.validate();
        }
        pub fn next(self: *@This(), _: u8, after: ?r.RowIdentity) !?e.Row {
            const index: u64 = if (after) |id| id.operation else 0;
            if (index == 3) return null;
            self.reads += 1;
            const cells = [_]types.Values.Cell{
                .{ .value = .{ .atom = .{ .boolean = index != 2 or self.include_failure } } },
                .{ .value = .{ .atom = .{ .decimal = if (index == 0) 200 else 600 } } },
                .{ .value = .{ .atom = .{ .decimal = if (index == 2) 0 else 200 } } },
            };
            return try self.projection.row(t.allocator, .{ .origin = 1, .operation = index + 1, .ordinal = 0 }, 0, &cols, &cells);
        }
    };
    for ([_]bool{ false, true }) |include_failure| {
        var input: ProjectedInput = .{ .projection = try e.Projection.init(plan), .include_failure = include_failure };
        var groups: ImmutableGroups = .{ .tree = try Index.init(t.allocator, bound, null) };
        defer groups.deinit();
        var run = try e.Execution(*ProjectedInput, *ImmutableGroups).init(t.allocator, bound, &input, &groups);
        defer run.deinit();
        var seen: usize = 0;
        while (true) {
            const event = run.step() catch |err| {
                try t.expect(include_failure);
                try t.expectEqual(error.DivisionByZero, err);
                try t.expectEqual(@as(usize, 0), seen);
                try t.expectEqual(@as(u64, 3), input.reads);
                break;
            };
            switch (event) {
                .progress => {},
                .complete => {
                    try t.expect(!include_failure);
                    try t.expectEqual(@as(usize, 1), seen);
                    break;
                },
                .row => |owned| {
                    var row = owned;
                    defer row.deinit();
                    try t.expectEqual(@as(u64, 3), input.reads);
                    try t.expectEqual(@as(i128, 300), row.cells[0].value.atom.decimal);
                    seen += 1;
                },
            }
        }
    }
}
fn number(value: @import("transit_sql_frontend").RelationalValues.Value) ?i64 {
    return if (value) |present| present.integer else null;
}
fn expectNumbers(expected: []const ?i64, actual: []const @import("transit_sql_frontend").RelationalValues.Value) !void {
    try t.expectEqual(expected.len, actual.len);
    for (expected, actual) |a, b| try t.expectEqual(a, number(b));
}

test "sorted projection retains JSON and interval when only the independent key is comparable" {
    const frontend = @import("transit_sql_frontend");
    const cols = [_]table.Column{
        .{ .id = 1, .name = "id", .type = .int64, .nullable = false },
        .{ .id = 2, .name = "doc", .type = .json, .nullable = true },
        .{ .id = 3, .name = "span", .type = .interval },
    };
    var source = sources[0];
    source.schema.columns = &cols;
    source.schema.next_column = 4;
    var query = try frontend.RelationalSql.parse(t.allocator, "SELECT id,doc,span FROM items l WHERE id > 0 ORDER BY id LIMIT 2", null);
    defer query.deinit();
    var plan = try query.bind(&.{source}, .captured, base().budgets, null);
    plan.budgets.resident_bytes = 8 * 1024 * 1024;
    var basis = try cuts();
    basis[0].schema = try source.schema.fingerprint();
    const bound: r.Bound = .{ .plan = plan, .cuts = basis[0..1] };
    const Rows = struct {
        projection: e.Projection,
        pub fn validate(_: *@This(), value: r.Bound) !void {
            try value.validate();
        }
        pub fn next(self: *@This(), _: u8, after: ?r.RowIdentity) !?e.Row {
            const i: usize = if (after) |id| @intCast(id.operation) else 0;
            const ids = [_]i64{ 3, 1, 2 };
            if (i == ids.len) return null;
            const cells = [_]frontend.Types.Values.Cell{
                .{ .value = .{ .atom = .{ .signed = ids[i] } } },
                if (i == 1) .null else .{ .value = .{ .json = "{\"wide\":9007199254740993}" } },
                .{ .value = .{ .atom = .{ .interval = .{ .months = -1, .days = @intCast(i), .nanos = std.math.minInt(i64) } } } },
            };
            return try self.projection.row(t.allocator, .{ .origin = 1, .operation = i + 1, .ordinal = 0 }, 0, &cols, &cells);
        }
    };
    var input: Rows = .{ .projection = try e.Projection.init(plan) };
    var groups: ImmutableGroups = .{ .tree = try Index.init(t.allocator, bound, null) };
    defer groups.deinit();
    const Engine = e.Execution(*Rows, *ImmutableGroups);
    var run = try Engine.init(t.allocator, bound, &input, &groups);
    defer run.deinit();
    var seen: usize = 0;
    while (true) {
        const saved = try run.checkpoint(groups.tree.root);
        const encoded = try saved.encodeAlloc(t.allocator, bound);
        defer t.allocator.free(encoded);
        var decoded = try Checkpoint.decode(t.allocator, bound, encoded);
        defer decoded.deinit();
        run.deinit();
        run = try Engine.restore(t.allocator, bound, &input, &groups, decoded);
        switch (try run.step()) {
            .progress => {},
            .complete => break,
            .row => |owned| {
                var row = owned;
                defer row.deinit();
                seen += 1;
                try t.expectEqual(seen, row.cells[0].value.atom.signed);
                if (seen == 1) try t.expect(row.cells[1] == .null) else try t.expectEqualStrings("{\"wide\":9007199254740993}", row.cells[1].value.json);
                try t.expectEqualDeep(frontend.Types.Semantics.Interval{ .months = -1, .days = @intCast(seen), .nanos = std.math.minInt(i64) }, row.cells[2].value.atom.interval);
            },
        }
    }
    try t.expectEqual(@as(usize, 2), seen);
    for ([_][]const u8{ "SELECT id FROM items l ORDER BY doc", "SELECT span FROM items l GROUP BY span" }) |invalid| {
        var bad = try frontend.RelationalSql.parse(t.allocator, invalid, null);
        defer bad.deinit();
        try t.expectError(error.UnsupportedRelationalType, bad.bind(&.{source}, .captured, base().budgets, null));
    }
}

test "relational filters inspect a state at the referenced operand and preserve failure order" {
    const Kernel = @import("RelationalKernel.zig");
    const field = r.Column{ .source = 0, .id = 2 };
    const input = [_]e.Cell{ .{ .value = .{ .atom = .{ .signed = 1 } } }, .{ .type_error = .binary } };
    var row = try e.Row.fromCells(t.allocator, .{ .origin = 1, .operation = 1, .ordinal = 0 }, &columns, &input);
    defer row.deinit();
    var plan = base();
    plan.filter = .{ .instructions = &.{.{ .compare = .{ .column = .{ .source = 0, .id = 1 }, .op = .equal, .value = .{ .integer = 0 } } }} };
    try t.expect(!try Kernel.bind(plan).predicate.matches(row, null));
    plan.filter = .{ .instructions = &.{.{ .is_null = field }} };
    try t.expect(!try Kernel.bind(plan).predicate.matches(row, null));
    plan.filter = .{ .instructions = &.{.{ .compare = .{ .column = field, .op = .equal, .value = .{ .integer = 0 } } }} };
    try t.expectError(error.QueryTypeError, Kernel.bind(plan).predicate.matches(row, null));
    const values = @import("transit_sql_frontend").RelationalValues;
    try t.expectError(error.QueryTypeError, values.order(row.values[1], null, columns[1]));
    try t.expectError(error.QueryTypeError, values.order(null, row.values[1], columns[1]));
    try t.expectError(error.MissingRequiredField, e.Row.fromCells(t.allocator, row.identity, &columns, &.{ input[0], .missing }));
}
