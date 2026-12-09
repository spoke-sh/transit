//! Private transactional gRPC caller and verification harness for installed
//! qualification against transit server (external.courier = false),
//! transit-station-grpc-worker (transactional_grpc_v1), and an independent
//! TLS HTTP/2 grpcio peer across all four RPC shapes and explicit retry followups.
const std = @import("std");
const t = std.testing;
const tx_grpc = @import("transit_station_grpc_transactional");
const x = @import("transit_exchange_storage");
const s = @import("station_transaction_internal");
const c = @import("transit_catalog");
const descriptor_bytes = @embedFile("grpc_descriptor");

const p = c.protocol;
const d = p.DataLifecycle;
const g = p.Growth;
const Store = x.Store;
const Lifecycle = x.Lifecycle;
const Holds = x.Holds;
const Retirement = x.Retirement;
const Actor = s.Actor;
const Runner = s.Runner;
const Envelope = s.Envelope;
const KV = c.DirectKVClient;
const Queue = c.DirectQueueClient;
const Stream = c.DirectStreamClient;

const realm_id: u64 = 74;
const worker_1_principal: u64 = 101;
const worker_2_principal: u64 = 102;
const registrar_principal: u64 = 26;
const courier_principal: u64 = 22;

fn workerKey(principal: u64) !p.Ed25519.KeyPair {
    return switch (principal) {
        worker_1_principal => p.Ed25519.KeyPair.generateDeterministic(@splat(37)),
        worker_2_principal => p.Ed25519.KeyPair.generateDeterministic(@splat(41)),
        else => error.UnknownWorkerPrincipal,
    };
}

fn deterministicBlob(order_id: u64) [1024]u8 {
    var out: [1024]u8 = undefined;
    for (&out, 0..) |*b, i| {
        b.* = @truncate(i * 53 + @as(usize, @intCast(order_id)) * 19 + 17);
    }
    return out;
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

const ActorSlot = struct {
    actor: Actor.Declaration,
    principal: u64,
    generation: u64,
};

const SavedOrder = struct {
    order_id: u64,
    actor_kind: enum { main, cancel, rollback },
    original: x.records.Original,
    request_seal: x.records.Seal,
    caller_hold: d.Operation,
    correlation: u64,
    endpoint_revision: u64,
    reconcile_before_ms: u64,
};

const BootstrapState = struct {
    definition: g.Definition,
    root_seed_file: []const u8,
    worker_1_seed_file: []const u8,
    worker_2_seed_file: []const u8,
    catalog: c.DirectCatalog.Configuration,
    role_101: u64,
    role_102: u64,
};

const FixtureState = struct {
    definition: g.Definition,
    bootstrap: BootstrapState,
    metadata: d.Definition,
    staging: d.Definition,
    stream: c.DirectLog.Definition,
    main_actor: ActorSlot,
    cancel_actor: ActorSlot,
    rollback_actor: ActorSlot,
    next_op_base: u64,
    orders: []const SavedOrder,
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
    return .{ .object = obj(client, id), .revision = 1, .digest = @splat(23) };
}

fn makeClient(
    allocator: std.mem.Allocator,
    wire: *c.client.Client,
    cat: c.DirectCatalog.Configuration,
    principal: u64,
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
            .principal = principal,
            .role = null,
        },
        .key = try workerKey(principal),
        .observed_epoch = epoch_slot,
    };
}

fn grantDataObject(
    admin: *RootAdmin,
    config: c.DirectCatalog.Configuration,
    kind: c.TableAuthority.Kind,
    domain: u64,
    object_id: u64,
    grantee: u64,
    privileges: u64,
) !void {
    const binding = try c.TableAuthority.binding(config.scope, kind, object_id);
    const target = (try admin.query(.{ .binding = .{ .domain = domain, .key = binding } })).body.authorization.body.binding orelse return error.MissingDataAuthority;
    _ = try admin.change(.{ .grant = .{ .object = target.reference, .grantee = grantee, .privileges = privileges } });
}

fn createKV(
    init: std.process.Init,
    client: c.DirectTableClient,
    arena: *std.heap.ArenaAllocator,
    admin: *RootAdmin,
    cat: c.DirectCatalog.Configuration,
    role_101: u64,
    role_102: u64,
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
    try grantDataObject(admin, cat, .kv, cat.authority.kv_domain, object_id, role_102, c.KVAuthority.all_privileges);
    return (try KV.apply(arena, client, .{ .observe = decl.binding.target })).definition.interpretation.interpretation;
}

fn createActorLog(
    init: std.process.Init,
    client: c.DirectTableClient,
    arena: *std.heap.ArenaAllocator,
    admin: *RootAdmin,
    cat: c.DirectCatalog.Configuration,
    role_101: u64,
    role_102: u64,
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
    const domain = if (kind == .stream) cat.authority.stream_domain else cat.authority.queue_domain;
    const auth_kind: c.TableAuthority.Kind = if (kind == .stream) .stream else .queue;
    try grantDataObject(admin, cat, auth_kind, domain, object_id, role_102, c.LogAuthority.all_privileges);
    return .{
        .definition = g.current_definition,
        .interpretation = completed.resulting.?.stored.declaration.interpretation,
        .partition = 0,
    };
}

fn provisionActorSlot(
    init: std.process.Init,
    client: c.DirectTableClient,
    arena: *std.heap.ArenaAllocator,
    admin: *RootAdmin,
    cat: c.DirectCatalog.Configuration,
    role_101: u64,
    role_102: u64,
    base: u64,
    label: []const u8,
) !ActorSlot {
    const alloc = arena.allocator();
    const pid = try admin.submit(.{ .spawn = .{} });
    for ([_]u64{ role_101, role_102 }) |grantee| {
        _ = try admin.change(.{ .grant = .{
            .object = .{ .kind = .process, .id = pid },
            .grantee = grantee,
            .privileges = p.permission(.execute) | p.permission(.effect) | p.permission(.inspect) | p.permission(.admin),
        } });
    }
    _ = try admin.submit(.{ .own = .{ .pid = pid, .expected_generation = 0, .worker = worker_1_principal } });

    const table_name = try std.fmt.allocPrint(alloc, "rpc_orders_{s}", .{label});
    const sql = try std.fmt.allocPrint(alloc, "CREATE TABLE {s} (id BIGINT PRIMARY KEY, status TEXT NOT NULL, payload BYTEA NOT NULL)", .{table_name});
    var ddl = try c.DirectTablePreparedDdl.prepare(init.gpa, client, 1, sql, .transit, null);
    defer ddl.deinit();
    var bound_tbl = try ddl.bind(init.gpa, client, base + 2, base + 1);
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
    try grantDataObject(admin, cat, .table, cat.authority.table_domain, base + 1, role_102, c.TableAuthority.table_actions);

    const control = try createKV(init, client, arena, admin, cat, role_101, role_102, base + 10, try std.fmt.allocPrint(alloc, "rpc_ctrl_{s}", .{label}));
    const state = try createKV(init, client, arena, admin, cat, role_101, role_102, base + 20, try std.fmt.allocPrint(alloc, "rpc_state_{s}", .{label}));
    const inbox = try createActorLog(init, client, arena, admin, cat, role_101, role_102, base + 30, try std.fmt.allocPrint(alloc, "rpc_inbox_{s}", .{label}), .queue, 30000);
    const journal = try createActorLog(init, client, arena, admin, cat, role_101, role_102, base + 40, try std.fmt.allocPrint(alloc, "rpc_journal_{s}", .{label}), .stream, 0);
    const outbox = try createActorLog(init, client, arena, admin, cat, role_101, role_102, base + 50, try std.fmt.allocPrint(alloc, "rpc_outbox_{s}", .{label}), .queue, 100);

    const fields = [_]c.fuze.WorkloadProjection.Field{ .{ .column = 1 }, .{ .column = 2 } };
    const layout = try c.fuze.WorkloadProjection.schemaLayout(Runner.logSchema(inbox.interpretation.object.object), &fields, .claim);
    const predicate = try c.fuze.QueuePredicate.encode(alloc, inbox, Runner.logSchema(inbox.interpretation.object.object), &fields, .{
        .schema = layout.typeOf(),
        .source_basis = @splat(0),
        .collations = layout.collations,
        .projection = &.{0},
        .predicate = .{ .compare = .{ .column = 0, .op = .eq, .value = .{ .signed = @intCast(pid) } } },
    });

    var beh: [32]u8 = @splat(0);
    @memcpy(beh[0..@min(beh.len, label.len)], label[0..@min(beh.len, label.len)]);
    beh[31] = 2;
    const actor: Actor.Declaration = .{
        .definition = g.current_definition,
        .connection = client.connection,
        .namespace = 1,
        .pid = pid,
        .code = 1,
        .workload = null,
        .behavior = beh,
        .control = control,
        .state = state,
        .table = table_interp,
        .table_name = try .init(table_name),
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
        .principal = worker_1_principal,
        .generation = 1,
        .code = 1,
        .workload = null,
        .input = null,
    };
    var runner = try Runner.init(init.gpa, client, actor, activation);
    defer runner.deinit();
    try runner.bootstrap();
    return .{ .actor = actor, .principal = worker_1_principal, .generation = 1 };
}

