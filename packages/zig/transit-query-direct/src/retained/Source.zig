//! Retained source adapters for single-source DirectTable, DirectKV (scalar
//! 5-state decoded and declared-schema), and multi-Table independent-snapshot
//! relational execution (`f.RelationalExecution` + `f.RelationalIndex`).
const std = @import("std");
const q = @import("../root.zig");
const r = @import("Records.zig");
const Pin = @import("Pin.zig");
const c = r.c;
const f = r.f;
const p = r.p;
const d = r.d;
const w = r.w;
const KV = c.DirectKVClient;

pub const UnifiedPage = struct {
    kind: r.SourceKind,
    object: u64,
    binding: [32]u8,
    ordinal: u64,
    count: u8 = 0,
    done: bool = false,
    owned_table_rows: [f.LogicalArrow.max_rows]?f.TableRow.Owned = @splat(null),
    cells: [f.LogicalArrow.max_rows][f.TableSchema.max_columns]f.Types.Values.Cell = undefined,
    rows: [f.LogicalArrow.max_rows]f.LogicalArrow.Row = undefined,
    table_keys: [f.LogicalArrow.max_rows]?f.TableRow.Identity = @splat(null),
    kv_keys: [f.LogicalArrow.max_rows]?[]const u8 = @splat(null),
    decoding: [f.LogicalArrow.max_rows][2]?r.DecoderFailure = @splat(@splat(null)),
    next_cursor: r.ScanCursor,

    pub fn deinit(self: *UnifiedPage) void {
        for (&self.owned_table_rows) |*slot| {
            if (slot.*) |*owned| owned.deinit();
        }
        self.* = undefined;
    }

    pub fn enginePage(self: *UnifiedPage) f.LogicalStream.Page {
        for (0..self.count) |i| {
            self.rows[i] = switch (self.kind) {
                .table => .{ .cells = self.owned_table_rows[i].?.row().cells },
                .kv => .{ .cells = self.cells[i][0..2] },
            };
        }
        return .{
            .binding = self.binding,
            .ordinal = self.ordinal,
            .end = self.done,
            .rows = self.rows[0..self.count],
        };
    }
};

fn openTableReader(
    allocator: std.mem.Allocator,
    target: r.TableTarget,
    basis: r.RetainedBasis,
    delegated: c.DirectTableClient,
) !c.DirectTableReader {
    var reader = if (target.historical != null and std.meta.eql(basis.handle, target.historical.?.handle())) blk: {
        if (!std.meta.eql(basis.object, target.interpretation.interpretation.object)) return error.SourceChanged;
        break :blk try c.DirectTableReader.openCatalog(allocator, delegated, target.historical.?.snapshot, target.object);
    } else try c.DirectTableReader.open(allocator, delegated, basis.tableSnapshot());
    errdefer reader.deinit();

    if (target.projection) |proj| {
        try reader.projectTo(delegated, proj.declaration);
        if (!std.meta.eql(reader.basis.projection, proj)) return error.SourceChanged;
    }
    if (!std.meta.eql(reader.basis.interpretation, target.interpretation) or
        !std.meta.eql(reader.basis.accepted, basis.accepted))
        return error.SourceChanged;

    var declared_schema = try target.decodeSchema(allocator);
    defer declared_schema.deinit();
    if (!std.mem.eql(u8, &try reader.schema.schema.fingerprint(), &try declared_schema.schema.fingerprint()))
        return error.TableSchemaChanged;
    if (!std.meta.eql(f.QueryCollations.fromTable(reader.schema.schema), f.QueryCollations.fromTable(declared_schema.schema)))
        return error.TableSchemaChanged;
    return reader;
}

