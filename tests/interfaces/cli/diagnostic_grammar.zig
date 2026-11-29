//! Public compiler consumer for reviewed grammar/diagnostic cases. No authority,
//! credentials, command preparation or execution is available to this process.
const std = @import("std");
const q = @import("transit_query");
const a = @import("transit_station_app");
const f = q.fuze;
const Case = struct {
    id: []const u8,
    sql: []const u8,
    profile: enum { query, table_query, historical_selector, template, declaration, table_ddl, document_ddl, document_inspection, view_ddl, log_ddl, log_inspection, log_append, log_consume, log_claim, log_settlement, log_offset, kv_workload, mutation, application, relational, authorization, settings, transaction, managed, source } = .query,
    value_type: f.Unified.Type = .int64,
    source: []const u8 = "items",
    basis: []const u8 = "CREATE TABLE items (id INT64 PRIMARY KEY, value INT64)",
};
fn compile(allocator: std.mem.Allocator, case: Case, binding: *f.Sql.Binding, location: *f.Sql.Location) !void {
    const columns = [_]f.Unified.Column{
        .{ .name = try f.Unified.Name.init("id"), .type = .int64 },
        .{ .name = try f.Unified.Name.init("value"), .type = case.value_type },
    };
    const source: f.Unified.Sql.Source = .{ .name = try f.Unified.Name.init(case.source), .schema = .{ .columns = &columns } };
    switch (case.profile) {
        .kv_workload => {
            const target = (try f.KVWorkloadSql.target(allocator, case.sql, .transit, location)) orelse return error.UnsupportedStatement;
            defer target.deinit(allocator);
            const spec: f.KVDdl.Spec = .{ .value_type = .int64, .nullable = true };
            if (target.kind == .get) {
                var value = try f.KVWorkloadSql.PreparedGet.init(allocator, case.sql, spec, .transit, location);
                defer value.deinit();
                if (value.parameterTypes().len == 0) allocator.free(try value.bind(allocator, &.{}));
            } else {
                var value = try f.KVWorkloadSql.PreparedWrite.init(allocator, case.sql, spec, .transit, location);
                defer value.deinit();
                if (value.parameterTypes().len == 0) {
                    var bound = try value.bind(allocator, &.{});
                    defer bound.deinit();
                }
            }
        },
        .source => {
            var value = (try @import("transit_sql_service").database.SourceSql.parse(allocator, case.sql, .transit)) orelse return error.UnsupportedStatement;
            defer value.deinit();
        },
        .log_offset => {
            var value = try f.LogOffsetSql.Prepared.init(allocator, case.sql, .transit, location);
            defer value.deinit();
            if (value.parameterTypes().len == 0) _ = try value.bind(allocator, &.{}, binding);
        },
        .log_settlement => {
            var value = try f.LogSettlementSql.Prepared.init(allocator, case.sql, .transit, binding);
            defer value.deinit();
            if (value.parameterTypes().len == 0) _ = try value.bind(&.{}, binding);
        },
        .log_claim => {
            var basis = try f.TableDdl.compile(allocator, case.basis, null, null);
            defer basis.deinit();
            var value = try f.LogClaimSql.Prepared.init(allocator, case.sql, try basis.statement.create.bind(7), .transit, location);
            defer value.deinit();
            if (value.parameterTypes().len == 0) {
                var bound = try value.bind(allocator, &.{}, binding);
                defer bound.deinit();
            }
        },
        .log_consume => {
            var basis = try f.TableDdl.compile(allocator, case.basis, null, null);
            defer basis.deinit();
            var value = try f.LogConsumeSql.Prepared.init(allocator, case.sql, try basis.statement.create.bind(7), .transit, location);
            defer value.deinit();
            if (value.parameterTypes().len == 0) {
                var bound = try value.bind(allocator, &.{}, binding);
                defer bound.deinit();
            }
        },
        .historical_selector => {
            const selected = try @import("transit_sql_service").database.HistoricalSql.select(case.sql, .transit);
            if (selected.snapshot == null) return error.UnsupportedStatement;
        },
        .managed => {
            var parser = try f.SqlTyped.init(allocator, case.sql, location);
            const explain = try parser.takeWord("EXPLAIN");
            var value = (try @import("transit_sql_service").database.ManagedSql.parse(allocator, case.sql[if (explain) parser.lexer.start else 0..], .transit)) orelse return error.UnsupportedStatement;
            defer value.deinit();
            if (value.statement == .create) {
                var query = try f.RelationalSql.parse(allocator, value.statement.create.sql, location);
                defer query.deinit();
            }
        },
        .log_append => {
            var basis = try f.TableDdl.compile(allocator, case.basis, null, null);
            defer basis.deinit();
            var value = try f.LogAppendSql.Prepared.init(allocator, case.sql, try basis.statement.create.bind(7), .transit, location);
            defer value.deinit();
            // Literal-only cases also exercise metadata binding refusals.
            if (value.parameterTypes().len == 0) {
                var bound = try value.bind(allocator, &.{}, location);
                defer bound.deinit();
            }
        },
        .log_ddl => {
            var value = try f.LogDdl.compile(allocator, case.sql, .transit, location);
            defer value.deinit();
        },
        .document_inspection => {
            const parser = try f.SqlTyped.init(allocator, case.sql, location);
            _ = (try f.DocumentDdl.inspection(parser)) orelse return error.UnsupportedStatement;
        },
        .log_inspection => {
            const parser = try f.SqlTyped.init(allocator, case.sql, location);
            _ = (try f.LogDdl.inspection(parser)) orelse return error.UnsupportedStatement;
        },
        .transaction => {
            _ = (try @import("transit_sql_service").database.TransactionSql.parse(case.sql, .transit)) orelse return error.UnsupportedStatement;
        },
        .settings => {
            var value = (try q.SettingsSql.parse(allocator, case.sql, .transit)) orelse return error.UnsupportedStatement;
            defer value.deinit();
        },
        .authorization => {
            var value = try f.AuthorizationSql.compile(allocator, case.sql, location);
            defer value.deinit();
        },
        .query => _ = try f.Unified.Sql.planDiagnostic(allocator, case.sql, source, binding),
        .view_ddl => {
            const statement = (try f.ViewDdl.parse(allocator, case.sql)) orelse return error.UnsupportedStatement;
            if (statement == .create) {
                var basis = try f.TableDdl.compile(allocator, case.basis, null, null);
                defer basis.deinit();
                const schema = try basis.statement.create.bind(7);
                _ = try statement.create.bind(allocator, schema, try schema.fingerprint());
            }
        },
        .table_query => {
            var basis = try f.TableDdl.compile(allocator, case.basis, null, null);
            defer basis.deinit();
            const schema = try basis.statement.create.bind(7);
            var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
            var semantics: [f.TableSchema.max_columns]f.ColumnSemantics = undefined;
            for (schema.columns, 0..) |column, i| semantics[i] = column.semantics;
            var value = try f.TableSelect.compileSemantics(allocator, case.sql, case.source, try schema.rowType(&fields), @splat(7), location, null, semantics[0..schema.columns.len]);
            defer value.deinit();
        },
        .template => {
            var value = try f.Prepared.initDiagnostic(allocator, case.sql, source, binding);
            defer value.deinit();
        },
        .declaration => _ = try f.Declaration.compileDiagnostic(case.sql, binding),
        .relational => {
            var parser = try f.SqlTyped.init(allocator, case.sql, location);
            const explain = try parser.takeWord("EXPLAIN");
            const start = if (explain) parser.lexer.start else 0;
            var syntax = f.RelationalSql.parse(allocator, case.sql[start..], location) catch |err| {
                location.offset += start;
                return err;
            };
            defer syntax.deinit();
            var basis = try f.TableDdl.compile(allocator, case.basis, null, null);
            defer basis.deinit();
            var sources: [2]f.Relational.Source = undefined;
            for (syntax.targets, 0..) |target, i| sources[i] = .{ .alias = target.alias, .realm = 1, .resource = i + 1, .catalog = 1, .owner = i + 1, .schema = try basis.statement.create.bind(i + 1) };
            var parameters: f.RelationalSql.Parameters = .{};
            _ = syntax.bindParameters(allocator, sources[0..syntax.targets.len], .interactive, .{ .resident_bytes = 1048576, .spill_bytes = 1048576, .result_bytes = 1048576, .output_rows = 1000, .work_steps = 10000, .source_pins = 2 }, location, &parameters, null) catch |err| {
                location.offset += start;
                return err;
            };
        },
        .table_ddl, .document_ddl, .mutation => {
            var basis = try f.TableDdl.compile(allocator, case.basis, null, null);
            defer basis.deinit();
            const schema = try basis.statement.create.bind(7);
            if (case.profile == .document_ddl) {
                var value = try f.DocumentDdl.compile(allocator, case.sql, .{ .schema = schema }, location);
                defer value.deinit();
            } else if (case.profile == .table_ddl) {
                var value = try f.TableDdl.compile(allocator, case.sql, schema, location);
                defer value.deinit();
            } else {
                var value = try f.TableDml.compile(allocator, case.sql, case.source, schema, location);
                defer value.deinit();
            }
        },
        .application => unreachable,
    }
}
pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    if (args.len != 2) return error.Usage;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], allocator, .limited(4 * 1024 * 1024));
    const cases = try std.json.parseFromSlice([]const Case, allocator, bytes, .{ .ignore_unknown_fields = true });
    var buffer: [8192]u8 = undefined;
    var output = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    for (cases.value) |case| {
        var arena = std.heap.ArenaAllocator.init(init.gpa);
        defer arena.deinit();
        var diagnostic: ?q.protocol.Diagnostic = null;
        var kind: ?f.SqlDiagnostic.Kind = null;
        if (case.profile == .application) {
            var detail: a.Diagnostic = .{};
            if (a.Sql.parseDiagnostic(arena.allocator(), case.sql, &detail)) |parsed_value| {
                var parsed = parsed_value;
                parsed.deinit();
            } else |err| diagnostic = try detail.structured(err);
        } else {
            var binding: f.Sql.Binding = .{};
            var location: f.Sql.Location = .{};
            compile(arena.allocator(), case, &binding, &location) catch |err| {
                if (case.profile == .settings) if (try q.SettingsSql.diagnostic(err)) |detail| {
                    diagnostic = detail;
                    try std.json.Stringify.value(.{ .id = case.id, .accepted = false, .kind = kind, .diagnostic = diagnostic }, .{}, &output.interface);
                    try output.interface.writeByte('\n');
                    continue;
                };
                const detail = (switch (case.profile) {
                    .authorization => f.SqlDiagnostic.authorization(case.sql, err, location),
                    .mutation => f.SqlDiagnostic.tableDml(case.sql, err, location),
                    .log_append => f.SqlDiagnostic.logAppend(case.sql, err, location),
                    .log_consume => blk: {
                        if (binding.location == null) binding.location = location;
                        break :blk f.SqlDiagnostic.logConsume(case.sql, err, binding);
                    },
                    .log_claim => blk: {
                        if (binding.location == null) binding.location = location;
                        break :blk f.SqlDiagnostic.logClaim(case.sql, err, binding);
                    },
                    .table_ddl, .document_ddl, .view_ddl => f.SqlDiagnostic.tableDdl(case.sql, err, location),
                    .relational, .table_query => f.SqlDiagnostic.tableSelect(case.sql, err, location),
                    .declaration => f.SqlDiagnostic.writeCompiler(case.sql, err, .declaration, binding),
                    else => f.SqlDiagnostic.bound(case.sql, err, false, binding),
                }) orelse {
                    std.debug.print("Unmapped grammar case {s}: {s}\n", .{ case.id, @errorName(err) });
                    return error.UnmappedGrammarDiagnostic;
                };
                kind = detail.kind;
                diagnostic = try detail.structured();
            };
        }
        if (diagnostic) |detail| try detail.validate();
        try std.json.Stringify.value(.{ .id = case.id, .accepted = diagnostic == null, .kind = kind, .diagnostic = diagnostic }, .{}, &output.interface);
        try output.interface.writeByte('\n');
    }
    try output.interface.flush();
}
