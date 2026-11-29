//! Finite database query execution over authorized direct Table owners.
//! No actor turns, captured-job scheduler or application behavior dependencies.
pub const catalog = @import("transit_catalog");
pub const fuze = @import("transit_fuze");
pub const protocol = @import("transit_protocol");
pub const storage = catalog.storage;
pub const QueryMemory = fuze.MemoryBudget;
pub const RetainedTableInput = @import("RetainedTableInput.zig");
pub const RetainedSelectUpload = @import("RetainedSelectUpload.zig");
pub const RetainedTableJob = @import("RetainedTableJob.zig");
pub const RetainedTableQueue = @import("RetainedTableQueue.zig");
pub const RetainedTableResult = @import("RetainedTableResult.zig");
pub const RetainedDocumentQuery = @import("RetainedDocumentQuery.zig");
pub const RetainedTableSelect = @import("RetainedTableSelect.zig");
pub const DirectDocumentRetention = @import("DirectDocumentRetention.zig");
pub const DirectTableRetention = @import("DirectTableRetention.zig");
pub const DirectDocumentSelect = @import("DirectDocumentSelect.zig");
pub const DirectTableQuery = @import("DirectTableQuery.zig");
pub const DirectTablePrepared = @import("DirectTablePrepared.zig");
pub const DirectDocumentProjection = @import("DirectDocumentProjection.zig");
pub const DirectStreamSliceScan = @import("DirectStreamSliceScan.zig");
pub const DirectRelationalCompilation = @import("DirectRelationalCompilation.zig");
pub const DirectRelationalTables = @import("DirectRelationalTables.zig");
pub const DirectRelationalQuery = @import("DirectRelationalQuery.zig");
pub const RelationalSpill = @import("RelationalSpill.zig");
pub const ComputePool = @import("ComputePool.zig");
pub const RelationalBridge = @import("RelationalBridge.zig");
pub const TableChangeReader = @import("TableChangeReader.zig");
pub const ManagedTable = @import("ManagedTable.zig");
pub const ApplicationData = @import("ApplicationData.zig");
pub const ApplicationDeadline = @import("ApplicationDeadline.zig");
pub const ApplicationBinding = @import("ApplicationBinding.zig");
pub const ApplicationSql = @import("ApplicationSql.zig");
pub const ApplicationDeclaration = @import("ApplicationDeclaration.zig");
pub const ApplicationExecution = @import("ApplicationExecution.zig");
pub const ApplicationEffect = @import("ApplicationEffect.zig");
pub const ApplicationEffectRequest = @import("ApplicationEffectRequest.zig");
pub const ApplicationReadSet = @import("ApplicationReadSet.zig");
pub const ApplicationRecovery = @import("ApplicationRecovery.zig");
pub const ApplicationHost = @import("ApplicationHost.zig");
pub const ApplicationTransaction = @import("ApplicationTransaction.zig");
pub const ApplicationInvocation = @import("ApplicationInvocation.zig");
pub const ManagedApplication = @import("ManagedApplication.zig");
pub const ManagedInspection = @import("ManagedInspection.zig");
pub const ManagedRevision = @import("ManagedRevision.zig");
test {
    _ = @import("direct_table_count_range_test.zig");
    @import("std").testing.refAllDecls(@This());
}
