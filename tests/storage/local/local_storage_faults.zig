//! Real disk operations stopped at selected I/O boundaries for an external
//! SIGKILL. The parent owns the oracle; no production fault hook is involved.
const std = @import("std");
const storage = @import("transit_storage");
const Wal = storage.LocalWal.LocalWal;
const p = @import("transit_protocol");
const f = @import("transit_fuze");

const Fault = struct {
    var real: std.Io = undefined;
    var point: []const u8 = "none";
    var sync_count: std.atomic.Value(usize) = .init(0);
    var delete_count: usize = 0;
    var publish_count: usize = 0;
    var content_links: usize = 0;

    fn stop() noreturn {
        std.Io.File.stdout().writeStreamingAll(real, "{\"stopped\":true}\n") catch std.process.exit(91);
        // A private pipe keeps this exact boundary held until the parent kills
        // the process. EOF or a byte is a failed harness, never a crash pass.
        var buffer: [1]u8 = undefined;
        var reader = std.Io.File.stdin().reader(real, &buffer);
        _ = reader.interface.takeByte() catch std.process.exit(92);
        std.process.exit(93);
    }
    fn numbered(prefix: []const u8, count: usize) bool {
        var bytes: [32]u8 = undefined;
        return std.mem.eql(u8, point, std.fmt.bufPrint(&bytes, "{s}-{d}", .{ prefix, count }) catch unreachable);
    }
    fn sync(context: ?*anyopaque, file: std.Io.File) std.Io.File.SyncError!void {
        try real.vtable.fileSync(context, file);
        const count = sync_count.fetchAdd(1, .monotonic) + 1;
        if (numbered("sync", count) or numbered("stage-sync", count)) stop();
    }
    fn write(context: ?*anyopaque, file: std.Io.File, header: []const u8, data: []const []const u8, splat: usize, offset: u64) std.Io.File.WritePositionalError!usize {
        if (std.mem.eql(u8, point, "write")) {
            std.debug.assert(header.len == 0 and data.len == 1 and splat == 1 and data[0].len > 13);
            try file.writePositionalAll(real, data[0][0..13], offset);
            stop();
        }
        return real.vtable.fileWritePositional(context, file, header, data, splat, offset);
    }
    fn rename(context: ?*anyopaque, old: std.Io.Dir, from: []const u8, new: std.Io.Dir, to: []const u8) std.Io.Dir.RenameError!void {
        try real.vtable.dirRename(context, old, from, new, to);
        publish_count += 1;
        if (std.mem.eql(u8, point, "publish") or numbered("publish", publish_count)) stop();
    }
    fn linked(name: []const u8) void {
        if (!std.mem.endsWith(u8, name, ".tseg") and !std.mem.endsWith(u8, name, ".data") and !std.mem.endsWith(u8, name, ".checks") and !std.mem.endsWith(u8, name, ".tman")) return;
        content_links += 1;
        if (numbered("content-link", content_links)) stop();
    }
    fn preserve(context: ?*anyopaque, old: std.Io.Dir, from: []const u8, new: std.Io.Dir, to: []const u8) std.Io.Dir.RenamePreserveError!void {
        try real.vtable.dirRenamePreserve(context, old, from, new, to);
        linked(to);
    }
    fn fileLink(context: ?*anyopaque, file: std.Io.File, new: std.Io.Dir, to: []const u8, options: std.Io.File.HardLinkOptions) std.Io.File.HardLinkError!void {
        try real.vtable.fileHardLink(context, file, new, to, options);
        linked(to);
    }
    fn delete(context: ?*anyopaque, dir: std.Io.Dir, name: []const u8) std.Io.Dir.DeleteFileError!void {
        try real.vtable.dirDeleteFile(context, dir, name);
        // Atomic-file housekeeping is not a retained WAL segment deletion.
        if (std.mem.endsWith(u8, name, ".twal")) {
            delete_count += 1;
            if (numbered("delete", delete_count)) stop();
        }
    }
    fn arm(selected: []const u8) void {
        point = selected;
        sync_count.store(0, .monotonic);
        delete_count = 0;
        publish_count = 0;
        content_links = 0;
    }
    fn acknowledged() void {
        if (std.mem.eql(u8, point, "ack")) stop();
        std.debug.assert(std.mem.eql(u8, point, "none"));
    }
};

