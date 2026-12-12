const std = @import("std");
const root = @import("root.zig");
const r = root.Records;
const Result = root.Result;
const Staging = root.StreamStaging;
const c = r.c;
const f = r.f;
const p = r.p;
const d = r.d;
const w = r.w;

fn expectMandatoryCurrentDefinition(comptime T: type, sample: T) !void {
    const t = std.testing;
    const encoded = try p.Json.valueAlloc(t.allocator, sample);
    defer t.allocator.free(encoded);
    const comma = std.mem.indexOfScalar(u8, encoded, ',').?;
    const missing = try std.mem.concat(t.allocator, u8, &.{ "{", encoded[comma + 1 ..] });
    defer t.allocator.free(missing);
    try t.expectError(error.MissingField, p.Json.parseFromSliceOwned(T, t.allocator, missing));

    const foreign = try std.mem.replaceOwned(u8, t.allocator, encoded, @tagName(p.Growth.current_definition), "foreign_definition");
    defer t.allocator.free(foreign);
    try t.expectError(error.InvalidJsonShape, p.Json.parseFromSliceOwned(T, t.allocator, foreign));
}

test "persisted direct retained query records require explicit compatibility definition" {
    const scope: d.Scope = .{ .realm = 1, .resource = 2, .catalog = 3 };
    const obj: d.Object = .{ .scope = scope, .branch = 1, .object = 7 };
    const stream_obj: d.Object = .{ .scope = scope, .branch = 1, .object = 8 };

    try expectMandatoryCurrentDefinition(r.ActiveHead, .{ .definition = p.Growth.current_definition, .head_job = 11, .count = 1 });
    try expectMandatoryCurrentDefinition(r.ActiveNode, .{ .definition = p.Growth.current_definition, .job_id = 11, .prev_job = null, .next_job = null });
    try expectMandatoryCurrentDefinition(r.Policy, .{
        .definition = p.Growth.current_definition,
        .requester = 5,
        .revision = 1,
        .scope = scope,
        .audience = 4,
        .principal = 5,
        .allow = true,
        .limits = .{ .pages = 16, .segments = 16, .result_bytes = 65536 },
    });
    try expectMandatoryCurrentDefinition(r.UploadRecord, .{
        .definition = p.Growth.current_definition,
        .requester = 5,
        .upload_id = 9,
        .total_bytes = 128,
        .expected_sha256 = @splat(3),
        .phase = .uploading,
    });
    try expectMandatoryCurrentDefinition(r.JobRecord, .{
        .definition = p.Growth.current_definition,
        .job_id = 101,
        .requester = 5,
        .upload_id = 9,
        .bundle_bytes = 128,
        .bundle_sha256 = @splat(3),
        .correlation = 77,
        .policy_revision = 1,
        .source_count = 1,
        .unique_pins = 1,
        .phase = .admitted,
    });
    try expectMandatoryCurrentDefinition(r.CheckpointRecord, .{
        .definition = p.Growth.current_definition,
        .job_id = 101,
        .cursor = .{ .table = .{} },
    });
    try expectMandatoryCurrentDefinition(r.Failure, .{
        .definition = p.Growth.current_definition,
        .code = .budget_exceeded,
        .stage = .execution,
        .dimension = .result_bytes,
        .limit = 100,
        .observed = 101,
    });
    try expectMandatoryCurrentDefinition(r.ResultSelection, .{
        .definition = p.Growth.current_definition,
        .control_kv = obj,
        .payload_stream = stream_obj,
        .audience = 4,
        .requester = 5,
        .job_id = 101,
        .correlation = 77,
        .bundle_sha256 = @splat(3),
    });
    try expectMandatoryCurrentDefinition(Staging.Progress, Staging.Progress.initial);
}

test "KV scalar decoders emit 5-state type_error cells and exact decoding failure witnesses" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();

    var fail: ?r.DecoderFailure = null;
    var int_bytes: [8]u8 = undefined;
    std.mem.writeInt(i64, &int_bytes, -42, .little);
    const ok_int = try r.decodeKVScalar(.{ .type = .int64 }, arena.allocator(), &int_bytes, &fail);
    try t.expect(fail == null);
    try t.expectEqual(@as(i64, -42), ok_int.value.atom.signed);

    const bad_int = try r.decodeKVScalar(.{ .type = .int64 }, arena.allocator(), "short", &fail);
    try t.expectEqual(f.Types.Values.Cell{ .type_error = .unknown }, bad_int);
    try t.expectEqual(r.DecoderFailure.Reason.invalid_length, fail.?.reason);
    try t.expectEqual(@as(?u16, 8), fail.?.expected_bytes);
    try t.expectEqual(@as(u16, 5), fail.?.actual_bytes);

    const bad_utf8 = try r.decodeKVScalar(.{ .type = .utf8 }, arena.allocator(), "\xff\xfe", &fail);
    try t.expectEqual(f.Types.Values.Cell{ .type_error = .unknown }, bad_utf8);
    try t.expectEqual(r.DecoderFailure.Reason.invalid_utf8, fail.?.reason);

    const bad_bool = try r.decodeKVScalar(.{ .type = .boolean }, arena.allocator(), "\x02", &fail);
    try t.expectEqual(f.Types.Values.Cell{ .type_error = .unknown }, bad_bool);
    try t.expectEqual(r.DecoderFailure.Reason.invalid_boolean, fail.?.reason);

    var nan_bytes: [8]u8 = undefined;
    std.mem.writeInt(u64, &nan_bytes, @bitCast(std.math.nan(f64)), .little);
    const bad_float = try r.decodeKVScalar(.{ .type = .float64 }, arena.allocator(), &nan_bytes, &fail);
    try t.expectEqual(f.Types.Values.Cell{ .type_error = .unknown }, bad_float);
    try t.expectEqual(r.DecoderFailure.Reason.nonfinite_float, fail.?.reason);
}

