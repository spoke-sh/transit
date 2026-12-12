//! Installed named KV through signed database calls; no Station writer or turns.
const std = @import("std");
const t = std.testing;
const c = @import("transit_catalog");
const data = @import("transit_data_client");
const p = c.protocol;
const d = p.DataLifecycle;
const K = c.DirectKV;
const Client = c.DirectKVClient;
const spec: c.storage.KVDeclaration.Spec = .{ .value_type = .binary, .nullable = false };
const payload: [1024]u8 = @splat(0xa5);
const Pin = struct { definition: p.Growth.Definition, request: @FieldType(K.Request, "pin") };
const Caller = struct {
    context: *data.Context,
    handle: data.Context.Handle,
    fn deinit(self: *Caller) void {
        const allocator = self.context.allocator;
        self.context.close(.none) catch unreachable;
        self.context.deinit() catch unreachable;
        allocator.destroy(self.context);
    }
    fn callKV(self: *Caller, output: *std.heap.ArenaAllocator, action: Client.Action) !data.Catalog.KVOutcome {
        return self.context.callKV(self.handle, output, action);
    }
};
fn callerFor(init: std.process.Init, client: c.DirectTableClient) !Caller {
    const context = try init.gpa.create(data.Context);
    errdefer init.gpa.destroy(context);
    context.* = try data.Context.init(init.gpa, init.io, .{ .catalogs = 2, .active = .{ .data = 1, .control = 1 } });
    errdefer {
        context.close(.none) catch unreachable;
        context.deinit() catch unreachable;
    }
    const handle = try context.openCatalog(.{ .url = client.authority.url, .service_url = client.service.url, .connection = client.connection, .timeout_ms = 30000 }, client.key.secret_key.seed());
    return .{ .context = context, .handle = handle };
}
fn call(caller: *Caller, output: *std.heap.ArenaAllocator, action: Client.Action) !Client.Result {
    const outcome = try caller.callKV(output, action);
    return switch (outcome.value) {
        .result => |value| value,
        .failure => |failure| failure.cause,
    };
}
fn unknown(caller: *Caller, output: *std.heap.ArenaAllocator, action: Client.Action, identity: d.Operation) !void {
    const outcome = try caller.callKV(output, action);
    try t.expect(outcome.value == .failure);
    try t.expectEqual(error.InvalidTableResponse, outcome.value.failure.cause);
    try t.expect(outcome.mutationAttempted());
    try t.expectEqualDeep(identity, outcome.attempt.mutation.?.identity.?);
    try t.expectEqual(.unknown, outcome.value.failure.diagnostic.?.outcome);
}
fn finish(caller: *Caller, output: *std.heap.ArenaAllocator, declaration: K.Declaration) !void {
    _ = try call(caller, output, .{ .declaration = .{ .declaration = declaration, .command = .admit, .steps = 1 } });
    const found = try call(caller, output, .{ .declaration = .{ .declaration = declaration, .command = .execute, .steps = 64 } });
    try t.expect(found.declaration.operation == .committed);
}
fn recoveryStore(init: std.process.Init, path: []const u8, config: data.LocalRecoveryStore.Config) !data.LocalRecoveryStore {
    const parent = try std.Io.Dir.cwd().openDir(init.io, std.fs.path.dirname(path) orelse ".", .{});
    defer parent.close(init.io);
    const name = try std.fmt.allocPrint(init.arena.allocator(), "{s}.recovery", .{std.fs.path.basename(path)});
    return data.LocalRecoveryStore.open(init.gpa, init.io, parent, name, config);
}
fn originalKey(client: c.DirectTableClient) !data.LocalRecoveryStore.Key {
    return data.KVRecovery.key(.{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = 641001 });
}
fn mutation(init: std.process.Init, client: c.DirectTableClient, path: []const u8) !data.KVRecovery.Loaded {
    var store = try recoveryStore(init, path, .{});
    defer store.deinit();
    var adapter = try data.KVRecovery.init(init.gpa, &store, .{});
    defer adapter.deinit();
    return adapter.load(init.gpa, try originalKey(client));
}
fn pinPath(init: std.process.Init, path: []const u8) ![]const u8 {
    return std.fmt.allocPrint(init.arena.allocator(), "{s}.pin", .{path});
}
pub fn prepare(init: std.process.Init, client: c.DirectTableClient, role: u64, path: []const u8) !void {
    (try client.call(.initialize)).deinit();
    var caller = try callerFor(init, client);
    defer caller.deinit();
    var output: std.heap.ArenaAllocator = .init(init.gpa);
    defer output.deinit();
    const declaration = try Client.prepareDeclaration(init.gpa, .{
        .binding = .{ .definition = p.Growth.current_definition, .identity = .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = 641000 }, .target = .{ .scope = client.connection.scope, .branch = 1, .object = 641000 }, .action = .create, .expected_definition = null, .expected_data = null, .intent = undefined },
        .namespace = 1,
        .name = try .init("direct_state"),
        .action = .{ .create = .{ .owner = role, .spec = spec } },
    });
    const preview = (try call(&caller, &output, .{ .declaration = .{ .declaration = declaration, .command = .preview, .steps = 1 } })).declaration.preview;
    try t.expectEqual(.none, preview.reason);
    try t.expect((try call(&caller, &output, .{ .lookup = .{ .namespace = 1, .name = "direct_state" } })).lookup == null);
    try finish(&caller, &output, declaration);
    const metadata = (try call(&caller, &output, .{ .lookup = .{ .namespace = 1, .name = "direct_state" } })).lookup.?;
    var binding = declaration.binding;
    binding.identity.operation = 641001;
    binding.action = .insert;
    binding.expected_definition = metadata.interpretation.interpretation;
    binding.expected_data = metadata.position;
    var keys: [8][2]u8 = undefined;
    var changes: [8]c.storage.KVPartition.Change = undefined;
    for (&keys, &changes, 0..) |*key, *change, index| {
        key.* = .{ 0, @intCast(index) };
        change.* = .{ .put = .{ .key = key, .value = .{ .value = .{ .atom = .{ .bytes = &payload } } }, .expect = .absent } };
    }
    const work = try Client.prepareMutation(&output, binding, spec, &changes);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = try Client.save(init.arena.allocator(), client.connection, work) });
    {
        const small_path = try std.fmt.allocPrint(init.arena.allocator(), "{s}.small", .{path});
        var small_store = try recoveryStore(init, small_path, .{ .record_bytes = 128 });
        defer small_store.deinit();
        var small = try data.KVRecovery.init(init.gpa, &small_store, .{});
        defer small.deinit();
        try t.expectError(error.RecoveryRecordCapacity, small.execute(caller.context, caller.handle, &output, work, .refuse));
        try t.expect((try call(&caller, &output, .{ .operation = work.binding })).operation == null);
    }
    var store = try recoveryStore(init, path, .{});
    defer store.deinit();
    var adapter = try data.KVRecovery.init(init.gpa, &store, .{});
    defer adapter.deinit();
    // The proxy kills this caller after durable acceptance, before forwarding
    // the reply. Neither normal cleanup nor a post-response save can help it.
    _ = try adapter.execute(caller.context, caller.handle, &output, work, .refuse);
    return error.ExpectedCallerTermination;
}
pub fn recover(init: std.process.Init, client: c.DirectTableClient, path: []const u8) !void {
    var store = try recoveryStore(init, path, .{});
    defer store.deinit();
    var adapter = try data.KVRecovery.init(init.gpa, &store, .{});
    defer adapter.deinit();
    var saved = try adapter.load(init.gpa, try originalKey(client));
    defer saved.deinit();
    try t.expect(saved.receipt == null);
    var caller = try callerFor(init, client);
    defer caller.deinit();
    var output: std.heap.ArenaAllocator = .init(init.gpa);
    defer output.deinit();
    const work = saved.original.value.mutation;
    const observed = try adapter.observe(caller.context, caller.handle, &output, saved.attempt.key, .refuse);
    try t.expect(observed.persistence_failure == null);
    try t.expect(!observed.outcome.mutationAttempted());
    const original = observed.outcome.value.result.operation.?;
    try t.expectEqual(@as(u64, 8), original.outcome.affected);
    try t.expectEqualDeep(original, (try call(&caller, &output, .{ .mutate = work })).operation.?);
    for (0..8) |index| {
        const key = [_]u8{ 0, @intCast(index) };
        const found = (try call(&caller, &output, .{ .get = .{ .object = work.binding.target, .key = &key } })).value;
        try t.expectEqualSlices(u8, &payload, found.value.?.value.atom.bytes);
        _ = output.reset(.retain_capacity);
    }
    const metadata = (try call(&caller, &output, .{ .observe = work.binding.target })).definition;
    var owner = work.binding.identity;
    owner.operation = 641002;
    const planned: Pin = .{ .definition = p.Growth.current_definition, .request = .{ .object = work.binding.target, .owner = owner, .expected = metadata.position } };
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = try pinPath(init, path), .data = try p.Json.valueAlloc(init.arena.allocator(), planned) });
    try unknown(&caller, &output, .{ .pin = planned.request }, owner);
}
pub fn verify(init: std.process.Init, client: c.DirectTableClient, admin: anytype, path: []const u8) !void {
    var saved = try mutation(init, client, path);
    defer saved.deinit();
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, try pinPath(init, path), init.arena.allocator(), .limited(8192));
    const planned = try p.Json.parseFromSliceOwned(Pin, init.gpa, bytes);
    defer planned.deinit();
    if (planned.value.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    var caller = try callerFor(init, client);
    defer caller.deinit();
    var output: std.heap.ArenaAllocator = .init(init.gpa);
    defer output.deinit();
    const work = saved.original.value.mutation;
    const original = (try call(&caller, &output, .{ .operation = work.binding })).operation.?;
    try t.expectEqualDeep(original, saved.receipt.?);
    const retained = (try call(&caller, &output, .{ .pin_status = .{ .object = work.binding.target, .owner = planned.value.request.owner } })).pin_status.handle.?;
    try t.expectEqualDeep(retained, (try call(&caller, &output, .{ .pin = planned.value.request })).pin);
    const metadata = (try call(&caller, &output, .{ .observe = work.binding.target })).definition;
    var binding = work.binding;
    binding.identity.operation = 641003;
    binding.expected_data = null;
    const replacement = try Client.prepareMutation(&output, binding, spec, &.{.{ .put = .{ .key = &.{ 0, 0 }, .value = .{ .value = .{ .atom = .{ .bytes = "replacement" } } }, .expect = .present } }});
    _ = try call(&caller, &output, .{ .mutate = replacement });
    const previous = (try call(&caller, &output, .{ .get = .{ .object = work.binding.target, .key = &.{ 0, 0 }, .source = retained } })).value;
    const current = (try call(&caller, &output, .{ .get = .{ .object = work.binding.target, .key = &.{ 0, 0 } } })).value;
    try t.expectEqualStrings("replacement", current.value.?.value.atom.bytes);
    try t.expectEqualSlices(u8, &payload, previous.value.?.value.atom.bytes);
    // A separate signed caller receives current data rights, never ownership.
    const reader_key = try p.Ed25519.KeyPair.generateDeterministic(@splat(31));
    const reader_role = (try client.authority.query(.{ .realm = 42, .principal = 102, .kind = .{ .authorization = .{ .kind = .identity } } }, reader_key)).body.authorization.body.identity.login_role;
    const config = try client.call(.describe);
    defer config.deinit();
    const authority = config.value.result.description.authority;
    for ([_]struct { id: u64, rights: u64 }{ .{ .id = authority.database, .rights = c.TableAuthority.connect }, .{ .id = authority.initial_schema_authority, .rights = c.TableAuthority.usage }, .{ .id = metadata.authorization, .rights = c.KVAuthority.inspect | c.KVAuthority.read } }) |grant|
        _ = try admin.change(.{ .grant = .{ .object = c.TableAuthority.reference(grant.id), .grantee = reader_role, .privileges = grant.rights } });
    // Delegated current-frontier KV capture, snapshot inspection, prefix scan and closeOriginalPin.
    {
        const latest = (try call(&caller, &output, .{ .observe = work.binding.target })).definition;
        var delegated_owner = work.binding.identity;
        delegated_owner.operation = 641099;
        const delegation = try c.DirectReadDelegation.prepare(client, .{
            .definition = p.Growth.current_definition,
            .connection = client.connection,
            .executor = 102,
            .interpretation = latest.interpretation.interpretation,
            .expected = metadata.position,
            .selection = .current,
            .owner = delegated_owner,
            .retention = .snapshot,
            .purpose = @splat(0x5a),
        });
        var delegated_exec = client;
        delegated_exec.connection = delegation.binding.connection;
        delegated_exec.delegation = delegation;
        delegated_exec.key = reader_key;
        const captured_pin = (try Client.apply(&output, delegated_exec, .{ .capture_pin = .{
            .object = work.binding.target,
            .owner = delegated_owner,
            .expected = metadata.position,
            .selection = .current,
        } })).pin;
        try t.expectEqualDeep(captured_pin, (try Client.apply(&output, delegated_exec, .{ .capture_pin = .{
            .object = work.binding.target,
            .owner = delegated_owner,
            .expected = metadata.position,
            .selection = .current,
        } })).pin);
        const snap = (try Client.apply(&output, delegated_exec, .{ .snapshot = .{ .object = work.binding.target, .handle = captured_pin } })).snapshot;
        try t.expectEqualDeep(latest.position, snap.position);
        try t.expectEqual(@as(u64, 8), snap.row_count);
        const scanned_head = (try Client.apply(&output, delegated_exec, .{ .scan = .{ .object = work.binding.target, .source = captured_pin, .prefix = &.{ 0, 0 }, .limits = .{ .rows = 4 } } })).page;
        try t.expectEqual(@as(usize, 1), scanned_head.entries.len);
        try t.expectEqualStrings("replacement", scanned_head.entries[0].raw_value);
        try t.expect(scanned_head.next == null);
        try Client.closeOriginalPin(delegated_exec, work.binding.target, delegated_owner, metadata.position, captured_pin);
        try t.expect((try Client.apply(&output, delegated_exec, .{ .pin_status = .{ .object = work.binding.target, .owner = delegated_owner } })).pin_status.released);
    }
    var reader = client;
    reader.connection.principal = 102;
    reader.key = reader_key;
    var viewer = try callerFor(init, reader);
    defer viewer.deinit();
    _ = try call(&viewer, &output, .{ .get = .{ .object = work.binding.target, .key = &.{ 0, 0 } } });
    _ = try admin.change(.{ .revoke_privileges = .{ .object = c.TableAuthority.reference(metadata.authorization), .grantee = reader_role, .privileges = c.KVAuthority.read } });
    try t.expectError(error.AccessDenied, call(&viewer, &output, .{ .get = .{ .object = work.binding.target, .key = &.{ 0, 0 } } }));
    _ = try call(&viewer, &output, .{ .observe = work.binding.target });
    var rename: K.Declaration = .{ .binding = binding, .namespace = metadata.namespace, .name = metadata.name, .action = .{ .rename = try .init("renamed_state") } };
    rename.binding.identity.operation = 641004;
    rename.binding.action = .rename;
    rename = try Client.prepareDeclaration(init.gpa, rename);
    try finish(&caller, &output, rename);
    const renamed = (try call(&caller, &output, .{ .lookup = .{ .namespace = 1, .name = "renamed_state" } })).lookup.?;
    var drop = rename;
    drop.binding.identity.operation = 641005;
    drop.binding.action = .drop;
    drop.binding.expected_definition = renamed.interpretation.interpretation;
    drop.name = renamed.name;
    drop.action = .drop;
    drop = try Client.prepareDeclaration(init.gpa, drop);
    try finish(&caller, &output, drop);
    try t.expectEqualDeep(original, (try call(&caller, &output, .{ .mutate = work })).operation.?);
    const after_drop = (try call(&caller, &output, .{ .get = .{ .object = work.binding.target, .key = &.{ 0, 0 }, .source = retained } })).value;
    try t.expectEqualSlices(u8, &payload, after_drop.value.?.value.atom.bytes);
    // Retained prefix scan and read_authority survive RENAME and DROP in unsigned byte order.
    {
        var cursor: ?[]const u8 = null;
        var seen: usize = 0;
        while (true) {
            const page = (try call(&caller, &output, .{ .scan = .{ .object = work.binding.target, .source = retained, .prefix = &.{0}, .after = cursor, .limits = .{ .rows = 3 } } })).page;
            for (page.entries) |entry| {
                const expected_key = [_]u8{ 0, @intCast(seen) };
                try t.expectEqualSlices(u8, &expected_key, entry.key);
                try t.expectEqualSlices(u8, &payload, entry.raw_value);
                seen += 1;
            }
            cursor = page.next orelse break;
        }
        try t.expectEqual(@as(usize, 8), seen);
        const empty_ff = (try call(&caller, &output, .{ .scan = .{ .object = work.binding.target, .source = retained, .prefix = &.{0xff}, .limits = .{ .rows = 4 } } })).page;
        try t.expectEqual(@as(usize, 0), empty_ff.entries.len);
        try t.expect(empty_ff.next == null);
        try t.expectError(error.Rejected, call(&caller, &output, .{ .scan = .{ .object = work.binding.target, .source = retained, .prefix = &.{0}, .after = &.{ 0, 99 }, .limits = .{ .rows = 4 } } }));
    }
    caller.context.beginClose();
    try t.expectError(error.ClientContextClosed, call(&caller, &output, .{ .mutate = work }));
    // Original outcome observation, read_authority and explicit cleanup retain control capacity
    // while closing, without permitting another data mutation.
    const auth_after_drop = (try call(&caller, &output, .{ .read_authority = work.binding.target })).read_authority;
    try t.expectEqual(metadata.authorization, auth_after_drop.table);
    try t.expectEqualDeep(original, (try call(&caller, &output, .{ .operation = work.binding })).operation.?);
    _ = try call(&caller, &output, .{ .release = .{ .object = work.binding.target, .source = retained } });
    try t.expect((try call(&caller, &output, .{ .pin_status = .{ .object = work.binding.target, .owner = retained.owner } })).pin_status.released);
}
