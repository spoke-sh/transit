//! Exclusive local owner shared by bounded request lanes. No physical collection
//! is inferred from an unpublished root or from quota pressure.
const std = @import("std");
const ReadWork = if (@hasDecl(@import("root"), "ReadWork")) @import("root").ReadWork else void;
const core = @import("transit_core");
const storage = @import("transit_storage");
const Allocations = @import("NativeAllocations.zig");
const DataAllocations = @import("DataAllocations.zig");
const Self = @This();

allocator: std.mem.Allocator,
io: std.Io,
directory: std.Io.Dir,
lock: std.Io.File,
wal: storage.LocalWal.LocalWal,
objects: @import("NativeObjects.zig"),
allocations: Allocations,
data_allocations: DataAllocations,
mutex: std.Io.Mutex = .init,
/// Sequence complete native submissions before staging their COW candidates.
/// Direct data requests and native reads do not acquire this mutex. Explicit
/// prepare/commit callers retain optimistic CAS and can still cause conflicts.
submissions: std.Io.Mutex = .init,
collection: std.Io.Mutex = .init,
/// Creation holds the shared side through inventory and object publication.
/// Reclamation must hold the exclusive side before inspecting the latest epoch.
data_creators: std.Io.RwLock = .init,
/// Serializes the private allocation queue, independently of native publication.
/// Lock order: data_creators, data_inventory, then short quota/head mutex work.
data_inventory: std.Io.Mutex = .init,
/// Native immutable staging uses the same separation, with its own inventory.
/// Collection excludes creators before consuming their allocation records.
/// Lock order: native_creators, native_inventory, then journal/quota mutex.
native_creators: std.Io.RwLock = .init,
native_inventory: std.Io.Mutex = .init,
/// Data owners hold a shared fence only while checking/disclosing/committing.
/// Native publication takes the exclusive side; private staging holds neither.
authority: std.Io.RwLock = .init,
/// A verified accepted native head, never a private candidate. Access under
/// mutex; Store invalidates it before any potentially uncertain native append.
accepted_native: ?core.growing.Head = null,
limits: core.protocol.Storage.Limits,
allocated: u64,
/// Successful immutable publication plus allocation inventory, within this
/// exclusive owner's current storage epoch. Replacement starts empty. A newer
/// epoch always records reuse again before any acknowledgement.
confirmed_data: [64]?DataAllocations.Allocation = @splat(null),
confirmed_data_next: usize = 0,
/// Resolved once at open; never reconstructed from an application path.
resolved_root: ?core.protocol.Storage.Path = null,
/// Volatile executor observations, protected by mutex and reset on reopen.
maintenance_activity: core.protocol.Storage.Activity = .{ .enabled = false, .state = .disabled, .completed_steps = 0, .failed_steps = 0, .last_failure = null, .interval_ms = 0, .operation_timeout_ms = 0 },
maintenance_settings: ?core.protocol.Storage.Maintenance = null,
/// The embedding owner may charge transient collector allocations to its
/// independent reserve. This quota outlives every collector invocation.
collection_quota: ?*@import("transit_fuze").memory.Quota = null,

