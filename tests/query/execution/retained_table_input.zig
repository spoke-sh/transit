//! Separate signed workers re-open the original Table input through the direct database.
const std = @import("std");
const q = @import("transit_query");
const c = q.catalog;
const p = q.protocol;
const w = c.DirectTableProtocol;
const Input = q.direct.RetainedTableInput;
const Select = q.direct.RetainedTableSelect;
const Upload = q.direct.RetainedSelectUpload;
const Result = q.direct.RetainedTableResult;
const f = q.fuze;
const padded_sql = blk: {
    const statement = "SELECT * FROM samples";
    var sql: [2 * Upload.page_bytes + statement.len]u8 = @splat(' ');
    @memcpy(sql[2 * Upload.page_bytes ..], statement);
    break :blk sql;
};
const request: Select.Request = .{ .name = "samples", .sql = &padded_sql, .limits = .{ .requests = 200, .rows = 100, .result_bytes = 65536 } };
const KV = c.DirectKVClient;
const d = p.DataLifecycle;
const t = std.testing;

fn op(client: c.DirectTableClient, id: u64) d.Operation {
    return .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = id };
}
const QueryQueue = q.direct.RetainedTableQueue;
const Queued = struct { registration: QueryQueue, value: QueryQueue.Request };
const PublicResult = struct { slot: Input.Slot, authority: c.DirectReadAuthority, secondary: ?c.DirectReadAuthority = null };
fn savePublicReference(init: std.process.Init, profile: []const u8, suffix: []const u8, client: c.DirectTableClient, reference: PublicResult) !void {
    const a = init.arena.allocator();
    const host = c.DirectHostValues;
    const data = .{
        .slot = try host.foreign(Input.Slot, a, reference.slot),
        .authority = try host.foreign(c.DirectReadAuthority, a, reference.authority),
        .secondary = if (reference.secondary) |source| try host.foreign(c.DirectReadAuthority, a, source) else null,
        .connection = try c.DirectTableValues.Connection.foreign(a, client.connection),
    };
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}.{s}", .{ profile, suffix }), .data = try p.Json.valueAlloc(a, data) });
}

const Saved = struct { slot: Input.Slot, grant: c.DirectReadDelegation, upload: d.Definition };

const original_rows = 41;

fn sampleId(index: usize) i128 {
    return if (index == 0) std.math.minInt(i64) else @intCast(index);
}

fn originalTable(allocator: std.mem.Allocator, client: c.DirectTableClient, role: u64, comptime tables: type) !void {
    var ddl = try f.TableDdl.compile(allocator, "CREATE TABLE samples (id BIGINT PRIMARY KEY, value BIGINT, label TEXT NOT NULL DEFAULT 'query', names LIST(UTF8) NOT NULL)", null, null);
    defer ddl.deinit();
    const schema = try ddl.statement.create.bind(91700);
    const names = [_]f.Types.Values.Cell{ .{ .value = .{ .atom = .{ .bytes = "東京" } } }, .{ .value = .{ .atom = .{ .bytes = "Ada" } } } };
    const buffer = try allocator.alloc(u8, f.TableRow.max_bytes);
    defer allocator.free(buffer);
    var changes: [original_rows]w.RowChange = undefined;
    for (&changes, 0..) |*change, i| {
        const cells = [_]f.Types.Values.Cell{
            .{ .value = .{ .atom = .{ .signed = sampleId(i) } } },
            if (i % 5 == 0) .null else .{ .value = .{ .atom = .{ .signed = if (i == 1) std.math.maxInt(i64) else 9007199254740993 } } },
            .{ .value = .{ .atom = .{ .bytes = "query" } } },
            .{ .value = .{ .list = &names } },
        };
        const row: f.TableRow.Row = .{ .identity = try w.Rows.insertIdentity(op(client, 91801), @intCast(i)), .cells = &cells };
        change.* = .{ .insert = try w.Binary.encode(allocator, try row.encode(schema, buffer)) };
    }
    try tables.tableRows(allocator, client, role, "samples", 91800, schema, &changes);
}

