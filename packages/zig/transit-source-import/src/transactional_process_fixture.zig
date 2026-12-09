//! Separate-process 7-SIGKILL transactional SOURCE HTTP handoff fixture.
//! Upstream sealed HTTP capture lives in a live `transit server` (`courier = false`)
//! accessed exclusively via `transit_exchange_storage` (`Store`, `Holds` `.consumer`,
//! `Reader`, and `Retirement`); destination `DirectCatalog` and `Importer` run on
//! physical disk within the 7 MiB data and 2 MiB adapter memory budgets.
const std = @import("std");
const root = @import("transactional.zig");
const runtime = @import("fixture_runtime.zig");
const f = @import("catalog_fixture.zig");
const proof = @import("transactional/import_test.zig");
const x = root.storage;
const c = root.data.catalog;
const p = c.protocol;
const d = p.DataLifecycle;
const g = p.Growth;
const r = x.records;
const Store = x.Store;
const Lifecycle = x.Lifecycle;
const Holds = x.Holds;
const Retirement = x.Retirement;
const KV = c.DirectKVClient;
const Stream = c.DirectStreamClient;

const realm_id: u64 = 1;
const worker_principal: u64 = 101;
const registrar_principal: u64 = 26;

fn workerKey() !p.Ed25519.KeyPair {
    return p.Ed25519.KeyPair.generateDeterministic(@splat(47));
}

const ServerLink = struct {
    url: []const u8,
    root_seed_file: []const u8,
    registrar_seed_file: []const u8,
    table_file: []const u8,
};

const UpstreamState = struct {
    definition: g.Definition,
    url: []const u8,
    catalog: c.DirectCatalog.Configuration,
    role_101: u64,
    caller_hold: d.Operation,
    caller_pid: u64,
};

const Boundary = struct {
    directory: std.Io.Dir,
    selected: []const u8,
    fn hit(raw: *anyopaque, name: []const u8) !void {
        const self: *Boundary = @ptrCast(@alignCast(raw));
        if (!std.mem.eql(u8, self.selected, name)) return;
        try self.directory.writeFile(runtime.io(), .{ .sub_path = "boundary", .data = name });
        var buffer: [1]u8 = undefined;
        var input = std.Io.File.stdin().reader(runtime.io(), &buffer);
        _ = try input.interface.takeByte();
        return error.UnexpectedContinuation;
    }
};

const RootAdmin = struct {
    client: *c.client.Client,
    root_key: p.Ed25519.KeyPair,

    fn query(self: *@This(), kind: @FieldType(p.Authorization.Query, "kind")) !g.Response {
        return self.client.query(.{
            .realm = realm_id,
            .principal = 0,
            .kind = .{ .authorization = .{ .kind = kind } },
        }, self.root_key);
    }

    fn submit(self: *@This(), cmd: g.Command) !u64 {
        var last_err: anyerror = error.Rejected;
        for (0..8) |_| {
            const id_res = try self.query(.identity);
            const signed = try g.sign(.{
                .realm = realm_id,
                .principal = 0,
                .sequence = id_res.principal_sequence + 1,
                .command = cmd,
            }, self.root_key);
            const receipt = self.client.submit(signed) catch |err| {
                if (err == error.Rejected and self.client.last_rejection == .ConflictingRetry) {
                    last_err = err;
                    continue;
                }
                return err;
            };
            return receipt.position;
        }
        return last_err;
    }

    fn change(self: *@This(), action: p.Authorization.Action) !?u64 {
        const rev = (try self.query(.identity)).body.authorization.revision;
        const id = try self.submit(.{ .authorization = .{ .begin = .{ .expected_revision = rev, .action = action } } });
        for (0..256) |_| {
            const found = (try self.query(.{ .change = id })).body.authorization.body.change;
            switch (found.status) {
                .preparing => _ = try self.submit(.{ .authorization = .{ .advance = id } }),
                .ready => _ = try self.submit(.{ .authorization = .{ .publish = id } }),
                .published => return found.created_id,
                .abandoned => return error.UnexpectedAbandonedChange,
            }
        }
        return error.AuthorizationStepBudget;
    }
};

fn op(client: c.DirectTableClient, id: u64) d.Operation {
    return .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = id };
}

fn obj(client: c.DirectTableClient, id: u64) d.Object {
    return .{ .scope = client.connection.scope, .branch = 1, .object = id };
}

fn runStoreStep(store: *Store, req: Store.Request) !void {
    const k = try store.stage(req);
    for (0..128) |_| {
        switch (try store.step(k)) {
            .pending => {},
            .complete => return,
            .aborted => return error.ExchangePublicationAborted,
        }
    }
    return error.CaptureWorkBudget;
}

fn runHoldStep(holds: *Holds, req: Holds.Request) !void {
    const k = try holds.stage(req);
    for (0..64) |_| {
        switch (try holds.step(k)) {
            .pending => {},
            .complete => return,
            .aborted => return error.ExchangePublicationAborted,
        }
    }
    return error.CaptureWorkBudget;
}