pub fn open(allocator: std.mem.Allocator, io: std.Io, parent: std.Io.Dir, path: []const u8, limits: core.protocol.Storage.Limits) !Self {
    return openWithObjectStorage(allocator, io, parent, path, limits, null);
}
pub const ObjectStorage = @import("ObjectTier.zig").Options;
pub fn openWithObjectStorage(allocator: std.mem.Allocator, io: std.Io, parent: std.Io.Dir, path: []const u8, limits: core.protocol.Storage.Limits, object_storage: ?ObjectStorage) !Self {
    try limits.validate();
    if (object_storage) |options| try options.validate();
    // The object root's mandatory marker guards the entire native layout. A
    // separate lifetime lock covers the WAL and object owner together.
    var objects = try @import("NativeObjects.zig").open(allocator, io, parent, path);
    errdefer objects.deinit();
    const directory = try parent.openDir(io, path, .{ .iterate = true });
    errdefer directory.close(io);
    const lock = try directory.createFile(io, ".native-owner", .{ .read = true, .truncate = false, .permissions = .fromMode(0o600) });
    errdefer lock.close(io);
    if (!try lock.tryLock(io, .exclusive)) return error.NativeStorageInUse;
    try bindNativeOwner(io, directory, lock);
    var wal = try storage.LocalWal.LocalWal.openDiskWithOptions(allocator, io, directory, "wal", .{});
    errdefer wal.deinit();
    var allocations = try Allocations.open(allocator, io, directory);
    errdefer allocations.deinit();
    var data_allocations = try DataAllocations.open(allocator, io, directory);
    errdefer data_allocations.deinit();
    try objects.configure(io, directory, object_storage, try wal.log().tail(0) == 0 and try allocations.queue.log().tail(0) == 0 and try data_allocations.queue.log().tail(0) == 0, limits.control_bytes);
    var allocated = try countFiles(io, directory);
    // Known depth only; file/object cardinality does not determine resident size.
    for ([_][]const u8{ "keys", "locks", "objects", "wal", "native-allocations", "native-allocations/queue", "data-allocations", "data-allocations/queue" }) |relative| {
        const child = try directory.openDir(io, relative, .{ .iterate = true });
        defer child.close(io);
        allocated = try std.math.add(u64, allocated, try countFiles(io, child));
    }
    if (objects.tier != null) {
        for ([_][]const u8{ "tier", "tier/states", "tier/locks", "tier/queue" }) |relative| {
            const child = try directory.openDir(io, relative, .{ .iterate = true });
            defer child.close(io);
            allocated = try std.math.add(u64, allocated, try countFiles(io, child));
        }
    }
    const resolved = try directory.realPathFileAlloc(io, ".", allocator);
    defer allocator.free(resolved);
    return .{ .allocator = allocator, .io = io, .directory = directory, .lock = lock, .wal = wal, .objects = objects, .allocations = allocations, .data_allocations = data_allocations, .limits = limits, .allocated = allocated, .resolved_root = core.protocol.Storage.Path.init(resolved) catch null };
}

fn bindNativeOwner(io: std.Io, directory: std.Io.Dir, lock: std.Io.File) !void {
    var expected: [64]u8 = @splat(0);
    expected[0..8].* = "TNOWNER1".*;
    expected[8..40].* = core.protocol.Growth.definition_bytes;
    const size = try lock.length(io);
    if (size != 0) {
        var bytes: [64]u8 = undefined;
        if (size != bytes.len or try lock.readPositionalAll(io, &bytes, 0) != bytes.len or !std.mem.eql(u8, &bytes, &expected)) return error.IncompatibleDefinition;
        return;
    }
    // A shared object directory with existing data is not a fresh native
    // installation. Never manufacture a new authority alongside that history.
    var iterator = directory.iterate();
    while (try iterator.next(io)) |entry| {
        if (std.mem.eql(u8, entry.name, ".initialize") or std.mem.eql(u8, entry.name, ".definition") or std.mem.eql(u8, entry.name, ".native-owner")) continue;
        if (!std.mem.eql(u8, entry.name, "keys") and !std.mem.eql(u8, entry.name, "locks") and !std.mem.eql(u8, entry.name, "objects") and !std.mem.eql(u8, entry.name, "native-allocations") and !std.mem.eql(u8, entry.name, "data-allocations")) return error.NativeStorageUnmarked;
        const child = try directory.openDir(io, entry.name, .{ .iterate = true });
        defer child.close(io);
        var contents = child.iterate();
        if (try contents.next(io) != null) return error.NativeStorageUnmarked;
    }
    try directory.createDirPath(io, "native-allocations");
    try directory.createDirPath(io, "data-allocations");
    try @import("LocalFiles.zig").sync(io, directory);
    try lock.writePositionalAll(io, &expected, 0);
    try lock.sync(io);
    const file: std.Io.File = .{ .handle = directory.handle, .flags = .{ .nonblocking = false } };
    try file.sync(io);
}

pub fn deinit(self: *Self) void {
    self.data_allocations.deinit();
    self.allocations.deinit();
    self.objects.deinit();
    self.wal.deinit();
    self.lock.close(self.io);
    self.directory.close(self.io);
    self.* = undefined;
}