test "bundle target refuses Document sources and deduplicates self-join Table pins" {
    const t = std.testing;
    const doc_target: r.QueryTarget = .{ .document = .{ .resource = 99 } };
    try t.expectError(error.UnsupportedDocumentCapture, doc_target.sourceCount());
    try t.expectEqual(r.FailureCode.unsupported_document_source, r.Failure.fromError(error.UnsupportedDocumentCapture, .admission).?.code);

    const scope: d.Scope = .{ .realm = 1, .resource = 2, .catalog = 3 };
    const obj_a: d.Object = .{ .scope = scope, .branch = 1, .object = 10 };
    const obj_b: d.Object = .{ .scope = scope, .branch = 1, .object = 11 };
    const stored_a: r.storage.TableDeclaration.Stored = .{
        .kind = .table,
        .interpretation = .{ .object = obj_a, .revision = 1, .digest = @splat(1) },
        .content = .{ .bytes = 64, .sha256 = @splat(1) },
        .schema_fingerprint = @splat(2),
        .retired = false,
    };
    const stored_b: r.storage.TableDeclaration.Stored = .{
        .kind = .table,
        .interpretation = .{ .object = obj_b, .revision = 1, .digest = @splat(3) },
        .content = .{ .bytes = 64, .sha256 = @splat(3) },
        .schema_fingerprint = @splat(4),
        .retired = false,
    };
    const tbl_a: r.TableTarget = .{
        .scope = scope,
        .owner = 4,
        .branch = 1,
        .namespace = 1,
        .object = 10,
        .interpretation = stored_a,
        .schema_bytes = .{ .base64 = "" },
    };
    const tbl_b: r.TableTarget = .{
        .scope = scope,
        .owner = 4,
        .branch = 1,
        .namespace = 1,
        .object = 11,
        .interpretation = stored_b,
        .schema_bytes = .{ .base64 = "" },
    };

    const self_join: r.RelationalQuery = .{
        .sources = &.{ tbl_a, tbl_a },
        .plan_bytes = .{ .base64 = "" },
    };
    try t.expectEqual(@as(u32, 0), try self_join.sourceOrdinal(0));
    try t.expectEqual(@as(u32, 0), try self_join.sourceOrdinal(1));
    try t.expectEqual(@as(u8, 1), try self_join.uniquePinCount());

    const two_tables: r.RelationalQuery = .{
        .sources = &.{ tbl_a, tbl_b },
        .plan_bytes = .{ .base64 = "" },
    };
    try t.expectEqual(@as(u32, 0), try two_tables.sourceOrdinal(0));
    try t.expectEqual(@as(u32, 1), try two_tables.sourceOrdinal(1));
    try t.expectEqual(@as(u8, 2), try two_tables.uniquePinCount());
}

test "result disclosure binds complete selection and cursor while coverage rejects truncation" {
    const t = std.testing;
    const scope: d.Scope = .{ .realm = 1, .resource = 2, .catalog = 3 };
    const sel: r.ResultSelection = .{
        .definition = p.Growth.current_definition,
        .control_kv = .{ .scope = scope, .branch = 1, .object = 7 },
        .payload_stream = .{ .scope = scope, .branch = 1, .object = 8 },
        .audience = 4,
        .requester = 5,
        .job_id = 101,
        .correlation = 77,
        .bundle_sha256 = @splat(9),
        .cursor = null,
    };
    const key = try p.Ed25519.KeyPair.generateDeterministic(@splat(17));
    const subject: p.Authorization.Subject = .{
        .signed = try p.Authorization.Proof.sign(.{
            .definition = p.Growth.current_definition,
            .realm = 1,
            .principal = 5,
            .credential_epoch = 2,
            .role = null,
            .audience = 4,
            .context = try sel.context(),
        }, key),
    };
    _ = try sel.check(subject, 1);

    var changed_job = sel;
    changed_job.job_id += 1;
    try t.expectError(error.QueryDenied, changed_job.check(subject, 1));

    var with_cursor = sel;
    with_cursor.cursor = .{ .job_id = 101, .manifest_sha256 = @splat(4), .ordinal = 1, .rows = 8, .bytes = 512, .chain = @splat(6) };
    try t.expectError(error.QueryDenied, with_cursor.check(subject, 1));

    const chain1 = r.SegmentRecord.computeChain(r.initialChain(), 101, 0, 0, 8, 512, @splat(0xaa));
    const final_cur: r.ResultCursor = .{
        .job_id = 101,
        .manifest_sha256 = @splat(4),
        .ordinal = 1,
        .rows = 8,
        .bytes = 512,
        .chain = chain1,
    };
    try Result.completeCoverage(final_cur, 8, 512, chain1);
    try t.expectError(error.InvalidResultCoverage, Result.completeCoverage(final_cur, 9, 512, chain1));
    try t.expectError(error.InvalidResultCoverage, Result.completeCoverage(final_cur, 8, 513, chain1));
    try t.expectError(error.InvalidResultCoverage, Result.completeCoverage(final_cur, 8, 512, @splat(0)));
}
