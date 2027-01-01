//! Private node only. Identify the existing segment before opening the WAL.
//! Only the thread serving the armed Table request can interrupt an append.
const std = @import("std");
const File = std.Io.File;
const Dir = std.Io.Dir;
const event = @import("root").token_contention.event;

pub const Point = enum {
    none,
    before,
    partial,
    written,
    synced,
    temporary,
    replaced,
    returned,
    fail_sync,
    fail_recovery,
    rebuild,
    reopen,
};
var point: Point = .none;
var real: std.Io = undefined;
var segment: File.INode = undefined;
var directory: File.INode = undefined;
var length: u64 = undefined;
threadlocal var stage: enum { idle, writing, frame, replacing, publishing, done } = .idle;
// One armed append per node. The temporary file may sync on another
// thread, or inline before the segment on a runtime without concurrency.
var temporary_inode: std.atomic.Value(File.INode) = .init(0);
var temporary_synced: std.atomic.Value(bool) = .init(false);

pub fn install(io: std.Io, dir: Dir, vtable: *std.Io.VTable) !void {
    var buffer: [32]u8 = undefined;
    const name = dir.readFile(io, "interruption", &buffer) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    point = std.meta.stringToEnum(Point, name) orelse return error.InvalidInterruption;
    const stat = try dir.statFile(io, "native/wal/part-2-0.twal", .{});
    segment = stat.inode;
    length = stat.size;
    directory = (try dir.statFile(io, "native/wal", .{})).inode;
    real = io;
    vtable.fileWritePositional = write;
    vtable.dirCreateFileAtomic = create;
    vtable.dirRename = rename;
}

pub fn begin(operation: ?u64, id: u64, lsn: ?u64) !void {
    if (point == .none) return;
    if (operation != 720001 or id != 2 or lsn != 2 or stage != .idle) return error.WrongArmedOperation;
    stage = .writing;
}

pub fn end() void {
    if (stage != .idle) temporary_inode.store(0, .release);
    stage = .idle;
}

pub fn barrier(selected: Point) void {
    if (point != selected) return;
    event("stop {s}", .{@tagName(selected)});
    // Returning even on a watchdog timeout would allow a second decision.
    real.sleep(.fromSeconds(15), .awake) catch {};
    std.process.exit(92);
}

fn inode(file: File) File.INode {
    return (file.stat(real) catch @panic("failed to identify WAL file")).inode;
}

fn write(ctx: ?*anyopaque, file: File, header: []const u8, data: []const []const u8, splat: usize, offset: u64) File.WritePositionalError!usize {
    if (stage != .writing) return real.vtable.fileWritePositional(ctx, file, header, data, splat, offset);
    std.debug.assert(inode(file) == segment and offset == length and header.len == 0 and data.len == 1 and splat == 1);
    const frame = data[0];
    std.debug.assert(frame.len > 129 and frame[5] == 3 and std.mem.readInt(u64, frame[8..16], .little) == 2 and std.mem.readInt(u64, frame[32..40], .little) == 2);
    const size = std.mem.readInt(u32, frame[48..52], .little);
    std.debug.assert(size > 1);
    const prefix = 128 + size / 2;
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(frame, &digest, .{});
    var short: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(frame[0..prefix], &short, .{});
    event("frame 2 2 {d} {d} {s} {d} {s}", .{ offset, frame.len, std.fmt.bytesToHex(digest, .lower), prefix, std.fmt.bytesToHex(short, .lower) });
    barrier(.before);
    if (point == .partial) {
        try file.writePositionalAll(real, frame[0..prefix], offset);
        barrier(.partial);
    }
    stage = .frame;
    return real.vtable.fileWritePositional(ctx, file, header, data, splat, offset);
}

fn create(ctx: ?*anyopaque, dir: Dir, name: []const u8, options: Dir.CreateFileAtomicOptions) Dir.CreateFileAtomicError!File.Atomic {
    const pending = try real.vtable.dirCreateFileAtomic(ctx, dir, name, options);
    if (stage == .frame) {
        std.debug.assert(std.mem.eql(u8, name, "part-2.meta"));
        const id = inode(pending.file);
        std.debug.assert(id != 0 and id != segment and id != directory);
        temporary_synced.store(false, .monotonic);
        temporary_inode.store(id, .release);
    }
    return pending;
}

pub fn sync(io: std.Io, ctx: ?*anyopaque, file: File) File.SyncError!void {
    if (point == .none) return io.vtable.fileSync(ctx, file);
    const id = inode(file);
    if (id != 0 and id == temporary_inode.load(.acquire)) {
        try io.vtable.fileSync(ctx, file);
        temporary_synced.store(true, .release);
        return;
    }
    switch (stage) {
        .frame => {
            std.debug.assert(id == segment);
            barrier(.written);
            if (point == .fail_sync) {
                event("failed-sync", .{});
                return error.InputOutput;
            }
            try io.vtable.fileSync(ctx, file);
            event("segment-sync", .{});
            barrier(.synced);
            stage = .replacing;
        },
        .publishing => {
            std.debug.assert(id == directory);
            try io.vtable.fileSync(ctx, file);
            event("publish-sync", .{});
            stage = .done;
        },
        else => {
            if (id == segment and point == .fail_recovery) {
                event("failed-recovery-sync", .{});
                return error.InputOutput;
            }
            try io.vtable.fileSync(ctx, file);
            if (id == segment) event("recovered-segment-sync", .{});
            if (id == directory) event("wal-directory-sync", .{});
        },
    }
}

fn rename(ctx: ?*anyopaque, old: Dir, from: []const u8, new: Dir, to: []const u8) Dir.RenameError!void {
    if (stage == .idle) return real.vtable.dirRename(ctx, old, from, new, to);
    // Record the owner's observation of the metadata sync at the join.
    // Neither an early rename nor a different file can satisfy this stop.
    std.debug.assert(stage == .replacing and temporary_synced.load(.acquire));
    const id = temporary_inode.load(.acquire);
    const pending = old.statFile(real, from, .{}) catch @panic("missing private metadata");
    std.debug.assert(std.mem.eql(u8, to, "part-2.meta") and id != 0 and pending.inode == id);
    event("meta-sync", .{});
    barrier(.temporary);
    try real.vtable.dirRename(ctx, old, from, new, to);
    const meta = new.statFile(real, to, .{}) catch @panic("missing metadata");
    std.debug.assert(meta.inode == id);
    event("replaced", .{});
    barrier(.replaced);
    stage = .publishing;
}