pub fn readTablePage(
    arena: *std.heap.ArenaAllocator,
    target: r.TableTarget,
    basis: r.RetainedBasis,
    delegated: c.DirectTableClient,
    plan: f.LogicalQuery.Plan,
    basis_fp: [32]u8,
    cursor: @FieldType(r.ScanCursor, "table"),
) !UnifiedPage {
    if (cursor.done) return error.QueryComplete;
    if (cursor.scanned > basis.row_count or (cursor.scanned == 0) != (cursor.after == null))
        return error.InvalidQueryCursor;
    if (!std.mem.eql(u8, &basis_fp, &plan.source_basis)) return error.SourceChanged;

    var reader = openTableReader(arena.allocator(), target, basis, delegated) catch |err|
        return Pin.readFailure(delegated, err);
    defer reader.deinit();

    const schema = reader.schema.schema;
    var key_storage: [f.TableSchema.max_columns]f.Types.Values.Cell = undefined;
    var single_inst: [1]f.LogicalPredicate.Program.Instruction = undefined;
    const program: ?f.LogicalPredicate.Program = switch (plan.predicate) {
        .program => |val| val,
        .compare => |val| blk: {
            single_inst[0] = .{ .atom = .{ .compare = val } };
            break :blk .{ .instructions = &single_inst };
        },
        else => null,
    };
    const pk_equality = if (reader.basis.catalog == null and reader.basis.projection == null and program != null)
        try (f.TableDml.Plan{
            .name = "retained",
            .schema = schema,
            .action = .delete,
            .predicate = program.?,
        }).primaryKeyEquality(&key_storage)
    else
        null;

    if (pk_equality) |pk_values| {
        if (cursor.ordinal != 0 or cursor.scanned != 0) return error.InvalidQueryCursor;
        var encoded_key: [f.Collation.max_sort_key_bytes]u8 = undefined;
        const sort_key = try f.Collation.encodePrimaryKeySortKey(schema, pk_values, false, &encoded_key);

        var out: UnifiedPage = .{
            .kind = .table,
            .object = target.object,
            .binding = basis_fp,
            .ordinal = 0,
            .done = true,
            .next_cursor = .{ .table = .{
                .ordinal = 1,
                .scanned = 0,
                .after = null,
                .done = true,
            } },
        };
        errdefer out.deinit();

        out.owned_table_rows[0] = reader.readKey(delegated, sort_key) catch |err|
            return Pin.readFailure(delegated, err);
        if (out.owned_table_rows[0]) |owned_row| {
            out.count = 1;
            out.table_keys[0] = owned_row.identity;
            out.next_cursor.table.scanned = 1;
            out.next_cursor.table.after = owned_row.identity;
        }
        reader.check(delegated) catch |err| return Pin.readFailure(delegated, err);
        return out;
    }

    reader.consumed = cursor.scanned;
    reader.after = if (cursor.after) |aft| .{
        .source = if (target.projection) |proj|
            try r.storage.TablePartition.projectionCursorSource(basis.handle, proj)
        else
            basis.handle.content,
        .after = try aft.encode(),
    } else null;

    var batch = (reader.next(delegated, .{ .rows = f.LogicalArrow.max_rows }) catch |err|
        return Pin.readFailure(delegated, err)) orelse return error.IncompleteSource;
    defer batch.deinit();

    var out: UnifiedPage = .{
        .kind = .table,
        .object = target.object,
        .binding = basis_fp,
        .ordinal = cursor.ordinal,
        .count = @intCast(batch.count),
        .done = batch.complete,
        .next_cursor = .{ .table = .{
            .ordinal = try std.math.add(u64, cursor.ordinal, 1),
            .scanned = reader.consumed,
            .after = cursor.after,
            .done = batch.complete,
        } },
    };
    errdefer out.deinit();

    for (0..batch.count) |i| {
        const owned_row = batch.rows[i].?;
        batch.rows[i] = null;
        out.owned_table_rows[i] = owned_row;
        out.table_keys[i] = owned_row.identity;
        out.next_cursor.table.after = owned_row.identity;
    }
    reader.check(delegated) catch |err| return Pin.readFailure(delegated, err);
    return out;
}

