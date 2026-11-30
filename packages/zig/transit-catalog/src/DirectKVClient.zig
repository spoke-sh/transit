//! Explicit named KV calls over the shared signed database connection. Local
//! saved requests preserve original operation identity after uncertain replies.
const std = @import("std");
const c = @import("root.zig");
const K = c.DirectKV;
const w = c.DirectTableProtocol;
const d = c.protocol.DataLifecycle;
const types = c.fuze.Types;

/// Close an exact KV pin even if the original acquisition reply was lost.
/// At an eligible frontier, pin and release the same owner to fence a delayed request.
pub fn closeOriginalPin(client: c.DirectTableClient, interpretation: d.Definition, owner: d.Operation, expected: d.Position, known: ?c.storage.TablePartition.SnapshotHandle) !void {
    try interpretation.validate();
    try expected.validate();
    try owner.validate();
    const object = interpretation.object;
    if (!std.meta.eql(object.scope, owner.scope)) return error.InvalidKVResponse;
    if (known) |handle| {
        if (!std.meta.eql(owner, handle.owner)) return error.InvalidKVResponse;
        try handle.content.validate();
    }
    const observed = try client.call(.{ .kv = .{ .hold = .{ .object = object, .owner = owner, .interpretation = interpretation, .expected = expected } } });
    defer observed.deinit();
    const handle = switch (observed.value.result.kv.hold.state) {
        .unavailable => return if (known == null) {} else error.InvalidKVResponse,
        .released => known orelse return,
        .waiting => return error.IncompleteSource,
        .held => |handle| blk: {
            if (known) |original| if (!std.meta.eql(original, handle)) return error.InvalidKVResponse;
            break :blk handle;
        },
        .eligible => blk: {
            if (known != null) return error.InvalidKVResponse;
            const captured = try client.call(.{ .kv = .{ .pin = .{ .object = object, .owner = owner, .expected = expected } } });
            defer captured.deinit();
            break :blk captured.value.result.kv.pin;
        },
    };
    const release = try client.call(.{ .kv = .{ .release = .{ .object = object, .source = handle } } });
    defer release.deinit();
}

pub const Action = union(enum) {
    declaration: K.DeclarationRequest,
    lookup: @FieldType(w.Action, "kv_lookup"),
    list: @FieldType(w.Action, "kv_list"),
    observe: d.Object,
    prefix: struct { object: d.Object, source: c.storage.TablePartition.SnapshotHandle, prefix: []const u8, after: ?c.storage.TablePartition.KeyRange.Cursor = null, limits: c.storage.TablePartition.ReadLimits = .{} },
    mutate: K.Mutation,
    operation: d.Binding,
    get: struct { object: d.Object, key: []const u8, source: ?c.storage.TablePartition.SnapshotHandle = null },
    pin: @FieldType(K.Request, "pin"),
    retained: @FieldType(K.Request, "retained"),
    pin_status: @FieldType(K.Request, "pin_status"),
    hold: @FieldType(K.Request, "hold"),
    release: @FieldType(K.Request, "release"),
    pub fn encode(self: Action, scratch: std.mem.Allocator) !w.Action {
        return switch (self) {
            .declaration => |value| .{ .kv_declaration = value },
            .lookup => |value| .{ .kv_lookup = value },
            .list => |value| .{ .kv_list = value },
            .prefix => |value| .{ .kv = .{ .prefix = .{ .object = value.object, .source = value.source, .prefix = try w.Binary.encode(scratch, value.prefix), .after = if (value.after) |cursor| try w.KeyCursor.encode(scratch, cursor) else null, .limits = value.limits } } },
            .get => |value| .{ .kv = .{ .get = .{ .object = value.object, .key = try w.Binary.encode(scratch, value.key), .source = value.source } } },
            inline else => |value, tag| .{ .kv = @unionInit(K.Request, @tagName(tag), value) },
        };
    }
};
pub const Read = struct {
    interpretation: c.storage.TableDeclaration.Stored,
    position: d.Position,
    changed_lsn: u64,
    spec: c.storage.KVDeclaration.Spec,
    source: ?c.storage.TablePartition.SnapshotHandle,
    workspace: ?c.protocol.Transaction.ReadView,
    value: ?types.Values.Cell,
    revision: ?c.fuze.TableRow.Identity,

    pub fn publicGuard(self: Read) !c.protocol.Transaction.StateGuard {
        if (self.source != null or self.workspace != null) return error.InvalidTransactionGuard;
        const result: c.protocol.Transaction.StateGuard = .{ .source = .{ .interpretation = self.interpretation.interpretation, .accepted = self.position }, .changed_lsn = self.changed_lsn };
        try result.validate();
        if (self.interpretation.retired or self.position.next_lsn == 0) return error.InvalidTransactionGuard;
        return result;
    }
};
/// Revision-conditional bytes in a declared, non-null BINARY KV. Every returned
/// slice belongs to the caller's output arena.
pub const BinaryRow = struct {
    bytes: ?[]const u8,
    revision: ?c.fuze.TableRow.Identity,
    policy_revision: u64 = 0,

    pub fn put(self: BinaryRow, key: []const u8, bytes: []const u8) c.storage.KVPartition.Change {
        return .{ .put = .{ .key = key, .value = .{ .value = .{ .atom = .{ .bytes = bytes } } }, .expect = if (self.revision == null) .absent else .present, .expected_revision = self.revision } };
    }
};

