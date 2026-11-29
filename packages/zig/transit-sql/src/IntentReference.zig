//! SQL command projection over the database-owned frozen intent contract.
const c = @import("root.zig").catalog;
const g = @import("root.zig");
pub const Reference = c.DirectIntent.Reference;
pub const NamespaceChange = c.DirectIntent.NamespaceChange;
pub const max_bytes = c.DirectIntent.max_bytes;
pub const prefix_bytes = c.DirectIntent.prefix_bytes;
pub const encode = c.DirectIntent.encode;
pub const decode = c.DirectIntent.decode;
pub const bindingDigest = c.DirectIntent.bindingDigest;
pub const assertionDigest = c.DirectIntent.assertionDigest;
pub const namespaceDigest = c.DirectIntent.namespaceDigest;
pub fn commandKind(self: Reference) !g.results.Command {
    return switch (self) {
        .external => error.ExternalOperationOwnerRequired,
        .workload => error.WorkloadOperationRequired,
        .history => error.HistoricalOperationRequired,
        .branch => error.BranchOperationRequired,
        .transaction => error.TransactionOperationRequired,
        .transaction_call => |call| g.TransactionWork.command(call),
        .table => |value| switch (value.binding.action) {
            .create => .create_table,
            .alter, .rename => .alter_table,
            .drop => .drop_table,
            .insert => .insert,
            .update => .update,
            .delete => .delete,
            .truncate => .truncate,
        },
        .kv => |value| switch (value.kind) {
            .ddl => switch (value.binding.action) {
                .create => .create_kv,
                .alter, .rename => .alter_kv,
                .drop => .drop_kv,
                else => error.InvalidKVOperation,
            },
            .put => .put,
            .delete => .delete,
        },
        .log => |value| switch (value.binding.action) {
            .create => if (value.kind == .stream) .create_stream else .create_queue,
            .alter, .rename => if (value.kind == .stream) .alter_stream else .alter_queue,
            .drop => if (value.kind == .stream) .drop_stream else .drop_queue,
            else => error.InvalidLogIntent,
        },
        .name_assertion => |value| switch (value.action) {
            .create_if_not_exists => .create_table,
            .drop_if_exists => .drop_table,
        },
        .kv_name_assertion => |value| switch (value.action) {
            .create_if_not_exists => .create_kv,
            .drop_if_exists => .drop_kv,
        },
        .document_rows => |value| switch (value.request.kind) {
            .insert => .insert,
            .delete => .delete,
            .update => .update,
            .truncate => .truncate,
        },
        .document => |value| switch (value.binding.action) {
            .create => .create_document,
            .alter, .rename => .alter_document,
            .drop => .drop_document,
            else => error.InvalidDocumentIntent,
        },
        .document_name_assertion => |value| switch (value.action) {
            .create_if_not_exists => .create_document,
            .drop_if_exists => .drop_document,
        },
        .namespace_change => |value| switch (value.binding.action) {
            .create => .create_schema,
            .rename => .alter_schema,
            .drop => .drop_schema,
        },
    };
}