pub fn run(init: std.process.Init, client: c.DirectTableClient, admin: anytype, role: u64, profile: []const u8, stage: []const u8, comptime tables: type) !void {
    const allocator = init.arena.allocator();
    const dir = std.Io.Dir.cwd();
    const path = try std.fmt.allocPrint(allocator, "{s}.retained-input", .{profile});
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    if (std.mem.eql(u8, stage, "requester-read")) return requesterRead(init, client, profile);
    var worker = client;
    worker.connection.principal = 102;
    worker.key = try p.Ed25519.KeyPair.generateDeterministic(@splat(31));
    if (std.mem.startsWith(u8, stage, "example-")) return exampleSource(init, &arena, client, worker, admin, role, profile, stage["example-".len..], tables);
    if (std.mem.startsWith(u8, stage, "documents-")) return documentJob(init, client, worker, admin, role, profile, stage["documents-".len..]);
    if (std.mem.eql(u8, stage, "setup")) {
        (try client.call(.initialize)).deinit();
        try originalTable(allocator, client, role, tables);
        const found = try client.call(.{ .lookup = .{ .namespace = 1, .name = "samples" } });
        defer found.deinit();
        const source = found.value.result.lookup.?;
        const store = try declare(&arena, client, role, 91701, 91810, "query_inputs");
        const upload_store = try declare(&arena, client, role, 91703, 91840, "query_uploads");
        const settings = try client.call(.describe);
        defer settings.deinit();
        const policy = settings.value.result.description.authority;
        const worker_role = (try admin.client.query(.{ .realm = 42, .principal = 102, .kind = .{ .authorization = .{ .kind = .identity } } }, worker.key)).body.authorization.body.identity.login_role;
        for ([_]u64{ policy.database, policy.initial_schema_authority }, [_]u64{ c.TableAuthority.connect, c.TableAuthority.usage }) |id, privileges| {
            _ = try admin.change(.{ .grant = .{ .object = c.TableAuthority.reference(id), .grantee = worker_role, .privileges = privileges } });
        }
        _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(store.authorization), .owner = worker_role } });
        const slot: Input.Slot = .{ .definition = p.Growth.current_definition, .store = store.interpretation.interpretation, .upload = upload_store.interpretation.interpretation, .job = op(client, 91811), .source = 0, .request = try request.commitment(allocator) };
        const grant = try c.DirectReadDelegation.prepare(client, .{ .definition = slot.definition, .connection = client.connection, .executor = worker.connection.principal, .interpretation = source.interpretation.interpretation, .expected = source.position, .selection = .current, .owner = op(client, 91812), .retention = .snapshot, .purpose = try slot.purpose() });
        var explicit = worker;
        explicit.connection.role = worker_role;
        const bound = try q.direct.DirectTableRetention.delegatedClient(explicit, grant);
        try t.expect(bound.credential_epoch != null);
        try t.expectEqualDeep(grant, bound.delegation.?);
        explicit.credential_epoch = bound.credential_epoch.? + 1;
        try t.expectError(error.QueryDenied, q.direct.DirectTableRetention.delegatedClient(explicit, grant));
        explicit.credential_epoch = null;
        explicit.connection.role = role;
        try t.expectError(error.QueryDenied, q.direct.DirectTableRetention.delegatedClient(explicit, grant));
        try t.expectError(error.AccessDenied, worker.call(.{ .pin = .{ .object = source.interpretation.interpretation.object, .owner = op(worker, 91850), .expected = source.position } }));
        _ = try admin.change(.{ .grant = .{ .object = c.TableAuthority.reference(upload_store.authorization), .grantee = worker_role, .privileges = c.KVAuthority.read } });
        const upload: Upload = .{ .slot = slot, .store = upload_store.interpretation.interpretation, .client = client };
        const saved: Saved = .{ .slot = slot, .grant = grant, .upload = upload.store };
        try dir.writeFile(init.io, .{ .sub_path = path, .data = try p.Json.valueAlloc(allocator, saved) });
        var foreign = upload;
        foreign.store = slot.store;
        try t.expectError(error.QueryIdentityMismatch, foreign.begin(&arena, try request.descriptor()));
        _ = try upload.begin(&arena, try request.descriptor());
        try t.expectError(error.IncompleteQueryUpload, upload.seal(&arena));
        try t.expectError(error.QueryUploadNotSealed, upload.request(&arena));
        try t.expectError(error.InvalidTableResponse, upload.append(&arena, 0, request.sql[0..Upload.page_bytes]));
        return;
    }
    const saved = (try p.Json.parseFromSliceOwned(Saved, allocator, try dir.readFileAlloc(init.io, path, allocator, .limited(8193)))).value;
    const input: Input = .{ .slot = saved.slot, .worker = worker };
    const delegated = try q.direct.DirectTableRetention.delegatedClient(worker, saved.grant);
    var upload: Upload = .{ .slot = saved.slot, .store = saved.upload, .client = client };
    var vector: Input.Vector = .{ .first = input };
    vector.first.slot.job.operation = 92071;
    vector.first.slot.request = try (try vectorRequest(allocator)).commitment(allocator);
    if (std.mem.eql(u8, stage, "uploaded")) {
        try t.expectEqual(@as(u32, 1), (try upload.inspect(&arena)).parts);
        _ = try upload.append(&arena, 0, request.sql[0..Upload.page_bytes]);
        try t.expectError(error.QueryUploadIdentityConflict, upload.append(&arena, 0, &@as([Upload.page_bytes]u8, @splat('x'))));
        try t.expectError(error.InvalidQueryUpload, upload.append(&arena, 2, request.sql[2 * Upload.page_bytes ..]));
        _ = try upload.append(&arena, 1, request.sql[Upload.page_bytes .. 2 * Upload.page_bytes]);
        _ = try upload.append(&arena, 2, request.sql[2 * Upload.page_bytes ..]);
        try t.expectEqual(.sealed, (try upload.seal(&arena)).phase);
        try t.expectEqual(.sealed, (try upload.seal(&arena)).phase);
        try t.expectError(error.QueryUploadClosed, upload.abandon(&arena));
        var invalid = upload;
        invalid.slot.job.operation += 60;
        var short = request;
        short.sql = "SELECT 1";
        invalid.slot.request = try short.commitment(allocator);
        _ = try invalid.begin(&arena, try short.descriptor());
        _ = try invalid.append(&arena, 0, "SELECT 2");
        try t.expectError(error.QueryUploadIdentityConflict, invalid.seal(&arena));
        try t.expectEqual(.abandoned, (try invalid.abandon(&arena)).phase);
        try t.expectEqual(.abandoned, (try invalid.abandon(&arena)).phase);
        try t.expectError(error.QueryUploadClosed, invalid.append(&arena, 0, "SELECT 1"));
        try t.expectError(error.QueryUploadNotSealed, invalid.request(&arena));
        upload.client = worker;
        try t.expectError(error.QueryDenied, upload.begin(&arena, try request.descriptor()));
        try t.expectEqualStrings(request.sql, (try upload.request(&arena)).sql);
        try t.expectEqual(.acquiring, try input.prepare(&arena, saved.grant));
        try t.expectEqual(.acquiring, try input.prepare(&arena, saved.grant));
        var conflicting = input;
        conflicting.slot.job.operation += 10;
        var binding = saved.grant.binding;
        binding.purpose = try conflicting.slot.purpose();
        try t.expectError(error.QueryNamespaceInUse, conflicting.prepare(&arena, try c.DirectReadDelegation.prepare(client, binding)));
        try t.expectError(error.InvalidTableResponse, input.acquire(&arena));
        try admitVector(&arena, vector, client, saved.grant, role);
    } else if (std.mem.eql(u8, stage, "retire")) {
        try t.expectEqual(@as(usize, 2), try vector.count(&arena));
        try t.expectEqual(.pinned, (try vector.member(0).inspect(&arena)).?);
        try t.expectEqual(.acquiring, (try vector.member(1).inspect(&arena)).?);
        try t.expectEqual(@as(u64, original_rows), (try vector.member(0).acquire(&arena)).row_count);
        _ = try vector.member(1).acquireSource(&arena);
        const statement: w.Ddl = blk: {
            var ddl: w.Ddl = .{ .binding = .{ .definition = saved.slot.definition, .identity = op(client, 91815), .target = saved.grant.binding.interpretation.object, .action = .drop, .expected_definition = saved.grant.binding.interpretation, .expected_data = null, .intent = undefined }, .namespace = 1, .name = "samples", .action = .drop };
            ddl.binding.intent = try ddl.digest(allocator);
            break :blk ddl;
        };
        (try client.call(.{ .admit_ddl = statement })).deinit();
        const dropped = try client.call(.{ .operation = .{ .binding = statement.binding, .command = .execute, .steps = 32 } });
        defer dropped.deinit();
        try t.expect(dropped.value.result.ddl.committed.resulting.retired);
        try tables.table(allocator, client, role, 91702, "samples", 91820, 2);
    } else if (std.mem.eql(u8, stage, "resultcut")) {
        const basis = try input.acquire(&arena);
        upload.client = worker;
        var writer = try Result.Writer.open(input, try upload.request(&arena), 8);
        defer writer.deinit();
        try writer.prepare();
        _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(basis.authority.table), .owner = 0 } });
        try t.expectError(error.AccessDenied, writer.commit());
        _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(basis.authority.table), .owner = role } });
        try t.expectError(error.InvalidTableResponse, writer.commit());
        var reader = try Result.Reader.init(input);
        defer reader.deinit();
        try t.expectError(error.IncompleteQueryResult, reader.next(client, allocator));
    } else if (std.mem.eql(u8, stage, "recover")) {
        const basis = try input.acquire(&arena);
        try t.expectEqualDeep(saved.grant.binding.interpretation, basis.interpretation.interpretation);
        try t.expectEqual(@as(u64, original_rows), basis.row_count);
        var reader = try c.DirectTableReader.open(init.gpa, delegated, basis.snapshot);
        defer reader.deinit();
        var n: usize = 0;
        while (try reader.next(delegated, .{ .rows = 2, .encoded_bytes = 65536 })) |batch| {
            var owned = batch;
            defer owned.deinit();
            for (owned.rows[0..owned.count]) |item| {
                try t.expectEqual(sampleId(n), item.?.row().cells[0].value.atom.signed);
                n += 1;
            }
        }
        try t.expectEqual(@as(usize, original_rows), n);
        var changed = request;
        changed.limits.rows = 101;
        try t.expectError(error.QueryIdentityMismatch, Select.open(input, changed, .{}));
        upload.client = worker;
        {
            const recovered = try upload.request(&arena);
            try t.expectError(error.QueryPageBudget, Result.Writer.open(input, recovered, 1));
            var writer = try Result.Writer.open(input, recovered, 8);
            try t.expectEqual(@as(u8, 8), writer.page_rows);
            defer writer.deinit();
            while (true) {
                try writer.prepare();
                if (try writer.commit()) break;
            }
            try t.expectEqual(.complete, try Result.cancel(input, client, &arena));
        }
        var query = try Select.open(input, try upload.request(&arena), .{});
        defer query.deinit();
        var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
        try query.fill(2);
        try t.expectError(error.QueryBatchPending, query.fill(2));
        try t.expectError(error.QueryDenied, query.disclose(worker, &fields));
        fields[0] = .{ .name = "undisclosed", .type = .int64 };
        _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(basis.authority.table), .owner = 0 } });
        try t.expectError(error.AccessDenied, query.disclose(client, &fields));
        try t.expectEqualStrings("undisclosed", fields[0].name);
        _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(basis.authority.table), .owner = role } });
        var count: usize = 0;
        while (true) {
            const view = try query.disclose(client, &fields);
            try t.expectEqualStrings("id", view.schema.structure[0].name);
            for (view.batch.rows[0..view.batch.len]) |item| {
                try t.expectEqual(sampleId(count), item.?.cells[0].value.atom.signed);
                count += 1;
            }
            if (view.total) |total| {
                try t.expectEqual(@as(u64, original_rows), total);
                break;
            }
            try query.fill(2);
        }
        try t.expectEqual(@as(usize, original_rows), count);
        _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(basis.authority.table), .owner = 0 } });
        try t.expectError(error.AccessDenied, query.disclose(client, &fields));
        _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(basis.authority.table), .owner = role } });
        try t.expectEqual(.closing, try input.beginClose(&arena));
        try t.expectError(error.QueryClosed, input.acquire(&arena));
        try t.expectError(error.QueryClosed, query.disclose(client, &fields));
        try t.expectError(error.InvalidTableResponse, input.settle(&arena));
        try verifyVectorPublication(init, &arena, vector, admin, role, profile);
    } else if (std.mem.eql(u8, stage, "revoke-result")) {
        const auth = (try input.receipt(&arena)).retained.relational.authority;
        _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(auth.table), .owner = 0 } });
    } else if (std.mem.eql(u8, stage, "settle")) {
        try finishVector(init, &arena, vector, client, admin, role, profile);
        var fresh = client;
        fresh.key = try p.Ed25519.KeyPair.generateDeterministic(@splat(59));
        _ = try admin.change(.{ .rotate_credential = .{ .principal = 101, .expected_epoch = saved.grant.proof.claim.credential_epoch, .public_key = fresh.key.public_key.toBytes() } });
        if (input.settle(&arena)) return error.StaleClosureAccepted else |_| {
            try t.expectEqual(p.ErrorCode.StaleAuthorizationCredential, worker.service.last_rejection.?);
        }
        try t.expectEqual(.closing, try input.beginClose(&arena));
        const cleanup = try c.DirectReadDelegation.Closure.prepare(fresh, saved.grant);
        try input.authorizeCleanup(&arena, cleanup);
        try input.authorizeCleanup(&arena, cleanup);
        try input.settle(&arena);
        try input.settle(&arena);
        try t.expectEqual(.closed, try input.beginClose(&arena));
        try t.expectError(error.QueryClosed, input.acquire(&arena));
        const original = try fresh.call(.{ .pin_status = .{ .object = saved.grant.binding.interpretation.object, .owner = saved.grant.binding.owner } });
        defer original.deinit();
        try t.expect(original.value.result.pin_state.released);
        var result = try Result.Reader.init(input);
        defer result.deinit();
        const auth = (try input.receipt(&arena)).retained.relational.authority;
        // The proxy revokes the original Table after it receives the stored
        // first page, before the service client can perform its final check.
        try t.expectError(error.AccessDenied, result.next(fresh, allocator));
        try t.expect(result.cursor.index == 0 and result.cursor.rows == 0 and !result.cursor.done);
        _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(auth.table), .owner = role } });
        try savePublicReference(init, profile, "result-original", fresh, .{ .slot = saved.slot, .authority = auth });
        try savePublicReference(init, profile, "result-joined", fresh, .{
            .slot = vector.first.slot,
            .authority = (try vector.member(0).receipt(&arena)).retained.relational.authority,
            .secondary = (try vector.member(1).receipt(&arena)).retained.relational.authority,
        });
        var n: u64 = 0;
        var pages: usize = 0;
        while (true) {
            const page = try result.next(fresh, allocator);
            try t.expectEqual(@min(8, original_rows - n), page.rows);
            const page_file = try std.fmt.allocPrint(allocator, "{s}.retained-{d}.arrow", .{ profile, pages });
            try dir.writeFile(init.io, .{ .sub_path = page_file, .data = page.arrow });
            pages += 1;
            var inferred = try f.LogicalInspect.infer(allocator, page.arrow, result.workspace);
            defer inferred.deinit();
            var decoded = try f.LogicalInspect.decode(allocator, inferred.descriptor.type, page.arrow, page.rows, result.workspace);
            defer decoded.deinit();
            for (decoded.rows) |item| {
                try t.expectEqual(sampleId(@intCast(n)), item.cells[0].value.atom.signed);
                n += 1;
            }
            if (page.total) |total| {
                try t.expectEqual(@as(u64, original_rows), total);
                break;
            }
        }
        try t.expectEqual(@as(u64, original_rows), n);
        try t.expectEqual(@as(usize, 6), pages);
        _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(auth.table), .owner = 0 } });
        try t.expectError(error.AccessDenied, result.next(fresh, allocator));
        const sources = [_]Result.Access.ReadSource{.{ .authority = auth, .kind = .table }};
        const status = try Result.Access.status(fresh, input.slot, &sources);
        try t.expectError(error.AccessDenied, result.statusSigned(status));
        _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(auth.table), .owner = role } });
        try t.expectEqual(.complete, try result.statusSigned(try Result.Access.status(fresh, input.slot, &sources)));
        const repeated = try result.next(fresh, allocator);
        try t.expectEqual(@as(?u64, original_rows), repeated.total);
        try t.expectEqual(@as(usize, 0), repeated.arrow.len);
        try verifyEmpty(&arena, input, saved.grant.binding, fresh, admin, role, .complete);
        try verifyEmpty(&arena, input, saved.grant.binding, fresh, admin, role, .cancel_pending);
        try verifyEmpty(&arena, input, saved.grant.binding, fresh, admin, role, .cancel_prepared);
        try verifyKVPrefix(&arena, input, fresh, admin, role);
    } else if (std.mem.startsWith(u8, stage, "host-")) {
        var fresh = client;
        fresh.key = try p.Ed25519.KeyPair.generateDeterministic(@splat(59));
        var job = input;
        const queued = std.mem.startsWith(u8, stage, "host-queue-");
        const suffix: u64 = if (queued) 180 else 80;
        job.slot.job.operation += suffix;
        upload.slot = job.slot;
        upload.client = fresh;
        const queued_path = try std.fmt.allocPrint(allocator, "{s}.query-queue", .{profile});
        if (std.mem.eql(u8, stage, "host-queue-enqueue")) {
            const bytes = try dir.readFileAlloc(init.io, queued_path, allocator, .limited(32768));
            const original = (try p.Json.parseFromSliceOwned(Queued, allocator, bytes)).value;
            var changed = request;
            changed.sql = "SELECT * FROM samples WHERE id = 1";
            try t.expectError(error.QueryIdentityMismatch, original.registration.submitSelect(&arena, fresh, op(fresh, 91990), original.value, changed));
            try t.expectEqual(@as(u32, 1), (try upload.inspect(&arena)).parts);
            const append = try original.registration.submitSelect(&arena, fresh, op(fresh, 91990), original.value, request);
            try t.expectEqualDeep(append, try original.registration.submitSelect(&arena, fresh, op(fresh, 91990), original.value, request));
            return;
        }
        if (std.mem.eql(u8, stage, "host-setup") or std.mem.eql(u8, stage, "host-queue-setup")) {
            const found = try fresh.call(.{ .lookup = .{ .namespace = 1, .name = "samples" } });
            defer found.deinit();
            const source = found.value.result.lookup.?;
            var binding = saved.grant.binding;
            binding.owner.operation += suffix;
            binding.interpretation = source.interpretation.interpretation;
            binding.expected = source.position;
            binding.purpose = try job.slot.purpose();
            if (queued) {
                const registration = try declareQueryQueue(&arena, fresh, worker, admin, role, job.slot.store, job.slot.upload.?);
                try verifyBoundJob(&arena, fresh, worker, registration, source.interpretation.interpretation);
                const kv_source = try verifyBoundPrefix(&arena, fresh, worker, registration, role);
                try dir.writeFile(init.io, .{ .sub_path = try std.fmt.allocPrint(allocator, "{s}.sql-prefix", .{profile}), .data = try p.Json.valueAlloc(allocator, kv_source) });
                _ = try documentDdl(allocator, fresh, "CREATE DOCUMENT captured_notes (id BIGINT PRIMARY KEY, value BIGINT NOT NULL)", 92780, 92781);
                try documentInsert(allocator, fresh, "INSERT INTO captured_notes VALUES (1, 41), (2, 73)", 92782, 2);
                const projection = try declareLogicalSource(&arena, fresh, role, .expanded, 92800);
                const declarations = .{
                    .queue = try c.DirectHostValues.foreign(QueryQueue, allocator, registration),
                    .sources = .{
                        .document_revision = try c.DirectHostValues.foreign(q.direct.DirectRevisionSelect.Source, allocator, projection),
                        .kv_prefix = try c.DirectHostValues.foreign(q.direct.DirectKVSelect.Source, allocator, kv_source),
                        .table = try c.DirectHostValues.foreign(q.direct.RegisteredSelect.Table, allocator, .{ .namespace = 1, .table = source.interpretation.interpretation, .limits = request.limits }),
                    },
                };
                try dir.writeFile(init.io, .{ .sub_path = try std.fmt.allocPrint(allocator, "{s}.select-declarations", .{profile}), .data = try p.Json.valueAlloc(allocator, declarations) });
                const requester_key = try p.Ed25519.KeyPair.generateDeterministic(@splat(61));
                _ = try admin.change(.{ .bind_credential = .{ .principal = 106, .role = role, .public_key = requester_key.public_key.toBytes() } });
                const kv_key = try p.Ed25519.KeyPair.generateDeterministic(@splat(62));
                _ = try admin.change(.{ .bind_credential = .{ .principal = 107, .role = role, .public_key = kv_key.public_key.toBytes() } });
                try dir.writeFile(init.io, .{ .sub_path = try std.fmt.allocPrint(allocator, "{s}.sql-projection", .{profile}), .data = try p.Json.valueAlloc(allocator, projection) });
                const prepared = try registration.prepareTable(arena.allocator(), fresh, .{ .definition = job.slot.definition, .namespace = 1, .table = source.interpretation.interpretation, .job = job.slot.job, .pin = binding.owner }, request);
                try t.expectEqualDeep(job.slot, prepared.request.slot);
                _ = try upload.begin(&arena, try request.descriptor());
                _ = try upload.append(&arena, 0, request.sql[0..Upload.page_bytes]);
                const published: PublicResult = .{ .slot = job.slot, .authority = prepared.authority };
                try savePublicReference(init, profile, "result-queued", fresh, published);
                try dir.writeFile(init.io, .{ .sub_path = try std.fmt.allocPrint(allocator, "{s}.result", .{profile}), .data = try p.Json.valueAlloc(allocator, published) });
                const identity = (try admin.client.query(.{ .realm = fresh.connection.scope.realm, .principal = fresh.connection.principal, .kind = .{ .authorization = .{ .kind = .identity } } }, fresh.key)).body.authorization.body.identity;
                const sql_identity = try p.Json.valueAlloc(allocator, .{ .principal = identity.principal, .login_role = identity.login_role, .credential_epoch = identity.credential_epoch });
                try dir.writeFile(init.io, .{ .sub_path = try std.fmt.allocPrint(allocator, "{s}.sql-identity", .{profile}), .data = sql_identity });
                const original = try p.Json.valueAlloc(allocator, Queued{ .registration = registration, .value = prepared.request });
                try dir.writeFile(init.io, .{ .sub_path = queued_path, .data = original });
                try t.expect(try job.inspect(&arena) == null);
                return;
            }
            const grant = try c.DirectReadDelegation.prepare(fresh, binding);
            _ = try upload.begin(&arena, try request.descriptor());
            for (0..3) |i| _ = try upload.append(&arena, @intCast(i), request.sql[i * Upload.page_bytes .. @min((i + 1) * Upload.page_bytes, request.sql.len)]);
            _ = try upload.seal(&arena);
            const config: q.direct.RetainedTableJob.Binding = .{ .connection = worker.connection, .slot = job.slot, .page_rows = 1 };
            const original = try p.Json.valueAlloc(allocator, .{ .definition = p.Growth.current_definition, .binding = config, .admission = grant });
            try dir.writeFile(init.io, .{ .sub_path = try std.fmt.allocPrint(allocator, "{s}.host", .{profile}), .data = original });
            try t.expect(try job.inspect(&arena) == null);
        } else if (std.mem.eql(u8, stage, "host-verify") or std.mem.eql(u8, stage, "host-queue-verify")) {
            try t.expectEqual(.closed, (try job.inspect(&arena)).?);
            try t.expectEqual(.complete, (try Result.phase(job, &arena)).?);
            var reader = try Result.Reader.init(job);
            defer reader.deinit();
            var n: u64 = 0;
            while (true) {
                const page = try reader.next(fresh, allocator);
                var inferred = try f.LogicalInspect.infer(allocator, page.arrow, reader.workspace);
                defer inferred.deinit();
                var batch = try f.LogicalInspect.decode(allocator, inferred.descriptor.type, page.arrow, page.rows, reader.workspace);
                defer batch.deinit();
                for (batch.rows) |item| {
                    try t.expectEqual(@as(i128, n), item.cells[0].value.atom.signed);
                    n += 1;
                }
                if (page.total) |total| {
                    try t.expectEqual(@as(u64, 2), total);
                    break;
                }
            }
            try t.expectEqual(@as(u64, 2), n);
        } else return error.UnexpectedStage;
    } else return error.UnexpectedStage;
}

