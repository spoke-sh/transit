//! Bounded independent file barriers. All started work joins on every outcome;
//! callers publish names and sync directories only after successful completion.
const std = @import("std");
const ReadWork = if (@hasDecl(@import("root"), "ReadWork")) @import("root").ReadWork else void;
pub const concurrency = 24;

pub fn sync(io: std.Io, files: []const std.Io.File) !void {
    return run(io, files, std.Io.File.sync, null);
}

/// Runs once on the caller while independent private files are syncing.
/// The caller must not publish any name unless all work succeeds.
pub const Prerequisite = struct {
    context: *anyopaque,
    run: *const fn (*anyopaque) anyerror!void,
};

pub fn syncWith(io: std.Io, files: []const std.Io.File, prerequisite: Prerequisite) !void {
    if (files.len == 0) return prerequisite.run(prerequisite.context);
    return run(io, files, std.Io.File.sync, prerequisite);
}

pub const FileSync = std.Io.Future(std.Io.File.SyncError!void);

/// Caller must await the result before closing the file, even on failure.
pub fn startFile(io: std.Io, file: std.Io.File) FileSync {
    return startSync(io, file, std.Io.File.sync);
}

/// Keep the frame on the WAL owner's task, including its cancellation
/// protection. The unlinked replacement may sync concurrently. Always join
/// it before reporting either error or allowing either handle to close.
pub fn syncPair(io: std.Io, frame: std.Io.File, replacement: std.Io.File) !void {
    var future = startFile(io, replacement);
    const frame_result = frame.sync(io);
    const replacement_result = future.await(io);
    try frame_result;
    try replacement_result;
}

fn startSync(io: std.Io, item: anytype, comptime operation: anytype) std.Io.Future(@typeInfo(@TypeOf(operation)).@"fn".return_type.?) {
    const Result = @typeInfo(@TypeOf(operation)).@"fn".return_type.?;
    if (ReadWork != void) {
        const Worker = struct {
            fn perform(value: @TypeOf(item), task_io: std.Io, context: ReadWork.Context) Result {
                const previous = ReadWork.enter(context);
                defer previous.restore();
                defer ReadWork.count("joined");
                return operation(value, task_io);
            }
        };
        const args = .{ item, io, ReadWork.capture() };
        return std.Io.concurrent(io, Worker.perform, args) catch std.Io.async(io, Worker.perform, args);
    } else {
        return std.Io.concurrent(io, operation, .{ item, io }) catch
            std.Io.async(io, operation, .{ item, io });
    }
}

fn run(io: std.Io, items: anytype, comptime operation: anytype, prerequisite: ?Prerequisite) !void {
    const Result = @typeInfo(@TypeOf(operation)).@"fn".return_type.?;
    var offset: usize = 0;
    while (offset < items.len) {
        const count = @min(concurrency, items.len - offset);
        var futures: [concurrency]std.Io.Future(Result) = undefined;
        // File barriers wait on I/O even with one CPU. Request concurrency
        // explicitly; async alone runs inline when compute parallelism is zero.
        // A runtime without concurrency still executes safely in bounded order.
        for (items[offset..][0..count], futures[0..count]) |item, *future| {
            future.* = startSync(io, item, operation);
        }
        var failure: ?anyerror = null;
        if (offset == 0) {
            if (prerequisite) |action| action.run(action.context) catch |err| {
                failure = err;
            };
        }
        for (futures[0..count]) |*future| future.await(io) catch |err| {
            if (failure == null) failure = err;
        };
        if (failure) |err| return err;
        offset += count;
    }
}

test "file sync batch joins other work after an early or late barrier failure" {
    const Task = struct {
        finished: *std.atomic.Value(usize),
        fail: bool,
        fn execute(self: @This(), io: std.Io) !void {
            if (self.fail) return error.InputOutput;
            try io.sleep(.fromMilliseconds(10), .awake);
            _ = self.finished.fetchAdd(1, .monotonic);
        }
    };
    var inline_io = std.Io.Threaded.init(std.testing.allocator, .{ .async_limit = .nothing, .concurrent_limit = .nothing });
    defer inline_io.deinit();
    for ([_]std.Io{ std.testing.io, inline_io.io() }) |io| {
        for ([_]usize{ 0, concurrency - 1 }) |failed| {
            var finished: std.atomic.Value(usize) = .init(0);
            var tasks: [concurrency]Task = undefined;
            for (&tasks, 0..) |*task, i| task.* = .{ .finished = &finished, .fail = i == failed };
            try std.testing.expectError(error.InputOutput, run(io, &tasks, Task.execute, null));
            try std.testing.expectEqual(concurrency - 1, finished.load(.monotonic));
        }
    }
}

test "file sync batches overlap waiting I/O without compute parallelism" {
    var threaded = std.Io.Threaded.init(std.testing.allocator, .{ .async_limit = .nothing, .concurrent_limit = .limited(concurrency) });
    defer threaded.deinit();
    const io = threaded.io();
    var arrived: std.atomic.Value(usize) = .init(0);
    var together: std.Io.Event = .unset;
    const Task = struct {
        arrived: *std.atomic.Value(usize),
        together: *std.Io.Event,
        fn execute(self: @This(), task_io: std.Io) !void {
            if (self.arrived.fetchAdd(1, .monotonic) == 1) self.together.set(task_io);
            const until = std.Io.Clock.Timestamp.fromNow(task_io, .{ .raw = .fromSeconds(5), .clock = .awake });
            while (!self.together.isSet()) {
                if (until.durationFromNow(task_io).raw.nanoseconds <= 0) return error.Timeout;
                self.together.waitTimeout(task_io, .{ .deadline = until }) catch |err| switch (err) {
                    error.Timeout => continue,
                    else => return err,
                };
            }
        }
    };
    const task: Task = .{ .arrived = &arrived, .together = &together };
    try run(io, &[_]Task{ task, task }, Task.execute, null);
    try std.testing.expectEqual(@as(usize, 2), arrived.load(.monotonic));
}
