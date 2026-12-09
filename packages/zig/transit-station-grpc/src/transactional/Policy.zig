//! Frozen transactional RPC endpoint scope and explicit idempotent retry policy.
//! No persisted field uses a compatibility default.
const std = @import("std");
const root = @import("root.zig");
const grpc = root.grpc;
const x = root.storage;
const p = x.data.catalog.protocol;
const r = x.records;

pub const maximum_bytes = 8192;

pub const Reference = struct {
    id: u64,
    revision: u64,
    pub fn validate(self: Reference) !void {
        if (self.id == 0 or self.revision == 0) return error.GrpcFollowupNotGranted;
    }
};

pub const Credential = struct {
    binding: []const u8,
    version: u64,
    metadata: []const u8,
};

pub const Retry = struct {
    id: u64,
    revision: u64,
    key_metadata: []const u8,
};

pub const Prepared = struct {
    definition: p.Growth.Definition,
    version: u32,
    endpoint_revision: u64,
    host: []const u8,
    address: []const u8,
    port: u16,
    tls: bool,
    timeout_ms: u32,
    limits: grpc.Limits,
    response_metadata: []const []const u8,
    credentials: []const Credential,
    trust_digest: ?[32]u8,
    method: []const u8,
    shape: grpc.Shape,
    descriptor_digest: [32]u8,
    metadata_digest: [32]u8,
    batch_digest: [32]u8,
    retry_policy: ?Retry,

    pub fn validate(self: Prepared) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        if (self.version != 1 or self.endpoint_revision == 0) return error.InvalidGrpcPolicy;
        if (self.tls and self.trust_digest == null) return error.GrpcExplicitTrustRequired;
        if (!self.tls and self.trust_digest != null) return error.InvalidGrpcPolicy;
        if (self.credentials.len > 16 or self.response_metadata.len > 64) return error.InvalidGrpcPolicy;
        try (grpc.Endpoint{
            .host = self.host,
            .address = self.address,
            .port = self.port,
            .tls = self.tls,
            .timeout_ms = self.timeout_ms,
            .limits = self.limits,
        }).validate();
        try (root.Request{
            .method = self.method,
            .shape = self.shape,
            .descriptor_digest = self.descriptor_digest,
        }).validate();

        for (self.credentials, 0..) |credential, index| {
            if (!self.tls) return error.GrpcCredentialRequiresTls;
            try (root.Request{
                .method = self.method,
                .shape = self.shape,
                .descriptor_digest = self.descriptor_digest,
                .metadata = &.{.{
                    .name = credential.metadata,
                    .value = .{ .secret = .{ .binding = credential.binding, .version = credential.version } },
                }},
            }).validate();
            for (self.credentials[0..index]) |previous| {
                if (std.mem.eql(u8, previous.binding, credential.binding)) return error.DuplicateGrpcCredential;
            }
        }
        for (self.response_metadata) |name| {
            if (root.Request.sensitive(name)) return error.GrpcCredentialCaptureForbidden;
            for (self.credentials) |credential| {
                if (std.mem.eql(u8, name, credential.metadata)) return error.GrpcCredentialCaptureForbidden;
            }
            try (root.Request{
                .method = self.method,
                .shape = self.shape,
                .descriptor_digest = self.descriptor_digest,
                .metadata = &.{.{ .name = name, .value = .{ .literal = "" } }},
            }).validate();
        }
        if (self.retry_policy) |retry| {
            if (retry.id == 0 or retry.revision == 0) return error.GrpcFollowupNotGranted;
            if (root.Request.sensitive(retry.key_metadata) or std.mem.endsWith(u8, retry.key_metadata, "-bin"))
                return error.InvalidGrpcIdempotencyKey;
            try (root.Request{
                .method = self.method,
                .shape = self.shape,
                .descriptor_digest = self.descriptor_digest,
                .metadata = &.{.{ .name = retry.key_metadata, .value = .{ .literal = "" } }},
            }).validate();
        }
    }

    pub fn encodeAlloc(self: Prepared, allocator: std.mem.Allocator) ![]u8 {
        try self.validate();
        return p.Json.valueAllocBounded(allocator, self, maximum_bytes);
    }

    pub fn validateRequest(self: Prepared, request: root.Request, metadata_bytes: []const u8, batch_bytes: []const u8) !void {
        try self.validate();
        try request.validate();
        if (!std.mem.eql(u8, self.method, request.method)) return error.GrpcRequestNotGranted;
        if (self.shape != request.shape) return error.GrpcRequestNotGranted;
        if (!std.mem.eql(u8, &self.descriptor_digest, &request.descriptor_digest)) return error.GrpcRequestNotGranted;
        for (request.metadata) |field| {
            switch (field.value) {
                .secret => |secret| {
                    if (!self.tls) return error.GrpcCredentialRequiresTls;
                    const credential = for (self.credentials) |candidate| {
                        if (candidate.version == secret.version and std.mem.eql(u8, candidate.binding, secret.binding))
                            break candidate;
                    } else return error.GrpcCredentialNotGranted;
                    if (!std.mem.eql(u8, credential.metadata, field.name)) return error.GrpcCredentialNotGranted;
                },
                .literal => {
                    if (root.Request.sensitive(field.name)) return error.GrpcCredentialReferenceRequired;
                    for (self.credentials) |credential| {
                        if (std.mem.eql(u8, field.name, credential.metadata)) return error.GrpcCredentialReferenceRequired;
                    }
                },
            }
        }
        var canonical: [root.Request.maximum_bytes]u8 = undefined;
        const provenance = try request.provenance(&canonical);
        if (!std.mem.eql(u8, provenance, metadata_bytes)) return error.NonCanonicalGrpcRequest;
        if (!std.mem.eql(u8, &r.digest(metadata_bytes), &self.metadata_digest)) return error.GrpcRequestChanged;
        _ = try root.Batch.decode(batch_bytes, self.shape, self.limits);
        if (!std.mem.eql(u8, &r.digest(batch_bytes), &self.batch_digest)) return error.GrpcRequestChanged;
    }

    pub fn verifyEndpoint(
        self: Prepared,
        revision: u64,
        endpoint: grpc.Endpoint,
        response_metadata: []const []const u8,
        credentials: []const Credential,
        retry_policy: ?Retry,
        actual_trust: ?[32]u8,
    ) !void {
        try self.validate();
        if (self.endpoint_revision != revision or
            self.port != endpoint.port or
            self.tls != endpoint.tls or
            self.timeout_ms != endpoint.timeout_ms or
            !std.meta.eql(self.limits, endpoint.limits) or
            !std.mem.eql(u8, self.host, endpoint.host) or
            !std.mem.eql(u8, self.address, endpoint.address) or
            self.response_metadata.len != response_metadata.len or
            self.credentials.len != credentials.len or
            !std.meta.eql(self.trust_digest, actual_trust))
            return error.GrpcEndpointChanged;
        for (self.response_metadata, response_metadata) |frozen, current| {
            if (!std.mem.eql(u8, frozen, current)) return error.GrpcEndpointChanged;
        }
        for (self.credentials, credentials) |frozen, current| {
            if (frozen.version != current.version or
                !std.mem.eql(u8, frozen.binding, current.binding) or
                !std.mem.eql(u8, frozen.metadata, current.metadata))
                return error.GrpcEndpointChanged;
        }
        if ((self.retry_policy != null) != (retry_policy != null)) return error.GrpcEndpointChanged;
        if (self.retry_policy) |fr| {
            const cur = retry_policy.?;
            if (fr.id != cur.id or fr.revision != cur.revision or !std.mem.eql(u8, fr.key_metadata, cur.key_metadata))
                return error.GrpcEndpointChanged;
        }
    }
};

