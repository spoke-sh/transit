//! Logical statement results. No SQL wire messages, transports, clocks or I/O.
const std = @import("std");
pub const fuze = @import("transit_fuze");
pub const protocol = @import("transit_protocol");
pub const Types = fuze.Types;
pub const Row = []const Types.Values.Cell;
pub const Batch = @import("Batch.zig");
pub const BatchBuilder = @import("BatchBuilder.zig");
pub const ResultSet = @import("ResultSet.zig");
pub const Window = @import("Window.zig");
pub const Progress = @import("Progress.zig");
pub const Transaction = @import("Transaction.zig");
pub const Observation = @import("Observation.zig");
pub const Workload = @import("Workload.zig");
pub const Command = enum {
    empty,
    select,
    insert,
    update,
    delete,
    truncate,
    put,
    create_table,
    alter_table,
    drop_table,
    create_kv,
    alter_kv,
    drop_kv,
    create_document,
    alter_document,
    drop_document,
    create_schema,
    alter_schema,
    drop_schema,
    create_stream,
    alter_stream,
    drop_stream,
    create_queue,
    alter_queue,
    drop_queue,
    set,
    show,
    discard_all,
    reset,
    reload,
    capture,
    begin,
    commit,
    rollback,
    savepoint,
    release_savepoint,
    rollback_to_savepoint,
    create_dataflow,
    control_dataflow,
    create_connection,
    create_source,
    retire_source,
    drop_connection,
    drop_source,
    create_sink,
    authorize_sink,
    activate_sink,
    suspend_sink,
    resume_sink,
    retire_sink,
    drop_sink,
    create_view,
    drop_view,
    produce,
    consume,
    commit_offset,
    enqueue,
    claim,
    ack,
    nack,
    extend_lease,
    pub fn hasCounts(self: Command) bool {
        return switch (self) {
            .insert, .update, .delete, .truncate, .put, .produce, .enqueue, .create_table, .alter_table, .drop_table, .create_kv, .alter_kv, .drop_kv, .create_document, .alter_document, .drop_document, .create_schema, .alter_schema, .drop_schema, .create_stream, .alter_stream, .drop_stream, .create_queue, .alter_queue, .drop_queue => true,
            else => false,
        };
    }
    pub fn connector(self: Command) bool {
        return switch (self) {
            .create_connection, .create_source, .retire_source, .drop_connection, .drop_source, .create_sink, .authorize_sink, .activate_sink, .suspend_sink, .resume_sink, .retire_sink, .drop_sink => true,
            else => false,
        };
    }
    pub fn workload(self: Command) bool {
        return switch (self) {
            .produce, .consume, .commit_offset, .enqueue, .claim, .ack, .nack, .extend_lease => true,
            else => false,
        };
    }
};
pub const Outcome = enum { provisional, applied, unchanged, rejected, cancelled, partial };
pub const Operation = struct { account: [32]u8, id: u64, kind: enum { table, configuration, captured, transaction, dataflow, workload, connector, catalog_view } = .table };
pub const Counts = struct {
    matched: u64,
    changed: u64,
    pub fn validate(self: Counts) !void {
        if (self.changed > self.matched) return error.InvalidCommandCounts;
    }
};
pub const CommandCompletion = struct {
    kind: Command,
    outcome: Outcome,
    /// Null means row counts do not apply, not an unknown count disguised as zero.
    counts: ?Counts,
    operation: ?Operation,
    pending_restart: bool,
    diagnostic: ?protocol.Diagnostic,
    transaction: ?Transaction = null,
    workload: ?Workload.Evidence = null,
    pub fn validate(self: CommandCompletion) !void {
        if (self.counts) |counts| {
            try counts.validate();
            if (self.kind == .truncate and counts.matched != counts.changed) return error.InvalidCommandCounts;
        }
        if (self.transaction) |transaction| try transaction.validate(self.kind, self.outcome) else {
            if (self.outcome == .provisional) return error.InvalidCommandCompletion;
            switch (self.kind) {
                .begin, .commit, .rollback, .savepoint, .release_savepoint, .rollback_to_savepoint => return error.InvalidCommandCompletion,
                else => {},
            }
        }
        const counted = self.kind.hasCounts();
        if (self.kind == .select or self.kind == .show or counted != (self.counts != null)) return error.InvalidCommandCompletion;
        if (self.pending_restart and self.kind != .reload) return error.InvalidCommandCompletion;
        if (self.pending_restart and self.outcome != .applied) return error.InvalidCommandCompletion;
        if (self.outcome == .partial and self.kind != .reload) return error.InvalidCommandCompletion;
        if (self.counts) |counts| switch (self.kind) {
            .insert, .update, .delete, .truncate, .put, .produce, .enqueue => {},
            else => if (counts.matched != 0 or counts.changed != 0) return error.InvalidCommandCounts,
        };
        if (self.operation) |operation| {
            if (operation.id == 0) return error.InvalidCommandCompletion;
            const expected: @FieldType(Operation, "kind") = if (self.transaction != null) .transaction else if (self.kind.workload()) .workload else if (self.kind == .create_view or self.kind == .drop_view) .catalog_view else if (self.kind.connector()) .connector else if (counted) .table else if (self.kind == .reload) .configuration else if (self.kind == .capture) .captured else if (self.kind == .create_dataflow or self.kind == .control_dataflow) .dataflow else return error.InvalidCommandCompletion;
            if (operation.kind != expected) return error.InvalidCommandCompletion;
        } else if (self.transaction != null or counted or self.kind.workload() or self.kind == .reload or self.kind == .capture or self.kind == .create_dataflow or self.kind == .control_dataflow or self.kind.connector() or self.kind == .create_view or self.kind == .drop_view) return error.InvalidCommandCompletion;
        if (self.kind.workload() and self.transaction == null) {
            const evidence = self.workload orelse return error.MissingWorkloadEvidence;
            try evidence.validate(self.kind);
            if (self.outcome != evidence.outcome() or !std.meta.eql(self.counts, evidence.counts(self.kind))) return error.InvalidCommandCompletion;
        } else if (self.workload != null) return error.UnexpectedWorkloadEvidence;
    }
};
/// Only a verified terminal outcome supplies this count. It is not a scan count.
pub const Completion = struct {
    rows: u64,
    workload: ?Workload.Completion = null,
    pub fn validateShape(self: Completion) !void {
        if (self.workload) |value| try value.validateShape();
    }
    pub fn validate(self: Completion, observation: Observation.Value) !void {
        try self.validateShape();
        if (observation == .data and observation.data == .workload) {
            const value = self.workload orelse return error.MissingWorkloadCoverage;
            try value.validate(observation.data.workload, self.rows);
        } else if (self.workload != null) return error.UnexpectedWorkloadCoverage;
    }
};
/// Immutable attribution checked by the deterministic progress owner. Hashes
/// identify content; they do not grant authorization or retain a source pin.
pub const Identity = struct { result: [32]u8, schema: [32]u8, observation: [32]u8 };
pub const Failure = struct {
    code: []const u8,
    sqlstate: [5]u8,
    message: []const u8,
    diagnostic: ?protocol.Diagnostic = null,
    pub fn denied(self: Failure) bool {
        return std.mem.eql(u8, &self.sqlstate, "42501") or std.mem.eql(u8, &self.sqlstate, "28000");
    }
};
pub const Unresolved = struct {
    account: [32]u8,
    instance: [16]u8,
    token: [16]u8,
    operation: ?Operation,
    reason: enum { unavailable, interrupted, denied, identity_changed, waiting },
    wait: ?Workload.Wait = null,
};
pub const StatementOutcome = union(enum) {
    command: CommandCompletion,
    rows: ResultSet,
    unresolved: Unresolved,
    failure: Failure,
};
/// A bounded logical copy retains variable-width and nested cell ownership.
/// The caller owns the arena/budget and resets it when the retained view ends.
pub fn copyRow(arena: std.mem.Allocator, fields: []const Types.Field, row: Row) !Row {
    if (fields.len != row.len) return error.InvalidResultRow;
    const copy = try arena.alloc(Types.Values.Cell, row.len);
    for (fields, row, copy) |field, cell, *out| {
        try cell.validate(field, .{});
        out.* = try Types.Values.cloneValidated(arena, cell);
    }
    return copy;
}
test {
    std.testing.refAllDecls(@This());
    _ = @import("model_test.zig");
    _ = @import("reader_test.zig");
    _ = @import("transaction_test.zig");
}
