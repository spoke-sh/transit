//! Foreign declaration and data operations on the signed direct Document owner.
//! Preparation returns a frozen original that survives the client and its name.
const std = @import("std");
const c = @import("root.zig");
const h = c.DirectTableValues;
const v = c.TableValues;
const p = c.protocol;
const d = p.DataLifecycle;
const doc = c.DirectDocumentTree;
const client = c.DirectDocumentTreeClient;
const data = c.DirectDocumentClient;
const host = c.DirectHostValues;
const wire = c.DirectTableProtocol;
const source = c.DirectDocumentSource;
const Attachment = c.DirectDocumentSourceService.Attachment;
const Allocator = std.mem.Allocator;

pub const Prepare = struct {
    definition: p.Growth.Definition,
    namespace: u64,
    name: []const u8,
    operation: []const u8,
    action: union(enum) {
        create: struct { owner: u64, schema: c.fuze.TableSchemaJson.Schema, configuration: host.Value(doc.Policy.Configuration), limits: doc.Policy.Limits },
        alter: struct { expected: h.Interpretation, configuration: host.Value(doc.Policy.Configuration), limits: doc.Policy.Limits },
        rename: struct { expected: h.Interpretation, name: []const u8 },
        drop: h.Interpretation,
    },
};

pub const Saved = struct {
    definition: p.Growth.Definition,
    connection: h.Connection,
    binding: h.Binding,
    original: wire.Binary,

    fn load(self: Saved, scratch: *std.heap.ArenaAllocator, connection: wire.Connection) !doc.Request {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        if (!std.meta.eql(try self.connection.native(), connection)) return error.CatalogIdentityConflict;
        const a = scratch.allocator();
        const saved = try client.load(a, try self.original.decode(a, wire.max_work_bytes));
        if (!std.meta.eql(saved.value.connection, connection)) return error.CatalogIdentityConflict;
        try saved.value.work.binding.requireSame(try self.binding.native());
        return saved.value.work.request(a);
    }
};
/// Compile the parser commitment and the catalog-owned source fingerprint in
/// their native owners before a caller sends or persists any source work.
pub const PrepareSource = struct {
    definition: p.Growth.Definition,
    account: []const u8,
    token: []const u8,
    namespace: u64,
    operation: []const u8,
    target: host.Value(p.DocumentOperation.Target),
    kind: @FieldType(source.Descriptor, "kind"),
    expected: ?host.Value(p.DocumentOperation.Cut),
    format: p.DocumentProfile.Format,
    parser_limits: host.Value(p.DocumentProfile.Limits),
    part: u32,
    content: h.Content,
    budget_bytes: []const u8,
    limits: host.Value(source.Limits),
};
pub const PreparedSource = struct {
    descriptor: host.Value(source.Descriptor),
    attachment: host.Value(Attachment),
};
fn prepareSource(scratch: Allocator, a: Allocator, connection: wire.Connection, input: PrepareSource) !PreparedSource {
    if (input.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    const descriptor: source.Descriptor = .{
        .key = .{ .definition = input.definition, .connection = connection, .account = try host.native([32]u8, scratch, input.account), .token = try host.native([16]u8, scratch, input.token) },
        .operation = .{ .scope = connection.scope, .principal = connection.principal, .operation = try v.unsigned(input.operation) },
        .namespace = input.namespace,
        .target = try host.native(p.DocumentOperation.Target, scratch, input.target),
        .kind = input.kind,
        .expected = try host.native(?p.DocumentOperation.Cut, scratch, input.expected),
        .profile = try c.storage.DocumentProfileTree.Profile.descriptor(input.format, try host.native(p.DocumentProfile.Limits, scratch, input.parser_limits)),
        .part = input.part,
        .source = try input.content.native(),
        .budget = .{ .bytes = try v.unsigned(input.budget_bytes) },
        .limits = try host.native(source.Limits, scratch, input.limits),
    };
    const attachment = try Attachment.init(scratch, descriptor);
    return .{ .descriptor = try host.foreign(source.Descriptor, a, descriptor), .attachment = try host.foreign(Attachment, a, attachment) };
}
pub const Changes = @import("DirectDocumentChange.zig");
pub const Action = union(enum) {
    prepare_change: Changes.Input,
    prepare: Prepare,
    preview: Saved,
    admit: Saved,
    operation: struct { original: Saved, command: @FieldType(c.DirectDocumentTreeProtocol.Operation, "command"), steps: u16 },
    lookup: struct { namespace: u64, name: []const u8 },
    list: struct { namespace: u64, after: ?[]const u8 },
    pending: struct { namespace: u64, after: ?[]const u8 },
    data: host.Value(data.Action),
    source: host.Value(data.Source.Action),
    prepare_source: PrepareSource,
};
const Definition = struct {
    namespace: u64,
    name: []const u8,
    authorization: u64,
    stored: host.Value(doc.Declaration.Stored),
    seed: host.Value(doc.Declaration.Stored),
    initialization: h.Operation,
    first_partition: []const u8,

    fn from(a: Allocator, value: doc.Definition) !Definition {
        try value.validate();
        return .{ .namespace = value.properties.namespace, .name = try a.dupe(u8, value.properties.name.slice()), .authorization = value.properties.authorization, .stored = try host.foreign(doc.Declaration.Stored, a, value.stored), .seed = try host.foreign(doc.Declaration.Stored, a, value.seed), .initialization = try h.Operation.foreign(a, value.initialization), .first_partition = try v.decimal(a, value.first_partition) };
    }
};
const Operation = struct {
    binding: h.Binding,
    intent: h.Content,
    namespace: u64,
    name: []const u8,
    owner: ?u64,
    position: h.Position,
    phase: doc.Phase,
    reason: doc.Reason,
    first_partition: []const u8,
    partition_count: u32,
    initialized: u32,
    resulting: ?Definition,

    fn from(a: Allocator, value: doc.Operation) !Operation {
        try value.validate();
        return .{ .binding = try h.Binding.foreign(a, value.binding), .intent = try h.Content.foreign(a, value.intent), .namespace = value.namespace, .name = try a.dupe(u8, value.name.slice()), .owner = value.owner, .position = try h.Position.foreign(a, value.position), .phase = value.phase, .reason = value.reason, .first_partition = try v.decimal(a, value.first_partition), .partition_count = value.partition_count, .initialized = value.initialized, .resulting = if (value.resulting) |found| try Definition.from(a, found) else null };
    }
};
pub fn Page(comptime Entry: type) type {
    return struct {
        entries: [8]?Entry = @splat(null),
        next: ?[]const u8,
        position: h.Position,

        pub fn from(a: Allocator, input: anytype) !@This() {
            var page: @This() = .{ .next = if (input.next) |id| try v.decimal(a, id) else null, .position = try h.Position.foreign(a, input.position) };
            for (input.entries, &page.entries) |item, *out| if (item) |entry| {
                out.* = try Entry.from(a, entry);
            };
            return page;
        }
    };
}
pub const Result = union(enum) {
    prepared_change: Changes.Prepared,
    prepared: Saved,
    preview: struct { binding: h.Binding, position: h.Position, current: ?Definition, reason: doc.Reason },
    operation: ?Operation,
    lookup: ?struct { declaration: Definition, schema: c.fuze.TableSchemaJson.Schema },
    list: Page(Definition),
    pending: Page(Operation),
    data: host.Value(data.Result),
    source: host.Value(data.Source.Result),
    prepared_source: PreparedSource,
};

fn prepare(scratch: *std.heap.ArenaAllocator, a: Allocator, connection: wire.Connection, input: Prepare) !Saved {
    if (input.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    try c.Model.nativeId(input.namespace);
    const tmp = scratch.allocator();
    const expected = switch (input.action) {
        .create => null,
        inline .alter, .rename => |v0| try v0.expected.native(),
        .drop => |v0| try v0.native(),
    };
    const intent: doc.Intent = .{ .namespace = input.namespace, .name = try .init(input.name), .action = switch (input.action) {
        .create => |v0| .{ .create = .{ .owner = v0.owner, .schema = try c.fuze.TableSchemaJson.native(scratch, v0.schema), .configuration = try host.native(doc.Policy.Configuration, tmp, v0.configuration), .limits = v0.limits } },
        .alter => |v0| .{ .alter = .{ .configuration = try host.native(doc.Policy.Configuration, tmp, v0.configuration), .limits = v0.limits } },
        .rename => |v0| .{ .rename = try .init(v0.name) },
        .drop => .drop,
    } };
    const target: d.Object = if (expected) |basis| basis.object else .{ .scope = connection.scope, .branch = connection.branch, .object = intent.action.create.schema.object };
    const binding: d.Binding = .{ .definition = input.definition, .identity = .{ .scope = connection.scope, .principal = connection.principal, .operation = try v.unsigned(input.operation) }, .target = target, .action = switch (intent.action) {
        inline else => |_, tag| @field(d.Action, @tagName(tag)),
    }, .expected_definition = expected, .expected_data = null, .intent = try intent.digest(tmp) };
    const frozen = try client.save(tmp, connection, .{ .binding = binding, .intent = intent });
    return .{ .definition = input.definition, .connection = try h.Connection.foreign(a, connection), .binding = try h.Binding.foreign(a, binding), .original = try wire.Binary.encode(a, frozen) };
}

pub fn apply(output: *std.heap.ArenaAllocator, caller: c.DirectTableClient, action: Action) !Result {
    var scratch: std.heap.ArenaAllocator = .init(caller.allocator);
    defer scratch.deinit();
    const a = output.allocator();
    if (action == .prepare) return .{ .prepared = try prepare(&scratch, a, caller.connection, action.prepare) };
    if (action == .prepare_change) return .{ .prepared_change = try Changes.prepare(&scratch, a, action.prepare_change) };
    if (action == .prepare_source) return .{ .prepared_source = try prepareSource(scratch.allocator(), a, caller.connection, action.prepare_source) };
    if (action == .data) {
        const response = try data.call(caller, try host.native(data.Action, scratch.allocator(), action.data));
        defer response.deinit();
        return .{ .data = try host.foreignRef(data.Result, a, &response.value.result.document_data) };
    }
    if (action == .source) {
        const result = try data.Source.apply(&scratch, caller, try host.native(data.Source.Action, scratch.allocator(), action.source));
        return .{ .source = try host.foreign(data.Source.Result, a, result) };
    }
    const request: client.Action = switch (action) {
        inline .preview, .admit => |saved, tag| @unionInit(client.Action, @tagName(tag), try saved.load(&scratch, caller.connection)),
        .operation => |value| .{ .operation = .{ .binding = (try value.original.load(&scratch, caller.connection)).binding, .steps = value.steps, .command = value.command } },
        .lookup => |lookup| .{ .lookup = .{ .namespace = lookup.namespace, .name = lookup.name } },
        inline .list, .pending => |sel, tag| @unionInit(client.Action, @tagName(tag), .{ .namespace = sel.namespace, .after = if (sel.after) |id| try v.unsigned(id) else null }),
        .prepare, .prepare_change, .prepare_source, .data, .source => unreachable,
    };
    return switch (try client.apply(&scratch, caller, request)) {
        .preview => |value| .{ .preview = .{ .binding = try h.Binding.foreign(a, value.binding), .position = try h.Position.foreign(a, value.position), .current = if (value.current) |current| try Definition.from(a, current) else null, .reason = value.reason } },
        .admitted => |value| .{ .operation = try Operation.from(a, value) },
        .operation => |value| .{ .operation = if (value == .operation) try Operation.from(a, value.operation) else null },
        .lookup => |value| .{ .lookup = if (value) |found| .{ .declaration = try Definition.from(a, found.declaration), .schema = try c.fuze.TableSchemaJson.foreign(output, found.schema) } else null },
        .list => |value| .{ .list = try Page(Definition).from(a, value) },
        .pending => |value| .{ .pending = try Page(Operation).from(a, value) },
    };
}
