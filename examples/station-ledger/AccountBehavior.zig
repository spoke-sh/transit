//! The application ledger, requester and coordinator operate on declared Station resources.
const std = @import("std");
const station = @import("transit_station");
const p = station.protocol;
const c = station.catalog;
const Self = @This();

pub const Mailbox = struct { pid: u64, inbox: p.StreamQueue.Partition };
pub const Binding = struct {
    role: enum { ledger, requester, coordinator },
    ledger: Mailbox,
    requester: Mailbox,
    coordinator: Mailbox,
    observer: u64,
    operator: u64,

    pub fn identity(self: Binding) ![32]u8 {
        inline for (.{ self.ledger, self.requester, self.coordinator }) |peer| {
            try c.Model.nativeId(peer.pid);
            try peer.inbox.validate();
        }
        if (self.ledger.pid == self.requester.pid or self.ledger.pid == self.coordinator.pid or self.requester.pid == self.coordinator.pid or
            self.observer == 0 or self.observer > p.max_counter or self.operator > p.max_counter) return error.InvalidLedgerBinding;
        return p.Json.hashBounded("transit.example.station-ledger.behavior.v1", self, 8192);
    }

    pub fn local(self: Binding) Mailbox {
        return switch (self.role) {
            .ledger => self.ledger,
            .requester => self.requester,
            .coordinator => self.coordinator,
        };
    }
};

binding: Binding,
table: c.TableAuthority.Name,
diagnostics: *c.client.observability.telemetry.Runtime,

pub fn init(binding: Binding, actor: station.Actor.Declaration, diagnostics: *c.client.observability.telemetry.Runtime) !Self {
    const local = binding.local();
    if (actor.pid != local.pid or !std.meta.eql(actor.inbox, local.inbox) or actor.protocol != .envelope or
        !std.mem.eql(u8, &actor.behavior, &try binding.identity())) return error.InvalidLedgerBinding;
    return .{ .binding = binding, .table = actor.table_name, .diagnostics = diagnostics };
}

pub fn handler(self: *Self) station.Runner.Handler {
    return .{ .context = self, .run = dispatch };
}

fn dispatch(raw: *anyopaque, turn: *station.Turn) !void {
    const self: *Self = @ptrCast(@alignCast(raw));
    const frame = turn.context.envelope orelse return error.InvalidLedgerInput;
    const outcome = switch (self.binding.role) {
        .ledger => self.ledger(turn, frame),
        .requester => self.requester(turn, frame),
        .coordinator => self.coordinator(turn, frame),
    };
    outcome catch |err| {
        self.diagnostics.event(.{ .name = "station.turn.handler", .level = .warn, .operation = @tagName(self.binding.role), .outcome = .failed, .error_type = @errorName(err) });
        return err;
    };
}

fn operator(self: *const Self, turn: *station.Turn) !void {
    const origin = turn.context.origin orelse return error.AccessDenied;
    if (origin != .external or origin.external != self.binding.operator) return error.AccessDenied;
}

fn checkPeer(turn: *station.Turn, peer: Mailbox) !void {
    const origin = turn.context.origin orelse return error.AccessDenied;
    if (origin != .actor or origin.actor.pid != peer.pid) return error.AccessDenied;
}

pub fn amount(cells: []const c.fuze.Types.Values.Cell) !i64 {
    if (cells.len != 2) return error.InvalidLedgerValue;
    for (cells) |cell| if (cell != .value or cell.value != .atom or cell.value.atom != .signed) return error.InvalidLedgerValue;
    if (cells[0].value.atom.signed != 1) return error.InvalidLedgerValue;
    return std.math.cast(i64, cells[1].value.atom.signed) orelse error.InvalidLedgerValue;
}

