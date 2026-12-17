//! Installed multi-service `transit server` activation, QueueWait, active-slot
//! saturation, multi-page `"HTAC"` recovery, and reserved control-capacity proof
//! across `observer`, `lifecycle`, `http_worker`, `grpc_worker` (unary + Arrow
//! Flight `DoGet`), and `query_worker` with `external.courier = false`.
const std = @import("std");
const t = std.testing;
const tx_http = @import("transit_station_http_transactional");
const tx_flight = @import("transit_station_flight_transactional");
const tx_grpc = tx_flight.rpc;
const tx_query = @import("transit_query_transactional");
const descriptor_bytes = @embedFile("grpc_descriptor");

const x = tx_http.storage;
const s = tx_http.station;
const c = x.data.catalog;
const p = c.protocol;
const d = p.DataLifecycle;
const g = p.Growth;
const f = c.fuze;
const w = c.DirectTableProtocol;
const a = tx_flight.flight.query.fuze.arrow;

const retained = tx_query.retained;
const r = retained.Records;
const Staging = retained.StreamStaging;
const Upload = retained.Upload;
const Pin = retained.Pin;
const Capture = retained.Capture;
const Result = retained.Result;
const Command = tx_query.Command;

const Store = x.Store;
const Holds = x.Holds;
const Actor = s.Actor;
const Runner = s.Runner;
const Envelope = s.Envelope;
const RawKV = c.DirectKVClient;
const Stream = c.DirectStreamClient;
const RawQueue = c.DirectQueueClient;

fn isHttpCapacity(client: c.DirectTableClient, err: anyerror) bool {
    return err == error.AuthorityUnavailable or
        client.service.contended(err) or
        client.authority.contended(err) or
        (c.client.Client.unavailable(err) and err != error.AuthorityTransportDenied);
}

fn CallReturn(comptime func: anytype) type {
    const Return = @typeInfo(@TypeOf(func)).@"fn".return_type.?;
    return switch (@typeInfo(Return)) {
        .error_union => |eu| eu.payload,
        else => Return,
    };
}

fn sleepCapacity(io: std.Io, attempt: usize) !void {
    const ms: u32 = @min(@as(u32, 200), 25 + @as(u32, @intCast(attempt)) * 15);
    try io.sleep(.fromMilliseconds(ms), .awake);
}

fn retryCapacity(
    io: std.Io,
    client: c.DirectTableClient,
    comptime func: anytype,
    args: std.meta.ArgsTuple(@TypeOf(func)),
) !CallReturn(func) {
    var last_err: anyerror = error.AuthorityUnavailable;
    for (0..32) |attempt| {
        if (@call(.auto, func, args)) |res| return res else |err| {
            if (!isHttpCapacity(client, err)) return err;
            last_err = err;
            try sleepCapacity(io, attempt);
        }
    }
    return last_err;
}

fn advanceUntil(
    io: std.Io,
    client: c.DirectTableClient,
    runner: *Runner,
    handler: Runner.Handler,
    expected: Runner.Result,
) !void {
    for (0..32) |attempt| {
        const res = runner.advance(handler) catch |err| {
            if (!isHttpCapacity(client, err)) return err;
            try sleepCapacity(io, attempt);
            continue;
        };
        if (res == .recovering or (expected == .committed and res == .idle)) {
            if (res == .idle) try sleepCapacity(io, attempt);
            continue;
        }
        try t.expectEqual(expected, res);
        return;
    }
    return error.RunnerAdvanceBudgetExhausted;
}

const KV = struct {
    pub const prepareDeclaration = RawKV.prepareDeclaration;
    pub const prepareMutation = RawKV.prepareMutation;
    pub const closeOriginalCapture = RawKV.closeOriginalCapture;

    pub fn apply(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, action: RawKV.Action) !RawKV.Result {
        var last_err: anyerror = error.AuthorityUnavailable;
        for (0..32) |attempt| {
            if (RawKV.apply(arena, client, action)) |res| return res else |err| {
                if (!isHttpCapacity(client, err)) return err;
                last_err = err;
                try sleepCapacity(client.service.http.io, attempt);
            }
        }
        return last_err;
    }
};

const Queue = struct {
    pub fn apply(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, action: RawQueue.Action) !RawQueue.Result {
        if (action == .wait) return RawQueue.apply(arena, client, action);
        for (0..256) |_| {
            var last_err: anyerror = error.AuthorityUnavailable;
            const res = blk: {
                for (0..32) |attempt| {
                    if (RawQueue.apply(arena, client, action)) |val| break :blk val else |err| {
                        if (!isHttpCapacity(client, err)) return err;
                        last_err = err;
                        try sleepCapacity(client.service.http.io, attempt);
                    }
                }
                return last_err;
            };
            if (res == .recovering) continue;
            return res;
        }
        return error.AuthorityUnavailable;
    }
};

const realm_id: u64 = 78;
const courier_principal: u64 = 22;
const registrar_principal: u64 = 26;

const obs_principal: u64 = 201;
const life_principal: u64 = 202;
const http_principal: u64 = 203;
const grpc_principal: u64 = 204;
const query_worker_principal: u64 = 205;
const query_owner_principal: u64 = 206;
const query_requester_principal: u64 = 207;
const flight_principal: u64 = 208;
const child_worker_principal: u64 = 209;

fn principalKey(principal: u64) !p.Ed25519.KeyPair {
    const byte: u8 = @intCast((principal & 0x7f) + 37);
    return p.Ed25519.KeyPair.generateDeterministic(@splat(byte));
}

const RootAdmin = struct {
    client: *c.client.Client,
    root_key: p.Ed25519.KeyPair,

    fn nextSeq(self: *RootAdmin) !u64 {
        var last_err: anyerror = error.AuthorityUnavailable;
        for (0..8) |_| {
            if (self.client.query(.{ .realm = realm_id, .principal = 0, .kind = .capabilities }, self.root_key)) |res| {
                return res.principal_sequence + 1;
            } else |err| {
                if (err != error.AuthorityUnavailable and !c.client.Client.unavailable(err)) return err;
                last_err = err;
                try self.client.http.io.sleep(.fromMilliseconds(25), .awake);
            }
        }
        return last_err;
    }

    fn submit(self: *RootAdmin, cmd: g.Command) !u64 {
        const seq = try self.nextSeq();
        const signed = try g.sign(.{ .realm = realm_id, .principal = 0, .sequence = seq, .command = cmd }, self.root_key);
        var last_err: anyerror = error.AuthorityUnavailable;
        for (0..8) |_| {
            if (self.client.submit(signed)) |res| return res.position else |err| {
                if (err != error.AuthorityUnavailable and !c.client.Client.unavailable(err)) return err;
                last_err = err;
                try self.client.http.io.sleep(.fromMilliseconds(25), .awake);
            }
        }
        return last_err;
    }

    fn query(self: *RootAdmin, q: @FieldType(p.Authorization.Query, "kind")) !g.Response {
        var last_err: anyerror = error.AuthorityUnavailable;
        for (0..8) |_| {
            if (self.client.query(.{
                .realm = realm_id,
                .principal = 0,
                .kind = .{ .authorization = .{ .kind = q } },
            }, self.root_key)) |res| return res else |err| {
                if (err != error.AuthorityUnavailable and !c.client.Client.unavailable(err)) return err;
                last_err = err;
                try self.client.http.io.sleep(.fromMilliseconds(25), .awake);
            }
        }
        return last_err;
    }

    fn change(self: *RootAdmin, action: p.Authorization.Action) !?u64 {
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

    fn bootstrapCatalog(
        self: *RootAdmin,
        registrar_key: p.Ed25519.KeyPair,
        role_owner: u64,
        db_name: []const u8,
    ) !c.DirectCatalog.Configuration {
        _ = try self.submit(.{ .create_principal = .{
            .subject = registrar_principal,
            .public_key = registrar_key.public_key.toBytes(),
            .permissions = p.permission(.inspect),
        } });
        const audience_pid = try self.submit(.{ .spawn = .{} });
        const lifetime_res = try self.submit(.{ .create_resource = .{ .writer = audience_pid } });
        const scope: d.Scope = .{ .realm = realm_id, .resource = lifetime_res, .catalog = 1 };
        const tables = c.TableAuthority;

        const db_domain = (try self.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.database) } })).?;
        const schema_domain = (try self.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.schema) } })).?;
        const table_domain = (try self.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.table) } })).?;
        const stream_domain = (try self.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.stream) } })).?;
        const queue_domain = (try self.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.queue) } })).?;
        const kv_domain = (try self.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.kv) } })).?;
        const conn_domain = (try self.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.connection) } })).?;
        const src_domain = (try self.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.source) } })).?;
        const sink_domain = (try self.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.sink) } })).?;

        const db_obj = (try self.change(.{ .register_object = .{ .domain = db_domain, .owner = role_owner, .binding = try tables.binding(scope, .database, 0) } })).?;
        const schema_obj = (try self.change(.{ .register_object = .{ .domain = schema_domain, .owner = role_owner, .schema = tables.reference(db_obj), .binding = try tables.binding(scope, .schema, 1) } })).?;

        return .{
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
            .database_name = try .init(db_name),
            .initial_schema_name = try .init("public"),
        };
    }
};

fn op(client: c.DirectTableClient, id: u64) d.Operation {
    return .{
        .scope = client.connection.scope,
        .principal = client.connection.principal,
        .operation = id,
    };
}

fn obj(client: c.DirectTableClient, id: u64) d.Object {
    return .{
        .scope = client.connection.scope,
        .branch = client.connection.branch,
        .object = id,
    };
}

fn uninstalledDef(client: c.DirectTableClient, id: u64) d.Definition {
    return .{
        .object = obj(client, id),
        .revision = 1,
        .digest = @splat(@intCast(id & 0xff)),
    };
}

fn authClient(client: c.DirectTableClient) c.client.AuthorizationClient {
    return .{
        .transport = client.authority,
        .realm = client.connection.scope.realm,
        .principal = client.connection.principal,
        .role = client.connection.role,
        .key = client.key,
    };
}

fn makeClient(
    allocator: std.mem.Allocator,
    wire: *c.client.Client,
    cat: c.DirectCatalog.Configuration,
    principal: u64,
    epoch: *?u64,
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
        .key = try principalKey(principal),
        .observed_epoch = epoch,
    };
}

fn grantDataObject(
    admin: *RootAdmin,
    cat: c.DirectCatalog.Configuration,
    kind: c.TableAuthority.Kind,
    domain: u64,
    object_id: u64,
    grantee: u64,
    privs: u64,
) !void {
    const binding = try c.TableAuthority.binding(cat.scope, kind, object_id);
    const target = (try admin.query(.{ .binding = .{ .domain = domain, .key = binding } })).body.authorization.body.binding orelse return error.MissingDataAuthority;
    _ = try admin.change(.{ .grant = .{
        .object = target.reference,
        .grantee = grantee,
        .privileges = privs,
    } });
}

fn grantAuthId(admin: *RootAdmin, auth_id: u64, grantee: u64, privs: u64) !void {
    _ = try admin.change(.{ .grant = .{
        .object = c.TableAuthority.reference(auth_id),
        .grantee = grantee,
        .privileges = privs,
    } });
}

const BootstrapState = struct {
    definition: g.Definition,
    catalog: c.DirectCatalog.Configuration,
    root_seed_file: []const u8,
    obs_seed_file: []const u8,
    life_seed_file: []const u8,
    http_seed_file: []const u8,
    grpc_seed_file: []const u8,
    flight_seed_file: []const u8,
    query_worker_seed_file: []const u8,
    query_owner_seed_file: []const u8,
    query_requester_seed_file: []const u8,
    role_obs: u64,
    role_life: u64,
    role_http: u64,
    role_grpc: u64,
    role_flight: u64,
    role_query_worker: u64,
    role_query_owner: u64,
    role_query_requester: u64,
    role_child_worker: u64,
};

const SavedBatchCall = struct {
    original: x.records.Original,
    request_seal: x.records.Seal,
    caller_hold: d.Operation,
    correlation: u64,
};

const FixtureState = struct {
    definition: g.Definition,
    bootstrap: BootstrapState,
    timers_queue: p.StreamQueue.Partition,
    supervisor_actor: Actor.Declaration,
    child_actor: Actor.Declaration,
    http_actor: Actor.Declaration,
    http_metadata: d.Definition,
    http_staging: d.Definition,
    http_stream: c.DirectLog.Definition,
    grpc_actor: Actor.Declaration,
    grpc_metadata: d.Definition,
    grpc_staging: d.Definition,
    grpc_stream: c.DirectLog.Definition,
    flight_actor: Actor.Declaration,
    flight_metadata: d.Definition,
    flight_staging: d.Definition,
    flight_stream: c.DirectLog.Definition,
    query_storage: r.Storage,
    query_work_queue: p.StreamQueue.Partition,
    query_reply_inbox: p.StreamQueue.Partition,
    query_account: [32]u8,
    query_worker_pid: u64,
    query_caller_pid: u64,
    waiter_limit_queue: p.StreamQueue.Partition,
    next_op_base: u64,
    batch_calls: []const SavedBatchCall = &.{},
};

fn saveJson(init: std.process.Init, path: []const u8, value: anytype) !void {
    const bytes = try p.Json.valueAlloc(init.gpa, value);
    defer init.gpa.free(bytes);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = bytes });
}

fn loadJson(comptime T: type, init: std.process.Init, path: []const u8) !std.json.Parsed(T) {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, path, init.gpa, .limited(8 * 1024 * 1024));
    defer init.gpa.free(bytes);
    return p.Json.parseFromSliceOwned(T, init.gpa, bytes);
}

fn emitStdout(init: std.process.Init, value: anytype) !void {
    var buf: [4096]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(init.io, &buf);
    try std.json.Stringify.value(value, .{}, &out.interface);
    try out.interface.writeByte('\n');
    try out.interface.flush();
}

fn writeSeedFile(init: std.process.Init, dir: []const u8, name: []const u8, principal: u64) ![]u8 {
    const path = try std.fmt.allocPrint(init.gpa, "{s}/{s}.seed", .{ dir, name });
    const key = try principalKey(principal);
    try std.Io.Dir.cwd().writeFile(init.io, .{
        .sub_path = path,
        .data = &std.fmt.bytesToHex(key.secret_key.seed(), .lower),
    });
    return path;
}

fn bootstrapAuthority(
    init: std.process.Init,
    url: []const u8,
    root_seed_file: []const u8,
    registrar_seed_file: []const u8,
    seeds_dir: []const u8,
    table_json_out: []const u8,
    boot_json_out: []const u8,
) !void {
    const root_key = try c.client.readKey(init.gpa, init.io, root_seed_file);
    const registrar_key = try c.client.readKey(init.gpa, init.io, registrar_seed_file);

    const obs_seed = try writeSeedFile(init, seeds_dir, "observer", obs_principal);
    defer init.gpa.free(obs_seed);
    const life_seed = try writeSeedFile(init, seeds_dir, "lifecycle", life_principal);
    defer init.gpa.free(life_seed);
    const http_seed = try writeSeedFile(init, seeds_dir, "http-worker", http_principal);
    defer init.gpa.free(http_seed);
    const grpc_seed = try writeSeedFile(init, seeds_dir, "grpc-worker", grpc_principal);
    defer init.gpa.free(grpc_seed);
    const flight_seed = try writeSeedFile(init, seeds_dir, "flight-worker", flight_principal);
    defer init.gpa.free(flight_seed);
    const qw_seed = try writeSeedFile(init, seeds_dir, "query-worker", query_worker_principal);
    defer init.gpa.free(qw_seed);
    const qo_seed = try writeSeedFile(init, seeds_dir, "query-owner", query_owner_principal);
    defer init.gpa.free(qo_seed);
    const qr_seed = try writeSeedFile(init, seeds_dir, "query-requester", query_requester_principal);
    defer init.gpa.free(qr_seed);

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;

    // Prove courier (principal 22) is completely unprovisioned.
    const fake_courier = try p.Ed25519.KeyPair.generateDeterministic(@splat(99));
    try t.expectError(error.AccessDenied, wire.query(.{
        .realm = realm_id,
        .principal = courier_principal,
        .kind = .delivery,
    }, fake_courier));

    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };
    const role_obs = (try admin.change(.{ .create_role = .{ .name = try .init("sa_obs"), .login = true } })).?;
    const role_life = (try admin.change(.{ .create_role = .{ .name = try .init("sa_life"), .login = true } })).?;
    const role_http = (try admin.change(.{ .create_role = .{ .name = try .init("sa_http"), .login = true } })).?;
    const role_grpc = (try admin.change(.{ .create_role = .{ .name = try .init("sa_grpc"), .login = true } })).?;
    const role_flight = (try admin.change(.{ .create_role = .{ .name = try .init("sa_flight"), .login = true } })).?;
    const role_qw = (try admin.change(.{ .create_role = .{ .name = try .init("sa_query_worker"), .login = true } })).?;
    const role_qo = (try admin.change(.{ .create_role = .{ .name = try .init("sa_query_owner"), .login = true } })).?;
    const role_qr = (try admin.change(.{ .create_role = .{ .name = try .init("sa_query_req"), .login = true } })).?;
    const role_child = (try admin.change(.{ .create_role = .{ .name = try .init("sa_child_worker"), .login = true } })).?;

    for ([_]u64{ role_obs, role_http, role_grpc, role_flight, role_qw, role_qo, role_qr, role_child }) |grantee| {
        _ = try admin.change(.{ .grant = .{
            .object = .{ .kind = .realm, .id = 0 },
            .grantee = grantee,
            .privileges = p.permission(.inspect) | p.permission(.send),
        } });
    }
    _ = try admin.change(.{ .bind_credential = .{
        .principal = obs_principal,
        .role = role_obs,
        .public_key = (try principalKey(obs_principal)).public_key.toBytes(),
    } });

    inline for (.{
        .{ http_principal, role_http },
        .{ grpc_principal, role_grpc },
        .{ flight_principal, role_flight },
        .{ query_worker_principal, role_qw },
        .{ query_owner_principal, role_qo },
        .{ query_requester_principal, role_qr },
        .{ child_worker_principal, role_child },
    }) |pair| {
        _ = try admin.change(.{ .bind_credential = .{
            .principal = pair[0],
            .role = pair[1],
            .public_key = (try principalKey(pair[0])).public_key.toBytes(),
        } });
    }

    const cat_cfg = try admin.bootstrapCatalog(registrar_key, role_qo, "server_activation_db");

    for ([_]u64{ role_http, role_grpc, role_flight, role_qw, role_qr, role_child }) |grantee| {
        _ = try admin.change(.{ .grant = .{
            .object = c.TableAuthority.reference(cat_cfg.authority.database),
            .grantee = grantee,
            .privileges = c.TableAuthority.connect,
        } });
        _ = try admin.change(.{ .grant = .{
            .object = c.TableAuthority.reference(cat_cfg.authority.initial_schema_authority),
            .grantee = grantee,
            .privileges = c.TableAuthority.usage | c.TableAuthority.create,
        } });
    }
    _ = try admin.change(.{ .grant = .{
        .object = c.TableAuthority.reference(cat_cfg.authority.database),
        .grantee = role_obs,
        .privileges = c.TableAuthority.connect,
    } });
    _ = try admin.change(.{ .grant = .{
        .object = c.TableAuthority.reference(cat_cfg.authority.initial_schema_authority),
        .grantee = role_obs,
        .privileges = c.TableAuthority.usage,
    } });

    try saveJson(init, table_json_out, .{
        .catalog = cat_cfg,
        .registrar = .{ .principal = registrar_principal, .seed_file = registrar_seed_file, .role = @as(?u64, null) },
    });

    const boot: BootstrapState = .{
        .definition = g.current_definition,
        .catalog = cat_cfg,
        .root_seed_file = root_seed_file,
        .obs_seed_file = obs_seed,
        .life_seed_file = life_seed,
        .http_seed_file = http_seed,
        .grpc_seed_file = grpc_seed,
        .flight_seed_file = flight_seed,
        .query_worker_seed_file = qw_seed,
        .query_owner_seed_file = qo_seed,
        .query_requester_seed_file = qr_seed,
        .role_obs = role_obs,
        .role_life = role_life,
        .role_http = role_http,
        .role_grpc = role_grpc,
        .role_flight = role_flight,
        .role_query_worker = role_qw,
        .role_query_owner = role_qo,
        .role_query_requester = role_qr,
        .role_child_worker = role_child,
    };
    try saveJson(init, boot_json_out, boot);
    try emitStdout(init, .{ .bootstrapped = true });
}

