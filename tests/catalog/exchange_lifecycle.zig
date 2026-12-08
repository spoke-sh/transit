//! Installed local-disk qualification for E2.3: committed-Queue E1 effect
//! admission, worker key/generation rotation, scheduling ACK, separate
//! QueueRead.Release, redacted not_dispatched failures, cancelled/lost-binding/
//! late-seal outcomes, caller/consumer/descendant holds, retirement pin drain,
//! opted-in Stream age expiry and physical DirectStorageGraph reclamation.
const std = @import("std");
const t = std.testing;
const x = @import("transit_exchange_storage");
const c = x.data.catalog;
const p = c.protocol;
const d = p.DataLifecycle;
const g = p.Growth;
const Store = x.Store;
const Reader = x.Reader;
const Admission = x.Admission;
const Lifecycle = x.Lifecycle;
const Holds = x.Holds;
const Retirement = x.Retirement;
const Admin = @import("fixture_direct_client_admin").Admin;

const queue_columns = [_]c.fuze.TableSchema.Column{
    .{ .id = 1, .name = "key", .type = .binary, .nullable = false },
    .{ .id = 2, .name = "payload", .type = .binary, .nullable = false },
};
fn queueSchema(obj_id: u64) c.fuze.TableSchema.Schema {
    return .{ .object = obj_id, .revision = 1, .next_column = 3, .columns = &queue_columns, .primary_key = &.{} };
}

const SavedFixture = struct {
    role_101: u64,
    role_102: u64,
    pid: u64,
    cancel_pid: u64,
    staging: d.Definition,
    stream: c.DirectLog.Definition,
    outbox: c.DirectLog.Definition,
    retired_original: x.records.Original,
    followup_original: x.records.Original,
    followup_lineage: x.records.Lineage,
    rotated_original: x.records.Original,
    pre_admit_original: x.records.Original,
    cancelled_original: x.records.Original,
    closed_staging_keys: [2]c.DirectClientToken.Key,
    closed_owned_paths: [2][96]u8,
    closed_owned_lens: [2]usize,
    retired_segment: d.Content,
    rotated_pending: x.records.Pending,
    rotated_saved_admission: c.DirectTableProtocol.Binary,
    rotated_claim: p.StreamQueue.ClaimReceipt,
    rotated_cursor: p.QueueRead.Cursor,
    rotated_lease: p.StreamQueue.Lease,
};

const ProgressMarker = struct {
    stage: u8,
    effect_id: u64,
    pinned_reader: ?Reader.Saved,
    rotated_response_reader: ?Reader.Saved,
};

fn op(client: c.DirectTableClient, id: u64) d.Operation {
    return .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = id };
}
fn obj(client: c.DirectTableClient, id: u64) d.Object {
    return .{ .scope = client.connection.scope, .branch = 1, .object = id };
}
fn uninstalled(client: c.DirectTableClient, id: u64) d.Definition {
    return .{ .object = obj(client, id), .revision = 1, .digest = @splat(23) };
}
fn fillBytes(buf: []u8, seed_val: usize) void {
    for (buf, 0..) |*byte, i| byte.* = @truncate(i * 67 + seed_val * 31 + 13);
}

fn runStore(store: *Store, req: Store.Request) !void {
    var current = req;
    for (0..4) |retry| {
        if (retry != 0) {
            const expected_before = current.before orelse return error.UnexpectedAbortedCapture;
            const latest = (try store.snapshot(current.original)) orelse return error.UnexpectedAbortedCapture;
            if (!std.meta.eql(latest, expected_before)) return error.UnexpectedAbortedCapture;
            current.base = 950000 + (req.base % 30000) * 4 + retry * 32;
            current.key = try Store.key(store.client.connection, req.key.account, op(store.client, current.base));
            switch (current.work) {
                .append => |*p_val| p_val.append = op(store.client, current.base + 4),
                .append_staged => |*s_val| s_val.prepared.append = op(store.client, current.base + 4),
                else => return error.UnexpectedAbortedCapture,
            }
        }
        const k = try store.stage(current);
        const aborted = for (0..128) |_| {
            switch (try store.step(k)) {
                .pending => {},
                .complete => return,
                .aborted => break true,
            }
        } else return error.CaptureWorkBudget;
        if (!aborted) return;
    }
    return error.UnexpectedAbortedCapture;
}
fn runHolds(holds: *Holds, req: Holds.Request) !void {
    const k = try holds.stage(req);
    for (0..64) |_| switch (try holds.step(k)) {
        .pending => {},
        .complete => return,
        .aborted => return error.UnexpectedAbortedHold,
    };
    return error.CaptureWorkBudget;
}
fn runLifecycle(lc: *Lifecycle, req: Lifecycle.Request, auth: ?Lifecycle.Auth) !void {
    const k = try lc.stage(req);
    for (0..64) |_| switch (try lc.stepWithAuth(k, auth)) {
        .pending => {},
        .complete => return,
        .aborted => return error.UnexpectedAbortedLifecycle,
    };
    return error.CaptureWorkBudget;
}
fn runRetirement(ret: *Retirement, req: Retirement.Request) !void {
    const k = try ret.stage(req);
    for (0..128) |_| switch (try ret.step(k)) {
        .pending => {},
        .complete => return,
        .aborted => return error.UnexpectedAbortedRetirement,
    };
    return error.CaptureWorkBudget;
}

fn saveJson(init: std.process.Init, path: []const u8, value: anytype) !void {
    const bytes = try p.Json.valueAlloc(init.arena.allocator(), value);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = bytes });
}
fn loadJson(comptime T: type, init: std.process.Init, path: []const u8) !std.json.Parsed(T) {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, path, init.arena.allocator(), .limited(1024 * 1024));
    return p.Json.parseFromSliceOwned(T, init.gpa, bytes);
}

fn client102(owner: c.DirectTableClient) !c.DirectTableClient {
    var result = owner;
    result.connection.principal = 102;
    result.key = try p.Ed25519.KeyPair.generateDeterministic(@splat(31));
    return result;
}

fn principalSequence(client: c.DirectTableClient) !u64 {
    const res = try client.authority.query(.{
        .realm = client.connection.scope.realm,
        .principal = client.connection.principal,
        .kind = .{ .authorization = .{ .kind = .identity } },
    }, client.key);
    return res.principal_sequence + 1;
}

fn submitWorkerCommand(client: c.DirectTableClient, command_val: g.Command) !u64 {
    const seq = try principalSequence(client);
    const signed = try g.sign(.{
        .realm = client.connection.scope.realm,
        .principal = client.connection.principal,
        .sequence = seq,
        .command = command_val,
    }, client.key);
    return (try client.authority.submit(signed)).position;
}

fn commitOutboxIntent(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    outbox: p.StreamQueue.Partition,
    pid: u64,
    generation: u64,
    base: u64,
    key_bytes: []const u8,
    payload_bytes: []const u8,
) !d.Operation {
    const begin_op = op(client, base);
    const append_op = op(client, base + 1);
    const settle_op = op(client, base + 2);
    const tx_key = try Store.key(client.connection, @splat(88), begin_op);
    const execution: p.Transaction.Execution = .{
        .realm = client.connection.scope.realm,
        .pid = pid,
        .principal = client.connection.principal,
        .generation = generation,
        .code = 1,
        .workload = null,
        .input = null,
    };
    const targets = [_]p.Transaction.Target{.{ .object = outbox.interpretation.object, .kind = .queue, .partition = outbox.partition }};
    const begin_res = try client.call(.{ .transaction = .{ .begin = .{
        .key = tx_key,
        .fingerprint = try x.records.hash("transit.exchange.test.outbox.tx.v1", begin_op),
        .operation = begin_op,
        .namespace = 1,
        .mode = .serializable,
        .selection = .{ .explicit_objects = &targets },
        .limits = c.DirectTransaction.default_limits,
        .deadline = null,
        .execution = execution,
        .budget = .{},
    } } });
    begin_res.deinit();
    const acq_res = try client.call(.{ .transaction = .{ .acquire = tx_key } });
    acq_res.deinit();
    const insp_res = try client.call(.{ .transaction = .{ .inspect = tx_key } });
    defer insp_res.deinit();
    const cells = [_]c.fuze.Types.Values.Cell{
        .{ .value = .{ .atom = .{ .bytes = key_bytes } } },
        .{ .value = .{ .atom = .{ .bytes = payload_bytes } } },
    };
    const buf = try arena.allocator().alloc(u8, 64 * 1024);
    const batch = try c.storage.LogBatch.encode(queueSchema(outbox.interpretation.object.object), append_op, .queue, &.{.{ .cells = &cells }}, buf);
    const stage_res = try client.call(.{ .transaction = .{ .stage_log = .{
        .key = tx_key,
        .basis = insp_res.value.result.transaction.status.revision,
        .sequence = 1,
        .work = .{ .append = .{ .target = outbox, .operation = append_op, .kind = .queue, .producer = null, .rows = 1, .payload = c.storage.LogBatch.content(batch) } },
        .payload = try c.DirectTableProtocol.Binary.encode(arena.allocator(), batch),
    } } });
    defer stage_res.deinit();
    const exec_res = try client.call(.{ .transaction = .{ .log_statement = .{
        .key = tx_key,
        .request = stage_res.value.result.transaction.staged_log,
        .execute = true,
    } } });
    exec_res.deinit();
    for (0..32) |_| {
        const settled = try client.call(.{ .transaction = .{ .settle = .{ .key = tx_key, .operation = settle_op, .command = .commit, .steps = 32 } } });
        defer settled.deinit();
        if (settled.value.result.transaction.status.cleanup_complete) break;
    } else return error.CaptureWorkBudget;
    return append_op;
}

