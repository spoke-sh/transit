//! Resumable finite SELECT submission in a requester-owned, declared BINARY KV.
//! Only verified sealed bytes can open a query. Source acquisition stays separate.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const KV = c.DirectKVClient;
const Select = q.RetainedTableSelect;
const d = q.protocol.DataLifecycle;
const Self = @This();

pub const page_bytes = 4096;
const max_head_bytes = 8192;
const write_domain = "transit.query.retained-upload.write.v1";
pub const Phase = enum { uploading, sealed, abandoned };
pub const Progress = struct { phase: Phase, parts: u32 };
const Head = struct {
    slot: q.RetainedTableInput.Slot,
    descriptor: Select.Descriptor,
    progress: Progress,
    fn parts(self: Head) u32 {
        return @intCast(std.math.divCeil(u64, self.descriptor.statement.bytes, page_bytes) catch unreachable);
    }
    fn validate(self: Head, owner: Self, allocator: std.mem.Allocator) !void {
        if (!std.meta.eql(owner.slot, self.slot) or !std.meta.eql(try self.descriptor.commitment(allocator), owner.slot.request)) return error.QueryIdentityMismatch;
        if (self.progress.parts > self.parts() or (self.progress.phase == .sealed and self.progress.parts != self.parts())) return error.InvalidQueryUpload;
    }
};
const Loaded = struct { row: KV.BinaryRow, head: Head };

client: c.DirectTableClient,
store: d.Definition,
slot: q.RetainedTableInput.Slot,

fn check(self: Self, write: bool) !void {
    _ = try self.slot.purpose();
    if (!std.meta.eql(self.slot.upload orelse return error.MissingQueryUpload, self.store)) return error.QueryIdentityMismatch;
    try self.store.validate();
    try self.client.connection.object(self.store.object);
    if (!std.meta.eql(self.store.object.scope, self.slot.job.scope) or self.store.object.branch != self.slot.store.object.branch or
        std.meta.eql(self.store.object, self.slot.store.object)) return error.QueryIdentityMismatch;
    if (write and (self.client.connection.principal != self.slot.job.principal or self.client.delegation != null or self.client.borrow != null or self.client.closure != null)) return error.QueryDenied;
}
fn key(self: Self, ordinal: ?u32) ![32]u8 {
    return q.protocol.Json.hashBounded("transit.query.retained-upload.key.v1", .{ self.store, self.slot.store, self.slot.job, self.slot.source, ordinal }, max_head_bytes);
}
fn read(self: Self, arena: *std.heap.ArenaAllocator, ordinal: ?u32) !KV.BinaryRow {
    return KV.readBinaryRow(arena, self.client, self.store, &try self.key(ordinal));
}
fn decode(self: Self, arena: *std.heap.ArenaAllocator, row: KV.BinaryRow) !Head {
    const bytes = row.bytes orelse return error.QueryUploadNotFound;
    if (bytes.len > max_head_bytes) return error.InvalidQueryUpload;
    const head = (try q.protocol.Json.parseFromSliceOwned(Head, arena.allocator(), bytes)).value;
    try head.validate(self, arena.allocator());
    return head;
}
fn load(self: Self, arena: *std.heap.ArenaAllocator) !Loaded {
    const row = try self.read(arena, null);
    return .{ .row = row, .head = try self.decode(arena, row) };
}
fn save(self: Self, arena: *std.heap.ArenaAllocator, row: KV.BinaryRow, head: Head, chunk: ?c.storage.KVPartition.Change) !void {
    try head.validate(self, arena.allocator());
    const head_key = try self.key(null);
    const bytes = try q.protocol.Json.valueAllocBounded(arena.allocator(), head, max_head_bytes);
    const put = row.put(&head_key, bytes);
    if (chunk) |part| {
        try KV.commitBinaryRows(arena, self.client, self.store, write_domain, &.{ put, part });
    } else try KV.commitBinaryRows(arena, self.client, self.store, write_domain, &.{put});
}

pub fn begin(self: Self, arena: *std.heap.ArenaAllocator, descriptor: Select.Descriptor) !Progress {
    try self.check(true);
    const head: Head = .{ .slot = self.slot, .descriptor = descriptor, .progress = .{ .phase = .uploading, .parts = 0 } };
    try head.validate(self, arena.allocator());
    const row = try self.read(arena, null);
    if (row.bytes != null) return (try self.decode(arena, row)).progress;
    try self.save(arena, row, head, null);
    return head.progress;
}

/// Resume the original statement at its durable upload offset. Seal verifies
/// every part, including a prefix recorded by a previous caller process.
pub fn storeRequest(self: Self, request_value: Select.Request) !void {
    var page: std.heap.ArenaAllocator = .init(self.client.allocator);
    defer page.deinit();
    const progress = try self.begin(&page, try request_value.descriptor());
    if (progress.phase == .abandoned) return error.QueryUploadClosed;
    if (progress.phase == .sealed) return;
    const bytes = try request_value.body();
    var index = progress.parts;
    var offset: usize = @as(usize, index) * page_bytes;
    while (offset < bytes.len) {
        _ = page.reset(.retain_capacity);
        const part = bytes[offset..][0..@min(page_bytes, bytes.len - offset)];
        _ = try self.append(&page, index, part);
        index += 1;
        offset += part.len;
    }
    _ = page.reset(.retain_capacity);
    _ = try self.seal(&page);
}

