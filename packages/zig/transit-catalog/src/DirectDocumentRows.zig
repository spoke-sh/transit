//! Bounded typed rows from an exact Document collection receipt or an active
//! transaction revision. The caller owns the lifetime of the underlying pin.
const std = @import("std");
const c = @import("root.zig");
const f = c.fuze;
const doc = c.protocol.DocumentOperation;
const collection = doc.Read.Collection;
const wire = c.DirectTableProtocol;
const Self = @This();

allocator: std.mem.Allocator,
client: c.DirectTableClient,
target: doc.Partition,
schema: f.TableSchema.Owned,
scratch: std.heap.ArenaAllocator,
pin: ?collection.Receipt,
cursor: ?collection.Cursor,
after: ?[16]u8 = null,
heads: [collection.max_page_heads]?collection.Head = @splat(null),
count: usize = 0,
index: usize = 0,
complete: bool = false,
head: ?collection.LiveHead = null,
max_bytes: u32,
requests: u64 = 0,
request_limit: u64,

pub fn open(client: c.DirectTableClient, metadata: c.DirectDocumentTreeProtocol.Definition, pin: ?collection.Receipt, request_limit: u64) !Self {
    const declared = metadata.declaration.stored.declaration;
    if (declared.configuration.representation != .sql_row or (pin == null) != (client.transaction != null)) return error.InvalidDocumentRead;
    var owned = try c.DirectDocumentTreeProtocol.decodeMetadata(client.allocator, client.connection, metadata);
    defer owned.deinit();
    return openSchema(client, declared, owned.definition.schema, pin, request_limit);
}

pub fn openSchema(client: c.DirectTableClient, declared: doc.Declaration, schema: f.TableSchema.Schema, pin: ?collection.Receipt, request_limit: u64) !Self {
    if (declared.configuration.representation != .sql_row or (pin == null) != (client.transaction != null) or
        !std.meta.eql(try schema.fingerprint(), declared.schema.sha256)) return error.InvalidDocumentRead;
    const target: doc.Partition = .{ .definition = c.protocol.Growth.current_definition, .interpretation = declared.interpretation, .partition = if (pin) |r| r.request.target.partition else 0 };
    if (pin) |receipt| try target.requireSame(receipt.request.target);
    var self: Self = .{
        .allocator = client.allocator,
        .client = client,
        .target = target,
        .schema = try schema.clone(client.allocator),
        .scratch = .init(client.allocator),
        .pin = pin,
        .cursor = null,
        .max_bytes = @intCast(@min(f.TableRow.max_bytes, declared.limits.read_bytes, if (pin) |receipt| receipt.request.max_bytes else std.math.maxInt(u32))),
        .request_limit = request_limit,
    };
    errdefer self.deinit();
    if (pin) |receipt| {
        const response = try self.call(.{ .collection_cursor = receipt });
        defer response.deinit();
        self.cursor = response.value.result.document_data.collection_cursor;
    }
    return self;
}

pub fn deinit(self: *Self) void {
    self.schema.deinit();
    self.scratch.deinit();
    self.* = undefined;
}

fn call(self: *Self, request: c.DirectDocumentData.Request) !c.DirectTableClient.OwnedResponse {
    if (self.requests > self.request_limit or self.request_limit - self.requests < 2) return error.QueryPageBudget;
    self.requests += 2;
    const response = try self.client.call(.{ .document_data = request });
    errdefer response.deinit();
    if (response.value.result.document_data == .recovering) return error.DocumentRecoveryRequired;
    return response;
}

fn loadPage(self: *Self) !void {
    self.index = 0;
    if (self.pin) |receipt| {
        const response = try self.call(.{ .collection_page = .{ .receipt = receipt, .cursor = self.cursor.? } });
        defer response.deinit();
        const page = response.value.result.document_data.collection_page;
        self.count = page.count;
        self.heads = page.heads;
        self.cursor = page.cursor;
        self.complete = page.cursor.coverage.complete;
    } else {
        const limit = @typeInfo(@FieldType(@FieldType(c.storage.DocumentTransaction.ReadResult, "members"), "heads")).array.len;
        const response = try self.call(.{ .transaction_view = .{ .members = .{ .target = self.target, .after = self.after, .limit = limit } } });
        defer response.deinit();
        const page = response.value.result.document_data.transaction_view.members;
        self.count = page.count;
        @memcpy(self.heads[0..page.count], page.heads[0..page.count]);
        if (page.count != 0) self.after = page.heads[page.count - 1].?.basis().target.document;
        self.complete = page.complete;
    }
}

