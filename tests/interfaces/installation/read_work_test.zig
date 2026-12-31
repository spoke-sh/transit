//! Force a failed foreground barrier, a sibling and maintenance to overlap.
//! Count by file descriptor independently of the fixture's request scopes.
const std = @import("std");
const Io = std.Io;
const storage = @import("transit_storage");
pub const ReadWork = @import("ReadWork.zig");
const expect = std.testing.expect;

const Counter = struct {
    var real: Io = undefined;
    var files: [3]Io.File = undefined;
    var writes: [3]u64 = @splat(0);
    var bytes: [3]u64 = @splat(0);
    var synced: [3]bool = @splat(false);
    var arrivals: std.atomic.Value(u32) = .init(0);
    var overlap: Io.Event = .unset;

    fn index(file: Io.File) usize {
        for (files, 0..) |item, i| if (item.handle == file.handle) return i;
        unreachable;
    }

    fn short(_: ?*anyopaque, file: Io.File, _: []const u8, data: []const []const u8, _: usize, _: u64) Io.File.WritePositionalError!usize {
        const i = index(file);
        writes[i] += 1;
        const size = @min(data[0].len, 3);
        bytes[i] += size;
        return size;
    }

    fn barrier(_: ?*anyopaque, file: Io.File) Io.File.SyncError!void {
        const i = index(file);
        if (arrivals.fetchAdd(1, .monotonic) == 2) overlap.set(real);
        overlap.waitTimeout(real, .{ .duration = .{ .raw = .fromSeconds(5), .clock = .awake } }) catch return error.Unexpected;
        synced[i] = true;
        if (i == 0) return error.InputOutput;
    }

    fn maintenance(io: Io) !void {
        const previous = ReadWork.background();
        defer previous.restore();
        try files[2].writePositionalAll(io, "12345678", 0);
        try files[2].sync(io);
    }
};

pub fn main(init: std.process.Init) !void {
    var unique: [16]u8 = undefined;
    try init.io.randomSecure(&unique);
    const hex = std.fmt.bytesToHex(unique, .lower);
    const path = ".zig-cache/tmp/read-" ++ hex;
    const dir = try Io.Dir.cwd().createDirPathOpen(init.io, path, .{ .open_options = .{ .iterate = true }, .permissions = .fromMode(0o700) });
    defer Io.Dir.cwd().deleteTree(init.io, path) catch {};
    defer dir.close(init.io);
    for (&Counter.files, [_][]const u8{ "failed", "sibling", "maintenance" }) |*file, name|
        file.* = try dir.createFile(init.io, name, .{});
    defer for (Counter.files) |file| file.close(init.io);

    Counter.real = init.io;
    var vtable = init.io.vtable.*;
    vtable.fileWritePositional = Counter.short;
    vtable.fileSync = Counter.barrier;
    const fake: Io = .{ .userdata = init.io.userdata, .vtable = &vtable };
    ReadWork.configure(fake, path, false);
    ReadWork.trace_transactions = true;
    const io = ReadWork.storageIo(fake);
    try dir.writeFile(init.io, .{ .sub_path = "request", .data = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" });
    ReadWork.boundary();
    try dir.deleteFile(init.io, "request");
    var background = try io.concurrent(Counter.maintenance, .{io});
    defer _ = background.cancel(io) catch {};
    {
        const request = ReadWork.native(.{ .session = @as(?[32]u8, @splat(1)), .instance = @as(?[16]u8, @splat(2)), .action = @as(enum { execute, fetch, close_result, other }, .execute) });
        defer request.restore();
        const item = ReadWork.owner(.objects);
        defer item.restore();
        const phase = ReadWork.span(.pin);
        defer phase.finish();
        try Counter.files[0].writePositionalAll(io, "12345", 0);
        try std.testing.expectError(error.InputOutput, storage.SyncBatch.sync(io, Counter.files[0..2]));
        try expect(Counter.synced[0] and Counter.synced[1]);
        ReadWork.count("finished");
    }
    try background.await(io);
    try Counter.files[1].writePositionalAll(io, "x", 0);
    ReadWork.boundary();
    var bytes: [16384]u8 = undefined;
    const data = try dir.readFile(init.io, "result", &bytes);
    const Window = struct {
        work: ReadWork.Report,
        transaction: struct {
            stages: struct {
                pin: struct { spans: u64, syncs: u64, sync_ns: u64, elapsed_ns: u64 },
                other: struct { syncs: u64 },
            },
        },
    };
    const result = try std.json.parseFromSlice(Window, init.gpa, data, .{ .ignore_unknown_fields = true });
    defer result.deinit();
    const row = result.value.work;
    const stages = result.value.transaction.stages;
    try expect(stages.pin.spans == 1 and stages.pin.syncs == 2 and stages.other.syncs == 0);
    try expect(stages.pin.sync_ns > 0 and stages.pin.sync_ns <= stages.pin.elapsed_ns);
    const objects = row.owners.objects;
    try expect(row.lost == 0 and row.children == 2 and row.joined == 2);
    try expect(Counter.synced[2] and row.background.file_ok == 1 and row.background.file_failed == 0);
    try expect(row.background.written_bytes == Counter.bytes[2] and row.background.writes == Counter.writes[2]);
    try expect(objects.writes == Counter.writes[0] and objects.writes == 2 and objects.written_bytes == Counter.bytes[0]);
    try expect(objects.file_sync == 2 and objects.file_ok == 1 and objects.file_failed == 1);
    try expect(row.unassigned.writes == Counter.writes[1] and row.unassigned.file_sync == 0);
}
