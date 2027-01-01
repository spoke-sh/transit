//! Exclusive, pre-service experiment for a single bounded catalog cut.
//! The journal is disposable. Never release an unfinished owner to traffic.
//! On any interruption close both stores and plan again from durable evidence.
const std = @import("std");
const storage = @import("transit_storage");
const Redo = storage.TestCutRedo;
const Objects = storage.TransitObjectStore;
const Backend = @import("Backend.zig");
const Inventory = @import("DataAllocations.zig");
const Allocation = Inventory.Allocation;
const Self = @This();

owner: *Backend,
cut: Redo,
journal: *Redo.Wal,
payload: []const u8,
journal_charge: usize,
projection_charge: usize,
allocations: [Redo.max_objects]Allocation = undefined,
previous: [Redo.max_objects]?Allocation = undefined,
restore: [Redo.max_objects]bool = @splat(false),
phase: enum { planned, admitted, spent } = .planned,

/// Borrow the candidate and scratch until close. Decode the same bytes we
/// will journal so a bad key, digest or duplicate cannot strand accepted work.
pub fn plan(owner: *Backend, journal: *Redo.Wal, candidate: Redo, scratch: []u8, puts: *[Redo.max_objects]Redo.Put) !Self {
    if (owner.objects.tier != null or scratch.len != Redo.limit + 32) return error.InvalidCutRedo;
    const disk = journal.disk orelse return error.InvalidCutRedo;
    // Block collection and both kinds of publication until teardown. This
    // deliberately measures offline recovery, not a concurrent serving path.
    try owner.collection.lock(owner.io);
    errdefer owner.collection.unlock(owner.io);
    try owner.authority.lock(owner.io);
    errdefer owner.authority.unlock(owner.io);
    try owner.data_creators.lock(owner.io);
    errdefer owner.data_creators.unlock(owner.io);
    try owner.data_inventory.lock(owner.io);
    errdefer owner.data_inventory.unlock(owner.io);
    try owner.mutex.lock(owner.io);
    errdefer owner.mutex.unlock(owner.io);
    const current = try owner.data_allocations.current();
    var input = candidate;
    if (input.inventory == null) {
        if (input.objects.len > Redo.max_objects) return error.InvalidCutRedo;
        var missing: u32 = 0;
        for (input.objects, 0..) |item, i| {
            const wanted = try Allocation.init(input.frame.header.writer_epoch, item.key, .{ .size = item.bytes.len, .sha256 = item.sha256 });
            if (try Backend.dataInventoryBytes(wanted, try owner.data_allocations.latest(wanted.name())) != 0) missing |= bit(i);
        }
        input.inventory = .{ .tail = current.tail, .cursor = current.cursor, .activity = current.source_activity, .missing = missing };
    }
    const encoded = try input.encode(scratch[32..]);
    std.crypto.hash.sha2.Sha256.hash(encoded, scratch[0..32], .{});
    const cut = try Redo.decode(encoded, scratch[0..32].*, puts);
    const h = cut.frame.header;
    const end = try journal.tailLsn(h.partition_id);
    if (end < h.lsn or end - h.lsn > 1) return error.WalLsnConflict;
    if ((end == h.lsn) != (candidate.inventory == null)) return error.InvalidCutRedo;
    if (end != h.lsn) {
        var last = try journal.readFrames(owner.allocator, h.partition_id, h.lsn, 1);
        defer last.deinit();
        if (last.frames.len != 1 or !std.mem.eql(u8, last.frames[0].payload, scratch[0 .. encoded.len + 32])) return error.InvalidCutRedo;
        var verified: [Redo.max_objects]Redo.Put = undefined;
        _ = try Redo.fromJournal(last.frames[0], &verified);
    }
    var result: Self = .{
        .owner = owner,
        .journal = journal,
        .payload = scratch[0 .. encoded.len + 32],
        .cut = cut,
        .projection_charge = try @import("DataStore.zig").appendChargeLocked(owner, h.partition_id, h.lsn, h.writer_epoch, h.policy_epoch, cut.frame.payload.len),
        // The separate directory is outside the owner's ordinary recount.
        .journal_charge = @intCast(try Backend.countFiles(owner.io, disk.dir)),
    };
    if (end == h.lsn) result.journal_charge = try std.math.add(usize, result.journal_charge, Redo.Log.alignedFrameSize(encoded.len + 32) + 128);
    const base = cut.inventory.?;
    const needed: u64 = @popCount(base.missing);
    if (needed > std.math.maxInt(u64) - base.tail or base.activity > @import("transit_core").protocol.max_counter - needed) return error.InvalidAllocationHistory;
    if (current.tail < base.tail or current.cursor != base.cursor or current.tail - base.tail > needed or
        current.source_activity < base.activity or current.source_activity - base.activity != current.tail - base.tail) return error.InvalidAllocationHistory;
    var position = base.tail;
    for (cut.objects, 0..) |item, i| {
        const meta: Objects.ObjectMeta = .{ .size = item.bytes.len, .sha256 = item.sha256 };
        const allocation = try Allocation.init(h.writer_epoch, item.key, meta);
        if (try owner.objects.headObject(item.key)) |existing| {
            if (!std.meta.eql(existing, meta)) return error.ImmutableObjectConflict;
        } else {
            result.projection_charge += owner.dataObjectBytes(item.bytes.len);
        }
        result.allocations[i] = allocation;
        result.previous[i] = try owner.data_allocations.latest(allocation.name());
        const charge = try Backend.dataInventoryBytes(allocation, result.previous[i]);
        if (base.missing & bit(i) == 0) {
            if (charge != 0) return error.InvalidAllocationHistory;
        } else if (position < current.tail) {
            // An intent can be durable even if its marker never appeared.
            // Only this exact ordered queue suffix can pay for a retry.
            const entry = try owner.data_allocations.at(position);
            position += 1;
            if (entry.cursor != base.cursor or entry.source_activity != base.activity + (position - base.tail) or
                !std.meta.eql(entry.item, @as(?Allocation, allocation))) return error.InvalidAllocationHistory;
            if (charge != 0) {
                result.restore[i] = true;
                result.projection_charge += charge - Redo.Log.alignedFrameSize(Inventory.queue_record_bytes);
            }
        } else {
            if (charge == 0) return error.InvalidAllocationHistory;
            result.projection_charge += charge;
        }
    }
    return result;
}

