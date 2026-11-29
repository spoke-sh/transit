//! Direct catalog caller. A handle owns transports and immutable local work;
//! durable acceptance and recovery belong to the public catalog/data owners.
const std = @import("std");
const base = @import("Abi.zig");
const catalog = @import("transit_catalog");
const data = @import("transit_data_client");
const p = catalog.protocol;
const wire = catalog.client;
pub const Capture = @import("Capture.zig");
pub const Replay = @import("Replay.zig");
pub const Behavior = @import("Behavior.zig");
pub const bridge = catalog.DirectTableBridge;
pub const max_intent_bytes = catalog.DirectTableIntent.max_bytes;
const allocator = std.heap.page_allocator;
pub const Client = opaque {};
pub const Config = struct {
    definition: p.Growth.Definition,
    connection: catalog.DirectTableValues.Connection,
    timeout_ms: u32 = 5000,
    service_url: ?[]const u8 = null,
};
const Impl = struct {
    threaded: std.Io.Threaded,
    caller: data.Catalog,
    behavior: ?Behavior = null,
    replay: ?Replay = null,
    replay_sequence: u64 = 0,
    attempt: catalog.DirectTableClient.Attempt = .{},
    busy: std.atomic.Value(bool) = .init(false),

    fn directClient(self: *Impl, scratch: std.mem.Allocator) catalog.DirectTableClient {
        return .{ .allocator = scratch, .authority = &self.caller.authority, .service = &self.caller.service, .connection = self.caller.connection, .key = self.caller.key, .attempt = &self.attempt };
    }
};
fn cast(pointer: *Client) *Impl {
    return @ptrCast(@alignCast(pointer));
}
pub fn create(version: u32, url: [*]const u8, url_len: usize, seed: *const [32]u8, config: [*]const u8, config_len: usize, out: *?*Client) callconv(.c) base.Status {
    out.* = null;
    if (version != 1) return .incompatible_version;
    if (!data.Catalog.validEndpoint(url[0..url_len]) or config_len == 0 or config_len > 8192) return .invalid_argument;
    const parsed = p.Json.parseFromSlice(Config, allocator, config[0..config_len]) catch |err| return base.status(err);
    defer parsed.deinit();
    const options = parsed.value;
    if (options.definition != p.Growth.current_definition) return .incompatible_version;
    const connection = options.connection.native() catch return .invalid_argument;
    if (options.timeout_ms == 0 or options.timeout_ms > 60000) return .invalid_argument;
    const target = options.service_url orelse url[0..url_len];
    if (!data.Catalog.validEndpoint(target)) return .invalid_argument;
    const client = allocator.create(Impl) catch return .out_of_memory;
    client.* = .{ .threaded = .init(allocator, .{ .async_limit = .limited(2), .concurrent_limit = .limited(2) }), .caller = undefined };
    client.caller = data.Catalog.init(allocator, client.threaded.io(), .{
        .url = url[0..url_len],
        .service_url = target,
        .connection = connection,
        .timeout_ms = options.timeout_ms,
    }, seed.*) catch |err| {
        client.threaded.deinit();
        allocator.destroy(client);
        return base.status(err);
    };
    out.* = @ptrCast(client);
    return .ok;
}
pub fn destroy(pointer: ?*Client) callconv(.c) void {
    const client = cast(pointer orelse return);
    if (client.behavior) |*behavior| behavior.deinit();
    client.caller.deinit();
    client.threaded.deinit();
    allocator.destroy(client);
}
pub fn observe(pointer: *Client, observer: *wire.observability.telemetry.Runtime) void {
    cast(pointer).caller.observe(observer);
}
pub fn call(pointer: *Client, json: [*]const u8, len: usize, out: *?*base.Buffer) callconv(.c) base.Status {
    out.* = null;
    if (len == 0 or len > bridge.max_input_bytes) return invalidEnvelope(error.InvalidCatalogPrepared, out);
    const client = cast(pointer);
    if (client.busy.swap(true, .acquire)) return .busy;
    defer client.busy.store(false, .release);
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const action = bridge.parse(arena.allocator(), json[0..len]) catch |err| return invalidEnvelope(err, out);
    defer action.deinit();
    var results: std.heap.ArenaAllocator = .init(allocator);
    defer results.deinit();
    const outcome = client.caller.call(&results, action.value) catch return .busy;
    switch (outcome.value) {
        .failure => |failure| {
            base.output(.{ .err = @errorName(failure.cause), .protocol_error = failure.protocol_error, .diagnostic = failure.diagnostic }, out) catch {};
            if (outcome.mutationAttempted()) return .uncertain;
            return failureStatus(failure.cause, if (failure.diagnostic) |value| value.category else .internal);
        },
        .result => |result| {
            base.output(result, out) catch |err| return if (outcome.mutationAttempted()) .uncertain else base.status(err);
            return .ok;
        },
    }
}

