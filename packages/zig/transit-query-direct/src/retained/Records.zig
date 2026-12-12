//! Canonical direct-data records, keys, witnesses, and authorization proofs for
//! Station-free retained Query uploads, pin lifecycles, checkpoints, and results.
const std = @import("std");
const q = @import("../root.zig");
pub const c = q.catalog;
pub const f = q.fuze;
pub const p = q.protocol;
pub const d = p.DataLifecycle;
pub const w = c.DirectTableProtocol;
pub const storage = q.storage;

pub const max_record_bytes: usize = 512 * 1024;
pub const max_bundle_bytes: usize = 512 * 1024;
pub const max_chunk_bytes: usize = f.LogicalArrow.segment_bytes;
pub const adapter_memory_bytes: usize = 1024 * 1024;
pub const arrow_workspace_bytes: usize = f.LogicalArrow.working_bytes;
pub const kv_node_chunk_bytes: usize = 32 * 1024;

pub const control_spec: storage.KVDeclaration.Spec = .{
    .value_type = .binary,
    .nullable = false,
};

pub const stream_columns = [_]f.TableSchema.Column{
    .{ .id = 1, .name = "member", .type = .binary, .nullable = false },
    .{ .id = 2, .name = "payload", .type = .binary, .nullable = false },
};

pub fn streamSchema(object: u64) f.TableSchema.Schema {
    return .{
        .object = object,
        .revision = 1,
        .next_column = 3,
        .columns = &stream_columns,
        .primary_key = &.{},
    };
}

pub fn identity(value: u64) !void {
    if (value == 0 or value > p.max_counter) return error.InvalidQueryIdentity;
}

pub fn sha256(bytes: []const u8) [32]u8 {
    var out: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &out, .{});
    return out;
}

pub fn hash(comptime domain: []const u8, value: anytype) ![32]u8 {
    return p.Json.hashBounded(domain, value, max_record_bytes);
}

pub fn initialChain() [32]u8 {
    @setEvalBranchQuota(10000);
    var out: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("transit.query.result.v1\x00", &out, .{});
    return out;
}

/// Declared direct-data storage backing retained Query uploads, pins, jobs, and
/// Arrow IPC result segments without native Station actors or Publications.
pub const Storage = struct {
    definition: p.Growth.Definition,
    namespace: u64,
    control_kv: d.Definition,
    staging_kv: ?d.Definition = null,
    payload_stream: c.DirectLog.Definition,
    partition_ordinal: u32 = 0,

    pub fn validate(self: Storage) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try c.Model.nativeId(self.namespace);
        try self.control_kv.validate();
        try self.payload_stream.validate();
        if (self.payload_stream.kind() != .stream or
            self.payload_stream.properties.namespace != self.namespace or
            self.payload_stream.stored.declaration.configuration.retention.max_age_ms != null or
            self.payload_stream.stored.declaration.configuration.policy.stream.compact_key_column != null)
            return error.UnsupportedQueryStorage;
        if (!std.meta.eql(self.control_kv.object.scope, self.payload_stream.stored.declaration.interpretation.object.scope) or
            self.control_kv.object.branch != self.payload_stream.stored.declaration.interpretation.object.branch)
            return error.UnsupportedQueryStorage;
        if (std.meta.eql(self.control_kv.object, self.payload_stream.stored.declaration.interpretation.object))
            return error.QueryStorageConflict;
        _ = try self.payload_stream.partition(self.partition_ordinal);
        if (self.staging_kv) |staging| {
            try staging.validate();
            if (!std.meta.eql(staging.object.scope, self.control_kv.object.scope) or
                staging.object.branch != self.control_kv.object.branch)
                return error.UnsupportedQueryStorage;
            if (std.meta.eql(staging.object, self.control_kv.object) or
                std.meta.eql(staging.object, self.payload_stream.stored.declaration.interpretation.object))
                return error.QueryStorageConflict;
        }
    }

    pub fn streamTarget(self: Storage) !p.StreamQueue.Partition {
        _ = try self.payload_stream.partition(self.partition_ordinal);
        return .{
            .definition = p.Growth.current_definition,
            .interpretation = self.payload_stream.stored.declaration.interpretation,
            .partition = self.partition_ordinal,
        };
    }

    pub fn requireDeclared(self: Storage, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !void {
        try self.validate();
        try client.connection.object(self.control_kv.object);
        try client.connection.object(self.payload_stream.stored.declaration.interpretation.object);
        const kv_obs = (try c.DirectKVClient.apply(arena, client, .{ .observe = self.control_kv.object })).definition;
        if (!std.meta.eql(kv_obs.interpretation.interpretation, self.control_kv) or
            kv_obs.namespace != self.namespace or
            kv_obs.spec.value_type != .binary or
            kv_obs.spec.nullable)
            return error.UnsupportedQueryStorage;
        if (self.staging_kv) |staging| {
            try client.connection.object(staging.object);
            const st_obs = (try c.DirectKVClient.apply(arena, client, .{ .observe = staging.object })).definition;
            if (!std.meta.eql(st_obs.interpretation.interpretation, staging) or
                st_obs.namespace != self.namespace or
                st_obs.spec.value_type != .binary or
                st_obs.spec.nullable)
                return error.UnsupportedQueryStorage;
        }
        const response = try client.call(.{ .log_lookup = .{
            .namespace = self.namespace,
            .name = self.payload_stream.properties.name.slice(),
        } });
        defer response.deinit();
        const actual = response.value.result.log_lookup orelse return error.CatalogDefinitionChanged;
        if (!std.mem.eql(u8, &try hash("transit.query.direct.log-def", actual.declaration), &try hash("transit.query.direct.log-def", self.payload_stream)))
            return error.CatalogDefinitionChanged;
        const schema_bytes = try actual.schema.decode(arena.allocator(), f.TableSchema.max_bytes);
        const declared = (try f.TableSchema.decode(arena.allocator(), schema_bytes)).schema;
        if (declared.columns.len != stream_columns.len or declared.primary_key.len != 0 or declared.next_column != 3)
            return error.UnsupportedQueryStorage;
        for (declared.columns, stream_columns) |a, b| {
            if (a.id != b.id or a.type != .binary or a.nullable or !std.mem.eql(u8, a.name, b.name))
                return error.UnsupportedQueryStorage;
        }
    }

    pub fn guardPayload(self: Storage, allocator: std.mem.Allocator, connection: w.Connection, bytes: []const u8) ![]const u8 {
        if (self.staging_kv) |staging| {
            return c.DirectRecord.encodeGuarded(allocator, connection, &.{
                self.control_kv.object,
                self.payload_stream.stored.declaration.interpretation.object,
                staging.object,
            }, bytes);
        }
        return c.DirectRecord.encodeGuarded(allocator, connection, &.{
            self.control_kv.object,
            self.payload_stream.stored.declaration.interpretation.object,
        }, bytes);
    }

    pub fn unguardPayload(self: Storage, allocator: std.mem.Allocator, connection: w.Connection, bytes: []const u8, verify_objects: bool) ![]const u8 {
        const envelope = (try p.Json.parseFromSlice(c.DirectRecord.Guarded, allocator, bytes)).value;
        try envelope.validate(connection);
        if (verify_objects) {
            const expected_len: usize = if (self.staging_kv != null) 3 else 2;
            if (envelope.objects.len != expected_len) return error.QueryStorageConflict;
            if (!std.meta.eql(envelope.objects[0], self.control_kv.object) or
                !std.meta.eql(envelope.objects[1], self.payload_stream.stored.declaration.interpretation.object))
                return error.QueryStorageConflict;
            if (self.staging_kv) |staging| {
                if (!std.meta.eql(envelope.objects[2], staging.object)) return error.QueryStorageConflict;
            }
        }
        return envelope.payload.decode(allocator, max_record_bytes);
    }
};