const EmptyCase = enum(u8) { complete, cancel_pending, cancel_prepared };

fn verifyBoundPrefix(arena: *std.heap.ArenaAllocator, caller: c.DirectTableClient, worker: c.DirectTableClient, registration: QueryQueue, role: u64) !q.direct.DirectKVSelect.Source {
    const a = arena.allocator();
    const created = try declare(arena, caller, role, 93501, 93502, "bound_prefix");
    const source: q.direct.DirectKVSelect.Source = .{ .kv = created.interpretation.interpretation, .name = "entries", .prefix = try w.Binary.encode(a, "a"), .limits = request.limits };
    const absent: KV.BinaryRow = .{ .bytes = null, .revision = null };
    try KV.commitBinaryRows(arena, caller, source.kv, "transit.test.bound-prefix.v1", &.{ absent.put("a0", "first"), absent.put("a1", "chosen"), absent.put("b0", "chosen") });
    var template = try q.direct.DirectKVSelect.prepare(a, caller, source, "SELECT key FROM entries WHERE value = $1", .transit, null);
    defer template.deinit();
    const operands = [_]?f.Types.Values.Atom{.{ .bytes = "chosen" }};
    const job = op(caller, 93503);
    const pin = op(caller, 93504);
    var other = source;
    other.prefix = try w.Binary.encode(a, "b");
    try t.expectError(error.SourceChanged, template.bind(arena, caller, other, job, pin, registration, &operands));
    const selected = try template.bind(arena, caller, source, job, pin, registration, &operands);
    const stale = try template.bind(arena, caller, source, op(caller, 93505), op(caller, 93506), registration, &operands);
    const work = selected.prepared.request;
    const upload: Upload = .{ .client = caller, .slot = work.slot, .store = registration.upload };
    try upload.storeRequest(selected.statement);
    try t.expectEqual(.complete, try q.direct.RetainedTableJob.run(worker, .{ .slot = work.slot, .connection = worker.connection }, work.admission));
    try KV.commitBinaryRows(arena, caller, source.kv, "transit.test.bound-prefix.v1", &.{absent.put("a2", "chosen")});
    var reader = try Result.Reader.init(.{ .slot = work.slot, .worker = worker });
    defer reader.deinit();
    const page = try reader.next(caller, a);
    try t.expectEqual(@as(?u64, 1), page.total);
    var schema = try f.LogicalInspect.infer(a, page.arrow, reader.workspace);
    defer schema.deinit();
    var rows = try f.LogicalInspect.decode(a, schema.descriptor.type, page.arrow, page.rows, reader.workspace);
    defer rows.deinit();
    try t.expectEqualSlices(u8, "a1", rows.rows[0].cells[0].value.atom.bytes);
    const delayed = stale.prepared.request;
    const saved: Upload = .{ .client = caller, .slot = delayed.slot, .store = registration.upload };
    try saved.storeRequest(stale.statement);
    const delayed_input: Input = .{ .worker = worker, .slot = delayed.slot };
    try t.expectEqual(.rejected, try q.direct.RetainedTableJob.run(worker, .{ .slot = delayed.slot, .connection = worker.connection }, delayed.admission));
    try t.expectEqual(.closed, (try delayed_input.inspect(arena)).?);
    var refused = try Result.Reader.init(delayed_input);
    defer refused.deinit();
    try t.expectError(error.QueryRejected, refused.next(caller, a));
    return source;
}

fn verifyBoundJob(arena: *std.heap.ArenaAllocator, caller: c.DirectTableClient, worker: c.DirectTableClient, registration: q.direct.RetainedTableQueue, source: p.DataLifecycle.Definition) !void {
    const allocator = arena.allocator();
    var template = try q.direct.DirectTablePrepared.prepare(allocator, caller, 1, "SELECT id FROM samples WHERE id = $1", .transit, null);
    defer template.deinit();
    const selection: q.direct.RetainedTableQueue.TableSelection = .{ .definition = p.Growth.current_definition, .namespace = 1, .table = source, .job = op(caller, 92751), .pin = op(caller, 92752) };
    const values = [_]?f.Types.Values.Atom{.{ .signed = 1 }};
    const bound = try registration.prepareBoundTable(allocator, caller, selection, &template, &values, request.limits);
    var stale_selection = selection;
    stale_selection.job = op(caller, 92754);
    stale_selection.pin = op(caller, 92755);
    const stale = try registration.prepareBoundTable(allocator, caller, stale_selection, &template, &values, request.limits);
    const job = bound.prepared.request;
    const sealed: Upload = .{ .client = caller, .slot = job.slot, .store = registration.upload };
    try sealed.storeRequest(bound.statement);
    try t.expectEqual(.complete, try q.direct.RetainedTableJob.run(worker, .{ .slot = job.slot, .connection = worker.connection }, job.admission));
    var result = try Result.Reader.init(.{ .slot = job.slot, .worker = worker });
    defer result.deinit();
    const page = try result.next(caller, allocator);
    try t.expectEqual(@as(u64, 1), page.total.?);
    var schema = try f.LogicalInspect.infer(allocator, page.arrow, result.workspace);
    defer schema.deinit();
    var batch = try f.LogicalInspect.decode(allocator, schema.descriptor.type, page.arrow, 1, result.workspace);
    defer batch.deinit();
    try t.expectEqual(@as(i128, 1), batch.rows[0].cells[0].value.atom.signed);

    // The first job pinned and released the Table before this second original
    // reached the worker. Its exact frontier is now permanently unavailable.
    const missed = stale.prepared.request;
    const stale_upload: Upload = .{ .client = caller, .slot = missed.slot, .store = registration.upload };
    try stale_upload.storeRequest(stale.statement);
    const binding: q.direct.RetainedTableJob.Binding = .{ .slot = missed.slot, .connection = worker.connection };
    try t.expectEqual(.rejected, try q.direct.RetainedTableJob.run(worker, binding, missed.admission));
    try t.expectEqual(.rejected, try q.direct.RetainedTableJob.run(worker, binding, null));
    const closed: Input = .{ .slot = missed.slot, .worker = worker };
    try t.expectEqual(.closed, (try closed.inspect(arena)).?);
    var refused = try Result.Reader.init(closed);
    defer refused.deinit();
    const sources = [_]Result.Access.ReadSource{.{ .authority = stale.prepared.authority, .kind = .table }};
    try t.expectError(error.QueryRejected, refused.next(caller, allocator));
    try t.expectEqual(.rejected, try refused.statusSigned(try Result.Access.status(caller, missed.slot, &sources)));
    try t.expectError(error.QueryDenied, refused.statusSigned(try Result.Access.cancel(caller, missed.slot, stale.prepared.authority.database)));

    var small = request.limits;
    small.result_bytes = 1;
    var limited_selection = selection;
    limited_selection.job = op(caller, 92756);
    limited_selection.pin = op(caller, 92757);
    const limited = try registration.prepareBoundTable(allocator, caller, limited_selection, &template, &values, small);
    const admission = limited.prepared.request;
    const upload: Upload = .{ .client = caller, .slot = admission.slot, .store = registration.upload };
    try upload.storeRequest(limited.statement);
    const limited_binding: q.direct.RetainedTableJob.Binding = .{ .slot = admission.slot, .connection = worker.connection };
    try t.expectEqual(.rejected, try q.direct.RetainedTableJob.run(worker, limited_binding, admission.admission));
    try t.expectEqual(.rejected, try q.direct.RetainedTableJob.run(worker, limited_binding, null));
    var exhausted = try Result.Reader.init(.{ .slot = admission.slot, .worker = worker });
    defer exhausted.deinit();
    try t.expectEqual(.rejected, try exhausted.statusSigned(try Result.Access.status(caller, admission.slot, &.{.{ .authority = limited.prepared.authority, .kind = .table }})));
    try t.expectError(error.QueryRejected, exhausted.next(caller, allocator));
}