fn emit(init: std.process.Init, value: anytype) !void {
    const bytes = try std.json.Stringify.valueAlloc(init.gpa, value, .{});
    defer init.gpa.free(bytes);
    try std.Io.File.stdout().writeStreamingAll(init.io, bytes);
    try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
}
fn digest(bytes: []const u8) [32]u8 {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &hash, .{});
    return hash;
}

fn wal(init: std.process.Init, io: std.Io, directory: []const u8, operation: []const u8, point: []const u8) !void {
    var owner = Wal.openDiskWithOptions(init.gpa, io, .cwd(), directory, .{
        .segment_bytes = storage.TransitLog.alignedFrameSize(1),
        .batch_frames = 8,
    }) catch |err| {
        if (std.mem.eql(u8, operation, "locked") and err == error.WalInUse) return emit(init, .{ .locked = true });
        return err;
    };
    defer owner.deinit();
    if (std.mem.eql(u8, operation, "locked")) return error.MissingExclusiveLock;
    const log = owner.log();
    const tail = try log.tail(17);
    if (std.mem.eql(u8, operation, "init")) {
        for ([_][]const u8{ "accepted-0", "accepted-1", "accepted-2" }, 0..) |payload, lsn| {
            const receipt = try log.append(17, lsn, 3, 5, .row_delta, payload);
            if (receipt.lsn != lsn) return error.WrongReceipt;
        }
        return emit(init, .{ .tail = try log.tail(17) });
    }
    if (std.mem.eql(u8, operation, "inspect")) {
        const floor = try std.fmt.parseInt(u64, point, 10);
        var batch = try log.read(init.gpa, 17, floor, 8);
        defer batch.deinit();
        const Row = struct { lsn: u64, writer: u64, policy: u64, payload: []const u8 };
        var rows: [8]Row = undefined;
        for (batch.frames, rows[0..batch.frames.len]) |frame, *row| row.* = .{
            .lsn = frame.header.lsn,
            .writer = frame.header.writer_epoch,
            .policy = frame.header.policy_epoch,
            .payload = frame.payload,
        };
        if (floor != 0) {
            var forbidden = log.read(init.gpa, 17, floor - 1, 1) catch |err| {
                if (err != error.WalHistoryTrimmed) return err;
                return emit(init, .{ .tail = tail, .rows = rows[0..batch.frames.len], .trimmed = true });
            };
            forbidden.deinit();
            return error.TrimFloorNotEnforced;
        }
        return emit(init, .{ .tail = tail, .rows = rows[0..batch.frames.len], .trimmed = false });
    }
    if (std.mem.eql(u8, operation, "stale")) {
        _ = log.append(17, tail, 3, 5, .row_delta, "forbidden") catch |err| {
            if (err != error.StaleWriterEpoch) return err;
            _ = log.append(17, tail, 7, 5, .row_delta, "forbidden") catch |policy_err| {
                if (policy_err != error.StalePolicyEpoch) return policy_err;
                return emit(init, .{ .fenced = true });
            };
            return error.PolicyFenceNotEnforced;
        };
        return error.WriterFenceNotEnforced;
    }
    Fault.arm(point);
    if (std.mem.eql(u8, operation, "append")) {
        _ = try log.append(17, tail, 3, 5, .row_delta, "uncertain");
    } else if (std.mem.eql(u8, operation, "advance")) {
        _ = try log.append(17, tail, 7, 9, .row_delta, "successor");
    } else if (std.mem.eql(u8, operation, "fence")) {
        try log.fence(17, 7, 9);
    } else if (std.mem.eql(u8, operation, "trim")) {
        try log.trim(17, 2);
    } else if (std.mem.eql(u8, operation, "trim-all")) {
        try log.trim(17, 3);
    } else return error.InvalidArguments;
    Fault.acknowledged();
    try emit(init, .{ .tail = try log.tail(17) });
}

