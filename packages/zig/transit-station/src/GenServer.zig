//! Shared host-pumped behavior loop. Exact pending mutations always precede
//! another handler. Growing handlers read bounded keys through a captured view.
const std = @import("std");
const client = @import("transit_client");
const p = client.protocol;
const Frame = @import("station_frame");
const GenServer = @This();
const Session = client.Session;
const Turn = @import("Turn.zig");
const Resource = p.Growth.Resource;
session: Session,
association: p.Value,
pending: ?Session.Pending = null,
pending_kind: PendingKind = .permit,
failure_policy: enum { block_input, stop } = .block_input,
/// Optional application admission before frame decoding/framework dispatch.
/// Return true after recording a bounded durable rejection to consume the
/// input. It cannot bypass current ownership, view checks or turn budgets.
/// Provision and initialize the behavior before exposing untrusted ingress.
input_guard: ?InputGuard = null,
/// Owned confirmation of the most recent successful dispatch. A foreign
/// host must copy/record it before driving another dispatch.
confirmation: ?Confirmation = null,
delivery: ?Session.Delivery = null,
resource: ?Resource = null,
view_id: ?u64 = null,
// Explicit read dependencies, independent of the writable association. These
// bounded host selections are opened before dispatch, through ordinary pending
// control requests. Call setReadResources only between inputs.
read_resources: [p.Growth.turn_views - 1]?u64 = @splat(null),
read_view_ids: [p.Growth.turn_views - 1]?u64 = @splat(null),
opening_read: ?u8 = null,
blocked: bool = false,
handler_error: ?anyerror = null,
ready: ?Turn = null,
initializing: bool = false,
/// Growing result work borrows this bounded workspace and cancellation
/// flag. Neither may move or be released while the host can poll it.
query: ?@import("QueryDelivery.zig").Context = null,

pub const Step = enum { idle, progress, committed, blocked };
pub const Poll = enum { idle, progress, ready, committed, blocked };
pub const PendingKind = enum { permit, open, commit };
pub const Confirmation = struct { kind: PendingKind, input: u64, receipt: p.Receipt };
pub const Handler = struct {
    context: ?*anyopaque = null,
    initialize: ?*const fn (?*anyopaque, *Turn) anyerror!void = null,
    handle: *const fn (?*anyopaque, *Turn, Frame) anyerror!void,
};
pub const InputGuard = struct {
    context: ?*anyopaque = null,
    reject: *const fn (?*anyopaque, *Turn) anyerror!bool,
};
pub const descriptor_key = p.Value.init("\x00station") catch unreachable;
pub const descriptor = p.Value.init("station.genserver.v1") catch unreachable;

pub fn init(session: Session, association: []const u8) !GenServer {
    const name = try p.Value.init(association);
    try p.State.key(name);
    return .{ .session = session, .association = name };
}

pub fn setReadResources(self: *GenServer, resources: []const u64) !void {
    if (self.pending != null or self.delivery != null or self.ready != null) return error.PendingOperation;
    if (resources.len > self.read_resources.len) return error.StateViewBudgetExceeded;
    var selection: @TypeOf(self.read_resources) = @splat(null);
    for (resources, 0..) |resource, i| {
        if (resource == 0 or resource > p.max_counter) return error.InvalidStateView;
        for (resources[0..i]) |previous| if (resource == previous) return error.InvalidStateView;
        selection[i] = resource;
    }
    self.read_resources = selection;
}

