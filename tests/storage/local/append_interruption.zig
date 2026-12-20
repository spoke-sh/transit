//! Private node only. Identify the existing segment before opening the WAL.
//! Only the thread serving the armed Table request can interrupt an append.
const std = @import("std");
const File = std.Io.File;
const Dir = std.Io.Dir;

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
threadlocal var stage: enum { idle, writing, frame, metadata, replacing, publishing, done } = .idle;
threadlocal var temporary_inode: File.INode = undefined;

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
    vtable.dirRename = rename;
}

pub fn begin(operation: ?u64, id: u64, lsn: ?u64) !void {
    if (point == .none) return;
    if (operation != 720001 or id != 2 or lsn != 2 or stage != .idle) return error.WrongArmedOperation;
    stage = .writing;
}

pub fn end() void {
    stage = .idle;
}

pub fn barrier(selected: Point) void {
    if (point != selected) return;
    std.debug.print("TOKEN stop {s}\n", .{@tagName(selected)});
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
    std.debug.print("TOKEN frame 2 2 {d} {d} {s} {d} {s}\n", .{ offset, frame.len, std.fmt.bytesToHex(digest, .lower), prefix, std.fmt.bytesToHex(short, .lower) });
    barrier(.before);
    if (point == .partial) {
        try file.writePositionalAll(real, frame[0..prefix], offset);
        barrier(.partial);
    }
    stage = .frame;
    return real.vtable.fileWritePositional(ctx, file, header, data, splat, offset);
}

pub fn sync(io: std.Io, ctx: ?*anyopaque, file: File) File.SyncError!void {
    if (point == .none) return io.vtable.fileSync(ctx, file);
    const id = inode(file);
    switch (stage) {
        .frame => {
            std.debug.assert(id == segment);
            barrier(.written);
            if (point == .fail_sync) {
                std.debug.print("TOKEN failed-sync\n", .{});
                return error.InputOutput;
            }
            try io.vtable.fileSync(ctx, file);
            std.debug.print("TOKEN segment-sync\n", .{});
            barrier(.synced);
            stage = .metadata;
        },
        .metadata => {
            std.debug.assert(id != segment and id != directory);
            temporary_inode = id;
            try io.vtable.fileSync(ctx, file);
            std.debug.print("TOKEN meta-sync\n", .{});
            barrier(.temporary);
            stage = .replacing;
        },
        .publishing => {
            std.debug.assert(id == directory);
            try io.vtable.fileSync(ctx, file);
            std.debug.print("TOKEN publish-sync\n", .{});
            stage = .done;
        },
        else => {
            if (id == segment and point == .fail_recovery) {
                std.debug.print("TOKEN failed-recovery-sync\n", .{});
                return error.InputOutput;
            }
            try io.vtable.fileSync(ctx, file);
            if (id == segment) std.debug.print("TOKEN recovered-segment-sync\n", .{});
            if (id == directory) std.debug.print("TOKEN wal-directory-sync\n", .{});
        },
    }
}

fn rename(ctx: ?*anyopaque, old: Dir, from: []const u8, new: Dir, to: []const u8) Dir.RenameError!void {
    try real.vtable.dirRename(ctx, old, from, new, to);
    if (stage != .replacing) return;
    const meta = new.statFile(real, to, .{}) catch @panic("missing metadata");
    std.debug.assert(std.mem.eql(u8, to, "part-2.meta") and meta.inode == temporary_inode);
    std.debug.print("TOKEN replaced\n", .{});
    barrier(.replaced);
    stage = .publishing;
}