pub fn readKVPage(
    arena: *std.heap.ArenaAllocator,
    target: r.KVTarget,
    basis: r.RetainedBasis,
    delegated: c.DirectTableClient,
    plan: f.LogicalQuery.Plan,
    basis_fp: [32]u8,
    cursor: @FieldType(r.ScanCursor, "kv"),
) !UnifiedPage {
    if (cursor.done) return error.QueryComplete;
    if (!std.mem.eql(u8, &basis_fp, &plan.source_basis)) return error.SourceChanged;
    if (basis.kind != .kv or !std.meta.eql(basis.interpretation, target.interpretation))
        return error.SourceChanged;
    const kv_spec = basis.kv_spec orelse return error.SourceChanged;
    switch (target.mode) {
        .decoded => {
            if (kv_spec.value_type != .binary) return error.UnsupportedDecoder;
        },
        .declared => |expected_spec| {
            if (!std.mem.eql(u8, &try r.hash("transit.query.direct.kv-spec", kv_spec), &try r.hash("transit.query.direct.kv-spec", expected_spec)))
                return error.SourceChanged;
        },
    }

    const prefix_bytes = try target.prefix.decode(arena.allocator(), r.storage.KVPartition.max_key_bytes);
    const after_bytes: ?[]const u8 = if (cursor.after) |aft|
        try aft.decode(arena.allocator(), r.storage.KVPartition.max_key_bytes)
    else
        null;

    const scan_page = (KV.apply(arena, delegated, .{ .scan = .{
        .object = basis.object,
        .source = basis.handle,
        .prefix = prefix_bytes,
        .after = after_bytes,
        .limits = .{ .rows = f.LogicalArrow.max_rows },
    } }) catch |err| return Pin.readFailure(delegated, err)).page;

    if (!std.meta.eql(scan_page.interpretation, basis.interpretation) or
        !std.meta.eql(scan_page.position, basis.accepted))
        return error.SourceChanged;

    const next_after: ?w.Binary = if (scan_page.next) |nk|
        try w.Binary.encode(arena.allocator(), nk)
    else
        cursor.after;
    const is_done = scan_page.next == null;

    var out: UnifiedPage = .{
        .kind = .kv,
        .object = target.object,
        .binding = basis_fp,
        .ordinal = cursor.ordinal,
        .count = @intCast(scan_page.entries.len),
        .done = is_done,
        .next_cursor = .{ .kv = .{
            .ordinal = try std.math.add(u64, cursor.ordinal, 1),
            .after = next_after,
            .done = is_done,
        } },
    };
    errdefer out.deinit();

    for (scan_page.entries, 0..) |entry, i| {
        out.kv_keys[i] = entry.key;
        switch (target.mode) {
            .decoded => |pair| {
                out.cells[i][0] = try r.decodeKVScalar(pair.key, arena.allocator(), entry.key, &out.decoding[i][0]);
                const val_bytes: []const u8 = switch (entry.value) {
                    .null => return error.QueryTypeError,
                    .value => |v| if (v == .atom and v.atom == .bytes) v.atom.bytes else return error.QueryTypeError,
                    else => return error.QueryTypeError,
                };
                out.cells[i][1] = try r.decodeKVScalar(pair.value, arena.allocator(), val_bytes, &out.decoding[i][1]);
            },
            .declared => {
                out.cells[i][0] = .{ .value = .{ .atom = .{ .bytes = entry.key } } };
                out.cells[i][1] = entry.value;
            },
        }
    }

    // Recheck snapshot authority after buffering the page, matching DirectTableReader.check.
    _ = KV.apply(arena, delegated, .{ .snapshot = .{
        .object = basis.object,
        .handle = basis.handle,
    } }) catch |err| return Pin.readFailure(delegated, err);

    return out;
}