fn objectValue(comptime bytes: []const u8, large: bool) []const u8 {
    const Expanded = struct {
        const value = blk: {
            @setEvalBranchQuota(32768);
            var output: [bytes.len * 16384]u8 = undefined;
            for (0..16384) |i| @memcpy(output[i * bytes.len ..][0..bytes.len], bytes);
            break :blk output;
        };
    };
    return if (large) &Expanded.value else bytes;
}

fn objects(init: std.process.Init, io: std.Io, directory: []const u8, selected: []const u8, point: []const u8) !void {
    const large = std.mem.endsWith(u8, selected, "-large");
    const operation = if (large) selected[0 .. selected.len - 6] else selected;
    var owner = try storage.LocalSegmentStore.LocalSegmentStore.openDisk(init.gpa, io, directory);
    defer owner.deinit();
    const store = owner.objectStore();
    if (std.mem.eql(u8, operation, "init")) {
        if (!try store.putConditional("head", .if_none_match, objectValue("before", large))) return error.WrongCondition;
        return emit(init, .{ .initialized = true });
    }
    if (std.mem.eql(u8, operation, "inspect")) {
        const meta = try store.head(point);
        const bytes = try init.gpa.alloc(u8, if (meta) |value| @intCast(value.size) else 0);
        defer init.gpa.free(bytes);
        const value = if (meta != null) try store.getRange(point, 0, @intCast(bytes.len), bytes) else null;
        return emit(init, .{ .value = value, .meta = meta });
    }
    Fault.arm(point);
    if (std.mem.eql(u8, operation, "replace")) {
        const accepted = try store.putConditional("head", .{ .if_match = digest(objectValue("before", large)) }, objectValue("after", large));
        Fault.acknowledged();
        return emit(init, .{ .accepted = accepted });
    }
    if (std.mem.eql(u8, operation, "immutable")) {
        _ = try store.putImmutable("new.tseg", objectValue("immutable", large), digest(objectValue("immutable", large)));
        Fault.acknowledged();
        return emit(init, .{ .accepted = true });
    }
    if (std.mem.eql(u8, operation, "batch")) {
        const batch = [_]storage.TransitObjectStore.ImmutablePut{
            .{ .key = "batch-a", .bytes = objectValue("first", large), .sha256 = digest(objectValue("first", large)) },
            .{ .key = "batch-b", .bytes = objectValue("second", large), .sha256 = digest(objectValue("second", large)) },
        };
        var output: [2]storage.TransitObjectStore.ObjectMeta = undefined;
        try store.putImmutableBatch(&batch, &output);
        Fault.acknowledged();
        return emit(init, .{ .accepted = true });
    }
    if (std.mem.eql(u8, operation, "conflict")) {
        _ = store.putImmutable("new.tseg", objectValue("conflict", large), digest(objectValue("conflict", large))) catch |err| {
            if (err != error.ImmutableObjectConflict) return err;
            return emit(init, .{ .conflict = true });
        };
        return error.ImmutableIdentityNotEnforced;
    }
    return error.InvalidArguments;
}

const TableAccess = struct {
    calls: usize = 0,
    fn acquire(context: *anyopaque) !storage.TablePartition.Guard.Fence {
        const self: *TableAccess = @ptrCast(@alignCast(context));
        self.calls += 1;
        if (self.calls == 2) {
            if (std.mem.eql(u8, Fault.point, "staging-boundaries")) {
                var bytes: [64]u8 = undefined;
                try std.Io.File.stdout().writeStreamingAll(Fault.real, try std.fmt.bufPrint(&bytes, "{{\"syncs\":{d}}}\n", .{Fault.sync_count.load(.monotonic)}));
                std.process.exit(0);
            }
            // A staging cut must never drift into WAL acceptance when the
            // object's physical publication needs fewer barriers.
            if (std.mem.startsWith(u8, Fault.point, "stage-sync-")) return error.BoundaryNotReached;
            if (std.mem.eql(u8, Fault.point, "before-accept")) Fault.stop();
            if (std.mem.eql(u8, Fault.point, "deny-accept")) return error.PermissionDenied;
            if (std.mem.startsWith(u8, Fault.point, "accept-")) Fault.arm(Fault.point[7..]);
        }
        return .{ .writer_epoch = 1, .policy_epoch = 1 };
    }
    fn release(_: *anyopaque) void {}
    fn guard(self: *TableAccess) storage.TablePartition.Guard {
        return .{ .context = self, .acquire = acquire, .release = release };
    }
};

