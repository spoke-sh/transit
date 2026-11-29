//! Private finite query host over signed data operations.
const std = @import("std");
const q = @import("transit_query");
const c = @import("transit_catalog");
const Job = q.direct.RetainedTableJob;
const Config = struct {
    definition: q.protocol.Growth.Definition,
    url: []const u8,
    seed_file: []const u8,
    binding: Job.Binding,
    admission: ?c.DirectReadDelegation = null,
    vector: ?Job.VectorAdmission = null,
    request_timeout_ms: u32 = 5000,
};

pub fn run(init: std.process.Init, diagnostics: *q.wire.observability.telemetry.Runtime, path: []const u8) !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, path, init.arena.allocator(), .limited(16384));
    const config = (try q.protocol.Json.parseFromSliceOwned(Config, init.arena.allocator(), bytes)).value;
    if (config.definition != q.protocol.Growth.current_definition) return error.IncompatibleDefinition;
    if (config.request_timeout_ms == 0 or config.request_timeout_ms > 60000) return error.InvalidConfiguration;
    var key = try q.wire.readKey(init.gpa, init.io, config.seed_file);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&key));
    var native = q.wire.Client.init(init.gpa, init.io, config.url);
    defer native.deinit();
    native.timeout_ms = config.request_timeout_ms;
    native.observer = diagnostics;
    var data = q.wire.Client.init(init.gpa, init.io, config.url);
    defer data.deinit();
    data.timeout_ms = config.request_timeout_ms;
    data.observer = diagnostics;
    const client: c.DirectTableClient = .{ .allocator = init.gpa, .authority = &native, .service = &data, .connection = config.binding.connection, .key = key };
    const outcome = try Job.runIn(client, config.binding, config.admission, config.vector, .{ .io = init.io, .path = std.fs.path.dirname(path) orelse "." });
    diagnostics.event(.{ .name = "transit.query.retained_job", .operation = @tagName(outcome), .realm = client.connection.scope.realm });
}
