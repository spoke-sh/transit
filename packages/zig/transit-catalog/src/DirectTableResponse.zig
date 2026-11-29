//! Pure response attribution and bounded decoding. Transport authenticity and
//! actual acceptance remain the service's responsibility, not a hash comparison.
const std = @import("std");
const c = @import("root.zig");
const p = c.protocol;
const d = p.DataLifecycle;
const w = c.DirectTableProtocol;
const P = c.storage.TablePartition;

fn definition(connection: w.Connection, stored: c.storage.TableDeclaration.Stored) !void {
    try stored.validate();
    if (stored.kind != .table) return error.InvalidTableResponse;
    try connection.object(stored.interpretation.object);
}
fn frontier(position: d.Position, changed_lsn: u64) !void {
    try position.validate();
    if (position.next_lsn == 0 or changed_lsn > position.next_lsn) return error.InvalidTableResponse;
}
fn projectionEnvelope(connection: w.Connection, expected: w.Snapshot, handle: P.SnapshotHandle, logical: c.storage.TableDeclaration.Stored, accepted: d.Position) !void {
    if (!std.meta.eql(expected.handle, handle) or !std.meta.eql(expected.object, logical.interpretation.object)) return error.InvalidTableResponse;
    try definition(connection, logical);
    try accepted.validate();
    if (accepted.next_lsn == 0 or logical.retired) return error.InvalidTableResponse;
}
fn schema(allocator: std.mem.Allocator, binary: w.Binary, stored: c.storage.TableDeclaration.Stored) !void {
    const bytes = try binary.decode(allocator, c.fuze.TableSchema.max_bytes);
    defer allocator.free(bytes);
    var decoded = try c.fuze.TableSchema.decode(allocator, bytes);
    defer decoded.deinit();
    if (decoded.schema.object != stored.interpretation.object.object or !std.mem.eql(u8, &try decoded.schema.fingerprint(), &stored.schema_fingerprint)) return error.InvalidTableResponse;
}

/// Names and native references are part of the accepted definition, not an
/// independently mutable hint attached to an otherwise valid row schema.
fn metadata(allocator: std.mem.Allocator, value: w.Definition) !void {
    const bytes = try value.schema.decode(allocator, c.fuze.TableSchema.max_bytes);
    defer allocator.free(bytes);
    var decoded = try c.fuze.TableSchema.decode(allocator, bytes);
    defer decoded.deinit();
    const properties: c.DirectCatalog.Properties = .{ .document = value.document, .native_binding = value.native_binding, .namespace = value.namespace, .authorization = value.authorization, .name = value.name };
    var encoded: [c.storage.TableDeclaration.max_properties_bytes]u8 = undefined;
    var declaration = try c.storage.TableDeclaration.prepare(allocator, .{ .kind = value.interpretation.kind, .object = value.interpretation.interpretation.object, .revision = value.interpretation.interpretation.revision, .schema = decoded.schema, .properties = try properties.encode(&encoded) });
    defer declaration.deinit();
    if (!std.meta.eql(value.interpretation, try declaration.stored())) return error.InvalidTableResponse;
}

fn workspace(request: *const w.Request, value: ?p.Transaction.ReadView, interpretation: d.Definition, position: d.Position, changed_lsn: u64, handle: ?P.SnapshotHandle) !void {
    const context = request.transaction orelse {
        if (value != null) return error.InvalidTableResponse;
        return;
    };
    const view = value orelse return error.InvalidTableResponse;
    try view.validate();
    try context.key.connection.owner(view.cut.begin.identity.begin);
    if (!std.meta.eql(view.revision, context.revision) or !std.meta.eql(view.source.source.interpretation, interpretation) or
        !std.meta.eql(view.source.source.accepted, position) or view.source.changed_lsn != changed_lsn) return error.InvalidTableResponse;
    if (handle) |selected| if (!std.meta.eql(selected.owner, view.cut.begin.identity.begin) or !std.meta.eql(selected.content, view.private)) return error.InvalidTableResponse;
}

fn resourceMetadata(allocator: std.mem.Allocator, connection: w.Connection, value: c.DirectCatalog.ResourceView) !void {
    try value.definition.validate();
    try connection.object(value.definition.object);
    try value.position.validate();
    if (value.position.next_lsn == 0 or !std.meta.eql(value.interpretation, try value.definition.interpretation(allocator))) return error.InvalidTableResponse;
}
fn storage(connection: w.Connection, object: d.Object, limit: u16, value: c.DirectCatalog.StorageObservation) !void {
    try definition(connection, value.interpretation);
    try frontier(value.position, value.changed_lsn);
    const pending = value.pending;
    if (!std.meta.eql(value.interpretation.interpretation.object, object) or value.position.next_lsn == 0 or
        pending.rows > limit or pending.rows > value.live_rows or (pending.rows == 0) != (pending.oldest_lsn == null) or
        (pending.rows == 0) != (pending.bytes == 0) or (!pending.complete and (pending.rows != limit or pending.rows >= value.live_rows)) or
        value.archive_through >= value.position.next_lsn or value.history_floor > value.position.next_lsn or value.next_segment == 0) return error.InvalidTableResponse;
    if (pending.oldest_lsn) |oldest| if (oldest >= value.position.next_lsn) return error.InvalidTableResponse;
    if (value.recovery_through) |through| if (through == 0 or through >= value.position.next_lsn) return error.InvalidTableResponse;
    value.maintenance.validate(.{ .next_lsn = value.position.next_lsn, .next_segment = value.next_segment, .archive = .{ .through = value.archive_through } }) catch return error.InvalidTableResponse;
}
fn evidence(binding: d.Binding, value: P.Evidence) !void {
    return stateEvidence(.table, binding, value);
}
pub fn stateEvidence(kind: c.storage.TableDeclaration.Kind, binding: d.Binding, value: P.Evidence) !void {
    try binding.requireSame(value.binding);
    if (value.transaction) |decision| {
        try decision.validate();
        if (decision.outcome != .committed or binding.action != .update or
            !std.meta.eql(decision.attempt.operation, binding.identity) or
            !std.mem.eql(u8, &decision.attempt.workspace.sha256, &binding.intent)) return error.InvalidTableResponse;
    }
    try value.resulting.validate();
    if (value.resulting.kind != kind) return error.InvalidTableResponse;
    try value.outcome.position.validate();
    if (!std.meta.eql(value.resulting.interpretation.object, binding.target) or
        value.outcome.position.next_lsn == 0 or value.outcome.affected > value.outcome.matched or
        value.resulting.retired != (binding.action == .drop)) return error.InvalidTableResponse;
    const expected_revision = switch (binding.action) {
        .create => @as(u64, 1),
        .alter, .rename, .drop => try std.math.add(u64, binding.expected_definition.?.revision, 1),
        .insert, .update, .delete, .truncate => binding.expected_definition.?.revision,
    };
    if (value.resulting.interpretation.revision != expected_revision) return error.InvalidTableResponse;
    if (binding.action == .insert or binding.action == .update or binding.action == .delete or binding.action == .truncate) {
        if (!std.meta.eql(binding.expected_definition.?, value.resulting.interpretation)) return error.InvalidTableResponse;
    }
    if (binding.expected_data) |expected| if (value.outcome.position.partition != expected.partition or value.outcome.position.next_lsn <= expected.next_lsn) return error.InvalidTableResponse;
}
fn ddl(binding: d.Binding, value: c.DirectCatalog.Observation) !void {
    return stateDdl(.table, binding, value);
}
pub fn stateDdl(kind: c.storage.TableDeclaration.Kind, binding: d.Binding, value: c.DirectCatalog.Observation) !void {
    switch (value) {
        .not_observed => {},
        .committed => |result| try stateEvidence(kind, binding, result),
        .finalizing => |value_| {
            try stateEvidence(kind, binding, value_.evidence);
            try binding.requireSame(value_.operation.binding);
            if (!value_.operation.pending() or !value_.operation.requires_settlement) return error.InvalidTableResponse;
        },
        inline .admitted, .rejected, .cancelled => |operation, tag| {
            try binding.requireSame(operation.binding);
            try operation.intent.validate();
            if ((operation.phase == .rejected) != (operation.reason != .none)) return error.InvalidTableResponse;
            const valid = switch (tag) {
                .admitted => operation.phase == .admitted or (operation.phase == .ready and binding.action == .create),
                .rejected => operation.phase == .rejected,
                .cancelled => operation.phase == .cancelled,
                else => unreachable,
            };
            if (!valid) return error.InvalidTableResponse;
        },
    }
}
fn rows(binding: d.Binding, value: P.OperationState) !void {
    switch (value) {
        .not_observed => {},
        .committed => |result| try evidence(binding, result),
        inline .admitted, .rejected, .cancelled => |operation, tag| {
            try binding.requireSame(operation.binding);
            try operation.validate();
            if (!std.mem.eql(u8, @tagName(operation.phase), @tagName(tag))) return error.InvalidTableResponse;
        },
    }
}