/// The catalog handle owns this Station session above the direct data client.
/// Reset attempt evidence per host invocation, including on local refusal.
pub fn behaviorCall(pointer: *Client, json: [*]const u8, len: usize, out: *?*base.Buffer) callconv(.c) base.Status {
    return mutationCall(.behavior, pointer, json, len, out);
}
pub fn captureCall(pointer: *Client, json: [*]const u8, len: usize, out: *?*base.Buffer) callconv(.c) base.Status {
    return mutationCall(.capture, pointer, json, len, out);
}
fn mutationCall(comptime kind: enum { behavior, capture }, pointer: *Client, json: [*]const u8, len: usize, out: *?*base.Buffer) base.Status {
    const Action = if (kind == .capture) Capture.Action else Behavior.Action;
    out.* = null;
    if (len == 0 or len > Behavior.max_bytes) return base.failure(error.InvalidBehaviorRequest, out);
    const impl = cast(pointer);
    if (impl.busy.swap(true, .acquire)) return .busy;
    defer impl.busy.store(false, .release);
    impl.attempt = .{};
    impl.caller.authority.last_rejection = null;
    impl.caller.service.last_rejection = null;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const bytes = json[0..len];
    catalog.fuze.Types.Json.preflight(bytes, .{ .bytes = Behavior.max_bytes, .depth = 96, .tokens = 65536, .fields = 256 }) catch |err| return base.failure(err, out);
    const action = p.Json.parseFromSlice(Action, arena.allocator(), bytes) catch |err| return base.failure(err, out);
    defer action.deinit();
    const result = (if (kind == .capture)
        Capture.apply(&arena, impl.directClient(arena.allocator()), action.value)
    else
        runBehavior(impl, arena.allocator(), action.value)) catch |err| {
        base.output(.{ .err = @errorName(err), .protocol_error = impl.caller.service.last_rejection orelse impl.caller.authority.last_rejection }, out) catch {};
        if (impl.attempt.mutation != null) return .uncertain;
        return switch (err) {
            error.ActorScopeActive, error.BehaviorAlreadyBound => .busy,
            error.ActorScopeClosed, error.BehaviorNotBound, error.ActorNotInitialized => .not_ready,
            error.ActorScopeMismatch, error.ActorIdentityConflict => .conflict,
            error.IncompatibleDefinition => .incompatible_version,
            error.TurnCapacity => .budget_exceeded,
            else => base.status(err),
        };
    };
    base.output(result, out) catch |err| return if (impl.attempt.mutation != null) .uncertain else base.status(err);
    return .ok;
}

fn runBehavior(impl: *Impl, a: std.mem.Allocator, action: Behavior.Action) !Behavior.Result {
    if (action == .bind) {
        if (impl.behavior != null) return error.BehaviorAlreadyBound;
        impl.behavior = try Behavior.init(allocator, impl.directClient(allocator), action.bind);
        return .done;
    }
    const behavior = if (impl.behavior) |*bound| bound else return error.BehaviorNotBound;
    return behavior.apply(a, action);
}

