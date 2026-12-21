//! Independently signed processes share only their frozen fixture inputs.
//! The driver never supplies a winning receipt to a restarted caller.
const std = @import("std");
const c = @import("transit_catalog");
const Prepared = @import("fixture_direct_table_prepared");
const logs = @import("fixture_direct_log_token");
const p = c.protocol;
const t = std.testing;
const T = c.DirectClientToken;
const Client = c.DirectTableClient;
const Snapshot = c.DirectTableProtocol.Snapshot;
const account = 61;
const other = 62;
const Self = @This();

init: std.process.Init,
client: Client,
dir: std.Io.Dir,

const Saved = struct {
    seeds: [3]T.Binding,
    winner: T.Binding,
    rival: T.Binding,
    alternate: T.Binding,
    snapshots: [2]Snapshot,
};

fn write(self: Self, name: []const u8, value: anytype) !void {
    const bytes = try p.Json.valueAllocBounded(self.init.arena.allocator(), value, 1024 * 1024);
    try self.dir.writeFile(self.init.io, .{ .sub_path = name, .data = bytes });
}
fn read(self: Self, comptime Value: type, name: []const u8) !Value {
    const a = self.init.arena.allocator();
    const bytes = try self.dir.readFileAlloc(self.init.io, name, a, .limited(1024 * 1024));
    return (try p.Json.parseFromSlice(Value, a, bytes)).value;
}

fn key(self: Self, namespace: u8, ordinal: u8) T.Key {
    return .{ .definition = p.Growth.current_definition, .connection = self.client.connection, .account = @splat(namespace), .token = @splat(ordinal) };
}

fn tableName(owner: u8) []const u8 {
    return switch (owner) {
        'a', 't' => "race_a",
        'b' => "race_b",
        's' => "seed_rows",
        else => unreachable,
    };
}

fn prepare(self: Self, owner: u8, namespace: u8, ordinal: u8, id: u64) !T.Binding {
    if (owner != 'q') return self.prepareTable(tableName(owner), namespace, ordinal, id, owner);
    const a = self.init.gpa;
    const identity: p.DataLifecycle.Operation = .{ .scope = self.client.connection.scope, .principal = self.client.connection.principal, .operation = id };
    const token = self.key(namespace, ordinal);
    // Commit to the logical input. A second preparation may change only the
    // data-operation identity and the selected basis.
    var fingerprint: [32]u8 = @splat(ordinal);
    fingerprint[0] = owner;
    const lookup = try self.client.call(.{ .log_lookup = .{ .namespace = 1, .name = "token_work" } });
    defer lookup.deinit();
    const source = lookup.value.result.log_lookup.?;
    var declared = try c.DirectLogProtocol.decodeMetadata(a, self.client.connection, source);
    defer declared.deinit();
    var bytes: [1024]u8 = undefined;
    const payload = try c.storage.LogBatch.encode(declared.definition.schema, identity, .queue, &.{.{ .cells = &.{.{ .value = .{ .atom = .{ .signed = ordinal } } }} }}, &bytes);
    const encoded = try c.DirectTableProtocol.Binary.encode(a, payload);
    defer a.free(encoded.base64);
    const enqueue: p.StreamQueue.Append = .{
        .target = .{ .definition = p.Growth.current_definition, .interpretation = source.declaration.stored.declaration.interpretation, .partition = 0 },
        .kind = .queue,
        .operation = identity,
        .rows = 1,
        .producer = null,
        .payload = c.storage.LogBatch.content(payload),
    };
    var work = try c.DirectWorkloadIntent.create(a, self.client.connection, source, .{ .queue = .{ .work = .{ .enqueue = enqueue }, .payload = encoded } });
    defer work.deinit();
    const frozen = try work.stage(self.client, token.account);
    return .{ .key = token, .fingerprint = fingerprint, .intent = .{ .workload = frozen }, .budget = .{ .bytes = try frozen.reservationBytes() } };
}

fn prepareTable(self: Self, target: []const u8, namespace: u8, ordinal: u8, id: u64, owner: u8) !T.Binding {
    const a = self.init.gpa;
    const token = self.key(namespace, ordinal);
    var fingerprint: [32]u8 = @splat(ordinal);
    fingerprint[0] = owner;
    var sql: [128]u8 = undefined;
    var prepared = try c.DirectTablePreparedDml.prepare(a, self.client, 1, if (owner == 't') "TRUNCATE TABLE race_a" else try std.fmt.bufPrint(&sql, "INSERT INTO {s} (k) VALUES ($1)", .{target}), .transit, null);
    defer prepared.deinit();
    var intent = try prepared.bind(a, self.client, id, if (owner == 't') &.{} else &.{.{ .signed = ordinal }}, .point, null);
    defer intent.deinit();
    return .{ .key = token, .fingerprint = fingerprint, .intent = .{ .table = try intent.stage(self.client, 1) } };
}

fn submit(client: Client, binding: T.Binding) !T.Receipt {
    return if (binding.intent == .table) T.commitTable(client, binding) else T.bind(client, binding);
}

fn expectQuota(client: Client, binding: T.Binding) !void {
    // HTTP 503 describes availability. Only its signed request's detailed
    // rejection distinguishes capacity from another service failure.
    try t.expectError(error.AuthorityUnavailable, submit(client, binding));
    try t.expectEqual(p.ErrorCode.StorageQuota, client.service.last_rejection.?);
}