fn claimOneOutbox(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    outbox: p.StreamQueue.Partition,
    claim_op_id: u64,
    lease_ms: u64,
) !struct { claim: p.StreamQueue.ClaimReceipt, page: c.DirectQueueClient.Page, cursor: p.QueueRead.Cursor, lease: p.StreamQueue.Lease } {
    for (0..30) |attempt| {
        const claim_req: p.StreamQueue.Claim = .{ .target = outbox, .operation = op(client, claim_op_id + attempt), .maximum = 1, .lease_ms = lease_ms, .predicate = null };
        const claimed = (try c.DirectQueueClient.apply(arena, client, .{ .mutate = .{ .work = .{ .claim = claim_req } } })).operation.?.claim;
        if (claimed.rows == 0) {
            // Under genesis.max_clock_error_ms = 10000, a 100 ms lease expires
            // after ~20.1s; avoid hundreds of empty claim receipts bloating GC.
            try std.Io.sleep(client.service.http.io, .fromMilliseconds(if (attempt == 0) 20500 else 500), .awake);
            continue;
        }
        const cursor: p.QueueRead.Cursor = .{ .receipt = claimed, .next = 0 };
        const page = (try c.DirectQueueClient.apply(arena, client, .{ .page = .{ .cursor = cursor, .limits = .{ .rows = 1, .encoded_bytes = 64 * 1024 } } })).page;
        try t.expectEqual(@as(usize, 1), page.rows.len);
        var item_cursor = page.cursor;
        item_cursor.next = 0;
        return .{ .claim = claimed, .page = page, .cursor = item_cursor, .lease = page.rows[0].lease.original };
    }
    return error.QueueClaimTimeout;
}

fn ownedRecordPath(client: c.DirectTableClient, key: c.DirectClientToken.Key) !struct { buf: [96]u8, len: usize } {
    const res = try client.call(.{ .client_progress = .{ .inspect = key } });
    defer res.deinit();
    const state = res.value.result.client_progress.state.?;
    try t.expectEqual(.closed, state.original.?.phase);
    var out: [96]u8 = @splat(0);
    const slice = try c.DirectRecord.key(state.receipt.binding.intent.external.record, &out);
    return .{ .buf = out, .len = slice.len };
}

fn grantDataObject(admin: *Admin, config: c.DirectCatalog.Configuration, kind: c.TableAuthority.Kind, domain: u64, object_id: u64, grantee: u64, privileges: u64) !void {
    const binding = try c.TableAuthority.binding(config.scope, kind, object_id);
    const target = (try admin.query(.{ .binding = .{ .domain = domain, .key = binding } })).body.authorization.body.binding orelse return error.MissingCaptureAuthority;
    _ = try admin.change(.{ .grant = .{ .object = target.reference, .grantee = grantee, .privileges = privileges } });
}