pub fn captureRuntimeWitness(
    allocator: std.mem.Allocator,
    plan: f.LogicalQuery.Plan,
    page: *const UnifiedPage,
    failed: f.LogicalStream.Failure,
) !?r.RuntimeWitness {
    const col_idx = failed.column orelse return null;
    if (plan.schema != .structure or col_idx >= plan.schema.structure.len + plan.scalars.instructions.len)
        return null;
    if (failed.page_row >= page.count or failed.row == 0) return null;
    const field = try plan.inputField(col_idx);

    var key_kind: r.RuntimeWitness.KeyKind = .none;
    var key_len: u16 = 0;
    var key_prefix_bytes: []const u8 = &.{};
    var table_id_buf: [20]u8 = undefined;

    switch (page.kind) {
        .table => if (page.table_keys[failed.page_row]) |tid| {
            table_id_buf = try tid.encode();
            key_kind = .table;
            key_len = 20;
            key_prefix_bytes = &table_id_buf;
        },
        .kv => if (page.kv_keys[failed.page_row]) |kbytes| {
            key_kind = .kv;
            key_len = @intCast(@min(kbytes.len, std.math.maxInt(u16)));
            key_prefix_bytes = kbytes[0..@min(kbytes.len, 64)];
        },
    }

    var decoding: r.RuntimeWitness.Decoding = .none;
    var actual_bytes: u16 = 0;
    if (page.kind == .kv and col_idx < 2) {
        if (page.decoding[failed.page_row][col_idx]) |dec_fail| {
            decoding = switch (dec_fail.reason) {
                .invalid_utf8 => .invalid_utf8,
                .invalid_length => .invalid_length,
                .invalid_boolean => .invalid_boolean,
                .nonfinite_float => .nonfinite_float,
            };
            actual_bytes = dec_fail.actual_bytes;
        }
    }

    const col_name = try allocator.dupe(u8, field.name[0..@min(field.name.len, 64)]);
    const witness: r.RuntimeWitness = .{
        .object = page.object,
        .row = failed.row,
        .kind = page.kind,
        .operation = switch (failed.operation) {
            .validate => .validate,
            .predicate => .predicate,
            .projection => .projection,
            .count => .count,
            .sum => .sum,
        },
        .column_index = col_idx,
        .column_name = col_name,
        .instruction = failed.instruction,
        .expected_type = std.meta.activeTag(field.type),
        .key_kind = key_kind,
        .key_length = key_len,
        .key_prefix = try w.Binary.encode(allocator, key_prefix_bytes),
        .decoding = decoding,
        .actual_bytes = actual_bytes,
    };
    try witness.validate();
    return witness;
}

/// Multi-Table source vector reader over frozen `RetainedBasis` snapshots for
/// `f.RelationalExecution`. Validates all contributing and noncontributing
/// sources on every step.
pub const RelationalSources = struct {
    allocator: std.mem.Allocator,
    rel: r.RelationalQuery,
    plan: f.Relational.Plan,
    bases: [f.Relational.max_sources]r.RetainedBasis,
    clients: [f.Relational.max_sources]c.DirectTableClient,
    cuts: [f.Relational.max_sources]f.Relational.Cut,
    reads: u64 = 0,
    read_limit: u64,
    projection: f.RelationalExecution.Projection,

    pub fn open(
        allocator: std.mem.Allocator,
        rel: r.RelationalQuery,
        plan: f.Relational.Plan,
        bases: []const r.RetainedBasis,
        delegated_clients: []const c.DirectTableClient,
        read_limit: u64,
    ) !RelationalSources {
        if (bases.len != rel.sources.len or delegated_clients.len != rel.sources.len or plan.sources.len != rel.sources.len)
            return error.InvalidRelationalSources;
        var self: RelationalSources = .{
            .allocator = allocator,
            .rel = rel,
            .plan = plan,
            .bases = undefined,
            .clients = undefined,
            .cuts = undefined,
            .read_limit = read_limit,
            .projection = try f.RelationalExecution.Projection.init(plan),
        };
        for (rel.sources, plan.sources, bases, delegated_clients, 0..) |src, declared, b, cli, i| {
            self.bases[i] = b;
            self.clients[i] = cli;
            self.cuts[i] = .{
                .domain = .{ .table_partition = .{
                    .branch = src.branch,
                    .object = src.object,
                    .partition = b.accepted.partition,
                } },
                .resource = src.scope.resource,
                .revision = b.accepted.next_lsn,
                .commitment = try b.fingerprint(),
                .schema = try declared.schema.fingerprint(),
            };
        }
        try self.validate(self.bound());
        return self;
    }

    pub fn bound(self: *const RelationalSources) f.Relational.Bound {
        return .{ .plan = self.plan, .cuts = self.cuts[0..self.rel.sources.len] };
    }

    pub fn validate(self: *RelationalSources, expected: f.Relational.Bound) !void {
        if (!std.mem.eql(u8, &try expected.fingerprint(), &try self.bound().fingerprint()))
            return error.RelationalSourceChanged;
        for (0..self.rel.sources.len) |i| {
            if ((try self.rel.sourceOrdinal(i)) != i) continue;
            const cli = self.clients[i];
            const b = self.bases[i];
            const resp = cli.call(.{ .snapshot = .{
                .object = b.object,
                .handle = b.handle,
            } }) catch |err| return Pin.readFailure(cli, err);
            defer resp.deinit();
            const obs = resp.value.result.snapshot;
            if (!std.meta.eql(obs.interpretation, b.interpretation) or !std.meta.eql(obs.accepted, b.accepted))
                return error.RelationalSourceChanged;
        }
    }

    pub fn next(self: *RelationalSources, ordinal: u8, after: ?f.Relational.RowIdentity) !?f.RelationalExecution.Row {
        if (ordinal >= self.rel.sources.len) return error.InvalidRelationalSources;
        if (self.reads >= self.read_limit) return error.RelationalWorkBudget;
        self.reads += 1;
        try self.validate(self.bound());

        const src = self.rel.sources[ordinal];
        const b = self.bases[ordinal];
        const cli = self.clients[ordinal];
        var reader = openTableReader(self.allocator, src, b, cli) catch |err| return Pin.readFailure(cli, err);
        defer reader.deinit();

        var batch = reader.readAfter(cli, after, .{ .rows = 1 }) catch |err| return Pin.readFailure(cli, err);
        defer batch.deinit();
        try self.validate(self.bound());
        if (batch.count == 0) return null;
        const owned = batch.rows[0].?;
        return try self.projection.row(
            self.allocator,
            owned.identity,
            ordinal,
            self.plan.sources[ordinal].schema.columns,
            owned.row().cells,
        );
    }
};

