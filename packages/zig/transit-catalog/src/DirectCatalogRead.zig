//! Read-only composition of public catalog callers for data exploration.
const std = @import("std");
const c = @import("root.zig");
const h = c.DirectTableValues;
const doc = c.DirectDocumentTree;
const DocumentSelection = struct { namespace: u64, after: ?[]const u8 };

const DocumentSelector = struct { interpretation: h.Interpretation, partition: u32, document: []const u8 };
const DocumentObservation = union(enum) {
    recovering: c.DirectHostValues.Value(c.storage.DocumentPartition.RecoveryProgress),
    observed: struct {
        target: DocumentSelector,
        policy_revision: []const u8,
        head: ?c.DirectHostValues.Value(c.protocol.DocumentOperation.Read.Collection.Head),
    },
};

fn documentHead(a: std.mem.Allocator, client: c.DirectTableClient, selected: DocumentSelector) !DocumentObservation {
    const target: c.protocol.DocumentOperation.Target = .{
        .partition = .{ .definition = c.protocol.Growth.current_definition, .interpretation = try selected.interpretation.native(), .partition = selected.partition },
        .document = try c.DirectHostValues.native([16]u8, a, selected.document),
    };
    try target.validate();
    const response = try client.call(.{ .document_data = .{ .head = target } });
    defer response.deinit();
    return switch (response.value.result.document_data) {
        .head => |head| .{ .observed = .{
            .target = .{ .interpretation = try h.Interpretation.foreign(a, target.partition.interpretation), .partition = selected.partition, .document = try c.TableValues.hex(a, &target.document) },
            .policy_revision = try c.TableValues.decimal(a, response.value.policy_revision),
            .head = try c.DirectHostValues.foreign(@TypeOf(head), a, head),
        } },
        .recovering => |progress| .{ .recovering = try c.DirectHostValues.foreign(@TypeOf(progress), a, progress) },
        else => error.InvalidDocumentResponse,
    };
}

