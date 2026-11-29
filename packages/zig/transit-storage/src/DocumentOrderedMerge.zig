//! Paged three-way merge of exact ordered tree roots. The stack contains one
//! frame per open map. Payloads, names, raw parts and subtrees stay in storage.
const std = @import("std");
const Index = @import("DocumentIndex.zig");
const ordered = @import("DocumentOrderedTree.zig");
const change = @import("transit_document").OrderedChange;

pub const Input = struct { index: Index, nodes: u64, parts: u64 };
const Ref = struct { side: usize, begin: u64, end: u64 };
const Triple = [3]?Ref;
const Cursors = [3]u64;
const Frame = struct { refs: Triple, next: Cursors = .{ 0, 0, 0 }, mode: enum { visit, names, aligned } = .visit };
const Hash = std.crypto.hash.sha2.Sha256;

const Walker = struct {
    inputs: [3]Input,
    builder: *ordered.Builder,
    // A source's raw parts keep their original ordering, with a disjoint
    // output interval for each parent. The merge inputs recover the mapping.
    part_base: [3]u64 = .{ 0, 0, 0 },

    fn metadata(self: *Walker, ref: Ref) !ordered.Node {
        return ordered.node(self.inputs[ref.side].index, self.builder.store, ref.begin, self.builder.budget);
    }
    fn nextPart(self: *Walker, side: usize, after: Index.Key) !?struct { key: Index.Key, id: u64, value: ordered.Part } {
        try self.builder.budget.charge();
        const entry = try self.inputs[side].index.next(self.builder.store, after) orelse return null;
        if (entry.key.data[0] != 'P') return null;
        if (entry.key.len != 17 or std.mem.readInt(u64, entry.key.data[9..17], .big) != 0) return error.InvalidOrderedState;
        return .{ .key = entry.key, .id = std.mem.readInt(u64, entry.key.data[1..9], .big), .value = try ordered.Part.decode(entry.value) };
    }
    fn copyParts(self: *Walker, side: usize) !void {
        self.part_base[side] = self.builder.parts;
        var after = try ordered.key('P', 0, 0);
        while (try self.nextPart(side, after)) |part| {
            const id = try std.math.add(u64, self.builder.parts, 1);
            try self.builder.copyPartAs(self.inputs[side].index, part.id, id, part.value);
            after = part.key;
        }
        if (self.builder.parts - self.part_base[side] != self.inputs[side].parts) return error.InvalidOrderedState;
    }
    fn outputPart(self: *Walker, side: usize, id: u64) !u64 {
        var n = self.part_base[side];
        var after = try ordered.key('P', 0, 0);
        while (try self.nextPart(side, after)) |part| {
            n = try std.math.add(u64, n, 1);
            if (part.id == id) return n;
            if (part.id > id) break;
            after = part.key;
        }
        return error.InvalidOrderedSpan;
    }
    fn chunk(self: *Walker, ref: Ref, tag: u8, offset: u32, total: u32) !Index.Value {
        const value = try ordered.get(self.inputs[ref.side].index, self.builder.store, tag, ref.begin, offset / ordered.chunk_bytes, self.builder.budget);
        if (value.len != @min(ordered.chunk_bytes, total - offset)) return error.InvalidOrderedState;
        return value;
    }
    fn hashBytes(self: *Walker, h: *Hash, ref: Ref, tag: u8, total: u32) !void {
        var at: u32 = 0;
        while (at < total) {
            const v = try self.chunk(ref, tag, at, total);
            h.update(v.slice());
            at += v.len;
        }
    }
    fn digest(self: *Walker, value: ?Ref) ![32]u8 {
        var h = Hash.init(.{});
        h.update("transit.document.ordered.merge.subtree.v1");
        if (value) |ref| {
            const start = (try self.metadata(ref)).depth;
            var row = ref;
            while (row.begin < ref.end) : (row.begin += 1) {
                var n = try self.metadata(row);
                n.depth = try std.math.sub(u32, n.depth, start);
                h.update((try n.encode()).slice());
                try self.hashBytes(&h, row, 'K', n.name_bytes);
                try self.hashBytes(&h, row, 'V', n.value_bytes);
                if (n.span) |span| h.update(&(try ordered.part(self.inputs[ref.side].index, self.builder.store, span.part, self.builder.budget)).digest);
            }
        }
        return h.finalResult();
    }
    fn compareNames(self: *Walker, a: Ref, b: Ref) !std.math.Order {
        const x = (try self.metadata(a)).name_bytes;
        const y = (try self.metadata(b)).name_bytes;
        var at: u32 = 0;
        while (at < @min(x, y)) {
            const left = try self.chunk(a, 'K', at, x);
            const right = try self.chunk(b, 'K', at, y);
            const n = @min(left.len, right.len);
            const cmp = std.mem.order(u8, left.data[0..n], right.data[0..n]);
            if (cmp != .eq) return cmp;
            at += n;
        }
        return std.math.order(x, y);
    }
    fn child(self: *Walker, parent: ?Ref, at: u64) !?Ref {
        const ref = parent orelse return null;
        if (at >= ref.end) return null;
        return .{ .side = ref.side, .begin = at, .end = try ordered.subtreeEnd(self.inputs[ref.side].index, self.builder.store, at, ref.end, self.builder.budget) };
    }
    fn copy(self: *Walker, ref: Ref, depth: u32) !void {
        var row = ref;
        const initial = (try self.metadata(ref)).depth;
        while (row.begin < ref.end) : (row.begin += 1) {
            var n = try self.metadata(row);
            n.depth = try std.math.add(u32, try std.math.sub(u32, n.depth, initial), depth);
            if (n.span) |*span| span.part = try self.outputPart(ref.side, span.part);
            try self.builder.copyAs(self.inputs[ref.side].index, row.begin, n);
        }
    }
    fn container(self: *Walker, ref: Ref, depth: u32, kind: change.Kind) !void {
        const row = try self.metadata(ref);
        try self.builder.copyAs(self.inputs[ref.side].index, ref.begin, .{ .kind = kind, .depth = depth, .name_bytes = row.name_bytes, .value_bytes = 0, .span = null });
    }
    fn shape(self: *Walker, ref: Ref) !enum { sorted, unique, duplicate } {
        var previous: ?Ref = null;
        var sorted = true;
        var at = ref.begin + 1;
        while (try self.child(ref, at)) |item| {
            if (previous) |prev| switch (try self.compareNames(prev, item)) {
                .eq => return .duplicate,
                .gt => sorted = false,
                .lt => {},
            };
            previous = item;
            at = item.end;
        }
        if (sorted) return .sorted;
        at = ref.begin + 1;
        while (try self.child(ref, at)) |item| {
            var probe = item.end;
            while (try self.child(ref, probe)) |other| {
                if (try self.compareNames(item, other) == .eq) return .duplicate;
                probe = other.end;
            }
            at = item.end;
        }
        return .unique;
    }
    fn aligned(self: *Walker, refs: Triple) !bool {
        if (refs[0] == null) return false;
        var at = starts(refs);
        while (true) {
            const a = try self.child(refs[0], at[0]);
            const b = try self.child(refs[1], at[1]);
            const c = try self.child(refs[2], at[2]);
            if (a == null or b == null or c == null) return a == null and b == null and c == null;
            if (try self.compareNames(a.?, b.?) != .eq or try self.compareNames(a.?, c.?) != .eq) return false;
            at = .{ a.?.end, b.?.end, c.?.end };
        }
    }
    fn visit(self: *Walker, frame: *Frame, depth: u32) !void {
        const refs = frame.refs;
        const hashes = .{ try self.digest(refs[0]), try self.digest(refs[1]), try self.digest(refs[2]) };
        const equal_lr = std.mem.eql(u8, &hashes[1], &hashes[2]);
        const equal_bl = std.mem.eql(u8, &hashes[0], &hashes[1]);
        if (equal_lr or equal_bl or std.mem.eql(u8, &hashes[0], &hashes[2])) {
            if (refs[if (equal_bl) @as(usize, 2) else 1]) |chosen| try self.copy(chosen, depth);
            return;
        }
        const name = refs[1] orelse refs[2] orelse return error.InvalidOrderedState;
        var maps = refs[1] != null and refs[2] != null;
        var sorted = true;
        if (maps) for (refs) |value| {
            if (value) |ref| {
                if ((try self.metadata(ref)).kind != .map or try self.compareNames(name, ref) != .eq) {
                    maps = false;
                    break;
                }
                switch (try self.shape(ref)) {
                    .sorted => {},
                    .unique => sorted = false,
                    .duplicate => {
                        maps = false;
                        break;
                    },
                }
            }
        };
        if (maps and (sorted or try self.aligned(refs))) {
            try self.container(name, depth, .map);
            frame.mode = if (sorted) .names else .aligned;
            frame.next = starts(refs);
            return;
        }
        try self.container(name, depth, .conflict);
        const child_depth = try std.math.add(u32, depth, 1);
        // Parent order has already been canonicalized by the caller.
        for (refs[1..]) |value| {
            if (value) |ref| try self.copy(ref, child_depth) else try self.builder.add(.{ .depth = child_depth, .kind = .missing }, 0);
        }
    }
    fn next(self: *Walker, frame: *Frame) !?Triple {
        var refs: Triple = undefined;
        var smallest: ?Ref = null;
        for (&refs, frame.refs, frame.next) |*value, parent, at| {
            value.* = try self.child(parent, at);
            if (value.*) |ref| if (smallest == null or (frame.mode == .names and try self.compareNames(ref, smallest.?) == .lt)) {
                smallest = ref;
            };
        }
        const selected = smallest orelse return null;
        for (&refs, &frame.next) |*value, *at| {
            if (value.*) |ref| {
                if (frame.mode == .aligned or try self.compareNames(ref, selected) == .eq) at.* = ref.end else value.* = null;
            }
        }
        return refs;
    }
};
fn starts(refs: Triple) Cursors {
    var result: Cursors = undefined;
    for (&result, refs) |*at, ref| at.* = if (ref) |r| r.begin + 1 else 0;
    return result;
}

/// Inputs are base then parents in canonical revision order. Nodes consume a
/// shared evaluation budget including rescans for ambiguous member names.
pub fn build(scratch: std.mem.Allocator, builder: *ordered.Builder, inputs: [3]Input) !Index {
    const stack = try scratch.alloc(Frame, builder.validator.frames.len);
    defer scratch.free(stack);
    var root: Triple = undefined;
    for (&root, inputs, 0..) |*r, input, i| {
        if (input.nodes == 0) return error.InvalidOrderedState;
        r.* = .{ .side = i, .begin = 0, .end = input.nodes };
    }
    var w: Walker = .{ .inputs = inputs, .builder = builder };
    try w.copyParts(1);
    try w.copyParts(2);
    stack[0] = .{ .refs = root };
    var level: usize = 0;
    while (true) {
        const frame = &stack[level];
        if (frame.mode == .visit) try w.visit(frame, @intCast(level));
        if (frame.mode != .visit) if (try w.next(frame)) |children| {
            level += 1;
            if (level >= stack.len) return error.DocumentDepthLimitExceeded;
            stack[level] = .{ .refs = children };
            continue;
        };
        if (level == 0) break;
        level -= 1;
    }
    return builder.finish();
}