pub fn parseOwned(allocator: std.mem.Allocator, bytes: []const u8) !std.json.Parsed(Prepared) {
    if (bytes.len == 0 or bytes.len > maximum_bytes) return error.InvalidGrpcPolicy;
    const parsed = try p.Json.parseFromSliceOwned(Prepared, allocator, bytes);
    errdefer parsed.deinit();
    const canonical = try parsed.value.encodeAlloc(allocator);
    defer allocator.free(canonical);
    if (!std.mem.eql(u8, canonical, bytes)) return error.NonCanonicalGrpcPolicy;
    return parsed;
}

pub fn followup(
    allocator: std.mem.Allocator,
    reason: r.FollowupReason,
    parent: Prepared,
    next: Prepared,
    request: root.Request,
    metadata_bytes: []const u8,
    batch_bytes: []const u8,
) !Reference {
    if (reason != .retry) return error.GrpcFollowupNotGranted;
    try parent.validateRequest(request, metadata_bytes, batch_bytes);
    try next.validateRequest(request, metadata_bytes, batch_bytes);
    const retry = parent.retry_policy orelse return error.GrpcFollowupNotGranted;
    var count: usize = 0;
    for (request.metadata) |field| {
        if (std.mem.eql(u8, field.name, retry.key_metadata)) {
            if (field.value != .literal) return error.InvalidGrpcIdempotencyKey;
            if (field.value.literal.len == 0 or field.value.literal.len > 128) return error.InvalidGrpcIdempotencyKey;
            count += 1;
        }
    }
    if (count != 1) return error.InvalidGrpcIdempotencyKey;
    const before = try parent.encodeAlloc(allocator);
    defer allocator.free(before);
    const after = try next.encodeAlloc(allocator);
    defer allocator.free(after);
    if (!std.mem.eql(u8, before, after)) return error.GrpcFollowupChanged;
    return .{ .id = retry.id, .revision = retry.revision };
}