// Automatic work checks the target, enters archive or checkpoint, then acquires the
// publication guard. Fence the one open WAL here and return the old pair
// so the real conditional append rejects the candidate.
const ArchiveRace = struct {
    const Fence = storage.TablePartition.Guard.Fence;
    const Point = enum { fenced, rejected, reject, stale, ack, none };

    log: storage.TransitLog.Log,
    point: Point,
    fresh: Fence,
    minimum_objects: usize,
    calls: usize = 0,

    fn acquire(context: *anyopaque) !Fence {
        const self: *ArchiveRace = @ptrCast(@alignCast(context));
        self.calls += 1;
        if (self.point == .ack or self.point == .none) return self.fresh;
        if (self.calls == 3 and self.point != .stale) {
            // Measure the three immutable frames and directory, or the
            // checkpoint, before the fence can contribute any syncs.
            if (Fault.content_links < self.minimum_objects or Fault.sync_count.load(.monotonic) < self.minimum_objects) return error.StagingMissing;
            try self.log.fence(17, self.fresh.writer_epoch, self.fresh.policy_epoch);
            if (self.point == .fenced) Fault.stop();
        }
        return .{ .writer_epoch = 1, .policy_epoch = 1 };
    }

    fn run(init: std.process.Init, owner: *storage.TablePartition, name: []const u8, writer: bool) !void {
        const before = try owner.recoveryState();
        var race: ArchiveRace = .{
            .log = owner.log,
            .point = std.meta.stringToEnum(Point, name) orelse return error.InvalidArguments,
            .fresh = .{ .writer_epoch = if (writer) 2 else 1, .policy_epoch = if (writer) 1 else 2 },
            .minimum_objects = if (before.root.next_lsn == 4) 4 else 1,
        };
        const guard: storage.TablePartition.Guard = .{ .context = &race, .acquire = acquire, .release = TableAccess.release };
        const current = race.point == .ack or race.point == .none;
        if (!current and before.root.next_lsn != 4 and before.root.next_lsn != 5) return error.WrongArchiveTarget;
        const worked = owner.archiveMaintenanceUnit(.{}, guard) catch |err| {
            const expected = if (writer) error.StaleWriterEpoch else error.StalePolicyEpoch;
            if (current or race.calls != 3 or err != expected) return err;
            if (!std.meta.eql(before.root, owner.root) or !std.meta.eql(before.chain, owner.chain)) return error.AcceptedStalePublication;
            if (owner.archiveMaintenanceUnit(.{}, guard)) |_| {
                return error.MissingRecoveryBarrier;
            } else |retry_err| if (retry_err != error.TableRecoveryRequired) return retry_err;
            if (race.point == .rejected) Fault.stop();
            return emit(init, .{ .stale = @errorName(err), .tail = owner.root.next_lsn });
        };
        if (!current) return error.AcceptedStalePublication;
        if (race.point == .ack and (!worked or race.calls != 3)) return error.MissingPublication;
        Fault.acknowledged();
        return emit(init, .{ .worked = worked, .tail = owner.root.next_lsn });
    }
};

// The pin is the second frame. The next INSERT starts at the exclusive cut.
const flush_cut = 2;

const Handle = storage.TablePartition.SnapshotHandle;
const Readers = struct { original: Handle, copy: Handle };
const Pinned = struct { id: i128, kind: []const u8, position: u64 };

