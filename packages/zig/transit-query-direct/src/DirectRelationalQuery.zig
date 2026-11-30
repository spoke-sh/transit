//! Finite relational execution over explicitly retained direct Table pins.
const std = @import("std");
const q = @import("root.zig");
const f = q.fuze;
const r = f.Relational;
const e = f.RelationalExecution;
const Memory = @import("root.zig").QueryMemory;
const Self = @This();
const Run = e.Execution(*q.DirectRelationalTables, *q.RelationalSpill);
pub const Consistency = q.catalog.ManagedTableRecords.Consistency;
pub const Options = q.catalog.ManagedTableRecords.Options;
parent: std.mem.Allocator,
memory: Memory,
owned: f.RelationalCodec.Owned,
tables: q.DirectRelationalTables,
spill: q.RelationalSpill,
execution: Run,
complete: bool = false,
failed: bool = false,
pub const resident_base = @sizeOf(Self) + 4 * @sizeOf(q.DirectRelationalTables) + Run.residentBytes + q.RelationalSpill.resident_bytes + 4 * f.TableSchema.max_bytes + 2 * f.TableRow.max_bytes;

/// Owns the plan and local traversal/spill state, borrowing only transport and
/// cancellation. The original durable pins remain the caller's responsibility.
pub fn openPreparedRetained(allocator: std.mem.Allocator, io: std.Io, directory: std.Io.Dir, spill_name: []const u8, client: q.catalog.DirectTableClient, prepared: *const q.DirectRelationalCompilation, snapshots: []const q.catalog.DirectTableProtocol.Snapshot, options: Options, cancellation: ?*const std.atomic.Value(bool)) !*Self {
    return openBoundPreparedRetained(allocator, io, directory, spill_name, client, prepared, &.{}, snapshots, options, cancellation);
}
pub fn openBoundPreparedRetained(allocator: std.mem.Allocator, io: std.Io, directory: std.Io.Dir, spill_name: []const u8, client: q.catalog.DirectTableClient, prepared: *const q.DirectRelationalCompilation, values: []const ?f.Types.Values.Atom, snapshots: []const q.catalog.DirectTableProtocol.Snapshot, options: Options, cancellation: ?*const std.atomic.Value(bool)) !*Self {
    if (snapshots.len > r.max_sources) return error.InvalidRelationalSources;
    var pins: [r.max_sources]q.DirectRelationalTables.SourcePin = undefined;
    for (snapshots, pins[0..snapshots.len]) |snapshot, *pin| pin.* = .{ .table = snapshot };
    return openBoundPreparedPins(allocator, io, directory, spill_name, client, prepared, values, pins[0..snapshots.len], options, cancellation);
}
pub fn openBoundPreparedPins(allocator: std.mem.Allocator, io: std.Io, directory: std.Io.Dir, spill_name: []const u8, client: q.catalog.DirectTableClient, prepared: *const q.DirectRelationalCompilation, values: []const ?f.Types.Values.Atom, pins: []const q.DirectRelationalTables.SourcePin, options: Options, cancellation: ?*const std.atomic.Value(bool)) !*Self {
    try options.requireClient(client);
    if (options.budgets.resident_bytes <= resident_base or options.budgets.resident_bytes > std.math.maxInt(usize)) return error.RelationalResidentBudget;
    if (options.requests < 2 or options.spill_work == 0) return error.InvalidQueryBudget;
    if (pins.len != prepared.plan.sources.len) return error.InvalidRelationalSources;
    try prepared.validateBindings(client);
    for (pins, prepared.bindings[0..pins.len], prepared.streams[0..pins.len]) |pin, binding, stream_source| {
        switch (pin) {
            .table => |snapshot| {
                if (stream_source != null or !std.meta.eql(snapshot.object, binding.interpretation.interpretation.object)) return error.RelationalSourceChanged;
            },
            .stream => |stream_pin| {
                const expected = stream_source orelse return error.RelationalSourceChanged;
                if (stream_pin.namespace != binding.namespace or
                    !std.meta.eql(stream_pin.receipt.request.target.interpretation, binding.interpretation.interpretation) or
                    stream_pin.receipt.request.target.partition != expected.slice.partition)
                {
                    return error.RelationalSourceChanged;
                }
            },
        }
    }
    const self = try allocator.create(Self);
    errdefer allocator.destroy(self);
    self.parent = allocator;
    self.memory = .{ .parent = allocator, .limit = @intCast(options.budgets.resident_bytes - resident_base) };
    const owned = self.memory.allocator();
    self.owned = try prepared.bindValues(owned, values);
    errdefer self.owned.deinit();
    self.owned.plan.budgets = options.budgets;
    self.owned.plan.lifetime = .interactive;
    var adjusted_pins: [r.max_sources]q.DirectRelationalTables.SourcePin = undefined;
    for (pins, adjusted_pins[0..pins.len], 0..) |pin, *out, i| {
        out.* = pin;
        if (out.* == .stream) {
            const declared = prepared.streams[i].?.definition.stored.declaration.limits;
            out.stream.limits = .{
                .rows = @min(1000, declared.read_rows),
                .encoded_bytes = @min(1024 * 1024, declared.read_bytes),
            };
            out.stream.include_tombstones = if (q.DirectStreamSliceScan.tombstoneColumnId(self.owned.plan.sources[i].schema)) |tomb_id|
                self.owned.plan.referencesColumn(@intCast(i), tomb_id)
            else
                false;
        }
    }
    self.tables = try q.DirectRelationalTables.openPinsProjectedAt(owned, client, adjusted_pins[0..pins.len], self.owned.plan.sources, options.requests - 2, cancellation, prepared.catalog, prepared.projections[0..pins.len]);
    errdefer self.tables.deinit();
    self.tables.projection = try e.Projection.init(self.owned.plan);
    for (prepared.bindings[0..pins.len], self.tables.scans[0..pins.len], self.tables.stream_scans[0..pins.len]) |binding, scan, stream_scan| {
        if (scan) |table_scan| {
            if (!std.meta.eql(binding.interpretation, table_scan.reader.basis.interpretation)) return error.RelationalSourceChanged;
        } else if (stream_scan) |s_scan| {
            if (!std.meta.eql(binding.interpretation.interpretation, s_scan.receipt.request.target.interpretation)) return error.RelationalSourceChanged;
        } else return error.RelationalSourceChanged;
    }
    const bound: r.Bound = .{ .plan = self.owned.plan, .cuts = self.tables.cuts[0..pins.len] };
    self.spill = try q.RelationalSpill.open(owned, io, directory, spill_name, bound, options.spill_work, cancellation);
    errdefer self.spill.deinit();
    self.execution = try Run.init(owned, bound, &self.tables, &self.spill);
    self.complete = false;
    self.failed = false;
    return self;
}
pub const VectorRequest = struct {
    pub const Source = struct { name: q.catalog.TableAuthority.Name, schema: ?q.catalog.TableAuthority.Name = null, prefix: ?q.catalog.DirectTableProtocol.Binary = null };
    pub const Operand = q.catalog.DirectTableProtocol.Binary;
    sql: []const u8,
    sources: []const Source,
    operands: []const Operand = &.{},
    options: Options,

    pub const Selection = struct {
        sources: []const Source,
        operands: []const Operand = &.{},
        options: Options,

        pub fn limits(self: Selection) q.DirectTableQuery.Limits {
            return .{ .rows = self.options.budgets.output_rows, .requests = self.options.requests, .result_bytes = self.options.budgets.result_bytes };
        }

        pub fn commitment(self: Selection, allocator: std.mem.Allocator, statement: q.protocol.DataLifecycle.Content) !q.protocol.DataLifecycle.Content {
            try statement.validate();
            if (statement.bytes == 0 or statement.bytes > f.Sql.max_statement_bytes or self.sources.len != r.max_sources or
                self.options.consistency != .per_resource_snapshot_vector or self.options.requests == 0 or self.options.spill_work == 0) return error.InvalidQueryRequest;
            var descriptions: [r.max_sources]struct { name: []const u8, schema: ?[]const u8, prefix: ?[32]u8 } = undefined;
            for (self.sources, &descriptions) |source, *out| {
                try source.name.validate();
                if (source.schema) |name| try name.validate();
                out.* = .{ .name = source.name.slice(), .schema = if (source.schema) |name| name.slice() else null, .prefix = if (source.prefix) |prefix| try q.catalog.DirectKV.Prefix.signedPrefix(prefix) else null };
            }
            if (self.operands.len > f.RelationalSql.Parameters.max) return error.InvalidQueryRequest;
            var hash = std.crypto.hash.sha2.Sha256.init(.{});
            for (self.operands) |operand| {
                const content = q.storage.LogBatch.content(operand.base64);
                hash.update(&content.sha256);
            }
            const encoded = try q.protocol.Json.valueAllocBounded(allocator, .{ .format = "retained-relational-vector-v1", .statement = statement, .sources = descriptions, .operands = hash.finalResult(), .options = self.options }, 4096);
            defer allocator.free(encoded);
            return q.storage.LogBatch.content(encoded);
        }
    };

    pub fn selection(self: VectorRequest) Selection {
        return .{ .sources = self.sources, .operands = self.operands, .options = self.options };
    }

    pub fn commitment(self: VectorRequest, allocator: std.mem.Allocator) !q.protocol.DataLifecycle.Content {
        return self.selection().commitment(allocator, q.storage.LogBatch.content(self.sql));
    }
};