fn bootstrapUpstream(init: std.process.Init, directory: std.Io.Dir) !void {
    const raw_link = try directory.readFileAlloc(init.io, "server.json", init.arena.allocator(), .limited(16384));
    const link = (try std.json.parseFromSlice(ServerLink, init.arena.allocator(), raw_link, .{})).value;
    const root_key = try c.client.readKey(init.gpa, init.io, link.root_seed_file);
    const reg_key = try c.client.readKey(init.gpa, init.io, link.registrar_seed_file);
    const w_key = try workerKey();

    var wire = c.client.Client.init(init.gpa, init.io, link.url);
    defer wire.deinit();
    wire.timeout_ms = 10000;
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };

    _ = try admin.submit(.{ .create_principal = .{
        .subject = registrar_principal,
        .public_key = reg_key.public_key.toBytes(),
        .permissions = p.permission(.inspect),
    } });
    const audience_pid = try admin.submit(.{ .spawn = .{} });
    const lifetime_res = try admin.submit(.{ .create_resource = .{ .writer = audience_pid } });
    const scope: d.Scope = .{ .realm = realm_id, .resource = lifetime_res, .catalog = 1 };
    const tables = c.TableAuthority;

    const role_101 = (try admin.change(.{ .create_role = .{ .name = try .init("tx_source_worker"), .login = true } })).?;
    _ = try admin.change(.{ .bind_credential = .{ .principal = worker_principal, .role = role_101, .public_key = w_key.public_key.toBytes() } });
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .realm, .id = 0 }, .grantee = role_101, .privileges = p.permission(.inspect) | p.permission(.send) } });

    const db_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.database) } })).?;
    const schema_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.schema) } })).?;
    const table_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.table) } })).?;
    const stream_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.stream) } })).?;
    const queue_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.queue) } })).?;
    const kv_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.kv) } })).?;
    const conn_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.connection) } })).?;
    const src_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.source) } })).?;
    const sink_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.sink) } })).?;

    const db_obj = (try admin.change(.{ .register_object = .{ .domain = db_domain, .owner = role_101, .binding = try tables.binding(scope, .database, 0) } })).?;
    const schema_obj = (try admin.change(.{ .register_object = .{ .domain = schema_domain, .owner = role_101, .schema = tables.reference(db_obj), .binding = try tables.binding(scope, .schema, 1) } })).?;

    const cat: c.DirectCatalog.Configuration = .{
        .scope = scope,
        .branch = 1,
        .partition = 1,
        .audience = audience_pid,
        .authority = .{
            .database_domain = db_domain,
            .schema_domain = schema_domain,
            .table_domain = table_domain,
            .stream_domain = stream_domain,
            .queue_domain = queue_domain,
            .kv_domain = kv_domain,
            .connection_domain = conn_domain,
            .source_domain = src_domain,
            .sink_domain = sink_domain,
            .database = db_obj,
            .initial_schema = 1,
            .initial_schema_authority = schema_obj,
        },
        .database_name = try .init("transit"),
        .initial_schema_name = try .init("public"),
    };
    const table_cfg = .{
        .catalog = cat,
        .registrar = .{ .principal = registrar_principal, .seed_file = link.registrar_seed_file, .role = @as(?u64, null) },
    };
    const table_bytes = try p.Json.valueAlloc(init.arena.allocator(), table_cfg);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = link.table_file, .data = table_bytes });
    const up: UpstreamState = .{
        .definition = g.current_definition,
        .url = link.url,
        .catalog = cat,
        .role_101 = role_101,
        .caller_hold = .{ .scope = scope, .principal = worker_principal, .operation = 0 },
        .caller_pid = audience_pid,
    };
    try directory.writeFile(init.io, .{
        .sub_path = "upstream.json",
        .data = try p.Json.valueAlloc(init.arena.allocator(), up),
    });
}