fn createKVObject(
    init: std.process.Init,
    client: c.DirectTableClient,
    arena: *std.heap.ArenaAllocator,
    owner_role: u64,
    object_id: u64,
    name: []const u8,
    spec: c.storage.KVDeclaration.Spec,
) !d.Definition {
    const req = try KV.prepareDeclaration(init.gpa, .{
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
        .action = .{ .create = .{ .owner = owner_role, .spec = spec } },
    });
    _ = try KV.apply(arena, client, .{ .declaration = .{ .declaration = req, .command = .admit, .steps = 1 } });
    for (0..8) |_| {
        const exec = try KV.apply(arena, client, .{ .declaration = .{ .declaration = req, .command = .execute, .steps = 64 } });
        if (exec.declaration.operation == .committed) break;
    } else return error.KVDdlNotCommitted;
    return (try KV.apply(arena, client, .{ .observe = req.binding.target })).definition.interpretation.interpretation;
}

fn createLogObject(
    init: std.process.Init,
    client: c.DirectTableClient,
    arena: *std.heap.ArenaAllocator,
    owner_role: u64,
    object_id: u64,
    name: []const u8,
    kind: c.DirectLog.Kind,
    schema: f.TableSchema.Schema,
    lease_ms: u64,
    waiters_limit: u32,
) !c.DirectLog.Definition {
    const key_col: ?u64 = if (kind == .queue and schema.columns.len >= 1 and schema.columns[0].type == .int64) 1 else null;
    const intent: c.DirectLog.Intent = .{
        .kind = kind,
        .namespace = 1,
        .name = try .init(name),
        .action = .{ .create = .{
            .owner = owner_role,
            .schema = schema,
            .configuration = .{
                .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 },
                .retention = .{ .max_age_ms = null },
                .policy = if (kind == .stream)
                    .{ .stream = .{ .compact_key_column = null, .timestamp_column = null } }
                else
                    .{ .queue = .{
                        .ordering = if (key_col != null) .key_fifo else .unordered,
                        .key_column = key_col,
                        .lease_ms = if (lease_ms == 0) 30000 else lease_ms,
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
                .active_leases = 64,
                .waiters = waiters_limit,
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
    const admit_act: c.DirectLogClient.Action = .{ .admit = req };
    _ = try retryCapacity(init.io, client, c.DirectLogClient.apply, .{ arena, client, admit_act });
    const exec_act: c.DirectLogClient.Action = .{ .operation = .{
        .binding = req.binding,
        .command = .execute,
        .steps = 64,
    } };
    for (0..8) |_| {
        const completed = (try retryCapacity(init.io, client, c.DirectLogClient.apply, .{ arena, client, exec_act })).operation.operation;
        if (completed.phase == .complete) return completed.resulting.?;
    }
    return error.LogCreateNotCommitted;
}

fn partOf(def: c.DirectLog.Definition) p.StreamQueue.Partition {
    return .{
        .definition = g.current_definition,
        .interpretation = def.stored.declaration.interpretation,
        .partition = 0,
    };
}

fn execCreateTableSql(
    init: std.process.Init,
    owner_client: c.DirectTableClient,
    object_id: u64,
    op_id: u64,
    sql: []const u8,
) !d.Definition {
    var ddl = try retryCapacity(init.io, owner_client, c.DirectTablePreparedDdl.prepare, .{ init.gpa, owner_client, @as(u64, 1), sql, .transit, @as(?*f.Sql.Location, null) });
    defer ddl.deinit();
    var bound = try ddl.bind(init.gpa, owner_client, op_id, object_id);
    defer bound.deinit();
    (try retryCapacity(init.io, owner_client, @TypeOf(bound.table).admit, .{ &bound.table, owner_client })).deinit();
    for (0..8) |_| {
        const res = try retryCapacity(init.io, owner_client, @TypeOf(bound.table).operation, .{ &bound.table, owner_client, .execute, @as(u16, 64) });
        defer res.deinit();
        if (res.value.result.ddl == .committed) {
            return res.value.result.ddl.committed.resulting.interpretation;
        }
    }
    return error.TableCreateNotCommitted;
}

fn execTableDmlSql(
    init: std.process.Init,
    owner_client: c.DirectTableClient,
    op_id: u64,
    sql: []const u8,
) !void {
    var dml = try retryCapacity(init.io, owner_client, c.DirectTablePreparedDml.prepare, .{ init.gpa, owner_client, @as(u64, 1), sql, .transit, @as(?*f.Sql.Location, null) });
    defer dml.deinit();
    var bound = try dml.bind(init.gpa, owner_client, op_id, &.{}, .point, null);
    defer bound.deinit();
    (try retryCapacity(init.io, owner_client, @TypeOf(bound).admit, .{ &bound, owner_client })).deinit();
    for (0..8) |_| {
        const res = try retryCapacity(init.io, owner_client, @TypeOf(bound).operation, .{ &bound, owner_client, .execute, @as(u16, 64) });
        defer res.deinit();
        if (res.value.result.rows == .committed) return;
    }
    return error.TableDmlNotCommitted;
}

fn provisionActor(
    init: std.process.Init,
    owner_client: c.DirectTableClient,
    arena: *std.heap.ArenaAllocator,
    admin: *RootAdmin,
    cat: c.DirectCatalog.Configuration,
    owner_role: u64,
    worker_principal_id: u64,
    worker_role_id: u64,
    base: u64,
    label: []const u8,
    outbox_lease_ms: u64,
) !Actor.Declaration {
    const alloc = arena.allocator();
    const pid = try admin.submit(.{ .spawn = .{} });
    _ = try admin.change(.{ .grant = .{
        .object = .{ .kind = .process, .id = pid },
        .grantee = worker_role_id,
        .privileges = p.permission(.execute) | p.permission(.effect) | p.permission(.inspect) | p.permission(.admin),
    } });
    _ = try admin.submit(.{ .own = .{ .pid = pid, .expected_generation = 0, .worker = worker_principal_id } });

    var epoch: ?u64 = null;
    const worker_client = try makeClient(init.gpa, admin.client, cat, worker_principal_id, &epoch);
    _ = owner_client;
    _ = owner_role;

    const table_name = try std.fmt.allocPrint(alloc, "actor_tbl_{s}", .{label});
    const sql = try std.fmt.allocPrint(alloc, "CREATE TABLE {s} (id BIGINT PRIMARY KEY, status TEXT NOT NULL, payload BYTEA NOT NULL)", .{table_name});
    const created_tbl_def = try execCreateTableSql(init, worker_client, base + 1, base + 2, sql);

    const ctrl = try createKVObject(init, worker_client, arena, worker_role_id, base + 10, try std.fmt.allocPrint(alloc, "act_ctrl_{s}", .{label}), Store.spec);
    const st = try createKVObject(init, worker_client, arena, worker_role_id, base + 20, try std.fmt.allocPrint(alloc, "act_state_{s}", .{label}), Store.spec);

    const inbox_def = try createLogObject(init, worker_client, arena, worker_role_id, base + 30, try std.fmt.allocPrint(alloc, "act_inbox_{s}", .{label}), .queue, Runner.logSchema(base + 30), 30000, 32);
    const journal_def = try createLogObject(init, worker_client, arena, worker_role_id, base + 40, try std.fmt.allocPrint(alloc, "act_jrnl_{s}", .{label}), .stream, Runner.logSchema(base + 40), 0, 32);
    const outbox_def = try createLogObject(init, worker_client, arena, worker_role_id, base + 50, try std.fmt.allocPrint(alloc, "act_outbox_{s}", .{label}), .queue, Runner.logSchema(base + 50), outbox_lease_ms, 32);

    const inbox = partOf(inbox_def);
    const journal = partOf(journal_def);
    const outbox = partOf(outbox_def);

    const fields = [_]f.WorkloadProjection.Field{ .{ .column = 1 }, .{ .column = 2 } };
    const layout = try f.WorkloadProjection.schemaLayout(Runner.logSchema(inbox.interpretation.object.object), &fields, .claim);
    const predicate = try f.QueuePredicate.encode(alloc, inbox, Runner.logSchema(inbox.interpretation.object.object), &fields, .{
        .schema = layout.typeOf(),
        .source_basis = @splat(0),
        .collations = layout.collations,
        .projection = &.{0},
        .predicate = .{ .compare = .{ .column = 0, .op = .eq, .value = .{ .signed = @intCast(pid) } } },
    });

    var beh: [32]u8 = @splat(0);
    @memcpy(beh[0..@min(beh.len, label.len)], label[0..@min(beh.len, label.len)]);
    beh[31] = 1;

    const actor: Actor.Declaration = .{
        .definition = g.current_definition,
        .connection = worker_client.connection,
        .namespace = 1,
        .pid = pid,
        .code = 1,
        .workload = null,
        .behavior = beh,
        .control = ctrl,
        .state = st,
        .table = created_tbl_def,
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
        .principal = worker_principal_id,
        .generation = 1,
        .code = 1,
        .workload = null,
        .input = null,
    };
    var runner = try Runner.init(init.gpa, worker_client, actor, activation);
    defer runner.deinit();
    try runner.bootstrap();
    return actor;
}

fn provisionCatalog(
    init: std.process.Init,
    url: []const u8,
    boot_path: []const u8,
    ca_file: []const u8,
    http_secret: []const u8,
    grpc_secret: []const u8,
    flight_secret: []const u8,
    flight_pb_path: []const u8,
    http_port: u16,
    grpc_port: u16,
    flight_port: u16,
    act_dir: []const u8,
    manifest_out: []const u8,
    state_out: []const u8,
) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const boot_parsed = try loadJson(BootstrapState, init, boot_path);
    defer boot_parsed.deinit();
    const boot = boot_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 20000;
    const root_key = try c.client.readKey(init.gpa, init.io, boot.root_seed_file);
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };

    var epoch_owner: ?u64 = null;
    const owner_client = try makeClient(init.gpa, &wire, boot.catalog, query_owner_principal, &epoch_owner);
    (try owner_client.call(.initialize)).deinit();

    // 1. Observer + Lifecycle controller fixtures
    const timers_def = try createLogObject(init, owner_client, &arena, boot.role_query_owner, 400100, "sa_timers_queue", .queue, Runner.logSchema(400100), 30000, 16);
    try grantDataObject(&admin, boot.catalog, .queue, boot.catalog.authority.queue_domain, 400100, boot.role_obs, c.LogAuthority.inspect | c.LogAuthority.read | c.LogAuthority.acquire | c.LogAuthority.settle);
    const timers_queue = partOf(timers_def);

    const sup_actor = try provisionActor(init, owner_client, &arena, &admin, boot.catalog, boot.role_query_owner, query_owner_principal, boot.role_query_owner, 401000, "sup", 30000);
    const child_actor = try provisionActor(init, owner_client, &arena, &admin, boot.catalog, boot.role_query_owner, child_worker_principal, boot.role_child_worker, 402000, "child", 30000);

    try grantDataObject(&admin, boot.catalog, .kv, boot.catalog.authority.kv_domain, sup_actor.state.object.object, boot.role_obs, c.KVAuthority.inspect | c.KVAuthority.read);
    try grantDataObject(&admin, boot.catalog, .queue, boot.catalog.authority.queue_domain, sup_actor.inbox.interpretation.object.object, boot.role_obs, c.LogAuthority.inspect | c.LogAuthority.append);
    try grantDataObject(&admin, boot.catalog, .kv, boot.catalog.authority.kv_domain, child_actor.control.object.object, boot.role_obs, c.KVAuthority.inspect | c.KVAuthority.read);

    // Bind PID-scoped lifecycle credential for `child_actor.pid`
    _ = try admin.change(.{ .grant = .{
        .object = .{ .kind = .process, .id = child_actor.pid },
        .grantee = boot.role_life,
        .privileges = p.permission(.inspect) | p.permission(.admin),
    } });
    _ = try admin.change(.{ .grant = .{
        .object = c.TableAuthority.reference(boot.catalog.authority.database),
        .grantee = boot.role_life,
        .privileges = c.TableAuthority.connect,
    } });
    _ = try admin.change(.{ .grant = .{
        .object = c.TableAuthority.reference(boot.catalog.authority.initial_schema_authority),
        .grantee = boot.role_life,
        .privileges = c.TableAuthority.usage,
    } });
    try grantDataObject(&admin, boot.catalog, .kv, boot.catalog.authority.kv_domain, sup_actor.state.object.object, boot.role_life, c.KVAuthority.inspect | c.KVAuthority.read);
    try grantDataObject(&admin, boot.catalog, .kv, boot.catalog.authority.kv_domain, child_actor.control.object.object, boot.role_life, c.KVAuthority.inspect | c.KVAuthority.read | c.KVAuthority.write);
    _ = try admin.change(.{ .bind_credential = .{
        .principal = life_principal,
        .role = boot.role_life,
        .pid = child_actor.pid,
        .public_key = (try principalKey(life_principal)).public_key.toBytes(),
    } });

    // 2. HTTP connector storage + actor
    const http_meta = try createKVObject(init, owner_client, &arena, boot.role_query_owner, 410000, "sa_http_meta", Store.spec);
    const http_stag = try createKVObject(init, owner_client, &arena, boot.role_query_owner, 410010, "sa_http_stag", Store.spec);
    const http_stream = try createLogObject(init, owner_client, &arena, boot.role_query_owner, 410020, "sa_http_chunks", .stream, Store.schema(410020), 0, 16);
    try grantDataObject(&admin, boot.catalog, .kv, boot.catalog.authority.kv_domain, 410000, boot.role_http, c.KVAuthority.all_privileges);
    try grantDataObject(&admin, boot.catalog, .kv, boot.catalog.authority.kv_domain, 410010, boot.role_http, c.KVAuthority.all_privileges);
    try grantDataObject(&admin, boot.catalog, .stream, boot.catalog.authority.stream_domain, 410020, boot.role_http, c.LogAuthority.all_privileges);
    const http_actor = try provisionActor(init, owner_client, &arena, &admin, boot.catalog, boot.role_query_owner, http_principal, boot.role_http, 411000, "http", 30000);

    // 3. gRPC + outbound Arrow Flight DoGet connector storage + actor (one shared `grpc_worker` service)
    const grpc_meta = try createKVObject(init, owner_client, &arena, boot.role_query_owner, 420000, "sa_grpc_meta", Store.spec);
    const grpc_stag = try createKVObject(init, owner_client, &arena, boot.role_query_owner, 420010, "sa_grpc_stag", Store.spec);
    const grpc_stream = try createLogObject(init, owner_client, &arena, boot.role_query_owner, 420020, "sa_grpc_chunks", .stream, Store.schema(420020), 0, 16);
    try grantDataObject(&admin, boot.catalog, .kv, boot.catalog.authority.kv_domain, 420000, boot.role_grpc, c.KVAuthority.all_privileges);
    try grantDataObject(&admin, boot.catalog, .kv, boot.catalog.authority.kv_domain, 420010, boot.role_grpc, c.KVAuthority.all_privileges);
    try grantDataObject(&admin, boot.catalog, .stream, boot.catalog.authority.stream_domain, 420020, boot.role_grpc, c.LogAuthority.all_privileges);
    const grpc_actor = try provisionActor(init, owner_client, &arena, &admin, boot.catalog, boot.role_query_owner, grpc_principal, boot.role_grpc, 421000, "grpc", 30000);
    _ = flight_pb_path;
    _ = flight_port;

    // Keep incompatible private metadata separate from the live captures.
    // A worker must reject a linked directory even when no prefixed keys exist.
    const incompatible = try createKVObject(init, owner_client, &arena, boot.role_query_owner, 430000, "sa_incompatible", Store.spec);
    inline for (.{ tx_http.Executor, tx_grpc.Executor }, .{ "http", "grpc" }, .{ http_actor.outbox, grpc_actor.outbox }, 0..) |Executor, protocol, outbox, idx| {
        try Executor.checkActiveDirectory(&arena, owner_client, incompatible, outbox);
        const key = try p.Json.hashBounded("transit.station." ++ protocol ++ ".active.head.v1", outbox, 4096);
        const mutation = try KV.prepareMutation(&arena, .{
            .definition = g.current_definition,
            .identity = op(owner_client, 430002 + idx),
            .target = incompatible.object,
            .action = .insert,
            .expected_definition = incompatible,
            .expected_data = null,
            .intent = undefined,
        }, Store.spec, &.{.{ .put = .{
            .key = &key,
            .value = .{ .value = .{ .atom = .{ .bytes = "opaque" } } },
            .expect = .absent,
        } }});
        _ = try KV.apply(&arena, owner_client, .{ .mutate = mutation });
        const before = (try KV.apply(&arena, owner_client, .{ .observe = incompatible.object })).definition.position;
        try t.expectError(error.IncompatibleDefinition, Executor.checkActiveDirectory(&arena, owner_client, incompatible, outbox));
        const after = (try KV.apply(&arena, owner_client, .{ .observe = incompatible.object })).definition.position;
        try t.expectEqualDeep(before, after);
    }

    // 5. Retained Query direct storage + Table & KV datasets
    const q_ctrl = try createKVObject(init, owner_client, &arena, boot.role_query_owner, 440000, "sa_query_ctrl", r.control_spec);
    const q_stag = try createKVObject(init, owner_client, &arena, boot.role_query_owner, 440010, "sa_query_stag", r.control_spec);
    const q_stream = try createLogObject(init, owner_client, &arena, boot.role_query_owner, 440020, "sa_query_stream", .stream, r.streamSchema(440020), 0, 16);
    const q_work_def = try createLogObject(init, owner_client, &arena, boot.role_query_owner, 440030, "sa_query_work", .queue, Command.queueSchema(440030), 30000, 16);
    const q_reply_def = try createLogObject(init, owner_client, &arena, boot.role_query_owner, 440040, "sa_query_reply", .queue, Runner.logSchema(440040), 30000, 16);
    for ([_]u64{ boot.role_query_worker, boot.role_query_requester }) |grantee| {
        try grantDataObject(&admin, boot.catalog, .kv, boot.catalog.authority.kv_domain, 440000, grantee, c.KVAuthority.all_privileges);
        try grantDataObject(&admin, boot.catalog, .kv, boot.catalog.authority.kv_domain, 440010, grantee, c.KVAuthority.all_privileges);
        try grantDataObject(&admin, boot.catalog, .stream, boot.catalog.authority.stream_domain, 440020, grantee, c.LogAuthority.all_privileges);
        try grantDataObject(&admin, boot.catalog, .queue, boot.catalog.authority.queue_domain, 440030, grantee, c.LogAuthority.all_privileges);
        try grantDataObject(&admin, boot.catalog, .queue, boot.catalog.authority.queue_domain, 440040, grantee, c.LogAuthority.all_privileges);
    }

    const q_worker_pid = try admin.submit(.{ .spawn = .{} });
    _ = try admin.change(.{ .grant = .{
        .object = .{ .kind = .process, .id = q_worker_pid },
        .grantee = boot.role_query_worker,
        .privileges = p.permission(.execute) | p.permission(.inspect),
    } });
    _ = try admin.submit(.{ .own = .{ .pid = q_worker_pid, .expected_generation = 0, .worker = query_worker_principal } });

    const q_caller_pid = try admin.submit(.{ .spawn = .{} });
    _ = try admin.change(.{ .grant = .{
        .object = .{ .kind = .process, .id = q_caller_pid },
        .grantee = boot.role_query_requester,
        .privileges = p.permission(.execute) | p.permission(.inspect),
    } });
    _ = try admin.submit(.{ .own = .{ .pid = q_caller_pid, .expected_generation = 0, .worker = query_requester_principal } });

    const q_storage: r.Storage = .{
        .definition = g.current_definition,
        .namespace = 1,
        .control_kv = q_ctrl,
        .staging_kv = q_stag,
        .payload_stream = q_stream,
    };
    const q_account = try r.hash("transit.query.server.activation.account.v1", .{
        .scope = boot.catalog.scope,
        .worker = query_worker_principal,
    });
    try Upload.setPolicy(&arena, owner_client, q_storage, 440500, .{
        .definition = g.current_definition,
        .requester = query_requester_principal,
        .revision = 1,
        .scope = boot.catalog.scope,
        .audience = boot.catalog.audience,
        .principal = query_requester_principal,
        .allow = true,
        .limits = .{ .pages = 128, .segments = 128, .result_bytes = 1024 * 1024, .work_steps = 20000 },
    });

    // Populate Table `activation_orders` (25 rows) and KV `activation_kv` (6 rows)
    {
        _ = try execCreateTableSql(init, owner_client, 441001, 441002, "CREATE TABLE activation_orders (id BIGINT PRIMARY KEY, tier TEXT NOT NULL, cents BIGINT NOT NULL)");
        try grantDataObject(&admin, boot.catalog, .table, boot.catalog.authority.table_domain, 441001, boot.role_query_requester, c.TableAuthority.select);

        for (1..26) |i| {
            const tier_name = if (i % 2 == 0) "gold" else "silver";
            const ins = try std.fmt.allocPrint(arena.allocator(), "INSERT INTO activation_orders (id, tier, cents) VALUES ({d}, '{s}', {d})", .{ i, tier_name, i * 100 });
            try execTableDmlSql(init, owner_client, 441100 + i, ins);
        }
    }
    {
        const kv_def = try createKVObject(init, owner_client, &arena, boot.role_query_owner, 442000, "activation_kv", .{ .value_type = .utf8, .nullable = false });
        try grantDataObject(&admin, boot.catalog, .kv, boot.catalog.authority.kv_domain, 442000, boot.role_query_requester, c.KVAuthority.inspect | c.KVAuthority.read);
        var changes: [6]c.storage.KVPartition.Change = undefined;
        var keys: [6][]u8 = undefined;
        var vals: [6][]u8 = undefined;
        for (0..6) |i| {
            keys[i] = try std.fmt.allocPrint(arena.allocator(), "item/{d}", .{i + 1});
            vals[i] = try std.fmt.allocPrint(arena.allocator(), "val-{d}", .{i + 1});
            changes[i] = .{ .put = .{
                .key = keys[i],
                .value = .{ .value = .{ .atom = .{ .bytes = vals[i] } } },
                .expect = .absent,
            } };
        }
        const mut = try KV.prepareMutation(&arena, .{
            .definition = g.current_definition,
            .identity = op(owner_client, 442010),
            .target = kv_def.object,
            .action = .insert,
            .expected_definition = kv_def,
            .expected_data = null,
            .intent = undefined,
        }, .{ .value_type = .utf8, .nullable = false }, &changes);
        _ = try KV.apply(&arena, owner_client, .{ .mutate = mut });
    }

    // 6. Dedicated Queue with `limits.waiters = 2` for waiter exhaustion + delayed visibility + disconnect proofs
    const waiter_def = try createLogObject(init, owner_client, &arena, boot.role_query_owner, 450000, "sa_waiter_limit_queue", .queue, Runner.logSchema(450000), 10000, 2);
    const waiter_limit_queue = partOf(waiter_def);

    // 7. Build 5-service `station-services.json` manifest (4 QueueWait consumers == NativeServer.wait_requests)

    const connFor = struct {
        fn make(base_conn: w.Connection, princ: u64) w.Connection {
            var out = base_conn;
            out.principal = princ;
            return out;
        }
    }.make;

    const obs_watch: s.ServiceController.Watch = .{
        .connection = connFor(owner_client.connection, obs_principal),
        .timers = timers_queue,
        .supervisor_pid = sup_actor.pid,
        .supervisor_state = sup_actor.state,
        .supervisor_inbox = sup_actor.inbox,
        .child = .{ .pid = child_actor.pid, .control = child_actor.control, .worker_principal = child_worker_principal },
    };
    const life_watch: s.ServiceController.Watch = .{
        .connection = connFor(owner_client.connection, life_principal),
        .supervisor_pid = sup_actor.pid,
        .supervisor_state = sup_actor.state,
        .child = .{ .pid = child_actor.pid, .control = child_actor.control, .worker_principal = child_worker_principal },
    };

    const http_worker_cfg = .{
        .connection = connFor(owner_client.connection, http_principal),
        .namespace = @as(u64, 1),
        .caller_pid = http_actor.pid,
        .generation = @as(u64, 1),
        .metadata = http_meta,
        .staging = http_stag,
        .stream = http_stream,
        .outbox = http_actor.outbox,
        .reply_inbox = http_actor.inbox,
        .endpoint_revision = @as(u64, 1),
        .endpoint = tx_http.http.Transport.Endpoint{
            .host = "localhost",
            .address = "127.0.0.1",
            .port = http_port,
            .tls = true,
            .ca_file = ca_file,
            .timeout_ms = 300000,
            .request_bytes = 65536,
            .response_bytes = 262144,
            .response_headers = &.{ "content-type", "x-request-id" },
        },
        .credentials = &[_]tx_http.Intent.Credential{
            .{ .binding = "api", .version = 1, .header = "Authorization", .file = http_secret },
        },
        .max_active_slots = @as(u8, 2),
    };

    const grpc_worker_cfg = .{
        .connection = connFor(owner_client.connection, grpc_principal),
        .namespace = @as(u64, 1),
        .caller_pid = grpc_actor.pid,
        .generation = @as(u64, 1),
        .metadata = grpc_meta,
        .staging = grpc_stag,
        .stream = grpc_stream,
        .outbox = grpc_actor.outbox,
        .reply_inbox = grpc_actor.inbox,
        .endpoint_revision = @as(u64, 1),
        .endpoint = tx_grpc.grpc.Endpoint{
            .host = "localhost",
            .address = "127.0.0.1",
            .port = grpc_port,
            .tls = true,
            .ca_file = ca_file,
            .timeout_ms = 240000,
        },
        .response_metadata = &.{"x-peer-reply"},
        .credentials = &[_]tx_grpc.Intent.Credential{
            .{ .binding = "rpc", .version = 1, .metadata = "authorization", .file = grpc_secret },
            .{ .binding = "flight", .version = 1, .metadata = "authorization", .file = flight_secret },
        },
        .scope = @as(?tx_grpc.Intent.Scope, null),
        .max_active_slots = @as(u8, 2),
    };

    _ = act_dir;
    const query_worker_cfg = .{
        .connection = connFor(owner_client.connection, query_worker_principal),
        .storage = q_storage,
        .work_queue = partOf(q_work_def),
        .account = q_account,
        .worker_pid = @as(u64, 0),
        .generation = @as(u64, 0),
        .activation_directory = @as(?[]const u8, null),
        .max_active_slots = @as(u8, 2),
    };

    const manifest = .{
        .version = @as(u8, 1),
        .definition = g.current_definition,
        .realm = realm_id,
        .services = .{
            .{
                .name = "observer",
                .principal = obs_principal,
                .seed_file = boot.obs_seed_file,
                .mode = "observe",
                .transactional = &[_]s.ServiceController.Watch{obs_watch},
                .lease_ms = @as(u64, 30000),
                .interval_ms = @as(u32, 1000),
                .request_timeout_ms = @as(u32, 30000),
            },
            .{
                .name = "lifecycle",
                .principal = life_principal,
                .seed_file = boot.life_seed_file,
                .mode = "lifecycle",
                .transactional = &[_]s.ServiceController.Watch{life_watch},
                .lease_ms = @as(u64, 30000),
                .interval_ms = @as(u32, 1000),
                .request_timeout_ms = @as(u32, 30000),
            },
            .{
                .name = "http-worker",
                .principal = http_principal,
                .seed_file = boot.http_seed_file,
                .mode = "http_worker",
                .worker = .{ .http = http_worker_cfg },
                .lease_ms = @as(u64, 240000),
                .interval_ms = @as(u32, 25),
                .idle_max_interval_ms = @as(u32, 1000),
                .request_timeout_ms = @as(u32, 30000),
            },
            .{
                .name = "grpc-worker",
                .principal = grpc_principal,
                .seed_file = boot.grpc_seed_file,
                .mode = "grpc_worker",
                .worker = .{ .grpc = grpc_worker_cfg },
                .lease_ms = @as(u64, 240000),
                .interval_ms = @as(u32, 25),
                .idle_max_interval_ms = @as(u32, 1000),
                .request_timeout_ms = @as(u32, 30000),
            },
            .{
                .name = "query-worker",
                .principal = query_worker_principal,
                .seed_file = boot.query_worker_seed_file,
                .mode = "query_worker",
                .worker = .{ .query = query_worker_cfg },
                .lease_ms = @as(u64, 240000),
                .interval_ms = @as(u32, 25),
                .idle_max_interval_ms = @as(u32, 1000),
                .request_timeout_ms = @as(u32, 30000),
            },
        },
    };
    try saveJson(init, manifest_out, manifest);

    const state: FixtureState = .{
        .definition = g.current_definition,
        .bootstrap = boot,
        .timers_queue = timers_queue,
        .supervisor_actor = sup_actor,
        .child_actor = child_actor,
        .http_actor = http_actor,
        .http_metadata = http_meta,
        .http_staging = http_stag,
        .http_stream = http_stream,
        .grpc_actor = grpc_actor,
        .grpc_metadata = grpc_meta,
        .grpc_staging = grpc_stag,
        .grpc_stream = grpc_stream,
        .flight_actor = grpc_actor,
        .flight_metadata = grpc_meta,
        .flight_staging = grpc_stag,
        .flight_stream = grpc_stream,
        .query_storage = q_storage,
        .query_work_queue = partOf(q_work_def),
        .query_reply_inbox = partOf(q_reply_def),
        .query_account = q_account,
        .query_worker_pid = q_worker_pid,
        .query_caller_pid = q_caller_pid,
        .waiter_limit_queue = waiter_limit_queue,
        .next_op_base = 600000,
    };
    try saveJson(init, state_out, state);
    try emitStdout(init, .{ .provisioned = true, .services = 5 });
}

fn enqueueCastTrigger(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    actor: Actor.Declaration,
    enq_op: d.Operation,
    text: []const u8,
) !void {
    const cast_env: Envelope = .{ .kind = .cast, .correlation = 0, .payload = text };
    const env_bytes = try cast_env.encodeAlloc(arena.allocator());
    const cells = [_]f.Types.Values.Cell{
        .{ .value = .{ .atom = .{ .signed = @intCast(actor.pid) } } },
        .{ .value = .{ .atom = .{ .bytes = env_bytes } } },
    };
    const batch_buf = try arena.allocator().alloc(u8, 16384);
    const payload = try c.storage.LogBatch.encode(Runner.logSchema(actor.inbox.interpretation.object.object), enq_op, .queue, &.{.{ .cells = &cells }}, batch_buf);
    _ = try Queue.apply(arena, client, .{ .mutate = .{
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
}

fn awaitQueueClaimAdvance(
    init: std.process.Init,
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    queue_part: p.StreamQueue.Partition,
    enqueued_next_lsn: u64,
) !void {
    const started = std.Io.Clock.awake.now(init.io);
    while (started.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds() < 15000) {
        if (RawQueue.apply(arena, client, .{ .observe = queue_part })) |res| {
            if (res == .cut and res.cut.accepted.next_lsn > enqueued_next_lsn) return;
        } else |err| {
            if (!isHttpCapacity(client, err)) return err;
        }
        try init.io.sleep(.fromMilliseconds(10), .awake);
    }
    return error.WakeWaitTimeout;
}

fn awaitMetadataAdvance(
    init: std.process.Init,
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    meta_obj: d.Object,
    baseline_lsn: u64,
) !void {
    const started = std.Io.Clock.awake.now(init.io);
    while (started.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds() < 15000) {
        if (RawKV.apply(arena, client, .{ .observe = meta_obj })) |res| {
            if (res.definition.position.next_lsn > baseline_lsn) return;
        } else |err| {
            if (!isHttpCapacity(client, err)) return err;
        }
        try init.io.sleep(.fromMilliseconds(10), .awake);
    }
    return error.WakeWaitTimeout;
}

fn awaitInboxReply(init: std.process.Init, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, inbox: p.StreamQueue.Partition, baseline_next: u64) !void {
    const started = std.Io.Clock.awake.now(init.io);
    while (started.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds() < 300000) {
        if (RawQueue.apply(arena, client, .{ .observe = inbox })) |res| {
            if (res == .cut and res.cut.next > baseline_next) return;
        } else |err| {
            if (!isHttpCapacity(client, err)) return err;
        }
        try init.io.sleep(.fromMilliseconds(250), .awake);
    }
    return error.ReplyWaitTimeout;
}

fn runActorTurn(
    init: std.process.Init,
    url: []const u8,
    cat: c.DirectCatalog.Configuration,
    principal: u64,
    actor: Actor.Declaration,
    activation: p.Transaction.Execution,
    handler: Runner.Handler,
    expected: Runner.Result,
) !void {
    var turn_wire = c.client.Client.init(init.gpa, init.io, url);
    defer turn_wire.deinit();
    turn_wire.timeout_ms = 30000;
    var epoch: ?u64 = null;
    const turn_client = try makeClient(init.gpa, &turn_wire, cat, principal, &epoch);
    var runner = try Runner.init(init.gpa, turn_client, actor, activation);
    defer runner.deinit();
    try advanceUntil(init.io, turn_client, &runner, handler, expected);
}

fn firstWorkHttp(init: std.process.Init, url: []const u8, state_path: []const u8, ca_file: []const u8, http_port: u16, path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 20000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, http_principal, &epoch);
    const actor = state.http_actor;

    const base = state.next_op_base;
    state.next_op_base += 10000;
    try saveJson(init, state_path, state);

    const enq_op = op(client, base + 1);
    try enqueueCastTrigger(&arena, client, actor, enq_op, "http-first-work");

    const now_ms: u64 = @intCast(std.Io.Clock.real.now(init.io).toMilliseconds());
    const deadline_ms = now_ms + 3_600_000;
    const original: x.records.Original = .{
        .capture = op(client, base + 100),
        .caller = actor.pid,
        .input = .{ .target = actor.inbox, .operation = enq_op, .ordinal = 0 },
        .protocol = tx_http.protocol_format,
        .metadata = state.http_metadata,
        .stream = partOf(state.http_stream),
        .outbox = actor.outbox,
        .destination = uninstalledDef(client, 591001),
        .policy = uninstalledDef(client, 591002),
        .deadline_ms = deadline_ms,
        .parent = null,
        .limits = .{ .chunk_bytes = 8192, .bytes = 262144, .chunks = 64, .followups = 1 },
    };
    const body = "hello-server-http";
    const endpoint: tx_http.http.Transport.Endpoint = .{
        .host = "localhost",
        .address = "127.0.0.1",
        .port = http_port,
        .tls = true,
        .ca_file = ca_file,
        .timeout_ms = 300000,
        .request_bytes = 65536,
        .response_bytes = 262144,
        .response_headers = &.{ "content-type", "x-request-id" },
    };
    const req: tx_http.http.Request = .{
        .method = .POST,
        .target = &.{.{ .literal = path }},
        .body_bytes = body.len,
        .headers = &.{
            .{ .name = "Content-Type", .value = &.{.{ .literal = "application/octet-stream" }} },
            .{ .name = "Authorization", .value = &.{ .{ .literal = "Bearer " }, .{ .secret = .{ .binding = "api", .version = 1 } } } },
        },
    };
    const caller_account = try x.records.hash("transit.http.sa.caller.v1", .{ .pid = actor.pid, .principal = http_principal });
    const prep_opts: tx_http.Capture.PrepareOptions = .{
        .client = client,
        .io = init.io,
        .account = caller_account,
        .namespace = 1,
        .base = base + 200,
        .stream = state.http_stream,
        .staging = state.http_staging,
        .original = original,
        .endpoint_revision = 1,
        .endpoint = endpoint,
        .credentials = &.{.{ .binding = "api", .version = 1, .header = "Authorization", .file = "unused" }},
        .request = req,
        .body = body,
        .reconcile_before_ms = deadline_ms,
    };
    const draft = try retryCapacity(init.io, client, tx_http.Capture.prepareRequest, .{ init.gpa, prep_opts });

    const activation: p.Transaction.Execution = .{
        .realm = realm_id,
        .pid = actor.pid,
        .principal = http_principal,
        .generation = 1,
        .code = 1,
        .workload = null,
        .input = null,
    };

    const InitHandler = struct {
        act: Actor.Declaration,
        dr: tx_http.Intent.PreparedDraft,
        emitted: ?tx_http.Intent.Record = null,
        fn run(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            try turn.put("http:phase", "waiting");
            self.emitted = try tx_http.Intent.emitInTurn(turn, self.act, self.dr);
        }
    };
    var init_h: InitHandler = .{ .act = actor, .dr = draft };

    const inbox_before = (try Queue.apply(&arena, client, .{ .observe = actor.inbox })).cut.next;
    const meta_before = (try KV.apply(&arena, client, .{ .observe = state.http_metadata.object })).definition.position.next_lsn;
    try init.io.sleep(.fromMilliseconds(150), .awake);
    try runActorTurn(init, url, state.bootstrap.catalog, http_principal, actor, activation, .{ .context = &init_h, .run = InitHandler.run }, .committed);
    const t_enqueued = std.Io.Clock.awake.now(init.io);
    try awaitMetadataAdvance(init, &arena, client, state.http_metadata.object, meta_before);
    const wake_ms = t_enqueued.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds();
    try awaitInboxReply(init, &arena, client, actor.inbox, inbox_before);

    const ReplyHandler = struct {
        alloc: std.mem.Allocator,
        corr: u64,
        received: ?tx_http.Intent.Completion = null,
        fn run(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            const env = turn.context.envelope orelse return error.MissingReplyEnvelope;
            if (env.kind != .reply or env.correlation != self.corr) return error.UnexpectedReplyEnvelope;
            self.received = (try tx_http.Intent.Completion.decodeOwned(self.alloc, turn.input)).value;
            try turn.put("http:phase", "observed");
        }
    };
    var rep_h: ReplyHandler = .{
        .alloc = arena.allocator(),
        .corr = init_h.emitted.?.correlation,
    };
    try runActorTurn(init, url, state.bootstrap.catalog, http_principal, actor, activation, .{ .context = &rep_h, .run = ReplyHandler.run }, .committed);
    const http_comp = rep_h.received orelse return error.MissingHttpCompletion;
    if (http_comp.disposition != .observed) {
        std.debug.print("firstWorkHttp unexpected disposition={s} diagnostic={?s}\n", .{ @tagName(http_comp.disposition), http_comp.diagnostic });
    }
    try t.expectEqual(tx_http.Intent.Disposition.observed, http_comp.disposition);
    try t.expectEqual(@as(?u16, 200), http_comp.status);
    try t.expectEqualDeep(original.capture, http_comp.capture);
    const complete_ms = t_enqueued.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds();

    const summary = blk: {
        var last_err: anyerror = error.AuthorityUnavailable;
        for (0..32) |attempt| {
            if (tx_http.Replay.readExchange(init.gpa, client, caller_account, 1, base + 1200 + attempt * 50, original, 200, .captured)) |res| {
                break :blk res;
            } else |err| {
                if (!isHttpCapacity(client, err)) return err;
                last_err = err;
                try sleepCapacity(init.io, attempt);
            }
        }
        return last_err;
    };
    try t.expectEqual(@as(u16, 200), summary.completion.status);
    try t.expectEqual(@as(u32, 1), summary.omission.request_secrets);
    try t.expectEqualDeep(x.records.digest("http-ack:hello-server-http"), summary.response_body_sha256);
    for (0..32) |attempt| {
        if (tx_http.Replay.readExchange(init.gpa, client, caller_account, 1, base + 3000 + attempt * 50, original, 200, .require_unredacted)) |_| {
            return error.ExpectedHttpReplayGap;
        } else |err| {
            if (isHttpCapacity(client, err)) {
                try sleepCapacity(init.io, attempt);
                continue;
            }
            try t.expectEqual(error.HttpReplayGap, err);
            break;
        }
    } else return error.AuthorityUnavailable;

    try emitStdout(init, .{ .http_ok = true, .first_work_ms = wake_ms, .wake_ms = wake_ms, .complete_ms = complete_ms });
}

fn firstWorkGrpc(init: std.process.Init, url: []const u8, state_path: []const u8, ca_file: []const u8, grpc_port: u16) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;

    var descriptor = try tx_grpc.grpc.Descriptor.parse(init.gpa, descriptor_bytes);
    defer descriptor.deinit();

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 20000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, grpc_principal, &epoch);
    const actor = state.grpc_actor;

    const base = state.next_op_base;
    state.next_op_base += 10000;
    try saveJson(init, state_path, state);

    const enq_op = op(client, base + 1);
    try enqueueCastTrigger(&arena, client, actor, enq_op, "grpc-first-work");

    const now_ms: u64 = @intCast(std.Io.Clock.real.now(init.io).toMilliseconds());
    const deadline_ms = now_ms + 3_600_000;
    const original: x.records.Original = .{
        .capture = op(client, base + 100),
        .caller = actor.pid,
        .input = .{ .target = actor.inbox, .operation = enq_op, .ordinal = 0 },
        .protocol = tx_grpc.protocol_format,
        .metadata = state.grpc_metadata,
        .stream = partOf(state.grpc_stream),
        .outbox = actor.outbox,
        .destination = uninstalledDef(client, 592001),
        .policy = uninstalledDef(client, 592002),
        .deadline_ms = deadline_ms,
        .parent = null,
        .limits = .{ .chunk_bytes = 8192, .bytes = 262144, .chunks = 64, .followups = 1 },
    };
    const rpc_payload = "\x0a\x11hello-server-grpc";
    const caller_account = try x.records.hash("transit.grpc.sa.caller.v1", .{ .pid = actor.pid, .principal = grpc_principal });
    const prep_opts: tx_grpc.Capture.PrepareOptions = .{
        .client = client,
        .io = init.io,
        .account = caller_account,
        .namespace = 1,
        .base = base + 200,
        .stream = state.grpc_stream,
        .staging = state.grpc_staging,
        .original = original,
        .endpoint_revision = 1,
        .endpoint = .{
            .host = "localhost",
            .address = "127.0.0.1",
            .port = grpc_port,
            .tls = true,
            .ca_file = ca_file,
            .timeout_ms = 240000,
        },
        .response_metadata = &.{"x-peer-reply"},
        .credentials = &.{
            .{ .binding = "rpc", .version = 1, .metadata = "authorization", .file = "unused" },
            .{ .binding = "flight", .version = 1, .metadata = "authorization", .file = "unused" },
        },
        .request = .{
            .method = "/test.Peer/Unary",
            .shape = .unary,
            .descriptor_digest = descriptor.digest,
            .metadata = &.{
                .{ .name = "authorization", .value = .{ .secret = .{ .binding = "rpc", .version = 1 } } },
            },
        },
        .messages = &.{rpc_payload},
        .reconcile_before_ms = deadline_ms,
    };
    const draft = try retryCapacity(init.io, client, tx_grpc.Capture.prepareRequest, .{ init.gpa, prep_opts });

    const activation: p.Transaction.Execution = .{
        .realm = realm_id,
        .pid = actor.pid,
        .principal = grpc_principal,
        .generation = 1,
        .code = 1,
        .workload = null,
        .input = null,
    };

    const InitHandler = struct {
        act: Actor.Declaration,
        dr: tx_grpc.Intent.PreparedDraft,
        emitted: ?tx_grpc.Intent.Record = null,
        fn run(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            try turn.put("grpc:phase", "waiting");
            self.emitted = try tx_grpc.Intent.emitInTurn(turn, self.act, self.dr);
        }
    };
    var init_h: InitHandler = .{ .act = actor, .dr = draft };

    const inbox_before = (try Queue.apply(&arena, client, .{ .observe = actor.inbox })).cut.next;
    const meta_before = (try KV.apply(&arena, client, .{ .observe = state.grpc_metadata.object })).definition.position.next_lsn;
    try init.io.sleep(.fromMilliseconds(150), .awake);
    try runActorTurn(init, url, state.bootstrap.catalog, grpc_principal, actor, activation, .{ .context = &init_h, .run = InitHandler.run }, .committed);
    const t_enqueued = std.Io.Clock.awake.now(init.io);
    try awaitMetadataAdvance(init, &arena, client, state.grpc_metadata.object, meta_before);
    const wake_ms = t_enqueued.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds();
    try awaitInboxReply(init, &arena, client, actor.inbox, inbox_before);

    const ReplyHandler = struct {
        alloc: std.mem.Allocator,
        corr: u64,
        received: ?tx_grpc.Intent.Completion = null,
        fn run(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            const env = turn.context.envelope orelse return error.MissingReplyEnvelope;
            if (env.kind != .reply or env.correlation != self.corr) return error.UnexpectedReplyEnvelope;
            self.received = (try tx_grpc.Intent.Completion.decodeOwned(self.alloc, turn.input)).value;
            try turn.put("grpc:phase", "observed");
        }
    };
    var rep_h: ReplyHandler = .{
        .alloc = arena.allocator(),
        .corr = init_h.emitted.?.correlation,
    };
    try runActorTurn(init, url, state.bootstrap.catalog, grpc_principal, actor, activation, .{ .context = &rep_h, .run = ReplyHandler.run }, .committed);
    const grpc_comp = rep_h.received orelse return error.MissingGrpcCompletion;
    if (grpc_comp.disposition != .observed) {
        std.debug.print("firstWorkGrpc unexpected disposition={s} diagnostic={?s}\n", .{ @tagName(grpc_comp.disposition), grpc_comp.diagnostic });
    }
    try t.expectEqual(tx_grpc.Intent.Disposition.observed, grpc_comp.disposition);
    try t.expectEqual(@as(?u32, 0), grpc_comp.status);
    try t.expectEqualDeep(original.capture, grpc_comp.capture);
    const complete_ms = t_enqueued.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds();

    const summary = blk: {
        var last_err: anyerror = error.AuthorityUnavailable;
        for (0..32) |attempt| {
            if (tx_grpc.Replay.readExchange(init.gpa, client, caller_account, 1, base + 1200 + attempt * 50, original, 0, .captured)) |res| {
                break :blk res;
            } else |err| {
                if (!isHttpCapacity(client, err)) return err;
                last_err = err;
                try sleepCapacity(init.io, attempt);
            }
        }
        return last_err;
    };
    try t.expectEqual(@as(u32, 0), summary.completion.status);
    try t.expectEqual(@as(u32, 1), summary.omission.request_secrets);
    try t.expectEqualDeep(x.records.digest(rpc_payload), summary.messages_sha256);
    for (0..32) |attempt| {
        if (tx_grpc.Replay.readExchange(init.gpa, client, caller_account, 1, base + 3000 + attempt * 50, original, 0, .require_unredacted)) |_| {
            return error.ExpectedGrpcReplayGap;
        } else |err| {
            if (isHttpCapacity(client, err)) {
                try sleepCapacity(init.io, attempt);
                continue;
            }
            try t.expectEqual(error.GrpcReplayGap, err);
            break;
        }
    } else return error.AuthorityUnavailable;

    try emitStdout(init, .{ .grpc_ok = true, .first_work_ms = wake_ms, .wake_ms = wake_ms, .complete_ms = complete_ms });
}

fn firstWorkFlight(init: std.process.Init, url: []const u8, state_path: []const u8, flight_pb_path: []const u8, ca_file: []const u8, flight_port: u16) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;

    const desc_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, flight_pb_path, init.gpa, .limited(65536));
    defer init.gpa.free(desc_bytes);
    var descriptor = try tx_grpc.grpc.Descriptor.parse(init.gpa, desc_bytes);
    defer descriptor.deinit();

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, grpc_principal, &epoch);
    const actor = state.grpc_actor;

    const base = state.next_op_base;
    state.next_op_base += 10000;
    try saveJson(init, state_path, state);

    const enq_op = op(client, base + 1);
    try enqueueCastTrigger(&arena, client, actor, enq_op, "flight-first-work");

    const now_ms: u64 = @intCast(std.Io.Clock.real.now(init.io).toMilliseconds());
    const deadline_ms = now_ms + 3_600_000;
    const original: x.records.Original = .{
        .capture = op(client, base + 100),
        .caller = actor.pid,
        .input = .{ .target = actor.inbox, .operation = enq_op, .ordinal = 0 },
        .protocol = tx_grpc.protocol_format,
        .metadata = state.grpc_metadata,
        .stream = partOf(state.grpc_stream),
        .outbox = actor.outbox,
        .destination = uninstalledDef(client, 593001),
        .policy = uninstalledDef(client, 593002),
        .deadline_ms = deadline_ms,
        .parent = null,
        .limits = .{ .chunk_bytes = 8192, .bytes = 1024 * 1024, .chunks = 128, .followups = 1 },
    };
    var msg_buf: [16384]u8 = undefined;
    const call = try tx_flight.get(
        &descriptor,
        "server-activation-int64",
        &.{.{ .name = "authorization", .value = .{ .secret = .{ .binding = "flight", .version = 1 } } }},
        &msg_buf,
    );
    const caller_account = try x.records.hash("transit.flight.sa.caller.v1", .{ .pid = actor.pid, .principal = grpc_principal });
    const prep_opts: tx_flight.PrepareCallOptions = .{
        .client = client,
        .io = init.io,
        .account = caller_account,
        .namespace = 1,
        .base = base + 200,
        .stream = state.grpc_stream,
        .staging = state.grpc_staging,
        .original = original,
        .endpoint_revision = 1,
        .endpoint = .{
            .host = "localhost",
            .address = "127.0.0.1",
            .port = flight_port,
            .tls = true,
            .ca_file = ca_file,
            .timeout_ms = 240000,
        },
        .response_metadata = &.{"x-peer-reply"},
        .credentials = &.{
            .{ .binding = "rpc", .version = 1, .metadata = "authorization", .file = "unused" },
            .{ .binding = "flight", .version = 1, .metadata = "authorization", .file = "unused" },
        },
        .reconcile_before_ms = deadline_ms,
    };
    const draft = try retryCapacity(init.io, client, tx_flight.Call.prepareRequest, .{ call, init.gpa, prep_opts });

    const activation: p.Transaction.Execution = .{
        .realm = realm_id,
        .pid = actor.pid,
        .principal = grpc_principal,
        .generation = 1,
        .code = 1,
        .workload = null,
        .input = null,
    };

    const InitHandler = struct {
        act: Actor.Declaration,
        dr: tx_grpc.Intent.PreparedDraft,
        emitted: ?tx_grpc.Intent.Record = null,
        fn run(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            try turn.put("flight:phase", "waiting");
            self.emitted = try tx_grpc.Intent.emitInTurn(turn, self.act, self.dr);
        }
    };
    var init_h: InitHandler = .{ .act = actor, .dr = draft };

    const inbox_before = (try Queue.apply(&arena, client, .{ .observe = actor.inbox })).cut.next;
    const meta_before = (try KV.apply(&arena, client, .{ .observe = state.grpc_metadata.object })).definition.position.next_lsn;
    try init.io.sleep(.fromMilliseconds(150), .awake);
    try runActorTurn(init, url, state.bootstrap.catalog, grpc_principal, actor, activation, .{ .context = &init_h, .run = InitHandler.run }, .committed);
    const t_enqueued = std.Io.Clock.awake.now(init.io);
    try awaitMetadataAdvance(init, &arena, client, state.grpc_metadata.object, meta_before);
    const wake_ms = t_enqueued.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds();
    try awaitInboxReply(init, &arena, client, actor.inbox, inbox_before);

    const ReplyHandler = struct {
        alloc: std.mem.Allocator,
        corr: u64,
        received: ?tx_grpc.Intent.Completion = null,
        fn run(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            const env = turn.context.envelope orelse return error.MissingReplyEnvelope;
            if (env.kind != .reply or env.correlation != self.corr) return error.UnexpectedReplyEnvelope;
            self.received = (try tx_grpc.Intent.Completion.decodeOwned(self.alloc, turn.input)).value;
            try turn.put("flight:phase", "observed");
        }
    };
    var rep_h: ReplyHandler = .{
        .alloc = arena.allocator(),
        .corr = init_h.emitted.?.correlation,
    };
    try runActorTurn(init, url, state.bootstrap.catalog, grpc_principal, actor, activation, .{ .context = &rep_h, .run = ReplyHandler.run }, .committed);
    const flight_comp = rep_h.received orelse return error.MissingFlightCompletion;
    if (flight_comp.disposition != .observed) {
        std.debug.print("firstWorkFlight unexpected disposition={s} diagnostic={?s}\n", .{ @tagName(flight_comp.disposition), flight_comp.diagnostic });
    }
    try t.expectEqual(tx_grpc.Intent.Disposition.observed, flight_comp.disposition);
    try t.expectEqual(@as(?u32, 0), flight_comp.status);
    try t.expectEqualDeep(original.capture, flight_comp.capture);
    const complete_ms = t_enqueued.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds();

    const workspace = try init.gpa.alloc(u8, 8 * 1024 * 1024 + 65536);
    defer init.gpa.free(workspace);
    const ReplayOnce = struct {
        fn run(alloc: std.mem.Allocator, cl: c.DirectTableClient, acct: [32]u8, replay_base: u64, orig: x.records.Original, ws: []u8) !u64 {
            var replay = try tx_flight.Replay.open(alloc, cl, acct, 1, replay_base, orig, 0);
            defer replay.deinit();
            var r_count: u64 = 0;
            var done = false;
            while (try replay.next(ws)) |event| switch (event) {
                .schema => {},
                .batch => |captured| {
                    var fixed: std.heap.FixedBufferAllocator = .init(ws);
                    var input: std.Io.Reader = .fixed(captured.ipc);
                    var reader = a.IpcStreamReader(*std.Io.Reader).init(fixed.allocator(), &input);
                    defer reader.deinit();
                    _ = try reader.readSchema();
                    var batch = (try reader.nextRecordBatch()).?;
                    defer batch.deinit();
                    const ids: a.Int64Array = .{ .data = batch.column(0).data() };
                    const values: a.Int64Array = .{ .data = batch.column(1).data() };
                    for (0..batch.numRows()) |index| {
                        try t.expectEqual(@as(i64, @intCast(r_count)), try ids.value(index));
                        try t.expectEqual(r_count % 5 == 0, values.data.isNull(index));
                        if (r_count % 5 != 0) try t.expectEqual(@as(i64, @intCast(9007199254740993 + r_count)), try values.value(index));
                        r_count += 1;
                    }
                },
                .complete => |outcome| {
                    try t.expectEqual(@as(u32, 0), outcome.status);
                    done = true;
                },
            };
            try t.expect(done and r_count == 6 and replay.batches == 1);
            return r_count;
        }
    };
    const rows = blk: {
        var last_err: anyerror = error.AuthorityUnavailable;
        for (0..32) |attempt| {
            if (ReplayOnce.run(init.gpa, client, caller_account, base + 1200 + attempt * 50, original, workspace)) |cnt| {
                break :blk cnt;
            } else |err| {
                if (!isHttpCapacity(client, err)) return err;
                last_err = err;
                try sleepCapacity(init.io, attempt);
            }
        }
        return last_err;
    };

    try emitStdout(init, .{ .flight_ok = true, .first_work_ms = wake_ms, .wake_ms = wake_ms, .complete_ms = complete_ms, .rows = rows });
}

