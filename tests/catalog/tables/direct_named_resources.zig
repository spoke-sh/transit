//! Signed partitioned Document DDL, exact dependency edges and original
//! revisions across lost acknowledgements and authority replacement.
const std = @import("std");
const c = @import("transit_catalog");
const p = c.protocol;
const t = std.testing;
const H = c.DirectCatalogDocuments;
const Catalog = c.DirectDocumentTreeClient;
const Value = c.DirectTableValues;
pub const Growth = @import("direct_document_growth.zig");
pub const State = struct { bindings: [2]H.Saved, dependencies: ?[2]c.DirectDependency.Binding = null };

pub fn prepare(output: *std.heap.ArenaAllocator, client: c.DirectTableClient, role: u64) !State {
    (try client.call(.initialize)).deinit();
    var state: State = .{ .bindings = undefined };
    for (&state.bindings, 0..) |*original, i| {
        var request = try Growth.declaration(client, role, i);
        // Each execution step initializes one partition. The name is not visible
        // until the final partition genesis and the original DDL receipt commit.
        request.intent.action.create.configuration.partitioning.count = 2;
        request.binding.intent = try request.intent.digest(client.allocator);
        const creation = request.intent.action.create;
        const input: H.Prepare = .{ .definition = p.Growth.current_definition, .namespace = 1, .name = request.intent.name.slice(), .operation = try c.TableValues.decimal(output.allocator(), request.binding.identity.operation), .action = .{ .create = .{ .owner = role, .schema = try c.fuze.TableSchemaJson.foreign(output, creation.schema), .configuration = try c.DirectHostValues.foreign(c.DirectDocumentTree.Policy.Configuration, output.allocator(), creation.configuration), .limits = creation.limits } } };
        original.* = (try H.apply(output, client, .{ .prepare = input })).prepared;
        try request.binding.requireSame(try original.binding.native());
        const preview = (try H.apply(output, client, .{ .preview = original.* })).preview;
        try t.expectEqual(.none, preview.reason);
        try t.expect(preview.current == null);
    }
    return state;
}
pub fn uncertain(client: c.DirectTableClient, state: State, phase: c.DirectDocumentTree.Phase) !void {
    var arena: std.heap.ArenaAllocator = .init(client.allocator);
    defer arena.deinit();
    for (state.bindings, 0..) |original, i| {
        const action: H.Action = if (phase == .admitted) .{ .admit = original } else .{ .operation = .{ .original = original, .command = .execute, .steps = 1 } };
        // Native grant registration can consume an execution step before
        // partition genesis. Keep driving this same declaration until the
        // proxy loses the first reply for the expected durable phase.
        for (0..16) |_| {
            const previous = H.apply(&arena, client, action) catch |err| {
                if (err != error.InvalidTableResponse) return err;
                break;
            };
            try t.expect(phase != .admitted);
            const expected_previous: c.DirectDocumentTree.Phase = if (phase == .initializing) .admitted else .initializing;
            try t.expectEqual(expected_previous, previous.operation.?.phase);
        } else return error.MissingLostDocumentReply;
        const observed = (try H.apply(&arena, client, .{ .operation = .{ .original = original, .command = .inspect, .steps = 1 } })).operation.?;
        try t.expectEqual(phase, observed.phase);
        const lookup = (try H.apply(&arena, client, .{ .lookup = .{ .namespace = 1, .name = observed.name } })).lookup;
        try t.expectEqual(phase == .complete, lookup != null);
        if (phase == .complete) {
            const binding = try original.binding.native();
            const declared = (try Catalog.apply(&arena, client, .{ .operation = .{ .binding = binding, .command = .inspect, .steps = 1 } })).operation.operation.resulting.?;
            try Growth.writeValue(&arena, client, i, Growth.target(declared));
        }
    }
}

