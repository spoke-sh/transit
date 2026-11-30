//! Language-neutral requester. Preparing signed work never submits a cancel.
//! The caller can save it and ask the same registered service for its outcome.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const h = c.DirectHostValues;
const Service = q.RetainedResultService;
const Access = q.RetainedTableResult.Access;
const Slot = q.RetainedTableInput.Slot;
const Revision = q.RegisteredRevision;
const Self = @This();

pub const Config = struct { url: []const u8, connection: c.DirectTableValues.Connection };
pub const Action = union(enum) {
    prepare_revision: Revision.Input,
    publish_revision: []const u8,
    read: struct { slot: h.Value(Slot), cursor: h.Value(Access.Cursor), authority: h.Value(c.DirectReadAuthority), kind: c.DirectReadAuthority.Kind },
    read_pair: struct { slot: h.Value(Slot), cursor: h.Value(Access.Cursor), sources: [2]h.Value(Access.ReadSource) },
    status: struct { slot: h.Value(Slot), sources: []const h.Value(Access.ReadSource) },
    cancel: struct { slot: h.Value(Slot), database: []const u8 },
    send: []const u8,
};
pub const Result = union(enum) { revision: Revision.Prepared, enqueued: h.Value(q.protocol.StreamQueue.AppendReceipt), prepared: []const u8, page: h.Value(Service.Page), phase: q.RetainedTableResult.Phase };

url: []u8,
endpoint: c.client.Client,
connection: c.DirectTableProtocol.Connection,
workspace: []u8,

pub fn init(allocator: std.mem.Allocator, io: std.Io, config: Config, timeout_ms: u32) !Self {
    const connection = try config.connection.native();
    const url = try allocator.dupe(u8, config.url);
    errdefer allocator.free(url);
    var endpoint = c.client.Client.init(allocator, io, url);
    endpoint.timeout_ms = timeout_ms;
    return .{ .connection = connection, .url = url, .endpoint = endpoint, .workspace = try allocator.alloc(u8, q.fuze.LogicalArrow.working_bytes) };
}
pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
    self.endpoint.deinit();
    allocator.free(self.workspace);
    allocator.free(self.url);
    self.* = undefined;
}

pub fn apply(self: *Self, alloc: std.mem.Allocator, authority: *c.client.Client, key: q.protocol.Ed25519.KeyPair, action: Action, dispatched: *bool) !Result {
    const viewer: c.DirectTableClient = .{ .allocator = alloc, .authority = authority, .service = authority, .connection = self.connection, .key = key };
    const request: Service.Request = switch (action) {
        .prepare_revision => |value| return .{ .revision = try Revision.prepare(alloc, viewer, value) },
        .publish_revision => |saved| return .{ .enqueued = try Revision.publish(alloc, viewer, saved, dispatched) },
        .read => |value| read: {
            const slot = try h.native(Slot, alloc, value.slot);
            const cursor = try h.native(Access.Cursor, alloc, value.cursor);
            const access = try Access.read(viewer, slot, cursor, try h.native(c.DirectReadAuthority, alloc, value.authority), value.kind);
            break :read .{ .slot = slot, .access = access, .action = .{ .read = cursor } };
        },
        .read_pair => |value| read: {
            const slot = try h.native(Slot, alloc, value.slot);
            const cursor = try h.native(Access.Cursor, alloc, value.cursor);
            var sources: [2]Access.ReadSource = undefined;
            for (value.sources, &sources) |source, *target| target.* = try h.native(Access.ReadSource, alloc, source);
            break :read .{ .slot = slot, .access = try Access.readPair(viewer, slot, cursor, sources), .action = .{ .read = cursor } };
        },
        .status => |value| status: {
            if (value.sources.len == 0 or value.sources.len > q.fuze.Relational.max_sources) return error.InvalidRelationalSources;
            const slot = try h.native(Slot, alloc, value.slot);
            var sources: [q.fuze.Relational.max_sources]Access.ReadSource = undefined;
            for (value.sources, sources[0..value.sources.len]) |source, *target| target.* = try h.native(Access.ReadSource, alloc, source);
            break :status .{ .slot = slot, .access = try Access.status(viewer, slot, sources[0..value.sources.len]), .action = .status };
        },
        .cancel => |value| cancel: {
            const slot = try h.native(Slot, alloc, value.slot);
            break :cancel .{ .slot = slot, .access = try Access.cancel(viewer, slot, try h.native(u64, alloc, value.database)), .action = .cancel };
        },
        .send => |bytes| {
            if (bytes.len == 0 or bytes.len > Service.max_request) return error.InvalidQueryRequest;
            const req = (try q.protocol.Json.parseFromSliceOwned(Service.Request, alloc, bytes)).value;
            try req.requireRequester(self.connection);
            dispatched.* = req.action == .cancel;
            const reply = try req.send(&self.endpoint);
            defer reply.deinit();
            return switch (reply.value.outcome) {
                .phase => |phase| .{ .phase = phase },
                .page => |page| result: {
                    _ = try page.decode(alloc, self.workspace, req.slot, req.action.read);
                    break :result .{ .page = try h.foreign(Service.Page, alloc, page) };
                },
            };
        },
    };
    return .{ .prepared = try q.protocol.Json.valueAllocBounded(alloc, request, Service.max_request) };
}