fn verifyEmpty(arena: *std.heap.ArenaAllocator, original: Input, initial: c.DirectReadDelegation.Binding, caller: c.DirectTableClient, admin: anytype, role: u64, selected: EmptyCase) !void {
    var empty_request = request;
    empty_request.sql = "SELECT id FROM samples LIMIT 0";
    var input = original;
    input.slot.job.operation += 50 + @as(u64, @backingInt(selected));
    input.slot.upload = null;
    input.slot.request = try empty_request.commitment(arena.allocator());
    const found = try caller.call(.{ .lookup = .{ .namespace = 1, .name = "samples" } });
    defer found.deinit();
    const current = found.value.result.lookup orelse return error.SourceMissing;
    var binding = initial;
    binding.interpretation = current.interpretation.interpretation;
    binding.expected = current.position;
    binding.owner.operation += 50 + @as(u64, @backingInt(selected));
    binding.purpose = try input.slot.purpose();
    const grant = try c.DirectReadDelegation.prepare(caller, binding);
    _ = try input.prepare(arena, grant);
    if (selected == .cancel_pending) {
        const state = try caller.call(.{ .pin_status = .{ .object = binding.interpretation.object, .owner = binding.owner } });
        defer state.deinit();
        const authority = state.value.result.pin_state.authority;
        const status_access = try Result.Access.status(caller, input.slot, &.{.{ .authority = authority, .kind = .table }});
        var observer = try Result.Reader.init(input);
        defer observer.deinit();
        try t.expectEqual(.running, try observer.statusSigned(status_access));
        try t.expectEqual(.cancelled, try Result.cancel(input, caller, arena));
        try t.expectEqual(.cancelled, try observer.statusSigned(status_access));
        try t.expectError(error.QueryClosed, input.acquire(arena));
        try input.settle(arena);
        const status = try caller.call(.{ .pin_status = .{ .object = binding.interpretation.object, .owner = binding.owner } });
        defer status.deinit();
        try t.expect(status.value.result.pin_state.released);
        return;
    }
    const basis = try input.acquire(arena);
    try t.expectEqual(@as(u64, 2), basis.row_count);
    var query = try Select.open(input, empty_request, .{});
    defer query.deinit();
    try query.fill(2);
    var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
    const view = try query.disclose(caller, &fields);
    try t.expectEqual(@as(u8, 0), view.batch.len);
    try t.expectEqual(@as(?u64, 0), view.total);
    try query.fill(2);
    _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(basis.authority.table), .owner = 0 } });
    fields[0] = .{ .name = "undisclosed", .type = .int64 };
    try t.expectError(error.AccessDenied, query.disclose(caller, &fields));
    try t.expectEqualStrings("undisclosed", fields[0].name);
    _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(basis.authority.table), .owner = role } });
    var writer = try Result.Writer.open(input, empty_request, 2);
    defer writer.deinit();
    try writer.prepare();
    if (selected == .complete) {
        try t.expect(try writer.commit());
        _ = try input.beginClose(arena);
        try input.settle(arena);
        var completed = try Result.Reader.init(input);
        defer completed.deinit();
        const empty = try completed.next(caller, arena.allocator());
        try t.expect(empty.arrow.len > 0 and empty.rows == 0 and empty.total.? == 0);
        const end = try completed.next(caller, arena.allocator());
        try t.expect(end.arrow.len == 0 and end.rows == 0 and end.total.? == 0);
        return;
    }
    _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(basis.authority.table), .owner = 0 } });
    try t.expectEqual(.cancelled, try Result.cancel(input, caller, arena));
    _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(basis.authority.table), .owner = role } });
    try t.expectError(error.QueryCancelled, writer.commit());
    try t.expectEqual(.cancelled, try Result.cancel(input, caller, arena));
    var reader = try Result.Reader.init(input);
    defer reader.deinit();
    try t.expectError(error.QueryCancelled, reader.next(caller, arena.allocator()));
    _ = try input.beginClose(arena);
    try input.settle(arena);
}

fn vectorRequest(allocator: std.mem.Allocator) !q.direct.DirectRelationalQuery.VectorRequest {
    const R = q.direct.DirectRelationalQuery.VectorRequest;
    const sources = try allocator.alloc(R.Source, 2);
    sources[0] = .{ .name = try .init("samples") };
    sources[1] = .{ .name = try .init("vector_values"), .prefix = try w.Binary.encode(allocator, "a") };
    return .{
        .sql = "SELECT s.id AS id FROM samples AS s INNER JOIN vector_values AS v ON s.id = v.value ORDER BY id ASC",
        .sources = sources,
        .options = .{ .consistency = .per_resource_snapshot_vector, .budgets = .{ .resident_bytes = 16 * 1024 * 1024, .spill_bytes = 16 * 1024 * 1024, .result_bytes = 65536, .output_rows = 100, .work_steps = 100000, .source_pins = 2 }, .requests = 10000, .spill_work = 10000 },
    };
}

fn admitVector(arena: *std.heap.ArenaAllocator, vector: Input.Vector, client: c.DirectTableClient, original: c.DirectReadDelegation, role: u64) !void {
    const request_value = try vectorRequest(arena.allocator());
    const selection = request_value.selection();
    const upload: Upload = .{ .client = client, .slot = vector.first.slot, .store = vector.first.slot.upload.? };
    const select: Select.Request = .{ .name = selection.sources[0].name.slice(), .sql = request_value.sql, .limits = selection.limits(), .vector = selection };
    _ = try upload.begin(arena, try select.descriptor());
    _ = try upload.append(arena, 0, request_value.sql);
    _ = try upload.seal(arena);
    const spec: c.storage.KVDeclaration.Spec = .{ .value_type = .int64, .nullable = false };
    const data = try declareTyped(arena, client, role, 92100, 92072, "vector_values", spec);
    const definition = data.interpretation.interpretation;
    const mutation = try KV.prepareMutation(arena, .{ .definition = p.Growth.current_definition, .identity = op(client, 92075), .target = definition.object, .action = .insert, .expected_definition = definition, .expected_data = null, .intent = undefined }, spec, &.{
        .{ .put = .{ .key = "a", .value = .{ .value = .{ .atom = .{ .signed = 9 } } }, .expect = .absent } },
        .{ .put = .{ .key = "z", .value = .{ .value = .{ .atom = .{ .signed = 1 } } }, .expect = .absent } },
    });
    try t.expectEqual(@as(u64, 2), (try KV.apply(arena, client, .{ .mutate = mutation })).operation.?.outcome.affected);
    const selected = (try KV.apply(arena, client, .{ .observe = data.interpretation.interpretation.object })).definition;
    var table = original.binding;
    table.owner = op(client, 92073);
    table.purpose = try vector.first.slot.purpose();
    var kv = table;
    kv.owner = op(client, 92074);
    kv.interpretation = selected.interpretation.interpretation;
    kv.expected = selected.position;
    kv.selection = .exact;
    kv.kv_prefix = try c.DirectKV.Prefix.commitment("a");
    kv.purpose = try vector.member(1).slot.purpose();
    const members = [_]Input.Admission{ .{ .grant = try c.DirectReadDelegation.prepare(client, table) }, .{ .grant = try c.DirectReadDelegation.prepare(client, kv) } };
    const settings = try client.call(.describe);
    defer settings.deinit();
    const policy = settings.value.result.description.authority;
    const metadata = try client.call(.{ .lookup = .{ .namespace = 1, .name = "samples" } });
    defer metadata.deinit();
    var authority: c.DirectReadAuthority = .{ .database = policy.database, .schema = policy.initial_schema_authority, .table = metadata.value.result.lookup.?.authorization };
    const subject: p.Authorization.Subject = .{ .signed = members[0].grant.proof };
    const table_guard = try authority.readGuard(subject, .table);
    authority.table = selected.authorization;
    const access = try Input.Vector.Access.sign(client, try table_guard.merge(try authority.readGuard(subject, .kv)));
    var conflicting = kv;
    conflicting.owner = table.owner;
    try t.expectError(error.QueryNamespaceInUse, vector.prepare(arena, &.{ members[0], .{ .grant = try c.DirectReadDelegation.prepare(client, conflicting) } }, access));
    try t.expectError(error.QueryNotFound, vector.count(arena));
    for (0..2) |i| try t.expect((try vector.member(i).inspect(arena)) == null);
    try vector.prepare(arena, &members, access);
    try vector.prepare(arena, &members, access);
    try t.expectError(error.QueryIdentityMismatch, vector.prepare(arena, &.{ members[1], members[0] }, access));
    _ = try vector.first.acquireSource(arena);
    try t.expectError(error.IncompleteSource, vector.publication(arena));
}

