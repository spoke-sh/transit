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
pub const Prefix = @import("DirectKVPrefix.zig");
pub const Request = union(enum) {
    prefix: Prefix.Request,
    retained: struct { object: d.Object, source: s.TablePartition.SnapshotHandle },
    observe: d.Object,
    mutate: Mutation,
    operation: d.Binding,
    get: struct { object: d.Object, key: w.Binary, source: ?s.TablePartition.SnapshotHandle },
    pin: struct { object: d.Object, owner: d.Operation, expected: d.Position },
    pin_status: struct { object: d.Object, owner: d.Operation },
    /// Exact retained owner status without disclosure of the current live definition.
    hold: struct { object: d.Object, owner: d.Operation, interpretation: d.Definition, expected: d.Position },
    release: struct { object: d.Object, source: s.TablePartition.SnapshotHandle },

    pub fn mutation(self: Request) bool {
        return self == .mutate or self == .pin or self == .release;
    }
    pub fn control(self: Request) bool {
        return self == .operation or self == .pin_status or self == .hold or self == .release;
    }
    pub fn target(self: Request) d.Object {
        return switch (self) {
            .observe => |value| value,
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
            inline .pin, .pin_status, .hold => |value| value.owner,
            inline .prefix, .retained, .release => |value| value.source.owner,
            .observe => null,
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
            .prefix => |value| try value.validate(allocator),
            .retained => |value| try value.source.content.validate(),
            .hold => |value| {
                try value.interpretation.validate();
                try value.expected.validate();
                if (value.expected.next_lsn == 0 or !std.meta.eql(value.interpretation.object, value.object)) return error.InvalidKVOperation;
            },
            .pin => |value| try value.expected.validate(),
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
pub const Hold = union(enum) {
    /// Absence at an eligible exact cut can race a delayed acquisition.
    eligible,
    waiting,
    unavailable,
    held: s.TablePartition.SnapshotHandle,
    released,
};

pub const HoldObservation = struct { state: Hold, authority: c.DirectReadAuthority };

pub const Result = union(enum) {
    prefix: Prefix.Page,
    retained: w.Source,
    definition: Definition,
    operation: ?s.TablePartition.Evidence,
    value: Read,
    pin: s.TablePartition.SnapshotHandle,
    pin_status: s.TablePartition.PinState,
    hold: HoldObservation,
    released,
    pub fn deinit(self: Result, allocator: std.mem.Allocator) void {
        switch (self) {
            .prefix => |value| value.deinit(allocator),
            .retained => |value| allocator.free(value.schema.base64),
            .definition => |value| value.spec.freeClone(allocator),
            .value => |value| {
                value.spec.freeClone(allocator);
                if (value.encoded) |encoded| allocator.free(encoded.base64);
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
/// Only the Catalog original-record owner passes a key. Ordinary mutation and
/// observation cannot reuse its permanently reserved operation identity.
pub fn applyOwned(scratch: std.mem.Allocator, output: std.mem.Allocator, catalog: *c.DirectCatalog, request: Request, policy: c.DirectCatalog.Policy, owned: ?c.DirectClientToken.Key) !Result {
    return applyBound(scratch, output, catalog, request, policy, owned, null);
}

pub fn applyBound(scratch: std.mem.Allocator, output: std.mem.Allocator, catalog: *c.DirectCatalog, request: Request, policy: c.DirectCatalog.Policy, owned: ?c.DirectClientToken.Key, delegation: ?c.DirectReadDelegation) !Result {
    if (delegation) |grant| try grant.allow(.{ .kv = request });
    try request.validate(scratch, policy.subject.principal(), catalog.store.root.configuration.scope);
    var selected = try catalog.kvAccess(scratch, request.target(), request.access(), request.control(), if (request == .mutate) request.mutate.binding.prerequisite else null, policy);
    defer selected.view.deinit();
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
                if (retained.root.kind != .kv) return error.CatalogKindMismatch;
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
        .retained => |value| blk: {
            if (owner.storage.workspace_read != null) return error.UnsupportedTransactionRead;
            var frozen = try owner.storage.inspectSnapshot(scratch, value.source, guard);
            defer frozen.deinit();
            if (frozen.root.kind != .kv) return error.CatalogKindMismatch;
            const authority = try readAuthority(selected.requirements);
            const buffer = try scratch.alloc(u8, c.fuze.TableSchema.max_bytes);
            break :blk .{ .retained = .{ .snapshot = .{ .object = value.object, .handle = value.source }, .interpretation = frozen.root.declared(), .accepted = frozen.position(), .changed_lsn = frozen.changedLsn(), .row_count = frozen.root.live_rows, .schema = try w.Binary.encode(output, try frozen.schema.schema.encode(buffer)), .authority = authority } };
        },
        .prefix => |value| .{ .prefix = try Prefix.read(scratch, output, &owner, value, guard) },
        .pin => |value| blk: {
            if (delegation) |grant| {
                const status = try exactHold(scratch, &owner, grant.binding.interpretation, value.expected, value.owner, guard);
                switch (status) {
                    .eligible, .held => {},
                    .waiting, .unavailable => return error.TableDefinitionChanged,
                    .released => return error.TableSnapshotReleased,
                }
            }
            break :blk .{ .pin = try owner.pin(value.owner, value.expected, guard) };
        },
        .hold => |value| .{ .hold = .{ .state = try exactHold(scratch, &owner, value.interpretation, value.expected, value.owner, guard), .authority = try readAuthority(selected.requirements) } },
        .pin_status => |value| .{ .pin_status = try owner.storage.pinState(value.owner, guard) },
        .release => |value| blk: {
            if (delegation) |grant| {
                switch (try exactHold(scratch, &owner, grant.binding.interpretation, grant.binding.expected, value.source.owner, guard)) {
                    .held => |original| if (!std.meta.eql(original, value.source)) return error.TableDelegationDenied,
                    .released => {},
                    else => return error.TableSnapshotMissing,
                }
            }
            try owner.releaseSnapshot(value.source, guard);
            break :blk .released;
        },
    };
    errdefer result.deinit(output);
    if (delegation) |grant| switch (result) {
        .prefix => |page| try grant.requireSource(page.page.interpretation.interpretation, page.page.accepted),
        .retained => |source| try grant.requireSource(source.interpretation.interpretation, source.accepted),
        else => {},
    };
    try authorize(guard);
    return result;
}

fn readAuthority(required: c.protocol.Authorization.Guard) !c.DirectReadAuthority {
    const authority: c.DirectReadAuthority = .{ .database = required.requirements[0].?.object.id, .schema = required.requirements[1].?.object.id, .table = required.requirements[2].?.object.id };
    try authority.validate();
    return authority;
}

fn exactHold(scratch: std.mem.Allocator, partition: *KV, interpretation: d.Definition, expected: d.Position, owner: d.Operation, guard: s.PublicationGuard) !Hold {
    if (partition.storage.workspace_read != null) return error.UnsupportedTransactionRead;
    const status = try partition.storage.pinState(owner, guard);
    if (status.handle) |handle| {
        // A released owner's content address remains a permanent tombstone.
        if (status.released) return .released;
        var frozen = try partition.storage.inspectSnapshot(scratch, handle, guard);
        defer frozen.deinit();
        if (!std.meta.eql(frozen.root.interpretation, interpretation) or !std.meta.eql(frozen.position(), expected)) return error.TableDefinitionChanged;
        return .{ .held = handle };
    }
    if (!status.retired and status.position.partition == expected.partition and status.position.next_lsn < expected.next_lsn) return .waiting;
    return if (!status.retired and std.meta.eql(status.interpretation, interpretation) and std.meta.eql(status.position, expected)) .eligible else .unavailable;
}

pub fn definition(owner: *s.TablePartition, properties: c.DirectCatalog.Properties) !Definition {
    const declared = try s.KVDeclaration.fromPhysical(owner.declaration.definition);
    return .{ .interpretation = owner.root.declared(), .native_binding = properties.native_binding, .namespace = properties.namespace, .name = properties.name, .authorization = properties.authorization, .spec = declared.spec, .retired = owner.root.retired, .position = .{ .partition = owner.root.partition, .next_lsn = owner.root.next_lsn }, .changed_lsn = owner.root.changed_lsn };
}