/// The proposed read deadline is checked by authority, never accepted as a
/// substitute for it. The host supplies time outside the deterministic handler.
pub fn step(self: *GenServer, handler: Handler, read_deadline_ms: u64) !Step {
    return switch (try self.poll(read_deadline_ms)) {
        .idle => .idle,
        .progress => .progress,
        .committed => .committed,
        .blocked => .blocked,
        .ready => blk: {
            var failure: ?anyerror = null;
            if (self.initializing) if (handler.initialize) |initialize| initialize(handler.context, &self.ready.?) catch |err| {
                failure = err;
            };
            if (failure == null) handler.handle(handler.context, &self.ready.?, try Frame.decode(self.ready.?.delivery.input.value)) catch |err| {
                failure = err;
            };
            try self.finish(failure);
            break :blk .progress;
        },
    };
}
/// The same turn machine exposed to foreign hosts. Polling does not acknowledge
/// an application input; finish explicitly freezes its private proposal.
pub fn poll(self: *GenServer, read_deadline_ms: u64) !Poll {
    if (self.pending != null) return self.dispatchPending();
    return self.prepare(read_deadline_ms);
}

/// Advance reads/private preparation only. When pending is present the
/// host can persist its exact bytes before explicitly dispatching it.
/// This includes control requests and internal framework turns.
pub fn prepare(self: *GenServer, read_deadline_ms: u64) !Poll {
    if (self.ready != null) return .ready;
    if (self.blocked) return .blocked;
    if (self.pending != null) return .progress;
    if (self.delivery == null) {
        self.delivery = (try self.session.receive()) orelse return .idle;
        if (self.delivery.?.needs_permit) {
            self.pending = try self.session.prepareBegin(self.delivery.?);
            self.pending_kind = .permit;
            return .progress;
        }
    }
    if (self.resource == null) {
        const id = self.resolveAssociation() catch |err| {
            if (err == error.Conflict and self.session.client.last_rejection == .QueryExpired) return .progress;
            return err;
        };
        const resource = (try self.session.client.query(.{ .realm = self.session.realm, .principal = self.session.principal, .kind = .{ .resource = id } }, self.session.key)).body.resource;
        if (resource.id != id or resource.writer != self.session.pid) return error.InvalidStateAssociation;
        self.resource = resource;
    }
    if (self.view_id == null) {
        // An expired view may already have consumed a principal sequence.
        // Reobserve this same durable input before preparing a new view;
        // unresolved signed opens still take dispatchPending above.
        const delivery = try self.freshDelivery();
        var deadline = read_deadline_ms;
        if (self.resource.?.deadline_ms) |limit| deadline = @min(deadline, limit);
        if (delivery.settle_before_ms) |limit| {
            deadline = @min(deadline, limit);
        }
        self.pending = try self.session.prepareView(delivery, self.resource.?, deadline);
        self.pending_kind = .open;
        self.opening_read = null;
        return .progress;
    }
    for (self.read_resources, 0..) |slot, i| if (slot) |id| {
        if (id == self.resource.?.id or self.read_view_ids[i] != null) continue;
        const resource = (try self.session.client.query(.{ .realm = self.session.realm, .principal = self.session.principal, .kind = .{ .resource = id } }, self.session.key)).body.resource;
        if (resource.id != id or resource.phase != .active) return error.InvalidStateView;
        var deadline = read_deadline_ms;
        if (resource.deadline_ms) |limit| deadline = @min(deadline, limit);
        const delivery = try self.freshDelivery();
        if (delivery.settle_before_ms) |limit| deadline = @min(deadline, limit);
        self.pending = try self.session.prepareView(delivery, resource, deadline);
        self.pending_kind = .open;
        self.opening_read = @intCast(i);
        return .progress;
    };
    self.prepareTurn() catch |err| {
        // Restart an expired read before any handler or mutation runs.
        if (err == error.Conflict and self.session.client.last_rejection == .QueryExpired) return .progress;
        return err;
    };
    self.ready.?.resource_deadline_ms = self.resource.?.deadline_ms;
    self.handler_error = null;
    self.initializing = (self.ready.?.read(descriptor_key) catch |err| {
        self.ready = null;
        return err;
    }) == null;
    const internal = self.preprocess(&self.ready.?) catch |err| {
        if (err == error.Cancelled) {
            // Local cancellation before submission is not a failed
            // durable handler. Keep pending mutations on their normal
            // reconciliation path; only this unsent candidate is lost.
            self.ready = null;
            return err;
        }
        try self.finish(err);
        return .progress;
    };
    if (internal) {
        try self.finish(if (self.initializing) error.UninitializedBehavior else null);
        return .progress;
    }
    return .ready;
}