/// Observe all three serialized log owners without reading payloads or changing
/// authority. The host must join every borrower before closing/reopening us.
pub fn requiresRecovery(self: *Self) !bool {
    return try self.recoverySource() != null;
}

/// Fixed diagnostic categories. The shared main WAL owns both native and
/// direct partitions; this observation does not attribute an individual append.
pub const RecoverySource = enum { main_wal, native_inventory, data_inventory, tier_inventory };
pub fn recoverySource(self: *Self) !?RecoverySource {
    try self.data_inventory.lock(self.io);
    defer self.data_inventory.unlock(self.io);
    try self.native_inventory.lock(self.io);
    defer self.native_inventory.unlock(self.io);
    try self.mutex.lock(self.io);
    defer self.mutex.unlock(self.io);
    if (self.objects.tier) |tier| if (tier.poisoned.load(.acquire) or tier.queue.wal.requiresRecovery()) return .tier_inventory;
    if (self.wal.requiresRecovery()) return .main_wal;
    if (self.allocations.queue.requiresRecovery()) return .native_inventory;
    if (self.data_allocations.queue.requiresRecovery()) return .data_inventory;
    return null;
}

fn tierOverhead(self: *Self) usize {
    return if (self.objects.tier == null) 0 else 8192;
}

/// Single background operation; accepted storage and cache budgets stay separate.
pub fn tierStep(self: *Self) !void {
    const tier = self.objects.tier orelse return;
    const removed = try tier.step();
    try self.mutex.lock(self.io);
    defer self.mutex.unlock(self.io);
    self.allocated -|= removed;
}

fn countFiles(io: std.Io, directory: std.Io.Dir) !u64 {
    var total: u64 = 0;
    var iterator = directory.iterate();
    while (try iterator.next(io)) |entry| {
        if (entry.kind == .directory) continue;
        const stat = try directory.statFile(io, entry.name, .{ .follow_symlinks = false });
        total = try std.math.add(u64, total, stat.size);
    }
    return total;
}

/// The caller holds mutex. Uncertain staging consumes its reservation; only a
/// later exclusive reopen can recount actual bytes. No accepted work is evicted.
pub fn reserve(self: *Self, bytes: usize, control: bool) !void {
    const ceiling = try std.math.add(u64, self.limits.bytes, if (control) self.limits.control_bytes else 0);
    if (self.allocated > ceiling or bytes > ceiling - self.allocated) return error.StorageQuota;
    self.allocated += bytes;
}

pub fn put(self: *Self, key: []const u8, bytes: []const u8, control: bool) !void {
    return self.putTracked(key, bytes, control, true);
}

pub fn putTracked(self: *Self, key: []const u8, bytes: []const u8, control: bool, source: bool) !void {
    const previous_work = if (ReadWork != void) ReadWork.owner(.inventory);
    defer if (ReadWork != void) previous_work.restore();
    try dataKey(key);
    if (bytes.len > storage.TransitObjectStore.max_object_bytes) return error.ObjectTooLarge;
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    try self.data_creators.lockShared(self.io);
    defer self.data_creators.unlockShared(self.io);
    const item: storage.TransitObjectStore.ImmutablePut = .{ .key = key, .bytes = bytes, .sha256 = digest };
    const allocation = (try self.prepareDataPut(item, control, source)) orelse return;
    var completed: [1]storage.TransitObjectStore.ObjectMeta = undefined;
    try self.objects.putImmutableBatch((&item)[0..1], &completed, control);
    try self.confirmDataPuts(&.{allocation});
}

pub fn putBatch(self: *Self, batch: []const storage.TransitObjectStore.ImmutablePut, output: []storage.TransitObjectStore.ObjectMeta, control: bool, source: bool) !void {
    const previous_work = if (ReadWork != void) ReadWork.owner(.inventory);
    defer if (ReadWork != void) previous_work.restore();
    const Objects = storage.TransitObjectStore;
    try Objects.validateBatch(batch, output);
    for (batch) |item| try dataKey(item.key);
    try self.data_creators.lockShared(self.io);
    defer self.data_creators.unlockShared(self.io);
    var pending: [Objects.max_put_batch]Objects.ImmutablePut = undefined;
    var allocations: [Objects.max_put_batch]DataAllocations.Allocation = undefined;
    const count = try self.prepareDataBatch(batch, &pending, &allocations, control, source);
    var completed: [Objects.max_put_batch]Objects.ObjectMeta = undefined;
    if (count != 0) try self.objects.putImmutableBatch(pending[0..count], completed[0..count], control);
    // Partial batch failure remembers no new durable publication. Exact retry
    // must re-establish the inventory and object barriers for every such item.
    if (count != 0) try self.confirmDataPuts(allocations[0..count]);
    for (batch, output) |item, *meta| meta.* = .{ .size = item.bytes.len, .sha256 = item.sha256 };
}

