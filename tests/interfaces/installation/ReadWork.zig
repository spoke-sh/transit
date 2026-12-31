//! Private to the installed fault fixture. The driver brackets exactly one
//! call with two existing placement observations. The SQL fixture also tags
//! the blocking wire driver. Only explicit requests and their joined children
//! carry foreground ordinals. No diagnostic output goes on a wire.
const std = @import("std");
const Io = std.Io;
const Owner = enum { catalog, table, inventory, objects, other };
const Operation = enum { inspect, stage, bind, update, pin, release, lookup, snapshot, scan, other };
const Storage = struct {
    logical: u64 = 0,
    payload_bytes: u64 = 0,
    writes: u64 = 0,
    written_bytes: u64 = 0,
    write_failed: u64 = 0,
    file_sync: u64 = 0,
    file_ok: u64 = 0,
    file_failed: u64 = 0,
    dir_sync: u64 = 0,
    dir_ok: u64 = 0,
    dir_failed: u64 = 0,
};
const Dispatch = struct {
    calls: u64 = 0,
    failures: u64 = 0,
    admission_ns: u64 = 0,
    work_ns: u64 = 0,
    delivery_ns: u64 = 0,
    io: Storage = .{},
};
pub const Report = struct {
    ordinal: u64 = 0,
    ticket: []const u8 = "",
    activation: u64 = 0,
    session: u64 = 0,
    requests: u64 = 0,
    finished: u64 = 0,
    execute: u64 = 0,
    fetch: u64 = 0,
    close_result: u64 = 0,
    authorization: u64 = 0,
    children: u64 = 0,
    joined: u64 = 0,
    slot_inspect: u64 = 0,
    first: u64 = 0,
    replace: u64 = 0,
    borrow: u64 = 0,
    cleanup: u64 = 0,
    closed: u64 = 0,
    changed_lsn: u64 = 0,
    cut: u64 = 0,
    confirmed: u64 = 0,
    lost: u64 = 0,
    operations: std.enums.EnumFieldStruct(Operation, Dispatch, .{}) = .{},
    owners: std.enums.EnumFieldStruct(Owner, Storage, .{}) = .{},
    background: Storage = .{},
    unassigned: Storage = .{},
};

var original: Io = undefined;
var observed: Io.VTable = undefined;
var directory: ?[]const u8 = null;
var mutex: Io.Mutex = .init;
var active = false;
var report: Report = .{};
var ticket: [32]u8 = undefined;
var instance: ?[16]u8 = null;
var session_id: ?[32]u8 = null;
var labels: [2]u64 = undefined;
pub var confirm = false;

// Opt-in only for the installed SQL experiment. Count local Table actions at
// dispatch, including work without native session context. Keep the latter
// distinct from joined foreground work and explicitly marked maintenance.
pub var trace_transactions = false;
const Calls = struct {
    token_lookup: u64 = 0,
    bind: u64 = 0,
    inspect: u64 = 0,
    operation: u64 = 0,
    advance: u64 = 0,
    settle: u64 = 0,
    outcome: u64 = 0,
    inspect_transaction: u64 = 0,
    lookup: u64 = 0,
    scan: u64 = 0,
    other: u64 = 0,

    fn observe(self: *Calls, action: anytype) void {
        const counter = switch (action) {
            .transaction => |request| switch (request) {
                .call => |call| if (call.control) &self.settle else &self.advance,
                .call_outcome => &self.outcome,
                .inspect => &self.inspect_transaction,
                else => &self.other,
            },
            .client_token => |request| switch (request) {
                .lookup => &self.token_lookup,
                .bind => &self.bind,
                else => &self.other,
            },
            .client_progress => |request| switch (request) {
                .inspect => &self.inspect,
                .operation => &self.operation,
                else => &self.other,
            },
            .lookup => &self.lookup,
            .scan => &self.scan,
            else => &self.other,
        };
        add(counter, 1);
    }
};
var calls: struct { foreground: Calls = .{}, background: Calls = .{}, unassigned: Calls = .{} } = .{};