pub fn readBinaryRow(output: *std.heap.ArenaAllocator, client: c.DirectTableClient, definition: d.Definition, key: []const u8) !BinaryRow {
    try definition.validate();
    try client.connection.object(definition.object);
    const observed = try applyObserved(output, client, .{ .get = .{ .object = definition.object, .key = key } });
    if (observed.result != .value) return error.KVReadUnresolved;
    const result = observed.result.value;
    const spec: c.storage.KVDeclaration.Spec = .{ .value_type = .binary, .nullable = false };
    if (!std.meta.eql(result.interpretation.interpretation, definition) or !std.meta.eql(result.spec, spec) or
        (result.revision == null) != (result.value == null)) return error.KVRecordMismatch;
    const cell = result.value orelse return .{ .bytes = null, .revision = null, .policy_revision = observed.policy_revision };
    if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.KVRecordMismatch;
    return .{ .bytes = cell.value.atom.bytes, .revision = result.revision, .policy_revision = observed.policy_revision };
}

/// Commit one revision-conditional batch and verify its original receipt. The
/// domain is fixed by the private record owner and binds the operation ID.
pub fn commitBinaryRows(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, store: d.Definition, comptime domain: []const u8, changes: []const c.storage.KVPartition.Change) !void {
    return commitGuardedBinaryRows(arena, client, store, domain, changes, null);
}

pub fn commitGuardedBinaryRows(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, store: d.Definition, comptime domain: []const u8, changes: []const c.storage.KVPartition.Change, prerequisite: ?c.protocol.Authorization.Guard) !void {
    const binding: d.Binding = .{
        .definition = c.protocol.Growth.current_definition,
        .identity = .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = 1 },
        .target = store.object,
        .action = .insert,
        .expected_definition = store,
        .expected_data = null,
        .prerequisite = prerequisite,
        .intent = undefined,
    };
    var mutation = try prepareMutation(arena, binding, .{ .value_type = .binary, .nullable = false }, changes);
    const digest = if (prerequisite) |required| try c.protocol.Json.hashBounded(domain, .{ store, mutation.binding.intent, required }, 8192) else try c.protocol.Json.hashBounded(domain, .{ store, mutation.binding.intent }, 8192);
    mutation.binding.identity.operation = std.mem.readInt(u64, digest[0..8], .big) | 1;
    const result = try apply(arena, client, .{ .mutate = mutation });
    if (result != .operation or result.operation == null or !std.meta.eql(result.operation.?.binding, mutation.binding) or
        result.operation.?.outcome.affected != changes.len) return error.InvalidKVResponse;
}

pub const Result = union(enum) {
    declaration: K.DeclarationResult,
    lookup: ?K.Definition,
    list: w.StateList,
    definition: K.Definition,
    operation: ?c.storage.TablePartition.Evidence,
    value: Read,
    prefix: K.Prefix.Batch,
    retained: w.Source,
    pin: c.storage.TablePartition.SnapshotHandle,
    pin_status: c.storage.TablePartition.PinState,
    hold: K.HoldObservation,
    released,
};

