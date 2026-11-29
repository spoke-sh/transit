//! Per-partition private statement order, exact inputs and evaluated roots.
//! Each successor retains an immutable directory usable by a frozen savepoint.
const std = @import("std");
const p = @import("transit_protocol");
const x = p.Transaction;
const d = p.DataLifecycle;
const T = @import("DocumentTransaction.zig");
const Store = @import("TreeStore.zig");
const pages = Store.pages;
const Objects = @import("TransitObjectStore.zig").ObjectStore;
const Directory = @import("TransactionDirectory.zig");
const Codec = @import("TransactionSourceCodec.zig");

pub const Entry = struct {
    statement: x.Statement,
    change: T.Change,
    outcome: T.Provisional,
    pub fn owner(self: Entry) d.Operation {
        return self.statement.transaction.begin;
    }
    pub fn validate(self: Entry) !void {
        try self.change.requireStatement(self.statement);
        try self.outcome.validate();
        if (!std.meta.eql(self.statement, self.outcome.statement) or !std.meta.eql(self.change.target(), self.outcome.target) or
            (self.change == .mutation) != (self.outcome.state != null)) return error.InvalidDocumentTransaction;
    }
};
pub const Root = struct {
    workspace: T.Workspace,
    entries: pages.Reference,
    count: u64,
    pub fn owner(self: Root) d.Operation {
        return self.workspace.identity.begin;
    }
    pub fn validate(self: Root) !void {
        try self.workspace.validate();
        if (self.count == 0 or self.count > self.workspace.last_statement or std.mem.allEqual(u8, &self.entries.location, 0) or std.mem.allEqual(u8, &self.entries.digest, 0)) return error.InvalidDocumentTransaction;
    }
};
const RootCodec = Codec.For(Root, "document-tx-actions", "DTXROOT1", 16 * 1024, error.InvalidDocumentTransaction, error.DocumentTransactionSourceMissing);
const EntryCodec = Codec.For(Entry, "document-tx-actions", "DTXWORK1", 16 * 1024, error.InvalidDocumentTransaction, error.DocumentTransactionSourceMissing);
pub const objectKey = RootCodec.sourceKey;

pub fn load(objects: Objects, identity: x.Identity, directory: x.Directory) !Root {
    try directory.validate();
    const root = try RootCodec.loadSource(objects, .{ .owner = identity.begin, .content = directory.content });
    if (!std.meta.eql(root.workspace.identity, identity) or root.count != directory.count) return error.InvalidDocumentTransaction;
    return root;
}

fn key(sequence: u64) !pages.Key {
    if (sequence == 0) return error.InvalidTransactionStatement;
    var bytes: [8]u8 = undefined;
    std.mem.writeInt(u64, &bytes, sequence, .big);
    return pages.Key.init(&bytes);
}

pub fn append(index: *Store, prior: ?Root, workspace: T.Workspace, entry: Entry, budget: usize) !x.Directory {
    try workspace.validate();
    try entry.validate();
    if (!std.meta.eql(entry.statement.transaction, workspace.identity) or !std.meta.eql(entry.change.target().partition, workspace.guard.source.target) or
        entry.statement.sequence != workspace.last_statement) return error.InvalidDocumentTransaction;
    if (prior) |known| {
        try known.validate();
        if (!std.meta.eql(known.workspace.guard, workspace.guard) or !std.meta.eql(known.workspace.source, workspace.source) or
            !std.meta.eql(known.workspace.identity, workspace.identity) or known.workspace.last_statement >= workspace.last_statement) return error.TransactionStatementConflict;
    }
    const saved = try EntryCodec.stageSource(index.store, entry);
    try index.begin(budget);
    defer index.end();
    const tree: pages.Tree(Store) = .{ .store = index };
    const entries = try tree.put(if (prior) |r| r.entries else null, try key(entry.statement.sequence), try Directory.reference(saved.content));
    const count = if (prior) |r| try std.math.add(u64, r.count, 1) else 1;
    const sealed = try RootCodec.stageSource(index.store, .{ .workspace = workspace, .entries = entries, .count = count });
    return .{ .content = sealed.content, .count = count };
}

pub const Item = struct { entry: Entry, content: d.Content };
pub fn next(index: *Store, root: Root, after: ?u64) !?Item {
    const tree: pages.Tree(Store) = .{ .store = index };
    const page = try tree.scan(root.entries, if (after) |sequence| try key(sequence) else null);
    const slot = page.entries[0] orelse return null;
    const content = try Directory.contentOf(slot.value);
    const entry = try EntryCodec.loadSource(index.store, .{ .owner = root.owner(), .content = content });
    if (!std.meta.eql(try key(entry.statement.sequence), slot.key) or !std.meta.eql(entry.statement.transaction, root.workspace.identity) or
        !std.meta.eql(entry.change.target().partition, root.workspace.guard.source.target) or entry.statement.sequence > root.workspace.last_statement) return error.InvalidDocumentTransaction;
    return .{ .entry = entry, .content = content };
}
