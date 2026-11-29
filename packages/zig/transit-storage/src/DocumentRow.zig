//! A typed SQL row retains its exact write declaration and the FTR1 input.
//! The logical Document ID identifies one incarnation across key updates.
const std = @import("std");
const p = @import("transit_protocol");
const f = @import("transit_fuze");
const Declaration = @import("DocumentDeclaration.zig");
const Objects = @import("TransitObjectStore.zig");
const Evidence = @import("DocumentEvidence.zig");
const Self = @This();

pub const magic = "DROW0001";
pub const max_bytes = 4096;
definition: p.Growth.Definition,
target: p.DocumentOperation.Target,
declared: Declaration.Stored,
payload: p.DataLifecycle.Content,

pub fn validate(self: Self) !void {
    if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    try self.target.validate();
    try self.declared.validate();
    try self.payload.validate();
    if (self.declared.retired or self.declared.declaration.configuration.representation != .sql_row or
        !std.meta.eql(self.declared.declaration.interpretation, self.target.partition.interpretation) or
        self.payload.bytes > self.declared.declaration.limits.change_bytes or self.payload.bytes > f.TableRow.max_bytes)
        return error.InvalidDocumentRow;
}

pub fn encode(self: Self, output: *[max_bytes]u8) ![]const u8 {
    try self.validate();
    output[0..8].* = magic.*;
    output[8..40].* = p.Growth.definition_bytes;
    var writer: std.Io.Writer = .fixed(output[40..]);
    var encoder: std.json.Stringify = .{ .writer = &writer };
    try p.Json.write(self, &encoder);
    return output[0 .. 40 + writer.buffered().len];
}

/// Discriminate checked, bounded descriptor bytes without misclassifying
/// damaged state as an opaque value during collection.
pub fn load(allocator: std.mem.Allocator, objects: Objects.ObjectStore, content: p.DataLifecycle.Content) !?Self {
    try content.validate();
    if (content.bytes > max_bytes or content.bytes < magic.len) return null;
    var name: [96]u8 = undefined;
    const key = try std.fmt.bufPrint(&name, "document-states/{x}.data", .{&content.sha256});
    const metadata = try objects.head(key) orelse return error.DocumentStateObjectMissing;
    if (metadata.size != content.bytes or !std.meta.eql(metadata.sha256, content.sha256)) return error.InvalidDocumentRow;
    var buffer: [max_bytes]u8 = undefined;
    const bytes = try objects.getRange(key, 0, @intCast(content.bytes), &buffer);
    if (bytes.len != content.bytes or !std.meta.eql(Evidence.hash(bytes), content.sha256)) return error.InvalidDocumentRow;
    if (!std.mem.startsWith(u8, bytes, magic)) return null;
    if (bytes.len < 40 or !std.mem.eql(u8, bytes[8..40], &p.Growth.definition_bytes)) return error.IncompatibleDefinition;
    const parsed = try p.Json.parseFromSlice(Self, allocator, bytes[40..]);
    defer parsed.deinit();
    var canonical: [max_bytes]u8 = undefined;
    if (!std.mem.eql(u8, bytes, try parsed.value.encode(&canonical))) return error.InvalidDocumentRow;
    return parsed.value;
}

pub fn documentId(object: p.DataLifecycle.Object, row: f.TableRow.Identity) ![16]u8 {
    try object.validate();
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update("transit.document.row.identity.v1\x00");
    var bytes: [8]u8 = undefined;
    for ([_]u64{ object.scope.realm, object.scope.resource, object.scope.catalog, object.branch, object.object }) |id| {
        std.mem.writeInt(u64, &bytes, id, .big);
        hash.update(&bytes);
    }
    hash.update(&try row.encode());
    return hash.finalResult()[0..16].*;
}

pub fn indexValue(id: [16]u8) ![32]u8 {
    if (std.mem.allEqual(u8, &id, 0)) return error.InvalidDocumentRow;
    return id ++ @as([16]u8, @splat(0));
}

pub fn indexDocument(value: [32]u8) ![16]u8 {
    if (!std.meta.eql(value, try indexValue(value[0..16].*))) return error.InvalidDocumentRow;
    return value[0..16].*;
}

const Binary = @import("DirectBinary.zig");
const doc = p.DocumentOperation;
const collection = doc.Read.Collection;

pub const Read = struct {
    target: doc.Partition,
    selection: union(enum) { document: [16]u8, key: Binary },
    max_bytes: u32,
    source: ?collection.Receipt,

    pub fn validate(self: Read) !void {
        try self.target.validate();
        if (self.max_bytes == 0 or self.max_bytes > f.TableRow.max_bytes) return error.InvalidDocumentRead;
        switch (self.selection) {
            .document => |id| try (doc.Target{ .partition = self.target, .document = id }).validate(),
            .key => |key| {
                var bytes: [f.Collation.max_sort_key_bytes]u8 = undefined;
                var memory = std.heap.FixedBufferAllocator.init(&bytes);
                if ((try key.decode(memory.allocator(), bytes.len)).len == 0) return error.InvalidDocumentRow;
            },
        }
        if (self.source) |receipt| {
            try receipt.validate();
            try self.target.requireSame(receipt.request.target);
            if (self.max_bytes > receipt.request.max_bytes) return error.DocumentReadLimitExceeded;
        }
    }
};

pub const View = struct {
    cut: collection.Cut,
    head: ?collection.Head,
    value: ?struct { payload: Binary, key: Binary },

    pub fn deinit(self: View, output: std.mem.Allocator) void {
        if (self.value) |v| {
            output.free(v.payload.base64);
            output.free(v.key.base64);
        }
    }

    pub fn validate(self: View, memory: std.mem.Allocator, request: Read) !void {
        try request.validate();
        try self.cut.validate();
        try request.target.requireSame(self.cut.target);
        if (request.source) |receipt| if (!std.meta.eql(self.cut, receipt.cut)) return error.InvalidDocumentResponse;
        if ((self.head != null and self.head.? == .live) != (self.value != null)) return error.InvalidDocumentResponse;
        const head = self.head orelse return;
        try head.validate();
        const target = head.basis().target;
        try self.cut.target.requireHistorical(target.partition);
        const position = head.position();
        if (position.partition != self.cut.observed.partition or position.next_lsn > self.cut.changed_next_lsn) return error.InvalidDocumentResponse;
        switch (request.selection) {
            .document => |id| if (!std.meta.eql(id, target.document)) return error.InvalidDocumentResponse,
            .key => |key| if (self.value == null or !std.mem.eql(u8, key.base64, self.value.?.key.base64)) return error.InvalidDocumentResponse,
        }
        if (self.value) |value| {
            const key = try value.key.decode(memory, f.Collation.max_sort_key_bytes);
            defer memory.free(key);
            if (key.len == 0) return error.InvalidDocumentRow;
            const bytes = try value.payload.decode(memory, request.max_bytes);
            defer memory.free(bytes);
            const header = try f.TableRow.readHeader(bytes);
            if (!std.meta.eql(try documentId(target.partition.interpretation.object, header.identity), target.document)) return error.InvalidDocumentRow;
        }
    }
};