fn bootstrapAuthority(
    init: std.process.Init,
    url: []const u8,
    root_seed_file: []const u8,
    registrar_seed_file: []const u8,
    w1_seed_file: []const u8,
    w2_seed_file: []const u8,
    table_json_out: []const u8,
    state_json_out: []const u8,
) !void {
    const root_key = try c.client.readKey(init.gpa, init.io, root_seed_file);
    const registrar_key = try c.client.readKey(init.gpa, init.io, registrar_seed_file);
    const key_101 = try workerKey(worker_1_principal);
    const key_102 = try workerKey(worker_2_principal);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = w1_seed_file, .data = &std.fmt.bytesToHex(key_101.secret_key.seed(), .lower) });
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = w2_seed_file, .data = &std.fmt.bytesToHex(key_102.secret_key.seed(), .lower) });

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 30000;

    // Prove courier (principal 22) is unprovisioned in native authority!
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

    const role_101 = (try admin.change(.{ .create_role = .{ .name = try .init("tx_grpc_worker_1"), .login = true } })).?;
    _ = try admin.change(.{ .bind_credential = .{ .principal = worker_1_principal, .role = role_101, .public_key = key_101.public_key.toBytes() } });
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .realm, .id = 0 }, .grantee = role_101, .privileges = p.permission(.inspect) | p.permission(.send) } });

    const role_102 = (try admin.change(.{ .create_role = .{ .name = try .init("tx_grpc_worker_2"), .login = true } })).?;
    _ = try admin.change(.{ .bind_credential = .{ .principal = worker_2_principal, .role = role_102, .public_key = key_102.public_key.toBytes() } });
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .realm, .id = 0 }, .grantee = role_102, .privileges = p.permission(.inspect) | p.permission(.send) } });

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
    for ([_]u64{ db_obj, schema_obj }) |oid| {
        _ = try admin.change(.{ .grant = .{ .object = tables.reference(oid), .grantee = role_102, .privileges = 1 } });
    }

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
        .worker_1_seed_file = w1_seed_file,
        .worker_2_seed_file = w2_seed_file,
        .catalog = cat,
        .role_101 = role_101,
        .role_102 = role_102,
    };
    try saveJson(init, state_json_out, boot);
    try emitStdout(init, .{ .bootstrapped = true, .audience = audience_pid, .resource = lifetime_res });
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
    const client = try makeClient(init.gpa, &wire, boot.catalog, worker_1_principal, &epoch_101);
    (try client.call(.initialize)).deinit();

    const metadata = try createKV(init, client, &arena, &admin, boot.catalog, boot.role_101, boot.role_102, 500000, "tx_grpc_exchange_metadata");
    const staging = try createKV(init, client, &arena, &admin, boot.catalog, boot.role_101, boot.role_102, 500010, "tx_grpc_exchange_staging");

    const stream_intent: c.DirectLog.Intent = .{
        .kind = .stream,
        .namespace = 1,
        .name = try .init("tx_grpc_exchange_chunks"),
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
    try grantDataObject(&admin, boot.catalog, .stream, boot.catalog.authority.stream_domain, 500020, boot.role_102, c.LogAuthority.all_privileges);

    const main_slot = try provisionActorSlot(init, client, &arena, &admin, boot.catalog, boot.role_101, boot.role_102, 510000, "main");
    const cancel_slot = try provisionActorSlot(init, client, &arena, &admin, boot.catalog, boot.role_101, boot.role_102, 520000, "cancel");
    const rollback_slot = try provisionActorSlot(init, client, &arena, &admin, boot.catalog, boot.role_101, boot.role_102, 530000, "rollback");

    const state: FixtureState = .{
        .definition = g.current_definition,
        .bootstrap = boot,
        .metadata = metadata,
        .staging = staging,
        .stream = stream_def,
        .main_actor = main_slot,
        .cancel_actor = cancel_slot,
        .rollback_actor = rollback_slot,
        .next_op_base = 600000,
        .orders = &.{},
    };
    try saveJson(init, state_out, state);
    try emitStdout(init, .{
        .provisioned = true,
        .main_pid = main_slot.actor.pid,
        .cancel_pid = cancel_slot.actor.pid,
        .rollback_pid = rollback_slot.actor.pid,
    });
}

fn selectSlot(state: *FixtureState, name: []const u8) !*ActorSlot {
    if (std.mem.eql(u8, name, "main")) return &state.main_actor;
    if (std.mem.eql(u8, name, "cancel")) return &state.cancel_actor;
    if (std.mem.eql(u8, name, "rollback")) return &state.rollback_actor;
    return error.UnknownActorSlot;
}