pub fn setup(init: std.process.Init, client: c.DirectTableClient, config: c.DirectCatalog.Configuration, role_101: u64, path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    (try client.call(.initialize)).deinit();
    var admin: Admin = .{ .client = client.authority };
    const other_client = try client102(client);
    const role_102 = (try client.authority.query(.{
        .realm = 42,
        .principal = 102,
        .kind = .{ .authorization = .{ .kind = .identity } },
    }, other_client.key)).body.authorization.body.identity.login_role;
    for ([_]u64{ config.authority.database, config.authority.initial_schema_authority }) |object_id| {
        _ = try admin.change(.{ .grant = .{ .object = c.TableAuthority.reference(object_id), .grantee = role_102, .privileges = 1 } });
    }

    // Declare metadata KV (900000), staging KV (900002), finite-age Stream (900010, max_age_ms = 1), and outbox Queue (900020).
    for ([_]struct { id: u64, op_id: u64, name: []const u8 }{
        .{ .id = 900000, .op_id = 900001, .name = "lifecycle_metadata" },
        .{ .id = 900002, .op_id = 900003, .name = "lifecycle_staging" },
    }) |kv_spec| {
        const decl = try c.DirectKVClient.prepareDeclaration(arena.allocator(), .{
            .binding = .{ .definition = g.current_definition, .identity = op(client, kv_spec.op_id), .target = obj(client, kv_spec.id), .action = .create, .expected_definition = null, .expected_data = null, .intent = undefined },
            .namespace = 1,
            .name = try .init(kv_spec.name),
            .action = .{ .create = .{ .owner = role_101, .spec = Store.spec } },
        });
        _ = try c.DirectKVClient.apply(&arena, client, .{ .declaration = .{ .declaration = decl, .command = .admit, .steps = 1 } });
        _ = try c.DirectKVClient.apply(&arena, client, .{ .declaration = .{ .declaration = decl, .command = .execute, .steps = 64 } });
        try grantDataObject(&admin, config, .kv, config.authority.kv_domain, kv_spec.id, role_102, c.KVAuthority.all_privileges);
    }
    const metadata = (try c.DirectKVClient.apply(&arena, client, .{ .observe = obj(client, 900000) })).definition.interpretation.interpretation;
    const staging = (try c.DirectKVClient.apply(&arena, client, .{ .observe = obj(client, 900002) })).definition.interpretation.interpretation;

    const stream_intent: c.DirectLog.Intent = .{ .kind = .stream, .namespace = 1, .name = try .init("lifecycle_chunks"), .action = .{ .create = .{
        .owner = role_101,
        .schema = Store.schema(900010),
        .configuration = .{ .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 }, .retention = .{ .max_age_ms = 5000 }, .policy = .{ .stream = .{ .compact_key_column = null, .timestamp_column = null } } },
        .limits = .{ .append_rows = 1, .append_bytes = 256 * 1024, .claim_rows = 1, .read_rows = 32, .read_bytes = 256 * 1024, .active_leases = 16, .waiters = 16, .timer_steps = 16 },
    } } };
    const stream_req: c.DirectLog.Request = .{ .intent = stream_intent, .binding = .{ .definition = g.current_definition, .identity = op(client, 900011), .target = obj(client, 900010), .action = .create, .expected_definition = null, .expected_data = null, .intent = try stream_intent.digest(init.gpa) } };
    _ = try c.DirectLogClient.apply(&arena, client, .{ .admit = stream_req });
    const stream_def = (try c.DirectLogClient.apply(&arena, client, .{ .operation = .{ .binding = stream_req.binding, .command = .execute, .steps = 64 } })).operation.operation.resulting.?;
    try grantDataObject(&admin, config, .stream, config.authority.stream_domain, 900010, role_102, c.LogAuthority.all_privileges);

    const outbox_intent: c.DirectLog.Intent = .{ .kind = .queue, .namespace = 1, .name = try .init("lifecycle_outbox"), .action = .{ .create = .{
        .owner = role_101,
        .schema = queueSchema(900020),
        .configuration = .{ .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 }, .retention = .{ .max_age_ms = null }, .policy = .{ .queue = .{ .ordering = .unordered, .key_column = null, .lease_ms = 100, .maximum_lease_ms = 60000, .maximum_attempts = 8, .backoff = .{ .initial_ms = 10, .maximum_ms = 500, .multiplier = 2 }, .dead_letter = null } } },
        .limits = .{ .append_rows = 16, .append_bytes = 256 * 1024, .claim_rows = 4, .read_rows = 32, .read_bytes = 256 * 1024, .active_leases = 16, .waiters = 16, .timer_steps = 16 },
    } } };
    const outbox_req: c.DirectLog.Request = .{ .intent = outbox_intent, .binding = .{ .definition = g.current_definition, .identity = op(client, 900021), .target = obj(client, 900020), .action = .create, .expected_definition = null, .expected_data = null, .intent = try outbox_intent.digest(init.gpa) } };
    _ = try c.DirectLogClient.apply(&arena, client, .{ .admit = outbox_req });
    const outbox_def = (try c.DirectLogClient.apply(&arena, client, .{ .operation = .{ .binding = outbox_req.binding, .command = .execute, .steps = 64 } })).operation.operation.resulting.?;
    try grantDataObject(&admin, config, .queue, config.authority.queue_domain, 900020, role_102, c.LogAuthority.all_privileges);

    const pid = try admin.submit(.{ .spawn = .{} });
    const cancel_pid = try admin.submit(.{ .spawn = .{} });
    for ([_]u64{ pid, cancel_pid }) |proc_id| {
        for ([_]u64{ role_101, role_102 }) |grantee| {
            _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .process, .id = proc_id }, .grantee = grantee, .privileges = p.permission(.execute) | p.permission(.effect) | p.permission(.inspect) } });
        }
        _ = try admin.submit(.{ .own = .{ .pid = proc_id, .expected_generation = 0, .worker = 101 } });
    }

    const stream_part: p.StreamQueue.Partition = .{ .definition = g.current_definition, .interpretation = stream_def.stored.declaration.interpretation, .partition = 0 };
    const outbox_part: p.StreamQueue.Partition = .{ .definition = g.current_definition, .interpretation = outbox_def.stored.declaration.interpretation, .partition = 0 };
    const makeOriginal = struct {
        fn build(cl: c.DirectTableClient, cap_id: u64, caller_pid: u64, input_id: u64, meta: d.Definition, sp: p.StreamQueue.Partition, op_part: p.StreamQueue.Partition, parent_op: ?d.Operation) x.records.Original {
            return .{
                .capture = op(cl, cap_id),
                .caller = caller_pid,
                .input = .{ .target = .{ .definition = g.current_definition, .interpretation = uninstalled(cl, 900070), .partition = 0 }, .operation = op(cl, input_id), .ordinal = 0 },
                .protocol = 1,
                .metadata = meta,
                .stream = sp,
                .outbox = op_part,
                .destination = uninstalled(cl, 900040),
                .policy = uninstalled(cl, 900060),
                .deadline_ms = 1000000,
                .parent = parent_op,
                .limits = .{ .chunk_bytes = 65536, .bytes = 4 * 1024 * 1024, .chunks = 64, .followups = 1 },
            };
        }
    }.build;

    const retired_original = makeOriginal(client, 910000, pid, 910001, metadata, stream_part, outbox_part, null);
    const followup_original = makeOriginal(client, 910010, pid, 910001, metadata, stream_part, outbox_part, retired_original.capture);
    const rotated_original = makeOriginal(client, 910020, pid, 910021, metadata, stream_part, outbox_part, null);
    const pre_admit_original = makeOriginal(client, 910030, pid, 910031, metadata, stream_part, outbox_part, null);
    const cancelled_original = makeOriginal(client, 910040, cancel_pid, 910041, metadata, stream_part, outbox_part, null);

    var store = Store.init(init.gpa, client);
    defer store.deinit();
    var holds = Holds.init(init.gpa, client);
    defer holds.deinit();
    var lc = Lifecycle.init(init.gpa, client);
    defer lc.deinit();
    var ret = Retirement.init(init.gpa, client);
    defer ret.deinit();

    // Storage-only .create rejects finite max_age_ms Streams; .create_lifecycle accepts them.
    try t.expectError(error.UnsupportedExchangeStorage, store.stage(.{
        .definition = g.current_definition,
        .original = retired_original,
        .stream = stream_def,
        .key = try Store.key(client.connection, @splat(77), op(client, 910100)),
        .namespace = 1,
        .base = 910100,
        .before = null,
        .work = .create,
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), ""),
    }));

    // 1. Create retired_capture (.create_lifecycle) and append 64 KiB request chunk via .append_staged.
    _ = arena.reset(.{ .retain_with_limit = 512 * 1024 });
    try runStore(&store, .{
        .definition = g.current_definition,
        .original = retired_original,
        .stream = stream_def,
        .key = try Store.key(client.connection, @splat(77), op(client, 911000)),
        .namespace = 1,
        .base = 911000,
        .before = null,
        .work = .create_lifecycle,
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), ""),
    });
    var chunk_bytes: [65536]u8 = undefined;
    fillBytes(&chunk_bytes, 1);
    const req_append_key = try Store.key(client.connection, @splat(77), op(client, 911032));
    try runStore(&store, .{
        .definition = g.current_definition,
        .original = retired_original,
        .stream = stream_def,
        .key = req_append_key,
        .namespace = 1,
        .base = 911032,
        .before = (try store.snapshot(retired_original)).?,
        .work = .{ .append_staged = .{
            .prepared = .{ .capture = retired_original.capture, .append = op(client, 911036), .direction = .request, .ordinal = 0, .kind = 1, .offset = 0, .length = chunk_bytes.len, .digest = x.records.digest(&chunk_bytes), .attempt = null },
            .staging = staging,
        } },
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), &chunk_bytes),
    });
    // Closed SOR1 fast-path returns .complete without re-reading raw chunk bytes.
    try t.expectEqual(.complete, try store.step(req_append_key));
    const closed_req_path = try ownedRecordPath(client, req_append_key);

    // Sealing request before caller hold aborts cleanly (caller_holds == 0).
    const premature_seal_key = try store.stage(.{
        .definition = g.current_definition,
        .original = retired_original,
        .stream = stream_def,
        .key = try Store.key(client.connection, @splat(77), op(client, 911064)),
        .namespace = 1,
        .base = 911064,
        .before = (try store.snapshot(retired_original)).?,
        .work = .{ .seal = .request },
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "premature"),
    });
    for (0..32) |_| {
        const res = try store.step(premature_seal_key);
        if (res == .aborted) break;
        try t.expect(res != .complete);
    } else return error.CaptureWorkBudget;

    // Acquire caller hold, then seal request.
    _ = arena.reset(.{ .retain_with_limit = 512 * 1024 });
    const cut_after_req = (try c.DirectStreamClient.apply(&arena, client, .{ .observe = stream_part })).cut;
    const caller_hold_token = op(client, 911100);
    try runHolds(&holds, .{
        .definition = g.current_definition,
        .original = retired_original,
        .key = try Store.key(client.connection, @splat(77), op(client, 911128)),
        .namespace = 1,
        .base = 911128,
        .work = .{ .acquire = .{ .token = caller_hold_token, .holder = pid, .purpose = .caller, .from = 0, .cut = cut_after_req } },
    });
    try runStore(&store, .{
        .definition = g.current_definition,
        .original = retired_original,
        .stream = stream_def,
        .key = try Store.key(client.connection, @splat(77), op(client, 911160)),
        .namespace = 1,
        .base = 911160,
        .before = (try store.snapshot(retired_original)).?,
        .work = .{ .seal = .request },
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "req-witness-1"),
    });

    // Commit Execution-fenced outbox row, claim, admit E1 effect, authorize attempt, append/seal response, observe.
    _ = try commitOutboxIntent(&arena, client, outbox_part, pid, 1, 911200, "actor-1", "intent-retired");
    const claimed_1 = try claimOneOutbox(&arena, client, outbox_part, 911210, 30000);
    const saved_adm_1 = try Admission.prepare(client.connection, outbox_part, pid, claimed_1.page, 0, 1, try principalSequence(client), client.key);
    const adm_bytes_1 = try saved_adm_1.encode(arena.allocator());
    const req_seal_1 = (try store.snapshot(retired_original)).?.head.request_seal.?;
    const pending_1: x.records.Pending = .{
        .capture = retired_original.capture,
        .request = req_seal_1,
        .source = saved_adm_1.source(),
        .commitment = try saved_adm_1.source().commitment(),
        .saved = .{ .bytes = adm_bytes_1.len, .sha256 = x.records.digest(adm_bytes_1) },
    };
    try runLifecycle(&lc, .{
        .definition = g.current_definition,
        .original = retired_original,
        .key = try Store.key(client.connection, @splat(77), op(client, 911250)),
        .namespace = 1,
        .base = 911250,
        .work = .{ .admit = .{
            .pending = pending_1,
            .admission = try c.DirectTableProtocol.Binary.encode(arena.allocator(), adm_bytes_1),
            .cursor = claimed_1.cursor,
            .claim = claimed_1.claim,
            .lease = claimed_1.lease,
            .settle_ack = true,
            .release_claim_read = true,
        } },
    }, null);
    const state_after_admit = (try store.stateSnapshot(retired_original)).?.state;
    try t.expect(state_after_admit.model.acknowledged);
    const effect_1 = state_after_admit.model.admitted.?.effect;
    const attempt_1 = try submitWorkerCommand(client, .{ .dispatch = .{ .pid = pid, .effect = effect_1, .reconcile_before_ms = null, .max_observations = 2 } });
    try runLifecycle(&lc, .{
        .definition = g.current_definition,
        .original = retired_original,
        .key = try Store.key(client.connection, @splat(77), op(client, 911300)),
        .namespace = 1,
        .base = 911300,
        .work = .{ .attempt = .{ .effect = effect_1, .generation = 1 } },
    }, null);
    const attempt_rec_1 = (try store.stateSnapshot(retired_original)).?.state.model.attempt.?;
    try t.expectEqual(attempt_1, attempt_rec_1.attempt);

    fillBytes(&chunk_bytes, 2);
    _ = arena.reset(.{ .retain_with_limit = 512 * 1024 });
    const resp_append_key = try Store.key(client.connection, @splat(77), op(client, 911350));
    try runStore(&store, .{
        .definition = g.current_definition,
        .original = retired_original,
        .stream = stream_def,
        .key = resp_append_key,
        .namespace = 1,
        .base = 911350,
        .before = (try store.snapshot(retired_original)).?,
        .work = .{ .append_staged = .{
            .prepared = .{ .capture = retired_original.capture, .append = op(client, 911354), .direction = .response, .ordinal = 0, .kind = 1, .offset = 0, .length = chunk_bytes.len, .digest = x.records.digest(&chunk_bytes), .attempt = attempt_rec_1 },
            .staging = staging,
        } },
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), &chunk_bytes),
    });
    const closed_resp_path = try ownedRecordPath(client, resp_append_key);
    try runStore(&store, .{
        .definition = g.current_definition,
        .original = retired_original,
        .stream = stream_def,
        .key = try Store.key(client.connection, @splat(77), op(client, 911400)),
        .namespace = 1,
        .base = 911400,
        .before = (try store.snapshot(retired_original)).?,
        .work = .{ .seal = .response },
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "resp-witness-1"),
    });
    _ = try submitWorkerCommand(client, .{ .observe = .{ .pid = pid, .effect = effect_1, .attempt = attempt_1, .result = try p.Value.init("200") } });
    try runLifecycle(&lc, .{
        .definition = g.current_definition,
        .original = retired_original,
        .key = try Store.key(client.connection, @splat(77), op(client, 911450)),
        .namespace = 1,
        .base = 911450,
        .work = .{ .outcome = .{ .effect = effect_1, .generation = 1, .failure = null, .complete = true } },
    }, null);
    const retired_desc_0 = try store.descriptor(retired_original, .request, 0, null);
    _ = retired_desc_0;

    // Acquire consumer (SOURCE) hold (as principal 102!) and allocate followup child (descendant hold).
    _ = arena.reset(.{ .retain_with_limit = 512 * 1024 });
    const cut_after_resp = (try c.DirectStreamClient.apply(&arena, client, .{ .observe = stream_part })).cut;
    try t.expectEqual(@as(u64, 2), cut_after_resp.next);
    var holds_102 = Holds.init(init.gpa, other_client);
    defer holds_102.deinit();
    const consumer_token = op(other_client, 911500);
    try runHolds(&holds_102, .{
        .definition = g.current_definition,
        .original = retired_original,
        .key = try Store.key(other_client.connection, @splat(78), op(other_client, 911510)),
        .namespace = 1,
        .base = 911510,
        .work = .{ .acquire = .{ .token = consumer_token, .holder = 102, .purpose = .consumer, .from = 0, .cut = cut_after_resp } },
    });

    const descendant_token = op(client, 911550);
    const lineage: x.records.Lineage = .{
        .root = retired_original.capture,
        .parent = retired_original.capture,
        .child = followup_original.capture,
        .hold = descendant_token,
        .ordinal = 1,
        .reason = .retry,
        .policy = retired_original.policy,
        .context = .{ .bytes = 11, .sha256 = x.records.digest("retry-route") },
    };
    try runHolds(&holds, .{
        .definition = g.current_definition,
        .original = retired_original,
        .key = try Store.key(client.connection, @splat(77), op(client, 911560)),
        .namespace = 1,
        .base = 911560,
        .work = .{ .followup = .{ .parent = retired_original, .child = followup_original, .lineage = lineage, .from = 0, .cut = cut_after_resp } },
    });

    // Second followup exceeds limits.followups == 1.
    var over_lineage = lineage;
    over_lineage.ordinal = 2;
    over_lineage.child = op(client, 910099);
    over_lineage.hold = op(client, 911599);
    try t.expectError(error.ExchangeBudget, holds.stage(.{
        .definition = g.current_definition,
        .original = retired_original,
        .key = try Store.key(client.connection, @splat(77), op(client, 911600)),
        .namespace = 1,
        .base = 911600,
        .work = .{ .followup = .{ .parent = retired_original, .child = makeOriginal(client, 910099, pid, 910001, metadata, stream_part, outbox_part, retired_original.capture), .lineage = over_lineage, .from = 0, .cut = cut_after_resp } },
    }));

    // Create followup_child and close it pre-intent as not_dispatched with redacted secret reference.
    try runStore(&store, .{
        .definition = g.current_definition,
        .original = followup_original,
        .stream = stream_def,
        .key = try Store.key(client.connection, @splat(77), op(client, 911650)),
        .namespace = 1,
        .base = 911650,
        .before = null,
        .work = .create_lifecycle,
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), ""),
    });
    const redacted_failure = "{\"rule\":\"header_secret\",\"secret_ref\":\"vault://payments/api-key#v3\",\"value\":\"[WITHHELD]\"}";
    try runLifecycle(&lc, .{
        .definition = g.current_definition,
        .original = followup_original,
        .key = try Store.key(client.connection, @splat(77), op(client, 911700)),
        .namespace = 1,
        .base = 911700,
        .work = .{ .close_capture = .{ .failure = try c.DirectTableProtocol.Binary.encode(arena.allocator(), redacted_failure), .complete = true } },
    }, null);
    const stored_failure = (try Lifecycle.readFailure(&arena, client, followup_original)).?;
    try t.expectEqualStrings(redacted_failure, stored_failure);
    const child_state = (try store.stateSnapshot(followup_original)).?.state.model;
    try t.expect(child_state.completed and child_state.admitted == null and child_state.outcome == null);

    // Retirement refuses while caller, consumer and descendant holds remain active.
    const early_retire_1 = try ret.stage(.{
        .definition = g.current_definition,
        .original = retired_original,
        .key = try Store.key(client.connection, @splat(77), op(client, 911750)),
        .namespace = 1,
        .base = 911750,
        .limit = 16,
    });
    try t.expectError(error.ExchangeDependency, ret.step(early_retire_1));

    // Release caller hold and consumer hold; descendant hold still blocks retirement.
    try runHolds(&holds, .{
        .definition = g.current_definition,
        .original = retired_original,
        .key = try Store.key(client.connection, @splat(77), op(client, 911800)),
        .namespace = 1,
        .base = 911800,
        .work = .{ .release = .{ .token = caller_hold_token, .holder = pid } },
    });
    try t.expectError(error.ExchangeDependency, ret.step(early_retire_1));
    try runHolds(&holds_102, .{
        .definition = g.current_definition,
        .original = retired_original,
        .key = try Store.key(other_client.connection, @splat(78), op(other_client, 911850)),
        .namespace = 1,
        .base = 911850,
        .work = .{ .release = .{ .token = consumer_token, .holder = 102 } },
    });
    try t.expectError(error.ExchangeDependency, ret.step(early_retire_1));
    // Re-acquiring a released token rejects.
    const reuse_key = try holds_102.stage(.{
        .definition = g.current_definition,
        .original = retired_original,
        .key = try Store.key(other_client.connection, @splat(78), op(other_client, 911890)),
        .namespace = 1,
        .base = 911890,
        .work = .{ .acquire = .{ .token = consumer_token, .holder = 102, .purpose = .consumer, .from = 0, .cut = cut_after_resp } },
    });
    try t.expectError(error.ExchangeDependencyReleased, holds_102.step(reuse_key));

    // 2. Prepare rotated_capture (offsets 2..3 on lifecycle_stream; stays HELD through GC!).
    _ = arena.reset(.{ .retain_with_limit = 512 * 1024 });
    try runStore(&store, .{
        .definition = g.current_definition,
        .original = rotated_original,
        .stream = stream_def,
        .key = try Store.key(client.connection, @splat(77), op(client, 912000)),
        .namespace = 1,
        .base = 912000,
        .before = null,
        .work = .create_lifecycle,
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), ""),
    });
    fillBytes(&chunk_bytes, 3);
    try runStore(&store, .{
        .definition = g.current_definition,
        .original = rotated_original,
        .stream = stream_def,
        .key = try Store.key(client.connection, @splat(77), op(client, 912032)),
        .namespace = 1,
        .base = 912032,
        .before = (try store.snapshot(rotated_original)).?,
        .work = .{ .append_staged = .{
            .prepared = .{ .capture = rotated_original.capture, .append = op(client, 912036), .direction = .request, .ordinal = 0, .kind = 1, .offset = 0, .length = chunk_bytes.len, .digest = x.records.digest(&chunk_bytes), .attempt = null },
            .staging = staging,
        } },
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), &chunk_bytes),
    });
    const cut_rot_req = (try c.DirectStreamClient.apply(&arena, client, .{ .observe = stream_part })).cut;
    try runHolds(&holds, .{
        .definition = g.current_definition,
        .original = rotated_original,
        .key = try Store.key(client.connection, @splat(77), op(client, 912064)),
        .namespace = 1,
        .base = 912064,
        .work = .{ .acquire = .{ .token = op(client, 912063), .holder = pid, .purpose = .caller, .from = 2, .cut = cut_rot_req } },
    });
    try runStore(&store, .{
        .definition = g.current_definition,
        .original = rotated_original,
        .stream = stream_def,
        .key = try Store.key(client.connection, @splat(77), op(client, 912096)),
        .namespace = 1,
        .base = 912096,
        .before = (try store.snapshot(rotated_original)).?,
        .work = .{ .seal = .request },
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "rot-req-witness"),
    });
    _ = try commitOutboxIntent(&arena, client, outbox_part, pid, 1, 912150, "actor-rot", "intent-rotated");
    const claimed_rot = try claimOneOutbox(&arena, client, outbox_part, 912160, 100);
    const saved_adm_rot = try Admission.prepare(client.connection, outbox_part, pid, claimed_rot.page, 0, 1, try principalSequence(client), client.key);
    const adm_bytes_rot = try saved_adm_rot.encode(arena.allocator());
    const req_seal_rot = (try store.snapshot(rotated_original)).?.head.request_seal.?;
    const pending_rot: x.records.Pending = .{
        .capture = rotated_original.capture,
        .request = req_seal_rot,
        .source = saved_adm_rot.source(),
        .commitment = try saved_adm_rot.source().commitment(),
        .saved = .{ .bytes = adm_bytes_rot.len, .sha256 = x.records.digest(adm_bytes_rot) },
    };

    const snap_before_retire = (try store.snapshot(retired_original)).?;
    const open_before = try Reader.prepare(&store, snap_before_retire, .request, 1, @splat(77), 928100);
    var pinned_setup = try Reader.init(init.gpa, client, open_before);
    defer pinned_setup.deinit();
    try pinned_setup.stage();
    for (0..8) |_| {
        if (try pinned_setup.open()) break;
    } else return error.CaptureWorkBudget;
    const unopened = try Reader.prepare(&store, snap_before_retire, .response, 1, @splat(77), 928200);
    try saveJson(init, try std.fmt.allocPrint(init.arena.allocator(), "{s}.unopened", .{path}), unopened);

    try saveJson(init, path, SavedFixture{
        .role_101 = role_101,
        .role_102 = role_102,
        .pid = pid,
        .cancel_pid = cancel_pid,
        .staging = staging,
        .stream = stream_def,
        .outbox = outbox_def,
        .retired_original = retired_original,
        .followup_original = followup_original,
        .followup_lineage = lineage,
        .rotated_original = rotated_original,
        .pre_admit_original = pre_admit_original,
        .cancelled_original = cancelled_original,
        .closed_staging_keys = .{ req_append_key, resp_append_key },
        .closed_owned_paths = .{ closed_req_path.buf, closed_resp_path.buf },
        .closed_owned_lens = .{ closed_req_path.len, closed_resp_path.len },
        .retired_segment = .{ .bytes = 1, .sha256 = @splat(1) },
        .rotated_pending = pending_rot,
        .rotated_saved_admission = try c.DirectTableProtocol.Binary.encode(arena.allocator(), adm_bytes_rot),
        .rotated_claim = claimed_rot.claim,
        .rotated_cursor = claimed_rot.cursor,
        .rotated_lease = claimed_rot.lease,
    });
    try saveJson(init, try std.fmt.allocPrint(init.arena.allocator(), "{s}.marker", .{path}), ProgressMarker{
        .stage = 0,
        .effect_id = 0,
        .pinned_reader = open_before,
        .rotated_response_reader = null,
    });
}

