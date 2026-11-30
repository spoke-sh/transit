//! One registered Queue cursor activates finite retained SELECTs. The original
//! job owns its input, output and closure across redelivery and host replacement.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const p = q.protocol;
const Select = q.RetainedTableSelect;
const d = p.DataLifecycle;
const Queue = c.DirectQueueClient;
const KV = c.DirectKVClient;
const max_record = 16 * 1024;
const Self = @This();

connection: c.DirectTableProtocol.Connection,
queue: p.StreamQueue.Partition,
store: d.Definition,
upload: d.Definition,
lease_ms: u64,
page_rows: u8,

pub const Request = struct {
    slot: q.RetainedTableInput.Slot,
    admission: c.DirectReadDelegation,
    vector: ?q.RetainedTableJob.VectorAdmission = null,

    pub fn jsonStringify(self: Request, out: anytype) !void {
        try out.beginObject();
        try out.objectField("slot");
        try q.protocol.Json.write(self.slot, out);
        try out.objectField("admission");
        try q.protocol.Json.write(self.admission, out);
        if (self.vector) |value| {
            try out.objectField("vector");
            try q.protocol.Json.write(value, out);
        }
        try out.endObject();
    }

    pub fn validate(self: Request, registration: Self, publisher: d.Operation, scratch: std.mem.Allocator) !void {
        try publisher.validate();
        const purpose = try self.slot.purpose();
        if (self.admission.binding.executor != registration.connection.principal or !std.meta.eql(self.slot.store, registration.store) or !std.meta.eql(self.slot.upload, @as(?d.Definition, registration.upload)) or
            self.slot.job.principal != publisher.principal or !std.meta.eql(self.slot.job.scope, publisher.scope) or
            !std.meta.eql(self.admission.binding.purpose, purpose) or self.admission.binding.connection.principal != publisher.principal)
            return error.QueryIdentityMismatch;
        try self.admission.validate(scratch);
        if (self.vector) |vector| {
            if (vector.members.len != q.fuze.Relational.max_sources or self.slot.source != 0 or
                !std.meta.eql(vector.members[0].grant, self.admission)) return error.QueryIdentityMismatch;
            try vector.access.guard.validate();
            if (vector.access.guard.subject != .signed or !std.meta.eql(vector.access.guard.subject.signed, self.admission.proof)) return error.QueryIdentityMismatch;
            for (vector.members, 0..) |member, i| {
                var slot = self.slot;
                slot.source = @intCast(i);
                if (!std.meta.eql(member.grant.binding.connection, self.admission.binding.connection) or
                    member.grant.binding.executor != registration.connection.principal or
                    !std.meta.eql(member.grant.binding.purpose, try slot.purpose())) return error.QueryIdentityMismatch;
                if (member.grant.proof.claim.credential_epoch != self.admission.proof.claim.credential_epoch or
                    member.document != null or member.grant.binding.document != null) return error.QueryIdentityMismatch;
                for (vector.members[0..i]) |earlier| if (std.meta.eql(earlier.grant.binding.owner, member.grant.binding.owner)) return error.QueryNamespaceInUse;
                try member.grant.validate(scratch);
            }
        }
    }
};

const Pending = struct { claim: p.StreamQueue.ClaimReceipt, settlement: p.StreamQueue.Settlement };
const Head = struct { registration: Self, round: u64, pending: ?Pending = null };
const columns = [_]c.fuze.TableSchema.Column{.{ .id = 1, .name = "request", .type = .binary, .nullable = false }};
pub fn schema(object: u64) c.fuze.TableSchema.Schema {
    return .{ .object = object, .revision = 1, .next_column = 2, .columns = &columns, .primary_key = &.{} };
}

pub fn validate(self: Self) !void {
    try self.connection.validate();
    try self.queue.validate();
    try self.store.validate();
    try self.upload.validate();
    for ([_]d.Object{ self.queue.interpretation.object, self.store.object, self.upload.object }) |o| try self.connection.object(o);
    if (std.meta.eql(self.store.object, self.upload.object) or self.lease_ms == 0 or self.page_rows == 0 or self.page_rows > q.DirectTableQuery.Batch.max_rows) return error.InvalidQueryRequest;
}