fn rotateOwner(init: std.process.Init, url: []const u8, state_path: []const u8, which: []const u8, new_principal: u64) !void {
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;
    const slot = try selectSlot(&state, which);
    const old_principal = slot.principal;
    const old_gen = slot.generation;

    const root_key = try c.client.readKey(init.gpa, init.io, state.bootstrap.root_seed_file);
    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };
    _ = try admin.submit(.{ .own = .{
        .pid = slot.actor.pid,
        .expected_generation = old_gen,
        .worker = new_principal,
    } });

    const old_key = try workerKey(old_principal);
    const old_id = try wire.query(.{
        .realm = realm_id,
        .principal = old_principal,
        .kind = .{ .authorization = .{ .kind = .identity } },
    }, old_key);
    const dummy_src: p.EffectAdmission.Source = .{
        .record = .{ .target = slot.actor.outbox, .operation = .{ .scope = state.bootstrap.catalog.scope, .principal = old_principal, .operation = 1 }, .ordinal = 0 },
        .offset = 0,
        .execution = .{
            .realm = realm_id,
            .pid = slot.actor.pid,
            .principal = old_principal,
            .generation = old_gen,
            .code = 1,
            .workload = null,
            .transaction = .{ .scope = state.bootstrap.catalog.scope, .principal = old_principal, .operation = 2 },
        },
        .row_sha256 = @splat(7),
    };
    const unverified_signed = try g.sign(.{
        .realm = realm_id,
        .principal = old_principal,
        .sequence = old_id.principal_sequence + 1,
        .command = .{ .admit_effect = .{
            .pid = slot.actor.pid,
            .generation = old_gen,
            .source = dummy_src,
        } },
    }, old_key);
    try t.expectError(error.Rejected, wire.submit(unverified_signed));
    try t.expectEqual(p.ErrorCode.UnverifiedEffectIntent, wire.last_rejection.?);

    const stale_signed = try g.sign(.{
        .realm = realm_id,
        .principal = old_principal,
        .sequence = old_id.principal_sequence + 1,
        .command = .{ .begin_turn = .{
            .pid = slot.actor.pid,
            .generation = old_gen,
            .input = 1,
        } },
    }, old_key);
    try t.expectError(error.Rejected, wire.submit(stale_signed));
    try t.expectEqual(p.ErrorCode.StaleGeneration, wire.last_rejection.?);

    slot.principal = new_principal;
    slot.generation = old_gen + 1;
    try saveJson(init, state_path, state);
    try emitStdout(init, .{ .pid = slot.actor.pid, .principal = slot.principal, .generation = slot.generation });
}

fn terminateActor(init: std.process.Init, url: []const u8, state_path: []const u8, which: []const u8) !void {
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;
    const slot = try selectSlot(&state, which);
    const root_key = try c.client.readKey(init.gpa, init.io, state.bootstrap.root_seed_file);
    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };
    _ = try admin.submit(.{ .terminate = slot.actor.pid });
    try emitStdout(init, .{ .terminated = slot.actor.pid });
}

const OrderInitHandler = struct {
    actor: Actor.Declaration,
    order_id: u64,
    method: []const u8,
    draft: tx_grpc.Intent.PreparedDraft,
    emitted: ?tx_grpc.Intent.Record = null,

    fn run(raw: *anyopaque, turn: *s.Turn) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        const expected_trigger = try std.fmt.allocPrint(turn.allocator, "create-rpc:{d}", .{self.order_id});
        try t.expectEqualSlices(u8, expected_trigger, turn.input);

        const blob = deterministicBlob(self.order_id);
        const blob_digest = x.records.digest(&blob);
        const id_str = try std.fmt.allocPrint(turn.allocator, "{d}", .{self.order_id});

        // Commit > 4 state mutations (5 KV mutations + 1 Table INSERT) and a > 256B value (1024B)!
        try turn.put(try std.fmt.allocPrint(turn.allocator, "rpc:{d}:id", .{self.order_id}), id_str);
        try turn.put(try std.fmt.allocPrint(turn.allocator, "rpc:{d}:phase", .{self.order_id}), "pending_grpc");
        try turn.put(try std.fmt.allocPrint(turn.allocator, "rpc:{d}:method", .{self.order_id}), self.method);
        try turn.put(try std.fmt.allocPrint(turn.allocator, "rpc:{d}:blob", .{self.order_id}), &blob);
        try turn.put(try std.fmt.allocPrint(turn.allocator, "rpc:{d}:digest", .{self.order_id}), &blob_digest);

        const sql = try std.fmt.allocPrint(
            turn.allocator,
            "INSERT INTO {s} (id, status, payload) VALUES ($1, $2, $3)",
            .{self.actor.table_name.slice()},
        );
        try turn.table(sql, &.{
            .{ .signed = @intCast(self.order_id) },
            .{ .bytes = "pending_grpc" },
            .{ .bytes = &blob },
        });
        const check_row = (try turn.readTable(&.{.{ .value = .{ .atom = .{ .signed = @intCast(self.order_id) } } }})).?;
        try t.expectEqualSlices(u8, &blob, check_row[2].value.atom.bytes);

        try turn.journal(try std.fmt.allocPrint(turn.allocator, "rpc-intent:{d}", .{self.order_id}));
        self.emitted = try tx_grpc.Intent.emitInTurn(turn, self.actor, self.draft);
    }
};

const StagedInterrupt = struct {
    init: std.process.Init,
    marker_path: []const u8,
    fn hit(raw: *anyopaque, point: Runner.Point) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        if (point != .staged) return;
        try saveJson(self.init, self.marker_path, .{ .point = "staged" });
        while (true) try self.init.io.sleep(.fromSeconds(1), .awake);
    }
};

fn buildMessages(alloc: std.mem.Allocator, spec: []const u8, payload: []const u8) ![]const []const u8 {
    if (std.mem.eql(u8, spec, "single")) {
        const arr = try alloc.alloc([]const u8, 1);
        arr[0] = payload;
        return arr;
    }
    if (std.mem.eql(u8, spec, "triple")) {
        const arr = try alloc.alloc([]const u8, 3);
        arr[0] = payload;
        arr[1] = payload;
        arr[2] = payload;
        return arr;
    }
    if (std.mem.eql(u8, spec, "empty_and_payload")) {
        const arr = try alloc.alloc([]const u8, 2);
        arr[0] = "";
        arr[1] = payload;
        return arr;
    }
    return error.InvalidMessageSpec;
}

fn enqueueCastTrigger(
    init: std.process.Init,
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    actor: Actor.Declaration,
    enq_op: d.Operation,
    trigger_text: []const u8,
) !void {
    const cast_env: Envelope = .{ .kind = .cast, .correlation = 0, .payload = trigger_text };
    const env_bytes = try cast_env.encodeAlloc(arena.allocator());
    const cells = [_]c.fuze.Types.Values.Cell{
        .{ .value = .{ .atom = .{ .signed = @intCast(actor.pid) } } },
        .{ .value = .{ .atom = .{ .bytes = env_bytes } } },
    };
    const batch_buf = try arena.allocator().alloc(u8, 16384);
    const payload = try c.storage.LogBatch.encode(Runner.logSchema(actor.inbox.interpretation.object.object), enq_op, .queue, &.{.{ .cells = &cells }}, batch_buf);
    const enqueue: p.StreamQueue.Append = .{
        .target = actor.inbox,
        .operation = enq_op,
        .kind = .queue,
        .producer = null,
        .rows = 1,
        .payload = c.storage.LogBatch.content(payload),
    };
    for (0..6) |retry_idx| {
        _ = Queue.apply(arena, client, .{ .mutate = .{ .work = .{ .enqueue = enqueue }, .payload = payload } }) catch |err| {
            if (err == error.AuthorityUnavailable and retry_idx < 5) {
                try init.io.sleep(.fromMilliseconds(50), .awake);
                continue;
            }
            return err;
        };
        break;
    }
}

