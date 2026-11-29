//! Canonical, bounded object records for private transaction sources. The
//! partition's durable pin determines liveness independently of these bytes.
const std = @import("std");
const p = @import("transit_protocol");
const d = p.DataLifecycle;
const x = p.Transaction;
const Objects = @import("TransitObjectStore.zig");

pub fn For(comptime Source: type, comptime directory: []const u8, comptime magic: *const [8]u8, comptime max_bytes: usize, comptime invalid: anyerror, comptime missing: anyerror) type {
    return struct {
        fn owner(source: Source) d.Operation {
            return if (@hasDecl(Source, "owner")) source.owner() else source.identity.begin;
        }
        pub fn sourceKey(content: d.Content, output: *[96]u8) ![]const u8 {
            try content.validate();
            if (content.bytes <= 40 or content.bytes > max_bytes) return invalid;
            return std.fmt.bufPrint(output, directory ++ "/{x}.data", .{&content.sha256});
        }
        fn encodeSource(value: Source, output: *[max_bytes]u8) ![]const u8 {
            try value.validate();
            output[0..8].* = magic.*;
            output[8..40].* = p.Growth.definition_bytes;
            var writer: std.Io.Writer = .fixed(output[40..]);
            var encoder: std.json.Stringify = .{ .writer = &writer };
            try p.Json.write(value, &encoder);
            return output[0 .. 40 + writer.end];
        }
        pub fn stageSource(objects: Objects.ObjectStore, source: Source) !x.Pin {
            var buffer: [max_bytes]u8 = undefined;
            const bytes = try encodeSource(source, &buffer);
            const content = @import("LogBatch.zig").content(bytes);
            var name: [96]u8 = undefined;
            const stored = try objects.putImmutable(try sourceKey(content, &name), bytes, content.sha256);
            if (stored.size != content.bytes or !std.mem.eql(u8, &stored.sha256, &content.sha256)) return invalid;
            return .{ .owner = owner(source), .content = content };
        }
        pub fn loadSource(objects: Objects.ObjectStore, handle: x.Pin) !Source {
            try handle.owner.validate();
            var name: [96]u8 = undefined;
            const path = try sourceKey(handle.content, &name);
            const metadata = try objects.head(path) orelse return missing;
            if (metadata.size != handle.content.bytes or !std.mem.eql(u8, &metadata.sha256, &handle.content.sha256)) return invalid;
            var buffer: [max_bytes]u8 = undefined;
            const bytes = try objects.getRange(path, 0, @intCast(handle.content.bytes), &buffer);
            if (!std.meta.eql(@import("LogBatch.zig").content(bytes), handle.content) or !std.mem.eql(u8, bytes[0..8], magic)) return invalid;
            if (!std.mem.eql(u8, bytes[8..40], &p.Growth.definition_bytes)) return error.IncompatibleDefinition;
            var scratch: [max_bytes]u8 = undefined;
            var fixed = std.heap.FixedBufferAllocator.init(&scratch);
            const source = std.json.parseFromSliceLeaky(Source, fixed.allocator(), bytes[40..], .{}) catch |err| return if (err == error.OutOfMemory) error.TransactionDecodeLimit else err;
            try source.validate();
            if (!std.meta.eql(owner(source), handle.owner)) return error.TransactionIdentityConflict;
            var canonical: [max_bytes]u8 = undefined;
            if (!std.mem.eql(u8, bytes, try encodeSource(source, &canonical))) return invalid;
            return source;
        }
    };
}
