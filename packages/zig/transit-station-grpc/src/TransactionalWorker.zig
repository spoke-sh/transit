//! One finite RPC invocation over the transactional Exchange storage owner.
const std = @import("std");
pub const rpc = @import("transit_station_grpc");
pub const Capture = @import("exchange_transaction_internal");
const c = Capture.catalog;
const p = c.protocol;

pub const Route = struct {
    endpoint: rpc.transport.Endpoint,
    revision: u64,
    scope: rpc.Service.Scope,
    credentials: []const rpc.Policy.Credential = &.{},
    response_metadata: []const []const u8 = &.{},
    retry_policy: ?rpc.Policy.Retry = null,

    pub fn trust(self: Route, allocator: std.mem.Allocator, io: std.Io) !rpc.transport.Trust {
        try self.endpoint.validate();
        if (!self.endpoint.tls) {
            if (self.endpoint.ca_file != null) return error.InvalidGrpcPolicy;
            return .{};
        }
        return rpc.transport.Trust.load(allocator, io, self.endpoint.ca_file orelse return error.MissingGrpcTrust);
    }

    pub fn endpointDigest(self: Route, anchors: *const rpc.transport.Trust) ![32]u8 {
        return self.endpointCommitment(if (self.endpoint.tls) anchors.digest() else null);
    }
    fn endpointCommitment(self: Route, trust_digest: ?[32]u8) ![32]u8 {
        const endpoint = self.endpoint;
        try endpoint.validate();
        if (endpoint.tls != (trust_digest != null)) return error.InvalidGrpcPolicy;
        return p.Json.hashBounded("transit.exchange.rpc.endpoint.v1", .{
            .revision = self.revision,
            .host = endpoint.host,
            .address = endpoint.address,
            .port = endpoint.port,
            .tls = endpoint.tls,
            .trust = trust_digest,
            .timeout_ms = endpoint.timeout_ms,
            .limits = endpoint.limits,
        }, 8192);
    }
    pub fn policyDigest(self: Route) ![32]u8 {
        return p.Json.hashBounded("transit.exchange.rpc.scope.v1", .{ self.scope, self.credentials, self.response_metadata, self.retry_policy }, 16384);
    }
    fn prepared(self: Route, trust_digest: ?[32]u8, req: rpc.Request, metadata: []const u8, batch: []const u8) !rpc.Policy.Prepared {
        return self.preparedDiagnostic(trust_digest, req, metadata, batch, null);
    }
    fn preparedDiagnostic(self: Route, trust_digest: ?[32]u8, req: rpc.Request, metadata: []const u8, batch: []const u8, detail: ?*?rpc.Service.Rejection) !rpc.Policy.Prepared {
        try rpc.Service.validateRequestDiagnostic(self.scope, req, detail);
        _ = try rpc.Batch.decodeDiagnostic(batch, req.shape, self.endpoint.limits, detail);
        const policy: rpc.Policy.Prepared = .{
            .endpoint_revision = self.revision,
            .host = self.endpoint.host,
            .address = self.endpoint.address,
            .port = self.endpoint.port,
            .tls = self.endpoint.tls,
            .timeout_ms = self.endpoint.timeout_ms,
            .limits = self.endpoint.limits,
            .trust_digest = trust_digest,
            .method = req.method,
            .shape = req.shape,
            .descriptor_digest = req.descriptor_digest,
            .credentials = self.credentials,
            .response_metadata = self.response_metadata,
            .retry_policy = self.retry_policy,
            .metadata_digest = (try rpc.exchange.Publication.Digest.of(rpc.protocol_format, metadata)).digest,
            .batch_digest = (try rpc.exchange.Publication.Digest.of(rpc.protocol_format, batch)).digest,
        };
        try policy.validateRequestDiagnostic(req, detail);
        return policy;
    }
    fn requireCapture(self: Route, capture: Capture, trust_digest: ?[32]u8) !void {
        try capture.validate();
        if (capture.protocol != rpc.protocol_format or !std.meta.eql(capture.endpoint, try self.endpointCommitment(trust_digest)) or
            !std.meta.eql(capture.policy, try self.policyDigest())) return error.GrpcRequestChanged;
    }
};