/// Cells and their descriptors are valid until the next call or deinit.
pub fn nextBorrowed(self: *Self) !?[]const f.Types.Values.Cell {
    _ = self.scratch.reset(.retain_capacity);
    self.head = null;
    while (true) {
        if (self.index == self.count) {
            if (self.complete) {
                try self.validateCurrent();
                return null;
            }
            try self.loadPage();
            continue;
        }
        const expected = self.heads[self.index].?;
        self.index += 1;
        if (expected == .deleted) continue;
        const response = try self.call(.{ .row = .{ .target = self.target, .selection = .{ .document = expected.basis().target.document }, .source = self.pin, .max_bytes = self.max_bytes } });
        defer response.deinit();
        const result = response.value.result.document_data.row;
        if (!std.meta.eql(result.head, @as(?collection.Head, expected))) return error.DocumentReadConflict;
        const memory = self.scratch.allocator();
        const bytes = try result.value.?.payload.decode(memory, self.max_bytes);
        const row = (try f.TableRow.decodeInto(memory, self.schema.schema, bytes)).row();
        var key: [f.Collation.max_sort_key_bytes]u8 = undefined;
        const wanted = try row.storageKey(self.schema.schema, &key);
        const actual = try result.value.?.key.decode(memory, key.len);
        if (!std.mem.eql(u8, wanted, actual)) return error.InvalidDocumentResponse;
        self.head = expected.live;
        return row.cells;
    }
}

/// Each row borrows the reusable scratch arena until the following pull.
pub fn batchAvailable(_: *const Self) usize {
    return 0;
}

pub fn validateCurrent(self: *Self) !void {
    const response = if (self.pin) |receipt| try self.call(.{ .collection_cursor = receipt }) else try self.call(.{ .transaction_view = .{ .members = .{ .target = self.target, .after = self.after, .limit = 1 } } });
    defer response.deinit();
}

pub fn revision(head: collection.LiveHead) ![32]u8 {
    try head.cut.validate();
    var bytes: [4096]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&bytes);
    var encoder: std.json.Stringify = .{ .writer = &writer };
    try c.protocol.Json.write(head.cut, &encoder);
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update("transit.document.row.revision.v1\x00");
    hash.update(writer.buffered());
    return hash.finalResult();
}

pub fn fingerprint(self: *const Self) ![32]u8 {
    return revision(self.head orelse return error.InvalidDocumentRead);
}

/// Freeze a complete typed row and the exact predecessor under the selected
/// declaration. The caller keeps these bytes and original identity for retry.
pub fn mutation(output: std.mem.Allocator, metadata: c.DirectDocumentTreeClient.Metadata, row: f.TableRow.Row, original: c.protocol.DataLifecycle.Operation, previous: ?doc.Cut, replica: ?doc.Replica) !@FieldType(c.DirectTransactionRequest.BatchWrite, "document") {
    const declared = metadata.declaration.stored.declaration;
    if (metadata.declaration.stored.retired or declared.configuration.representation != .sql_row or
        !std.meta.eql(try metadata.schema.fingerprint(), declared.schema.sha256)) return error.InvalidDocumentRow;
    const partition: doc.Partition = .{ .definition = c.protocol.Growth.current_definition, .interpretation = declared.interpretation, .partition = 0 };
    const target: doc.Target = .{ .partition = partition, .document = try c.storage.DocumentRow.documentId(partition.interpretation.object, row.identity) };
    if (previous) |cut| {
        try cut.validate();
        try target.requireHistorical(cut.target);
    } else if (row.identity.origin != original.principal or row.identity.operation != original.operation) return error.InvalidDocumentRow;
    try metadata.schema.validateWrite(row.cells);
    const size = try row.encodedSize(metadata.schema);
    if (size > declared.limits.change_bytes) return error.DocumentMutationLimitExceeded;
    const buffer = try output.alloc(u8, size);
    defer output.free(buffer);
    const bytes = try row.encode(metadata.schema, buffer);
    const change: doc.Mutation = .{ .target = target, .operation = original, .lineage = .{
        .profile = declared.configuration.profile,
        .merge_epoch = if (previous) |cut| cut.merge_epoch else 1,
        .base_revision = if (previous) |cut| cut.accepted_revision else 0,
        .parent_revision = null,
        .raw_span = null,
        .replica = replica,
    }, .operations = 1, .payload = c.storage.LogBatch.content(bytes) };
    try change.validate();
    return .{ .work = .{ .mutation = change }, .payload = try wire.Binary.encode(output, bytes) };
}