// Domain-separated 32-byte control_kv keys with readable 4-byte prefix tags.
fn taggedKey(comptime prefix: *const [4]u8, comptime domain: []const u8, payload: anytype) [32]u8 {
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    h.update(domain);
    h.update("\x00");
    const T = @TypeOf(payload);
    inline for (@typeInfo(T).@"struct".field_names) |fname| {
        const val = @field(payload, fname);
        switch (@TypeOf(val)) {
            u64 => {
                var b: [8]u8 = undefined;
                std.mem.writeInt(u64, &b, val, .big);
                h.update(&b);
            },
            u32 => {
                var b: [4]u8 = undefined;
                std.mem.writeInt(u32, &b, val, .big);
                h.update(&b);
            },
            u8 => h.update(&.{val}),
            [32]u8 => h.update(&val),
            else => @compileError("unsupported key field"),
        }
    }
    const digest = h.finalResult();
    var out: [32]u8 = undefined;
    out[0..4].* = prefix.*;
    out[4..32].* = digest[0..28].*;
    return out;
}

pub fn policyKey(requester: u64) [32]u8 {
    return taggedKey("QPOL", "transit.query.direct.key.policy.v1", .{ .requester = requester });
}

pub fn uploadActiveKey(requester: u64) [32]u8 {
    return taggedKey("QUAC", "transit.query.direct.key.upload-active.v1", .{ .requester = requester });
}

pub fn uploadKey(requester: u64, upload_id: u64) [32]u8 {
    return taggedKey("QUPH", "transit.query.direct.key.upload.v1", .{ .requester = requester, .upload_id = upload_id });
}

pub fn uploadPartKey(requester: u64, upload_id: u64, ordinal: u64) [32]u8 {
    return taggedKey("QUPP", "transit.query.direct.key.upload-part.v1", .{ .requester = requester, .upload_id = upload_id, .ordinal = ordinal });
}

pub fn uploadTombstoneKey(requester: u64, upload_id: u64) [32]u8 {
    return taggedKey("QUPT", "transit.query.direct.key.upload-tombstone.v1", .{ .requester = requester, .upload_id = upload_id });
}

pub fn pinOwnerKey(owner: d.Operation) [32]u8 {
    var bytes: [40]u8 = undefined;
    std.mem.writeInt(u64, bytes[0..8], owner.scope.realm, .little);
    std.mem.writeInt(u64, bytes[8..16], owner.scope.resource, .little);
    std.mem.writeInt(u64, bytes[16..24], owner.scope.catalog, .little);
    std.mem.writeInt(u64, bytes[24..32], owner.principal, .little);
    std.mem.writeInt(u64, bytes[32..40], owner.operation, .little);
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    h.update("transit.query.pin-owner.v1\x00");
    h.update(&bytes);
    const digest = h.finalResult();
    var out: [32]u8 = undefined;
    out[0..4].* = "QPIN".*;
    out[4..32].* = digest[0..28].*;
    return out;
}

pub fn correlationKey(requester: u64, correlation: u64) [32]u8 {
    return taggedKey("QCOR", "transit.query.direct.key.correlation.v1", .{ .requester = requester, .correlation = correlation });
}

pub fn jobKey(job_id: u64) [32]u8 {
    return taggedKey("QJOB", "transit.query.direct.key.job.v1", .{ .job_id = job_id });
}

pub fn jobTombstoneKey(job_id: u64) [32]u8 {
    return taggedKey("QJTM", "transit.query.direct.key.job-tombstone.v1", .{ .job_id = job_id });
}

pub fn jobPinKey(job_id: u64, source_ordinal: u32) [32]u8 {
    return taggedKey("QJPN", "transit.query.direct.key.job-pin.v1", .{ .job_id = job_id, .source = source_ordinal });
}

pub fn jobCheckpointKey(job_id: u64) [32]u8 {
    return taggedKey("QJCK", "transit.query.direct.key.job-checkpoint.v1", .{ .job_id = job_id });
}

pub fn jobSegmentKey(job_id: u64, ordinal: u64) [32]u8 {
    return taggedKey("QJSG", "transit.query.direct.key.job-segment.v1", .{ .job_id = job_id, .ordinal = ordinal });
}

pub fn jobManifestKey(job_id: u64) [32]u8 {
    return taggedKey("QJMF", "transit.query.direct.key.job-manifest.v1", .{ .job_id = job_id });
}

pub fn jobRelNodeKey(job_id: u64, node_id: u64, part: u8) [32]u8 {
    return taggedKey("QJRN", "transit.query.direct.key.rel-node.v1", .{ .job_id = job_id, .node_id = node_id, .part = part });
}

pub fn jobRelCkptKey(job_id: u64, ckpt_id: u64, part: u8) [32]u8 {
    return taggedKey("QJRC", "transit.query.direct.key.rel-ckpt.v1", .{ .job_id = job_id, .ckpt_id = ckpt_id, .part = part });
}

pub fn stagingMarkerKey(base: u64) [32]u8 {
    return taggedKey("QSTG", "transit.query.direct.key.staging.v1", .{ .base = base });
}

pub fn activeHeadKey() [32]u8 {
    return taggedKey("QAHD", "transit.query.direct.key.active-head.v1", .{ .slot = @as(u64, 0) });
}

pub fn activeNodeKey(job_id: u64) [32]u8 {
    return taggedKey("QAND", "transit.query.direct.key.active-node.v1", .{ .job_id = job_id });
}

pub fn tokenKey(connection: w.Connection, account: [32]u8, operation: d.Operation) !c.DirectClientToken.Key {
    try connection.owner(operation);
    const digest = try p.Json.hashBounded("transit.query.direct.token.v1", operation, 4096);
    return .{
        .definition = p.Growth.current_definition,
        .connection = connection,
        .account = account,
        .token = digest[0..16].*,
    };
}

pub const ActiveHead = struct {
    definition: p.Growth.Definition,
    head_job: ?u64 = null,
    count: u64 = 0,

    pub fn validate(self: ActiveHead) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        if (self.head_job) |id| {
            try identity(id);
            if (self.count == 0) return error.InvalidQueryRecord;
        } else if (self.count != 0) return error.InvalidQueryRecord;
    }
};

pub const ActiveNode = struct {
    definition: p.Growth.Definition,
    job_id: u64,
    prev_job: ?u64 = null,
    next_job: ?u64 = null,

    pub fn validate(self: ActiveNode) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try identity(self.job_id);
        if (self.prev_job) |prev| {
            try identity(prev);
            if (prev == self.job_id) return error.InvalidQueryRecord;
        }
        if (self.next_job) |next| {
            try identity(next);
            if (next == self.job_id or self.prev_job == next) return error.InvalidQueryRecord;
        }
    }
};

pub const Limits = struct {
    pages: u64,
    segments: u64,
    result_bytes: u64,
    work_steps: u64 = 4096,

    pub fn validate(self: Limits) !void {
        if (self.pages == 0 or self.segments == 0 or self.result_bytes == 0 or self.work_steps == 0)
            return error.InvalidQueryBudget;
    }

    pub fn permits(self: Limits, requested: Limits) bool {
        return requested.pages <= self.pages and
            requested.segments <= self.segments and
            requested.result_bytes <= self.result_bytes and
            requested.work_steps <= self.work_steps;
    }
};