fn commitCall(
    init: std.process.Init,
    url: []const u8,
    state_path: []const u8,
    which: []const u8,
    order_id: u64,
    method: []const u8,
    shape_str: []const u8,
    msg_spec: []const u8,
    payload_file: []const u8,
    idem_key: []const u8,
    cred_version: u64,
    with_retry_str: []const u8,
    ca_file: []const u8,
    host: []const u8,
    port: u16,
    interrupt_marker: ?[]const u8,
) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;
    const slot = try selectSlot(&state, which);

    const shape = std.meta.stringToEnum(tx_grpc.Shape, shape_str) orelse return error.InvalidShape;
    const raw_payload = try std.Io.Dir.cwd().readFileAlloc(init.io, payload_file, arena.allocator(), .limited(65536));
    const messages = try buildMessages(arena.allocator(), msg_spec, raw_payload);
    const retry_policy: ?tx_grpc.Policy.Retry = if (std.mem.eql(u8, with_retry_str, "retry"))
        .{ .id = 1, .revision = 1, .key_metadata = "idempotency-key" }
    else
        null;

    var descriptor = try tx_grpc.grpc.Descriptor.parse(init.gpa, descriptor_bytes);
    defer descriptor.deinit();
    if (descriptor.method(method)) |found| {
        try t.expectEqual(shape, found.shape);
    } else |_| {}

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, slot.principal, &epoch);
    const actor = slot.actor;

    const base = state.next_op_base;
    state.next_op_base += 4000;
    try saveJson(init, state_path, state);

    const trigger_text = try std.fmt.allocPrint(arena.allocator(), "create-rpc:{d}", .{order_id});
    const enq_op = op(client, base + 1);
    try enqueueCastTrigger(init, &arena, client, actor, enq_op, trigger_text);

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
        .limits = .{ .chunk_bytes = 8192, .bytes = 1024 * 1024, .chunks = 128, .followups = 2 },
    };
    const endpoint: tx_grpc.grpc.Endpoint = .{
        .host = host,
        .address = "127.0.0.1",
        .port = port,
        .tls = true,
        .ca_file = ca_file,
        .timeout_ms = 240000,
    };
    const req: tx_grpc.Request = .{
        .method = method,
        .shape = shape,
        .descriptor_digest = descriptor.digest,
        .metadata = &.{
            .{ .name = "authorization", .value = .{ .secret = .{ .binding = "peer", .version = cred_version } } },
            .{ .name = "idempotency-key", .value = .{ .literal = idem_key } },
            .{ .name = "x-repeat", .value = .{ .literal = "first" } },
            .{ .name = "x-repeat", .value = .{ .literal = "second" } },
            .{ .name = "x-binary-bin", .value = .{ .literal = "\x00\xff" } },
        },
    };
    const creds = [_]tx_grpc.Intent.Credential{
        .{ .binding = "peer", .version = 1, .metadata = "authorization", .file = "unused-during-prepare" },
    };
    const caller_account = try x.records.hash("transit.grpc.tx.caller.account.v1", .{
        .scope = client.connection.scope,
        .pid = actor.pid,
        .principal = client.connection.principal,
    });
    const draft = try tx_grpc.Capture.prepareRequest(init.gpa, .{
        .client = client,
        .io = init.io,
        .account = caller_account,
        .namespace = 1,
        .base = base + 200,
        .stream = state.stream,
        .staging = state.staging,
        .original = original,
        .endpoint_revision = 1,
        .endpoint = endpoint,
        .response_metadata = &.{ "x-repeat", "x-binary-bin" },
        .credentials = if (cred_version == 1) &creds else &.{.{ .binding = "peer", .version = cred_version, .metadata = "authorization", .file = "unused" }},
        .retry_policy = retry_policy,
        .request = req,
        .messages = messages,
        .reconcile_before_ms = deadline_ms,
    });

    const activation: p.Transaction.Execution = .{
        .realm = realm_id,
        .pid = actor.pid,
        .principal = slot.principal,
        .generation = slot.generation,
        .code = 1,
        .workload = null,
        .input = null,
    };
    var runner = try Runner.init(init.gpa, client, actor, activation);
    defer runner.deinit();
    var intr: StagedInterrupt = undefined;
    if (interrupt_marker) |m_path| {
        intr = .{ .init = init, .marker_path = m_path };
        runner.hook = .{ .context = &intr, .hit = StagedInterrupt.hit };
    }
    var handler: OrderInitHandler = .{
        .actor = actor,
        .order_id = order_id,
        .method = method,
        .draft = draft,
    };
    for (0..8) |_| {
        const res = try runner.advance(.{ .context = &handler, .run = OrderInitHandler.run });
        if (res == .committed) break;
        if (res != .recovering) return error.UnexpectedActorOutcome;
    } else return error.CaptureWorkBudget;

    const intent = handler.emitted orelse return error.MissingEmittedIntent;
    const kind_enum: @FieldType(SavedOrder, "actor_kind") = if (std.mem.eql(u8, which, "main")) .main else if (std.mem.eql(u8, which, "cancel")) .cancel else .rollback;
    var orders_list: std.ArrayList(SavedOrder) = .empty;
    try orders_list.appendSlice(arena.allocator(), state.orders);
    try orders_list.append(arena.allocator(), .{
        .order_id = order_id,
        .actor_kind = kind_enum,
        .original = original,
        .request_seal = draft.request_seal,
        .caller_hold = draft.caller_hold,
        .correlation = intent.correlation,
        .endpoint_revision = 1,
        .reconcile_before_ms = deadline_ms,
    });
    state.orders = orders_list.items;
    try saveJson(init, state_path, state);
    try emitStdout(init, .{
        .committed = true,
        .order_id = order_id,
        .correlation = intent.correlation,
        .capture = original.capture.operation,
    });
}

fn findOrder(state: FixtureState, order_id: u64) !SavedOrder {
    for (state.orders) |ord| {
        if (ord.order_id == order_id) return ord;
    }
    return error.UnknownOrder;
}

