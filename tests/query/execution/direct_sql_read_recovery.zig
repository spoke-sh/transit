//! Database-owned snapshot recovery against the real direct service. The
//! enclosing proof loses an acquisition reply and restarts disk-backed owners.
const std = @import("std");
const sql = @import("transit_sql_service");
const c = sql.catalog;
const t = std.testing;
const gateway: sql.ReadCache.Gateway = .{ .realm = 42, .account = @splat(47) };
fn acquire(pins: *sql.ReadCache, client: c.DirectTableClient) !sql.ReadCache.Record {
    const response = try client.call(.{ .lookup = .{ .namespace = 1, .name = "events" } });
    defer response.deinit();
    return pins.acquireCurrent(client, try c.DirectTableBinding.init(client.connection, response.value.result.lookup.?));
}
pub fn prepare(init: std.process.Init, client: c.DirectTableClient, directory: std.Io.Dir) !void {
    var pins = try sql.ReadCache.init(init.gpa, init.io, directory, gateway, 1);
    defer pins.deinit();
    try t.expectError(error.InvalidTableResponse, acquire(&pins, client));
    const record = (try pins.inspect(client, 0)).?;
    try t.expect(record.handle == null);
    const response = try client.call(.{ .pin_status = .{ .object = record.table.?.interpretation.interpretation.object, .owner = record.owner() } });
    defer response.deinit();
    try t.expect(response.value.result.pin_state.handle != null and !response.value.result.pin_state.released);
}
pub fn recover(init: std.process.Init, client: c.DirectTableClient, directory: std.Io.Dir) !void {
    var replacement = try sql.ReadCache.init(init.gpa, init.io, directory, gateway, 2);
    defer replacement.deinit();
    const original = (try replacement.inspect(client, 0)).?;
    // A replacement recovers the exact accepted request with its original cut,
    // including an unknown acquisition reply. It never invents a new snapshot.
    try t.expect(try replacement.tick(client));
    try t.expect(try replacement.inspect(client, 0) == null);
    const response = try client.call(.{ .pin_status = .{ .object = original.table.?.interpretation.interpretation.object, .owner = original.owner() } });
    defer response.deinit();
    try t.expect(response.value.result.pin_state.released);
    const first = try acquire(&replacement, client);
    const second = try acquire(&replacement, client);
    try t.expectEqualDeep(first, second);
    try replacement.close(client, first);
    try replacement.close(client, second);
    const warm = try acquire(&replacement, client);
    try t.expectEqualDeep(first, warm);
    // Cleanup must not release a live cache entry, even between statements.
    for (0..sql.ReadCache.capacity) |_| try t.expect(!try replacement.tick(client));
    try replacement.close(client, warm);
    var newer = try sql.ReadCache.init(init.gpa, init.io, directory, gateway, 3);
    defer newer.deinit();
    try t.expect(try newer.tick(client));
    try t.expectError(error.StaleGatewayCoordinator, replacement.inspect(client, 0));
}

fn documentRelease(client: c.DirectTableClient, pin: sql.ReadCache.DocumentPin, expected: bool) !void {
    const work = pin.request.work();
    const original = try client.call(.{ .document_data = .{ .original = work } });
    defer original.deinit();
    const receipt = try c.DirectDocumentData.ReadReceipt.fromOriginal(work, original.value.result.document_data.receipt.?);
    const released = try client.call(.{ .document_data = .{ .original = receipt.release(pin.releaseOwner()) } });
    defer released.deinit();
    try t.expectEqual(expected, released.value.result.document_data.receipt != null);
}

// Interleave a foreground borrow and the bounded cleanup sweep while the first
// signed release is in flight, then forward the original signed request to disk.
const RetirementProbe = struct {
    pins: *sql.ReadCache,
    client: c.DirectTableClient,
    declaration: c.protocol.DocumentDeclaration.Declaration,
    current: sql.ReadCache.Record,
    checked: bool = false,

    fn invoke(raw: *anyopaque, invocation: *sql.wire.LocalEndpoint.Invocation) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        const w = c.DirectTableProtocol;
        const request = try invocation.requestPtr(w.Request);
        if (!self.checked) {
            try t.expect(request.action == .document_data);
            try t.expect(self.pins.mutex.tryLock());
            self.pins.mutex.unlock(self.pins.io);
            try t.expectEqual(.idle, try self.pins.retireSuperseded(self.client));
            try t.expect(!try self.pins.tick(self.client));
            const borrowed = try self.pins.acquireDocument(self.client, self.declaration);
            try t.expectEqualDeep(self.current, borrowed);
            try self.pins.close(self.client, borrowed);
            self.checked = true;
        }
        var response: std.json.Parsed(w.Response) = undefined;
        try self.client.service.callOwnedInto(w.Response, "/table/v1", request, .{ .request_bytes = w.max_request_bytes, .response_bytes = w.max_response_bytes }, &response);
        defer response.deinit();
        try invocation.respond(try sql.wire.LocalEndpoint.clone(invocation.allocator, response.value));
    }
};

