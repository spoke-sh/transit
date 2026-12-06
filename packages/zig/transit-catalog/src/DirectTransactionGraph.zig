//! Verify a prepared log successor using the owning storage graph. Resident
//! work follows graph depth, never the number of durable records or segments.
const std = @import("std");
const c = @import("root.zig");
const s = c.storage;
const Graph = c.DirectStorageGraph;
const Frame = struct { work: Graph.Work, scope: ?[32]u8 = null, verified_content: ?[32]u8 = null, complete: bool = false };
/// Per-verification memoization; eviction repeats validation, never limits
/// durable graph size. No entry survives a decision attempt or storage change.
const VerificationCache = struct {
    slots: []?[32]u8,
    replace: usize = 0,
    fn start(self: *const @This(), key: [32]u8) usize {
        return @intCast(std.mem.readInt(u64, key[0..8], .little) % self.slots.len);
    }
    fn contains(self: *const @This(), key: [32]u8) bool {
        const first = self.start(key);
        for (0..self.slots.len) |offset| {
            const found = self.slots[(first + offset) % self.slots.len] orelse return false;
            if (std.mem.eql(u8, &found, &key)) return true;
        }
        return false;
    }
    fn remember(self: *@This(), key: [32]u8) void {
        const first = self.start(key);
        for (0..self.slots.len) |offset| {
            const slot = &self.slots[(first + offset) % self.slots.len];
            if (slot.* == null or std.mem.eql(u8, &slot.*.?, &key)) {
                slot.* = key;
                return;
            }
        }
        self.slots[self.replace] = key;
        self.replace = (self.replace + 1) % self.slots.len;
    }
};

test "transaction verification cache evicts without false hits" {
    var slots: [3]?[32]u8 = @splat(null);
    var cache: VerificationCache = .{ .slots = &slots };
    // Colliding hashes still compare the complete content identity. Filling
    // the cache neither rejects larger graphs nor treats evicted work as done.
    var keys: [5][32]u8 = @splat(@splat(0));
    for (&keys, 0..) |*key, index| key[31] = @intCast(index);
    for (keys[0..3]) |key| {
        try std.testing.expect(!cache.contains(key));
        cache.remember(key);
        try std.testing.expect(cache.contains(key));
    }
    cache.remember(keys[2]);
    try std.testing.expect(cache.contains(keys[0]));
    cache.remember(keys[3]);
    try std.testing.expect(!cache.contains(keys[0]));
    try std.testing.expect(cache.contains(keys[1]) and cache.contains(keys[2]) and cache.contains(keys[3]));
    try std.testing.expect(!cache.contains(keys[4]));
}

// Values here are owned inline records, not pointers into decode scratch.
// Every miss uses the evidence owner's hash/definition/semantic validation.
fn ContentCache(comptime Value: type) type {
    return struct {
        const Entry = struct { content: c.protocol.DataLifecycle.Content, value: Value };
        slots: []?Entry,
        replace: usize = 0,
        fn start(self: *const @This(), content: c.protocol.DataLifecycle.Content) usize {
            return @intCast(std.mem.readInt(u64, content.sha256[0..8], .little) % self.slots.len);
        }
        fn get(self: *const @This(), content: c.protocol.DataLifecycle.Content) ?Value {
            if (self.slots.len == 0) return null;
            const first = self.start(content);
            for (0..self.slots.len) |offset| {
                const entry = if (self.slots[(first + offset) % self.slots.len]) |*found| found else return null;
                if (std.meta.eql(entry.content, content)) return entry.value;
            }
            return null;
        }
        fn put(self: *@This(), content: c.protocol.DataLifecycle.Content, value: Value) void {
            if (self.slots.len == 0) return;
            const first = self.start(content);
            for (0..self.slots.len) |offset| {
                const slot = &self.slots[(first + offset) % self.slots.len];
                if (slot.* == null or std.meta.eql(slot.*.?.content, content)) {
                    slot.* = .{ .content = content, .value = value };
                    return;
                }
            }
            self.slots[self.replace] = .{ .content = content, .value = value };
            self.replace = (self.replace + 1) % self.slots.len;
        }
    };
}

test "transaction evidence cache binds full content and evicts to a miss" {
    const Cache = ContentCache(u64);
    var disabled: Cache = .{ .slots = &.{} };
    const no_cache: c.protocol.DataLifecycle.Content = .{ .bytes = 100, .sha256 = @splat(1) };
    disabled.put(no_cache, 1);
    try std.testing.expectEqual(@as(?u64, null), disabled.get(no_cache));
    var slots: [3]?Cache.Entry = @splat(null);
    var cache: Cache = .{ .slots = &slots };
    var contents: [5]c.protocol.DataLifecycle.Content = @splat(.{ .bytes = 100, .sha256 = @splat(0) });
    // Force the same probe start, with distinct complete hashes and sizes.
    for (&contents, 0..) |*content, index| content.sha256[31] = @intCast(index + 1);
    contents[4] = contents[0];
    contents[4].bytes += 1;
    for (contents[0..3], 0..) |content, index| cache.put(content, index + 10);
    try std.testing.expectEqual(@as(?u64, 10), cache.get(contents[0]));
    try std.testing.expectEqual(@as(?u64, null), cache.get(contents[4]));
    cache.put(contents[3], 13);
    try std.testing.expectEqual(@as(?u64, null), cache.get(contents[0]));
    for (contents[1..4], 1..) |content, index| try std.testing.expectEqual(@as(?u64, index + 10), cache.get(content));
    cache.put(contents[4], 14);
    try std.testing.expectEqual(@as(?u64, 14), cache.get(contents[4]));
    try std.testing.expectEqual(@as(?u64, null), cache.get(contents[0]));
}

