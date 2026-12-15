//! Typed KV operations over the database-owned paged partition. Every call
//! checks current policy; receipts and retained reads confer no authority.
const std = @import("std");
const c = @import("root.zig");
const p = c.protocol;
const d = p.DataLifecycle;
const s = c.storage;
const KV = s.KVPartition;
const w = c.DirectTableProtocol;

pub const Declaration = struct {
    native_binding: ?c.fuze.NativeBinding.Kind = null,
    binding: d.Binding,
    namespace: u64,
    name: c.TableAuthority.Name,
    action: union(enum) {
        create: struct { owner: u64, spec: s.KVDeclaration.Spec },
        rename: c.TableAuthority.Name,
        drop,
    },
    /// The returned schema borrows request scratch, never a native writer PID.
    pub fn intent(self: Declaration, scratch: std.mem.Allocator) !c.DirectCatalog.Intent {
        const action: @FieldType(c.DirectCatalog.Intent, "action") = switch (self.action) {
            .create => |value| blk: {
                try value.spec.validate();
                const columns = try scratch.create([2]c.fuze.TableSchema.Column);
                break :blk .{ .create = .{ .owner = value.owner, .schema = value.spec.schema(self.binding.target.object, columns) } };
            },
            .rename => |value| .{ .rename = value },
            .drop => .drop,
        };
        return .{ .kind = .kv, .native_binding = self.native_binding, .namespace = self.namespace, .name = self.name, .action = action };
    }
    pub fn request(self: Declaration, scratch: std.mem.Allocator) !c.DirectCatalog.Request {
        const result: c.DirectCatalog.Request = .{ .binding = self.binding, .intent = try self.intent(scratch) };
        try result.intent.validate(result.binding);
        if (!std.mem.eql(u8, &try result.intent.digest(scratch), &result.binding.intent)) return error.DataIdentityConflict;
        return result;
    }
};

pub const DeclarationRequest = struct {
    declaration: Declaration,
    command: enum { preview, admit, inspect, execute, cancel },
    steps: u16,
    pub fn mutation(self: DeclarationRequest) bool {
        return self.command != .preview and self.command != .inspect;
    }
    pub fn control(self: DeclarationRequest) bool {
        return self.command == .inspect or self.command == .cancel;
    }
    pub fn validate(self: DeclarationRequest, scratch: std.mem.Allocator, connection: w.Connection) !void {
        try connection.binding(self.declaration.binding);
        if (self.steps == 0 or self.steps > 256) return error.InvalidCatalogStepBudget;
        var arena: std.heap.ArenaAllocator = .init(scratch);
        defer arena.deinit();
        _ = try self.declaration.request(arena.allocator());
    }
};
pub const DeclarationResult = union(enum) { preview: c.DirectCatalog.Preview, operation: c.DirectCatalog.Observation };