pub fn faults(init: std.process.Init, client: c.DirectTableClient, path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const saved = try loadJson(SavedFixture, init, path);
    defer saved.deinit();
    const marker_path = try std.fmt.allocPrint(init.arena.allocator(), "{s}.marker", .{path});
    const marker_parsed = try loadJson(ProgressMarker, init, marker_path);
    defer marker_parsed.deinit();
    var marker = marker_parsed.value;

    var store = Store.init(init.gpa, client);
    defer store.deinit();
    var holds = Holds.init(init.gpa, client);
    defer holds.deinit();
    var lc = Lifecycle.init(init.gpa, client);
    defer lc.deinit();
    var ret = Retirement.init(init.gpa, client);
    defer ret.deinit();

    // Stage 0: Release descendant hold (with fault on StreamRead.Release 928002); verify releasing blocks retire!
    if (marker.stage == 0) {
        if (try Holds.readHold(&arena, client, saved.value.retired_original, saved.value.followup_lineage.hold)) |row| {
            if (row.value.hold.phase == .releasing) {
                const blocked_retire = try ret.stage(.{
                    .definition = g.current_definition,
                    .original = saved.value.retired_original,
                    .key = try Store.key(client.connection, @splat(77), op(client, 911750)),
                    .namespace = 1,
                    .base = 911750,
                    .limit = 16,
                });
                try t.expectError(error.ExchangeDependency, ret.step(blocked_retire));
            }
        }
        try runHolds(&holds, .{
            .definition = g.current_definition,
            .original = saved.value.retired_original,
            .key = try Store.key(client.connection, @splat(77), op(client, 928000)),
            .namespace = 1,
            .base = 928000,
            .work = .{ .release = .{ .token = saved.value.followup_lineage.hold, .holder = saved.value.pid } },
        });
        marker.stage = 1;
        try saveJson(init, marker_path, marker);
    }

    // Stage 1: Retire retired_capture (faulting pin-drain 911358) and verify post-retirement refusals + open reader continuity.
    if (marker.stage == 1) {
        try runRetirement(&ret, .{
            .definition = g.current_definition,
            .original = saved.value.retired_original,
            .key = try Store.key(client.connection, @splat(77), op(client, 928500)),
            .namespace = 1,
            .base = 928500,
            .limit = 16,
        });
        const st = (try store.stateSnapshot(saved.value.retired_original)).?.state;
        try t.expect(st.model.retired and st.cleaned_request == 1 and st.cleaned_response == 1);
        const snap = (try store.snapshot(saved.value.retired_original)).?;
        try t.expectError(error.ExchangeRetired, Reader.prepare(&store, snap, .request, 1, @splat(77), 928600));
        const unopened = try loadJson(Reader.Saved, init, try std.fmt.allocPrint(init.arena.allocator(), "{s}.unopened", .{path}));
        defer unopened.deinit();
        var late_reader = try Reader.init(init.gpa, client, unopened.value);
        defer late_reader.deinit();
        try late_reader.stage();
        try t.expectError(error.ExchangeRetired, late_reader.open());
        // Clean up late_reader's cancelled/unacquired progress so no pin leaks.
        for (0..8) |_| {
            if (try late_reader.close()) break;
        } else return error.CaptureWorkBudget;

        // Already-opened pinned reader finishes reading exact 64 KiB bytes, then closes!
        var pinned = try Reader.init(init.gpa, client, marker.pinned_reader.?);
        defer pinned.deinit();
        for (0..8) |_| {
            if (try pinned.open()) break;
        } else return error.CaptureWorkBudget;
        const page = try pinned.next(init.gpa);
        defer init.gpa.free(page.bytes);
        try t.expect(page.complete and page.bytes.len == 65536);
        for (page.bytes, 0..) |b, i| try t.expectEqual(@as(u8, @truncate(i * 67 + 1 * 31 + 13)), b);
        for (0..8) |_| {
            if (try pinned.close()) break;
        } else return error.CaptureWorkBudget;
        marker.stage = 2;
        try saveJson(init, marker_path, marker);
    }

    // Stage 2: Worker 1 (101) runs Lifecycle.admit on rotated_capture up to lost admit_effect reply (935000).
    if (marker.stage == 2) {
        const k = try lc.stage(.{
            .definition = g.current_definition,
            .original = saved.value.rotated_original,
            .key = try Store.key(client.connection, @splat(77), op(client, 935000)),
            .namespace = 1,
            .base = 935000,
            .work = .{ .admit = .{
                .pending = saved.value.rotated_pending,
                .admission = saved.value.rotated_saved_admission,
                .cursor = saved.value.rotated_cursor,
                .claim = saved.value.rotated_claim,
                .lease = saved.value.rotated_lease,
                .settle_ack = false,
                .release_claim_read = false,
            } },
        });
        // Check if native effect is already admitted (after the injected lost reply on admit_effect!).
        const adm_bytes = try saved.value.rotated_saved_admission.decode(arena.allocator(), c.DirectTableProtocol.max_request_bytes);
        const parsed_adm = try Admission.Saved.load(arena.allocator(), adm_bytes);
        defer parsed_adm.deinit();
        if (try parsed_adm.value.inspect(client.authority, client.connection.principal, client.key)) |admitted_eff| {
            // Worker 1's admit_effect succeeded on server, reply was lost! Rotate ownership to Worker 2 (102, generation 2)!
            var admin: Admin = .{ .client = client.authority };
            _ = try admin.submit(.{ .own = .{ .pid = saved.value.pid, .expected_generation = 1, .worker = 102 } });
            marker.effect_id = admitted_eff.id;
            marker.stage = 3;
            try saveJson(init, marker_path, marker);
        } else {
            for (0..16) |_| {
                if ((try lc.step(k)) == .complete) break;
            }
        }
    }

    const other = try client102(client);
    var store_102 = Store.init(init.gpa, other);
    defer store_102.deinit();
    var lc_102 = Lifecycle.init(init.gpa, other);
    defer lc_102.deinit();

    // Stage 3: Worker 2 (102, generation 2) waits for 100ms lease expiry, claims redelivered row, recovers same effect, ACKs & releases claim read!
    if (marker.stage == 3) {
        const redeliv_path = try std.fmt.allocPrint(init.arena.allocator(), "{s}.redeliv", .{path});
        const Redeliv = struct { claim: p.StreamQueue.ClaimReceipt, cursor: p.QueueRead.Cursor, lease: p.StreamQueue.Lease };
        const redeliv: Redeliv = blk: {
            if (loadJson(Redeliv, init, redeliv_path)) |loaded| {
                defer loaded.deinit();
                break :blk loaded.value;
            } else |_| {
                const claimed = try claimOneOutbox(&arena, other, saved.value.rotated_original.outbox, 941000, 60000);
                const val: Redeliv = .{ .claim = claimed.claim, .cursor = claimed.cursor, .lease = claimed.lease };
                try saveJson(init, redeliv_path, val);
                break :blk val;
            }
        };
        const stored_pend = (try Lifecycle.readPending(&arena, other, saved.value.rotated_original)).?;
        try runLifecycle(&lc_102, .{
            .definition = g.current_definition,
            .original = saved.value.rotated_original,
            .key = try Store.key(other.connection, @splat(78), op(other, 936100)),
            .namespace = 1,
            .base = 936100,
            .work = .{ .admit = .{
                .pending = stored_pend.value.pending,
                .admission = stored_pend.value.admission,
                .cursor = redeliv.cursor,
                .claim = redeliv.claim,
                .lease = redeliv.lease,
                .settle_ack = true,
                .release_claim_read = true,
            } },
        }, .{ .generation = 2, .sequence = try principalSequence(other) });
        // Release Worker 1's old claim payload read too so no Queue pin remains open.
        const rel_w1: p.QueueRead.Release = .{ .operation = op(client, 935900), .claim = saved.value.rotated_claim };
        _ = try c.DirectQueueClient.apply(&arena, client, .{ .mutate = .{ .work = .{ .release = rel_w1 } } });

        const st = (try store_102.stateSnapshot(saved.value.rotated_original)).?.state.model;
        try t.expectEqual(marker.effect_id, st.admitted.?.effect);
        try t.expect(st.acknowledged);
        try t.expect((try Lifecycle.readPending(&arena, other, saved.value.rotated_original)).?.value.claim_released);
        // Released claim read rejects page disclosure with QueryExpired.
        try t.expectError(error.Conflict, c.DirectQueueClient.apply(&arena, other, .{ .page = .{ .cursor = redeliv.cursor, .limits = .{ .rows = 1, .encoded_bytes = 8192 } } }));
        try t.expectEqual(p.ErrorCode.QueryExpired, other.service.last_rejection.?);

        marker.stage = 4;
        try saveJson(init, marker_path, marker);
    }

    // Stage 4: Authorize attempt on rotated_capture, late-seal response racing with close_effect (closed_unknown),
    // plus pre_admit rotation before admit_effect + lost-attempt-binding, and unattempted cancelled_capture!
    if (marker.stage == 4) {
        _ = arena.reset(.{ .retain_with_limit = 512 * 1024 });
        const eff_id = marker.effect_id;
        const attempt_2 = try submitWorkerCommand(other, .{ .dispatch = .{ .pid = saved.value.pid, .effect = eff_id, .reconcile_before_ms = null, .max_observations = 2 } });
        // Queue redelivery / retry can never authorize a second send.
        try t.expectError(error.Rejected, submitWorkerCommand(other, .{ .dispatch = .{ .pid = saved.value.pid, .effect = eff_id, .reconcile_before_ms = null, .max_observations = 2 } }));
        try runLifecycle(&lc_102, .{
            .definition = g.current_definition,
            .original = saved.value.rotated_original,
            .key = try Store.key(other.connection, @splat(78), op(other, 936200)),
            .namespace = 1,
            .base = 936200,
            .work = .{ .attempt = .{ .effect = eff_id, .generation = 2 } },
        }, null);
        const attempt_rec_2 = (try store.stateSnapshot(saved.value.rotated_original)).?.state.model.attempt.?;
        try t.expectEqual(attempt_2, attempt_rec_2.attempt);

        // Append & seal response on rotated_capture (as owner 101), then native close_effect wins before observe (late-seal!).
        var resp_bytes: [65536]u8 = undefined;
        fillBytes(&resp_bytes, 4);
        try runStore(&store, .{
            .definition = g.current_definition,
            .original = saved.value.rotated_original,
            .stream = saved.value.stream,
            .key = try Store.key(client.connection, @splat(77), op(client, 936300)),
            .namespace = 1,
            .base = 936300,
            .before = (try store.snapshot(saved.value.rotated_original)).?,
            .work = .{ .append_staged = .{
                .prepared = .{ .capture = saved.value.rotated_original.capture, .append = op(client, 936304), .direction = .response, .ordinal = 0, .kind = 1, .offset = 0, .length = resp_bytes.len, .digest = x.records.digest(&resp_bytes), .attempt = attempt_rec_2 },
                .staging = saved.value.staging,
            } },
            .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), &resp_bytes),
        });
        try runStore(&store, .{
            .definition = g.current_definition,
            .original = saved.value.rotated_original,
            .stream = saved.value.stream,
            .key = try Store.key(client.connection, @splat(77), op(client, 936400)),
            .namespace = 1,
            .base = 936400,
            .before = (try store.snapshot(saved.value.rotated_original)).?,
            .work = .{ .seal = .response },
            .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "late-seal-witness"),
        });
        _ = try submitWorkerCommand(other, .{ .close_effect = .{ .pid = saved.value.pid, .effect = eff_id, .attempt = attempt_2, .reason = .abandoned } });
        try runLifecycle(&lc_102, .{
            .definition = g.current_definition,
            .original = saved.value.rotated_original,
            .key = try Store.key(other.connection, @splat(78), op(other, 936500)),
            .namespace = 1,
            .base = 936500,
            .work = .{ .outcome = .{ .effect = eff_id, .generation = 2, .failure = null, .complete = true } },
        }, null);
        const late_state = (try store.stateSnapshot(saved.value.rotated_original)).?.state.model;
        try t.expect(late_state.completed and late_state.response_seal != null);
        try t.expectEqual(.closed_unknown, late_state.outcome.?.disposition);
        try t.expectEqual(@as(?x.records.Seal, null), late_state.outcome.?.seal);
        const snap_rot_resp = (try store.snapshot(saved.value.rotated_original)).?;
        const rot_resp_saved = try Reader.prepare(&store, snap_rot_resp, .response, 1, @splat(77), 936550);
        var rot_resp_reader = try Reader.init(init.gpa, client, rot_resp_saved);
        defer rot_resp_reader.deinit();
        try rot_resp_reader.stage();
        for (0..8) |_| {
            if (try rot_resp_reader.open()) break;
        } else return error.CaptureWorkBudget;
        marker.rotated_response_reader = rot_resp_saved;

        // Pre-admit rotation (Worker 2 stages .pending, rotates to Worker 1 gen 3 BEFORE admit_effect) + lost-attempt-binding!
        _ = arena.reset(.{ .retain_with_limit = 512 * 1024 });
        try runStore(&store, .{
            .definition = g.current_definition,
            .original = saved.value.pre_admit_original,
            .stream = saved.value.stream,
            .key = try Store.key(client.connection, @splat(77), op(client, 937000)),
            .namespace = 1,
            .base = 937000,
            .before = null,
            .work = .create_lifecycle,
            .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), ""),
        });
        try runStore(&store, .{
            .definition = g.current_definition,
            .original = saved.value.pre_admit_original,
            .stream = saved.value.stream,
            .key = try Store.key(client.connection, @splat(77), op(client, 937032)),
            .namespace = 1,
            .base = 937032,
            .before = (try store.snapshot(saved.value.pre_admit_original)).?,
            .work = .{ .append = .{ .capture = saved.value.pre_admit_original.capture, .append = op(client, 937036), .direction = .request, .ordinal = 0, .kind = 1, .offset = 0, .length = 0, .digest = x.records.digest(""), .attempt = null } },
            .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), ""),
        });
        const cut_pre = (try c.DirectStreamClient.apply(&arena, client, .{ .observe = saved.value.pre_admit_original.stream })).cut;
        try runHolds(&holds, .{
            .definition = g.current_definition,
            .original = saved.value.pre_admit_original,
            .key = try Store.key(client.connection, @splat(77), op(client, 937064)),
            .namespace = 1,
            .base = 937064,
            .work = .{ .acquire = .{ .token = op(client, 937063), .holder = saved.value.pid, .purpose = .caller, .from = 4, .cut = cut_pre } },
        });
        try runStore(&store, .{
            .definition = g.current_definition,
            .original = saved.value.pre_admit_original,
            .stream = saved.value.stream,
            .key = try Store.key(client.connection, @splat(77), op(client, 937096)),
            .namespace = 1,
            .base = 937096,
            .before = (try store.snapshot(saved.value.pre_admit_original)).?,
            .work = .{ .seal = .request },
            .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "empty-req"),
        });
        _ = try commitOutboxIntent(&arena, other, saved.value.pre_admit_original.outbox, saved.value.pid, 2, 937150, "actor-pre", "intent-pre");
        const claim_pre_w2 = try claimOneOutbox(&arena, other, saved.value.pre_admit_original.outbox, 937160, 100);
        const adm_pre_w2 = try Admission.prepare(other.connection, saved.value.pre_admit_original.outbox, saved.value.pid, claim_pre_w2.page, 0, 2, try principalSequence(other), other.key);
        const adm_pre_bytes = try adm_pre_w2.encode(arena.allocator());
        const seal_pre = (try store.snapshot(saved.value.pre_admit_original)).?.head.request_seal.?;
        const pend_pre: x.records.Pending = .{
            .capture = saved.value.pre_admit_original.capture,
            .request = seal_pre,
            .source = adm_pre_w2.source(),
            .commitment = try adm_pre_w2.source().commitment(),
            .saved = .{ .bytes = adm_pre_bytes.len, .sha256 = x.records.digest(adm_pre_bytes) },
        };
        const pre_key_w2 = try lc_102.stage(.{
            .definition = g.current_definition,
            .original = saved.value.pre_admit_original,
            .key = try Store.key(other.connection, @splat(78), op(other, 937200)),
            .namespace = 1,
            .base = 937200,
            .work = .{ .admit = .{
                .pending = pend_pre,
                .admission = try c.DirectTableProtocol.Binary.encode(arena.allocator(), adm_pre_bytes),
                .cursor = claim_pre_w2.cursor,
                .claim = claim_pre_w2.claim,
                .lease = claim_pre_w2.lease,
                .settle_ack = false,
                .release_claim_read = false,
            } },
        });
        // Advance only 2 steps (preparing -> publishing_first -> admitting) so .pending is in KV but admit_effect has NOT run!
        try t.expectEqual(.pending, try lc_102.step(pre_key_w2));
        try t.expectEqual(.pending, try lc_102.step(pre_key_w2));
        try t.expectEqual(@as(?g.Effect, null), try adm_pre_w2.inspect(client.authority, client.connection.principal, client.key));
        // Rotate back to Worker 1 (101, generation 3) before admit_effect!
        var admin: Admin = .{ .client = client.authority };
        _ = try admin.submit(.{ .own = .{ .pid = saved.value.pid, .expected_generation = 2, .worker = 101 } });
        const claim_pre_w1 = try claimOneOutbox(&arena, client, saved.value.pre_admit_original.outbox, 942000, 30000);
        try runLifecycle(&lc, .{
            .definition = g.current_definition,
            .original = saved.value.pre_admit_original,
            .key = try Store.key(client.connection, @splat(77), op(client, 937400)),
            .namespace = 1,
            .base = 937400,
            .work = .{ .admit = .{
                .pending = pend_pre,
                .admission = try c.DirectTableProtocol.Binary.encode(arena.allocator(), adm_pre_bytes),
                .cursor = claim_pre_w1.cursor,
                .claim = claim_pre_w1.claim,
                .lease = claim_pre_w1.lease,
                .settle_ack = true,
                .release_claim_read = true,
            } },
        }, .{ .generation = 3, .sequence = try principalSequence(client) });
        _ = try c.DirectQueueClient.apply(&arena, other, .{ .mutate = .{ .work = .{ .release = .{ .operation = op(other, 937290), .claim = claim_pre_w2.claim } } } });
        const eff_3 = (try store.stateSnapshot(saved.value.pre_admit_original)).?.state.model.admitted.?.effect;
        // Native dispatch succeeds, worker dies before Lifecycle.attempt, native close_effect closes unknown -> Lifecycle.outcome recovers attempt_3!
        const attempt_3 = try submitWorkerCommand(client, .{ .dispatch = .{ .pid = saved.value.pid, .effect = eff_3, .reconcile_before_ms = null, .max_observations = 2 } });
        _ = try submitWorkerCommand(client, .{ .close_effect = .{ .pid = saved.value.pid, .effect = eff_3, .attempt = attempt_3, .reason = .abandoned } });
        try runLifecycle(&lc, .{
            .definition = g.current_definition,
            .original = saved.value.pre_admit_original,
            .key = try Store.key(client.connection, @splat(77), op(client, 937500)),
            .namespace = 1,
            .base = 937500,
            .work = .{ .outcome = .{ .effect = eff_3, .generation = 3, .failure = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "lost-attempt-binding"), .complete = true } },
        }, null);
        const lost_bind_state = (try store.stateSnapshot(saved.value.pre_admit_original)).?.state.model;
        try t.expectEqual(.closed_unknown, lost_bind_state.outcome.?.disposition);
        try t.expectEqual(attempt_3, lost_bind_state.outcome.?.attempt.?.attempt);

        // Unattempted cancelled_capture!
        _ = arena.reset(.{ .retain_with_limit = 512 * 1024 });
        try runStore(&store, .{
            .definition = g.current_definition,
            .original = saved.value.cancelled_original,
            .stream = saved.value.stream,
            .key = try Store.key(client.connection, @splat(77), op(client, 938000)),
            .namespace = 1,
            .base = 938000,
            .before = null,
            .work = .create_lifecycle,
            .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), ""),
        });
        try runStore(&store, .{
            .definition = g.current_definition,
            .original = saved.value.cancelled_original,
            .stream = saved.value.stream,
            .key = try Store.key(client.connection, @splat(77), op(client, 938032)),
            .namespace = 1,
            .base = 938032,
            .before = (try store.snapshot(saved.value.cancelled_original)).?,
            .work = .{ .append = .{ .capture = saved.value.cancelled_original.capture, .append = op(client, 938036), .direction = .request, .ordinal = 0, .kind = 1, .offset = 0, .length = 5, .digest = x.records.digest("hello"), .attempt = null } },
            .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "hello"),
        });
        const cut_can = (try c.DirectStreamClient.apply(&arena, client, .{ .observe = saved.value.cancelled_original.stream })).cut;
        try runHolds(&holds, .{
            .definition = g.current_definition,
            .original = saved.value.cancelled_original,
            .key = try Store.key(client.connection, @splat(77), op(client, 938064)),
            .namespace = 1,
            .base = 938064,
            .work = .{ .acquire = .{ .token = op(client, 938063), .holder = saved.value.cancel_pid, .purpose = .caller, .from = 5, .cut = cut_can } },
        });
        try runStore(&store, .{
            .definition = g.current_definition,
            .original = saved.value.cancelled_original,
            .stream = saved.value.stream,
            .key = try Store.key(client.connection, @splat(77), op(client, 938096)),
            .namespace = 1,
            .base = 938096,
            .before = (try store.snapshot(saved.value.cancelled_original)).?,
            .work = .{ .seal = .request },
            .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "cancel-req"),
        });
        _ = try commitOutboxIntent(&arena, client, saved.value.cancelled_original.outbox, saved.value.cancel_pid, 1, 938150, "actor-can", "intent-cancel");
        const claim_can = try claimOneOutbox(&arena, client, saved.value.cancelled_original.outbox, 938160, 30000);
        const adm_can = try Admission.prepare(client.connection, saved.value.cancelled_original.outbox, saved.value.cancel_pid, claim_can.page, 0, 1, try principalSequence(client), client.key);
        const adm_can_bytes = try adm_can.encode(arena.allocator());
        const seal_can = (try store.snapshot(saved.value.cancelled_original)).?.head.request_seal.?;
        try runLifecycle(&lc, .{
            .definition = g.current_definition,
            .original = saved.value.cancelled_original,
            .key = try Store.key(client.connection, @splat(77), op(client, 938200)),
            .namespace = 1,
            .base = 938200,
            .work = .{ .admit = .{
                .pending = .{
                    .capture = saved.value.cancelled_original.capture,
                    .request = seal_can,
                    .source = adm_can.source(),
                    .commitment = try adm_can.source().commitment(),
                    .saved = .{ .bytes = adm_can_bytes.len, .sha256 = x.records.digest(adm_can_bytes) },
                },
                .admission = try c.DirectTableProtocol.Binary.encode(arena.allocator(), adm_can_bytes),
                .cursor = claim_can.cursor,
                .claim = claim_can.claim,
                .lease = claim_can.lease,
                .settle_ack = true,
                .release_claim_read = true,
            } },
        }, null);
        const eff_4 = (try store.stateSnapshot(saved.value.cancelled_original)).?.state.model.admitted.?.effect;
        _ = try admin.submit(.{ .terminate = saved.value.cancel_pid });
        _ = try admin.submit(.{ .cancel_effect = .{ .pid = saved.value.cancel_pid, .effect = eff_4 } });
        try runLifecycle(&lc, .{
            .definition = g.current_definition,
            .original = saved.value.cancelled_original,
            .key = try Store.key(client.connection, @splat(77), op(client, 938300)),
            .namespace = 1,
            .base = 938300,
            .work = .{ .outcome = .{ .effect = eff_4, .generation = 1, .failure = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "unattempted-cancel"), .complete = true } },
        }, null);
        const can_state = (try store.stateSnapshot(saved.value.cancelled_original)).?.state.model;
        try t.expectEqual(.cancelled, can_state.outcome.?.disposition);
        try t.expectEqual(@as(?x.records.Attempt, null), can_state.outcome.?.attempt);

        marker.stage = 5;
        try saveJson(init, marker_path, marker);
    }
}