fn verifyVectorPublication(init: std.process.Init, arena: *std.heap.ArenaAllocator, vector: Input.Vector, admin: anytype, role: u64, profile: []const u8) !void {
    var temporary = try std.Io.Dir.cwd().createDirPathOpen(init.io, try std.fmt.allocPrint(arena.allocator(), "{s}/vector-spill", .{std.fs.path.dirname(profile) orelse "."}), .{});
    defer temporary.close(init.io);
    const requested = try vectorRequest(arena.allocator());
    const relation = q.direct.DirectRelationalQuery;
    var query = try relation.openVector(init.gpa, init.io, temporary, "joined", vector, requested, null);
    defer query.deinit();
    var row = (try query.next()) orelse return error.MissingJoinedRow;
    defer row.deinit();
    try t.expectEqual(@as(i128, 9), row.cells[0].value.atom.signed);
    try t.expect(try query.next() == null);
    var foreign = requested;
    foreign.sql = "SELECT * FROM samples";
    try t.expectError(error.QueryIdentityMismatch, relation.openVector(init.gpa, init.io, temporary, "changed", vector, foreign, null));
    const original = try vector.publication(arena);
    const selected = try vector.member(1).receipt(arena);
    const resource = c.TableAuthority.reference(selected.retained.relational.authority.table);
    const input = vector.first;
    var writer = try Result.Writer.openVector(init.io, temporary, "joined-arrow", vector, requested, 1);
    defer writer.deinit();
    try writer.prepare();
    _ = try admin.change(.{ .transfer_object = .{ .object = resource, .owner = 0 } });
    try t.expectError(error.AccessDenied, writer.commit());
    try t.expect(try Result.phase(input, arena) == null);
    _ = try admin.change(.{ .transfer_object = .{ .object = resource, .owner = role } });
    try t.expect(!try writer.commit());
    try t.expectEqualDeep(original.basis, (try vector.publication(arena)).basis);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = try std.fmt.allocPrint(arena.allocator(), "{s}.vector-binding", .{profile}), .data = try p.Json.valueAlloc(arena.allocator(), q.direct.RetainedTableJob.Binding{ .connection = input.worker.connection, .slot = input.slot, .page_rows = 1 }) });
}

fn finishVector(init: std.process.Init, arena: *std.heap.ArenaAllocator, vector: Input.Vector, client: c.DirectTableClient, admin: anytype, role: u64, profile: []const u8) !void {
    const input = vector.first;
    const Job = q.direct.RetainedTableJob;
    const binding: Job.Binding = .{ .connection = input.worker.connection, .slot = input.slot, .page_rows = 1 };
    try t.expectEqual(.complete, try Job.runIn(input.worker, binding, null, null, .{ .io = init.io, .path = std.fs.path.dirname(profile) orelse "." }));
    for (0..2) |i| try t.expectEqual(.closed, (try vector.member(i).inspect(arena)).?);
    try t.expectError(error.QueryClosed, vector.publication(arena));
    try t.expectEqual(.complete, try Job.runIn(input.worker, binding, null, null, null));
    var reader = try Result.Reader.init(input);
    defer reader.deinit();
    const table = (try input.receipt(arena)).retained.relational.authority;
    const weak = try Result.Access.read(client, input.slot, reader.cursor, table, .table);
    try t.expectError(error.QueryDenied, reader.nextSigned(weak, arena.allocator()));
    const page = try reader.next(client, arena.allocator());
    try t.expect(page.rows == 1 and page.total == null);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = try std.fmt.allocPrint(arena.allocator(), "{s}.joined.arrow", .{profile}), .data = page.arrow });
    const kv = (try vector.member(1).receipt(arena)).retained.relational.authority;
    const resource = c.TableAuthority.reference(kv.table);
    const cursor = reader.cursor;
    _ = try admin.change(.{ .transfer_object = .{ .object = resource, .owner = 0 } });
    if (reader.next(client, arena.allocator())) |_| return error.RevokedVectorDisclosed else |_| try t.expectEqualDeep(cursor, reader.cursor);
    _ = try admin.change(.{ .transfer_object = .{ .object = resource, .owner = role } });
    const terminal = try reader.next(client, arena.allocator());
    try t.expect(terminal.rows == 0 and terminal.total.? == 1 and terminal.arrow.len > 0);
    try t.expectEqual(.complete, try Result.cancel(input, client, arena));
}

/// Read an exact binary prefix through the worker after the live value changes.
/// Insert keys out of order to exercise resume by row identity in key order.
fn verifyKVPrefix(arena: *std.heap.ArenaAllocator, original: Input, caller: c.DirectTableClient, admin: anytype, role: u64) !void {
    const created = try declare(arena, caller, role, 91704, 91890, "sample_kv");
    const definition = created.interpretation.interpretation;
    const absent: KV.BinaryRow = .{ .bytes = null, .revision = null };
    const keys = [_][]const u8{ "b", "a\xff", "a\x00", "c", "a", "aa", "z", "a\xff\x00" };
    for (keys) |key| try KV.commitBinaryRows(arena, caller, definition, "transit.test.prefix-source.v1", &.{absent.put(key, key)});
    const frozen = (try KV.apply(arena, caller, .{ .observe = definition.object })).definition;
    const selected: Select.Request = .{ .name = "sample_kv", .sql = "SELECT * FROM sample_kv", .limits = request.limits, .prefix = try w.Binary.encode(arena.allocator(), "a") };
    var input = original;
    input.slot.job.operation += 100;
    input.slot.upload = null;
    input.slot.request = try selected.commitment(arena.allocator());
    const grant = try input.slot.admitSelect(caller, selected, .{ .executor = input.worker.connection.principal, .pin = op(caller, 91913), .source = definition, .position = frozen.position });
    var wrong = selected;
    wrong.prefix = try w.Binary.encode(arena.allocator(), "");
    try t.expectError(error.QueryIdentityMismatch, wrong.requireSource(grant));
    try selected.requireSource(grant);
    _ = try input.prepare(arena, grant);
    const basis = try input.acquire(arena);
    try t.expectEqual(@as(u64, keys.len), basis.row_count);
    const changed = try KV.readBinaryRow(arena, caller, definition, "aa");
    try KV.commitBinaryRows(arena, caller, definition, "transit.test.prefix-source.v1", &.{ changed.put("aa", "later"), absent.put("ab", "later") });

    var writer = try Result.Writer.open(input, selected, 2);
    defer writer.deinit();
    try writer.prepare();
    const ref = c.TableAuthority.reference(frozen.authorization);
    _ = try admin.change(.{ .transfer_object = .{ .object = ref, .owner = 0 } });
    try t.expectError(error.AccessDenied, writer.commit());
    _ = try admin.change(.{ .transfer_object = .{ .object = ref, .owner = role } });
    while (!try writer.commit()) try writer.prepare();
    _ = try input.beginClose(arena);
    try input.settle(arena);
    const held = try caller.call(q.direct.DirectTableRetention.statusAction(grant));
    defer held.deinit();
    try t.expect(held.value.result.kv.hold.state == .released);
    var result = try Result.Reader.init(input);
    defer result.deinit();
    _ = try admin.change(.{ .transfer_object = .{ .object = ref, .owner = 0 } });
    try t.expectError(error.AccessDenied, result.next(caller, arena.allocator()));
    _ = try admin.change(.{ .transfer_object = .{ .object = ref, .owner = role } });
    const expected = [_][]const u8{ "a", "a\x00", "aa", "a\xff", "a\xff\x00" };
    var count: usize = 0;
    while (true) {
        const page = try result.next(caller, arena.allocator());
        var schema = try f.LogicalInspect.infer(arena.allocator(), page.arrow, result.workspace);
        defer schema.deinit();
        var records = try f.LogicalInspect.decode(arena.allocator(), schema.descriptor.type, page.arrow, page.rows, result.workspace);
        defer records.deinit();
        for (records.rows) |row| {
            try t.expect(count < expected.len);
            try t.expectEqualSlices(u8, expected[count], row.cells[0].value.atom.bytes);
            try t.expectEqualSlices(u8, expected[count], row.cells[1].value.atom.bytes);
            count += 1;
        }
        if (page.total) |total| {
            try t.expectEqual(@as(u64, expected.len), total);
            break;
        }
    }
    try t.expectEqual(expected.len, count);

    var stale = input;
    stale.slot.job.operation = 91914;
    const unavailable = try stale.slot.admitSelect(caller, selected, .{ .executor = stale.worker.connection.principal, .pin = op(caller, 91915), .source = definition, .position = frozen.position });
    _ = try stale.prepare(arena, unavailable);
    try t.expectError(error.SourceChanged, stale.acquire(arena));
    try t.expectEqual(.rejected, (try Result.rejectMissedPin(stale, null, 0, arena)).?);
    try stale.settle(arena);
    var rejected = try Result.Reader.init(stale);
    defer rejected.deinit();
    const status_access = try Result.Access.status(caller, stale.slot, &.{.{ .authority = held.value.result.kv.hold.authority, .kind = .kv }});
    try t.expectEqual(.rejected, try rejected.statusSigned(status_access));
    try t.expectError(error.QueryRejected, rejected.next(caller, arena.allocator()));
}

const DocumentJob = struct {
    request: Select.Request,
    slot: Input.Slot,
    grant: c.DirectReadDelegation,
    publication: ?struct { saved: []const u8, receipt: p.StreamQueue.AppendReceipt } = null,
};
const LogicalJobs = struct { queue: QueryQueue, jobs: [5]DocumentJob };
const proof_account: [32]u8 = @splat(47);

fn documentDdl(allocator: std.mem.Allocator, client: c.DirectTableClient, sql: []const u8, original: u64, object: ?u64) !c.DirectDocumentTree.Definition {
    var ddl = try c.DirectDocumentPreparedDdl.prepare(allocator, client, 1, sql, .transit, null);
    defer ddl.deinit();
    var bound = try ddl.bind(allocator, client, original, object);
    defer bound.deinit();
    const reference = try bound.document.stage(client, proof_account);
    (try reference.admit(client)).deinit();
    const result = try reference.operation(client, .execute, 64);
    defer result.deinit();
    return result.value.result.document_tree_operation.operation.resulting.?;
}

fn documentInsert(allocator: std.mem.Allocator, client: c.DirectTableClient, statement: []const u8, operation: u64, expected: u64) !void {
    var sql = try c.DirectDocumentPreparedDml.prepare(allocator, client, 1, statement, .transit, null);
    defer sql.deinit();
    var rows = try sql.bind(allocator, client, operation, &.{});
    defer rows.deinit();
    const work = try rows.stage(client, proof_account);
    const decision = try work.operation(client, .execute);
    defer decision.deinit();
    try t.expectEqual(expected, decision.value.result.document_data.receipt.?.rows.changed);
}

