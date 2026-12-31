//! Fixture-only. The parent preallocates a private shared buffer before launch.
//! Reserve one bounded slot per HTTP request. A missing or torn record invalidates
//! collection, even if a node is killed while handing off to its replacement.
const std = @import("std");
const Io = std.Io;
const Self = @This();
const capacity = 256;
const slot_bytes = 4096;
const Header = extern struct { used: u32, instances: u32, lost: u32, reserved: u32 };
const bytes = @sizeOf(Header) + capacity * slot_bytes;
var sink: ?[]align(std.heap.page_size_min) u8 = null;
var instance: u32 = 0;

pub fn configure(init: std.process.Init, root: []const u8) void {
    const path = std.fs.path.join(init.arena.allocator(), &.{ root, "command-timing.bin" }) catch return;
    const file = Io.Dir.cwd().openFile(init.io, path, .{ .mode = .read_write, .follow_symlinks = false }) catch return;
    defer file.close(init.io);
    if ((file.length(init.io) catch return) != bytes) return;
    const mapping = std.posix.mmap(null, bytes, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, file.handle, 0) catch return;
    const header: *Header = @ptrCast(mapping.ptr);
    instance = @atomicRmw(u32, &header.instances, .Add, 1, .monotonic) +% 1;
    sink = mapping;
}

pub fn deinit() void {
    if (sink) |mapping| std.posix.munmap(mapping);
    sink = null;
}

const Stage = enum { lock, refresh, authenticate, lookup, prepare, append };
const Attempt = struct {
    index: usize,
    result: enum { failure, commit, duplicate, conflict } = .failure,
    duration_ns: u64 = 0,
    stages: [std.meta.tags(Stage).len]?u64 = @splat(null),
};

io: Io,
trace: [32]u8,
client: [16]u8,
started: Io.Timestamp,
admitted: ?Io.Timestamp = null,
validated: ?Io.Timestamp = null,
responding: ?Io.Timestamp = null,
outcome: enum { uncertain, rejected, receipt } = .uncertain,
attempts: [8]Attempt = undefined,
count: usize = 0,
stage: Stage = .lock,
last: Io.Timestamp = undefined,

pub fn enabled() bool {
    return sink != null;
}

pub fn begin(io: Io, parent: anytype) Self {
    return .{
        .io = io,
        .trace = std.fmt.bytesToHex(parent.trace_id, .lower),
        .client = std.fmt.bytesToHex(parent.span_id, .lower),
        .started = Io.Clock.awake.now(io),
    };
}
fn elapsed(from: Io.Timestamp, to: Io.Timestamp) u64 {
    return @intCast(std.math.clamp(from.durationTo(to).toNanoseconds(), 0, std.math.maxInt(u64)));
}

pub fn admit(self: *Self) void {
    self.admitted = Io.Clock.awake.now(self.io);
}

pub fn validate(self: *Self) void {
    self.validated = Io.Clock.awake.now(self.io);
}

pub fn reply(self: *Self) void {
    self.responding = Io.Clock.awake.now(self.io);
}

pub fn result(self: *Self, outcome: anytype) void {
    self.outcome = switch (outcome) {
        .receipt => .receipt,
        .rejected => .rejected,
        else => .uncertain,
    };
}

pub fn submit(self: *Self, engine: anytype, signed: anytype, body: anytype) !u64 {
    if (self.count == self.attempts.len) {
        markLost();
        return engine.submitWithBlocks(signed, body);
    }
    const attempt = &self.attempts[self.count];
    attempt.* = .{ .index = self.count };
    self.count += 1;
    self.stage = .lock;
    const start = Io.Clock.awake.now(self.io);
    self.last = start;
    defer {
        const end = Io.Clock.awake.now(self.io);
        attempt.stages[@backingInt(self.stage)] = elapsed(self.last, end);
        attempt.duration_ns = elapsed(start, end);
    }
    const position = engine.submitObserved(signed, body, self) catch |err| {
        if (err == error.Conflict) attempt.result = .conflict;
        return err;
    };
    attempt.result = if (self.stage == .lookup) .duplicate else .commit;
    return position;
}

pub fn step(self: *Self, stage: Stage) void {
    const now = Io.Clock.awake.now(self.io);
    self.attempts[self.count - 1].stages[@backingInt(self.stage)] = elapsed(self.last, now);
    self.stage = stage;
    self.last = now;
}

fn markLost() void {
    const header: *Header = @ptrCast(sink.?.ptr);
    @atomicStore(u32, &header.lost, 1, .monotonic);
}

pub fn finish(self: *Self) void {
    const end = Io.Clock.awake.now(self.io);
    const mapping = sink orelse return;
    const header: *Header = @ptrCast(mapping.ptr);
    const index = @atomicRmw(u32, &header.used, .Add, 1, .monotonic);
    if (index >= capacity) return markLost();
    const offset = @sizeOf(Header) + index * slot_bytes;
    var writer = Io.Writer.fixed(mapping[offset..][0..slot_bytes]);
    std.json.Stringify.value(.{
        .instance = instance,
        .trace = &self.trace,
        .client = &self.client,
        .duration_ns = elapsed(self.started, end),
        .lane_ns = elapsed(self.started, self.admitted orelse end),
        .validate_ns = elapsed(self.admitted orelse end, self.validated orelse end),
        .reply_ns = elapsed(self.responding orelse end, end),
        .outcome = self.outcome,
        .attempts = self.attempts[0..self.count],
    }, .{}, &writer) catch return markLost();
    writer.writeByte('\n') catch markLost();
}

test "bounded command sink reports exhaustion without altering engine results" {
    const Engine = struct {
        fn submitWithBlocks(_: @This(), _: u8, _: void) !u64 {
            return 73;
        }
        fn submitObserved(_: @This(), _: u8, _: void, observer: *Self) !u64 {
            observer.step(.refresh);
            observer.step(.authenticate);
            observer.step(.lookup);
            observer.step(.prepare);
            observer.step(.append);
            return error.Conflict;
        }
    };
    const t = std.testing;
    const buffer = try t.allocator.alignedAlloc(u8, .fromByteUnits(std.heap.page_size_min), bytes);
    defer t.allocator.free(buffer);
    @memset(buffer, 0);
    sink = buffer;
    defer sink = null;
    const header: *Header = @ptrCast(buffer.ptr);
    header.used = capacity - 1;
    var timer = begin(t.io, .{ .trace_id = @as([16]u8, @splat(1)), .span_id = @as([8]u8, @splat(2)) });
    timer.admit();
    timer.validate();
    for (0..8) |_| try t.expectError(error.Conflict, timer.submit(Engine{}, @as(u8, 1), {}));
    timer.reply();
    timer.finish();
    try t.expectEqual(capacity, header.used);
    try t.expectEqual(0, header.lost);
    const record = std.mem.sliceTo(buffer[bytes - slot_bytes ..], 0);
    try t.expect(std.mem.endsWith(u8, record, "\n"));
    const decoded = try std.json.parseFromSlice(std.json.Value, t.allocator, record, .{});
    defer decoded.deinit();
    try t.expectEqualStrings("0202020202020202", decoded.value.object.get("client").?.string);
    try t.expectEqual(8, decoded.value.object.get("attempts").?.array.items.len);
    timer.finish();
    try t.expectEqual(1, header.lost);
    try t.expectEqual(73, try timer.submit(Engine{}, @as(u8, 1), {}));
}