fn prepareDataBatch(
    self: *Self,
    batch: []const storage.TransitObjectStore.ImmutablePut,
    pending: *[storage.TransitObjectStore.max_put_batch]storage.TransitObjectStore.ImmutablePut,
    allocations: *[storage.TransitObjectStore.max_put_batch]DataAllocations.Allocation,
    control: bool,
    source: bool,
) !usize {
    const Objects = storage.TransitObjectStore;
    const store = self.objects.objectStore();
    var existing: [Objects.max_put_batch]?Objects.ObjectMeta = undefined;
    for (batch, 0..) |item, i| {
        try dataKey(item.key);
        if (item.bytes.len > Objects.max_object_bytes) return error.ObjectTooLarge;
        const meta: Objects.ObjectMeta = .{ .size = item.bytes.len, .sha256 = item.sha256 };
        existing[i] = try store.head(item.key);
        if (existing[i]) |known| if (!std.meta.eql(known, meta)) return error.ImmutableObjectConflict;
    }
    var count: usize = 0;
    const epoch = blk: {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        const epoch = if (try self.wal.log().tail(0) == 0) 1 else (try @import("Store.zig").currentHeadLocked(self)).storage_epoch;
        for (batch, existing[0..batch.len]) |item, known_object| {
            const meta: Objects.ObjectMeta = .{ .size = item.bytes.len, .sha256 = item.sha256 };
            const wanted = try DataAllocations.Allocation.init(epoch, item.key, meta);
            if (known_object != null) {
                const confirmed = for (self.confirmed_data) |slot| {
                    if (slot) |known| if (std.meta.eql(known, wanted)) break true;
                } else false;
                if (confirmed) continue;
            } else {
                const checks = std.math.divCeil(usize, item.bytes.len, 64 * 1024) catch unreachable;
                try self.reserve(item.bytes.len + checks * 32 + 1024 + self.tierOverhead(), control);
            }
            pending[count] = item;
            allocations[count] = wanted;
            count += 1;
        }
        break :blk epoch;
    };
    if (count == 0) return 0;
    {
        try self.data_inventory.lock(self.io);
        defer self.data_inventory.unlock(self.io);
        var previous: [Objects.max_put_batch]?DataAllocations.Allocation = undefined;
        for (allocations[0..count], previous[0..count]) |allocation, *prior| {
            prior.* = try self.data_allocations.latest(allocation.name());
            if (prior.* == null or prior.*.?.epoch < epoch) {
                try self.mutex.lock(self.io);
                defer self.mutex.unlock(self.io);
                try self.reserve(DataAllocations.record_bytes + storage.TransitLog.alignedFrameSize(DataAllocations.queue_record_bytes) + 1024, control);
            }
        }
        try self.data_allocations.recordBatchTrackedWithPrevious(allocations[0..count], previous[0..count], source);
    }
    return count;
}