const Stage = enum {
    claim,
    lookup,
    bind,
    reread,
    adopt,
    selection,
    admission,
    acquire,
    pin,
    sources,
    history,
    publish,
    freeze,
    prepare,
    decision,
    cleanup,
    workspace,
    other,
};
const Cost = struct {
    spans: u64 = 0,
    elapsed_ns: u64 = 0,
    syncs: u64 = 0,
    sync_ns: u64 = 0,
    wal: u64 = 0,
};
const Transaction = struct {
    wire: u64 = 0,
    examined: u64 = 0,
    selected: u64 = 0,
    acquired: u64 = 0,
    members: u64 = 0,
    retained: u64 = 0,
    advances: u64 = 0,
    allowance: u64 = 0,
    prepared: u64 = 0,
    released: u64 = 0,
    decided: u64 = 0,
    drained: u64 = 0,
    stages: std.enums.EnumFieldStruct(Stage, Cost, .{}) = .{},
};
var transaction: Transaction = .{};

// Time the union of overlapping sync calls per stage. SyncBatch workers
// inherit their parent's stage and join before the next stage begins.
const Wait = struct { active: usize = 0, since: Io.Timestamp = undefined };
var waits: [@typeInfo(Stage).@"enum".field_names.len]Wait = @splat(.{});

fn cost() *Cost {
    return switch (current.stage) {
        inline else => |tag| &@field(transaction.stages, @tagName(tag)),
    };
}

pub fn observe(comptime field: []const u8, amount: u64) void {
    if (!trace_transactions or current.ordinal == 0) return;
    mutex.lockUncancelable(original);
    defer mutex.unlock(original);
    if (foreground()) add(&@field(transaction, field), amount);
}

// Only the fixture ordinal leaves the process. A substituted or unexpected
// name cannot satisfy a check for the same cardinality of selected Tables.
pub fn member(name: []const u8) void {
    if (!trace_transactions or current.ordinal == 0) return;
    const ordinal: u6 = for (0..16) |i| {
        var buffer: [8]u8 = undefined;
        const expected = if (i == 0) "items" else std.fmt.bufPrint(&buffer, "extra{d}", .{i}) catch unreachable;
        if (std.mem.eql(u8, expected, name)) break @intCast(i);
    } else 16;
    mutex.lockUncancelable(original);
    defer mutex.unlock(original);
    if (foreground()) transaction.members |= @as(u64, 1) << ordinal;
}

pub fn wire() Context {
    const previous = current;
    if (!trace_transactions or directory == null) return previous;
    mutex.lockUncancelable(original);
    defer mutex.unlock(original);
    if (active) {
        current = .{ .ordinal = report.ordinal };
        add(&transaction.wire, 1);
    }
    return previous;
}

// Span times include nested spans. IO belongs exclusively to the innermost
// stage, including on an error return.
pub const Span = struct {
    previous: Stage,
    start: ?Io.Timestamp,

    pub fn finish(self: Span) void {
        const start = self.start orelse return;
        defer current.stage = self.previous;
        const end = Io.Clock.awake.now(original);
        mutex.lockUncancelable(original);
        defer mutex.unlock(original);
        if (!foreground() or current.stage == .other) return;
        add(&cost().spans, 1);
        add(&cost().elapsed_ns, Timer.elapsed(start, end));
    }

    pub fn next(self: *Span, stage: Stage) void {
        self.finish();
        self.* = span(stage);
    }
};

pub fn span(stage: Stage) Span {
    const previous = current.stage;
    if (!trace_transactions or current.ordinal == 0) return .{ .previous = previous, .start = null };
    current.stage = stage;
    return .{ .previous = previous, .start = Io.Clock.awake.now(original) };
}

pub fn configure(io: Io, path: []const u8, check: bool) void {
    io.randomSecure(std.mem.asBytes(&labels)) catch return;
    original = io;
    observed = io.vtable.*;
    observed.operate = operate;
    observed.fileWritePositional = positional;
    observed.fileSync = sync;
    directory = path;
    confirm = check;
}

