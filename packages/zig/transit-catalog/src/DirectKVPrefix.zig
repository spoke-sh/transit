//! Signed, bounded prefix pages over one retained KV cut.
const std = @import("std");
const c = @import("root.zig");
const d = c.protocol.DataLifecycle;
const w = c.DirectTableProtocol;
const f = c.fuze;
const P = c.storage.TablePartition;
const KV = c.storage.KVPartition;
const Spec = c.storage.KVDeclaration.Spec;

/// Only canonical, bounded binary prefixes have a delegation commitment.
pub fn commitment(bytes: []const u8) ![32]u8 {
    if (bytes.len > KV.max_key_bytes) return error.InvalidKVKey;
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update("transit.kv.prefix.v1\x00");
    hash.update(bytes);
    return hash.finalResult();
}

pub fn signedPrefix(wire: w.Binary) ![32]u8 {
    var scratch: [KV.max_key_bytes]u8 = undefined;
    var bounded = std.heap.FixedBufferAllocator.init(&scratch);
    return commitment(try wire.decode(bounded.allocator(), scratch.len));
}

pub const Request = struct {
    object: d.Object,
    source: P.SnapshotHandle,
    prefix: w.Binary,
    after: ?w.KeyCursor,
    limits: P.ReadLimits,

    pub fn validate(self: Request, allocator: std.mem.Allocator) !void {
        try self.limits.validate();
        try self.source.content.validate();
        const prefix = try self.prefix.decode(allocator, KV.max_key_bytes);
        defer allocator.free(prefix);
        if (self.after) |wire| {
            const cursor = try wire.native(allocator);
            var lower: [f.Collation.max_sort_key_bytes]u8 = undefined;
            var upper: [f.Collation.max_sort_key_bytes]u8 = undefined;
            const bounds = try KV.prefixRange(prefix, &lower, &upper);
            if (!std.meta.eql(cursor.source, self.source.content) or !std.meta.eql(cursor.interval, try bounds.fingerprint()) or
                !bounds.contains(cursor.after.slice())) return error.InvalidTableSnapshotCursor;
        }
    }
};

