//! Durable caller-side copies of signed Document work and exact observed
//! receipts. Reopening a local original never dispatches it.
const std = @import("std");
const c = @import("transit_catalog");
const Context = @import("Context.zig");
const Catalog = @import("Catalog.zig");
const Store = @import("LocalRecoveryStore.zig");
const Client = c.DirectDocumentClient;
const Outcome = c.storage.DocumentEvidence.Outcome;
const Self = @This();

store: *Store,

pub const Attempt = struct { key: Store.Key, revision: u64 };
pub const Loaded = struct {
    attempt: Attempt,
    original: std.json.Parsed(Client.Saved),
    receipt: ?Outcome,
    pub fn deinit(self: *Loaded) void {
        self.original.deinit();
        self.* = undefined;
    }
};
pub const Execution = struct { attempt: Attempt, outcome: Catalog.DocumentOutcome, persistence_failure: ?anyerror = null };

pub fn key(operation: c.protocol.DataLifecycle.Operation) !Store.Key {
    try operation.validate();
    return c.protocol.Json.hashBounded("transit.document.original.v1", .{ c.protocol.Growth.current_definition, operation }, 512);
}

pub fn save(self: Self, scratch: std.mem.Allocator, original: Client.Saved) !Attempt {
    const bytes = try original.save(scratch);
    defer scratch.free(bytes);
    const selected = try key(original.work.identity());
    return .{ .key = selected, .revision = try self.store.insert(selected, bytes) };
}

pub fn load(self: Self, output: std.mem.Allocator, selected: Store.Key) !Loaded {
    const buffer = try output.alloc(u8, self.store.buffer.len);
    defer {
        std.crypto.secureZero(u8, buffer);
        output.free(buffer);
    }
    const record = try self.store.get(selected, buffer) orelse return error.RecoveryRecordMissing;
    const original = try Client.Saved.load(output, record.original);
    errdefer original.deinit();
    if (!std.meta.eql(selected, try key(original.value.work.identity()))) return error.RecoveryKeyConflict;
    const receipt: ?Outcome = if (record.evidence.len != 0) value: {
        const parsed = try c.protocol.Json.parseFromSlice(Outcome, output, record.evidence);
        defer parsed.deinit();
        try original.value.work.requireOutcome(parsed.value);
        break :value parsed.value;
    } else null;
    return .{ .attempt = .{ .key = selected, .revision = record.revision }, .original = original, .receipt = receipt };
}

pub fn execute(self: Self, context: *Context, handle: Context.Handle, output: *std.heap.ArenaAllocator, original: Client.Saved, admission: Context.AdmissionOptions) !Execution {
    if (!std.meta.eql(original.connection, try context.catalogConnection(handle))) return error.RecoveryConnectionConflict;
    const attempt = try self.save(output.child_allocator, original);
    const outcome = try context.callDocumentWithAdmission(handle, output, original.request(), admission);
    return self.finish(output.child_allocator, original.work, attempt, outcome);
}

pub fn observe(self: Self, context: *Context, handle: Context.Handle, output: *std.heap.ArenaAllocator, selected: Store.Key, admission: Context.AdmissionOptions) !Execution {
    var loaded = try self.load(output.child_allocator, selected);
    defer loaded.deinit();
    if (!std.meta.eql(loaded.original.value.connection, try context.catalogConnection(handle))) return error.RecoveryConnectionConflict;
    const work = loaded.original.value.work;
    const outcome = try context.callDocumentWithAdmission(handle, output, .{ .original = work }, admission);
    return self.finish(output.child_allocator, work, loaded.attempt, outcome);
}

fn finish(self: Self, scratch: std.mem.Allocator, work: c.DirectDocumentData.Work, attempt: Attempt, outcome: Catalog.DocumentOutcome) Execution {
    var execution: Execution = .{ .attempt = attempt, .outcome = outcome };
    if (outcome.value != .result or outcome.value.result != .receipt) return execution;
    const receipt = outcome.value.result.receipt orelse return execution;
    execution.attempt.revision = self.storeReceipt(scratch, work, attempt, receipt) catch |err| {
        execution.persistence_failure = err;
        return execution;
    };
    return execution;
}
fn storeReceipt(self: Self, scratch: std.mem.Allocator, work: c.DirectDocumentData.Work, attempt: Attempt, receipt: Outcome) !u64 {
    try work.requireOutcome(receipt);
    var prior = try self.load(scratch, attempt.key);
    defer prior.deinit();
    if (!std.meta.eql(prior.original.value.work, work)) return error.RecoveryKeyConflict;
    if (prior.receipt) |known| {
        if (!std.meta.eql(known, receipt)) return error.RecoveryOutcomeConflict;
        return prior.attempt.revision;
    }
    const bytes = try c.protocol.Json.valueAllocBounded(scratch, receipt, c.storage.DocumentEvidence.max_bytes);
    defer scratch.free(bytes);
    return self.store.update(attempt.key, attempt.revision, bytes);
}

test "Document recovery reopens immutable original and exact receipt without dispatch" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var store = try Store.open(t.allocator, t.io, tmp.dir, "records", .{});
    var recovery: Self = .{ .store = &store };
    const scope: c.protocol.DataLifecycle.Scope = .{ .realm = 1, .resource = 2, .catalog = 3 };
    const operation: c.protocol.DataLifecycle.Operation = .{ .scope = scope, .principal = 9, .operation = 21 };
    const request: Client.Saved = .{ .definition = c.protocol.Growth.current_definition, .connection = .{ .scope = scope, .audience = 42, .branch = 1, .principal = 9, .role = null }, .work = .{ .collection_read = .{ .operation = operation, .target = .{ .definition = c.protocol.Growth.current_definition, .interpretation = .{ .object = .{ .scope = scope, .branch = 1, .object = 8 }, .revision = 1, .digest = @splat(4) }, .partition = 0 }, .max_steps = 64, .max_bytes = 4096, .page_heads = 2, .page_bytes = 1024 } }, .payload = null };
    const attempt = try recovery.save(t.allocator, request);
    var changed = request;
    changed.work.collection_read.page_heads = 1;
    try t.expectError(error.RecoveryKeyConflict, recovery.save(t.allocator, changed));
    store.deinit();
    store = try Store.open(t.allocator, t.io, tmp.dir, "records", .{});
    defer store.deinit();
    var loaded = try recovery.load(t.allocator, attempt.key);
    defer loaded.deinit();
    try t.expectEqualDeep(request, loaded.original.value);
    try t.expect(loaded.receipt == null);
    const receipt: Outcome = .{ .collection_read = .{ .request = request.work.collection_read, .cut = .{ .target = request.work.collection_read.target, .observed = .{ .partition = 18, .next_lsn = 1 }, .changed_next_lsn = 1, .heads_digest = null }, .source = .{ .bytes = 500, .sha256 = @splat(5) }, .accepted = .{ .partition = 18, .next_lsn = 2 } } };
    const revision = try recovery.storeReceipt(t.allocator, request.work, attempt, receipt);
    try t.expectEqual(revision, try recovery.storeReceipt(t.allocator, request.work, attempt, receipt));
    var completed = try recovery.load(t.allocator, attempt.key);
    defer completed.deinit();
    try t.expectEqualDeep(receipt, completed.receipt.?);
}