fn checkFollowupRefusals(
    init: std.process.Init,
    url: []const u8,
    state_path: []const u8,
    parent_order_id: u64,
    payload_file: []const u8,
    idem_key: []const u8,
    ca_file: []const u8,
    host: []const u8,
    port: u16,
) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;
    const parent_ord = try findOrder(state, parent_order_id);
    const slot = &state.main_actor;

    const raw_payload = try std.Io.Dir.cwd().readFileAlloc(init.io, payload_file, arena.allocator(), .limited(65536));
    var descriptor = try tx_grpc.grpc.Descriptor.parse(init.gpa, descriptor_bytes);
    defer descriptor.deinit();

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, slot.principal, &epoch);

    const base = state.next_op_base;
    state.next_op_base += 4000;
    try saveJson(init, state_path, state);

    const caller_account = try x.records.hash("transit.grpc.tx.caller.account.v1", .{
        .scope = client.connection.scope,
        .pid = slot.actor.pid,
        .principal = client.connection.principal,
    });
    const endpoint: tx_grpc.grpc.Endpoint = .{
        .host = host,
        .address = "127.0.0.1",
        .port = port,
        .tls = true,
        .ca_file = ca_file,
        .timeout_ms = 240000,
    };
    const creds = [_]tx_grpc.Intent.Credential{
        .{ .binding = "peer", .version = 1, .metadata = "authorization", .file = "unused" },
    };
    var child_orig = parent_ord.original;
    child_orig.capture = op(client, base + 100);
    child_orig.parent = parent_ord.original.capture;

    const same_req: tx_grpc.Request = .{
        .method = "/test.Peer/Unary",
        .shape = .unary,
        .descriptor_digest = descriptor.digest,
        .metadata = &.{
            .{ .name = "authorization", .value = .{ .secret = .{ .binding = "peer", .version = 1 } } },
            .{ .name = "idempotency-key", .value = .{ .literal = idem_key } },
            .{ .name = "x-repeat", .value = .{ .literal = "first" } },
            .{ .name = "x-repeat", .value = .{ .literal = "second" } },
            .{ .name = "x-binary-bin", .value = .{ .literal = "\x00\xff" } },
        },
    };

    // 1. Non-retry followup reason (.reconcile) is refused by Policy.followup!
    try t.expectError(error.GrpcFollowupNotGranted, tx_grpc.Capture.prepareRequest(init.gpa, .{
        .client = client,
        .io = init.io,
        .account = caller_account,
        .namespace = 1,
        .base = base + 200,
        .stream = state.stream,
        .staging = state.staging,
        .original = child_orig,
        .endpoint_revision = 1,
        .endpoint = endpoint,
        .response_metadata = &.{ "x-repeat", "x-binary-bin" },
        .credentials = &creds,
        .retry_policy = .{ .id = 1, .revision = 1, .key_metadata = "idempotency-key" },
        .request = same_req,
        .messages = &.{raw_payload},
        .reconcile_before_ms = parent_ord.reconcile_before_ms,
        .followup = .{
            .root = parent_ord.original,
            .parent = parent_ord.original,
            .ordinal = 1,
            .reason = .reconcile,
            .policy_definition = child_orig.policy,
        },
    }));

    // 2. Changed batch bytes on a .retry followup is refused by Policy.followup!
    try t.expectError(error.GrpcRequestChanged, tx_grpc.Capture.prepareRequest(init.gpa, .{
        .client = client,
        .io = init.io,
        .account = caller_account,
        .namespace = 1,
        .base = base + 1200,
        .stream = state.stream,
        .staging = state.staging,
        .original = child_orig,
        .endpoint_revision = 1,
        .endpoint = endpoint,
        .response_metadata = &.{ "x-repeat", "x-binary-bin" },
        .credentials = &creds,
        .retry_policy = .{ .id = 1, .revision = 1, .key_metadata = "idempotency-key" },
        .request = same_req,
        .messages = &.{"changed-payload"},
        .reconcile_before_ms = parent_ord.reconcile_before_ms,
        .followup = .{
            .root = parent_ord.original,
            .parent = parent_ord.original,
            .ordinal = 1,
            .reason = .retry,
            .policy_definition = child_orig.policy,
        },
    }));

    try emitStdout(init, .{ .refusals_verified = true, .parent_order_id = parent_order_id });
}

fn commitRetryFollowup(
    init: std.process.Init,
    url: []const u8,
    state_path: []const u8,
    parent_order_id: u64,
    child_order_id: u64,
    payload_file: []const u8,
    idem_key: []const u8,
    ca_file: []const u8,
    host: []const u8,
    port: u16,
) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;
    const parent_ord = try findOrder(state, parent_order_id);
    const slot = &state.main_actor;
    const actor = slot.actor;

    const raw_payload = try std.Io.Dir.cwd().readFileAlloc(init.io, payload_file, arena.allocator(), .limited(65536));
    var descriptor = try tx_grpc.grpc.Descriptor.parse(init.gpa, descriptor_bytes);
    defer descriptor.deinit();

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, slot.principal, &epoch);

    const base = state.next_op_base;
    state.next_op_base += 5000;
    try saveJson(init, state_path, state);

    const trigger_text = try std.fmt.allocPrint(arena.allocator(), "create-rpc:{d}", .{child_order_id});
    const enq_op = op(client, base + 1);
    try enqueueCastTrigger(init, &arena, client, actor, enq_op, trigger_text);

    var child_orig = parent_ord.original;
    child_orig.capture = op(client, base + 100);
    child_orig.parent = parent_ord.original.capture;

    const endpoint: tx_grpc.grpc.Endpoint = .{
        .host = host,
        .address = "127.0.0.1",
        .port = port,
        .tls = true,
        .ca_file = ca_file,
        .timeout_ms = 240000,
    };
    const creds = [_]tx_grpc.Intent.Credential{
        .{ .binding = "peer", .version = 1, .metadata = "authorization", .file = "unused" },
    };
    const req: tx_grpc.Request = .{
        .method = "/test.Peer/Unary",
        .shape = .unary,
        .descriptor_digest = descriptor.digest,
        .metadata = &.{
            .{ .name = "authorization", .value = .{ .secret = .{ .binding = "peer", .version = 1 } } },
            .{ .name = "idempotency-key", .value = .{ .literal = idem_key } },
            .{ .name = "x-repeat", .value = .{ .literal = "first" } },
            .{ .name = "x-repeat", .value = .{ .literal = "second" } },
            .{ .name = "x-binary-bin", .value = .{ .literal = "\x00\xff" } },
        },
    };
    const caller_account = try x.records.hash("transit.grpc.tx.caller.account.v1", .{
        .scope = client.connection.scope,
        .pid = actor.pid,
        .principal = client.connection.principal,
    });
    const draft = try tx_grpc.Capture.prepareRequest(init.gpa, .{
        .client = client,
        .io = init.io,
        .account = caller_account,
        .namespace = 1,
        .base = base + 200,
        .stream = state.stream,
        .staging = state.staging,
        .original = child_orig,
        .endpoint_revision = 1,
        .endpoint = endpoint,
        .response_metadata = &.{ "x-repeat", "x-binary-bin" },
        .credentials = &creds,
        .retry_policy = .{ .id = 1, .revision = 1, .key_metadata = "idempotency-key" },
        .request = req,
        .messages = &.{raw_payload},
        .reconcile_before_ms = parent_ord.reconcile_before_ms,
        .followup = .{
            .root = parent_ord.original,
            .parent = parent_ord.original,
            .ordinal = 1,
            .reason = .retry,
            .policy_definition = child_orig.policy,
        },
    });
    try t.expect(draft.followup != null);

    // Commit child intent in an atomic Runner turn!
    const activation: p.Transaction.Execution = .{
        .realm = realm_id,
        .pid = actor.pid,
        .principal = slot.principal,
        .generation = slot.generation,
        .code = 1,
        .workload = null,
        .input = null,
    };
    var runner = try Runner.init(init.gpa, client, actor, activation);
    defer runner.deinit();
    var handler: OrderInitHandler = .{
        .actor = actor,
        .order_id = child_order_id,
        .method = "/test.Peer/Unary",
        .draft = draft,
    };
    for (0..8) |_| {
        const res = try runner.advance(.{ .context = &handler, .run = OrderInitHandler.run });
        if (res == .committed) break;
        if (res != .recovering) return error.UnexpectedActorOutcome;
    } else return error.CaptureWorkBudget;
    const intent = handler.emitted orelse return error.MissingEmittedIntent;

    // Release root's .caller hold now, WHILE child's .descendant hold is active, and
    // prove root Retirement REFUSES with error.ExchangeHeld until child settles!
    var holder_epoch: ?u64 = null;
    const holder_client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, parent_ord.caller_hold.principal, &holder_epoch);
    const holder_account = try x.records.hash("transit.grpc.tx.caller.account.v1", .{
        .scope = holder_client.connection.scope,
        .pid = actor.pid,
        .principal = holder_client.connection.principal,
    });
    var holds = Holds.init(init.gpa, holder_client);
    defer holds.deinit();
    try tx_grpc.Capture.runHoldStep(&holds, .{
        .definition = g.current_definition,
        .original = parent_ord.original,
        .key = try Store.key(holder_client.connection, holder_account, op(holder_client, base + 3000)),
        .namespace = 1,
        .base = base + 3000,
        .work = .{ .release = .{
            .token = parent_ord.caller_hold,
            .holder = actor.pid,
        } },
    });

    var premature_ret = Retirement.init(init.gpa, client);
    defer premature_ret.deinit();
    const premature_key = try premature_ret.stage(.{
        .definition = g.current_definition,
        .original = parent_ord.original,
        .key = try Store.key(client.connection, caller_account, op(client, base + 3500)),
        .namespace = 1,
        .base = base + 3500,
        .limit = 32,
    });
    try t.expectError(error.ExchangeDependency, premature_ret.step(premature_key));

    var orders_list: std.ArrayList(SavedOrder) = .empty;
    try orders_list.appendSlice(arena.allocator(), state.orders);
    try orders_list.append(arena.allocator(), .{
        .order_id = child_order_id,
        .actor_kind = .main,
        .original = child_orig,
        .request_seal = draft.request_seal,
        .caller_hold = draft.caller_hold,
        .correlation = intent.correlation,
        .endpoint_revision = 1,
        .reconcile_before_ms = parent_ord.reconcile_before_ms,
    });
    state.orders = orders_list.items;
    try saveJson(init, state_path, state);
    try emitStdout(init, .{
        .committed = true,
        .parent_order_id = parent_order_id,
        .child_order_id = child_order_id,
        .correlation = intent.correlation,
        .descendant_hold = draft.followup.?.lineage.hold.operation,
        .root_retirement_blocked_by_descendant = true,
    });
}

