//! Installed transactional Arrow Flight DoGet caller and offline Replay proof
//! against transit server (external.courier = false), transit-station-grpc-worker
//! (transactional_grpc_v1), and an independent TLS PyArrow FlightServerBase.
const std = @import("std");
const t = std.testing;
const tx_flight = @import("transit_station_flight_transactional");
const tx_grpc = tx_flight.rpc;
const x = tx_grpc.storage;
const s = tx_grpc.station;
const c = x.data.catalog;
const a = tx_flight.flight.query.fuze.arrow;

const p = c.protocol;
const d = p.DataLifecycle;
const g = p.Growth;
const Store = x.Store;
const Holds = x.Holds;
const Retirement = x.Retirement;
const Actor = s.Actor;
const Runner = s.Runner;
const Envelope = s.Envelope;
const KV = c.DirectKVClient;
const Queue = c.DirectQueueClient;

const realm_id: u64 = 75;
const worker_principal: u64 = 101;
const registrar_principal: u64 = 26;
const courier_principal: u64 = 22;

fn workerKey() !p.Ed25519.KeyPair {
    return p.Ed25519.KeyPair.generateDeterministic(@splat(43));
}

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

const BootstrapState = struct {
    definition: g.Definition,
    root_seed_file: []const u8,
    worker_seed_file: []const u8,
    catalog: c.DirectCatalog.Configuration,
    role_101: u64,
};

const SavedFlightCall = struct {
    original: x.records.Original,
    request_seal: x.records.Seal,
    caller_hold: d.Operation,
    correlation: u64,
};

const FixtureState = struct {
    definition: g.Definition,
    bootstrap: BootstrapState,
    metadata: d.Definition,
    staging: d.Definition,
    stream: c.DirectLog.Definition,
    actor: Actor.Declaration,
    generation: u64,
    next_op_base: u64,
    call: ?SavedFlightCall,
};

fn saveJson(init: std.process.Init, path: []const u8, value: anytype) !void {
    const bytes = try p.Json.valueAlloc(init.gpa, value);
    defer init.gpa.free(bytes);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = bytes });
}

fn loadJson(comptime T: type, init: std.process.Init, path: []const u8) !std.json.Parsed(T) {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, path, init.arena.allocator(), .limited(2 * 1024 * 1024));
    return p.Json.parseFromSliceOwned(T, init.gpa, bytes);
}

fn emitStdout(init: std.process.Init, value: anytype) !void {
    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    try std.json.Stringify.value(value, .{}, &writer.interface);
    try writer.interface.writeByte('\n');
    try writer.interface.flush();
}

fn op(client: c.DirectTableClient, id: u64) d.Operation {
    return .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = id };
}

fn obj(client: c.DirectTableClient, id: u64) d.Object {
    return .{ .scope = client.connection.scope, .branch = 1, .object = id };
}

fn uninstalledDef(client: c.DirectTableClient, id: u64) d.Definition {
    return .{ .object = obj(client, id), .revision = 1, .digest = @splat(29) };
}

fn makeClient(
    allocator: std.mem.Allocator,
    wire: *c.client.Client,
    cat: c.DirectCatalog.Configuration,
    epoch_slot: *?u64,
) !c.DirectTableClient {
    return .{
        .allocator = allocator,
        .authority = wire,
        .service = wire,
        .connection = .{
            .scope = cat.scope,
            .branch = cat.branch,
            .audience = cat.audience,
            .principal = worker_principal,
            .role = null,
        },
        .key = try workerKey(),
        .observed_epoch = epoch_slot,
    };
}

fn createKV(
    init: std.process.Init,
    client: c.DirectTableClient,
    arena: *std.heap.ArenaAllocator,
    role_101: u64,
    object_id: u64,
    name: []const u8,
) !d.Definition {
    const decl = try KV.prepareDeclaration(init.gpa, .{
        .binding = .{
            .definition = g.current_definition,
            .identity = op(client, object_id + 1),
            .target = obj(client, object_id),
            .action = .create,
            .expected_definition = null,
            .expected_data = null,
            .intent = undefined,
        },
        .namespace = 1,
        .name = try .init(name),
        .action = .{ .create = .{ .owner = role_101, .spec = Store.spec } },
    });
    _ = try KV.apply(arena, client, .{ .declaration = .{ .declaration = decl, .command = .admit, .steps = 1 } });
    for (0..8) |_| {
        const exec = try KV.apply(arena, client, .{ .declaration = .{ .declaration = decl, .command = .execute, .steps = 64 } });
        if (exec.declaration.operation == .committed) break;
    } else return error.CaptureWorkBudget;
    return (try KV.apply(arena, client, .{ .observe = decl.binding.target })).definition.interpretation.interpretation;
}