const GcSaved = struct {
    retired_original: x.records.Original,
    held_original: x.records.Original,
    closed_staging_keys: [2]c.DirectClientToken.Key,
    closed_owned_paths: [2][96]u8,
    closed_owned_lens: [2]usize,
    held_reader: Reader.Saved,
};

pub fn gcSetup(init: std.process.Init, client: c.DirectTableClient, role: u64, path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    (try client.call(.initialize)).deinit();
    var admin: Admin = .{ .client = client.authority };

    for ([_]struct { id: u64, op_id: u64, name: []const u8 }{
        .{ .id = 960000, .op_id = 960001, .name = "gc_metadata" },
        .{ .id = 960002, .op_id = 960003, .name = "gc_staging" },
    }) |kv_spec| {
        const decl = try c.DirectKVClient.prepareDeclaration(arena.allocator(), .{
            .binding = .{ .definition = g.current_definition, .identity = op(client, kv_spec.op_id), .target = obj(client, kv_spec.id), .action = .create, .expected_definition = null, .expected_data = null, .intent = undefined },
            .namespace = 1,
            .name = try .init(kv_spec.name),
            .action = .{ .create = .{ .owner = role, .spec = Store.spec } },
        });
        _ = try c.DirectKVClient.apply(&arena, client, .{ .declaration = .{ .declaration = decl, .command = .admit, .steps = 1 } });
        _ = try c.DirectKVClient.apply(&arena, client, .{ .declaration = .{ .declaration = decl, .command = .execute, .steps = 64 } });
    }
    const metadata = (try c.DirectKVClient.apply(&arena, client, .{ .observe = obj(client, 960000) })).definition.interpretation.interpretation;
    const staging = (try c.DirectKVClient.apply(&arena, client, .{ .observe = obj(client, 960002) })).definition.interpretation.interpretation;

    const stream_intent: c.DirectLog.Intent = .{ .kind = .stream, .namespace = 1, .name = try .init("gc_chunks"), .action = .{ .create = .{
        .owner = role,
        .schema = Store.schema(960010),
        .configuration = .{ .partitioning = .{ .count = 2, .key_column = null, .hash = .sha256_64 }, .retention = .{ .max_age_ms = 3000 }, .policy = .{ .stream = .{ .compact_key_column = null, .timestamp_column = null } } },
        .limits = .{ .append_rows = 1, .append_bytes = 256 * 1024, .claim_rows = 1, .read_rows = 32, .read_bytes = 256 * 1024, .active_leases = 16, .waiters = 16, .timer_steps = 16 },
    } } };
    const stream_req: c.DirectLog.Request = .{ .intent = stream_intent, .binding = .{ .definition = g.current_definition, .identity = op(client, 960011), .target = obj(client, 960010), .action = .create, .expected_definition = null, .expected_data = null, .intent = try stream_intent.digest(init.gpa) } };
    _ = try c.DirectLogClient.apply(&arena, client, .{ .admit = stream_req });
    const stream_def = (try c.DirectLogClient.apply(&arena, client, .{ .operation = .{ .binding = stream_req.binding, .command = .execute, .steps = 64 } })).operation.operation.resulting.?;
    const stream_part_retired: p.StreamQueue.Partition = .{ .definition = g.current_definition, .interpretation = stream_def.stored.declaration.interpretation, .partition = 0 };
    const stream_part_held: p.StreamQueue.Partition = .{ .definition = g.current_definition, .interpretation = stream_def.stored.declaration.interpretation, .partition = 1 };
    const outbox_part: p.StreamQueue.Partition = .{ .definition = g.current_definition, .interpretation = uninstalled(client, 960020), .partition = 0 };
    const pid = try admin.submit(.{ .spawn = .{} });

    const makeOrig = struct {
        fn build(cl: c.DirectTableClient, cap_id: u64, caller_pid: u64, meta: d.Definition, sp: p.StreamQueue.Partition, op_part: p.StreamQueue.Partition) x.records.Original {
            return .{
                .capture = op(cl, cap_id),
                .caller = caller_pid,
                .input = .{ .target = .{ .definition = g.current_definition, .interpretation = uninstalled(cl, 960070), .partition = 0 }, .operation = op(cl, cap_id + 1), .ordinal = 0 },
                .protocol = 1,
                .metadata = meta,
                .stream = sp,
                .outbox = op_part,
                .destination = uninstalled(cl, 960040),
                .policy = uninstalled(cl, 960060),
                .deadline_ms = 1000000,
                .parent = null,
                .limits = .{ .chunk_bytes = 65536, .bytes = 4 * 1024 * 1024, .chunks = 64, .followups = 0 },
            };
        }
    }.build;
    const retired_original = makeOrig(client, 961000, pid, metadata, stream_part_retired, outbox_part);
    const held_original = makeOrig(client, 962000, pid, metadata, stream_part_held, outbox_part);

    var store = Store.init(init.gpa, client);
    defer store.deinit();
    var holds = Holds.init(init.gpa, client);
    defer holds.deinit();
    var lc = Lifecycle.init(init.gpa, client);
    defer lc.deinit();
    var ret = Retirement.init(init.gpa, client);
    defer ret.deinit();

    // 1. Create retired_original, append 64 KiB [0, 1) via .append_staged, hold -> seal -> close_capture ([WITHHELD]) -> release hold -> retire!
    _ = arena.reset(.{ .retain_with_limit = 512 * 1024 });
    try runStore(&store, .{ .definition = g.current_definition, .original = retired_original, .stream = stream_def, .key = try Store.key(client.connection, @splat(79), op(client, 961100)), .namespace = 1, .base = 961100, .before = null, .work = .create_lifecycle, .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "") });
    var chunk_bytes: [65536]u8 = undefined;
    fillBytes(&chunk_bytes, 1);
    const closed_key_0 = try Store.key(client.connection, @splat(79), op(client, 961132));
    try runStore(&store, .{
        .definition = g.current_definition,
        .original = retired_original,
        .stream = stream_def,
        .key = closed_key_0,
        .namespace = 1,
        .base = 961132,
        .before = (try store.snapshot(retired_original)).?,
        .work = .{ .append_staged = .{ .prepared = .{ .capture = retired_original.capture, .append = op(client, 961136), .direction = .request, .ordinal = 0, .kind = 1, .offset = 0, .length = chunk_bytes.len, .digest = x.records.digest(&chunk_bytes), .attempt = null }, .staging = staging } },
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), &chunk_bytes),
    });
    const closed_path_0 = try ownedRecordPath(client, closed_key_0);
    const cut_0 = (try c.DirectStreamClient.apply(&arena, client, .{ .observe = stream_part_retired })).cut;
    const hold_0 = op(client, 961190);
    try runHolds(&holds, .{ .definition = g.current_definition, .original = retired_original, .key = try Store.key(client.connection, @splat(79), op(client, 961200)), .namespace = 1, .base = 961200, .work = .{ .acquire = .{ .token = hold_0, .holder = pid, .purpose = .caller, .from = 0, .cut = cut_0 } } });
    try runStore(&store, .{ .definition = g.current_definition, .original = retired_original, .stream = stream_def, .key = try Store.key(client.connection, @splat(79), op(client, 961232)), .namespace = 1, .base = 961232, .before = (try store.snapshot(retired_original)).?, .work = .{ .seal = .request }, .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "gc-req-1") });
    try runLifecycle(&lc, .{ .definition = g.current_definition, .original = retired_original, .key = try Store.key(client.connection, @splat(79), op(client, 961264)), .namespace = 1, .base = 961264, .work = .{ .close_capture = .{ .failure = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "{\"secret_ref\":\"vault://k\",\"value\":\"[WITHHELD]\"}"), .complete = true } } }, null);
    try runHolds(&holds, .{ .definition = g.current_definition, .original = retired_original, .key = try Store.key(client.connection, @splat(79), op(client, 961300)), .namespace = 1, .base = 961300, .work = .{ .release = .{ .token = hold_0, .holder = pid } } });
    try runRetirement(&ret, .{ .definition = g.current_definition, .original = retired_original, .key = try Store.key(client.connection, @splat(79), op(client, 961332)), .namespace = 1, .base = 961332, .limit = 16 });

    // 2. Create held_original, append TWO 64 KiB chunks [1, 2) and [2, 3) via .append_staged, hold & seal; keep held & unretired!
    _ = arena.reset(.{ .retain_with_limit = 512 * 1024 });
    try runStore(&store, .{ .definition = g.current_definition, .original = held_original, .stream = stream_def, .key = try Store.key(client.connection, @splat(79), op(client, 962100)), .namespace = 1, .base = 962100, .before = null, .work = .create_lifecycle, .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "") });
    fillBytes(&chunk_bytes, 3);
    const closed_key_1 = try Store.key(client.connection, @splat(79), op(client, 962132));
    try runStore(&store, .{
        .definition = g.current_definition,
        .original = held_original,
        .stream = stream_def,
        .key = closed_key_1,
        .namespace = 1,
        .base = 962132,
        .before = (try store.snapshot(held_original)).?,
        .work = .{ .append_staged = .{ .prepared = .{ .capture = held_original.capture, .append = op(client, 962136), .direction = .request, .ordinal = 0, .kind = 1, .offset = 0, .length = chunk_bytes.len, .digest = x.records.digest(&chunk_bytes), .attempt = null }, .staging = staging } },
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), &chunk_bytes),
    });
    const closed_path_1 = try ownedRecordPath(client, closed_key_1);
    fillBytes(&chunk_bytes, 4);
    try runStore(&store, .{
        .definition = g.current_definition,
        .original = held_original,
        .stream = stream_def,
        .key = try Store.key(client.connection, @splat(79), op(client, 962164)),
        .namespace = 1,
        .base = 962164,
        .before = (try store.snapshot(held_original)).?,
        .work = .{ .append_staged = .{ .prepared = .{ .capture = held_original.capture, .append = op(client, 962168), .direction = .request, .ordinal = 1, .kind = 1, .offset = 65536, .length = chunk_bytes.len, .digest = x.records.digest(&chunk_bytes), .attempt = null }, .staging = staging } },
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), &chunk_bytes),
    });
    const cut_held = (try c.DirectStreamClient.apply(&arena, client, .{ .observe = stream_part_held })).cut;
    try runHolds(&holds, .{ .definition = g.current_definition, .original = held_original, .key = try Store.key(client.connection, @splat(79), op(client, 962200)), .namespace = 1, .base = 962200, .work = .{ .acquire = .{ .token = op(client, 962199), .holder = pid, .purpose = .caller, .from = 0, .cut = cut_held } } });
    try runStore(&store, .{ .definition = g.current_definition, .original = held_original, .stream = stream_def, .key = try Store.key(client.connection, @splat(79), op(client, 962232)), .namespace = 1, .base = 962232, .before = (try store.snapshot(held_original)).?, .work = .{ .seal = .request }, .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "gc-req-2") });

    const held_snap = (try store.snapshot(held_original)).?;
    const held_reader_saved = try Reader.prepare(&store, held_snap, .request, 1, @splat(79), 962300);
    var held_reader = try Reader.init(init.gpa, client, held_reader_saved);
    defer held_reader.deinit();
    try held_reader.stage();
    for (0..8) |_| {
        if (try held_reader.open()) break;
    } else return error.CaptureWorkBudget;

    try saveJson(init, path, GcSaved{
        .retired_original = retired_original,
        .held_original = held_original,
        .closed_staging_keys = .{ closed_key_0, closed_key_1 },
        .closed_owned_paths = .{ closed_path_0.buf, closed_path_1.buf },
        .closed_owned_lens = .{ closed_path_0.len, closed_path_1.len },
        .held_reader = held_reader_saved,
    });
}