/// Freeze a complete declaration locally before preview/admission/execution.
pub fn prepareDeclaration(allocator: std.mem.Allocator, value: K.Declaration) !K.Declaration {
    var scratch: std.heap.ArenaAllocator = .init(allocator);
    defer scratch.deinit();
    var result = value;
    result.binding.intent = try (try value.intent(scratch.allocator())).digest(scratch.allocator());
    _ = try result.request(scratch.allocator());
    return result;
}

/// Encode one bounded batch and fill its content commitment before submission.
/// All returned bytes belong to output; no durable operation is accepted here.
pub fn prepareMutation(arena: *std.heap.ArenaAllocator, original: d.Binding, spec: c.storage.KVDeclaration.Spec, changes: []const c.storage.KVPartition.Change) !K.Mutation {
    try spec.validate();
    const output = arena.allocator();
    if (changes.len == 0 or changes.len > c.storage.KVPartition.max_changes) return error.InvalidKVOperation;
    var scratch: std.heap.ArenaAllocator = .init(output);
    defer scratch.deinit();
    const buffer = try scratch.allocator().alloc(u8, types.Codec.max_bytes);
    const encoded = try output.alloc(K.Change, changes.len);
    var initialized: usize = 0;
    var encoded_bytes: usize = 0;
    errdefer {
        for (encoded[0..initialized]) |change| switch (change) {
            .put => |value| {
                output.free(value.key.base64);
                output.free(value.value.base64);
            },
            .remove => |value| output.free(value.base64),
        };
        output.free(encoded);
    }
    for (changes, encoded) |change, *value| {
        const key_bytes = switch (change) {
            .put => |put| put.key,
            .remove => |key| key,
        };
        if (key_bytes.len == 0 or key_bytes.len > c.storage.KVPartition.max_key_bytes) return error.InvalidKVKey;
        value.* = switch (change) {
            .put => |put| blk: {
                const bytes = try types.Codec.encodeBound(put.value, .{ .name = "value", .type = spec.typeOf(), .nullable = spec.nullable }, buffer);
                // Bound retained encoding before allocating another payload.
                // The final digest additionally checks exact serialized bytes.
                const required = 128 + std.base64.standard.Encoder.calcSize(put.key.len) + std.base64.standard.Encoder.calcSize(bytes.len);
                if (required > w.max_work_bytes - encoded_bytes) return error.KVBatchTooLarge;
                encoded_bytes += required;
                const key = try w.Binary.encode(output, put.key);
                errdefer output.free(key.base64);
                break :blk .{ .put = .{ .key = key, .value = try w.Binary.encode(output, bytes), .expect = put.expect, .expected_revision = put.expected_revision } };
            },
            .remove => |key| blk: {
                const required = 64 + std.base64.standard.Encoder.calcSize(key.len);
                if (required > w.max_work_bytes - encoded_bytes) return error.KVBatchTooLarge;
                encoded_bytes += required;
                break :blk .{ .remove = try w.Binary.encode(output, key) };
            },
        };
        initialized += 1;
    }
    var result: K.Mutation = .{ .binding = original, .changes = encoded };
    result.binding.intent = try result.digest(scratch.allocator());
    try result.validate(scratch.allocator());
    return result;
}

pub const Saved = struct {
    definition: c.protocol.Growth.Definition,
    connection: w.Connection,
    mutation: K.Mutation,
    pub fn validate(self: Saved, scratch: std.mem.Allocator) !void {
        if (self.definition != c.protocol.Growth.current_definition) return error.IncompatibleDefinition;
        try self.connection.validate();
        try self.connection.binding(self.mutation.binding);
        try self.mutation.validate(scratch);
    }
};
pub fn save(allocator: std.mem.Allocator, connection: w.Connection, mutation: K.Mutation) ![]u8 {
    const saved: Saved = .{ .definition = c.protocol.Growth.current_definition, .connection = connection, .mutation = mutation };
    try saved.validate(allocator);
    return c.protocol.Json.valueAllocBounded(allocator, saved, w.max_request_bytes);
}
pub fn load(allocator: std.mem.Allocator, bytes: []const u8) !std.json.Parsed(Saved) {
    if (bytes.len == 0 or bytes.len > w.max_request_bytes) return error.InvalidKVOperation;
    const parsed = try c.protocol.Json.parseFromSliceOwned(Saved, allocator, bytes);
    errdefer parsed.deinit();
    try parsed.value.validate(allocator);
    return parsed;
}