fn settle(self: Self, binding: T.Binding, first: u64) !void {
    const state = (try T.inspect(self.client, binding.key)).?;
    try t.expect(state.pending);
    try t.expectEqualDeep(binding, state.receipt.binding);
    const result = try state.receipt.binding.intent.operation(self.client, .execute, 1);
    defer result.deinit();
    const receipt = result.value.result.queue.operation.?.enqueue;
    try t.expectEqualDeep(binding.intent.workload.identity(), receipt.append.operation);
    try t.expectEqual(first, receipt.first);
    try t.expectEqual(first + 1, receipt.next);
    const done = try T.update(self.client, .{ .key = binding.key, .expected = state.revision, .pending = false, .cancel = false, .record = null });
    try t.expect(!done.pending);
}

fn seed(self: Self, role: u64, first: u8, second: u8, limits: T.Limits, cross_account: bool) !void {
    const client = self.client;
    (try client.call(.initialize)).deinit();
    var tables: Prepared = .{ .allocator = self.init.gpa, .client = client };
    for ("abs", 0..) |owner, i| {
        var buf: [128]u8 = undefined;
        try tables.ddl(try std.fmt.bufPrint(&buf, "CREATE TABLE {s} (k BIGINT PRIMARY KEY)", .{tableName(owner)}), 700000 + i, 900 + i);
    }
    const ddl = try logs.declaration(self.init, client, role, .queue, 1);
    (try ddl.intent.admit(client)).deinit();
    const created = try ddl.intent.operation(client, .execute, 16);
    defer created.deinit();
    try t.expectEqual(.complete, created.value.result.log_operation.operation.phase);

    var saved: Saved = undefined;
    for ("qqs", 0..) |owner, i| {
        saved.seeds[i] = try self.prepare(owner, account, @intCast(i + 1), 710001 + i);
        saved.seeds[i].budget.limits = limits;
        const receipt = try submit(client, saved.seeds[i]);
        try t.expectEqual(i + 1, receipt.operation_id);
        if (i == 1) try self.settle(saved.seeds[i], 0);
    }
    for ("ab", 0..) |owner, i| {
        const lookup = try client.call(.{ .lookup = .{ .namespace = 1, .name = tableName(owner) } });
        defer lookup.deinit();
        const before = lookup.value.result.lookup.?;
        const object = before.interpretation.interpretation.object;
        const pinned = try client.call(.{ .pin = .{ .object = object, .owner = .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = 710100 + i }, .expected = before.position } });
        defer pinned.deinit();
        saved.snapshots[i] = .{ .object = object, .handle = pinned.value.result.pin };
    }
    saved.winner = try self.prepare(first, account, 4, 720001);
    saved.rival = try self.prepare(second, if (cross_account) other else account, 4, 720002);
    saved.alternate = try self.prepare(first, account, 4, 720003);
    saved.winner.budget.limits = limits;
    saved.alternate.budget.limits = limits;
    if (!cross_account) saved.rival.budget.limits = limits;
    try t.expect(try T.lookup(client, saved.winner.key) == null);
    try self.write("prior.json", try self.prior());
    try self.write("inputs.json", saved);
}

// Fill the second pending slot with a real transaction. Its read set is
// disjoint from the combined insert, but they share account admission.
fn openAccount(self: Self, role: u64) !void {
    try self.seed(role, 'a', 'q', .{ .pending = 2 }, false);
    const saved = try self.read(Saved, "inputs.json");
    const tx: c.DirectTransactionClient = .{ .catalog = self.client };
    const targets = [_]p.Transaction.Target{.{ .object = saved.snapshots[1].object, .kind = .table, .partition = null }};
    const request: c.DirectTransactionRequest.Begin = .{
        .key = self.key(account, 80),
        .fingerprint = @splat(80),
        .operation = .{ .scope = self.client.connection.scope, .principal = self.client.connection.principal, .operation = 780000 },
        .namespace = 1,
        .mode = .serializable,
        .deadline = null,
        .execution = null,
        .selection = .{ .explicit_objects = &targets },
        .limits = c.DirectTransaction.default_limits,
        .budget = .{ .limits = saved.winner.budget.limits },
    };
    try self.write("transaction.json", request);
    const receipt = try tx.begin(request);
    try t.expectEqual(4, receipt.operation_id);
    try t.expectEqualDeep(request.key, receipt.binding.key);
    try t.expectEqualDeep(request.budget, receipt.binding.budget);
    try t.expectEqualDeep(request.limits, receipt.binding.intent.transaction.begin.limits);
    try self.write("begin.json", receipt);
    _ = try tx.acquire(request.key);
    const status = try tx.inspect(request.key);
    try t.expect(status.acquired and !status.cleanup_complete);
    try self.write("open.json", status);
    var pending = try self.prepare('q', account, 6, 780002);
    pending.budget.limits = request.budget.limits;
    try self.write("pending.json", pending);
}

const LimitPair = struct { accepted: T.Binding, refused: T.Binding };

fn fillLimits(self: Self) !void {
    // Stage both proposals before acceptance. An independent Table keeps
    // the refused proposal valid even after the first insert changes data.
    var pairs: [2]LimitPair = undefined;
    for (&pairs, 0..) |*pair, i| {
        const namespace: u8 = @intCast(63 + i);
        pair.* = .{
            .accepted = try self.prepare('s', namespace, namespace, 781000 + 2 * i),
            .refused = try self.prepare('b', namespace, namespace + 10, 781001 + 2 * i),
        };
        pair.accepted.budget.limits = if (i == 0) .{ .operations = 1 } else .{ .bytes = pair.accepted.budget.bytes };
        pair.refused.budget.limits = pair.accepted.budget.limits;
    }
    try self.write("limits.json", pairs);
    for (&pairs) |*pair| {
        const accepted = try submit(self.client, pair.accepted);
        try t.expectEqual(1, accepted.operation_id);
        try t.expectEqual(1, accepted.table_result.?.committed.affected);
        try expectQuota(self.client, pair.refused);
    }
}

