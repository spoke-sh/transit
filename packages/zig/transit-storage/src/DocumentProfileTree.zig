//! Private ordered-tree construction from one verified profile part. Both
//! parser and raw storage consume the same sequence of bounded input windows.
const std = @import("std");
const p = @import("transit_protocol");
const profile = @import("transit_document_profiles");
const change = @import("transit_document").OrderedChange;
const Tree = @import("DocumentOrderedTree.zig");
const Index = @import("DocumentIndex.zig");
pub const Profile = profile.Profile;
const Contract = p.DocumentProfile;
const Self = @This();

candidate: profile.Candidate,
builder: Tree.Builder,
part: Contract.Part,
name: []u8,
name_len: usize = 0,
containers: []u64,
body_start: ?u64 = null,
raw_offset: u64 = 0,
failed: bool = false,
sealed: bool = false,

pub const Workspace = struct {
    parser: profile.Reader.Workspace,
    name: []u8,
    containers: []u64,
    frames: []change.Frame,
};

/// Bounded original mutation payload. Its source token commits the Catalog
/// descriptor including account, namespace, budgets and source bytes.
pub const Original = struct {
    binding: Contract.Candidate.Binding,
    part: Contract.Part,
    expected: ?p.DocumentOperation.Cut,
    source_token: [32]u8,

    pub fn validate(self: Original) !void {
        try self.binding.validate();
        try self.part.requireExact();
        if (std.mem.allEqual(u8, &self.source_token, 0) or !std.mem.eql(u8, &self.binding.interpretation.digest, &self.part.profile)) return error.DocumentProfilePartConflict;
        var source = try Contract.Container.Commitment.init(self.part.profile, 0);
        try source.addPart(self.part);
        if (!std.meta.eql(self.binding.source, try source.finish())) return error.DocumentCandidateConflict;
        if (self.expected) |cut| {
            try cut.validate();
            try self.binding.target.requireSame(cut.target);
            const base = self.binding.base orelse return error.DocumentRevisionConflict;
            if (base.revision != cut.accepted_revision or !std.mem.eql(u8, &base.manifest, &cut.state.sha256)) return error.DocumentRevisionConflict;
        } else if (self.binding.base != null) return error.DocumentRevisionConflict;
    }

    pub fn encode(self: Original, allocator: std.mem.Allocator) ![]u8 {
        try self.validate();
        return p.Json.valueAllocBounded(allocator, .{ .document_profile = self }, 16 * 1024);
    }
    pub fn mutation(self: Original, allocator: std.mem.Allocator) !p.DocumentOperation.Mutation {
        const payload = try self.encode(allocator);
        defer allocator.free(payload);
        return self.boundMutation(payload);
    }
    pub fn boundMutation(self: Original, payload: []const u8) p.DocumentOperation.Mutation {
        return .{ .target = self.binding.target, .operation = self.binding.operation, .operations = 1, .payload = .{ .bytes = payload.len, .sha256 = @import("DocumentEvidence.zig").hash(payload) }, .lineage = .{
            .profile = .versioned,
            .merge_epoch = if (self.expected) |cut| cut.merge_epoch else 1,
            .base_revision = if (self.expected) |cut| cut.accepted_revision else 0,
            .parent_revision = null,
            .raw_span = null,
            .replica = null,
        } };
    }
};

/// The allocator must itself enforce its admission limit before allocation.
pub fn allocateWorkspace(allocator: std.mem.Allocator, descriptor: Contract.Descriptor, depth_limit: u16) !Workspace {
    const limits = descriptor.limits;
    try descriptor.validate();
    const required = switch (descriptor.format) {
        .json => limits.depth,
        .xml => try std.math.add(u32, limits.depth, 1),
        .mime => @as(u32, 3),
        else => return error.UnsupportedDocumentProfile,
    };
    if (required > @as(u32, depth_limit) + 1) return error.DocumentDepthLimitExceeded;
    const parser: profile.Reader.Workspace = switch (descriptor.format) {
        .json => .{ .json = .{ .frames = try allocator.alloc(profile.Json.Frame, limits.depth), .token = try allocator.alloc(u8, limits.token_bytes) } },
        .xml => .{ .xml = .{
            .frames = try allocator.alloc(profile.Xml.Frame, limits.depth),
            .names = try allocator.alloc(u8, try std.math.mul(usize, limits.depth, limits.token_bytes)),
            .attributes = try allocator.alloc(profile.Xml.Attribute, limits.attributes),
            .raw = try allocator.alloc(u8, limits.token_bytes),
            .decoded = try allocator.alloc(u8, limits.token_bytes),
        } },
        .mime => .{ .mime = .{ .raw = try allocator.alloc(u8, limits.token_bytes), .unfolded = try allocator.alloc(u8, limits.token_bytes) } },
        else => unreachable,
    };
    return .{ .parser = parser, .name = try allocator.alloc(u8, if (descriptor.format == .mime) 0 else limits.token_bytes), .containers = try allocator.alloc(u64, if (descriptor.format == .mime) 0 else limits.depth), .frames = try allocator.alloc(change.Frame, required) };
}