const LogicalCase = enum { causal, ordered, expanded, empty, null_list };
fn declareLogicalSource(arena: *std.heap.ArenaAllocator, caller: c.DirectTableClient, role: u64, kind: LogicalCase, object: u64) !q.direct.DirectRevisionSelect.Source {
    const allocator = arena.allocator();
    const ordered = kind == .ordered;
    const expands = kind == .expanded or kind == .empty or kind == .null_list;
    const profile: p.DocumentOperation.Profile = if (ordered) .versioned else .causal_crdt;
    const name = switch (kind) {
        .causal => "causal_notes",
        .ordered => "ordered_notes",
        .expanded => "expanded_notes",
        .empty => "empty_notes",
        .null_list => "null_notes",
    };
    const columns = [_]f.TableSchema.Column{.{ .id = 1, .name = "key", .type = .int64, .nullable = false }};
    const intent: c.DirectDocumentTree.Intent = .{ .namespace = 1, .name = try .init(name), .action = .{ .create = .{
        .owner = role,
        .schema = .{ .object = object, .revision = 1, .next_column = 2, .columns = &columns, .primary_key = &.{} },
        .configuration = .{ .partitioning = .{ .count = 1, .key_column = 1, .hash = .sha256_64 }, .profile = profile, .shredding = .{ .frequent_path_threshold = 8, .max_shredded_columns = 4, .default_collation = .utf8_binary }, .retention = .{ .max_age_ms = null, .merge_window_revisions = null } },
        .limits = .{ .change_bytes = 65536, .operations_per_change = 32, .path_depth = 16, .read_steps = 4096, .read_bytes = 262144, .unresolved_conflicts = 16 },
    } } };
    const create: c.DirectDocumentTree.Request = .{ .intent = intent, .binding = .{ .definition = p.Growth.current_definition, .identity = op(caller, object + 1), .target = .{ .scope = caller.connection.scope, .branch = 1, .object = object }, .action = .create, .expected_definition = null, .expected_data = null, .intent = try intent.digest(allocator) } };
    _ = try c.DirectDocumentTreeClient.apply(arena, caller, .{ .admit = create });
    const created = (try c.DirectDocumentTreeClient.apply(arena, caller, .{ .operation = .{ .binding = create.binding, .command = .execute, .steps = 16 } })).operation.operation.resulting.?;
    const target: p.DocumentOperation.Target = .{ .partition = .{ .definition = p.Growth.current_definition, .interpretation = created.stored.declaration.interpretation, .partition = 0 }, .document = @splat(9) };
    var raw: [2048]u8 = undefined;
    const change = c.storage.LogicalDocumentChange;
    const header: change.Header = .{ .definition = p.Growth.definition_bytes, .document = target.document, .replica = @splat(9), .epoch = 1, .sequence = 1, .preceding_sequence = 0, .operations = if (kind == .expanded) 6 else 2 };
    const bytes = if (ordered) try c.storage.OrderedDocumentChange.encode(.{ .definition = p.Growth.definition_bytes, .document = target.document, .epoch = 1, .expected_revision = 0, .nodes = 3, .parts = 0 }, &.{}, &.{
        .{ .depth = 0, .kind = .map },
        .{ .depth = 1, .name = "name", .kind = .string, .value = "ordered" },
        .{ .depth = 1, .name = "active", .kind = .boolean, .value = "\x01" },
    }, &raw) else if (kind == .expanded) try change.encode(header, &.{
        .{ .field = "items", .value = .{ .kind = .list } },
        .{ .field = "active", .value = .{ .kind = .boolean, .bytes = "\x01" } },
        .{ .object = header.dot(0), .sequence = .{ .insert = .{} }, .value = .{ .kind = .map } },
        .{ .object = header.dot(2), .field = "name", .value = .{ .kind = .string, .bytes = "first" } },
        .{ .object = header.dot(0), .sequence = .{ .insert = .{ .span = header.dot(2), .offset = 1 } }, .value = .{ .kind = .map } },
        .{ .object = header.dot(4), .field = "name", .value = .{ .kind = .string, .bytes = "second" } },
    }, &raw) else if (kind == .empty or kind == .null_list) try change.encode(header, &.{
        .{ .field = "items", .value = .{ .kind = if (kind == .null_list) .null_value else .list } },
        .{ .field = "active", .value = .{ .kind = .boolean, .bytes = "\x01" } },
    }, &raw) else try change.encode(header, &.{
        .{ .field = "name", .value = .{ .kind = .string, .bytes = "causal" } },
        .{ .field = "active", .value = .{ .kind = .boolean, .bytes = "\x01" } },
    }, &raw);
    const mutation: p.DocumentOperation.Mutation = .{ .operation = op(caller, object + 2), .target = target, .payload = c.storage.LogBatch.content(bytes), .operations = if (ordered) 1 else header.operations, .lineage = .{ .profile = profile, .merge_epoch = 1, .base_revision = 0, .parent_revision = null, .raw_span = null, .replica = if (ordered) null else .{ .id = @splat(9), .epoch = 1, .sequence = 1, .preceding_sequence = 0 } } };
    _ = try c.DirectDocumentClient.apply(arena, caller, .{ .apply = .{ .work = .{ .mutation = mutation }, .payload = try w.Binary.encode(allocator, bytes) } });
    const fields = [_]f.Types.Field{
        .{ .name = "label", .type = .utf8 },     .{ .name = "enabled", .type = .boolean },
        .{ .name = "replica", .type = .binary }, .{ .name = "sequence", .type = .uint64 },
        .{ .name = "ordinal", .type = .uint64 },
    };
    const schema: f.Types.Type = .{ .structure = if (expands) &fields else fields[0..2] };
    var buffer: [1024]u8 = undefined;
    const projection: q.direct.DirectDocumentRetention.Projection = .{
        .selectors = switch (kind) {
            .ordered => &.{ .{ .ordered_node = 1 }, .{ .ordered_node = 2 } },
            .expanded, .empty, .null_list => &.{
                .{ .element_path = &.{"name"} },   .{ .causal_path = &.{"active"} },
                .{ .element_identity = .replica }, .{ .element_identity = .sequence },
                .{ .element_identity = .ordinal },
            },
            .causal => &.{ .{ .causal_path = &.{"name"} }, .{ .causal_path = &.{"active"} } },
        },
        .expand = if (expands) &.{"items"} else null,
        .schema = try w.Binary.encode(allocator, try schema.encode(&buffer)),
    };
    var invalid = projection;
    if (projection.expand != null) {
        invalid.expand = null;
        try t.expectError(error.InvalidDocumentProjection, invalid.decode(allocator));
        invalid = projection;
    }
    invalid.selectors = invalid.selectors[0..1];
    try t.expectError(error.InvalidDocumentProjection, invalid.decode(allocator));
    return .{
        .revision = .{ .target = target, .revision = if (ordered) null else 1, .max_steps = 4096, .max_bytes = 262144 },
        .projection = projection,
        .name = name,
        .limits = .{ .requests = 256, .rows = if (kind == .expanded) 2 else 1, .result_bytes = 65536 },
    };
}
fn prepareLogicalJob(arena: *std.heap.ArenaAllocator, caller: c.DirectTableClient, worker: c.DirectTableClient, role: u64, registration: QueryQueue, kind: LogicalCase, object: u64) !DocumentJob {
    const allocator = arena.allocator();
    const selection = try declareLogicalSource(arena, caller, role, kind, object);
    const name = selection.name;
    const target = selection.revision.target;
    const projection = selection.projection;
    const head = try selection.revision.observe(caller);
    const select = if (projection.expand != null) "enabled, label, replica, sequence, ordinal" else "enabled, label";
    const sql = try std.fmt.allocPrint(allocator, "SELECT {s} FROM {s} WHERE enabled = $1", .{ select, name });
    var prepared = try q.direct.DirectRevisionSelect.prepare(allocator, caller, selection, sql, .transit, null);
    defer prepared.deinit();
    const values = [_]?f.Types.Values.Atom{.{ .boolean = true }};
    const bound = try registration.prepareRevision(arena, caller, &prepared, selection, op(caller, object + 4), op(caller, object + 3), op(caller, object + 5), &values);
    const acquisition = bound.statement.document.?.acquisition;
    try t.expectEqual(head.accepted, acquisition.revision.expected.?);
    const selected = bound.statement;
    const slot = bound.prepared.request.slot;
    const grant = bound.prepared.request.admission;
    const append = op(caller, object + 6);
    var job: DocumentJob = .{ .request = selected, .slot = slot, .grant = grant };
    if (kind == .expanded) {
        const h = c.DirectHostValues;
        const producer = q.direct.RegisteredSelect;
        const ids = f.NeutralEncoding.decimal;
        const original = try producer.prepare(allocator, caller, .{
            .queue = try h.foreign(QueryQueue, allocator, registration),
            .source = .{ .document_revision = try h.foreign(q.direct.DirectRevisionSelect.Source, allocator, selection) },
            .sql = sql,
            .parameters = &.{.{ .boolean = true }},
            .operations = .{ .job = try ids(allocator, slot.job.operation), .pin = try ids(allocator, object + 3), .release = try ids(allocator, object + 5), .append = try ids(allocator, append.operation) },
        });
        try t.expectEqualDeep(slot, try h.native(Input.Slot, allocator, original.slot));
        try t.expectEqualDeep(bound.prepared.authority, try h.native(c.DirectReadAuthority, allocator, original.authority));
        var dispatched = false;
        try t.expectError(error.QueryIdentityMismatch, producer.publish(allocator, worker, original.saved, &dispatched));
        try t.expect(!dispatched);
        const changed = try allocator.dupe(u8, original.saved);
        const source_name = std.mem.indexOf(u8, changed, selection.name) orelse return error.InvalidQueryRecord;
        changed[source_name] ^= 1;
        try t.expectError(error.QueryIdentityMismatch, producer.publish(allocator, caller, changed, &dispatched));
        try t.expect(!dispatched);
        const accepted = try h.native(p.StreamQueue.AppendReceipt, allocator, try producer.publish(allocator, caller, original.saved, &dispatched));
        try t.expect(dispatched);
        try t.expectEqualDeep(append, accepted.append.operation);
        job.publication = .{ .saved = original.saved, .receipt = accepted };
    } else _ = try registration.submitSelect(arena, caller, append, bound.prepared.request, selected);
    const input: Input = .{ .slot = slot, .worker = worker };
    _ = try input.prepareSource(arena, grant, acquisition);
    const acquired = try input.acquireSource(arena);
    if (kind == .expanded) {
        const original = acquired.source.document;
        const Query = q.direct.RetainedDocumentQuery;
        const statement: Select.Statement = .{ .plan = .{ .bytes = selected.plan.?, .binding = try Select.Statement.basis(target.partition.interpretation, head.accepted, acquisition.work().identity()) } };
        var foreign = statement;
        foreign.plan.binding[0] ^= 1;
        try t.expectError(error.SourceChanged, Query.openOriginal(caller, original.receipt, projection, name, foreign, selection.limits, .{}));
        try t.expectError(error.CatalogDenied, Query.openOriginal(worker, original.receipt, projection, name, statement, selection.limits, .{}));
        var query = try prepared.open(caller, selection, original.receipt.revision, &values, .{});
        defer query.deinit();
        var output_fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
        const returned = try query.schemaCurrent(caller, &output_fields);
        try t.expectEqualStrings("ordinal", returned.structure[4].name);
        for ([_][]const u8{ "first", "second" }) |expected| {
            var batch = try query.nextBatch(1);
            defer batch.deinit();
            try t.expectEqual(@as(u8, 1), batch.len);
            try t.expectEqualStrings(expected, batch.rows[0].?.cells[1].value.atom.bytes);
        }
        var terminal = try query.nextBatch(1);
        defer terminal.deinit();
        try t.expect(terminal.complete and terminal.len == 0);
    }
    return job;
}