fn verifyRollbackAborted(init: std.process.Init, url: []const u8, state_path: []const u8, order_id: u64) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;
    const slot = &state.rollback_actor;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, slot.principal, &epoch);
    const actor = slot.actor;
    const activation: p.Transaction.Execution = .{
        .realm = realm_id,
        .pid = actor.pid,
        .principal = slot.principal,
        .generation = slot.generation,
        .code = 1,
        .workload = null,
        .input = null,
    };
    var runner = try Runner.init(init.gpa, client, actor, activation);
    defer runner.deinit();
    const Dummy = struct {
        fn run(_: *anyopaque, _: *s.Turn) !void {
            return error.ShouldNotRunDuringRecovery;
        }
    };
    var dummy: u8 = 0;
    for (0..8) |_| {
        const res = try runner.advance(.{ .context = &dummy, .run = Dummy.run });
        if (res == .blocked) break;
        if (res != .recovering) return error.UnexpectedRollbackRecovery;
    } else return error.CaptureWorkBudget;

    for ([_][]const u8{ "id", "phase", "method", "blob", "digest" }) |suffix| {
        const key = try std.fmt.allocPrint(arena.allocator(), "rpc:{d}:{s}", .{ order_id, suffix });
        const read = (try KV.apply(&arena, client, .{ .get = .{ .object = actor.state.object, .key = key } })).value;
        try t.expect(read.value == null);
    }
    try t.expectEqual(@as(u64, 0), (try Stream.apply(&arena, client, .{ .observe = actor.journal })).cut.next);
    try t.expectEqual(@as(u64, 0), (try Queue.apply(&arena, client, .{ .observe = actor.outbox })).cut.next);
    try emitStdout(init, .{ .aborted_verified = true, .order_id = order_id });
}

const ReplyConsumeHandler = struct {
    result_alloc: std.mem.Allocator,
    actor: Actor.Declaration,
    saved_order: SavedOrder,
    expected_disposition: tx_grpc.Intent.Disposition,
    completion: ?tx_grpc.Intent.Completion = null,

    fn run(raw: *anyopaque, turn: *s.Turn) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        const env = turn.context.envelope orelse return error.MissingReplyEnvelope;
        try t.expectEqual(Envelope.Kind.reply, env.kind);
        try t.expectEqual(self.saved_order.correlation, env.correlation);

        const parsed = try tx_grpc.Intent.Completion.decodeOwned(self.result_alloc, turn.input);
        const comp = parsed.value;
        try t.expectEqual(self.expected_disposition, comp.disposition);
        try t.expectEqualDeep(self.saved_order.original.capture, comp.capture);
        try t.expectEqual(self.saved_order.correlation, comp.correlation);

        const expected_blob = deterministicBlob(self.saved_order.order_id);
        const expected_digest = x.records.digest(&expected_blob);
        const kv_phase = (try turn.get(try std.fmt.allocPrint(turn.allocator, "rpc:{d}:phase", .{self.saved_order.order_id}))).?;
        try t.expectEqualStrings("pending_grpc", kv_phase);
        const kv_blob = (try turn.get(try std.fmt.allocPrint(turn.allocator, "rpc:{d}:blob", .{self.saved_order.order_id}))).?;
        try t.expectEqualSlices(u8, &expected_blob, kv_blob);
        const kv_digest = (try turn.get(try std.fmt.allocPrint(turn.allocator, "rpc:{d}:digest", .{self.saved_order.order_id}))).?;
        try t.expectEqualSlices(u8, &expected_digest, kv_digest);

        const row = (try turn.readTable(&.{.{ .value = .{ .atom = .{ .signed = @intCast(self.saved_order.order_id) } } }})).?;
        try t.expectEqualStrings("pending_grpc", row[1].value.atom.bytes);
        try t.expectEqualSlices(u8, &expected_blob, row[2].value.atom.bytes);

        const settled_status = try std.fmt.allocPrint(turn.allocator, "settled:{s}", .{@tagName(comp.disposition)});
        try turn.put(try std.fmt.allocPrint(turn.allocator, "rpc:{d}:phase", .{self.saved_order.order_id}), settled_status);
        const upd_sql = try std.fmt.allocPrint(
            turn.allocator,
            "UPDATE {s} SET status = $2 WHERE id = $1",
            .{self.actor.table_name.slice()},
        );
        try turn.table(upd_sql, &.{
            .{ .signed = @intCast(self.saved_order.order_id) },
            .{ .bytes = settled_status },
        });
        try turn.journal(try std.fmt.allocPrint(turn.allocator, "rpc-settled:{d}:{s}", .{ self.saved_order.order_id, @tagName(comp.disposition) }));
        self.completion = comp;
    }
};