pub const Binding = struct { connection: c.DirectTableProtocol.Connection, directory: Capture.Directory, source: [32]u8, route: Route };
pub const File = struct { binding: []const u8, version: u64, path: []const u8 };
pub const OutboxBinding = struct {
    actor: @FieldType(Capture.Outbox, "actor"),
    route: Route,
    files: []const File = &.{},

    pub fn validate(self: OutboxBinding) !void {
        try self.actor.validate();
        try self.route.endpoint.validate();
        if (self.route.revision == 0 or self.route.revision > p.max_counter) return error.InvalidGrpcPolicy;
        if (self.route.endpoint.ca_file) |path| {
            if (!self.route.endpoint.tls or !std.fs.path.isAbsolute(path)) return error.InvalidGrpcPolicy;
        } else if (self.route.endpoint.tls) return error.MissingGrpcTrust;
        try validateFiles(self.route, self.files);
        for (self.files) |file| if (!std.fs.path.isAbsolute(file.path)) return error.InvalidGrpcCredential;
    }

    pub fn binding(self: OutboxBinding, source: [32]u8) Binding {
        return .{ .connection = self.actor.connection, .directory = .{ .control = self.actor.control, .outbox = self.actor.outbox }, .source = source, .route = self.route };
    }
};
pub const Config = struct { definition: p.Growth.Definition, url: []const u8, seed_file: []const u8, binding: Binding, files: []const File = &.{} };

/// Prepare exactly one member. The actor freezes the complete request and
/// emits its intent with its input, caller hold, journal and state decision.
pub fn prepareMember(arena: *std.heap.ArenaAllocator, io: std.Io, client: c.DirectTableClient, capture: Capture, route: Route, req: rpc.Request, batch: []const u8, ordinal: u32) !bool {
    var anchors = try route.trust(arena.allocator(), io);
    defer anchors.deinit(arena.allocator());
    return prepareDeclaredMember(arena, client, capture, route, if (route.endpoint.tls) anchors.digest() else null, req, batch, ordinal);
}
fn limitError(detail: ?*?rpc.Service.Rejection, field: []const u8, limit: u64, actual: u64) anyerror {
    if (detail) |slot| slot.* = rpc.Service.Rejection.detail(.invalid_request, .maximum, field, .{ .unsigned = limit }, .{ .unsigned = actual }, error.GrpcBudgetExceeded);
    return error.GrpcBudgetExceeded;
}
fn requestPieces(capture: Capture, metadata: []const u8, batch: []const u8, encoded: []const u8, detail: ?*?rpc.Service.Rejection) !usize {
    const pieces = try std.math.divCeil(usize, batch.len, @min(capture.limits.segment_bytes, 4096));
    if (metadata.len > capture.limits.segment_bytes) return limitError(detail, "request.metadata.bytes", capture.limits.segment_bytes, metadata.len);
    if (encoded.len > capture.limits.segment_bytes) return limitError(detail, "request.policy.bytes", capture.limits.segment_bytes, encoded.len);
    const total = metadata.len + batch.len + encoded.len;
    if (total > capture.limits.capture_bytes) return limitError(detail, "request.bytes", capture.limits.capture_bytes, total);
    if (pieces + 2 > capture.limits.segments) return limitError(detail, "request.members", capture.limits.segments, pieces + 2);
    return pieces;
}
fn refusal(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, capture: Capture, proposal: [32]u8, ordinal: u32, detail: ?rpc.Service.Rejection, err: anyerror) anyerror {
    if (ordinal == 0) if (detail) |witness| {
        try capture.refusePreparation(arena, client, proposal, .{ .grpc = witness });
        return error.ExchangePreparationRefused;
    };
    return err;
}
pub fn prepareDeclaredMember(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, capture: Capture, route: Route, trust_digest: ?[32]u8, req: rpc.Request, batch: []const u8, ordinal: u32) !bool {
    try route.requireCapture(capture, trust_digest);
    var metadata_buffer: [rpc.Request.maximum_bytes]u8 = undefined;
    const metadata = try req.provenance(&metadata_buffer);
    const proposal = try requestCommitment(metadata, batch);
    var detail: ?rpc.Service.Rejection = null;
    const policy = route.preparedDiagnostic(trust_digest, req, metadata, batch, &detail) catch |err|
        return refusal(arena, client, capture, proposal, ordinal, detail, err);
    var policy_buffer: [8192]u8 = undefined;
    const encoded = try policy.encode(&policy_buffer);
    const width = @min(capture.limits.segment_bytes, 4096);
    const pieces = requestPieces(capture, metadata, batch, encoded, &detail) catch |err|
        return refusal(arena, client, capture, proposal, ordinal, detail, err);
    if (ordinal > pieces + 1) return error.GrpcBudgetExceeded;
    const last = ordinal == pieces + 1;
    const kind: rpc.Kind = if (ordinal == 0) .request_metadata else if (last) .endpoint_policy else .request_batch;
    const member = switch (kind) {
        .request_metadata => metadata,
        .endpoint_policy => encoded,
        .request_batch => batch[(ordinal - 1) * width ..][0..@min(width, batch.len - (ordinal - 1) * width)],
        else => unreachable,
    };
    try capture.bindRequest(arena, client, proposal, @intCast(pieces + 2));
    try capture.stage(arena, client, ordinal, @backingInt(kind), member);
    try capture.publishMember(arena, client);
    return last;
}