fn documentJob(init: std.process.Init, caller: c.DirectTableClient, worker: c.DirectTableClient, admin: anytype, role: u64, profile: []const u8, stage: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(init.gpa);
    defer arena.deinit();
    const allocator = arena.allocator();
    const file = try std.fmt.allocPrint(allocator, "{s}.document-job", .{profile});
    const dir = std.Io.Dir.cwd();
    if (std.mem.eql(u8, stage, "setup")) {
        (try caller.call(.initialize)).deinit();
        const store = try declare(&arena, caller, role, 92200, 92201, "document_jobs");
        const uploads = try declare(&arena, caller, role, 92213, 92214, "document_uploads");
        const settings = try caller.call(.describe);
        defer settings.deinit();
        const policy = settings.value.result.description.authority;
        const worker_role = (try admin.client.query(.{ .realm = 42, .principal = 102, .kind = .{ .authorization = .{ .kind = .identity } } }, worker.key)).body.authorization.body.identity.login_role;
        for ([_]u64{ policy.database, policy.initial_schema_authority, uploads.authorization }, [_]u64{ c.TableAuthority.connect, c.TableAuthority.usage, c.KVAuthority.read }) |id, rights|
            _ = try admin.change(.{ .grant = .{ .object = c.TableAuthority.reference(id), .grantee = worker_role, .privileges = rights } });
        _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(store.authorization), .owner = worker_role } });
        const definition = try documentDdl(init.gpa, caller, "CREATE DOCUMENT history_docs (id BIGINT PRIMARY KEY, word TEXT NOT NULL)", 92202, 92203);
        try documentInsert(init.gpa, caller, "INSERT INTO history_docs VALUES (1, 'first'), (2, '東京')", 92204, 2);
        const declared = definition.stored.declaration;
        const target: p.DocumentOperation.Partition = .{ .definition = p.Growth.current_definition, .interpretation = declared.interpretation, .partition = 0 };
        const observed = try c.DirectDocumentClient.apply(&arena, caller, .{ .guard = target });
        const acquisition: q.direct.DirectDocumentRetention.Acquisition = .{ .collection = .{ .target = target, .operation = op(caller, 92205), .max_steps = declared.limits.read_steps, .max_bytes = declared.limits.read_bytes, .page_heads = 1, .page_bytes = @min(declared.limits.read_bytes, 65536) } };
        const selected: Select.Request = .{ .name = "history_docs", .sql = "SELECT id, word FROM history_docs", .document = .{ .acquisition = acquisition, .projection = null }, .limits = .{ .rows = 40, .requests = 256, .result_bytes = 65536 } };
        const slot: Input.Slot = .{ .definition = p.Growth.current_definition, .store = store.interpretation.interpretation, .upload = uploads.interpretation.interpretation, .job = op(caller, 92206), .source = 0, .request = try selected.commitment(allocator) };
        const grant = try slot.admitSelect(caller, selected, .{ .executor = worker.connection.principal, .source = declared.interpretation, .pin = acquisition.work().identity(), .position = observed.guard.source.observed, .document_release = 92207 });
        const upload: Upload = .{ .slot = slot, .client = caller, .store = slot.upload.? };
        try upload.storeRequest(selected);
        const saved: DocumentJob = .{ .request = selected, .slot = slot, .grant = grant };
        try dir.writeFile(init.io, .{ .sub_path = file, .data = try p.Json.valueAlloc(allocator, saved) });
        const input: Input = .{ .slot = slot, .worker = worker };
        try t.expectEqual(.acquiring, try input.prepareSource(&arena, grant, acquisition));
        try t.expectError(error.InvalidTableResponse, input.acquireSource(&arena));
        return;
    }
    const saved = (try p.Json.parseFromSliceOwned(DocumentJob, allocator, try dir.readFileAlloc(init.io, file, allocator, .limited(16384)))).value;
    const input: Input = .{ .slot = saved.slot, .worker = worker };
    const logical_file = try std.fmt.allocPrint(allocator, "{s}.logical-jobs", .{profile});
    if (std.mem.eql(u8, stage, "replace")) {
        try documentInsert(init.gpa, caller, "INSERT INTO history_docs VALUES (3, 'later')", 92208, 1);
        _ = try documentDdl(init.gpa, caller, "DROP DOCUMENT history_docs", 92209, null);
        _ = try documentDdl(init.gpa, caller, "CREATE DOCUMENT history_docs (other BIGINT PRIMARY KEY)", 92210, 92211);
        const acquired = try input.acquireSource(&arena);
        try t.expectEqualDeep(saved.grant.binding.expected, acquired.source.document.receipt.position());
        var writer = try Result.Writer.open(input, saved.request, 1);
        defer writer.deinit();
        try writer.prepare();
        const original = acquired.source.document;
        var interactive = try q.direct.RetainedDocumentQuery.openOriginal(caller, original.receipt, null, saved.request.name, .{ .sql = saved.request.sql }, saved.request.limits, .{});
        defer interactive.deinit();
        var buffered = try interactive.nextBatch(1);
        defer buffered.deinit();
        try t.expectEqual(@as(u8, 1), buffered.len);
        var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
        const ref = c.TableAuthority.reference(original.authority.table);
        _ = try admin.change(.{ .transfer_object = .{ .object = ref, .owner = 0 } });
        try t.expectError(error.CatalogDenied, interactive.schemaCurrent(caller, &fields));
        try t.expectError(error.AccessDenied, writer.commit());
        _ = try admin.change(.{ .transfer_object = .{ .object = ref, .owner = role } });
        try t.expectEqualStrings("word", (try interactive.schemaCurrent(caller, &fields)).structure[1].name);
        try t.expect(!try writer.commit());
        const registration = try declareQueryQueue(&arena, caller, worker, admin, role, input.slot.store, input.slot.upload.?);
        const logical = [_]DocumentJob{
            try prepareLogicalJob(&arena, caller, worker, role, registration, .causal, 92300),
            try prepareLogicalJob(&arena, caller, worker, role, registration, .ordered, 92400),
            try prepareLogicalJob(&arena, caller, worker, role, registration, .expanded, 92500),
            try prepareLogicalJob(&arena, caller, worker, role, registration, .empty, 92600),
            try prepareLogicalJob(&arena, caller, worker, role, registration, .null_list, 92700),
        };
        try dir.writeFile(init.io, .{ .sub_path = logical_file, .data = try p.Json.valueAlloc(allocator, LogicalJobs{ .queue = registration, .jobs = logical }) });
        return;
    }
    if (!std.mem.eql(u8, stage, "recover")) return error.UnexpectedStage;
    try t.expectEqual(.complete, try q.direct.RetainedTableJob.run(worker, .{ .slot = input.slot, .connection = worker.connection, .page_rows = 1 }, saved.grant));
    try t.expectEqual(.closed, (try input.inspect(&arena)).?);
    var result = try Result.Reader.init(input);
    defer result.deinit();
    var seen = [_]bool{ false, false };
    while (true) {
        const page = try result.next(caller, allocator);
        var schema = try f.LogicalInspect.infer(allocator, page.arrow, result.workspace);
        defer schema.deinit();
        try t.expectEqualStrings("word", schema.descriptor.type.structure[1].name);
        var records = try f.LogicalInspect.decode(allocator, schema.descriptor.type, page.arrow, page.rows, result.workspace);
        defer records.deinit();
        for (records.rows) |row| {
            const key = row.cells[0].value.atom.signed;
            try t.expect(key == 1 or key == 2);
            const index: usize = @intCast(key - 1);
            try t.expect(!seen[index]);
            seen[index] = true;
            try t.expectEqualStrings(if (key == 1) "first" else "東京", row.cells[1].value.atom.bytes);
        }
        if (page.total) |total| {
            try t.expectEqual(@as(u64, 2), total);
            break;
        }
    }
    try t.expect(seen[0] and seen[1]);
    const saved_jobs = (try p.Json.parseFromSliceOwned(LogicalJobs, allocator, try dir.readFileAlloc(init.io, logical_file, allocator, .limited(65536)))).value;
    const jobs = &saved_jobs.jobs;
    const original = jobs[2].publication.?;
    var dispatched = false;
    const repeated = try q.direct.RegisteredSelect.publish(allocator, caller, original.saved, &dispatched);
    try t.expect(dispatched);
    try t.expectEqualDeep(original.receipt, try c.DirectHostValues.native(p.StreamQueue.AppendReceipt, allocator, repeated));
    var settled: usize = 0;
    for (0..1 + 2 * jobs.len) |_| {
        switch (try saved_jobs.queue.step(&arena, worker, 1)) {
            .idle => return error.IncompleteQueryResult,
            .progressed => {},
            .completed => settled += 1,
        }
    }
    try t.expectEqual(jobs.len, settled);
    try t.expectEqual(.idle, try saved_jobs.queue.step(&arena, worker, 1));
    for (jobs[0..4], [_][]const []const u8{ &.{"causal"}, &.{"ordered"}, &.{ "first", "second" }, &.{} }) |job, expected| {
        const completed: Input = .{ .slot = job.slot, .worker = worker };
        try t.expectEqual(.closed, (try completed.inspect(&arena)).?);
        var logical = try Result.Reader.init(completed);
        defer logical.deinit();
        var seen_rows: usize = 0;
        while (true) {
            const page = try logical.next(caller, allocator);
            try t.expect(page.arrow.len > 0 and page.rows <= 1);
            var schema = try f.LogicalInspect.infer(allocator, page.arrow, logical.workspace);
            defer schema.deinit();
            try t.expectEqualStrings("enabled", schema.descriptor.type.structure[0].name);
            try t.expectEqualStrings("label", schema.descriptor.type.structure[1].name);
            var records = try f.LogicalInspect.decode(allocator, schema.descriptor.type, page.arrow, page.rows, logical.workspace);
            defer records.deinit();
            for (records.rows) |row| {
                try t.expect(seen_rows < expected.len and row.cells[0].value.atom.boolean);
                try t.expectEqualStrings(expected[seen_rows], row.cells[1].value.atom.bytes);
                if (job.request.document.?.projection.?.expand != null) {
                    try t.expectEqualSlices(u8, &@as([16]u8, @splat(9)), row.cells[2].value.atom.bytes);
                    try t.expectEqual(1, row.cells[3].value.atom.unsigned);
                    try t.expectEqual(2 + seen_rows * 2, row.cells[4].value.atom.unsigned);
                }
                seen_rows += 1;
            }
            if (page.total) |total| {
                try t.expectEqual(expected.len, total);
                try t.expectEqual(expected.len, seen_rows);
                break;
            }
            try t.expect(page.rows != 0);
        }
    }
    const rejected = jobs[4];
    const pinned: Input = .{ .slot = rejected.slot, .worker = worker };
    const authority = (try pinned.receipt(&arena)).retained.document.authority;
    const proof = try Result.Access.status(caller, rejected.slot, &.{.{ .authority = authority, .kind = .document }});
    const binding: q.direct.RetainedTableJob.Binding = .{ .slot = rejected.slot, .connection = worker.connection };
    for (0..2) |_| {
        try t.expectEqual(.rejected, try q.direct.RetainedTableJob.run(worker, binding, rejected.grant));
        var reader = try Result.Reader.init(pinned);
        defer reader.deinit();
        const status = try reader.inspectSigned(proof);
        try t.expectEqual(.rejected, status.phase);
        try t.expectEqual(.expansion_null, status.failure.?);
        try t.expectError(error.QueryRejected, reader.next(caller, allocator));
        try t.expectEqual(.closed, (try pinned.inspect(&arena)).?);
    }
}

fn declare(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, role: u64, object: u64, operation: u64, name: []const u8) !c.DirectKV.Definition {
    return declareTyped(arena, client, role, object, operation, name, .{ .value_type = .binary, .nullable = false });
}
fn declareTyped(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, role: u64, object: u64, operation: u64, name: []const u8, spec: c.storage.KVDeclaration.Spec) !c.DirectKV.Definition {
    const declaration = try KV.prepareDeclaration(arena.allocator(), .{ .binding = .{ .definition = p.Growth.current_definition, .identity = op(client, operation), .target = .{ .scope = client.connection.scope, .branch = 1, .object = object }, .action = .create, .expected_definition = null, .expected_data = null, .intent = undefined }, .namespace = 1, .name = try .init(name), .action = .{ .create = .{ .owner = role, .spec = spec } } });
    _ = try KV.apply(arena, client, .{ .declaration = .{ .declaration = declaration, .command = .admit, .steps = 1 } });
    try t.expect((try KV.apply(arena, client, .{ .declaration = .{ .declaration = declaration, .command = .execute, .steps = 64 } })).declaration.operation == .committed);
    return (try KV.apply(arena, client, .{ .observe = declaration.binding.target })).definition;
}

