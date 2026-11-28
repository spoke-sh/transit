//! Explicit trust anchors owned by a finite connector invocation. The digest
//! commits to the DER certificates in the bundle actually used by TLS.
const std = @import("std");
const Self = @This();
bundle: std.crypto.Certificate.Bundle = .empty,

pub fn load(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !Self {
    var self: Self = .{};
    errdefer self.deinit(allocator);
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    const size = try file.length(io);
    if (size > 1024 * 1024) return error.CertificateAuthorityBundleTooBig;
    var reader = std.Io.File.Reader.initSize(file, io, &.{}, size);
    try self.bundle.addCertsFromFile(allocator, &reader, std.Io.Clock.real.now(io).toSeconds());
    if (self.bundle.map.count() == 0) return error.EmptyCertificateAuthorityBundle;
    return self;
}

pub fn digest(self: *const Self) [32]u8 {
    var result: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(self.bundle.bytes.items, &result, .{});
    return result;
}

pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
    self.bundle.deinit(allocator);
}
