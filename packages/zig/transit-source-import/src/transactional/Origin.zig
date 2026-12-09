//! Signed transactional Exchange origin adapter over `transit_exchange_storage`
//! (`Store`, `Holds` `.consumer`, and `Reader`). Acquires and releases an
//! independent `.consumer` StreamRead hold without disturbing `.caller` holds.
const std = @import("std");
const root = @import("../transactional.zig");
const x = root.storage;
const c = root.data.catalog;
const p = c.protocol;
const r = x.records;
const Store = x.Store;
const Holds = x.Holds;
const Reader = x.Reader;
const Saved = root.Saved;

const Self = @This();

pub const BoundaryHook = struct {
    context: *anyopaque,
    run: *const fn (*anyopaque, []const u8) anyerror!void,
};

pub const Part = struct {
    kind: root.http.Kind,
    bytes: []const u8,
};

pub const Cursor = struct {
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    store: Store,
    saved: Saved,
    response_base: u64,
    direction: r.Direction = .request,
    reader: ?Reader = null,
    done: bool = false,

    pub fn deinit(self: *Cursor) void {
        if (self.reader) |*rd| {
            for (0..16) |_| {
                if (rd.close() catch false) break;
            }
            rd.deinit();
            self.reader = null;
        }
        self.store.deinit();
    }
};

allocator: std.mem.Allocator,
client: c.DirectTableClient,
policy: c.DirectCatalog.Policy,
expected: ?Saved = null,
denied: bool = false,
lose_hold: bool = false,
lose_release: bool = false,
boundary: ?BoundaryHook = null,

fn hit(self: *const Self, name: []const u8) !void {
    if (self.boundary) |hook| try hook.run(hook.context, name);
}

pub fn authorize(self: *Self, saved: Saved) !void {
    if (self.denied) return error.CatalogDenied;
    const expected = self.expected orelse return error.SourceOriginalUnverified;
    if (!std.meta.eql(saved.origin, expected.origin) or
        !std.meta.eql(saved.poll, expected.poll) or
        !std.meta.eql(saved.attempt, expected.attempt))
        return error.SourceOriginalUnverified;

    var store = Store.init(self.allocator, self.client);
    defer store.deinit();
    const state = (try store.stateSnapshot(saved.origin.original)) orelse return error.SourceOriginalUnverified;
    if (state.state.model.retired) return error.ExchangeRetired;
    const outcome = state.state.model.outcome orelse return error.SourceOriginalUnverified;
    if (outcome.disposition != .observed) return error.SourceOriginalUnverified;
    const snap = (try store.snapshot(saved.origin.original)) orelse return error.SourceOriginalUnverified;
    const head_attempt = snap.head.attempt orelse return error.SourceOriginalUnverified;
    if (head_attempt.attempt != saved.attempt.operation) return error.SourceOriginalUnverified;
    if (!std.meta.eql(snap.head.request_seal, @as(?r.Seal, saved.origin.request_seal)) or
        !std.meta.eql(snap.head.response_seal, @as(?r.Seal, saved.origin.response_seal)))
        return error.SourceOriginalUnverified;
}

const GuardContext = struct {
    origin: *Self,
    saved: Saved,
    base: c.storage.PublicationGuard,
};

pub fn guard(
    self: *Self,
    allocator: std.mem.Allocator,
    required: p.Authorization.Guard,
    saved: Saved,
) !c.storage.PublicationGuard {
    const context = try allocator.create(GuardContext);
    context.* = .{
        .origin = self,
        .saved = saved,
        .base = try self.policy.make_guard(self.policy.context, allocator, required, null),
    };
    return .{ .context = context, .acquire = acquireGuard, .release = releaseGuard };
}

fn acquireGuard(raw: *anyopaque) !c.storage.PublicationGuard.Fence {
    const context: *GuardContext = @ptrCast(@alignCast(raw));
    try context.origin.authorize(context.saved);
    return context.base.acquire(context.base.context);
}

fn releaseGuard(raw: *anyopaque) void {
    const context: *GuardContext = @ptrCast(@alignCast(raw));
    context.base.release(context.base.context);
}

fn holdOp(client: c.DirectTableClient, id: u64) p.DataLifecycle.Operation {
    return .{
        .scope = client.connection.scope,
        .principal = client.connection.principal,
        .operation = id,
    };
}

fn holdAccount(saved: Saved) ![32]u8 {
    return r.hash("transit.source.import.tx.hold.account.v1", .{
        .capture = saved.origin.original.capture,
        .token = saved.origin.token,
        .holder = saved.origin.holder,
    });
}

fn readerAccount(saved: Saved) ![32]u8 {
    return r.hash("transit.source.import.tx.reader.account.v1", .{
        .capture = saved.origin.original.capture,
        .token = saved.origin.token,
        .holder = saved.origin.holder,
    });
}