pub const Definition = struct {
    native_binding: ?c.fuze.NativeBinding.Kind = null,
    interpretation: s.TableDeclaration.Stored,
    namespace: u64,
    name: c.TableAuthority.Name,
    authorization: u64,
    spec: s.KVDeclaration.Spec,
    retired: bool,
    position: d.Position,
    changed_lsn: u64,
    pub fn cloneInto(self: Definition, allocator: std.mem.Allocator) !Definition {
        var result = self;
        result.spec = try self.spec.cloneInto(allocator);
        return result;
    }
};
pub const Change = union(enum) {
    put: struct { key: w.Binary, value: w.Binary, expect: @FieldType(@FieldType(KV.Change, "put"), "expect"), expected_revision: ?c.fuze.TableRow.Identity = null },
    remove: w.Binary,
};
pub const Mutation = struct {
    pub const json_schema_sequence_bounds = .{ .changes = KV.max_changes };
    binding: d.Binding,
    changes: []const Change,
    pub fn digest(self: Mutation, allocator: std.mem.Allocator) ![32]u8 {
        const bytes = p.Json.valueAllocBounded(allocator, self.changes, w.max_work_bytes) catch |err| switch (err) {
            error.WriteFailed => return error.KVBatchTooLarge,
            else => return err,
        };
        defer allocator.free(bytes);
        var hash = std.crypto.hash.sha2.Sha256.init(.{});
        hash.update("transit.kv.mutation.v1\x00");
        hash.update(bytes);
        return hash.finalResult();
    }
    pub fn validate(self: Mutation, allocator: std.mem.Allocator) !void {
        try self.binding.validate();
        if (self.binding.action != .insert or self.binding.expected_definition == null or self.changes.len == 0 or self.changes.len > KV.max_changes) return error.InvalidKVOperation;
        for (self.changes) |change| if (change == .put) if (change.put.expected_revision) |revision| {
            try revision.validate();
            if (change.put.expect == .absent) return error.InvalidKVOperation;
        };
        if (!std.mem.eql(u8, &self.binding.intent, &try self.digest(allocator))) return error.DataIdentityConflict;
    }

    pub fn decodeChanges(self: Mutation, scratch: std.mem.Allocator, spec: s.KVDeclaration.Spec) ![]const KV.Change {
        const changes = try scratch.alloc(KV.Change, self.changes.len);
        const field: c.fuze.Types.Field = .{ .name = "value", .type = spec.typeOf(), .nullable = spec.nullable };
        for (self.changes, changes) |change, *lowered| switch (change) {
            .put => |value| {
                const bytes = try value.value.decode(scratch, c.fuze.Types.Codec.max_bytes);
                lowered.* = .{ .put = .{ .key = try keyBytes(scratch, value.key), .value = try c.fuze.Types.Codec.decodeBoundInto(scratch, field, bytes), .expect = value.expect, .expected_revision = value.expected_revision } };
                try lowered.put.value.validate(field, .{ .value_bytes = KV.max_value_bytes });
            },
            .remove => |key| lowered.* = .{ .remove = try keyBytes(scratch, key) },
        };
        return changes;
    }
};
pub const Request = union(enum) {
    observe: d.Object,
    mutate: Mutation,
    operation: d.Binding,
    get: struct { object: d.Object, key: w.Binary, source: ?s.TablePartition.SnapshotHandle },
    pin: struct { object: d.Object, owner: d.Operation, expected: d.Position },
    capture_pin: w.Acquisition,
    pin_status: struct { object: d.Object, owner: d.Operation },
    snapshot: w.Snapshot,
    read_authority: d.Object,
    scan: struct { object: d.Object, source: s.TablePartition.SnapshotHandle, prefix: w.Binary, after: ?w.Binary, limits: s.TablePartition.ReadLimits },
    release: struct { object: d.Object, source: s.TablePartition.SnapshotHandle },

    pub fn mutation(self: Request) bool {
        return self == .mutate or self == .pin or self == .capture_pin or self == .release;
    }
    pub fn control(self: Request) bool {
        return self == .operation or self == .pin_status or self == .read_authority or self == .release;
    }
    pub fn target(self: Request) d.Object {
        return switch (self) {
            .observe, .read_authority => |value| value,
            .mutate => |value| value.binding.target,
            .operation => |value| value.target,
            inline else => |value| value.object,
        };
    }
    pub fn identity(self: Request) ?d.Operation {
        return switch (self) {
            .mutate => |value| value.binding.identity,
            .operation => |value| value.identity,
            .get => |value| if (value.source) |source| source.owner else null,
            inline .pin, .capture_pin, .pin_status => |value| value.owner,
            .snapshot => |value| value.handle.owner,
            inline .scan, .release => |value| value.source.owner,
            .observe, .read_authority => null,
        };
    }
    pub fn access(self: Request) c.KVAuthority.Access {
        return switch (self) {
            .observe, .operation => .inspect,
            .mutate => .write,
            else => .read,
        };
    }
    pub fn validate(self: Request, allocator: std.mem.Allocator, principal: u64, scope: d.Scope) !void {
        try self.target().validate();
        if (!std.meta.eql(self.target().scope, scope)) return error.CatalogDenied;
        if (self.identity()) |original| {
            try original.validate();
            if (original.principal != principal or !std.meta.eql(original.scope, scope)) return error.CatalogDenied;
        }
        switch (self) {
            .mutate => |value| try value.validate(allocator),
            .operation => |value| {
                try value.validate();
                if (value.action != .insert) return error.InvalidKVOperation;
            },
            .pin => |value| try value.expected.validate(),
            .capture_pin => |value| {
                try value.expected.validate();
                if (value.expected.next_lsn == 0) return error.InvalidTableBasis;
                if (value.interpretation) |interpretation| {
                    try interpretation.validate();
                    if (!std.meta.eql(interpretation.object, value.object)) return error.DataIdentityConflict;
                }
            },
            .snapshot => |value| try value.handle.content.validate(),
            .scan => |value| {
                try value.source.content.validate();
                try value.limits.validate();
                if (value.limits.encoded_bytes > w.max_page_bytes) return error.InvalidTableReadBudget;
                const prefix = try value.prefix.decode(allocator, KV.max_key_bytes);
                defer allocator.free(prefix);
                if (value.after) |after| {
                    const cursor_key = try after.decode(allocator, KV.max_key_bytes);
                    defer allocator.free(cursor_key);
                    if (cursor_key.len == 0) return error.InvalidKVKey;
                    if (prefix.len > 0 and !std.mem.startsWith(u8, cursor_key, prefix)) return error.InvalidKVCursor;
                }
            },
            .release => |value| try value.source.content.validate(),
            else => {},
        }
    }
};
pub const Read = struct {
    interpretation: s.TableDeclaration.Stored,
    position: d.Position,
    changed_lsn: u64,
    spec: s.KVDeclaration.Spec,
    source: ?s.TablePartition.SnapshotHandle,
    workspace: ?p.Transaction.ReadView,
    encoded: ?w.Binary,
    /// Missing keys have no point revision. This is independent of changed_lsn,
    /// which describes the whole KV resource, and confers no authority.
    revision: ?c.fuze.TableRow.Identity,
};
pub const Snapshot = struct {
    snapshot: w.Snapshot,
    interpretation: s.TableDeclaration.Stored,
    position: d.Position,
    changed_lsn: u64,
    row_count: u64,
    spec: s.KVDeclaration.Spec,
    authority: c.DirectReadAuthority,
    pub fn cloneInto(self: Snapshot, allocator: std.mem.Allocator) !Snapshot {
        var result = self;
        result.spec = try self.spec.cloneInto(allocator);
        return result;
    }
};
pub const Entry = struct {
    key: w.Binary,
    encoded: w.Binary,
    revision: c.fuze.TableRow.Identity,
};
pub const Page = struct {
    pub const json_schema_sequence_bounds = .{ .entries = 8 };
    source: s.TablePartition.SnapshotHandle,
    interpretation: s.TableDeclaration.Stored,
    position: d.Position,
    changed_lsn: u64,
    total_rows: u64,
    spec: s.KVDeclaration.Spec,
    entries: []const Entry,
    encoded_bytes: u32,
    next: ?w.Binary,
};
pub const Result = union(enum) {
    definition: Definition,
    operation: ?s.TablePartition.Evidence,
    value: Read,
    pin: s.TablePartition.SnapshotHandle,
    pin_status: s.TablePartition.PinState,
    snapshot: Snapshot,
    read_authority: c.DirectReadAuthority,
    page: Page,
    released,
    pub fn deinit(self: Result, allocator: std.mem.Allocator) void {
        switch (self) {
            .definition => |value| value.spec.freeClone(allocator),
            .value => |value| {
                value.spec.freeClone(allocator);
                if (value.encoded) |encoded| allocator.free(encoded.base64);
            },
            .snapshot => |value| value.spec.freeClone(allocator),
            .page => |value| {
                value.spec.freeClone(allocator);
                for (value.entries) |entry| {
                    allocator.free(entry.key.base64);
                    allocator.free(entry.encoded.base64);
                }
                allocator.free(value.entries);
                if (value.next) |next| allocator.free(next.base64);
            },
            else => {},
        }
    }
};

