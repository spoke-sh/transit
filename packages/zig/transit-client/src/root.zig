//! Native v1 protocol HTTP client. No storage or provider credentials.
const std = @import("std");
pub const ResourceReader = @import("ResourceReader.zig");
pub const BlockBatch = @import("BlockBatch.zig");
pub const SnapshotReader = @import("SnapshotReader.zig");
pub const WorkerHandoff = @import("WorkerHandoff.zig");
pub const AuthorizationClientWithTransport = @import("AuthorizationClient.zig").WithTransport;
pub const AuthorizationClient = AuthorizationClientWithTransport(Client);
pub const AuthorizationChange = @import("AuthorizationChange.zig");
pub const AuthorizationSet = @import("AuthorizationSet.zig");
pub const AuthorizationBridge = @import("AuthorizationBridge.zig");
pub const observability = @import("transit_observability");
const telemetry = observability.telemetry;
pub const SessionWithTransport = @import("Session.zig").WithTransport;
pub const Session = SessionWithTransport(Client);
pub const delivery = @import("delivery.zig");
pub const bootstrap = @import("bootstrap.zig");
pub const Application = @import("Application.zig");
pub const Value = protocol.Value;
pub const protocol = @import("transit_protocol");
const transit = protocol;
pub const max_body = protocol.max_body;
pub const Input = protocol.Growth.Input;
pub const Receipt = protocol.Receipt;

pub const WaitHint = @import("WaitHint.zig");