pub const Policy = struct {
    definition: p.Growth.Definition,
    requester: u64,
    revision: u64,
    scope: d.Scope,
    audience: u64,
    principal: u64,
    allow: bool,
    limits: Limits,

    pub fn validate(self: Policy) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try identity(self.requester);
        try identity(self.revision);
        try self.scope.validate();
        try identity(self.audience);
        try identity(self.principal);
        try self.limits.validate();
    }
};

pub const Decoder = struct {
    version: u8 = 1,
    type: f.Unified.Type,

    pub fn validate(self: Decoder) !void {
        if (self.version != 1) return error.UnsupportedDecoder;
    }
};

pub const DecoderFailure = struct {
    pub const Reason = enum { invalid_utf8, invalid_length, invalid_boolean, nonfinite_float };
    reason: Reason,
    expected_bytes: ?u16 = null,
    actual_bytes: u16,
};

pub fn decodeKVScalar(decoder: Decoder, allocator: std.mem.Allocator, bytes: []const u8, failure_out: ?*?DecoderFailure) !f.Types.Values.Cell {
    if (failure_out) |out| out.* = null;
    try decoder.validate();
    if (bytes.len > storage.KVPartition.max_value_bytes) return error.CellTooLarge;
    const markFailure = struct {
        fn run(out: ?*?DecoderFailure, reason: DecoderFailure.Reason, expected: ?u16, actual: usize) f.Types.Values.Cell {
            if (out) |slot| slot.* = .{ .reason = reason, .expected_bytes = expected, .actual_bytes = @intCast(@min(actual, std.math.maxInt(u16))) };
            return .{ .type_error = .unknown };
        }
    }.run;
    const cell: f.Unified.Cell = switch (decoder.type) {
        .binary => .{ .value = .{ .binary = try allocator.dupe(u8, bytes) } },
        .utf8 => if (std.unicode.utf8ValidateSlice(bytes))
            .{ .value = .{ .utf8 = try allocator.dupe(u8, bytes) } }
        else
            return markFailure(failure_out, .invalid_utf8, null, bytes.len),
        .boolean => if (bytes.len == 1 and bytes[0] <= 1)
            .{ .value = .{ .boolean = bytes[0] == 1 } }
        else
            return markFailure(failure_out, if (bytes.len != 1) .invalid_length else .invalid_boolean, 1, bytes.len),
        .int64 => if (bytes.len == 8)
            .{ .value = .{ .int64 = std.mem.readInt(i64, bytes[0..8], .little) } }
        else
            return markFailure(failure_out, .invalid_length, 8, bytes.len),
        .uint64 => if (bytes.len == 8)
            .{ .value = .{ .uint64 = std.mem.readInt(u64, bytes[0..8], .little) } }
        else
            return markFailure(failure_out, .invalid_length, 8, bytes.len),
        .float64 => blk: {
            if (bytes.len != 8) return markFailure(failure_out, .invalid_length, 8, bytes.len);
            const num: f64 = @bitCast(std.mem.readInt(u64, bytes[0..8], .little));
            if (!std.math.isFinite(num)) return markFailure(failure_out, .nonfinite_float, 8, bytes.len);
            break :blk .{ .value = .{ .float64 = num } };
        },
    };
    return f.Types.Values.fromQuery(allocator, decoder.type, cell);
}