// Wrap only the local backend. In particular, status, console output and the
// sidecar itself use the original IO. Forward the original userdata unchanged.
pub fn storageIo(io: Io) Io {
    if (directory == null) return io;
    return .{ .vtable = &observed, .userdata = io.userdata };
}

pub fn boundary() void {
    const path = directory orelse return;
    const dir = Io.Dir.cwd().openDir(original, path, .{}) catch return;
    defer dir.close(original);
    var bytes: [33]u8 = undefined;
    const marker = dir.readFile(original, "request", &bytes) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return,
    };
    // Only the serial deployment listener takes snapshots. Never block
    // workers on sidecar IO or serialize a live set of counters.
    mutex.lockUncancelable(original);
    if (!active) {
        defer mutex.unlock(original);
        if (marker.len != ticket.len or report.ordinal >= 159) return;
        @memcpy(&ticket, marker);
        report = .{ .ordinal = report.ordinal + 1, .ticket = &ticket, .activation = labels[0], .session = labels[1] };
        calls = .{};
        transaction = .{};
        waits = @splat(.{});
        active = true;
        return;
    }
    if (std.mem.eql(u8, marker, &ticket)) {
        // A supervisor may also inspect placement while the caller is busy.
        mutex.unlock(original);
        return;
    }
    active = false;
    for (waits) |wait| if (wait.active != 0) {
        report.lost = 1;
    };
    if (marker.len != 0) report.lost = 1;
    const frozen = report;
    const frozen_calls = calls;
    const frozen_transaction = transaction;
    mutex.unlock(original);
    var buffer: [16384]u8 = undefined;
    var output = Io.Writer.fixed(&buffer);
    if (trace_transactions) {
        std.json.Stringify.value(.{ .work = frozen, .calls = frozen_calls, .transaction = frozen_transaction }, .{}, &output) catch return;
    } else std.json.Stringify.value(frozen, .{}, &output) catch return;
    const file = dir.createFile(original, "result", .{ .exclusive = true, .permissions = .fromMode(0o600) }) catch return;
    defer file.close(original);
    file.writeStreamingAll(original, output.buffered()) catch return;
}

pub const Context = struct {
    ordinal: u64 = 0,
    background: bool = false,
    owner: Owner = .other,
    operation: Operation = .other,
    stage: Stage = .other,

    pub fn restore(self: Context) void {
        current = self;
    }
};
// The fixture uses std.Io.Threaded. Synchronous calls inherit the scope.
// SyncBatch explicitly copies it into each work item, even for inline fallback.
threadlocal var current: Context = .{};

pub fn background() Context {
    const previous = current;
    current = .{ .background = true };
    return previous;
}

pub fn native(request: anytype) Context {
    const previous = current;
    current = .{};
    if (directory == null) return previous;
    mutex.lockUncancelable(original);
    defer mutex.unlock(original);
    if (!active) return previous;
    if (request.session == null or request.instance == null) {
        report.lost = 1;
        return previous;
    }
    if (instance == null) {
        instance = request.instance;
        session_id = request.session;
    }
    if (!std.meta.eql(instance, request.instance) or !std.meta.eql(session_id, request.session)) {
        report.lost = 1;
        return previous;
    }
    current.ordinal = report.ordinal;
    add(&report.requests, 1);
    switch (request.action) {
        .execute => add(&report.execute, 1),
        .fetch => add(&report.fetch, 1),
        .close_result => add(&report.close_result, 1),
        else => {},
    }
    return previous;
}

fn add(value: *u64, amount: u64) void {
    value.* = std.math.add(u64, value.*, amount) catch {
        report.lost = 1;
        return;
    };
}

fn foreground() bool {
    if (current.ordinal == 0) return false;
    if (!active or current.ordinal != report.ordinal) {
        report.lost = 1;
        return false;
    }
    return true;
}

pub fn count(comptime field: []const u8) void {
    if (current.ordinal == 0) return;
    mutex.lockUncancelable(original);
    defer mutex.unlock(original);
    if (foreground()) add(&@field(report, field), 1);
}

pub fn capture() Context {
    count("children");
    return current;
}

pub fn enter(context: Context) Context {
    const previous = current;
    current = context;
    return previous;
}