fn createActorLog(
    init: std.process.Init,
    client: c.DirectTableClient,
    arena: *std.heap.ArenaAllocator,
    role_101: u64,
    object_id: u64,
    name: []const u8,
    kind: c.DirectLog.Kind,
    lease_ms: u64,
) !p.StreamQueue.Partition {
    const intent: c.DirectLog.Intent = .{
        .kind = kind,
        .namespace = 1,
        .name = try .init(name),
        .action = .{ .create = .{
            .owner = role_101,
            .schema = Runner.logSchema(object_id),
            .configuration = .{
                .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 },
                .retention = .{ .max_age_ms = null },
                .policy = if (kind == .stream)
                    .{ .stream = .{ .compact_key_column = null, .timestamp_column = null } }
                else
                    .{ .queue = .{
                        .ordering = .key_fifo,
                        .key_column = 1,
                        .lease_ms = lease_ms,
                        .maximum_lease_ms = 300000,
                        .maximum_attempts = 8,
                        .backoff = .{ .initial_ms = 10, .maximum_ms = 500, .multiplier = 2 },
                        .dead_letter = null,
                    } },
            },
            .limits = .{
                .append_rows = 64,
                .append_bytes = 512 * 1024,
                .claim_rows = 16,
                .read_rows = 64,
                .read_bytes = 512 * 1024,
                .active_leases = 32,
                .waiters = 32,
                .timer_steps = 32,
            },
        } },
    };
    const req: c.DirectLog.Request = .{
        .intent = intent,
        .binding = .{
            .definition = g.current_definition,
            .identity = op(client, object_id + 1),
            .target = obj(client, object_id),
            .action = .create,
            .expected_definition = null,
            .expected_data = null,
            .intent = try intent.digest(init.gpa),
        },
    };
    _ = try c.DirectLogClient.apply(arena, client, .{ .admit = req });
    const completed = blk: {
        for (0..8) |_| {
            const op_res = (try c.DirectLogClient.apply(arena, client, .{ .operation = .{
                .binding = req.binding,
                .command = .execute,
                .steps = 64,
            } })).operation.operation;
            if (op_res.phase == .complete) break :blk op_res;
        }
        return error.CaptureWorkBudget;
    };
    return .{
        .definition = g.current_definition,
        .interpretation = completed.resulting.?.stored.declaration.interpretation,
        .partition = 0,
    };
}

fn bootstrapAuthority(
    init: std.process.Init,
    url: []const u8,
    root_seed_file: []const u8,
    registrar_seed_file: []const u8,
    w_seed_file: []const u8,
    table_json_out: []const u8,
    state_json_out: []const u8,
) !void {
    const root_key = try c.client.readKey(init.gpa, init.io, root_seed_file);
    const registrar_key = try c.client.readKey(init.gpa, init.io, registrar_seed_file);
    const key_101 = try workerKey();
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = w_seed_file, .data = &std.fmt.bytesToHex(key_101.secret_key.seed(), .lower) });

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 30000;

    const fake_courier_key = try p.Ed25519.KeyPair.generateDeterministic(@splat(99));
    try t.expectError(error.AccessDenied, wire.query(.{
        .realm = realm_id,
        .principal = courier_principal,
        .kind = .identity,
    }, fake_courier_key));

    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };
    _ = try admin.submit(.{ .create_principal = .{
        .subject = registrar_principal,
        .public_key = registrar_key.public_key.toBytes(),
        .permissions = p.permission(.inspect),
    } });
    const audience_pid = try admin.submit(.{ .spawn = .{} });
    const lifetime_res = try admin.submit(.{ .create_resource = .{ .writer = audience_pid } });
    const scope: d.Scope = .{ .realm = realm_id, .resource = lifetime_res, .catalog = 1 };
    const tables = c.TableAuthority;

    const role_101 = (try admin.change(.{ .create_role = .{ .name = try .init("tx_flight_worker"), .login = true } })).?;
    _ = try admin.change(.{ .bind_credential = .{ .principal = worker_principal, .role = role_101, .public_key = key_101.public_key.toBytes() } });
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
    const table_host_cfg = .{
        .catalog = cat,
        .registrar = .{ .principal = registrar_principal, .seed_file = registrar_seed_file, .role = @as(?u64, null) },
    };
    try saveJson(init, table_json_out, table_host_cfg);
    const boot: BootstrapState = .{
        .definition = g.current_definition,
        .root_seed_file = root_seed_file,
        .worker_seed_file = w_seed_file,
        .catalog = cat,
        .role_101 = role_101,
    };
    try saveJson(init, state_json_out, boot);
    try emitStdout(init, .{ .bootstrapped = true });
}

