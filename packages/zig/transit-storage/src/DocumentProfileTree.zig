//! Private ordered-tree construction from one verified profile part. Both
//! parser and raw storage consume the same sequence of bounded input windows.
const std = @import("std");
const p = @import("transit_protocol");
const profile = @import("transit_document_profiles");
const change = @import("transit_document").OrderedChange;
const Tree = @import("DocumentOrderedTree.zig");
const Index = @import("DocumentIndex.zig");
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