fn requestCommitment(metadata: []const u8, batch: []const u8) ![32]u8 {
    const Hash = std.crypto.hash.sha2.Sha256;
    var metadata_digest: [32]u8 = undefined;
    var batch_digest: [32]u8 = undefined;
    Hash.hash(metadata, &metadata_digest, .{});
    Hash.hash(batch, &batch_digest, .{});
    return p.Json.hashBounded("transit.exchange.rpc.proposal.v1", .{ metadata_digest, batch_digest }, 512);
}
/// A gRPC retry preserves the complete frozen metadata, messages, credential
/// references, trust and versioned endpoint contract, including its literal key.
pub fn followup(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, parent: Capture, child: Capture, reason: rpc.Policy.Reason, route: Route, trust: ?[32]u8, request: rpc.Request, batch: []const u8) !Capture.Lineage {
    try route.requireCapture(parent, trust);
    try route.requireCapture(child, trust);
    const saved = try arena.allocator().create(Input);
    saved.* = .{};
    try saved.read(arena.allocator(), parent, client);
    var before = try rpc.Policy.parse(arena.allocator(), saved.policy[0..saved.policy_len]);
    defer before.deinit();
    var bytes: [rpc.Request.maximum_bytes]u8 = undefined;
    const metadata = try request.provenance(&bytes);
    const next = try route.prepared(trust, request, metadata, batch);
    var policy_buffer: [8192]u8 = undefined;
    _ = try requestPieces(child, metadata, batch, try next.encode(&policy_buffer), null);
    const selected = try rpc.Policy.followup(reason, before.policy, next, request);
    if (!std.mem.eql(u8, metadata, saved.metadata[0..saved.metadata_len]) or
        !std.mem.eql(u8, batch, saved.batch[0..saved.batch_len])) return error.GrpcRequestChanged;
    return parent.followup(arena, client, child, .{ .reason = reason, .policy = selected.id, .revision = selected.revision, .context = try requestCommitment(metadata, batch) });
}