fn firstWorkQuery(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 20000;
    var epoch: ?u64 = null;
    const req_client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, query_requester_principal, &epoch);

    const base = state.next_op_base;
    state.next_op_base += 10000;
    try saveJson(init, state_path, state);

    // 1. Build Table query bundle (`SELECT id, tier, cents FROM activation_orders WHERE cents >= 500`, 21 rows)
    const look_action: w.Action = .{ .lookup = .{ .namespace = 1, .name = "activation_orders" } };
    const look = try retryCapacity(init.io, req_client, c.DirectTableClient.call, .{ req_client, look_action });
    defer look.deinit();
    const tbl_def = look.value.result.lookup.?;
    const raw_schema = try tbl_def.schema.decode(arena.allocator(), f.TableSchema.max_bytes);
    const tbl_target: r.TableTarget = .{
        .scope = req_client.connection.scope,
        .owner = req_client.connection.audience,
        .branch = req_client.connection.branch,
        .namespace = 1,
        .object = tbl_def.interpretation.interpretation.object.object,
        .interpretation = tbl_def.interpretation,
        .schema_bytes = try w.Binary.encode(arena.allocator(), raw_schema),
    };
    var schema_owned = try tbl_target.decodeSchema(arena.allocator());
    defer schema_owned.deinit();
    var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
    const row_type = try schema_owned.schema.rowType(&fields);
    var compiled = try f.TableSelect.compile(arena.allocator(), "SELECT id, tier, cents FROM activation_orders WHERE cents >= 500", "activation_orders", row_type, try tbl_target.fingerprint(), null);
    defer compiled.deinit();
    var plan_buf: [f.LogicalPlanCodec.max_bytes]u8 = undefined;
    const plan_encoded = try f.LogicalPlanCodec.encode(compiled.plan, &plan_buf);
    const unsigned_tbl: r.Bundle = .{
        .definition = g.current_definition,
        .requester = query_requester_principal,
        .correlation = 701,
        .limits = .{ .pages = 64, .segments = 64, .result_bytes = 512 * 1024, .work_steps = 10000 },
        .target = .{ .table = .{ .source = tbl_target, .plan_bytes = try w.Binary.encode(arena.allocator(), plan_encoded) } },
        .delegations = &.{},
    };
    const purpose_tbl = try unsigned_tbl.purposeContext(req_client.connection.audience, state.query_storage.control_kv.object);
    const grant_tbl_binding: c.DirectReadDelegation.Binding = .{
        .definition = g.current_definition,
        .connection = req_client.connection,
        .executor = query_worker_principal,
        .interpretation = tbl_def.interpretation.interpretation,
        .expected = tbl_def.position,
        .selection = .current,
        .owner = op(req_client, base + 10),
        .retention = .snapshot,
        .purpose = purpose_tbl,
    };
    const grant_tbl = try retryCapacity(init.io, req_client, c.DirectReadDelegation.prepare, .{ req_client, grant_tbl_binding });
    const grants_tbl = [1]c.DirectReadDelegation{grant_tbl};
    const tbl_bundle = try retryCapacity(init.io, req_client, r.Bundle.authorize, .{ unsigned_tbl, arena.allocator(), authClient(req_client), req_client.connection.audience, state.query_storage.control_kv.object, &grants_tbl });

    // 2. Build KV query bundle (`activation_kv`, prefix `"item/"`, 6 entries)
    const kv_look_action: w.Action = .{ .kv_lookup = .{ .namespace = 1, .name = "activation_kv" } };
    const kv_look = try retryCapacity(init.io, req_client, c.DirectTableClient.call, .{ req_client, kv_look_action });
    defer kv_look.deinit();
    const kv_found = kv_look.value.result.kv_lookup.?;
    const kv_obs = (try KV.apply(&arena, req_client, .{ .observe = kv_found.interpretation.interpretation.object })).definition;
    const kv_mode: r.KVMode = .{ .declared = .{ .value_type = .utf8, .nullable = false } };
    const kv_target: r.KVTarget = .{
        .scope = req_client.connection.scope,
        .owner = req_client.connection.audience,
        .branch = req_client.connection.branch,
        .namespace = 1,
        .object = kv_obs.interpretation.interpretation.object.object,
        .interpretation = kv_obs.interpretation,
        .prefix = try w.Binary.encode(arena.allocator(), "item/"),
        .mode = kv_mode,
    };
    var kv_fields: [2]f.Types.Field = undefined;
    const kv_row_type = kv_mode.schema(&kv_fields);
    var kv_compiled = try f.TableSelect.compile(arena.allocator(), "SELECT key, value FROM activation_kv", "activation_kv", kv_row_type, try kv_target.fingerprint(), null);
    defer kv_compiled.deinit();
    var kv_plan_buf: [f.LogicalPlanCodec.max_bytes]u8 = undefined;
    const kv_plan_encoded = try f.LogicalPlanCodec.encode(kv_compiled.plan, &kv_plan_buf);
    const unsigned_kv: r.Bundle = .{
        .definition = g.current_definition,
        .requester = query_requester_principal,
        .correlation = 702,
        .limits = .{ .pages = 64, .segments = 64, .result_bytes = 512 * 1024, .work_steps = 10000 },
        .target = .{ .kv = .{ .source = kv_target, .plan_bytes = try w.Binary.encode(arena.allocator(), kv_plan_encoded) } },
        .delegations = &.{},
    };
    const purpose_kv = try unsigned_kv.purposeContext(req_client.connection.audience, state.query_storage.control_kv.object);
    const grant_kv_binding: c.DirectReadDelegation.Binding = .{
        .definition = g.current_definition,
        .connection = req_client.connection,
        .executor = query_worker_principal,
        .interpretation = kv_obs.interpretation.interpretation,
        .expected = kv_obs.position,
        .selection = .current,
        .owner = op(req_client, base + 20),
        .retention = .snapshot,
        .purpose = purpose_kv,
    };
    const grant_kv = try retryCapacity(init.io, req_client, c.DirectReadDelegation.prepare, .{ req_client, grant_kv_binding });
    const grants_kv = [1]c.DirectReadDelegation{grant_kv};
    const kv_bundle = try retryCapacity(init.io, req_client, r.Bundle.authorize, .{ unsigned_kv, arena.allocator(), authClient(req_client), req_client.connection.audience, state.query_storage.control_kv.object, &grants_kv });

    var staging = Staging.init(init.gpa, req_client);
    defer staging.deinit();
    const tbl_raw = try p.Json.valueAllocBounded(arena.allocator(), tbl_bundle, r.max_bundle_bytes);
    const tbl_sha = r.sha256(tbl_raw);
    _ = try retryCapacity(init.io, req_client, Upload.begin, .{ &arena, req_client, state.query_storage, base + 100, query_requester_principal, 701, tbl_raw.len, tbl_sha });
    _ = try retryCapacity(init.io, req_client, Upload.part, .{ &staging, state.query_storage, state.query_account, base + 120, query_requester_principal, 701, @as(u32, 0), tbl_raw });
    _ = try retryCapacity(init.io, req_client, Upload.seal, .{ &arena, req_client, state.query_storage, base + 180, query_requester_principal, 701 });
    _ = try retryCapacity(init.io, req_client, Upload.prepare, .{ &arena, req_client, state.query_storage, base + 190, query_requester_principal, 701 });

    const kv_raw = try p.Json.valueAllocBounded(arena.allocator(), kv_bundle, r.max_bundle_bytes);
    const kv_sha = r.sha256(kv_raw);
    _ = try retryCapacity(init.io, req_client, Upload.begin, .{ &arena, req_client, state.query_storage, base + 200, query_requester_principal, 702, kv_raw.len, kv_sha });
    _ = try retryCapacity(init.io, req_client, Upload.part, .{ &staging, state.query_storage, state.query_account, base + 220, query_requester_principal, 702, @as(u32, 0), kv_raw });
    _ = try retryCapacity(init.io, req_client, Upload.seal, .{ &arena, req_client, state.query_storage, base + 280, query_requester_principal, 702 });
    _ = try retryCapacity(init.io, req_client, Upload.prepare, .{ &arena, req_client, state.query_storage, base + 290, query_requester_principal, 702 });

    try init.io.sleep(.fromMilliseconds(150), .awake);
    const cmd_701: Command.Command = .{
        .definition = g.current_definition,
        .job_id = 701,
        .action = .{ .submit = .{
            .requester = query_requester_principal,
            .upload_id = 701,
            .reply = .{ .queue = state.query_reply_inbox, .caller_pid = state.query_caller_pid, .generation = 1, .correlation = 701 },
        } },
    };
    const enq_701 = try retryCapacity(init.io, req_client, Command.enqueue, .{ &arena, req_client, state.query_work_queue, base + 300, cmd_701 });
    const t_enqueued = std.Io.Clock.awake.now(init.io);
    try awaitQueueClaimAdvance(init, &arena, req_client, state.query_work_queue, enq_701.accepted.next_lsn);
    const wake_ms = t_enqueued.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds();

    while (t_enqueued.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds() < 180000) {
        if (try retryCapacity(init.io, req_client, Capture.inspectJob, .{ &arena, req_client, state.query_storage, @as(u64, 701) })) |snap| {
            if (snap.record.phase.terminal() and snap.record.reply_sent) break;
        }
        try init.io.sleep(.fromMilliseconds(150), .awake);
    } else return error.JobWaitTimeout;
    const complete_ms = t_enqueued.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds();

    const cmd_702: Command.Command = .{
        .definition = g.current_definition,
        .job_id = 702,
        .action = .{ .submit = .{
            .requester = query_requester_principal,
            .upload_id = 702,
            .reply = .{ .queue = state.query_reply_inbox, .caller_pid = state.query_caller_pid, .generation = 1, .correlation = 702 },
        } },
    };
    _ = try retryCapacity(init.io, req_client, Command.enqueue, .{ &arena, req_client, state.query_work_queue, base + 310, cmd_702 });
    const t1 = std.Io.Clock.awake.now(init.io);
    while (t1.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds() < 180000) {
        if (try retryCapacity(init.io, req_client, Capture.inspectJob, .{ &arena, req_client, state.query_storage, @as(u64, 702) })) |snap| {
            if (snap.record.phase.terminal() and snap.record.reply_sent) break;
        }
        try init.io.sleep(.fromMilliseconds(150), .awake);
    } else return error.JobWaitTimeout;

    const job_701 = (try retryCapacity(init.io, req_client, Capture.inspectJob, .{ &arena, req_client, state.query_storage, @as(u64, 701) })).?.record;
    const job_702 = (try retryCapacity(init.io, req_client, Capture.inspectJob, .{ &arena, req_client, state.query_storage, @as(u64, 702) })).?.record;
    try t.expectEqual(.complete, job_701.phase);
    try t.expectEqual(.complete, job_702.phase);
    try t.expectEqual(.closed, (try retryCapacity(init.io, req_client, Pin.inspect, .{ &arena, req_client, state.query_storage, @as(u64, 701), @as(u32, 0) })).?.record.phase);
    try t.expectEqual(.closed, (try retryCapacity(init.io, req_client, Pin.inspect, .{ &arena, req_client, state.query_storage, @as(u64, 702), @as(u32, 0) })).?.record.phase);

    const mf_701 = try retryCapacity(init.io, req_client, Result.readManifest, .{ &arena, req_client, state.query_storage, @as(u64, 701) });
    const mf_702 = try retryCapacity(init.io, req_client, Result.readManifest, .{ &arena, req_client, state.query_storage, @as(u64, 702) });
    try t.expectEqual(@as(u64, 21), mf_701.rows);
    try t.expectEqual(@as(u64, 6), mf_702.rows);

    try emitStdout(init, .{ .query_ok = true, .first_work_ms = wake_ms, .wake_ms = wake_ms, .complete_ms = complete_ms, .table_rows = mf_701.rows, .kv_rows = mf_702.rows });
}

