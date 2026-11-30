//! Prepare, save and publish a Document SELECT through a registered Query Queue.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const p = q.protocol;
const h = c.DirectHostValues;
const f = q.fuze;
const Queue = q.RetainedTableQueue;
const d = p.DataLifecycle;
const max_saved = 64 * 1024;

pub const Input = struct {
    pub const json_schema_sequence_bounds = .{ .parameters = f.LogicalPrepared.max_parameters };
    queue: h.Value(Queue),
    source: h.Value(q.DirectRevisionSelect.Source),
    sql: []const u8,
    parameters: []const ?f.QueryValues.Scalar,
    operations: struct { job: []const u8, pin: []const u8, release: []const u8, append: []const u8 },
};
pub const Prepared = struct {
    saved: []const u8,
    slot: h.Value(q.RetainedTableInput.Slot),
    authority: h.Value(c.DirectReadAuthority),
};
const Publication = struct {
    definition: p.Growth.Definition,
    queue: Queue,
    append: d.Operation,
    select: Queue.BoundSelect,

    fn digest(self: *const Publication) ![32]u8 {
        return p.Json.hashBounded("transit.query.document.publication.v1", self.*, max_saved);
    }
};
const Signed = struct { publication: Publication, signature: [64]u8 };

pub fn prepare(output: std.mem.Allocator, caller: c.DirectTableClient, input: Input) !Prepared {
    var scratch = std.heap.ArenaAllocator.init(caller.allocator);
    defer scratch.deinit();
    const a = scratch.allocator();
    const queue = try h.native(Queue, a, input.queue);
    try queue.validate();
    try caller.connection.object(queue.queue.interpretation.object);
    const source = try h.native(q.DirectRevisionSelect.Source, a, input.source);
    var originals: [4]d.Operation = undefined;
    inline for (.{ "job", "pin", "release", "append" }, 0..) |field, index| {
        const id = try f.NeutralEncoding.unsigned(@field(input.operations, field));
        const op: d.Operation = .{ .scope = caller.connection.scope, .principal = caller.connection.principal, .operation = id };
        try op.validate();
        for (originals[0..index]) |previous| if (previous.operation == id) return error.QueryIdentityMismatch;
        originals[index] = op;
    }
    var template = try q.DirectRevisionSelect.prepare(a, caller, source, input.sql, .transit, null);
    defer template.deinit();
    const types = template.template.parameterTypes();
    if (types.len != input.parameters.len) return error.ParameterCountMismatch;
    const values = try a.alloc(?f.Types.Values.Atom, types.len);
    for (input.parameters, types, values) |parameter, kind, *value| {
        value.* = if (parameter) |atom| try f.QueryValues.scalar(a, atom, kind) else null;
    }
    const select = try queue.prepareRevision(&scratch, caller, &template, source, originals[0], originals[1], originals[2], values);
    const publication: Publication = .{ .definition = p.Growth.current_definition, .queue = queue, .append = originals[3], .select = select };
    const signed: Signed = .{ .publication = publication, .signature = (try caller.key.sign(&try publication.digest(), null)).toBytes() };
    return .{ .saved = try p.Json.valueAllocBounded(output, signed, max_saved), .slot = try h.foreign(q.RetainedTableInput.Slot, output, select.prepared.request.slot), .authority = try h.foreign(c.DirectReadAuthority, output, select.prepared.authority) };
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
    if (bound.second != null or bound.statement.document == null or bound.statement.document.?.acquisition != .revision or bound.prepared.request.vector != null or !std.meta.eql(bound.prepared.request.admission.binding.connection, caller.connection)) return error.QueryIdentityMismatch;
    try bound.prepared.request.validate(publication.queue, publication.append, scratch.allocator());
    try bound.statement.requireSource(bound.prepared.request.admission);
    // A failed upload or append can follow an accepted prefix. Only these
    // saved identities and bytes may be used to reconcile the attempt.
    dispatched.* = true;
    const receipt = try publication.queue.submitSelect(&scratch, caller, publication.append, bound.prepared.request, bound.statement);
    return h.foreign(p.StreamQueue.AppendReceipt, output, receipt);
}