/// DirectKV-backed immutable AVL node store for `f.RelationalIndex`, supporting
/// multi-step crash recovery without local disk spill files.
pub const RelationalNodeStore = struct {
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    job_id: u64,
    first_id: u64,
    previous_bytes: u64,
    spill_quota: u64,
    work_limit: u64,
    work: u64 = 0,
    staged: std.ArrayListUnmanaged([]u8) = .empty,
    staged_bytes: u64 = 0,

    pub fn init(
        allocator: std.mem.Allocator,
        client: c.DirectTableClient,
        storage: r.Storage,
        job_id: u64,
        first_id: u64,
        previous_bytes: u64,
        spill_quota: u64,
        work_limit: u64,
    ) !RelationalNodeStore {
        if (first_id == 0 or work_limit == 0) return error.InvalidQueryRecord;
        if (previous_bytes > spill_quota) return error.RelationalSpillBudget;
        return .{
            .allocator = allocator,
            .client = client,
            .storage = storage,
            .job_id = job_id,
            .first_id = first_id,
            .previous_bytes = previous_bytes,
            .spill_quota = spill_quota,
            .work_limit = work_limit,
        };
    }

    pub fn deinit(self: *RelationalNodeStore) void {
        for (self.staged.items) |buf| self.allocator.free(buf);
        self.staged.deinit(self.allocator);
        self.* = undefined;
    }

    fn charge(self: *RelationalNodeStore) !void {
        if (self.work >= self.work_limit) return error.RelationalWorkBudget;
        self.work += 1;
    }

    pub fn nextNodeId(self: *const RelationalNodeStore) u64 {
        return self.first_id + self.staged.items.len;
    }

    pub fn totalBytes(self: *const RelationalNodeStore, extra_bytes: usize) !u64 {
        const sum1 = try std.math.add(u64, self.previous_bytes, self.staged_bytes);
        const total = try std.math.add(u64, sum1, extra_bytes);
        if (total > self.spill_quota) return error.RelationalSpillBudget;
        return total;
    }

    pub fn save(self: *RelationalNodeStore, bytes: []const u8) !u64 {
        try self.charge();
        if (bytes.len == 0 or bytes.len > f.RelationalIndex.max_record_bytes)
            return error.InvalidQueryRecord;
        const new_staged = try std.math.add(u64, self.staged_bytes, bytes.len);
        if (try std.math.add(u64, self.previous_bytes, new_staged) > self.spill_quota)
            return error.RelationalSpillBudget;
        const copy = try self.allocator.dupe(u8, bytes);
        errdefer self.allocator.free(copy);
        try self.staged.append(self.allocator, copy);
        self.staged_bytes = new_staged;
        return self.first_id + self.staged.items.len - 1;
    }

    pub fn read(self: *RelationalNodeStore, id: u64, output: []u8) ![]const u8 {
        try self.charge();
        if (id >= self.first_id) {
            const offset = id - self.first_id;
            if (offset >= self.staged.items.len) return error.InvalidQueryRecord;
            const buf = self.staged.items[@intCast(offset)];
            if (output.len < buf.len) return error.InvalidQueryRecord;
            @memcpy(output[0..buf.len], buf);
            return output[0..buf.len];
        }
        return readChunkedKVValue(self.allocator, self.client, self.storage, self.job_id, .node, id, output);
    }

    /// Persists all newly created AVL nodes into `control_kv` before the step's
    /// checkpoint root advances. Uses `expect = .any` with deterministic content
    /// so retries after worker interruption are idempotent.
    pub fn flushNodes(self: *RelationalNodeStore, base_op_id: *u64) !void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();

        var changes_buf: [r.storage.KVPartition.max_changes]r.storage.KVPartition.Change = undefined;
        var count: usize = 0;

        for (self.staged.items, 0..) |node_bytes, idx| {
            const node_id = self.first_id + idx;
            var offset: usize = 0;
            var part_ord: u8 = 0;
            while (offset < node_bytes.len) : (part_ord += 1) {
                const take = @min(r.kv_node_chunk_bytes, node_bytes.len - offset);
                var header_and_chunk = try arena.allocator().alloc(u8, 5 + take);
                header_and_chunk[0] = @intCast((node_bytes.len + r.kv_node_chunk_bytes - 1) / r.kv_node_chunk_bytes);
                std.mem.writeInt(u32, header_and_chunk[1..5], @intCast(node_bytes.len), .little);
                @memcpy(header_and_chunk[5..], node_bytes[offset..][0..take]);

                const k_ptr = try arena.allocator().create([32]u8);
                k_ptr.* = r.jobRelNodeKey(self.job_id, node_id, part_ord);
                changes_buf[count] = .{ .put = .{
                    .key = k_ptr,
                    .value = .{ .value = .{ .atom = .{ .bytes = header_and_chunk } } },
                    .expect = .any,
                } };
                count += 1;
                offset += take;

                if (count == r.storage.KVPartition.max_changes) {
                    try flushChangeBatch(&arena, self.client, self.storage, base_op_id.*, changes_buf[0..count]);
                    base_op_id.* += 1;
                    count = 0;
                    _ = arena.reset(.retain_capacity);
                }
            }
        }
        if (count > 0) {
            try flushChangeBatch(&arena, self.client, self.storage, base_op_id.*, changes_buf[0..count]);
            base_op_id.* += 1;
        }
    }
};