pub fn owner(kind: Owner) Context {
    const previous = current;
    current.owner = kind;
    return previous;
}

fn dispatch() *Dispatch {
    return switch (current.operation) {
        inline else => |tag| &@field(report.operations, @tagName(tag)),
    };
}

fn record(delta: Storage) void {
    if (directory == null) return;
    mutex.lockUncancelable(original);
    defer mutex.unlock(original);
    if (!active) return;
    if (foreground()) {
        const item = switch (current.owner) {
            inline else => |tag| &@field(report.owners, @tagName(tag)),
        };
        merge(item, delta);
        merge(&dispatch().io, delta);
        if (trace_transactions) add(&cost().wal, delta.logical);
    } else merge(if (current.background) &report.background else &report.unassigned, delta);
}

fn merge(target: *Storage, delta: Storage) void {
    inline for (@typeInfo(Storage).@"struct".field_names) |field| add(&@field(target, field), @field(delta, field));
}

pub fn payload(bytes: usize) void {
    record(.{ .logical = 1, .payload_bytes = bytes });
}

fn write(result: anyerror!usize) void {
    if (result) |bytes| record(.{ .writes = 1, .written_bytes = bytes }) else |_| record(.{ .writes = 1, .write_failed = 1 });
}

fn operate(raw: ?*anyopaque, op: Io.Operation) Io.Cancelable!Io.Operation.Result {
    if (op != .file_write_streaming) return original.vtable.operate(raw, op);
    const result = original.vtable.operate(raw, op) catch |err| {
        write(err);
        return err;
    };
    write(result.file_write_streaming);
    return result;
}

fn positional(raw: ?*anyopaque, file: Io.File, header: []const u8, data: []const []const u8, splat: usize, offset: u64) Io.File.WritePositionalError!usize {
    const result = original.vtable.fileWritePositional(raw, file, header, data, splat, offset);
    write(result);
    return result;
}

fn barrier(entering: bool) void {
    if (!trace_transactions or current.ordinal == 0) return;
    mutex.lockUncancelable(original);
    defer mutex.unlock(original);
    if (!foreground()) return;
    const wait = &waits[@backingInt(current.stage)];
    if (entering) {
        if (wait.active == 0) wait.since = Io.Clock.awake.now(original);
        wait.active += 1;
        add(&cost().syncs, 1);
    } else {
        wait.active -= 1;
        if (wait.active == 0) add(&cost().sync_ns, Timer.elapsed(wait.since, Io.Clock.awake.now(original)));
    }
}

fn sync(raw: ?*anyopaque, file: Io.File) Io.File.SyncError!void {
    barrier(true);
    const result = original.vtable.fileSync(raw, file);
    barrier(false);
    const failed: u64 = if (result) 0 else |_| 1;
    const protection = original.swapCancelProtection(.blocked);
    defer _ = original.swapCancelProtection(protection);
    const stat = original.vtable.fileStat(raw, file) catch {
        mutex.lockUncancelable(original);
        defer mutex.unlock(original);
        if (active) report.lost = 1;
        return result;
    };
    if (stat.kind == .directory) {
        record(.{ .dir_sync = 1, .dir_ok = 1 - failed, .dir_failed = failed });
    } else {
        record(.{ .file_sync = 1, .file_ok = 1 - failed, .file_failed = failed });
    }
    return result;
}

pub fn classify(action: anytype) void {
    if (trace_transactions and directory != null) {
        mutex.lockUncancelable(original);
        defer mutex.unlock(original);
        if (active) {
            const scope = if (foreground()) &calls.foreground else if (current.background) &calls.background else &calls.unassigned;
            scope.observe(action);
        }
    }
    if (current.ordinal == 0) return;
    current.operation = switch (action) {
        .record => |r| if (r == .stage) .stage else .other,
        .client_token => |t| if (t == .bind) .bind else .other,
        .client_progress => |p| switch (p) {
            .inspect => .inspect,
            .update => .update,
            else => .other,
        },
        inline .lookup, .pin, .release, .snapshot, .scan => |_, tag| @field(Operation, @tagName(tag)),
        else => .other,
    };
}