fn ledger(self: *Self, turn: *station.Turn, frame: station.Envelope) !void {
    switch (frame.kind) {
        .call => try checkPeer(turn, self.binding.requester),
        .cast => try self.operator(turn),
        .cancel => return, // A later cancellation cannot roll back an accepted delta.
        else => return error.InvalidLedgerInput,
    }
    const delta = try std.fmt.parseInt(i64, frame.payload, 10);
    const row = try turn.readTable(&.{.{ .value = .{ .atom = .{ .signed = 1 } } }});
    const balance = try std.math.add(i64, if (row) |cells| try amount(cells) else 0, delta);
    const name = try std.mem.replaceOwned(u8, turn.allocator, self.table.slice(), "\"", "\"\"");
    const sql = if (row == null)
        try std.fmt.allocPrint(turn.allocator, "INSERT INTO \"{s}\" (id, amount) VALUES (1, $1)", .{name})
    else
        try std.fmt.allocPrint(turn.allocator, "UPDATE \"{s}\" SET amount = $1 WHERE id = 1", .{name});
    try turn.table(sql, &.{.{ .signed = balance }});
    // The journal, Table row, inbox ACK and reply share the turn decision.
    try turn.journal(try p.Json.valueAllocBounded(turn.allocator, .{ .source = turn.source, .delta = delta, .total = balance }, 2048));
    if (frame.kind == .call) {
        var bytes: [24]u8 = undefined;
        try turn.reply(self.binding.requester.inbox, try std.fmt.bufPrint(&bytes, "{d}", .{balance}));
    }
}

fn requester(self: *Self, turn: *station.Turn, frame: station.Envelope) !void {
    const peer = self.binding.ledger;
    switch (frame.kind) {
        .cast => {
            try self.operator(turn);
            if (std.mem.eql(u8, frame.payload, "lookup")) {
                const request: station.Registry.Request = .{ .scope = 1, .name = try .init("ledger"), .operation = .lookup };
                _ = try turn.call(self.binding.coordinator.inbox, self.binding.coordinator.pid, try request.encodeAlloc(turn.allocator));
            } else if (std.mem.startsWith(u8, frame.payload, "wait:")) {
                const split = std.mem.indexOfScalarPos(u8, frame.payload, 5, ':') orelse return error.InvalidTimedCall;
                const deadline = try std.fmt.parseInt(u64, frame.payload[5..split], 10);
                _ = try turn.callWithTimer(peer.inbox, peer.pid, frame.payload[split + 1 ..], deadline, self.binding.observer);
            } else {
                _ = try turn.call(peer.inbox, peer.pid, frame.payload);
            }
        },
        .reply => {
            if (std.mem.startsWith(u8, frame.payload, "RGR1")) {
                const routed = try station.Registry.routeCall(turn, self.binding.coordinator.pid, peer.inbox, "0");
                if (routed.destination != peer.pid) return error.LedgerRouteChanged;
                // The verified resolution and its fixed-PID call share this commit.
                try turn.put("last-route", frame.payload);
            } else {
                try checkPeer(turn, peer);
                try turn.put("answer", frame.payload);
            }
        },
        .timeout => try turn.put("answer", "timeout"),
        else => return error.InvalidLedgerInput,
    }
}

fn coordinator(self: *Self, turn: *station.Turn, frame: station.Envelope) !void {
    const state = (turn.context.state orelse return error.InvalidLedgerBinding).object.object;
    if (frame.kind == .call) {
        try checkPeer(turn, self.binding.requester);
        return station.Registry.handle(turn, state, self.binding.requester.inbox);
    }
    if (frame.kind != .cast) return error.InvalidLedgerInput;
    if (std.mem.startsWith(u8, frame.payload, "SUP1")) return station.Supervisor.handle(turn);
    try self.operator(turn);
    if (std.mem.eql(u8, frame.payload, "init")) {
        try station.Registry.create(turn, state, 1);
        try station.Registry.grant(turn, 1, .{ .principal = self.binding.operator }, .{ .lookup = true, .mutate = true });
        try station.Registry.grant(turn, 1, .{ .process = self.binding.requester.pid }, .{ .lookup = true });
        _ = try station.Registry.apply(turn, state, .{ .scope = 1, .name = try .init("ledger"), .operation = .register, .destination = self.binding.ledger.pid });
        try station.Supervisor.register(turn, .{ .pid = self.binding.ledger.pid, .observer = self.binding.observer, .limit = 1, .backoff_ms = 0 });
    } else if (std.mem.startsWith(u8, frame.payload, "lookup-peer:")) {
        try station.Registry.grant(turn, 1, .{ .process = try std.fmt.parseInt(u64, frame.payload[12..], 10) }, .{ .lookup = true });
    } else if (std.mem.startsWith(u8, frame.payload, "watch:")) {
        try station.Supervisor.register(turn, .{ .pid = try std.fmt.parseInt(u64, frame.payload[6..], 10), .observer = self.binding.observer, .limit = 1, .backoff_ms = 0 });
    } else {
        _ = try station.Registry.apply(turn, state, try station.Registry.Request.decode(frame.payload));
    }
}