fn verifyLimits(self: Self) !void {
    const pairs = try self.read([2]LimitPair, "limits.json");
    for (&pairs) |*pair| {
        const found = (try T.lookup(self.client, pair.accepted.key)).?;
        try t.expectEqualDeep(found, try submit(self.client, pair.accepted));
        try expectQuota(self.client, pair.refused);
        try t.expect(try T.lookup(self.client, pair.refused.key) == null);
        try self.history(&.{pair.accepted}, false);
    }
}

fn accountProgress(self: Self, saved: *const Saved, phase: []const u8) !void {
    const client = self.client;
    const pending = try self.read(T.Binding, "pending.json");
    const tx: c.DirectTransactionClient = .{ .catalog = client };
    const held = try self.read(T.Receipt, "begin.json");
    const key_tx = held.binding.key;
    if (std.mem.eql(u8, phase, "refuse")) {
        try expectQuota(client, pending);
        try t.expect(try T.lookup(client, pending.key) == null);
    } else if (std.mem.eql(u8, phase, "cancel")) {
        const before = (try T.inspect(client, saved.winner.key)).?;
        try t.expect(!before.pending and !before.cancel);
        try t.expectError(error.Conflict, T.update(client, .{ .key = saved.winner.key, .expected = before.revision, .pending = false, .cancel = true, .record = null }));
        try t.expectEqualDeep(before, (try T.inspect(client, saved.winner.key)).?);
        try t.expectEqualDeep(before.receipt, try submit(client, saved.winner));
    } else if (std.mem.eql(u8, phase, "abort")) {
        const status = try tx.settle(key_tx, .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = 780001 }, .abort, 16);
        try t.expect(status.cleanup_complete and status.observation == .decided and status.observation.decided.outcome == .aborted);
    } else if (std.mem.eql(u8, phase, "reuse")) {
        const receipt = try submit(client, pending);
        try t.expectEqual(6, receipt.operation_id);
        try t.expectEqualDeep(pending, receipt.binding);
    } else if (std.mem.eql(u8, phase, "open") or std.mem.eql(u8, phase, "closed")) {
        const closed = phase[0] == 'c';
        const expected = saved.seeds ++ [3]T.Binding{ held.binding, saved.winner, pending };
        try self.history(expected[0..@as(usize, if (closed) 6 else 5)], closed);
        try t.expectEqualDeep(held, (try T.lookup(client, key_tx)).?);
        try self.effects(saved, true, false);
        try self.verifyLimits();
    } else return error.UnknownAccountPhase;
}

fn authorization(self: Self, admin: anytype, profile: anytype, saved: *const Saved, phase: []const u8) !void {
    const first = saved.winner;
    const client = self.client;
    if (std.mem.startsWith(u8, phase, "deny-") or std.mem.startsWith(u8, phase, "restore-")) {
        const id = if (std.mem.endsWith(u8, phase, "-connect"))
            profile.catalog.authority.database
        else if (std.mem.endsWith(u8, phase, "-table"))
            (try admin.query(.{ .binding = .{ .domain = profile.catalog.authority.table_domain, .key = try c.TableAuthority.binding(profile.catalog.scope, .table, first.intent.table.binding.target.object) } })).body.authorization.body.binding.?.reference.id
        else
            return error.UnknownRight;
        _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(id), .owner = if (phase[0] == 'd') 0 else profile.role } });
    } else if (std.mem.eql(u8, phase, "commit_table")) {
        try t.expectError(error.AccessDenied, submit(client, first));
    } else if (std.mem.eql(u8, phase, "lookup")) {
        try t.expectError(error.AccessDenied, T.lookup(client, first.key));
    } else if (std.mem.eql(u8, phase, "operation")) {
        try t.expectError(error.AccessDenied, T.operation(client, first.key.account, 4));
    } else if (std.mem.eql(u8, phase, "list")) {
        try t.expectError(error.AccessDenied, T.list(client, first.key.account, null, false));
    } else if (std.mem.eql(u8, phase, "inspect")) {
        try t.expectError(error.AccessDenied, T.inspect(client, first.key));
    } else return error.UnknownAuthorizationPhase;
}

fn prior(self: Self) ![3]T.Progress {
    var states: [3]T.Progress = undefined;
    for (&states, 1..) |*item, id| item.* = (try T.operation(self.client, @splat(account), id)) orelse return error.MissingEntry;
    return states;
}

fn discover(self: Self, saved: *const Saved) !T.Receipt {
    const found = try T.lookup(self.client, saved.winner.key) orelse return error.WinnerMissing;
    try t.expectEqualDeep(saved.winner, found.binding);
    try t.expectEqual(4, found.operation_id);
    if (saved.winner.intent == .table) {
        const counts = found.table_result.?.committed;
        try t.expectEqualDeep(found.position, counts.position);
        const n: u64 = if (saved.winner.intent.table.binding.action == .truncate) 0 else 1;
        try t.expectEqual(n, counts.matched);
        try t.expectEqual(n, counts.affected);
        try t.expectEqual(n, counts.live_rows);
    } else try t.expect(found.table_result == null);
    return found;
}