pub fn documentRefresh(init: std.process.Init, client: c.DirectTableClient, dir: std.Io.Dir) !void {
    (try client.call(.initialize)).deinit();
    var ddl = try c.DirectDocumentPreparedDdl.prepare(init.gpa, client, 1, "CREATE DOCUMENT refresh_test (id BIGINT PRIMARY KEY)", .transit, null);
    defer ddl.deinit();
    var work = try ddl.bind(init.gpa, client, 821000, 821001);
    defer work.deinit();
    const reference = try work.document.stage(client, gateway.account);
    (try reference.admit(client)).deinit();
    const created = try reference.operation(client, .execute, 64);
    defer created.deinit();
    const declared = created.value.result.document_tree_operation.operation.resulting.?.stored.declaration;
    var pins = try sql.ReadCache.init(init.gpa, init.io, dir, gateway, 1);
    defer pins.deinit();
    const empty = try pins.acquireDocument(client, declared);
    var insert = try c.DirectDocumentPreparedDml.prepare(init.gpa, client, 1, "INSERT INTO refresh_test VALUES (42)", .transit, null);
    defer insert.deinit();
    var rows = try insert.bind(init.gpa, client, 821002, &.{});
    defer rows.deinit();
    const write = try rows.stage(client, gateway.account);
    const decision = try write.operation(client, .execute);
    defer decision.deinit();
    try t.expectEqual(@as(u64, 1), decision.value.result.document_data.receipt.?.rows.changed);

    const fresh = try pins.acquireDocument(client, declared);
    try t.expect(empty.document.?.receipt.?.collection.cut.heads_digest == null);
    try t.expect(fresh.document.?.receipt.?.collection.cut.heads_digest != null);
    try t.expect(!std.meta.eql(empty.owner(), fresh.owner()));
    // Collection and release advance the WAL without changing the visible rows.
    const warm = try pins.acquireDocument(client, declared);
    try t.expectEqualDeep(fresh, warm);
    try pins.close(client, warm);
    for (0..sql.ReadCache.capacity) |_| try t.expect(!try pins.tick(client));
    try documentRelease(client, empty.document.?, false);
    try t.expectEqual(.idle, try pins.retireSuperseded(client));
    try pins.close(client, empty);
    try t.expect(pins.retirement_pending.load(.acquire));
    var probe: RetirementProbe = .{ .pins = &pins, .client = client, .declaration = declared, .current = fresh };
    var forwarding = sql.wire.Client.init(init.gpa, init.io, client.service.url);
    defer forwarding.deinit();
    forwarding.local = .{ .context = &probe, .invoke = RetirementProbe.invoke };
    var cleaner = client;
    cleaner.service = &forwarding;
    try t.expectEqual(.released, try pins.retireSuperseded(cleaner));
    try t.expect(probe.checked);
    try t.expect(!pins.retirement_pending.load(.acquire));
    try t.expect(try pins.inspect(client, 0) == null);
    try documentRelease(client, fresh.document.?, false);
    const collection = fresh.document.?.receipt.?.collection;
    const cursor = try client.call(.{ .document_data = .{ .collection_cursor = collection } });
    defer cursor.deinit();
    const page = try client.call(.{ .document_data = .{ .collection_page = .{ .cursor = cursor.value.result.document_data.collection_cursor, .receipt = collection } } });
    defer page.deinit();
    const cut = page.value.result.document_data.collection_page.heads[0].?.live.cut;
    const selection: sql.direct.DirectDocumentRetention.Revision = .{ .target = cut.target, .revision = 1, .max_steps = declared.limits.read_steps, .max_bytes = declared.limits.read_bytes };
    const held = try pins.acquireRevision(client, selection);
    const revision = held.document.?.receipt.?.revision;
    try t.expectEqualDeep(cut, revision.cut);
    try t.expectEqualDeep(cut.accepted, revision.request.expected.?);
    try pins.close(client, held);
    try documentRelease(client, held.document.?, true);
    const pending = try pins.acquireRevision(client, selection);
    try t.expect(!std.meta.eql(held.owner(), pending.owner()));
    try documentRelease(client, pending.document.?, false);
    // The process exits with the collection and the second revision still borrowed.
}

pub fn documentReopen(init: std.process.Init, client: c.DirectTableClient, dir: std.Io.Dir) !void {
    var pins = try sql.ReadCache.init(init.gpa, init.io, dir, gateway, 2);
    defer pins.deinit();
    for ([_]std.meta.Tag(sql.direct.DirectDocumentRetention.Acquisition){ .revision, .collection }, 0..) |kind, slot| {
        const record = (try pins.inspect(client, slot)).?;
        try t.expectEqual(kind, std.meta.activeTag(record.document.?.request));
        try t.expect(record.document.?.receipt == null);
        try t.expect(try pins.tick(client));
        try t.expect(try pins.inspect(client, slot) == null);
        try documentRelease(client, record.document.?, true);
    }
}