fn bit(i: usize) u32 {
    return @as(u32, 1) << @intCast(i);
}

pub fn close(self: *Self) void {
    const owner = self.owner;
    owner.mutex.unlock(owner.io);
    owner.data_inventory.unlock(owner.io);
    owner.data_creators.unlock(owner.io);
    owner.authority.unlock(owner.io);
    owner.collection.unlock(owner.io);
    self.* = undefined;
}

pub fn admit(self: *Self) !void {
    if (self.phase != .planned) return error.InvalidCutRedo;
    const h = self.cut.frame.header;
    const charge = try std.math.add(usize, self.journal_charge, self.projection_charge);
    try self.owner.reserve(charge, false);
    self.phase = .spent;
    if (try self.journal.tailLsn(h.partition_id) == h.lsn) {
        _ = try self.journal.appendFrame(h.partition_id, h.lsn, h.writer_epoch, h.policy_epoch, .manifest_checkpoint, self.payload);
    }
    self.phase = .admitted;
}

/// Any uncertain barrier consumes the reservation. Reopen before retrying.
pub fn materialize(self: *Self, count: usize) !void {
    if (self.phase != .admitted or count > self.cut.objects.len) return error.InvalidCutRedo;
    self.phase = .spent;
    var start: usize = 0;
    while (start < count) {
        const end = @min(start + Objects.max_put_batch, count);
        for (start..end) |i| {
            if (!self.restore[i]) continue;
            const allocation = self.allocations[i];
            try @import("LocalFiles.zig").save(self.owner.io, self.owner.data_allocations.directory, &allocation.name(), &try allocation.encode(), self.previous[i] != null);
            self.previous[i] = allocation;
        }
        try self.owner.data_allocations.recordBatchTrackedWithPrevious(self.allocations[start..end], self.previous[start..end], true);
        var output: [Objects.max_put_batch]Objects.ObjectMeta = undefined;
        try self.owner.objects.putImmutableBatch(self.cut.objects[start..end], output[0 .. end - start], false);
        start = end;
    }
    if (count < self.cut.objects.len) return;
    const h = self.cut.frame.header;
    _ = try self.owner.wal.log().append(h.partition_id, h.lsn, h.writer_epoch, h.policy_epoch, h.kind, self.cut.frame.payload);
}