fn effects(self: Self, saved: *const Saved, accepted: bool, settled: bool) !void {
    for ("ab", saved.snapshots) |owner, snapshot| {
        const old = try self.client.call(.{ .scan = .{ .snapshot = snapshot, .after = null, .limits = .{} } });
        defer old.deinit();
        try t.expectEqual(0, old.value.result.page.total_rows);
        try t.expectEqual(0, old.value.result.page.rows.len);
        const lookup = try self.client.call(.{ .lookup = .{ .namespace = 1, .name = tableName(owner) } });
        defer lookup.deinit();
        const current = lookup.value.result.lookup.?;
        try t.expectEqualDeep(snapshot.object, current.interpretation.interpretation.object);
        const result = try self.client.call(.{ .observe = .{ .namespace = 1, .interpretation = current.interpretation.interpretation, .rows = .{} } });
        defer result.deinit();
        const page = result.value.result.observation.page.?;
        try t.expect(!page.more);
        const changed = accepted and saved.winner.fingerprint[0] == owner;
        try t.expectEqual(@as(usize, @intFromBool(changed)), page.rows.len);
        if (changed) {
            const a = self.init.arena.allocator();
            var schema = try c.fuze.TableSchema.decode(a, try current.schema.decode(a, c.fuze.TableSchema.max_bytes));
            defer schema.deinit();
            var row = try c.fuze.TableRow.decode(a, schema.schema, try page.rows[0].decode(a, c.fuze.TableRow.max_bytes));
            defer row.deinit();
            try t.expectEqual(@as(i128, 4), row.row().cells[0].value.atom.signed);
            try t.expectEqual(720001, row.row().identity.operation);
        }
    }
    try self.queueEffects(saved, settled);
}

fn queueEffects(self: Self, saved: *const Saved, settled: bool) !void {
    const target = saved.seeds[0].intent.workload.binding.target();
    const observed = try self.client.call(.{ .queue = .{ .observe = target } });
    defer observed.deinit();
    const added = settled and saved.winner.intent == .workload;
    try t.expectEqual(@as(u64, if (added) 2 else 1), observed.value.result.queue.cut.next);
    const proposal = if (saved.winner.intent == .workload) saved.winner else saved.rival;
    if (proposal.intent == .workload) {
        const status = try proposal.intent.operation(self.client, .inspect, 1);
        defer status.deinit();
        const result = status.value.result.queue.operation;
        if (added) {
            try t.expectEqualDeep(proposal.intent.workload.identity(), result.?.enqueue.append.operation);
            try t.expectEqual(1, result.?.enqueue.first);
            try t.expectEqual(2, result.?.enqueue.next);
        } else try t.expect(result == null);
    }
}

const History = [17]T.Binding;
const Extra = struct { more: [13]T.Binding, independent: T.Binding };

fn grow(self: Self) !void {
    // Leave nine more binds pending across both page boundaries.
    var extra: Extra = undefined;
    for ("qqaqbqqqaqqbq", 0..) |owner, i| {
        const binding = try self.prepare(owner, account, @intCast(5 + i), 730000 + i);
        extra.more[i] = binding;
        const found = try submit(self.client, binding);
        try t.expectEqual(5 + i, found.operation_id);
        try t.expectEqualDeep(binding, found.binding);
    }
    extra.independent = try self.prepare('s', other, 4, 740000);
    try t.expectEqual(1, (try submit(self.client, extra.independent)).operation_id);
    try self.write("extra.json", extra);
}

fn history(self: Self, entries: []const T.Binding, settled: bool) !void {
    const namespace = entries[0].key.account;
    for ([_]bool{ false, true }) |pending| {
        var cursor: ?u64 = null;
        var index: usize = 0;
        while (true) {
            const page = try T.list(self.client, namespace, cursor, pending);
            var last: ?u64 = null;
            for (&page.entries) |*slot| {
                if (pending) {
                    while (index < entries.len and !isPending(entries[index], settled)) index += 1;
                }
                if (index == entries.len) {
                    try t.expect(slot.* == null);
                    continue;
                }
                const state = slot.* orelse return error.MissingEntry;
                const expected = entries[index];
                try t.expectEqual(index + 1, state.id());
                try t.expectEqualDeep(expected, state.receipt.binding);
                try t.expectEqual(isPending(expected, settled), state.pending);
                try t.expectEqualDeep(state, (try T.operation(self.client, namespace, state.id())).?);
                try t.expectEqualDeep(state, (try T.inspect(self.client, expected.key)).?);
                last = state.id();
                index += 1;
            }
            if (index == entries.len) {
                try t.expect(page.next == null);
                break;
            }
            try t.expect(last != null and last == page.next);
            cursor = last;
        }
    }
    try t.expect(try T.operation(self.client, namespace, entries.len + 1) == null);
    try t.expectEqualDeep(entries[0], (try T.lookup(self.client, entries[0].key)).?.binding);
}
fn isPending(binding: T.Binding, settled: bool) bool {
    if (binding.intent == .transaction) return !settled;
    const ordinal = binding.key.token[0];
    return binding.intent == .workload and ordinal != 2 and !(ordinal == 4 and settled);
}

// Each additional Table contributes a decision. Sequential object IDs force
// a collision in the host's 64 recovery slots even with the seed Tables absent.
const additional = 65;
const Growth = struct { bindings: [additional]T.Binding, positions: [additional]p.DataLifecycle.Position };

fn growOwners(self: Self, tables: *Prepared) !void {
    const extra = try self.init.arena.allocator().create(Growth);
    for (0..additional) |i| {
        var sql: [128]u8 = undefined;
        var name: [48]u8 = undefined;
        const target = try std.fmt.bufPrint(&name, "retained_{d}", .{i});
        try tables.ddl(try std.fmt.bufPrint(&sql, "CREATE TABLE {s} (k BIGINT PRIMARY KEY)", .{target}), 760000 + i, 10000 + i);
        const binding = try self.prepareTable(target, account, @intCast(6 + i), 770000 + i, 'r');
        const receipt = try submit(self.client, binding);
        try t.expectEqual(6 + i, receipt.operation_id);
        try t.expectEqualDeep(binding, receipt.binding);
        try t.expectEqual(1, receipt.table_result.?.committed.affected);
        extra.bindings[i] = binding;
        extra.positions[i] = receipt.position;
    }
    try self.write("owners.json", extra.*);
}