/// Exactly one attempt; any failure leaves the frozen mutation intact.
pub fn dispatchPending(self: *GenServer) !Poll {
    const pending = if (self.pending) |*value| value else return error.NoPendingOperation;
    self.confirmation = null;
    const receipt = pending.submit(self.session.client) catch |err| {
        if (err == error.Conflict and self.pending_kind == .commit and self.session.client.last_rejection == .AuthorizationSubjectDenied) {
            // The native rejection proves this exact proposal has no receipt.
            // Re-run the same durable input to record its current disposition.
            // An uncertain send or denied receipt never reaches this branch.
            self.pending = null;
            self.handler_error = null;
            return .progress;
        }
        return err;
    };
    self.confirmation = .{ .kind = self.pending_kind, .input = self.delivery.?.input.position, .receipt = receipt };
    self.pending = null;
    switch (self.pending_kind) {
        .permit => self.delivery = null,
        .open => {
            if (self.opening_read) |index| self.read_view_ids[index] = receipt.position else self.view_id = receipt.position;
            self.opening_read = null;
        },
        .commit => {
            self.delivery = null;
            self.resource = null;
            self.view_id = null;
            self.read_view_ids = @splat(null);
            if (self.handler_error != null) {
                self.blocked = true;
                return .blocked;
            }
            return .committed;
        },
    }
    return .progress;
}

/// A host may renew an open only after the authority definitively rejects it
/// and its proposed read window has elapsed. Clock passage alone never settles
/// an uncertain command. This preserves the durable input, reobserves current
/// metadata/sequence on preparation, and cannot discard a pending turn commit.
pub fn retryExpiredOpen(self: *GenServer, failure: anyerror, now_ms: u64) bool {
    if (failure != error.Rejected or self.session.client.last_rejection != .DeadlineExpired or self.pending_kind != .open) return false;
    const pending = self.pending orelse return false;
    if (pending.signed.request.command != .open_view or pending.signed.request.command.open_view.deadline_ms > now_ms) return false;
    self.pending = null;
    self.resource = null;
    self.opening_read = null;
    return true;
}

/// Discard only unsent private work. An unresolved signed mutation can
/// never be abandoned through this API, including control operations.
pub fn discard(self: *GenServer) !void {
    if (self.pending != null) return error.PendingOperation;
    if (self.ready == null) return error.NoPreparedTurn;
    self.ready = null;
    self.handler_error = null;
}

pub fn finish(self: *GenServer, failure: ?anyerror) !void {
    const turn = if (self.ready) |*value| value else return error.NoPreparedTurn;
    if (turn.read_error) |err| {
        // No proposal was sent. Drop all private writes and rerun reads against
        // this view on a later poll; never manufacture an application failure.
        self.ready = null;
        return err;
    }
    self.handler_error = failure;
    if (self.handler_error == null) turn.validate() catch |err| {
        self.handler_error = err;
    };
    if (self.handler_error) |err| if (self.failure_policy == .stop) {
        try self.discard();
        return err;
    };
    if (self.handler_error != null) turn.decision = .{ .views = turn.decision.views, .current_views = turn.decision.current_views, .failed = true };
    self.pending = try self.session.prepareCommit(turn.delivery, turn.decision);
    self.pending_kind = .commit;
    self.ready = null;
}