const Input = struct {
    metadata: [rpc.Request.maximum_bytes]u8 = undefined,
    metadata_len: usize = 0,
    batch: [rpc.Batch.maximum_bytes]u8 = undefined,
    batch_len: usize = 0,
    policy: [8192]u8 = undefined,
    policy_len: usize = 0,
    fn read(self: *Input, allocator: std.mem.Allocator, capture: Capture, client: c.DirectTableClient) !void {
        var scratch: std.heap.ArenaAllocator = .init(allocator);
        defer scratch.deinit();
        var cursor = try capture.openRequest(&scratch, client);
        while (true) {
            _ = scratch.reset(.retain_capacity);
            const part = try (try capture.buffer(&scratch, client, cursor)).disclose(capture, &scratch, client, &cursor);
            if (part == .end) break;
            const member = part.member;
            const kind = std.enums.fromInt(rpc.Kind, member.evidence.kind) orelse return error.InvalidGrpcCapture;
            if (self.policy_len != 0 or member.bytes.len == 0) return error.InvalidGrpcCapture;
            switch (kind) {
                .request_metadata => {
                    if (member.evidence.ordinal != 0 or member.bytes.len > self.metadata.len) return error.InvalidGrpcCapture;
                    @memcpy(self.metadata[0..member.bytes.len], member.bytes);
                    self.metadata_len = member.bytes.len;
                },
                .request_batch => {
                    if (self.metadata_len == 0 or member.bytes.len > 4096 or member.bytes.len > self.batch.len - self.batch_len) return error.InvalidGrpcCapture;
                    @memcpy(self.batch[self.batch_len..][0..member.bytes.len], member.bytes);
                    self.batch_len += member.bytes.len;
                },
                .endpoint_policy => {
                    if (self.batch_len == 0 or member.bytes.len > self.policy.len) return error.InvalidGrpcCapture;
                    @memcpy(self.policy[0..member.bytes.len], member.bytes);
                    self.policy_len = member.bytes.len;
                },
                else => return error.InvalidGrpcCapture,
            }
        }
        if (self.policy_len == 0) return error.InvalidGrpcCapture;
    }
};

const Executor = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    capture: Capture,
    client: c.DirectTableClient,
    attempt: u64,
    ordinal: u32,
    scratch: std.heap.ArenaAllocator,
    files: []const File,
    secrets: [16]?[]u8 = @splat(null),
    failure: ?rpc.exchange.Failure = null,

    fn deinit(self: *Executor) void {
        for (self.secrets) |maybe_bytes| if (maybe_bytes) |bytes| {
            std.crypto.secureZero(u8, bytes);
            self.gpa.free(bytes);
        };
        self.scratch.deinit();
    }
    fn resolve(raw: *anyopaque, secret: rpc.Request.Secret) ![]const u8 {
        const self: *Executor = @ptrCast(@alignCast(raw));
        for (self.files, 0..) |file, i| if (file.version == secret.version and std.mem.eql(u8, file.binding, secret.binding)) {
            if (self.secrets[i] == null) {
                const bytes = try std.Io.Dir.cwd().readFileAlloc(self.io, file.path, self.gpa, .limited(4097));
                self.secrets[i] = bytes;
                if (bytes.len > 4096) return error.InvalidGrpcCredential;
            }
            return self.secrets[i].?;
        };
        return error.GrpcCredentialNotGranted;
    }
    fn check(raw: *anyopaque) !void {
        const self: *Executor = @ptrCast(@alignCast(raw));
        _ = self.scratch.reset(.retain_capacity);
        try self.capture.checkSend(&self.scratch, self.client, self.attempt);
    }
    fn append(raw: *anyopaque, kind: rpc.Kind, bytes: []const u8) !void {
        const self: *Executor = @ptrCast(@alignCast(raw));
        self.saveMember(kind, bytes) catch |err| {
            if (self.failure == null) self.failure = rpc.exchange.Failure.failed(.capture_failure, err);
            return err;
        };
    }
    fn saveMember(self: *Executor, kind: rpc.Kind, bytes: []const u8) !void {
        _ = self.scratch.reset(.retain_capacity);
        try self.capture.stage(&self.scratch, self.client, self.ordinal, @backingInt(kind), bytes);
        try self.capture.publishMember(&self.scratch, self.client);
        self.ordinal += 1;
    }
    fn perform(self: *Executor, route: Route, anchors: *rpc.transport.Trust, template: rpc.Request, batch: *const rpc.Batch) !rpc.Capture.Completion {
        // Only a fresh attempt enters this method and reads credential files.
        var fields: [64]rpc.transport.Entry = undefined;
        const request = try template.render(batch.messages(), &fields, .{ .context = self, .resolve = resolve }, route.endpoint.limits);
        var secret_count: u32 = 0;
        for (template.metadata) |field| if (field.value == .secret) {
            secret_count += 1;
        };
        var collector: rpc.Capture = .{ .sink = .{ .context = self, .append = append }, .planned = .{ .messages = @intCast(batch.count), .wire_bytes = batch.wire_bytes }, .allowlist = route.response_metadata, .request_secrets = secret_count };
        const started = std.Io.Clock.awake.now(self.io);
        const started_ms: u64 = @intCast(std.Io.Clock.real.now(self.io).toMilliseconds());
        const response = try rpc.transport.executeChecked(self.gpa, self.io, route.endpoint, request, .{ .context = &collector, .emit = rpc.Capture.emit }, .{ .context = self, .check = check, .trust = if (route.endpoint.tls) anchors else null });
        return collector.finish(response, .{ .started_ms = started_ms, .elapsed_ns = @intCast(started.durationTo(std.Io.Clock.awake.now(self.io)).toNanoseconds()) });
    }
};