fn checkOwners(self: Self, extra: *const Growth) !void {
    var after: ?u64 = null;
    var seen: usize = 0;
    var pages: usize = 0;
    while (true) {
        const response = try self.client.call(.{ .list = .{ .namespace = 1, .after = after } });
        defer response.deinit();
        const page = response.value.result.list;
        pages += 1;
        for (page.entries) |slot| {
            const entry = slot orelse break;
            const id = entry.interpretation.object.object;
            if (id < 10000) continue;
            try t.expectEqual(10000 + seen, id);
            try t.expect(seen < additional);
            const state = (try T.lookup(self.client, extra.bindings[seen].key)).?;
            try t.expectEqualDeep(extra.positions[seen], state.position);
            try t.expectEqualDeep(state.position, state.table_result.?.committed.position);
            try t.expectEqual(1, state.table_result.?.committed.live_rows);
            try t.expectEqualDeep(entry.interpretation.object, state.binding.intent.table.binding.target);
            seen += 1;
        }
        after = page.next orelse break;
        try t.expect(pages <= additional);
    }
    try t.expectEqual(additional, seen);
    try t.expect(pages > 1);
    try self.write("inventory.json", .{ .pages = pages, .seen = seen });
}

fn checkPin(self: Self, snapshot: Snapshot, populated: bool) !void {
    var reader = try c.DirectTableReader.open(self.init.gpa, self.client, snapshot);
    defer reader.deinit();
    var seen: usize = 0;
    while (try reader.next(self.client, .{})) |value| {
        var page = value;
        defer page.deinit();
        for (page.rows[0..page.count]) |slot| {
            const row = slot.?.row();
            try t.expectEqual(@as(i128, 4), row.cells[0].value.atom.signed);
            try t.expectEqual(720001, row.identity.operation);
            seen += 1;
        }
    }
    try t.expectEqual(@as(usize, @intFromBool(populated)), seen);
}

fn checkName(self: Self, name: []const u8, object: ?u64, cleared: bool) !void {
    const lookup = try self.client.call(.{ .lookup = .{ .namespace = 1, .name = name } });
    defer lookup.deinit();
    const current = lookup.value.result.lookup orelse return t.expect(object == null);
    try t.expect(object != null);
    try t.expectEqual(object.?, current.interpretation.interpretation.object.object);
    const response = try self.client.call(.{ .observe = .{ .namespace = 1, .interpretation = current.interpretation.interpretation, .rows = .{} } });
    defer response.deinit();
    const page = response.value.result.observation.page.?;
    if (cleared) return t.expect(!page.more and page.rows.len == 0);
    try t.expect(!page.more and page.rows.len == 1);
    const a = self.init.arena.allocator();
    var schema = try c.fuze.TableSchema.decode(a, try current.schema.decode(a, c.fuze.TableSchema.max_bytes));
    defer schema.deinit();
    var row = try c.fuze.TableRow.decode(a, schema.schema, try page.rows[0].decode(a, c.fuze.TableRow.max_bytes));
    defer row.deinit();
    const replacement = object.? == 903;
    try t.expectEqual(@as(i128, if (replacement) 99 else 4), row.row().cells[0].value.atom.signed);
    try t.expectEqual(@as(u64, if (replacement) 750005 else 720001), row.row().identity.operation);
}

