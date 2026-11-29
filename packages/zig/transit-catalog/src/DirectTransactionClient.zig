//! Explicit signed transaction calls. Persist the original token and operation
//! identities before mutation. No method substitutes a retry identity or turns
//! a transport error into rejection; inspect and resume the original work.
const std = @import("std");
const c = @import("root.zig");
const w = c.DirectTransactionRequest;
const Self = @This();
catalog: c.DirectTableClient,

pub fn recover(self: Self, request: w.Recover) !?w.Recovery {
    return (try self.call(.{ .recover = request })).recovered;
}

pub fn advanceCall(self: Self, key: c.DirectClientToken.Key, steps: u16, control: bool, cancel: bool) !?c.DirectTransactionCall.Result {
    return (try self.call(.{ .call = .{ .key = key, .steps = steps, .control = control, .cancel = cancel } })).call;
}
pub fn callOutcome(self: Self, key: c.DirectClientToken.Key) !?c.DirectTransactionCall.Result {
    return (try self.call(.{ .call_outcome = key })).call;
}
pub fn begin(self: Self, request: w.Begin) !c.DirectClientToken.Receipt {
    return (try self.call(.{ .begin = request })).begun;
}
pub fn acquire(self: Self, key: c.DirectClientToken.Key) !c.DirectTransaction.Acquired {
    return (try self.call(.{ .acquire = key })).acquired;
}
pub fn inspect(self: Self, key: c.DirectClientToken.Key) !c.DirectTransactionControl.Status {
    return (try self.call(.{ .inspect = key })).status;
}
pub fn stage(self: Self, key: c.DirectClientToken.Key, basis: c.protocol.DataLifecycle.Position, sequence: u64, work: c.DirectTableIntent.Work) !c.DirectTransactionWorkspace.Request {
    return (try self.call(.{ .stage = .{ .key = key, .basis = basis, .sequence = sequence, .work = work } })).staged;
}

