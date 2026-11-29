//! Owned database Document calls and canonical original submission recovery.
const std = @import("std");
const c = @import("root.zig");
const p = c.protocol;
const D = c.DirectDocumentData;
const w = c.DirectTableProtocol;
pub const Action = D.Request;
pub const Result = D.Result;

pub fn call(client: c.DirectTableClient, action: Action) !c.DirectTableClient.OwnedResponse {
    return client.call(.{ .document_data = action });
}

pub fn apply(output: *std.heap.ArenaAllocator, client: c.DirectTableClient, action: Action) !Result {
    const response = try call(client, action);
    defer response.deinit();
    return c.client.LocalEndpoint.clone(output.allocator(), response.value.result.document_data);
}

pub const Source = struct {
    pub const Action = c.DirectDocumentSourceService.Request;
    pub const Result = c.DirectDocumentSourceService.Result;

    pub fn apply(output: *std.heap.ArenaAllocator, client: c.DirectTableClient, action: Source.Action) !Source.Result {
        const response = try client.call(.{ .document_source = action });
        defer response.deinit();
        return c.client.LocalEndpoint.clone(output.allocator(), response.value.result.document_source);
    }
};

pub const Saved = struct {
    definition: p.Growth.Definition,
    connection: w.Connection,
    work: D.Work,
    payload: ?w.Binary,

    pub fn request(self: Saved) Action {
        return .{ .apply = .{ .work = self.work, .payload = self.payload } };
    }
    pub fn validate(self: Saved, scratch: std.mem.Allocator) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.connection.validate();
        try self.connection.object(self.work.target().interpretation.object);
        try self.request().validate(self.connection.principal, self.connection.scope);
        if (self.payload) |wire| {
            const bytes = try wire.decode(scratch, w.max_work_bytes);
            defer scratch.free(bytes);
            if (!std.meta.eql(c.storage.LogBatch.content(bytes), self.work.content().?)) return error.InvalidDocumentMutation;
        }
    }
    pub fn save(self: Saved, allocator: std.mem.Allocator) ![]u8 {
        try self.validate(allocator);
        return p.Json.valueAllocBounded(allocator, self, w.max_request_bytes);
    }
    pub fn load(allocator: std.mem.Allocator, bytes: []const u8) !std.json.Parsed(Saved) {
        if (bytes.len > w.max_request_bytes) return error.TablePayloadTooLarge;
        const value = try p.Json.parseFromSliceOwned(Saved, allocator, bytes);
        errdefer value.deinit();
        const canonical = try value.value.save(allocator);
        defer allocator.free(canonical);
        if (!std.mem.eql(u8, canonical, bytes)) return error.InvalidDocumentMutation;
        return value;
    }
};