/// Cursor and validator advance together only after the result is encoded.
pub fn replayCall(pointer: *Client, json: [*]const u8, len: usize, out: *?*base.Buffer) callconv(.c) base.Status {
    out.* = null;
    if (len == 0 or len > 16 * 1024) return base.failure(error.InvalidExchangeCursor, out);
    const impl = cast(pointer);
    if (impl.busy.swap(true, .acquire)) return .busy;
    defer impl.busy.store(false, .release);
    var scratch = std.heap.ArenaAllocator.init(allocator);
    defer scratch.deinit();
    const bytes = json[0..len];
    catalog.fuze.Types.Json.preflight(bytes, .{ .bytes = 16 * 1024, .depth = 32, .tokens = 2048, .fields = 64 }) catch |err| return base.failure(err, out);
    const action = p.Json.parseFromSlice(Replay.Action, scratch.allocator(), bytes) catch |err| return base.failure(err, out);
    defer action.deinit();
    const caller = &impl.caller;
    const reader: catalog.DirectTableClient = .{ .allocator = allocator, .authority = &caller.authority, .service = &caller.service, .connection = caller.connection, .key = caller.key };
    caller.service.last_rejection = null;
    caller.authority.last_rejection = null;
    runReplay(impl, &scratch, reader, action.value, out) catch |err| {
        base.output(.{ .err = @errorName(err), .protocol_error = caller.service.last_rejection orelse caller.authority.last_rejection }, out) catch {};
        return switch (err) {
            error.CatalogDenied, error.AccessDenied => .denied,
            error.ExchangeReplayActive => .busy,
            error.ExchangeStillOpen, error.ActorProgressUnresolved => .not_ready,
            error.InvalidExchangeCursor, error.ExchangeMemberConflict => .conflict,
            else => base.status(err),
        };
    };
    return .ok;
}
fn runReplay(impl: *Impl, scratch: *std.heap.ArenaAllocator, reader: catalog.DirectTableClient, action: Replay.Action, out: *?*base.Buffer) !void {
    switch (action) {
        .open => |request| {
            if (impl.replay != null) return error.ExchangeReplayActive;
            const scope = try std.math.add(u64, impl.replay_sequence, 1);
            const replay = try Replay.open(scratch, reader, scope, request);
            try base.output(try replay.opened(scratch.allocator()), out);
            impl.replay = replay;
            impl.replay_sequence = scope;
        },
        .next => |scope| {
            var replay = impl.replay orelse return error.InvalidExchangeCursor;
            try replay.requireScope(scope);
            const result = try replay.next(scratch, reader);
            try base.output(result, out);
            impl.replay = replay;
        },
        .close => |scope| {
            const replay = if (impl.replay) |*active| active else return error.InvalidExchangeCursor;
            try replay.requireScope(scope);
            try base.output(@as(Replay.Result, .closed), out);
            impl.replay = null;
        },
    }
}

fn failureStatus(cause: anyerror, category: p.Diagnostic.Category) base.Status {
    if (cause == error.OutOfMemory) return .out_of_memory;
    if (cause == error.IncompatibleDefinition) return .incompatible_version;
    return switch (category) {
        .access => .denied,
        .conflict => .conflict,
        .limit => .budget_exceeded,
        .unavailable => .unavailable,
        .lifecycle => .not_ready,
        .integrity, .internal => .invalid_response,
        else => .invalid_argument,
    };
}
pub fn invalidEnvelope(cause: anyerror, out: *?*base.Buffer) base.Status {
    const diagnostic = catalog.DirectTableDiagnostic.invalidEnvelope(cause) catch null;
    base.output(.{ .err = @errorName(cause), .diagnostic = diagnostic }, out) catch {};
    return if (cause == error.OutOfMemory) .out_of_memory else .invalid_argument;
}