/// Run in a separate process with the original requester and its saved source
/// policy references. This path opens neither the worker store nor its key.
fn requesterRead(init: std.process.Init, client: c.DirectTableClient, profile: []const u8) !void {
    const allocator = init.arena.allocator();
    const dir = std.Io.Dir.cwd();
    const original_path = try std.fmt.allocPrint(allocator, "{s}.result", .{profile});
    const original = (try p.Json.parseFromSliceOwned(PublicResult, allocator, try dir.readFileAlloc(init.io, original_path, allocator, .limited(8192)))).value;
    const address = try dir.readFileAlloc(init.io, try std.fmt.allocPrint(allocator, "{s}.result-url", .{profile}), allocator, .limited(128));
    var service = c.client.Client.init(init.gpa, init.io, address);
    defer service.deinit();
    service.timeout_ms = 30000;
    var viewer = client;
    viewer.key = try p.Ed25519.KeyPair.generateDeterministic(@splat(59));
    const API = q.direct.RetainedResultService;
    var cursor: Result.Access.Cursor = .{};
    const workspace = try allocator.alloc(u8, f.LogicalArrow.working_bytes);
    const grant = try Result.Access.read(viewer, original.slot, cursor, original.authority, .table);
    var request_value: API.Request = .{ .slot = original.slot, .access = grant, .action = .cancel };
    try t.expectError(error.AccessDenied, request_value.send(&service));
    request_value.action = .status;
    try t.expectError(error.AccessDenied, request_value.send(&service));
    const status_proof = try Result.Access.status(viewer, original.slot, &.{.{ .authority = original.authority, .kind = .table }});
    request_value.access = status_proof;
    const observed = try request_value.send(&service);
    defer observed.deinit();
    try t.expectEqual(.complete, observed.value.outcome.phase);
    request_value.access = grant;
    request_value.action = .{ .read = cursor };
    request_value.access.signature[0] ^= 1;
    if (request_value.send(&service)) |response| {
        response.deinit();
        return error.InvalidSignatureAccepted;
    } else |_| {}
    var reader: API.Reader = .{ .slot = original.slot, .sources = .{ .single = .{ .authority = original.authority, .kind = .table } } };
    var basis: ?[32]u8 = null;
    while (true) {
        const page = try reader.next(viewer, &service, allocator, workspace);
        const bytes = page.arrow;
        if (basis) |expected| try t.expectEqual(expected, page.basis);
        basis = page.basis;
        if (cursor.done) {
            try t.expectEqual(@as(usize, 0), bytes.len);
            try t.expectEqual(@as(u64, 2), page.total.?);
            break;
        }
        try t.expect(page.rows == 1 or (page.rows == 0 and page.total == 2));
        var inferred = try f.LogicalInspect.infer(allocator, bytes, workspace);
        defer inferred.deinit();
        var batch = try f.LogicalInspect.decode(allocator, inferred.descriptor.type, bytes, page.rows, workspace);
        defer batch.deinit();
        try t.expectEqual(@as(usize, page.rows), batch.rows.len);
        for (batch.rows) |row| try t.expectEqual(@as(i128, cursor.rows), row.cells[0].value.atom.signed);
        cursor = reader.cursor;
    }
    // The saved grant still selects the original first page. The reader
    // advanced its own cursor, leaving this independent request untouched.
    request_value.access = grant;
    const first_again = try request_value.send(&service);
    defer first_again.deinit();
    try t.expectEqual(.page, std.meta.activeTag(first_again.value.outcome));
    request_value.action = .{ .read = cursor };
    try t.expectError(error.AccessDenied, request_value.send(&service));
    request_value.action = .cancel;
    request_value.access = try Result.Access.cancel(viewer, original.slot, original.authority.database);
    const already = try request_value.send(&service);
    defer already.deinit();
    try t.expectEqual(.complete, already.value.outcome.phase);
}

fn declareQueryQueue(arena: *std.heap.ArenaAllocator, publisher: c.DirectTableClient, worker: c.DirectTableClient, admin: anytype, role: u64, store: d.Definition, upload: d.Definition) !QueryQueue {
    const object = 91705;
    const intent: c.DirectLog.Intent = .{ .kind = .queue, .namespace = 1, .name = try .init("retained_selects"), .action = .{ .create = .{
        .owner = role,
        .schema = QueryQueue.schema(object),
        .configuration = .{ .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 }, .retention = .{ .max_age_ms = null }, .policy = .{ .queue = .{ .ordering = .unordered, .key_column = null, .lease_ms = 300000, .maximum_lease_ms = 300000, .maximum_attempts = 5, .backoff = .{ .initial_ms = 10, .maximum_ms = 1000, .multiplier = 2 }, .dead_letter = null } } },
        .limits = .{ .append_rows = 8, .append_bytes = 65536, .claim_rows = 1, .read_rows = 8, .read_bytes = 65536, .active_leases = 8, .waiters = 8, .timer_steps = 8 },
    } } };
    const declaration: c.DirectLog.Request = .{ .intent = intent, .binding = .{ .definition = p.Growth.current_definition, .identity = op(publisher, 91989), .target = .{ .scope = publisher.connection.scope, .branch = 1, .object = object }, .action = .create, .expected_definition = null, .expected_data = null, .intent = try intent.digest(arena.allocator()) } };
    _ = try c.DirectLogClient.apply(arena, publisher, .{ .admit = declaration });
    const completed = (try c.DirectLogClient.apply(arena, publisher, .{ .operation = .{ .binding = declaration.binding, .command = .execute, .steps = 16 } })).operation.operation;
    try t.expectEqual(.complete, completed.phase);
    const resource = completed.resulting.?;
    const worker_role = (try admin.client.query(.{ .realm = worker.connection.scope.realm, .principal = worker.connection.principal, .kind = .{ .authorization = .{ .kind = .identity } } }, worker.key)).body.authorization.body.identity.login_role;
    _ = try admin.change(.{ .grant = .{ .object = c.TableAuthority.reference(resource.properties.authorization), .grantee = worker_role, .privileges = c.LogAuthority.inspect | c.LogAuthority.read | c.LogAuthority.acquire | c.LogAuthority.settle } });
    return .{ .connection = worker.connection, .queue = .{ .definition = p.Growth.current_definition, .interpretation = resource.stored.declaration.interpretation, .partition = 0 }, .store = store, .upload = upload, .lease_ms = 300000, .page_rows = 1 };
}

/// Provision an independent finite SQL requester and registered Queue worker.
fn exampleSource(init: std.process.Init, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, worker: c.DirectTableClient, admin: anytype, role: u64, profile: []const u8, kind: []const u8, comptime tables: type) !void {
    const a = arena.allocator();
    const path = try std.fmt.allocPrint(a, "{s}.example-intent", .{profile});
    if (std.mem.eql(u8, kind, "revoke")) {
        const wire = try std.Io.Dir.cwd().readFileAlloc(init.io, path, a, .limited(65536));
        const frozen = (try std.json.parseFromSlice(struct { authority: c.DirectReadAuthority }, a, wire, .{ .ignore_unknown_fields = true })).value;
        _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(frozen.authority.table), .owner = 0 } });
        return;
    }

    (try client.call(.initialize)).deinit();
    const store = try declare(arena, client, role, 91701, 91810, "query_inputs");
    const upload = try declare(arena, client, role, 91703, 91840, "query_uploads");
    const description = try client.call(.describe);
    defer description.deinit();
    const policy = description.value.result.description.authority;
    const worker_role = (try admin.client.query(.{ .realm = worker.connection.scope.realm, .principal = worker.connection.principal, .kind = .{ .authorization = .{ .kind = .identity } } }, worker.key)).body.authorization.body.identity.login_role;
    for ([_]u64{ policy.database, policy.initial_schema_authority, upload.authorization }, [_]u64{ c.TableAuthority.connect, c.TableAuthority.usage, c.KVAuthority.read }) |id, privilege|
        _ = try admin.change(.{ .grant = .{ .object = c.TableAuthority.reference(id), .grantee = worker_role, .privileges = privilege } });
    _ = try admin.change(.{ .transfer_object = .{ .object = c.TableAuthority.reference(store.authorization), .owner = worker_role } });
    var registration = try declareQueryQueue(arena, client, worker, admin, role, store.interpretation.interpretation, upload.interpretation.interpretation);
    registration.page_rows = 4;
    const pin = op(client, 92301);
    var selected: Select.Request = .{ .name = undefined, .sql = undefined, .limits = request.limits };
    var source: d.Definition = undefined;
    var position: d.Position = undefined;
    var authority: c.DirectReadAuthority = .{ .database = policy.database, .schema = policy.initial_schema_authority, .table = undefined };
    var release: ?u64 = null;
    if (std.mem.eql(u8, kind, "table")) {
        try originalTable(a, client, role, tables);
        const found = try client.call(.{ .lookup = .{ .namespace = 1, .name = "samples" } });
        defer found.deinit();
        source = found.value.result.lookup.?.interpretation.interpretation;
        const observed = try client.call(.{ .observe = .{ .namespace = 1, .interpretation = source, .rows = null } });
        defer observed.deinit();
        authority = observed.value.result.observation.authority;
        position = observed.value.result.observation.definition.position;
        selected = request;
    } else if (std.mem.eql(u8, kind, "kv")) {
        const kv = try declare(arena, client, role, 91704, 91890, "sample_kv");
        source = kv.interpretation.interpretation;
        const empty: KV.BinaryRow = .{ .bytes = null, .revision = null };
        for (0..41) |i| {
            const key = try std.fmt.allocPrint(a, "sample/{d:0>2}", .{i});
            try KV.commitBinaryRows(arena, client, source, "transit.example.prefix.v1", &.{empty.put(key, "東京")});
        }
        try KV.commitBinaryRows(arena, client, source, "transit.example.prefix.v1", &.{empty.put("outside", "excluded")});
        const frozen = (try KV.apply(arena, client, .{ .observe = source.object })).definition;
        authority.table = frozen.authorization;
        position = frozen.position;
        selected.name = "sample_kv";
        selected.sql = "SELECT * FROM sample_kv";
        selected.prefix = try w.Binary.encode(a, "sample/");
    } else if (std.mem.eql(u8, kind, "document")) {
        const creation = try documentDdl(a, client, "CREATE DOCUMENT items (id BIGINT PRIMARY KEY, word TEXT NOT NULL)", 92202, 92203);
        for (0..12) |i| {
            const statement = try std.fmt.allocPrint(a, "INSERT INTO items VALUES ({d}, '東京')", .{i});
            try documentInsert(a, client, statement, 92400 + i, 1);
        }
        const declared = creation.stored.declaration;
        source = declared.interpretation;
        authority.table = creation.properties.authorization;
        const partition: p.DocumentOperation.Partition = .{ .definition = p.Growth.current_definition, .interpretation = source, .partition = 0 };
        position = (try c.DirectDocumentClient.apply(arena, client, .{ .guard = partition })).guard.source.observed;
        selected.name = "items";
        selected.sql = "SELECT id, word FROM items";
        selected.document = .{ .acquisition = .{ .collection = .{ .target = partition, .operation = pin, .max_steps = declared.limits.read_steps, .max_bytes = declared.limits.read_bytes, .page_heads = 1, .page_bytes = @min(declared.limits.read_bytes, 65536) } }, .projection = null };
        release = 92303;
    } else return error.InvalidQuerySource;
    const intent = .{ .definition = p.Growth.current_definition, .connection = client.connection, .registration = registration, .statement = selected, .source = source, .position = position, .authority = authority, .job = op(client, 92300), .pin = pin, .enqueue = op(client, 92302), .document_release = release };
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = try p.Json.valueAlloc(a, intent) });
}