pub const Historical = struct {
    snapshot: d.Snapshot,
    accepted: d.Position,
    pin: d.Content,

    pub fn handle(self: Historical) storage.TablePartition.SnapshotHandle {
        return .{ .owner = self.snapshot.owner, .content = self.pin };
    }

    pub fn validate(self: Historical, interpretation: d.Definition) !void {
        try self.snapshot.validate();
        if (self.snapshot.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.pin.validate();
        try self.snapshot.requireSource(.{
            .interpretation = interpretation,
            .manifest = null,
            .checkpoint_lsn = 0,
            .accepted = self.accepted,
        });
    }
};

pub const TableTarget = struct {
    scope: d.Scope,
    owner: u64,
    branch: u64,
    namespace: u64,
    object: u64,
    interpretation: storage.TableDeclaration.Stored,
    schema_bytes: w.Binary,
    historical: ?Historical = null,
    projection: ?c.DirectSchemaProjection.Accepted = null,

    pub fn objectId(self: TableTarget) d.Object {
        return .{ .scope = self.scope, .branch = self.branch, .object = self.object };
    }

    pub fn decodeSchema(self: TableTarget, allocator: std.mem.Allocator) !f.TableSchema.Owned {
        const raw = try self.schema_bytes.decode(allocator, f.TableSchema.max_bytes);
        defer allocator.free(raw);
        return f.TableSchema.decode(allocator, raw);
    }

    pub fn validate(self: TableTarget, allocator: std.mem.Allocator) !void {
        try self.scope.validate();
        try c.Model.nativeId(self.owner);
        try c.Model.nativeId(self.namespace);
        try self.interpretation.validate();
        if (self.interpretation.kind != .table or self.interpretation.retired) return error.InvalidQuerySource;
        if (!std.meta.eql(self.objectId(), self.interpretation.interpretation.object)) return error.InvalidQuerySource;
        if (self.historical) |hist| try hist.validate(self.interpretation.interpretation);
        if (self.projection) |proj| {
            _ = try proj.encode();
            if (self.historical == null or
                !std.meta.eql(proj.declaration.interpretation.object, self.interpretation.interpretation.object) or
                proj.declaration.interpretation.revision < self.interpretation.interpretation.revision)
                return error.InvalidSchemaProjection;
        }
        var schema_owned = try self.decodeSchema(allocator);
        defer schema_owned.deinit();
        try q.DirectTableQuery.qualify(schema_owned.schema);
        const expected_fp = if (self.projection) |proj| proj.declaration.schema_fingerprint else self.interpretation.schema_fingerprint;
        if (!std.mem.eql(u8, &try schema_owned.schema.fingerprint(), &expected_fp)) return error.TableSchemaChanged;
    }

    pub fn requireGrant(self: TableTarget, allocator: std.mem.Allocator, grant: c.DirectReadDelegation) !void {
        try self.validate(allocator);
        try grant.validate(allocator);
        if (!std.meta.eql(grant.binding.interpretation, self.interpretation.interpretation) or
            grant.binding.connection.audience != self.owner)
            return error.SourceChanged;
        if (self.historical) |hist| {
            if (!std.meta.eql(grant.binding.copied_from, hist.handle()) or
                !std.meta.eql(grant.binding.expected, hist.accepted))
                return error.SourceChanged;
        } else if (grant.binding.copied_from != null) return error.SourceChanged;
        const proj_target: ?d.Definition = if (self.projection) |val| val.declaration.interpretation else null;
        if (!std.meta.eql(grant.binding.projection, proj_target)) return error.SourceChanged;
    }

    pub fn fingerprint(self: TableTarget) ![32]u8 {
        return hash("transit.query.direct.table-target.v1", self);
    }
};

pub const KVMode = union(enum) {
    decoded: struct {
        key: Decoder,
        value: Decoder,
    },
    declared: storage.KVDeclaration.Spec,

    pub fn validate(self: KVMode) !void {
        switch (self) {
            .decoded => |pair| {
                try pair.key.validate();
                try pair.value.validate();
            },
            .declared => |spec_val| try spec_val.validate(),
        }
    }

    pub fn schema(self: KVMode, fields: *[2]f.Types.Field) f.Types.Type {
        switch (self) {
            .decoded => |pair| {
                fields[0] = .{ .name = "key", .type = f.Types.Type.fromQuery(pair.key.type), .nullable = true, .optional = true };
                fields[1] = .{ .name = "value", .type = f.Types.Type.fromQuery(pair.value.type), .nullable = true, .optional = true };
            },
            .declared => |spec_val| {
                fields[0] = .{ .name = "key", .type = .binary, .nullable = false, .optional = false };
                fields[1] = .{ .name = "value", .type = spec_val.typeOf(), .nullable = spec_val.nullable, .optional = false };
            },
        }
        return .{ .structure = fields[0..2] };
    }
};

pub const KVTarget = struct {
    scope: d.Scope,
    owner: u64,
    branch: u64,
    namespace: u64,
    object: u64,
    interpretation: storage.TableDeclaration.Stored,
    prefix: w.Binary,
    mode: KVMode,

    pub fn objectId(self: KVTarget) d.Object {
        return .{ .scope = self.scope, .branch = self.branch, .object = self.object };
    }

    pub fn validate(self: KVTarget, allocator: std.mem.Allocator) !void {
        try self.scope.validate();
        try c.Model.nativeId(self.owner);
        try c.Model.nativeId(self.namespace);
        try self.interpretation.validate();
        if (self.interpretation.kind != .kv or self.interpretation.retired) return error.InvalidQuerySource;
        if (!std.meta.eql(self.objectId(), self.interpretation.interpretation.object)) return error.InvalidQuerySource;
        const prefix_bytes = try self.prefix.decode(allocator, storage.KVPartition.max_key_bytes);
        defer allocator.free(prefix_bytes);
        try self.mode.validate();
        var fields: [2]f.Types.Field = undefined;
        try self.mode.schema(&fields).validate(.{});
    }

    pub fn requireGrant(self: KVTarget, allocator: std.mem.Allocator, grant: c.DirectReadDelegation) !void {
        try self.validate(allocator);
        try grant.validate(allocator);
        if (!std.meta.eql(grant.binding.interpretation, self.interpretation.interpretation) or
            grant.binding.connection.audience != self.owner or
            grant.binding.copied_from != null or
            grant.binding.projection != null)
            return error.SourceChanged;
    }

    pub fn fingerprint(self: KVTarget) ![32]u8 {
        return hash("transit.query.direct.kv-target.v1", self);
    }
};

pub const SingleTableQuery = struct {
    source: TableTarget,
    plan_bytes: w.Binary,

    pub fn decodePlan(self: SingleTableQuery, allocator: std.mem.Allocator, captured_basis_fp: [32]u8) !f.LogicalQuery.Plan {
        var schema_owned = try self.source.decodeSchema(allocator);
        var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
        const row_type = try (try schema_owned.schema.rowType(&fields)).cloneInto(allocator);
        const raw = try self.plan_bytes.decode(allocator, f.LogicalPlanCodec.max_bytes);
        var plan = try f.LogicalPlanCodec.decodeInto(allocator, row_type, try self.source.fingerprint(), raw);
        plan.collations = .fromTable(schema_owned.schema);
        plan.source_basis = captured_basis_fp;
        try plan.validate();
        return plan;
    }
};

pub const SingleKVQuery = struct {
    source: KVTarget,
    plan_bytes: w.Binary,

    pub fn decodePlan(self: SingleKVQuery, allocator: std.mem.Allocator, captured_basis_fp: [32]u8) !f.LogicalQuery.Plan {
        var fields: [2]f.Types.Field = undefined;
        const row_type = try self.source.mode.schema(&fields).cloneInto(allocator);
        const raw = try self.plan_bytes.decode(allocator, f.LogicalPlanCodec.max_bytes);
        var plan = try f.LogicalPlanCodec.decodeInto(allocator, row_type, try self.source.fingerprint(), raw);
        plan.source_basis = captured_basis_fp;
        try plan.validate();
        return plan;
    }
};

pub const RelationalQuery = struct {
    pub const json_schema_sequence_bounds = .{ .sources = f.Relational.max_sources };
    consistency: q.DirectRelationalQuery.Consistency = .independent_table_snapshots,
    sources: []const TableTarget,
    plan_bytes: w.Binary,

    pub fn sourceOrdinal(self: RelationalQuery, index: usize) !u32 {
        if (index >= self.sources.len) return error.InvalidRelationalSources;
        const current = self.sources[index];
        for (self.sources[0..index], 0..) |earlier, i| {
            if (!std.meta.eql(current.interpretation.interpretation.object, earlier.interpretation.interpretation.object)) continue;
            if (!std.mem.eql(u8, &try current.fingerprint(), &try earlier.fingerprint())) return error.InconsistentRelationalCut;
            return @intCast(i);
        }
        return @intCast(index);
    }

    pub fn uniquePinCount(self: RelationalQuery) !u8 {
        var count: u8 = 0;
        for (0..self.sources.len) |i| {
            if (try self.sourceOrdinal(i) == i) count += 1;
        }
        return count;
    }

    pub fn decodePlan(self: RelationalQuery, allocator: std.mem.Allocator) !f.Relational.Plan {
        const raw = try self.plan_bytes.decode(allocator, f.RelationalCodec.max_bytes);
        return f.RelationalCodec.decodeInto(allocator, raw);
    }
};

pub const DocumentUnsupported = struct {
    resource: u64,
};

pub const QueryTarget = union(enum) {
    table: SingleTableQuery,
    kv: SingleKVQuery,
    relational: RelationalQuery,
    document: DocumentUnsupported,

    pub fn sourceCount(self: QueryTarget) !u8 {
        return switch (self) {
            .table, .kv => 1,
            .relational => |rel| blk: {
                if (rel.sources.len == 0 or rel.sources.len > f.Relational.max_sources) return error.InvalidRelationalSources;
                break :blk @intCast(rel.sources.len);
            },
            .document => return error.UnsupportedDocumentCapture,
        };
    }

    pub fn sourceOrdinal(self: QueryTarget, index: usize) !u32 {
        return switch (self) {
            .table, .kv => if (index == 0) 0 else error.InvalidQuerySource,
            .relational => |rel| rel.sourceOrdinal(index),
            .document => error.UnsupportedDocumentCapture,
        };
    }

    pub fn uniquePinCount(self: QueryTarget) !u8 {
        return switch (self) {
            .table, .kv => 1,
            .relational => |rel| rel.uniquePinCount(),
            .document => error.UnsupportedDocumentCapture,
        };
    }
};

pub const OriginalAuthorization = struct {
    requester: u64,
    audience: u64,
    proof: p.Authorization.Proof,

    pub fn validate(self: OriginalAuthorization) !void {
        try identity(self.requester);
        try identity(self.audience);
        self.proof.claim.validate() catch |err| return if (err == error.IncompatibleDefinition) err else error.InvalidQueryAuthorization;
    }
};

pub const Bundle = struct {
    pub const json_schema_sequence_bounds = .{ .delegations = f.Relational.max_sources };
    definition: p.Growth.Definition,
    requester: u64,
    correlation: u64,
    limits: Limits,
    target: QueryTarget,
    delegations: []const w.Binary,
    authorization: ?OriginalAuthorization = null,

    pub fn unsignedDigest(self: Bundle) ![32]u8 {
        var copy = self;
        copy.authorization = null;
        return hash("transit.query.direct.bundle-unsigned.v1", copy);
    }

    pub fn purposeContext(self: Bundle, audience: u64, control_kv: d.Object) ![32]u8 {
        var copy = self;
        copy.authorization = null;
        copy.delegations = &.{};
        return hash("transit.query.direct.retention-purpose.v1", .{
            .audience = audience,
            .control_kv = control_kv,
            .bundle = copy,
        });
    }

    pub fn authContext(requester: u64, audience: u64, unsigned_digest: [32]u8) ![32]u8 {
        try identity(requester);
        try identity(audience);
        var buf: [48]u8 = undefined;
        std.mem.writeInt(u64, buf[0..8], requester, .little);
        std.mem.writeInt(u64, buf[8..16], audience, .little);
        buf[16..48].* = unsigned_digest;
        var h = std.crypto.hash.sha2.Sha256.init(.{});
        h.update("transit.query.direct.original-subject.v1\x00");
        h.update(&buf);
        return h.finalResult();
    }

    pub fn authorize(
        self: Bundle,
        allocator: std.mem.Allocator,
        auth_client: c.client.AuthorizationClient,
        audience: u64,
        control_kv: d.Object,
        grants: []const c.DirectReadDelegation,
    ) !Bundle {
        if (self.authorization != null or self.delegations.len != 0) return error.QueryAlreadyAuthorized;
        const count = try self.target.sourceCount();
        if (grants.len != count) return error.InvalidQueryBundle;
        const purpose = try self.purposeContext(audience, control_kv);
        const encoded_grants = try allocator.alloc(w.Binary, grants.len);
        for (grants, encoded_grants) |grant, *out| {
            if (!std.mem.eql(u8, &grant.binding.purpose, &purpose)) return error.QueryDenied;
            const raw = try grant.encode(allocator);
            out.* = try w.Binary.encode(allocator, &raw);
        }
        var signed = self;
        signed.delegations = encoded_grants;
        const unsigned_digest = try signed.unsignedDigest();
        const subject = try auth_client.proof(audience, try authContext(self.requester, audience, unsigned_digest));
        signed.authorization = .{
            .requester = self.requester,
            .audience = audience,
            .proof = subject.signed,
        };
        try signed.validate(allocator, audience, control_kv);
        return signed;
    }

    pub fn decodeDelegation(self: Bundle, allocator: std.mem.Allocator, index: usize) !c.DirectReadDelegation {
        if (index >= self.delegations.len) return error.InvalidQueryBundle;
        const raw = try self.delegations[index].decode(allocator, c.DirectReadDelegation.encoded_bytes);
        if (raw.len != c.DirectReadDelegation.encoded_bytes) return error.InvalidReadDelegation;
        return c.DirectReadDelegation.decode(allocator, raw[0..c.DirectReadDelegation.encoded_bytes]);
    }

    pub fn validate(self: Bundle, allocator: std.mem.Allocator, expected_audience: u64, control_kv: d.Object) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try identity(self.requester);
        try identity(self.correlation);
        try self.limits.validate();
        const count = try self.target.sourceCount();
        if (self.delegations.len != count) return error.InvalidQueryBundle;
        const auth = self.authorization orelse return error.InvalidQueryAuthorization;
        try auth.validate();
        const unsigned_digest = try self.unsignedDigest();
        if (auth.requester != self.requester or
            auth.audience != expected_audience or
            auth.proof.claim.audience != expected_audience or
            !std.mem.eql(u8, &auth.proof.claim.context, &try authContext(self.requester, expected_audience, unsigned_digest)))
            return error.QueryDenied;

        const purpose = try self.purposeContext(expected_audience, control_kv);
        var decoded_grants: [f.Relational.max_sources]c.DirectReadDelegation = undefined;
        for (0..count) |i| {
            decoded_grants[i] = try self.decodeDelegation(allocator, i);
            const grant = decoded_grants[i];
            if (!std.mem.eql(u8, &grant.binding.purpose, &purpose)) return error.QueryDenied;
            if (grant.proof.claim.realm != auth.proof.claim.realm or
                grant.proof.claim.principal != auth.proof.claim.principal or
                grant.proof.claim.role != auth.proof.claim.role or
                grant.proof.claim.credential_epoch != auth.proof.claim.credential_epoch)
                return error.QueryDenied;
            const orig_ord = try self.target.sourceOrdinal(i);
            if (orig_ord != i and !std.meta.eql(decoded_grants[orig_ord], grant)) return error.InconsistentRelationalCut;
            for (0..i) |j| {
                if (grant.binding.executor != decoded_grants[j].binding.executor) return error.QueryDenied;
                if (try self.target.sourceOrdinal(j) != orig_ord and
                    std.meta.eql(grant.binding.owner, decoded_grants[j].binding.owner))
                    return error.QueryNamespaceInUse;
            }
        }

        switch (self.target) {
            .document => return error.UnsupportedDocumentCapture,
            .table => |tbl| {
                if (decoded_grants[0].binding.retention != .snapshot) return error.InvalidQueryBundle;
                try tbl.source.requireGrant(allocator, decoded_grants[0]);
                _ = try tbl.decodePlan(allocator, try tbl.source.fingerprint());
            },
            .kv => |kv_q| {
                if (decoded_grants[0].binding.retention != .snapshot) return error.InvalidQueryBundle;
                try kv_q.source.requireGrant(allocator, decoded_grants[0]);
                _ = try kv_q.decodePlan(allocator, try kv_q.source.fingerprint());
            },
            .relational => |rel| {
                if (rel.consistency != .independent_table_snapshots) return error.UnsupportedRelationalConsistency;
                const plan = try rel.decodePlan(allocator);
                try plan.validate();
                if (plan.lifetime != .captured or plan.sources.len != rel.sources.len) return error.InvalidRelationalSources;
                const unique_pins = try rel.uniquePinCount();
                if (plan.budgets.source_pins < unique_pins) return error.InvalidRelationalBudgets;
                var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
                for (rel.sources, plan.sources, 0..) |src, declared, i| {
                    if (decoded_grants[i].binding.retention != .snapshot) return error.InvalidQueryBundle;
                    try src.requireGrant(allocator, decoded_grants[i]);
                    var schema_owned = try src.decodeSchema(allocator);
                    defer schema_owned.deinit();
                    if (src.scope.realm != declared.realm or
                        src.scope.resource != declared.resource or
                        src.scope.catalog != declared.catalog or
                        src.owner != declared.owner or
                        src.object != declared.schema.object or
                        !try (try schema_owned.schema.rowType(&fields)).eql(try declared.schema.rowType(&fields)) or
                        !std.mem.eql(u8, &try schema_owned.schema.fingerprint(), &try declared.schema.fingerprint()))
                        return error.RelationalSourceChanged;
                }
            },
        }
    }
};