pub fn stageKV(self: Self, key: c.DirectClientToken.Key, basis: c.protocol.DataLifecycle.Position, sequence: u64, work: c.DirectKV.Mutation) !c.DirectTransactionWorkspace.Request {
    return (try self.call(.{ .stage_kv = .{ .key = key, .basis = basis, .sequence = sequence, .work = work } })).staged;
}
pub fn stageLog(self: Self, key: c.DirectClientToken.Key, basis: c.protocol.DataLifecycle.Position, sequence: u64, work: c.DirectTransactionLogWork.Work, payload: ?c.DirectTableProtocol.Binary) !c.DirectTransactionLogWork.Request {
    return (try self.call(.{ .stage_log = .{ .key = key, .basis = basis, .sequence = sequence, .work = work, .payload = payload } })).staged_log;
}
pub fn stageDocument(self: Self, key: c.DirectClientToken.Key, basis: c.protocol.DataLifecycle.Position, sequence: u64, work: c.storage.DocumentTransaction.Change, payload: ?c.DirectTableProtocol.Binary) !c.DirectTransactionDocumentWork.Request {
    return (try self.call(.{ .stage_document = .{ .key = key, .basis = basis, .sequence = sequence, .work = work, .payload = payload } })).staged_document;
}
pub fn stageBatch(self: Self, key: c.DirectClientToken.Key, basis: c.protocol.DataLifecycle.Position, sequence: u64, items: []const w.BatchWrite) !w.StagedBatch {
    const response = try self.callResponse(.{ .stage_batch = .{ .key = key, .basis = basis, .sequence = sequence, .items = items } });
    defer response.deinit();
    return w.StagedBatch.fromSlice(response.value.result.transaction.staged_batch.items);
}
pub fn executeBatch(self: Self, key: c.DirectClientToken.Key, batch: w.StagedBatch) !w.BatchSummary {
    var items: [w.max_batch]c.DirectTransactionWorkspace.StatementWork = undefined;
    const active = try batch.copyTo(&items);
    return (try self.call(.{ .batch = .{ .key = key, .items = active } })).batch;
}
pub fn admitLog(self: Self, key: c.DirectClientToken.Key, request: c.DirectTransactionLogWork.Request) !?c.DirectTransactionLogWork.Outcome {
    return (try self.call(.{ .log_statement = .{ .key = key, .request = request, .execute = false } })).log_statement;
}
pub fn executeLog(self: Self, key: c.DirectClientToken.Key, request: c.DirectTransactionLogWork.Request) !c.DirectTransactionLogWork.Outcome {
    return (try self.call(.{ .log_statement = .{ .key = key, .request = request, .execute = true } })).log_statement.?;
}
pub fn logOutcome(self: Self, key: c.DirectClientToken.Key, request: c.DirectTransactionLogWork.Request) !?c.DirectTransactionLogWork.Outcome {
    return (try self.call(.{ .log_outcome = .{ .key = key, .request = request } })).log_statement;
}
pub fn admitDocument(self: Self, key: c.DirectClientToken.Key, request: c.DirectTransactionDocumentWork.Request) !?c.DirectTransactionDocumentWork.Outcome {
    return (try self.call(.{ .document_statement = .{ .key = key, .request = request, .execute = false } })).document_statement;
}
pub fn executeDocument(self: Self, key: c.DirectClientToken.Key, request: c.DirectTransactionDocumentWork.Request) !c.DirectTransactionDocumentWork.Outcome {
    return (try self.call(.{ .document_statement = .{ .key = key, .request = request, .execute = true } })).document_statement.?;
}
pub fn documentOutcome(self: Self, key: c.DirectClientToken.Key, request: c.DirectTransactionDocumentWork.Request) !?c.DirectTransactionDocumentWork.Outcome {
    return (try self.call(.{ .document_outcome = .{ .key = key, .request = request } })).document_statement;
}
pub fn admit(self: Self, key: c.DirectClientToken.Key, request: c.DirectTransactionWorkspace.Request) !?c.storage.TableWorkspace.Outcome {
    return (try self.call(.{ .statement = .{ .key = key, .request = request, .execute = false } })).statement;
}
pub fn execute(self: Self, key: c.DirectClientToken.Key, request: c.DirectTransactionWorkspace.Request) !c.storage.TableWorkspace.Outcome {
    return (try self.call(.{ .statement = .{ .key = key, .request = request, .execute = true } })).statement.?;
}
/// Advance preparation or cleanup by at most steps participants. The returned
/// decision is final; cleanup_complete separately reports pin/barrier release.
pub fn advance(self: Self, key: c.DirectClientToken.Key, steps: u16) !c.DirectTransactionControl.Status {
    return (try self.call(.{ .advance = .{ .key = key, .steps = steps } })).status;
}
pub fn statementOutcome(self: Self, key: c.DirectClientToken.Key, request: c.DirectTransactionWorkspace.Request) !?c.storage.TableWorkspace.Outcome {
    return (try self.call(.{ .statement_outcome = .{ .key = key, .request = request } })).statement;
}
pub fn savepointOutcome(self: Self, key: c.DirectClientToken.Key, request: c.DirectTransactionSavepoint.Request) !?c.DirectTransactionSavepoint.Result {
    return (try self.call(.{ .savepoint_outcome = .{ .key = key, .request = request } })).savepoint_outcome;
}
pub fn savepoint(self: Self, key: c.DirectClientToken.Key, request: c.DirectTransactionSavepoint.Request, steps: u16) !c.DirectTransactionSavepoint.Result {
    return (try self.call(.{ .savepoint = .{ .key = key, .request = request, .steps = steps } })).savepoint;
}
pub fn settle(self: Self, key: c.DirectClientToken.Key, operation: c.protocol.DataLifecycle.Operation, command: c.DirectTransactionControl.Command, steps: u16) !c.DirectTransactionControl.Status {
    return (try self.call(.{ .settle = .{ .key = key, .operation = operation, .command = command, .steps = steps } })).status;
}
fn call(self: Self, request: w.Request) !w.Result {
    const response = try self.callResponse(request);
    defer response.deinit();
    // Non-batch Result variants contain only owned fixed-size values.
    return response.value.result.transaction;
}
fn callResponse(self: Self, request: w.Request) !c.DirectTableClient.OwnedResponse {
    try request.validate();
    var original = request.key().connection;
    if (request == .recover) {
        original.principal = self.catalog.connection.principal;
        original.role = self.catalog.connection.role;
    }
    if (!std.meta.eql(original, self.catalog.connection)) return error.CatalogIdentityConflict;
    var caller = self.catalog;
    caller.transaction = null;
    return caller.call(.{ .transaction = request }) catch |err| {
        // Preserve the native commit constraint as a typed refusal. Transport
        // timeout/EOF cannot establish expiry or decide the original attempt.
        if (err == error.Rejected and caller.service.last_rejection == .DeadlineExpired)
            return error.TransactionDeadlineElapsed;
        return err;
    };
}