fn keyBytes(scratch: std.mem.Allocator, value: w.Binary) ![]const u8 {
    const key = try value.decode(scratch, KV.max_key_bytes);
    if (key.len == 0) return error.InvalidKVKey;
    return key;
}

fn authorize(guard: s.PublicationGuard) !void {
    _ = try guard.acquire(guard.context);
    guard.release(guard.context);
}

/// All returned bytes belong to output; decoding and lowering borrow scratch.
/// A missing reply is reconciled with operation using the original binding.
pub fn apply(scratch: std.mem.Allocator, output: std.mem.Allocator, catalog: *c.DirectCatalog, request: Request, policy: c.DirectCatalog.Policy) !Result {
    return applyOwned(scratch, output, catalog, request, policy, null);
}
pub fn applyDelegated(scratch: std.mem.Allocator, output: std.mem.Allocator, catalog: *c.DirectCatalog, request: Request, delegation: ?c.DirectReadDelegation, policy: c.DirectCatalog.Policy) !Result {
    return applyInternal(scratch, output, catalog, request, delegation, policy, null);
}
/// Only the Catalog original-record owner passes a key. Ordinary mutation and
/// observation cannot reuse its permanently reserved operation identity.
pub fn applyOwned(scratch: std.mem.Allocator, output: std.mem.Allocator, catalog: *c.DirectCatalog, request: Request, policy: c.DirectCatalog.Policy, owned: ?c.DirectClientToken.Key) !Result {
    return applyInternal(scratch, output, catalog, request, null, policy, owned);
}
fn requireDelegatedSource(delegation: ?c.DirectReadDelegation, retained: s.TablePartition.SnapshotDefinition) !void {
    if (retained.root.kind != .kv) return error.CatalogKindMismatch;
    if (delegation) |grant| try grant.requireSource(retained.root.declared().interpretation, retained.position());
}
fn applyInternal(scratch: std.mem.Allocator, output: std.mem.Allocator, catalog: *c.DirectCatalog, request: Request, delegation: ?c.DirectReadDelegation, policy: c.DirectCatalog.Policy, owned: ?c.DirectClientToken.Key) !Result {
    try request.validate(scratch, policy.subject.principal(), catalog.store.root.configuration.scope);
    var selected = try catalog.kvAccess(scratch, request.target(), request.access(), request.control(), if (request == .mutate) request.mutate.binding.prerequisite else null, policy);
    defer selected.view.deinit();
    if (delegation != null and selected.view.properties.native_binding == .secret_references) return error.TableDelegationDenied;
    var owner: KV = .{ .storage = selected.view.table };
    defer selected.view.table = owner.storage;
    const guard = selected.current;
    const result: Result = switch (request) {
        .observe => .{ .definition = try (try definition(&owner.storage, selected.view.properties)).cloneInto(output) },
        .operation => |binding| blk: {
            if (owned) |key| {
                try c.OperationBinding.requireOwned(scratch, catalog.data_objects, .{ .binding = binding, .owner = key });
            } else if (try c.OperationBinding.lookup(scratch, catalog.data_objects, binding.identity)) |known| try known.requireSame(binding);
            break :blk .{ .operation = try owner.observe(binding, guard) };
        },
        .mutate => |mutation| blk: {
            const spec = (try s.KVDeclaration.fromPhysical(owner.storage.declaration.definition)).spec;
            const changes = try mutation.decodeChanges(scratch, spec);
            if (owned) |key| {
                try c.OperationBinding.requireOwned(scratch, catalog.data_objects, .{ .binding = mutation.binding, .owner = key });
            } else try c.OperationBinding.claim(scratch, catalog.data_objects, mutation.binding);
            if (try owner.observe(mutation.binding, guard) == null) try catalog.kvReady(mutation.binding.target, guard);
            owner.storage.lose_reply = catalog.lose_table_reply;
            _ = owner.apply(mutation.binding, changes, guard) catch |err| switch (err) {
                error.TableBuildBudget => return error.KVBuildBudget,
                else => return err,
            };
            break :blk .{ .operation = try owner.observe(mutation.binding, guard) orelse return error.InvalidKVOutcome };
        },
        .get => |value| blk: {
            const key = try keyBytes(scratch, value.key);
            var basis: Read = .{ .interpretation = owner.storage.root.declared(), .position = .{ .partition = owner.storage.root.partition, .next_lsn = owner.storage.root.next_lsn }, .changed_lsn = owner.storage.root.changed_lsn, .spec = (try s.KVDeclaration.fromPhysical(owner.storage.declaration.definition)).spec, .source = value.source, .workspace = owner.storage.workspace_read, .encoded = null, .revision = null };
            if (basis.workspace) |view| {
                if (value.source != null) return error.UnsupportedTransactionRead;
                basis.position = view.source.source.accepted;
                basis.changed_lsn = view.source.changed_lsn;
            }
            if (value.source) |source| {
                var retained = try owner.storage.inspectSnapshot(scratch, source, guard);
                defer retained.deinit();
                try requireDelegatedSource(delegation, retained);
                basis.interpretation = retained.root.declared();
                basis.position = retained.position();
                basis.changed_lsn = retained.changedLsn();
                basis.spec = try (try s.KVDeclaration.validateSchema(retained.schema.schema)).cloneInto(scratch);
            }
            basis.spec = try basis.spec.cloneInto(output);
            errdefer basis.spec.freeClone(output);
            var row = (if (value.source) |source| try owner.readSnapshot(scratch, source, key, guard) else try owner.get(scratch, key, guard)) orelse break :blk .{ .value = basis };
            defer row.deinit();
            const field: c.fuze.Types.Field = .{ .name = "value", .type = basis.spec.typeOf(), .nullable = basis.spec.nullable };
            const buffer = try scratch.alloc(u8, c.fuze.Types.Codec.max_bytes);
            const bytes = try c.fuze.Types.Codec.encodeBound(row.cell(), field, buffer);
            basis.encoded = try w.Binary.encode(output, bytes);
            basis.revision = row.revision();
            break :blk .{ .value = basis };
        },
        .pin => |value| blk: {
            if (owner.storage.workspace_read != null) return error.InvalidTransactionRead;
            if (delegation) |grant| {
                const state = try owner.storage.pinState(value.owner, guard);
                if (state.handle) |handle| {
                    if (state.released) return error.TableSnapshotReleased;
                    var retained = try owner.storage.inspectSnapshot(scratch, handle, guard);
                    defer retained.deinit();
                    try requireDelegatedSource(grant, retained);
                } else if (!std.meta.eql(grant.binding.interpretation, owner.storage.root.interpretation)) return error.TableDefinitionChanged;
            }
            owner.storage.lose_reply = catalog.lose_table_reply;
            break :blk .{ .pin = try owner.pin(value.owner, value.expected, guard) };
        },
        .capture_pin => |value| blk: {
            if (owner.storage.workspace_read != null) return error.InvalidTransactionRead;
            const required = if (delegation) |grant| grant.binding.interpretation else value.interpretation;
            if (value.selection == .current and required == null) return error.InvalidTableDelegation;
            const state = try owner.storage.pinState(value.owner, guard);
            var target_pos = if (value.selection == .current) state.position else value.expected;
            if (state.handle) |handle| {
                if (state.released) return error.TableSnapshotReleased;
                var retained = try owner.storage.inspectSnapshot(scratch, handle, guard);
                defer retained.deinit();
                if (retained.root.kind != .kv) return error.CatalogKindMismatch;
                if (required) |interp| if (!std.meta.eql(interp, retained.root.interpretation)) return error.TableDefinitionChanged;
                if (value.selection == .current) target_pos = retained.position();
            } else if (required) |interp| {
                if (!std.meta.eql(interp, owner.storage.root.interpretation)) return error.TableDefinitionChanged;
            }
            if (value.selection == .current and (target_pos.partition != value.expected.partition or target_pos.next_lsn < value.expected.next_lsn)) {
                return error.TableDataChanged;
            }
            owner.storage.lose_reply = catalog.lose_table_reply;
            break :blk .{ .pin = try owner.pin(value.owner, target_pos, guard) };
        },
        .pin_status => |value| blk: {
            const state = try owner.storage.pinState(value.owner, guard);
            if (delegation != null and !state.released) if (state.handle) |handle| {
                var retained = try owner.storage.inspectSnapshot(scratch, handle, guard);
                defer retained.deinit();
                try requireDelegatedSource(delegation, retained);
            };
            break :blk .{ .pin_status = state };
        },
        .snapshot => |value| blk: {
            if (owner.storage.workspace_read != null) return error.InvalidTransactionRead;
            var retained = try owner.storage.inspectSnapshot(scratch, value.handle, guard);
            defer retained.deinit();
            try requireDelegatedSource(delegation, retained);
            const spec = try (try s.KVDeclaration.validateSchema(retained.schema.schema)).cloneInto(output);
            errdefer spec.freeClone(output);
            break :blk .{ .snapshot = .{
                .snapshot = value,
                .interpretation = retained.root.declared(),
                .position = retained.position(),
                .changed_lsn = retained.changedLsn(),
                .row_count = retained.root.live_rows,
                .spec = spec,
                .authority = try catalog.kvSourceAuthority(&selected),
            } };
        },
        .read_authority => .{ .read_authority = try catalog.kvSourceAuthority(&selected) },
        .scan => |value| blk: {
            if (owner.storage.workspace_read != null) return error.InvalidTransactionRead;
            var retained = try owner.storage.inspectSnapshot(scratch, value.source, guard);
            defer retained.deinit();
            try requireDelegatedSource(delegation, retained);
            const prefix = try value.prefix.decode(scratch, KV.max_key_bytes);
            const after = if (value.after) |encoded_after| try keyBytes(scratch, encoded_after) else null;
            var scanned = try owner.scanSnapshot(scratch, value.source, prefix, after, value.limits, guard);
            defer scanned.deinit();
            const spec = try (try s.KVDeclaration.validateSchema(retained.schema.schema)).cloneInto(output);
            errdefer spec.freeClone(output);
            const entries = try output.alloc(Entry, scanned.count);
            var initialized: usize = 0;
            errdefer {
                for (entries[0..initialized]) |entry| {
                    output.free(entry.key.base64);
                    output.free(entry.encoded.base64);
                }
                output.free(entries);
            }
            const field: c.fuze.Types.Field = .{ .name = "value", .type = spec.typeOf(), .nullable = spec.nullable };
            const buffer = try scratch.alloc(u8, c.fuze.Types.Codec.max_bytes);
            for (entries, 0..) |*entry, i| {
                const raw_key = scanned.key(i);
                const cell = scanned.rows[i].?.cell();
                const encoded_key = try w.Binary.encode(output, raw_key);
                errdefer output.free(encoded_key.base64);
                const encoded_val = try w.Binary.encode(output, try c.fuze.Types.Codec.encodeBound(cell, field, buffer));
                entry.* = .{ .key = encoded_key, .encoded = encoded_val, .revision = scanned.rows[i].?.revision() };
                initialized += 1;
            }
            const next_wire: ?w.Binary = if (scanned.next) |next_key| try w.Binary.encode(output, next_key) else null;
            break :blk .{ .page = .{
                .source = scanned.source,
                .interpretation = scanned.interpretation,
                .position = scanned.accepted,
                .changed_lsn = scanned.changed_lsn,
                .total_rows = scanned.total_rows,
                .spec = spec,
                .entries = entries,
                .encoded_bytes = scanned.encoded_bytes,
                .next = next_wire,
            } };
        },
        .release => |value| blk: {
            if (delegation != null) {
                const state = try owner.storage.pinState(value.source.owner, guard);
                if (!state.released) {
                    var retained = try owner.storage.inspectSnapshot(scratch, value.source, guard);
                    defer retained.deinit();
                    try requireDelegatedSource(delegation, retained);
                }
            }
            try owner.releaseSnapshot(value.source, guard);
            break :blk .released;
        },
    };
    errdefer result.deinit(output);
    try authorize(guard);
    return result;
}

pub fn definition(owner: *s.TablePartition, properties: c.DirectCatalog.Properties) !Definition {
    const declared = try s.KVDeclaration.fromPhysical(owner.declaration.definition);
    return .{ .interpretation = owner.root.declared(), .native_binding = properties.native_binding, .namespace = properties.namespace, .name = properties.name, .authorization = properties.authorization, .spec = declared.spec, .retired = owner.root.retired, .position = .{ .partition = owner.root.partition, .next_lsn = owner.root.next_lsn }, .changed_lsn = owner.root.changed_lsn };
}