fn consumeReply(
    init: std.process.Init,
    url: []const u8,
    state_path: []const u8,
    order_id: u64,
    expected_disp_str: []const u8,
) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;
    const saved_order = try findOrder(state, order_id);
    const slot = &state.main_actor;
    const expected_disp = std.meta.stringToEnum(tx_grpc.Intent.Disposition, expected_disp_str) orelse return error.InvalidDisposition;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, slot.principal, &epoch);
    const actor = slot.actor;
    const activation: p.Transaction.Execution = .{
        .realm = realm_id,
        .pid = actor.pid,
        .principal = slot.principal,
        .generation = slot.generation,
        .code = 1,
        .workload = null,
        .input = null,
    };
    var runner = try Runner.init(init.gpa, client, actor, activation);
    defer runner.deinit();
    var handler: ReplyConsumeHandler = .{
        .result_alloc = arena.allocator(),
        .actor = actor,
        .saved_order = saved_order,
        .expected_disposition = expected_disp,
    };
    for (0..8) |_| {
        const res = try runner.advance(.{ .context = &handler, .run = ReplyConsumeHandler.run });
        if (res == .committed) break;
        if (res != .recovering) return error.UnexpectedReplyTurnOutcome;
    } else return error.CaptureWorkBudget;

    try t.expectEqual(.idle, try runner.advance(.{ .context = &handler, .run = ReplyConsumeHandler.run }));

    const phase_key = try std.fmt.allocPrint(arena.allocator(), "rpc:{d}:phase", .{order_id});
    const phase_read = (try KV.apply(&arena, client, .{ .get = .{ .object = actor.state.object, .key = phase_key } })).value;
    const expected_phase = try std.fmt.allocPrint(arena.allocator(), "settled:{s}", .{expected_disp_str});
    try t.expectEqualStrings(expected_phase, phase_read.value.?.value.atom.bytes);

    const comp = handler.completion.?;
    try emitStdout(init, .{
        .consumed = true,
        .order_id = order_id,
        .correlation = comp.correlation,
        .disposition = @tagName(comp.disposition),
        .effect = comp.effect,
        .attempt = comp.attempt,
        .status = comp.status,
        .sent_messages = comp.sent_messages,
        .received_messages = comp.received_messages,
        .diagnostic = comp.diagnostic,
    });
}

fn retireAcrossPrincipals(
    init: std.process.Init,
    wire: *c.client.Client,
    state: FixtureState,
    original: x.records.Original,
    base: u64,
) !void {
    for ([_]u64{ worker_1_principal, worker_2_principal }, 0..) |princ, idx| {
        var ep: ?u64 = null;
        const cl = try makeClient(init.gpa, wire, state.bootstrap.catalog, princ, &ep);
        const acc = try x.records.hash("transit.grpc.tx.caller.account.v1", .{
            .scope = cl.connection.scope,
            .pid = state.main_actor.actor.pid,
            .principal = princ,
        });
        const off = base + @as(u64, @intCast(idx)) * 400;
        var ret = Retirement.init(init.gpa, cl);
        defer ret.deinit();
        const ret_key = try ret.stage(.{
            .definition = g.current_definition,
            .original = original,
            .key = try Store.key(cl.connection, acc, op(cl, off)),
            .namespace = 1,
            .base = off,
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
            switch (res) {
                .pending => {},
                .complete => break,
                .aborted => return error.UnexpectedAbortedRetirement,
            }
        } else return error.CaptureWorkBudget;
    }
}

fn replayAndRetire(
    init: std.process.Init,
    url: []const u8,
    state_path: []const u8,
    order_id: u64,
    expected_status: u32,
    expected_received: u32,
    expected_sha256_hex: []const u8,
) !void {
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;
    const saved_order = try findOrder(state, order_id);
    const slot = &state.main_actor;

    var expected_sha: [32]u8 = undefined;
    _ = try std.fmt.hexToBytes(&expected_sha, expected_sha256_hex);

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, slot.principal, &epoch);

    const base = state.next_op_base;
    state.next_op_base += 5000;
    try saveJson(init, state_path, state);

    const caller_account = try x.records.hash("transit.grpc.tx.caller.account.v1", .{
        .scope = client.connection.scope,
        .pid = slot.actor.pid,
        .principal = client.connection.principal,
    });

    const summary = try tx_grpc.Replay.readExchange(
        init.gpa,
        client,
        caller_account,
        1,
        base,
        saved_order.original,
        expected_status,
        .captured,
    );
    try t.expectEqual(expected_status, summary.completion.status);
    try t.expectEqual(expected_received, summary.completion.received_messages);
    try t.expectEqualDeep(expected_sha, summary.messages_sha256);
    try t.expectEqual(@as(u32, 1), summary.omission.request_secrets);
    try t.expect(summary.omission.response_fields >= 1);

    try t.expectError(error.GrpcReplayGap, tx_grpc.Replay.readExchange(
        init.gpa,
        client,
        caller_account,
        1,
        base + 800,
        saved_order.original,
        expected_status,
        .require_unredacted,
    ));

    var holder_epoch: ?u64 = null;
    const holder_client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, saved_order.caller_hold.principal, &holder_epoch);
    const holder_account = try x.records.hash("transit.grpc.tx.caller.account.v1", .{
        .scope = holder_client.connection.scope,
        .pid = slot.actor.pid,
        .principal = holder_client.connection.principal,
    });
    var holds = Holds.init(init.gpa, holder_client);
    defer holds.deinit();
    try tx_grpc.Capture.runHoldStep(&holds, .{
        .definition = g.current_definition,
        .original = saved_order.original,
        .key = try Store.key(holder_client.connection, holder_account, op(holder_client, base + 1600)),
        .namespace = 1,
        .base = base + 1600,
        .work = .{ .release = .{
            .token = saved_order.caller_hold,
            .holder = slot.actor.pid,
        } },
    });

    try retireAcrossPrincipals(init, &wire, state, saved_order.original, base + 2000);

    var verify_store = Store.init(init.gpa, client);
    defer verify_store.deinit();
    const retired_st = (try verify_store.stateSnapshot(saved_order.original)).?.state;
    try t.expect(retired_st.model.retired);
    try t.expectEqual(retired_st.model.request.chunks, retired_st.cleaned_request);
    try t.expectEqual(retired_st.model.response.chunks, retired_st.cleaned_response);

    try t.expectError(error.ExchangeRetired, tx_grpc.Replay.readExchange(
        init.gpa,
        client,
        caller_account,
        1,
        base + 3000,
        saved_order.original,
        expected_status,
        .captured,
    ));

    try emitStdout(init, .{
        .replayed = true,
        .retired = true,
        .order_id = order_id,
        .status = summary.completion.status,
        .received_messages = summary.completion.received_messages,
    });
}

fn replayOnly(
    init: std.process.Init,
    url: []const u8,
    state_path: []const u8,
    order_id: u64,
    expected_status: u32,
    expected_received: u32,
    expected_sha256_hex: []const u8,
) !void {
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;
    const saved_order = try findOrder(state, order_id);
    const slot = &state.main_actor;

    var expected_sha: [32]u8 = undefined;
    _ = try std.fmt.hexToBytes(&expected_sha, expected_sha256_hex);

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, slot.principal, &epoch);

    const base = state.next_op_base;
    state.next_op_base += 1000;
    try saveJson(init, state_path, state);

    const caller_account = try x.records.hash("transit.grpc.tx.caller.account.v1", .{
        .scope = client.connection.scope,
        .pid = slot.actor.pid,
        .principal = client.connection.principal,
    });

    const summary = try tx_grpc.Replay.readExchange(
        init.gpa,
        client,
        caller_account,
        1,
        base,
        saved_order.original,
        expected_status,
        .captured,
    );
    try t.expectEqual(expected_status, summary.completion.status);
    try t.expectEqual(expected_received, summary.completion.received_messages);
    try t.expectEqualDeep(expected_sha, summary.messages_sha256);
    try t.expectEqual(@as(u32, 1), summary.omission.request_secrets);

    try emitStdout(init, .{
        .replayed = true,
        .order_id = order_id,
        .status = summary.completion.status,
        .received_messages = summary.completion.received_messages,
    });
}

