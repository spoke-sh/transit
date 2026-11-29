//! Immutable RGA edges and span-local tombstones. One cursor follows a pinned
//! index without retaining a stack of ancestors or materializing a sequence.
const std = @import("std");
const m = @import("LogicalChange.zig");
const Dot = m.Dot;
pub const chunk_bytes = 240;
pub const Anchor = m.Anchor;
pub const Cursor = struct { span: Dot = .root, offset: u32 = 0, after: ?Dot = null, complete: bool = false };
pub const Range = m.Range;
pub const Kind = enum(u8) { list, text };

pub fn Sequence(comptime Index: type) type {
    return struct {
        const Self = @This();
        const Key = Index.Key;
        const Value = Index.Value;
        const Node = struct { owner: Dot, parent: Anchor, extent: u32, order: [34]u8 };
        pub const Step = union(enum) { progress, complete, element: Dot, text: Value };

        index: Index,
        steps: u32 = 0,
        limit: u32,

        fn tick(self: *Self) !void {
            if (self.steps >= self.limit) return error.DocumentEvaluationBudget;
            self.steps += 1;
        }
        fn get(self: *Self, store: anytype, key: Key) !?Value {
            try self.tick();
            return self.index.get(store, key);
        }
        fn put(self: *Self, store: anytype, key: Key, bytes: []const u8) !void {
            try self.tick();
            self.index = try self.index.put(store, key, try Value.init(bytes));
        }
        fn keyFor(tag: u8, id: Dot, part_no: ?u32) !Key {
            var buf: [31]u8 = undefined;
            buf[0] = tag;
            buf[1..27].* = id.bytes();
            if (part_no) |n| {
                std.mem.writeInt(u32, buf[27..31], n, .big);
                return Key.init(&buf);
            }
            return Key.init(buf[0..27]);
        }
        fn priority(epoch: u64, id: Dot) [34]u8 {
            var out: [34]u8 = undefined;
            std.mem.writeInt(u64, out[0..8], epoch, .big);
            std.mem.writeInt(u64, out[8..16], id.sequence, .big);
            out[16..32].* = id.replica;
            std.mem.writeInt(u16, out[32..34], id.ordinal, .big);
            for (&out) |*b| b.* = ~b.*;
            return out;
        }
        fn edge(owner: Dot, anchor: Anchor, order: ?[34]u8) !Key {
            var buf: [91]u8 = undefined;
            buf[0] = 'c';
            buf[1..27].* = owner.bytes();
            buf[27..53].* = anchor.span.bytes();
            std.mem.writeInt(u32, buf[53..57], anchor.offset, .big);
            if (order) |value| {
                buf[57..91].* = value;
                return Key.init(&buf);
            }
            return Key.init(buf[0..57]);
        }
        fn node(self: *Self, store: anytype, owner: Dot, id: Dot) !Node {
            const v = try self.get(store, try keyFor('s', id, null)) orelse return error.DocumentDependencyMissing;
            if (v.len != 94) return error.InvalidLogicalState;
            const result: Node = .{ .owner = Dot.fromBytes(v.data[0..26]), .parent = .{ .span = Dot.fromBytes(v.data[26..52]), .offset = std.mem.readInt(u32, v.data[52..56], .big) }, .extent = std.mem.readInt(u32, v.data[56..60], .big), .order = v.data[60..94].* };
            if (!result.owner.eql(owner)) return error.DocumentWrongDependency;
            return result;
        }
        pub fn requireElement(self: *Self, store: anytype, owner: Dot, id: Dot) !void {
            _ = try self.node(store, owner, id);
        }
        fn part(self: *Self, store: anytype, id: Dot, offset: u32, extent: u32) !Value {
            const base = offset - offset % chunk_bytes;
            if (base >= extent) return error.InvalidLogicalState;
            const v = try self.get(store, try keyFor('b', id, offset / chunk_bytes)) orelse return error.InvalidLogicalState;
            if (v.len != @min(chunk_bytes, extent - base)) return error.InvalidLogicalState;
            return v;
        }
        fn boundary(self: *Self, store: anytype, id: Dot, offset: u32, extent: u32) !void {
            if (offset > extent) return error.InvalidSpanBoundary;
            if (offset == 0 or offset == extent) return;
            const v = try self.part(store, id, offset, extent);
            if (v.data[offset % chunk_bytes] & 0xc0 == 0x80) return error.InvalidSpanBoundary;
        }

        pub fn insert(self: *Self, store: anytype, kind: Kind, owner: Dot, epoch: u64, id: Dot, anchor: Anchor, value: []const u8) !void {
            try owner.validate(false);
            try id.validate(false);
            try anchor.span.validate(true);
            if (epoch == 0 or id.eql(anchor.span) or value.len > std.math.maxInt(u32)) return error.InvalidLogicalOperation;
            if (kind == .text) {
                if (value.len == 0 or !std.unicode.utf8ValidateSlice(value)) return error.InvalidUtf8Span;
            } else if (value.len != 0) return error.InvalidLogicalOperation;
            if (anchor.span.eql(.root)) {
                if (anchor.offset != 0) return error.InvalidSpanBoundary;
            } else {
                const parent = try self.node(store, owner, anchor.span);
                if (kind == .text) try self.boundary(store, anchor.span, anchor.offset, parent.extent) else if (anchor.offset != 1) return error.InvalidSpanBoundary;
            }
            const key = try keyFor('s', id, null);
            if (try self.get(store, key) != null) return error.DocumentIdentityConflict;
            const order = priority(epoch, id);
            var record: [94]u8 = undefined;
            record[0..26].* = owner.bytes();
            record[26..52].* = anchor.span.bytes();
            std.mem.writeInt(u32, record[52..56], anchor.offset, .big);
            std.mem.writeInt(u32, record[56..60], if (kind == .text) @intCast(value.len) else 1, .big);
            record[60..94].* = order;
            try self.put(store, key, &record);
            try self.put(store, try edge(owner, anchor, order), &id.bytes());
            var offset: usize = 0;
            while (offset < value.len) : (offset += chunk_bytes) {
                try self.put(store, try keyFor('b', id, @intCast(offset / chunk_bytes)), value[offset..@min(offset + chunk_bytes, value.len)]);
            }
        }

        const Mask = [chunk_bytes / 8]u8;
        fn mask(self: *Self, store: anytype, id: Dot, part_no: u32) !Mask {
            const v = try self.get(store, try keyFor('x', id, part_no)) orelse return @splat(0);
            if (v.len != @sizeOf(Mask)) return error.InvalidLogicalState;
            return v.data[0..@sizeOf(Mask)].*;
        }
        fn deleted(bits: Mask, offset: u32) bool {
            const i = offset % chunk_bytes;
            return bits[i / 8] & (@as(u8, 1) << @intCast(i % 8)) != 0;
        }
        pub fn erase(self: *Self, store: anytype, kind: Kind, owner: Dot, range: Range) !void {
            try range.span.validate(false);
            const entry = try self.node(store, owner, range.span);
            if (range.start >= range.end or range.end > entry.extent) return error.InvalidDeleteRange;
            if (kind == .text) {
                try self.boundary(store, range.span, range.start, entry.extent);
                try self.boundary(store, range.span, range.end, entry.extent);
            }
            var offset = range.start;
            while (offset < range.end) {
                const part_no = offset / chunk_bytes;
                var bits = try self.mask(store, range.span, part_no);
                const old = bits;
                const count = @min(chunk_bytes - offset % chunk_bytes, range.end - offset);
                for (offset % chunk_bytes..offset % chunk_bytes + count) |i| bits[i / 8] |= @as(u8, 1) << @intCast(i % 8);
                if (!std.mem.eql(u8, &bits, &old)) try self.put(store, try keyFor('x', range.span, part_no), &bits);
                offset += count;
            }
        }

        // A child, an ascent, a bounded run of deleted bytes or one data page
        // is one step. Even an entirely deleted forest admits finite pages.
        pub fn read(self: *Self, store: anytype, kind: Kind, owner: Dot, cursor: *Cursor, byte_limit: u32) !Step {
            if (cursor.complete) return .complete;
            const root = cursor.span.eql(.root);
            const here = if (root) null else try self.node(store, owner, cursor.span);
            const extent = if (here) |n| n.extent else 0;
            if (cursor.offset > extent) return error.InvalidDocumentCursor;
            const anchor: Anchor = .{ .span = cursor.span, .offset = cursor.offset };
            const last = if (cursor.after) |id| last: {
                const child = try self.node(store, owner, id);
                if (!std.meta.eql(child.parent, anchor)) return error.InvalidDocumentCursor;
                break :last child.order;
            } else null;
            const start = try edge(owner, anchor, last);
            try self.tick();
            var boundary_offset = extent;
            if (try self.index.next(store, start)) |found| {
                if (std.mem.startsWith(u8, found.key.slice(), start.slice()[0..53])) {
                    if (found.key.len != 91 or found.value.len != 26) return error.InvalidLogicalState;
                    boundary_offset = std.mem.readInt(u32, found.key.data[53..57], .big);
                    if (boundary_offset < cursor.offset or boundary_offset > extent) return error.InvalidLogicalState;
                    if (boundary_offset == cursor.offset) {
                        cursor.* = .{ .span = Dot.fromBytes(found.value.data[0..26]) };
                        return .progress;
                    }
                }
            }
            if (cursor.offset == extent) {
                if (here) |n| {
                    const completed_child = cursor.span;
                    cursor.* = .{ .span = n.parent.span, .offset = n.parent.offset, .after = completed_child };
                    return .progress;
                }
                cursor.complete = true;
                return .complete;
            }
            const from = cursor.offset;
            const bits = try self.mask(store, cursor.span, from / chunk_bytes);
            const hidden = deleted(bits, from);
            if (kind == .list) {
                if (from != 0 or extent != 1) return error.InvalidLogicalState;
                cursor.offset = 1;
                cursor.after = null;
                return if (hidden) .progress else .{ .element = cursor.span };
            }
            // Include up to three bytes from the following physical chunk
            // when a UTF-8 scalar straddles its edge. Delete endpoints and
            // child anchors always lie on scalar boundaries.
            const column = from % chunk_bytes;
            const chunk_end = @min(boundary_offset - from, chunk_bytes - column);
            var count: u32 = 1;
            while (count < chunk_end and deleted(bits, from + count) == hidden) : (count += 1) {}
            const part_value = try self.part(store, cursor.span, from, extent);
            var output: Value = .{};
            const limit = if (hidden) chunk_bytes else @min(byte_limit, chunk_bytes);
            if (limit == 0) return error.DocumentReadLimitExceeded;
            count = @min(count, limit);
            @memcpy(output.data[0..count], part_value.data[column..][0..count]);
            if (from + count < extent and column + count == chunk_bytes) {
                const following = try self.part(store, cursor.span, from + count, extent);
                var continuation: u32 = 0;
                while (continuation < following.len and following.data[continuation] & 0xc0 == 0x80) : (continuation += 1) {}
                if (continuation > 3) return error.InvalidLogicalState;
                if (continuation <= limit - count) {
                    @memcpy(output.data[count..][0..continuation], following.data[0..continuation]);
                    count += continuation;
                } else {
                    while (count > 0 and output.data[count - 1] & 0xc0 == 0x80) count -= 1;
                    if (count > 0) count -= 1;
                }
            } else if (column + count < part_value.len) {
                while (count > 0 and part_value.data[column + count] & 0xc0 == 0x80) count -= 1;
            }
            if (count == 0) return error.DocumentReadLimitExceeded;
            output.len = @intCast(count);
            @memset(output.data[count..], 0);
            if (!std.unicode.utf8ValidateSlice(output.slice())) return error.InvalidLogicalState;
            cursor.offset += count;
            cursor.after = null;
            return if (hidden) .progress else .{ .text = output };
        }
    };
}