fn definition(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, saved: H.Saved) !c.DirectDocumentTree.Definition {
    const result = (try Catalog.apply(arena, client, .{ .operation = .{ .binding = try saved.binding.native(), .command = .inspect, .steps = 1 } })).operation.operation;
    try t.expectEqual(.complete, result.phase);
    return result.resulting.?;
}
pub fn dependencyPlan(client: c.DirectTableClient, state: State) ![2]c.DirectDependency.Binding {
    var arena: std.heap.ArenaAllocator = .init(client.allocator);
    defer arena.deinit();
    var definitions: [2]p.DataLifecycle.Definition = undefined;
    for (state.bindings, &definitions) |saved, *out| out.* = (try definition(&arena, client, saved)).stored.declaration.interpretation;
    var bindings: [2]c.DirectDependency.Binding = undefined;
    for (&bindings, 0..) |*binding, i| binding.* = .{ .definition = p.Growth.current_definition, .connection = client.connection, .operation = 83000 + i, .action = .register, .authority = .dependent, .edge = .{ .source = definitions[i], .dependent = .{ .kind = .document, .interpretation = definitions[1 - i] }, .privileges = c.TableAuthority.select } };
    return bindings;
}
fn dependency(client: c.DirectTableClient, binding: c.DirectDependency.Binding, command: c.DirectDependency.Command) !c.DirectDependency.Observation {
    const response = try client.call(.{ .dependency_operation = .{ .binding = binding, .command = command } });
    defer response.deinit();
    return response.value.result.dependency_operation;
}
fn graph(client: c.DirectTableClient, selection: c.DirectDependency.Selection) !c.DirectDependency.Page {
    const response = try client.call(.{ .dependencies = .{ .selection = selection, .cursor = null, .authority = .dependent } });
    defer response.deinit();
    return response.value.result.dependencies;
}
fn removal(original: c.DirectDependency.Binding) c.DirectDependency.Binding {
    var remove = original;
    remove.operation += 10;
    remove.action = .remove;
    return remove;
}
pub fn dependencyUncertain(client: c.DirectTableClient, state: State, remove: bool) !void {
    for (state.dependencies.?) |binding| try t.expectError(error.InvalidTableResponse, dependency(client, if (remove) removal(binding) else binding, .accept));
}
fn edit(output: *std.heap.ArenaAllocator, client: c.DirectTableClient, selected: c.DirectDocumentTree.Definition, operation: u64, new_name: ?[]const u8) !H.Saved {
    const expected = try Value.Interpretation.foreign(output.allocator(), selected.stored.declaration.interpretation);
    return (try H.apply(output, client, .{ .prepare = .{ .definition = p.Growth.current_definition, .namespace = 1, .name = selected.properties.name.slice(), .operation = try c.TableValues.decimal(output.allocator(), operation), .action = if (new_name) |name| .{ .rename = .{ .expected = expected, .name = name } } else .{ .drop = expected } } })).prepared;
}
pub fn dependencyRecover(client: c.DirectTableClient, state: State) !void {
    var arena: std.heap.ArenaAllocator = .init(client.allocator);
    defer arena.deinit();
    for (state.dependencies.?, 0..) |binding, i| {
        const receipt = (try dependency(client, binding, .inspect)).outcome;
        try t.expect(receipt.changed and receipt.phase == .applied);
        try t.expectEqualDeep(receipt, (try dependency(client, binding, .accept)).outcome);
        try t.expectEqualDeep(binding.edge, (try graph(client, .{ .dependents = binding.edge.source.object })).entries[0].?);
        try t.expectEqualDeep(binding.edge, (try graph(client, .{ .dependencies = binding.edge.dependent.interpretation.object })).entries[0].?);
        const drop = try edit(&arena, client, try definition(&arena, client, state.bindings[i]), 83100 + i, null);
        try t.expectEqual(.dependency, (try H.apply(&arena, client, .{ .preview = drop })).preview.reason);
        try t.expectEqual(.dependency, (try H.apply(&arena, client, .{ .admit = drop })).operation.?.reason);
    }
}
pub fn verify(client: c.DirectTableClient, admin: anytype, role: u64, state: State) !void {
    var arena: std.heap.ArenaAllocator = .init(client.allocator);
    defer arena.deinit();
    for (state.dependencies.?) |binding| {
        const closed = (try dependency(client, removal(binding), .inspect)).outcome;
        try t.expect(closed.changed and closed.phase == .applied);
        try t.expectEqualDeep(closed, (try dependency(client, removal(binding), .accept)).outcome);
        try t.expect((try dependency(client, binding, .accept)).outcome.position.next_lsn < closed.position.next_lsn);
        try t.expectEqual(null, (try graph(client, .{ .dependents = binding.edge.source.object })).entries[0]);
        try t.expectEqual(null, (try graph(client, .{ .dependencies = binding.edge.dependent.interpretation.object })).entries[0]);
    }
    for (state.bindings, 0..) |saved, i| {
        const original = try definition(&arena, client, saved);
        const object = c.TableAuthority.reference(original.properties.authorization);
        // Metadata inspection and data disclosure have separate current grants.
        _ = try admin.change(.{ .transfer_object = .{ .object = object, .owner = 0 } });
        _ = try admin.change(.{ .grant = .{ .object = object, .grantee = role, .privileges = c.DocumentAuthority.inspect } });
        try t.expectError(error.AccessDenied, Growth.verifyValue(&arena, client, i, Growth.target(original), false));
        try t.expectEqualDeep(original, try definition(&arena, client, saved));
        _ = try admin.change(.{ .transfer_object = .{ .object = object, .owner = role } });
        // Each original read remains anchored to its old interpretation.
        const new_name = if (i == 0) "renamed_document_a" else "renamed_document_b";
        const rename = try edit(&arena, client, original, 81000 + i, new_name);
        _ = try H.apply(&arena, client, .{ .admit = rename });
        try t.expectEqual(.complete, (try H.apply(&arena, client, .{ .operation = .{ .original = rename, .command = .execute, .steps = 16 } })).operation.?.phase);
        try t.expectEqual(null, (try H.apply(&arena, client, .{ .lookup = .{ .namespace = 1, .name = original.properties.name.slice() } })).lookup);
        const renamed = (try Catalog.apply(&arena, client, .{ .lookup = .{ .namespace = 1, .name = new_name } })).lookup.?.declaration;
        try t.expectEqualDeep(original.stored.declaration.interpretation.object, renamed.stored.declaration.interpretation.object);
        const drop = try edit(&arena, client, renamed, 82000 + i, null);
        _ = try H.apply(&arena, client, .{ .admit = drop });
        try t.expectEqual(.complete, (try H.apply(&arena, client, .{ .operation = .{ .original = drop, .command = .execute, .steps = 16 } })).operation.?.phase);
        try t.expectEqual(null, (try H.apply(&arena, client, .{ .lookup = .{ .namespace = 1, .name = new_name } })).lookup);
        try t.expectEqualDeep(original, try definition(&arena, client, saved));
        try Growth.verifyValue(&arena, client, i, Growth.target(original), true);
    }
    const page = (try H.apply(&arena, client, .{ .list = .{ .namespace = 1, .after = null } })).list;
    for (page.entries) |entry| try t.expectEqual(null, entry);
    try t.expectEqual(null, page.next);
}
