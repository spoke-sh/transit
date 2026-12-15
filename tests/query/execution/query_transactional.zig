//! Installed transactional retained Query verification harness against
//! `transit server` (`external.courier = false`) and `transit-query-host`
//! (`role = transactional_query_v1`).
const std = @import("std");
const t = std.testing;
const tx_query = @import("transit_query_transactional");
const s = @import("station_transaction_internal");
const c = @import("transit_catalog");
const f = @import("transit_fuze");

const retained = tx_query.retained;
const r = retained.Records;
const Staging = retained.StreamStaging;
const Upload = retained.Upload;
const Pin = retained.Pin;
const Capture = retained.Capture;
const Result = retained.Result;
const Command = tx_query.Command;

const p = c.protocol;
const d = p.DataLifecycle;
const g = p.Growth;
const w = c.DirectTableProtocol;
const KV = c.DirectKVClient;
const Queue = c.DirectQueueClient;
const Stream = c.DirectStreamClient;
const Envelope = s.Envelope;
const Runner = s.Runner;

const realm_id: u64 = 73;
const courier_principal: u64 = 22;
const registrar_principal: u64 = 26;
const owner_principal: u64 = 100;
const requester_principal: u64 = 101;
const worker_principal: u64 = 102;

fn seedKey(byte: u8) !p.Ed25519.KeyPair {
    return p.Ed25519.KeyPair.generateDeterministic(@splat(byte));
}

fn writeSeedFile(init: std.process.Init, path: []const u8, key: p.Ed25519.KeyPair) !void {
    try std.Io.Dir.cwd().writeFile(init.io, .{
        .sub_path = path,
        .data = &std.fmt.bytesToHex(key.secret_key.seed(), .lower),
    });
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
    owner_seed_file: []const u8,
    requester_seed_file: []const u8,
    worker_seed_file: []const u8,
    catalog: c.DirectCatalog.Configuration,
    role_owner: u64,
    role_requester: u64,
    role_worker: u64,
};

