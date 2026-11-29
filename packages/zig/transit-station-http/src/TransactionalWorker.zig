//! Finite transactional HTTP execution. Ordinary signed clients own all state.
//! Only the activation granted a fresh native attempt enters the HTTP transport.
const std = @import("std");
pub const http = @import("transit_station_http");
pub const Capture = @import("exchange_transaction_internal");
const c = Capture.catalog;
const p = c.protocol;
pub const Binding = struct {
    connection: c.DirectTableProtocol.Connection,
    directory: Capture.Directory,
    source: [32]u8,
    endpoint_revision: u64,
    endpoint: http.Transport.Endpoint,
    scope: http.Service.Scope,
    credentials: []const http.Credentials.Grant = &.{},
    files: []const http.Credentials.File = &.{},

    fn route(self: Binding) Route {
        return .{ .endpoint = self.endpoint, .revision = self.endpoint_revision, .scope = self.scope, .credentials = self.credentials };
    }

    pub fn validate(self: Binding) !void {
        try self.connection.validate();
        try self.directory.control.validate();
        try self.directory.outbox.validate();
        try self.connection.object(self.directory.control.object);
        try self.connection.object(self.directory.outbox.interpretation.object);
        try self.route().validate();
        try http.Credentials.validateFiles(self.credentials, self.files);
    }
};
/// Actor-scoped service registration. The native Queue selection supplies the
/// source for each finite activation.
pub const OutboxBinding = struct {
    actor: @FieldType(Capture.Outbox, "actor"),
    route: Route,
    files: []const http.Credentials.File = &.{},

    pub fn binding(self: OutboxBinding, source: [32]u8) Binding {
        return .{ .connection = self.actor.connection, .directory = .{ .control = self.actor.control, .outbox = self.actor.outbox }, .source = source, .endpoint_revision = self.route.revision, .endpoint = self.route.endpoint, .scope = self.route.scope, .credentials = self.route.credentials, .files = self.files };
    }

    pub fn validate(self: OutboxBinding) !void {
        try self.actor.validate();
        try self.route.validate();
        try http.Credentials.validateFiles(self.route.credentials, self.files);
    }
};
pub const Config = struct { definition: p.Growth.Definition, url: []const u8, seed_file: []const u8, binding: Binding };