fn enqueueOneWaitRow(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, target: p.StreamQueue.Partition, op_id: u64, key_val: i64, msg: []const u8, visible_ms: u64) !void {
    const cells = [_]f.Types.Values.Cell{
        .{ .value = .{ .atom = .{ .signed = key_val } } },
        .{ .value = .{ .atom = .{ .bytes = msg } } },
    };
    const batch_buf = try arena.allocator().alloc(u8, 8192);
    const payload = try c.storage.LogBatch.encode(Runner.logSchema(target.interpretation.object.object), op(client, op_id), .queue, &.{.{ .cells = &cells, .visible_ms = visible_ms }}, batch_buf);
    _ = try Queue.apply(arena, client, .{ .mutate = .{
        .work = .{ .enqueue = .{
            .target = target,
            .operation = op(client, op_id),
            .kind = .queue,
            .producer = null,
            .rows = 1,
            .payload = c.storage.LogBatch.content(payload),
        } },
        .payload = payload,
    } });
}

fn settleWaitClaim(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, claim: p.StreamQueue.ClaimReceipt, op_base: u64) ![]const u8 {
    const page = (try Queue.apply(arena, client, .{ .page = .{
        .cursor = .{ .receipt = claim, .next = 0 },
        .limits = .{ .rows = 1, .encoded_bytes = 16384 },
    } })).page;
    try t.expectEqual(@as(usize, 1), page.rows.len);
    const row = page.rows[0];
    _ = try Queue.apply(arena, client, .{ .mutate = .{ .work = .{ .settle = .{
        .operation = op(client, op_base),
        .lease = row.lease.original,
        .action = .ack,
    } } } });
    _ = try Queue.apply(arena, client, .{ .mutate = .{ .work = .{ .release = .{
        .operation = op(client, op_base + 1),
        .claim = claim,
    } } } });
    return row.value.cells[1].value.atom.bytes;
}