fn provisionObjects(init: std.process.Init, url: []const u8, boot_path: []const u8, state_out: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const boot_parsed = try loadJson(BootstrapState, init, boot_path);
    defer boot_parsed.deinit();
    const boot = boot_parsed.value;

    const root_key = try c.client.readKey(init.gpa, init.io, boot.root_seed_file);
    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };

    var epoch_101: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, boot.catalog, &epoch_101);
    (try client.call(.initialize)).deinit();

    const metadata = try createKV(init, client, &arena, boot.role_101, 500000, "tx_flight_metadata");
    const staging = try createKV(init, client, &arena, boot.role_101, 500010, "tx_flight_staging");

    const stream_intent: c.DirectLog.Intent = .{
        .kind = .stream,
        .namespace = 1,
        .name = try .init("tx_flight_chunks"),
        .action = .{ .create = .{
            .owner = boot.role_101,
            .schema = Store.schema(500020),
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
            .identity = op(client, 500021),
            .target = obj(client, 500020),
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

    const pid = try admin.submit(.{ .spawn = .{} });
    _ = try admin.change(.{ .grant = .{
        .object = .{ .kind = .process, .id = pid },
        .grantee = boot.role_101,
        .privileges = p.permission(.execute) | p.permission(.effect) | p.permission(.inspect) | p.permission(.admin),
    } });
    _ = try admin.submit(.{ .own = .{ .pid = pid, .expected_generation = 0, .worker = worker_principal } });

    var ddl = try c.DirectTablePreparedDdl.prepare(init.gpa, client, 1, "CREATE TABLE flight_runs (id BIGINT PRIMARY KEY, ticket TEXT NOT NULL)", .transit, null);
    defer ddl.deinit();
    var bound_tbl = try ddl.bind(init.gpa, client, 510002, 510001);
    defer bound_tbl.deinit();
    (try bound_tbl.table.admit(client)).deinit();
    const table_interp = blk: {
        for (0..8) |_| {
            const created_tbl = try bound_tbl.table.operation(client, .execute, 64);
            defer created_tbl.deinit();
            if (created_tbl.value.result.ddl == .committed) {
                break :blk created_tbl.value.result.ddl.committed.resulting.interpretation;
            }
        }
        return error.CaptureWorkBudget;
    };

    const control = try createKV(init, client, &arena, boot.role_101, 510010, "flight_ctrl");
    const state_kv = try createKV(init, client, &arena, boot.role_101, 510020, "flight_state");
    const inbox = try createActorLog(init, client, &arena, boot.role_101, 510030, "flight_inbox", .queue, 30000);
    const journal = try createActorLog(init, client, &arena, boot.role_101, 510040, "flight_journal", .stream, 0);
    const outbox = try createActorLog(init, client, &arena, boot.role_101, 510050, "flight_outbox", .queue, 30000);

    const fields = [_]c.fuze.WorkloadProjection.Field{ .{ .column = 1 }, .{ .column = 2 } };
    const layout = try c.fuze.WorkloadProjection.schemaLayout(Runner.logSchema(inbox.interpretation.object.object), &fields, .claim);
    const predicate = try c.fuze.QueuePredicate.encode(arena.allocator(), inbox, Runner.logSchema(inbox.interpretation.object.object), &fields, .{
        .schema = layout.typeOf(),
        .source_basis = @splat(0),
        .collations = layout.collations,
        .projection = &.{0},
        .predicate = .{ .compare = .{ .column = 0, .op = .eq, .value = .{ .signed = @intCast(pid) } } },
    });

    const actor: Actor.Declaration = .{
        .definition = g.current_definition,
        .connection = client.connection,
        .namespace = 1,
        .pid = pid,
        .code = 1,
        .workload = null,
        .behavior = @splat(5),
        .control = control,
        .state = state_kv,
        .table = table_interp,
        .table_name = try .init("flight_runs"),
        .inbox = inbox,
        .journal = journal,
        .outbox = outbox,
        .predicate = predicate,
        .lease_ms = 30000,
        .limits = .{},
        .transaction = c.DirectTransaction.default_limits,
        .protocol = .envelope,
    };
    const activation: p.Transaction.Execution = .{
        .realm = realm_id,
        .pid = pid,
        .principal = worker_principal,
        .generation = 1,
        .code = 1,
        .workload = null,
        .input = null,
    };
    var runner = try Runner.init(init.gpa, client, actor, activation);
    defer runner.deinit();
    try runner.bootstrap();

    const state: FixtureState = .{
        .definition = g.current_definition,
        .bootstrap = boot,
        .metadata = metadata,
        .staging = staging,
        .stream = stream_def,
        .actor = actor,
        .generation = 1,
        .next_op_base = 600000,
        .call = null,
    };
    try saveJson(init, state_out, state);
    try emitStdout(init, .{ .provisioned = true, .pid = pid });
}

const DoGetInitHandler = struct {
    actor: Actor.Declaration,
    draft: tx_grpc.Intent.PreparedDraft,
    emitted: ?tx_grpc.Intent.Record = null,

    fn run(raw: *anyopaque, turn: *s.Turn) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        try turn.put("flight:1:phase", "pending_doget");
        try turn.table("INSERT INTO flight_runs (id, ticket) VALUES ($1, $2)", &.{
            .{ .signed = 1 },
            .{ .bytes = "finite-int64" },
        });
        try turn.journal("flight-doget:1");
        self.emitted = try tx_grpc.Intent.emitInTurn(turn, self.actor, self.draft);
    }
};

fn commitDoGet(
    init: std.process.Init,
    url: []const u8,
    state_path: []const u8,
    descriptor_path: []const u8,
    ca_file: []const u8,
    port: u16,
) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;

    const desc_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, descriptor_path, init.gpa, .limited(65536));
    defer init.gpa.free(desc_bytes);
    var descriptor = try tx_grpc.grpc.Descriptor.parse(init.gpa, desc_bytes);
    defer descriptor.deinit();

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, &epoch);
    const actor = state.actor;

    const base = state.next_op_base;
    state.next_op_base += 4000;

    const cast_env: Envelope = .{ .kind = .cast, .correlation = 0, .payload = "start-doget" };
    const env_bytes = try cast_env.encodeAlloc(arena.allocator());
    const enq_op = op(client, base + 1);
    const cells = [_]c.fuze.Types.Values.Cell{
        .{ .value = .{ .atom = .{ .signed = @intCast(actor.pid) } } },
        .{ .value = .{ .atom = .{ .bytes = env_bytes } } },
    };
    const batch_buf = try arena.allocator().alloc(u8, 16384);
    const payload = try c.storage.LogBatch.encode(Runner.logSchema(actor.inbox.interpretation.object.object), enq_op, .queue, &.{.{ .cells = &cells }}, batch_buf);
    _ = try Queue.apply(&arena, client, .{ .mutate = .{
        .work = .{ .enqueue = .{
            .target = actor.inbox,
            .operation = enq_op,
            .kind = .queue,
            .producer = null,
            .rows = 1,
            .payload = c.storage.LogBatch.content(payload),
        } },
        .payload = payload,
    } });

    const stream_part: p.StreamQueue.Partition = .{
        .definition = g.current_definition,
        .interpretation = state.stream.stored.declaration.interpretation,
        .partition = 0,
    };
    const now_ms: u64 = @intCast(std.Io.Clock.real.now(init.io).toMilliseconds());
    const deadline_ms = now_ms + 600_000;
    const original: x.records.Original = .{
        .capture = op(client, base + 100),
        .caller = actor.pid,
        .input = .{ .target = actor.inbox, .operation = enq_op, .ordinal = 0 },
        .protocol = tx_grpc.protocol_format,
        .metadata = state.metadata,
        .stream = stream_part,
        .outbox = actor.outbox,
        .destination = uninstalledDef(client, 590010),
        .policy = uninstalledDef(client, 590020),
        .deadline_ms = deadline_ms,
        .parent = null,
        .limits = .{ .chunk_bytes = 8192, .bytes = 1024 * 1024, .chunks = 128, .followups = 1 },
    };
    var msg_buf: [16384]u8 = undefined;
    const call = try tx_flight.get(
        &descriptor,
        "finite-int64",
        &.{.{ .name = "authorization", .value = .{ .secret = .{ .binding = "peer", .version = 1 } } }},
        &msg_buf,
    );
    const caller_account = try x.records.hash("transit.flight.tx.caller.account.v1", .{
        .scope = client.connection.scope,
        .pid = actor.pid,
        .principal = client.connection.principal,
    });
    const draft = try call.prepareRequest(init.gpa, .{
        .client = client,
        .io = init.io,
        .account = caller_account,
        .namespace = 1,
        .base = base + 200,
        .stream = state.stream,
        .staging = state.staging,
        .original = original,
        .endpoint_revision = 1,
        .endpoint = .{
            .host = "localhost",
            .address = "127.0.0.1",
            .port = port,
            .tls = true,
            .ca_file = ca_file,
            .timeout_ms = 240000,
        },
        .credentials = &.{.{ .binding = "peer", .version = 1, .metadata = "authorization", .file = "unused" }},
        .reconcile_before_ms = deadline_ms,
    });

    const activation: p.Transaction.Execution = .{
        .realm = realm_id,
        .pid = actor.pid,
        .principal = worker_principal,
        .generation = state.generation,
        .code = 1,
        .workload = null,
        .input = null,
    };
    var runner = try Runner.init(init.gpa, client, actor, activation);
    defer runner.deinit();
    var handler: DoGetInitHandler = .{ .actor = actor, .draft = draft };
    for (0..8) |_| {
        const res = try runner.advance(.{ .context = &handler, .run = DoGetInitHandler.run });
        if (res == .committed) break;
        if (res != .recovering) return error.UnexpectedActorOutcome;
    } else return error.CaptureWorkBudget;

    const intent = handler.emitted orelse return error.MissingEmittedIntent;
    state.call = .{
        .original = original,
        .request_seal = draft.request_seal,
        .caller_hold = draft.caller_hold,
        .correlation = intent.correlation,
    };
    try saveJson(init, state_path, state);
    try emitStdout(init, .{ .committed = true, .correlation = intent.correlation });
}

