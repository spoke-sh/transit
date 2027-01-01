//! One bounded inventory append is a durability boundary. A maintenance
//! deadline can stop before or after it; interrupting its WAL publication would
//! unnecessarily force replacement of the shared foreground storage owner.
const std = @import("std");
const ReadWork = if (@hasDecl(@import("root"), "ReadWork")) @import("root").ReadWork else void;
const storage = @import("transit_storage");

pub fn append(comptime record_bytes: usize, io: std.Io, queue: *storage.LocalWal.LocalWal, position: u64, payloads: []const []const u8) !void {
    const previous_work = if (ReadWork != void) ReadWork.owner(.inventory);
    defer if (ReadWork != void) previous_work.restore();
    if (payloads.len == 0 or payloads.len > storage.TransitObjectStore.max_put_batch) return error.InvalidAllocationHistory;
    for (payloads) |payload| if (payload.len != record_bytes) return error.InvalidAllocationHistory;
    try io.checkCancel();
    const previous = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(previous);
    // Keep genuine write/sync failures and uncertain publication unchanged.
    // Protection ends before marker/object publication and the next work unit.
    _ = try queue.appendFrames(0, position, 1, 1, .manifest_checkpoint, payloads);
}

/// Only private temporary files may overlap the journal. The caller owns
/// the inventory lock and must not install a marker unless both succeed.
pub fn appendWithMarkers(
    comptime record_bytes: usize,
    io: std.Io,
    queue: *storage.LocalWal.LocalWal,
    position: u64,
    payloads: []const []const u8,
    markers: []const std.Io.File.Atomic,
) !void {
    var pending: [storage.TransitObjectStore.max_put_batch]storage.SyncBatch.FileSync = undefined;
    if (markers.len != payloads.len or markers.len > pending.len) return error.InvalidAllocationHistory;
    try io.checkCancel();
    for (markers, pending[0..markers.len]) |marker, *future| {
        future.* = storage.SyncBatch.startFile(io, marker.file);
    }
    const journal = append(record_bytes, io, queue, position, payloads);
    var failure: ?std.Io.File.SyncError = null;
    for (pending[0..markers.len]) |*future| future.await(io) catch |err| {
        if (failure == null) failure = err;
    };
    try journal;
    if (failure) |err| return err;
    try io.checkCancel();
}