pub const TableSelection = struct {
    definition: p.Growth.Definition,
    namespace: u64,
    table: d.Definition,
    job: d.Operation,
    pin: d.Operation,
};
pub const Prepared = struct { request: Request, authority: c.DirectReadAuthority };

/// Observe the exact declared Table and its current authorization in one read.
/// Save the signed admission before uploading or publishing the job.
pub fn prepareTable(self: Self, allocator: std.mem.Allocator, publisher: c.DirectTableClient, selection: TableSelection, statement: q.RetainedTableSelect.Request) !Prepared {
    try self.validate();
    if (statement.vector != null or statement.prefix != null or statement.document != null or publisher.transaction != null) return error.InvalidQueryRequest;
    const observed = try publisher.call(.{ .observe = .{ .namespace = selection.namespace, .interpretation = selection.table, .rows = null } });
    defer observed.deinit();
    return self.admitTable(allocator, publisher, selection, statement, observed.value.result.observation);
}

pub const BoundSelect = struct {
    source_schema: [32]u8,
    second: ?struct { authority: c.DirectReadAuthority, schema: [32]u8 } = null,
    statement: Select.Request,
    prepared: Prepared,
};

/// Bind the caller's prepared operands to the frontier used in the same
/// admission. Returning this value performs no upload, enqueue or pin operation.
/// The caller owns the encoded plan and name in output.
pub fn prepareBoundTable(self: Self, output: std.mem.Allocator, publisher: c.DirectTableClient, selection: TableSelection, template: *const q.DirectTablePrepared, values: []const ?q.fuze.Types.Values.Atom, limits: q.DirectTableQuery.Limits) !BoundSelect {
    try self.validate();
    try limits.validate();
    if (publisher.transaction != null or template.binding.catalog != null or template.view != null or template.projection != null) return error.UnsupportedCapturedSource;
    if (!std.meta.eql(template.binding.connection, publisher.connection) or template.binding.namespace != selection.namespace or
        !std.meta.eql(template.binding.interpretation.interpretation, selection.table)) return error.QueryIdentityMismatch;
    const observed = try publisher.call(.{ .observe = .{ .namespace = selection.namespace, .interpretation = selection.table, .rows = null } });
    defer observed.deinit();
    const current = observed.value.result.observation;
    const allocator = publisher.allocator;
    const bytes = try current.definition.schema.decode(allocator, q.fuze.TableSchema.max_bytes);
    defer allocator.free(bytes);
    var decoded = try q.fuze.TableSchema.decode(allocator, bytes);
    defer decoded.deinit();
    const basis = try Select.Statement.basis(selection.table, current.definition.position, selection.pin);
    var compiled = try template.instantiate(allocator, publisher.connection, current.definition.interpretation, decoded.schema, basis, values, null);
    defer compiled.deinit();
    var buffer: [q.fuze.LogicalPlanCodec.max_bytes]u8 = undefined;
    const plan = try c.DirectTableProtocol.Binary.encode(output, try q.fuze.LogicalPlanCodec.encode(compiled.plan, &buffer));
    errdefer output.free(plan.base64);
    const name = try output.dupe(u8, compiled.name);
    errdefer output.free(name);
    const statement: Select.Request = .{ .name = name, .plan = plan, .limits = limits };
    return .{ .source_schema = try compiled.plan.schema.fingerprint(), .statement = statement, .prepared = try self.admitTable(allocator, publisher, selection, statement, current) };
}

