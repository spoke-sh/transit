//! Shared refusal classification for HTTP and typed local owner dispatch.
const std = @import("std");
const p = @import("transit_client").protocol;
pub const Refusal = struct { status: std.http.Status, code: p.ErrorCode };
pub fn table(err: anyerror) Refusal {
    const code: p.ErrorCode = switch (err) {
        error.InvalidBody => .InvalidBody,
        error.ManagedTableNotFound, error.DataflowRevisionNotFound => .NotFound,
        error.InvalidDataflowRevision, error.InvalidManagedTableRecord, error.InvalidManagedTableHead, error.InvalidDataflowDeclaration => .InvalidRequest,
        error.DataflowIdentityConflict, error.IncompleteDataflowCoverage, error.ManagedTableInitializationPending => .Conflict,
        error.InvalidRequest => .InvalidRequest,
        error.InvalidSinkEncoding, error.InvalidSinkHeader, error.InvalidSinkBudget, error.InvalidSinkRetryPolicy => .InvalidRequest,
        error.BranchOperationRequired, error.InvalidBranchCreation, error.InvalidBranchCursor, error.BranchIdentityConflict, error.BranchNotFound => .InvalidRequest,
        error.HistoricalOperationRequired, error.EmptyHistoricalSelection, error.InvalidHistoricalCursor, error.InvalidHistoricalLimits, error.InvalidHistoricalSelector, error.HistoricalObjectNotSelected, error.UnsupportedHistoricalTransaction => .InvalidRequest,
        error.HistoricalIdentityConflict, error.HistoricalNameConflict, error.HistoricalNamespaceConflict, error.HistoricalNotPublished, error.HistoricalRetentionOwned, error.HistoricalRetentionPending, error.HistoricalSourceChanged => .Conflict,
        error.HistoricalAuthorityChanged => .AccessDenied,
        error.HistoricalSnapshotReleased, error.BranchRetired => .QueryExpired,
        error.HistoricalObjectLimit => .StorageQuota,
        error.InvalidKVOperation, error.InvalidKVKey, error.KVValueTooLarge, error.KVBatchTooLarge, error.UnsupportedKVAlter => .InvalidRequest,
        error.InvalidDocumentSource, error.InvalidDocumentSourceChunk, error.InvalidDocumentSourceCursor, error.InvalidDocumentSourceLimits, error.DocumentSourceOperationRequired => .InvalidRequest,
        error.DocumentSourceResidentLimit, error.DocumentSourceWorkLimit => .StorageQuota,
        error.DocumentSourceMissing => .NotFound,
        error.InvalidDocumentSourceState, error.InvalidDocumentSourceTransition => .AuthorityUnavailable,
        error.InvalidDocumentTarget, error.InvalidDocumentIdentity, error.InvalidDocumentDeclaration, error.InvalidDocumentKeyColumn, error.InvalidDocumentPartitioning, error.InvalidDocumentLimits, error.InvalidDocumentRetention, error.InvalidDocumentProfile, error.InvalidDocumentProfileLimits, error.InvalidDocumentShredding, error.UnsupportedDocumentPrimaryKey, error.UnsupportedDocumentRepartition, error.DocumentPartitionKeyRequired => .InvalidRequest,
        error.InvalidDocumentMutation, error.InvalidDocumentLineage, error.InvalidDocumentReplica, error.InvalidDocumentCheckpoint, error.InvalidDocumentRead, error.InvalidDocumentRelease, error.InvalidDocumentCollection, error.InvalidDocumentCursor, error.DocumentSingleRevisionRequired, error.DocumentRevisionBeyondCut, error.DocumentPathTypeError, error.DocumentPathCapacity, error.DocumentLogicalCheckpointUnsupported, error.InvalidLogicalOperation, error.InvalidOrderedTree, error.InvalidOrderedSpan => .InvalidRequest,
        error.DocumentDeclarationConflict, error.DocumentPartitionConflict, error.DocumentMutationConflict, error.DocumentOperationConflict, error.DocumentDeletionConflict, error.DocumentCheckpointConflict, error.DocumentTargetConflict, error.DocumentRevisionConflict, error.DocumentReadConflict, error.DocumentDeleted, error.DocumentEpochFenced, error.DocumentReplicaFenced, error.DocumentReplicaSequenceGap, error.DocumentProfileConflict => .Conflict,
        error.DocumentReadReleased, error.DocumentReadMissing => .QueryExpired,
        error.DocumentHistoryUnavailable, error.DocumentReplicaReceiptExpired => .HistoryReclaimed,
        error.DocumentNotFound, error.DocumentPathMissing => .NotFound,
        error.DocumentReadLimitExceeded, error.DocumentDepthLimitExceeded, error.DocumentMutationLimitExceeded, error.DocumentEvaluationBudget, error.DocumentConflictLimitExceeded, error.DocumentSegmentBudget, error.DocumentScratchBudget => .StorageQuota,
        error.KVBuildBudget => .StorageQuota,
        error.InvalidTransactionTransfer, error.InvalidTransactionSettlement, error.InvalidTransactionDeadline, error.InvalidTransactionExecution, error.UnsupportedTransactionExecution, error.InvalidTransactionInput, error.MissingTransactionInput => .InvalidRequest,
        error.TransactionDeadlineElapsed => .DeadlineExpired,
        error.InvalidLogIntent, error.InvalidWorkloadIntent, error.ClientTokenBudget => .InvalidRequest,
        error.InvalidWorkloadResultBudget, error.WorkloadResultRowTooLarge, error.WorkloadResultUnavailable => .InvalidRequest,
        error.WorkloadResultConflict, error.WorkloadResultClosed => .Conflict,
        error.InvalidWorkloadProjection, error.WorkloadProjectionUnavailable => .InvalidRequest,
        error.WorkloadProjectionSourceChanged => .Conflict,
        error.InvalidQueueWait, error.InvalidStreamWait, error.InvalidWaitHint => .InvalidRequest,
        error.QueueWaitCapacity, error.StreamWaitCapacity, error.NotificationCapacityExceeded => .ControlCapacity,
        error.CatalogDenied, error.TableDelegationDenied, error.InvalidAuthorizationCredential, error.AuthorizationChanged, error.TransactionAuthorityChanged => .AccessDenied,
        error.TableDefinitionChanged => .TableDefinitionChanged,
        error.CatalogDefinitionChanged => .Conflict,
        error.LogDeclarationConflict, error.LogOperationConflict, error.LogAppendConflict, error.LogPayloadConflict, error.LogPartitionConflict, error.LogProducerConflict, error.LogProducerFenced, error.LogProducerSequenceGap, error.LogProducerReceiptExpired, error.LogGroupAssignmentConflict, error.LogGroupFenced, error.LogGroupRequired, error.LogOffsetConflict, error.LogRetentionWindowElapsed, error.StreamReadConflict => .Conflict,
        error.StreamReadReleased, error.StreamReadMissing, error.QueueReadReleased => .QueryExpired,
        error.LogRangeExpired => .HistoryReclaimed,
        error.InvalidSourceCaptureReader, error.SourceCaptureCursorUnauthenticated => .InvalidRequest,
        error.SourceCaptureNotPublished => .NotFound,
        error.SourceCapturePublicationPending => .Conflict,
        error.ClientRoutingRecovering, error.SourceCaptureReadUnavailable => .AuthorityUnavailable,
        error.StreamCursorUnauthenticated, error.InvalidStreamProgress, error.InvalidStreamPayload, error.InvalidStreamRead, error.InvalidStreamReadBudget, error.StreamReadByteBudgetTooSmall, error.StreamTimestampNotDeclared, error.InvalidLogGroup, error.InvalidLogGroupAssignment, error.InvalidLogProducer, error.InvalidLogAppend, error.InvalidLogBatch, error.InvalidLogRowMetadata, error.LogOffsetBeyondCut, error.LogBatchTooLarge, error.LogAppendLimitExceeded => .InvalidRequest,
        error.LogTimeUnavailable, error.QueueTimeUnavailable => .ClockUnavailable,
        error.LogTimeRegression => .ClockRollback,
        error.QueueDestinationChanged, error.QueueDependencyRetained => .Conflict,
        error.QueueClaimConflict, error.QueueSettlementConflict, error.QueueLeaseFenced, error.QueueLeaseExpired, error.QueueReadReleaseConflict => .Conflict,
        error.QueueLeaseCapacityExceeded, error.CandidateObjectBudgetExceeded, error.QueueCheckpointBacklog, error.QueueLeaseEpochExhausted, error.QueueAttemptExhausted => .StorageQuota,
        error.InvalidQueueReadRelease, error.InvalidQueuePayload, error.InvalidQueueScheduleBudget, error.InvalidQueueReadBudget, error.QueueReadBudgetExceeded, error.InvalidQueueCursor, error.InvalidQueueClaim, error.InvalidQueueSettlement, error.QueueLeaseDeadlineOverflow, error.QueueRetryDeadlineOverflow, error.QueueClaimLimitExceeded, error.InvalidQueueLeaseDuration, error.QueueClaimMissing => .InvalidRequest,
        error.InvalidLogCatalogIntent, error.CatalogKindMismatch, error.InvalidLogPartitioning, error.InvalidLogRetention, error.InvalidLogLimits, error.InvalidStreamPolicy, error.InvalidQueuePolicy, error.InvalidQueueBackoff, error.InvalidQueuePartitionKey, error.InvalidQueueDestination, error.QueueDestinationSchemaMismatch, error.UnsupportedLogRepartition, error.UnsupportedLogKeyChange, error.UnsupportedLogPrimaryKey, error.InvalidLogKeyColumn => .InvalidRequest,
        error.BranchNameConflict, error.BranchSourceChanged, error.StaleBranchHead, error.BranchRetentionOwned, error.BranchNotPublished, error.StaleStorageEpoch, error.StaleClientLease, error.ClientTokenConflict, error.ClientBudgetConflict, error.OwnedRecordClosed, error.OwnedRecordPending, error.OwnedRecordAttached, error.OwnedRecordRetained, error.ClientOperationConflict, error.ClientOperationPending, error.TransactionCatalogChanged, error.TransactionConflict, error.TransactionIdentityConflict, error.TransactionPrepared, error.TransactionFrozen, error.TransactionRecordPending, error.TransactionRecordClosed, error.TransactionStatementConflict, error.TransactionStatementPending, error.TransactionControlPending, error.TransactionControlConflict, error.TransactionReadConflict, error.TransactionWriteConflict => .Conflict,
        error.ClientTokenCapacity, error.TransactionCapacity, error.TransactionAccountCapacity, error.TransactionMemoryLimit, error.TransactionWorkspaceLimit, error.TransactionStatementLimit, error.TransactionSavepointLimit, error.TransactionControlLimit => .StorageQuota,
        error.TransactionOperationRequired, error.InvalidTransactionBegin, error.InvalidTransactionTarget, error.InvalidTransactionParticipant, error.InvalidTransactionDirectory, error.InvalidTransactionLimits, error.MissingTransactionDirectory, error.UnsupportedTransactionParticipant, error.ReadOnlyTransaction, error.InvalidTransactionWork, error.TransactionObjectNotSelected, error.TransactionCutNotAcquired, error.InvalidTransactionRead, error.UnsupportedTransactionRead, error.InvalidTransactionSavepoint, error.TransactionSavepointMissing => .InvalidRequest,
        error.SourceChanged, error.DataIdentityConflict, error.CatalogObjectBusy, error.CatalogObservationChanged, error.TableDataChanged, error.TableHistoryConflict, error.NamedResourceNotAdmitted, error.NamedResourceAllocationUnreconciled, error.NamedResourceAllocationMismatch, error.NamedResourceIdentityConflict, error.NativeAllocationSequenceChanged, error.NativeAllocationBusy => .Conflict,
        error.TableSnapshotReleased, error.TableSnapshotNotPinned, error.TransactionReadChanged => .QueryExpired,
        error.TableHistoryMissing, error.WalHistoryMissing, error.WalHistoryTrimmed => .HistoryReclaimed,
        error.CheckConstraintViolation, error.InvalidConstraintCount, error.InvalidConstraintName, error.InvalidConstraintIdentity, error.DuplicateConstraintIdentity, error.DuplicateConstraintName, error.ReusedConstraintIdentity, error.InvalidCheckConstraint, error.IncompatibleCheckColumns, error.UnsupportedCheckExpression, error.InvalidForeignKeyArity, error.InvalidForeignKeyAction, error.InvalidForeignKeyEnforcement, error.DuplicateForeignKeyColumn, error.ForeignKeyDefinitionRequired, error.ForeignKeySourceLimit, error.ForeignKeyScopeUnsupported, error.ForeignKeyTargetMismatch, error.ForeignKeyTargetChanged, error.ForeignKeyTargetNotUniqueKey, error.IncompatibleForeignKeyColumnType, error.ForeignKeySetNullRequiresNullableColumn, error.ForeignKeyIndexEnforcementUnavailable, error.TableDependencyOwned, error.ColumnReferencedByCheckConstraint, error.ColumnReferencedByForeignKey, error.OnlinePhasedRewriteRequired => .InvalidRequest,
        error.CatalogDependencyOwned, error.InvalidCatalogDescriptor, error.UnsupportedCatalogView, error.UnsupportedForeignLayout, error.ForeignValueMalformed => .InvalidRequest,
        error.InvalidSchemaProjection, error.IncompatibleSchemaProjection => .InvalidRequest,
        error.InvalidTableBasis, error.TableHistoryRetentionRequired, error.IncompatibleColumnEncoding, error.IncompatibleColumnCollation, error.UnsupportedColumnCollation, error.IbmHfpUnderflow, error.IbmHfpOverflow, error.UnrepresentableEbcdic037, error.UnrepresentableEbcdic1047 => .InvalidRequest,
        error.ClientOperationMissing, error.InvalidOwnedRecord, error.OwnedRecordOperationRequired, error.InvalidDirectRecord, error.InvalidTransactionRecord, error.DirectRecordMissing, error.InvalidClientToken, error.InvalidPlanEncoding, error.InvalidProjection, error.InvalidTableBinary, error.TablePayloadTooLarge, error.InvalidTableMutationIntent, error.InvalidInsertRowIdentity, error.InvalidTableStatementIntent, error.InvalidTableAccessRequest, error.InvalidMutationPlan, error.MutationBatchTooLarge, error.UnsupportedTableMutationShape, error.TableBatchTooLarge, error.InvalidTableReadBudget, error.InvalidTableCursor, error.InvalidTableSnapshotCursor, error.TableReadBudgetTooSmall, error.InvalidTableKey, error.TableSchemaChanged => .InvalidRequest,
        else => return native(err),
    };
    return .{ .code = code, .status = status(code) };
}
pub fn native(err: anyerror) Refusal {
    const denied = switch (err) {
        error.Unauthorized, error.Forbidden, error.WrongProtocolRealm, error.SignatureVerificationFailed, error.IdentityElement, error.NonCanonical, error.InvalidEncoding, error.UnknownAuthorizationRole, error.UnknownAuthorizationObject, error.UnknownAuthorizationGrant, error.UnknownAuthorizationChange, error.UnknownRoleMembership, error.RetiredAuthorizationRole, error.RetiredAuthorizationObject, error.InvalidAuthorizationDomain => true,
        else => false,
    };
    if (denied) return .{ .status = .forbidden, .code = .AccessDenied };
    const code = std.meta.stringToEnum(p.ErrorCode, @errorName(err)) orelse .AuthorityUnavailable;
    return .{ .code = code, .status = switch (code) {
        .Conflict, .TableDefinitionChanged, .QueryExpired, .HistoryReclaimed, .StaleAuthorizationRevision, .StaleAuthorizationCredential, .AuthorizationSubjectDenied => .conflict,
        .AuthorityUnavailable, .ClockRollback, .ClockUnavailable, .DeadlineUncertain, .UntrustedTime, .AdmissionClosed, .ControlCapacity, .StorageQuota => .service_unavailable,
        else => .unprocessable_entity,
    } };
}
fn status(code: p.ErrorCode) std.http.Status {
    return switch (code) {
        .AccessDenied => .forbidden,
        .NotFound => .not_found,
        .InvalidRequest, .InvalidBody => .bad_request,
        .Conflict, .TableDefinitionChanged, .QueryExpired, .HistoryReclaimed, .StaleAuthorizationRevision, .StaleAuthorizationCredential, .AuthorizationSubjectDenied => .conflict,
        .AuthorityUnavailable, .ClockRollback, .ClockUnavailable, .DeadlineUncertain, .UntrustedTime, .AdmissionClosed, .ControlCapacity, .StorageQuota => .service_unavailable,
        else => .unprocessable_entity,
    };
}
