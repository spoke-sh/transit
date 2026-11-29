//! A bound Fuze row statement over one exact Document partition. Each derived
//! row operation and the parent SQL completion share one publication position.
const std = @import("std");
const p = @import("transit_protocol");
const f = @import("transit_fuze");
const d = p.DataLifecycle;
const doc = p.DocumentOperation;
pub const Kind = std.meta.Tag(f.TableDml.Action);

pub const Request = struct {
    operation: d.Operation,
    basis: p.Transaction.DocumentGuard,
    kind: Kind,
    plan: d.Content,

    pub fn validate(self: Request) !void {
        try self.basis.validate();
        try self.basis.source.target.requireOperation(self.operation);
        try self.plan.validate();
        if (self.plan.bytes > f.TableDmlCodec.max_bytes) return error.InvalidDocumentStatement;
    }

    pub fn child(self: Request, ordinal: u64) !d.Operation {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update("transit.document.sql.child.v1\x00");
        var bytes: [8]u8 = undefined;
        const target = self.basis.source.target;
        for ([_]u64{ self.operation.scope.realm, self.operation.scope.resource, self.operation.scope.catalog, self.operation.principal, self.operation.operation, target.interpretation.object.branch, target.interpretation.object.object, target.partition, ordinal }) |part| {
            std.mem.writeInt(u64, &bytes, part, .big);
            hasher.update(&bytes);
        }
        var result = self.operation;
        result.operation = std.mem.readInt(u64, hasher.finalResult()[0..8], .big);
        if (result.operation == 0 or result.operation == self.operation.operation) return error.DocumentOperationConflict;
        return result;
    }
};
pub const Reason = enum { none, definition_changed, data_changed, duplicate_key, invalid_rows, work_limit, check_violation };

pub const Receipt = struct {
    state: enum { applied, rejected, cancelled },
    reason: Reason,
    request: Request,
    matched: u64,
    changed: u64,
    changes_digest: [32]u8,
    accepted: d.Position,

    pub fn validate(self: Receipt) !void {
        try self.request.validate();
        try self.accepted.validate();
        if ((self.state == .rejected) != (self.reason != .none) or
            (self.state != .applied and (self.matched != 0 or self.changed != 0))) return error.InvalidDocumentStatement;
        const observed = self.request.basis.source.observed;
        if (std.mem.allEqual(u8, &self.changes_digest, 0) or self.accepted.partition != observed.partition or self.accepted.next_lsn <= observed.next_lsn or self.changed > self.matched or
            (self.request.kind != .update and self.matched != self.changed)) return error.InvalidDocumentStatement;
    }
};

pub fn replica(principal: u64) [16]u8 {
    var bytes: [16]u8 = "SQLROW01".* ++ @as([8]u8, @splat(0));
    std.mem.writeInt(u64, bytes[8..16], principal, .big);
    return bytes;
}