/// Freeze the prepared row projection and its parameters before the worker
/// acquires the original Document collection. The release has its own identity.
pub fn prepareBoundDocument(self: Self, output: std.mem.Allocator, publisher: c.DirectTableClient, template: *const q.DirectDocumentSelect, job: d.Operation, pin: d.Operation, release: d.Operation, values: []const ?q.fuze.Types.Values.Atom, limits: q.DirectTableQuery.Limits) !BoundSelect {
    try self.validate();
    try limits.validate();
    if (publisher.transaction != null) return error.UnsupportedCapturedSource;
    if (!std.meta.eql(template.connection, publisher.connection)) return error.QueryIdentityMismatch;
    try publisher.connection.owner(release);
    if (std.meta.eql(release, job) or std.meta.eql(release, pin)) return error.QueryIdentityMismatch;
    const metadata = try publisher.call(.{ .document_tree_lookup = .{ .namespace = template.namespace, .name = template.template.name } });
    defer metadata.deinit();
    const definition = metadata.value.result.document_tree_lookup orelse return error.TableNotFound;
    if (!std.meta.eql(template.definition, definition.declaration)) return error.CatalogDefinitionChanged;
    const allocator = publisher.allocator;
    var owned = try c.DirectDocumentTreeProtocol.decodeMetadata(allocator, publisher.connection, definition);
    defer owned.deinit();
    const row_schema = owned.definition.schema;
    const declared = definition.declaration.stored.declaration;
    const target: p.DocumentOperation.Partition = .{ .definition = p.Growth.current_definition, .interpretation = declared.interpretation, .partition = 0 };
    const observed = try q.DirectDocumentRetention.call(publisher, .{ .observe = target });
    defer observed.deinit();
    const current = observed.value.result.document_data.observation;
    const position = current.guard.source.observed;
    const basis = try Select.Statement.basis(declared.interpretation, position, pin);
    var fields: [q.fuze.TableSchema.max_columns]q.fuze.Types.Field = undefined;
    var compiled = try template.template.instantiate(allocator, template.template.name, try row_schema.rowType(&fields), declared.interpretation.digest, basis, values, null);
    defer compiled.deinit();
    compiled.plan.collations = .fromTable(row_schema);
    var buffer: [q.fuze.LogicalPlanCodec.max_bytes]u8 = undefined;
    const plan = try c.DirectTableProtocol.Binary.encode(output, try q.fuze.LogicalPlanCodec.encode(compiled.plan, &buffer));
    errdefer output.free(plan.base64);
    const name = try output.dupe(u8, template.template.name);
    errdefer output.free(name);
    const acquisition: q.DirectDocumentRetention.Acquisition = .{ .collection = .{ .target = target, .operation = pin, .max_steps = declared.limits.read_steps, .max_bytes = declared.limits.read_bytes, .page_heads = p.DocumentOperation.Read.Collection.max_page_heads, .page_bytes = @min(declared.limits.read_bytes, 65536) } };
    const statement: Select.Request = .{ .name = name, .plan = plan, .limits = limits, .document = .{ .acquisition = acquisition, .projection = null } };
    const slot: q.RetainedTableInput.Slot = .{ .definition = p.Growth.current_definition, .store = self.store, .upload = self.upload, .job = job, .source = 0, .request = try statement.commitment(allocator) };
    const grant = try slot.admitSelect(publisher, statement, .{ .source = declared.interpretation, .position = position, .executor = self.connection.principal, .pin = pin, .document_release = release.operation });
    return .{ .source_schema = try compiled.plan.schema.fingerprint(), .statement = statement, .prepared = .{ .request = .{ .slot = slot, .admission = grant }, .authority = current.authority } };
}

pub const RevisionSelection = struct {
    read: p.DocumentOperation.Read.Request,
    expected: d.Position,
    projection: q.DirectDocumentRetention.Projection,
    dialect: q.fuze.Sql.Dialect = .transit,
    job: d.Operation,
    release: d.Operation,
    name: []const u8,
    sql: []const u8,
    limits: q.DirectTableQuery.Limits,
};

