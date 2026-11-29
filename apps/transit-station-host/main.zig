//! A small native port host. Protocol/behavior logic remains in the shared C
//! exports; host-language adapters only schedule and frame calls to these APIs.
const std = @import("std");
const abi = @import("station_abi");
const raw = @import("client_abi");
const client_module = @import("transit_client");
const fuze = @import("transit_fuze");
const host = abi.host;
const telemetry = client_module.observability.telemetry;
pub const std_options: std.Options = .{ .log_level = .err };

pub fn main(init: std.process.Init) !void {
    const status = telemetry.runService(init, "transit-station-host", .info, run);
    if (status != 0) std.process.exit(status);
}
const readSeed = raw.host.readSeed;
const respond = raw.host.respond;
fn run(init: std.process.Init, diagnostics: *telemetry.Runtime) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) return error.ExpectedHostConfiguration;
    const config_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], init.gpa, .limited(raw.host.max_config_bytes));
    defer init.gpa.free(config_bytes);
    const parsed = try abi.protocol.Json.parseFromSlice(host.Config, init.gpa, config_bytes);
    defer parsed.deinit();
    const config = parsed.value;
    try config.validateProfiles();
    var catalog_client: ?*abi.catalog_client.Client = null;
    defer abi.Api.station_catalog_destroy(catalog_client);
    if (config.catalog_client) |options| {
        var seed = try readSeed(init, config.seed_file orelse return error.MissingSeedFile);
        defer std.crypto.secureZero(u8, &seed);
        const json = try abi.protocol.Json.valueAlloc(init.gpa, options);
        defer init.gpa.free(json);
        const url = config.url.?;
        if (abi.Api.station_catalog_create(1, url.ptr, url.len, &seed, json.ptr, json.len, &catalog_client) != .ok) return error.InvalidHostConfiguration;
        abi.catalog_client.observe(catalog_client.?, diagnostics);
    }
    var query_client: ?*abi.query_client.Client = null;
    defer abi.Api.station_unified_query_destroy(query_client);
    if (config.query_client) |options| {
        var seed = try readSeed(init, config.seed_file orelse return error.MissingSeedFile);
        defer std.crypto.secureZero(u8, &seed);
        const json = try std.json.Stringify.valueAlloc(init.gpa, options, .{});
        defer init.gpa.free(json);
        const url = config.url.?;
        if (abi.Api.station_unified_query_create(1, url.ptr, url.len, &seed, json.ptr, json.len, &query_client) != .ok) return error.InvalidHostConfiguration;
        abi.query_client.observe(query_client.?, diagnostics);
    }
    var client: ?*raw.Client = null;
    defer raw.Api.transit_client_destroy(client);
    if (config.url) |url| {
        if (raw.Api.transit_client_create(1, url.ptr, url.len, config.timeout_ms, &client) != .ok) return error.InvalidHostConfiguration;
        raw.observe(client.?, diagnostics);
    }
    var input_buffer: [16384]u8 = undefined;
    var input = std.Io.File.stdin().reader(init.io, &input_buffer);
    var output_buffer: [8192]u8 = undefined;
    var output = std.Io.File.stdout().writerStreaming(init.io, &output_buffer);
    var negotiated = false;
    while (try host.readLine(init.gpa, &input.interface, host.lineBytes(catalog_client != null))) |line| {
        defer init.gpa.free(line);
        var arena = std.heap.ArenaAllocator.init(init.gpa);
        defer arena.deinit();
        if (catalog_client != null) fuze.Types.Json.preflight(line, .{ .bytes = host.catalog_line_bytes, .depth = 97, .tokens = 1024 * 1024, .fields = 256 }) catch |err| {
            try catalogInputFailure(&output.interface, err);
            continue;
        };
        const request = abi.protocol.Json.parseFromSlice(host.Request, arena.allocator(), line) catch |err| {
            if (catalog_client != null) {
                try catalogInputFailure(&output.interface, err);
            } else try respond(&output.interface, 1, try std.json.Stringify.valueAlloc(arena.allocator(), .{ .err = @errorName(err) }, .{}));
            continue;
        };
        defer request.deinit();
        if (request.value == .shutdown) {
            abi.Api.station_unified_query_destroy(query_client);
            query_client = null;
            abi.Api.station_catalog_destroy(catalog_client);
            catalog_client = null;
            raw.Api.transit_client_destroy(client);
            client = null;
            try respond(&output.interface, 0, "{\"closed\":true}");
            return;
        }
        if (request.value == .hello) {
            if (request.value.hello.definition != abi.protocol.Growth.current_definition) return error.IncompatibleDefinition;
            negotiated = true;
        } else if (!negotiated) {
            try respond(&output.interface, @backingInt(abi.Status.incompatible_version), "null");
            continue;
        }
        process(init, query_client, catalog_client, client, request.value, arena.allocator(), &output.interface) catch |err| {
            try respond(&output.interface, 1, try std.json.Stringify.valueAlloc(arena.allocator(), .{ .err = @errorName(err) }, .{}));
        };
    }
}
fn catalogInputFailure(out: *std.Io.Writer, cause: anyerror) !void {
    var buffer: ?*abi.Buffer = null;
    defer abi.Api.station_buffer_destroy(buffer);
    const status = abi.catalog_client.invalidEnvelope(cause, &buffer);
    try respond(out, @backingInt(status), if (buffer) |owned| abi.Api.station_buffer_data(owned)[0..abi.Api.station_buffer_size(owned)] else "null");
}
fn process(init: std.process.Init, query_client: ?*abi.query_client.Client, catalog_client: ?*abi.catalog_client.Client, client: ?*raw.Client, request: host.Request, allocator: std.mem.Allocator, out: *std.Io.Writer) !void {
    var buffer: ?*abi.Buffer = null;
    defer abi.Api.station_buffer_destroy(buffer);
    const status: abi.Status = switch (request) {
        .shutdown => return error.ShutdownRequiresOwner,
        .hello => return respond(out, 0, try abi.protocol.Json.valueAlloc(allocator, host.Identity{})),
        .http_codec => |action| blk: {
            const json = try abi.protocol.Json.valueAlloc(allocator, action);
            break :blk abi.Api.station_http_codec(json.ptr, json.len, &buffer);
        },
        .unified_query_codec => |action| blk: {
            const json = try abi.protocol.Json.valueAlloc(allocator, action);
            break :blk abi.Api.station_unified_query_codec(json.ptr, json.len, &buffer);
        },
        .logical_codec => |action| blk: {
            const json = try abi.protocol.Json.valueAlloc(allocator, action);
            break :blk abi.Api.station_logical_codec(json.ptr, json.len, &buffer);
        },
        .unified_query => |action| blk: {
            const json = try abi.protocol.Json.valueAlloc(allocator, action);
            break :blk if (query_client) |pointer| abi.Api.station_unified_query_call(pointer, json.ptr, json.len, &buffer) else .not_ready;
        },
        .capture => |action| blk: {
            const json = try abi.protocol.Json.valueAlloc(allocator, action);
            break :blk if (catalog_client) |pointer| abi.Api.station_capture_call(pointer, json.ptr, json.len, &buffer) else .not_ready;
        },
        .replay => |action| blk: {
            const json = try abi.protocol.Json.valueAlloc(allocator, action);
            break :blk if (catalog_client) |pointer| abi.Api.station_replay_call(pointer, json.ptr, json.len, &buffer) else .not_ready;
        },
        .behavior => |action| blk: {
            const json = try abi.protocol.Json.valueAlloc(allocator, action);
            break :blk if (catalog_client) |pointer| abi.Api.station_behavior_call(pointer, json.ptr, json.len, &buffer) else .not_ready;
        },
        .catalog => |action| blk: {
            const json = try abi.protocol.Json.valueAlloc(allocator, action);
            break :blk if (catalog_client) |pointer| abi.Api.station_catalog_call(pointer, json.ptr, json.len, &buffer) else .not_ready;
        },
        .document_codec => |action| blk: {
            const json = try abi.protocol.Json.valueAlloc(allocator, action);
            break :blk abi.Api.station_document_codec(json.ptr, json.len, &buffer);
        },
        .grpc_codec => |action| blk: {
            const json = try abi.protocol.Json.valueAlloc(allocator, action);
            break :blk abi.Api.station_grpc_codec(json.ptr, json.len, &buffer);
        },
        .arrow_cell => |arrow| blk: {
            if (arrow.ipc.len > abi.arrow_cell_bytes * 2) return error.InvalidArrowResult;
            var bytes: [abi.arrow_cell_bytes]u8 = undefined;
            const decoded = try std.fmt.hexToBytes(&bytes, arrow.ipc);
            break :blk abi.Api.station_arrow_cell(decoded.ptr, decoded.len, arrow.row, arrow.column, &buffer);
        },
        .frame => |frame| abi.Api.station_frame_encode(frame.kind, try std.fmt.parseInt(u64, frame.correlation, 10), frame.payload.slice().ptr, frame.payload.len, &buffer),
        .prepare => |prepare| if (client) |pointer| return raw.host.process(init, pointer, .{ .prepare = prepare }, allocator, out) else .not_ready,
        .call => |frozen| if (client) |pointer| return raw.host.process(init, pointer, .{ .call = frozen }, allocator, out) else .not_ready,
        .metadata => |frozen| if (client) |pointer| return raw.host.process(init, pointer, .{ .metadata = frozen }, allocator, out) else .not_ready,
        .client_capabilities => if (client) |pointer| return raw.host.process(init, pointer, .{ .capabilities = {} }, allocator, out) else .not_ready,
    };
    try respond(out, @backingInt(status), if (buffer) |ptr| abi.Api.station_buffer_data(ptr)[0..abi.Api.station_buffer_size(ptr)] else "null");
}