const SessionState = struct {
    definition: g.Definition,
    bootstrap: BootstrapState,
    storage: r.Storage,
    work_queue: p.StreamQueue.Partition,
    reply_inbox: p.StreamQueue.Partition,
    account: [32]u8,
    worker_pid: u64,
    worker_generation: u64,
    worker_epoch: u64,
    requester_epoch: u64,
    caller_pid: u64,
    caller_generation: u64,
    fault_tbl_grant: u64 = 0,
    fault_kv_grant: u64 = 0,
    rev_tbl_grant: u64 = 0,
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
    var buffer: [8192]u8 = undefined;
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

fn makeClientFromSeed(
    init: std.process.Init,
    wire: *c.client.Client,
    cat: c.DirectCatalog.Configuration,
    principal: u64,
    seed_file: []const u8,
) !c.DirectTableClient {
    return .{
        .allocator = init.gpa,
        .authority = wire,
        .service = wire,
        .connection = .{
            .scope = cat.scope,
            .branch = cat.branch,
            .audience = cat.audience,
            .principal = principal,
            .role = null,
        },
        .key = try c.client.readKey(init.gpa, init.io, seed_file),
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

fn grantDataObject(
    admin: *RootAdmin,
    config: c.DirectCatalog.Configuration,
    kind: c.TableAuthority.Kind,
    domain: u64,
    object_id: u64,
    grantee: u64,
    privileges: u64,
) !u64 {
    const binding = try c.TableAuthority.binding(config.scope, kind, object_id);
    const target = (try admin.query(.{ .binding = .{ .domain = domain, .key = binding } })).body.authorization.body.binding orelse return error.MissingDataAuthority;
    return (try admin.change(.{ .grant = .{
        .object = target.reference,
        .grantee = grantee,
        .privileges = privileges,
    } })).?;
}

fn revokeGrantId(admin: *RootAdmin, grant_id: u64, privileges: u64) !void {
    _ = try admin.change(.{ .revoke = .{
        .id = grant_id,
        .privileges = privileges,
    } });
}

fn createKVWithSpec(
    init: std.process.Init,
    owner_client: c.DirectTableClient,
    arena: *std.heap.ArenaAllocator,
    role_owner: u64,
    object_id: u64,
    op_id: u64,
    name: []const u8,
    spec_val: c.storage.KVDeclaration.Spec,
) !d.Definition {
    const decl = try KV.prepareDeclaration(init.gpa, .{
        .binding = .{
            .definition = g.current_definition,
            .identity = op(owner_client, op_id),
            .target = obj(owner_client, object_id),
            .action = .create,
            .expected_definition = null,
            .expected_data = null,
            .intent = undefined,
        },
        .namespace = 1,
        .name = try .init(name),
        .action = .{ .create = .{ .owner = role_owner, .spec = spec_val } },
    });
    _ = try KV.apply(arena, owner_client, .{ .declaration = .{ .declaration = decl, .command = .admit, .steps = 1 } });
    for (0..8) |_| {
        const exec = try KV.apply(arena, owner_client, .{ .declaration = .{ .declaration = decl, .command = .execute, .steps = 64 } });
        if (exec.declaration.operation == .committed) break;
    } else return error.KVDdlNotCommitted;
    return (try KV.apply(arena, owner_client, .{ .observe = decl.binding.target })).definition.interpretation.interpretation;
}

fn renameKV(
    init: std.process.Init,
    owner_client: c.DirectTableClient,
    arena: *std.heap.ArenaAllocator,
    object_id: u64,
    op_id: u64,
    old_name: []const u8,
    new_name: []const u8,
) !d.Definition {
    const observed = (try KV.apply(arena, owner_client, .{ .observe = obj(owner_client, object_id) })).definition;
    const decl = try KV.prepareDeclaration(init.gpa, .{
        .binding = .{
            .definition = g.current_definition,
            .identity = op(owner_client, op_id),
            .target = obj(owner_client, object_id),
            .action = .rename,
            .expected_definition = observed.interpretation.interpretation,
            .expected_data = null,
            .intent = undefined,
        },
        .namespace = 1,
        .name = try .init(old_name),
        .action = .{ .rename = try .init(new_name) },
    });
    _ = try KV.apply(arena, owner_client, .{ .declaration = .{ .declaration = decl, .command = .admit, .steps = 1 } });
    for (0..8) |_| {
        const exec = try KV.apply(arena, owner_client, .{ .declaration = .{ .declaration = decl, .command = .execute, .steps = 64 } });
        if (exec.declaration.operation == .committed) break;
    } else return error.KVRenameNotCommitted;
    return (try KV.apply(arena, owner_client, .{ .observe = decl.binding.target })).definition.interpretation.interpretation;
}

fn dropKV(
    init: std.process.Init,
    owner_client: c.DirectTableClient,
    arena: *std.heap.ArenaAllocator,
    object_id: u64,
    op_id: u64,
    name: []const u8,
) !void {
    const observed = (try KV.apply(arena, owner_client, .{ .observe = obj(owner_client, object_id) })).definition;
    const decl = try KV.prepareDeclaration(init.gpa, .{
        .binding = .{
            .definition = g.current_definition,
            .identity = op(owner_client, op_id),
            .target = obj(owner_client, object_id),
            .action = .drop,
            .expected_definition = observed.interpretation.interpretation,
            .expected_data = null,
            .intent = undefined,
        },
        .namespace = 1,
        .name = try .init(name),
        .action = .drop,
    });
    _ = try KV.apply(arena, owner_client, .{ .declaration = .{ .declaration = decl, .command = .admit, .steps = 1 } });
    for (0..8) |_| {
        const exec = try KV.apply(arena, owner_client, .{ .declaration = .{ .declaration = decl, .command = .execute, .steps = 64 } });
        if (exec.declaration.operation == .committed) return;
    }
    return error.KVDropNotCommitted;
}

fn createTableSql(
    init: std.process.Init,
    owner_client: c.DirectTableClient,
    object_id: u64,
    op_id: u64,
    sql: []const u8,
) !d.Definition {
    var ddl = try c.DirectTablePreparedDdl.prepare(init.gpa, owner_client, 1, sql, .transit, null);
    defer ddl.deinit();
    var bound = try ddl.bind(init.gpa, owner_client, op_id, object_id);
    defer bound.deinit();
    (try bound.table.admit(owner_client)).deinit();
    for (0..8) |_| {
        const res = try bound.table.operation(owner_client, .execute, 64);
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
    var dml = try c.DirectTablePreparedDml.prepare(init.gpa, owner_client, 1, sql, .transit, null);
    defer dml.deinit();
    var bound = try dml.bind(init.gpa, owner_client, op_id, &.{}, .point, null);
    defer bound.deinit();
    (try bound.admit(owner_client)).deinit();
    for (0..8) |_| {
        const res = try bound.operation(owner_client, .execute, 64);
        defer res.deinit();
        if (res.value.result.rows == .committed) return;
    }
    return error.TableDmlNotCommitted;
}

fn alterTableRenameCol(
    allocator: std.mem.Allocator,
    owner_client: c.DirectTableClient,
    name: []const u8,
    op_id: u64,
    col_id: u16,
    new_col: []const u8,
) !void {
    const look = try owner_client.call(.{ .lookup = .{ .namespace = 1, .name = name } });
    defer look.deinit();
    const def = look.value.result.lookup.?;
    var alter: w.Ddl = .{
        .binding = .{
            .definition = g.current_definition,
            .identity = op(owner_client, op_id),
            .target = def.interpretation.interpretation.object,
            .action = .alter,
            .expected_definition = def.interpretation.interpretation,
            .expected_data = null,
            .intent = @splat(0),
        },
        .namespace = 1,
        .name = name,
        .action = .{ .alter = .{ .rename = .{ .column = col_id, .name = new_col } } },
    };
    alter.binding.intent = try alter.digest(allocator);
    (try owner_client.call(.{ .admit_ddl = alter })).deinit();
    for (0..8) |_| {
        const res = try owner_client.call(.{ .operation = .{ .binding = alter.binding, .command = .execute, .steps = 64 } });
        defer res.deinit();
        if (res.value.result.ddl == .committed) return;
    }
    return error.TableAlterNotCommitted;
}

fn renameTable(
    allocator: std.mem.Allocator,
    owner_client: c.DirectTableClient,
    old_name: []const u8,
    new_name: []const u8,
    op_id: u64,
) !void {
    const look = try owner_client.call(.{ .lookup = .{ .namespace = 1, .name = old_name } });
    defer look.deinit();
    const def = look.value.result.lookup.?;
    var ren: w.Ddl = .{
        .binding = .{
            .definition = g.current_definition,
            .identity = op(owner_client, op_id),
            .target = def.interpretation.interpretation.object,
            .action = .rename,
            .expected_definition = def.interpretation.interpretation,
            .expected_data = null,
            .intent = @splat(0),
        },
        .namespace = 1,
        .name = old_name,
        .action = .{ .rename = new_name },
    };
    ren.binding.intent = try ren.digest(allocator);
    (try owner_client.call(.{ .admit_ddl = ren })).deinit();
    for (0..8) |_| {
        const res = try owner_client.call(.{ .operation = .{ .binding = ren.binding, .command = .execute, .steps = 64 } });
        defer res.deinit();
        if (res.value.result.ddl == .committed) return;
    }
    return error.TableRenameNotCommitted;
}

fn dropTable(
    allocator: std.mem.Allocator,
    owner_client: c.DirectTableClient,
    name: []const u8,
    op_id: u64,
) !void {
    const look = try owner_client.call(.{ .lookup = .{ .namespace = 1, .name = name } });
    defer look.deinit();
    const def = look.value.result.lookup.?;
    var drp: w.Ddl = .{
        .binding = .{
            .definition = g.current_definition,
            .identity = op(owner_client, op_id),
            .target = def.interpretation.interpretation.object,
            .action = .drop,
            .expected_definition = def.interpretation.interpretation,
            .expected_data = null,
            .intent = @splat(0),
        },
        .namespace = 1,
        .name = name,
        .action = .drop,
    };
    drp.binding.intent = try drp.digest(allocator);
    (try owner_client.call(.{ .admit_ddl = drp })).deinit();
    for (0..8) |_| {
        const res = try owner_client.call(.{ .operation = .{ .binding = drp.binding, .command = .execute, .steps = 64 } });
        defer res.deinit();
        if (res.value.result.ddl == .committed) return;
    }
    return error.TableDropNotCommitted;
}

fn buildTableTarget(
    allocator: std.mem.Allocator,
    req_client: c.DirectTableClient,
    name: []const u8,
) !struct { target: r.TableTarget, def: w.Definition } {
    const look = try req_client.call(.{ .lookup = .{ .namespace = 1, .name = name } });
    errdefer look.deinit();
    const def = look.value.result.lookup orelse return error.TableNotFound;
    defer look.deinit();
    const raw_schema = try def.schema.decode(allocator, f.TableSchema.max_bytes);
    const target: r.TableTarget = .{
        .scope = req_client.connection.scope,
        .owner = req_client.connection.audience,
        .branch = req_client.connection.branch,
        .namespace = 1,
        .object = def.interpretation.interpretation.object.object,
        .interpretation = def.interpretation,
        .schema_bytes = try w.Binary.encode(allocator, raw_schema),
    };
    try target.validate(allocator);
    return .{ .target = target, .def = def };
}

fn buildKVTarget(
    allocator: std.mem.Allocator,
    arena: *std.heap.ArenaAllocator,
    req_client: c.DirectTableClient,
    name: []const u8,
    prefix: []const u8,
    mode: r.KVMode,
) !struct { target: r.KVTarget, def: c.DirectKV.Definition } {
    const look = try req_client.call(.{ .kv_lookup = .{ .namespace = 1, .name = name } });
    defer look.deinit();
    const found = look.value.result.kv_lookup orelse return error.KVNotFound;
    const obs = (try KV.apply(arena, req_client, .{ .observe = found.interpretation.interpretation.object })).definition;
    const target: r.KVTarget = .{
        .scope = req_client.connection.scope,
        .owner = req_client.connection.audience,
        .branch = req_client.connection.branch,
        .namespace = 1,
        .object = obs.interpretation.interpretation.object.object,
        .interpretation = obs.interpretation,
        .prefix = try w.Binary.encode(allocator, prefix),
        .mode = mode,
    };
    try target.validate(allocator);
    return .{ .target = target, .def = obs };
}

fn buildSingleTableBundle(
    allocator: std.mem.Allocator,
    req_client: c.DirectTableClient,
    storage: r.Storage,
    table_name: []const u8,
    sql: []const u8,
    correlation: u64,
    pin_op_id: u64,
) !r.Bundle {
    const built = try buildTableTarget(allocator, req_client, table_name);
    var schema_owned = try built.target.decodeSchema(allocator);
    defer schema_owned.deinit();
    var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
    const row_type = try schema_owned.schema.rowType(&fields);
    var compiled = try f.TableSelect.compile(allocator, sql, table_name, row_type, try built.target.fingerprint(), null);
    defer compiled.deinit();
    var plan_buf: [f.LogicalPlanCodec.max_bytes]u8 = undefined;
    const plan_encoded = try f.LogicalPlanCodec.encode(compiled.plan, &plan_buf);

    const unsigned: r.Bundle = .{
        .definition = g.current_definition,
        .requester = requester_principal,
        .correlation = correlation,
        .limits = .{ .pages = 128, .segments = 128, .result_bytes = 1024 * 1024, .work_steps = 20000 },
        .target = .{ .table = .{
            .source = built.target,
            .plan_bytes = try w.Binary.encode(allocator, plan_encoded),
        } },
        .delegations = &.{},
    };
    const purpose = try unsigned.purposeContext(req_client.connection.audience, storage.control_kv.object);
    const grant = try c.DirectReadDelegation.prepare(req_client, .{
        .definition = g.current_definition,
        .connection = req_client.connection,
        .executor = worker_principal,
        .interpretation = built.def.interpretation.interpretation,
        .expected = built.def.position,
        .selection = .current,
        .owner = op(req_client, pin_op_id),
        .retention = .snapshot,
        .purpose = purpose,
    });
    return unsigned.authorize(
        allocator,
        authClient(req_client),
        req_client.connection.audience,
        storage.control_kv.object,
        &.{grant},
    );
}

fn buildSingleKVBundle(
    allocator: std.mem.Allocator,
    arena: *std.heap.ArenaAllocator,
    req_client: c.DirectTableClient,
    storage: r.Storage,
    kv_name: []const u8,
    prefix: []const u8,
    mode: r.KVMode,
    sql: []const u8,
    correlation: u64,
    pin_op_id: u64,
) !r.Bundle {
    const built = try buildKVTarget(allocator, arena, req_client, kv_name, prefix, mode);
    var fields: [2]f.Types.Field = undefined;
    const row_type = mode.schema(&fields);
    var compiled = try f.TableSelect.compile(allocator, sql, kv_name, row_type, try built.target.fingerprint(), null);
    defer compiled.deinit();
    var plan_buf: [f.LogicalPlanCodec.max_bytes]u8 = undefined;
    const plan_encoded = try f.LogicalPlanCodec.encode(compiled.plan, &plan_buf);

    const unsigned: r.Bundle = .{
        .definition = g.current_definition,
        .requester = requester_principal,
        .correlation = correlation,
        .limits = .{ .pages = 128, .segments = 128, .result_bytes = 1024 * 1024, .work_steps = 20000 },
        .target = .{ .kv = .{
            .source = built.target,
            .plan_bytes = try w.Binary.encode(allocator, plan_encoded),
        } },
        .delegations = &.{},
    };
    const purpose = try unsigned.purposeContext(req_client.connection.audience, storage.control_kv.object);
    const grant = try c.DirectReadDelegation.prepare(req_client, .{
        .definition = g.current_definition,
        .connection = req_client.connection,
        .executor = worker_principal,
        .interpretation = built.def.interpretation.interpretation,
        .expected = built.def.position,
        .selection = .current,
        .owner = op(req_client, pin_op_id),
        .retention = .snapshot,
        .purpose = purpose,
    });
    return unsigned.authorize(
        allocator,
        authClient(req_client),
        req_client.connection.audience,
        storage.control_kv.object,
        &.{grant},
    );
}

fn buildTwoTableRelationalBundle(
    allocator: std.mem.Allocator,
    req_client: c.DirectTableClient,
    storage: r.Storage,
    left_name: []const u8,
    left_alias: []const u8,
    right_name: []const u8,
    right_alias: []const u8,
    sql: []const u8,
    correlation: u64,
    pin_op_left: u64,
    pin_op_right: u64,
) !r.Bundle {
    const left = try buildTableTarget(allocator, req_client, left_name);
    const right = try buildTableTarget(allocator, req_client, right_name);
    var left_schema = try left.target.decodeSchema(allocator);
    defer left_schema.deinit();
    var right_schema = try right.target.decodeSchema(allocator);
    defer right_schema.deinit();

    const self_join = std.meta.eql(left.target.interpretation.interpretation.object, right.target.interpretation.interpretation.object);
    const declarations = [_]f.Relational.Source{
        .{
            .alias = left_alias,
            .realm = req_client.connection.scope.realm,
            .resource = req_client.connection.scope.resource,
            .catalog = req_client.connection.scope.catalog,
            .owner = req_client.connection.audience,
            .schema = left_schema.schema,
        },
        .{
            .alias = right_alias,
            .realm = req_client.connection.scope.realm,
            .resource = req_client.connection.scope.resource,
            .catalog = req_client.connection.scope.catalog,
            .owner = req_client.connection.audience,
            .schema = right_schema.schema,
        },
    };
    var syntax = try f.RelationalSql.parse(allocator, sql, null);
    defer syntax.deinit();
    const rel_plan = try syntax.bind(&declarations, .captured, .{
        .resident_bytes = 12 * 1024 * 1024,
        .spill_bytes = 8 * 1024 * 1024,
        .result_bytes = 256 * 1024,
        .output_rows = 128,
        .work_steps = 20000,
        .source_pins = if (self_join) 1 else 2,
    }, null);
    const plan_buf = try allocator.alloc(u8, f.RelationalCodec.max_bytes);
    const plan_encoded = try f.RelationalCodec.encode(rel_plan, plan_buf);

    const targets = try allocator.dupe(r.TableTarget, &.{ left.target, right.target });
    const unsigned: r.Bundle = .{
        .definition = g.current_definition,
        .requester = requester_principal,
        .correlation = correlation,
        .limits = .{ .pages = 128, .segments = 128, .result_bytes = 1024 * 1024, .work_steps = 20000 },
        .target = .{ .relational = .{
            .consistency = .independent_table_snapshots,
            .sources = targets,
            .plan_bytes = try w.Binary.encode(allocator, plan_encoded),
        } },
        .delegations = &.{},
    };
    const purpose = try unsigned.purposeContext(req_client.connection.audience, storage.control_kv.object);
    const grant_left = try c.DirectReadDelegation.prepare(req_client, .{
        .definition = g.current_definition,
        .connection = req_client.connection,
        .executor = worker_principal,
        .interpretation = left.def.interpretation.interpretation,
        .expected = left.def.position,
        .selection = .current,
        .owner = op(req_client, pin_op_left),
        .retention = .snapshot,
        .purpose = purpose,
    });
    const grant_right = if (self_join) grant_left else try c.DirectReadDelegation.prepare(req_client, .{
        .definition = g.current_definition,
        .connection = req_client.connection,
        .executor = worker_principal,
        .interpretation = right.def.interpretation.interpretation,
        .expected = right.def.position,
        .selection = .current,
        .owner = op(req_client, pin_op_right),
        .retention = .snapshot,
        .purpose = purpose,
    });
    return unsigned.authorize(
        allocator,
        authClient(req_client),
        req_client.connection.audience,
        storage.control_kv.object,
        &.{ grant_left, grant_right },
    );
}

fn uploadBytesChunked(
    allocator: std.mem.Allocator,
    arena: *std.heap.ArenaAllocator,
    req_client: c.DirectTableClient,
    storage: r.Storage,
    account: [32]u8,
    upload_id: u64,
    op_base: u64,
    bytes: []const u8,
    chunk_size: usize,
) !r.UploadRecord {
    const digest = r.sha256(bytes);
    _ = try Upload.begin(arena, req_client, storage, op_base, requester_principal, upload_id, bytes.len, digest);
    var staging = Staging.init(allocator, req_client);
    defer staging.deinit();
    var offset: usize = 0;
    var ord: u64 = 0;
    while (offset < bytes.len) : (ord += 1) {
        const end = @min(offset + chunk_size, bytes.len);
        _ = try Upload.part(
            &staging,
            storage,
            account,
            op_base + 32 + ord * 32,
            requester_principal,
            upload_id,
            ord,
            bytes[offset..end],
        );
        offset = end;
    }
    return Upload.seal(arena, req_client, storage, op_base + 900, requester_principal, upload_id);
}

fn uploadAndEnqueueJob(
    allocator: std.mem.Allocator,
    arena: *std.heap.ArenaAllocator,
    req_client: c.DirectTableClient,
    state: SessionState,
    upload_id: u64,
    job_id: u64,
    correlation: u64,
    op_base: u64,
    bundle: r.Bundle,
) ![32]u8 {
    const raw = try p.Json.valueAllocBounded(arena.allocator(), bundle, r.max_bundle_bytes);
    _ = try uploadBytesChunked(allocator, arena, req_client, state.storage, state.account, upload_id, op_base, raw, 2048);
    _ = try Upload.prepare(arena, req_client, state.storage, op_base + 950, requester_principal, upload_id);
    _ = try Command.enqueue(arena, req_client, state.work_queue, op_base + 960, .{
        .definition = g.current_definition,
        .job_id = job_id,
        .action = .{ .submit = .{
            .requester = requester_principal,
            .upload_id = upload_id,
            .reply = .{
                .queue = state.reply_inbox,
                .caller_pid = state.caller_pid,
                .generation = state.caller_generation,
                .correlation = correlation,
            },
        } },
    });
    return r.sha256(raw);
}

fn awaitTerminalJob(
    init: std.process.Init,
    arena: *std.heap.ArenaAllocator,
    req_client: c.DirectTableClient,
    storage: r.Storage,
    job_id: u64,
) !r.JobRecord {
    const start = std.Io.Clock.awake.now(init.io);
    while (start.durationTo(std.Io.Clock.awake.now(init.io)).toMilliseconds() < 90000) {
        if (try Capture.inspectJob(arena, req_client, storage, job_id)) |snap| {
            if (snap.record.phase.terminal() and (snap.record.reply == null or snap.record.reply_sent)) {
                return snap.record;
            }
        }
        try init.io.sleep(.fromMilliseconds(20), .awake);
    }
    return error.JobWaitTimeout;
}

const ExpectedReply = struct {
    job_id: u64,
    correlation: u64,
    phase: r.JobPhase,
};

fn claimAndVerifyReplies(
    arena: *std.heap.ArenaAllocator,
    req_client: c.DirectTableClient,
    reply_inbox: p.StreamQueue.Partition,
    op_base: u64,
    expected: []const ExpectedReply,
) !void {
    var seen = try arena.allocator().alloc(bool, expected.len);
    @memset(seen, false);
    for (0..expected.len) |idx| {
        const step_op = op_base + idx * 10;
        const claim_res = try Queue.apply(arena, req_client, .{ .mutate = .{ .work = .{ .claim = .{
            .target = reply_inbox,
            .operation = op(req_client, step_op),
            .maximum = 1,
            .lease_ms = 10000,
            .predicate = null,
        } } } });
        try t.expect(claim_res == .operation and claim_res.operation != null and claim_res.operation.?.claim.rows == 1);
        const claim = claim_res.operation.?.claim;
        const page_res = try Queue.apply(arena, req_client, .{ .page = .{
            .cursor = .{ .receipt = claim, .next = 0 },
            .limits = .{ .rows = 1, .encoded_bytes = 64 * 1024 },
        } });
        try t.expect(page_res == .page and page_res.page.rows.len == 1);
        const row = page_res.page.rows[0];
        const env = try Envelope.decode(row.value.cells[1].value.atom.bytes);
        try t.expectEqual(.reply, env.kind);
        const comp = (try p.Json.parseFromSlice(Command.Completion, arena.allocator(), env.payload)).value;
        try comp.validate();
        try t.expectEqual(env.correlation, comp.correlation);

        var matched = false;
        for (expected, 0..) |exp, j| {
            if (exp.job_id == comp.job_id) {
                try t.expect(!seen[j]);
                try t.expectEqual(exp.correlation, comp.correlation);
                try t.expectEqual(exp.phase, comp.phase);
                seen[j] = true;
                matched = true;
                break;
            }
        }
        try t.expect(matched);

        _ = try Queue.apply(arena, req_client, .{ .mutate = .{ .work = .{ .settle = .{
            .operation = op(req_client, step_op + 1),
            .lease = row.lease.original,
            .action = .ack,
        } } } });
        _ = try Queue.apply(arena, req_client, .{ .mutate = .{ .work = .{ .release = .{
            .operation = op(req_client, step_op + 2),
            .claim = claim,
        } } } });
    }
}

fn claimAndVerifyReply(
    arena: *std.heap.ArenaAllocator,
    req_client: c.DirectTableClient,
    reply_inbox: p.StreamQueue.Partition,
    op_base: u64,
    expected_job_id: u64,
    expected_correlation: u64,
    expected_phase: r.JobPhase,
) !Command.Completion {
    const claim_res = try Queue.apply(arena, req_client, .{ .mutate = .{ .work = .{ .claim = .{
        .target = reply_inbox,
        .operation = op(req_client, op_base),
        .maximum = 1,
        .lease_ms = 10000,
        .predicate = null,
    } } } });
    try t.expect(claim_res == .operation and claim_res.operation != null and claim_res.operation.?.claim.rows == 1);
    const claim = claim_res.operation.?.claim;
    const page_res = try Queue.apply(arena, req_client, .{ .page = .{
        .cursor = .{ .receipt = claim, .next = 0 },
        .limits = .{ .rows = 1, .encoded_bytes = 64 * 1024 },
    } });
    try t.expect(page_res == .page and page_res.page.rows.len == 1);
    const row = page_res.page.rows[0];
    const env = try Envelope.decode(row.value.cells[1].value.atom.bytes);
    try t.expectEqual(.reply, env.kind);
    try t.expectEqual(expected_correlation, env.correlation);
    const comp = (try p.Json.parseFromSlice(Command.Completion, arena.allocator(), env.payload)).value;
    try comp.validate();
    try t.expectEqual(expected_job_id, comp.job_id);
    try t.expectEqual(expected_correlation, comp.correlation);
    try t.expectEqual(expected_phase, comp.phase);

    _ = try Queue.apply(arena, req_client, .{ .mutate = .{ .work = .{ .settle = .{
        .operation = op(req_client, op_base + 1),
        .lease = row.lease.original,
        .action = .ack,
    } } } });
    _ = try Queue.apply(arena, req_client, .{ .mutate = .{ .work = .{ .release = .{
        .operation = op(req_client, op_base + 2),
        .claim = claim,
    } } } });
    return comp;
}

const CollectedRows = struct {
    arena: std.heap.ArenaAllocator,
    rows: []const []const f.Types.Values.Cell,
    segments: u64,

    fn deinit(self: *CollectedRows) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

fn cloneTestCell(allocator: std.mem.Allocator, src: f.Types.Values.Cell) !f.Types.Values.Cell {
    return switch (src) {
        .missing => .missing,
        .null => .null,
        .type_error => |k| .{ .type_error = k },
        .value => |v| switch (v) {
            .atom => |a| switch (a) {
                .bytes => |b| .{ .value = .{ .atom = .{ .bytes = try allocator.dupe(u8, b) } } },
                else => .{ .value = .{ .atom = a } },
            },
            else => error.UnsupportedTestCell,
        },
        .conflict => error.UnsupportedTestCell,
    };
}

fn readAllResultRows(
    allocator: std.mem.Allocator,
    req_client: c.DirectTableClient,
    storage: r.Storage,
    job_id: u64,
    correlation: u64,
    bundle_sha256: [32]u8,
) !CollectedRows {
    var out_arena: std.heap.ArenaAllocator = .init(allocator);
    errdefer out_arena.deinit();

    var sel: r.ResultSelection = .{
        .definition = g.current_definition,
        .control_kv = storage.control_kv.object,
        .payload_stream = storage.payload_stream.stored.declaration.interpretation.object,
        .audience = req_client.connection.audience,
        .requester = requester_principal,
        .job_id = job_id,
        .correlation = correlation,
        .bundle_sha256 = bundle_sha256,
        .cursor = null,
    };
    const open_disc = try sel.prepare(authClient(req_client));
    var opened = try Result.open(allocator, req_client, storage, sel, open_disc);
    defer opened.deinit();

    const workspace = try allocator.alloc(u8, f.LogicalArrow.working_bytes);
    defer allocator.free(workspace);
    const arrow_buf = try allocator.alloc(u8, f.LogicalArrow.segment_bytes);
    defer allocator.free(arrow_buf);

    var list: std.ArrayListUnmanaged([]const f.Types.Values.Cell) = .empty;
    var seg_count: u64 = 0;

    while (true) {
        const page_disc = try sel.prepare(authClient(req_client));
        var decoded: f.LogicalInspect.Batch = undefined;
        var pg = try Result.page(allocator, req_client, storage, sel, page_disc, workspace, arrow_buf, &decoded);
        defer pg.deinit();
        defer decoded.deinit();
        seg_count += 1;

        for (decoded.rows) |row| {
            const cells_copy = try out_arena.allocator().alloc(f.Types.Values.Cell, row.cells.len);
            for (row.cells, cells_copy) |src, *dst| {
                dst.* = try cloneTestCell(out_arena.allocator(), src);
            }
            try list.append(out_arena.allocator(), cells_copy);
        }
        if (pg.next) |nxt| {
            sel.cursor = nxt;
        } else break;
    }
    try t.expectEqual(opened.manifest.segments, seg_count);
    try t.expectEqual(opened.manifest.rows, list.items.len);
    return .{
        .arena = out_arena,
        .rows = try list.toOwnedSlice(out_arena.allocator()),
        .segments = seg_count,
    };
}

fn bootstrapAuthority(
    init: std.process.Init,
    url: []const u8,
    root_seed_file: []const u8,
    registrar_seed_file: []const u8,
    owner_seed_file: []const u8,
    requester_seed_file: []const u8,
    worker_seed_file: []const u8,
    table_json_out: []const u8,
    boot_json_out: []const u8,
) !void {
    const root_key = try c.client.readKey(init.gpa, init.io, root_seed_file);
    const registrar_key = try c.client.readKey(init.gpa, init.io, registrar_seed_file);
    const key_owner = try seedKey(27);
    const key_requester = try seedKey(29);
    const key_worker = try seedKey(31);
    try writeSeedFile(init, owner_seed_file, key_owner);
    try writeSeedFile(init, requester_seed_file, key_requester);
    try writeSeedFile(init, worker_seed_file, key_worker);

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 10000;

    // Prove courier (principal 22) is completely unprovisioned in native authority!
    const fake_courier_key = try seedKey(99);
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

    const role_owner = (try admin.change(.{ .create_role = .{ .name = try .init("tx_query_owner"), .login = true } })).?;
    _ = try admin.change(.{ .bind_credential = .{ .principal = owner_principal, .role = role_owner, .public_key = key_owner.public_key.toBytes() } });
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .realm, .id = 0 }, .grantee = role_owner, .privileges = p.permission(.inspect) | p.permission(.send) } });

    const role_requester = (try admin.change(.{ .create_role = .{ .name = try .init("tx_query_requester"), .login = true } })).?;
    _ = try admin.change(.{ .bind_credential = .{ .principal = requester_principal, .role = role_requester, .public_key = key_requester.public_key.toBytes() } });
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .realm, .id = 0 }, .grantee = role_requester, .privileges = p.permission(.inspect) | p.permission(.send) } });

    const role_worker = (try admin.change(.{ .create_role = .{ .name = try .init("tx_query_worker"), .login = true } })).?;
    _ = try admin.change(.{ .bind_credential = .{ .principal = worker_principal, .role = role_worker, .public_key = key_worker.public_key.toBytes() } });
    _ = try admin.change(.{ .grant = .{ .object = .{ .kind = .realm, .id = 0 }, .grantee = role_worker, .privileges = p.permission(.inspect) | p.permission(.send) } });

    const db_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.database) } })).?;
    const schema_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.schema) } })).?;
    const table_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.table) } })).?;
    const stream_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.stream) } })).?;
    const queue_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.queue) } })).?;
    const kv_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.kv) } })).?;
    const conn_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.connection) } })).?;
    const src_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.source) } })).?;
    const sink_domain = (try admin.change(.{ .register_domain = .{ .registrar = registrar_principal, .lifetime_resource = lifetime_res, .actions = tables.actions(.sink) } })).?;

    const db_obj = (try admin.change(.{ .register_object = .{ .domain = db_domain, .owner = role_owner, .binding = try tables.binding(scope, .database, 0) } })).?;
    const schema_obj = (try admin.change(.{ .register_object = .{ .domain = schema_domain, .owner = role_owner, .schema = tables.reference(db_obj), .binding = try tables.binding(scope, .schema, 1) } })).?;
    for ([_]u64{ role_requester, role_worker }) |grantee| {
        for ([_]u64{ db_obj, schema_obj }) |oid| {
            _ = try admin.change(.{ .grant = .{ .object = tables.reference(oid), .grantee = grantee, .privileges = 1 } });
        }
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
    try saveJson(init, table_json_out, .{
        .catalog = cat,
        .registrar = .{ .principal = registrar_principal, .seed_file = registrar_seed_file, .role = @as(?u64, null) },
    });
    try saveJson(init, boot_json_out, BootstrapState{
        .definition = g.current_definition,
        .root_seed_file = root_seed_file,
        .owner_seed_file = owner_seed_file,
        .requester_seed_file = requester_seed_file,
        .worker_seed_file = worker_seed_file,
        .catalog = cat,
        .role_owner = role_owner,
        .role_requester = role_requester,
        .role_worker = role_worker,
    });
    try emitStdout(init, .{ .bootstrapped = true, .audience = audience_pid, .resource = lifetime_res });
}

