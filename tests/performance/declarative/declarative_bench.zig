//! Transit-authored component probes, not complete TPC workloads or durable I/O.
const std = @import("std");
const s = @import("transit_storage");
const f = @import("transit_fuze");
const p = @import("transit_protocol");
const Tracker = @import("transit_memory").AllocationProbe;
const m = f.Unified;
const builtin = @import("builtin");
const Case = struct { id: []const u8, kind: enum { select, declaration, mutation }, source: []const u8, sql: []const u8 };
const Probe = struct { id: []const u8, kind: enum { select, declaration, table_schema, mutation }, sql: []const u8 };
const Config = struct {
    rows: usize,
    page_rows: usize,
    seed: u32,
    iterations: usize,
    compile_iterations: usize,
    verify_dir: ?[]const u8 = null,
    cases: []const Case,
    probes: []const Probe,
};
const schema: f.TableSchema.Schema = .{ .object = 1, .revision = 1, .next_column = 3, .columns = &.{
    .{ .id = 1, .name = "id", .type = .int64, .nullable = false },
    .{ .id = 2, .name = "quantity", .type = .int64 },
}, .primary_key = &.{1} };
const Table = s.TablePartition;
const d = p.DataLifecycle;
const object: d.Object = .{ .scope = .{ .realm = 1, .resource = 2, .catalog = 3 }, .branch = 1, .object = schema.object };
const CandidateResult = struct { matched: u64, changed: u64, rows: [5]?[2]?i64 = @splat(null) };

fn acquire(_: *anyopaque) !Table.Guard.Fence {
    return .{ .writer_epoch = 1, .policy_epoch = 1 };
}
fn release(_: *anyopaque) void {}

fn binding(table: *const Table, operation: u64, action: d.Action, digest: [32]u8) d.Binding {
    return .{ .definition = p.Growth.current_definition, .identity = .{ .scope = object.scope, .principal = 4, .operation = operation }, .target = object, .action = action, .expected_definition = if (action == .create) null else table.root.interpretation, .expected_data = if (action == .create) null else .{ .partition = table.root.partition, .next_lsn = table.root.next_lsn }, .intent = digest };
}

const Source = struct { begin: p.Transaction.Begin, pin: Table.SnapshotHandle };

fn seed(allocator: std.mem.Allocator, table: *Table, guard: Table.Guard) !Source {
    try table.recover();
    _ = try table.apply(binding(table, 1, .create, @splat(1)), &.{}, .point, guard);
    const insert = binding(table, 2, .insert, @splat(2));
    var cells: [2][2]f.Types.Values.Cell = undefined;
    var changes: [2]Table.Change = undefined;
    for ([_]?i64{ 50, null }, 0..) |quantity, i| {
        cells[i] = .{ .{ .value = .{ .atom = .{ .signed = i + 1 } } }, if (quantity) |n| .{ .value = .{ .atom = .{ .signed = n } } } else .null };
        changes[i] = .{ .put = .{ .row = .{ .identity = try s.TableDmlIntent.insertIdentity(insert.identity, @intCast(i)), .cells = &cells[i] }, .expect = .absent } };
    }
    _ = try table.apply(insert, &changes, .bulk, guard);
    const cut: d.Position = .{ .partition = table.root.partition, .next_lsn = table.root.next_lsn };
    const identity: p.Transaction.Identity = .{ .begin = .{ .scope = object.scope, .principal = 4, .operation = 3 }, .branch = 1 };
    var selection = try s.TransactionDirectory.init(allocator, table.objects, identity, .participants, 1, 1, 1024 * 1024);
    defer selection.deinit();
    try selection.put(.{ .participant = .{ .state = .{ .kind = .table, .access = .write, .guard = .{ .source = .{ .interpretation = table.root.interpretation, .accepted = cut }, .changed_lsn = table.root.changed_lsn } } } });
    const begin: p.Transaction.Begin = .{ .definition = p.Growth.current_definition, .identity = identity, .mode = .serializable, .selection = .explicit_objects, .objects = try selection.seal(), .catalog = .{ .partition = 1, .next_lsn = 1 }, .limits = .{ .resident_bytes = 16 * 1024 * 1024, .workspace_bytes = 64 * 1024 * 1024, .participants = 1, .statements = 1, .savepoints = 1 }, .deadline = null, .execution = null };
    return .{ .begin = begin, .pin = try table.pin(identity.begin, cut, guard) };
}