pub fn awaitExpiry(init: std.process.Init, client: c.DirectTableClient, path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const saved = try loadJson(GcSaved, init, path);
    defer saved.deinit();
    for (0..600) |_| {
        _ = arena.reset(.retain_capacity);
        const obs_ret = try c.DirectStreamClient.apply(&arena, client, .{ .observe = saved.value.retired_original.stream });
        const obs_held = try c.DirectStreamClient.apply(&arena, client, .{ .observe = saved.value.held_original.stream });
        if (obs_ret == .cut and obs_ret.cut.retained_from >= 1 and obs_held == .cut and obs_held.cut.retained_from >= 2) {
            // Allow background archive/checkpoint ticks (interval_ms = 5) to
            // advance each Stream partition's recovery checkpoint past expiry
            // before DataCollection cuts its snapshot.
            try std.Io.sleep(client.service.http.io, .fromMilliseconds(2500), .awake);
            std.debug.print("Exchange Stream expiry: retired retained_from={d}, held retained_from={d}.\n", .{ obs_ret.cut.retained_from, obs_held.cut.retained_from });
            return;
        }
        try std.Io.sleep(client.service.http.io, .fromMilliseconds(200), .awake);
    }
    return error.StreamExpiryTimeout;
}

pub fn physicalAfterGc(init: std.process.Init, root: []const u8, profile: []const u8) !void {
    const path = try std.fmt.allocPrint(init.arena.allocator(), "{s}.exchange-storage", .{profile});
    const saved = try loadJson(GcSaved, init, path);
    defer saved.deinit();
    const seg_path = try std.fmt.allocPrint(init.arena.allocator(), "{s}.segments", .{profile});
    const segments = try loadJson([][]const u8, init, seg_path);
    defer segments.deinit();
    var owner = try @import("transit_backend_local").Backend.open(init.gpa, init.io, std.Io.Dir.cwd(), root, .{});
    defer owner.deinit();
    for (saved.value.closed_owned_paths, saved.value.closed_owned_lens) |buf, len| {
        try t.expectEqual(null, try owner.objects.headObject(buf[0..len]));
    }
    var reclaimed_segments: usize = 0;
    var retained_segments: usize = 0;
    for (segments.value) |seg_key| {
        if (try owner.objects.headObject(seg_key) == null) {
            reclaimed_segments += 1;
        } else {
            retained_segments += 1;
        }
    }
    try t.expect(reclaimed_segments >= 1);
    try t.expect(retained_segments >= 2);
    std.debug.print("Exchange physical GC: closed 64 KiB SOR1 objects and {d} expired .tseg segments reclaimed ({d} held .tseg segments retained).\n", .{ reclaimed_segments, retained_segments });
}