fn provisionLog(
    init: std.process.Init,
    owner_client: c.DirectTableClient,
    arena: *std.heap.ArenaAllocator,
    role_owner: u64,
    object_id: u64,
    op_id: u64,
    name: []const u8,
    kind: c.DirectLog.Kind,
    schema: f.TableSchema.Schema,
    max_age_ms: ?u64,
    lease_ms: u64,
) !c.DirectLog.Definition {
    const intent: c.DirectLog.Intent = .{
        .kind = kind,
        .namespace = 1,
        .name = try .init(name),
        .action = .{ .create = .{
            .owner = role_owner,
            .schema = schema,
            .configuration = .{
                .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 },
                .retention = .{ .max_age_ms = max_age_ms },
                .policy = if (kind == .stream)
                    .{ .stream = .{ .compact_key_column = null, .timestamp_column = null } }
                else
                    .{ .queue = .{
                        .ordering = .key_fifo,
                        .key_column = 1,
                        .lease_ms = lease_ms,
                        .maximum_lease_ms = 300000,
                        .maximum_attempts = 16,
                        .backoff = .{ .initial_ms = 10, .maximum_ms = 200, .multiplier = 2 },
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
            .identity = op(owner_client, op_id),
            .target = obj(owner_client, object_id),
            .action = .create,
            .expected_definition = null,
            .expected_data = null,
            .intent = try intent.digest(init.gpa),
        },
    };
    _ = try c.DirectLogClient.apply(arena, owner_client, .{ .admit = req });
    for (0..8) |_| {
        const out = (try c.DirectLogClient.apply(arena, owner_client, .{ .operation = .{
            .binding = req.binding,
            .command = .execute,
            .steps = 64,
        } })).operation.operation;
        if (out.phase == .complete) return out.resulting.?;
    }
    return error.LogCreateNotCommitted;
}

fn provisionSession(
    init: std.process.Init,
    url: []const u8,
    boot_path: []const u8,
    state_out: []const u8,
    max_age_arg: []const u8,
) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const boot_parsed = try loadJson(BootstrapState, init, boot_path);
    defer boot_parsed.deinit();
    const boot = boot_parsed.value;
    const max_age_ms: ?u64 = if (std.mem.eql(u8, max_age_arg, "none")) null else try std.fmt.parseInt(u64, max_age_arg, 10);

    const root_key = try c.client.readKey(init.gpa, init.io, boot.root_seed_file);
    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 10000;
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };

    const owner_client = try makeClientFromSeed(init, &wire, boot.catalog, owner_principal, boot.owner_seed_file);
    (try owner_client.call(.initialize)).deinit();

    const control_kv = try createKVWithSpec(init, owner_client, &arena, boot.role_owner, 500000, 500001, "tx_query_control", r.control_spec);
    const staging_kv = try createKVWithSpec(init, owner_client, &arena, boot.role_owner, 500010, 500011, "tx_query_staging", r.control_spec);
    const payload_stream = try provisionLog(init, owner_client, &arena, boot.role_owner, 500020, 500021, "tx_query_stream", .stream, r.streamSchema(500020), max_age_ms, 0);
    const work_queue_def = try provisionLog(init, owner_client, &arena, boot.role_owner, 500030, 500031, "tx_query_work_queue", .queue, Command.queueSchema(500030), null, 300);
    const reply_inbox_def = try provisionLog(init, owner_client, &arena, boot.role_owner, 500040, 500041, "tx_query_reply_inbox", .queue, Runner.logSchema(500040), null, 10000);

    for ([_]u64{ boot.role_requester, boot.role_worker }) |grantee| {
        _ = try grantDataObject(&admin, boot.catalog, .kv, boot.catalog.authority.kv_domain, 500000, grantee, c.KVAuthority.all_privileges);
        _ = try grantDataObject(&admin, boot.catalog, .kv, boot.catalog.authority.kv_domain, 500010, grantee, c.KVAuthority.all_privileges);
        _ = try grantDataObject(&admin, boot.catalog, .stream, boot.catalog.authority.stream_domain, 500020, grantee, c.LogAuthority.all_privileges);
        _ = try grantDataObject(&admin, boot.catalog, .queue, boot.catalog.authority.queue_domain, 500030, grantee, c.LogAuthority.all_privileges);
        _ = try grantDataObject(&admin, boot.catalog, .queue, boot.catalog.authority.queue_domain, 500040, grantee, c.LogAuthority.all_privileges);
    }

    const worker_pid = try admin.submit(.{ .spawn = .{} });
    _ = try admin.change(.{ .grant = .{
        .object = .{ .kind = .process, .id = worker_pid },
        .grantee = boot.role_worker,
        .privileges = p.permission(.execute) | p.permission(.effect) | p.permission(.inspect) | p.permission(.admin),
    } });
    _ = try admin.submit(.{ .own = .{ .pid = worker_pid, .expected_generation = 0, .worker = worker_principal } });

    const caller_pid = try admin.submit(.{ .spawn = .{} });
    _ = try admin.change(.{ .grant = .{
        .object = .{ .kind = .process, .id = caller_pid },
        .grantee = boot.role_requester,
        .privileges = p.permission(.execute) | p.permission(.inspect) | p.permission(.admin),
    } });
    _ = try admin.submit(.{ .own = .{ .pid = caller_pid, .expected_generation = 0, .worker = requester_principal } });

    const storage: r.Storage = .{
        .definition = g.current_definition,
        .namespace = 1,
        .control_kv = control_kv,
        .staging_kv = staging_kv,
        .payload_stream = payload_stream,
    };
    const req_client = try makeClientFromSeed(init, &wire, boot.catalog, requester_principal, boot.requester_seed_file);
    try Upload.setPolicy(&arena, req_client, storage, 500100, .{
        .definition = g.current_definition,
        .requester = requester_principal,
        .revision = 1,
        .scope = boot.catalog.scope,
        .audience = boot.catalog.audience,
        .principal = requester_principal,
        .allow = true,
        .limits = .{ .pages = 256, .segments = 256, .result_bytes = 2 * 1024 * 1024, .work_steps = 50000 },
    });

    const state: SessionState = .{
        .definition = g.current_definition,
        .bootstrap = boot,
        .storage = storage,
        .work_queue = .{
            .definition = g.current_definition,
            .interpretation = work_queue_def.stored.declaration.interpretation,
            .partition = 0,
        },
        .reply_inbox = .{
            .definition = g.current_definition,
            .interpretation = reply_inbox_def.stored.declaration.interpretation,
            .partition = 0,
        },
        .account = @splat(0x45),
        .worker_pid = worker_pid,
        .worker_generation = 1,
        .worker_epoch = 1,
        .requester_epoch = 1,
        .caller_pid = caller_pid,
        .caller_generation = 1,
    };
    try saveJson(init, state_out, state);
    try emitStdout(init, .{ .provisioned = true, .worker_pid = worker_pid, .caller_pid = caller_pid });
}

fn runScenario1(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    const state = state_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const root_key = try c.client.readKey(init.gpa, init.io, state.bootstrap.root_seed_file);
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };
    const owner_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, owner_principal, state.bootstrap.owner_seed_file);
    const req_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, requester_principal, state.bootstrap.requester_seed_file);

    // Create a small table so the >4 KiB multi-chunk upload carries a real valid bundle.
    _ = try createTableSql(init, owner_client, 1001, 10010, "CREATE TABLE s1_tbl (id BIGINT PRIMARY KEY, label TEXT NOT NULL)");
    _ = try grantDataObject(&admin, state.bootstrap.catalog, .table, state.bootstrap.catalog.authority.table_domain, 1001, state.bootstrap.role_requester, c.TableAuthority.select);

    const bundle = try buildSingleTableBundle(arena.allocator(), req_client, state.storage, "s1_tbl", "SELECT id, label FROM s1_tbl", 101, 10020);
    const compact_json = try p.Json.valueAllocBounded(arena.allocator(), bundle, r.max_bundle_bytes);
    // Append legal trailing JSON whitespace so the valid bundle exceeds 4 KiB (3 chunks of 2048, 2048, ~900 bytes).
    const pad_len: usize = 5000 - @min(compact_json.len, 4900);
    const large_json = try arena.allocator().alloc(u8, compact_json.len + pad_len);
    @memcpy(large_json[0..compact_json.len], compact_json);
    @memset(large_json[compact_json.len..], ' ');
    try t.expect(large_json.len > 4096);

    const digest_101 = r.sha256(large_json);
    _ = try Upload.begin(&arena, req_client, state.storage, 10100, requester_principal, 101, large_json.len, digest_101);

    // Single active upload slot refuses second concurrent upload_id = 102!
    try t.expectError(error.QueryUploadActive, Upload.begin(&arena, req_client, state.storage, 10105, requester_principal, 102, compact_json.len, r.sha256(compact_json)));

    var staging = Staging.init(init.gpa, req_client);
    defer staging.deinit();
    const part_0 = try Upload.part(&staging, state.storage, state.account, 10132, requester_principal, 101, 0, large_json[0..2048]);
    // Duplicate retry with identical bytes returns exact committed descriptor!
    const part_0_dup = try Upload.part(&staging, state.storage, state.account, 10164, requester_principal, 101, 0, large_json[0..2048]);
    try t.expectEqualDeep(part_0, part_0_dup);

    // Changed-byte retry on ordinal 0 rejects with UploadChunkConflict!
    var mutated_chunk: [2048]u8 = large_json[0..2048].*;
    mutated_chunk[0] ^= 0x01;
    try t.expectError(error.UploadChunkConflict, Upload.part(&staging, state.storage, state.account, 10196, requester_principal, 101, 0, &mutated_chunk));

    _ = try Upload.part(&staging, state.storage, state.account, 10228, requester_principal, 101, 1, large_json[2048..4096]);

    // Stage ordinal 2 via StreamStaging.stage ONLY (simulating process crash before runToCompletion),
    // then recover via StreamStaging.recoverMarker without duplicating the Stream row!
    const snap_before_2 = (try Upload.inspect(&arena, req_client, state.storage, requester_principal, 101)).?;
    const base_2: u64 = 10260;
    const t_key_2 = try r.tokenKey(req_client.connection, state.account, op(req_client, base_2));
    _ = try staging.stage(.{
        .definition = g.current_definition,
        .storage = state.storage,
        .key = t_key_2,
        .base = base_2,
        .work = .{ .upload_part = .{
            .requester = requester_principal,
            .upload_id = 101,
            .ordinal = 2,
            .expected_upload = snap_before_2.record,
            .expected_revision = snap_before_2.revision,
        } },
        .payload = try w.Binary.encode(arena.allocator(), large_json[4096..]),
    });
    try t.expect((try Upload.inspectPart(&arena, req_client, state.storage, requester_principal, 101, 2)) == null);
    try Capture.recoverPendingStagingTokens(init.gpa, req_client, state.account);
    try t.expect((try Upload.inspectPart(&arena, req_client, state.storage, requester_principal, 101, 2)) != null);
    const marker_key = r.stagingMarkerKey(base_2);
    const marker_read = (try KV.apply(&arena, req_client, .{ .get = .{
        .object = state.storage.staging_kv.?.object,
        .key = &marker_key,
    } })).value;
    try t.expect(marker_read.value == null);

    const sealed_101 = try Upload.seal(&arena, req_client, state.storage, 10170, requester_principal, 101);
    try t.expectEqual(.sealed, sealed_101.phase);

    // Park 101 via prepare so 102 can use the active upload slot!
    const prepared_101 = try Upload.prepare(&arena, req_client, state.storage, 10175, requester_principal, 101);
    try t.expectEqual(.prepared, prepared_101.phase);

    _ = try Upload.begin(&arena, req_client, state.storage, 10180, requester_principal, 102, compact_json.len, r.sha256(compact_json));
    _ = try Upload.part(&staging, state.storage, state.account, 10190, requester_principal, 102, 0, compact_json);
    _ = try Upload.seal(&arena, req_client, state.storage, 10200, requester_principal, 102);
    const cancelled_102 = try Upload.cancel(&arena, req_client, state.storage, 10205, requester_principal, 102);
    try t.expectEqual(.cancelled, cancelled_102.phase);
    // Permanent upload tombstone rejects reusing upload_id = 102!
    try t.expectError(error.QueryNamespaceInUse, Upload.begin(&arena, req_client, state.storage, 10208, requester_principal, 102, compact_json.len, r.sha256(compact_json)));

    // Reactivate 101 via activate, verify readBundleBounded reassembles >4 KiB across 3 parts, then cancel 101.
    const activated_101 = try Upload.activate(&arena, req_client, state.storage, 10210, requester_principal, 101);
    try t.expectEqual(.sealed, activated_101.phase);
    var loaded_101 = try Upload.readBundleBounded(init.gpa, req_client, state.storage, requester_principal, 101, r.adapter_memory_bytes);
    defer loaded_101.arena.deinit();
    try t.expectEqual(digest_101, loaded_101.sha256);
    _ = try Upload.cancel(&arena, req_client, state.storage, 10215, requester_principal, 101);

    // Explicit Document query target refusal (M7/F handoff):
    // 1. Direct Capture.submit returns error.UnsupportedDocumentCapture.
    // 2. Queue-submitted Document upload records phase = .failed, code = .unsupported_document_source + STE1 .reply!
    const doc_bundle: r.Bundle = .{
        .definition = g.current_definition,
        .requester = requester_principal,
        .correlation = 199,
        .limits = .{ .pages = 8, .segments = 8, .result_bytes = 65536 },
        .target = .{ .document = .{ .resource = 999 } },
        .delegations = &.{},
    };
    const doc_json = try p.Json.valueAllocBounded(arena.allocator(), doc_bundle, r.max_bundle_bytes);
    _ = try uploadBytesChunked(init.gpa, &arena, req_client, state.storage, state.account, 198, 10300, doc_json, 2048);
    _ = try Upload.prepare(&arena, req_client, state.storage, 10390, requester_principal, 198);
    try t.expectError(error.UnsupportedDocumentCapture, Capture.submit(init.gpa, req_client, state.storage, 10395, 198, requester_principal, 198, null, r.adapter_memory_bytes));

    _ = try uploadBytesChunked(init.gpa, &arena, req_client, state.storage, state.account, 199, 10400, doc_json, 2048);
    _ = try Upload.prepare(&arena, req_client, state.storage, 10490, requester_principal, 199);
    _ = try Command.enqueue(&arena, req_client, state.work_queue, 10495, .{
        .definition = g.current_definition,
        .job_id = 199,
        .action = .{ .submit = .{
            .requester = requester_principal,
            .upload_id = 199,
            .reply = .{
                .queue = state.reply_inbox,
                .caller_pid = state.caller_pid,
                .generation = state.caller_generation,
                .correlation = 199,
            },
        } },
    });
    const doc_job = try awaitTerminalJob(init, &arena, req_client, state.storage, 199);
    try t.expectEqual(.failed, doc_job.phase);
    try t.expectEqual(.unsupported_document_source, doc_job.failure.?.code);
    try t.expectEqual(.admission, doc_job.failure.?.stage);
    const doc_reply = try claimAndVerifyReply(&arena, req_client, state.reply_inbox, 10510, 199, 199, .failed);
    try t.expectEqual(.unsupported_document_source, doc_reply.failure.?.code);

    try emitStdout(init, .{ .scenario_1 = "ok", .chunks = 3, .bundle_bytes = large_json.len });
}

