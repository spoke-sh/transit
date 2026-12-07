//! Committed-Queue E1 effect admission and replacement inspection, independent
//! of Station. Persist Saved before submitting admit_effect; inspect before
//! re-signing across worker credential or generation replacement.
const std = @import("std");
const Store = @import("Store.zig");
const c = Store.c;
const p = c.protocol;

pub const Saved = struct {
    definition: p.Growth.Definition,
    connection: c.DirectTableProtocol.Connection,
    admission: @FieldType(c.DirectQueue.Request, "admit_effect"),

    pub fn validate(self: Saved) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.connection.validate();
        try (c.DirectQueue.Request{ .admit_effect = self.admission }).validate(self.connection.principal, self.connection.scope);
        try self.connection.object(self.admission.cursor.receipt.claim.target.interpretation.object);
    }
    pub fn pid(self: Saved) u64 {
        return self.admission.signed.request.command.admit_effect.pid;
    }
    pub fn generation(self: Saved) u64 {
        return self.admission.signed.request.command.admit_effect.generation;
    }
    pub fn source(self: Saved) p.EffectAdmission.Source {
        return self.admission.signed.request.command.admit_effect.source;
    }
    pub fn encode(self: Saved, allocator: std.mem.Allocator) ![]u8 {
        try self.validate();
        return p.Json.valueAllocBounded(allocator, self, c.DirectTableProtocol.max_request_bytes);
    }
    pub fn load(allocator: std.mem.Allocator, bytes: []const u8) !std.json.Parsed(Saved) {
        if (bytes.len == 0 or bytes.len > c.DirectTableProtocol.max_request_bytes) return error.InvalidEffectSource;
        const parsed = try p.Json.parseFromSliceOwned(Saved, allocator, bytes);
        errdefer parsed.deinit();
        try parsed.value.validate();
        return parsed;
    }
    pub fn admit(self: Saved, output: *std.heap.ArenaAllocator, caller: c.DirectTableClient) !c.DirectQueueClient.Result {
        try self.validate();
        if (!std.meta.eql(self.connection, caller.connection)) return error.InvalidEffectSource;
        return c.DirectQueueClient.apply(output, caller, .{ .admit_effect = self.admission });
    }
    pub fn inspect(self: Saved, authority: *c.client.Client, principal: u64, key: p.Ed25519.KeyPair) !?p.Growth.Effect {
        try self.validate();
        const binding = try self.source().commitment();
        const result = try authority.query(.{
            .realm = self.connection.scope.realm,
            .principal = principal,
            .kind = .{ .effect_admission = .{ .pid = self.pid(), .key = binding.key } },
        }, key);
        if (result.body.effect_admission) |effect| {
            if (effect.source == null or !std.meta.eql(effect.source.?, binding)) return error.EffectSourceConflict;
        }
        return result.body.effect_admission;
    }
    /// Replacement workers keep the identical committed Queue source and supply
    /// an authorized cursor for that row; only owner, generation and signature advance.
    pub fn resign(self: Saved, connection: c.DirectTableProtocol.Connection, cursor: p.QueueRead.Cursor, next_generation: u64, sequence: u64, key: p.Ed25519.KeyPair) !Saved {
        try self.validate();
        try connection.validate();
        try cursor.validate();
        try self.admission.cursor.receipt.claim.target.requireSame(cursor.receipt.claim.target);
        if (!std.meta.eql(connection.scope, self.connection.scope) or next_generation < self.generation())
            return error.InvalidEffectSource;
        const result: Saved = .{
            .definition = p.Growth.current_definition,
            .connection = connection,
            .admission = .{
                .cursor = cursor,
                .signed = try p.Growth.sign(.{
                    .realm = connection.scope.realm,
                    .principal = connection.principal,
                    .sequence = sequence,
                    .command = .{ .admit_effect = .{ .pid = self.pid(), .generation = next_generation, .source = self.source() } },
                }, key),
            },
        };
        try result.validate();
        return result;
    }
};

pub fn prepare(connection: c.DirectTableProtocol.Connection, outbox: p.StreamQueue.Partition, actor_pid: u64, page: c.DirectQueueClient.Page, index: usize, actor_generation: u64, sequence: u64, key: p.Ed25519.KeyPair) !Saved {
    try connection.validate();
    try outbox.validate();
    try connection.object(outbox.interpretation.object);
    try outbox.requireSame(page.cursor.receipt.claim.target);
    const row_source = try page.effectSource(index);
    if (row_source.execution.pid != actor_pid or row_source.execution.realm != connection.scope.realm)
        return error.InvalidEffectSource;
    if (page.cursor.next < page.rows.len) return error.InvalidQueueCursor;
    var cursor = page.cursor;
    cursor.next = @intCast(page.cursor.next - page.rows.len + index);
    const result: Saved = .{
        .definition = p.Growth.current_definition,
        .connection = connection,
        .admission = .{
            .cursor = cursor,
            .signed = try p.Growth.sign(.{
                .realm = connection.scope.realm,
                .principal = connection.principal,
                .sequence = sequence,
                .command = .{ .admit_effect = .{ .pid = actor_pid, .generation = actor_generation, .source = row_source } },
            }, key),
        },
    };
    try result.validate();
    return result;
}