const AppendEvidence = struct {
    declared: @FieldType(s.LogEvidence.Record, "declared"),
    execution: @FieldType(s.LogEvidence.Record, "execution"),
    receipt: c.protocol.StreamQueue.AppendReceipt,
    fn record(self: @This()) s.LogEvidence.Record {
        return .{ .declared = self.declared, .execution = self.execution, .outcome = .{ .append = self.receipt } };
    }
};

const Verifier = struct {
    allocator: std.mem.Allocator,
    objects: s.TransitObjectStore.ObjectStore,
    frames: std.ArrayList(Frame) = .empty,
    // Graph.step has an explicit maximum of three children per step. This is
    // a transient fan-out bound, not a bound on collection size or graph depth.
    children: [3]Graph.Work = undefined,
    child_count: usize = 0,
    buffer: []u8,
    contents: VerificationCache,
    marks: VerificationCache,
    evidence: ContentCache(AppendEvidence) = .{ .slots = &.{} },

    pub fn loadLogEvidence(self: *@This(), value: s.TreeStore.pages.Value) !s.LogEvidence.Record {
        const content = try s.LogEvidence.decodeReference(value);
        if (self.evidence.get(content)) |retained| return retained.record();
        const record = try s.LogEvidence.load(self.allocator, self.objects, value);
        if (record.outcome == .append) self.evidence.put(content, .{ .declared = record.declared, .execution = record.execution, .receipt = record.outcome.append });
        return record;
    }
    pub fn enqueue(self: *@This(), work: Graph.Work) !void {
        // Repeated immutable leaves need no traversal frame after complete
        // verification. Validate each segment's enclosing cut before a hit;
        // a miss still follows Graph.step and remembers only completed work.
        switch (work) {
            .log_segment => |value| if (self.contents.contains(try Graph.logSegmentVerificationScope(value))) return,
            .log_declaration => |value| if (self.contents.contains(Graph.logDeclarationVerificationScope(value))) return,
            else => {},
        }
        if (self.child_count == self.children.len) return error.InvalidTransactionGraph;
        self.children[self.child_count] = work;
        self.child_count += 1;
    }
    pub fn visited(self: *@This(), scope: [32]u8) !bool {
        const current = self.frames.items.len - 1;
        // A declaration's complete scope includes its immutable descriptor and
        // definition. Cache only after all dependencies have been checked.
        if (self.frames.items[current].work == .log_declaration) {
            if (self.contents.contains(scope)) return true;
            self.frames.items[current].verified_content = scope;
        }
        for (self.frames.items[0..current]) |frame| if (frame.scope) |ancestor| {
            if (std.mem.eql(u8, &scope, &ancestor)) return true;
        };
        self.frames.items[current].scope = scope;
        return false;
    }
    pub fn verifiedLogSegment(self: *@This(), value: @FieldType(Graph.Work, "log_segment")) !bool {
        // Validation precedes every cache lookup, including broader/narrower
        // retained cuts. A segment is a leaf, so it needs no ancestor scope.
        const identity = try Graph.logSegmentVerificationScope(value);
        if (self.contents.contains(identity)) return true;
        self.frames.items[self.frames.items.len - 1].verified_content = identity;
        return false;
    }
    pub fn verifiedLogDeclaration(self: *@This(), value: s.LogDeclaration.Stored) !bool {
        return self.visited(Graph.logDeclarationVerificationScope(value));
    }
    pub fn verifiedLogRead(self: *@This(), value: @FieldType(Graph.Work, "log_read"), basis: s.LogRead.Basis) !bool {
        const identity = try Graph.logReadVerificationScope(value, basis);
        if (self.contents.contains(identity)) return true;
        self.frames.items[self.frames.items.len - 1].verified_content = identity;
        return self.visited(identity);
    }
    pub fn mark(self: *@This(), key: []const u8, expected: s.TransitObjectStore.ObjectMeta) !void {
        var identity_hash = std.crypto.hash.sha2.Sha256.init(.{});
        identity_hash.update(key);
        var size: [8]u8 = undefined;
        std.mem.writeInt(u64, &size, expected.size, .little);
        identity_hash.update(&size);
        identity_hash.update(&expected.sha256);
        const identity = identity_hash.finalResult();
        if (self.marks.contains(identity)) return;
        const found = try self.objects.head(key) orelse return error.TransactionObjectMissing;
        if (found.size != expected.size or !std.mem.eql(u8, &found.sha256, &expected.sha256)) return error.InvalidTransactionGraph;
        var hash = std.crypto.hash.sha2.Sha256.init(.{});
        var offset: u64 = 0;
        while (offset < expected.size) {
            const length: u32 = @intCast(@min(self.buffer.len, expected.size - offset));
            const bytes = try self.objects.getRange(key, offset, length, self.buffer);
            if (bytes.len != length) return error.InvalidTransactionGraph;
            hash.update(bytes);
            offset += length;
        }
        if (!std.mem.eql(u8, &hash.finalResult(), &expected.sha256)) return error.InvalidTransactionGraph;
        self.marks.remember(identity);
    }
};