fn runScenario2(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    const state = state_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const root_key = try c.client.readKey(init.gpa, init.io, state.bootstrap.root_seed_file);
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };
    const owner_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, owner_principal, state.bootstrap.owner_seed_file);
    const req_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, requester_principal, state.bootstrap.requester_seed_file);
    const worker_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, worker_principal, state.bootstrap.worker_seed_file);

    const orders_def = try createTableSql(init, owner_client, 2001, 20010, "CREATE TABLE orders_tbl (id BIGINT PRIMARY KEY, region TEXT NOT NULL, amount BIGINT NOT NULL)");
    for (1..21) |i| {
        const sql = try std.fmt.allocPrint(arena.allocator(), "INSERT INTO orders_tbl (id, region, amount) VALUES ({d}, 'us-west', {d})", .{ i, i * 10 });
        try execTableDmlSql(init, owner_client, 20020 + i, sql);
    }
    _ = try grantDataObject(&admin, state.bootstrap.catalog, .table, state.bootstrap.catalog.authority.table_domain, 2001, state.bootstrap.role_requester, c.TableAuthority.select);

    // Prove worker_principal has ZERO direct privilege on orders_tbl without DirectReadDelegation!
    try t.expectError(error.AccessDenied, worker_client.call(.{ .pin = .{
        .object = orders_def.object,
        .owner = op(worker_client, 20099),
        .expected = .{ .partition = 1, .next_lsn = 1 },
        .selection = .current,
        .interpretation = orders_def,
    } }));

    const b_201 = try buildSingleTableBundle(arena.allocator(), req_client, state.storage, "orders_tbl", "SELECT id, region, amount FROM orders_tbl", 201, 20101);
    const b_202 = try buildSingleTableBundle(arena.allocator(), req_client, state.storage, "orders_tbl", "SELECT id, amount FROM orders_tbl WHERE id = 13", 202, 20102);
    const b_203 = try buildSingleTableBundle(arena.allocator(), req_client, state.storage, "orders_tbl", "SELECT id, amount FROM orders_tbl LIMIT 0", 203, 20103);

    const sha_201 = try uploadAndEnqueueJob(init.gpa, &arena, req_client, state, 201, 201, 201, 21000, b_201);
    const sha_202 = try uploadAndEnqueueJob(init.gpa, &arena, req_client, state, 202, 202, 202, 22000, b_202);
    const sha_203 = try uploadAndEnqueueJob(init.gpa, &arena, req_client, state, 203, 203, 203, 23000, b_203);

    for ([_]u64{ 201, 202, 203 }) |jid| {
        const job = try awaitTerminalJob(init, &arena, req_client, state.storage, jid);
        try t.expectEqual(.complete, job.phase);
        const pin_snap = (try Pin.inspect(&arena, req_client, state.storage, jid, 0)).?;
        try t.expectEqual(.closed, pin_snap.record.phase);
        const grant = try pin_snap.record.decodeDelegation(arena.allocator());
        const remote = try req_client.call(.{ .pin_status = .{ .object = orders_def.object, .owner = grant.binding.owner } });
        defer remote.deinit();
        try t.expect(remote.value.result.pin_state.released);
    }
    try claimAndVerifyReplies(&arena, req_client, state.reply_inbox, 24000, &.{
        .{ .job_id = 201, .correlation = 201, .phase = .complete },
        .{ .job_id = 202, .correlation = 202, .phase = .complete },
        .{ .job_id = 203, .correlation = 203, .phase = .complete },
    });

    // Live DML + full DDL lifecycle on orders_tbl (INSERT, DELETE, ALTER, RENAME, DROP, name reuse)!
    try execTableDmlSql(init, owner_client, 25001, "INSERT INTO orders_tbl (id, region, amount) VALUES (99, 'eu-central', 990)");
    try execTableDmlSql(init, owner_client, 25002, "DELETE FROM orders_tbl WHERE id = 1");
    try alterTableRenameCol(arena.allocator(), owner_client, "orders_tbl", 25003, 2, "zone");
    try renameTable(arena.allocator(), owner_client, "orders_tbl", "orders_tbl_archived", 25004);
    try dropTable(arena.allocator(), owner_client, "orders_tbl_archived", 25005);
    _ = try createTableSql(init, owner_client, 2002, 25006, "CREATE TABLE orders_tbl (id BIGINT PRIMARY KEY, note TEXT NOT NULL)");
    try execTableDmlSql(init, owner_client, 25007, "INSERT INTO orders_tbl (id, note) VALUES (999, 'reused-name')");

    // Retained results survive post-release DML, ALTER, RENAME, DROP, and name reuse intact!
    var res_201 = try readAllResultRows(init.gpa, req_client, state.storage, 201, 201, sha_201);
    defer res_201.deinit();
    try t.expectEqual(@as(u64, 3), res_201.segments);
    try t.expectEqual(@as(usize, 20), res_201.rows.len);
    for (res_201.rows, 1..) |row, expected_id| {
        try t.expectEqual(@as(i128, @intCast(expected_id)), row[0].value.atom.signed);
        try t.expectEqualStrings("us-west", row[1].value.atom.bytes);
        try t.expectEqual(@as(i128, @intCast(expected_id * 10)), row[2].value.atom.signed);
    }

    var res_202 = try readAllResultRows(init.gpa, req_client, state.storage, 202, 202, sha_202);
    defer res_202.deinit();
    try t.expectEqual(@as(u64, 1), res_202.segments);
    try t.expectEqual(@as(usize, 1), res_202.rows.len);
    try t.expectEqual(@as(i128, 13), res_202.rows[0][0].value.atom.signed);
    try t.expectEqual(@as(i128, 130), res_202.rows[0][1].value.atom.signed);

    var res_203 = try readAllResultRows(init.gpa, req_client, state.storage, 203, 203, sha_203);
    defer res_203.deinit();
    try t.expectEqual(@as(u64, 1), res_203.segments);
    try t.expectEqual(@as(usize, 0), res_203.rows.len);

    try emitStdout(init, .{ .scenario_2 = "ok", .rows_201 = res_201.rows.len, .segments_201 = res_201.segments });
}

fn putKVEntries(
    arena: *std.heap.ArenaAllocator,
    owner_client: c.DirectTableClient,
    kv_def: d.Definition,
    spec_val: c.storage.KVDeclaration.Spec,
    op_id: u64,
    changes: []const c.storage.KVPartition.Change,
) !void {
    const mut = try KV.prepareMutation(arena, .{
        .definition = g.current_definition,
        .identity = op(owner_client, op_id),
        .target = kv_def.object,
        .action = .insert,
        .expected_definition = kv_def,
        .expected_data = null,
        .intent = undefined,
    }, spec_val, changes);
    _ = try KV.apply(arena, owner_client, .{ .mutate = mut });
}

