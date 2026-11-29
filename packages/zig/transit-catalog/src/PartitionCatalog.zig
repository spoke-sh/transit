//! Invariants shared by Catalog declarations backed by a reserved range of
//! WAL partitions. The original genesis remains the physical storage identity.
const std = @import("std");
const c = @import("root.zig");
const p = c.protocol;
const r = @import("DirectCatalogRecords.zig");

pub fn validateDefinition(self: anytype) !void {
    try self.stored.validate();
    try self.seed.validate();
    try self.properties.validate();
    try self.initialization.validate();
    const initial = self.seed.declaration;
    const current = self.stored.declaration;
    if (self.first_partition == 0 or initial.interpretation.revision != 1 or self.seed.retired or
        !std.meta.eql(current.interpretation.object, initial.interpretation.object) or
        !std.meta.eql(self.initialization.scope, initial.interpretation.object.scope) or
        (@TypeOf(self) != c.DirectDocumentTree.Definition and !std.meta.eql(current.schema, initial.schema)) or
        (current.interpretation.revision == 1 and !std.meta.eql(self.stored, self.seed))) return @TypeOf(self).invalid_definition;
    try initial.configuration.requireEvolution(current.configuration);
    _ = try self.partition(self.count() - 1);
}

pub fn validateOperation(self: anytype) !void {
    try self.binding.validate();
    try self.intent.validate();
    try self.position.validate();
    try c.Model.nativeId(self.namespace);
    try self.name.validate();
    if (self.position.next_lsn == 0 or self.intent.bytes > r.max_intent_bytes or
        self.binding.expected_data != null or
        (self.reason != .none) != (self.phase == .rejected) or
        (self.owner != null) != (self.binding.action == .create) or
        self.initialized > self.partition_count) return @TypeOf(self).invalid_operation;
    if (self.owner) |owner| try p.Authorization.roleId(owner);
    switch (self.binding.action) {
        .create, .alter, .rename, .drop => {},
        else => return @TypeOf(self).invalid_operation,
    }
    if (self.partition_count == 0) {
        if (self.first_partition != 0 or self.resulting != null or self.phase != .rejected) return @TypeOf(self).invalid_operation;
    } else {
        if (self.first_partition == 0) return @TypeOf(self).invalid_operation;
        _ = std.math.add(u64, self.first_partition, self.partition_count) catch return @TypeOf(self).allocation_overflow;
    }
    if (self.phase == .initializing and (self.binding.action != .create or self.resulting == null or self.initialized == self.partition_count)) return @TypeOf(self).invalid_operation;
    if (self.phase == .complete and (self.resulting == null or (self.binding.action == .create and self.initialized != self.partition_count))) return @TypeOf(self).invalid_operation;
    if (self.binding.action != .create and self.initialized != 0) return @TypeOf(self).invalid_operation;
    if (self.phase == .admitted and (self.initialized != 0 or self.resulting != null)) return @TypeOf(self).invalid_operation;
    if (self.resulting) |value| {
        try value.validate();
        if (value.kind() != self.kind or value.properties.namespace != self.namespace or
            !std.meta.eql(value.stored.declaration.interpretation.object, self.binding.target) or
            value.first_partition != self.first_partition or value.count() != self.partition_count) return @TypeOf(self).invalid_operation;
        const revision = if (self.binding.expected_definition) |previous| std.math.add(u64, previous.revision, 1) catch return @TypeOf(self).invalid_operation else 1;
        if (value.stored.declaration.interpretation.revision != revision or !std.meta.eql(value.properties.name, self.name)) return @TypeOf(self).invalid_operation;
        if (self.binding.action == .create and (!std.meta.eql(value.initialization, self.binding.identity) or self.initialized == 0)) return @TypeOf(self).invalid_operation;
        if (self.phase == .complete and value.stored.retired != (self.binding.action == .drop)) return @TypeOf(self).invalid_operation;
    }
}