fn pinnedRow(init: std.process.Init, owner: *storage.TablePartition, pin: Handle, guard: storage.TablePartition.Guard) !?Pinned {
    const state = try owner.pinState(pin.owner, guard);
    if (!std.meta.eql(state.handle orelse return error.MissingPin, pin)) return error.WrongSnapshot;
    const locations = owner.inspectProjectionLocations(init.gpa, pin, null, guard) catch |err| {
        if (err != error.TableSnapshotReleased or !state.released) return err;
        if (owner.scanSnapshot(init.gpa, pin, null, .{}, guard)) |rows| {
            var unexpected = rows;
            unexpected.deinit();
            return error.ReleasedPinReadable;
        } else |scan_err| if (scan_err != error.TableSnapshotReleased) return scan_err;
        return null;
    };
    if (state.released) return error.ReleasedPinReadable;
    if (locations.count != 1 or locations.next != null) return error.WrongSnapshot;
    const pinned = locations.entries[0].?;
    if (pinned.identity.operation != 1 or locations.accepted.next_lsn != 1) return error.WrongSnapshot;
    var page = try owner.scanSnapshot(init.gpa, pin, null, .{}, guard);
    defer page.deinit();
    if (page.count != 1 or page.next != null or !std.meta.eql(page.rows[0].?.row().identity, pinned.identity)) return error.WrongSnapshot;
    return .{
        .id = page.rows[0].?.row().cells[0].value.atom.signed,
        .kind = @tagName(pinned.location),
        .position = switch (pinned.location) {
            .wal => |value| value.lsn,
            .segment => |value| value.id,
        },
    };
}

fn inspectRows(init: std.process.Init, owner: *storage.TablePartition, original: Handle, copy: ?Handle, guard: storage.TablePartition.Guard) !void {
    // Scan in physical order. Join each locator to the actual decoded row,
    // since the newer WAL row will sort first after a successful flush.
    const batch = try owner.scan(owner.root, null);
    const Located = struct { id: i128, operation: u64, kind: []const u8, position: u64 };
    var current: [2]Located = undefined;
    if (batch.next != null or batch.entries[2] != null) return error.WrongCoverage;
    for (&current, batch.entries[0..2]) |*out, slot| {
        const entry = slot orelse return error.MissingRow;
        const loc = try storage.TablePartitionRecord.Locator.decode(entry.value);
        var row = try owner.readRow(init.gpa, owner.root, entry.key, entry.value);
        defer row.deinit();
        out.* = .{ .id = row.row().cells[0].value.atom.signed, .operation = row.row().identity.operation, .kind = @tagName(loc.kind), .position = loc.lsn };
    }
    const history = try owner.history(.{ .partition = 17, .next_lsn = 0 }, .{ .partition = 17, .next_lsn = owner.root.next_lsn }, 8, guard);
    if (history.count != 2 or history.next.next_lsn != owner.root.next_lsn) return error.WrongHistory;
    var receipts: [2]storage.TablePartitionRecord.Outcome = undefined;
    for (&receipts, history.entries[0..2], 1..) |*out, item, id| {
        const receipt = item.?.receipt;
        if (receipt.binding.identity.operation != id) return error.WrongHistory;
        out.* = try owner.observe(receipt.binding, guard) orelse return error.MissingReceipt;
        if (!std.meta.eql(out.*, receipt.outcome)) return error.WrongReceipt;
    }
    const pending = try owner.pendingRows(2, guard);
    return emit(init, .{
        .tail = owner.root.next_lsn,
        .next_segment = owner.root.next_segment,
        .changed_lsn = owner.root.changed_lsn,
        .history_floor = owner.root.history_floor,
        .scanned = history.scanned,
        .receipts = receipts,
        .original = try pinnedRow(init, owner, original, guard),
        .copy = if (copy) |handle| try pinnedRow(init, owner, handle, guard) else null,
        .target = owner.root.maintenance.compaction_target,
        .completed = owner.root.maintenance.compacted_source_lsn,
        .current = current,
        .pending = pending.rows,
        .complete = pending.complete,
        .oldest = pending.oldest_lsn,
    });
}

