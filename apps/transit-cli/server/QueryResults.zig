//! Loopback result listener for a registered finite-query Queue. Each slot owns
//! its transport, decode workspace and scratch. The queue worker keeps its own.
const std = @import("std");
const q = @import("transit_query");
const http = @import("transit_http_server");
const Hosts = @import("Hosts.zig");
const Service = q.direct.RetainedResultService;
const Result = q.direct.RetainedTableResult;
const Direct = q.catalog.DirectTableClient;

const Slot = struct {
    busy: std.atomic.Value(bool) = .init(false),
    wire: q.wire.Client,
    scratch: std.heap.ArenaAllocator,
    reader: ?Result.Reader = null,
};

const Context = struct {
    registration: q.direct.RetainedTableQueue,
    worker: Direct,
    hosts: []const []const u8,
    slots: [2]Slot,

    pub fn connectionError(self: *Context, err: anyerror, started: bool) void {
        if (started) if (self.worker.authority.observer) |observer| observer.event(.{ .name = "query.result.transport", .level = .warn, .outcome = .failed, .error_type = @errorName(err) });
    }

    pub fn handle(self: *Context, _: std.Io, _: std.mem.Allocator, request: *std.http.Server.Request) !void {
        if (request.head.method != .POST or !std.mem.eql(u8, request.head.target, Service.route)) return http.respond(request, .not_found, "{\"err\":\"NotFound\"}");
        if (!Hosts.allows(self.hosts, (try http.header(request, "host")) orelse "") or try http.header(request, "origin") != null) return http.respond(request, .forbidden, "{\"err\":\"Forbidden\"}");
        const slot = for (&self.slots) |*slot| {
            if (!slot.busy.swap(true, .acquire)) break slot;
        } else return http.respond(request, .service_unavailable, "{\"err\":\"HttpCapacity\"}");
        defer slot.busy.store(false, .release);
        defer _ = slot.scratch.reset(.retain_capacity);
        const allocator = slot.scratch.allocator();
        const body = request.readerExpectNone(&.{}).allocRemaining(allocator, .limited(Service.max_request)) catch return http.respond(request, .bad_request, "{\"err\":\"InvalidRequest\"}");
        const parsed = q.protocol.Json.parseFromSliceOwned(Service.Request, allocator, body) catch return http.respond(request, .bad_request, "{\"err\":\"InvalidRequest\"}");
        if (slot.reader == null) {
            var worker = self.worker;
            worker.authority = &slot.wire;
            worker.service = &slot.wire;
            slot.reader = try Result.Reader.init(.{ .worker = worker, .slot = parsed.value.slot });
        }
        const value = parsed.value.execute(self.registration, &slot.reader.?, &slot.scratch) catch |err| return failure(request, &slot.wire, parsed.value.action, err);
        const bytes = try q.protocol.Json.valueAllocBounded(allocator, value, Service.max_response);
        // Authorization remains current through output encoding, including a
        // repeated empty terminal observation and an already decided cancel.
        parsed.value.access.check(&slot.wire, parsed.value.slot, parsed.value.action) catch |err| return failure(request, &slot.wire, parsed.value.action, err);
        try http.respond(request, .ok, bytes);
    }
};

fn failure(request: *std.http.Server.Request, wire: *q.wire.Client, action: Result.Access.Action, err: anyerror) !void {
    if (wire.observer) |observer| observer.event(.{ .name = "query.result.request", .operation = @tagName(action), .level = .warn, .outcome = .failed, .error_type = @errorName(err) });
    if (wire.contended(err)) return http.respond(request, .conflict, "{\"err\":\"Conflict\"}");
    if (q.wire.Client.unavailable(err)) return http.respond(request, .service_unavailable, "{\"err\":\"AuthorityUnavailable\"}");
    return switch (err) {
        error.AccessDenied, error.QueryDenied, error.Forbidden => http.respond(request, .forbidden, "{\"err\":\"Forbidden\"}"),
        error.QueryCancelled, error.QueryClosed, error.QueryRejected => http.respond(request, .gone, "{\"err\":\"QueryClosed\"}"),
        error.QueryNotFound => http.respond(request, .not_found, "{\"err\":\"NotFound\"}"),
        error.IncompleteQueryResult, error.IncompleteSource => http.respond(request, .conflict, "{\"err\":\"Conflict\"}"),
        error.OutOfMemory => http.respond(request, .service_unavailable, "{\"err\":\"AuthorityUnavailable\"}"),
        else => http.respond(request, .bad_request, "{\"err\":\"InvalidRequest\"}"),
    };
}

pub fn serve(init: std.process.Init, port: u16, allowed_hosts: []const []const u8, listener: *std.Io.net.Server, registration: q.direct.RetainedTableQueue, worker: Direct) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    var ctx: Context = .{ .worker = worker, .registration = registration, .hosts = try Hosts.list(arena.allocator(), port, allowed_hosts), .slots = undefined };
    for (&ctx.slots) |*slot| {
        slot.* = .{ .wire = q.wire.Client.init(init.gpa, init.io, worker.authority.url), .scratch = .init(init.gpa) };
        slot.wire.timeout_ms = worker.authority.timeout_ms;
        slot.wire.observer = worker.authority.observer;
    }
    defer for (&ctx.slots) |*slot| {
        if (slot.reader) |*reader| reader.deinit();
        slot.scratch.deinit();
        slot.wire.deinit();
    };
    try http.serve(init.io, init.gpa, listener, .{ .connections = 4, .requests = 2, .control_requests = 1, .request_timeout_ms = worker.authority.timeout_ms, .header_timeout_ms = @min(1000, worker.authority.timeout_ms), .requests_per_connection = 64 }, &ctx);
}