/// allocator belongs to the transaction's resident budget. Exhaustion leaves
/// preparation and original accepted work intact; the caller can still abort.
pub fn verifyLog(allocator: std.mem.Allocator, objects: s.TransitObjectStore.ObjectStore, log: s.TransitLog.Log, preparation: s.LogTransaction.Preparation, resident_pages: usize) !void {
    const slots = try allocator.alloc(?[32]u8, 1024);
    defer allocator.free(slots);
    @memset(slots, null);
    // Keep cache residency a fraction of the original declared budget. Small
    // budgets can disable it; misses still perform the complete owning load.
    const evidence_count: usize = @intCast(@min(512, preparation.binding.begin.limits.resident_bytes / 8 / @sizeOf(?ContentCache(AppendEvidence).Entry)));
    const evidence = try allocator.alloc(?ContentCache(AppendEvidence).Entry, evidence_count);
    defer allocator.free(evidence);
    @memset(evidence, null);
    var verifier: Verifier = .{ .allocator = allocator, .objects = objects, .buffer = try allocator.alloc(u8, 64 * 1024), .contents = .{ .slots = slots[0..512] }, .marks = .{ .slots = slots[512..] }, .evidence = .{ .slots = evidence } };
    defer allocator.free(verifier.buffer);
    defer verifier.frames.deinit(allocator);
    var index = try s.TreeStore.init(allocator, objects, resident_pages);
    defer index.deinit();
    try verifier.frames.append(allocator, .{ .work = .{ .log_root = .{ .root = preparation.successor, .archive = preparation.predecessor.archive } } });
    while (verifier.frames.items.len != 0) {
        const at = verifier.frames.items.len - 1;
        if (verifier.frames.items[at].complete) {
            if (verifier.frames.items[at].verified_content) |identity| verifier.contents.remember(identity);
            _ = verifier.frames.pop();
            continue;
        }
        // enqueue buffers children until step returns, so no list growth can
        // invalidate the current cursor or its ancestor verification scopes.
        verifier.child_count = 0;
        verifier.frames.items[at].complete = try Graph.step(allocator, &index, log, &verifier.frames.items[at].work, &verifier);
        var next = verifier.child_count;
        while (next != 0) {
            next -= 1;
            try verifier.frames.append(allocator, .{ .work = verifier.children[next] });
        }
    }
}

test "transaction graph byte checks reuse only verified immutable identities" {
    var objects = s.LocalSegmentStore.LocalSegmentStore.initMemory(std.testing.allocator);
    defer objects.deinit();
    const bytes = "retained original";
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    const meta = try objects.putImmutableObject("test/original", bytes, digest);
    var slots: [8]?[32]u8 = @splat(null);
    var buffer: [4]u8 = undefined;
    var verifier: Verifier = .{
        .allocator = std.testing.allocator,
        .objects = objects.objectStore(),
        .buffer = &buffer,
        .contents = .{ .slots = slots[0..4] },
        .marks = .{ .slots = slots[4..] },
    };
    try verifier.mark("test/original", meta);
    const reads = objects.range_reads;
    try std.testing.expect(reads > 1);
    try verifier.mark("test/original", meta);
    try std.testing.expectEqual(reads, objects.range_reads);
    // Neither the object name nor expected size/digest can be substituted.
    try std.testing.expectError(error.TransactionObjectMissing, verifier.mark("test/missing", meta));
    var wrong = meta;
    wrong.size += 1;
    try std.testing.expectError(error.InvalidTransactionGraph, verifier.mark("test/original", wrong));
    wrong = meta;
    wrong.sha256[0] ^= 1;
    try std.testing.expectError(error.InvalidTransactionGraph, verifier.mark("test/original", wrong));
    // A later decision attempt starts with empty caches and detects loss.
    @memset(&slots, null);
    try objects.deleteObject("test/original");
    try std.testing.expectError(error.TransactionObjectMissing, verifier.mark("test/original", meta));
    // Failed verification cannot poison the cache for the original content.
    _ = try objects.putImmutableObject("test/original", bytes, digest);
    objects.objects.items[0].bytes[0] ^= 1;
    try std.testing.expectError(error.InvalidTransactionGraph, verifier.mark("test/original", meta));
    objects.objects.items[0].bytes[0] ^= 1;
    try verifier.mark("test/original", meta);
    try std.testing.expect(objects.range_reads > reads);
}
