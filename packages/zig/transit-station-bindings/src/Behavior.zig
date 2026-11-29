//! One host-owned behavior scope over the shared, signed database runner.
//! The handle owns transport and declaration memory. Durable work stays with
//! the original transaction even if the host drops its handle.
const std = @import("std");
const c = @import("transit_catalog");
const station = @import("station_behavior");
const Capture = @import("Capture.zig");
const Runner = station.Runner;
const host = c.DirectHostValues;
const Binary = c.DirectTableProtocol.Binary;
const logical = c.fuze.LogicalJson;
const Allocator = std.mem.Allocator;
const Self = @This();

pub const max_bytes = 512 * 1024;
const Scope = host.Value(Runner.Scope);
const Partition = host.Value(c.protocol.StreamQueue.Partition);
const Document = c.protocol.DocumentOperation;
const DocumentId = host.Value([16]u8);
const Changes = c.DirectCatalogDocuments.Changes;
const Bind = struct {
    actor: host.Value(station.Actor.Input),
    activation: host.Value(c.protocol.Transaction.Execution),
};
const Message = struct { inbox: Partition, pid: []const u8, payload: Binary };
const Call = struct { message: Message, deadline_ms: ?[]const u8, observer: ?[]const u8 };
const Cell = struct { field: c.fuze.Types.Field, cell: logical.Cell };
const Parameter = struct { type: c.fuze.Types.Type, atom: logical.Atom };
pub const Work = union(enum) {
    get: Binary,
    put: struct { key: Binary, value: Binary },
    delete: Binary,
    journal: Binary,
    emit: Binary,
    read_table: []const Cell,
    freeze_request: Capture.Declaration,
    complete_caller: Capture.Declaration,
    complete_preparation: Capture.Declaration,
    document_head: DocumentId,
    document_mutation: Changes.Prepared,
    document_change: Changes.Input,
    document_delete: host.Value(Document.Cut),
    table: struct { sql: []const u8, parameters: []const ?Parameter },
    cast: Message,
    call: Call,
    reply: struct { inbox: Partition, payload: Binary },
    waiting: []const u8,
    cancel_wait: []const u8,
};
pub const Action = union(enum) {
    bind: Bind,
    bootstrap,
    inspect,
    open: Runner.Failure,
    apply: struct { scope: Scope, work: Work },
    finish: Scope,
    fail: Scope,
    retry_blocked,
    release_input: []const u8,
};
const Event = struct {
    scope: Scope,
    claim_turn: []const u8,
    source: host.Value(c.protocol.StreamQueue.RecordIdentity),
    kind: station.Envelope.Kind,
    correlation: []const u8,
    origin: ?host.Value(station.Envelope.Origin),
    input: Binary,
};
pub const Result = union(enum) {
    done,
    state: struct {
        declaration: []const u8,
        initialized: bool,
        next_turn: []const u8,
        completed: []const u8,
        blocked: bool,
        retired: bool,
        pending: ?c.DirectTableValues.Operation,
    },
    result: Runner.Result,
    released: host.Value(c.protocol.QueueRead.ReleaseReceipt),
    ready: Event,
    value: ?Binary,
    row: ?[]const Cell,
    document_head: host.Value(?Document.Read.Collection.Head),
    outcome: host.Value(Capture.Owner.Outcome),
    not_dispatched: Capture.FailureEvidence,
    correlation: []const u8,
    waiting: ?host.Value(station.Wait.Record),
};

arena: std.heap.ArenaAllocator,
runner: Runner,

pub fn init(allocator: Allocator, client: c.DirectTableClient, bind: Bind) !Self {
    var owned = std.heap.ArenaAllocator.init(allocator);
    errdefer owned.deinit();
    const a = owned.allocator();
    // Native conversion may borrow strings. Keep the complete validated
    // declaration independent of both the request and the foreign caller.
    const bytes = try c.protocol.Json.valueAllocBounded(a, bind, 64 * 1024);
    const copy = (try c.protocol.Json.parseFromSliceOwned(Bind, a, bytes)).value;
    const actor = try Runner.declare(a, try host.native(station.Actor.Input, a, copy.actor));
    const activation = try host.native(c.protocol.Transaction.Execution, a, copy.activation);
    return .{ .arena = owned, .runner = try Runner.init(allocator, client, actor, activation) };
}
pub fn deinit(self: *Self) void {
    self.runner.deinit();
    self.arena.deinit();
    self.* = undefined;
}

pub fn apply(self: *Self, a: Allocator, action: Action) !Result {
    switch (action) {
        .bind => return error.BehaviorAlreadyBound,
        .bootstrap => try self.runner.bootstrap(),
        .retry_blocked => try self.runner.retryBlocked(),
        .release_input => |turn| return .{ .released = try host.foreign(c.protocol.QueueRead.ReleaseReceipt, a, try self.runner.releaseInputRead(try c.TableValues.unsigned(turn))) },
        .inspect => {
            const head = try self.runner.inspect();
            return .{ .state = .{
                .declaration = try c.TableValues.hex(a, &head.actor),
                .initialized = head.initialized,
                .next_turn = try c.TableValues.decimal(a, head.next_turn),
                .completed = try c.TableValues.decimal(a, head.completed),
                .blocked = head.blocked,
                .retired = head.retired,
                .pending = if (head.pending) |pending| try c.DirectTableValues.Operation.foreign(a, pending.begin.operation) else null,
            } };
        },
        .open => |policy| switch (try self.runner.openTurn(policy)) {
            .result => |result| return .{ .result = result },
            .ready => |scope| {
                const body = try self.runner.turnBody(scope);
                return .{ .ready = .{
                    .scope = try host.foreign(Runner.Scope, a, scope),
                    .claim_turn = try c.TableValues.decimal(a, try self.runner.claimTurn(scope)),
                    .source = try host.foreign(c.protocol.StreamQueue.RecordIdentity, a, body.source),
                    .kind = if (body.context.envelope) |env| env.kind else .cast,
                    .correlation = try c.TableValues.decimal(a, if (body.context.envelope) |env| env.correlation else 0),
                    .origin = try host.foreign(?station.Envelope.Origin, a, body.context.origin),
                    .input = try Binary.encode(a, body.input),
                } };
            },
        },
        .apply => |request| {
            const turn = try self.runner.turnBody(try host.native(Runner.Scope, a, request.scope));
            errdefer turn.poisoned = true;
            return runWork(a, turn, request.work);
        },
        inline .finish, .fail => |scope, tag| {
            const id = try host.native(Runner.Scope, a, scope);
            return .{ .result = if (tag == .finish) try self.runner.finishTurn(id) else try self.runner.failTurn(id) };
        },
    }
    return .done;
}