const DocumentCollection = struct {
    name: []const u8,
    interpretation: h.Interpretation,
    profile: doc.Policy.Profile,
    partitions: u32,

    pub fn from(a: std.mem.Allocator, value: doc.Definition) !@This() {
        try value.validate();
        const declared = value.stored.declaration;
        return .{
            .name = try a.dupe(u8, value.properties.name.slice()),
            .interpretation = try h.Interpretation.foreign(a, declared.interpretation),
            .profile = declared.configuration.profile,
            .partitions = value.count(),
        };
    }
};
const DocumentOperation = struct {
    name: []const u8,
    identity: h.Operation,
    object: h.Object,
    action: c.protocol.DataLifecycle.Action,
    phase: doc.Phase,
    partitions: u32,
    initialized: u32,

    pub fn from(a: std.mem.Allocator, value: doc.Operation) !@This() {
        try value.validate();
        return .{
            .name = try a.dupe(u8, value.name.slice()),
            .identity = try h.Operation.foreign(a, value.binding.identity),
            .object = try h.Object.foreign(a, value.binding.target),
            .action = value.binding.action,
            .phase = value.phase,
            .partitions = value.partition_count,
            .initialized = value.initialized,
        };
    }
};
pub const Request = struct {
    definition: c.protocol.Growth.Definition,
    action: union(enum) {
        describe,
        history: c.DirectCatalogHistory.Read,
        definitions: c.DirectCatalogDefinitions.Action,
        namespaces: ?c.DirectCatalogInspection.Cursor,
        tables: @FieldType(c.DirectCatalogInspection.Action, "tables"),
        resources: @FieldType(c.DirectCatalogResources.Action, "list"),
        document_head: DocumentSelector,
        document_collections: DocumentSelection,
        document_operations: DocumentSelection,
        table: struct { namespace: u64, name: []const u8, expected: h.Interpretation },
        storage: h.PreparedBinding,
        dependencies: @FieldType(c.DirectCatalogDependencies.Action, "page"),
    },
};
pub const Response = union(enum) {
    catalog: c.DirectCatalogInspection.Result,
    document_head: DocumentObservation,
    document_collections: c.DirectCatalogDocuments.Page(DocumentCollection),
    document_operations: c.DirectCatalogDocuments.Page(DocumentOperation),
    history: c.DirectCatalogHistory.ReadResult,
    definitions: c.DirectCatalogDefinitions.Result,
    resources: @FieldType(c.DirectCatalogResources.Result, "list"),
    table: struct { metadata: h.Metadata, preview_sql: []const u8, expected_definition: []const u8 },
    storage: Storage,
    dependencies: @FieldType(c.DirectCatalogDependencies.Result, "page"),
};
pub fn apply(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, request: Request) !Response {
    if (request.definition != c.protocol.Growth.current_definition) return error.IncompatibleDefinition;
    const a = arena.allocator();
    return switch (request.action) {
        .definitions => |input| .{ .definitions = try c.DirectCatalogDefinitions.apply(a, client, input) },
        .history => |input| .{ .history = try c.DirectCatalogHistory.ReadResult.from(try c.DirectCatalogHistory.apply(a, client, input.action())) },
        .describe => .{ .catalog = try c.DirectCatalogInspection.apply(a, client, .describe) },
        .namespaces => |cursor| .{ .catalog = try c.DirectCatalogInspection.apply(a, client, .{ .namespaces = cursor }) },
        .tables => |input| .{ .catalog = try c.DirectCatalogInspection.apply(a, client, .{ .tables = input }) },
        .resources => |input| .{ .resources = (try c.DirectCatalogResources.apply(a, client, .{ .list = input })).list },
        .document_head => |input| .{ .document_head = try documentHead(a, client, input) },
        inline .document_collections, .document_operations => |input, tag| blk: {
            const action = if (tag == .document_collections) "list" else "pending";
            const selection = @unionInit(c.DirectDocumentTreeClient.Action, action, .{
                .namespace = input.namespace,
                .after = if (input.after) |after| try c.TableValues.unsigned(after) else null,
            });
            const page = @field(try c.DirectDocumentTreeClient.apply(arena, client, selection), action);
            break :blk @unionInit(Response, @tagName(tag), try @FieldType(Response, @tagName(tag)).from(a, page));
        },
        .dependencies => |input| .{ .dependencies = (try c.DirectCatalogDependencies.apply(a, client, .{ .page = input })).page },
        .storage => |input| .{ .storage = try storage(a, client, input) },
        .table => |input| blk: {
            var session: c.DirectTableBridge.Session = .{ .allocator = a };
            defer session.deinit();
            const result = try session.apply(arena, client, .{ .lookup = .{ .namespace = input.namespace, .name = input.name } }, null);
            const metadata = result.metadata orelse return error.CatalogNameNotFound;
            if (!std.meta.eql(try metadata.binding.interpretation.interpretation.native(), try input.expected.native())) return error.CatalogDefinitionChanged;
            var sql: std.Io.Writer.Allocating = .init(a);
            try sql.writer.writeAll("SELECT * FROM \"");
            for (metadata.binding.name) |byte| {
                try sql.writer.writeByte(byte);
                if (byte == '"') try sql.writer.writeByte('"');
            }
            try sql.writer.writeByte('"');
            break :blk .{ .table = .{ .metadata = metadata, .preview_sql = sql.written(), .expected_definition = try c.protocol.Json.valueAlloc(a, try input.expected.native()) } };
        },
    };
}

pub const Storage = struct { binding: h.PreparedBinding, observed: h.StorageObservation };

/// Exact current Table evidence. No query, retained cut or maintenance is created.
pub fn storage(allocator: std.mem.Allocator, client: c.DirectTableClient, input: h.PreparedBinding) !Storage {
    const binding = try input.native();
    if (!std.meta.eql(binding.connection, client.connection)) return error.RelationalCallerChanged;
    const response = try client.call(.{ .storage = .{ .object = binding.interpretation.interpretation.object, .pending_limit = 1024 } });
    defer response.deinit();
    const observed = response.value.result.storage;
    if (!std.meta.eql(binding.interpretation, observed.interpretation)) return error.CatalogDefinitionChanged;
    const current = try client.call(.{ .lookup = .{ .namespace = binding.namespace, .name = binding.name.slice() } });
    defer current.deinit();
    const current_binding = try c.DirectTableBinding.init(client.connection, current.value.result.lookup orelse return error.CatalogDefinitionChanged);
    if (!std.meta.eql(binding, current_binding)) return error.CatalogDefinitionChanged;
    return .{ .binding = try h.PreparedBinding.foreign(allocator, binding), .observed = try h.StorageObservation.foreign(allocator, observed) };
}