fn exerciseQueueWaits(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;
    const base = state.next_op_base;
    state.next_op_base += 5000;
    try saveJson(init, state_path, state);

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, query_owner_principal, &epoch);
    const target = state.waiter_limit_queue;

    // 1. Check -> register -> recheck concurrent enqueue wakeup
    const EnqueueThread = struct {
        io: std.Io,
        gpa: std.mem.Allocator,
        endpoint_url: []const u8,
        cat: c.DirectCatalog.Configuration,
        q_target: p.StreamQueue.Partition,
        op_id: u64,
        key_val: i64,
        msg: []const u8,
        delay_ms: u32,
        err: ?anyerror = null,

        fn run(self: *@This()) void {
            self.runFallible() catch |e| {
                self.err = e;
            };
        }
        fn runFallible(self: *@This()) !void {
            try self.io.sleep(.fromMilliseconds(self.delay_ms), .awake);
            var th_arena: std.heap.ArenaAllocator = .init(self.gpa);
            defer th_arena.deinit();
            var th_wire = c.client.Client.init(self.gpa, self.io, self.endpoint_url);
            defer th_wire.deinit();
            th_wire.timeout_ms = 10000;
            var th_epoch: ?u64 = null;
            const th_client = try makeClient(self.gpa, &th_wire, self.cat, query_owner_principal, &th_epoch);
            try enqueueOneWaitRow(&th_arena, th_client, self.q_target, self.op_id, self.key_val, self.msg, 0);
        }
    };

    var enq_ctx: EnqueueThread = .{
        .io = init.io,
        .gpa = init.gpa,
        .endpoint_url = url,
        .cat = state.bootstrap.catalog,
        .q_target = target,
        .op_id = base + 1,
        .key_val = 10,
        .msg = "wakeup-1",
        .delay_ms = 75,
    };
    const enq_thread = try std.Thread.spawn(.{}, EnqueueThread.run, .{&enq_ctx});
    const t_wake = std.Io.Clock.awake.now(init.io);
    const wake_res = try Queue.apply(&arena, client, .{ .wait = .{
        .claim = .{ .target = target, .operation = op(client, base + 2), .maximum = 1, .lease_ms = 10000, .predicate = null },
        .milliseconds = 1000,
    } });
    const wake_ms = t_wake.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds();
    enq_thread.join();
    if (enq_ctx.err) |e| return e;
    try t.expect(wake_res == .operation and wake_res.operation != null and wake_res.operation.?.claim.rows == 1);
    try t.expect(wake_ms < 600);
    const msg_1 = try settleWaitClaim(&arena, client, wake_res.operation.?.claim, base + 3);
    try t.expectEqualStrings("wakeup-1", msg_1);

    // 2. Delayed visibility (`visible_ms = current_time.earliest_ms + 350`) waking a parked 1,000 ms QueueWait
    const time_bounds = (try Queue.apply(&arena, client, .{ .current_time = target })).current_time;
    try time_bounds.validate();
    const delayed_visible_ms = time_bounds.time.earliest_ms + 350;
    try enqueueOneWaitRow(&arena, client, target, base + 20, 20, "delayed-vis", delayed_visible_ms);

    // Non-blocking claim before `visible_ms` must return 0 rows!
    const early_claim = try Queue.apply(&arena, client, .{ .mutate = .{ .work = .{ .claim = .{
        .target = target,
        .operation = op(client, base + 21),
        .maximum = 1,
        .lease_ms = 10000,
        .predicate = null,
    } } } });
    try t.expect(early_claim == .operation and early_claim.operation.?.claim.rows == 0);

    const t_vis = std.Io.Clock.awake.now(init.io);
    const vis_res = try Queue.apply(&arena, client, .{ .wait = .{
        .claim = .{ .target = target, .operation = op(client, base + 22), .maximum = 1, .lease_ms = 10000, .predicate = null },
        .milliseconds = 1000,
    } });
    const delayed_ms = t_vis.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds();
    try t.expect(vis_res == .operation and vis_res.operation != null and vis_res.operation.?.claim.rows == 1);
    try t.expect(delayed_ms >= 200 and delayed_ms < 950);
    const msg_vis = try settleWaitClaim(&arena, client, vis_res.operation.?.claim, base + 23);
    try t.expectEqualStrings("delayed-vis", msg_vis);

    // 3. Waiter-slot exhaustion (`limits.waiters = 2` -> 3rd concurrent QueueWait rejects with QueueWaitCapacity / Conflict)
    const ParkedWaiter = struct {
        io: std.Io,
        gpa: std.mem.Allocator,
        endpoint_url: []const u8,
        cat: c.DirectCatalog.Configuration,
        q_target: p.StreamQueue.Partition,
        claim_op: u64,
        settle_base: u64,
        claimed_rows: u64 = 0,
        err: ?anyerror = null,

        fn run(self: *@This()) void {
            self.runFallible() catch |e| {
                self.err = e;
            };
        }
        fn runFallible(self: *@This()) !void {
            var th_arena: std.heap.ArenaAllocator = .init(self.gpa);
            defer th_arena.deinit();
            var th_wire = c.client.Client.init(self.gpa, self.io, self.endpoint_url);
            defer th_wire.deinit();
            th_wire.timeout_ms = 10000;
            var th_epoch: ?u64 = null;
            const th_client = try makeClient(self.gpa, &th_wire, self.cat, query_owner_principal, &th_epoch);
            const res = try Queue.apply(&th_arena, th_client, .{ .wait = .{
                .claim = .{ .target = self.q_target, .operation = op(th_client, self.claim_op), .maximum = 1, .lease_ms = 10000, .predicate = null },
                .milliseconds = 1000,
            } });
            if (res == .operation and res.operation != null and res.operation.?.claim.rows == 1) {
                self.claimed_rows = 1;
                _ = try settleWaitClaim(&th_arena, th_client, res.operation.?.claim, self.settle_base);
            }
        }
    };

    var w1: ParkedWaiter = .{ .io = init.io, .gpa = init.gpa, .endpoint_url = url, .cat = state.bootstrap.catalog, .q_target = target, .claim_op = base + 40, .settle_base = base + 41 };
    var w2: ParkedWaiter = .{ .io = init.io, .gpa = init.gpa, .endpoint_url = url, .cat = state.bootstrap.catalog, .q_target = target, .claim_op = base + 50, .settle_base = base + 51 };
    const th1 = try std.Thread.spawn(.{}, ParkedWaiter.run, .{&w1});
    const th2 = try std.Thread.spawn(.{}, ParkedWaiter.run, .{&w2});
    try init.io.sleep(.fromMilliseconds(100), .awake);

    try t.expectError(error.AuthorityUnavailable, Queue.apply(&arena, client, .{ .wait = .{
        .claim = .{ .target = target, .operation = op(client, base + 60), .maximum = 1, .lease_ms = 10000, .predicate = null },
        .milliseconds = 1000,
    } }));
    try t.expectEqual(p.ErrorCode.ControlCapacity, wire.last_rejection.?);

    try enqueueOneWaitRow(&arena, client, target, base + 65, 31, "w1-item", 0);
    try enqueueOneWaitRow(&arena, client, target, base + 66, 32, "w2-item", 0);
    th1.join();
    th2.join();
    if (w1.err) |e| return e;
    if (w2.err) |e| return e;
    try t.expectEqual(@as(u64, 1), w1.claimed_rows);
    try t.expectEqual(@as(u64, 1), w2.claimed_rows);

    // 4. Sign a raw `/table/v1` QueueWait HTTP body so Python can abruptly disconnect a raw TCP socket mid-wait,
    //    then `verify-disconnect` proves zero phantom claim and immediate waiter-slot release.
    const disc_claim: p.StreamQueue.Claim = .{
        .target = target,
        .operation = op(client, base + 80),
        .maximum = 1,
        .lease_ms = 10000,
        .predicate = null,
    };
    const action: w.Action = .{ .queue = .{ .wait = .{ .claim = disc_claim, .milliseconds = 1000 } } };
    const req_wire = try client.signed(action, @splat(0x5a));
    const raw_wait_body = try p.Json.valueAlloc(arena.allocator(), req_wire);

    try emitStdout(init, .{
        .queue_waits_ok = true,
        .wake_ms = wake_ms,
        .delayed_ms = delayed_ms,
        .disconnect_claim_op = base + 80,
        .disconnect_wait_body = raw_wait_body,
    });
}