fn retention(self: Self, saved: *const Saved, action: []const u8) !void {
    const client = self.client;
    var tables: Prepared = .{ .allocator = self.init.gpa, .client = client };
    if (std.mem.eql(u8, action, "later")) {
        const later = try self.prepare('q', account, 5, 750001);
        try self.write("later.json", later);
        const receipt = try submit(client, later);
        try t.expectEqualDeep(later, receipt.binding);
        try t.expectEqual(5, receipt.operation_id);
        try t.expect(receipt.table_result == null);
    } else if (std.mem.eql(u8, action, "truncate")) {
        // Preserve the account-wide token inventory. This signed direct
        // decision has an independent data operation and no account token.
        const work = try self.prepare('t', account, 98, 750007);
        const response = try client.call(.{ .commit_saved = work.intent.table });
        defer response.deinit();
        const result = response.value.result.rows.committed.outcome;
        try t.expectEqual(1, result.matched);
        try t.expectEqual(1, result.affected);
        try t.expectEqual(0, result.live_rows);
        try self.write("reset.json", work.intent.table);
    } else if (std.mem.eql(u8, action, "pin") or std.mem.eql(u8, action, "pin-reset")) {
        const cleared = std.mem.eql(u8, action, "pin-reset");
        const lookup = try client.call(.{ .lookup = .{ .namespace = 1, .name = "race_a" } });
        defer lookup.deinit();
        const object = saved.snapshots[0].object;
        const pin = try client.call(.{ .pin = .{ .object = object, .owner = .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = if (cleared) 750008 else 750002 }, .expected = lookup.value.result.lookup.?.position } });
        defer pin.deinit();
        try self.write(if (cleared) "cleared.json" else "populated.json", Snapshot{ .object = object, .handle = pin.value.result.pin });
    } else if (std.mem.eql(u8, action, "rename")) {
        try tables.ddl("ALTER TABLE race_a RENAME TO retired_a", 750003, null);
    } else if (std.mem.eql(u8, action, "drop")) {
        try tables.ddl("DROP TABLE retired_a", 750004, null);
    } else if (std.mem.eql(u8, action, "reuse")) {
        try tables.ddl("CREATE TABLE race_a (k BIGINT PRIMARY KEY)", 750006, 903);
        const work = try self.prepare('a', account, 99, 750005);
        const response = try client.call(.{ .commit_saved = work.intent.table });
        defer response.deinit();
        try t.expect(response.value.result.rows == .committed);
        try t.expect(try T.lookup(client, work.key) == null);
    } else if (std.mem.eql(u8, action, "owners")) {
        try self.growOwners(&tables);
    } else if (std.mem.eql(u8, action, "retry")) {
        const receipt = try self.discover(saved);
        try t.expectError(error.Conflict, submit(client, saved.rival));
        try t.expectEqualDeep(receipt, try submit(client, saved.winner));
    } else if (std.mem.startsWith(u8, action, "check-")) {
        const stage = std.meta.stringToEnum(enum { suffix, maintained, cleared, renamed, dropped, reused, grown }, action[6..]) orelse return error.UnknownRetentionStage;
        const receipt = try self.discover(saved);
        try self.write("observed.json", receipt);
        try t.expectEqualDeep(try self.read([3]T.Progress, "prior.json"), try self.prior());
        const inputs = saved.seeds ++ [2]T.Binding{ saved.winner, try self.read(T.Binding, "later.json") };
        if (stage == .grown) {
            const extra = try self.read(Growth, "owners.json");
            try self.checkOwners(&extra);
            const all = inputs ++ extra.bindings;
            try self.history(&all, false);
        } else try self.history(&inputs, false);
        try self.checkPin(saved.snapshots[0], false);
        if (stage != .suffix) try self.checkPin(try self.read(Snapshot, "populated.json"), true);
        if (stage != .suffix and stage != .maintained) try self.checkPin(try self.read(Snapshot, "cleared.json"), false);
        if (stage == .cleared) {
            const reset = try self.read(c.DirectTableIntent.Reference, "reset.json");
            const observed = try reset.operation(client, .inspect, 1);
            defer observed.deinit();
            const outcome = observed.value.result.rows.committed.outcome;
            try t.expectEqual(1, outcome.matched);
            try t.expectEqual(1, outcome.affected);
            try t.expectEqual(0, outcome.live_rows);
        }
        try self.checkName("race_a", switch (stage) {
            .suffix, .maintained, .cleared => 900,
            .renamed, .dropped => null,
            .reused, .grown => 903,
        }, stage == .cleared);
        try self.checkName("retired_a", if (stage == .renamed) 900 else null, true);
        try self.queueEffects(saved, false);
    } else return error.UnknownRetentionPhase;
}

// The Python driver fixes the expected outcomes and rows before any input is
// staged. Each independent process gets the same signed account and SQL cases.
const DecisionCase = struct { sql: []const u8, counts: ?[2]u64, rows: []const [2]i64 };

fn decisionRows(self: Self, snapshot: Snapshot, expected: []const [2]i64) !void {
    const client = self.client;
    const old = try client.call(.{ .scan = .{ .snapshot = snapshot, .after = null, .limits = .{} } });
    defer old.deinit();
    try t.expectEqual(0, old.value.result.page.total_rows);
    try t.expectEqual(0, old.value.result.page.rows.len);
    const lookup = try client.call(.{ .lookup = .{ .namespace = 1, .name = "decision_rows" } });
    defer lookup.deinit();
    const current = lookup.value.result.lookup.?;
    try t.expectEqualDeep(snapshot.object, current.interpretation.interpretation.object);
    const result = try client.call(.{ .observe = .{ .namespace = 1, .interpretation = current.interpretation.interpretation, .rows = .{} } });
    defer result.deinit();
    const page = result.value.result.observation.page.?;
    try t.expect(!page.more);
    try t.expectEqual(expected.len, page.rows.len);
    const a = self.init.arena.allocator();
    var schema = try c.fuze.TableSchema.decode(a, try current.schema.decode(a, c.fuze.TableSchema.max_bytes));
    defer schema.deinit();
    // Scans can return the reinserted key after the older rows. Require
    // every expected key exactly once, independent of insertion order.
    const seen = try a.alloc(bool, expected.len);
    @memset(seen, false);
    for (page.rows) |encoded| {
        var row = try c.fuze.TableRow.decode(a, schema.schema, try encoded.decode(a, c.fuze.TableRow.max_bytes));
        defer row.deinit();
        const cells = row.row().cells;
        for (expected, 0..) |pair, i| {
            if (pair[0] != cells[0].value.atom.signed) continue;
            try t.expect(!seen[i]);
            seen[i] = true;
            try t.expectEqual(@as(i128, pair[1]), cells[1].value.atom.signed);
            break;
        } else return error.UnexpectedRow;
    }
}