pub fn init(store: *Index.Store, binding: Contract.Candidate.Binding, part: Contract.Part, workspace: Workspace, index_bytes: usize, budget: *Tree.Budget) !Self {
    const candidate = try profile.Candidate.init(binding, part, workspace.parser);
    const descriptor = binding.interpretation;
    if (descriptor.format != .mime and (workspace.name.len < descriptor.limits.token_bytes or workspace.containers.len < descriptor.limits.depth))
        return error.DocumentWorkspaceTooSmall;
    var builder = try Tree.Builder.init(store, index_bytes, workspace.frames, budget);
    errdefer store.abort();
    try builder.beginPart(part.id, .{ .bytes = part.bytes, .digest = part.sha256 });
    const all: change.Span = .{ .part = part.id, .start = 0, .end = part.bytes };
    if (descriptor.format == .xml) try builder.add(.{ .depth = 0, .kind = .list, .span = all }, 0);
    if (descriptor.format == .mime) {
        try builder.add(.{ .depth = 0, .kind = .map, .span = all }, 0);
        try builder.add(.{ .depth = 1, .kind = .list, .name = "headers", .span = .{ .part = part.id, .start = 0, .end = 0 } }, 0);
    }
    return .{ .builder = builder, .candidate = candidate, .part = part, .name = workspace.name, .containers = workspace.containers };
}

pub fn deinit(self: *Self) void {
    if (!self.sealed) self.builder.store.abort();
    self.candidate.cancel();
}

/// Each successful call consumes this whole source window. Any failure
/// invalidates the private candidate and a replacement starts from byte zero.
pub fn write(self: *Self, offset: u64, window: []const u8) !void {
    if (self.sealed or self.failed) return error.DocumentCandidateFailed;
    errdefer self.failed = true;
    if (offset != self.raw_offset or window.len > self.part.bytes - offset) return error.DocumentProfilePartConflict;
    try self.builder.appendPart(window);
    self.raw_offset += window.len;
    var rest = window;
    while (true) {
        const step = try self.candidate.pump(rest, self.raw_offset == self.part.bytes, 256, self);
        rest = rest[step.consumed..];
        switch (step.result) {
            .progress, .yield => {},
            .blocked => return error.DocumentCandidateConflict,
            .need_input, .verified => {
                if (rest.len != 0) return error.DocumentProfilePartConflict;
                break;
            },
        }
    }
}

pub const Sealed = struct { index: Index.Root, nodes: u64, parts: u64, binding: Contract.Candidate.Binding, part: Contract.Part };

pub fn finish(self: *Self) !Sealed {
    if (self.failed or self.sealed) return error.DocumentCandidateFailed;
    errdefer self.failed = true;
    const binding = try self.candidate.verifiedBinding();
    const part = try self.candidate.verifiedPart();
    try self.builder.finishPart();
    if (binding.interpretation.format == .mime) {
        const start = self.body_start orelse return error.IncompleteDocumentFrame;
        try self.builder.addBinaryRange(1, "body", .{ .part = part.id, .start = start, .end = part.bytes });
    }
    const result = try self.builder.finish();
    self.sealed = true;
    return .{ .index = result.root.?, .nodes = self.builder.count, .parts = self.builder.parts, .binding = binding, .part = part };
}

pub fn offer(self: *Self, event: profile.Event) !profile.Candidate.Offered {
    try event.span.requireWithin(self.part.id, .raw, self.part.bytes);
    const span: change.Span = .{ .part = self.part.id, .start = event.span.byte_start, .end = event.span.byte_end };
    switch (event.kind) {
        .key => {
            if (event.value.len > self.name.len) return error.DocumentWorkspaceTooSmall;
            @memcpy(self.name[0..event.value.len], event.value);
            self.name_len = event.value.len;
        },
        .object_end, .array_end, .element_end => {
            if (event.depth >= self.containers.len) return error.DocumentDepthLimitExceeded;
            try self.builder.closeSpan(self.containers[event.depth], span.part, span.end);
        },
        .mime_field => try self.builder.add(.{ .depth = 2, .kind = .binary, .name = event.value, .value = event.detail, .span = span }, 0),
        .mime_headers_end => {
            self.body_start = span.end;
            try self.builder.closeSpan(1, span.part, span.end);
        },
        .mime_body => {},
        else => {
            const kind: change.Kind = switch (event.kind) {
                .object_start => .map,
                .array_start => .list,
                .element_start => .element,
                inline .attribute, .processing_instruction, .null_value, .string, .number, .text, .comment, .boolean => |tag| @field(change.Kind, @tagName(tag)),
                else => unreachable,
            };
            const xml = self.candidate.binding.interpretation.format == .xml;
            const bit = [_]u8{@intFromBool(std.mem.eql(u8, event.value, "true"))};
            const name = switch (kind) {
                .element, .attribute, .processing_instruction => event.value,
                else => self.name[0..self.name_len],
            };
            const value = switch (kind) {
                .attribute, .processing_instruction => event.detail,
                .boolean => &bit,
                .string, .number, .text, .comment => event.value,
                else => "",
            };
            if (kind.container()) {
                if (event.depth >= self.containers.len) return error.DocumentDepthLimitExceeded;
                self.containers[event.depth] = self.builder.count;
            }
            try self.builder.add(.{ .depth = event.depth, .kind = kind, .span = span, .name = name, .value = value }, @intFromBool(xml));
            self.name_len = 0;
        },
    }
    return .consumed;
}