fn preprocess(self: *GenServer, turn: *Turn) !bool {
    if (try turn.read(descriptor_key)) |stored| {
        if (!stored.eql(descriptor)) return error.UnsupportedBehavior;
    } else {
        try turn.write(descriptor_key, descriptor);
    }
    if (self.input_guard) |guard| if (try guard.reject(guard.context, turn)) return true;
    const frame = try Frame.decode(turn.delivery.input.value);
    if (try @import("Waiting.zig").dispatch(turn, frame)) return true;
    {
        if (self.query) |context| {
            if (try @import("QueryDelivery.zig").dispatch(turn, frame, context)) return true;
        } else {
            switch (frame.kind) {
                .result_chunk, .result_complete, .result_ack, .result_failed => return error.UnsupportedQuery,
                else => {},
            }
        }
    }
    if (frame.kind == .reply) switch (try turn.acceptReply()) {
        .accepted => {},
        .closed => {
            // Record a disposition in the same ordered turn. This is not an
            // application callback or reopening of a completed wait.
            try turn.write(try p.Value.init("\x00disposition"), try p.Value.init("station.closed-reply.v1"));
            return true;
        },
    };
    return false;
}

fn resolveAssociation(self: *GenServer) !u64 {
    const association = (try self.session.association(self.association)) orelse return error.MissingStateAssociation;
    if (!association.required) return error.RequiredStateAssociation;
    return association.resource;
}
fn prepareTurn(self: *GenServer) !void {
    const page = try self.session.readView(self.view_id.?, descriptor_key, null);
    const view = page.view orelse return error.InvalidAuthorityResponse;
    if (view.resource != self.resource.?.id) return error.InvalidAuthorityResponse;
    const fresh = try self.freshDelivery();
    self.ready = try Turn.init(fresh, view, .{ .context = self, .cache_reads = true, .read = readKey, .many = readMany, .page = readPage, .blocks = readBlocks, .version = readVersion, .version_entries = readVersionEntries, .authorization = readAuthorization, .authorization_binding = readAuthorizationBinding });
    errdefer self.ready = null;
    for (self.read_view_ids, self.read_resources) |id, resource| if (id) |selected| {
        const response = try self.session.readView(selected, descriptor_key, null);
        const read_view = response.view orelse return error.InvalidAuthorityResponse;
        if (resource == null or resource.? != read_view.resource) return error.InvalidAuthorityResponse;
        try self.ready.?.addView(read_view);
    };
    self.ready.?.seedRead(descriptor_key, if (page.page.entries[0]) |entry| entry.value else null);
}
fn freshDelivery(self: *GenServer) !Session.Delivery {
    const fresh = (try self.session.receive()) orelse return error.InvalidAuthorityResponse;
    if (fresh.input.position != self.delivery.?.input.position or fresh.revision != self.delivery.?.revision) return error.InvalidAuthorityResponse;
    return fresh;
}
fn readKey(context: *anyopaque, view: p.Growth.View, key: p.Value) anyerror!?p.Value {
    const self: *GenServer = @ptrCast(@alignCast(context));
    const page = try self.session.readView(view.id, key, null);
    if (page.view == null or !std.meta.eql(page.view.?, view)) return error.InvalidAuthorityResponse;
    return if (page.page.entries[0]) |entry| entry.value else null;
}
fn readAuthorization(context: *anyopaque, guard: p.Authorization.Guard) anyerror!?p.Authorization.Verified {
    const self: *GenServer = @ptrCast(@alignCast(context));
    const result = self.session.client.query(.{ .realm = self.session.realm, .principal = self.session.principal, .kind = .{ .authorization = .{ .kind = .{ .check = guard } } } }, self.session.key) catch |err| {
        if (err == error.AccessDenied or (err == error.Conflict and self.session.client.last_rejection == .StaleAuthorizationCredential)) return null;
        return err;
    };
    return result.body.authorization.body.check;
}
fn readAuthorizationBinding(context: *anyopaque, domain: u64, key: [32]u8) anyerror!?p.Authorization.Object {
    const self: *GenServer = @ptrCast(@alignCast(context));
    const result = try self.session.client.query(.{ .realm = self.session.realm, .principal = self.session.principal, .kind = .{ .authorization = .{ .kind = .{ .binding = .{ .domain = domain, .key = key } } } } }, self.session.key);
    return result.body.authorization.body.binding;
}
fn readMany(context: *anyopaque, view: p.Growth.View, keys: [p.Growth.page_size]?p.Value) anyerror![p.Growth.page_size]?p.Growth.Entry {
    const self: *GenServer = @ptrCast(@alignCast(context));
    return self.session.readViewMany(view, keys);
}
fn readPage(context: *anyopaque, view: p.Growth.View, after: ?p.Value) anyerror!@import("Turn.zig").Page {
    const self: *GenServer = @ptrCast(@alignCast(context));
    const page = try self.session.readView(view.id, null, after);
    if (page.view == null or !std.meta.eql(page.view.?, view)) return error.InvalidAuthorityResponse;
    return page.page;
}
fn readVersion(context: *anyopaque, id: p.Growth.ReadVersionId) anyerror!p.Growth.ReadVersion {
    const self: *GenServer = @ptrCast(@alignCast(context));
    return self.session.version(id);
}
fn readVersionEntries(context: *anyopaque, basis: p.Growth.ReadVersion, key: ?p.Value, after: ?p.Value) anyerror!@import("Turn.zig").Page {
    const self: *GenServer = @ptrCast(@alignCast(context));
    return (try self.session.readVersion(basis, key, after)).page;
}