fn decisions(self: Self, admin: anytype, profile: anytype, phase: []const u8) !void {
    const client = self.client;
    const a = self.init.gpa;
    if (std.mem.eql(u8, phase, "setup")) {
        (try client.call(.initialize)).deinit();
        var tables: Prepared = .{ .allocator = a, .client = client };
        try tables.ddl("CREATE TABLE decision_rows (k BIGINT PRIMARY KEY, v BIGINT)", 750000, 900);
        const lookup = try client.call(.{ .lookup = .{ .namespace = 1, .name = "decision_rows" } });
        defer lookup.deinit();
        const before = lookup.value.result.lookup.?;
        const object = before.interpretation.interpretation.object;
        const pinned = try client.call(.{ .pin = .{ .object = object, .owner = .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = 750001 }, .expected = before.position } });
        defer pinned.deinit();
        return self.write("snapshot.json", Snapshot{ .object = object, .handle = pinned.value.result.pin });
    }
    const snapshot = try self.read(Snapshot, "snapshot.json");
    const cases = try self.read([]const DecisionCase, "cases.json");
    const bindings = try self.init.arena.allocator().alloc(T.Binding, cases.len);
    if (std.mem.eql(u8, phase, "submit")) {
        const receipts = try self.init.arena.allocator().alloc(T.Receipt, cases.len);
        for (cases, 0..) |case, i| {
            var prepared = try c.DirectTablePreparedDml.prepare(a, client, 1, case.sql, .transit, null);
            defer prepared.deinit();
            var intent = try prepared.bind(a, client, 751001 + i, &.{}, .point, null);
            defer intent.deinit();
            const binding: T.Binding = .{
                .key = self.key(account, @intCast(i + 1)),
                .fingerprint = c.storage.TablePartitionRecord.hash(case.sql),
                .intent = .{ .table = try intent.stage(client, 1) },
            };
            bindings[i] = binding;
            if (i == 0) {
                const database = c.TableAuthority.reference(profile.catalog.authority.database);
                _ = try admin.change(.{ .transfer_object = .{ .object = database, .owner = 0 } });
                try t.expectError(error.AccessDenied, T.commitTable(client, binding));
                _ = try admin.change(.{ .transfer_object = .{ .object = database, .owner = profile.role } });
                try t.expect(try T.lookup(client, binding.key) == null);
                try self.decisionRows(snapshot, &.{});
            }
            const receipt = if (i == 1) lost: {
                // The proxy has the original result, but the caller has only
                // its saved key. Revocation must cover every recovery route.
                try t.expectError(error.HttpConnectionClosing, T.commitTable(client, binding));
                try t.expect(client.service.last_rejection == null);
                const database = c.TableAuthority.reference(profile.catalog.authority.database);
                _ = try admin.change(.{ .transfer_object = .{ .object = database, .owner = 0 } });
                try t.expectError(error.AccessDenied, T.lookup(client, binding.key));
                try t.expectError(error.AccessDenied, T.operation(client, binding.key.account, i + 1));
                try t.expectError(error.AccessDenied, T.list(client, binding.key.account, null, false));
                try t.expectError(error.AccessDenied, T.commitTable(client, binding));
                _ = try admin.change(.{ .transfer_object = .{ .object = database, .owner = profile.role } });
                break :lost (try T.lookup(client, binding.key)) orelse return error.MissingEntry;
            } else try T.commitTable(client, binding);
            try t.expectEqualDeep(binding, receipt.binding);
            try t.expectEqual(i + 1, receipt.operation_id);
            const result = receipt.table_result.?;
            if (case.counts) |counts| {
                try t.expectEqual(counts[0], result.committed.matched);
                try t.expectEqual(counts[1], result.committed.affected);
                try t.expectEqual(case.rows.len, result.committed.live_rows);
            } else try t.expectEqual(.duplicate_key, result.rejected);
            receipts[i] = receipt;
            try self.decisionRows(snapshot, case.rows);
            try t.expectEqualDeep(receipt, try T.commitTable(client, binding));
            // A prior duplicate is retried while its key is absent.
            if (binding.intent.table.binding.action == .delete and case.counts.?[0] == 1) {
                for (receipts[0..i]) |previous| if (previous.table_result.? == .rejected)
                    try t.expectEqualDeep(previous, try T.commitTable(client, previous.binding));
            }
        }
        try self.write("receipts.json", receipts);
    } else if (std.mem.eql(u8, phase, "retry")) {
        const receipts = try self.read([]const T.Receipt, "receipts.json");
        for (receipts, bindings) |receipt, *binding| {
            binding.* = receipt.binding;
            try t.expectEqualDeep(receipt, (try T.lookup(client, binding.key)).?);
            try t.expectEqualDeep(receipt, try T.commitTable(client, binding.*));
            var rival = binding.*;
            rival.fingerprint[0] ^= 1;
            try t.expectError(error.Conflict, T.commitTable(client, rival));
        }
    } else return error.UnknownDecisionPhase;
    try self.history(bindings, true);
    try self.decisionRows(snapshot, cases[cases.len - 1].rows);
}

