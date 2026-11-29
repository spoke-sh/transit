//! Catalog declarations for partitioned causal and versioned Document trees.
const std = @import("std");
const c = @import("root.zig");
const p = c.protocol;
const d = p.DataLifecycle;
const q = p.DocumentDeclaration;
const r = @import("DirectCatalogRecords.zig");
const s = c.storage;
pub const Policy = q;
pub const Authority = c.DocumentAuthority;
pub const definition_conflict = error.DocumentDeclarationConflict;
pub const request_required = error.DocumentCatalogRequestRequired;
pub const record_field = "document";
pub const Declaration = s.DocumentDeclaration;
pub const Initialization = s.DocumentInitialization;
pub const Kind = enum { document };
pub const IntentStore = @import("CatalogIntentCodec.zig").Codec(Request, "catalog-document-intents", "DCATREQ1");
pub const Intent = struct {
    kind: Kind = .document,
    namespace: u64,
    name: c.TableAuthority.Name,
    action: union(enum) {
        create: struct { owner: u64, schema: c.fuze.TableSchema.Schema, configuration: q.Configuration, limits: q.Limits },
        alter: struct { configuration: q.Configuration, limits: q.Limits, schema: ?c.fuze.TableSchema.Schema = null },
        rename: c.TableAuthority.Name,
        drop,
    },

    pub fn validate(self: Intent, binding: d.Binding) !void {
        try binding.validate();
        try c.Model.nativeId(self.namespace);
        try self.name.validate();
        if (binding.expected_data != null) return error.InvalidDocumentCatalogIntent;
        const action: d.Action = switch (self.action) {
            .create => .create,
            .alter => .alter,
            .rename => .rename,
            .drop => .drop,
        };
        if (binding.action != action) return error.InvalidDocumentCatalogIntent;
        switch (self.action) {
            .create => |value| {
                try p.Authorization.roleId(value.owner);
                if (value.schema.revision != 1) return error.InvalidDocumentCatalogIntent;
                try (s.DocumentDeclaration.Definition{ .object = binding.target, .revision = 1, .schema = value.schema, .configuration = value.configuration, .limits = value.limits, .properties = "" }).validate();
            },
            .alter => |value| {
                try value.configuration.validate();
                try value.limits.validate();
                if (value.schema) |schema| {
                    try schema.validate();
                    if (schema.object != binding.target.object) return error.InvalidDocumentCatalogIntent;
                }
            },
            .rename => |name| try name.validate(),
            .drop => {},
        }
    }

    pub fn digest(self: Intent, allocator: std.mem.Allocator) ![32]u8 {
        const bytes = try p.Json.valueAlloc(allocator, self);
        defer allocator.free(bytes);
        if (bytes.len > r.max_intent_bytes) return error.CatalogRecordTooLarge;
        var hash = std.crypto.hash.sha2.Sha256.init(.{});
        hash.update("transit.catalog.document.intent.v1\x00");
        hash.update(bytes);
        return hash.finalResult();
    }
};

pub const Request = struct {
    binding: d.Binding,
    intent: Intent,
    pub fn validate(self: Request, allocator: std.mem.Allocator, configuration: r.Configuration) !void {
        try self.intent.validate(self.binding);
        if (!std.meta.eql(self.binding.target.scope, configuration.scope) or self.binding.target.branch != configuration.branch or
            !std.mem.eql(u8, &try self.intent.digest(allocator), &self.binding.intent)) return error.DataIdentityConflict;
    }
};

/// Contiguous allocation is an identity range, never a resident partition array.
/// The original genesis survives rename/ALTER and remains a recovery dependency.
pub const Definition = struct {
    stored: s.DocumentDeclaration.Stored,
    properties: r.Properties,
    seed: s.DocumentDeclaration.Stored,
    initialization: d.Operation,
    first_partition: u64,

    pub const invalid_definition = error.InvalidDocumentCatalogDefinition;
    pub fn validate(self: Definition) !void {
        try @import("PartitionCatalog.zig").validateDefinition(self);
    }
    pub fn count(self: Definition) u32 {
        return self.seed.declaration.configuration.partitioning.count;
    }
    pub fn partition(self: Definition, ordinal: u32) !u64 {
        if (ordinal >= self.count()) return error.InvalidDocumentPartitioning;
        return std.math.add(u64, self.first_partition, ordinal) catch error.DocumentPartitionAllocationOverflow;
    }
    pub fn genesis(self: Definition, ordinal: u32) !s.DocumentInitialization.Request {
        try self.validate();
        return .{ .definition = p.Growth.current_definition, .declared = self.seed, .operation = self.initialization, .ordinal = ordinal, .partition = try self.partition(ordinal) };
    }
    pub fn kind(_: Definition) Kind {
        return .document;
    }
};

pub const Reason = enum { none, name_conflict, object_conflict, stale_definition, dependency };
pub const Phase = enum { admitted, initializing, complete, rejected, cancelled };
pub const Command = enum { inspect, admit, execute, cancel };
pub const Operation = struct {
    binding: d.Binding,
    intent: d.Content,
    kind: Kind = .document,
    namespace: u64,
    name: c.TableAuthority.Name,
    owner: ?u64,
    position: d.Position,
    phase: Phase,
    reason: Reason,
    first_partition: u64,
    partition_count: u32,
    initialized: u32,
    resulting: ?Definition,

    pub fn pending(self: Operation) bool {
        return self.phase == .admitted or self.phase == .initializing;
    }
    pub const invalid_operation = error.InvalidDocumentCatalogOperation;
    pub const allocation_overflow = error.DocumentPartitionAllocationOverflow;
    pub fn validate(self: Operation) !void {
        try @import("PartitionCatalog.zig").validateOperation(self);
    }
};
pub const Observation = union(enum) { not_observed, operation: Operation };
pub const Preview = struct { binding: d.Binding, position: d.Position, current: ?Definition, reason: Reason };
pub const Page = struct { entries: [s.TreeStore.pages.page_entries]?Definition = @splat(null), next: ?s.TreeStore.pages.Key, position: d.Position };
pub const PendingPage = struct { entries: [s.TreeStore.pages.page_entries]?Operation = @splat(null), next: ?s.TreeStore.pages.Key, position: d.Position };

pub fn authorityKind(_: Kind) c.TableAuthority.Kind {
    return .document;
}