pub const Batch = struct {
    source: P.SnapshotHandle,
    interpretation: c.storage.TableDeclaration.Stored,
    accepted: d.Position,
    changed_lsn: u64,
    total_rows: u64,
    spec: Spec,
    rows: []const f.TableRow.Row,
    next: ?P.KeyRange.Cursor,
};
pub const Page = struct {
    prefix: w.Binary,
    spec: Spec,
    page: w.KeyRangePage,

    pub fn deinit(self: Page, allocator: std.mem.Allocator) void {
        self.spec.freeClone(allocator);
        allocator.free(self.prefix.base64);
        for (self.page.rows) |row| allocator.free(row.base64);
        allocator.free(self.page.rows);
        if (self.page.next) |cursor| allocator.free(cursor.after.base64);
    }

    /// Decoded rows and their nested cells belong to output.
    pub fn decode(self: Page, output: std.mem.Allocator, request: Request) !Batch {
        try request.validate(output);
        const page = self.page;
        try page.interpretation.validate();
        try page.accepted.validate();
        try self.spec.validate();
        if (!std.meta.eql(page.snapshot.handle, request.source) or !std.meta.eql(page.snapshot.object, request.object) or
            !std.meta.eql(page.interpretation.interpretation.object, request.object) or page.interpretation.kind != .kv or
            !std.mem.eql(u8, self.prefix.base64, request.prefix.base64) or page.accepted.next_lsn == 0 or
            page.changed_lsn > page.accepted.next_lsn or page.rows.len > request.limits.rows or page.rows.len > page.total_rows or
            page.encoded_bytes > request.limits.encoded_bytes) return error.InvalidKVResponse;
        var columns: [2]f.TableSchema.Column = undefined;
        const spec = try self.spec.cloneInto(output);
        const schema = spec.schema(request.object.object, &columns);
        if (!std.meta.eql(try schema.fingerprint(), page.interpretation.schema_fingerprint)) return error.InvalidKVResponse;
        const prefix = try request.prefix.decode(output, KV.max_key_bytes);
        var lower: [f.Collation.max_sort_key_bytes]u8 = undefined;
        var upper: [f.Collation.max_sort_key_bytes]u8 = undefined;
        const bounds = try KV.prefixRange(prefix, &lower, &upper);
        var previous: ?P.KeyRange.Key = if (request.after) |cursor| (try cursor.native(output)).after else null;
        var bytes: usize = 0;
        const rows = try output.alloc(f.TableRow.Row, page.rows.len);
        for (rows, page.rows) |*row, encoded| {
            const raw = try encoded.decode(output, f.TableRow.max_bytes);
            bytes += raw.len;
            if (bytes > page.encoded_bytes) return error.InvalidKVResponse;
            row.* = (try f.TableRow.decodeInto(output, schema, raw)).row();
            if (row.cells[0] != .value or row.cells[0].value != .atom or row.cells[0].value.atom != .bytes) return error.InvalidKVResponse;
            var key_buffer: [f.Collation.max_sort_key_bytes]u8 = undefined;
            const key = try KV.encodeKey(row.cells[0].value.atom.bytes, &key_buffer);
            if (!bounds.contains(key)) return error.InvalidKVResponse;
            if (previous) |prior| if (std.mem.order(u8, key, prior.slice()) != .gt) return error.InvalidKVResponse;
            previous = try P.KeyRange.Key.init(key);
        }
        if (bytes != page.encoded_bytes) return error.InvalidKVResponse;
        const next = if (page.next) |wire| try wire.native(output) else null;
        if (next) |cursor| {
            if (rows.len == 0 or !std.meta.eql(cursor.source, request.source.content) or
                !std.meta.eql(cursor.interval, try bounds.fingerprint()) or !std.meta.eql(cursor.after, previous.?)) return error.InvalidKVResponse;
        }
        return .{ .source = request.source, .interpretation = page.interpretation, .accepted = page.accepted, .changed_lsn = page.changed_lsn, .total_rows = page.total_rows, .spec = spec, .rows = rows, .next = next };
    }
};

pub fn read(scratch: std.mem.Allocator, output: std.mem.Allocator, owner: *KV, request: Request, guard: c.storage.PublicationGuard) !Page {
    if (owner.storage.workspace_read != null) return error.UnsupportedTransactionRead;
    var retained = try owner.storage.inspectSnapshot(scratch, request.source, guard);
    defer retained.deinit();
    if (retained.root.kind != .kv) return error.CatalogKindMismatch;
    const schema = retained.schema.schema;
    const spec = try c.storage.KVDeclaration.validateSchema(schema);
    const prefix = try request.prefix.decode(scratch, KV.max_key_bytes);
    const after = if (request.after) |wire| try wire.native(scratch) else null;
    var page = try owner.scanPrefix(scratch, request.source, prefix, after, request.limits, guard);
    defer page.deinit();
    const encoded_prefix = try w.Binary.encode(output, prefix);
    errdefer output.free(encoded_prefix.base64);
    const owned_spec = try spec.cloneInto(output);
    errdefer owned_spec.freeClone(output);
    const rows = try output.alloc(w.Binary, page.count);
    errdefer output.free(rows);
    var initialized: usize = 0;
    errdefer for (rows[0..initialized]) |row| output.free(row.base64);
    if (rows.len != 0) {
        const buffer = try scratch.alloc(u8, f.TableRow.max_bytes);
        for (rows, 0..) |*row, i| {
            row.* = try w.Binary.encode(output, try page.rows[i].?.row().encode(schema, buffer));
            initialized += 1;
        }
    }
    return .{ .spec = owned_spec, .prefix = encoded_prefix, .page = .{
        .snapshot = .{ .object = request.object, .handle = request.source },
        .interpretation = page.interpretation,
        .accepted = page.accepted,
        .changed_lsn = page.changed_lsn,
        .total_rows = page.total_rows,
        .encoded_bytes = page.encoded_bytes,
        .rows = rows,
        .next = if (page.next) |cursor| try w.KeyCursor.encode(output, cursor) else null,
    } };
}