/// Caller holds the shared creation fence through physical publication.
fn prepareDataPut(self: *Self, item: storage.TransitObjectStore.ImmutablePut, control: bool, source: bool) !?DataAllocations.Allocation {
    const key = item.key;
    const bytes = item.bytes;
    try dataKey(key);
    if (bytes.len > storage.TransitObjectStore.max_object_bytes) return error.ObjectTooLarge;
    const meta: storage.TransitObjectStore.ObjectMeta = .{ .size = bytes.len, .sha256 = item.sha256 };
    const store = self.objects.objectStore();
    const existing = try store.head(key);
    if (existing) |known| if (!std.meta.eql(known, meta)) return error.ImmutableObjectConflict;
    const epoch = blk: {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        const epoch = if (try self.wal.log().tail(0) == 0) 1 else (try @import("Store.zig").currentHeadLocked(self)).storage_epoch;
        if (existing != null) {
            const wanted = try DataAllocations.Allocation.init(epoch, key, meta);
            for (self.confirmed_data) |slot| if (slot) |known| {
                if (std.meta.eql(known, wanted)) return null;
            };
        }
        // Payload, checksum chunks, descriptor and bounded publication overhead.
        // Concurrent missing-key observations can reserve twice. Keep both
        // reservations until reopen rather than undercount uncertain staging.
        // Reserve before waiting on private inventory I/O so ordinary writes
        // still fail quota promptly while another creator's sync is paused.
        if (existing == null) {
            const checks = std.math.divCeil(usize, bytes.len, 64 * 1024) catch unreachable;
            try self.reserve(bytes.len + checks * 32 + 1024 + self.tierOverhead(), control);
        }
        break :blk epoch;
    };
    const allocation = try DataAllocations.Allocation.init(epoch, key, meta);
    {
        try self.data_inventory.lock(self.io);
        defer self.data_inventory.unlock(self.io);
        const previous = try self.data_allocations.latest(allocation.name());
        if (previous == null or previous.?.epoch < epoch) {
            try self.mutex.lock(self.io);
            defer self.mutex.unlock(self.io);
            try self.reserve(DataAllocations.record_bytes + storage.TransitLog.alignedFrameSize(DataAllocations.queue_record_bytes) + 1024, control);
        }
        // Persist a new epoch even for deduplicated content. The old allocation
        // cannot authorize deletion after this key is reused by newer work.
        _ = try self.data_allocations.recordTrackedWithPrevious(allocation, previous, source);
    }
    return allocation;
}

fn confirmDataPuts(self: *Self, allocations: []const DataAllocations.Allocation) !void {
    // Never remember a visible-but-uncertain descriptor. Only the successful
    // inventory and object barriers establish this disposable acknowledgement.
    try self.mutex.lock(self.io);
    defer self.mutex.unlock(self.io);
    for (allocations) |allocation| {
        self.confirmed_data[self.confirmed_data_next] = allocation;
        self.confirmed_data_next = (self.confirmed_data_next + 1) % self.confirmed_data.len;
    }
}

pub fn dataKey(key: []const u8) !void {
    try storage.TransitObjectStore.validateKey(key);
    if (std.mem.startsWith(u8, key, "native/")) return error.NativeObjectReserved;
}

/// Record the allocation before any object bytes. The accepted epoch fences
/// delayed creators, including those whose previous publication was uncertain.
pub fn putNative(self: *Self, epoch: u64, kind: @FieldType(Allocations.Allocation, "kind"), address: [32]u8, bytes: []const u8, control: bool) !void {
    return self.putNativeTracked(epoch, kind, address, bytes, control, true);
}

pub fn putNativeTracked(self: *Self, epoch: u64, kind: @FieldType(Allocations.Allocation, "kind"), address: [32]u8, bytes: []const u8, control: bool, source: bool) !void {
    const previous_work = if (ReadWork != void) ReadWork.owner(.inventory);
    defer if (ReadWork != void) previous_work.restore();
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    const allocation: Allocations.Allocation = .{ .epoch = epoch, .kind = kind, .address = address, .meta = .{ .size = bytes.len, .sha256 = digest } };
    try self.native_creators.lockShared(self.io);
    defer self.native_creators.unlockShared(self.io);
    try self.prepareNativePut(allocation, bytes.len, control, source);
    var key: [96]u8 = undefined;
    const item: storage.TransitObjectStore.ImmutablePut = .{ .key = try allocation.key(&key), .bytes = bytes, .sha256 = digest };
    var completed: [1]storage.TransitObjectStore.ObjectMeta = undefined;
    try self.objects.putImmutableBatch((&item)[0..1], &completed, control);
}

pub const NativePut = struct { kind: @FieldType(Allocations.Allocation, "kind") = .page, address: [32]u8, bytes: []const u8 };