/// Each sample starts at the same pin and executes one provisional statement.
/// Count and decode every resulting row before discarding its private workspace.
fn candidate(allocator: std.mem.Allocator, table: *Table, source: Source, guard: Table.Guard, plan: f.TableDml.Plan) !CandidateResult {
    var work = try s.TableWorkspace.init(allocator, table, source.begin, source.pin, null, guard);
    defer work.deinit();
    const action: d.Action = switch (plan.action) {
        .insert => .insert,
        .update => .update,
        .delete => .delete,
        .truncate => .truncate,
    };
    const exact = binding(&work.table, 4, action, try plan.fingerprint(allocator));
    const changes = try allocator.alloc(Table.Change, if (plan.action == .insert) plan.action.insert.len else 0);
    defer allocator.free(changes);
    if (plan.action == .insert) for (changes, plan.action.insert, 0..) |*change, cells, ordinal| {
        change.* = .{ .put = .{ .row = .{ .identity = try s.TableDmlIntent.insertIdentity(exact.identity, @intCast(ordinal)), .cells = cells }, .expect = .absent } };
    };
    const outcome = try work.execute(.{ .transaction = source.begin.identity, .sequence = 1, .intent = exact.intent }, .{ .binding = exact, .interpretation = work.table.root.declared(), .changes = changes, .ingestion = .bulk, .statement = if (action == .insert) null else plan }, guard);
    if (outcome != .provisional) return error.BenchmarkMutationRejected;
    var result: CandidateResult = .{ .matched = outcome.provisional.matched, .changed = outcome.provisional.affected };
    var cursor: ?s.TreeStore.pages.Key = null;
    var count: usize = 0;
    while (true) {
        const page = try work.table.scan(work.table.root, cursor);
        for (page.entries) |slot| if (slot) |entry| {
            if (count == result.rows.len) return error.BenchmarkRowsExceeded;
            var owned = try work.table.readRow(allocator, work.table.root, entry.key, entry.value);
            defer owned.deinit();
            const cells = owned.row().cells;
            result.rows[count] = .{ @intCast(cells[0].value.atom.signed), if (cells[1] == .null) null else @intCast(cells[1].value.atom.signed) };
            count += 1;
        };
        cursor = page.next orelse break;
    }
    if (count != work.table.root.live_rows) return error.IncompleteMutationRows;
    return result;
}
fn emit(out: *std.Io.Writer, value: anytype) !void {
    try std.json.Stringify.value(value, .{}, out);
    try out.writeByte('\n');
}
fn elapsed(io: std.Io, start: std.Io.Timestamp) i96 {
    return start.durationTo(std.Io.Clock.awake.now(io)).toNanoseconds();
}
fn execute(io: std.Io, c: Config, index: usize, bound: m.Plan.Bound, workspace: []u8, output: []u8, verify: bool) !m.Stream.Progress {
    var progress: m.Stream.Progress = .start(bound);
    var offset: usize = 0;
    const cancelled = f.execution.Cancellation.init(false);
    while (progress.finished == null) {
        var cells: [m.max_rows][2]m.Cell = undefined;
        var rows: [m.max_rows]m.Row = undefined;
        const count = @min(c.page_rows, c.rows - offset);
        for (0..count) |i| {
            const n = offset + i;
            cells[i] = .{ .{ .value = .{ .int64 = @intCast(n) } }, if (n % 13 == 0) .null else .{ .value = .{ .int64 = @intCast((n * 17 + c.seed) % 101) } } };
            rows[i] = .{ .cells = &cells[i] };
        }
        const next = try m.Stream.step(bound, progress, .{ .basis = bound.basis, .ordinal = progress.pages, .rows = rows[0..count], .end = offset + count == c.rows }, workspace, output, &cancelled);
        if (next.segment) |segment| {
            std.mem.doNotOptimizeAway(segment.bytes);
            if (verify) {
                var path: [4096]u8 = undefined;
                const name = try std.fmt.bufPrint(&path, "{s}/{d}-{d}.arrow", .{ c.verify_dir.?, index, progress.segments });
                try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = name, .data = segment.bytes });
            }
        }
        progress = next.progress;
        offset += count;
    }
    return progress;
}
pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 2) return error.Usage;
    const parsed = try std.json.parseFromSlice(Config, a, try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], a, .limited(1024 * 1024)), .{});
    const c = parsed.value;
    if (c.rows > 1000000 or c.page_rows == 0 or c.page_rows > m.max_rows or c.iterations == 0 or c.iterations > 1000 or c.compile_iterations == 0 or c.compile_iterations > 1000000 or c.cases.len > 128 or c.probes.len > 128) return error.InvalidBudget;
    var buffer: [8192]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    const out = &stdout.interface;
    try emit(out, .{ .kind = "metadata", .optimization = @tagName(builtin.mode), .compiler = builtin.zig_version_string, .workspace_bytes = m.Arrow.working_bytes, .segment_bytes = m.Arrow.segment_bytes });
    const columns = [_]m.Column{ .{ .name = try m.Name.init("id"), .type = .int64 }, .{ .name = try m.Name.init("quantity"), .type = .int64 } };
    const workspace = try a.alloc(u8, m.Arrow.working_bytes);
    const output = try a.alloc(u8, m.Arrow.segment_bytes);
    var memory: [16384]u8 = undefined;
    var allocator = std.heap.FixedBufferAllocator.init(&memory);
    for (c.cases, 0..) |case, index| {
        const source: m.Sql.Source = .{ .name = try m.Name.init(case.source), .schema = .{ .columns = &columns } };
        const start = std.Io.Clock.awake.now(init.io);
        for (0..c.compile_iterations) |_| {
            allocator.reset();
            switch (case.kind) {
                .select => std.mem.doNotOptimizeAway(try m.Sql.plan(allocator.allocator(), case.sql, source)),
                .declaration => {
                    var definition = try f.TableDdl.compile(allocator.allocator(), case.sql, null, null);
                    defer definition.deinit();
                    std.mem.doNotOptimizeAway(definition.statement);
                },
                .mutation => {
                    var compiled = try f.TableDml.compile(allocator.allocator(), case.sql, case.source, schema, null);
                    defer compiled.deinit();
                    std.mem.doNotOptimizeAway(compiled.plan);
                },
            }
        }
        try emit(out, .{ .id = case.id, .phase = "compile", .iterations = c.compile_iterations, .elapsed_ns = elapsed(init.io, start) });
        switch (case.kind) {
            .select => {
                allocator.reset();
                const plan = try m.Sql.plan(allocator.allocator(), case.sql, source);
                var bytes: [m.Codec.max_plan_bytes]u8 = undefined;
                const restored = try m.Codec.decode(try m.Codec.encode(plan, &bytes));
                const bound = try restored.bind(.{ .kind = .table, .resource = 7, .revision = 1, .contract = @splat(1), .schema = try source.schema.fingerprint() }, source.schema);
                const verified = try execute(init.io, c, index, bound, workspace, output, c.verify_dir != null);
                const begin = std.Io.Clock.awake.now(init.io);
                for (0..c.iterations) |_| {
                    const result = try execute(init.io, c, index, bound, workspace, output, false);
                    if (!std.meta.eql(result, verified)) return error.UnstableResult;
                }
                try emit(out, .{ .id = case.id, .phase = "execute", .iterations = c.iterations, .elapsed_ns = elapsed(init.io, begin), .scanned = verified.scanned, .selected = verified.selected, .rows = verified.rows, .segments = verified.segments, .sum = verified.sum, .finished = verified.finished });
            },
            .declaration => {
                var definition = try f.TableDdl.compile(init.gpa, case.sql, null, null);
                defer definition.deinit();
                const actual_schema = try definition.statement.create.bind(1);
                if (!std.mem.eql(u8, &try schema.fingerprint(), &try actual_schema.fingerprint())) return error.IncorrectSchema;
                var arena: std.heap.ArenaAllocator = .init(init.gpa);
                defer arena.deinit();
                try emit(out, .{ .id = case.id, .phase = "verify_declaration", .schema = try f.TableSchemaJson.foreign(&arena, actual_schema) });
            },
            .mutation => {
                var compiled = try f.TableDml.compile(init.gpa, case.sql, case.source, schema, null);
                defer compiled.deinit();
                var probe: Tracker = .{ .parent = init.gpa };
                const heap = probe.allocator();
                var wal = s.LocalWal.LocalWal.initMemory(heap);
                defer wal.deinit();
                var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(heap);
                defer objects.deinit();
                var table = try Table.init(heap, 17, .{ .object = object, .revision = 1, .schema = schema, .properties = "" }, wal.log(), objects.objectStore(), .{ .resident_pages = 1 });
                defer table.deinit();
                const guard: Table.Guard = .{ .context = &table, .acquire = acquire, .release = release };
                const original = try seed(heap, &table, guard);
                const initial = table.root;
                const initial_appends = wal.appends;
                const verified = try candidate(heap, &table, original, guard, compiled.plan);
                try emit(out, .{ .id = case.id, .phase = "verify_mutation", .candidate = verified });
                probe.begin(false);
                const begin = std.Io.Clock.awake.now(init.io);
                for (0..c.compile_iterations) |_| {
                    const result = try candidate(heap, &table, original, guard, compiled.plan);
                    if (!std.meta.eql(result, verified)) return error.UnstableMutation;
                    std.mem.doNotOptimizeAway(result);
                }
                const duration = elapsed(init.io, begin);
                if (!std.meta.eql(initial, table.root) or wal.appends != initial_appends) return error.BenchmarkSourceChanged;
                try emit(out, .{ .id = case.id, .phase = "build_workspace", .iterations = c.compile_iterations, .elapsed_ns = duration, .allocations = probe.counts.alloc_successes, .allocated_bytes = probe.counts.acquired_bytes, .wal_appends = wal.appends - initial_appends });
                try table.releaseSnapshot(original.pin, guard);
            },
        }
    }
    const source: m.Sql.Source = .{ .name = try m.Name.init("stock"), .schema = .{ .columns = &columns } };
    for (c.probes) |probe| {
        allocator.reset();
        const rejection: ?anyerror = blk: {
            switch (probe.kind) {
                .select => _ = m.Sql.plan(allocator.allocator(), probe.sql, source) catch |err| break :blk err,
                .declaration, .table_schema => {
                    var definition = f.TableDdl.compile(allocator.allocator(), probe.sql, null, null) catch |err| break :blk err;
                    defer definition.deinit();
                    _ = definition.statement.create.bind(1) catch |err| break :blk err;
                },
                .mutation => {
                    var compiled = f.TableDml.compile(allocator.allocator(), probe.sql, "stock", schema, null) catch |err| break :blk err;
                    defer compiled.deinit();
                },
            }
            break :blk null;
        };
        try emit(out, .{ .id = probe.id, .phase = "capability_probe", .err = if (rejection) |err| @errorName(err) else null });
    }
    try out.flush();
}