/// Compile against the retained schemas in signed source order. Each scan
/// borrows only its own delegated pin. A replacement starts the same finite
/// traversal and can compare its prefix with an already published result.
pub fn openVector(allocator: std.mem.Allocator, io: std.Io, directory: std.Io.Dir, spill_name: []const u8, vector: q.RetainedTableInput.Vector, request: VectorRequest, cancellation: ?*const std.atomic.Value(bool)) !*Self {
    const options = request.options;
    if (!std.meta.eql(vector.first.slot.request, try request.commitment(allocator))) return error.QueryIdentityMismatch;
    if (options.budgets.resident_bytes <= resident_base or options.budgets.resident_bytes > std.math.maxInt(usize)) return error.RelationalResidentBudget;
    if (cancellation) |flag| if (flag.load(.acquire)) return error.Cancelled;
    const self = try allocator.create(Self);
    errdefer allocator.destroy(self);
    self.parent = allocator;
    self.memory = .{ .parent = allocator, .limit = @intCast(options.budgets.resident_bytes - resident_base) };
    const owned = self.memory.allocator();
    var original = vector;
    original.first.worker.allocator = owned;
    var scratch: std.heap.ArenaAllocator = .init(owned);
    defer scratch.deinit();
    var syntax = try f.RelationalSql.parseDialect(owned, request.sql, null, options.dialect);
    defer syntax.deinit();
    if (syntax.targets.len != request.sources.len) return error.InvalidRelationalSources;
    const opening_cost = 2 * (1 + 3 * request.sources.len);
    if (options.requests < opening_cost) return error.QueryPageBudget;
    const fence = try original.publication(&scratch);
    if (fence.members.len != syntax.targets.len) return error.InvalidRelationalSources;
    self.tables = .{ .allocator = owned, .client = original.first.worker, .declarations = &.{}, .requests = opening_cost, .request_limit = options.requests, .vector = .{ .source = original, .basis = fence.basis, .scratch = .init(owned) } };
    errdefer self.tables.deinit();
    var sources: [r.max_sources]r.Source = undefined;
    for (syntax.targets, request.sources, &sources, 0..) |target, requested, *source, i| {
        if (!std.mem.eql(u8, target.schema orelse "", if (requested.schema) |name| name.slice() else "") or target.stream_slice != null or !std.mem.eql(u8, target.name, requested.name.slice())) return error.RelationalSourceChanged;
        const active = try original.member(i).pinned(&scratch);
        const prefix = if (requested.prefix) |wire| try q.catalog.DirectKV.Prefix.signedPrefix(wire) else null;
        if (!std.meta.eql(prefix, active.client.delegation.?.binding.kv_prefix)) return error.QueryIdentityMismatch;
        const Scan = @import("DirectTableScan.zig");
        self.tables.scans[i] = if (requested.prefix) |wire| .{ .allocator = owned, .client = active.client, .reader = try q.catalog.DirectTableReader.openPrefix(owned, active.client, active.basis.snapshot, wire), .request_limit = options.requests, .cancellation = cancellation } else try Scan.open(owned, active.client, active.basis.snapshot, options.requests, cancellation);
        const scan = &self.tables.scans[i].?;
        if (!std.meta.eql(scan.reader.basis, active.basis)) return error.SourceChanged;
        const object = active.basis.snapshot.object;
        const schema_value = scan.reader.schema.schema;
        try q.DirectTableQuery.qualify(schema_value);
        source.* = .{ .alias = target.alias, .realm = object.scope.realm, .resource = object.scope.resource, .catalog = object.scope.catalog, .owner = active.client.connection.audience, .schema = schema_value };
        self.tables.cuts[i] = .{
            .domain = if (prefix) |hash| .{ .kv_prefix = .{ .branch = object.branch, .object = object.object, .partition = active.basis.accepted.partition, .prefix = hash } } else .{ .table_partition = .{ .branch = object.branch, .object = object.object, .partition = active.basis.accepted.partition } },
            .resource = object.scope.resource,
            .revision = active.basis.accepted.next_lsn,
            .commitment = try scan.fingerprint(),
            .schema = try schema_value.fingerprint(),
        };
    }
    var parameters: f.RelationalSql.Parameters = .{};
    const a = scratch.allocator();
    const template = try syntax.bindParameters(a, &sources, .interactive, options.budgets, null, &parameters, null);
    if (parameters.count != request.operands.len) return error.ParameterCountMismatch;
    const plan = if (request.operands.len == 0) template else bound: {
        const values = try a.alloc(?f.Types.Values.Atom, request.operands.len);
        for (request.operands, parameters.slice(), values) |operand, kind, *value| {
            const bytes = try operand.decode(a, f.TableSchema.max_bytes);
            const decoded = try f.Types.Codec.decodeInto(a, bytes);
            if (!decoded.field.nullable or decoded.field.optional or !(try decoded.field.type.eql(kind))) return error.ParameterTypeMismatch;
            value.* = switch (decoded.cell) {
                .null => null,
                .value => |v| if (v == .atom) v.atom else return error.ParameterTypeMismatch,
                else => return error.ParameterTypeMismatch,
            };
        }
        var checked: f.RelationalSql.Parameters = .{};
        break :bound try syntax.bindParameters(a, &sources, .interactive, options.budgets, null, &checked, values);
    };
    const buffer = try scratch.allocator().alloc(u8, f.RelationalCodec.max_bytes);
    self.owned = try f.RelationalCodec.decode(owned, try f.RelationalCodec.encode(plan, buffer));
    errdefer self.owned.deinit();
    self.tables.declarations = self.owned.plan.sources;
    const bound: r.Bound = .{ .plan = self.owned.plan, .cuts = self.tables.cuts[0..sources.len] };
    try self.tables.validate(bound);
    self.tables.projection = try e.Projection.init(self.owned.plan);
    self.spill = try q.RelationalSpill.open(owned, io, directory, spill_name, bound, options.spill_work, cancellation);
    errdefer self.spill.deinit();
    self.execution = try Run.init(owned, bound, &self.tables, &self.spill);
    self.complete = false;
    self.failed = false;
    return self;
}

