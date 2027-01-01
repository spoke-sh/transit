const std = @import("std");
const t = std.testing;
const s = @import("root.zig");

// A bounded, test-only physical redo experiment. The accepted catalog frame
// stays byte-for-byte the owner's frame. No production decoder reads a new
// layout. The replay input binds every immutable byte to that one append.
pub const CutRedo = struct {
    pub const Log = s.TransitLog;
    pub const Wal = s.LocalWal.LocalWal;
    pub const Objects = s.LocalSegmentStore.LocalSegmentStore;
    pub const limit = 256 * 1024;
    pub const max_objects = 32;
    pub const Put = s.TransitObjectStore.ImmutablePut;

    frame: Log.Frame,
    objects: []const Put,

    pub fn append(wal: *Wal, frame: Log.Frame) !void {
        const h = frame.header;
        _ = try wal.appendFrame(h.partition_id, h.lsn, h.writer_epoch, h.policy_epoch, h.kind, frame.payload);
    }

    pub fn copyPrefix(wal: *Wal, journal: *Wal, prefix: u64, partition: u64) !void {
        for (0..prefix) |lsn| {
            var batch = try wal.readFrames(t.allocator, partition, lsn, 1);
            defer batch.deinit();
            try append(journal, batch.frames[0]);
        }
    }

    // An independent frontier authenticates the complete bounded set. A
    // durable implementation also needs the allocation inventory and quotas.
    pub fn encode(self: @This(), buffer: []u8) ![]const u8 {
        if (self.objects.len > max_objects or buffer.len > limit) return error.InvalidCutRedo;
        const h = self.frame.header;
        var writer = std.Io.Writer.fixed(buffer);
        try writer.writeInt(u16, @intCast(self.objects.len), .little);
        for (self.objects) |item| {
            try writer.writeInt(u16, @intCast(item.key.len), .little);
            try writer.writeInt(u32, @intCast(item.bytes.len), .little);
            try writer.writeAll(&item.sha256);
            try writer.writeAll(item.key);
            try writer.writeAll(item.bytes);
        }
        const frame = try Log.encodeFrame(h.partition_id, h.writer_epoch, h.policy_epoch, h.lsn, h.timestamp_ms, h.kind, self.frame.payload, buffer[writer.end..]);
        return buffer[0 .. writer.end + frame.len];
    }

    pub fn decode(input: []const u8, expected: [32]u8, puts: *[max_objects]Put) !@This() {
        if (input.len > limit) return error.InvalidCutRedo;
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(input, &digest, .{});
        if (!std.mem.eql(u8, &expected, &digest)) return error.InvalidCutRedo;
        var reader = std.Io.Reader.fixed(input);
        const count = try reader.takeInt(u16, .little);
        if (count > max_objects) return error.InvalidCutRedo;
        for (puts[0..count], 0..) |*item, index| {
            const key_len = try reader.takeInt(u16, .little);
            const length = try reader.takeInt(u32, .little);
            const hash = (try reader.takeArray(32)).*;
            const key = try reader.take(key_len);
            try s.TransitObjectStore.validateKey(key);
            for (puts[0..index]) |earlier| {
                if (std.mem.eql(u8, earlier.key, key)) return error.DuplicateObjectKey;
            }
            const bytes = try reader.take(length);
            std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
            if (!std.mem.eql(u8, &hash, &digest)) return error.InvalidCutRedo;
            item.* = .{ .key = key, .bytes = bytes, .sha256 = hash };
        }
        const suffix = reader.buffered();
        const decoded = try Log.decodeFrame(suffix);
        if (decoded.consumed_bytes != suffix.len or decoded.frame.header.kind != .catalog_ddl) return error.InvalidCutRedo;
        return .{ .frame = decoded.frame, .objects = puts[0..count] };
    }
};