fn runWork(a: Allocator, turn: *station.Turn, work: Work) !Result {
    const limit = turn.limits.bytes;
    switch (work) {
        .freeze_request => |value| {
            const capture = try host.native(Capture.Owner, a, value);
            try capture.freezeRequest(turn);
        },
        .complete_preparation => |value| {
            const capture = try host.native(Capture.Owner, a, value);
            return .{ .not_dispatched = try Capture.FailureEvidence.from(a, capture, try capture.completePreparation(turn)) };
        },
        .complete_caller => |value| {
            const capture = try host.native(Capture.Owner, a, value);
            return .{ .outcome = try host.foreign(Capture.Owner.Outcome, a, try capture.completeCaller(turn)) };
        },
        .get => |key| {
            const value = try turn.get(try key.decode(a, c.storage.KVPartition.max_key_bytes));
            return .{ .value = if (value) |bytes| try Binary.encode(a, bytes) else null };
        },
        .put => |v| try turn.put(try v.key.decode(a, c.storage.KVPartition.max_key_bytes), try v.value.decode(a, limit)),
        .delete => |key| try turn.delete(try key.decode(a, c.storage.KVPartition.max_key_bytes)),
        .journal => |v| try turn.journal(try v.decode(a, limit)),
        .emit => |v| try turn.emit(try v.decode(a, limit)),
        .read_table => |cells| {
            if (cells.len > c.fuze.TableSchema.max_columns) return error.TurnCapacity;
            const keys = try a.alloc(c.fuze.Types.Values.Cell, cells.len);
            for (cells, keys) |cell, *out| out.* = try logical.fromForeign(a, cell.cell, cell.field);
            const row = try turn.readTableRow(keys) orelse return .{ .row = null };
            if (row.columns.len != row.cells.len) return error.ActorIdentityConflict;
            const result = try a.alloc(Cell, row.cells.len);
            for (result, row.columns, row.cells) |*out, column, value| {
                out.* = .{ .field = column.field(), .cell = try logical.foreignCell(a, value, column.type) };
            }
            return .{ .row = result };
        },
        .table => |statement| {
            if (statement.parameters.len > c.fuze.TableSchema.max_columns) return error.TurnCapacity;
            const params = try a.alloc(?c.fuze.Types.Values.Atom, statement.parameters.len);
            for (params, statement.parameters) |*out, param| out.* = if (param) |v| try logical.atomFromForeign(a, v.atom, v.type) else null;
            try turn.table(statement.sql, params);
        },
        .document_head => |id| {
            const head = try turn.documentHead(try host.native([16]u8, a, id));
            return .{ .document_head = try host.foreign(?Document.Read.Collection.Head, a, head) };
        },
        .document_change => |input| {
            var bounded = input;
            bounded.byte_limit = @min(input.byte_limit, @as(u32, @intCast(limit - turn.bytes)));
            if (bounded.byte_limit == 0) return error.TurnCapacity;
            const value = try Changes.compile(a, bounded);
            try turn.writeDocument(.{ .mutate = .{ .document = value.document, .lineage = value.lineage, .operations = value.operations, .payload = value.payload } });
        },
        .document_mutation => |value| {
            if (value.definition != c.protocol.Growth.current_definition) return error.IncompatibleDefinition;
            try turn.writeDocument(.{ .mutate = .{
                .document = try host.native([16]u8, a, value.document),
                .lineage = try host.native(Document.Lineage, a, value.lineage),
                .operations = value.operations,
                .payload = try value.payload.decode(a, limit),
            } });
        },
        .document_delete => |cut| try turn.writeDocument(.{ .delete = try host.native(Document.Cut, a, cut) }),
        .cast => |m| try turn.cast(try host.native(c.protocol.StreamQueue.Partition, a, m.inbox), try c.TableValues.unsigned(m.pid), try m.payload.decode(a, limit)),
        .call => |v| {
            const m = v.message;
            const correlation = try turn.callWithTimer(try host.native(c.protocol.StreamQueue.Partition, a, m.inbox), try c.TableValues.unsigned(m.pid), try m.payload.decode(a, limit), try host.native(?u64, a, v.deadline_ms), try host.native(?u64, a, v.observer));
            return .{ .correlation = try c.TableValues.decimal(a, correlation) };
        },
        .reply => |v| try turn.reply(try host.native(c.protocol.StreamQueue.Partition, a, v.inbox), try v.payload.decode(a, limit)),
        .waiting => |v| return .{ .waiting = try host.foreign(?station.Wait.Record, a, try turn.waiting(try c.TableValues.unsigned(v))) },
        .cancel_wait => |v| try turn.cancelWait(try c.TableValues.unsigned(v)),
    }
    return .done;
}