/// Returned values survive response cleanup and the next call until output is
/// reset. No retry, pin release, rebind or mutation follows a failed call.
pub fn apply(output: *std.heap.ArenaAllocator, client: c.DirectTableClient, action: Action) !Result {
    return (try applyObserved(output, client, action)).result;
}
/// Preserve the native policy observation with the exact returned value/basis.
/// A later lookup cannot reconstruct the authority of an earlier read.
pub const Observed = struct { result: Result, policy_revision: u64 };
pub fn applyObserved(output: *std.heap.ArenaAllocator, client: c.DirectTableClient, action: Action) !Observed {
    var scratch: std.heap.ArenaAllocator = .init(client.allocator);
    defer scratch.deinit();
    const encoded_action = try action.encode(scratch.allocator());
    const response = try client.call(encoded_action);
    defer response.deinit();
    const result: Result = switch (response.value.result) {
        .kv_declaration => |value| .{ .declaration = value },
        .kv_lookup => |value| .{ .lookup = if (value) |definition| try definition.cloneInto(output.allocator()) else null },
        .kv_list => |value| .{ .list = value },
        .kv => |result| switch (result) {
            .prefix => |page| .{ .prefix = try page.decode(output.allocator(), encoded_action.kv.prefix) },
            .retained => |source| blk: {
                var owned = source;
                owned.schema.base64 = try output.allocator().dupe(u8, source.schema.base64);
                break :blk .{ .retained = owned };
            },
            .definition => |value| .{ .definition = try value.cloneInto(output.allocator()) },
            .value => |value| .{ .value = .{ .interpretation = value.interpretation, .position = value.position, .changed_lsn = value.changed_lsn, .spec = try value.spec.cloneInto(output.allocator()), .source = value.source, .workspace = value.workspace, .revision = value.revision, .value = if (value.encoded) |encoded| try types.Codec.decodeBoundInto(output.allocator(), .{ .name = "value", .type = value.spec.typeOf(), .nullable = value.spec.nullable }, try encoded.decode(scratch.allocator(), types.Codec.max_bytes)) else null } },
            inline else => |value, tag| @unionInit(Result, @tagName(tag), value),
        },
        else => return error.InvalidKVResponse,
    };
    return .{ .result = result, .policy_revision = response.value.policy_revision };
}

/// Derive the accepted row revision for one `put` ordinal from its verified KV
/// mutation receipt without issuing a follow-up `get` round-trip.
pub fn putRevision(mutation: K.Mutation, receipt: c.storage.TablePartition.Evidence, ordinal: usize) !c.fuze.TableRow.Identity {
    if (!std.meta.eql(mutation.binding, receipt.binding)) return error.DataIdentityConflict;
    if (receipt.resulting.kind != .kv or receipt.transaction != null or receipt.outcome.matched > mutation.changes.len or
        receipt.outcome.affected > mutation.changes.len or ordinal >= mutation.changes.len) return error.InvalidKVResponse;
    if (mutation.changes[ordinal] != .put) return error.InvalidKVOperation;
    return c.storage.TableDmlIntent.insertIdentity(mutation.binding.identity, @intCast(ordinal));
}

pub fn singlePutRevision(mutation: K.Mutation, receipt: c.storage.TablePartition.Evidence) !c.fuze.TableRow.Identity {
    if (mutation.changes.len != 1 or receipt.outcome.affected != 1) return error.InvalidKVResponse;
    return putRevision(mutation, receipt, 0);
}

