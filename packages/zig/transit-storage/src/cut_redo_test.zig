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
    inventory: ?Inventory = null,

    /// The exclusive disk experiment binds the exact inventory prefix
    /// and the subset which still needs a creation or reuse record.
    pub const Inventory = struct { tail: u64, cursor: u64, activity: u64, missing: u32 };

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

    // A disposable journal accepts an entire cut at its actual catalog
    // position. DiskWal owns the durable end. Only this experiment decodes
    // manifest_checkpoint frames as redo. Never open these as catalog files.
    pub fn publish(self: @This(), journal: *Wal, scratch: []u8) !void {
        if (scratch.len < 32 or scratch.len > limit + 32) return error.InvalidCutRedo;
        const bytes = try self.encode(scratch[32..]);
        std.crypto.hash.sha2.Sha256.hash(bytes, scratch[0..32], .{});
        const h = self.frame.header;
        _ = try journal.appendFrame(h.partition_id, h.lsn, h.writer_epoch, h.policy_epoch, .manifest_checkpoint, scratch[0 .. 32 + bytes.len]);
    }

    pub fn fromJournal(outer: Log.Frame, puts: *[max_objects]Put) !@This() {
        if (outer.header.kind != .manifest_checkpoint or outer.payload.len < 32) return error.InvalidCutRedo;
        const cut = try decode(outer.payload[32..], outer.payload[0..32].*, puts);
        const h = cut.frame.header;
        inline for (.{ "partition_id", "writer_epoch", "policy_epoch", "lsn" }) |field| {
            if (@field(h, field) != @field(outer.header, field)) return error.InvalidCutRedo;
        }
        return cut;
    }

    // Match the disk WAL's own rotation rule in this fault fixture. A
    // segment smaller than each record puts each append at offset zero.
    pub const rotating: Wal.DiskOptions = .{ .segment_bytes = 256 };

    // Leave a frame without replacing the prior frontier. The fault is
    // scoped to the disposable owner and all synchronous helpers join.
    pub fn interrupt(self: @This(), journal: *Wal, scratch: []u8) !void {
        const Fault = struct {
            fn fail(_: ?*anyopaque, _: std.Io.File) std.Io.File.SyncError!void {
                return error.InputOutput;
            }
        };
        const disk = journal.disk.?;
        const original = disk.io;
        var calls = original.vtable.*;
        calls.fileSync = Fault.fail;
        disk.io.vtable = &calls;
        defer disk.io = original;
        try t.expectError(error.InputOutput, self.publish(journal, scratch));
        try t.expectError(error.WalRecoveryRequired, journal.tailLsn(self.frame.header.partition_id));
    }

    pub fn tearLast(dir: std.Io.Dir, partition: u64, lsn: u64) !void {
        var name: [112]u8 = undefined;
        const path = try std.fmt.bufPrint(&name, "journal/part-{d}-{d}.twal", .{ partition, lsn });
        const file = try dir.openFile(t.io, path, .{ .mode = .read_write });
        defer file.close(t.io);
        const size = try file.length(t.io);
        try t.expect(size > Log.header_bytes);
        try file.setLength(t.io, size - 1);
        try file.sync(t.io);
    }

    // An independent frontier authenticates the complete bounded set.
    pub fn encode(self: @This(), buffer: []u8) ![]const u8 {
        if (self.objects.len > max_objects or buffer.len > limit) return error.InvalidCutRedo;
        const h = self.frame.header;
        var writer = std.Io.Writer.fixed(buffer);
        try writer.writeInt(u16, @intCast(self.objects.len), .little);
        try writer.writeByte(@intFromBool(self.inventory != null));
        if (self.inventory) |base| {
            inline for (.{ "tail", "cursor", "activity" }) |field| try writer.writeInt(u64, @field(base, field), .little);
            try writer.writeInt(u32, base.missing, .little);
        }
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
        const inventory: ?Inventory = switch (try reader.takeByte()) {
            0 => null,
            1 => .{
                .tail = try reader.takeInt(u64, .little),
                .cursor = try reader.takeInt(u64, .little),
                .activity = try reader.takeInt(u64, .little),
                .missing = try reader.takeInt(u32, .little),
            },
            else => return error.InvalidCutRedo,
        };
        if (inventory) |base| {
            if (base.cursor > base.tail or base.activity > base.tail or
                (count < max_objects and (base.missing >> @intCast(count)) != 0)) return error.InvalidCutRedo;
        }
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
        return .{ .frame = decoded.frame, .objects = puts[0..count], .inventory = inventory };
    }
};