fn runScenario3(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    const state = state_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const root_key = try c.client.readKey(init.gpa, init.io, state.bootstrap.root_seed_file);
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };
    const owner_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, owner_principal, state.bootstrap.owner_seed_file);
    const req_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, requester_principal, state.bootstrap.requester_seed_file);
    const worker_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, worker_principal, state.bootstrap.worker_seed_file);

    // 1. Binary KV with unsigned byte keys testing \x00\x01 < \x00\xff < \x80\x00 prefix filtering.
    const metrics_kv = try createKVWithSpec(init, owner_client, &arena, state.bootstrap.role_owner, 3001, 30010, "metrics_kv", r.control_spec);
    var v100: [8]u8 = undefined;
    var v255: [8]u8 = undefined;
    var v500: [8]u8 = undefined;
    var v999: [8]u8 = undefined;
    std.mem.writeInt(i64, &v100, 100, .little);
    std.mem.writeInt(i64, &v255, 255, .little);
    std.mem.writeInt(i64, &v500, 500, .little);
    std.mem.writeInt(i64, &v999, 999, .little);
    try putKVEntries(&arena, owner_client, metrics_kv, r.control_spec, 30015, &.{
        .{ .put = .{ .key = "alpha/\x80\x00", .value = .{ .value = .{ .atom = .{ .bytes = &v500 } } } } },
        .{ .put = .{ .key = "alpha/\x00\xff", .value = .{ .value = .{ .atom = .{ .bytes = &v255 } } } } },
        .{ .put = .{ .key = "alpha/\x00\x01", .value = .{ .value = .{ .atom = .{ .bytes = &v100 } } } } },
        .{ .put = .{ .key = "beta/other", .value = .{ .value = .{ .atom = .{ .bytes = &v999 } } } } },
    });
    _ = try grantDataObject(&admin, state.bootstrap.catalog, .kv, state.bootstrap.catalog.authority.kv_domain, 3001, state.bootstrap.role_requester, c.KVAuthority.inspect | c.KVAuthority.read);

    // Prove worker_principal has ZERO direct privilege on metrics_kv without DirectReadDelegation!
    try t.expectError(error.AccessDenied, KV.apply(&arena, worker_client, .{ .capture_pin = .{
        .object = metrics_kv.object,
        .owner = op(worker_client, 30019),
        .expected = .{ .partition = 1, .next_lsn = 1 },
        .selection = .current,
        .interpretation = metrics_kv,
    } }));

    // 2. Binary KV with a malformed 3-byte int64 value to prove cell_type_error + RuntimeWitness!
    const bad_kv = try createKVWithSpec(init, owner_client, &arena, state.bootstrap.role_owner, 3002, 30020, "bad_metrics_kv", r.control_spec);
    try putKVEntries(&arena, owner_client, bad_kv, r.control_spec, 30025, &.{
        .{ .put = .{ .key = "k1", .value = .{ .value = .{ .atom = .{ .bytes = &v100 } } } } },
        .{ .put = .{ .key = "k2", .value = .{ .value = .{ .atom = .{ .bytes = "bad" } } } } },
    });
    _ = try grantDataObject(&admin, state.bootstrap.catalog, .kv, state.bootstrap.catalog.authority.kv_domain, 3002, state.bootstrap.role_requester, c.KVAuthority.inspect | c.KVAuthority.read);

    // 3. Typed int64 DirectKV (`KVMode.declared`) with 10 entries (2 segments: 8 + 2).
    const typed_spec: c.storage.KVDeclaration.Spec = .{ .value_type = .int64, .nullable = false };
    const typed_kv = try createKVWithSpec(init, owner_client, &arena, state.bootstrap.role_owner, 3003, 30030, "typed_kv", typed_spec);
    var typed_changes: [10]c.storage.KVPartition.Change = undefined;
    for (0..10) |i| {
        const k = try std.fmt.allocPrint(arena.allocator(), "item/{d:0>2}", .{i});
        typed_changes[i] = .{ .put = .{ .key = k, .value = .{ .value = .{ .atom = .{ .signed = @intCast(i * 10) } } } } };
    }
    try putKVEntries(&arena, owner_client, typed_kv, typed_spec, 30035, &typed_changes);
    _ = try grantDataObject(&admin, state.bootstrap.catalog, .kv, state.bootstrap.catalog.authority.kv_domain, 3003, state.bootstrap.role_requester, c.KVAuthority.inspect | c.KVAuthority.read);

    const b_301 = try buildSingleKVBundle(
        arena.allocator(),
        &arena,
        req_client,
        state.storage,
        "metrics_kv",
        "alpha/",
        .{ .decoded = .{ .key = .{ .type = .binary }, .value = .{ .type = .int64 } } },
        "SELECT key, value FROM metrics_kv",
        301,
        30101,
    );
    const b_302 = try buildSingleKVBundle(
        arena.allocator(),
        &arena,
        req_client,
        state.storage,
        "bad_metrics_kv",
        "",
        .{ .decoded = .{ .key = .{ .type = .utf8 }, .value = .{ .type = .int64 } } },
        "SELECT key, value FROM bad_metrics_kv WHERE value > 0",
        302,
        30102,
    );
    const b_303 = try buildSingleKVBundle(
        arena.allocator(),
        &arena,
        req_client,
        state.storage,
        "typed_kv",
        "item/",
        .{ .declared = typed_spec },
        "SELECT key, value FROM typed_kv",
        303,
        30103,
    );

    const sha_301 = try uploadAndEnqueueJob(init.gpa, &arena, req_client, state, 301, 301, 301, 31000, b_301);
    _ = try uploadAndEnqueueJob(init.gpa, &arena, req_client, state, 302, 302, 302, 32000, b_302);
    const sha_303 = try uploadAndEnqueueJob(init.gpa, &arena, req_client, state, 303, 303, 303, 33000, b_303);

    const job_301 = try awaitTerminalJob(init, &arena, req_client, state.storage, 301);
    try t.expectEqual(.complete, job_301.phase);
    try t.expectEqual(.closed, (try Pin.inspect(&arena, req_client, state.storage, 301, 0)).?.record.phase);

    const job_302 = try awaitTerminalJob(init, &arena, req_client, state.storage, 302);
    try t.expectEqual(.failed, job_302.phase);
    try t.expectEqual(.cell_type_error, job_302.failure.?.code);
    try t.expectEqual(.execution, job_302.failure.?.stage);
    const witness = job_302.failure.?.runtime.?;
    try t.expectEqual(.kv, witness.kind);
    try t.expectEqual(@as(u64, 2), witness.row);
    try t.expectEqualStrings("value", witness.column_name);
    try t.expectEqual(.kv, witness.key_kind);
    try t.expectEqual(.invalid_length, witness.decoding);
    try t.expectEqual(@as(u16, 3), witness.actual_bytes);
    try t.expectEqual(.closed, (try Pin.inspect(&arena, req_client, state.storage, 302, 0)).?.record.phase);

    const job_303 = try awaitTerminalJob(init, &arena, req_client, state.storage, 303);
    try t.expectEqual(.complete, job_303.phase);
    try t.expectEqual(.closed, (try Pin.inspect(&arena, req_client, state.storage, 303, 0)).?.record.phase);
    try claimAndVerifyReplies(&arena, req_client, state.reply_inbox, 34000, &.{
        .{ .job_id = 301, .correlation = 301, .phase = .complete },
        .{ .job_id = 302, .correlation = 302, .phase = .failed },
        .{ .job_id = 303, .correlation = 303, .phase = .complete },
    });

    // Live KV mutations + RENAME + DROP + name reuse on metrics_kv and typed_kv!
    try putKVEntries(&arena, owner_client, metrics_kv, r.control_spec, 35001, &.{
        .{ .put = .{ .key = "alpha/\x00\x01", .value = .{ .value = .{ .atom = .{ .bytes = &v999 } } } } },
        .{ .remove = "alpha/\x00\xff" },
    });
    _ = try renameKV(init, owner_client, &arena, 3001, 35002, "metrics_kv", "metrics_kv_old");
    try dropKV(init, owner_client, &arena, 3001, 35003, "metrics_kv_old");
    _ = try createKVWithSpec(init, owner_client, &arena, state.bootstrap.role_owner, 3011, 35004, "metrics_kv", r.control_spec);

    _ = try renameKV(init, owner_client, &arena, 3003, 35005, "typed_kv", "typed_kv_old");
    try dropKV(init, owner_client, &arena, 3003, 35006, "typed_kv_old");
    _ = try createKVWithSpec(init, owner_client, &arena, state.bootstrap.role_owner, 3013, 35007, "typed_kv", typed_spec);

    var res_301 = try readAllResultRows(init.gpa, req_client, state.storage, 301, 301, sha_301);
    defer res_301.deinit();
    try t.expectEqual(@as(usize, 3), res_301.rows.len);
    try t.expectEqualStrings("alpha/\x00\x01", res_301.rows[0][0].value.atom.bytes);
    try t.expectEqual(@as(i128, 100), res_301.rows[0][1].value.atom.signed);
    try t.expectEqualStrings("alpha/\x00\xff", res_301.rows[1][0].value.atom.bytes);
    try t.expectEqual(@as(i128, 255), res_301.rows[1][1].value.atom.signed);
    try t.expectEqualStrings("alpha/\x80\x00", res_301.rows[2][0].value.atom.bytes);
    try t.expectEqual(@as(i128, 500), res_301.rows[2][1].value.atom.signed);

    var res_303 = try readAllResultRows(init.gpa, req_client, state.storage, 303, 303, sha_303);
    defer res_303.deinit();
    try t.expectEqual(@as(u64, 2), res_303.segments);
    try t.expectEqual(@as(usize, 10), res_303.rows.len);
    for (res_303.rows, 0..) |row, i| {
        try t.expectEqual(@as(i128, @intCast(i * 10)), row[1].value.atom.signed);
    }

    try emitStdout(init, .{ .scenario_3 = "ok", .decoded_rows = res_301.rows.len, .declared_rows = res_303.rows.len });
}

fn runScenario4(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    const state = state_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const root_key = try c.client.readKey(init.gpa, init.io, state.bootstrap.root_seed_file);
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };
    const owner_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, owner_principal, state.bootstrap.owner_seed_file);
    const req_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, requester_principal, state.bootstrap.requester_seed_file);

    _ = try createTableSql(init, owner_client, 4001, 40010, "CREATE TABLE customers_tbl (id BIGINT PRIMARY KEY, tier TEXT NOT NULL)");
    try execTableDmlSql(init, owner_client, 40011, "INSERT INTO customers_tbl (id, tier) VALUES (1, 'gold')");
    try execTableDmlSql(init, owner_client, 40012, "INSERT INTO customers_tbl (id, tier) VALUES (2, 'silver')");
    try execTableDmlSql(init, owner_client, 40013, "INSERT INTO customers_tbl (id, tier) VALUES (3, 'gold')");
    try execTableDmlSql(init, owner_client, 40014, "INSERT INTO customers_tbl (id, tier) VALUES (4, 'bronze')");
    _ = try grantDataObject(&admin, state.bootstrap.catalog, .table, state.bootstrap.catalog.authority.table_domain, 4001, state.bootstrap.role_requester, c.TableAuthority.select);

    _ = try createTableSql(init, owner_client, 4002, 40020, "CREATE TABLE purchases_tbl (id BIGINT PRIMARY KEY, cust_id BIGINT NOT NULL, price BIGINT NOT NULL)");
    try execTableDmlSql(init, owner_client, 40021, "INSERT INTO purchases_tbl (id, cust_id, price) VALUES (10, 1, 100)");
    try execTableDmlSql(init, owner_client, 40022, "INSERT INTO purchases_tbl (id, cust_id, price) VALUES (11, 1, 150)");
    try execTableDmlSql(init, owner_client, 40023, "INSERT INTO purchases_tbl (id, cust_id, price) VALUES (12, 2, 75)");
    try execTableDmlSql(init, owner_client, 40024, "INSERT INTO purchases_tbl (id, cust_id, price) VALUES (13, 3, 250)");
    _ = try grantDataObject(&admin, state.bootstrap.catalog, .table, state.bootstrap.catalog.authority.table_domain, 4002, state.bootstrap.role_requester, c.TableAuthority.select);

    // Noncontributing 0-row join table!
    _ = try createTableSql(init, owner_client, 4003, 40030, "CREATE TABLE zero_notes_tbl (id BIGINT PRIMARY KEY, cust_id BIGINT NOT NULL)");
    const zero_grant_id = try grantDataObject(&admin, state.bootstrap.catalog, .table, state.bootstrap.catalog.authority.table_domain, 4003, state.bootstrap.role_requester, c.TableAuthority.select);

    const b_401 = try buildTwoTableRelationalBundle(
        arena.allocator(),
        req_client,
        state.storage,
        "customers_tbl",
        "c",
        "purchases_tbl",
        "p",
        "SELECT c.tier, COUNT(*) AS cnt, SUM(p.price) AS total FROM customers_tbl c JOIN purchases_tbl p ON c.id = p.cust_id GROUP BY c.tier ORDER BY c.tier ASC",
        401,
        40101,
        40102,
    );
    const b_402 = try buildTwoTableRelationalBundle(
        arena.allocator(),
        req_client,
        state.storage,
        "customers_tbl",
        "a",
        "customers_tbl",
        "b",
        "SELECT a.id, b.tier FROM customers_tbl a JOIN customers_tbl b ON a.id = b.id ORDER BY a.id ASC",
        402,
        40201,
        40201,
    );
    const b_403 = try buildTwoTableRelationalBundle(
        arena.allocator(),
        req_client,
        state.storage,
        "customers_tbl",
        "c",
        "zero_notes_tbl",
        "z",
        "SELECT c.id, c.tier FROM customers_tbl c LEFT JOIN zero_notes_tbl z ON c.id = z.cust_id ORDER BY c.id ASC",
        403,
        40301,
        40302,
    );

    const sha_401 = try uploadAndEnqueueJob(init.gpa, &arena, req_client, state, 401, 401, 401, 41000, b_401);
    const sha_402 = try uploadAndEnqueueJob(init.gpa, &arena, req_client, state, 402, 402, 402, 42000, b_402);
    const sha_403 = try uploadAndEnqueueJob(init.gpa, &arena, req_client, state, 403, 403, 403, 43000, b_403);

    const job_401 = try awaitTerminalJob(init, &arena, req_client, state.storage, 401);
    try t.expectEqual(.complete, job_401.phase);
    try t.expectEqual(@as(u8, 2), job_401.source_count);
    try t.expectEqual(@as(u8, 2), job_401.unique_pins);

    const job_402 = try awaitTerminalJob(init, &arena, req_client, state.storage, 402);
    try t.expectEqual(.complete, job_402.phase);
    try t.expectEqual(@as(u8, 2), job_402.source_count);
    try t.expectEqual(@as(u8, 1), job_402.unique_pins);
    try t.expect((try Pin.inspect(&arena, req_client, state.storage, 402, 0)) != null);
    try t.expect((try Pin.inspect(&arena, req_client, state.storage, 402, 1)) == null);

    const job_403 = try awaitTerminalJob(init, &arena, req_client, state.storage, 403);
    try t.expectEqual(.complete, job_403.phase);
    try claimAndVerifyReplies(&arena, req_client, state.reply_inbox, 44000, &.{
        .{ .job_id = 401, .correlation = 401, .phase = .complete },
        .{ .job_id = 402, .correlation = 402, .phase = .complete },
        .{ .job_id = 403, .correlation = 403, .phase = .complete },
    });

    var res_401 = try readAllResultRows(init.gpa, req_client, state.storage, 401, 401, sha_401);
    defer res_401.deinit();
    try t.expectEqual(@as(usize, 2), res_401.rows.len);
    try t.expectEqualStrings("gold", res_401.rows[0][0].value.atom.bytes);
    try t.expectEqual(@as(u128, 3), res_401.rows[0][1].value.atom.unsigned);
    try t.expectEqual(@as(i128, 500), res_401.rows[0][2].value.atom.signed);
    try t.expectEqualStrings("silver", res_401.rows[1][0].value.atom.bytes);
    try t.expectEqual(@as(u128, 1), res_401.rows[1][1].value.atom.unsigned);
    try t.expectEqual(@as(i128, 75), res_401.rows[1][2].value.atom.signed);

    var res_402 = try readAllResultRows(init.gpa, req_client, state.storage, 402, 402, sha_402);
    defer res_402.deinit();
    try t.expectEqual(@as(usize, 4), res_402.rows.len);

    var res_403 = try readAllResultRows(init.gpa, req_client, state.storage, 403, 403, sha_403);
    defer res_403.deinit();
    try t.expectEqual(@as(usize, 4), res_403.rows.len);

    // Revoking SELECT on the 0-row noncontributing zero_notes_tbl MUST deny both Result.open and Result.page!
    try revokeGrantId(&admin, zero_grant_id, c.TableAuthority.select);
    const sel_403: r.ResultSelection = .{
        .definition = g.current_definition,
        .control_kv = state.storage.control_kv.object,
        .payload_stream = state.storage.payload_stream.stored.declaration.interpretation.object,
        .audience = req_client.connection.audience,
        .requester = requester_principal,
        .job_id = 403,
        .correlation = 403,
        .bundle_sha256 = sha_403,
    };
    const disc_403 = try sel_403.prepare(authClient(req_client));
    try t.expectError(error.AccessDenied, Result.open(init.gpa, req_client, state.storage, sel_403, disc_403));

    const workspace = try arena.allocator().alloc(u8, f.LogicalArrow.working_bytes);
    const arrow_buf = try arena.allocator().alloc(u8, f.LogicalArrow.segment_bytes);
    var decoded: f.LogicalInspect.Batch = undefined;
    try t.expectError(error.AccessDenied, Result.page(init.gpa, req_client, state.storage, sel_403, disc_403, workspace, arrow_buf, &decoded));

    // Re-granting SELECT on zero_notes_tbl restores Result.open!
    _ = try grantDataObject(&admin, state.bootstrap.catalog, .table, state.bootstrap.catalog.authority.table_domain, 4003, state.bootstrap.role_requester, c.TableAuthority.select);
    var reopened = try Result.open(init.gpa, req_client, state.storage, sel_403, try sel_403.prepare(authClient(req_client)));
    reopened.deinit();

    try emitStdout(init, .{ .scenario_4 = "ok", .self_join_unique_pins = job_402.unique_pins });
}

