//! M16 verified-reader to M7 disk acceptance handoff, without Station.
const std = @import("std");
const t = std.testing;
const p = @import("transit_protocol");
const s = @import("transit_storage");
const profiles = @import("transit_document_profiles");
const d = p.DataLifecycle;
fn acquire(_: *anyopaque) !s.PublicationGuard.Fence {
    return .{ .writer_epoch = 1, .policy_epoch = 1 };
}
fn release(_: *anyopaque) void {}
fn op(id: u64) d.Operation {
    return .{ .scope = .{ .realm = 1, .resource = 2, .catalog = 3 }, .principal = 7, .operation = id };
}

test "verified workbook XML and MIME candidates publish complete ordered revisions on disk" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var wal = try s.LocalWal.LocalWal.openDiskWithOptions(t.allocator, t.io, tmp.dir, "wal", .{});
    defer wal.deinit();
    var objects = try s.LocalSegmentStore.LocalSegmentStore.openDiskAt(t.allocator, t.io, tmp.dir, "objects");
    defer objects.deinit();
    var prepared = try s.DocumentDeclaration.prepare(t.allocator, .{
        .object = .{ .scope = op(1).scope, .branch = 1, .object = 505 },
        .revision = 1,
        .schema = .{ .object = 505, .revision = 1, .next_column = 2, .columns = &.{.{ .id = 1, .name = "key", .type = .utf8, .nullable = false, .collation = .utf8_binary }} },
        .configuration = .{ .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 }, .profile = .versioned, .shredding = .{ .frequent_path_threshold = 64, .max_shredded_columns = 32, .default_collation = .utf8_binary }, .retention = .{ .max_age_ms = null, .merge_window_revisions = null } },
        .limits = .{ .change_bytes = 16384, .operations_per_change = 1, .path_depth = 32, .read_steps = 4096, .read_bytes = 16384, .unresolved_conflicts = 16 },
        .properties = "",
    });
    defer prepared.deinit();
    const declared = try s.DocumentDeclaration.stage(objects.objectStore(), &prepared);
    const initial: s.DocumentInitialization.Request = .{ .definition = p.Growth.current_definition, .declared = declared, .operation = op(1), .ordinal = 0, .partition = 113 };
    var context: u8 = 0;
    const guard: s.PublicationGuard = .{ .context = &context, .acquire = acquire, .release = release };
    _ = try s.DocumentInitialization.initialize(t.allocator, wal.log(), objects.objectStore(), initial, guard);
    var owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), initial, guard, .{ .read_secret = @splat(7), .logical = .{ .pending_records = 8, .resident_pages = 1 } });
    defer owner.deinit();
    const mime_prefix = "X-A: one\r\n\t two \r\nx-a:\r\nbody: header\r\n\r\n";
    const mime_body = comptime blk: {
        @setEvalBranchQuota(2000);
        var bytes: [1500]u8 = undefined;
        for (&bytes, 0..) |*byte, i| byte.* = "\x00\xff\r\n."[i % 5];
        break :blk bytes;
    };
    const mime_source = mime_prefix ++ mime_body;
    const mime_nodes = [_]struct { kind: []const u8, depth: u32, name: []const u8, value: []const u8, start: u64, end: u64 }{
        .{ .kind = "map", .depth = 0, .name = "", .value = "", .start = 0, .end = mime_source.len },
        .{ .kind = "list", .depth = 1, .name = "headers", .value = "", .start = 0, .end = mime_prefix.len },
        .{ .kind = "binary", .depth = 2, .name = "X-A", .value = " one\t two ", .start = 0, .end = 16 },
        .{ .kind = "binary", .depth = 2, .name = "x-a", .value = "", .start = 18, .end = 22 },
        .{ .kind = "binary", .depth = 2, .name = "body", .value = " header", .start = 24, .end = 36 },
        .{ .kind = "binary", .depth = 1, .name = "body", .value = &mime_body, .start = mime_prefix.len, .end = mime_source.len },
    };
    const fixtures = [_]struct { format: profiles.Profile.contract.Format, input: []const u8, nodes: u32 }{
        .{ .format = .json, .input = "{\"cells\":[{\"kind\":\"sql\",\"source\":\"SELECT 1\"},{\"kind\":\"text\",\"source\":\"notes é\"}],\"preferences\":{\"theme\":\"dark\"}}", .nodes = 10 },
        .{ .format = .xml, .input = "<!--before--><r a='x&amp;y'>text<e/>tail<?p data?></r><!--after-->", .nodes = 9 },
        .{ .format = .mime, .input = mime_source, .nodes = mime_nodes.len },
    };
    var json_frames: [32]profiles.Json.Frame = undefined;
    var xml_frames: [32]profiles.Xml.Frame = undefined;
    var token: [256]u8 = undefined;
    var names: [32 * 256]u8 = undefined;
    var attributes: [16]profiles.Xml.Attribute = undefined;
    var decoded: [256]u8 = undefined;
    var name: [256]u8 = undefined;
    var ends: [32]usize = undefined;
    var output: [8192]u8 = undefined;
    for (fixtures, 0..) |fixture, i| {
        const descriptor = try profiles.Profile.descriptor(fixture.format, .{ .input_bytes = 8192, .expanded_bytes = 8192, .expansion_ratio = 1, .parts = 1, .nodes = 1024, .depth = 32, .token_bytes = 256, .attributes = 16, .diagnostics = 1, .work = 32768 });
        const part: profiles.Profile.contract.Part = .{ .definition = descriptor.definition, .profile = descriptor.digest, .id = 19, .bytes = fixture.input.len, .sha256 = profiles.Profile.grammar(fixture.input).sha256, .coverage = .complete, .source = null };
        const workspace: profiles.OrderedInput.Workspace = .{ .reader = switch (fixture.format) {
            .json => .{ .json = .{ .frames = &json_frames, .token = &token } },
            .xml => .{ .xml = .{ .frames = &xml_frames, .names = &names, .attributes = &attributes, .raw = &token, .decoded = &decoded } },
            .mime => .{ .mime = .{ .raw = &token, .unfolded = &decoded } },
            else => unreachable,
        }, .name = &name, .ends = &ends };
        const request: profiles.OrderedInput.Request = .{ .document = @splat(@as(u8, @intCast(i + 1))), .epoch = 1, .expected_revision = 0 };
        const candidate = try profiles.OrderedInput.encode(descriptor, part, request, fixture.input, workspace, &output);
        const target: p.DocumentOperation.Target = .{ .partition = initial.target(), .document = request.document };
        const mutation: p.DocumentOperation.Mutation = .{ .target = target, .operation = op(i * 10 + 2), .lineage = .{ .profile = .versioned, .merge_epoch = 1, .base_revision = 0, .replica = null, .parent_revision = null, .raw_span = null }, .operations = 1, .payload = profiles.Profile.grammar(candidate.bytes) };
        const accepted = try owner.applyOrdered(mutation, candidate.bytes, guard);
        @memset(&token, 0xcc);
        @memset(&decoded, 0xcc);
        owner.deinit();
        owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), initial, guard, .{ .read_secret = @splat(7) });
        const replay_appends = wal.appends;
        try t.expectEqualDeep(accepted, try owner.applyOrdered(mutation, candidate.bytes, guard));
        try t.expectEqual(replay_appends, wal.appends);
        const read = try owner.beginRead(.{ .target = target, .operation = op(i * 10 + 3), .from_revision = 1, .through_revision = 1, .max_steps = 4096, .max_bytes = 8192 }, guard);
        var cursor = try owner.orderedCursor(read, .{ .kind = .tree }, guard);
        var count: usize = 0;
        var saw_source = false;
        var saw_text = false;
        var mime_value_offset: usize = 0;
        while (try owner.readOrderedPage(cursor, guard)) |page| {
            if (page.section == .node) {
                if (fixture.format == .mime) {
                    if (count != 0) try t.expectEqual(mime_nodes[count - 1].value.len, mime_value_offset);
                    mime_value_offset = 0;
                    const expected = mime_nodes[count];
                    try t.expectEqualStrings(expected.kind, @tagName(page.node.?.kind));
                    try t.expectEqual(expected.depth, page.node.?.depth);
                    try t.expectEqual(expected.name.len, page.node.?.name_bytes);
                    try t.expectEqual(expected.value.len, page.node.?.value_bytes);
                    try t.expectEqual(expected.start, page.node.?.span.?.start);
                    try t.expectEqual(expected.end, page.node.?.span.?.end);
                }
                count += 1;
                try t.expectEqual(@as(u64, 19), page.node.?.span.?.part);
            }
            if (fixture.format == .mime and page.section == .name) try t.expectEqualStrings(mime_nodes[count - 1].name, page.data.slice());
            if (fixture.format == .mime and page.section == .value) {
                try t.expectEqualSlices(u8, mime_nodes[count - 1].value[mime_value_offset..][0..page.data.len], page.data.slice());
                mime_value_offset += page.data.len;
            }
            if (page.section == .name and std.mem.eql(u8, page.data.slice(), "source")) saw_source = true;
            if (page.section == .value and std.mem.eql(u8, page.data.slice(), if (fixture.format == .json) "notes é" else "tail")) saw_text = true;
            cursor = page.cursor;
        }
        try t.expectEqual(fixture.nodes, count);
        if (fixture.format == .json) try t.expect(saw_source);
        if (fixture.format == .mime) {
            try t.expectEqual(mime_body.len, mime_value_offset);
            const navigation = try owner.inspectOrderedNode(read, 1, guard);
            try t.expectEqual(@as(?u64, 2), navigation.node.first_child);
            try t.expectEqual(@as(?u64, 5), navigation.node.next_sibling);
            try t.expectEqual(@as(u64, 5), navigation.node.subtree_end);
        } else try t.expect(saw_text);
        var raw_cursor = try owner.orderedCursor(read, .{ .kind = .part, .part = 19 }, guard);
        var raw_offset: usize = 0;
        while (try owner.readOrderedPage(raw_cursor, guard)) |raw| {
            try t.expectEqualSlices(u8, fixture.input[raw_offset..][0..raw.data.len], raw.data.slice());
            raw_offset += raw.data.len;
            raw_cursor = raw.cursor;
        }
        try t.expectEqual(fixture.input.len, raw_offset);
        try t.expect(raw_cursor.complete);
        const before = wal.appends;
        var invalid_storage: [2048]u8 = undefined;
        @memcpy(invalid_storage[0..fixture.input.len], fixture.input);
        invalid_storage[fixture.input.len] = '!';
        // Appending bytes is valid for a MIME body. Break the second header
        // after the first field has already been copied into private output.
        if (fixture.format == .mime) invalid_storage[21] = '\n';
        const invalid = invalid_storage[0 .. fixture.input.len + 1];
        var bad_part = part;
        bad_part.bytes = invalid.len;
        bad_part.sha256 = profiles.Profile.grammar(invalid).sha256;
        if (profiles.OrderedInput.encode(descriptor, bad_part, request, invalid, workspace, &output)) |_| return error.AcceptedInvalidProfile else |_| {}
        try t.expectEqual(before, wal.appends);
        try t.expect((try owner.readOrderedPage(cursor, guard)) == null);
        if (i + 1 == fixtures.len) {
            const original = try profiles.OrderedInput.encode(descriptor, part, request, fixture.input, workspace, &output);
            const transaction: p.Transaction.Identity = .{ .begin = op(882), .branch = 1 };
            const cut = try owner.transactionGuard(guard);
            const hold = try owner.pinTransaction(transaction, cut.source.observed, guard);
            try t.expectEqualDeep(hold, try owner.pinTransaction(transaction, cut.source.observed, guard));
            var selected = try s.TransactionDirectory.init(t.allocator, objects.objectStore(), transaction, .participants, 1, 2, 1024 * 1024);
            defer selected.deinit();
            try selected.put(.{ .participant = .{ .document = .{ .guard = cut, .actions = null } } });
            const begin: p.Transaction.Begin = .{ .definition = p.Growth.current_definition, .identity = transaction, .mode = .serializable, .selection = .explicit_objects, .objects = try selected.seal(), .catalog = .{ .partition = 1, .next_lsn = 1 }, .limits = .{ .participants = 1, .statements = 4, .savepoints = 1, .resident_bytes = 64 * 1024 * 1024, .workspace_bytes = 64 * 1024 * 1024 }, .execution = null, .deadline = null };
            const deletion: s.DocumentTransaction.Change = .{ .deletion = .{ .operation = op(950), .expected = read.cut } };
            const stmt: p.Transaction.Statement = .{ .transaction = transaction, .sequence = 1, .intent = try deletion.digest() };
            const live_appends = wal.appends;
            const private = try owner.evaluateTransaction(begin, hold, null, stmt, deletion, "", guard);
            try t.expectEqual(live_appends, wal.appends);
            try t.expect(private.outcome.result.edit.state == null);
            try t.expectEqual(2, private.outcome.result.edit.revision);
            const held_source = try owner.inspectTransactionPin(hold, guard);
            try t.expect((try owner.readTransaction(t.allocator, held_source, hold, private.workspace, .{ .head = target }, guard)).head.? == .deleted);
            try t.expect((try owner.observeHead(target, guard)).? == .live);
            try t.expect((try owner.originalOutcome(deletion.operation(), guard)) == null);
            var replay_request = request;
            replay_request.document = @splat(99);
            const second_candidate = try profiles.OrderedInput.encode(descriptor, part, replay_request, fixture.input, workspace, &output);
            var second = mutation;
            second.target.document = replay_request.document;
            second.operation = op(951);
            second.payload = profiles.Profile.grammar(second_candidate.bytes);
            const addition: s.DocumentTransaction.Change = .{ .mutation = second };
            const next_stmt: p.Transaction.Statement = .{ .transaction = transaction, .sequence = 2, .intent = try addition.digest() };
            const both = try owner.evaluateTransaction(begin, hold, private.workspace, next_stmt, addition, second_candidate.bytes, guard);
            var action_index = try s.TreeStore.init(t.allocator, objects.objectStore(), 1);
            defer action_index.deinit();
            var edits = try s.TransactionDirectory.init(t.allocator, objects.objectStore(), transaction, .participants, 1, 1, 1024 * 1024);
            defer edits.deinit();
            const actions = s.DocumentTransactionActions;
            const first_actions = try actions.append(&action_index, null, private.workspace, .{ .statement = stmt, .change = deletion, .outcome = private.outcome }, 1024 * 1024);
            const saved_actions = try actions.load(objects.objectStore(), begin.identity, first_actions);
            try edits.advanceActions(.{ .document = .{ .guard = cut, .actions = first_actions } }, null, first_actions);
            const all = try actions.append(&action_index, saved_actions, both.workspace, .{ .statement = next_stmt, .change = addition, .outcome = both.outcome }, 1024 * 1024);
            try edits.advanceActions(.{ .document = .{ .guard = cut, .actions = all } }, first_actions, all);
            const restored_actions = try actions.load(objects.objectStore(), begin.identity, all);
            try t.expectEqualDeep(private.outcome, (try actions.next(&action_index, restored_actions, null)).?.entry.outcome);
            try t.expectEqualDeep(both.outcome, (try actions.next(&action_index, restored_actions, 1)).?.entry.outcome);
            try t.expect((try actions.next(&action_index, restored_actions, 2)) == null);
            try t.expect((try actions.next(&action_index, saved_actions, 1)) == null);
            try t.expectEqual(live_appends, wal.appends);
            try t.expectEqualDeep(both.outcome.result.edit.state.?, (try owner.readTransaction(t.allocator, held_source, hold, both.workspace, .{ .head = second.target }, guard)).head.?.basis().state);
            try t.expect((try owner.readTransaction(t.allocator, held_source, hold, private.workspace, .{ .head = second.target }, guard)).head == null);
            try t.expect((try owner.observeHead(second.target, guard)) == null);
            try t.expectError(error.TransactionStatementConflict, owner.evaluateTransaction(begin, hold, both.workspace, stmt, deletion, "", guard));
            // Re-encode the original after the shared decoder workspace was reused.
            _ = try profiles.OrderedInput.encode(descriptor, part, request, fixture.input, workspace, &output);
            var revised = prepared.definition;
            revised.revision = 2;
            revised.properties = "renamed";
            revised.limits.change_bytes = 16;
            var adopted = try s.DocumentDeclaration.prepare(t.allocator, revised);
            defer adopted.deinit();
            const next = try s.DocumentDeclaration.stage(objects.objectStore(), &adopted);
            try owner.adoptDeclaration(next, guard);
            try owner.adoptDeclaration(next, guard);
            try t.expectEqual(before + 2, wal.appends);
            owner.deinit();
            owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), initial, guard, .{ .read_secret = @splat(7) });
            try t.expectEqualDeep(next, owner.root.declared);
            const frozen = try owner.inspectTransactionPin(hold, guard);
            try t.expectEqualDeep(cut, frozen.guard);
            try t.expect(frozen.heads != null and frozen.operations != null);
            try t.expectError(error.DocumentPartitionConflict, owner.adoptDeclaration(declared, guard));
            try t.expectEqualDeep(accepted, try owner.applyOrdered(mutation, original.bytes, guard));
            var obsolete = mutation;
            obsolete.operation = op(889);
            try t.expectError(error.DocumentPartitionConflict, owner.applyOrdered(obsolete, original.bytes, guard));
            var now = target;
            now.partition.interpretation = next.declaration.interpretation;
            try t.expectEqualDeep(target, (try owner.observeHead(now, guard)).?.basis().target);
            var current_read = read.request;
            current_read.target = now;
            current_read.operation = op(890);
            const pinned = try owner.beginRead(current_read, guard);
            try t.expectEqualDeep(target, pinned.cut.target);
            try t.expectEqualDeep(try owner.inspectOrderedNode(read, 1, guard), try owner.inspectOrderedNode(pinned, 1, guard));
            var preview: [s.DocumentLogicalState.max_bytes]u8 = undefined;
            const checkpoint_bytes = try owner.previewCheckpoint(now, pinned.cut, &preview, guard);
            const checkpoint: p.DocumentOperation.Checkpoint = .{ .target = now, .operation = op(892), .previous_epoch = pinned.cut.merge_epoch, .next_epoch = pinned.cut.merge_epoch + 1, .retained_from = pinned.cut.accepted_revision, .checkpoint_revision = pinned.cut.accepted_revision, .checkpoint = s.LogBatch.content(checkpoint_bytes) };
            try t.expectError(error.InvalidDocumentCheckpoint, owner.publishCheckpoint(checkpoint, "replacement", guard));
            const closed = try owner.publishCheckpoint(checkpoint, checkpoint_bytes, guard);
            try t.expectEqualDeep(closed, try owner.publishCheckpoint(checkpoint, checkpoint_bytes, guard));
            try t.expectError(error.DocumentCheckpointConflict, owner.previewCheckpoint(now, pinned.cut, &preview, guard));
            var refreshed = current_read;
            refreshed.operation = op(893);
            const newer = try owner.beginRead(refreshed, guard);
            try t.expectEqualDeep(closed.cut, newer.cut);
            try t.expectEqualDeep(try owner.inspectOrderedNode(pinned, 1, guard), try owner.inspectOrderedNode(newer, 1, guard));
            var old_revision = (try owner.readNextRevision(t.allocator, try owner.readCursor(pinned, guard), guard)).?;
            defer old_revision.deinit(t.allocator);
            var new_revision = (try owner.readNextRevision(t.allocator, try owner.readCursor(newer, guard), guard)).?;
            defer new_revision.deinit(t.allocator);
            try t.expectEqualDeep(pinned.cut.state, s.LogBatch.content(old_revision.state));
            try t.expectEqualSlices(u8, checkpoint_bytes, new_revision.state);
            revised.retired = true;
            revised.revision += 1;
            var dropped = try s.DocumentDeclaration.prepare(t.allocator, revised);
            defer dropped.deinit();
            try owner.adoptDeclaration(try s.DocumentDeclaration.stage(objects.objectStore(), &dropped), guard);
            try t.expectEqualDeep(pinned, try owner.beginRead(current_read, guard));
            current_read.operation = op(891);
            try t.expectError(error.DocumentPartitionConflict, owner.beginRead(current_read, guard));
            try t.expectEqualDeep(accepted, (try owner.originalOutcome(mutation.operation, guard)).?.mutation);
            _ = try owner.inspectOrderedNode(pinned, 1, guard);
            try t.expectEqualDeep(cut, (try owner.inspectTransactionPin(hold, guard)).guard);
            try owner.releaseTransactionPin(hold, guard);
            try owner.releaseTransactionPin(hold, guard);
            try t.expectError(error.DocumentTransactionSourceReleased, owner.pinTransaction(transaction, cut.source.observed, guard));
            owner.deinit();
            owner = try s.DocumentPartition.open(t.allocator, wal.log(), objects.objectStore(), initial, guard, .{ .read_secret = @splat(7) });
            try t.expect((try owner.transactionPinState(transaction.begin, guard)).released);
        }
    }
}