pub fn schema(self: *Self, fields: []f.Types.Field) !f.Types.Type {
    if (self.failed) return error.FailedRelationalQuery;
    try self.tables.validate(self.execution.bound);
    return self.execution.bound.plan.outputSchema(fields);
}
pub fn next(self: *Self) !?e.Output {
    if (self.failed) return error.FailedRelationalQuery;
    errdefer self.failed = true;
    while (true) switch (self.execution.step() catch |err| {
        if (err == error.OutOfMemory and self.memory.exhausted) return error.RelationalResidentBudget;
        return err;
    }) {
        .progress => {},
        .row => |returned| {
            var row = returned;
            errdefer row.deinit();
            // Include all sources, even an empty join input, in the final
            // authorization check after row buffering and before disclosure.
            try self.tables.validate(self.execution.bound);
            return row;
        },
        .complete => {
            try self.tables.validate(self.execution.bound);
            self.complete = true;
            return null;
        },
    };
}
pub fn close(self: *Self) void {
    self.tables.close();
}
pub fn deinit(self: *Self) void {
    const allocator = self.parent;
    self.execution.deinit();
    self.spill.deinit();
    self.tables.deinit();
    self.owned.deinit();
    std.debug.assert(self.memory.used == 0);
    allocator.destroy(self);
}