pub const LocalEndpoint = @import("LocalEndpoint.zig");
pub const Deadline = @import("Deadline.zig");
pub const Client = struct {
    /// A moving authority cut or publication CAS can be observed again. This
    /// classifies only; mutations must retain their exact pending identity/body.
    /// Expiry, fencing and conflicting retries are distinct terminal decisions.
    pub fn contended(self: *const Client, err: anyerror) bool {
        return err == error.Conflict and self.last_rejection == .Conflict;
    }
    /// A previously connected peer closed the exchange. A caller may repeat a
    /// read or reconcile its exact saved operation under current rights.
    pub fn connectionClosed(err: anyerror) bool {
        return err == error.HttpConnectionClosing or err == error.EndOfStream or err == error.ConnectionResetByPeer;
    }
    /// Temporary transport availability is not an authority decision. This
    /// classifies only; callers still retain exact uncertain mutation bytes.
    pub fn unavailable(err: anyerror) bool {
        return switch (err) {
            error.AuthorityTimeout,
            error.AuthorityUnavailable,
            error.AuthorityTransportDenied,
            error.NameServerFailure,
            error.ConnectionRefused,
            error.ConnectionTimedOut,
            error.NetworkUnreachable,
            error.HostUnreachable,
            error.ConnectionResetByPeer,
            error.HttpConnectionClosing,
            error.EndOfStream,
            error.ReadFailed,
            error.WriteFailed,
            => true,
            else => false,
        };
    }
    http: std.http.Client,
    response_memory: std.heap.ArenaAllocator.State = .init,
    url: []const u8,
    timeout_ms: u32 = 5000,
    /// Optional foreground cap; the host restores it before reusing this client.
    /// Each exchange also retains its configured per-call limit and joined timer.
    deadline: ?Deadline = null,
    last_exchange_ms: ?i64 = null,
    wait_hint: ?WaitHint = null,
    observer: ?*telemetry.Runtime = null,
    parent_context: ?telemetry.Context = null,
    call_context: ?telemetry.Context = null,
    last_status: ?std.http.Status = null,
    /// Last validated wire rejection; reset on every call. One caller per Client.
    last_rejection: ?protocol.ErrorCode = null,
    /// Explicit placement selected by the embedding host. Calls never fall
    /// back to HTTP after a local refusal or uncertain mutation.
    local: ?LocalEndpoint = null,

    /// A local owner reports the same public refusal as its HTTP adapter. This
    /// records no acceptance decision and never authorizes a mutation retry.
    pub fn reject(self: *Client, status: std.http.Status, code: protocol.ErrorCode) anyerror {
        self.last_status = status;
        self.last_rejection = code;
        return switch (status) {
            .forbidden => error.AccessDenied,
            .conflict => error.Conflict,
            .not_found => if (code == .NotFound) error.NotFound else error.AuthorityUnavailable,
            .bad_request, .unprocessable_entity => error.Rejected,
            else => error.AuthorityUnavailable,
        };
    }

    pub fn init(allocator: std.mem.Allocator, io: std.Io, url: []const u8) Client {
        return .{ .http = .{ .allocator = allocator, .io = io, .connection_pool = .{ .free_size = 1 } }, .url = std.mem.trimEnd(u8, url, "/") };
    }
    pub fn deinit(self: *Client) void {
        const response_memory = self.response_memory.promote(self.http.allocator);
        self.http.deinit();
        response_memory.deinit();
        self.response_memory = .init;
    }

    /// The caller owns deadlines and retry policy. Never follow redirects with
    /// signed requests; the configured endpoint is the trusted authority.
    pub fn call(self: *Client, comptime T: type, path: []const u8, signed: anytype) !T {
        self.last_status = null;
        self.last_rejection = null;
        var scratch = self.response_memory.promote(self.http.allocator);
        defer {
            _ = scratch.reset(.retain_capacity);
            self.response_memory = scratch.state;
        }
        const response = try scratch.allocator().create(ResponseSlot(T, false));
        response.present = false;
        try self.exchange(T, path, &signed, false, .{ .request_bytes = max_body, .response_bytes = max_body }, response);
        std.debug.assert(response.present);
        return response.payload;
    }
    pub const OwnedLimits = struct {
        request_bytes: u32 = 1024 * 1024,
        response_bytes: u32 = 1024 * 1024,
        pub fn validate(self: OwnedLimits) !void {
            if (self.request_bytes == 0 or self.response_bytes == 0 or self.request_bytes > 16 * 1024 * 1024 or self.response_bytes > 16 * 1024 * 1024) return error.InvalidHttpBudget;
        }
    };
    /// Domain responses can contain strings and sequences. The returned parsed
    /// arena owns all of them independently from transport buffers and Client.
    /// The caller must deinit it. A timeout drains and frees any raced response.
    pub fn callOwned(self: *Client, comptime T: type, path: []const u8, signed: anytype, limits: OwnedLimits) !std.json.Parsed(T) {
        var result: std.json.Parsed(T) = undefined;
        try self.callOwnedInto(T, path, &signed, limits, &result);
        return result;
    }
    pub fn callOwnedInto(self: *Client, comptime T: type, path: []const u8, signed: anytype, limits: OwnedLimits, out: *std.json.Parsed(T)) !void {
        self.last_status = null;
        self.last_rejection = null;
        try limits.validate();
        var scratch = self.response_memory.promote(self.http.allocator);
        defer {
            _ = scratch.reset(.retain_capacity);
            self.response_memory = scratch.state;
        }
        const response = try scratch.allocator().create(ResponseSlot(T, true));
        response.present = false;
        try self.exchange(T, path, signed, true, limits, response);
        std.debug.assert(response.present);
        out.* = response.payload;
    }
    fn ResponseType(comptime T: type, comptime owned: bool) type {
        return if (owned) std.json.Parsed(T) else T;
    }
    fn ResponseSlot(comptime T: type, comptime owned: bool) type {
        return struct {
            present: bool = false,
            payload: ResponseType(T, owned) = undefined,
        };
    }
    fn exchange(self: *Client, comptime T: type, path: []const u8, signed: anytype, comptime owned: bool, limits: OwnedLimits, response: *ResponseSlot(T, owned)) !void {
        const Signed = @typeInfo(@TypeOf(signed)).pointer.child;
        const command = if (@hasDecl(Signed, "transport")) signed.transport().operation else if (@hasField(Signed, "request")) @tagName(signed.request.command) else if (Signed == protocol.Growth.SignedQuery) @tagName(signed.query.kind) else "inspect";
        var observation = observability.begin(self.observer, .client_request, command, self.parent_context);
        observation.event.route = route: {
            inline for (.{ "/v1/command", "/v1/query", "/v1/blocks", "/table/v1" }) |known| if (std.mem.eql(u8, path, known)) break :route known;
            break :route "unmatched";
        };
        observation.event.method = "POST";
        const mutation = if (@hasDecl(Signed, "transport")) signed.transport().mutation else std.mem.eql(u8, path, "/v1/command");
        if (mutation) observation.event.protocol_outcome = .uncertain;
        defer observation.finish();
        self.call_context = observation.span.context;
        defer self.call_context = null;
        self.last_status = null;
        self.boundedCall(T, path, signed, owned, limits, response) catch |err| {
            observation.fail(err);
            if (self.last_status) |status| observation.event.status = @backingInt(status);
            if (self.last_rejection) |rejection| observation.event.error_type = @tagName(rejection);
            // Domain services can deny final disclosure after accepting work.
            // Their typed owner, not this HTTP exchange, determines the outcome.
            if (!@hasDecl(Signed, "transport") or !mutation) {
                if (err == error.AccessDenied or err == error.Rejected or err == error.Conflict) observation.event.protocol_outcome = .rejected;
            }
            return err;
        };
        if (self.last_status) |status| observation.event.status = @backingInt(status);
        observation.event.protocol_outcome = if (!mutation) .read else if (@hasDecl(Signed, "transport")) .none else .receipt;
        if (@hasField(Signed, "request")) {
            observation.event.realm = signed.request.realm;
            observation.event.sequence = signed.request.sequence;
            observation.event.pid = protocol.Growth.commandPid(signed.request.command);
        } else if (@hasField(Signed, "query")) {
            observation.event.realm = signed.query.realm;
            if (@hasField(@TypeOf(signed.query), "pid")) observation.event.pid = signed.query.pid;
        }
        if (T == Receipt) observation.event.position = (if (owned) response.payload.value else response.payload).position;
    }

    fn boundedCall(self: *Client, comptime T: type, path: []const u8, signed: anytype, comptime owned: bool, limits: OwnedLimits, response: *ResponseSlot(T, owned)) !void {
        self.last_rejection = null;
        const io = self.http.io;
        const budget = Deadline.init(io, self.timeout_ms, self.deadline);
        const deadline = budget.until;
        // Keep the bounded response in reusable heap storage owned by Client.
        // Repeated calls must not strand slots behind retained HTTP allocations
        // in a caller's fixed workspace when an idle connection is replaced.
        // Neither observation nor timeout frames copy the bulk response. Debug
        // builds must leave room for handlers on the foreign worker's 8 MiB stack.
        // Cancellation joins the producer before this slot is read or released.
        errdefer {
            if (owned and response.present) response.payload.deinit();
            response.present = false;
        }
        const Result = union(enum) { response: anyerror!void, timeout: anyerror!void };
        var results: [2]Result = undefined;
        var select: std.Io.Select(Result) = .init(io, &results);
        defer select.cancelDiscard();
        try concurrentBefore(&select, .timeout, timeout, .{ io, deadline }, deadline);
        const Task = struct {
            fn run(client: *Client, route: []const u8, command: @TypeOf(signed), until: std.Io.Clock.Timestamp, bounds: OwnedLimits, destination: *ResponseSlot(T, owned)) anyerror!void {
                if (until.durationFromNow(client.http.io).raw.nanoseconds <= 0) return error.AuthorityTimeout;
                try client.performInto(T, route, command, owned, bounds, .{ .until = until }, destination);
                try (Deadline{ .until = until }).check(client.http.io);
            }
        };
        // async permits inline execution, which would defeat the timeout when
        // no async worker is available. Admission waits for real concurrency;
        // the transport itself is invoked at most once, with the same deadline.
        try concurrentBefore(&select, .response, Task.run, .{ self, path, signed, deadline, limits, response }, deadline);
        switch (try select.await()) {
            .response => |result| try result,
            .timeout => return error.AuthorityTimeout,
        }
    }

    fn concurrentBefore(select: anytype, comptime field: anytype, function: anytype, args: std.meta.ArgsTuple(@TypeOf(function)), deadline: std.Io.Clock.Timestamp) !void {
        while (true) {
            const remaining = deadline.durationFromNow(select.io).raw.nanoseconds;
            if (remaining <= 0) return error.AuthorityTimeout;
            select.concurrent(field, function, args) catch |err| switch (err) {
                error.ConcurrencyUnavailable => {
                    // Threaded may publish group completion before decrementing
                    // its busy count. A sequential call can briefly exhaust a
                    // bounded pool while the previous workers are retiring.
                    // Retry only scheduling, yielding without growing the pool
                    // or extending the call's absolute deadline.
                    try select.io.sleep(.fromNanoseconds(@min(remaining, std.time.ns_per_ms)), .awake);
                    continue;
                },
            };
            return;
        }
    }

    fn timeout(io: std.Io, deadline: std.Io.Clock.Timestamp) anyerror!void {
        try deadline.wait(io);
    }

    fn performInto(self: *Client, comptime T: type, path: []const u8, signed: anytype, comptime owned: bool, limits: OwnedLimits, budget: Deadline, destination: *ResponseSlot(T, owned)) anyerror!void {
        if (self.local) |endpoint| if (endpoint.handles(path)) {
            return self.performLocal(endpoint, T, path, signed, owned, limits, budget, destination);
        };
        return self.performHttp(T, path, signed, owned, limits, destination);
    }

    noinline fn performLocal(self: *Client, endpoint: LocalEndpoint, comptime T: type, path: []const u8, signed: anytype, comptime owned: bool, limits: OwnedLimits, budget: Deadline, destination: *ResponseSlot(T, owned)) anyerror!void {
        const Signed = @typeInfo(@TypeOf(signed)).pointer.child;
        if (owned) {
            const control = if (@hasDecl(Signed, "transport")) signed.transport().control != null else false;
            const backing = if (endpoint.response_allocator) |select| select(endpoint.context, path, control, self.http.allocator) else self.http.allocator;
            const arena = try backing.create(std.heap.ArenaAllocator);
            errdefer backing.destroy(arena);
            arena.* = .init(backing);
            errdefer arena.deinit();
            // Bound materialized variable data without serializing it. The
            // budget lives only during dispatch; the retained arena frees
            // through its stable parent allocator after the call returns.
            var output: @import("transit_memory").Budget = .{ .parent = arena.allocator(), .limit = limits.response_bytes };
            endpoint.callInto(self, output.allocator(), T, path, signed, &destination.payload.value, budget) catch |err| {
                if (err == error.OutOfMemory and output.exhausted) return error.WriteFailed;
                return err;
            };
            try validateValue(T, &destination.payload.value, signed);
            destination.payload.arena = arena;
            destination.present = true;
            self.last_status = .ok;
            return;
        }
        try endpoint.callInto(self, self.http.allocator, T, path, signed, &destination.payload, budget);
        try validateValue(T, &destination.payload, signed);
        destination.present = true;
        self.last_status = .ok;
    }

    noinline fn performHttp(self: *Client, comptime T: type, path: []const u8, signed: anytype, comptime owned: bool, limits: OwnedLimits, destination: *ResponseSlot(T, owned)) anyerror!void {
        const Signed = @typeInfo(@TypeOf(signed)).pointer.child;
        // Free an already idle socket before allocating the outgoing body in a
        // bounded caller workspace. Serialization may itself exceed the idle interval.
        self.expireIdleConnection();
        const allocator = self.http.allocator;
        const url = try allocator.print("{s}{s}", .{ self.url, path });
        defer allocator.free(url);
        const encoded: struct { storage: []u8, length: usize } = if (owned) bounded: {
            var scratch: [256]u8 = undefined;
            var count: std.Io.Writer.Discarding = .init(&scratch);
            var counter: std.json.Stringify = .{ .writer = &count.writer };
            try protocol.Json.write(signed.*, &counter);
            if (count.fullCount() > limits.request_bytes) return error.HttpRequestBudget;
            const storage = try allocator.alloc(u8, @intCast(count.fullCount()));
            errdefer allocator.free(storage);
            var request_writer: std.Io.Writer = .fixed(storage);
            var encoder: std.json.Stringify = .{ .writer = &request_writer };
            protocol.Json.write(signed.*, &encoder) catch |err| return if (err == error.WriteFailed) error.HttpRequestBudget else err;
            break :bounded .{ .storage = storage, .length = request_writer.buffered().len };
        } else native: {
            const storage = try std.json.Stringify.valueAlloc(allocator, signed.*, .{});
            break :native .{ .storage = storage, .length = storage.len };
        };
        defer allocator.free(encoded.storage);
        const body = encoded.storage[0..encoded.length];
        var stack: [if (owned) 0 else max_body]u8 = undefined;
        var bounded_body: @import("BoundedBody.zig") = .{ .allocator = allocator, .limit = limits.response_bytes };
        defer bounded_body.deinit();
        var fixed: std.Io.Writer = .fixed(&stack);
        const writer = if (owned) &bounded_body.writer else &fixed;
        const parent_header = if (self.call_context) |context| context.header() else @as([55]u8, @splat(0));
        var headers: [3]std.http.Header = undefined;
        var header_count: usize = 0;
        if (self.call_context != null) {
            headers[header_count] = .{ .name = "traceparent", .value = &parent_header };
            header_count += 1;
        }
        const control: ?[]const u8 = if (@hasDecl(Signed, "transport")) signed.transport().control else if (Signed == protocol.Growth.SignedQuery) switch (signed.query.kind) {
            .close_snapshot => "snapshot",
            .snapshot_read => |read| if (read.finish) "snapshot" else null,
            else => null,
        } else null;
        if (control) |hint| {
            headers[header_count] = .{ .name = "x-transit-control", .value = hint };
            header_count += 1;
        }
        var wait_buffer: [32]u8 = undefined;
        const request_wait: ?WaitHint = if (@hasDecl(Signed, "transport") and @hasField(@TypeOf(signed.transport()), "wait")) signed.transport().wait else null;
        if (request_wait orelse self.wait_hint) |hint| {
            headers[header_count] = .{ .name = "x-transit-wait", .value = try hint.format(&wait_buffer) };
            header_count += 1;
        }
        self.beginExchange();
        const response = @import("HttpPost.zig").send(&self.http, .{
            .url = url,
            .body = body,
            .headers = headers[0..header_count],
            .keep_alive = true,
            .output = writer,
        }) catch |err| switch (err) {
            // The pinned socket API uses AccessDenied for a local firewall or
            // OS refusal. Reserve AccessDenied below for a validated authority
            // response; transport failure cannot establish command rejection.
            error.AccessDenied => return error.AuthorityTransportDenied,
            error.WriteFailed => return if (bounded_body.allocation_failed) error.OutOfMemory else err,
            else => return err,
        };
        self.last_status = response.status;
        const raw_status = if (@hasDecl(Signed, "transport") and @hasField(@TypeOf(signed.transport()), "raw_status")) signed.transport().raw_status else false;
        if (raw_status) {
            if (!owned or T != std.json.Value) @compileError("Raw domain responses require owned JSON");
            destination.payload = try protocol.Json.parseFromSliceOwned(T, allocator, writer.buffered());
            destination.present = true;
            return;
        }
        if (response.status != .ok) {
            var failure = std.json.parseFromSlice(protocol.ErrorResponse, allocator, writer.buffered(), .{}) catch |err| {
                if (err == error.OutOfMemory) return err;
                // An intermediary can report availability without a native
                // error envelope. This establishes no rejection or receipt;
                // callers must retain the original uncertain mutation bytes.
                return switch (response.status) {
                    .bad_gateway, .service_unavailable, .gateway_timeout => error.AuthorityUnavailable,
                    else => error.InvalidAuthorityResponse,
                };
            };
            defer failure.deinit();
            self.last_rejection = failure.value.err;
        }
        switch (response.status) {
            .ok => {},
            .forbidden => return error.AccessDenied,
            .conflict => return error.Conflict,
            .not_found => return if (self.last_rejection == .NotFound) error.NotFound else error.AuthorityUnavailable,
            .bad_request, .unprocessable_entity => return error.Rejected,
            else => return error.AuthorityUnavailable,
        }
        var parsed = (if (owned) protocol.Json.parseFromSliceOwned(T, allocator, writer.buffered()) else std.json.parseFromSlice(T, allocator, writer.buffered(), .{})) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return error.InvalidAuthorityResponse,
        };
        errdefer parsed.deinit();
        try validateValue(T, &parsed.value, signed);
        if (owned) {
            destination.payload = parsed;
            destination.present = true;
            return;
        }
        defer parsed.deinit();
        destination.payload = parsed.value;
        destination.present = true;
    }
    noinline fn validateValue(comptime T: type, value: *const T, signed: anytype) !void {
        if (T == Receipt) if (value.position == 0 or value.position > protocol.max_counter) return error.InvalidAuthorityResponse;
        if (T == protocol.Growth.Response) protocol.Growth.validateResponse(value.*, signed.query) catch return error.InvalidAuthorityResponse;
        if (T == protocol.Growth.BlockRead.Response) protocol.Growth.BlockRead.verify(value, signed.query) catch return error.InvalidAuthorityResponse;
    }

    /// Age a pooled connection immediately before transmission. Response
    /// transfer/parsing and scheduling delays must not renew a server-idle socket.
    /// One borrower per Client; this never retries a transport attempt.
    pub fn beginExchange(self: *Client) void {
        self.expireIdleConnection();
        self.last_exchange_ms = std.Io.Clock.awake.now(self.http.io).toMilliseconds();
    }

    /// Retire old sockets BEFORE sending. A transport failure still has unknown
    /// outcome and requires reconciliation of the original signed command.
    pub fn expireIdleConnection(self: *Client) void {
        const now = std.Io.Clock.awake.now(self.http.io).toMilliseconds();
        if (self.last_exchange_ms) |last| if (now - last >= 200) {
            self.http.connection_pool.deinit(self.http.io);
            self.http.connection_pool = .{ .free_size = 1 };
        };
    }

    /// Validate and submit the exact frozen native command.
    pub fn submit(self: *Client, signed: protocol.Growth.SignedRequest) !Receipt {
        try protocol.Growth.validate(signed.request);
        return self.call(Receipt, "/v1/command", signed);
    }
    pub fn submitWithBlocks(self: *Client, signed: protocol.Growth.SignedRequest, body: *const protocol.Blocks.Body) !Receipt {
        try protocol.Growth.validate(signed.request);
        try protocol.Blocks.verify(protocol.Growth.blockMutations(signed.request.command), body);
        return self.call(Receipt, "/v1/command", protocol.Growth.CommandEnvelope{ .request = signed.request, .signature = signed.signature, .blocks = body.* });
    }
    /// Wait for an authority-position hint, then perform a fresh authorized
    /// read. Lost/coalesced wakeups and another node's commits are covered by
    /// the bounded timeout. This is neither a change log nor an execution grant.
    pub fn waitForChange(self: *Client, selector: protocol.Growth.Query, key: protocol.Ed25519.KeyPair, hint: WaitHint) !protocol.Growth.Response {
        try hint.validate();
        if (!WaitHint.allows(selector)) return error.InvalidWaitHint;
        self.wait_hint = hint;
        defer self.wait_hint = null;
        return self.query(selector, key);
    }
    pub fn queryBlocks(self: *Client, selector: protocol.Growth.Query, key: protocol.Ed25519.KeyPair) !protocol.Growth.BlockRead.Response {
        return self.call(protocol.Growth.BlockRead.Response, "/v1/blocks", try protocol.Growth.signQuery(selector, key));
    }
    pub fn query(self: *Client, selector: protocol.Growth.Query, key: protocol.Ed25519.KeyPair) !protocol.Growth.Response {
        return self.querySigned(try protocol.Growth.signQuery(selector, key));
    }
    /// Forward the original caller's signed read. The authority checks its
    /// signature and current rights on every invocation, including repeats.
    pub fn querySigned(self: *Client, signed: protocol.Growth.SignedQuery) !protocol.Growth.Response {
        return self.call(protocol.Growth.Response, "/v1/query", signed);
    }
    /// No automatic creation retry: after uncertainty, retain the declaration
    /// and issue a separately signed verify request for that same payload.
    pub fn payload(self: *Client, request: *const protocol.NativePayload.Request) !protocol.NativePayload.Response {
        try request.validate();
        const response = try self.call(protocol.NativePayload.Response, "/v1/payload", request.*);
        try response.validate(request);
        return response;
    }
};