pub fn run(init: std.process.Init, client: Client, admin: anytype, profile: anytype, dir: std.Io.Dir, phase: []const u8) !void {
    const self: Self = .{ .init = init, .client = client, .dir = dir };
    if (std.mem.startsWith(u8, phase, "decisions-")) return self.decisions(admin, profile, phase["decisions-".len..]);
    if (std.mem.startsWith(u8, phase, "seed-") and phase.len == 7) return self.seed(profile.role, phase[5], phase[6], .{}, false);
    if (std.mem.startsWith(u8, phase, "last-") and phase.len == 7) return self.seed(profile.role, phase[5], phase[6], .{}, true);
    if (std.mem.eql(u8, phase, "account")) return self.openAccount(profile.role);
    const saved = try self.read(Saved, "inputs.json");
    if (std.mem.startsWith(u8, phase, "retain-")) return self.retention(&saved, phase[7..]);
    if (std.mem.eql(u8, phase, "inventory")) {
        const extra = try self.read(Growth, "owners.json");
        try self.checkOwners(&extra);
        const expected = saved.seeds ++ [2]T.Binding{ saved.winner, try self.read(T.Binding, "later.json") } ++ extra.bindings;
        try self.history(&expected, false);
        try self.effects(&saved, true, false);
        return;
    }
    if (std.mem.eql(u8, phase, "limits")) return self.fillLimits();
    if (std.mem.startsWith(u8, phase, "account-")) return self.accountProgress(&saved, phase[8..]);
    if (std.mem.startsWith(u8, phase, "auth-")) return self.authorization(admin, profile, &saved, phase[5..]);
    const first = saved.winner;
    if (std.mem.eql(u8, phase, "control")) {
        const tx: c.DirectTransactionClient = .{ .catalog = client };
        try t.expectEqualDeep(try self.read(c.DirectTransactionControl.Status, "open.json"), try tx.inspect(self.key(account, 80)));
    } else if (std.mem.eql(u8, phase, "observe")) {
        const state = try T.lookup(client, first.key);
        if (state) |receipt| {
            try t.expectEqualDeep(first, receipt.binding);
            try t.expectEqual(5, receipt.operation_id);
            try t.expectEqual(1, receipt.table_result.?.committed.affected);
        }
    } else if (std.mem.eql(u8, phase, "combined")) {
        const receipt = try submit(client, first);
        try t.expectEqualDeep(first, receipt.binding);
        try t.expectEqual(5, receipt.operation_id);
        try t.expectEqual(1, receipt.table_result.?.committed.affected);
    } else if (std.mem.eql(u8, phase, "checkpoint")) {
        try t.expectEqualDeep(try self.read([3]T.Progress, "prior.json"), try self.prior());
        try self.history(&saved.seeds, false);
        try t.expect(try T.lookup(client, first.key) == null);
        try self.effects(&saved, false, false);
    } else if (std.mem.eql(u8, phase, "resume")) {
        // Only after a successful checkpoint has established absence.
        const receipt = try submit(client, first);
        try t.expectEqualDeep(receipt, try self.discover(&saved));
    } else if (std.mem.eql(u8, phase, "interrupted") or std.mem.eql(u8, phase, "blocked")) {
        const binding = if (phase[0] == 'i') first else saved.rival;
        if (submit(client, binding)) |_| return error.UnexpectedReply else |err| switch (err) {
            error.HttpConnectionClosing, error.ReadFailed, error.ConnectionResetByPeer => {},
            else => return err,
        }
        try t.expect(client.service.last_rejection == null);
    } else if (std.mem.eql(u8, phase, "fail-sync")) {
        try t.expectError(error.AuthorityUnavailable, submit(client, first));
    } else if (std.mem.eql(u8, phase, "unavailable")) {
        try t.expectError(error.AuthorityUnavailable, T.lookup(client, first.key));
        try t.expectError(error.AuthorityUnavailable, T.list(client, first.key.account, null, false));
        try t.expectError(error.AuthorityUnavailable, submit(client, saved.rival));
    } else if (std.mem.eql(u8, phase, "winner")) {
        // The proxy drops one successful response without delivering a receipt.
        try t.expectError(error.HttpConnectionClosing, submit(client, first));
        try t.expect(client.service.last_rejection == null);
    } else if (std.mem.eql(u8, phase, "capacity-rival")) {
        try expectQuota(client, saved.rival);
    } else if (std.mem.eql(u8, phase, "at-limit")) {
        const found = try self.discover(&saved);
        try t.expectEqualDeep(found, try submit(client, first));
        try t.expectEqualDeep(found, try submit(client, saved.alternate));
        var changed = first;
        changed.fingerprint[1] ^= 1;
        try t.expectError(error.Conflict, submit(client, changed));
        try expectQuota(client, saved.rival);
        try t.expect(try T.lookup(client, saved.rival.key) == null);
        try t.expect(try T.operation(client, @splat(other), 1) == null);
        for ([_]bool{ false, true }) |pending| {
            try t.expectEqualDeep(T.Page{}, try T.list(client, @splat(other), null, pending));
        }
    } else if (std.mem.eql(u8, phase, "rival")) {
        try t.expectError(error.Conflict, submit(client, saved.rival));
    } else if (std.mem.eql(u8, phase, "lookup")) {
        _ = try self.discover(&saved);
    } else if (std.mem.eql(u8, phase, "live") or std.mem.eql(u8, phase, "recover") or std.mem.eql(u8, phase, "settled")) {
        const found = try self.discover(&saved);
        try t.expectEqualDeep(try self.read([3]T.Progress, "prior.json"), try self.prior());
        const complete = std.mem.eql(u8, phase, "settled");
        try self.effects(&saved, true, complete);
        const inputs = saved.seeds ++ [1]T.Binding{first};
        try self.history(&inputs, complete);
        if (std.mem.eql(u8, phase, "live")) {
            try self.write("observed.json", found);
        } else {
            // Read the independently observed receipt only after discovery.
            try t.expectEqualDeep(try self.read(T.Receipt, "observed.json"), found);
        }
    } else if (std.mem.eql(u8, phase, "retry")) {
        const found = try self.discover(&saved);
        try t.expectEqualDeep(found, try submit(client, first));
        try t.expectEqualDeep(found, try submit(client, saved.alternate));
        try t.expectEqualDeep(found, try T.bind(client, first));
        try t.expectError(error.Conflict, submit(client, saved.rival));
        const database = c.TableAuthority.reference(profile.catalog.authority.database);
        _ = try admin.change(.{ .transfer_object = .{ .object = database, .owner = 0 } });
        try t.expectError(error.AccessDenied, T.lookup(client, first.key));
        _ = try admin.change(.{ .transfer_object = .{ .object = database, .owner = profile.role } });
        try t.expectEqualDeep(found, try self.discover(&saved));
    } else if (std.mem.eql(u8, phase, "settle")) {
        try self.settle(first, 1);
    } else if (std.mem.eql(u8, phase, "grow")) {
        try self.grow();
    } else if (std.mem.eql(u8, phase, "history")) {
        const extra = try self.read(Extra, "extra.json");
        const inputs: History = saved.seeds ++ [1]T.Binding{first} ++ extra.more;
        try self.history(&inputs, true);
        try self.history(&.{extra.independent}, true);
        _ = try self.discover(&saved);
    } else return error.UnknownContentionPhase;
}