fn prepareSealedFourMiB(
    init: std.process.Init,
    directory: std.Io.Dir,
    dest_source: p.Source.Definition,
) !root.Saved {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    var chunk_arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer chunk_arena.deinit();
    const up_raw = try directory.readFileAlloc(init.io, "upstream.json", arena.allocator(), .limited(32768));
    var up = (try p.Json.parseFromSlice(UpstreamState, arena.allocator(), up_raw)).value;

    var wire = c.client.Client.init(init.gpa, init.io, up.url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var epoch: ?u64 = null;
    const client: c.DirectTableClient = .{
        .allocator = init.gpa,
        .authority = &wire,
        .service = &wire,
        .connection = .{
            .scope = up.catalog.scope,
            .branch = up.catalog.branch,
            .audience = up.catalog.audience,
            .principal = worker_principal,
            .role = null,
        },
        .key = try workerKey(),
        .observed_epoch = &epoch,
    };
    (try client.call(.initialize)).deinit();

    // Provision upstream metadata KV, staging KV, and chunk Stream.
    const createKV = struct {
        fn run(cl: c.DirectTableClient, ar: *std.heap.ArenaAllocator, role: u64, oid: u64, name: []const u8) !d.Definition {
            const decl = try KV.prepareDeclaration(ar.allocator(), .{
                .binding = .{
                    .definition = g.current_definition,
                    .identity = op(cl, oid + 1),
                    .target = obj(cl, oid),
                    .action = .create,
                    .expected_definition = null,
                    .expected_data = null,
                    .intent = undefined,
                },
                .namespace = 1,
                .name = try .init(name),
                .action = .{ .create = .{ .owner = role, .spec = Store.spec } },
            });
            _ = try KV.apply(ar, cl, .{ .declaration = .{ .declaration = decl, .command = .admit, .steps = 1 } });
            for (0..8) |_| {
                const exec = try KV.apply(ar, cl, .{ .declaration = .{ .declaration = decl, .command = .execute, .steps = 64 } });
                if (exec.declaration.operation == .committed) break;
            } else return error.CaptureWorkBudget;
            return (try KV.apply(ar, cl, .{ .observe = decl.binding.target })).definition.interpretation.interpretation;
        }
    }.run;
    const metadata = try createKV(client, &arena, up.role_101, 1000, "src_tx_meta");
    const staging = try createKV(client, &arena, up.role_101, 1010, "src_tx_stage");

    const stream_intent: c.DirectLog.Intent = .{
        .kind = .stream,
        .namespace = 1,
        .name = try .init("src_tx_chunks"),
        .action = .{ .create = .{
            .owner = up.role_101,
            .schema = Store.schema(1020),
            .configuration = .{
                .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 },
                .retention = .{ .max_age_ms = null },
                .policy = .{ .stream = .{ .compact_key_column = null, .timestamp_column = null } },
            },
            .limits = .{
                .append_rows = 1,
                .append_bytes = 256 * 1024,
                .claim_rows = 1,
                .read_rows = 32,
                .read_bytes = 256 * 1024,
                .active_leases = 32,
                .waiters = 32,
                .timer_steps = 32,
            },
        } },
    };
    const stream_req: c.DirectLog.Request = .{
        .intent = stream_intent,
        .binding = .{
            .definition = g.current_definition,
            .identity = op(client, 1021),
            .target = obj(client, 1020),
            .action = .create,
            .expected_definition = null,
            .expected_data = null,
            .intent = try stream_intent.digest(init.gpa),
        },
    };
    _ = try c.DirectLogClient.apply(&arena, client, .{ .admit = stream_req });
    const stream_def = blk: {
        for (0..8) |_| {
            const op_res = (try c.DirectLogClient.apply(&arena, client, .{ .operation = .{
                .binding = stream_req.binding,
                .command = .execute,
                .steps = 64,
            } })).operation.operation;
            if (op_res.phase == .complete) break :blk op_res.resulting.?;
        }
        return error.CaptureWorkBudget;
    };
    const stream_part: p.StreamQueue.Partition = .{
        .definition = g.current_definition,
        .interpretation = stream_def.stored.declaration.interpretation,
        .partition = 0,
    };
    const q_intent: c.DirectLog.Intent = .{
        .kind = .queue,
        .namespace = 1,
        .name = try .init("src_tx_outbox"),
        .action = .{ .create = .{
            .owner = up.role_101,
            .schema = Store.schema(1030),
            .configuration = .{
                .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 },
                .retention = .{ .max_age_ms = null },
                .policy = .{ .queue = .{
                    .ordering = .unordered,
                    .key_column = null,
                    .lease_ms = 60000,
                    .maximum_lease_ms = 300000,
                    .maximum_attempts = 4,
                    .backoff = .{ .initial_ms = 10, .maximum_ms = 100, .multiplier = 2 },
                    .dead_letter = null,
                } },
            },
            .limits = .{
                .append_rows = 8,
                .append_bytes = 65536,
                .claim_rows = 4,
                .read_rows = 8,
                .read_bytes = 65536,
                .active_leases = 8,
                .waiters = 8,
                .timer_steps = 8,
            },
        } },
    };
    const q_req: c.DirectLog.Request = .{
        .intent = q_intent,
        .binding = .{
            .definition = g.current_definition,
            .identity = op(client, 1031),
            .target = obj(client, 1030),
            .action = .create,
            .expected_definition = null,
            .expected_data = null,
            .intent = try q_intent.digest(init.gpa),
        },
    };
    _ = try c.DirectLogClient.apply(&arena, client, .{ .admit = q_req });
    const q_def = blk: {
        for (0..8) |_| {
            const op_res = (try c.DirectLogClient.apply(&arena, client, .{ .operation = .{
                .binding = q_req.binding,
                .command = .execute,
                .steps = 64,
            } })).operation.operation;
            if (op_res.phase == .complete) break :blk op_res.resulting.?;
        }
        return error.CaptureWorkBudget;
    };
    const q_part: p.StreamQueue.Partition = .{
        .definition = g.current_definition,
        .interpretation = q_def.stored.declaration.interpretation,
        .partition = 0,
    };
    const dummy_inbox: p.StreamQueue.Partition = .{
        .definition = g.current_definition,
        .interpretation = .{ .object = obj(client, 1035), .revision = 1, .digest = @splat(16) },
        .partition = 0,
    };

    const original: r.Original = .{
        .capture = op(client, 2000),
        .caller = up.caller_pid,
        .input = .{ .target = dummy_inbox, .operation = op(client, 1999), .ordinal = 0 },
        .protocol = root.http.protocol_format,
        .metadata = metadata,
        .stream = stream_part,
        .outbox = q_part,
        .destination = .{ .object = obj(client, 1040), .revision = 1, .digest = @splat(14) },
        .policy = .{ .object = obj(client, 1050), .revision = 1, .digest = @splat(15) },
        .deadline_ms = 900_000_000_000_000,
        .parent = null,
        .limits = .{
            .chunk_bytes = 64 * 1024,
            .bytes = 8 * 1024 * 1024,
            .chunks = 65536,
            .followups = 1,
        },
    };

    const acc: [32]u8 = @splat(51);
    var store = Store.init(init.gpa, client);
    defer store.deinit();
    var holds = Holds.init(init.gpa, client);
    defer holds.deinit();
    var lc = Lifecycle.init(init.gpa, client);
    defer lc.deinit();

    var cur_base: u64 = 10000;
    try runStoreStep(&store, .{
        .definition = g.current_definition,
        .original = original,
        .stream = stream_def,
        .key = try Store.key(client.connection, acc, op(client, cur_base)),
        .namespace = 1,
        .base = cur_base,
        .before = null,
        .work = .create_lifecycle,
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), ""),
    });
    cur_base += 32;

    const req_parts = [_]struct { kind: root.http.Kind, bytes: []const u8 }{
        .{ .kind = .request_template, .bytes = "{}" },
        .{ .kind = .request_head, .bytes = "GET /feed HTTP/1.1\r\nContent-Length: 0\r\n\r\n" },
        .{ .kind = .request_body, .bytes = "" },
    };
    var req_off: u64 = 0;
    for (req_parts, 0..) |part, ord| {
        const snap = (try store.snapshot(original)).?;
        try runStoreStep(&store, .{
            .definition = g.current_definition,
            .original = original,
            .stream = stream_def,
            .key = try Store.key(client.connection, acc, op(client, cur_base)),
            .namespace = 1,
            .base = cur_base,
            .before = snap,
            .work = .{ .append_staged = .{
                .prepared = .{
                    .capture = original.capture,
                    .append = op(client, cur_base + 4),
                    .direction = .request,
                    .ordinal = ord,
                    .kind = @backingInt(part.kind),
                    .offset = req_off,
                    .length = @intCast(part.bytes.len),
                    .digest = r.digest(part.bytes),
                    .attempt = null,
                },
                .staging = staging,
            } },
            .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), part.bytes),
        });
        req_off += part.bytes.len;
        cur_base += 32;
    }

    const first_req = try store.descriptor(original, .request, 0, null);
    const req_cut = (try Stream.apply(&arena, client, .{ .observe = stream_part })).cut;
    const caller_hold_token = op(client, cur_base + 31);
    try runHoldStep(&holds, .{
        .definition = g.current_definition,
        .original = original,
        .key = try Store.key(client.connection, acc, op(client, cur_base)),
        .namespace = 1,
        .base = cur_base,
        .work = .{ .acquire = .{
            .token = caller_hold_token,
            .holder = up.caller_pid,
            .purpose = .caller,
            .from = first_req.read.request.from,
            .cut = req_cut,
        } },
    });
    cur_base += 32;

    try runStoreStep(&store, .{
        .definition = g.current_definition,
        .original = original,
        .stream = stream_def,
        .key = try Store.key(client.connection, acc, op(client, cur_base)),
        .namespace = 1,
        .base = cur_base,
        .before = (try store.snapshot(original)).?,
        .work = .{ .seal = .request },
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "req-witness"),
    });
    cur_base += 32;

    // Grant worker_principal execute+effect on audience_pid and own audience_pid so Lifecycle .admit/.attempt/.outcome run natively!
    const raw_link = try directory.readFileAlloc(init.io, "server.json", arena.allocator(), .limited(16384));
    const link = (try std.json.parseFromSlice(ServerLink, arena.allocator(), raw_link, .{})).value;
    var admin: RootAdmin = .{ .client = &wire, .root_key = try c.client.readKey(init.gpa, init.io, link.root_seed_file) };
    _ = try admin.change(.{ .grant = .{
        .object = .{ .kind = .process, .id = up.caller_pid },
        .grantee = up.role_101,
        .privileges = p.permission(.execute) | p.permission(.effect) | p.permission(.inspect) | p.permission(.admin),
    } });
    _ = try admin.submit(.{ .own = .{ .pid = up.caller_pid, .expected_generation = 0, .worker = worker_principal } });

    // Enqueue 1 committed transaction row into q_part so Admission.prepare authenticates!
    const tx_client: c.DirectTransactionClient = .{ .catalog = client };
    const tx_key = try Store.key(client.connection, acc, op(client, cur_base));
    const exec_cond: p.Transaction.Execution = .{
        .realm = realm_id,
        .pid = up.caller_pid,
        .principal = worker_principal,
        .generation = 1,
        .code = 1,
        .workload = null,
        .input = null,
    };
    var targets = [1]p.Transaction.Target{.{ .object = q_part.interpretation.object, .kind = .queue, .partition = 0 }};
    _ = try tx_client.begin(.{
        .key = tx_key,
        .fingerprint = @splat(61),
        .operation = op(client, cur_base),
        .namespace = 1,
        .mode = .serializable,
        .selection = .{ .explicit_objects = &targets },
        .limits = c.DirectTransaction.default_limits,
        .deadline = null,
        .execution = exec_cond,
        .budget = .{},
    });
    _ = try tx_client.acquire(tx_key);
    const st1 = try tx_client.inspect(tx_key);
    const cells = [_]c.fuze.Types.Values.Cell{
        .{ .value = .{ .atom = .{ .bytes = "m" } } },
        .{ .value = .{ .atom = .{ .bytes = "p" } } },
    };
    const bbuf = try arena.allocator().alloc(u8, 4096);
    const batch = try c.storage.LogBatch.encode(Store.schema(1030), op(client, cur_base + 1), .queue, &.{.{ .cells = &cells, .visible_ms = 0 }}, bbuf);
    const stg = try tx_client.stageLog(tx_key, st1.revision, 1, .{ .append = .{
        .target = q_part,
        .operation = op(client, cur_base + 1),
        .kind = .queue,
        .producer = null,
        .rows = 1,
        .payload = c.storage.LogBatch.content(batch),
    } }, try c.DirectTableProtocol.Binary.encode(arena.allocator(), batch));
    _ = try tx_client.executeLog(tx_key, stg);
    for (0..32) |_| {
        const settled = try tx_client.settle(tx_key, op(client, cur_base + 2), .commit, 32);
        if (settled.cleanup_complete) {
            if (settled.observation != .decided or settled.observation.decided.outcome != .committed)
                return error.TransactionAborted;
            break;
        }
    } else return error.CaptureWorkBudget;
    cur_base += 32;

    const claim_res = (try c.DirectQueueClient.apply(&arena, client, .{ .mutate = .{ .work = .{ .claim = .{
        .target = q_part,
        .operation = op(client, cur_base),
        .maximum = 1,
        .lease_ms = 60000,
        .predicate = null,
    } } } })).operation.?.claim;
    const q_cursor: p.QueueRead.Cursor = .{ .receipt = claim_res, .next = 0 };
    const q_page = (try c.DirectQueueClient.apply(&arena, client, .{ .page = .{ .cursor = q_cursor, .limits = .{ .rows = 1, .encoded_bytes = 16384 } } })).page;
    cur_base += 32;

    const id_seq = (try wire.query(.{
        .realm = realm_id,
        .principal = worker_principal,
        .kind = .{ .authorization = .{ .kind = .identity } },
    }, client.key)).principal_sequence;
    const req_snap = (try store.snapshot(original)).?;
    const saved_adm = try x.Admission.prepare(client.connection, q_part, up.caller_pid, q_page, 0, 1, id_seq + 1, client.key);
    const adm_bytes = try saved_adm.encode(arena.allocator());
    const pend: r.Pending = .{
        .capture = original.capture,
        .request = req_snap.head.request_seal.?,
        .source = saved_adm.source(),
        .commitment = try saved_adm.source().commitment(),
        .saved = .{ .bytes = adm_bytes.len, .sha256 = r.digest(adm_bytes) },
    };
    var item_cur = q_page.cursor;
    item_cur.next = 0;
    const runLc = struct {
        fn run(l: *Lifecycle, w: *c.client.Client, kp: p.Ed25519.KeyPair, rq: Lifecycle.Request) !void {
            const k = try l.stage(rq);
            for (0..64) |_| {
                const next_seq = (try w.query(.{
                    .realm = realm_id,
                    .principal = worker_principal,
                    .kind = .{ .authorization = .{ .kind = .identity } },
                }, kp)).principal_sequence + 1;
                switch (try l.stepWithAuth(k, .{ .generation = 1, .sequence = next_seq })) {
                    .pending => {},
                    .complete => return,
                    .aborted => return error.ExchangePublicationAborted,
                }
            }
            return error.CaptureWorkBudget;
        }
    }.run;
    try runLc(&lc, &wire, client.key, .{
        .definition = g.current_definition,
        .original = original,
        .key = try Store.key(client.connection, acc, op(client, cur_base)),
        .namespace = 1,
        .base = cur_base,
        .work = .{ .admit = .{
            .pending = pend,
            .admission = try c.DirectTableProtocol.Binary.encode(arena.allocator(), adm_bytes),
            .cursor = item_cur,
            .claim = claim_res,
            .lease = q_page.rows[0].lease.original,
            .settle_ack = true,
            .release_claim_read = true,
        } },
    });
    cur_base += 32;

    const adm_state = (try store.stateSnapshot(original)).?.state.model.admitted.?;
    const seq2 = (try wire.query(.{
        .realm = realm_id,
        .principal = worker_principal,
        .kind = .{ .authorization = .{ .kind = .identity } },
    }, client.key)).principal_sequence + 1;
    const signed_disp = try g.sign(.{
        .realm = realm_id,
        .principal = worker_principal,
        .sequence = seq2,
        .command = .{ .dispatch = .{
            .pid = up.caller_pid,
            .effect = adm_state.effect,
            .reconcile_before_ms = 900_000_000_000_000,
            .max_observations = 1,
        } },
    }, client.key);
    _ = try wire.submit(signed_disp);
    try runLc(&lc, &wire, client.key, .{
        .definition = g.current_definition,
        .original = original,
        .key = try Store.key(client.connection, acc, op(client, cur_base)),
        .namespace = 1,
        .base = cur_base,
        .work = .{ .attempt = .{
            .effect = adm_state.effect,
            .generation = 1,
        } },
    });
    cur_base += 32;

    const att = (try store.stateSnapshot(original)).?.state.model.attempt.?;
    const body_total: usize = 4 * 1024 * 1024;
    var resp_ord: u64 = 0;
    var resp_off: u64 = 0;
    const appendResp = struct {
        fn add(
            st: *Store,
            ar: *std.heap.ArenaAllocator,
            cl: c.DirectTableClient,
            ac: [32]u8,
            or_val: r.Original,
            sd: c.DirectLog.Definition,
            sg: d.Definition,
            at: r.Attempt,
            cb: *u64,
            ro: *u64,
            rf: *u64,
            k: root.http.Kind,
            b: []const u8,
        ) !void {
            const sn = (try st.snapshot(or_val)).?;
            try runStoreStep(st, .{
                .definition = g.current_definition,
                .original = or_val,
                .stream = sd,
                .key = try Store.key(cl.connection, ac, op(cl, cb.*)),
                .namespace = 1,
                .base = cb.*,
                .before = sn,
                .work = .{ .append_staged = .{
                    .prepared = .{
                        .capture = or_val.capture,
                        .append = op(cl, cb.* + 4),
                        .direction = .response,
                        .ordinal = ro.*,
                        .kind = @backingInt(k),
                        .offset = rf.*,
                        .length = @intCast(b.len),
                        .digest = r.digest(b),
                        .attempt = at,
                    },
                    .staging = sg,
                } },
                .bytes = try c.DirectTableProtocol.Binary.encode(ar.allocator(), b),
            });
            ro.* += 1;
            rf.* += b.len;
            cb.* += 32;
        }
    }.add;

    try appendResp(&store, &arena, client, acc, original, stream_def, staging, att, &cur_base, &resp_ord, &resp_off, .response_head, "HTTP/1.1 200 OK\r\nContent-Length: 4194304\r\n\r\n");

    // 64 x 64 KiB chunks = 4 MiB body in transit_exchange_storage Stream/KV.
    var chunk_buf: [65536]u8 = undefined;
    var written: usize = 0;
    while (written < body_total) {
        _ = chunk_arena.reset(.retain_capacity);
        const count = @min(chunk_buf.len, body_total - written);
        for (chunk_buf[0..count], 0..) |*byte, idx| {
            byte.* = @truncate((written + idx) *% 73 +% 19);
        }
        try appendResp(&store, &chunk_arena, client, acc, original, stream_def, staging, att, &cur_base, &resp_ord, &resp_off, .response_body, chunk_buf[0..count]);
        written += count;
    }

    const timing_val = try root.http.codec.encode(root.http.http.Timing{ .started_ms = 100, .elapsed_ns = 100 });
    try appendResp(&store, &arena, client, acc, original, stream_def, staging, att, &cur_base, &resp_ord, &resp_off, .timing, timing_val.slice());
    const om_val = try root.http.codec.encode(root.http.http.Omission{ .request_secrets = 0, .response_headers = 0 });
    try appendResp(&store, &arena, client, acc, original, stream_def, staging, att, &cur_base, &resp_ord, &resp_off, .omission, om_val.slice());
    const comp_val = try root.http.codec.encode(root.http.http.Completion{
        .status = 200,
        .heads = 1,
        .request_bytes = 0,
        .response_bytes = body_total,
        .framing = .length,
    });
    try appendResp(&store, &arena, client, acc, original, stream_def, staging, att, &cur_base, &resp_ord, &resp_off, .completion, comp_val.slice());

    try runStoreStep(&store, .{
        .definition = g.current_definition,
        .original = original,
        .stream = stream_def,
        .key = try Store.key(client.connection, acc, op(client, cur_base)),
        .namespace = 1,
        .base = cur_base,
        .before = (try store.snapshot(original)).?,
        .work = .{ .seal = .response },
        .bytes = try c.DirectTableProtocol.Binary.encode(arena.allocator(), "resp-witness"),
    });
    cur_base += 32;

    const seq3 = (try wire.query(.{
        .realm = realm_id,
        .principal = worker_principal,
        .kind = .{ .authorization = .{ .kind = .identity } },
    }, client.key)).principal_sequence + 1;
    const obs_signed = try g.sign(.{
        .realm = realm_id,
        .principal = worker_principal,
        .sequence = seq3,
        .command = .{ .observe = .{
            .pid = up.caller_pid,
            .effect = att.effect,
            .attempt = att.attempt,
            .result = try p.Value.init("ok"),
        } },
    }, client.key);
    _ = try wire.submit(obs_signed);
    try runLc(&lc, &wire, client.key, .{
        .definition = g.current_definition,
        .original = original,
        .key = try Store.key(client.connection, acc, op(client, cur_base)),
        .namespace = 1,
        .base = cur_base,
        .work = .{ .outcome = .{
            .effect = att.effect,
            .generation = 1,
            .failure = null,
            .complete = true,
        } },
    });

    const final_snap = (try store.snapshot(original)).?;
    const final_cut = (try Stream.apply(&arena, client, .{ .observe = stream_part })).cut;
    up.caller_hold = caller_hold_token;
    try directory.writeFile(init.io, .{
        .sub_path = "upstream.json",
        .data = try p.Json.valueAlloc(arena.allocator(), up),
    });

    const dest_key: c.DirectClientToken.Key = .{
        .definition = g.current_definition,
        .connection = .{ .scope = f.scope, .branch = 1, .audience = 3, .principal = 1, .role = null },
        .account = @splat(96),
        .token = @splat(31),
    };
    var candidate = dest_key;
    candidate.token = @splat(32);
    var publication = dest_key;
    publication.token = @splat(33);
    const dest_op: d.Operation = .{ .scope = f.scope, .principal = 1, .operation = 90000 };
    var poll = dest_op;
    poll.operation += 1;
    var begin = dest_op;
    begin.operation += 2;
    var append = dest_op;
    append.operation += 3;
    var settlement = dest_op;
    settlement.operation += 4;

    return .{
        .definition = g.current_definition,
        .key = dest_key,
        .namespace = 1,
        .operation = dest_op,
        .source = dest_source,
        .poll = .{
            .definition = g.current_definition,
            .source = dest_source.interpretation,
            .operation = poll,
            .capture_id = @splat(1),
            .sequence = 1,
            .control_epoch = 1,
            .due_ms = 100,
            .state = .captured,
        },
        .attempt = .{ .scope = f.scope, .principal = worker_principal, .operation = att.attempt },
        .verifier = dest_source.interpretation,
        .observed_at_ms = 100,
        .origin = .{
            .original = original,
            .request_seal = final_snap.head.request_seal.?,
            .response_seal = final_snap.head.response_seal.?,
            .http_status = 200,
            .token = op(client, 500000),
            .holder = 700,
            .from = first_req.read.request.from,
            .cut = final_cut,
            .hold_base = 500100,
            .read_base = 501000,
        },
        .candidate = .{
            .key = candidate,
            .budget = .{ .bytes = 32 * 1024 * 1024 },
            .limits = .{ .work_bytes = 128 * 1024 * 1024, .work_pages = 100000 },
        },
        .publication = .{
            .key = publication,
            .begin = begin,
            .append = append,
            .settlement = settlement,
            .limits = .{
                .resident_bytes = 8 * 1024 * 1024,
                .workspace_bytes = 16 * 1024 * 1024,
                .participants = 1,
                .statements = 1,
                .savepoints = 1,
            },
            .budget = .{ .bytes = 16 * 1024 * 1024 },
        },
        .budget = .{ .bytes = 256 * 1024 },
        .work = .{ .bytes = 128 * 1024 * 1024, .parts = 1000000 },
    };
}