pub fn verifyAfterGc(init: std.process.Init, client: c.DirectTableClient, path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const saved = try loadJson(GcSaved, init, path);
    defer saved.deinit();
    var store = Store.init(init.gpa, client);
    defer store.deinit();

    // Closed SOR1 tokens remain idempotently .complete via retained compact CPR1 after physical SOR1 sweep!
    for (saved.value.closed_staging_keys) |k| {
        try t.expectEqual(.complete, try store.step(k));
    }
    // Retired metadata and redacted not_dispatched failure survive Stream expiry and physical GC.
    const retired_st = (try store.stateSnapshot(saved.value.retired_original)).?.state;
    try t.expect(retired_st.model.retired and retired_st.cleaned_request == 1);
    const snap_ret = (try store.snapshot(saved.value.retired_original)).?;
    try t.expectError(error.ExchangeRetired, Reader.prepare(&store, snap_ret, .request, 1, @splat(79), 969000));
    const failure_bytes = (try Lifecycle.readFailure(&arena, client, saved.value.retired_original)).?;
    try t.expect(std.mem.indexOf(u8, failure_bytes, "[WITHHELD]") != null);

    // Expired retired Stream range cannot be freshly pinned.
    try t.expectError(error.Conflict, c.DirectStreamClient.apply(&arena, client, .{ .mutate = .{ .work = .{ .consume = .{
        .target = saved.value.retired_original.stream,
        .operation = op(client, 969100),
        .group = null,
        .from = 0,
        .until = 1,
        .timestamp = null,
    } } } }));

    // Held & unretired capture survives even though retained_from >= 3 passed [1, 3):
    // Verify via Descriptor.read pin directly AND via saved Reader!
    const held_desc_0 = try store.descriptor(saved.value.held_original, .request, 0, null);
    var desc_cursor = for (0..8) |_| {
        const res = try c.DirectStreamClient.apply(&arena, client, .{ .cursor = .{
            .target = saved.value.held_original.stream,
            .read = held_desc_0.read.handle(),
        } });
        if (res == .cursor) break res.cursor;
        try std.Io.sleep(client.service.http.io, .fromMilliseconds(50), .awake);
    } else return error.CaptureWorkBudget;
    _ = &desc_cursor;
    const desc_page = (try c.DirectStreamClient.apply(&arena, client, .{ .page = .{
        .cursor = desc_cursor,
        .limits = .{ .rows = 1, .encoded_bytes = 256 * 1024, .scanned_rows = 1 },
    } })).page;
    try t.expectEqual(@as(usize, 1), desc_page.rows.len);
    const desc_bytes = desc_page.rows[0].value.cells[1].value.atom.bytes;
    try held_desc_0.chunk.verify(desc_bytes);
    for (desc_bytes, 0..) |b, i| try t.expectEqual(@as(u8, @truncate(i * 67 + 3 * 31 + 13)), b);

    var held_reader = try Reader.init(init.gpa, client, saved.value.held_reader);
    defer held_reader.deinit();
    for (0..8) |_| {
        if (try held_reader.open()) break;
    } else return error.CaptureWorkBudget;
    for ([_]usize{ 3, 4 }, 0..) |seed_val, ord| {
        const page = try held_reader.next(init.gpa);
        defer init.gpa.free(page.bytes);
        try t.expect(page.member != null and page.bytes.len == 65536);
        if (ord == 1) try t.expect(page.complete);
        for (page.bytes, 0..) |b, i| try t.expectEqual(@as(u8, @truncate(i * 67 + seed_val * 31 + 13)), b);
    }
    for (0..8) |_| {
        if (try held_reader.close()) break;
    } else return error.CaptureWorkBudget;
    std.debug.print("Exchange lifecycle GC: retired prefix expired & swept while held capture survived intact.\n", .{});
}