test "direct catalog ABI rejects old configuration and owns local saved work" {
    const t = std.testing;
    const endpoint = "http://127.0.0.1:1";
    const seed: [32]u8 = @splat(10);
    var pointer: ?*Client = null;
    const old = "{}";
    try t.expectEqual(.invalid_argument, create(1, endpoint.ptr, endpoint.len, &seed, old.ptr, old.len, &pointer));
    try t.expect(pointer == null);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const connection: catalog.DirectTableProtocol.Connection = .{ .scope = .{ .realm = 46, .resource = 7, .catalog = std.math.maxInt(u64) }, .branch = 1, .audience = 3, .principal = 17, .role = null };
    const legacy = try p.Json.valueAlloc(alloc, .{ .definition = p.Growth.current_definition, .connection = .{ .scope = try catalog.DirectTableValues.Scope.foreign(alloc, connection.scope), .owner = 3, .principal = 17, .namespace = 1, .role = @as(?u64, null) } });
    try t.expectEqual(.invalid_argument, create(1, endpoint.ptr, endpoint.len, &seed, legacy.ptr, legacy.len, &pointer));
    try t.expect(pointer == null);
    const foreign = try p.Json.valueAlloc(alloc, .{ .definition = "0000000000000000000000000000000000000000000000000000000000000000", .connection = try catalog.DirectTableValues.Connection.foreign(alloc, connection) });
    try t.expectEqual(.invalid_argument, create(1, endpoint.ptr, endpoint.len, &seed, foreign.ptr, foreign.len, &pointer));
    try t.expect(pointer == null);
    const config = try p.Json.valueAlloc(alloc, Config{ .definition = p.Growth.current_definition, .connection = try catalog.DirectTableValues.Connection.foreign(alloc, connection), .timeout_ms = 100 });
    try t.expectEqual(.incompatible_version, create(2, endpoint.ptr, endpoint.len, &seed, config.ptr, config.len, &pointer));
    try t.expect(pointer == null);
    try t.expectEqual(.ok, create(1, endpoint.ptr, endpoint.len, &seed, config.ptr, config.len, &pointer));
    defer destroy(pointer);
    const binding: catalog.NameAssertion.Binding = .{ .definition = p.Growth.current_definition, .connection = connection, .operation = std.math.maxInt(u64), .namespace = 1, .name = try .init("absent"), .action = .drop_if_exists, .expected = null, .intent = @splat(9) };
    const recovery: bridge.Recovery = .{ .name_assertion = try catalog.DirectTableValues.NameAssertion.foreign(alloc, binding) };
    const load = try p.Json.valueAlloc(alloc, bridge.Action{ .load = .{ .name_assertion = recovery.name_assertion } });
    var loaded: ?*base.Buffer = null;
    try t.expectEqual(.ok, call(pointer.?, load.ptr, load.len, &loaded));
    defer base.Api.station_buffer_destroy(loaded);
    const decoded = try p.Json.parseFromSlice(bridge.Result, alloc, base.Api.station_buffer_data(loaded.?)[0..base.Api.station_buffer_size(loaded.?)]);
    try t.expectEqualStrings("18446744073709551615", decoded.value.loaded.binding.name_assertion.operation);
    const read = try p.Json.valueAlloc(alloc, bridge.Action{ .operation = .{ .reference = recovery, .command = .inspect, .steps = 1 } });
    var failed: ?*base.Buffer = null;
    try t.expectEqual(.unavailable, call(pointer.?, read.ptr, read.len, &failed));
    defer base.Api.station_buffer_destroy(failed);
    const detail = try p.Json.parseFromSlice(struct { err: []const u8, protocol_error: ?p.ErrorCode, diagnostic: p.Diagnostic }, alloc, base.Api.station_buffer_data(failed.?)[0..base.Api.station_buffer_size(failed.?)]);
    try t.expectEqual(.not_applicable, detail.value.diagnostic.outcome);
    try t.expectEqual(std.math.maxInt(u64), try detail.value.diagnostic.identity.?.id.value());
    const admit = try p.Json.valueAlloc(alloc, bridge.Action{ .admit = recovery });
    var no_dispatch: ?*base.Buffer = null;
    try t.expectEqual(.unavailable, call(pointer.?, admit.ptr, admit.len, &no_dispatch));
    defer base.Api.station_buffer_destroy(no_dispatch);
    const unavailable = try p.Json.parseFromSlice(struct { err: []const u8, protocol_error: ?p.ErrorCode, diagnostic: p.Diagnostic }, alloc, base.Api.station_buffer_data(no_dispatch.?)[0..base.Api.station_buffer_size(no_dispatch.?)]);
    try t.expectEqual(.not_submitted, unavailable.value.diagnostic.outcome);
    cast(pointer.?).busy.store(true, .release);
    var overlap: ?*base.Buffer = null;
    try t.expectEqual(.busy, call(pointer.?, load.ptr, load.len, &overlap));
    try t.expect(overlap == null);
    cast(pointer.?).busy.store(false, .release);
    const hostile = "{\"submit\":\"{}\"}";
    var rejected: ?*base.Buffer = null;
    try t.expectEqual(.invalid_argument, call(pointer.?, hostile.ptr, hostile.len, &rejected));
    defer base.Api.station_buffer_destroy(rejected);
    const capabilities = "{\"catalog\":{\"capabilities\":{}}}";
    var retained: ?*base.Buffer = null;
    try t.expectEqual(.ok, call(pointer.?, capabilities.ptr, capabilities.len, &retained));
    defer base.Api.station_buffer_destroy(retained);
    destroy(pointer);
    pointer = null;
    const after_close = try p.Json.parseFromSlice(bridge.Result, alloc, base.Api.station_buffer_data(retained.?)[0..base.Api.station_buffer_size(retained.?)]);
    defer after_close.deinit();
    try t.expectEqual(p.Growth.current_definition, after_close.value.catalog.capabilities.definition);
}
