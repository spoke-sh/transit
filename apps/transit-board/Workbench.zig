//! Composition only: public catalog reads and the shared SQL read workspace.
const std = @import("std");
const api = @import("transit_board_api");
const sql = @import("transit_sql_client");
const q = @import("transit_query");
pub const Config = struct {
    sql: ?sql.Client.Config = null,
    catalog: ?struct { seed_file: []const u8, connection: q.Values.DirectConnection } = null,
};
pub const Runtime = struct {
    sql: ?sql.ReadWorkspace,
    workbook: ?sql.WorkbookWorkspace,
    sql_lock: std.Io.Mutex = .init,
    workbook_lock: std.Io.Mutex = .init,
    pub fn init(allocator: std.mem.Allocator, io: std.Io, config: Config) Runtime {
        return .{ .sql = if (config.sql) |selected| .{ .allocator = allocator, .io = io, .config = selected } else null, .workbook = if (config.sql) |selected| .{ .allocator = allocator, .io = io, .config = selected } else null };
    }
    pub fn deinit(self: *Runtime) void {
        if (self.sql) |*reader| reader.deinit();
        if (self.workbook) |*book| book.deinit();
    }
};
pub fn catalog(arena: *std.heap.ArenaAllocator, wire: *q.wire.Client, config: Config, request: q.catalog.DirectCatalogRead.Request) !q.catalog.DirectCatalogRead.Response {
    const selected = config.catalog orelse return error.QueryDisabled;
    var key = try q.wire.readKey(arena.allocator(), wire.http.io, selected.seed_file);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&key));
    const caller: q.catalog.DirectTableClient = .{ .allocator = arena.allocator(), .authority = wire, .service = wire, .connection = try selected.connection.native(), .key = key };
    return q.catalog.DirectCatalogRead.apply(arena, caller, request);
}

pub const Inspection = enum {
    actor,
    capture,
    computation,
    pub fn Request(comptime self: Inspection) type {
        return switch (self) {
            .actor => api.ActorRequest,
            .capture => api.CaptureRequest,
            .computation => api.ComputationRequest,
        };
    }
    pub fn Response(comptime self: Inspection) type {
        return switch (self) {
            .actor => api.ActorResponse,
            .capture => api.CaptureResponse,
            .computation => api.ComputationResponse,
        };
    }
};
pub fn inspect(comptime kind: Inspection, arena: *std.heap.ArenaAllocator, wire: *q.wire.Client, config: Config, request: kind.Request()) !kind.Response() {
    const selected = config.catalog orelse return error.QueryDisabled;
    var key = try q.wire.readKey(arena.allocator(), wire.http.io, selected.seed_file);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&key));
    const caller: q.catalog.DirectTableClient = .{ .allocator = arena.allocator(), .authority = wire, .service = wire, .connection = try selected.connection.native(), .key = key };
    return switch (kind) {
        .actor => api.ActorInspection.inspect(arena, caller, request),
        .computation => q.direct.ManagedInspection.apply(arena.allocator(), caller, request),
        .capture => blk: {
            const c = api.CaptureInspection.catalog;
            if (request.definition != c.protocol.Growth.current_definition) return error.IncompatibleDefinition;
            const a = arena.allocator();
            var name_policy: ?u64 = null;
            const capture_state = switch (request.state) {
                .exact => |exact| try c.DirectHostValues.native(c.protocol.DataLifecycle.Definition, a, exact),
                .named => |name| blk_state: {
                    const lookup = try c.DirectKVClient.applyObserved(arena, caller, .{ .lookup = .{ .namespace = name.namespace, .name = name.name } });
                    const meta = lookup.result.lookup orelse return error.MissingExchange;
                    if (meta.retired) return error.MissingExchange;
                    name_policy = lookup.policy_revision;
                    break :blk_state meta.interpretation.interpretation;
                },
            };
            const expected = if (request.expected) |digest| try c.DirectHostValues.native([32]u8, a, digest) else null;
            const evidence = try api.CaptureInspection.inspectOutcome(arena, caller, try c.TableValues.unsigned(request.pid), capture_state, try c.TableValues.unsigned(request.capture_id), expected);
            if (name_policy) |revision| if (revision != evidence.policy_revision) return error.CatalogDenied;
            break :blk api.CaptureResponse.project(a, evidence);
        },
    };
}
