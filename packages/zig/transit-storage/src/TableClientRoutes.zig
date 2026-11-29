//! Secondary indexes for account-routed Table decisions. All three successor
//! roots are staged in the accepting Table's existing immutable page batch.
const std = @import("std");
const p = @import("transit_protocol");
const Store = @import("TreeStore.zig");
const evidence = @import("TableEvidence.zig");
const pages = Store.pages;
const d = p.DataLifecycle;

pub const Root = struct {
    last_id: u64,
    count: u64,
    tokens: pages.Reference,
    operations: pages.Reference,
    accounts: pages.Reference,

    pub fn validate(self: Root) !void {
        if (self.count == 0 or self.last_id <= self.count or self.last_id > p.max_counter)
            return error.InvalidTableClientOriginal;
        for ([_]pages.Reference{ self.tokens, self.operations, self.accounts }) |ref| {
            if (std.mem.allEqual(u8, &ref.location, 0) or std.mem.allEqual(u8, &ref.digest, 0)) return error.InvalidDataIndexReference;
        }
    }
};

pub const Keys = struct {
    token: [32]u8,
    account: [32]u8,
    operation: pages.Key,
};

/// Terminal routed decisions retain their original byte and operation charges.
/// Pending and transaction capacity remain with the Catalog.
pub const Usage = struct {
    limits: d.ClientLimits,
    operations: u64,
    bytes: u64,

    fn encode(self: Usage) !pages.Value {
        var bytes: [40]u8 = undefined;
        inline for (.{ self.limits.operations, self.limits.bytes, self.limits.pending, self.operations, self.bytes }, 0..) |v, i|
            std.mem.writeInt(u64, bytes[i * 8 ..][0..8], v, .little);
        return pages.Value.init(&bytes);
    }
    fn decode(value: pages.Value) !Usage {
        if (value.len != 40) return error.InvalidTableClientOriginal;
        const b = &value.data;
        const result: Usage = .{
            .limits = .{ .operations = std.mem.readInt(u64, b[0..8], .little), .bytes = std.mem.readInt(u64, b[8..16], .little), .pending = std.mem.readInt(u64, b[16..24], .little) },
            .operations = std.mem.readInt(u64, b[24..32], .little),
            .bytes = std.mem.readInt(u64, b[32..40], .little),
        };
        try result.limits.validate();
        if (result.operations == 0 or result.operations > result.limits.operations or result.bytes > result.limits.bytes or result.bytes / result.operations < 512) return error.InvalidTableClientOriginal;
        return result;
    }
};

pub fn usage(tree: pages.Tree(Store), prior: ?Root, account: [32]u8) !?Usage {
    const root = prior orelse return null;
    const value = try tree.get(root.accounts, try pages.Key.init(&account)) orelse return null;
    return try Usage.decode(value);
}

pub fn append(tree: pages.Tree(Store), prior: ?Root, keys: Keys, id: u64, budget: d.ClientBudget, pointer: pages.Value) !Root {
    try budget.validate();
    _ = try evidence.decodeReference(pointer);
    if (id < 2 or id > p.max_counter or keys.operation.len != 32 or std.mem.readInt(u64, keys.operation.data[24..32], .big) != id)
        return error.InvalidTableClientOriginal;
    const token = try pages.Key.init(&keys.token);
    if (prior) |root| {
        try root.validate();
        if (id <= root.last_id) return error.InvalidTableClientOriginal;
        if (try tree.get(root.tokens, token) != null or try tree.get(root.operations, keys.operation) != null)
            return error.ClientTokenConflict;
    }
    var charge = (try usage(tree, prior, keys.account)) orelse Usage{ .limits = budget.limits, .bytes = 0, .operations = 0 };
    if (!std.meta.eql(charge.limits, budget.limits)) return error.ClientBudgetConflict;
    if (charge.operations >= charge.limits.operations or budget.bytes > charge.limits.bytes - charge.bytes) return error.ClientTokenCapacity;
    charge.bytes += budget.bytes;
    charge.operations += 1;
    const root: Root = .{
        .last_id = id,
        .count = if (prior) |r| r.count + 1 else 1,
        .tokens = try tree.put(if (prior) |r| r.tokens else null, token, pointer),
        .operations = try tree.put(if (prior) |r| r.operations else null, keys.operation, try pages.Value.init(&keys.token)),
        .accounts = try tree.put(if (prior) |r| r.accounts else null, try pages.Key.init(&keys.account), try charge.encode()),
    };
    try root.validate();
    return root;
}