fn loadTrust(allocator: std.mem.Allocator, io: std.Io, endpoint: http.Transport.Endpoint) !http.Transport.Trust {
    if (!endpoint.tls) return .{};
    return http.Transport.Trust.load(allocator, io, endpoint.ca_file orelse return error.HttpExplicitTrustRequired);
}
pub fn endpointDigest(allocator: std.mem.Allocator, io: std.Io, endpoint: http.Transport.Endpoint, revision: u64) ![32]u8 {
    var bundle = try loadTrust(allocator, io, endpoint);
    defer bundle.deinit(allocator);
    return digestWithTrust(endpoint, revision, &bundle);
}
fn digestWithTrust(endpoint: http.Transport.Endpoint, revision: u64, bundle: *const http.Transport.Trust) ![32]u8 {
    return endpointCommitment(endpoint, revision, if (endpoint.tls) bundle.digest() else null);
}
fn endpointCommitment(endpoint: http.Transport.Endpoint, revision: u64, trust: ?[32]u8) ![32]u8 {
    try endpoint.validate();
    if (endpoint.tls != (trust != null)) return error.InvalidHttpEndpoint;
    return p.Json.hashBounded("transit.station.http.transactional.endpoint.v1", .{
        .revision = revision,
        .host = endpoint.host,
        .address = endpoint.address,
        .port = endpoint.port,
        .tls = endpoint.tls,
        .trust = trust,
        .timeout_ms = endpoint.timeout_ms,
        .request_bytes = endpoint.request_bytes,
        .response_bytes = endpoint.response_bytes,
        .response_headers = endpoint.response_headers,
    }, http.Request.maximum_head_bytes);
}
pub fn policyDigest(scope: http.Service.Scope, credentials: []const http.Credentials.Grant) ![32]u8 {
    if (credentials.len == 0) return p.Json.hashBounded("transit.station.http.transactional.scope.v1", scope, http.Request.maximum_head_bytes);
    try http.Credentials.validateGrants(credentials, null);
    return p.Json.hashBounded("transit.station.http.transactional.credential-scope.v1", .{ scope, credentials }, http.Request.maximum_head_bytes);
}
const Exchange = struct {
    capture: Capture,
    client: c.DirectTableClient,
    arena: std.heap.ArenaAllocator,
    ordinal: u32,
    attempt: u64,
    completion: ?http.Completion = null,
    failure: ?http.exchange.Failure = null,

    fn record(raw: *anyopaque, kind: http.Kind, bytes: []const u8) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        self.append(kind, bytes) catch |err| {
            if (self.failure == null) self.failure = http.exchange.Failure.failed(.capture_failure, err);
            return err;
        };
    }
    fn append(self: *@This(), kind: http.Kind, bytes: []const u8) !void {
        _ = self.arena.reset(.retain_capacity);
        if (self.completion != null) return error.InvalidHttpFraming;
        const completion = if (kind == .completion) try http.exchange.codec.decode(http.Completion, try p.Value.init(bytes)) else null;
        try self.capture.stage(&self.arena, self.client, self.ordinal, @backingInt(kind), bytes);
        try self.capture.publishMember(&self.arena, self.client);
        self.ordinal += 1;
        self.completion = completion;
    }
    fn check(raw: *anyopaque) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        _ = self.arena.reset(.retain_capacity);
        try self.capture.checkSend(&self.arena, self.client, self.attempt);
    }
};
pub const Route = struct {
    endpoint: http.Transport.Endpoint,
    revision: u64,
    scope: http.Service.Scope,
    credentials: []const http.Credentials.Grant = &.{},

    pub fn validate(self: Route) !void {
        try self.endpoint.validate();
        try http.Credentials.validateGrants(self.credentials, null);
        if (self.credentials.len != 0 and !self.endpoint.tls) return error.HttpCredentialRequiresTls;
        if (self.revision == 0 or self.scope.target.len == 0 or self.scope.target[0] != '/' or self.scope.headers.len > http.Request.maximum_headers or
            self.endpoint.request_bytes > http.RequestRecord.maximum_body_bytes or self.endpoint.tls != (self.endpoint.ca_file != null))
            return error.InvalidHttpEndpoint;
    }
};

fn render(route: Route, req: http.Request, head_buffer: []u8) ![]const u8 {
    if (req.body_bytes > route.endpoint.request_bytes or req.body_bytes > http.RequestRecord.maximum_body_bytes) return error.HttpRequestTooLarge;
    try http.Credentials.validateRequest(route.credentials, route.endpoint.tls, req, null);
    const rendered = try req.render(route.endpoint.host, route.endpoint.port, head_buffer, null, true);
    try http.Service.validateRequest(route.scope, req, rendered);
    return rendered;
}

/// Prepare one immutable request member per invocation. The application retains
/// its input until the actor freezes the returned request in its transaction.
pub fn prepareMember(arena: *std.heap.ArenaAllocator, io: std.Io, client: c.DirectTableClient, capture: Capture, route: Route, req: http.Request, body: []const u8, ordinal: u32) !bool {
    var anchors = try loadTrust(arena.allocator(), io, route.endpoint);
    defer anchors.deinit(arena.allocator());
    return prepareDeclaredMember(arena, client, capture, route, if (route.endpoint.tls) anchors.digest() else null, req, body, ordinal);
}