const ReplyHandler = struct {
    alloc: std.mem.Allocator,
    expected_correlation: u64,
    expected_capture: d.Operation,
    status: ?u32 = null,

    fn run(raw: *anyopaque, turn: *s.Turn) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        const env = turn.context.envelope orelse return error.MissingReplyEnvelope;
        try t.expectEqual(Envelope.Kind.reply, env.kind);
        try t.expectEqual(self.expected_correlation, env.correlation);
        const parsed = try tx_grpc.Intent.Completion.decodeOwned(self.alloc, turn.input);
        const comp = parsed.value;
        try t.expectEqual(tx_grpc.Intent.Disposition.observed, comp.disposition);
        try t.expectEqualDeep(self.expected_capture, comp.capture);
        try t.expectEqual(@as(?u32, 0), comp.status);
        try turn.put("flight:1:phase", "settled:observed");
        self.status = comp.status;
    }
};

fn consumeAndReplay(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;
    const saved_call = state.call orelse return error.MissingSavedCall;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, &epoch);

    const activation: p.Transaction.Execution = .{
        .realm = realm_id,
        .pid = state.actor.pid,
        .principal = worker_principal,
        .generation = state.generation,
        .code = 1,
        .workload = null,
        .input = null,
    };
    var runner = try Runner.init(init.gpa, client, state.actor, activation);
    defer runner.deinit();
    var handler: ReplyHandler = .{
        .alloc = arena.allocator(),
        .expected_correlation = saved_call.correlation,
        .expected_capture = saved_call.original.capture,
    };
    for (0..8) |_| {
        const res = try runner.advance(.{ .context = &handler, .run = ReplyHandler.run });
        if (res == .committed) break;
        if (res != .recovering) return error.UnexpectedActorOutcome;
    } else return error.CaptureWorkBudget;
    try t.expectEqual(.idle, try runner.advance(.{ .context = &handler, .run = ReplyHandler.run }));

    const base = state.next_op_base;
    state.next_op_base += 4000;
    try saveJson(init, state_path, state);

    const caller_account = try x.records.hash("transit.flight.tx.caller.account.v1", .{
        .scope = client.connection.scope,
        .pid = state.actor.pid,
        .principal = client.connection.principal,
    });

    var replay = try tx_flight.Replay.open(
        init.gpa,
        client,
        caller_account,
        1,
        base,
        saved_call.original,
        0,
    );
    defer replay.deinit();

    const workspace = try init.gpa.alloc(u8, 8 * 1024 * 1024 + 65536);
    defer init.gpa.free(workspace);
    var rows: u64 = 0;
    var complete = false;
    while (try replay.next(workspace)) |event| switch (event) {
        .schema => {},
        .batch => |captured| {
            var fixed: std.heap.FixedBufferAllocator = .init(workspace);
            var input: std.Io.Reader = .fixed(captured.ipc);
            var reader = a.IpcStreamReader(*std.Io.Reader).init(fixed.allocator(), &input);
            defer reader.deinit();
            const schema = try reader.readSchema();
            try t.expectEqual(@as(usize, 2), schema.fields.len);
            try t.expectEqualStrings("id", schema.fields[0].name);
            try t.expect(!schema.fields[0].nullable and schema.fields[1].nullable);
            var batch = (try reader.nextRecordBatch()).?;
            defer batch.deinit();
            const ids: a.Int64Array = .{ .data = batch.column(0).data() };
            const values: a.Int64Array = .{ .data = batch.column(1).data() };
            for (0..batch.numRows()) |index| {
                try t.expectEqual(@as(i64, @intCast(rows)), try ids.value(index));
                try t.expectEqual(rows % 5 == 0, values.data.isNull(index));
                if (rows % 5 != 0) try t.expectEqual(@as(i64, @intCast(9007199254740993 + rows)), try values.value(index));
                rows += 1;
            }
        },
        .complete => |outcome| {
            try t.expectEqual(@as(u32, 0), outcome.status);
            complete = true;
        },
    };
    try t.expect(complete and rows == 41 and replay.batches == 6);

    var holds = Holds.init(init.gpa, client);
    defer holds.deinit();
    try tx_grpc.Capture.runHoldStep(&holds, .{
        .definition = g.current_definition,
        .original = saved_call.original,
        .key = try Store.key(client.connection, caller_account, op(client, base + 1200)),
        .namespace = 1,
        .base = base + 1200,
        .work = .{ .release = .{
            .token = saved_call.caller_hold,
            .holder = state.actor.pid,
        } },
    });

    var ret = Retirement.init(init.gpa, client);
    defer ret.deinit();
    const ret_key = try ret.stage(.{
        .definition = g.current_definition,
        .original = saved_call.original,
        .key = try Store.key(client.connection, caller_account, op(client, base + 1600)),
        .namespace = 1,
        .base = base + 1600,
        .limit = 32,
    });
    for (0..128) |_| {
        const res = ret.step(ret_key) catch |err| {
            if (err == error.AuthorityUnavailable) {
                try init.io.sleep(.fromMilliseconds(50), .awake);
                continue;
            }
            return err;
        };
        if (res == .complete) break;
        if (res == .aborted) return error.UnexpectedAbortedRetirement;
    } else return error.CaptureWorkBudget;

    try t.expectError(error.ExchangeRetired, tx_flight.Replay.open(
        init.gpa,
        client,
        caller_account,
        1,
        base + 2200,
        saved_call.original,
        0,
    ));

    try emitStdout(init, .{
        .complete = true,
        .rows = rows,
        .batches = replay.batches,
        .retired = true,
    });
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) return error.InvalidArgument;
    const cmd = args[1];
    if (std.mem.eql(u8, cmd, "bootstrap-authority")) {
        if (args.len != 8) return error.InvalidArgument;
        return bootstrapAuthority(init, args[2], args[3], args[4], args[5], args[6], args[7]);
    }
    if (std.mem.eql(u8, cmd, "provision-objects")) {
        if (args.len != 5) return error.InvalidArgument;
        return provisionObjects(init, args[2], args[3], args[4]);
    }
    if (std.mem.eql(u8, cmd, "commit-doget")) {
        if (args.len != 7) return error.InvalidArgument;
        return commitDoGet(init, args[2], args[3], args[4], args[5], try std.fmt.parseInt(u16, args[6], 10));
    }
    if (std.mem.eql(u8, cmd, "consume-and-replay")) {
        if (args.len != 4) return error.InvalidArgument;
        return consumeAndReplay(init, args[2], args[3]);
    }
    return error.InvalidCommand;
}