pub fn inspect(self: Self, arena: *std.heap.ArenaAllocator) !Progress {
    try self.check(false);
    return (try self.load(arena)).head.progress;
}

fn length(head: Head, index: u32) !usize {
    if (index >= head.parts()) return error.InvalidQueryUpload;
    return @intCast(@min(page_bytes, head.descriptor.statement.bytes - @as(u64, index) * page_bytes));
}

pub fn append(self: Self, arena: *std.heap.ArenaAllocator, index: u32, bytes: []const u8) !Progress {
    try self.check(true);
    const prior = try self.load(arena);
    var head = prior.head;
    if (head.progress.phase == .abandoned) return error.QueryUploadClosed;
    if (index > head.progress.parts or bytes.len != try length(head, index)) return error.InvalidQueryUpload;
    const part_key = try self.key(index);
    const part = try KV.readBinaryRow(arena, self.client, self.store, &part_key);
    if (index < head.progress.parts) {
        if (!std.mem.eql(u8, part.bytes orelse return error.InvalidQueryUpload, bytes)) return error.QueryUploadIdentityConflict;
        return head.progress;
    }
    if (part.bytes != null or head.progress.phase != .uploading) return error.InvalidQueryUpload;
    head.progress.parts += 1;
    try self.save(arena, prior.row, head, part.put(&part_key, bytes));
    return head.progress;
}

fn verify(self: Self, head: Head, destination: ?[]u8) !void {
    if (head.progress.parts != head.parts()) return error.IncompleteQueryUpload;
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    var page: std.heap.ArenaAllocator = .init(self.client.allocator);
    defer page.deinit();
    for (0..head.parts()) |i| {
        _ = page.reset(.retain_capacity);
        const index: u32 = @intCast(i);
        const bytes = (try self.read(&page, index)).bytes orelse return error.IncompleteQueryUpload;
        if (bytes.len != try length(head, index)) return error.InvalidQueryUpload;
        hash.update(bytes);
        if (destination) |out| @memcpy(out[i * page_bytes ..][0..bytes.len], bytes);
    }
    if (!std.mem.eql(u8, &hash.finalResult(), &head.descriptor.statement.sha256)) return error.QueryUploadIdentityConflict;
}

pub fn seal(self: Self, arena: *std.heap.ArenaAllocator) !Progress {
    try self.check(true);
    const prior = try self.load(arena);
    var head = prior.head;
    if (head.progress.phase == .sealed) return head.progress;
    if (head.progress.phase != .uploading) return error.QueryUploadClosed;
    try self.verify(head, null);
    head.progress.phase = .sealed;
    try self.save(arena, prior.row, head, null);
    return head.progress;
}
pub fn abandon(self: Self, arena: *std.heap.ArenaAllocator) !Progress {
    try self.check(true);
    const prior = try self.load(arena);
    var head = prior.head;
    switch (head.progress.phase) {
        .sealed => return error.QueryUploadClosed,
        .abandoned => return head.progress,
        .uploading => head.progress.phase = .abandoned,
    }
    try self.save(arena, prior.row, head, null);
    return head.progress;
}

/// Each page read checks the reader's current KV access. Only the verified SQL
/// text and binding name are retained in output, bounded by Fuze's statement limit.
pub fn request(self: Self, output: *std.heap.ArenaAllocator) !Select.Request {
    try self.check(false);
    var scratch: std.heap.ArenaAllocator = .init(self.client.allocator);
    defer scratch.deinit();
    const loaded = try self.load(&scratch);
    if (loaded.head.progress.phase != .sealed) return error.QueryUploadNotSealed;
    const descriptor = loaded.head.descriptor;
    const allocator = output.allocator();
    const body = try allocator.alloc(u8, @intCast(descriptor.statement.bytes));
    try self.verify(loaded.head, body);
    const current = try self.load(&scratch);
    if (!std.meta.eql(current.row.revision, loaded.row.revision)) return error.QueryUploadIdentityConflict;
    return .{ .name = try allocator.dupe(u8, descriptor.name.slice()), .sql = if (descriptor.bound_plan) "" else body, .plan = if (descriptor.bound_plan) .{ .base64 = body } else null, .limits = descriptor.limits, .vector = if (descriptor.vector) |selection| try q.catalog.client.LocalEndpoint.clone(allocator, selection) else null, .document = if (descriptor.document) |selection| (try q.protocol.Json.parseFromSliceOwned(q.DirectDocumentRetention.Selection, allocator, try q.protocol.Json.valueAllocBounded(scratch.allocator(), selection, max_head_bytes))).value else null, .prefix = if (descriptor.prefix) |prefix| .{ .base64 = try allocator.dupe(u8, prefix.base64) } else null };
}