pub fn retain(self: *Self, saved: Saved) !void {
    try self.authorize(saved);
    try self.hit("reservation");

    const account = try holdAccount(saved);
    var holds = Holds.init(self.allocator, self.client);
    defer holds.deinit();
    const key = try holds.stage(.{
        .definition = p.Growth.current_definition,
        .original = saved.origin.original,
        .key = try Store.key(self.client.connection, account, holdOp(self.client, saved.origin.hold_base)),
        .namespace = saved.namespace,
        .base = saved.origin.hold_base,
        .work = .{ .acquire = .{
            .token = saved.origin.token,
            .holder = saved.origin.holder,
            .purpose = .consumer,
            .from = saved.origin.from,
            .cut = saved.origin.cut,
        } },
    });
    for (0..64) |_| {
        switch (try holds.step(key)) {
            .pending => {},
            .complete => break,
            .aborted => return error.ExchangePublicationAborted,
        }
    } else return error.CaptureWorkBudget;

    try self.hit("hold");
    if (self.lose_hold) {
        self.lose_hold = false;
        return error.LostAcknowledgement;
    }
}

pub fn release(self: *Self, saved: Saved) !void {
    if (self.denied) return error.CatalogDenied;
    const expected = self.expected orelse return error.SourceOriginalUnverified;
    if (!std.meta.eql(saved.origin, expected.origin)) return error.SourceOriginalUnverified;

    try self.hit("release_pending");
    const rel_base = saved.origin.hold_base + 64;
    const account = try holdAccount(saved);
    var holds = Holds.init(self.allocator, self.client);
    defer holds.deinit();
    const key = try holds.stage(.{
        .definition = p.Growth.current_definition,
        .original = saved.origin.original,
        .key = try Store.key(self.client.connection, account, holdOp(self.client, rel_base)),
        .namespace = saved.namespace,
        .base = rel_base,
        .work = .{ .release = .{
            .token = saved.origin.token,
            .holder = saved.origin.holder,
        } },
    });
    for (0..64) |_| {
        switch (try holds.step(key)) {
            .pending => {},
            .complete => break,
            .aborted => return error.ExchangePublicationAborted,
        }
    } else return error.CaptureWorkBudget;

    try self.hit("release_accepted");
    if (self.lose_release) {
        self.lose_release = false;
        return error.LostAcknowledgement;
    }
}

fn openDirectionReader(
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    store: *Store,
    saved: Saved,
    direction: r.Direction,
    base: u64,
) !Reader {
    const account = try readerAccount(saved);
    for (0..8) |attempt| {
        const snap = (try store.snapshot(saved.origin.original)) orelse return error.ExchangeUnavailable;
        if (!std.meta.eql(snap.head.request_seal, @as(?r.Seal, saved.origin.request_seal)) or
            !std.meta.eql(snap.head.response_seal, @as(?r.Seal, saved.origin.response_seal)))
            return error.SourceOriginalUnverified;
        const rd_saved = try Reader.prepare(store, snap, direction, saved.namespace, account, base + attempt * 32);
        var reader = try Reader.init(allocator, client, rd_saved);
        errdefer reader.deinit();
        try reader.stage();
        var conflicted = false;
        for (0..16) |_| {
            const opened = reader.open() catch |err| {
                if (err == error.Conflict) {
                    conflicted = true;
                    break;
                }
                return err;
            };
            if (opened) return reader;
        }
        if (!conflicted) return error.CaptureWorkBudget;
        for (0..16) |_| {
            if (try reader.close()) break;
        }
        reader.deinit();
    }
    return error.Conflict;
}

pub fn openPass(self: *Self, saved: Saved, pass_attempt: u64) !Cursor {
    try self.authorize(saved);
    const pass_base = saved.origin.read_base + pass_attempt * 512;
    var store = Store.init(self.allocator, self.client);
    errdefer store.deinit();
    const req_reader = try openDirectionReader(self.allocator, self.client, &store, saved, .request, pass_base);
    return .{
        .allocator = self.allocator,
        .client = self.client,
        .store = store,
        .saved = saved,
        .response_base = pass_base + 256,
        .direction = .request,
        .reader = req_reader,
    };
}

pub fn readPart(self: *Self, cursor: *Cursor, buffer: []u8) !?Part {
    if (self.denied) return error.CatalogDenied;
    if (cursor.done) return null;

    while (true) {
        if (cursor.reader == null) {
            if (cursor.direction == .request) {
                cursor.direction = .response;
                cursor.reader = try openDirectionReader(
                    cursor.allocator,
                    cursor.client,
                    &cursor.store,
                    cursor.saved,
                    .response,
                    cursor.response_base,
                );
            } else {
                cursor.done = true;
                return null;
            }
        }

        const page = try cursor.reader.?.next(cursor.allocator);
        defer if (page.member != null) cursor.allocator.free(page.bytes);
        const dir_complete = page.complete;
        const member = page.member;
        if (dir_complete) {
            defer {
                cursor.reader.?.deinit();
                cursor.reader = null;
            }
            for (0..16) |_| {
                if (try cursor.reader.?.close()) break;
            } else return error.CaptureWorkBudget;
        }

        if (member) |m| {
            const kind = std.enums.fromInt(root.http.Kind, m.kind) orelse return error.InvalidHttpCapture;
            if (page.bytes.len > buffer.len) return error.InvalidHttpCapture;
            @memcpy(buffer[0..page.bytes.len], page.bytes);
            return .{
                .kind = kind,
                .bytes = buffer[0..page.bytes.len],
            };
        }
    }
}

pub fn closePass(_: *Self, cursor: *Cursor) void {
    cursor.deinit();
}