/// Validate each response against its exact request. Callers that consume pages
/// also bind them to the retained Source and decode FTR1 rows under its schema.
pub fn validate(allocator: std.mem.Allocator, request: w.Request, response: w.Response) !void {
    return validateRef(allocator, &request, &response);
}

pub noinline fn validateRef(allocator: std.mem.Allocator, request: *const w.Request, response: *const w.Response) !void {
    try request.validate(allocator);
    if (response.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    try p.Authorization.revision(response.policy_revision);
    const subject = response.subject;
    const original = if (request.closure) |closure|
        (try closure.proof(request.delegation.?, allocator)).claim
    else if (request.borrow) |borrow| (try borrow.proof(request.delegation.?, allocator)).claim else if (request.delegation) |delegation| delegation.proof.claim else request.proof.claim;
    try p.Authorization.roleId(subject.login_role);
    try p.Authorization.roleId(subject.role);
    if (subject.principal != request.connection.principal or subject.audience != request.connection.audience or
        subject.credential_epoch != original.credential_epoch or subject.role != (request.connection.role orelse subject.login_role) or
        !std.mem.eql(u8, &subject.context, &original.context)) return error.InvalidTableResponse;
    if (!std.mem.eql(u8, &response.context, &try w.Request.context(request.input(), allocator))) return error.InvalidTableResponse;
    const expected: std.meta.Tag(w.Result) = switch (request.action) {
        .document_source => .document_source,
        .document_data => .document_data,
        .stream => .stream,
        .capture_read => .capture_read,
        .queue => .queue,
        .workload_result => .workload_result,
        .branch => .branch,
        .historical_catalog => .historical_catalog,
        .descriptor => .descriptor,
        .source => .source,
        .schema_projection => .schema_projection,
        .kv => .kv,
        .kv_declaration => .kv_declaration,
        .kv_lookup => .kv_lookup,
        .kv_list => .kv_list,
        .document_declaration => .document_declaration,
        .document_lookup => .document_lookup,
        .document_list => .document_list,
        .transaction => .transaction,
        .record => .record,
        .managed_inspection => .managed_inspection,
        .client_token => .client_token,
        .client_progress => .client_progress,
        .initialize => .initialized,
        .describe => .description,
        .namespace => .namespace,
        .namespaces => .namespaces,
        .namespace_preview => .namespace_preview,
        .namespace_operation => .namespace_operation,
        .dependency_operation => .dependency_operation,
        .dependency_state => .dependency_state,
        .dependencies => .dependencies,
        .resource_preview => .resource_preview,
        .resource_operation => .resource_operation,
        .resource_lookup => .resource_lookup,
        .resource_list => .resource_list,
        .log_preview => .log_preview,
        .document_tree_preview => .document_tree_preview,
        .log_admit => .log_admitted,
        .document_tree_admit => .document_tree_admitted,
        .log_operation => .log_operation,
        .document_tree_operation => .document_tree_operation,
        .log_lookup => .log_lookup,
        .document_tree_lookup => .document_tree_lookup,
        .log_list => .log_list,
        .document_tree_list => .document_tree_list,
        .log_pending => .log_pending,
        .document_tree_pending => .document_tree_pending,
        .check, .check_set => .checked,
        .list => .list,
        .native_binding => .native_binding,
        .lookup => .lookup,
        .observe => .observation,
        .storage => .storage,
        .flush => .flush,
        .read_current => .current_read,
        .read_authority => .read_authority,
        .name_assertion => .name_assertion,
        .preview => .preview,
        .name_preview => .name_preview,
        .preview_rows, .preview_statement => .row_preview,
        .stage => .staged,
        .admit_ddl => .ddl,
        .admit_rows, .admit_statement => .rows,
        inline .operation, .admit_saved, .commit_saved => |value| switch (value.binding.action) {
            .create, .alter, .rename, .drop => .ddl,
            .insert, .update, .delete, .truncate => .rows,
        },
        .pin, .retain_history => .pin,
        .history_start, .history_source => .history_source,
        .history => .history,
        .history_scan => .history_page,
        .pin_status => .pin_state,
        .snapshot => .snapshot,
        .projection_definitions => .projection_definitions,
        .projection_locations => .projection_locations,
        .read_key => .point,
        .scan, .column_scan => .page,
        .filter_scan => .filtered_page,
        .key_range => .key_range,
        .release => .released,
    };
    if (std.meta.activeTag(response.result) != expected) return error.InvalidTableResponse;
    switch (response.result) {
        .document_source, .document_data, .stream, .capture_read, .queue, .workload_result, .branch, .source, .descriptor, .historical_catalog, .schema_projection, .kv, .kv_declaration, .kv_lookup, .document_declaration, .document_lookup, .transaction, .managed_inspection => try validateData(allocator, request, response),
        .record => try validateRecord(allocator, request, response),
        .client_progress, .client_token => try validateProgress(allocator, request, response),
        .storage, .flush, .resource_preview, .log_preview, .document_tree_preview, .log_admitted, .document_tree_admitted, .log_operation, .document_tree_operation, .log_lookup, .document_tree_lookup, .log_list, .document_tree_list, .log_pending, .document_tree_pending => try validateStorageMetadata(allocator, request, response),
        .resource_operation, .resource_lookup, .resource_list, .dependency_operation, .dependency_state, .dependencies, .namespace_preview, .namespace_operation, .read_authority => try validateCatalog(allocator, request, response),
        .name_assertion, .staged, .preview, .name_preview, .row_preview => try validatePreview(allocator, request, response),
        .initialized, .released, .checked, .description, .namespace, .namespaces, .native_binding, .lookup, .observation, .current_read, .list, .kv_list, .document_list => try validateObservation(allocator, request, response),
        .ddl, .rows, .pin_state, .pin, .snapshot, .projection_definitions, .projection_locations, .point, .page, .filtered_page, .key_range, .history_page, .history_source, .history => try validateTable(allocator, request, response),
    }
}

noinline fn validateData(allocator: std.mem.Allocator, request: *const w.Request, response: *const w.Response) !void {
    switch (response.result) {
        .document_source => |value| try value.validate(allocator, request.action.document_source),
        .document_data => |value| {
            try value.validate(allocator, request.action.document_data);
            if (request.delegation) |grant| try value.requireDelegatedCut(grant);
        },
        .stream => |value| try c.DirectStreamResponse.validate(allocator, request.connection, request.action.stream, value),
        .capture_read => |value| {
            try c.DirectSourceRead.validateResult(allocator, request.connection, request.action.capture_read, value);
            if (value == .opened and value.opened.handle.role != response.subject.role) return error.InvalidTableResponse;
        },
        .queue => |value| try c.DirectQueueResponse.validate(allocator, request.connection, request.action.queue, value),
        .workload_result => |value| try c.DirectWorkloadResultProtocol.validate(allocator, request.connection, request.action.workload_result, value),
        .branch => |value| try c.DirectBranch.validateResult(allocator, request.connection, request.action.branch, value),
        .source => |value| {
            try c.DirectSource.validateResult(allocator, request.connection, request.action.source, value);
            if (value == .page) if (value.page.next) |cursor| if (cursor.role != response.subject.role) return error.InvalidTableResponse;
        },
        .descriptor => |value| try c.DirectDefinition.validateResult(allocator, request.connection, request.action.descriptor, value),
        .historical_catalog => |value| try c.DirectHistory.validateResult(allocator, request.connection, request.action.historical_catalog, value),
        .schema_projection => |value| try c.DirectSchemaProjection.validateResult(allocator, request.connection, request.action.schema_projection, value),
        .kv => |value| {
            try c.DirectKVResponse.validate(allocator, request.action.kv, value);
            if (request.delegation) |grant| switch (value) {
                .prefix => |page| grant.requireSource(page.page.interpretation.interpretation, page.page.accepted) catch return error.InvalidKVResponse,
                .retained => |source| grant.requireSource(source.interpretation.interpretation, source.accepted) catch return error.InvalidKVResponse,
                else => {},
            };
            if (value == .value) try workspace(request, value.value.workspace, value.value.interpretation.interpretation, value.value.position, value.value.changed_lsn, null);
        },
        .kv_declaration => |value| try c.DirectKVResponse.declaration(allocator, request.action.kv_declaration, value),
        .kv_lookup => |maybe| if (maybe) |value| {
            try c.DirectKVResponse.definition(allocator, value);
            try request.connection.object(value.interpretation.interpretation.object);
            if (value.retired or value.namespace != request.action.kv_lookup.namespace or !std.mem.eql(u8, value.name.slice(), request.action.kv_lookup.name)) return error.InvalidKVResponse;
        },
        .document_declaration => |value| {
            const req = request.action.document_declaration;
            const original_binding = req.declaration.ddl.binding;
            if ((req.command == .preview) != (value == .preview)) return error.InvalidTableResponse;
            switch (value) {
                .operation => |op| {
                    if (req.command == .admit and op == .not_observed) return error.InvalidTableResponse;
                    try ddl(original_binding, op);
                },
                .preview => |prev| {
                    try original_binding.requireSame(prev.binding);
                    try frontier(prev.directory_position, 0);
                },
            }
        },
        .document_lookup => |maybe| if (maybe) |found| {
            try found.policy.validate();
            const value = found.definition;
            if (!std.meta.eql(value.document, @as(?c.fuze.DocumentDdl.Policy, found.policy))) return error.InvalidTableResponse;
            try workspace(request, value.workspace, value.interpretation.interpretation, value.position, value.changed_lsn, null);
            try definition(request.connection, value.interpretation);
            try value.name.validate();
            try frontier(value.position, value.changed_lsn);
            if (value.interpretation.retired or value.namespace != request.action.document_lookup.namespace or !std.mem.eql(u8, value.name.slice(), request.action.document_lookup.name)) return error.InvalidTableResponse;
            try metadata(allocator, value);
        },
        .transaction => |value| try c.DirectTransactionRequest.validateResult(request.action.transaction, value),
        .managed_inspection => |value| try value.validate(allocator, request.action.managed_inspection),
        else => unreachable,
    }
}

noinline fn validateRecord(allocator: std.mem.Allocator, request: *const w.Request, response: *const w.Response) !void {
    switch (response.result) {
        .record => |value| {
            try value.reference.validate();
            const input = request.action.record;
            if (!std.meta.eql(value.reference.scope, input.scope())) return error.DataIdentityConflict;
            switch (input) {
                .stage_transaction => |staged| {
                    if (value.bytes != null) return error.InvalidTableResponse;
                    const payload = try staged.bytes.decode(allocator, c.DirectRecord.max_bytes);
                    defer allocator.free(payload);
                    const bytes = try c.DirectTransactionRecord.encode(allocator, staged.transaction, staged.format, payload);
                    defer allocator.free(bytes);
                    try value.reference.requireSame(try c.DirectRecord.reference(staged.transaction.scope(), c.DirectTransactionRecord.format, bytes));
                },
                .stage => |staged| {
                    if (value.bytes != null) return error.InvalidTableResponse;
                    const bytes = try staged.bytes.decode(allocator, c.DirectRecord.max_bytes);
                    defer allocator.free(bytes);
                    try value.reference.requireSame(try c.DirectRecord.reference(staged.scope, staged.format, bytes));
                },
                .read => |saved| {
                    try saved.requireSame(value.reference);
                    const bytes = try (value.bytes orelse return error.InvalidTableResponse).decode(allocator, c.DirectRecord.max_bytes);
                    defer allocator.free(bytes);
                    try saved.requireSame(try c.DirectRecord.reference(saved.scope, saved.format, bytes));
                },
            }
        },
        else => unreachable,
    }
}

noinline fn validateProgress(allocator: std.mem.Allocator, request: *const w.Request, response: *const w.Response) !void {
    switch (response.result) {
        .client_progress => |value| {
            const input = request.action.client_progress;
            if (input == .commit_table) {
                if (value != .table_commit) return error.InvalidTableResponse;
                const result = value.table_commit;
                const receipt = result.progress.receipt;
                try result.progress.validate();
                try receipt.binding.retry(input.commit_table);
                if (result.outcome) |outcome| {
                    if (!receipt.binding.canCommitTable() or result.progress.pending or result.progress.cancel or
                        (outcome != .committed and outcome != .rejected) or !std.meta.eql(receipt.position, result.progress.revision)) return error.InvalidTableResponse;
                    try rows(receipt.binding.intent.table.binding, outcome);
                    if (outcome == .committed and (!std.meta.eql(outcome.committed.outcome.position, receipt.position) or outcome.committed.transaction != null)) return error.InvalidTableResponse;
                    if (outcome == .rejected and (outcome.rejected.basis.position.partition != receipt.position.partition or outcome.rejected.basis.position.next_lsn >= receipt.position.next_lsn)) return error.InvalidTableResponse;
                }
            } else if (input == .list) {
                if (value != .page) return error.InvalidTableResponse;
                var previous = input.list.after orelse 0;
                var count: usize = 0;
                var ended = false;
                for (value.page.entries) |slot| {
                    const state = slot orelse {
                        ended = true;
                        continue;
                    };
                    try state.validate();
                    if (ended or state.source != null or state.capture != null or state.id() <= previous or !std.meta.eql(state.receipt.binding.key.scope(), input.scope()) or (input.list.pending and !state.pending)) return error.InvalidTableResponse;
                    previous = state.id();
                    count += 1;
                }
                if (value.page.next) |next| {
                    if (next <= (input.list.after orelse 0) or next < previous or next > p.max_counter or
                        (count == value.page.entries.len and next != previous)) return error.InvalidTableResponse;
                }
            } else {
                if (value != .state) return error.InvalidTableResponse;
                if (value.state) |state| {
                    try state.validate();
                    if (!std.meta.eql(state.receipt.binding.key.scope(), input.scope())) return error.DataIdentityConflict;
                    switch (input) {
                        .inspect => |key| try key.requireSame(state.receipt.binding.key),
                        .operation => |saved| if (saved.id != state.id()) return error.DataIdentityConflict,
                        .commit_table => unreachable,
                        .stage_original => |saved| {
                            const encoded = try saved.encode(allocator);
                            defer allocator.free(encoded);
                            if (!std.meta.eql(saved.binding, state.receipt.binding) or state.original == null or state.original.?.phase == .reserved) return error.InvalidTableResponse;
                        },
                        inline .retain_original, .attach_original, .close_original => |saved, tag| {
                            try saved.key.requireSame(state.receipt.binding.key);
                            const owned_state = state.original orelse return error.InvalidTableResponse;
                            const phase: @FieldType(c.DirectOwnedRecord.State, "phase") = switch (tag) {
                                .retain_original => .retained,
                                .attach_original => .attached,
                                .close_original => .closed,
                                else => unreachable,
                            };
                            if (owned_state.phase != phase or state.revision.partition != saved.expected.partition or state.revision.next_lsn < saved.expected.next_lsn) return error.InvalidTableResponse;
                            if (comptime tag == .attach_original) try (owned_state.attachment orelse return error.InvalidTableResponse).requireSame(saved.mutation.binding);
                        },
                        .advance => |saved| {
                            try saved.key.requireSame(state.receipt.binding.key);
                            const bytes = try c.DirectProgressRecord.encode(allocator, saved);
                            defer allocator.free(bytes);
                            const reference = try c.DirectRecord.reference(saved.key.scope(), c.DirectProgressRecord.format, bytes);
                            if (state.staged != null or state.pending != saved.pending or state.cancel != saved.cancel or
                                !std.meta.eql(state.record, @as(?c.DirectRecord.Reference, reference)) or
                                state.revision.partition != saved.expected.partition or state.revision.next_lsn <= saved.expected.next_lsn)
                                return error.InvalidTableResponse;
                        },
                        .update => |saved| {
                            try saved.key.requireSame(state.receipt.binding.key);
                            if (state.staged != null or state.pending != saved.pending or state.cancel != saved.cancel or !std.meta.eql(state.record, saved.record) or state.revision.partition != saved.expected.partition or state.revision.next_lsn < saved.expected.next_lsn) return error.InvalidTableResponse;
                        },
                        .list => unreachable,
                    }
                } else if (input.mutation()) return error.InvalidTableResponse;
            }
        },
        .client_token => |receipt| {
            const command = request.action.client_token;
            if (receipt) |value| {
                try value.validate();
                try command.key().requireSame(value.binding.key);
                if (command == .bind) try value.binding.retry(command.bind);
            } else if (command == .bind) return error.InvalidTableResponse;
        },
        else => unreachable,
    }
}

noinline fn validateStorageMetadata(allocator: std.mem.Allocator, request: *const w.Request, response: *const w.Response) !void {
    switch (response.result) {
        .storage => |value| try storage(request.connection, request.action.storage.object, request.action.storage.pending_limit, value),
        .flush => |value| {
            const target = request.action.flush;
            if (!std.meta.eql(target, value.target) or value.observed.interpretation.retired or
                target.through.partition != value.observed.position.partition or target.through.next_lsn > value.observed.position.next_lsn) return error.InvalidTableResponse;
            try storage(request.connection, target.object, 1, value.observed);
            const complete = value.observed.pending.oldest_lsn == null or value.observed.pending.oldest_lsn.? >= target.through.next_lsn;
            if (value.complete != complete) return error.InvalidTableResponse;
        },
        .resource_preview => |value| {
            try request.action.resource_preview.requireSame(value.binding);
            try value.position.validate();
            if (value.position.next_lsn == 0) return error.InvalidTableResponse;
            if (value.current) |current| {
                try current.validate();
                if (!std.meta.eql(current.object, value.binding.object)) return error.InvalidTableResponse;
            }
        },
        inline .log_preview, .document_tree_preview => |value, tag| {
            try @field(request.action, @tagName(tag)).binding.requireSame(value.binding);
            try value.position.validate();
            if (value.position.next_lsn == 0) return error.InvalidTableResponse;
            if (value.current) |current| {
                try current.validate();
                if (!std.meta.eql(current.stored.declaration.interpretation.object, value.binding.target)) return error.InvalidTableResponse;
            }
        },
        inline .log_admitted, .document_tree_admitted => |value, tag| {
            try value.validate();
            try @field(request.action, if (tag == .log_admitted) "log_admit" else "document_tree_admit").binding.requireSame(value.binding);
        },
        inline .log_operation, .document_tree_operation => |value, tag| switch (value) {
            .not_observed => {},
            .operation => |operation| {
                try operation.validate();
                try @field(request.action, @tagName(tag)).binding.requireSame(operation.binding);
            },
        },
        inline .log_lookup, .document_tree_lookup => |maybe, tag| if (maybe) |value| {
            const Wire = if (tag == .log_lookup) c.DirectLogProtocol else c.DirectDocumentTreeProtocol;
            try Wire.validateMetadata(allocator, request.connection, value);
            const input = @field(request.action, @tagName(tag));
            if (value.declaration.stored.retired or value.declaration.properties.namespace != input.namespace or !std.mem.eql(u8, value.declaration.properties.name.slice(), input.name)) return error.InvalidTableResponse;
        },
        inline .log_list, .document_tree_list => |page, tag| {
            try page.position.validate();
            if (page.position.next_lsn == 0) return error.InvalidTableResponse;
            const input = @field(request.action, @tagName(tag));
            var previous = input.after orelse 0;
            var gap = false;
            for (page.entries) |slot| {
                const value = slot orelse {
                    gap = true;
                    continue;
                };
                try value.validate();
                try request.connection.object(value.stored.declaration.interpretation.object);
                if (gap or value.stored.retired or value.properties.namespace != input.namespace or value.stored.declaration.interpretation.object.object <= previous) return error.InvalidTableResponse;
                previous = value.stored.declaration.interpretation.object.object;
            }
            if (page.next) |next| if (next <= (input.after orelse 0) or next < previous) return error.InvalidTableResponse;
        },
        inline .log_pending, .document_tree_pending => |page, tag| {
            try page.position.validate();
            if (page.position.next_lsn == 0) return error.InvalidTableResponse;
            const input = @field(request.action, @tagName(tag));
            var previous = input.after orelse 0;
            var gap = false;
            for (page.entries) |slot| {
                const value = slot orelse {
                    gap = true;
                    continue;
                };
                try value.validate();
                try request.connection.binding(value.binding);
                if (gap or !value.pending() or value.namespace != input.namespace or value.binding.target.object <= previous or
                    value.position.partition != page.position.partition or value.position.next_lsn > page.position.next_lsn) return error.InvalidTableResponse;
                previous = value.binding.target.object;
            }
            if (page.next) |next| if (next <= (input.after orelse 0) or next < previous) return error.InvalidTableResponse;
        },
        else => unreachable,
    }
}

noinline fn validateCatalog(allocator: std.mem.Allocator, request: *const w.Request, response: *const w.Response) !void {
    switch (response.result) {
        .resource_operation => |value| switch (value) {
            .not_observed => if (request.action.resource_operation.command != .inspect and request.action.resource_operation.command != .execute) return error.InvalidTableResponse,
            .operation => |operation| {
                try operation.validate();
                try request.action.resource_operation.binding.requireSame(operation.binding);
                if (request.action.resource_operation.signed_allocation) |signed| {
                    if (operation.allocation) |allocation| if (!std.meta.eql(allocation, signed.allocation)) return error.InvalidTableResponse;
                }
            },
        },
        .resource_lookup => |maybe| if (maybe) |value| {
            try resourceMetadata(allocator, request.connection, value);
            const input = request.action.resource_lookup;
            if (value.definition.namespace != input.namespace or !std.mem.eql(u8, value.definition.name.slice(), input.name)) return error.InvalidTableResponse;
        },
        .resource_list => |page| {
            try page.position.validate();
            if (page.position.next_lsn == 0) return error.InvalidTableResponse;
            const input = request.action.resource_list;
            var previous = input.after orelse 0;
            var gap = false;
            for (page.entries) |slot| {
                const value = slot orelse {
                    gap = true;
                    continue;
                };
                try resourceMetadata(allocator, request.connection, value);
                if (gap or value.definition.namespace != input.namespace or value.definition.object.object <= previous or value.position.partition != page.position.partition or value.position.next_lsn > page.position.next_lsn) return error.InvalidTableResponse;
                previous = value.definition.object.object;
            }
            if (page.next) |next| if (next <= (input.after orelse 0) or next < previous) return error.InvalidTableResponse;
        },
        .dependency_operation => |value| switch (value) {
            .not_observed => if (request.action.dependency_operation.command != .inspect) return error.InvalidTableResponse,
            .outcome => |outcome| {
                try outcome.validate();
                try request.action.dependency_operation.binding.requireSame(outcome.binding);
            },
        },
        .dependency_state => |state| {
            try state.edge.validate();
            try state.position.validate();
            if (state.position.next_lsn == 0 or !std.meta.eql(state.edge, request.action.dependency_state)) return error.InvalidTableResponse;
        },
        .dependencies => |page| {
            const input = request.action.dependencies;
            try page.position.validate();
            if (page.position.next_lsn == 0) return error.InvalidTableResponse;
            if (input.cursor) |cursor| if (!std.meta.eql(cursor.position, page.position)) return error.InvalidTableResponse;
            var previous: ?c.storage.TreeStore.pages.Key = if (input.cursor) |cursor| cursor.after else null;
            var ended = false;
            for (page.entries) |slot| {
                const edge = slot orelse {
                    ended = true;
                    continue;
                };
                if (ended) return error.InvalidTableResponse;
                try edge.validate();
                try request.connection.object(edge.source.object);
                switch (input.selection) {
                    .dependents => |object| if (!std.meta.eql(edge.source.object, object)) return error.InvalidTableResponse,
                    .dependencies => |object| if (!std.meta.eql(edge.dependent.interpretation.object, object)) return error.InvalidTableResponse,
                }
                const key = if (input.selection == .dependents) try edge.forwardKey() else try edge.reverseKey();
                if (previous) |before| if (std.mem.order(u8, before.slice(), key.slice()) != .lt) return error.InvalidTableResponse;
                previous = key;
            }
            if (page.next) |cursor| {
                try cursor.validate();
                if (!std.meta.eql(cursor.selection, input.selection) or !std.meta.eql(cursor.position, page.position) or cursor.authority != input.authority) return error.InvalidTableResponse;
                if (input.cursor) |before| if (std.mem.order(u8, before.after.slice(), cursor.after.slice()) != .lt) return error.InvalidTableResponse;
                if (previous) |before| if (std.mem.order(u8, before.slice(), cursor.after.slice()) == .gt) return error.InvalidTableResponse;
            }
        },
        .namespace_preview => |value| {
            try request.action.namespace_preview.requireSame(value.binding);
            try value.position.validate();
            if (value.position.next_lsn == 0) return error.InvalidTableResponse;
            if (value.current) |current| {
                try current.validate();
                if (current.id != value.binding.namespace or !std.meta.eql(current.scope, request.connection.scope)) return error.InvalidTableResponse;
            }
        },
        .namespace_operation => |value| switch (value) {
            .not_observed => if (request.action.namespace_operation.command == .admit or request.action.namespace_operation.command == .cancel) return error.InvalidTableResponse,
            .operation => |operation| {
                try operation.validate();
                try request.action.namespace_operation.binding.requireSame(operation.binding);
            },
        },
        .read_authority => |value| try value.validate(),
        else => unreachable,
    }
}

noinline fn validatePreview(allocator: std.mem.Allocator, request: *const w.Request, response: *const w.Response) !void {
    switch (response.result) {
        .name_assertion => |value| switch (value) {
            .not_observed => if (request.action.name_assertion.command != .inspect) return error.InvalidTableResponse,
            .outcome => |outcome| {
                try outcome.validate();
                try request.action.name_assertion.binding.requireSame(outcome.binding);
            },
        },
        .staged => |value| {
            const input = request.action.stage;
            var intent = try c.DirectTableIntent.create(allocator, input.intent.connection, input.intent.work);
            defer intent.deinit();
            try value.requireSame(try intent.reference(input.namespace));
        },
        .preview => |value| {
            const binding = request.action.preview.binding;
            try binding.requireSame(value.binding);
            try frontier(value.directory_position, 0);
            if ((value.reason == .none) != (value.work != null) or
                (value.work == null) != (value.schema_fingerprint == null) or
                (value.work == null and value.rebuild_key)) return error.InvalidTableResponse;
            if (value.current) |current| {
                try definition(request.connection, current.interpretation);
                if (!std.meta.eql(current.interpretation.interpretation.object, binding.target)) return error.InvalidTableResponse;
                try frontier(current.position, current.changed_lsn);
            }
            if (value.reason == .none) {
                if (binding.action == .create) {
                    if (value.current != null or value.work.? != .metadata or value.rebuild_key) return error.InvalidTableResponse;
                    const bytes = try request.action.preview.action.create.schema.decode(allocator, c.fuze.TableSchema.max_bytes);
                    defer allocator.free(bytes);
                    var proposed = try c.fuze.TableSchema.decode(allocator, bytes);
                    defer proposed.deinit();
                    if (!std.mem.eql(u8, &try proposed.schema.fingerprint(), &value.schema_fingerprint.?)) return error.InvalidTableResponse;
                } else {
                    const current = value.current orelse return error.InvalidTableResponse;
                    if (current.interpretation.retired or !std.meta.eql(binding.expected_definition.?, current.interpretation.interpretation)) return error.InvalidTableResponse;
                    if (binding.expected_data) |basis| if (!basis.unchangedAt(current.position, current.changed_lsn)) return error.InvalidTableResponse;
                    if (binding.action == .rename or binding.action == .drop) {
                        if (value.work.? != .metadata or value.rebuild_key or !std.mem.eql(u8, &current.interpretation.schema_fingerprint, &value.schema_fingerprint.?)) return error.InvalidTableResponse;
                    }
                }
            }
        },
        .name_preview => |value| {
            try request.action.name_preview.requireSame(value.binding);
            try frontier(value.position, 0);
            if (value.current) |current| {
                try current.validate();
                try request.connection.object(current.object);
                if (value.matches != std.meta.eql(value.binding.expected, @as(?d.Definition, current))) return error.InvalidTableResponse;
            } else if (value.matches and value.binding.expected != null) return error.InvalidTableResponse;
        },
        .row_preview => |value| {
            const binding = switch (request.action) {
                inline .preview_rows, .preview_statement => |input| input.binding,
                else => unreachable,
            };
            try binding.requireSame(value.binding);
            try frontier(value.directory_position, 0);
            try definition(request.connection, value.current.interpretation);
            if (!std.meta.eql(value.current.interpretation.interpretation.object, binding.target)) return error.InvalidTableResponse;
            try frontier(value.current.position, value.current.changed_lsn);
            const same_definition = !value.current.interpretation.retired and std.meta.eql(binding.expected_definition, @as(?d.Definition, value.current.interpretation.interpretation));
            const same_data = if (binding.expected_data) |basis| basis.unchangedAt(value.current.position, value.current.changed_lsn) else true;
            switch (value.reason) {
                .none => {
                    if (!same_definition or !same_data) return error.InvalidTableResponse;
                    const proposed_interpretation = switch (request.action) {
                        inline .preview_rows, .preview_statement => |input| input.interpretation,
                        else => unreachable,
                    };
                    if (!std.meta.eql(proposed_interpretation, value.current.interpretation)) return error.InvalidTableResponse;
                },
                .stale_definition => if (same_definition or value.current.interpretation.retired) return error.InvalidTableResponse,
                .stale_data => if (!same_definition or same_data) return error.InvalidTableResponse,
                .object_conflict => {},
            }
        },
        else => unreachable,
    }
}

noinline fn validateObservation(allocator: std.mem.Allocator, request: *const w.Request, response: *const w.Response) !void {
    switch (response.result) {
        .initialized, .released, .checked => {},
        .description => |value| {
            try value.validate();
            if (!request.connection.matches(value)) return error.InvalidTableResponse;
        },
        .namespace => |maybe| if (maybe) |value| {
            try value.validate();
            if (value.retired or value.id != request.action.namespace or !std.meta.eql(value.scope, request.connection.scope)) return error.InvalidTableResponse;
        },
        .namespaces => |value| {
            try frontier(value.directory_position, 0);
            var previous = request.action.namespaces.after orelse 0;
            var ended = false;
            for (value.entries) |slot| {
                const entry = slot orelse {
                    ended = true;
                    continue;
                };
                try entry.validate();
                if (ended or entry.retired or !std.meta.eql(entry.scope, request.connection.scope) or entry.id <= previous) return error.InvalidTableResponse;
                previous = entry.id;
            }
            if (value.next) |next| if (next <= (request.action.namespaces.after orelse 0) or next < previous) return error.InvalidTableResponse;
        },
        .native_binding => |maybe| if (maybe) |value| {
            try value.interpretation.validate();
            try request.connection.object(value.interpretation.interpretation.object);
            try value.name.validate();
            try frontier(value.position, value.changed_lsn);
            if (value.workspace != null or value.interpretation.retired or value.namespace != request.action.native_binding.namespace or value.native_binding != request.action.native_binding.kind or (value.interpretation.kind == .kv) != request.action.native_binding.kind.isKV()) return error.InvalidTableResponse;
            try metadata(allocator, value);
        },
        .lookup => |maybe| if (maybe) |value| {
            try workspace(request, value.workspace, value.interpretation.interpretation, value.position, value.changed_lsn, null);
            try definition(request.connection, value.interpretation);
            try value.name.validate();
            try frontier(value.position, value.changed_lsn);
            if (value.interpretation.retired or value.namespace != request.action.lookup.namespace or !std.mem.eql(u8, value.name.slice(), request.action.lookup.name)) return error.InvalidTableResponse;
            try metadata(allocator, value);
        },
        .observation => |value| {
            const input = request.action.observe;
            const found = value.definition;
            try workspace(request, found.workspace, found.interpretation.interpretation, found.position, found.changed_lsn, null);
            try definition(request.connection, found.interpretation);
            try found.name.validate();
            try frontier(found.position, found.changed_lsn);
            try value.authority.validate();
            if (found.interpretation.retired or found.namespace != input.namespace or
                !std.meta.eql(found.interpretation.interpretation, input.interpretation) or
                found.authorization != value.authority.table or (input.rows == null) != (value.page == null)) return error.InvalidTableResponse;
            try metadata(allocator, found);
            if (value.page) |page| {
                const limits = input.rows.?;
                if (page.rows.len > limits.rows or page.encoded_bytes > limits.encoded_bytes or page.rows.len > found.row_count or
                    (page.more and (page.rows.len == 0 or page.rows.len >= found.row_count)) or
                    (!page.more and page.rows.len != found.row_count)) return error.InvalidTableResponse;
                const encoded_schema = try found.schema.decode(allocator, c.fuze.TableSchema.max_bytes);
                defer allocator.free(encoded_schema);
                var declared = try c.fuze.TableSchema.decode(allocator, encoded_schema);
                defer declared.deinit();
                var bytes: u64 = 0;
                var previous: ?[c.fuze.TableRow.Identity.encoded_bytes]u8 = null;
                for (page.rows) |row| {
                    const encoded = try row.decode(allocator, c.fuze.TableRow.max_bytes);
                    defer allocator.free(encoded);
                    var decoded = try c.fuze.TableRow.decode(allocator, declared.schema, encoded);
                    defer decoded.deinit();
                    const identity = try decoded.identity.encode();
                    if (previous) |before| if (std.mem.order(u8, &before, &identity) != .lt) return error.InvalidTableResponse;
                    previous = identity;
                    bytes += encoded.len;
                }
                if (bytes != page.encoded_bytes) return error.InvalidTableResponse;
            }
        },
        .current_read => |value| {
            const input = request.action.read_current;
            const found = value.definition;
            try definition(request.connection, found.interpretation);
            try found.name.validate();
            try frontier(found.position, found.changed_lsn);
            try value.authority.validate();
            if (found.interpretation.retired or found.namespace != input.namespace or
                !std.meta.eql(found.interpretation.interpretation, input.interpretation) or
                found.authorization != value.authority.table or
                !input.expected.unchangedAt(found.position, found.changed_lsn) or
                !std.mem.eql(u8, @tagName(input.selection), @tagName(value.selection))) return error.InvalidTableResponse;
            try metadata(allocator, found);
            const encoded_schema = try found.schema.decode(allocator, c.fuze.TableSchema.max_bytes);
            defer allocator.free(encoded_schema);
            var declared = try c.fuze.TableSchema.decode(allocator, encoded_schema);
            defer declared.deinit();
            switch (value.selection) {
                .key => |maybe| if (maybe) |row| {
                    if (found.row_count == 0) return error.InvalidTableResponse;
                    const key = try input.selection.key.decode(allocator, c.fuze.Collation.max_sort_key_bytes);
                    defer allocator.free(key);
                    const encoded = try row.decode(allocator, c.fuze.TableRow.max_bytes);
                    defer allocator.free(encoded);
                    var decoded = try c.fuze.TableRow.decode(allocator, declared.schema, encoded);
                    defer decoded.deinit();
                    var actual: [c.fuze.Collation.max_sort_key_bytes]u8 = undefined;
                    if (!std.mem.eql(u8, key, try decoded.row().storageKey(declared.schema, &actual))) return error.InvalidTableResponse;
                },
                .rows => |page| {
                    const selected = input.selection.rows;
                    if (page.rows.len > selected.limits.rows or page.encoded_bytes > selected.limits.encoded_bytes or page.rows.len > found.row_count or
                        (page.next != null and (page.rows.len == 0 or page.rows.len >= found.row_count)) or
                        (selected.after == null and page.next == null and page.rows.len != found.row_count) or
                        (selected.after != null and page.rows.len >= found.row_count)) return error.InvalidTableResponse;
                    var bytes: u64 = 0;
                    var previous: ?[c.fuze.TableRow.Identity.encoded_bytes]u8 = if (selected.after) |after| try after.encode() else null;
                    for (page.rows) |row| {
                        const encoded = try row.decode(allocator, c.fuze.TableRow.max_bytes);
                        defer allocator.free(encoded);
                        var decoded = try c.fuze.TableRow.decode(allocator, declared.schema, encoded);
                        defer decoded.deinit();
                        const identity = try decoded.identity.encode();
                        if (previous) |before| if (std.mem.order(u8, &before, &identity) != .lt) return error.InvalidTableResponse;
                        previous = identity;
                        bytes += encoded.len;
                    }
                    if (bytes != page.encoded_bytes) return error.InvalidTableResponse;
                    if (page.next) |next| if (previous == null or !std.mem.eql(u8, &try next.encode(), &previous.?)) return error.InvalidTableResponse;
                },
            }
        },
        inline .list, .kv_list, .document_list => |value, tag| {
            const input = @field(request.action, @tagName(tag));
            try value.directory_position.validate();
            var previous = input.after orelse 0;
            var ended = false;
            for (value.entries) |slot| {
                const entry = slot orelse {
                    ended = true;
                    continue;
                };
                if (ended or entry.interpretation.object.object <= previous or entry.namespace != input.namespace) return error.InvalidTableResponse;
                try entry.interpretation.validate();
                try request.connection.object(entry.interpretation.object);
                try entry.name.validate();
                try frontier(entry.position, entry.changed_lsn);
                previous = entry.interpretation.object.object;
            }
            if (value.next) |next| if (next == 0 or next <= (input.after orelse 0) or next < previous) return error.InvalidTableResponse;
        },
        else => unreachable,
    }
}

noinline fn validateTable(allocator: std.mem.Allocator, request: *const w.Request, response: *const w.Response) !void {
    switch (response.result) {
        .ddl => |value| {
            const binding = switch (request.action) {
                inline .admit_ddl, .admit_saved, .operation => |work| work.binding,
                else => unreachable,
            };
            if (request.action != .operation and value == .not_observed) return error.InvalidTableResponse;
            try ddl(binding, value);
        },
        .rows => |value| {
            const binding = switch (request.action) {
                inline .admit_rows, .admit_statement, .admit_saved, .commit_saved => |work| work.binding,
                .operation => |work| work.binding,
                else => unreachable,
            };
            if (request.action != .operation and value == .not_observed) return error.InvalidTableResponse;
            try rows(binding, value);
        },
        .pin_state => |value| {
            try value.authority.validate();
            try value.interpretation.validate();
            if (!std.meta.eql(value.interpretation.object, request.action.pin_status.object)) return error.InvalidTableResponse;
            try value.position.validate();
            if (value.position.next_lsn == 0 or (value.released and value.handle == null)) return error.InvalidTableResponse;
            if (value.handle) |handle| {
                if (!std.meta.eql(handle.owner, request.action.pin_status.owner)) return error.InvalidTableResponse;
                try handle.content.validate();
            }
        },
        .pin => |value| {
            try value.owner.validate();
            try value.content.validate();
            const acquisition = switch (request.action) {
                inline .pin, .retain_history => |input| input,
                else => unreachable,
            };
            if (!std.meta.eql(value.owner, acquisition.owner)) return error.InvalidTableResponse;
        },
        .snapshot => |value| {
            try workspace(request, value.workspace, value.interpretation.interpretation, value.accepted, value.changed_lsn, value.snapshot.handle);
            try value.authority.validate();
            if (request.delegation) |delegation| delegation.requireSource(value.interpretation.interpretation, value.accepted) catch return error.InvalidTableResponse;
            if (!std.meta.eql(value.snapshot, request.action.snapshot)) return error.InvalidTableResponse;
            try definition(request.connection, value.interpretation);
            if (!std.meta.eql(value.interpretation.interpretation.object, value.snapshot.object)) return error.InvalidTableResponse;
            try frontier(value.accepted, value.changed_lsn);
            try schema(allocator, value.schema, value.interpretation);
        },
        .projection_definitions => |value| try projectionDefinitions(request.connection, .{ .snapshot = request.action.projection_definitions.snapshot, .after = request.action.projection_definitions.after }, value),
        .projection_locations => |value| try projectionLocations(request.connection, .{ .snapshot = request.action.projection_locations.snapshot, .after = request.action.projection_locations.after }, value),
        .point => |value| {
            if (request.delegation) |delegation| delegation.requireSource(value.interpretation.interpretation, value.accepted) catch return error.InvalidTableResponse;
            if (!std.meta.eql(value.snapshot, request.action.read_key.snapshot)) return error.InvalidTableResponse;
            try definition(request.connection, value.interpretation);
            if (!std.meta.eql(value.interpretation.interpretation.object, value.snapshot.object)) return error.InvalidTableResponse;
            try frontier(value.accepted, value.changed_lsn);
            if (value.row) |row| {
                if (value.total_rows == 0) return error.InvalidTableResponse;
                const bytes = try row.decode(allocator, c.fuze.TableRow.max_bytes);
                defer allocator.free(bytes);
            }
        },
        .page => |value| {
            if (request.delegation) |delegation| delegation.requireSource(value.interpretation.interpretation, value.accepted) catch return error.InvalidTableResponse;
            switch (request.action) {
                .scan => |query| try validatePage(allocator, request.connection, query.snapshot, query.snapshot.handle.content, query.after, query.limits, value),
                .column_scan => |query| {
                    const selected = try query.projection();
                    try validatePage(allocator, request.connection, query.snapshot, try selected.cursorSource(query.snapshot.handle.content), query.after, query.limits, value);
                },
                else => unreachable,
            }
        },
        .filtered_page => |value| {
            const query = request.action.filter_scan;
            if (request.delegation) |grant| grant.requireSource(value.page.interpretation.interpretation, value.page.accepted) catch return error.InvalidTableResponse;
            try validateRowEnvelope(allocator, request.connection, query.snapshot, query.limits, value.page);
            try value.validate();
            if (value.page.next) |next| {
                if (!std.meta.eql(next.source, try P.filteredCursorFingerprint(query.snapshot.handle, query.fingerprint))) return error.InvalidTableResponse;
                if (query.after) |cursor| if (std.mem.order(u8, &next.after, &cursor.after) != .gt) return error.InvalidTableResponse;
            }
            if (value.failure) |failure| if (query.after) |cursor| if (std.mem.order(u8, &try failure.identity.encode(), &cursor.after) != .gt) return error.InvalidTableResponse;
        },
        .key_range => |value| {
            if (request.delegation) |grant| grant.requireSource(value.interpretation.interpretation, value.accepted) catch return error.InvalidTableResponse;
            const query = request.action.key_range;
            try validateRowEnvelope(allocator, request.connection, query.snapshot, query.limits, value);
            var arena = std.heap.ArenaAllocator.init(allocator);
            defer arena.deinit();
            const interval = try query.interval.native(arena.allocator());
            if (value.next) |encoded| {
                const next = try encoded.native(arena.allocator());
                if (value.rows.len == 0 or !std.meta.eql(next.source, query.snapshot.handle.content) or
                    !std.mem.eql(u8, &next.interval, &try interval.fingerprint()) or !interval.contains(next.after.slice())) return error.InvalidTableResponse;
                if (query.after) |previous| {
                    const after = try previous.native(arena.allocator());
                    if (std.mem.order(u8, next.after.slice(), after.after.slice()) != .gt) return error.InvalidTableResponse;
                }
            }
        },
        .history_page => |value| {
            const query = request.action.history_scan;
            if (!std.meta.eql(value.point, query.source.point) or !std.meta.eql(value.page.accepted, value.point.position)) return error.InvalidTableResponse;
            if (request.delegation) |grant| grant.requireHistory(value.page.interpretation.interpretation, value.point.position) catch return error.InvalidTableResponse;
            try validatePage(allocator, request.connection, .{ .object = query.source.object, .handle = value.point.lease }, try value.point.cursorSource(), query.after, query.limits, value.page);
        },
        .history_source => |value| {
            _ = try value.point.cursorSource();
            const snapshot: w.Snapshot = switch (request.action) {
                .history_start => |input| input,
                .history_source => |input| blk: {
                    if (!std.meta.eql(input.point, value.point)) return error.InvalidTableResponse;
                    break :blk .{ .object = input.object, .handle = input.point.lease };
                },
                else => unreachable,
            };
            const source = value.source;
            if (!std.meta.eql(source.snapshot, snapshot) or !std.meta.eql(value.point.lease, snapshot.handle) or !std.meta.eql(source.accepted, value.point.position)) return error.InvalidTableResponse;
            try source.authority.validate();
            try definition(request.connection, source.interpretation);
            if (!std.meta.eql(source.interpretation.interpretation.object, snapshot.object)) return error.InvalidTableResponse;
            try frontier(source.accepted, source.changed_lsn);
            try schema(allocator, source.schema, source.interpretation);
            if (request.delegation) |grant| {
                grant.requireHistory(source.interpretation.interpretation, value.point.position) catch return error.InvalidTableResponse;
                if (request.action == .history_start) grant.requireSource(source.interpretation.interpretation, value.point.position) catch return error.InvalidTableResponse;
            }
        },
        .history => |value| {
            const query = request.action.history;
            if (!std.meta.eql(value.snapshot, query.snapshot) or !std.meta.eql(value.through, query.through) or value.next.partition != query.from.partition or
                value.next.next_lsn < query.from.next_lsn or value.next.next_lsn > query.through.next_lsn or
                value.scanned != @min(query.frames, query.through.next_lsn - query.from.next_lsn) or
                value.next.next_lsn - query.from.next_lsn != value.scanned or value.entries.len > value.scanned) return error.InvalidTableResponse;
            var previous = query.from.next_lsn;
            for (value.entries) |entry| {
                _ = try entry.point.cursorSource();
                try definition(request.connection, entry.interpretation);
                try frontier(entry.point.position, entry.changed_lsn);
                if (!std.meta.eql(entry.point.lease, query.snapshot.handle) or !std.meta.eql(entry.interpretation.interpretation.object, query.snapshot.object) or
                    entry.point.position.partition != query.from.partition or entry.point.position.next_lsn <= previous or entry.point.position.next_lsn > value.next.next_lsn or
                    !std.meta.eql(entry.receipt.outcome.position, entry.point.position) or entry.receipt.outcome.live_rows != entry.row_count) return error.InvalidTableResponse;
                try entry.receipt.binding.validate();
                try evidence(entry.receipt.binding, .{ .binding = entry.receipt.binding, .resulting = entry.interpretation, .outcome = entry.receipt.outcome, .transaction = entry.receipt.transaction });
                if (request.delegation) |grant| grant.requireHistory(entry.interpretation.interpretation, entry.point.position) catch return error.InvalidTableResponse;
                previous = entry.point.position.next_lsn;
            }
        },
        else => unreachable,
    }
}

fn validatePage(allocator: std.mem.Allocator, connection: w.Connection, snapshot: w.Snapshot, cursor_source: d.Content, after: ?P.SnapshotCursor, limits: P.ReadLimits, value: w.Page) !void {
    try validateRowEnvelope(allocator, connection, snapshot, limits, value);
    if (value.next) |next| {
        if (value.rows.len == 0 or !std.meta.eql(next.source, cursor_source)) return error.InvalidTableResponse;
        if (after) |cursor| if (std.mem.order(u8, &next.after, &cursor.after) != .gt) return error.InvalidTableResponse;
    }
}
fn validateRowEnvelope(allocator: std.mem.Allocator, connection: w.Connection, snapshot: w.Snapshot, limits: P.ReadLimits, value: anytype) !void {
    if (!std.meta.eql(value.snapshot, snapshot) or value.rows.len > limits.rows or
        value.encoded_bytes > limits.encoded_bytes or value.total_rows < value.rows.len) return error.InvalidTableResponse;
    try definition(connection, value.interpretation);
    if (!std.meta.eql(value.interpretation.interpretation.object, value.snapshot.object)) return error.InvalidTableResponse;
    try frontier(value.accepted, value.changed_lsn);
    var bytes: u64 = 0;
    for (value.rows) |row| {
        const decoded = try row.decode(allocator, c.fuze.TableRow.max_bytes);
        defer allocator.free(decoded);
        bytes += decoded.len;
    }
    if (bytes != value.encoded_bytes) return error.InvalidTableResponse;
}

pub fn projectionDefinitions(connection: w.Connection, input: struct { snapshot: w.Snapshot, after: ?P.ProjectionEvidence.Cursor }, value: P.ProjectionEvidence) !void {
    try projectionEnvelope(connection, input.snapshot, value.snapshot, value.logical, value.accepted);
    if (value.entry) |entry| {
        try definition(connection, entry.physical);
        if (entry.schema_revision == 0) return error.InvalidTableResponse;
        if (!std.meta.eql(entry.physical.interpretation.object, value.logical.interpretation.object) or entry.physical.interpretation.revision > value.logical.interpretation.revision or entry.rows == 0 or entry.rows > value.total_rows or entry.column_count == 0 or entry.column_count > entry.columns.len) return error.InvalidTableResponse;
        for (entry.columns, 0..) |slot, i| {
            if (i >= entry.column_count) {
                if (slot != null) return error.InvalidTableResponse;
                continue;
            }
            const column = slot orelse return error.InvalidTableResponse;
            if (column.column == 0) return error.InvalidTableResponse;
            for (entry.columns[0..i]) |previous| if (previous.?.column == column.column) return error.InvalidTableResponse;
            switch (column.source) {
                .physical => |id| if (id != column.column) return error.InvalidTableResponse,
                .initial => |initial| {
                    try initial.definition.validate();
                    if (!std.meta.eql(initial.definition.object, value.logical.interpretation.object) or initial.definition.revision <= entry.physical.interpretation.revision or initial.definition.revision > value.logical.interpretation.revision) return error.InvalidTableResponse;
                },
            }
        }
        if (input.after) |before| if (entry.schema_revision <= before.after) return error.InvalidTableResponse;
        if (value.next) |next| if (next.after != entry.schema_revision) return error.InvalidTableResponse;
    } else if (value.next != null or (input.after == null and value.total_rows != 0)) return error.InvalidTableResponse;
    if (value.next) |next| if (!std.meta.eql(next.source, value.snapshot.content) or next.after == 0) return error.InvalidTableResponse;
}

pub fn projectionLocations(connection: w.Connection, input: struct { snapshot: w.Snapshot, after: ?P.SnapshotCursor }, value: P.ProjectionLocations) !void {
    try projectionEnvelope(connection, input.snapshot, value.snapshot, value.logical, value.accepted);
    if (value.count > value.entries.len or value.count > value.total_rows) return error.InvalidTableResponse;
    var previous: ?[c.fuze.TableRow.Identity.encoded_bytes]u8 = if (input.after) |cursor| cursor.after else null;
    for (value.entries, 0..) |slot, i| {
        if (i >= value.count) {
            if (slot != null) return error.InvalidTableResponse;
            continue;
        }
        const entry = slot orelse return error.InvalidTableResponse;
        try definition(connection, entry.physical);
        if (entry.schema_revision == 0) return error.InvalidTableResponse;
        if (!std.meta.eql(entry.physical.interpretation.object, value.logical.interpretation.object) or entry.physical.interpretation.revision > value.logical.interpretation.revision) return error.InvalidTableResponse;
        const identity = try entry.identity.encode();
        if (previous) |before| if (std.mem.order(u8, &before, &identity) != .lt) return error.InvalidTableResponse;
        previous = identity;
        switch (entry.location) {
            .wal => |wal| if (wal.lsn >= value.accepted.next_lsn or wal.bytes == 0 or wal.bytes > c.fuze.TableRow.max_bytes) return error.InvalidTableResponse,
            .segment => |segment| {
                try segment.content.validate();
                if (segment.id == 0 or segment.content.bytes == 0 or segment.content.bytes > c.fuze.TSeg.max_segment_bytes) return error.InvalidTableResponse;
            },
        }
    }
    if (value.next) |next| {
        if (value.count == 0 or !std.meta.eql(next.source, value.snapshot.content) or !std.meta.eql(next.after, previous.?)) return error.InvalidTableResponse;
    } else if (input.after == null and value.count != value.total_rows) return error.InvalidTableResponse;
}