pub const Timer = struct {
    previous: Context,
    start: Io.Timestamp,
    admitted: ?Io.Timestamp = null,
    delivery: ?Io.Timestamp = null,
    delivery_ns: u64 = 0,
    failed: bool = false,

    pub fn admit(self: *Timer) void {
        self.admitted = Io.Clock.awake.now(original);
    }
    pub fn delivering(self: *Timer) void {
        self.delivery = Io.Clock.awake.now(original);
    }
    pub fn delivered(self: *Timer) void {
        if (self.delivery) |start| self.delivery_ns = elapsed(start, Io.Clock.awake.now(original));
    }
    pub fn finish(self: Timer) void {
        defer self.previous.restore();
        const end = Io.Clock.awake.now(original);
        const admitted = self.admitted orelse end;
        mutex.lockUncancelable(original);
        defer mutex.unlock(original);
        if (!foreground()) return;
        const item = dispatch();
        add(&item.calls, 1);
        add(&item.failures, @intFromBool(self.failed));
        add(&item.admission_ns, elapsed(self.start, admitted));
        add(&item.work_ns, elapsed(admitted, end) -| self.delivery_ns);
        add(&item.delivery_ns, self.delivery_ns);
    }
    fn elapsed(start: Io.Timestamp, end: Io.Timestamp) u64 {
        return @intCast(std.math.clamp(start.durationTo(end).toNanoseconds(), 0, std.math.maxInt(u64)));
    }
};

pub fn begin() ?Timer {
    if (current.ordinal == 0) return null;
    const previous = current;
    current.operation = .other;
    return .{ .previous = previous, .start = Io.Clock.awake.now(original) };
}

// Compare the actual opaque handle in memory. Only an incrementing label
// leaves the process. The fixture selects the original items Table exclusively.
pub fn acquired(value: anytype, comptime kind: []const u8) void {
    if (current.ordinal == 0 or !std.mem.eql(u8, value.table.name.slice(), "items")) return;
    const Cut = struct {
        var previous: @TypeOf(value.handle) = null;
        var label: u64 = 0;
    };
    mutex.lockUncancelable(original);
    defer mutex.unlock(original);
    if (!foreground()) return;
    if (!std.meta.eql(Cut.previous, value.handle)) {
        Cut.previous = value.handle;
        add(&Cut.label, 1);
    }
    report.cut = Cut.label;
    report.changed_lsn = value.changed_lsn;
    add(&@field(report, kind), 1);
}

pub fn closed(client: anytype, value: anytype) void {
    if (current.ordinal == 0 or value.stream != null or !std.mem.eql(u8, value.table.name.slice(), "items")) return;
    count("closed");
    if (!confirm) return;
    // Correctness run only. Use the signed owner and retained snapshot,
    // never acquire a replacement just to validate a previous observation.
    const snapshot = value.snapshot() catch return;
    const status = client.call(.{ .pin_status = .{ .object = snapshot.object, .owner = value.owner() } }) catch return;
    defer status.deinit();
    if (status.value.result != .pin_state) return;
    const pin = status.value.result.pin_state;
    if (pin.released or pin.retired or !std.meta.eql(pin.handle, value.handle) or
        !std.meta.eql(pin.interpretation, value.table.interpretation.interpretation)) return;
    const result = client.call(.{ .snapshot = snapshot }) catch return;
    defer result.deinit();
    if (result.value.result != .snapshot) return;
    const source = result.value.result.snapshot;
    if (std.meta.eql(source.snapshot, snapshot) and std.meta.eql(snapshot.handle.owner, value.owner()) and
        std.meta.eql(source.interpretation, value.table.interpretation) and source.changed_lsn == value.changed_lsn and
        // Current acquisition selects at the owner. Releasing an idle pin
        // can advance the physical position without a logical Table change.
        source.accepted.partition == value.expected.partition and source.accepted.next_lsn >= value.expected.next_lsn and
        source.accepted.next_lsn <= pin.position.next_lsn) count("confirmed");
}

pub fn partitionZero() Owner {
    return if (current.owner == .inventory) .inventory else .other;
}
