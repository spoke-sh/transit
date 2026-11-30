//! Digest of an immutable finite publication, independent of its storage owner.
const std = @import("std");
const Sha256 = std.crypto.hash.sha2.Sha256;
pub const chunk_bytes = 256;
pub const Spec = struct {
    format: u32,
    length: u32,
    digest: [32]u8,
    pub fn chunks(self: Spec) u32 {
        return self.length / chunk_bytes + @intFromBool(self.length % chunk_bytes != 0);
    }
    pub fn size(self: Spec, index: u32) !u16 {
        if (index >= self.chunks()) return error.InvalidPublicationOrdinal;
        return @intCast(@min(chunk_bytes, self.length - index * chunk_bytes));
    }
    pub fn validate(self: Spec) !void {
        if (self.format == 0) return error.InvalidPublicationFormat;
    }
};
/// A streaming chain, independent of chunk delivery or native hash state layout.
pub const Digest = struct {
    pub fn initial(format: u32, length: u32) [32]u8 {
        var hash = Sha256.init(.{});
        hash.update("transit.station.publication.v1\x00");
        var header: [8]u8 = undefined;
        std.mem.writeInt(u32, header[0..4], format, .little);
        std.mem.writeInt(u32, header[4..8], length, .little);
        hash.update(&header);
        return hash.finalResult();
    }
    pub fn next(chain: [32]u8, index: u32, bytes: []const u8) ![32]u8 {
        if (bytes.len == 0 or bytes.len > chunk_bytes) return error.InvalidPublicationChunk;
        var hash = Sha256.init(.{});
        hash.update(&.{1});
        hash.update(&chain);
        var header: [6]u8 = undefined;
        std.mem.writeInt(u32, header[0..4], index, .little);
        std.mem.writeInt(u16, header[4..6], @intCast(bytes.len), .little);
        hash.update(&header);
        hash.update(bytes);
        return hash.finalResult();
    }
    /// Convenience for already-owned finite input, never used to load a record.
    pub fn of(format: u32, bytes: []const u8) !Spec {
        if (bytes.len > std.math.maxInt(u32)) return error.PublicationTooLarge;
        var spec: Spec = .{ .format = format, .length = @intCast(bytes.len), .digest = initial(format, @intCast(bytes.len)) };
        try spec.validate();
        for (0..spec.chunks()) |i| {
            const offset = i * chunk_bytes;
            spec.digest = try next(spec.digest, @intCast(i), bytes[offset..][0..try spec.size(@intCast(i))]);
        }
        return spec;
    }
};
