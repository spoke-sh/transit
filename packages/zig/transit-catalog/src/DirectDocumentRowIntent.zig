//! Frozen Fuze DML bytes and their original Document interpretation and cut.
const std = @import("std");
const c = @import("root.zig");
const p = c.protocol;
const w = c.DirectTableProtocol;
const D = c.storage.DocumentRowStatement;
const Self = @This();
pub const format: u32 = 0x44524d31; // DRM1

allocator: std.mem.Allocator,
connection: w.Connection,
namespace: u64,
request: D.Request,
bytes: []u8,

pub fn deinit(self: *Self) void {
    self.allocator.free(self.bytes);
    self.* = undefined;
}

pub const Reference = struct {
    connection: w.Connection,
    namespace: u64,
    request: D.Request,
    record: c.DirectRecord.Reference,

    pub fn validate(self: Reference) !void {
        try self.request.validate();
        try self.connection.validate();
        try self.connection.owner(self.request.operation);
        try self.connection.object(self.request.basis.source.target.interpretation.object);
        try c.Model.nativeId(self.namespace);
        try self.record.validate();
        if (self.record.format != format or !std.meta.eql(self.record.scope.connection, self.connection) or !std.meta.eql(self.record.content, self.request.plan)) return error.InvalidDocumentStatement;
    }

    pub fn operation(self: Reference, client: c.DirectTableClient, command: @FieldType(@FieldType(w.Action, "operation"), "command")) !c.DirectTableClient.OwnedResponse {
        try self.validate();
        if (!std.meta.eql(self.connection, client.connection)) return error.CatalogIdentityConflict;
        const work: c.DirectDocumentData.Work = .{ .rows = self.request };
        if (command == .inspect) return client.call(.{ .document_data = .{ .original = work } });
        const bytes = try c.DirectRecord.read(client.allocator, client, self.record);
        defer client.allocator.free(bytes);
        const encoded = try w.Binary.encode(client.allocator, bytes);
        defer client.allocator.free(encoded.base64);
        return client.call(.{ .document_data = .{ .apply = .{ .work = work, .payload = encoded, .cancel_rows = command == .cancel } } });
    }
};

pub fn stage(self: *const Self, client: c.DirectTableClient, account: [32]u8) !Reference {
    if (!std.meta.eql(self.connection, client.connection)) return error.CatalogIdentityConflict;
    const result: Reference = .{ .connection = self.connection, .namespace = self.namespace, .request = self.request, .record = try c.DirectRecord.stage(client, account, format, self.bytes) };
    try result.validate();
    return result;
}