fn s5Setup(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    var state = state_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const root_key = try c.client.readKey(init.gpa, init.io, state.bootstrap.root_seed_file);
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };
    const owner_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, owner_principal, state.bootstrap.owner_seed_file);
    const req_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, requester_principal, state.bootstrap.requester_seed_file);

    _ = try createTableSql(init, owner_client, 5001, 50010, "CREATE TABLE fault_tbl (id BIGINT PRIMARY KEY, val BIGINT NOT NULL)");
    for (1..21) |i| {
        const sql = try std.fmt.allocPrint(arena.allocator(), "INSERT INTO fault_tbl (id, val) VALUES ({d}, {d})", .{ i, i * 100 });
        try execTableDmlSql(init, owner_client, 50020 + i, sql);
    }
    state.fault_tbl_grant = try grantDataObject(&admin, state.bootstrap.catalog, .table, state.bootstrap.catalog.authority.table_domain, 5001, state.bootstrap.role_requester, c.TableAuthority.select);

    const fault_kv = try createKVWithSpec(init, owner_client, &arena, state.bootstrap.role_owner, 5002, 50060, "fault_kv", r.control_spec);
    var kv_changes: [12]c.storage.KVPartition.Change = undefined;
    for (0..12) |i| {
        const k = try std.fmt.allocPrint(arena.allocator(), "item/{d:0>2}", .{i});
        const v_buf = try arena.allocator().create([8]u8);
        std.mem.writeInt(i64, v_buf, @intCast((i + 1) * 7), .little);
        kv_changes[i] = .{ .put = .{ .key = k, .value = .{ .value = .{ .atom = .{ .bytes = v_buf } } } } };
    }
    try putKVEntries(&arena, owner_client, fault_kv, r.control_spec, 50070, &kv_changes);
    state.fault_kv_grant = try grantDataObject(&admin, state.bootstrap.catalog, .kv, state.bootstrap.catalog.authority.kv_domain, 5002, state.bootstrap.role_requester, c.KVAuthority.inspect | c.KVAuthority.read);

    const b_501 = try buildSingleTableBundle(arena.allocator(), req_client, state.storage, "fault_tbl", "SELECT id, val FROM fault_tbl", 501, 50101);
    _ = try uploadAndEnqueueJob(init.gpa, &arena, req_client, state, 501, 501, 501, 51000, b_501);

    try saveJson(init, state_path, state);
    try emitStdout(init, .{ .s5_setup = true, .job_id = 501 });
}

fn s5MutateTableAndRotateWorker(init: std.process.Init, url: []const u8, state_path: []const u8, stale_seed_out: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    var state = state_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const root_key = try c.client.readKey(init.gpa, init.io, state.bootstrap.root_seed_file);
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };
    const owner_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, owner_principal, state.bootstrap.owner_seed_file);

    // Mutate fault_tbl AFTER the dropped .pin reply to prove recovery binds the original 20-row cut!
    for (100..106) |i| {
        const sql = try std.fmt.allocPrint(arena.allocator(), "INSERT INTO fault_tbl (id, val) VALUES ({d}, {d})", .{ i, i * 100 });
        try execTableDmlSql(init, owner_client, 52000 + i, sql);
    }
    try execTableDmlSql(init, owner_client, 52020, "DELETE FROM fault_tbl WHERE id = 1");

    // Preserve old worker key in stale_seed_out, rotate worker Ed25519 credential,
    // and bump worker_pid generation!
    const old_worker_key = try c.client.readKey(init.gpa, init.io, state.bootstrap.worker_seed_file);
    try writeSeedFile(init, stale_seed_out, old_worker_key);
    const old_worker_id = (try wire.query(.{
        .realm = realm_id,
        .principal = worker_principal,
        .kind = .{ .authorization = .{ .kind = .identity } },
    }, old_worker_key)).body.authorization.body.identity;
    const new_worker_key = try seedKey(61);
    _ = try admin.change(.{ .rotate_credential = .{
        .principal = worker_principal,
        .expected_epoch = old_worker_id.credential_epoch,
        .public_key = new_worker_key.public_key.toBytes(),
    } });
    try writeSeedFile(init, state.bootstrap.worker_seed_file, new_worker_key);
    const new_worker_id = (try wire.query(.{
        .realm = realm_id,
        .principal = worker_principal,
        .kind = .{ .authorization = .{ .kind = .identity } },
    }, new_worker_key)).body.authorization.body.identity;
    try t.expect(new_worker_id.credential_epoch > old_worker_id.credential_epoch);
    state.worker_epoch = new_worker_id.credential_epoch;

    _ = try admin.submit(.{ .own = .{
        .pid = state.worker_pid,
        .expected_generation = state.worker_generation,
        .worker = worker_principal,
    } });
    state.worker_generation += 1;

    try saveJson(init, state_path, state);
    try emitStdout(init, .{ .worker_generation = state.worker_generation, .worker_epoch = state.worker_epoch });
}

fn bumpWorkerGeneration(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    var state = state_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const root_key = try c.client.readKey(init.gpa, init.io, state.bootstrap.root_seed_file);
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };

    _ = try admin.submit(.{ .own = .{
        .pid = state.worker_pid,
        .expected_generation = state.worker_generation,
        .worker = worker_principal,
    } });
    state.worker_generation += 1;
    try saveJson(init, state_path, state);
    try emitStdout(init, .{ .worker_generation = state.worker_generation });
}

fn s5AssertPinState(
    init: std.process.Init,
    url: []const u8,
    state_path: []const u8,
    job_arg: []const u8,
    expected_pin_phase: []const u8,
    expected_job_phase: []const u8,
    expect_remote_arg: []const u8,
) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    const state = state_parsed.value;
    const job_id = try std.fmt.parseInt(u64, job_arg, 10);
    const expect_remote = std.mem.eql(u8, expect_remote_arg, "true");

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const req_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, requester_principal, state.bootstrap.requester_seed_file);

    const job_snap = (try Capture.inspectJob(&arena, req_client, state.storage, job_id)).?;
    try t.expectEqualStrings(expected_job_phase, @tagName(job_snap.record.phase));
    const pin_snap = (try Pin.inspect(&arena, req_client, state.storage, job_id, 0)).?;
    try t.expectEqualStrings(expected_pin_phase, @tagName(pin_snap.record.phase));
    const grant = try pin_snap.record.decodeDelegation(arena.allocator());

    if (std.mem.eql(u8, expect_remote_arg, "denied")) {
        switch (pin_snap.record.kind) {
            .table => try t.expectError(error.AccessDenied, req_client.call(.{ .pin_status = .{
                .object = grant.binding.interpretation.object,
                .owner = grant.binding.owner,
            } })),
            .kv => try t.expectError(error.AccessDenied, KV.apply(&arena, req_client, .{ .pin_status = .{
                .object = grant.binding.interpretation.object,
                .owner = grant.binding.owner,
            } })),
        }
        try emitStdout(init, .{
            .job_id = job_id,
            .job_phase = @tagName(job_snap.record.phase),
            .pin_phase = @tagName(pin_snap.record.phase),
            .remote_pinned = "denied",
            .basis_rows = if (pin_snap.record.basis) |b| b.row_count else @as(u64, 0),
        });
        return;
    }

    const remote_pinned = switch (pin_snap.record.kind) {
        .table => blk: {
            const resp = try req_client.call(.{ .pin_status = .{
                .object = grant.binding.interpretation.object,
                .owner = grant.binding.owner,
            } });
            defer resp.deinit();
            const ps = resp.value.result.pin_state;
            break :blk ps.handle != null and !ps.released;
        },
        .kv => blk: {
            const resp = try KV.apply(&arena, req_client, .{ .pin_status = .{
                .object = grant.binding.interpretation.object,
                .owner = grant.binding.owner,
            } });
            const ps = resp.pin_status;
            break :blk ps.handle != null and !ps.released;
        },
    };
    try t.expectEqual(expect_remote, remote_pinned);
    try emitStdout(init, .{
        .job_id = job_id,
        .job_phase = @tagName(job_snap.record.phase),
        .pin_phase = @tagName(pin_snap.record.phase),
        .remote_pinned = remote_pinned,
        .basis_rows = if (pin_snap.record.basis) |b| b.row_count else @as(u64, 0),
    });
}

fn s5VerifyTableResultAndEnqueueKV(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    const state = state_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const req_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, requester_principal, state.bootstrap.requester_seed_file);

    const job_501 = (try Capture.inspectJob(&arena, req_client, state.storage, 501)).?.record;
    try t.expectEqual(.complete, job_501.phase);
    try t.expect(job_501.reply_sent);
    _ = try claimAndVerifyReply(&arena, req_client, state.reply_inbox, 53000, 501, 501, .complete);

    var res_501 = try readAllResultRows(init.gpa, req_client, state.storage, 501, 501, job_501.bundle_sha256);
    defer res_501.deinit();
    try t.expectEqual(@as(usize, 20), res_501.rows.len);
    for (res_501.rows, 1..) |row, expected_id| {
        try t.expectEqual(@as(i128, @intCast(expected_id)), row[0].value.atom.signed);
        try t.expectEqual(@as(i128, @intCast(expected_id * 100)), row[1].value.atom.signed);
    }

    const b_502 = try buildSingleKVBundle(
        arena.allocator(),
        &arena,
        req_client,
        state.storage,
        "fault_kv",
        "item/",
        .{ .decoded = .{ .key = .{ .type = .utf8 }, .value = .{ .type = .int64 } } },
        "SELECT key, value FROM fault_kv",
        502,
        50201,
    );
    _ = try uploadAndEnqueueJob(init.gpa, &arena, req_client, state, 502, 502, 502, 54000, b_502);
    try emitStdout(init, .{ .verified_501_rows = res_501.rows.len, .enqueued_502 = true });
}

fn s5MutateKV(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    const state = state_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const owner_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, owner_principal, state.bootstrap.owner_seed_file);
    const kv_obs = (try KV.apply(&arena, owner_client, .{ .observe = obj(owner_client, 5002) })).definition;
    var v_over: [8]u8 = undefined;
    std.mem.writeInt(i64, &v_over, 99999, .little);
    try putKVEntries(&arena, owner_client, kv_obs.interpretation.interpretation, r.control_spec, 54500, &.{
        .{ .put = .{ .key = "item/00", .value = .{ .value = .{ .atom = .{ .bytes = &v_over } } } } },
        .{ .put = .{ .key = "item/99", .value = .{ .value = .{ .atom = .{ .bytes = &v_over } } } } },
    });
    try emitStdout(init, .{ .mutated_kv = true });
}

fn s5RevokeKVRead(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    const state = state_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const root_key = try c.client.readKey(init.gpa, init.io, state.bootstrap.root_seed_file);
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };
    try revokeGrantId(&admin, state.fault_kv_grant, c.KVAuthority.read);
    try emitStdout(init, .{ .revoked_kv_read = true });
}