fn validateFiles(route: Route, files: []const File) !void {
    if (files.len > 16 or route.credentials.len > 16) return error.GrpcCredentialCapacity;
    for (files, 0..) |file, index| {
        if (file.path.len == 0) return error.InvalidGrpcCredential;
        for (files[0..index]) |previous| if (std.mem.eql(u8, file.binding, previous.binding)) return error.DuplicateGrpcCredential;
        for (route.credentials) |grant| {
            if (file.version == grant.version and std.mem.eql(u8, grant.binding, file.binding)) break;
        } else return error.GrpcCredentialNotGranted;
    }
}

fn discover(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, binding: Binding) !Capture {
    if (!std.meta.eql(client.connection, binding.connection)) return error.CatalogDenied;
    const capture = try Capture.discover(arena, client, binding.directory, binding.source);
    if (capture.protocol != rpc.protocol_format or !std.meta.eql(capture.policy, try binding.route.policyDigest())) return error.GrpcRequestChanged;
    try capture.checkExecutor(arena, client);
    return capture;
}

/// Verify the selected protocol and frozen route before acknowledging Queue
/// delivery. A reserved or terminal attempt can recover with its CA offline.
pub fn checked(arena: *std.heap.ArenaAllocator, io: std.Io, client: c.DirectTableClient, binding: Binding, files: []const File) !Capture {
    const capture = try discover(arena, client, binding);
    const progress = try capture.inspect(arena, client);
    if (progress.phase == .ready and !try capture.dispatchReserved(arena, client)) {
        var anchors = try binding.route.trust(arena.allocator(), io);
        defer anchors.deinit(arena.allocator());
        try binding.route.requireCapture(capture, if (binding.route.endpoint.tls) anchors.digest() else null);
        try validateFiles(binding.route, files);
    }
    return capture;
}

