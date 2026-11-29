//! An original private Document statement binds the transaction cut, workspace
//! revision, selected partition and complete logical change or deletion.
const std = @import("std");
const c = @import("root.zig");
const p = c.protocol;
const d = p.DataLifecycle;
const T = c.storage.DocumentTransaction;
pub const Request = struct {
    statement: p.Transaction.Statement,
    basis: d.Position,
    guard: p.Transaction.DocumentGuard,
    work: T.Change,
    pub fn validate(self: Request) !void {
        try self.work.requireStatement(self.statement);
        try self.basis.validate();
        try self.guard.validate();
        if (self.basis.next_lsn == 0 or !std.meta.eql(self.work.target().partition, self.guard.source.target)) return error.InvalidTransactionWork;
    }
};
pub const Outcome = union(enum) {
    provisional: T.Provisional,
    rejected: struct { statement: p.Transaction.Statement, reason: enum { conflict, invalid_change, limit } },
};
pub const Completed = struct {
    request: Request,
    outcome: Outcome,
    pub fn validate(self: Completed) !void {
        try self.request.validate();
        switch (self.outcome) {
            .provisional => |v| {
                try v.validate();
                if (!std.meta.eql(v.statement, self.request.statement) or !std.meta.eql(v.target, self.request.work.target()) or
                    (v.state != null) != (self.request.work == .mutation)) return error.InvalidTransactionWorkspace;
            },
            .rejected => |v| if (!std.meta.eql(v.statement, self.request.statement)) return error.InvalidTransactionWorkspace,
        }
    }
};
pub fn stagePayload(objects: c.storage.TransitObjectStore.ObjectStore, work: T.Change, bytes: []const u8) !void {
    if (work == .deletion) {
        if (bytes.len != 0) return error.InvalidTransactionWork;
        return;
    }
    const expected = work.mutation.payload;
    if (!std.meta.eql(c.storage.LogBatch.content(bytes), expected) or bytes.len > c.DirectTableProtocol.max_work_bytes) return error.InvalidTransactionWork;
    var name: [96]u8 = undefined;
    const accepted = try objects.putImmutable(try payloadKey(expected, &name), bytes, expected.sha256);
    if (accepted.size != expected.bytes or !std.meta.eql(accepted.sha256, expected.sha256)) return error.InvalidDocumentMutation;
}
pub fn payloadKey(content: d.Content, name: *[96]u8) ![]const u8 {
    try content.validate();
    if (content.bytes > c.DirectTableProtocol.max_work_bytes) return error.InvalidTransactionWork;
    return std.fmt.bufPrint(name, "document-payloads/{x}.data", .{&content.sha256});
}
pub fn loadPayload(allocator: std.mem.Allocator, objects: c.storage.TransitObjectStore.ObjectStore, work: T.Change) ![]const u8 {
    if (work == .deletion) return &.{};
    const expected = work.mutation.payload;
    var name: [96]u8 = undefined;
    const path = try payloadKey(expected, &name);
    const meta = try objects.head(path) orelse return error.DocumentPartMissing;
    if (meta.size != expected.bytes or !std.meta.eql(meta.sha256, expected.sha256)) return error.InvalidTransactionWork;
    const buffer = try allocator.alloc(u8, @intCast(expected.bytes));
    errdefer allocator.free(buffer);
    const bytes = try objects.getRange(path, 0, @intCast(buffer.len), buffer);
    if (!std.meta.eql(c.storage.LogBatch.content(bytes), expected)) return error.InvalidTransactionWork;
    if (bytes.ptr != buffer.ptr) @memcpy(buffer, bytes);
    return buffer;
}