fn s5RestoreKVRotateRequesterAndVerify(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    var state = state_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const root_key = try c.client.readKey(init.gpa, init.io, state.bootstrap.root_seed_file);
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };
    const req_client_old = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, requester_principal, state.bootstrap.requester_seed_file);

    const job_502 = (try Capture.inspectJob(&arena, req_client_old, state.storage, 502)).?.record;
    try t.expectEqual(.complete, job_502.phase);
    // ActiveHead must be empty so worker does not spin on .closing pin!
    const head = try Capture.inspectActiveHead(&arena, req_client_old, state.storage);
    try t.expectEqual(@as(u64, 0), head.head.count);
    _ = try claimAndVerifyReply(&arena, req_client_old, state.reply_inbox, 55000, 502, 502, .complete);

    // While KVAuthority.read is revoked, Result.open MUST fail with AccessDenied!
    const sel_502: r.ResultSelection = .{
        .definition = g.current_definition,
        .control_kv = state.storage.control_kv.object,
        .payload_stream = state.storage.payload_stream.stored.declaration.interpretation.object,
        .audience = req_client_old.connection.audience,
        .requester = requester_principal,
        .job_id = 502,
        .correlation = 502,
        .bundle_sha256 = job_502.bundle_sha256,
    };
    try t.expectError(error.AccessDenied, Result.open(init.gpa, req_client_old, state.storage, sel_502, try sel_502.prepare(authClient(req_client_old))));

    // Restore KVAuthority.read AND rotate requester_principal's Ed25519 key!
    state.fault_kv_grant = try grantDataObject(&admin, state.bootstrap.catalog, .kv, state.bootstrap.catalog.authority.kv_domain, 5002, state.bootstrap.role_requester, c.KVAuthority.inspect | c.KVAuthority.read);
    const old_req_id = (try wire.query(.{
        .realm = realm_id,
        .principal = requester_principal,
        .kind = .{ .authorization = .{ .kind = .identity } },
    }, req_client_old.key)).body.authorization.body.identity;
    const new_req_key = try seedKey(71);
    _ = try admin.change(.{ .rotate_credential = .{
        .principal = requester_principal,
        .expected_epoch = old_req_id.credential_epoch,
        .public_key = new_req_key.public_key.toBytes(),
    } });
    try writeSeedFile(init, state.bootstrap.requester_seed_file, new_req_key);
    const new_req_id = (try wire.query(.{
        .realm = realm_id,
        .principal = requester_principal,
        .kind = .{ .authorization = .{ .kind = .identity } },
    }, new_req_key)).body.authorization.body.identity;
    try t.expect(new_req_id.credential_epoch > old_req_id.credential_epoch);
    state.requester_epoch = new_req_id.credential_epoch;

    const req_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, requester_principal, state.bootstrap.requester_seed_file);

    // Completed result remains readable with a fresh ResultDisclosure signed by the rotated requester key!
    var res_502 = try readAllResultRows(init.gpa, req_client, state.storage, 502, 502, job_502.bundle_sha256);
    defer res_502.deinit();
    try t.expectEqual(@as(u64, 2), res_502.segments);
    try t.expectEqual(@as(usize, 12), res_502.rows.len);
    for (res_502.rows, 0..) |row, i| {
        try t.expectEqual(@as(i128, @intCast((i + 1) * 7)), row[1].value.atom.signed);
    }

    // Enqueue retry_cleanup: because requester's original delegation had epoch 1, pin will remain .closing until Closure!
    _ = try Command.enqueue(&arena, req_client, state.work_queue, 55020, .{
        .definition = g.current_definition,
        .job_id = 502,
        .action = .{ .retry_cleanup = .{ .requester = requester_principal } },
    });

    try saveJson(init, state_path, state);
    try emitStdout(init, .{ .rotated_requester_epoch = state.requester_epoch, .rows_502 = res_502.rows.len });
}

fn s5EnqueueClosure(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    const state = state_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const req_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, requester_principal, state.bootstrap.requester_seed_file);

    const pin_snap = (try Pin.inspect(&arena, req_client, state.storage, 502, 0)).?;
    try t.expectEqual(.closing, pin_snap.record.phase);
    const orig_grant = try pin_snap.record.decodeDelegation(arena.allocator());
    const closure = try c.DirectReadDelegation.Closure.prepare(req_client, orig_grant);
    const raw_closure = try closure.encode();

    _ = try Command.enqueue(&arena, req_client, state.work_queue, 55040, .{
        .definition = g.current_definition,
        .job_id = 502,
        .action = .{ .authorize_cleanup = .{
            .requester = requester_principal,
            .source_ordinal = 0,
            .closure = try w.Binary.encode(arena.allocator(), &raw_closure),
        } },
    });
    try emitStdout(init, .{ .enqueued_closure = true, .closure_epoch = closure.credential_epoch });
}

fn enqueueRetryCleanup(init: std.process.Init, url: []const u8, state_path: []const u8, job_arg: []const u8, op_arg: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    const state = state_parsed.value;
    const job_id = try std.fmt.parseInt(u64, job_arg, 10);
    const op_id = try std.fmt.parseInt(u64, op_arg, 10);

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const req_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, requester_principal, state.bootstrap.requester_seed_file);

    _ = try Command.enqueue(&arena, req_client, state.work_queue, op_id, .{
        .definition = g.current_definition,
        .job_id = job_id,
        .action = .{ .retry_cleanup = .{ .requester = requester_principal } },
    });
    try emitStdout(init, .{ .enqueued_retry_cleanup = job_id });
}

fn s6EnqueueCancelTarget(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    const state = state_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const req_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, requester_principal, state.bootstrap.requester_seed_file);

    const b_601 = try buildSingleTableBundle(arena.allocator(), req_client, state.storage, "fault_tbl", "SELECT id, val FROM fault_tbl", 601, 60101);
    _ = try uploadAndEnqueueJob(init.gpa, &arena, req_client, state, 601, 601, 601, 61000, b_601);
    try emitStdout(init, .{ .enqueued_601 = true });
}

fn s6EnqueueCancel(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    const state = state_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const req_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, requester_principal, state.bootstrap.requester_seed_file);

    const job = (try Capture.inspectJob(&arena, req_client, state.storage, 601)).?.record;
    try t.expectEqual(.capturing, job.phase);
    const ckpt = (try Capture.inspectCheckpoint(&arena, req_client, state.storage, 601)).?.record;
    try t.expectEqual(@as(u64, 1), ckpt.segments);

    _ = try Command.enqueue(&arena, req_client, state.work_queue, 61980, .{
        .definition = g.current_definition,
        .job_id = 601,
        .action = .{ .cancel = .{ .requester = requester_principal } },
    });
    try emitStdout(init, .{ .enqueued_cancel = true, .segments_before_cancel = ckpt.segments });
}

fn s6VerifyCancelledAndPrepareRevocation(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    var state = state_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const root_key = try c.client.readKey(init.gpa, init.io, state.bootstrap.root_seed_file);
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };
    const owner_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, owner_principal, state.bootstrap.owner_seed_file);
    const req_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, requester_principal, state.bootstrap.requester_seed_file);

    const job_601 = (try Capture.inspectJob(&arena, req_client, state.storage, 601)).?.record;
    try t.expectEqual(.cancelled, job_601.phase);
    try t.expect(job_601.reply_sent);
    const pin_601 = (try Pin.inspect(&arena, req_client, state.storage, 601, 0)).?;
    try t.expectEqual(.closed, pin_601.record.phase);
    const grant_601 = try pin_601.record.decodeDelegation(arena.allocator());
    const remote = try req_client.call(.{ .pin_status = .{ .object = grant_601.binding.interpretation.object, .owner = grant_601.binding.owner } });
    defer remote.deinit();
    try t.expect(remote.value.result.pin_state.released);
    try t.expectEqual(@as(u64, 0), (try Capture.inspectActiveHead(&arena, req_client, state.storage)).head.count);
    _ = try claimAndVerifyReply(&arena, req_client, state.reply_inbox, 62000, 601, 601, .cancelled);

    // Cancelled job never fabricates a completed manifest!
    try t.expectError(error.ResultUnavailable, Result.readManifest(&arena, req_client, state.storage, 601));

    // Create rev_tbl (20 rows) for post-buffer revocation proofs across empty (LIMIT 0), mid-stream, and terminal pages!
    _ = try createTableSql(init, owner_client, 6001, 63000, "CREATE TABLE rev_tbl (id BIGINT PRIMARY KEY, val BIGINT NOT NULL)");
    for (1..21) |i| {
        const sql = try std.fmt.allocPrint(arena.allocator(), "INSERT INTO rev_tbl (id, val) VALUES ({d}, {d})", .{ i, i * 3 });
        try execTableDmlSql(init, owner_client, 63010 + i, sql);
    }
    state.rev_tbl_grant = try grantDataObject(&admin, state.bootstrap.catalog, .table, state.bootstrap.catalog.authority.table_domain, 6001, state.bootstrap.role_requester, c.TableAuthority.select);

    const b_602 = try buildSingleTableBundle(arena.allocator(), req_client, state.storage, "rev_tbl", "SELECT id, val FROM rev_tbl LIMIT 0", 602, 60201);
    const b_603 = try buildSingleTableBundle(arena.allocator(), req_client, state.storage, "rev_tbl", "SELECT id, val FROM rev_tbl", 603, 60301);
    _ = try uploadAndEnqueueJob(init.gpa, &arena, req_client, state, 602, 602, 602, 64000, b_602);
    _ = try uploadAndEnqueueJob(init.gpa, &arena, req_client, state, 603, 603, 603, 65000, b_603);

    try saveJson(init, state_path, state);
    try emitStdout(init, .{ .verified_cancelled_601 = true, .enqueued_602_603 = true });
}

const RevokeHookCtx = struct {
    admin: *RootAdmin,
    grant_id: u64,
    privileges: u64,

    fn afterBuffer(raw: *anyopaque) anyerror!void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        try revokeGrantId(self.admin, self.grant_id, self.privileges);
    }
};

fn s6VerifyPostBufferRevocationAndEnqueueRetire(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    var state = state_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const root_key = try c.client.readKey(init.gpa, init.io, state.bootstrap.root_seed_file);
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };
    const req_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, requester_principal, state.bootstrap.requester_seed_file);

    const job_602 = (try Capture.inspectJob(&arena, req_client, state.storage, 602)).?.record;
    const job_603 = (try Capture.inspectJob(&arena, req_client, state.storage, 603)).?.record;
    try t.expectEqual(.complete, job_602.phase);
    try t.expectEqual(.complete, job_603.phase);
    try claimAndVerifyReplies(&arena, req_client, state.reply_inbox, 66000, &.{
        .{ .job_id = 602, .correlation = 602, .phase = .complete },
        .{ .job_id = 603, .correlation = 603, .phase = .complete },
    });

    const workspace = try arena.allocator().alloc(u8, f.LogicalArrow.working_bytes);
    const arrow_buf = try arena.allocator().alloc(u8, f.LogicalArrow.segment_bytes);

    // 1. Metadata Result.openWithHook post-buffer revocation -> AccessDenied!
    const sel_603_0: r.ResultSelection = .{
        .definition = g.current_definition,
        .control_kv = state.storage.control_kv.object,
        .payload_stream = state.storage.payload_stream.stored.declaration.interpretation.object,
        .audience = req_client.connection.audience,
        .requester = requester_principal,
        .job_id = 603,
        .correlation = 603,
        .bundle_sha256 = job_603.bundle_sha256,
    };
    var hook_ctx: RevokeHookCtx = .{ .admin = &admin, .grant_id = state.rev_tbl_grant, .privileges = c.TableAuthority.select };
    try t.expectError(
        error.AccessDenied,
        Result.openWithHook(init.gpa, req_client, state.storage, sel_603_0, try sel_603_0.prepare(authClient(req_client)), .{
            .context = &hook_ctx,
            .after_buffer = RevokeHookCtx.afterBuffer,
        }),
    );
    state.rev_tbl_grant = try grantDataObject(&admin, state.bootstrap.catalog, .table, state.bootstrap.catalog.authority.table_domain, 6001, state.bootstrap.role_requester, c.TableAuthority.select);

    // 2. Empty LIMIT 0 Result.pageWithHook post-buffer revocation -> AccessDenied + zeroed Arrow slice!
    const sel_602: r.ResultSelection = .{
        .definition = g.current_definition,
        .control_kv = state.storage.control_kv.object,
        .payload_stream = state.storage.payload_stream.stored.declaration.interpretation.object,
        .audience = req_client.connection.audience,
        .requester = requester_principal,
        .job_id = 602,
        .correlation = 602,
        .bundle_sha256 = job_602.bundle_sha256,
    };
    @memset(arrow_buf, 0xAA);
    const seg_602 = try Result.readSegment(&arena, req_client, state.storage, 602, 0);
    hook_ctx.grant_id = state.rev_tbl_grant;
    var decoded: f.LogicalInspect.Batch = undefined;
    try t.expectError(
        error.AccessDenied,
        Result.pageWithHook(init.gpa, req_client, state.storage, sel_602, try sel_602.prepare(authClient(req_client)), workspace, arrow_buf, &decoded, .{
            .context = &hook_ctx,
            .after_buffer = RevokeHookCtx.afterBuffer,
        }),
    );
    try t.expect(std.mem.allEqual(u8, arrow_buf[0..seg_602.bytes], 0));
    state.rev_tbl_grant = try grantDataObject(&admin, state.bootstrap.catalog, .table, state.bootstrap.catalog.authority.table_domain, 6001, state.bootstrap.role_requester, c.TableAuthority.select);

    // 3. Mid-stream row page (segment 0, next != null) Result.pageWithHook post-buffer revocation -> AccessDenied + zeroed Arrow slice!
    @memset(arrow_buf, 0xBB);
    const seg_603_0 = try Result.readSegment(&arena, req_client, state.storage, 603, 0);
    hook_ctx.grant_id = state.rev_tbl_grant;
    try t.expectError(
        error.AccessDenied,
        Result.pageWithHook(init.gpa, req_client, state.storage, sel_603_0, try sel_603_0.prepare(authClient(req_client)), workspace, arrow_buf, &decoded, .{
            .context = &hook_ctx,
            .after_buffer = RevokeHookCtx.afterBuffer,
        }),
    );
    try t.expect(std.mem.allEqual(u8, arrow_buf[0..seg_603_0.bytes], 0));
    state.rev_tbl_grant = try grantDataObject(&admin, state.bootstrap.catalog, .table, state.bootstrap.catalog.authority.table_domain, 6001, state.bootstrap.role_requester, c.TableAuthority.select);

    // 4. Advance cleanly through segments 0 and 1, then revoke post-buffer on terminal segment 2 (`next == null`)!
    var cur_sel = sel_603_0;
    for (0..2) |_| {
        var batch: f.LogicalInspect.Batch = undefined;
        var pg = try Result.page(init.gpa, req_client, state.storage, cur_sel, try cur_sel.prepare(authClient(req_client)), workspace, arrow_buf, &batch);
        defer pg.deinit();
        defer batch.deinit();
        try t.expect(pg.next != null);
        cur_sel.cursor = pg.next;
    }
    @memset(arrow_buf, 0xCC);
    const seg_603_2 = try Result.readSegment(&arena, req_client, state.storage, 603, 2);
    hook_ctx.grant_id = state.rev_tbl_grant;
    try t.expectError(
        error.AccessDenied,
        Result.pageWithHook(init.gpa, req_client, state.storage, cur_sel, try cur_sel.prepare(authClient(req_client)), workspace, arrow_buf, &decoded, .{
            .context = &hook_ctx,
            .after_buffer = RevokeHookCtx.afterBuffer,
        }),
    );
    try t.expect(std.mem.allEqual(u8, arrow_buf[0..seg_603_2.bytes], 0));
    state.rev_tbl_grant = try grantDataObject(&admin, state.bootstrap.catalog, .table, state.bootstrap.catalog.authority.table_domain, 6001, state.bootstrap.role_requester, c.TableAuthority.select);

    // Prove both Job 603's worker-owned SegmentRecord.read StreamRead pin AND
    // Upload 603's requester-owned PartDescriptor.read StreamRead pin are live
    // on StreamPartition before retirement!
    const stream_target = try state.storage.streamTarget();
    const worker_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, worker_principal, state.bootstrap.worker_seed_file);
    try t.expect((try Stream.apply(&arena, worker_client, .{ .cursor = .{
        .target = stream_target,
        .read = seg_603_2.read.handle(),
    } })) == .cursor);

    const p603_key = r.uploadPartKey(requester_principal, 603, 0);
    const p603_raw = (try KV.apply(&arena, req_client, .{ .get = .{
        .object = state.storage.control_kv.object,
        .key = &p603_key,
    } })).value.value.?.value.atom.bytes;
    const p603_desc = (try p.Json.parseFromSlice(r.PartDescriptor, arena.allocator(), p603_raw)).value;
    try t.expect((try Stream.apply(&arena, req_client, .{ .cursor = .{
        .target = stream_target,
        .read = p603_desc.read.handle(),
    } })) == .cursor);

    // Enqueue retire commands for all Session B jobs (501, 502, 601, 602, 603)!
    for ([_]u64{ 501, 502, 601, 602, 603 }, 0..) |jid, idx| {
        _ = try Command.enqueue(&arena, req_client, state.work_queue, 67100 + idx, .{
            .definition = g.current_definition,
            .job_id = jid,
            .action = .{ .retire = .{ .requester = requester_principal } },
        });
    }

    try saveJson(init, state_path, state);
    try emitStdout(init, .{
        .post_buffer_revocations_verified = 4,
        .live_pins_verified = true,
    });
}