pub fn advance(gpa: std.mem.Allocator, io: std.Io, client: c.DirectTableClient, binding: Binding, files: []const File) !Capture.Disposition {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const capture = try discover(&arena, client, binding);
    const progress = try capture.inspect(&arena, client);
    if (progress.disposition) |settled| {
        if (progress.caller_held) _ = try capture.notifyCaller(&arena, client);
        return settled;
    }
    if (progress.pending) try capture.publishMember(&arena, client);
    if (progress.phase == .ready and try capture.dispatchReserved(&arena, client)) {
        if (try capture.authorize(&arena, client) != null) return error.InvalidExchangeAttempt;
    } else if (progress.phase == .ready) {
        const route = binding.route;
        var anchors = try route.trust(gpa, io);
        defer anchors.deinit(gpa);
        try route.requireCapture(capture, if (route.endpoint.tls) anchors.digest() else null);
        try validateFiles(route, files);
        const input = try arena.allocator().create(Input);
        input.* = .{};
        try input.read(gpa, capture, client);
        const metadata = input.metadata[0..input.metadata_len];
        const batch_bytes = input.batch[0..input.batch_len];
        var request = try rpc.Request.parse(gpa, metadata);
        defer request.deinit();
        const policy = try route.prepared(if (route.endpoint.tls) anchors.digest() else null, request.request, metadata, batch_bytes);
        var policy_bytes: [8192]u8 = undefined;
        if (!std.mem.eql(u8, input.policy[0..input.policy_len], try policy.encode(&policy_bytes))) return error.GrpcRequestChanged;
        try capture.requireRequest(&arena, client, try requestCommitment(metadata, batch_bytes));
        const batch = try rpc.Batch.decode(batch_bytes, request.request.shape, route.endpoint.limits);
        if (try capture.authorize(&arena, client)) |attempt| {
            var executor: Executor = .{ .gpa = gpa, .io = io, .capture = capture, .client = client, .attempt = attempt, .ordinal = progress.coverage.members, .scratch = .init(gpa), .files = files };
            defer executor.deinit();
            const completed = executor.perform(route, &anchors, request.request, &batch);
            if (completed) |terminal| {
                try capture.seal(&arena, client, .{ .ordinal = executor.ordinal - 1, .kind = @backingInt(rpc.Kind.completion), .code = try terminal.terminalCode() });
            } else |err| {
                try capture.fail(&arena, client, executor.failure orelse rpc.exchange.Failure.failed(.transport_failure, err));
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
    try config.binding.connection.validate();
    var authority = c.client.Client.init(init.gpa, init.io, config.url);
    defer authority.deinit();
    var data = c.client.Client.init(init.gpa, init.io, config.url);
    defer data.deinit();
    var key = try c.client.readKey(init.gpa, init.io, config.seed_file);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&key));
    _ = try advance(init.gpa, init.io, .{ .authority = &authority, .service = &data, .connection = config.binding.connection, .allocator = init.gpa, .key = key }, config.binding, config.files);
}

/// A bounded replay cursor. The owning host resets its arena after consuming
/// the returned member. No transport endpoint or credential resolver is needed.
pub const Replay = struct {
    capture: Capture,
    cursor: Capture.Cursor,
    validator: rpc.Replay.Validator,
    done: bool = false,
    failed: bool = false,
    pub const Part = union(enum) { member: struct { kind: rpc.Kind, bytes: []const u8 }, complete: rpc.Capture.Completion };

    pub fn open(arena: *std.heap.ArenaAllocator, capture: Capture, reader: c.DirectTableClient, policy: rpc.Replay.Policy) !Replay {
        const cursor = try capture.open(arena, reader);
        if (capture.protocol != rpc.protocol_format or cursor.disposition != .observed or cursor.terminal == null or
            cursor.terminal.?.kind != @backingInt(rpc.Kind.completion)) return error.InvalidGrpcCapture;
        return .{ .capture = capture, .cursor = cursor, .validator = .{ .terminal_code = cursor.terminal.?.code, .policy = policy } };
    }
    pub fn next(self: *Replay, arena: *std.heap.ArenaAllocator, reader: c.DirectTableClient) !?Part {
        if (self.failed) return error.GrpcReplayFailed;
        if (self.done) return null;
        errdefer self.failed = true;
        const buffered = try self.capture.buffer(arena, reader, self.cursor);
        const part = try buffered.disclose(self.capture, arena, reader, &self.cursor);
        if (part == .end) {
            const completion = try self.validator.finish();
            if (part.end.disposition != .observed or part.end.terminal == null or part.end.terminal.?.code != try completion.terminalCode()) return error.InvalidGrpcCapture;
            self.done = true;
            return .{ .complete = completion };
        }
        const kind = std.enums.fromInt(rpc.Kind, part.member.evidence.kind) orelse return error.InvalidGrpcCapture;
        try self.validator.push(kind, part.member.bytes, true);
        return .{ .member = .{ .kind = kind, .bytes = part.member.bytes } };
    }
};