/// Bind SQL operands and signed input eligibility to the caller's original
/// revision. Preparation leaves the pin, upload and Queue publication to their
/// ordinary owners. The returned request belongs to the output arena.
pub fn prepareRevision(self: Self, output: *std.heap.ArenaAllocator, publisher: c.DirectTableClient, selection: RevisionSelection, values: []const ?q.fuze.Types.Values.Atom) !BoundSelect {
    try self.validate();
    try selection.limits.validate();
    if (publisher.transaction != null) return error.UnsupportedCapturedSource;
    const read = selection.read;
    try read.validate();
    const source = read.target.partition.interpretation;
    try publisher.connection.object(source.object);
    try publisher.connection.owner(selection.job);
    try publisher.connection.owner(read.operation);
    try publisher.connection.owner(selection.release);
    if (read.through_revision != read.from_revision or std.meta.eql(selection.job, read.operation) or
        std.meta.eql(selection.release, selection.job) or std.meta.eql(selection.release, read.operation)) return error.QueryIdentityMismatch;
    _ = try c.TableAuthority.Name.init(selection.name);
    const allocator = publisher.allocator;
    var fields = try selection.projection.decode(allocator);
    defer fields.deinit();
    const basis = try Select.Statement.basis(source, selection.expected, read.operation);
    var template = try q.fuze.LogicalPrepared.initDialect(allocator, selection.sql, selection.name, fields.type, basis, null, selection.dialect);
    defer template.deinit();
    var compiled = try template.bind(allocator, selection.name, fields.type, basis, values, null);
    defer compiled.deinit();
    const observed = try q.DirectDocumentRetention.call(publisher, .{ .read_eligibility = .{ .work = .{ .read = read }, .expected = selection.expected } });
    defer observed.deinit();
    const eligibility = observed.value.result.document_data.read_eligibility;
    switch (eligibility.state) {
        .unavailable => return error.SourceChanged,
        .waiting => return error.IncompleteSource,
        .eligible, .original => {},
    }
    const a = output.allocator();
    var buffer: [q.fuze.LogicalPlanCodec.max_bytes]u8 = undefined;
    const statement: Select.Request = .{
        .name = try a.dupe(u8, selection.name),
        .plan = try c.DirectTableProtocol.Binary.encode(a, try q.fuze.LogicalPlanCodec.encode(compiled.plan, &buffer)),
        .limits = selection.limits,
        .document = .{ .acquisition = .{ .revision = read }, .projection = try c.client.LocalEndpoint.clone(a, selection.projection) },
    };
    const slot: q.RetainedTableInput.Slot = .{ .definition = p.Growth.current_definition, .store = self.store, .upload = self.upload, .job = selection.job, .source = 0, .request = try statement.commitment(allocator) };
    const grant = try slot.admitSelect(publisher, statement, .{ .source = source, .position = selection.expected, .executor = self.connection.principal, .pin = read.operation, .document_release = selection.release.operation });
    return .{ .source_schema = try fields.type.fingerprint(), .statement = statement, .prepared = .{ .request = .{ .slot = slot, .admission = grant }, .authority = eligibility.authority } };
}