pub const SourceKind = enum { table, kv };

pub const RetainedBasis = struct {
    definition: p.Growth.Definition,
    kind: SourceKind,
    object: d.Object,
    namespace: u64,
    handle: storage.TablePartition.SnapshotHandle,
    interpretation: storage.TableDeclaration.Stored,
    accepted: d.Position,
    changed_lsn: u64,
    row_count: u64,
    authority: c.DirectReadAuthority,
    kv_spec: ?storage.KVDeclaration.Spec = null,
    projection: ?c.DirectSchemaProjection.Accepted = null,
    historical: ?d.Snapshot = null,

    pub fn validate(self: RetainedBasis) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.object.validate();
        try c.Model.nativeId(self.namespace);
        try self.handle.content.validate();
        try self.interpretation.validate();
        try self.accepted.validate();
        try self.authority.validate();
        if (!std.meta.eql(self.object, self.interpretation.interpretation.object)) return error.SourceChanged;
        if (self.changed_lsn > self.accepted.next_lsn) return error.InvalidQueryRecord;
        switch (self.kind) {
            .table => {
                if (self.interpretation.kind != .table or self.kv_spec != null) return error.InvalidQueryRecord;
            },
            .kv => {
                if (self.interpretation.kind != .kv or self.projection != null or self.historical != null)
                    return error.InvalidQueryRecord;
                const spec_val = self.kv_spec orelse return error.InvalidQueryRecord;
                try spec_val.validate();
            },
        }
        if (self.projection) |proj| _ = try proj.encode();
        if (self.historical) |hist| try hist.validate();
    }

    pub fn tableSnapshot(self: RetainedBasis) w.Snapshot {
        return .{ .object = self.object, .handle = self.handle };
    }

    pub fn checkLiveAuthority(self: RetainedBasis, auth_client: c.client.AuthorizationClient, subject: p.Authorization.Subject) !void {
        const guard = switch (self.kind) {
            .table => try self.authority.guard(subject),
            .kv => try self.authority.kvGuard(subject),
        };
        _ = try auth_client.check(guard);
    }

    pub fn fingerprint(self: RetainedBasis) ![32]u8 {
        try self.validate();
        return hash("transit.query.direct.retained-basis.v1", self);
    }

    pub fn unifiedBasisFingerprint(self: RetainedBasis, target_fp: [32]u8, row_schema: f.Types.Type) ![32]u8 {
        return hash("transit.query.direct.unified-basis.v1", .{
            .retained = try self.fingerprint(),
            .target = target_fp,
            .schema = try row_schema.fingerprint(),
        });
    }
};