/// A caller may prepare from the deployment's trust digest. The sending worker
/// independently matches its installed trust anchors before network access.
pub fn prepareDeclaredMember(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, capture: Capture, route: Route, trust: ?[32]u8, req: http.Request, body: []const u8, ordinal: u32) !bool {
    try capture.validate();
    if (route.revision == 0 or req.body_bytes != body.len or capture.protocol != http.protocol_format or
        !std.meta.eql(capture.endpoint, try endpointCommitment(route.endpoint, route.revision, trust)) or
        !std.meta.eql(capture.policy, try policyDigest(route.scope, route.credentials))) return error.InvalidHttpRequest;
    var head_buffer: [http.Request.maximum_head_bytes]u8 = undefined;
    const rendered = try render(route, req, &head_buffer);
    const template = try p.Json.valueAllocBounded(arena.allocator(), req, http.Request.maximum_head_bytes);
    const width = capture.limits.segment_bytes;
    const bodies = @max(1, std.math.divCeil(usize, body.len, width) catch unreachable);
    if (rendered.len > width or template.len > width or bodies + 2 > capture.limits.segments or
        rendered.len + template.len + body.len > capture.limits.capture_bytes or ordinal >= bodies + 2) return error.InvalidHttpRequest;
    try capture.create(arena, client);
    const kind: http.Kind, const bytes: []const u8 = switch (ordinal) {
        0 => .{ .request_template, template },
        1 => .{ .request_head, rendered },
        else => blk: {
            const start = (ordinal - 2) * width;
            break :blk .{ .request_body, body[start..][0..@min(width, body.len - start)] };
        },
    };
    try capture.stage(arena, client, ordinal, @backingInt(kind), bytes);
    try capture.publishMember(arena, client);
    return ordinal + 1 == bodies + 2;
}

const Request = struct { template: http.Request, body: []const u8 };
fn readRequest(allocator: std.mem.Allocator, capture: Capture, client: c.DirectTableClient, binding: Binding) !Request {
    var scratch: std.heap.ArenaAllocator = .init(allocator);
    defer scratch.deinit();
    var cursor = try capture.openRequest(&scratch, client);
    var template: ?http.Request = null;
    var body: []u8 = &.{};
    var count: usize = 0;
    var head_seen = false;
    var head_buffer: [http.Request.maximum_head_bytes]u8 = undefined;
    var expected_head: []const u8 = &.{};
    while (true) {
        _ = scratch.reset(.retain_capacity);
        const page = try (try capture.buffer(&scratch, client, cursor)).disclose(capture, &scratch, client, &cursor);
        if (page == .end) break;
        const member = page.member;
        const kind = std.enums.fromInt(http.Kind, member.evidence.kind) orelse return error.InvalidHttpFraming;
        switch (kind) {
            .request_template => {
                if (member.evidence.ordinal != 0 or member.bytes.len > http.Request.maximum_head_bytes) return error.InvalidHttpRequest;
                const req = (try p.Json.parseFromSliceOwned(http.Request, allocator, member.bytes)).value;
                expected_head = try render(binding.route(), req, &head_buffer);
                body = try allocator.alloc(u8, @intCast(req.body_bytes));
                template = req;
            },
            .request_head => {
                if (member.evidence.ordinal != 1 or template == null or !std.mem.eql(u8, member.bytes, expected_head)) return error.InvalidHttpRequest;
                head_seen = true;
            },
            .request_body => {
                if (!head_seen or member.bytes.len > body.len - count) return error.InvalidHttpRequest;
                @memcpy(body[count..][0..member.bytes.len], member.bytes);
                count += member.bytes.len;
            },
            else => return error.InvalidHttpFraming,
        }
    }
    if (!head_seen or count != body.len) return error.InvalidHttpRequest;
    return .{ .template = template orelse return error.InvalidHttpRequest, .body = body };
}

pub fn checked(arena: *std.heap.ArenaAllocator, io: std.Io, client: c.DirectTableClient, binding: Binding) !Capture {
    try binding.validate();
    if (!std.meta.eql(client.connection, binding.connection)) return error.InvalidHttpEndpoint;
    const capture = try Capture.discover(arena, client, binding.directory, binding.source);
    if (capture.writer != client.connection.principal or capture.protocol != http.protocol_format or
        !std.meta.eql(try policyDigest(binding.scope, binding.credentials), capture.policy)) return error.HttpEndpointChanged;
    try capture.checkExecutor(arena, client);
    const progress = try capture.inspect(arena, client);
    if (progress.phase == .ready and !try capture.dispatchReserved(arena, client) and
        !std.meta.eql(try endpointDigest(arena.allocator(), io, binding.endpoint, binding.endpoint_revision), capture.endpoint))
        return error.HttpEndpointChanged;
    return capture;
}