fn s6DrainUploadsAndVerifyStreamGC(init: std.process.Init, url: []const u8, state_path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const state_parsed = try loadJson(SessionState, init, state_path);
    defer state_parsed.deinit();
    const state = state_parsed.value;

    var wire = c.client.Client.init(init.gpa, init.io, url);
    defer wire.deinit();
    wire.timeout_ms = 15000;
    const root_key = try c.client.readKey(init.gpa, init.io, state.bootstrap.root_seed_file);
    var admin: RootAdmin = .{ .client = &wire, .root_key = root_key };
    const owner_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, owner_principal, state.bootstrap.owner_seed_file);
    const req_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, requester_principal, state.bootstrap.requester_seed_file);
    const worker_client = try makeClientFromSeed(init, &wire, state.bootstrap.catalog, worker_principal, state.bootstrap.worker_seed_file);

    // Verify Job 603's drained segment StreamRead handle is released on StreamPartition (`QueryExpired` / `Conflict`)!
    const stream_target = try state.storage.streamTarget();
    const seg_603_2 = try Result.readSegment(&arena, req_client, state.storage, 603, 2);
    try t.expectError(error.Conflict, Stream.apply(&arena, worker_client, .{ .cursor = .{
        .target = stream_target,
        .read = seg_603_2.read.handle(),
    } }));

    for ([_]u64{ 501, 502, 601, 602, 603 }, 0..) |id, idx| {
        const job = (try Capture.inspectJob(&arena, req_client, state.storage, id)).?.record;
        try t.expectEqual(.retired, job.phase);

        // Retired jobs immediately reject result disclosure!
        const sel: r.ResultSelection = .{
            .definition = g.current_definition,
            .control_kv = state.storage.control_kv.object,
            .payload_stream = state.storage.payload_stream.stored.declaration.interpretation.object,
            .audience = req_client.connection.audience,
            .requester = requester_principal,
            .job_id = id,
            .correlation = id,
            .bundle_sha256 = job.bundle_sha256,
        };
        try t.expectError(error.ResultUnavailable, Result.open(init.gpa, req_client, state.storage, sel, try sel.prepare(authClient(req_client))));

        // Retire & drain every upload's StreamRead pins!
        _ = try Upload.retire(&arena, req_client, state.storage, 68000 + idx * 10, requester_principal, id);
        for (0..8) |step_i| {
            if (try Upload.drainRetired(&arena, req_client, state.storage, 68001 + idx * 10 + step_i, requester_principal, id)) break;
        } else return error.UploadDrainIncomplete;
        const retired_up = (try Upload.inspect(&arena, req_client, state.storage, requester_principal, id)).?.record;
        try t.expectEqual(.retired, retired_up.phase);
        try t.expectEqual(retired_up.parts, retired_up.cleaned_parts);

        // Permanent upload and job tombstones forbid reusing retired IDs!
        try t.expectError(error.QueryNamespaceInUse, Upload.begin(&arena, req_client, state.storage, 68500 + idx, requester_principal, id, 16, @splat(1)));
        try t.expectError(error.QueryNamespaceInUse, Capture.submit(init.gpa, req_client, state.storage, 68600 + idx, id, requester_principal, id, null, r.adapter_memory_bytes));
    }

    // Verify Job 603's cleaned_segments count and Upload 603's drained part StreamRead handle release on StreamPartition!
    const retired_603 = (try Capture.inspectJob(&arena, req_client, state.storage, 603)).?.record;
    try t.expectEqual(@as(u64, 3), retired_603.cleaned_segments);
    const p603_key = r.uploadPartKey(requester_principal, 603, 0);
    const p603_raw = (try KV.apply(&arena, req_client, .{ .get = .{
        .object = state.storage.control_kv.object,
        .key = &p603_key,
    } })).value.value.?.value.atom.bytes;
    const p603_desc = (try p.Json.parseFromSlice(r.PartDescriptor, arena.allocator(), p603_raw)).value;
    try t.expectError(error.Conflict, Stream.apply(&arena, req_client, .{ .cursor = .{
        .target = stream_target,
        .read = p603_desc.read.handle(),
    } }));

    // Dedicated finite-age Stream validation and per-handle StreamRead pin release proof:
    // Storage.validate() rejects finite max_age_ms on payload_stream so cross-principal
    // StreamRead openings between requester and worker never race age reclamation, and
    // releasing pin_0 immediately invalidates pin_0 while active pin_1 keeps reading
    // its exact payload until pin_1 is explicitly released.
    const gc_stream_def = try provisionLog(init, owner_client, &arena, state.bootstrap.role_owner, 590000, 590001, "tx_query_gc_probe_stream", .stream, r.streamSchema(590000), 800, 0);
    var invalid_storage = state.storage;
    invalid_storage.payload_stream = gc_stream_def;
    try t.expectError(error.UnsupportedQueryStorage, invalid_storage.validate());
    _ = try grantDataObject(&admin, state.bootstrap.catalog, .stream, state.bootstrap.catalog.authority.stream_domain, 590000, state.bootstrap.role_requester, c.LogAuthority.all_privileges);
    const gc_target: p.StreamQueue.Partition = .{
        .definition = g.current_definition,
        .interpretation = gc_stream_def.stored.declaration.interpretation,
        .partition = 0,
    };
    const batch_buf = try arena.allocator().alloc(u8, 64 * 1024);
    for ([_][]const u8{ "retired-payload", "pinned-payload" }, 0..) |body_txt, i| {
        const cells = [_]f.Types.Values.Cell{
            .{ .value = .{ .atom = .{ .bytes = "gc-meta" } } },
            .{ .value = .{ .atom = .{ .bytes = body_txt } } },
        };
        const batch = try r.storage.LogBatch.encode(r.streamSchema(590000), op(req_client, 69010 + i), .stream, &.{.{ .cells = &cells, .visible_ms = 0 }}, batch_buf);
        _ = try Stream.apply(&arena, req_client, .{ .mutate = .{
            .work = .{ .append = .{
                .target = gc_target,
                .operation = op(req_client, 69010 + i),
                .kind = .stream,
                .producer = null,
                .rows = 1,
                .payload = r.storage.LogBatch.content(batch),
            } },
            .payload = batch,
        } });
    }
    const pin_0 = (try Stream.apply(&arena, req_client, .{ .mutate = .{ .work = .{ .consume = .{
        .target = gc_target,
        .operation = op(req_client, 69020),
        .group = null,
        .from = 0,
        .until = 1,
        .timestamp = null,
    } } } })).operation.?.consume;
    const pin_1 = (try Stream.apply(&arena, req_client, .{ .mutate = .{ .work = .{ .consume = .{
        .target = gc_target,
        .operation = op(req_client, 69021),
        .group = null,
        .from = 1,
        .until = 2,
        .timestamp = null,
    } } } })).operation.?.consume;
    _ = try Stream.apply(&arena, req_client, .{ .mutate = .{ .work = .{ .release = .{
        .target = gc_target,
        .operation = op(req_client, 69022),
        .read = pin_0.handle(),
    } } } });

    // Released pin_0 rejects immediately while active pin_1 still reads "pinned-payload" until explicitly released!
    try t.expectError(error.Conflict, Stream.apply(&arena, req_client, .{ .cursor = .{ .target = gc_target, .read = pin_0.handle() } }));
    const pin_1_cur = (try Stream.apply(&arena, req_client, .{ .cursor = .{ .target = gc_target, .read = pin_1.handle() } })).cursor;
    const pin_1_pg = (try Stream.apply(&arena, req_client, .{ .page = .{
        .cursor = pin_1_cur,
        .limits = .{ .rows = 1, .encoded_bytes = 64 * 1024, .scanned_rows = 1 },
    } })).page;
    try t.expectEqualStrings("pinned-payload", pin_1_pg.rows[0].value.cells[1].value.atom.bytes);
    _ = try Stream.apply(&arena, req_client, .{ .mutate = .{ .work = .{ .release = .{
        .target = gc_target,
        .operation = op(req_client, 69026),
        .read = pin_1.handle(),
    } } } });
    try t.expectError(error.Conflict, Stream.apply(&arena, req_client, .{ .cursor = .{ .target = gc_target, .read = pin_1.handle() } }));

    const payload_cut = (try Stream.apply(&arena, req_client, .{ .observe = stream_target })).cut;
    try emitStdout(init, .{
        .retired_jobs = 5,
        .retired_uploads = 5,
        .stream_cut_next_lsn = payload_cut.accepted.next_lsn,
    });
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) return error.InvalidArguments;
    const sub = args[1];

    if (std.mem.eql(u8, sub, "bootstrap-authority")) {
        if (args.len != 10) return error.InvalidArguments;
        return bootstrapAuthority(init, args[2], args[3], args[4], args[5], args[6], args[7], args[8], args[9]);
    }
    if (std.mem.eql(u8, sub, "provision-session")) {
        if (args.len != 6) return error.InvalidArguments;
        return provisionSession(init, args[2], args[3], args[4], args[5]);
    }
    if (std.mem.eql(u8, sub, "scenario-1")) {
        if (args.len != 4) return error.InvalidArguments;
        return runScenario1(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "scenario-2")) {
        if (args.len != 4) return error.InvalidArguments;
        return runScenario2(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "scenario-3")) {
        if (args.len != 4) return error.InvalidArguments;
        return runScenario3(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "scenario-4")) {
        if (args.len != 4) return error.InvalidArguments;
        return runScenario4(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "s5-setup")) {
        if (args.len != 4) return error.InvalidArguments;
        return s5Setup(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "s5-mutate-table-and-rotate-worker")) {
        if (args.len != 5) return error.InvalidArguments;
        return s5MutateTableAndRotateWorker(init, args[2], args[3], args[4]);
    }
    if (std.mem.eql(u8, sub, "bump-worker-generation")) {
        if (args.len != 4) return error.InvalidArguments;
        return bumpWorkerGeneration(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "s5-assert-pin-state")) {
        if (args.len != 8) return error.InvalidArguments;
        return s5AssertPinState(init, args[2], args[3], args[4], args[5], args[6], args[7]);
    }
    if (std.mem.eql(u8, sub, "s5-verify-table-result-and-enqueue-kv")) {
        if (args.len != 4) return error.InvalidArguments;
        return s5VerifyTableResultAndEnqueueKV(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "s5-mutate-kv")) {
        if (args.len != 4) return error.InvalidArguments;
        return s5MutateKV(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "s5-revoke-kv-read")) {
        if (args.len != 4) return error.InvalidArguments;
        return s5RevokeKVRead(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "s5-restore-kv-rotate-requester-and-verify")) {
        if (args.len != 4) return error.InvalidArguments;
        return s5RestoreKVRotateRequesterAndVerify(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "s5-enqueue-closure")) {
        if (args.len != 4) return error.InvalidArguments;
        return s5EnqueueClosure(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "enqueue-retry-cleanup")) {
        if (args.len != 6) return error.InvalidArguments;
        return enqueueRetryCleanup(init, args[2], args[3], args[4], args[5]);
    }
    if (std.mem.eql(u8, sub, "s6-enqueue-cancel-target")) {
        if (args.len != 4) return error.InvalidArguments;
        return s6EnqueueCancelTarget(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "s6-enqueue-cancel")) {
        if (args.len != 4) return error.InvalidArguments;
        return s6EnqueueCancel(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "s6-verify-cancelled-and-prepare-revocation")) {
        if (args.len != 4) return error.InvalidArguments;
        return s6VerifyCancelledAndPrepareRevocation(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "s6-verify-post-buffer-revocation-and-enqueue-retire")) {
        if (args.len != 4) return error.InvalidArguments;
        return s6VerifyPostBufferRevocationAndEnqueueRetire(init, args[2], args[3]);
    }
    if (std.mem.eql(u8, sub, "s6-drain-uploads-and-verify-stream-gc")) {
        if (args.len != 4) return error.InvalidArguments;
        return s6DrainUploadsAndVerifyStreamGC(init, args[2], args[3]);
    }
    return error.UnknownSubcommand;
}