pub const PinPhase = enum { acquiring, closing, closed };

pub const PinRecord = struct {
    definition: p.Growth.Definition,
    job_id: u64,
    source_ordinal: u32,
    kind: SourceKind,
    phase: PinPhase,
    delegation: w.Binary,
    closure: ?w.Binary = null,
    basis: ?RetainedBasis = null,

    pub fn validate(self: PinRecord, allocator: std.mem.Allocator) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try identity(self.job_id);
        const raw = try self.delegation.decode(allocator, c.DirectReadDelegation.encoded_bytes);
        defer allocator.free(raw);
        if (raw.len != c.DirectReadDelegation.encoded_bytes) return error.InvalidReadDelegation;
        const grant = try c.DirectReadDelegation.decode(allocator, raw[0..c.DirectReadDelegation.encoded_bytes]);
        if (self.closure) |cl_bin| {
            if (self.phase == .acquiring) return error.InvalidQueryRecord;
            const cl_raw = try cl_bin.decode(allocator, c.DirectReadDelegation.Closure.encoded_bytes);
            defer allocator.free(cl_raw);
            if (cl_raw.len != c.DirectReadDelegation.Closure.encoded_bytes) return error.InvalidReadDelegation;
            const cl = try c.DirectReadDelegation.Closure.decode(cl_raw[0..c.DirectReadDelegation.Closure.encoded_bytes]);
            _ = try cl.proof(grant, allocator);
        }
        if (self.basis) |b| {
            try b.validate();
            if (b.kind != self.kind or !std.meta.eql(b.handle.owner, grant.binding.owner)) return error.SourceChanged;
            try grant.requireSource(b.interpretation.interpretation, b.accepted);
        }
    }

    pub fn decodeDelegation(self: PinRecord, allocator: std.mem.Allocator) !c.DirectReadDelegation {
        const raw = try self.delegation.decode(allocator, c.DirectReadDelegation.encoded_bytes);
        defer allocator.free(raw);
        if (raw.len != c.DirectReadDelegation.encoded_bytes) return error.InvalidReadDelegation;
        return c.DirectReadDelegation.decode(allocator, raw[0..c.DirectReadDelegation.encoded_bytes]);
    }

    pub fn decodeClosure(self: PinRecord, allocator: std.mem.Allocator) !?c.DirectReadDelegation.Closure {
        const cl_bin = self.closure orelse return null;
        const cl_raw = try cl_bin.decode(allocator, c.DirectReadDelegation.Closure.encoded_bytes);
        defer allocator.free(cl_raw);
        if (cl_raw.len != c.DirectReadDelegation.Closure.encoded_bytes) return error.InvalidReadDelegation;
        return try c.DirectReadDelegation.Closure.decode(cl_raw[0..c.DirectReadDelegation.Closure.encoded_bytes]);
    }
};

pub const PinOwnerClaim = struct {
    definition: p.Growth.Definition,
    owner: d.Operation,
    job_id: u64,
    source_ordinal: u32,

    pub fn validate(self: PinOwnerClaim) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.owner.validate();
        try identity(self.job_id);
    }
};

pub const RuntimeWitness = struct {
    pub const Operation = enum { validate, predicate, count, sum, projection };
    pub const KeyKind = enum { none, kv, table };
    pub const Decoding = enum { none, invalid_utf8, invalid_length, invalid_boolean, nonfinite_float };

    object: u64,
    row: u64,
    kind: SourceKind,
    operation: Operation,
    column_index: u8,
    column_name: []const u8,
    instruction: ?u8 = null,
    expected_type: f.Types.Tag,
    key_kind: KeyKind = .none,
    key_length: u16 = 0,
    key_prefix: w.Binary,
    decoding: Decoding = .none,
    actual_bytes: u16 = 0,

    pub fn validate(self: RuntimeWitness) !void {
        try identity(self.object);
        if (self.row == 0 or self.column_name.len == 0 or self.column_name.len > 64 or !std.unicode.utf8ValidateSlice(self.column_name))
            return error.InvalidRuntimeWitness;
        if (self.decoding != .none and self.kind != .kv) return error.InvalidRuntimeWitness;
    }
};

pub const FailureCode = enum {
    policy_denied,
    access_denied,
    resource_unavailable,
    budget_exceeded,
    adapter_memory_budget,
    arrow_workspace_budget,
    segment_byte_limit,
    cell_type_error,
    cell_conflict,
    arithmetic_overflow,
    decimal_overflow,
    division_by_zero,
    inexact_decimal_rounding,
    timestamp_overflow,
    zero_magnitude_cosine_vector,
    invalid_time_bucket,
    nonexistent_local_time,
    ambiguous_local_time,
    timezone_coverage_unavailable,
    scalar_program_budget,
    invalid_scalar_reference,
    invalid_scalar_encoding,
    missing_column_semantics,
    invalid_column_semantics,
    type_mismatch,
    unsupported_aggregate,
    unknown_column,
    invalid_bundle,
    invalid_source,
    invalid_prefix,
    unsupported_decoder,
    unsupported_document_source,
    unsupported_source,
    source_changed,
    table_schema_changed,
    table_definition_changed,
    table_absent,
    table_retired,
    catalog_read_denied,
    catalog_scope_changed,
    definition_mismatch,
    value_budget,
    namespace_in_use,
    relational_spill_budget,
    relational_resident_budget,
    relational_work_budget,
};

pub const FailureStage = enum { admission, execution };
pub const BudgetDimension = enum { none, pages, segments, result_bytes, work_steps };

