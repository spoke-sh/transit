//! Move assignment dots into the checkpoint namespace in their original
//! lexical order. Replica sequence one is then available in the new epoch.
const std = @import("std");
const Index = @import("DocumentIndex.zig");
const TreeStore = @import("TreeStore.zig");
const Dot = @import("transit_document").LogicalChange.Dot;
const pages = TreeStore.pages;
const Tree = pages.Tree(TreeStore);

const Ranks = struct {
    tree: Tree,
    root: ?pages.Reference = null,
    count: u64 = 0,

    fn record(self: *Ranks, raw: []const u8) !void {
        if (raw.len != 26) return error.InvalidLogicalState;
        try Dot.fromBytes(raw[0..26]).validate(false);
        self.count = try std.math.add(u64, self.count, 1);
        var rank: [8]u8 = undefined;
        std.mem.writeInt(u64, &rank, self.count, .big);
        self.root = try self.tree.put(self.root, try pages.Key.init(raw), try pages.Value.init(&rank));
    }

    fn translate(self: *Ranks, raw: *[26]u8) !void {
        if (Dot.fromBytes(raw).eql(.root)) return;
        const rank = try self.tree.get(self.root, try pages.Key.init(raw)) orelse return error.InvalidLogicalState;
        if (rank.len != 8) return error.InvalidLogicalState;
        const dot: Dot = .{ .sequence = std.mem.readInt(u64, rank.data[0..8], .big) };
        try dot.validate(false);
        raw.* = dot.bytes();
    }

    fn rewrite(self: *Ranks, entry: *Index.Entry) !bool {
        const key = &entry.key;
        const value = &entry.value;
        switch (key.data[0]) {
            'H' => {
                if (key.len != 25 or value.len != 48) return error.InvalidLogicalState;
                return false;
            },
            'A' => {
                if (key.len != 27 or value.len != 66) return error.InvalidLogicalState;
                try self.translate(key.data[1..27]);
                try self.translate(value.data[0..26]);
                const Register = @import("transit_document").CausalTree(Index).Register;
                const register = std.enums.fromInt(Register, value.data[65]) orelse return error.InvalidLogicalState;
                if (register == .element) try self.translate(value.data[26..52]);
            },
            'E' => {
                if (key.len != 59 or value.len != 8) return error.InvalidLogicalState;
                try self.translate(key.data[1..27]);
                try self.translate(key.data[27..53]);
            },
            's' => {
                if (key.len != 27 or value.len != 94) return error.InvalidLogicalState;
                try self.translate(key.data[1..27]);
                try self.translate(value.data[0..26]);
                try self.translate(value.data[26..52]);
            },
            'c' => {
                if (key.len != 91 or value.len != 26) return error.InvalidLogicalState;
                try self.translate(key.data[1..27]);
                try self.translate(key.data[27..53]);
                try self.translate(value.data[0..26]);
                // Keep the birth priority of old siblings. New-epoch inserts
                // have their own priority even when a replica restarts at one.
            },
            'b', 'x' => {
                if (key.len != 31 or value.len == 0) return error.InvalidLogicalState;
                try self.translate(key.data[1..27]);
            },
            'F' => {
                if (key.len != 59 or value.len != 8) return error.InvalidLogicalState;
                try self.translate(key.data[1..27]);
            },
            'N', 'R' => {
                if (key.len != 64 or (key.data[1] != 'F' and (key.data[0] != 'R' or key.data[1] != 'E'))) return error.InvalidLogicalState;
                try self.translate(key.data[2..28]);
                if (key.data[1] == 'E') try self.translate(key.data[28..54]);
                if (key.data[0] == 'R') {
                    if (value.len != 26) return error.InvalidLogicalState;
                    try self.translate(value.data[0..26]);
                }
            },
            'V' => {
                if (key.len != 32 or key.data[1] != 'A') return error.InvalidLogicalState;
                try self.translate(key.data[2..28]);
            },
            else => return error.InvalidLogicalState,
        }
        return true;
    }
};

pub fn rebuild(old: Index.Root, store: *Index.Store, rank_store: *TreeStore, byte_budget: usize, steps: u32, guard: anytype) !Index.Root {
    // One pass indexes old dots, the second rebuilds records and dependencies.
    if (old.entries > steps / 2) return error.DocumentEvaluationBudget;
    const prior: Index = .{ .root = old };
    var ranks: Ranks = .{ .tree = .{ .store = rank_store } };
    try rank_store.begin(byte_budget);
    defer rank_store.end();
    var after: ?Index.Key = null;
    var count: u64 = 0;
    while (try prior.next(store, after)) |entry| {
        count += 1;
        if (count > old.entries) return error.InvalidLogicalState;
        if (entry.key.data[0] == 'A') try ranks.record(entry.key.slice()[1..]);
        after = entry.key;
    }
    if (count != old.entries) return error.InvalidLogicalState;
    after = null;
    var result: Index = .{};
    while (try prior.next(store, after)) |entry| {
        after = entry.key;
        var next = entry;
        if (!try ranks.rewrite(&next)) continue;
        _ = try guard.acquire(guard.context);
        guard.release(guard.context);
        // Fixed canonical packing makes retry independent of cache or batch size.
        const candidate = try store.begin(result, byte_budget);
        errdefer if (store.active) store.abort();
        result = try store.seal(try candidate.put(store, next.key, next.value));
    }
    return result.root orelse error.InvalidLogicalState;
}