/// One finite activation, including recovery after remote receipt. Durable
/// settlement and notification can be repeated by the installation supervisor.
pub fn advance(gpa: std.mem.Allocator, io: std.Io, client: c.DirectTableClient, binding: Binding) !Capture.Disposition {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const capture = try checked(&arena, io, client, binding);
    const status = try capture.inspect(&arena, client);
    if (status.disposition) |settled| {
        if (status.caller_held) _ = try capture.notifyCaller(&arena, client);
        return settled;
    }
    if (status.pending) try capture.publishMember(&arena, client);
    if (status.phase == .ready and try capture.dispatchReserved(&arena, client)) {
        if (try capture.authorize(&arena, client) != null) return error.InvalidExchangeAttempt;
    } else if (status.phase == .ready) {
        const req = try readRequest(arena.allocator(), capture, client, binding);
        var trust = try loadTrust(gpa, io, binding.endpoint);
        defer trust.deinit(gpa);
        if (!std.meta.eql(capture.endpoint, try digestWithTrust(binding.endpoint, binding.endpoint_revision, &trust))) return error.HttpEndpointChanged;
        if (try capture.authorize(&arena, client)) |attempt| {
            var work: Exchange = .{ .arena = .init(gpa), .attempt = attempt, .capture = capture, .client = client, .ordinal = status.coverage.members };
            defer work.arena.deinit();
            var body: std.Io.Reader = .fixed(req.body);
            var secrets: http.Credentials.Resolver = .{ .io = io, .gpa = gpa, .files = binding.files };
            defer secrets.deinit();
            const result = http.Transport.execute(gpa, io, binding.endpoint, req.template, &body, .{ .context = &secrets, .resolve = http.Credentials.Resolver.resolve }, .{ .context = &work, .segment = Exchange.record }, .{ .context = &work, .check = Exchange.check, .trust = if (binding.endpoint.tls) &trust.bundle else null });
            if (result) |response| {
                const terminal = work.completion orelse return error.InvalidHttpFraming;
                if (terminal.status != response.status or terminal.response_bytes != response.bytes or terminal.request_bytes != req.body.len) return error.InvalidHttpFraming;
                try capture.seal(&arena, client, .{ .ordinal = work.ordinal - 1, .kind = @backingInt(http.Kind.completion), .code = response.status });
            } else |err| {
                try capture.fail(&arena, client, work.failure orelse http.exchange.Failure.failed(.transport_failure, err));
                // Only bytes already staged by the transport can be resumed.
                // The failed transport will never be invoked again for this ID.
                try capture.publishMember(&arena, client);
            }
        }
    }
    const disposition = try capture.settle(&arena, client);
    _ = try capture.notifyCaller(&arena, client);
    return disposition;
}

pub fn run(init: std.process.Init, path: []const u8) !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, path, init.arena.allocator(), .limited(65536));
    const config = (try p.Json.parseFromSliceOwned(Config, init.arena.allocator(), bytes)).value;
    if (config.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    try config.binding.validate();
    var authority = c.client.Client.init(init.gpa, init.io, config.url);
    defer authority.deinit();
    var data = c.client.Client.init(init.gpa, init.io, config.url);
    defer data.deinit();
    var key = try c.client.readKey(init.gpa, init.io, config.seed_file);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&key));
    const client: c.DirectTableClient = .{ .authority = &authority, .service = &data, .connection = config.binding.connection, .allocator = init.gpa, .key = key };
    _ = try advance(init.gpa, init.io, client, config.binding);
}
