//! Prepare, save and publish a finite SELECT through a registered Query Queue.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const p = q.protocol;
const h = c.DirectHostValues;
const f = q.fuze;
const Queue = q.RetainedTableQueue;
const d = p.DataLifecycle;
const max_saved = 64 * 1024;

pub const Table = struct { namespace: u64, table: d.Definition, limits: q.DirectTableQuery.Limits };
pub const Source = union(enum) {
    table: h.Value(Table),
    kv_prefix: h.Value(q.DirectKVSelect.Source),
    document_revision: h.Value(q.DirectRevisionSelect.Source),
};

pub const Input = struct {
    pub const json_schema_sequence_bounds = .{ .parameters = f.LogicalPrepared.max_parameters };
    queue: h.Value(Queue),
    source: Source,
    sql: []const u8,
    parameters: []const ?f.QueryValues.Scalar,
    operations: struct { job: []const u8, pin: []const u8, release: ?[]const u8 = null, append: []const u8 },
};
pub const Prepared = struct {
    saved: []const u8,
    slot: h.Value(q.RetainedTableInput.Slot),
    authority: h.Value(c.DirectReadAuthority),
    kind: c.DirectReadAuthority.Kind,
};
const Publication = struct {
    definition: p.Growth.Definition,
    queue: Queue,
    append: d.Operation,
    select: Queue.BoundSelect,

    fn digest(self: *const Publication) ![32]u8 {
        return p.Json.hashBounded("transit.query.registered-select.publication.v1", self.*, max_saved);
    }
};
const Signed = struct { publication: Publication, signature: [64]u8 };

fn operation(caller: c.DirectTableClient, id: []const u8) !d.Operation {
    const op: d.Operation = .{ .scope = caller.connection.scope, .principal = caller.connection.principal, .operation = try f.NeutralEncoding.unsigned(id) };
    try op.validate();
    return op;
}

fn parameters(a: std.mem.Allocator, template: *const f.LogicalPrepared, supplied: []const ?f.QueryValues.Scalar) ![]const ?f.Types.Values.Atom {
    const types = template.parameterTypes();
    if (types.len != supplied.len) return error.ParameterCountMismatch;
    const values = try a.alloc(?f.Types.Values.Atom, types.len);
    for (supplied, types, values) |parameter, kind, *value| {
        value.* = if (parameter) |atom| try f.QueryValues.scalar(a, atom, kind) else null;
    }
    return values;
}

pub fn prepare(output: std.mem.Allocator, caller: c.DirectTableClient, input: Input) !Prepared {
    var scratch = std.heap.ArenaAllocator.init(caller.allocator);
    defer scratch.deinit();
    const a = scratch.allocator();
    const queue = try h.native(Queue, a, input.queue);
    try queue.validate();
    try caller.connection.object(queue.queue.interpretation.object);
    const job = try operation(caller, input.operations.job);
    const pin = try operation(caller, input.operations.pin);
    const append = try operation(caller, input.operations.append);
    if (job.operation == pin.operation or pin.operation == append.operation or job.operation == append.operation or
        (input.source == .document_revision) != (input.operations.release != null)) return error.QueryIdentityMismatch;
    const select = switch (input.source) {
        .document_revision => |wire| doc: {
            const release = try operation(caller, input.operations.release.?);
            if (release.operation == append.operation) return error.QueryIdentityMismatch;
            const source = try h.native(q.DirectRevisionSelect.Source, a, wire);
            var template = try q.DirectRevisionSelect.prepare(a, caller, source, input.sql, .transit, null);
            defer template.deinit();
            break :doc try queue.prepareRevision(&scratch, caller, &template, source, job, pin, release, try parameters(a, &template.template, input.parameters));
        },
        .kv_prefix => |wire| kv: {
            const source = try h.native(q.DirectKVSelect.Source, a, wire);
            var template = try q.DirectKVSelect.prepare(a, caller, source, input.sql, .transit, null);
            defer template.deinit();
            break :kv try template.bind(&scratch, caller, source, job, pin, queue, try parameters(a, &template.template, input.parameters));
        },
        .table => |wire| table: {
            const source = try h.native(Table, a, wire);
            var template = try q.DirectTablePrepared.prepare(a, caller, source.namespace, input.sql, .transit, null);
            defer template.deinit();
            break :table try queue.prepareBoundTable(a, caller, .{ .definition = p.Growth.current_definition, .namespace = source.namespace, .table = source.table, .job = job, .pin = pin }, &template, try parameters(a, &template.template, input.parameters), source.limits);
        },
    };
    const publication: Publication = .{ .definition = p.Growth.current_definition, .queue = queue, .append = append, .select = select };
    const signed: Signed = .{ .publication = publication, .signature = (try caller.key.sign(&try publication.digest(), null)).toBytes() };
    return .{ .kind = q.RetainedTableInput.kind(select.prepared.request.admission), .saved = try p.Json.valueAllocBounded(output, signed, max_saved), .slot = try h.foreign(q.RetainedTableInput.Slot, output, select.prepared.request.slot), .authority = try h.foreign(c.DirectReadAuthority, output, select.prepared.authority) };
}

pub fn publish(output: std.mem.Allocator, caller: c.DirectTableClient, saved: []const u8, dispatched: *bool) !h.Value(p.StreamQueue.AppendReceipt) {
    if (saved.len == 0 or saved.len > max_saved) return error.InvalidQueryRequest;
    var scratch = std.heap.ArenaAllocator.init(caller.allocator);
    defer scratch.deinit();
    const signed = (try p.Json.parseFromSliceOwned(Signed, scratch.allocator(), saved)).value;
    const publication = &signed.publication;
    if (publication.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    p.Ed25519.Signature.fromBytes(signed.signature).verify(&try publication.digest(), caller.key.public_key) catch return error.QueryIdentityMismatch;
    try caller.connection.owner(publication.append);
    const bound = &publication.select;
    if (bound.second != null or bound.statement.plan == null or (bound.statement.document != null and bound.statement.document.?.acquisition != .revision) or bound.prepared.request.vector != null or !std.meta.eql(bound.prepared.request.admission.binding.connection, caller.connection)) return error.QueryIdentityMismatch;
    try bound.prepared.request.validate(publication.queue, publication.append, scratch.allocator());
    try bound.statement.requireSource(bound.prepared.request.admission);
    // A failed upload or append can follow an accepted prefix. Only these
    // saved identities and bytes may be used to reconcile the attempt.
    dispatched.* = true;
    const receipt = try publication.queue.submitSelect(&scratch, caller, publication.append, bound.prepared.request, bound.statement);
    return h.foreign(p.StreamQueue.AppendReceipt, output, receipt);
}