fn retireOnly(init: std.process.Init, url: []const u8, state_path: []const u8, order_id: u64) !void {
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;
    const saved_order = try findOrder(state, order_id);

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 30000;

    const base = state.next_op_base;
    state.next_op_base += 2000;
    try saveJson(init, state_path, state);

    try retireAcrossPrincipals(init, &wire, state, saved_order.original, base);

    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, state.main_actor.principal, &epoch);
    var verify_store = Store.init(init.gpa, client);
    defer verify_store.deinit();
    const retired_st = (try verify_store.stateSnapshot(saved_order.original)).?.state;
    try t.expect(retired_st.model.retired);
    try t.expectEqual(retired_st.model.request.chunks, retired_st.cleaned_request);
    try t.expectEqual(retired_st.model.response.chunks, retired_st.cleaned_response);

    try emitStdout(init, .{ .retired = true, .order_id = order_id });
}

fn inspectCapture(init: std.process.Init, url: []const u8, state_path: []const u8, which: []const u8, order_id: u64) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;
    const saved_order = try findOrder(state, order_id);
    const slot = try selectSlot(&state, which);

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, slot.principal, &epoch);

    var store = Store.init(init.gpa, client);
    defer store.deinit();
    const st = (try store.stateSnapshot(saved_order.original)) orelse return error.ExchangeUnavailable;
    const hd = (try store.snapshot(saved_order.original)) orelse return error.ExchangeUnavailable;
    const failure = try Lifecycle.readFailure(&arena, client, saved_order.original);

    var effect_phase: ?[]const u8 = null;
    var effect_id: ?u64 = null;
    var effect_attempt: ?u64 = null;
    if (st.state.model.pending) |pend| {
        const eff_res = try wire.query(.{
            .realm = realm_id,
            .principal = slot.principal,
            .kind = .{ .effect_admission = .{ .pid = saved_order.original.caller, .key = pend.commitment.key } },
        }, client.key);
        if (eff_res.body.effect_admission) |eff| {
            effect_phase = @tagName(eff.phase);
            effect_id = eff.id;
            effect_attempt = eff.attempt;
        }
    }

    try emitStdout(init, .{
        .order_id = order_id,
        .capture = saved_order.original.capture.operation,
        .has_pending = st.state.model.pending != null,
        .admitted_effect = if (st.state.model.admitted) |adm| adm.effect else @as(?u64, null),
        .acknowledged = st.state.model.acknowledged,
        .attempt = if (st.state.model.attempt) |att| att.attempt else @as(?u64, null),
        .has_response_seal = hd.head.response_seal != null,
        .outcome = if (st.state.model.outcome) |out| @tagName(out.disposition) else @as(?[]const u8, null),
        .completed = st.state.model.completed,
        .retired = st.state.model.retired,
        .effect_phase = effect_phase,
        .effect_id = effect_id,
        .effect_attempt = effect_attempt,
        .failure = failure,
    });
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) return error.InvalidArgument;
    const cmd = args[1];
    if (std.mem.eql(u8, cmd, "bootstrap-authority")) {
        if (args.len != 9) return error.InvalidArgument;
        return bootstrapAuthority(init, args[2], args[3], args[4], args[5], args[6], args[7], args[8]);
    }
    if (std.mem.eql(u8, cmd, "provision-objects")) {
        if (args.len != 5) return error.InvalidArgument;
        return provisionObjects(init, args[2], args[3], args[4]);
    }
    if (std.mem.eql(u8, cmd, "own")) {
        if (args.len != 6) return error.InvalidArgument;
        return rotateOwner(init, args[2], args[3], args[4], try std.fmt.parseInt(u64, args[5], 10));
    }
    if (std.mem.eql(u8, cmd, "terminate")) {
        if (args.len != 5) return error.InvalidArgument;
        return terminateActor(init, args[2], args[3], args[4]);
    }
    if (std.mem.eql(u8, cmd, "commit-call")) {
        if (args.len != 16 and args.len != 17) return error.InvalidArgument;
        return commitCall(
            init,
            args[2],
            args[3],
            args[4],
            try std.fmt.parseInt(u64, args[5], 10),
            args[6],
            args[7],
            args[8],
            args[9],
            args[10],
            try std.fmt.parseInt(u64, args[11], 10),
            args[12],
            args[13],
            args[14],
            try std.fmt.parseInt(u16, args[15], 10),
            if (args.len == 17) args[16] else null,
        );
    }
    if (std.mem.eql(u8, cmd, "verify-rollback")) {
        if (args.len != 5) return error.InvalidArgument;
        return verifyRollbackAborted(init, args[2], args[3], try std.fmt.parseInt(u64, args[4], 10));
    }
    if (std.mem.eql(u8, cmd, "check-followup-refusals")) {
        if (args.len != 10) return error.InvalidArgument;
        return checkFollowupRefusals(
            init,
            args[2],
            args[3],
            try std.fmt.parseInt(u64, args[4], 10),
            args[5],
            args[6],
            args[7],
            args[8],
            try std.fmt.parseInt(u16, args[9], 10),
        );
    }
    if (std.mem.eql(u8, cmd, "commit-retry-followup")) {
        if (args.len != 11) return error.InvalidArgument;
        return commitRetryFollowup(
            init,
            args[2],
            args[3],
            try std.fmt.parseInt(u64, args[4], 10),
            try std.fmt.parseInt(u64, args[5], 10),
            args[6],
            args[7],
            args[8],
            args[9],
            try std.fmt.parseInt(u16, args[10], 10),
        );
    }
    if (std.mem.eql(u8, cmd, "consume-reply")) {
        if (args.len != 6) return error.InvalidArgument;
        return consumeReply(init, args[2], args[3], try std.fmt.parseInt(u64, args[4], 10), args[5]);
    }
    if (std.mem.eql(u8, cmd, "replay-and-retire")) {
        if (args.len != 8) return error.InvalidArgument;
        return replayAndRetire(
            init,
            args[2],
            args[3],
            try std.fmt.parseInt(u64, args[4], 10),
            try std.fmt.parseInt(u32, args[5], 10),
            try std.fmt.parseInt(u32, args[6], 10),
            args[7],
        );
    }
    if (std.mem.eql(u8, cmd, "replay-only")) {
        if (args.len != 8) return error.InvalidArgument;
        return replayOnly(
            init,
            args[2],
            args[3],
            try std.fmt.parseInt(u64, args[4], 10),
            try std.fmt.parseInt(u32, args[5], 10),
            try std.fmt.parseInt(u32, args[6], 10),
            args[7],
        );
    }
    if (std.mem.eql(u8, cmd, "retire-only")) {
        if (args.len != 5) return error.InvalidArgument;
        return retireOnly(init, args[2], args[3], try std.fmt.parseInt(u64, args[4], 10));
    }
    if (std.mem.eql(u8, cmd, "inspect-capture")) {
        if (args.len != 6) return error.InvalidArgument;
        return inspectCapture(init, args[2], args[3], args[4], try std.fmt.parseInt(u64, args[5], 10));
    }
    return error.InvalidCommand;
}