pub fn putNativeBatch(self: *Self, epoch: u64, batch: []const NativePut, control: bool, source: bool) !void {
    const previous_work = if (ReadWork != void) ReadWork.owner(.inventory);
    defer if (ReadWork != void) previous_work.restore();
    const Objects = storage.TransitObjectStore;
    if (batch.len == 0 or batch.len > Objects.max_put_batch) return error.InvalidObjectBatch;
    var keys: [Objects.max_put_batch][96]u8 = undefined;
    var items: [Objects.max_put_batch]Objects.ImmutablePut = undefined;
    var allocations: [Objects.max_put_batch]Allocations.Allocation = undefined;
    for (batch, allocations[0..batch.len], items[0..batch.len], keys[0..batch.len]) |item, *allocation, *entry, *key| {
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(item.bytes, &digest, .{});
        allocation.* = .{ .epoch = epoch, .kind = item.kind, .address = item.address, .meta = .{ .size = item.bytes.len, .sha256 = digest } };
        entry.* = .{ .key = try allocation.key(key), .bytes = item.bytes, .sha256 = digest };
    }
    var output: [Objects.max_put_batch]Objects.ObjectMeta = undefined;
    try Objects.validateBatch(items[0..batch.len], output[0..batch.len]);
    try self.native_creators.lockShared(self.io);
    defer self.native_creators.unlockShared(self.io);
    try self.prepareNativeBatch(allocations[0..batch.len], control, source);
    try self.objects.putImmutableBatch(items[0..batch.len], output[0..batch.len], control);
}

fn prepareNativeBatch(self: *Self, allocations: []const Allocations.Allocation, control: bool, source: bool) !void {
    try self.native_inventory.lock(self.io);
    defer self.native_inventory.unlock(self.io);
    var existing: [storage.TransitObjectStore.max_put_batch]?Allocations.Allocation = undefined;
    for (allocations, 0..) |allocation, i| {
        existing[i] = try self.allocations.read(allocation.name());
    }
    {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        const current_epoch = if (try self.wal.log().tail(0) == 0) 1 else (try @import("Store.zig").currentHeadLocked(self)).storage_epoch;
        for (allocations, existing[0..allocations.len]) |allocation, known| {
            // A storage-fence candidate stages in the next epoch before acceptance.
            if (allocation.epoch < current_epoch or allocation.epoch - current_epoch > 1) return error.StaleStorageEpoch;
            if (known == null) {
                const size: usize = @intCast(allocation.meta.size);
                const checks = std.math.divCeil(usize, size, 64 * 1024) catch unreachable;
                try self.reserve(size + checks * 32 + 1536 + Allocations.record_bytes + self.tierOverhead(), control);
            }
        }
    }
    try self.allocations.recordBatchTrackedWithExisting(allocations, existing[0..allocations.len], source);
}

fn prepareNativePut(self: *Self, allocation: Allocations.Allocation, size: usize, control: bool, source: bool) !void {
    const epoch = allocation.epoch;
    {
        try self.native_inventory.lock(self.io);
        defer self.native_inventory.unlock(self.io);
        const existing = try self.allocations.read(allocation.name());
        {
            try self.mutex.lock(self.io);
            defer self.mutex.unlock(self.io);
            const current_epoch = if (try self.wal.log().tail(0) == 0) 1 else (try @import("Store.zig").currentHeadLocked(self)).storage_epoch;
            // A storage-fence candidate stages in the next epoch before acceptance.
            if (epoch < current_epoch or epoch - current_epoch > 1) return error.StaleStorageEpoch;
            if (existing == null) {
                const checks = std.math.divCeil(usize, size, 64 * 1024) catch unreachable;
                try self.reserve(size + checks * 32 + 1536 + Allocations.record_bytes + self.tierOverhead(), control);
            }
        }
        _ = try self.allocations.recordTrackedWithExisting(allocation, existing, source);
    }
}

pub fn read(self: *Self, key: []const u8, output: []u8) ![]const u8 {
    const store = self.objects.objectStore();
    const metadata = try store.head(key) orelse return error.MissingStorageObject;
    if (metadata.size > output.len) return error.StorageObjectTooLarge;
    return store.getRange(key, 0, @intCast(metadata.size), output);
}