/// Each joined input has its own exact frontier and pin operation. The upload
/// binds ordered names, operands and budgets before the publisher enqueues it.
pub fn prepareBoundTables(self: Self, output: std.mem.Allocator, publisher: c.DirectTableClient, template: *const q.DirectRelationalCompilation, sql: []const u8, values: []const ?q.fuze.Types.Values.Atom, job: d.Operation, pins: [2]d.Operation, options: q.DirectRelationalQuery.Options) !BoundSelect {
    try self.validate();
    try publisher.connection.owner(job);
    try template.validate(publisher);
    if (publisher.transaction != null or template.catalog != null or template.syntax.targets.len != 2 or options.consistency != .per_resource_snapshot_vector) return error.UnsupportedCapturedSource;
    const Vector = q.DirectRelationalQuery.VectorRequest;
    const sources = try output.alloc(Vector.Source, 2);
    const members = try output.alloc(q.RetainedTableInput.Admission, 2);
    var authorities: [2]c.DirectReadAuthority = undefined;
    var positions: [2]d.Position = undefined;
    var schemas: [2][32]u8 = undefined;
    for (template.syntax.targets, sources, 0..) |target, *source, i| {
        const binding = template.bindings[i];
        try publisher.connection.owner(pins[i]);
        if (std.meta.eql(job, pins[i]) or std.meta.eql(pins[0], pins[1])) return error.QueryIdentityMismatch;
        if (template.streams[i] != null or template.projections[i] != null or binding.interpretation.kind != .table) return error.UnsupportedCapturedSource;
        const response = try publisher.call(.{ .observe = .{ .namespace = binding.namespace, .interpretation = binding.interpretation.interpretation, .rows = null } });
        defer response.deinit();
        const current = response.value.result.observation;
        if (!std.mem.eql(u8, current.definition.name.slice(), target.name) or !std.meta.eql(current.definition.interpretation, binding.interpretation)) return error.SourceChanged;
        source.* = .{ .name = current.definition.name, .schema = if (target.schema) |name| try .init(name) else null };
        authorities[i] = current.authority;
        positions[i] = current.definition.position;
        schemas[i] = binding.interpretation.schema_fingerprint;
    }
    if (template.parameterTypes().len != values.len) return error.ParameterCountMismatch;
    const operands = try output.alloc(Vector.Operand, values.len);
    var bytes: [q.fuze.TableSchema.max_bytes]u8 = undefined;
    for (operands, values, template.parameterTypes()) |*operand, value, kind| {
        const cell: q.fuze.Types.Values.Cell = if (value) |atom| .{ .value = .{ .atom = atom } } else .null;
        operand.* = try .encode(output, try q.fuze.Types.Codec.encode(cell, .{ .name = "", .type = kind, .nullable = true }, &bytes));
    }
    const selection: Vector.Selection = .{ .sources = sources, .operands = operands, .options = options };
    const statement: Select.Request = .{ .name = sources[0].name.slice(), .sql = try output.dupe(u8, sql), .limits = selection.limits(), .vector = selection };
    const first: q.RetainedTableInput.Slot = .{ .definition = p.Growth.current_definition, .store = self.store, .upload = self.upload, .job = job, .source = 0, .request = try statement.commitment(output) };
    for (members, 0..) |*member, i| {
        var slot = first;
        slot.source = @intCast(i);
        member.* = .{ .grant = try c.DirectReadDelegation.prepare(publisher, .{ .definition = first.definition, .connection = publisher.connection, .executor = self.connection.principal, .interpretation = template.bindings[i].interpretation.interpretation, .expected = positions[i], .selection = .exact, .owner = pins[i], .retention = .snapshot, .purpose = try slot.purpose() }) };
    }
    const subject: p.Authorization.Subject = .{ .signed = members[0].grant.proof };
    const first_guard = try authorities[0].readGuard(subject, .table);
    const access = try q.RetainedTableInput.Vector.Access.sign(publisher, try first_guard.merge(try authorities[1].readGuard(subject, .table)));
    return .{ .statement = statement, .source_schema = schemas[0], .second = .{ .schema = schemas[1], .authority = authorities[1] }, .prepared = .{ .authority = authorities[0], .request = .{ .slot = first, .admission = members[0].grant, .vector = .{ .members = members, .access = access } } } };
}

fn admitTable(self: Self, allocator: std.mem.Allocator, publisher: c.DirectTableClient, selection: TableSelection, statement: Select.Request, current: c.DirectTableProtocol.Current) !Prepared {
    if (!std.mem.eql(u8, current.definition.name.slice(), statement.name)) return error.QueryIdentityMismatch;
    const slot: q.RetainedTableInput.Slot = .{ .definition = selection.definition, .store = self.store, .upload = self.upload, .job = selection.job, .source = 0, .request = try statement.commitment(allocator) };
    const grant = try slot.admitSelect(publisher, statement, .{ .source = selection.table, .position = current.definition.position, .executor = self.connection.principal, .pin = selection.pin });
    return .{ .request = .{ .slot = slot, .admission = grant }, .authority = current.authority };
}

/// Reopen the saved upload and enqueue with the same original operation. No
/// source lookup or new admission occurs when the publisher is replaced.
pub fn submitSelect(self: Self, arena: *std.heap.ArenaAllocator, publisher: c.DirectTableClient, identity: d.Operation, request: Request, statement: q.RetainedTableSelect.Request) !p.StreamQueue.AppendReceipt {
    try self.validate();
    try publisher.connection.owner(identity);
    try publisher.connection.object(self.queue.interpretation.object);
    try request.validate(self, identity, arena.allocator());
    if (publisher.transaction != null or
        !std.meta.eql(request.admission.binding.connection, publisher.connection) or request.admission.binding.executor != self.connection.principal or
        !std.meta.eql(request.slot.request, try statement.commitment(arena.allocator()))) return error.QueryIdentityMismatch;
    if (request.vector) |vector| {
        try vector.requireSelection(statement);
        try vector.access.check(publisher.authority, publisher.connection);
    } else try statement.requireSource(request.admission);
    const upload: q.RetainedSelectUpload = .{ .client = publisher, .store = self.upload, .slot = request.slot };
    try upload.storeRequest(statement);
    return self.appendValidated(arena, publisher, identity, request);
}