pub const Failure = struct {
    definition: p.Growth.Definition,
    code: FailureCode,
    stage: FailureStage,
    dimension: BudgetDimension = .none,
    limit: u64 = 0,
    observed: u64 = 0,
    runtime: ?RuntimeWitness = null,

    pub fn validate(self: Failure) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        if (self.dimension == .none) {
            if (self.limit != 0 or self.observed != 0) return error.InvalidQueryFailure;
        } else if (self.code != .budget_exceeded or self.limit == 0 or self.observed <= self.limit) {
            return error.InvalidQueryFailure;
        }
        if (self.runtime) |rt| try rt.validate();
    }

    pub fn denied(self: Failure) bool {
        return switch (self.code) {
            .policy_denied,
            .access_denied,
            .resource_unavailable,
            .catalog_read_denied,
            .catalog_scope_changed,
            .table_absent,
            .table_retired,
            => true,
            else => false,
        };
    }

    pub fn fromError(err: anyerror, stage: FailureStage) ?Failure {
        return .{
            .definition = p.Growth.current_definition,
            .code = switch (err) {
                error.QueryDenied => .policy_denied,
                error.AccessDenied => .access_denied,
                error.CatalogDenied => .catalog_read_denied,
                error.CatalogScopeChanged, error.CatalogIdentityConflict => .catalog_scope_changed,
                error.TableNotFound, error.KVNotFound, error.CatalogNameNotFound => .table_absent,
                error.TableRetired, error.KVRetired => .table_retired,
                error.CatalogDefinitionChanged => .table_definition_changed,
                error.TableSchemaChanged => .table_schema_changed,
                error.SourceChanged, error.RelationalSourceChanged, error.InconsistentRelationalCut => .source_changed,
                error.IncompatibleDefinition => .definition_mismatch,
                error.UnsupportedDocumentCapture, error.UnsupportedDocumentSource => .unsupported_document_source,
                error.UnsupportedDecoder => .unsupported_decoder,
                error.UnsupportedSource, error.UnsupportedRelationalConsistency => .unsupported_source,
                error.QueryAdapterBudgetExceeded => .adapter_memory_budget,
                error.ArrowWorkspaceExceeded => .arrow_workspace_budget,
                error.QuerySegmentBudgetExceeded, error.WriteFailed => .segment_byte_limit,
                error.QueryTypeError => .cell_type_error,
                error.QueryConflict => .cell_conflict,
                error.Overflow => .arithmetic_overflow,
                error.DecimalOverflow => .decimal_overflow,
                error.DivisionByZero => .division_by_zero,
                error.InexactDecimalRounding => .inexact_decimal_rounding,
                error.TimestampOverflow => .timestamp_overflow,
                error.ZeroMagnitudeCosineVector => .zero_magnitude_cosine_vector,
                error.InvalidTimeBucket => .invalid_time_bucket,
                error.NonexistentLocalTime => .nonexistent_local_time,
                error.AmbiguousLocalTime => .ambiguous_local_time,
                error.TimezoneCoverageUnavailable => .timezone_coverage_unavailable,
                error.ScalarProgramBudget => .scalar_program_budget,
                error.InvalidScalarReference => .invalid_scalar_reference,
                error.InvalidScalarEncoding => .invalid_scalar_encoding,
                error.MissingColumnSemantics => .missing_column_semantics,
                error.InvalidColumnSemantics => .invalid_column_semantics,
                error.TypeMismatch => .type_mismatch,
                error.UnsupportedAggregate => .unsupported_aggregate,
                error.UnknownColumn => .unknown_column,
                error.ValueBudgetExceeded, error.CellTooLarge => .value_budget,
                error.QueryNamespaceInUse => .namespace_in_use,
                error.RelationalSpillBudget => .relational_spill_budget,
                error.RelationalResidentBudget => .relational_resident_budget,
                error.RelationalWorkBudget => .relational_work_budget,
                error.InvalidQueryBundle, error.InvalidQueryAuthorization => .invalid_bundle,
                error.InvalidQuerySource, error.InvalidRelationalSources => .invalid_source,
                error.InvalidKVKey, error.InvalidQueryPrefix => .invalid_prefix,
                else => return null,
            },
            .stage = stage,
        };
    }
};

pub const UploadPhase = enum { uploading, sealed, prepared, submitted, cancelled, retired };

pub const PartDescriptor = struct {
    definition: p.Growth.Definition,
    requester: u64,
    upload_id: u64,
    ordinal: u64,
    bytes: u32,
    sha256: [32]u8,
    appended: p.StreamQueue.AppendReceipt,
    read: p.StreamRead.Receipt,

    pub fn validate(self: PartDescriptor, stream_target: p.StreamQueue.Partition) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try identity(self.requester);
        try identity(self.upload_id);
        if (self.bytes == 0 or self.bytes > max_chunk_bytes) return error.InvalidUploadChunk;
        try self.appended.validate();
        try self.read.validate();
        try self.read.request.target.requireSame(stream_target);
        if (self.appended.append.rows != 1 or
            self.read.request.from != self.appended.first or
            self.read.until != self.appended.next or
            self.appended.next != self.appended.first + 1)
            return error.InvalidUploadChunk;
    }
};

pub const UploadRecord = struct {
    definition: p.Growth.Definition,
    requester: u64,
    upload_id: u64,
    total_bytes: u64,
    expected_sha256: [32]u8,
    phase: UploadPhase,
    parts: u64 = 0,
    written_bytes: u64 = 0,
    job_id: ?u64 = null,
    cleaned_parts: u64 = 0,

    pub fn validate(self: UploadRecord) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try identity(self.requester);
        try identity(self.upload_id);
        if (self.total_bytes == 0 or self.total_bytes > max_bundle_bytes) return error.QueryBundleTooLarge;
        if (self.written_bytes > self.total_bytes or self.cleaned_parts > self.parts) return error.InvalidUploadRecord;
        if ((self.phase == .sealed or self.phase == .prepared or self.phase == .submitted) and self.written_bytes != self.total_bytes)
            return error.InvalidUploadRecord;
        if ((self.phase == .submitted) != (self.job_id != null)) {
            if (self.phase != .retired) return error.InvalidUploadRecord;
        }
        if (self.job_id) |jid| try identity(jid);
        if (self.phase != .retired and self.cleaned_parts != 0) return error.InvalidUploadRecord;
    }
};

pub const ActiveUploadSlot = struct {
    definition: p.Growth.Definition,
    requester: u64,
    upload_id: u64,

    pub fn validate(self: ActiveUploadSlot) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try identity(self.requester);
        try identity(self.upload_id);
    }
};

pub const JobPhase = enum {
    admitted,
    acquiring,
    capturing,
    captured,
    complete,
    cancelled,
    denied,
    failed,
    retired,

    pub fn terminal(self: JobPhase) bool {
        return switch (self) {
            .complete, .cancelled, .denied, .failed, .retired => true,
            else => false,
        };
    }
};

pub const ReplyTarget = struct {
    queue: p.StreamQueue.Partition,
    caller_pid: u64,
    generation: u64,
    correlation: u64,

    pub fn validate(self: ReplyTarget) !void {
        try self.queue.validate();
        try identity(self.caller_pid);
        try identity(self.generation);
        try identity(self.correlation);
    }
};