pub fn main(init: std.process.Init) !void {
    runtime.supplied = .{ .allocator = init.gpa, .io = init.io };
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    if (args.len != 4) return error.InvalidArgument;
    const directory = try std.Io.Dir.cwd().openDir(init.io, args[1], .{});
    defer directory.close(init.io);

    if (std.mem.eql(u8, args[2], "bootstrap")) {
        return bootstrapUpstream(init, directory);
    }

    var boundary: Boundary = .{ .directory = directory, .selected = args[3] };
    runtime.boundary = .{ .context = &boundary, .run = Boundary.hit };
    defer runtime.boundary = null;

    var data_memory: c.fuze.MemoryBudget = .{ .parent = init.gpa, .limit = 7 * 1024 * 1024 };
    const data_allocator = data_memory.allocator();
    var wal = try c.storage.LocalWal.LocalWal.openDiskWithOptions(data_allocator, init.io, directory, "catalog-wal", .{});
    defer wal.deinit();
    var objects = try c.storage.LocalSegmentStore.LocalSegmentStore.openDiskAt(data_allocator, init.io, directory, "objects");
    defer objects.deinit();
    var catalog = try f.ownerWith(data_allocator, &wal, &objects);
    defer catalog.deinit();
    var access: f.Access = .{ .exclusive = true };

    if (std.mem.eql(u8, args[2], "prepare")) {
        try catalog.initialize(access.policy());
        const source = try f.captureSetup(&catalog, &access);
        const input = try prepareSealedFourMiB(init, directory, source);
        try directory.writeFile(init.io, .{ .sub_path = "input.json", .data = try input.encode(allocator) });
        return;
    }

    const up_raw = try directory.readFileAlloc(init.io, "upstream.json", allocator, .limited(32768));
    const up = (try p.Json.parseFromSlice(UpstreamState, allocator, up_raw)).value;
    var wire = c.client.Client.init(init.gpa, init.io, up.url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var epoch: ?u64 = null;
    const up_client: c.DirectTableClient = .{
        .allocator = init.gpa,
        .authority = &wire,
        .service = &wire,
        .connection = .{
            .scope = up.catalog.scope,
            .branch = up.catalog.branch,
            .audience = up.catalog.audience,
            .principal = worker_principal,
            .role = null,
        },
        .key = try workerKey(),
        .observed_epoch = &epoch,
    };

    const encoded = try directory.readFileAlloc(init.io, "input.json", allocator, .limited(root.Saved.max_bytes));
    const parsed = try root.Saved.load(allocator, encoded);
    const input = parsed.value;

    var origin: root.Origin = .{
        .allocator = init.gpa,
        .client = up_client,
        .policy = access.policy(),
        .expected = input,
        .boundary = .{ .context = &boundary, .run = Boundary.hit },
    };
    var admission: c.DirectSourceCapture.Admission = .{};
    var importer: root.Importer(root.Origin) = undefined;
    try importer.init(init.gpa, input, &origin, .{ .catalog = &catalog, .policy = access.policy() }, &admission);
    defer importer.deinit();

    for (0..4096) |_| {
        const state = try importer.step();
        if (try catalog.store.clientTokenState(input.candidate.key)) |candidate| {
            const capture = candidate.capture.?;
            if (capture.phase == .uploading and capture.ready_bytes != 0) try runtime.hit("readiness");
        }
        if (state.phase == .sealed) try runtime.hit("seal");
        if (state.phase == .settled and state.outcome != null) try runtime.hit("decision");
        if (state.phase == .released) {
            if (!std.mem.eql(u8, args[3], "finish")) return error.MissingProcessBoundary;
            origin.denied = true;
            try proof.readPublished(&catalog, &access, input, state);
            origin.denied = false;

            var hold_arena: std.heap.ArenaAllocator = .init(init.gpa);
            defer hold_arena.deinit();
            var store = Store.init(init.gpa, up_client);
            defer store.deinit();
            const up_state = (try store.stateSnapshot(input.origin.original)).?.state.model;
            const consumer_hold = (try Holds.readHold(&hold_arena, up_client, input.origin.original, input.origin.token)) orelse return error.MissingConsumerHold;
            const caller_hold = (try Holds.readHold(&hold_arena, up_client, input.origin.original, up.caller_hold)) orelse return error.MissingCallerHold;
            if (consumer_hold.value.hold.phase != .released or caller_hold.value.hold.phase != .held or up_state.holds != 1)
                return error.TestUnexpectedResult;
            if (state.evidence.?.body.bytes != 4 * 1024 * 1024) return error.TestUnexpectedResult;

            // Prove upstream Retirement still refuses while .caller hold is .held,
            // and succeeds once .caller hold is explicitly released!
            const acc: [32]u8 = @splat(51);
            var blocked_ret = Retirement.init(init.gpa, up_client);
            defer blocked_ret.deinit();
            const blocked_key = try blocked_ret.stage(.{
                .definition = g.current_definition,
                .original = input.origin.original,
                .key = try Store.key(up_client.connection, acc, op(up_client, 900000)),
                .namespace = 1,
                .base = 900000,
                .limit = 32,
            });
            try std.testing.expectError(error.ExchangeDependency, blocked_ret.step(blocked_key));

            var holds = Holds.init(init.gpa, up_client);
            defer holds.deinit();
            try runHoldStep(&holds, .{
                .definition = g.current_definition,
                .original = input.origin.original,
                .key = try Store.key(up_client.connection, acc, op(up_client, 900100)),
                .namespace = 1,
                .base = 900100,
                .work = .{ .release = .{
                    .token = up.caller_hold,
                    .holder = up.caller_pid,
                } },
            });
            for (0..128) |_| {
                if ((try blocked_ret.step(blocked_key)) == .complete) break;
            } else return error.CaptureWorkBudget;
            const retired_model = (try store.stateSnapshot(input.origin.original)).?.state.model;
            if (!retired_model.retired) return error.TestUnexpectedResult;

            const report = .{
                .definition = g.current_definition,
                .phase = state.phase,
                .evidence = state.evidence.?,
                .outcome = state.outcome.?,
                .upstream = .{
                    .dependents = @as(u32, 0),
                    .caller = "held",
                    .retired_after_caller_release = true,
                },
                .data_peak_bytes = data_memory.peak,
                .adapter_peak_bytes = importer.memory.peak,
                .charged_replay_bytes = state.work_bytes,
                .charged_replay_parts = state.work_parts,
            };
            try directory.writeFile(init.io, .{
                .sub_path = "result.json",
                .data = try p.Json.valueAlloc(allocator, report),
            });
            return;
        }
    }
    return error.SourceHandoffWorkLimit;
}