fn table(init: std.process.Init, io: std.Io, directory: []const u8, operation: []const u8, point: []const u8, readers: ?Readers) !void {
    try std.Io.Dir.cwd().createDirPath(io, directory);
    const dir = try std.Io.Dir.cwd().openDir(io, directory, .{});
    defer dir.close(io);
    var log = try Wal.openDiskWithOptions(init.gpa, io, dir, "wal", .{ .segment_bytes = storage.TransitLog.alignedFrameSize(1) });
    defer log.deinit();
    var store = try storage.LocalSegmentStore.LocalSegmentStore.openDiskAt(init.gpa, io, dir, "objects");
    defer store.deinit();
    const object: p.DataLifecycle.Object = .{ .scope = .{ .realm = 1, .resource = 2, .catalog = 3 }, .branch = 1, .object = 7 };
    const schema: f.TableSchema.Schema = .{ .object = 7, .revision = 1, .next_column = 2, .columns = &.{.{ .id = 1, .name = "id", .type = .int64, .nullable = false }}, .primary_key = &.{1} };
    var owner = try storage.TablePartition.init(init.gpa, 17, .{ .object = object, .revision = 1, .schema = schema, .properties = "" }, log.log(), store.objectStore(), .{ .resident_pages = 1 });
    defer owner.deinit();
    try owner.recover();
    var access: TableAccess = .{};
    const first: p.DataLifecycle.Binding = .{ .definition = p.Growth.current_definition, .identity = .{ .scope = object.scope, .principal = 4, .operation = 1 }, .target = object, .action = .create, .expected_definition = null, .expected_data = null, .intent = @splat(7) };
    const pin_owner: p.DataLifecycle.Operation = .{ .scope = object.scope, .principal = 4, .operation = 100 };
    if (std.mem.eql(u8, operation, "init") or std.mem.eql(u8, operation, "compact-init")) {
        const ingestion: storage.TablePartition.Ingestion = if (std.mem.eql(u8, operation, "compact-init")) .bulk else .point;
        _ = try owner.apply(first, &.{.{ .put = .{ .row = .{ .identity = .{ .origin = 7, .operation = 1, .ordinal = 0 }, .cells = &.{.{ .value = .{ .atom = .{ .signed = 1 } } }} } } }}, ingestion, access.guard());
        _ = try owner.pin(pin_owner, .{ .partition = 17, .next_lsn = 1 }, access.guard());
        if (owner.root.next_lsn != flush_cut) return error.WrongFlushCut;
        var second = first;
        second.identity.operation = 2;
        second.action = .insert;
        second.expected_definition = owner.root.interpretation;
        _ = try owner.apply(second, &.{.{ .put = .{ .row = .{ .identity = .{ .origin = 7, .operation = 2, .ordinal = 0 }, .cells = &.{.{ .value = .{ .atom = .{ .signed = 2 } } }} } } }}, ingestion, access.guard());
        return emit(init, .{ .tail = owner.root.next_lsn });
    }
    if (std.mem.eql(u8, operation, "flush-inspect")) {
        const pin = (try owner.pinState(pin_owner, access.guard())).handle orelse return error.MissingPin;
        return inspectRows(init, &owner, pin, null, access.guard());
    }
    if (std.mem.eql(u8, operation, "copy")) {
        const original = (try owner.pinState(pin_owner, access.guard())).handle orelse return error.MissingPin;
        var other = pin_owner;
        other.operation += 1;
        const copy = try owner.copySnapshot(other, original, access.guard());
        return emit(init, Readers{ .original = original, .copy = copy });
    }
    if (std.mem.eql(u8, operation, "merge-inspect")) {
        const saved = readers orelse return error.MissingPin;
        return inspectRows(init, &owner, saved.original, saved.copy, access.guard());
    }
    if (std.mem.eql(u8, operation, "inspect") or std.mem.eql(u8, operation, "compact-inspect") or std.mem.eql(u8, operation, "checkpoint-inspect") or std.mem.eql(u8, operation, "maintenance-inspect") or std.mem.eql(u8, operation, "archive-maintenance-inspect")) {
        const receipt = (try owner.observe(first, access.guard())).?;
        const pin = (try owner.pinState(pin_owner, access.guard())).handle.?;
        var page = try owner.scanSnapshot(init.gpa, pin, null, .{}, access.guard());
        defer page.deinit();
        if (page.count != 1 or page.next != null) return error.WrongSnapshot;
        const history = try owner.history(.{ .partition = 17, .next_lsn = 0 }, .{ .partition = 17, .next_lsn = 3 }, 3, access.guard());
        if (history.count != 2 or history.entries[0].?.receipt.binding.identity.operation != 1 or history.entries[1].?.receipt.binding.identity.operation != 2) return error.WrongHistory;
        var current: [2]i128 = undefined;
        for (&current, 1..) |*value, id| {
            var bytes: [4096]u8 = undefined;
            const key = try f.Collation.encodePrimaryKeySortKey(schema, &.{.{ .value = .{ .atom = .{ .signed = id } } }}, false, &bytes);
            var row = (try owner.get(init.gpa, key, access.guard())) orelse return error.MissingRow;
            defer row.deinit();
            value.* = row.row().cells[0].value.atom.signed;
        }
        if (std.mem.eql(u8, operation, "checkpoint-inspect")) return emit(init, .{ .archived = owner.root.archive.through, .tail = owner.root.next_lsn, .rows = owner.root.live_rows, .pinned = page.rows[0].?.row().cells[0].value.atom.signed, .receipt = receipt.position.next_lsn, .history = history.count, .current = current, .checkpoint = owner.recovery_work.checkpoint_lsn, .replayed = owner.recovery_work.replayed_frames });
        if (std.mem.eql(u8, operation, "maintenance-inspect")) return emit(init, .{ .archived = owner.root.archive.through, .tail = owner.root.next_lsn, .rows = owner.root.live_rows, .pinned = page.rows[0].?.row().cells[0].value.atom.signed, .receipt = receipt.position.next_lsn, .history = history.count, .current = current, .next_segment = owner.root.next_segment, .target = owner.root.maintenance.compaction_target, .completed = owner.root.maintenance.compacted_source_lsn });
        if (std.mem.eql(u8, operation, "archive-maintenance-inspect")) return emit(init, .{ .handle = pin, .state = try owner.recoveryState(), .archived = owner.root.archive.through, .tail = owner.root.next_lsn, .rows = owner.root.live_rows, .pinned = page.rows[0].?.row().cells[0].value.atom.signed, .receipt = receipt.position.next_lsn, .history = history.count, .current = current, .next_segment = owner.root.next_segment, .target = owner.root.maintenance.archive_target, .completed = owner.root.maintenance.archived_source_lsn, .checkpoint = owner.recovery_work.checkpoint_lsn });
        return emit(init, .{ .archived = owner.root.archive.through, .tail = owner.root.next_lsn, .rows = owner.root.live_rows, .pinned = page.rows[0].?.row().cells[0].value.atom.signed, .receipt = receipt.position.next_lsn, .history = history.count, .current = current, .next_segment = owner.root.next_segment });
    }
    access.calls = 0;
    Fault.arm(point);
    if (std.mem.eql(u8, operation, "fence-writer")) return ArchiveRace.run(init, &owner, point, true);
    if (std.mem.eql(u8, operation, "fence-policy")) return ArchiveRace.run(init, &owner, point, false);
    if (std.mem.eql(u8, operation, "flush")) {
        const moved = owner.flushThroughRows(flush_cut, 2, access.guard()) catch |err| {
            if (err != error.PermissionDenied or !std.mem.eql(u8, point, "deny-accept") or access.calls != 2) return err;
            return emit(init, .{ .denied = true, .tail = owner.root.next_lsn });
        };
        Fault.acknowledged();
        return emit(init, .{ .moved = moved, .tail = owner.root.next_lsn });
    } else if (std.mem.eql(u8, operation, "release") or std.mem.eql(u8, operation, "release-copy")) {
        const saved = readers orelse return error.MissingPin;
        const pin = if (std.mem.eql(u8, operation, "release")) saved.original else saved.copy;
        owner.releaseSnapshot(pin, access.guard()) catch |err| {
            if (err != error.PermissionDenied or !std.mem.eql(u8, point, "deny-accept") or access.calls != 2) return err;
            return emit(init, .{ .denied = true, .tail = owner.root.next_lsn });
        };
        Fault.acknowledged();
        return emit(init, .{ .released = true, .tail = owner.root.next_lsn });
    } else if (std.mem.eql(u8, operation, "maintenance") or std.mem.eql(u8, operation, "merge")) {
        const limit: usize = if (std.mem.eql(u8, operation, "merge")) 2 else 1;
        const worked = owner.compactionMaintenanceUnit(.{ .rows = limit }, access.guard()) catch |err| {
            if (err != error.PermissionDenied or !std.mem.eql(u8, point, "deny-accept") or access.calls != 2) return err;
            return emit(init, .{ .denied = true, .tail = owner.root.next_lsn });
        };
        Fault.acknowledged();
        return emit(init, .{ .worked = worked, .tail = owner.root.next_lsn });
    } else if (std.mem.eql(u8, operation, "archive-maintenance")) {
        const worked = try owner.archiveMaintenanceUnit(.{}, access.guard());
        Fault.acknowledged();
        return emit(init, .{ .worked = worked, .tail = owner.root.next_lsn });
    } else if (std.mem.eql(u8, operation, "checkpoint")) {
        const reference = try owner.checkpoint(.{ .partition = 17, .next_lsn = 3 }, access.guard());
        Fault.acknowledged();
        return emit(init, .{ .checkpoint = reference.next_lsn, .tail = owner.root.next_lsn });
    } else if (std.mem.eql(u8, operation, "compact")) {
        const result = try owner.compact(3, .{}, access.guard());
        Fault.acknowledged();
        return emit(init, .{ .next_segment = owner.root.next_segment, .rows = result.rows });
    } else if (std.mem.eql(u8, operation, "archive")) {
        _ = try owner.archive(.{ .partition = 17, .next_lsn = 3 }, .{ .frames = 1 }, access.guard());
    } else if (std.mem.eql(u8, operation, "archive-all")) {
        while (!(try owner.archive(.{ .partition = 17, .next_lsn = 3 }, .{ .frames = 1 }, access.guard())).complete) {}
    } else if (std.mem.eql(u8, operation, "trim")) {
        _ = try owner.trimArchived(access.guard());
    } else return error.InvalidArguments;
    Fault.acknowledged();
    return emit(init, .{ .archived = owner.root.archive.through });
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 4 and args.len != 5) return error.InvalidArguments;
    Fault.real = init.io;
    var vtable = init.io.vtable.*;
    vtable.fileSync = Fault.sync;
    vtable.fileWritePositional = Fault.write;
    vtable.dirRename = Fault.rename;
    vtable.dirRenamePreserve = Fault.preserve;
    vtable.fileHardLink = Fault.fileLink;
    vtable.dirDeleteFile = Fault.delete;
    var io = init.io;
    io.vtable = &vtable;
    const split = std.mem.indexOfScalar(u8, args[2], '-') orelse return error.InvalidArguments;
    const kind = args[2][0..split];
    const operation = args[2][split + 1 ..];
    if (std.mem.eql(u8, kind, "wal")) return wal(init, io, args[1], operation, args[3]);
    if (std.mem.eql(u8, kind, "objects")) return objects(init, io, args[1], operation, args[3]);
    if (std.mem.eql(u8, kind, "table")) {
        const readers = if (args.len == 5) try std.json.parseFromSliceLeaky(Readers, init.arena.allocator(), args[4], .{}) else null;
        return table(init, io, args[1], operation, args[3], readers);
    }
    return error.InvalidArguments;
}
