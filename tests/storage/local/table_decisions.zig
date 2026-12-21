//! Read one stopped fixture segment without opening an owner or repairing it.
//! Keep the independent Python TWAL walk and the actual v1 decoders in agreement.
const std = @import("std");
const c = @import("transit_catalog");
const log = c.storage.TransitLog;
const Catalog = @FieldType(c.DirectCatalog, "store");

fn emit(io: std.Io, allocator: std.mem.Allocator, frame: log.Frame, evidence: anytype) !void {
    const bytes = try c.protocol.Json.valueAllocBounded(allocator, .{
        .partition = frame.header.partition_id,
        .lsn = frame.header.lsn,
        .kind = @tagName(frame.header.kind),
        .checksum = std.fmt.bytesToHex(frame.header.sha256_prefix, .lower),
        .evidence = evidence,
    }, 128 * 1024);
    try std.Io.File.stdout().writeStreamingAll(io, bytes);
    try std.Io.File.stdout().writeStreamingAll(io, "\n");
}

pub fn inspect(init: std.process.Init, path: []const u8) !void {
    const segment = try std.Io.Dir.cwd().readFileAlloc(init.io, path, init.gpa, .limited(16 * 1024 * 1024));
    defer init.gpa.free(segment);
    var scratch = std.heap.ArenaAllocator.init(init.gpa);
    defer scratch.deinit();
    var bytes = segment;
    while (bytes.len > 0) {
        _ = scratch.reset(.retain_capacity);
        const a = scratch.allocator();
        const decoded = try log.decodeFrame(bytes);
        const frame = decoded.frame;
        const part = frame.header.partition_id;
        const lsn = frame.header.lsn;
        if (std.mem.startsWith(u8, frame.payload, "TCATLOG1")) {
            const record = try Catalog.decodeFrame(a, frame, part, lsn);
            try emit(init.io, a, frame, .{
                .catalog = @tagName(record.action),
                .progress = if (record.action == .client_token) record.action.client_token else null,
            });
        } else if (frame.header.kind == .policy_control) {
            // SQL's explicit BEGIN/ROLLBACK has its own decision journal.
            const journal = try c.DirectStorageGraph.fromFrame(a, frame);
            if (journal != .transaction_journal or frame.payload.len <= 40) return error.InvalidTransactionHistory;
            if (!std.mem.eql(u8, frame.payload[8..40], &c.protocol.Growth.definition_bytes)) return error.IncompatibleDefinition;
            const record = try c.protocol.Json.parseFromSlice(c.storage.TransactionDecisionLog.Record, a, frame.payload[40..]);
            defer record.deinit();
            try emit(init.io, a, frame, .{ .transaction = switch (record.value.event) {
                .freeze => "freeze",
                .decision => |value| @tagName(value.outcome),
            } });
        } else {
            const record = (try c.storage.TablePartitionRecord.decodeFrame(a, frame, part, lsn)).record;
            const index = record.root.client_index;
            try emit(init.io, a, frame, .{
                .table = @tagName(record.action),
                .count = if (index) |v| v.local_count else 0,
                .through = if (index) |v| v.next_lsn else 0,
                .decision = switch (record.action) {
                    .mutation, .operation => record.action,
                    else => null,
                },
            });
        }
        bytes = bytes[decoded.consumed_bytes..];
    }
}