pub const ChunkedKind = enum { node, checkpoint };

pub fn writeChunkedKVValue(
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    base_op_id: *u64,
    job_id: u64,
    kind: ChunkedKind,
    record_id: u64,
    bytes: []const u8,
) !u8 {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();

    const total_parts: u8 = @intCast((bytes.len + r.kv_node_chunk_bytes - 1) / r.kv_node_chunk_bytes);
    if (total_parts == 0) return error.InvalidQueryRecord;

    var changes_buf: [r.storage.KVPartition.max_changes]r.storage.KVPartition.Change = undefined;
    var count: usize = 0;
    var offset: usize = 0;
    var part_ord: u8 = 0;

    while (offset < bytes.len) : (part_ord += 1) {
        const take = @min(r.kv_node_chunk_bytes, bytes.len - offset);
        var buf = try arena.allocator().alloc(u8, 5 + take);
        buf[0] = total_parts;
        std.mem.writeInt(u32, buf[1..5], @intCast(bytes.len), .little);
        @memcpy(buf[5..], bytes[offset..][0..take]);

        const k_ptr = try arena.allocator().create([32]u8);
        k_ptr.* = switch (kind) {
            .node => r.jobRelNodeKey(job_id, record_id, part_ord),
            .checkpoint => r.jobRelCkptKey(job_id, record_id, part_ord),
        };
        changes_buf[count] = .{ .put = .{
            .key = k_ptr,
            .value = .{ .value = .{ .atom = .{ .bytes = buf } } },
            .expect = .any,
        } };
        count += 1;
        offset += take;

        if (count == r.storage.KVPartition.max_changes) {
            try flushChangeBatch(&arena, client, storage, base_op_id.*, changes_buf[0..count]);
            base_op_id.* += 1;
            count = 0;
            _ = arena.reset(.retain_capacity);
        }
    }
    if (count > 0) {
        try flushChangeBatch(&arena, client, storage, base_op_id.*, changes_buf[0..count]);
        base_op_id.* += 1;
    }
    return total_parts;
}