fn readBlocks(context: *anyopaque, selector: p.Growth.BlockRead.Query, body: *p.Blocks.Body) anyerror!p.Growth.BlockRead.Result {
    const self: *GenServer = @ptrCast(@alignCast(context));
    if (selector.keys[0] == null) {
        body.* = .{};
        return (try self.session.client.query(.{ .realm = self.session.realm, .principal = self.session.principal, .kind = .{ .block_entries = selector } }, self.session.key)).body.block_entries;
    }
    return self.session.readBlocks(selector, body);
}

test "expired open renewal needs a definitive rejection and preserves the durable input" {
    const t = std.testing;
    var wire = client.Client.init(t.allocator, t.io, "http://127.0.0.1:1");
    defer wire.deinit();
    var server = try GenServer.init(.{ .client = &wire, .realm = 1, .principal = 2, .pid = 3, .generation = 4, .key = try p.Ed25519.KeyPair.generateDeterministic(@splat(8)) }, "state");
    const delivery: Session.Delivery = .{ .realm = 1, .principal = 2, .pid = 3, .generation = 4, .sequence = 5, .revision = 6, .input = .{ .position = 7, .ordinal = 1, .value = .{}, .origin = .{ .external = .{ .principal = 0, .policy_revision = 0 } } }, .permit = null, .needs_permit = false };
    const resource: Resource = .{ .id = 8, .writer = 3, .owner = null, .revision = 9, .deadline_ms = null };
    const original = try server.session.prepareView(delivery, resource, 100);
    server.delivery = delivery;
    server.resource = resource;
    server.pending = original;
    server.pending_kind = .open;
    wire.last_rejection = .DeadlineExpired;
    // Passage of local time cannot resolve a lost reply. A fresh proposed
    // deadline also cannot erase a rejection of another lifetime/authority gate.
    try t.expect(!server.retryExpiredOpen(error.AuthorityTimeout, 200));
    try t.expect(!server.retryExpiredOpen(error.Rejected, 99));
    wire.last_rejection = .StaleGeneration;
    try t.expect(!server.retryExpiredOpen(error.Rejected, 200));
    try t.expectEqualDeep(original, server.pending.?);
    wire.last_rejection = .DeadlineExpired;
    server.pending_kind = .commit;
    try t.expect(!server.retryExpiredOpen(error.Rejected, 200));
    server.pending_kind = .open;
    try t.expect(server.retryExpiredOpen(error.Rejected, 200));
    try t.expect(server.pending == null and server.resource == null);
    try t.expectEqualDeep(delivery, server.delivery.?);
    try t.expect(!server.retryExpiredOpen(error.Rejected, 200));
}