pub const JobRecord = struct {
    definition: p.Growth.Definition,
    job_id: u64,
    requester: u64,
    upload_id: u64,
    bundle_bytes: u64,
    bundle_sha256: [32]u8,
    correlation: u64,
    policy_revision: u64,
    source_count: u8,
    unique_pins: u8,
    acquired_pins: u8 = 0,
    phase: JobPhase,
    failure: ?Failure = null,
    reply: ?ReplyTarget = null,
    reply_sent: bool = false,
    cleaned_segments: u64 = 0,

    pub fn validate(self: JobRecord) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try identity(self.job_id);
        try identity(self.requester);
        try identity(self.upload_id);
        try identity(self.correlation);
        try identity(self.policy_revision);
        if (self.bundle_bytes == 0 or self.bundle_bytes > max_bundle_bytes) return error.QueryBundleTooLarge;
        if (self.source_count == 0 or self.source_count > f.Relational.max_sources or
            self.unique_pins == 0 or self.unique_pins > self.source_count or
            self.acquired_pins > self.source_count)
            return error.InvalidQueryRecord;
        if ((self.phase == .failed or self.phase == .denied) and self.failure == null)
            return error.InvalidQueryRecord;
        if (self.failure) |fail| {
            try fail.validate();
            if (self.phase == .failed and fail.denied()) return error.InvalidQueryRecord;
            if (self.phase == .denied and !fail.denied()) return error.InvalidQueryRecord;
        }
        if (self.reply) |rep| try rep.validate();
        if (self.phase != .retired and self.cleaned_segments != 0) return error.InvalidQueryRecord;
    }
};

pub const ScanCursor = union(enum) {
    table: struct {
        ordinal: u64 = 0,
        scanned: u64 = 0,
        after: ?f.TableRow.Identity = null,
        done: bool = false,
    },
    kv: struct {
        ordinal: u64 = 0,
        after: ?w.Binary = null,
        done: bool = false,
    },
    relational: struct {
        checkpoint_id: u64 = 0,
        checkpoint_parts: u8 = 0,
        next_node_id: u64 = 1,
        state_bytes: u64 = 0,
        steps: u64 = 0,
        done: bool = false,
    },
};

pub const CheckpointRecord = struct {
    definition: p.Growth.Definition,
    job_id: u64,
    pages: u64 = 0,
    segments: u64 = 0,
    rows: u64 = 0,
    result_bytes: u64 = 0,
    chain: [32]u8 = initialChain(),
    stream_progress: ?w.Binary = null,
    cursor: ScanCursor,

    pub fn validate(self: CheckpointRecord) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try identity(self.job_id);
        if ((self.segments == 0) != (self.result_bytes == 0)) return error.InvalidQueryRecord;
        if (self.segments == 0 and !std.mem.eql(u8, &self.chain, &initialChain())) return error.InvalidQueryRecord;
        switch (self.cursor) {
            .table => |tbl| {
                if (tbl.after) |aft| try aft.validate();
                if ((tbl.after == null) != (tbl.scanned == 0)) return error.InvalidQueryRecord;
            },
            .kv => {},
            .relational => |rel| {
                if (rel.next_node_id == 0) return error.InvalidQueryRecord;
            },
        }
    }
};

pub const SegmentRecord = struct {
    definition: p.Growth.Definition,
    job_id: u64,
    ordinal: u64,
    row_start: u64,
    rows: u8,
    bytes: u32,
    arrow_digest: [32]u8,
    appended: p.StreamQueue.AppendReceipt,
    read: p.StreamRead.Receipt,
    chain: [32]u8,

    pub fn computeChain(previous: [32]u8, job_id: u64, ordinal: u64, row_start: u64, rows: u8, bytes: u32, arrow_digest: [32]u8) [32]u8 {
        var h = std.crypto.hash.sha2.Sha256.init(.{});
        h.update("transit.query.direct.segment.v1\x00");
        h.update(&previous);
        var header: [29]u8 = undefined;
        std.mem.writeInt(u64, header[0..8], job_id, .little);
        std.mem.writeInt(u64, header[8..16], ordinal, .little);
        std.mem.writeInt(u64, header[16..24], row_start, .little);
        header[24] = rows;
        std.mem.writeInt(u32, header[25..29], bytes, .little);
        h.update(&header);
        h.update(&arrow_digest);
        return h.finalResult();
    }

    pub fn validate(self: SegmentRecord, stream_target: p.StreamQueue.Partition) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try identity(self.job_id);
        if (self.rows > f.LogicalArrow.max_rows or self.bytes == 0 or self.bytes > f.LogicalArrow.segment_bytes)
            return error.InvalidResultSegment;
        try self.appended.validate();
        try self.read.validate();
        try self.read.request.target.requireSame(stream_target);
        if (self.appended.append.rows != 1 or
            self.read.request.from != self.appended.first or
            self.read.until != self.appended.next or
            self.appended.next != self.appended.first + 1)
            return error.InvalidResultSegment;
    }
};

pub const ManifestRecord = struct {
    pub const json_schema_sequence_bounds = .{ .bases = f.Relational.max_sources };
    definition: p.Growth.Definition,
    job: JobRecord,
    bases: []const RetainedBasis,
    pages: u64,
    segments: u64,
    rows: u64,
    result_bytes: u64,
    chain: [32]u8,

    pub fn validate(self: ManifestRecord) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.job.validate();
        if (self.job.phase != .complete or self.segments == 0 or self.result_bytes == 0)
            return error.IncompleteResult;
        if (self.bases.len != self.job.source_count) return error.InvalidQueryManifest;
        for (self.bases) |b| try b.validate();
    }

    pub fn fingerprint(self: ManifestRecord) ![32]u8 {
        try self.validate();
        return hash("transit.query.direct.manifest.v1", self);
    }
};

pub const ResultCursor = struct {
    job_id: u64,
    manifest_sha256: [32]u8,
    ordinal: u64 = 0,
    rows: u64 = 0,
    bytes: u64 = 0,
    chain: [32]u8 = initialChain(),
};

pub const ResultSelection = struct {
    definition: p.Growth.Definition,
    control_kv: d.Object,
    payload_stream: d.Object,
    audience: u64,
    requester: u64,
    job_id: u64,
    correlation: u64,
    bundle_sha256: [32]u8,
    cursor: ?ResultCursor = null,

    pub fn validate(self: ResultSelection) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.control_kv.validate();
        try self.payload_stream.validate();
        try identity(self.audience);
        try identity(self.requester);
        try identity(self.job_id);
        try identity(self.correlation);
    }

    pub fn context(self: ResultSelection) ![32]u8 {
        try self.validate();
        var bytes: [8192]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&bytes);
        var encoder: std.json.Stringify = .{ .writer = &writer };
        try p.Json.write(self, &encoder);
        var h = std.crypto.hash.sha2.Sha256.init(.{});
        h.update("transit.query.result-disclosure.v1\x00");
        h.update(writer.buffered());
        return h.finalResult();
    }

    pub fn prepare(self: ResultSelection, auth_client: c.client.AuthorizationClient) !p.Authorization.Subject {
        return auth_client.proof(self.audience, try self.context());
    }

    pub fn check(self: ResultSelection, subject: p.Authorization.Subject, realm: u64) !p.Authorization.Subject {
        try self.validate();
        try subject.validate();
        switch (subject) {
            .signed => |proof| {
                if (proof.claim.realm != realm or
                    proof.claim.audience != self.audience or
                    !std.mem.eql(u8, &proof.claim.context, &try self.context()))
                    return error.QueryDenied;
            },
            .accepted => return error.QueryDenied,
        }
        return subject;
    }
};