pub fn readChunkedKVValue(
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    job_id: u64,
    kind: ChunkedKind,
    record_id: u64,
    output: []u8,
) ![]const u8 {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();

    var part_ord: u8 = 0;
    var expected_parts: ?u8 = null;
    var expected_len: ?usize = null;
    var written: usize = 0;

    while (true) : (part_ord += 1) {
        _ = arena.reset(.retain_capacity);
        const key = switch (kind) {
            .node => r.jobRelNodeKey(job_id, record_id, part_ord),
            .checkpoint => r.jobRelCkptKey(job_id, record_id, part_ord),
        };
        const read = (try KV.apply(&arena, client, .{ .get = .{
            .object = storage.control_kv.object,
            .key = &key,
        } })).value;
        const cell = read.value orelse return error.MissingQueryProgress;
        if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidQueryRecord;
        const raw = cell.value.atom.bytes;
        if (raw.len < 6) return error.InvalidQueryRecord;
        const parts = raw[0];
        const total_len: usize = std.mem.readInt(u32, raw[1..5], .little);
        if (parts == 0 or total_len == 0 or total_len > output.len) return error.InvalidQueryRecord;
        if (expected_parts) |ep| {
            if (ep != parts or expected_len.? != total_len) return error.InvalidQueryRecord;
        } else {
            expected_parts = parts;
            expected_len = total_len;
        }
        const payload = raw[5..];
        if (written + payload.len > total_len) return error.InvalidQueryRecord;
        @memcpy(output[written..][0..payload.len], payload);
        written += payload.len;
        if (part_ord + 1 == parts) break;
    }
    if (written != expected_len.?) return error.InvalidQueryRecord;
    return output[0..written];
}

fn flushChangeBatch(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    changes: []const r.storage.KVPartition.Change,
) !void {
    const mutation = try KV.prepareMutation(arena, .{
        .definition = p.Growth.current_definition,
        .identity = .{
            .scope = client.connection.scope,
            .principal = client.connection.principal,
            .operation = op_id,
        },
        .target = storage.control_kv.object,
        .action = .insert,
        .expected_definition = storage.control_kv,
        .expected_data = null,
        .intent = undefined,
    }, r.control_spec, changes);
    const known = (try KV.apply(arena, client, .{ .operation = mutation.binding })).operation;
    const receipt = known orelse (try KV.apply(arena, client, .{ .mutate = mutation })).operation orelse return error.QueryPublicationUnresolved;
    if (!std.meta.eql(receipt.binding, mutation.binding)) return error.InvalidQueryRecord;
}

pub const RelationalGroups = struct {
    index: f.RelationalIndex,
    store: *RelationalNodeStore,

    pub fn get(self_g: *RelationalGroups, key: f.RelationalExecution.Key) !?f.RelationalExecution.Group {
        return self_g.index.get(self_g.store, key);
    }
    pub fn put(self_g: *RelationalGroups, group: f.RelationalExecution.Group) !void {
        return self_g.index.put(self_g.store, group);
    }
    pub fn next(self_g: *RelationalGroups, after: ?f.RelationalExecution.Key) !?f.RelationalExecution.Group {
        return self_g.index.next(self_g.store, after);
    }
    pub fn nextSorted(self_g: *RelationalGroups, after: ?f.RelationalExecution.Key) !?f.RelationalExecution.Group {
        return self_g.index.nextSorted(self_g.store, after);
    }
};