fn verifyDisconnectAndReclaim(init: std.process.Init, url: []const u8, state_path: []const u8, disc_claim_op: u64) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;
    const base = state.next_op_base;
    state.next_op_base += 1000;
    try saveJson(init, state_path, state);

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 10000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, query_owner_principal, &epoch);
    const target = state.waiter_limit_queue;

    // Enqueue 1 row after the TCP client disconnected mid-wait: the disconnected waiter MUST NOT claim it!
    try enqueueOneWaitRow(&arena, client, target, base + 1, 91, "after-disconnect", 0);
    const disc_claim: p.StreamQueue.Claim = .{
        .target = target,
        .operation = op(client, disc_claim_op),
        .maximum = 1,
        .lease_ms = 10000,
        .predicate = null,
    };
    const known = try Queue.apply(&arena, client, .{ .operation = .{ .claim = disc_claim } });
    try t.expect(known == .operation and known.operation == null);

    // And a live caller immediately claims that row!
    const claimed = try Queue.apply(&arena, client, .{ .mutate = .{ .work = .{ .claim = .{
        .target = target,
        .operation = op(client, base + 2),
        .maximum = 1,
        .lease_ms = 10000,
        .predicate = null,
    } } } });
    try t.expect(claimed == .operation and claimed.operation != null and claimed.operation.?.claim.rows == 1);
    const msg = try settleWaitClaim(&arena, client, claimed.operation.?.claim, base + 3);
    try t.expectEqualStrings("after-disconnect", msg);

    // Waiter slot was immediately reclaimed: 2 fresh timed-out 50ms waits succeed concurrently on `limits.waiters = 2`!
    const QuickWait = struct {
        io: std.Io,
        gpa: std.mem.Allocator,
        endpoint_url: []const u8,
        cat: c.DirectCatalog.Configuration,
        q_target: p.StreamQueue.Partition,
        op_id: u64,
        err: ?anyerror = null,
        fn run(self: *@This()) void {
            var th_arena: std.heap.ArenaAllocator = .init(self.gpa);
            defer th_arena.deinit();
            var th_wire = c.client.Client.init(self.gpa, self.io, self.endpoint_url);
            defer th_wire.deinit();
            var th_ep: ?u64 = null;
            const th_c = makeClient(self.gpa, &th_wire, self.cat, query_owner_principal, &th_ep) catch |e| {
                self.err = e;
                return;
            };
            const r_wait = Queue.apply(&th_arena, th_c, .{ .wait = .{
                .claim = .{ .target = self.q_target, .operation = op(th_c, self.op_id), .maximum = 1, .lease_ms = 10000, .predicate = null },
                .milliseconds = 120,
            } }) catch |e| {
                self.err = e;
                return;
            };
            if (r_wait != .timed_out) self.err = error.UnexpectedWaitOutcome;
        }
    };
    var q1: QuickWait = .{ .io = init.io, .gpa = init.gpa, .endpoint_url = url, .cat = state.bootstrap.catalog, .q_target = target, .op_id = base + 10 };
    var q2: QuickWait = .{ .io = init.io, .gpa = init.gpa, .endpoint_url = url, .cat = state.bootstrap.catalog, .q_target = target, .op_id = base + 11 };
    const tq1 = try std.Thread.spawn(.{}, QuickWait.run, .{&q1});
    const tq2 = try std.Thread.spawn(.{}, QuickWait.run, .{&q2});
    tq1.join();
    tq2.join();
    if (q1.err) |e| return e;
    if (q2.err) |e| return e;

    try emitStdout(init, .{ .disconnect_reclaim_ok = true });
}

fn enqueueHttpBatch(
    init: std.process.Init,
    url: []const u8,
    state_path: []const u8,
    ca_file: []const u8,
    http_port: u16,
    count: usize,
    tag: []const u8,
    prelink_htac: bool,
    stop_pid: ?std.c.pid_t,
) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    var state = parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 20000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, http_principal, &epoch);
    const actor = state.http_actor;
    const caller_account = try x.records.hash("transit.http.sa.caller.v1", .{ .pid = actor.pid, .principal = http_principal });

    const activation: p.Transaction.Execution = .{
        .realm = realm_id,
        .pid = actor.pid,
        .principal = http_principal,
        .generation = 1,
        .code = 1,
        .workload = null,
        .input = null,
    };

    const endpoint: tx_http.http.Transport.Endpoint = .{
        .host = "localhost",
        .address = "127.0.0.1",
        .port = http_port,
        .tls = true,
        .ca_file = ca_file,
        .timeout_ms = 300000,
        .request_bytes = 65536,
        .response_bytes = 262144,
        .response_headers = &.{ "content-type", "x-request-id" },
    };

    var calls = try arena.allocator().alloc(SavedBatchCall, count);
    var intents = try arena.allocator().alloc(tx_http.Intent.Record, count);
    var drafts = try arena.allocator().alloc(tx_http.Intent.PreparedDraft, count);
    var originals = try arena.allocator().alloc(x.records.Original, count);

    const group_count = (count + 3) / 4;
    var trigger_ops = try arena.allocator().alloc(d.Operation, group_count);
    for (0..group_count) |g_idx| {
        const g_base = state.next_op_base;
        state.next_op_base += 100;
        const trigger = try std.fmt.allocPrint(arena.allocator(), "batch-{s}-g{d}", .{ tag, g_idx });
        const enq_op = op(client, g_base + 1);
        try enqueueCastTrigger(&arena, client, actor, enq_op, trigger);
        trigger_ops[g_idx] = enq_op;
    }

    for (0..count) |i| {
        const base = state.next_op_base;
        state.next_op_base += 4000;
        const enq_op = trigger_ops[i / 4];

        const now_ms: u64 = @intCast(std.Io.Clock.real.now(init.io).toMilliseconds());
        const deadline_ms = now_ms + 3_600_000;
        const original: x.records.Original = .{
            .capture = op(client, base + 100),
            .caller = actor.pid,
            .input = .{ .target = actor.inbox, .operation = enq_op, .ordinal = 0 },
            .protocol = tx_http.protocol_format,
            .metadata = state.http_metadata,
            .stream = partOf(state.http_stream),
            .outbox = actor.outbox,
            .destination = uninstalledDef(client, 591001),
            .policy = uninstalledDef(client, 591002),
            .deadline_ms = deadline_ms,
            .parent = null,
            .limits = .{ .chunk_bytes = 8192, .bytes = 262144, .chunks = 64, .followups = 1 },
        };
        const target_path = try std.fmt.allocPrint(arena.allocator(), "/{s}/{d}", .{ tag, i });
        const body = try std.fmt.allocPrint(arena.allocator(), "payload-{s}-{d}", .{ tag, i });
        const req: tx_http.http.Request = .{
            .method = .POST,
            .target = &.{.{ .literal = target_path }},
            .body_bytes = body.len,
            .headers = &.{
                .{ .name = "Content-Type", .value = &.{.{ .literal = "application/octet-stream" }} },
                .{ .name = "Authorization", .value = &.{ .{ .literal = "Bearer " }, .{ .secret = .{ .binding = "api", .version = 1 } } } },
            },
        };
        const prep_opts: tx_http.Capture.PrepareOptions = .{
            .client = client,
            .io = init.io,
            .account = caller_account,
            .namespace = 1,
            .base = base + 200,
            .stream = state.http_stream,
            .staging = state.http_staging,
            .original = original,
            .endpoint_revision = 1,
            .endpoint = endpoint,
            .credentials = &.{.{ .binding = "api", .version = 1, .header = "Authorization", .file = "unused" }},
            .request = req,
            .body = body,
            .reconcile_before_ms = deadline_ms,
        };
        drafts[i] = try retryCapacity(init.io, client, tx_http.Capture.prepareRequest, .{ init.gpa, prep_opts });
        originals[i] = original;
    }

    if (stop_pid) |pid| {
        _ = std.c.kill(pid, .STOP);
        try init.io.sleep(.fromMilliseconds(1150), .awake);
    }

    for (0..group_count) |g_idx| {
        const start_i = g_idx * 4;
        const end_i = @min(count, start_i + 4);
        const slice_len = end_i - start_i;
        const BatchGroupHandler = struct {
            act: Actor.Declaration,
            drs: []const tx_http.Intent.PreparedDraft,
            emitted: [4]?tx_http.Intent.Record = @splat(null),
            fn run(raw: *anyopaque, turn: *s.Turn) !void {
                const self: *@This() = @ptrCast(@alignCast(raw));
                for (self.drs, 0..) |dr, idx| {
                    self.emitted[idx] = try tx_http.Intent.emitInTurn(turn, self.act, dr);
                }
            }
        };
        var bh: BatchGroupHandler = .{ .act = actor, .drs = drafts[start_i..end_i] };
        try runActorTurn(init, url, state.bootstrap.catalog, http_principal, actor, activation, .{ .context = &bh, .run = BatchGroupHandler.run }, .committed);
        for (0..slice_len) |offset| {
            const idx = start_i + offset;
            intents[idx] = bh.emitted[offset].?;
            calls[idx] = .{
                .original = originals[idx],
                .request_seal = drafts[idx].request_seal,
                .caller_hold = drafts[idx].caller_hold,
                .correlation = bh.emitted[offset].?.correlation,
            };
        }
    }

    if (prelink_htac) {
        // Insert all `count` (`9 > 8` single-page `KV.scan` limit) `"HTAC"` records directly into
        // `http_metadata` KV so a restarting `http-worker` (`max_active_slots = 2`) must page across
        // multiple 8-entry `"HTAC"` `KV.scan` pages while obeying `max_active_slots = 2`!
        for (intents, 0..) |intent_rec, idx| {
            const node: tx_http.Intent.ActiveNode = .{
                .definition = g.current_definition,
                .intent = intent_rec,
                .pending_completion_tx = null,
                .completion_attempts = 0,
            };
            const node_key = try arena.allocator().create([tx_http.Intent.active_key_bytes]u8);
            node_key.* = try tx_http.Intent.activeNodeKey(actor.outbox, intent_rec.original.capture);
            const mut = try KV.prepareMutation(&arena, .{
                .definition = g.current_definition,
                .identity = op(client, state.next_op_base + idx + 1),
                .target = state.http_metadata.object,
                .action = .insert,
                .expected_definition = state.http_metadata,
                .expected_data = null,
                .intent = undefined,
            }, Store.spec, &.{
                .{ .put = .{
                    .key = node_key,
                    .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), node, x.records.record_bytes) } } },
                    .expect = .absent,
                } },
            });
            _ = try KV.apply(&arena, client, .{ .mutate = mut });
        }
        state.next_op_base += count + 100;
    }

    state.batch_calls = calls;
    try saveJson(init, state_path, state);
    try emitStdout(init, .{ .enqueued = count, .prelinked = prelink_htac });
}