/// Private seeds are read from an explicitly supplied file, never argv or logs.
pub fn readKey(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !transit.Ed25519.KeyPair {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(256));
    defer {
        std.crypto.secureZero(u8, bytes);
        allocator.free(bytes);
    }
    var seed: [32]u8 = undefined;
    defer std.crypto.secureZero(u8, &seed);
    const hex = std.mem.trim(u8, bytes, " \r\n\t");
    if (hex.len != 64) return error.InvalidSeed;
    _ = try std.fmt.hexToBytes(&seed, hex);
    return transit.Ed25519.KeyPair.generateDeterministic(seed);
}

fn largestFields(comptime T: type) T {
    if (T == protocol.Storage.Path) {
        // Exercise the longest valid owned path, including maximum JSON escaping.
        // A saturated u16 length does not describe a valid 4096-byte Path.
        var bytes: [4096]u8 = @splat(1);
        bytes[0] = '/';
        return protocol.Storage.Path.init(&bytes) catch unreachable;
    }
    if (T == protocol.Value) return protocol.Value.init(&(@as([protocol.Value.max_bytes]u8, @splat(255)))) catch unreachable;
    if (T == protocol.Storage.Path) {
        // Absolute, non-NUL UTF-8 at the owned path limit. Each remaining byte
        // needs a six-byte JSON escape, unlike the invalid reflected u16 length
        // and 0xff bytes that a generic integer/array maximum would produce.
        var value: T = .{ .len = 0 };
        @memset(&value.bytes, 1);
        value.bytes[0] = '/';
        value.len = @intCast(value.bytes.len);
        return value;
    }
    return switch (@typeInfo(T)) {
        .int => |info| if (info.signedness == .signed) std.math.minInt(T) else std.math.maxInt(T),
        .bool => false,
        .void => {},
        .@"union" => |info| blk: {
            var largest: T = undefined;
            var length: usize = 0;
            inline for (info.field_names, info.field_types) |name, Field| {
                const candidate: T = @unionInit(T, name, largestFields(Field));
                const bytes = std.json.Stringify.valueAlloc(std.testing.allocator, candidate, .{}) catch unreachable;
                defer std.testing.allocator.free(bytes);
                if (bytes.len > length) {
                    largest = candidate;
                    length = bytes.len;
                }
            }
            break :blk largest;
        },
        .optional => |info| largestFields(info.child),
        .array => |info| @splat(largestFields(info.child)),
        .@"struct" => |info| blk: {
            var value: T = undefined;
            inline for (info.field_names, info.field_types) |name, Field| @field(value, name) = largestFields(Field);
            break :blk value;
        },
        .@"enum" => |info| blk: {
            comptime var longest: usize = 0;
            inline for (info.field_names, 0..) |name, index| {
                if (comptime name.len > info.field_names[longest].len) longest = index;
            }
            break :blk @fromBackingInt(@intCast(info.field_values[longest]));
        },
        else => @compileError("Extend the wire-bound fixture for this type"),
    };
}