fn operation(self: Self, round: u64, comptime purpose: []const u8) !d.Operation {
    const digest = try p.Json.hashBounded("transit.query.queue." ++ purpose ++ ".v1", .{ self, round }, max_record);
    return .{ .scope = self.connection.scope, .principal = self.connection.principal, .operation = std.mem.readInt(u64, digest[0..8], .big) | 1 };
}
fn claimFor(self: Self, round: u64) !p.StreamQueue.Claim {
    return .{ .target = self.queue, .operation = try self.operation(round, "claim"), .maximum = 1, .lease_ms = self.lease_ms, .predicate = null };
}

pub fn enqueue(self: Self, arena: *std.heap.ArenaAllocator, publisher: c.DirectTableClient, identity: d.Operation, request: Request) !p.StreamQueue.AppendReceipt {
    try self.validate();
    try publisher.connection.object(self.queue.interpretation.object);
    if (publisher.connection.principal != identity.principal) return error.QueryIdentityMismatch;
    try request.validate(self, identity, arena.allocator());
    return self.appendValidated(arena, publisher, identity, request);
}

fn appendValidated(self: Self, arena: *std.heap.ArenaAllocator, publisher: c.DirectTableClient, identity: d.Operation, request: Request) !p.StreamQueue.AppendReceipt {
    const bytes = try p.Json.valueAllocBounded(arena.allocator(), request, max_record);
    const cells = [_]c.fuze.Types.Values.Cell{.{ .value = .{ .atom = .{ .bytes = bytes } } }};
    const buffer = try arena.allocator().alloc(u8, max_record + 1024);
    const payload = try c.storage.LogBatch.encode(schema(self.queue.interpretation.object.object), identity, .queue, &.{.{ .cells = &cells }}, buffer);
    const append: p.StreamQueue.Append = .{ .target = self.queue, .operation = identity, .kind = .queue, .producer = null, .rows = 1, .payload = c.storage.LogBatch.content(payload) };
    const response = try Queue.applyAfterReplay(arena, publisher, .{ .mutate = .{ .work = .{ .enqueue = append }, .payload = payload } });
    if (response != .operation or response.operation == null or response.operation.? != .enqueue) return error.QueryQueueUnresolved;
    try response.operation.?.enqueue.requireAppend(append);
    return response.operation.?.enqueue;
}

fn cursorKey(self: Self) ![32]u8 {
    // A different deployment bound to this cursor must inspect the original
    // configuration before it can touch accepted work.
    return p.Json.hashBounded("transit.query.queue.cursor.v1", .{ self.connection, self.store.object, self.queue.interpretation.object, self.queue.partition }, max_record);
}

fn load(self: Self, arena: *std.heap.ArenaAllocator, worker: c.DirectTableClient) !struct { KV.BinaryRow, Head } {
    try self.validate();
    if (!std.meta.eql(worker.connection, self.connection)) return error.QueryIdentityMismatch;
    const row = try KV.readBinaryRow(arena, worker, self.store, &try self.cursorKey());
    const raw = row.bytes orelse return .{ row, .{ .registration = self, .round = 1 } };
    if (raw.len > max_record) return error.InvalidQueryRecord;
    const head = (try p.Json.parseFromSliceOwned(Head, arena.allocator(), raw)).value;
    if (!std.meta.eql(head.registration, self) or head.round == 0) return error.QueryIdentityMismatch;
    if (head.pending) |pending| {
        try pending.claim.requireClaim(try self.claimFor(head.round));
        try pending.settlement.validate();
        if (pending.claim.rows != 1 or !std.meta.eql(pending.settlement.lease.claim, pending.claim.claim.operation) or
            !std.meta.eql(pending.settlement.lease.target, self.queue) or !std.meta.eql(pending.settlement.operation, try self.operation(head.round, "settle")) or pending.settlement.action != .ack) return error.InvalidQueryRecord;
    }
    return .{ row, head };
}
fn save(self: Self, arena: *std.heap.ArenaAllocator, worker: c.DirectTableClient, row: KV.BinaryRow, head: Head) !void {
    const key = try self.cursorKey();
    const bytes = try p.Json.valueAllocBounded(arena.allocator(), head, max_record);
    try KV.commitBinaryRows(arena, worker, self.store, "transit.query.queue.progress.v1", &.{row.put(&key, bytes)});
}