fn inspectHttpSaturation(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var last_err: anyerror = error.AuthorityUnavailable;
    for (0..24) |attempt| {
        if (inspectHttpSaturationOnce(init, url, state_path)) |_| return else |err| {
            if (err != error.AuthorityUnavailable and err != error.Conflict and !c.client.Client.unavailable(err)) return err;
            last_err = err;
            try sleepCapacity(init.io, attempt);
        }
    }
    return last_err;
}

fn inspectHttpSaturationOnce(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    const state = parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 10000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, http_principal, &epoch);

    // Count active `"HTAC"` entries via paged `KV.scan` (`limits.rows = 8`)
    const def = (try KV.apply(&arena, client, .{ .observe = state.http_metadata.object })).definition;
    var htac_count: usize = 0;
    var pages: usize = 0;
    if (def.position.next_lsn > 1) {
        const pin_owner = op(client, state.next_op_base + 900_000 + @as(u64, @intCast(@mod(std.Io.Clock.real.now(init.io).toNanoseconds(), 90_000))));
        const pin_handle = (try KV.apply(&arena, client, .{ .capture_pin = .{
            .object = state.http_metadata.object,
            .owner = pin_owner,
            .expected = def.position,
            .selection = .current,
            .interpretation = state.http_metadata,
        } })).pin;
        defer KV.closeOriginalCapture(client, state.http_metadata, pin_owner, def.position, pin_handle) catch {};

        const prefix = try tx_http.Intent.activePrefix(state.http_actor.outbox);
        var after: ?[]const u8 = null;
        while (true) {
            const page = (try KV.apply(&arena, client, .{ .scan = .{
                .object = state.http_metadata.object,
                .source = pin_handle,
                .prefix = &prefix,
                .after = after,
                .limits = .{ .rows = 8, .encoded_bytes = 256 * 1024 },
            } })).page;
            pages += 1;
            htac_count += page.entries.len;
            after = page.next orelse break;
        }
    }
    try emitStdout(init, .{ .htac_active = htac_count, .scan_pages = pages });
}

fn verifyHttpBatch(init: std.process.Init, url: []const u8, state_path: []const u8, max_unknown: usize) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    const state = parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 20000;
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, state.bootstrap.catalog, http_principal, &epoch);
    const actor = state.http_actor;

    // Wait until all `state.batch_calls` have `model.completed == true`, advancing
    // monotonically across settled indices so completed captures are not re-polled.
    const started = std.Io.Clock.awake.now(init.io);
    var next_idx: usize = 0;
    while (started.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds() < 1200000) {
        while (next_idx < state.batch_calls.len) {
            const bc = state.batch_calls[next_idx];
            const st_opt = Store.readState(&arena, client, bc.original, null) catch |err| {
                if (isHttpCapacity(client, err)) break;
                return err;
            };
            if (st_opt != null and st_opt.?.state.model.completed) {
                next_idx += 1;
                continue;
            }
            break;
        }
        if (next_idx == state.batch_calls.len) break;
        try init.io.sleep(.fromMilliseconds(300), .awake);
    } else return error.BatchWaitTimeout;

    const activation: p.Transaction.Execution = .{
        .realm = realm_id,
        .pid = actor.pid,
        .principal = http_principal,
        .generation = 1,
        .code = 1,
        .workload = null,
        .input = null,
    };

    const dispositions = try arena.allocator().alloc(?@FieldType(tx_http.Intent.Completion, "disposition"), state.batch_calls.len);
    @memset(dispositions, null);

    const DrainReplyHandler = struct {
        alloc: std.mem.Allocator,
        calls: []const SavedBatchCall,
        slots: []?@FieldType(tx_http.Intent.Completion, "disposition"),
        fn run(raw: *anyopaque, turn: *s.Turn) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            const env = turn.context.envelope orelse return error.MissingReplyEnvelope;
            try t.expectEqual(Envelope.Kind.reply, env.kind);
            const comp = (try tx_http.Intent.Completion.decodeOwned(self.alloc, turn.input)).value;
            try t.expectEqual(env.correlation, comp.correlation);
            switch (comp.disposition) {
                .observed => try t.expectEqual(@as(?u16, 200), comp.status),
                .closed_unknown => {},
                .not_dispatched => return error.UnexpectedNotDispatched,
            }
            for (self.calls, 0..) |bc, idx| {
                if (bc.correlation == comp.correlation and std.meta.eql(bc.original.capture, comp.capture)) {
                    self.slots[idx] = comp.disposition;
                    return;
                }
            }
            return error.UnknownReplyCorrelation;
        }
    };
    var drain_h: DrainReplyHandler = .{
        .alloc = arena.allocator(),
        .calls = state.batch_calls,
        .slots = dispositions,
    };
    {
        var turn_wire = c.client.Client.init(init.gpa, init.io, url);
        defer turn_wire.deinit();
        turn_wire.timeout_ms = 30000;
        var turn_epoch: ?u64 = null;
        const turn_client = try makeClient(init.gpa, &turn_wire, state.bootstrap.catalog, http_principal, &turn_epoch);
        var runner = try Runner.init(init.gpa, turn_client, actor, activation);
        defer runner.deinit();
        for (0..state.batch_calls.len) |_| {
            try advanceUntil(init.io, turn_client, &runner, .{ .context = &drain_h, .run = DrainReplyHandler.run }, .committed);
        }
        try advanceUntil(init.io, turn_client, &runner, .{ .context = &drain_h, .run = DrainReplyHandler.run }, .idle);
    }
    var observed_count: usize = 0;
    var unknown_count: usize = 0;
    for (dispositions) |maybe_disp| {
        const disp = maybe_disp orelse return error.MissingBatchReply;
        switch (disp) {
            .observed => observed_count += 1,
            .closed_unknown => unknown_count += 1,
            .not_dispatched => return error.UnexpectedNotDispatched,
        }
    }
    try t.expectEqual(state.batch_calls.len, observed_count + unknown_count);
    if (unknown_count > max_unknown) {
        std.debug.print("verifyHttpBatch unexpected unknown_count={d} > max_unknown={d} (observed={d})\n", .{ unknown_count, max_unknown, observed_count });
    }
    try t.expect(unknown_count <= max_unknown);

    // Verify 0 `"HTAC"` entries remain!
    const def = (try KV.apply(&arena, client, .{ .observe = state.http_metadata.object })).definition;
    const pin_owner = op(client, state.next_op_base + 995_000 + @as(u64, @intCast(@mod(std.Io.Clock.real.now(init.io).toNanoseconds(), 90_000))));
    const pin_handle = (try KV.apply(&arena, client, .{ .capture_pin = .{
        .object = state.http_metadata.object,
        .owner = pin_owner,
        .expected = def.position,
        .selection = .current,
        .interpretation = state.http_metadata,
    } })).pin;
    defer KV.closeOriginalCapture(client, state.http_metadata, pin_owner, def.position, pin_handle) catch {};
    const prefix = try tx_http.Intent.activePrefix(actor.outbox);
    const page = (try KV.apply(&arena, client, .{ .scan = .{
        .object = state.http_metadata.object,
        .source = pin_handle,
        .prefix = &prefix,
        .limits = .{ .rows = 8, .encoded_bytes = 65536 },
    } })).page;
    try t.expectEqual(@as(usize, 0), page.entries.len);

    try emitStdout(init, .{
        .batch_verified = true,
        .observed = observed_count,
        .closed_unknown = unknown_count,
        .remaining_htac = page.entries.len,
    });
}

fn rotateQueryWorkerCredential(init: std.process.Init, url: []const u8, boot_path: []const u8, restore: bool) !void {
    const boot_parsed = try loadJson(BootstrapState, init, boot_path);
    defer boot_parsed.deinit();
    const boot = boot_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 10000;
    const root_key = try c.client.readKey(init.gpa, init.io, boot.root_seed_file);
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };

    const orig_key = try principalKey(query_worker_principal);
    const rotated_key = try p.Ed25519.KeyPair.generateDeterministic(@splat(251));
    const current_key = if (restore) rotated_key else orig_key;
    const next_key = if (restore) orig_key else rotated_key;

    var auth_id_opt: ?@FieldType(@FieldType(p.Authorization.Result, "body"), "identity") = null;
    for (0..24) |attempt| {
        if (wire.query(.{
            .realm = realm_id,
            .principal = query_worker_principal,
            .kind = .{ .authorization = .{ .kind = .identity } },
        }, current_key)) |res| {
            auth_id_opt = res.body.authorization.body.identity;
            break;
        } else |err| {
            if (err != error.AuthorityUnavailable and !c.client.Client.unavailable(err)) return err;
            try sleepCapacity(init.io, attempt);
        }
    }
    const auth_id = auth_id_opt orelse return error.AuthorityUnavailable;
    for (0..24) |attempt| {
        if (admin.change(.{ .rotate_credential = .{
            .principal = query_worker_principal,
            .expected_epoch = auth_id.credential_epoch,
            .public_key = next_key.public_key.toBytes(),
        } })) |_| break else |err| {
            if (err != error.AuthorityUnavailable and !c.client.Client.unavailable(err)) return err;
            try sleepCapacity(init.io, attempt);
        }
    } else return error.AuthorityUnavailable;
    try emitStdout(init, .{ .rotated = !restore, .restored = restore });
}

const SaturationState = struct {
    definition: g.Definition,
    catalog: c.DirectCatalog.Configuration,
    root_seed_file: []const u8,
    kv_def: d.Definition,
    kv_pin: c.storage.TablePartition.SnapshotHandle,
    table_def: d.Definition,
    table_pin: c.storage.TablePartition.SnapshotHandle,
    stream_target: p.StreamQueue.Partition,
    stream_read: p.StreamRead.Receipt,
    queue_target: p.StreamQueue.Partition,
    queue_claim: p.StreamQueue.ClaimReceipt,
    queue_lease: p.StreamQueue.Lease,
    tx_key: c.DirectClientToken.Key,
    tx_execution: p.Transaction.Execution,
    tx_recover_op: d.Operation,
};

fn prepareSaturationRecovery(
    init: std.process.Init,
    url: []const u8,
    root_seed_file: []const u8,
    registrar_seed_file: []const u8,
    table_json_out: []const u8,
) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const root_key = try c.client.readKey(init.gpa, init.io, root_seed_file);
    const registrar_key = try c.client.readKey(init.gpa, init.io, registrar_seed_file);

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 20000;
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };

    const role_owner = (try admin.change(.{ .create_role = .{ .name = try .init("sat_owner"), .login = true } })).?;
    _ = try admin.change(.{ .grant = .{
        .object = .{ .kind = .realm, .id = 0 },
        .grantee = role_owner,
        .privileges = p.permission(.inspect) | p.permission(.send),
    } });
    _ = try admin.change(.{ .bind_credential = .{
        .principal = query_owner_principal,
        .role = role_owner,
        .public_key = (try principalKey(query_owner_principal)).public_key.toBytes(),
    } });
    const cat_cfg = try admin.bootstrapCatalog(registrar_key, role_owner, "sat_db");
    try saveJson(init, table_json_out, .{
        .catalog = cat_cfg,
        .registrar = .{ .principal = registrar_principal, .seed_file = registrar_seed_file, .role = @as(?u64, null) },
    });
    try emitStdout(init, .{ .bootstrapped_saturation = true, .role = role_owner });
}

fn stageSaturationItems(
    init: std.process.Init,
    url: []const u8,
    root_seed_file: []const u8,
    table_json_in: []const u8,
    sat_state_out: []const u8,
) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const TblCfg = struct {
        catalog: c.DirectCatalog.Configuration,
        registrar: struct { principal: u64, seed_file: []const u8, role: ?u64 = null },
    };
    const parsed_tbl = try loadJson(TblCfg, init, table_json_in);
    defer parsed_tbl.deinit();
    const cat_cfg = parsed_tbl.value.catalog;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 20000;
    const root_key = try c.client.readKey(init.gpa, init.io, root_seed_file);
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };
    const role_owner = (try admin.query(.{ .resolve = try .init("sat_owner") })).body.authorization.body.resolve.id;

    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, cat_cfg, query_owner_principal, &epoch);
    (try client.call(.initialize)).deinit();

    // 1. KV + pinned snapshot
    const kv_def = try createKVObject(init, client, &arena, role_owner, 800100, "sat_kv", Store.spec);
    const tx_kv_def = try createKVObject(init, client, &arena, role_owner, 800110, "sat_tx_kv", Store.spec);
    const kv_mut = try KV.prepareMutation(&arena, .{
        .definition = g.current_definition,
        .identity = op(client, 800120),
        .target = kv_def.object,
        .action = .insert,
        .expected_definition = kv_def,
        .expected_data = null,
        .intent = undefined,
    }, Store.spec, &.{.{ .put = .{ .key = "k1", .value = .{ .value = .{ .atom = .{ .bytes = "v1" } } }, .expect = .absent } }});
    _ = try KV.apply(&arena, client, .{ .mutate = kv_mut });
    const kv_obs = (try KV.apply(&arena, client, .{ .observe = kv_def.object })).definition;
    const kv_pin = (try KV.apply(&arena, client, .{ .capture_pin = .{
        .object = kv_def.object,
        .owner = op(client, 800125),
        .expected = kv_obs.position,
        .selection = .current,
        .interpretation = kv_def,
    } })).pin;

    // 2. Table + pinned snapshot
    const tbl_def = try execCreateTableSql(init, client, 800201, 800202, "CREATE TABLE sat_tbl (id BIGINT PRIMARY KEY, val TEXT NOT NULL)");
    const tbl_look = try client.call(.{ .lookup = .{ .namespace = 1, .name = "sat_tbl" } });
    defer tbl_look.deinit();
    const tbl_pin_res = try client.call(.{ .pin = .{
        .object = tbl_def.object,
        .owner = op(client, 800210),
        .expected = tbl_look.value.result.lookup.?.position,
        .selection = .current,
        .interpretation = tbl_def,
    } });
    defer tbl_pin_res.deinit();
    const tbl_pin = tbl_pin_res.value.result.pin;

    // 3. Stream + open `StreamRead`
    const stream_def = try createLogObject(init, client, &arena, role_owner, 800300, "sat_stream", .stream, Runner.logSchema(800300), 0, 8);
    const stream_target = partOf(stream_def);
    {
        const cells = [_]f.Types.Values.Cell{
            .{ .value = .{ .atom = .{ .signed = 1 } } },
            .{ .value = .{ .atom = .{ .bytes = "stream-row" } } },
        };
        const buf = try arena.allocator().alloc(u8, 8192);
        const batch = try c.storage.LogBatch.encode(Runner.logSchema(800300), op(client, 800310), .stream, &.{.{ .cells = &cells }}, buf);
        _ = try Stream.apply(&arena, client, .{ .mutate = .{
            .work = .{ .append = .{
                .target = stream_target,
                .operation = op(client, 800310),
                .kind = .stream,
                .producer = null,
                .rows = 1,
                .payload = c.storage.LogBatch.content(batch),
            } },
            .payload = batch,
        } });
    }
    const stream_read = (try Stream.apply(&arena, client, .{ .mutate = .{ .work = .{ .consume = .{
        .target = stream_target,
        .operation = op(client, 800315),
        .group = null,
        .from = 0,
        .until = 1,
        .timestamp = null,
    } } } })).operation.?.consume;

    // 4. Queue + leased row
    const queue_def = try createLogObject(init, client, &arena, role_owner, 800400, "sat_queue", .queue, Runner.logSchema(800400), 120000, 8);
    const queue_target = partOf(queue_def);
    try enqueueOneWaitRow(&arena, client, queue_target, 800410, 1, "queue-row", 0);
    const q_claim = (try Queue.apply(&arena, client, .{ .mutate = .{ .work = .{ .claim = .{
        .target = queue_target,
        .operation = op(client, 800415),
        .maximum = 1,
        .lease_ms = 120000,
        .predicate = null,
    } } } })).operation.?.claim;
    const q_page = (try Queue.apply(&arena, client, .{ .page = .{
        .cursor = .{ .receipt = q_claim, .next = 0 },
        .limits = .{ .rows = 1, .encoded_bytes = 16384 },
    } })).page;

    // 5. Acquired `DirectTransaction` with execution condition ready for `.recover(.settle)`
    const tx_pid = try admin.submit(.{ .spawn = .{} });
    _ = try admin.change(.{ .grant = .{
        .object = .{ .kind = .process, .id = tx_pid },
        .grantee = role_owner,
        .privileges = p.permission(.execute) | p.permission(.inspect),
    } });
    _ = try admin.submit(.{ .own = .{ .pid = tx_pid, .expected_generation = 0, .worker = query_owner_principal } });

    const tx_client: c.DirectTransactionClient = .{ .catalog = client };
    const begin_op = op(client, 800500);
    const recover_op = op(client, 800504);
    const tx_account = try x.records.hash("transit.sat.tx.v1", .{ .pid = tx_pid });
    const tx_key = try Store.key(client.connection, tx_account, begin_op);
    const tx_exec: p.Transaction.Execution = .{
        .realm = realm_id,
        .pid = tx_pid,
        .principal = query_owner_principal,
        .generation = 1,
        .code = 1,
        .workload = null,
        .input = null,
    };
    var targets = [1]p.Transaction.Target{.{ .object = tx_kv_def.object, .kind = .kv, .partition = null }};
    _ = try tx_client.begin(.{
        .key = tx_key,
        .fingerprint = try x.records.hash("transit.sat.tx.fp.v1", .{ .pid = tx_pid }),
        .operation = begin_op,
        .namespace = 1,
        .mode = .serializable,
        .selection = .{ .explicit_objects = &targets },
        .limits = c.DirectTransaction.default_limits,
        .deadline = null,
        .execution = tx_exec,
        .budget = .{},
    });
    _ = try tx_client.acquire(tx_key);
    const st1 = try tx_client.inspect(tx_key);
    const tx_mut = try KV.prepareMutation(&arena, .{
        .definition = g.current_definition,
        .identity = op(client, 800501),
        .target = tx_kv_def.object,
        .action = .insert,
        .expected_definition = tx_kv_def,
        .expected_data = null,
        .intent = undefined,
    }, Store.spec, &.{.{ .put = .{ .key = "txk", .value = .{ .value = .{ .atom = .{ .bytes = "txv" } } }, .expect = .absent } }});
    const staged = try tx_client.stageKV(tx_key, st1.revision, 1, tx_mut);
    _ = try tx_client.execute(tx_key, staged);

    const sat: SaturationState = .{
        .definition = g.current_definition,
        .catalog = cat_cfg,
        .root_seed_file = root_seed_file,
        .kv_def = kv_def,
        .kv_pin = kv_pin,
        .table_def = tbl_def,
        .table_pin = tbl_pin,
        .stream_target = stream_target,
        .stream_read = stream_read,
        .queue_target = queue_target,
        .queue_claim = q_claim,
        .queue_lease = q_page.rows[0].lease.original,
        .tx_key = tx_key,
        .tx_execution = tx_exec,
        .tx_recover_op = recover_op,
    };
    try saveJson(init, sat_state_out, sat);
    try emitStdout(init, .{ .staged_saturation = true });
}