test "local request encoding cannot renew an idle HTTP connection" {
    var client = Client.init(std.testing.allocator, std.testing.io, "http://127.0.0.1:1");
    defer client.deinit();
    const prior = std.Io.Clock.awake.now(std.testing.io).toMilliseconds() - 500;
    client.last_exchange_ms = prior;
    const Payload = struct { body: []const u8 };
    const Reply = struct { accepted: bool };
    try std.testing.expectError(error.HttpRequestBudget, client.callOwned(Reply, "/v1/query", Payload{ .body = "oversized" }, .{ .request_bytes = 1 }));
    try std.testing.expectEqual(prior, client.last_exchange_ms.?);
}

test "contention classification preserves fences and exact retry conflicts" {
    var client: Client = undefined;
    client.last_rejection = .Conflict;
    try std.testing.expect(client.contended(error.Conflict));
    try std.testing.expect(!client.contended(error.AuthorityUnavailable));
    inline for (.{ protocol.ErrorCode.QueryExpired, .ConflictingRetry, .StaleAuthorizationCredential, .StaleStateResource, .AccessDenied }) |code| {
        client.last_rejection = code;
        try std.testing.expect(!client.contended(error.Conflict));
    }
    client.last_rejection = null;
    try std.testing.expect(!client.contended(error.Conflict));
}

test "a full metadata view fits the bounded HTTP response" {
    // All optional metadata is present, all slots filled, every enum uses its
    // longest tag and integers use their widest decimal form (even wider than
    // legal protocol counters). Owned path text uses its largest valid escaped
    // representation. Leave slack for shorter optional scalars/nulls.
    const value = largestFields(protocol.Growth.Response);
    const bytes = try std.json.Stringify.valueAlloc(std.testing.allocator, value, .{});
    defer std.testing.allocator.free(bytes);
    try std.testing.expect(bytes.len + 1024 <= max_body);
}

test {
    _ = bootstrap;
    _ = @import("AuthorizationClient.zig");
    _ = AuthorizationChange;
    _ = AuthorizationSet;
    _ = AuthorizationBridge;
    _ = WaitHint;
    _ = BlockBatch;
    _ = @import("ConcurrencyTests.zig");
    _ = @import("OwnedHttpTests.zig");
    _ = SnapshotReader;
    _ = Session;
    _ = Application;
}