pub fn check(self: Self, arena: *std.heap.ArenaAllocator, worker: c.DirectTableClient) !void {
    _ = try self.load(arena, worker);
    if ((try Queue.applyAfterReplay(arena, worker, .{ .observe = self.queue })) != .cut) return error.QueryQueueUnresolved;
}

/// Each invocation waits once or advances one durable phase. A lost Queue ACK
/// or release is repeated only with its original operation and lease.
pub const Step = enum { idle, progressed, completed };
pub fn step(self: Self, arena: *std.heap.ArenaAllocator, worker: c.DirectTableClient, wait_ms: u32) !Step {
    return self.stepIn(arena, worker, wait_ms, null);
}
pub fn stepIn(self: Self, arena: *std.heap.ArenaAllocator, worker: c.DirectTableClient, wait_ms: u32, workspace: ?q.RetainedTableJob.Workspace) !Step {
    const row, var head = try self.load(arena, worker);
    if (row.bytes == null) {
        try self.save(arena, worker, row, head);
        return .progressed;
    }
    if (head.pending) |pending| {
        const result = Queue.apply(arena, worker, .{ .mutate = .{ .work = .{ .settle = pending.settlement } } });
        if (result) |observed| {
            if (observed != .operation or observed.operation == null or observed.operation.? != .settle) return error.QueryQueueUnresolved;
            try observed.operation.?.settle.settlement.requireSame(pending.settlement);
        } else |err| switch (err) {
            error.QueueLeaseExpired, error.QueueLeaseFenced => {},
            else => return err,
        }
        const release: p.QueueRead.Release = .{ .claim = pending.claim, .operation = try self.operation(head.round, "release") };
        const closed = try Queue.apply(arena, worker, .{ .mutate = .{ .work = .{ .release = release } } });
        if (closed != .operation or closed.operation == null or closed.operation.? != .release) return error.QueryQueueUnresolved;
        try closed.operation.?.release.requireRelease(release);
        head.round = try std.math.add(u64, head.round, 1);
        head.pending = null;
        try self.save(arena, worker, row, head);
        return .completed;
    }
    const claim = try self.claimFor(head.round);
    const waited = try Queue.apply(arena, worker, .{ .wait = .{ .claim = claim, .milliseconds = wait_ms } });
    if (waited == .timed_out) return .idle;
    if (waited != .operation or waited.operation == null or waited.operation.? != .claim) return error.QueryQueueUnresolved;
    const original = waited.operation.?.claim;
    try original.requireClaim(claim);
    const read = try Queue.apply(arena, worker, .{ .page = .{ .cursor = .{ .receipt = original, .next = 0 }, .limits = .{ .rows = 1, .encoded_bytes = c.fuze.TableRow.max_bytes } } });
    if (read != .page or read.page.rows.len != 1) return error.InvalidQueryRecord;
    const selection = read.page.rows[0];
    const cells = selection.value.cells;
    if (cells.len != 1 or cells[0] != .value or cells[0].value != .atom or cells[0].value.atom != .bytes or cells[0].value.atom.bytes.len > max_record) return error.InvalidQueryRecord;
    const request = (try p.Json.parseFromSliceOwned(Request, arena.allocator(), cells[0].value.atom.bytes)).value;
    try request.validate(self, selection.operation, arena.allocator());
    _ = try q.RetainedTableJob.runIn(worker, .{ .connection = worker.connection, .slot = request.slot, .page_rows = self.page_rows }, request.admission, request.vector, workspace);
    head.pending = .{ .claim = original, .settlement = .{ .operation = try self.operation(head.round, "settle"), .lease = selection.lease.original, .action = .ack } };
    try self.save(arena, worker, row, head);
    return .progressed;
}