fn proveSaturationRecovery(init: std.process.Init, url: []const u8, sat_state_in: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const parsed = try loadJson(SaturationState, init, sat_state_in);
    defer parsed.deinit();
    const sat = parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 20000;
    const root_key = try c.client.readKey(init.gpa, init.io, sat.root_seed_file);
    var epoch: ?u64 = null;
    const client = try makeClient(init.gpa, &wire, sat.catalog, query_owner_principal, &epoch);

    // Hammer ordinary `data` budget (`1 MiB` `storage.admission.data_bytes`) concurrently while executing
    // all 5 reserved `x-transit-control: table` recovery settlements!
    const DataHammer = struct {
        io: std.Io,
        gpa: std.mem.Allocator,
        endpoint_url: []const u8,
        cat: c.DirectCatalog.Configuration,
        kv_d: d.Definition,
        stop: std.atomic.Value(bool) = .init(false),
        quota_errors: std.atomic.Value(u32) = .init(0),

        fn run(self: *@This(), tid: u32) void {
            var th_wire = c.client.Client.init(self.gpa, self.io, self.endpoint_url);
            defer th_wire.deinit();
            th_wire.timeout_ms = 10000;
            var th_ep: ?u64 = null;
            const th_c = makeClient(self.gpa, &th_wire, self.cat, query_owner_principal, &th_ep) catch return;
            const big_blob = self.gpa.alloc(u8, 420 * 1024) catch return;
            defer self.gpa.free(big_blob);
            @memset(big_blob, 'S');
            var iter: u64 = 0;
            while (!self.stop.load(.acquire)) : (iter += 1) {
                var th_arena: std.heap.ArenaAllocator = .init(self.gpa);
                defer th_arena.deinit();
                var key_buf: [32]u8 = undefined;
                const dyn_key = std.fmt.bufPrint(&key_buf, "big-{d}-{d}", .{ tid, iter }) catch "big";
                const mut = RawKV.prepareMutation(&th_arena, .{
                    .definition = g.current_definition,
                    .identity = op(th_c, 850_000 + @as(u64, tid) * 10_000 + iter),
                    .target = self.kv_d.object,
                    .action = .insert,
                    .expected_definition = self.kv_d,
                    .expected_data = null,
                    .intent = undefined,
                }, Store.spec, &.{.{ .put = .{ .key = dyn_key, .value = .{ .value = .{ .atom = .{ .bytes = big_blob } } }, .expect = .any } }}) catch continue;
                if (RawKV.apply(&th_arena, th_c, .{ .mutate = mut })) |_| {} else |_| {
                    _ = self.quota_errors.fetchAdd(1, .monotonic);
                    self.io.sleep(.fromMilliseconds(10), .awake) catch {};
                }
            }
        }
    };

    var hammer: DataHammer = .{
        .io = init.io,
        .gpa = init.gpa,
        .endpoint_url = url,
        .cat = sat.catalog,
        .kv_d = sat.kv_def,
    };
    const h1 = try std.Thread.spawn(.{}, DataHammer.run, .{ &hammer, 1 });
    const h2 = try std.Thread.spawn(.{}, DataHammer.run, .{ &hammer, 2 });
    const h3 = try std.Thread.spawn(.{}, DataHammer.run, .{ &hammer, 3 });
    var hammer_joined = false;
    defer if (!hammer_joined) {
        hammer.stop.store(true, .release);
        h1.join();
        h2.join();
        h3.join();
    };

    // Wait until `storage` observation confirms ordinary `data` admission refusals > 0!
    const wait_start = std.Io.Clock.awake.now(init.io);
    var data_refusals: u64 = 0;
    while (wait_start.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds() < 15000) {
        if (wire.query(.{ .realm = realm_id, .principal = 0, .kind = .storage }, root_key)) |resp| {
            const adm = resp.body.storage.admission orelse return error.MissingAdmissionObservation;
            data_refusals = adm.data.refusals;
            if (data_refusals > 0 and hammer.quota_errors.load(.monotonic) > 0) break;
        } else |err| {
            if (err != error.AuthorityUnavailable and !c.client.Client.unavailable(err)) return err;
        }
        try init.io.sleep(.fromMilliseconds(15), .awake);
    } else return error.ExpectedDataSaturationRefusal;

    // While data saturation continues across 3 concurrent hammer threads, execute all 5 reserved control settlements!
    // 1. Queue ACK + QueueRead.Release
    _ = try Queue.apply(&arena, client, .{ .mutate = .{ .work = .{ .settle = .{
        .operation = op(client, 890001),
        .lease = sat.queue_lease,
        .action = .ack,
    } } } });
    _ = try Queue.apply(&arena, client, .{ .mutate = .{ .work = .{ .release = .{
        .operation = op(client, 890002),
        .claim = sat.queue_claim,
    } } } });

    // 2. StreamRead.Release
    const stream_rel_act: Stream.Action = .{ .mutate = .{ .work = .{ .release = .{
        .target = sat.stream_target,
        .operation = op(client, 890003),
        .read = sat.stream_read.handle(),
    } } } };
    _ = try retryCapacity(init.io, client, Stream.apply, .{ &arena, client, stream_rel_act });

    // 3. Table pin_status + release
    const tbl_status_act: w.Action = .{ .pin_status = .{ .object = sat.table_def.object, .owner = sat.table_pin.owner } };
    const tbl_status_before = try retryCapacity(init.io, client, c.DirectTableClient.call, .{ client, tbl_status_act });
    defer tbl_status_before.deinit();
    try t.expect(!tbl_status_before.value.result.pin_state.released);
    const tbl_rel_act: w.Action = .{ .release = .{ .object = sat.table_def.object, .handle = sat.table_pin } };
    const tbl_rel = try retryCapacity(init.io, client, c.DirectTableClient.call, .{ client, tbl_rel_act });
    defer tbl_rel.deinit();
    const tbl_status_after = try retryCapacity(init.io, client, c.DirectTableClient.call, .{ client, tbl_status_act });
    defer tbl_status_after.deinit();
    try t.expect(tbl_status_after.value.result.pin_state.released);

    // 4. KV pin_status + release
    try t.expect(!(try KV.apply(&arena, client, .{ .pin_status = .{ .object = sat.kv_def.object, .owner = sat.kv_pin.owner } })).pin_status.released);
    _ = try KV.apply(&arena, client, .{ .release = .{ .object = sat.kv_def.object, .source = sat.kv_pin } });
    try t.expect((try KV.apply(&arena, client, .{ .pin_status = .{ .object = sat.kv_def.object, .owner = sat.kv_pin.owner } })).pin_status.released);

    // 5. DirectTransactionClient.recover (.settle)
    const tx_client: c.DirectTransactionClient = .{ .catalog = client };
    const tx_rec_req: c.DirectTransactionRequest.Recover = .{
        .key = sat.tx_key,
        .execution = sat.tx_execution,
        .work = .{ .settle = .{ .operation = sat.tx_recover_op, .steps = 64 } },
        .close_input = false,
    };
    for (0..16) |_| {
        const rec = try retryCapacity(init.io, client, c.DirectTransactionClient.recover, .{ tx_client, tx_rec_req });
        if (rec == null or rec.?.status.cleanup_complete) break;
    } else return error.TransactionRecoveryStalled;

    hammer.stop.store(true, .release);
    h1.join();
    h2.join();
    h3.join();
    hammer_joined = true;

    const final_obs = (try wire.query(.{ .realm = realm_id, .principal = 0, .kind = .storage }, root_key)).body.storage;
    const final_adm = final_obs.admission orelse return error.MissingAdmissionObservation;
    try t.expect(final_adm.data.refusals > 0);
    try t.expectEqual(@as(u64, 0), final_adm.control.refusals);

    try emitStdout(init, .{
        .saturation_recovery_ok = true,
        .data_refusals = final_adm.data.refusals,
        .control_refusals = final_adm.control.refusals,
        .control_peak_bytes = final_adm.control.memory.peak,
    });
}

fn observeIdleFrontier(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    const parsed = try loadJson(FixtureState, init, state_path);
    defer parsed.deinit();
    const state = parsed.value;
    const root_key = try c.client.readKey(init.gpa, init.io, state.bootstrap.root_seed_file);

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 10000;

    var last_err: anyerror = error.AuthorityUnavailable;
    for (0..16) |_| {
        if (observeIdleFrontierOnce(init, &wire, state, root_key)) |_| return else |err| {
            if (!c.client.Client.unavailable(err) and err != error.AuthorityUnavailable) return err;
            last_err = err;
            try init.io.sleep(.fromMilliseconds(40), .awake);
        }
    }
    return last_err;
}

fn observeIdleFrontierOnce(init: std.process.Init, wire: *c.client.Client, state: FixtureState, root_key: p.Ed25519.KeyPair) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const caps = try wire.query(.{ .realm = realm_id, .principal = 0, .kind = .capabilities }, root_key);

    var epoch_owner: ?u64 = null;
    const owner_client = try makeClient(init.gpa, wire, state.bootstrap.catalog, query_owner_principal, &epoch_owner);
    var epoch_http: ?u64 = null;
    const http_client = try makeClient(init.gpa, wire, state.bootstrap.catalog, http_principal, &epoch_http);
    var epoch_grpc: ?u64 = null;
    const grpc_client = try makeClient(init.gpa, wire, state.bootstrap.catalog, grpc_principal, &epoch_grpc);
    var epoch_obs: ?u64 = null;
    const obs_client = try makeClient(init.gpa, wire, state.bootstrap.catalog, obs_principal, &epoch_obs);
    const http_meta_lsn = (try KV.apply(&arena, owner_client, .{ .observe = state.http_metadata.object })).definition.position.next_lsn;
    const grpc_meta_lsn = (try KV.apply(&arena, owner_client, .{ .observe = state.grpc_metadata.object })).definition.position.next_lsn;
    const query_ctrl_lsn = (try KV.apply(&arena, owner_client, .{ .observe = state.query_storage.control_kv.object })).definition.position.next_lsn;

    const timers_cut = (try Queue.apply(&arena, obs_client, .{ .observe = state.timers_queue })).cut;
    const http_outbox_cut = (try Queue.apply(&arena, http_client, .{ .observe = state.http_actor.outbox })).cut;
    const grpc_outbox_cut = (try Queue.apply(&arena, grpc_client, .{ .observe = state.grpc_actor.outbox })).cut;
    const query_work_cut = (try Queue.apply(&arena, owner_client, .{ .observe = state.query_work_queue })).cut;
    _ = flight_principal;

    try emitStdout(init, .{
        .native_position = caps.position,
        .http_meta_lsn = http_meta_lsn,
        .grpc_meta_lsn = grpc_meta_lsn,
        .query_ctrl_lsn = query_ctrl_lsn,
        .timers_lsn = timers_cut.accepted.next_lsn,
        .http_outbox_next = http_outbox_cut.next,
        .http_outbox_lsn = http_outbox_cut.accepted.next_lsn,
        .grpc_outbox_next = grpc_outbox_cut.next,
        .grpc_outbox_lsn = grpc_outbox_cut.accepted.next_lsn,
        .query_work_next = query_work_cut.next,
        .query_work_lsn = query_work_cut.accepted.next_lsn,
    });
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) return error.ExpectedSubcommand;
    const sub = args[1];

    if (std.mem.eql(u8, sub, "bootstrap-authority")) {
        if (args.len != 8) return error.InvalidArguments;
        return bootstrapAuthority(init, args[2], args[3], args[4], args[5], args[6], args[7]);
    }
    if (std.mem.eql(u8, sub, "provision-catalog")) {
        if (args.len != 15) return error.InvalidArguments;
        return provisionCatalog(
            init,
            args[2],
            args[3],
            args[4],
            args[5],
            args[6],
            args[7],
            args[8],
            try std.fmt.parseInt(u16, args[9], 10),
            try std.fmt.parseInt(u16, args[10], 10),
            try std.fmt.parseInt(u16, args[11], 10),
            args[12],
            args[13],
            args[14],
        );
    }
    if (std.mem.eql(u8, sub, "observe-idle-frontier")) {
        if (args.len != 4) return error.InvalidArguments;
        return observeIdleFrontier(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "first-work-http")) {
        if (args.len != 7) return error.InvalidArguments;
        return firstWorkHttp(init, args[2], args[3], args[4], try std.fmt.parseInt(u16, args[5], 10), args[6]);
    }
    if (std.mem.eql(u8, sub, "first-work-grpc")) {
        if (args.len != 6) return error.InvalidArguments;
        return firstWorkGrpc(init, args[2], args[3], args[4], try std.fmt.parseInt(u16, args[5], 10));
    }
    if (std.mem.eql(u8, sub, "first-work-flight")) {
        if (args.len != 7) return error.InvalidArguments;
        return firstWorkFlight(init, args[2], args[3], args[4], args[5], try std.fmt.parseInt(u16, args[6], 10));
    }
    if (std.mem.eql(u8, sub, "first-work-query")) {
        if (args.len != 4) return error.InvalidArguments;
        return firstWorkQuery(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "exercise-queue-waits")) {
        if (args.len != 4) return error.InvalidArguments;
        return exerciseQueueWaits(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "verify-disconnect")) {
        if (args.len != 5) return error.InvalidArguments;
        return verifyDisconnectAndReclaim(init, args[2], args[3], try std.fmt.parseInt(u64, args[4], 10));
    }
    if (std.mem.eql(u8, sub, "enqueue-http-batch")) {
        if (args.len != 9 and args.len != 10) return error.InvalidArguments;
        return enqueueHttpBatch(
            init,
            args[2],
            args[3],
            args[4],
            try std.fmt.parseInt(u16, args[5], 10),
            try std.fmt.parseInt(usize, args[6], 10),
            args[7],
            std.mem.eql(u8, args[8], "prelink"),
            if (args.len == 10) try std.fmt.parseInt(std.c.pid_t, args[9], 10) else null,
        );
    }
    if (std.mem.eql(u8, sub, "inspect-http-saturation")) {
        if (args.len != 4) return error.InvalidArguments;
        return inspectHttpSaturation(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "verify-http-batch")) {
        if (args.len != 5) return error.InvalidArguments;
        return verifyHttpBatch(init, args[2], args[3], try std.fmt.parseInt(usize, args[4], 10));
    }
    if (std.mem.eql(u8, sub, "rotate-query-credential")) {
        if (args.len != 5) return error.InvalidArguments;
        return rotateQueryWorkerCredential(init, args[2], args[3], std.mem.eql(u8, args[4], "restore"));
    }
    if (std.mem.eql(u8, sub, "prepare-saturation-recovery")) {
        if (args.len != 6) return error.InvalidArguments;
        return prepareSaturationRecovery(init, args[2], args[3], args[4], args[5]);
    }
    if (std.mem.eql(u8, sub, "stage-saturation-items")) {
        if (args.len != 6) return error.InvalidArguments;
        return stageSaturationItems(init, args[2], args[3], args[4], args[5]);
    }
    if (std.mem.eql(u8, sub, "prove-saturation-recovery")) {
        if (args.len != 4) return error.InvalidArguments;
        return proveSaturationRecovery(init, args[2], args[3]);
    }
    return error.UnknownSubcommand;
}