test "singlePutRevision matches KVPartition row identity and rejects mismatched receipts" {
    const t = std.testing;
    var output: std.heap.ArenaAllocator = .init(t.allocator);
    defer output.deinit();
    const scope: d.Scope = .{ .realm = 1, .resource = 2, .catalog = 3 };
    const object: d.Object = .{ .scope = scope, .branch = 1, .object = 7 };
    const spec: c.storage.KVDeclaration.Spec = .{ .value_type = .binary, .nullable = false };
    const changes = [_]c.storage.KVPartition.Change{.{ .put = .{ .key = "head", .value = .{ .value = .{ .atom = .{ .bytes = "v1" } } }, .expect = .absent } }};
    const mutation = try prepareMutation(&output, .{
        .definition = c.protocol.Growth.current_definition,
        .identity = .{ .scope = scope, .principal = 0, .operation = 42 },
        .target = object,
        .action = .insert,
        .expected_definition = .{ .object = object, .revision = 1, .digest = @splat(5) },
        .expected_data = null,
        .intent = undefined,
    }, spec, &changes);
    var columns: [2]c.fuze.TableSchema.Column = undefined;
    const lowered = try c.storage.KVPartition.lower(output.allocator(), spec.schema(object.object, &columns), mutation.binding, &changes);
    const receipt: c.storage.TablePartition.Evidence = .{
        .binding = mutation.binding,
        .resulting = .{ .kind = .kv, .interpretation = mutation.binding.expected_definition.?, .content = .{ .bytes = 64, .sha256 = @splat(5) }, .schema_fingerprint = @splat(6), .retired = false },
        .outcome = .{ .position = .{ .partition = 7, .next_lsn = 2 }, .matched = 1, .affected = 1, .live_rows = 1 },
        .transaction = null,
    };
    const derived = try singlePutRevision(mutation, receipt);
    try t.expectEqualDeep(lowered[0].put.row.identity, derived);
    var unapplied = receipt;
    unapplied.outcome.affected = 0;
    try t.expectError(error.InvalidKVResponse, singlePutRevision(mutation, unapplied));
    var foreign = receipt;
    foreign.binding.identity.operation += 1;
    try t.expectError(error.DataIdentityConflict, singlePutRevision(mutation, foreign));
}

fn localRowCloneSchedule(allocator: std.mem.Allocator) !void {
    var output: std.heap.ArenaAllocator = .init(allocator);
    defer output.deinit();
    var name = "interval".*;
    var element: types.Type = .int64;
    var fields = [_]types.Field{.{ .name = &name, .type = .{ .range = &element }, .nullable = false }};
    const spec: c.storage.KVDeclaration.Spec = .{ .value_type = .row, .nullable = false, .fields = &fields };
    const owned = try c.client.LocalEndpoint.clone(output.allocator(), .{ .spec = spec });
    @memset(&name, 'x');
    element = .boolean;
    fields[0].nullable = true;
    try std.testing.expectEqualStrings("interval", owned.spec.fields[0].name);
    try std.testing.expectEqual(.int64, owned.spec.fields[0].type.range.*);
    try std.testing.expect(!owned.spec.fields[0].nullable);
}
test "local KV row responses use bounded logical type cloning and own nested descriptors" {
    try localRowCloneSchedule(std.testing.allocator);
    try std.testing.checkAllAllocationFailures(std.testing.allocator, localRowCloneSchedule, .{});
}

test "direct KV caller refuses an oversized batch before exhausting bounded output memory" {
    const t = std.testing;
    var memory: c.fuze.MemoryBudget = .{ .parent = t.allocator, .limit = 16 * 1024 * 1024 };
    var output: std.heap.ArenaAllocator = .init(memory.allocator());
    defer output.deinit();
    const payload = try t.allocator.alloc(u8, 512 * 1024);
    defer t.allocator.free(payload);
    @memset(payload, 0xa5);
    var changes: [32]c.storage.KVPartition.Change = undefined;
    var keys: [32][1]u8 = undefined;
    for (&changes, &keys, 0..) |*change, *key, index| {
        key.* = .{@intCast(index + 1)};
        change.* = .{ .put = .{ .key = key, .value = .{ .value = .{ .atom = .{ .bytes = payload } } }, .expect = .any } };
    }
    const scope: d.Scope = .{ .realm = 1, .resource = 3, .catalog = 1 };
    const object: d.Object = .{ .scope = scope, .branch = 1, .object = 7 };
    const binding: d.Binding = .{ .definition = c.protocol.Growth.current_definition, .identity = .{ .scope = scope, .principal = 1, .operation = 2 }, .target = object, .action = .insert, .expected_definition = .{ .object = object, .revision = 1, .digest = @splat(1) }, .expected_data = null, .intent = @splat(0) };
    try t.expectError(error.KVBatchTooLarge, prepareMutation(&output, binding, .{ .value_type = .binary, .nullable = false }, &changes));
    try t.expect(!memory.exhausted);
}
