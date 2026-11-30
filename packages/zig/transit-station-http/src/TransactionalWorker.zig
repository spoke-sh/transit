//! Finite transactional HTTP execution. Ordinary signed clients own all state.
//! Only the activation granted a fresh native attempt enters the HTTP transport.
const std = @import("std");
pub const http = @import("transit_station_http");
pub const Capture = @import("transit_exchange_capture");
pub const Transcript = Capture.Transcript(struct {
    pub const format = http.protocol_format;
    pub const Kind = http.Kind;
    pub const Completion = http.Completion;
    pub const Validator = http.Replay.Validator;

    pub fn init(terminal: Capture.Terminal, policy: Capture.ReplayPolicy) !Validator {
        if (terminal.kind != @backingInt(Kind.completion)) return error.InvalidHttpCapture;
        return .{ .terminal_status = terminal.code, .policy = if (policy == .captured) .captured else .require_unredacted };
    }

    pub fn push(validator: *Validator, number: u32, bytes: []const u8) !Kind {
        const kind = std.enums.fromInt(Kind, number) orelse return error.InvalidHttpCapture;
        try validator.push(kind, bytes);
        return kind;
    }
});
const c = Capture.catalog;
const p = c.protocol;
pub const Followups = struct {
    retry: ?http.Policy.Retry = null,
    redirect: ?http.Policy.Reference = null,
    reconcile: ?http.Policy.Action = null,
    cancel: ?http.Policy.Action = null,
};
pub const Binding = struct {
    connection: c.DirectTableProtocol.Connection,
    directory: Capture.Directory,
    source: [32]u8,
    endpoint_revision: u64,
    endpoint: http.Transport.Endpoint,
    scope: http.Service.Scope,
    credentials: []const http.Credentials.Grant = &.{},
    followups: Followups = .{},
    files: []const http.Credentials.File = &.{},

    fn route(self: Binding) Route {
        return .{ .endpoint = self.endpoint, .revision = self.endpoint_revision, .scope = self.scope, .credentials = self.credentials, .followups = self.followups };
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
    // Each target and method is explicitly granted by this registration.
    additional_routes: []const Route = &.{},

    fn forRoute(self: OutboxBinding, source: [32]u8, chosen: Route) Binding {
        return .{ .connection = self.actor.connection, .directory = .{ .control = self.actor.control, .outbox = self.actor.outbox }, .source = source, .endpoint_revision = chosen.revision, .endpoint = chosen.endpoint, .scope = chosen.scope, .credentials = chosen.credentials, .followups = chosen.followups, .files = self.files };
    }

    pub fn select(self: OutboxBinding, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, source: [32]u8) !Binding {
        const first = self.forRoute(source, self.route);
        if (self.additional_routes.len == 0) return first;
        const capture = try Capture.discover(arena, client, first.directory, source);
        if (std.meta.eql(capture.policy, try self.route.policy())) return first;
        for (self.additional_routes) |candidate| {
            if (std.meta.eql(capture.policy, try candidate.policy())) return self.forRoute(source, candidate);
        }
        return error.HttpEndpointChanged;
    }

    pub fn validate(self: OutboxBinding) !void {
        try self.actor.validate();
        try self.route.validate();
        try http.Credentials.validateFiles(self.route.credentials, self.files);
        if (self.additional_routes.len > 16) return error.InvalidHttpEndpoint;
        var selections: [17][32]u8 = undefined;
        selections[0] = try self.route.policy();
        for (self.additional_routes, 1..) |route, index| {
            try route.validate();
            try http.Credentials.validateFiles(route.credentials, self.files);
            selections[index] = try route.policy();
            for (selections[0..index]) |prior| {
                if (std.meta.eql(prior, selections[index])) return error.InvalidHttpEndpoint;
            }
        }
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
pub fn endpointCommitment(endpoint: http.Transport.Endpoint, revision: u64, trust: ?[32]u8) ![32]u8 {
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
pub fn policyDigest(scope: http.Service.Scope, credentials: []const http.Credentials.Grant, followups: Followups) ![32]u8 {
    try http.Credentials.validateGrants(credentials, null);
    return p.Json.hashBounded("transit.station.http.transactional.scope.v1", .{ scope, credentials, followups }, http.Request.maximum_head_bytes);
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
    followups: Followups = .{},

    pub fn policy(self: Route) ![32]u8 {
        return policyDigest(self.scope, self.credentials, self.followups);
    }
    fn requireCapture(self: Route, capture: Capture, trust: ?[32]u8) !void {
        try capture.validate();
        if (self.revision == 0 or capture.protocol != http.protocol_format or
            !std.meta.eql(capture.endpoint, try endpointCommitment(self.endpoint, self.revision, trust)) or
            !std.meta.eql(capture.policy, try policyDigest(self.scope, self.credentials, self.followups))) return error.HttpEndpointChanged;
    }
    fn prepared(self: Route, request: http.Request, trust: ?[32]u8) http.Policy.Prepared {
        return .{ .endpoint_revision = self.revision, .host = self.endpoint.host, .address = self.endpoint.address, .port = self.endpoint.port, .tls = self.endpoint.tls, .trust_digest = trust, .timeout_ms = self.endpoint.timeout_ms, .request_bytes = self.endpoint.request_bytes, .response_bytes = self.endpoint.response_bytes, .response_headers = self.endpoint.response_headers, .retry_policy = self.followups.retry, .redirect_policy = self.followups.redirect, .reconcile_policy = self.followups.reconcile, .cancel_policy = self.followups.cancel, .request = request };
    }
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
    return renderDiagnostic(route, req, head_buffer, null);
}
fn renderDiagnostic(route: Route, req: http.Request, head_buffer: []u8, detail: ?*?http.Service.Rejection) ![]const u8 {
    const limit = @min(route.endpoint.request_bytes, http.RequestRecord.maximum_body_bytes);
    if (req.body_bytes > limit) return limitError(detail, "request.body_bytes", limit, req.body_bytes, error.HttpRequestTooLarge);
    try http.Credentials.validateRequest(route.credentials, route.endpoint.tls, req, detail);
    const rendered = try http.renderDiagnostic(req, route.endpoint.host, route.endpoint.port, head_buffer, null, true, detail);
    try http.Service.validateRequestDiagnostic(route.scope, req, rendered, detail);
    return rendered;
}
fn limitError(detail: ?*?http.Service.Rejection, field: []const u8, limit: u64, actual: u64, err: anyerror) anyerror {
    if (detail) |slot| slot.* = http.Service.Rejection.detail(.invalid_request, .maximum, field, .{ .unsigned = limit }, .{ .unsigned = actual }, err);
    return err;
}

const RequestMembers = struct {
    template: []const u8,
    rendered: []const u8,
    count: usize,
};

fn requestMembers(allocator: std.mem.Allocator, capture: Capture, route: Route, req: http.Request, body: []const u8, head_buffer: []u8, detail: ?*?http.Service.Rejection) !RequestMembers {
    if (req.body_bytes != body.len) {
        if (detail) |slot| slot.* = http.Service.Rejection.detail(.invalid_request, .equal, "request.body_bytes", .{ .unsigned = req.body_bytes }, .{ .unsigned = body.len }, error.InvalidHttpRequest);
        return error.InvalidHttpRequest;
    }
    const rendered = try renderDiagnostic(route, req, head_buffer, detail);
    const template = try p.Json.valueAllocBounded(allocator, req, http.Request.maximum_head_bytes);
    const width = capture.limits.segment_bytes;
    const bodies = @max(1, std.math.divCeil(usize, body.len, width) catch unreachable);
    if (rendered.len > width) return limitError(detail, "request.head.bytes", width, rendered.len, error.InvalidHttpRequest);
    if (template.len > width) return limitError(detail, "request.template.bytes", width, template.len, error.InvalidHttpRequest);
    if (bodies + 2 > capture.limits.segments) return limitError(detail, "request.members", capture.limits.segments, bodies + 2, error.InvalidHttpRequest);
    const total = rendered.len + template.len + body.len;
    if (total > capture.limits.capture_bytes) return limitError(detail, "request.bytes", capture.limits.capture_bytes, total, error.InvalidHttpRequest);
    return .{ .template = template, .rendered = rendered, .count = bodies + 2 };
}

/// Read canonical request metadata supplied by a declared caller. Ownership
/// follows the supplied arena, independently of the caller's encoded bytes.
pub fn parseDeclaredRequest(allocator: std.mem.Allocator, metadata: []const u8) !http.Request {
    if (metadata.len > http.Request.maximum_head_bytes) return error.InvalidHttpRequest;
    const request = (try c.protocol.Json.parseFromSliceOwned(http.Request, allocator, metadata)).value;
    var canonical: [http.Request.maximum_head_bytes]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&canonical);
    try request.provenance(&writer);
    if (!std.mem.eql(u8, metadata, writer.buffered())) return error.InvalidHttpRequest;
    return request;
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
    try route.requireCapture(capture, trust);
    var head_buffer: [http.Request.maximum_head_bytes]u8 = undefined;
    const proposal = try requestCommitment(req, body);
    var detail: ?http.Service.Rejection = null;
    const members = requestMembers(arena.allocator(), capture, route, req, body, &head_buffer, &detail) catch |err| {
        if (ordinal == 0) if (detail) |failure| {
            try capture.refusePreparation(arena, client, proposal, .{ .http = failure });
            return error.ExchangePreparationRefused;
        };
        return err;
    };
    if (ordinal >= members.count) return error.InvalidHttpRequest;
    const width = capture.limits.segment_bytes;
    try capture.create(arena, client);
    if (try capture.bindRequest(arena, client, proposal, @intCast(members.count)) != null) return ordinal + 1 == members.count;
    const kind: http.Kind, const bytes: []const u8 = switch (ordinal) {
        0 => .{ .request_template, members.template },
        1 => .{ .request_head, members.rendered },
        else => blk: {
            const start = (ordinal - 2) * width;
            break :blk .{ .request_body, body[start..][0..@min(width, body.len - start)] };
        },
    };
    try capture.stage(arena, client, ordinal, @backingInt(kind), bytes);
    try capture.publishMember(arena, client);
    return ordinal + 1 == members.count;
}

const Request = struct { template: http.Request, body: []const u8 };
fn readRequest(allocator: std.mem.Allocator, capture: Capture, client: c.DirectTableClient, route: Route) !Request {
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
                expected_head = try render(route, req, &head_buffer);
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

fn requestCommitment(req: http.Request, body: []const u8) ![32]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(body, &digest, .{});
    return p.Json.hashBounded("transit.exchange.http.followup.v1", .{ req, digest }, http.Request.maximum_head_bytes + 256);
}
const Redirect = struct { status: u16, location: ?[]const u8 };
fn redirectFromCapture(output: std.mem.Allocator, parent: Capture, client: c.DirectTableClient) !Redirect {
    var scratch: std.heap.ArenaAllocator = .init(client.allocator);
    defer scratch.deinit();
    const observed = try parent.observed(&scratch, client, client);
    const code = std.math.cast(u16, observed.terminal.code) orelse return error.InvalidHttpCapture;
    // Skip bounded informational heads. The redirect comes from the verified
    // final response, including its actual header redaction policy.
    var cursor = try parent.open(&scratch, client);
    while (true) {
        _ = scratch.reset(.retain_capacity);
        const part = try (try parent.buffer(&scratch, client, cursor)).disclose(parent, &scratch, client, &cursor);
        if (part == .end) return error.InvalidHttpCapture;
        if (part.member.evidence.kind != @backingInt(http.Kind.response_head)) continue;
        const head = part.member.bytes;
        if (head.len < 12 or !std.mem.startsWith(u8, head, "HTTP/1.1 ")) return error.InvalidHttpCapture;
        const status = try std.fmt.parseInt(u16, head[9..12], 10);
        if (status >= 100 and status < 200) continue;
        const location = try http.Policy.capturedLocation(head, code, null);
        return .{ .status = code, .location = if (location) |value| try output.dupe(u8, value) else null };
    }
}
/// Select a child only from two declared routes and the retained parent
/// request. A redirect requires the captured Location and a currently allowed
/// target. Status and remote cancellation each use their declared method.
pub fn followup(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, parent: Capture, child: Capture, reason: http.Policy.Reason, before: Route, next: Route, trust: ?[32]u8, request: http.Request, body: []const u8) !Capture.Lineage {
    try before.requireCapture(parent, trust);
    try next.requireCapture(child, trust);
    const parent_grants = try p.Json.hashBounded("transit.http.followup.permissions.v1", .{ before.scope.headers, before.credentials }, http.Request.maximum_head_bytes);
    const next_grants = try p.Json.hashBounded("transit.http.followup.permissions.v1", .{ next.scope.headers, next.credentials }, http.Request.maximum_head_bytes);
    if (!std.meta.eql(parent_grants, next_grants) or request.body_bytes != body.len) return error.HttpFollowupChanged;
    var head_buffer: [http.Request.maximum_head_bytes]u8 = undefined;
    _ = try requestMembers(arena.allocator(), child, next, request, body, &head_buffer, null);
    const original = try readRequest(arena.allocator(), parent, client, before);
    if ((reason == .retry or reason == .redirect) and !std.mem.eql(u8, original.body, body)) return error.HttpFollowupChanged;
    const redirect = if (reason == .redirect) try redirectFromCapture(arena.allocator(), parent, client) else null;
    const selected = try http.Policy.followup(arena.allocator(), reason, before.prepared(original.template, trust), next.prepared(request, trust), if (redirect) |v| v.status else null, if (redirect) |v| v.location else null);
    return parent.followup(arena, client, child, .{ .reason = reason, .policy = selected.id, .revision = selected.revision, .context = try requestCommitment(request, body) });
}

pub fn checked(arena: *std.heap.ArenaAllocator, io: std.Io, client: c.DirectTableClient, binding: Binding) !Capture {
    try binding.validate();
    if (!std.meta.eql(client.connection, binding.connection)) return error.InvalidHttpEndpoint;
    const capture = try Capture.discover(arena, client, binding.directory, binding.source);
    if (capture.writer != client.connection.principal or capture.protocol != http.protocol_format or
        !std.meta.eql(try policyDigest(binding.scope, binding.credentials, binding.followups), capture.policy)) return error.HttpEndpointChanged;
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
        const req = try readRequest(arena.allocator(), capture, client, binding.route());
        try capture.requireRequest(&arena, client, try requestCommitment(req.template, req.body));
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
