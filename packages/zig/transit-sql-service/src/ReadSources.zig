//! Optional source recovery is composed above the SQL database runtime.
const std = @import("std");
const g = @import("root.zig");
pub fn attach(runtime: *g.DatabaseRuntime, directory: std.Io.Dir, sources: []const g.Configuration.Source) !void {
    try runtime.attachReadCache(directory, .{ .context = @ptrCast(sources.ptr), .len = sources.len, .resolve = resolve });
}
fn resolve(context: *const anyopaque, index: usize, allocator: std.mem.Allocator, io: std.Io, transport: *g.wire.Client) !?g.catalog.DirectTableClient {
    const sources: [*]const g.Configuration.Source = @ptrCast(@alignCast(context));
    const source = sources[index];
    const connection = switch (source.route) {
        inline .document_revision, .kv_prefix => |r| r.connection,
        .workspace => |r| workspace: {
            if (r.workspace.source.source != .table) return null;
            var scratch = std.heap.ArenaAllocator.init(allocator);
            defer scratch.deinit();
            const definition = try r.workspace.source.native(scratch.allocator());
            break :workspace try definition.source.table.connectionFor(r.connection.realm, r.connection.principal, r.connection.role);
        },
    };
    const key = try g.wire.readKey(allocator, io, source.key_file);
    return .{ .allocator = allocator, .authority = transport, .service = transport, .connection = connection, .key = key };
}
