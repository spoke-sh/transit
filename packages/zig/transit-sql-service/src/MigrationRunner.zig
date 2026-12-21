//! Reviewable, resumable application schema and data migration planner/executor.
//! Operates directly over DirectCatalog, DirectMigration and DatabaseRuntime
//! without Station actor turns.
const std = @import("std");
const g = @import("root.zig");
const c = g.catalog;
const f = g.fuze;
const p = g.wire.protocol;
const api = g.session_protocol;
const M = api.Migration;
const DM = c.DirectMigration;

pub const Context = struct {
    session: *g.Session,
    account_id: [32]u8,
    account_name: []const u8,
    database: []const u8,
    schema: []const u8,
    namespace: u64,
    dialect: f.Sql.Dialect = .transit,
};

pub const ParsedStep = struct {
    step_index: u16,
    owner: M.StepOwner,
    effect: M.StepEffect,
    object_name: []const u8,
    sql: []const u8,
    line: u32,
    column: u32,
    statement_digest: [32]u8,
};

/// Splits a multi-statement SQL file on top-level semicolons while preserving
/// comments, quoted strings, quoted identifiers and 1-based line/column positions.
pub fn splitStatements(allocator: std.mem.Allocator, sql_text: []const u8) ![]ParsedStep {
    var source = try f.SqlScript.init(sql_text);
    var steps: std.ArrayList(ParsedStep) = .empty;
    var scratch: std.heap.ArenaAllocator = .init(allocator);
    defer scratch.deinit();
    errdefer {
        for (steps.items) |step| {
            allocator.free(step.object_name);
            allocator.free(step.sql);
        }
        steps.deinit(allocator);
    }
    while (try source.next()) |statement| {
        if (steps.items.len >= M.max_steps_per_version) return error.InvalidMigrationStepCount;
        _ = scratch.reset(.retain_capacity);
        var step = try classifyStatement(
            scratch.allocator(),
            sql_text,
            statement.start,
            sql_text[statement.start..statement.end],
            @intCast(steps.items.len + 1),
            statement.first[0],
            statement.first[1],
            statement.first[2],
        );
        step.object_name = try allocator.dupe(u8, step.object_name);
        errdefer allocator.free(step.object_name);
        step.sql = try allocator.dupe(u8, step.sql);
        errdefer allocator.free(step.sql);
        try steps.append(allocator, step);
    }
    if (steps.items.len == 0) return error.InvalidMigrationStepCount;
    return steps.toOwnedSlice(allocator);
}

fn tokenWord(text: []const u8, token: ?f.SqlScript.Token, expected: []const u8) bool {
    const tok = token orelse return false;
    return tok.kind == .word and std.ascii.eqlIgnoreCase(text[tok.start..tok.end], expected);
}

fn lineAndColumn(full_text: []const u8, offset: usize) struct { line: u32, column: u32 } {
    var line: u32 = 1;
    var line_start: usize = 0;
    for (full_text[0..@min(offset, full_text.len)], 0..) |byte, index| {
        if (byte == '\n') {
            line += 1;
            line_start = index + 1;
        }
    }
    return .{
        .line = line,
        .column = @intCast((offset -| line_start) + 1),
    };
}

fn classifyStatement(
    allocator: std.mem.Allocator,
    full_text: []const u8,
    offset: usize,
    stmt_sql: []const u8,
    step_index: u16,
    first: ?f.SqlScript.Token,
    second: ?f.SqlScript.Token,
    third: ?f.SqlScript.Token,
) !ParsedStep {
    const pos = lineAndColumn(full_text, offset);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(stmt_sql, &digest, .{});

    if (g.database.ManagedSql.parse(allocator, stmt_sql, .transit) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => null,
    }) |value| {
        var managed = value;
        defer managed.deinit();
        return .{
            .step_index = step_index,
            .owner = .computation,
            .effect = switch (managed.statement) {
                .create, .program => .create_dataflow,
                .control => .control_dataflow,
            },
            .object_name = switch (managed.statement) {
                inline .create, .program, .control => |v| if (v.schema) |*s|
                    try std.fmt.allocPrint(allocator, "{s}.{s}", .{ s.slice(), v.name.slice() })
                else
                    try allocator.dupe(u8, v.name.slice()),
            },
            .sql = try allocator.dupe(u8, stmt_sql),
            .line = pos.line,
            .column = pos.column,
            .statement_digest = digest,
        };
    }

    var parse_arena = std.heap.ArenaAllocator.init(allocator);
    defer parse_arena.deinit();
    const parse_alloc = parse_arena.allocator();

    if ((tokenWord(full_text, first, "CREATE") or tokenWord(full_text, first, "ALTER") or tokenWord(full_text, first, "DROP")) and
        tokenWord(full_text, second, "TABLE"))
    {
        const target = try f.TableDdl.target(parse_alloc, stmt_sql);
        return .{
            .step_index = step_index,
            .owner = .schema_ddl,
            .effect = switch (target.kind) {
                .create => .create_table,
                .alter => .alter_table,
                .drop => .drop_table,
            },
            .object_name = if (target.schema_name) |s| try std.fmt.allocPrint(allocator, "{s}.{s}", .{ s, target.name }) else try allocator.dupe(u8, target.name),
            .sql = try allocator.dupe(u8, stmt_sql),
            .line = pos.line,
            .column = pos.column,
            .statement_digest = digest,
        };
    }

    if ((tokenWord(full_text, first, "CREATE") or tokenWord(full_text, first, "ALTER") or tokenWord(full_text, first, "DROP")) and
        tokenWord(full_text, second, "SCHEMA"))
    {
        const effect: M.StepEffect = if (tokenWord(full_text, first, "CREATE"))
            .create_schema
        else if (tokenWord(full_text, first, "ALTER"))
            .alter_schema
        else
            .drop_schema;
        const name_tok = third orelse return error.InvalidSqlSyntax;
        const raw_name = full_text[name_tok.start..name_tok.end];
        return .{
            .step_index = step_index,
            .owner = .schema_ddl,
            .effect = effect,
            .object_name = try allocator.dupe(u8, std.mem.trim(u8, raw_name, "\"")),
            .sql = try allocator.dupe(u8, stmt_sql),
            .line = pos.line,
            .column = pos.column,
            .statement_digest = digest,
        };
    }

    if (tokenWord(full_text, first, "TRUNCATE")) return error.UnsupportedMigrationStatement;
    if (tokenWord(full_text, first, "INSERT") or tokenWord(full_text, first, "UPDATE") or tokenWord(full_text, first, "DELETE")) {
        const target = try f.TableDml.target(parse_alloc, stmt_sql);
        return .{
            .step_index = step_index,
            .owner = .data_transform,
            .effect = switch (target.kind) {
                .insert => .insert_rows,
                .update => .update_rows,
                .delete => .delete_rows,
                .truncate => return error.UnsupportedMigrationStatement,
            },
            .object_name = if (target.schema_name) |s| try std.fmt.allocPrint(allocator, "{s}.{s}", .{ s, target.name }) else try allocator.dupe(u8, target.name),
            .sql = try allocator.dupe(u8, stmt_sql),
            .line = pos.line,
            .column = pos.column,
            .statement_digest = digest,
        };
    }

    if (tokenWord(full_text, first, "GRANT") or tokenWord(full_text, first, "REVOKE") or
        ((tokenWord(full_text, first, "CREATE") or tokenWord(full_text, first, "ALTER") or tokenWord(full_text, first, "DROP")) and
            tokenWord(full_text, second, "ROLE")))
    {
        var compiled = try f.AuthorizationSql.compile(parse_alloc, stmt_sql, null);
        defer compiled.deinit();
        return .{
            .step_index = step_index,
            .owner = .authorization_grant,
            .effect = .grant_privilege,
            .object_name = try allocator.dupe(u8, "authorization"),
            .sql = try allocator.dupe(u8, stmt_sql),
            .line = pos.line,
            .column = pos.column,
            .statement_digest = digest,
        };
    }

    if (tokenWord(full_text, first, "SELECT") and (try g.Probe.parse(stmt_sql, .transit)) == null) {
        return .{
            .step_index = step_index,
            .owner = .verification,
            .effect = .verify_query,
            .object_name = try allocator.dupe(u8, "query"),
            .sql = try allocator.dupe(u8, stmt_sql),
            .line = pos.line,
            .column = pos.column,
            .statement_digest = digest,
        };
    }

    // Every other statement reaches the service's real preparation boundary.
    return .{ .step_index = step_index, .owner = .service, .effect = .execute_statement, .object_name = try allocator.dupe(u8, "statement"), .sql = try allocator.dupe(u8, stmt_sql), .line = pos.line, .column = pos.column, .statement_digest = digest };
}

pub fn observedTarget(client: *const c.DirectTableClient, context: Context) M.ObservedTarget {
    return .{
        .realm = client.connection.scope.realm,
        .resource = client.connection.scope.resource,
        .catalog = client.connection.scope.catalog,
        .branch = client.connection.branch,
        .namespace = context.namespace,
        .database = context.database,
        .schema = context.schema,
        .account = context.account_name,
        .principal = client.connection.principal,
        .role = client.connection.role,
    };
}

pub fn checkTarget(assertion: M.TargetAssertion, actual: M.ObservedTarget) ?struct { field: []const u8, expected: []const u8, observed: []const u8 } {
    if (assertion.database) |expected| {
        if (!std.mem.eql(u8, expected, actual.database)) return .{ .field = "database", .expected = expected, .observed = actual.database };
    }
    if (assertion.schema) |expected| {
        if (!std.mem.eql(u8, expected, actual.schema)) return .{ .field = "schema", .expected = expected, .observed = actual.schema };
    }
    if (assertion.account) |expected| {
        if (!std.mem.eql(u8, expected, actual.account)) return .{ .field = "account", .expected = expected, .observed = actual.account };
    }
    if (assertion.branch) |expected| {
        if (expected != actual.branch) return .{ .field = "branch", .expected = "asserted", .observed = "different" };
    }
    return null;
}

pub const QualifiedObject = struct {
    schema: ?[]const u8,
    name: []const u8,
};

pub fn splitObjectName(object_name: []const u8) QualifiedObject {
    if (std.mem.indexOfScalar(u8, object_name, '.')) |dot| {
        return .{ .schema = object_name[0..dot], .name = object_name[dot + 1 ..] };
    }
    return .{ .schema = null, .name = object_name };
}

fn sameTableObject(default_schema: []const u8, left: []const u8, right: []const u8) bool {
    const l = splitObjectName(left);
    const r = splitObjectName(right);
    return std.mem.eql(u8, l.schema orelse default_schema, r.schema orelse default_schema) and std.mem.eql(u8, l.name, r.name);
}

pub const LiveTable = struct {
    schema: f.TableSchema.Schema,
    definition: p.DataLifecycle.Definition,
};

fn lookupLiveTable(allocator: std.mem.Allocator, client: *c.DirectTableClient, default_schema: []const u8, default_namespace: u64, object_name: []const u8) !?LiveTable {
    const split = splitObjectName(object_name);
    const ns = if (split.schema) |s| (if (std.mem.eql(u8, s, default_schema)) default_namespace else client.resolveSchema(s, default_namespace) catch |err| switch (err) {
        error.CatalogSchemaMissing => return null,
        else => return err,
    }) else default_namespace;
    const response = try client.call(.{ .lookup = .{ .namespace = ns, .name = split.name } });
    defer response.deinit();
    const metadata = response.value.result.lookup orelse return null;
    const raw = try metadata.schema.decode(allocator, f.TableSchema.max_bytes);
    const decoded = try f.TableSchema.decode(allocator, raw);
    return .{ .schema = decoded.schema, .definition = metadata.interpretation.interpretation };
}

pub const WorkingSchemas = struct {
    allocator: std.mem.Allocator,
    client: *c.DirectTableClient,
    default_schema: []const u8 = "public",
    namespace: u64,
    live_entries: std.StringHashMapUnmanaged(?LiveTable) = .empty,
    working_entries: std.StringHashMapUnmanaged(?LiveTable) = .empty,
    producers: std.StringHashMapUnmanaged(p.Migration.StepIdentity) = .empty,
    current: p.Migration.StepIdentity = undefined,
    next_synthetic_object: u64 = 1_000_000,

    pub const ForeignContext = struct {
        schemas: *WorkingSchemas,
        table_schema: ?[]const u8,
        pub fn resolver(self: *ForeignContext) f.SqlForeignKey.Resolver {
            return .{ .context = self, .lookup = lookupUnqualified, .lookup_qualified = lookupQualified };
        }
        fn lookupUnqualified(ctx: *anyopaque, allocator: std.mem.Allocator, name: []const u8) !f.SqlForeignKey.Resolver.Parent {
            return lookupQualified(ctx, allocator, null, name);
        }
        fn lookupQualified(ctx: *anyopaque, _: std.mem.Allocator, parent_schema: ?[]const u8, name: []const u8) !f.SqlForeignKey.Resolver.Parent {
            const self: *ForeignContext = @ptrCast(@alignCast(ctx));
            const effective = parent_schema orelse self.table_schema;
            const found = (try self.schemas.getEntryParts(effective, name)) orelse return error.TableNotFound;
            return .{ .schema = found.schema, .definition = found.definition };
        }
    };

    pub fn foreignContext(self: *WorkingSchemas, table_schema: ?[]const u8) ForeignContext {
        return .{ .schemas = self, .table_schema = table_schema };
    }

    fn canonicalKey(self: *WorkingSchemas, schema_opt: ?[]const u8, name: []const u8) ![]u8 {
        return std.fmt.allocPrint(self.allocator, "{s}\x00{s}", .{ schema_opt orelse self.default_schema, name });
    }

    fn canonicalForObject(self: *WorkingSchemas, object_name: []const u8) ![]u8 {
        const split = splitObjectName(object_name);
        return self.canonicalKey(split.schema, split.name);
    }

    fn syntheticDefinition(self: *WorkingSchemas, schema: f.TableSchema.Schema) !p.DataLifecycle.Definition {
        const obj_id = self.next_synthetic_object;
        self.next_synthetic_object += 1;
        return .{
            .object = .{ .scope = self.client.connection.scope, .branch = self.client.connection.branch, .object = obj_id },
            .revision = 1,
            .digest = try DM.logicalFingerprint(schema),
        };
    }

    fn getLiveEntry(self: *WorkingSchemas, object_name: []const u8) !?LiveTable {
        const key = try self.canonicalForObject(object_name);
        if (self.live_entries.get(key)) |cached| return cached;
        const live = try lookupLiveTable(self.allocator, self.client, self.default_schema, self.namespace, object_name);
        try self.live_entries.put(self.allocator, key, live);
        return live;
    }

    fn getLive(self: *WorkingSchemas, object_name: []const u8) !?f.TableSchema.Schema {
        return if (try self.getLiveEntry(object_name)) |entry| entry.schema else null;
    }

    pub fn getEntryParts(self: *WorkingSchemas, schema_opt: ?[]const u8, name: []const u8) !?LiveTable {
        const key = try self.canonicalKey(schema_opt, name);
        if (self.working_entries.get(key)) |cached| return cached;
        const obj_name = if (schema_opt) |s| try std.fmt.allocPrint(self.allocator, "{s}.{s}", .{ s, name }) else name;
        return self.getLiveEntry(obj_name);
    }

    pub fn getParts(self: *WorkingSchemas, schema_opt: ?[]const u8, name: []const u8) !?f.TableSchema.Schema {
        return if (try self.getEntryParts(schema_opt, name)) |entry| entry.schema else null;
    }

    pub fn getEntry(self: *WorkingSchemas, object_name: []const u8) !?LiveTable {
        const split = splitObjectName(object_name);
        return self.getEntryParts(split.schema, split.name);
    }

    pub fn get(self: *WorkingSchemas, object_name: []const u8) !?f.TableSchema.Schema {
        return if (try self.getEntry(object_name)) |entry| entry.schema else null;
    }

    pub fn getProducer(self: *WorkingSchemas, object_name: []const u8) !?p.Migration.StepIdentity {
        const key = try self.canonicalForObject(object_name);
        return self.producers.get(key);
    }

    fn putEntry(self: *WorkingSchemas, object_name: []const u8, entry: ?LiveTable) !void {
        const key = try self.canonicalForObject(object_name);
        try self.producers.put(self.allocator, key, self.current);
        if (self.working_entries.getPtr(key)) |slot| {
            slot.* = entry;
            return;
        }
        try self.working_entries.put(self.allocator, key, entry);
    }
};

fn isStepApplied(state: DM.StepState) bool {
    return state == .applied or state == .verified or state == .already_satisfied;
}

fn hasLaterAppliedDdl(
    sources: []const M.SourceFile,
    recorded: []const DM.VersionEntry,
    current_source_idx: usize,
    current_step_idx: usize,
    default_schema: []const u8,
    object_name: []const u8,
) bool {
    for (sources[current_source_idx..], current_source_idx..) |src, src_idx| {
        const rec = findRecordedVersion(recorded, src.version_id) orelse continue;
        const start_step = if (src_idx == current_source_idx) current_step_idx + 1 else 0;
        if (start_step >= rec.steps.len) continue;
        for (rec.steps[start_step..]) |step| {
            if (step.owner == .schema_ddl and
                (step.effect == .create_table or step.effect == .alter_table or step.effect == .drop_table) and
                isStepApplied(step.state) and
                sameTableObject(default_schema, step.object_name, object_name))
            {
                return true;
            }
        }
    }
    return false;
}

pub fn computePlanDigest(target: M.ObservedTarget, versions: []const M.VersionReport) [32]u8 {
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update("transit.migration.plan.v1\x00");
    var bytes: [8]u8 = undefined;
    inline for (.{ target.realm, target.resource, target.catalog, target.branch, target.namespace }) |val| {
        std.mem.writeInt(u64, &bytes, val, .little);
        hash.update(&bytes);
    }
    hash.update(target.account);
    hash.update(&.{0});
    std.mem.writeInt(u64, &bytes, target.principal, .little);
    hash.update(&bytes);
    hash.update(&.{@intFromBool(target.role != null)});
    std.mem.writeInt(u64, &bytes, target.role orelse 0, .little);
    hash.update(&bytes);
    hash.update(target.database);
    hash.update(&.{0});
    hash.update(target.schema);
    hash.update(&.{0});
    for (versions) |version| {
        hash.update(version.version_id);
        hash.update(&.{0});
        hash.update(&version.source_sha256);
        hash.update(&version.plan_digest);
    }
    return hash.finalResult();
}

fn computeVersionDigest(allocator: std.mem.Allocator, version_id: []const u8, source_sha256: [32]u8, steps: []const M.StepReport) ![32]u8 {
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update("transit.migration.version-plan.v1\x00");
    hash.update(version_id);
    hash.update(&.{0});
    hash.update(&source_sha256);
    for (steps) |step| {
        hash.update(&step.statement_digest);
        hash.update(&step.step_token);
        if (step.expected_schema_sha256) |expected| hash.update(&expected);
        if (step.computation) |value| {
            const bytes = try p.Json.valueAlloc(allocator, value);
            defer allocator.free(bytes);
            hash.update(bytes);
        }
    }
    return hash.finalResult();
}

pub fn execute(
    allocator: std.mem.Allocator,
    runtime: *g.DatabaseRuntime,
    observer: *g.Client,
    table: *c.DirectTableClient,
    context: Context,
    request: M.Request,
    deadline: g.DatabaseRuntime.Deadline,
) !M.Report {
    try request.validate();
    const target = observedTarget(table, context);
    if (checkTarget(request.target, target)) |mismatch| {
        const msg = try std.fmt.allocPrint(
            allocator,
            "Migration target mismatch on {s}: expected '{s}', observed '{s}'",
            .{ mismatch.field, mismatch.expected, mismatch.observed },
        );
        return .{
            .definition = p.Growth.current_definition,
            .action = request.kind,
            .outcome = .target_mismatch,
            .target = target,
            .plan_digest = @splat(0),
            .versions = &.{},
            .diagnostic_code = "migration.target_mismatch",
            .diagnostic_message = msg,
        };
    }

    var work_arena: std.heap.ArenaAllocator = .init(runtime.allocator);
    defer work_arena.deinit();
    const work_alloc = work_arena.allocator();
    var migration_table = table.*;
    migration_table.allocator = runtime.allocator;

    const report = try switch (request.kind) {
        .status => statusReport(work_alloc, runtime, observer, &migration_table, context, target, request),
        .@"resume" => resumeExecution(work_alloc, runtime, observer, &migration_table, context, target, request, deadline),
        .verify => verifyMigrations(work_alloc, &migration_table, context, target, request),
        .plan, .inspect => buildPlanReport(work_alloc, &migration_table, context, target, request),
        .apply => applyMigrations(work_alloc, runtime, observer, &migration_table, context, target, request, deadline),
    };
    return cloneReport(allocator, report);
}

fn cloneReport(allocator: std.mem.Allocator, report: M.Report) !M.Report {
    const bytes = try p.Json.valueAlloc(allocator, report);
    defer allocator.free(bytes);
    return std.json.parseFromSliceLeaky(M.Report, allocator, bytes, .{ .allocate = .alloc_always });
}

fn findRecordedVersion(recorded: []const DM.VersionEntry, version_id: []const u8) ?DM.VersionEntry {
    for (recorded) |entry| {
        if (std.mem.eql(u8, entry.version_id, version_id)) return entry;
    }
    return null;
}

fn buildPlanReport(
    allocator: std.mem.Allocator,
    table: *c.DirectTableClient,
    context: Context,
    target: M.ObservedTarget,
    request: M.Request,
) !M.Report {
    const recorded = try DM.listVersions(allocator, table.*, context.account_id, context.namespace);
    var schemas: WorkingSchemas = .{
        .allocator = allocator,
        .client = table,
        .default_schema = context.schema,
        .namespace = context.namespace,
    };

    var computations: g.MigrationDataflow.Planner = .{ .allocator = allocator, .table = table, .namespace = context.namespace, .schemas = &schemas };
    var version_reports: std.ArrayList(M.VersionReport) = .empty;
    var overall_outcome: M.OutcomeKind = if (request.kind == .plan) .planned else .inspected;
    var top_code: ?[]const u8 = null;
    var top_message: ?[]const u8 = null;
    var recovery_cmd: ?[]const u8 = null;

    // First verify that every already-recorded version is either present with matching SHA-256 or surfaced.
    for (recorded) |rec| {
        var matched_source: ?M.SourceFile = null;
        for (request.sources) |src| {
            if (std.mem.eql(u8, src.version_id, rec.version_id)) {
                matched_source = src;
                break;
            }
        }
        if (matched_source) |src| {
            if (!std.mem.eql(u8, &rec.source_sha256, &src.sha256)) {
                if (top_code == null) {
                    overall_outcome = .checksum_mismatch;
                    top_code = "migration.checksum_mismatch";
                    top_message = try std.fmt.allocPrint(
                        allocator,
                        "Migration {s} ({s}) checksum mismatch: recorded {x}, source file has {x}",
                        .{ rec.version_id, src.path, &rec.source_sha256, &src.sha256 },
                    );
                }
            }
        }
    }

    for (request.sources, 0..) |source, source_idx| {
        const parsed_steps = try splitStatements(allocator, source.sql);
        const prior = findRecordedVersion(recorded, source.version_id);
        const checksum_conflict = if (prior) |rec| !std.mem.eql(u8, &rec.source_sha256, &source.sha256) else false;
        const foreign_claim = if (prior) |rec|
            ((rec.state == .claimed or rec.state == .applying) and rec.active_attempt_id != null and
                (request.attempt_id == null or !std.mem.eql(u8, &rec.active_attempt_id.?, &request.attempt_id.?)))
        else
            false;

        var step_reports = try allocator.alloc(M.StepReport, parsed_steps.len);
        var has_will_apply = false;
        var has_diverged = checksum_conflict;
        var has_failed = false;
        var has_uncertain = false;
        var has_claimed = false;

        if (foreign_claim and request.kind == .apply) {
            has_claimed = true;
            if (top_code == null) {
                overall_outcome = .claim_conflict;
                top_code = "migration.claim_conflict";
                top_message = try std.fmt.allocPrint(
                    allocator,
                    "Migration {s} is actively claimed by another runner attempt ({x})",
                    .{ source.version_id, &prior.?.active_attempt_id.? },
                );
                recovery_cmd = "transit migrate resume";
            }
        } else if (prior != null and (prior.?.state == .claimed or prior.?.state == .applying or prior.?.state == .uncertain)) {
            has_uncertain = true;
            if (top_code == null) {
                overall_outcome = .outcome_unknown;
                top_code = "migration.outcome_unknown";
                top_message = try std.fmt.allocPrint(
                    allocator,
                    "Migration {s} has an unresolved in-flight attempt; run 'transit migrate resume' to reconcile its durable tokens",
                    .{source.version_id},
                );
                recovery_cmd = "transit migrate resume";
            }
        }

        for (parsed_steps, 0..) |parsed, idx| {
            const token = DM.stepToken(
                table.connection.scope,
                table.connection.branch,
                context.namespace,
                source.version_id,
                source.sha256,
                parsed.step_index,
                parsed.statement_digest,
            );
            const prior_step: ?DM.StepReceipt = if (prior) |rec| (if (idx < rec.steps.len) rec.steps[idx] else null) else null;

            var report: M.StepReport = .{
                .step_index = parsed.step_index,
                .owner = parsed.owner,
                .effect = parsed.effect,
                .object_name = parsed.object_name,
                .sql = parsed.sql,
                .line = parsed.line,
                .column = parsed.column,
                .statement_digest = parsed.statement_digest,
                .step_token = if (prior_step) |ps| ps.step_token else token,
                .state = .will_apply,
                .operation_id = if (prior_step) |ps| ps.operation_id else null,
                .operation_kind = if (prior_step) |ps| ps.operation_kind else null,
                .computation = if (prior_step) |ps| ps.computation else null,
                .object_definition = if (prior_step) |ps| ps.object_definition else null,
                .commit_lsn = if (prior_step) |ps| ps.commit_lsn else null,
                .affected_rows = if (prior_step) |ps| ps.affected_rows else null,
                .expected_schema_sha256 = if (prior_step) |ps| ps.expected_schema_sha256 else null,
                .observed_schema_sha256 = if (prior_step) |ps| ps.observed_schema_sha256 else null,
                .diagnostic_code = if (prior_step) |ps| ps.diagnostic_code else null,
                .diagnostic_message = if (prior_step) |ps| ps.diagnostic_message else null,
            };

            if (checksum_conflict) {
                report.state = .already_diverged;
                report.diagnostic_code = "migration.checksum_mismatch";
                report.diagnostic_message = "Recorded migration checksum does not match current file";
                step_reports[idx] = report;
                continue;
            }

            if (prior_step) |ps| {
                if (ps.state == .failed) {
                    report.state = .failed;
                    has_failed = true;
                    if (top_code == null) {
                        overall_outcome = .step_failed;
                        top_code = ps.diagnostic_code orelse "migration.step_failed";
                        top_message = ps.diagnostic_message orelse "A previous migration step failed";
                        recovery_cmd = "transit migrate resume";
                    }
                    step_reports[idx] = report;
                    continue;
                }
                if (ps.state == .uncertain or ps.state == .applying or ps.state == .claimed) {
                    report.state = if (has_claimed) .claimed else .uncertain;
                    if (!has_claimed) has_uncertain = true;
                    if (top_code == null) {
                        overall_outcome = .outcome_unknown;
                        top_code = "migration.outcome_unknown";
                        top_message = try std.fmt.allocPrint(
                            allocator,
                            "Migration {s} step {d} has an unresolved outcome; run 'transit migrate resume' to reconcile its durable token",
                            .{ source.version_id, parsed.step_index },
                        );
                        recovery_cmd = "transit migrate resume";
                    }
                    step_reports[idx] = report;
                    continue;
                }
            }

            const step_already_applied = prior_step != null and isStepApplied(prior_step.?.state);

            schemas.current = .{ .version = source.version_id, .step = parsed.step_index };
            switch (parsed.owner) {
                .computation, .service => {
                    const failure: ?anyerror = blk: {
                        if (parsed.owner == .computation) {
                            g.ManagedOperations.requireProfile(context.session) catch |err| break :blk err;
                            computations.plan(parsed, &report, schemas.current, context.session.readOptions()) catch |err| break :blk err;
                        } else if (!step_already_applied) {
                            if (g.database.ManagedSql.inspect(allocator, parsed.sql, context.dialect) catch |err| break :blk err) |inspection| {
                                const insp_key = if (inspection.schema) |*s| try std.fmt.allocPrint(allocator, "{s}.{s}", .{ s.slice(), inspection.name.slice() }) else inspection.name.slice();
                                if (inspection.revision == null and computations.values.contains(insp_key)) break :blk null;
                            }
                            const prepared = context.session.prepare(parsed.sql) catch |err| break :blk err;
                            defer context.session.destroy(prepared);
                            if (prepared.migrationPolicy() == .unsupported) break :blk error.MigrationSessionControlUnsupported;
                        }
                        break :blk null;
                    };
                    if (failure) |err| {
                        report.state = .already_diverged;
                        report.diagnostic_code = "migration.statement_unsupported";
                        report.diagnostic_message = try std.fmt.allocPrint(allocator, "{s}:{d}:{d}: migration {s} step {d}: {s}", .{ source.path, parsed.line, parsed.column, source.version_id, parsed.step_index, @errorName(err) });
                        has_diverged = true;
                        if (top_code == null) {
                            overall_outcome = .drift_detected;
                            top_code = report.diagnostic_code;
                            top_message = report.diagnostic_message;
                        }
                    } else if (step_already_applied) {
                        report.state = .already_satisfied;
                    } else {
                        report.state = .will_apply;
                        has_will_apply = true;
                    }
                },
                .authorization_grant => {
                    if (!request.allow_grants) {
                        report.state = .blocked_by_policy;
                        report.diagnostic_code = "migration.grants_not_enabled";
                        report.diagnostic_message = "Authorization statements in migrations require --allow-grants";
                        has_diverged = true;
                        if (top_code == null) {
                            overall_outcome = .drift_detected;
                            top_code = report.diagnostic_code;
                            top_message = report.diagnostic_message;
                        }
                    } else if (step_already_applied) {
                        report.state = .already_satisfied;
                    } else {
                        report.state = .will_apply;
                        has_will_apply = true;
                    }
                },
                .schema_ddl => {
                    switch (parsed.effect) {
                        .create_table => {
                            const split = splitObjectName(parsed.object_name);
                            var fk_ctx = schemas.foreignContext(split.schema);
                            var compiled = try f.TableDdl.compileWithForeignKeys(allocator, parsed.sql, null, null, context.dialect, fk_ctx.resolver());
                            defer compiled.deinit();
                            const create = compiled.statement.create;

                            if (step_already_applied) {
                                const live_entry = try schemas.getLiveEntry(parsed.object_name);
                                const recorded_def: ?p.DataLifecycle.Definition = report.object_definition orelse if (live_entry) |le| le.definition else null;
                                const bind_obj = if (recorded_def) |d| d.object.object else 1;
                                var desired_schema = try (try create.bind(bind_obj)).clone(allocator);
                                if (recorded_def) |d| desired_schema.schema.revision = d.revision;
                                const expected_fp = try DM.logicalFingerprint(desired_schema.schema);
                                report.expected_schema_sha256 = expected_fp;
                                const stored_def = recorded_def orelse try schemas.syntheticDefinition(desired_schema.schema);
                                try schemas.putEntry(parsed.object_name, .{ .schema = desired_schema.schema, .definition = stored_def });
                                if (!hasLaterAppliedDdl(request.sources, recorded, source_idx, idx, context.schema, parsed.object_name)) {
                                    if (live_entry) |live| {
                                        report.observed_schema_sha256 = try DM.logicalFingerprint(live.schema);
                                        const recon = try DM.reconcileCreate(live.schema, create);
                                        switch (recon) {
                                            .satisfied => report.state = .already_satisfied,
                                            .drift => |detail| {
                                                report.state = .already_diverged;
                                                report.drift = .{
                                                    .aspect = @tagName(detail.aspect),
                                                    .column = if (detail.column) |col| try allocator.dupe(u8, col) else null,
                                                    .expected = if (detail.expected) |exp| try allocator.dupe(u8, exp) else null,
                                                    .actual = if (detail.actual) |act| try allocator.dupe(u8, act) else null,
                                                };
                                                report.diagnostic_code = "migration.schema_drift";
                                                report.diagnostic_message = try std.fmt.allocPrint(
                                                    allocator,
                                                    "Live table '{s}' drifted from migration {s} on {s}{s}{s}",
                                                    .{
                                                        parsed.object_name,
                                                        source.version_id,
                                                        @tagName(detail.aspect),
                                                        if (detail.column != null) " column " else "",
                                                        detail.column orelse "",
                                                    },
                                                );
                                                has_diverged = true;
                                                if (top_code == null) {
                                                    overall_outcome = .drift_detected;
                                                    top_code = report.diagnostic_code;
                                                    top_message = report.diagnostic_message;
                                                }
                                            },
                                        }
                                    } else {
                                        report.state = .already_diverged;
                                        report.diagnostic_code = "migration.missing_table";
                                        report.diagnostic_message = try std.fmt.allocPrint(
                                            allocator,
                                            "Table '{s}' created by applied migration {s} is missing from the live catalog",
                                            .{ parsed.object_name, source.version_id },
                                        );
                                        has_diverged = true;
                                        if (top_code == null) {
                                            overall_outcome = .drift_detected;
                                            top_code = report.diagnostic_code;
                                            top_message = report.diagnostic_message;
                                        }
                                    }
                                } else {
                                    report.observed_schema_sha256 = expected_fp;
                                    report.state = .already_satisfied;
                                }
                            } else if (try schemas.getEntry(parsed.object_name)) |existing| {
                                const desired_schema = try (try create.bind(existing.schema.object)).clone(allocator);
                                report.expected_schema_sha256 = try DM.logicalFingerprint(desired_schema.schema);
                                const observed_fp = try DM.logicalFingerprint(existing.schema);
                                report.observed_schema_sha256 = observed_fp;
                                const recon = try DM.reconcileCreate(existing.schema, create);
                                switch (recon) {
                                    .satisfied => {
                                        if (create.if_not_exists) {
                                            report.state = .already_satisfied;
                                            // A no-op keeps the original producer or live definition.
                                            // It cannot become the source of an unexecuted DDL receipt.
                                        } else {
                                            report.state = .already_diverged;
                                            report.diagnostic_code = "migration.table_already_exists";
                                            report.diagnostic_message = try std.fmt.allocPrint(
                                                allocator,
                                                "Table '{s}' already exists and CREATE TABLE does not specify IF NOT EXISTS",
                                                .{parsed.object_name},
                                            );
                                            has_diverged = true;
                                            if (top_code == null) {
                                                overall_outcome = .drift_detected;
                                                top_code = report.diagnostic_code;
                                                top_message = report.diagnostic_message;
                                            }
                                        }
                                    },
                                    .drift => |detail| {
                                        report.state = .already_diverged;
                                        report.drift = .{
                                            .aspect = @tagName(detail.aspect),
                                            .column = if (detail.column) |col| try allocator.dupe(u8, col) else null,
                                            .expected = if (detail.expected) |exp| try allocator.dupe(u8, exp) else null,
                                            .actual = if (detail.actual) |act| try allocator.dupe(u8, act) else null,
                                        };
                                        report.diagnostic_code = "migration.schema_drift";
                                        report.diagnostic_message = try std.fmt.allocPrint(
                                            allocator,
                                            "Existing table '{s}' diverges from migration {s} on {s}{s}{s}",
                                            .{
                                                parsed.object_name,
                                                source.version_id,
                                                @tagName(detail.aspect),
                                                if (detail.column != null) " column " else "",
                                                detail.column orelse "",
                                            },
                                        );
                                        has_diverged = true;
                                        if (top_code == null) {
                                            overall_outcome = .drift_detected;
                                            top_code = report.diagnostic_code;
                                            top_message = report.diagnostic_message;
                                        }
                                    },
                                }
                            } else {
                                const preview_schema = try (try create.bind(1)).clone(allocator);
                                const synth_def = try schemas.syntheticDefinition(preview_schema.schema);
                                const desired_schema = try (try create.bind(synth_def.object.object)).clone(allocator);
                                report.expected_schema_sha256 = try DM.logicalFingerprint(desired_schema.schema);
                                report.state = .will_apply;
                                has_will_apply = true;
                                try schemas.putEntry(parsed.object_name, .{ .schema = desired_schema.schema, .definition = synth_def });
                            }
                        },
                        .alter_table => {
                            const current = try schemas.getEntry(parsed.object_name);
                            if (current) |existing| {
                                const split = splitObjectName(parsed.object_name);
                                var fk_ctx = schemas.foreignContext(split.schema);
                                report.observed_schema_sha256 = try DM.logicalFingerprint(existing.schema);
                                var compiled = f.TableDdl.compileWithForeignKeys(allocator, parsed.sql, existing.schema, null, context.dialect, fk_ctx.resolver()) catch |err| {
                                    report.state = .already_diverged;
                                    report.diagnostic_code = "migration.alter_compile_failed";
                                    report.diagnostic_message = try std.fmt.allocPrint(
                                        allocator,
                                        "Cannot compile ALTER TABLE on '{s}' ({s})",
                                        .{ parsed.object_name, @errorName(err) },
                                    );
                                    has_diverged = true;
                                    if (top_code == null) {
                                        overall_outcome = .drift_detected;
                                        top_code = report.diagnostic_code;
                                        top_message = report.diagnostic_message;
                                    }
                                    step_reports[idx] = report;
                                    continue;
                                };
                                defer compiled.deinit();
                                var target_after_alter: []const u8 = parsed.object_name;
                                switch (compiled.statement.alter.action) {
                                    .columns => |change| {
                                        var cols_buf: [f.TableSchema.max_columns]f.TableSchema.Column = undefined;
                                        const transition = try f.TableEvolution.apply(existing.schema, change, &cols_buf);
                                        var next_owned = try transition.after.clone(allocator);
                                        const expected_fp = try DM.logicalFingerprint(next_owned.schema);
                                        report.expected_schema_sha256 = expected_fp;
                                        const next_def: p.DataLifecycle.Definition = if (step_already_applied and report.object_definition != null)
                                            report.object_definition.?
                                        else
                                            .{ .object = existing.definition.object, .revision = next_owned.schema.revision, .digest = expected_fp };
                                        next_owned.schema.revision = next_def.revision;
                                        try schemas.putEntry(parsed.object_name, .{ .schema = next_owned.schema, .definition = next_def });
                                    },
                                    .rename_table => |new_name| {
                                        report.expected_schema_sha256 = try DM.logicalFingerprint(existing.schema);
                                        target_after_alter = if (split.schema) |s| try std.fmt.allocPrint(allocator, "{s}.{s}", .{ s, new_name }) else new_name;
                                        try schemas.putEntry(parsed.object_name, null);
                                        try schemas.putEntry(target_after_alter, existing);
                                    },
                                }
                                if (step_already_applied) {
                                    report.state = .already_satisfied;
                                    if (!hasLaterAppliedDdl(request.sources, recorded, source_idx, idx, context.schema, target_after_alter)) {
                                        if (try schemas.getLive(target_after_alter)) |live| {
                                            const observed_fp = try DM.logicalFingerprint(live);
                                            report.observed_schema_sha256 = observed_fp;
                                            const desired = (try schemas.get(target_after_alter)).?;
                                            switch (try DM.reconcileSchemas(live, desired)) {
                                                .satisfied => {},
                                                .drift => |detail| {
                                                    report.state = .already_diverged;
                                                    report.drift = .{
                                                        .aspect = @tagName(detail.aspect),
                                                        .column = if (detail.column) |col| try allocator.dupe(u8, col) else null,
                                                        .expected = if (detail.expected) |exp| try allocator.dupe(u8, exp) else null,
                                                        .actual = if (detail.actual) |act| try allocator.dupe(u8, act) else null,
                                                    };
                                                    report.diagnostic_code = "migration.schema_drift";
                                                    report.diagnostic_message = try std.fmt.allocPrint(
                                                        allocator,
                                                        "Table '{s}' drifted from migration {s} on {s}",
                                                        .{ target_after_alter, source.version_id, @tagName(detail.aspect) },
                                                    );
                                                    has_diverged = true;
                                                    if (top_code == null) {
                                                        overall_outcome = .drift_detected;
                                                        top_code = report.diagnostic_code;
                                                        top_message = report.diagnostic_message;
                                                    }
                                                },
                                            }
                                        } else {
                                            report.state = .already_diverged;
                                            report.diagnostic_code = "migration.missing_table";
                                            report.diagnostic_message = try std.fmt.allocPrint(
                                                allocator,
                                                "Table '{s}' altered by applied migration {s} is missing from the live catalog",
                                                .{ target_after_alter, source.version_id },
                                            );
                                            has_diverged = true;
                                            if (top_code == null) {
                                                overall_outcome = .drift_detected;
                                                top_code = report.diagnostic_code;
                                                top_message = report.diagnostic_message;
                                            }
                                        }
                                    }
                                } else {
                                    report.state = .will_apply;
                                    has_will_apply = true;
                                }
                            } else {
                                report.state = .already_diverged;
                                report.diagnostic_code = "migration.missing_table";
                                report.diagnostic_message = try std.fmt.allocPrint(
                                    allocator,
                                    "Table '{s}' does not exist for ALTER TABLE in migration {s}",
                                    .{ parsed.object_name, source.version_id },
                                );
                                has_diverged = true;
                                if (top_code == null) {
                                    overall_outcome = .drift_detected;
                                    top_code = report.diagnostic_code;
                                    top_message = report.diagnostic_message;
                                }
                            }
                        },
                        .drop_table => {
                            const current = try schemas.get(parsed.object_name);
                            var compiled = try f.TableDdl.compileDialect(allocator, parsed.sql, current, null, context.dialect);
                            defer compiled.deinit();
                            if (step_already_applied) {
                                try schemas.putEntry(parsed.object_name, null);
                                report.state = .already_satisfied;
                            } else if (current == null) {
                                if (compiled.statement.drop.if_exists) {
                                    report.state = .already_satisfied;
                                } else {
                                    report.state = .already_diverged;
                                    report.diagnostic_code = "migration.missing_table";
                                    report.diagnostic_message = try std.fmt.allocPrint(
                                        allocator,
                                        "Table '{s}' does not exist and DROP TABLE does not specify IF EXISTS",
                                        .{parsed.object_name},
                                    );
                                    has_diverged = true;
                                    if (top_code == null) {
                                        overall_outcome = .drift_detected;
                                        top_code = report.diagnostic_code;
                                        top_message = report.diagnostic_message;
                                    }
                                }
                            } else {
                                report.observed_schema_sha256 = try DM.logicalFingerprint(current.?);
                                report.state = .will_apply;
                                has_will_apply = true;
                                try schemas.putEntry(parsed.object_name, null);
                            }
                        },
                        .create_schema, .alter_schema, .drop_schema => {
                            if (step_already_applied) {
                                report.state = .already_satisfied;
                            } else {
                                report.state = .will_apply;
                                has_will_apply = true;
                            }
                        },
                        else => unreachable,
                    }
                },
                .data_transform => {
                    const current = try schemas.get(parsed.object_name);
                    if (current) |existing| {
                        const split = splitObjectName(parsed.object_name);
                        report.observed_schema_sha256 = try DM.logicalFingerprint(existing);
                        report.expected_schema_sha256 = report.observed_schema_sha256;
                        var compiled = f.TableDml.compile(allocator, parsed.sql, split.name, existing, null) catch |err| {
                            report.state = .already_diverged;
                            report.diagnostic_code = "migration.dml_compile_failed";
                            report.diagnostic_message = try std.fmt.allocPrint(
                                allocator,
                                "Cannot compile data transform step on '{s}' ({s})",
                                .{ parsed.object_name, @errorName(err) },
                            );
                            has_diverged = true;
                            if (top_code == null) {
                                overall_outcome = .drift_detected;
                                top_code = report.diagnostic_code;
                                top_message = report.diagnostic_message;
                            }
                            step_reports[idx] = report;
                            continue;
                        };
                        defer compiled.deinit();
                        if (step_already_applied) {
                            report.state = .already_satisfied;
                        } else {
                            report.state = .will_apply;
                            has_will_apply = true;
                        }
                    } else {
                        report.state = .already_diverged;
                        report.diagnostic_code = "migration.missing_table";
                        report.diagnostic_message = try std.fmt.allocPrint(
                            allocator,
                            "Table '{s}' does not exist for data transform step in migration {s}",
                            .{ parsed.object_name, source.version_id },
                        );
                        has_diverged = true;
                        if (top_code == null) {
                            overall_outcome = .drift_detected;
                            top_code = report.diagnostic_code;
                            top_message = report.diagnostic_message;
                        }
                    }
                },
                .verification => {
                    planQuery(allocator, &schemas, context, parsed.sql) catch |err| {
                        report.state = .already_diverged;
                        report.diagnostic_code = "migration.verify_compile_failed";
                        report.diagnostic_message = try std.fmt.allocPrint(allocator, "{s}:{d}:{d}: migration {s} step {d}: {s}", .{ source.path, parsed.line, parsed.column, source.version_id, parsed.step_index, @errorName(err) });
                        has_diverged = true;
                        if (top_code == null) {
                            overall_outcome = .drift_detected;
                            top_code = report.diagnostic_code;
                            top_message = report.diagnostic_message;
                        }
                        step_reports[idx] = report;
                        continue;
                    };
                    report.state = if (step_already_applied) .already_satisfied else .will_apply;
                    if (!step_already_applied) has_will_apply = true;
                },
            }
            if (report.owner == .schema_ddl and report.state == .already_satisfied and report.object_definition == null and (report.effect == .create_table or report.effect == .alter_table)) {
                if (try lookupLiveTable(allocator, table, context.schema, context.namespace, report.object_name)) |live| {
                    report.object_definition = live.definition;
                }
            }
            step_reports[idx] = report;
        }

        const version_state: M.VersionState = if (has_diverged)
            .already_diverged
        else if (has_claimed)
            .claimed
        else if (has_uncertain)
            .uncertain
        else if (has_failed)
            .failed
        else if (has_will_apply)
            .will_apply
        else if (prior != null and prior.?.state == .verified)
            .verified
        else
            .already_satisfied;

        const ver_digest = try computeVersionDigest(allocator, source.version_id, source.sha256, step_reports);
        try version_reports.append(allocator, .{
            .version_id = source.version_id,
            .name = source.name,
            .path = source.path,
            .source_sha256 = source.sha256,
            .plan_digest = ver_digest,
            .state = version_state,
            .active_attempt_id = if (prior) |rec| rec.active_attempt_id else null,
            .claimed_at_lsn = if (prior) |rec| (if (rec.claimed_at_lsn != 0) rec.claimed_at_lsn else null) else null,
            .applied_at_lsn = if (prior) |rec| rec.applied_at_lsn else null,
            .verified_at_lsn = if (prior) |rec| rec.verified_at_lsn else null,
            .steps = step_reports,
        });
    }

    for (version_reports.items, 0..) |*version, vi| {
        for (@constCast(version.steps), 0..) |*step, si| {
            if (step.owner != .computation or !isStepApplied(step.state)) continue;
            var superseded = false;
            for (version_reports.items[vi..], 0..) |later_version, offset| {
                for (later_version.steps[if (offset == 0) si + 1 else 0..]) |later| {
                    if (later.owner == .computation and isStepApplied(later.state) and std.mem.eql(u8, later.object_name, step.object_name)) superseded = true;
                }
            }
            if (!superseded) g.MigrationDataflow.verify(table.*, context.namespace, step.*) catch |err| {
                step.state = .already_diverged;
                version.state = .already_diverged;
                if (top_code == null) {
                    overall_outcome = .drift_detected;
                    top_code = "migration.dataflow_drift";
                    top_message = try std.fmt.allocPrint(allocator, "Dataflow '{s}' drifted: {s}", .{ step.object_name, @errorName(err) });
                }
            };
        }
    }
    const plan_digest = computePlanDigest(target, version_reports.items);
    return .{
        .definition = p.Growth.current_definition,
        .action = request.kind,
        .outcome = overall_outcome,
        .target = target,
        .plan_digest = plan_digest,
        .versions = try version_reports.toOwnedSlice(allocator),
        .diagnostic_code = top_code,
        .diagnostic_message = top_message,
        .recovery_command = recovery_cmd,
    };
}

fn toLedgerStep(step: M.StepReport) DM.StepReceipt {
    return .{
        .step_index = step.step_index,
        .owner = @fromBackingInt(@intCast(@backingInt(step.owner))),
        .effect = @fromBackingInt(@intCast(@backingInt(step.effect))),
        .object_name = step.object_name,
        .statement_digest = step.statement_digest,
        .step_token = step.step_token,
        .state = @fromBackingInt(@intCast(@backingInt(step.state))),
        .operation_id = step.operation_id,
        .operation_kind = step.operation_kind,
        .computation = step.computation,
        .object_definition = step.object_definition,
        .commit_lsn = step.commit_lsn,
        .affected_rows = step.affected_rows,
        .expected_schema_sha256 = step.expected_schema_sha256,
        .observed_schema_sha256 = step.observed_schema_sha256,
        .diagnostic_code = step.diagnostic_code,
        .diagnostic_message = step.diagnostic_message,
    };
}

fn toLedgerVersion(namespace: u64, principal: u64, role: ?u64, report: M.VersionReport) !DM.VersionEntry {
    return .{
        .definition = DM.definition,
        .namespace = namespace,
        .version_id = report.version_id,
        .name = report.name,
        .source_sha256 = report.source_sha256,
        .plan_digest = report.plan_digest,
        .state = @fromBackingInt(@intCast(@backingInt(report.state))),
        .active_attempt_id = report.active_attempt_id,
        .claimed_by_principal = principal,
        .claimed_by_role = role,
        .claimed_at_lsn = report.claimed_at_lsn orelse 0,
        .applied_at_lsn = report.applied_at_lsn,
        .verified_at_lsn = report.verified_at_lsn,
        .steps = &.{},
    };
}

fn saveReportVersion(
    allocator: std.mem.Allocator,
    table: *c.DirectTableClient,
    context: Context,
    report: *M.VersionReport,
    expected_revision: ?p.DataLifecycle.Position,
) !c.DirectClientToken.Progress {
    var ledger_steps = try allocator.alloc(DM.StepReceipt, report.steps.len);
    for (report.steps, 0..) |step, i| ledger_steps[i] = toLedgerStep(step);
    var entry = try toLedgerVersion(context.namespace, table.connection.principal, table.connection.role, report.*);
    entry.steps = ledger_steps;
    const progress = try DM.saveVersion(allocator, table.*, context.account_id, entry, expected_revision);
    if (report.claimed_at_lsn == null) report.claimed_at_lsn = progress.revision.next_lsn;
    return progress;
}

fn planQuery(allocator: std.mem.Allocator, schemas: *WorkingSchemas, context: Context, text: []const u8) !void {
    planWorkingQuery(allocator, schemas, context, text) catch |err| {
        // SELECT can belong to settings, probes or configured source owners.
        // Never let a live native schema hide an error in the staged schemas.
        const prepared = context.session.prepare(text) catch return err;
        defer context.session.destroy(prepared);
        if (prepared.migrationPolicy() == .unsupported) return error.MigrationSessionControlUnsupported;
        if (prepared.* == .native or prepared.migrationPolicy() != .read) return err;
    };
}

fn planWorkingQuery(allocator: std.mem.Allocator, schemas: *WorkingSchemas, context: Context, text: []const u8) !void {
    const selected = try g.database.HistoricalSql.select(text, context.dialect);
    if (selected.snapshot != null) {
        const prepared = try context.session.prepare(text);
        defer context.session.destroy(prepared);
        if (prepared.migrationPolicy() != .read) return error.ExpectedGatewayRead;
        return;
    }
    if (try f.RelationalSql.requiredDialect(text, context.dialect)) {
        var syntax = try f.RelationalSql.parseDialect(allocator, text, null, context.dialect);
        defer syntax.deinit();
        var sources: [f.Relational.max_sources]f.Relational.Source = undefined;
        const connection = context.session.table.connection;
        for (syntax.targets, 0..) |target, index| sources[index] = .{
            .alias = target.alias,
            .realm = connection.scope.realm,
            .resource = connection.scope.resource,
            .catalog = connection.scope.catalog,
            .owner = connection.audience,
            .schema = try schemas.getParts(target.schema, target.name) orelse return error.TableNotFound,
        };
        _ = try syntax.bind(sources[0..syntax.targets.len], .interactive, context.session.readOptions().budgets, null);
    } else {
        var ref = try f.TableSelect.targetReference(allocator, text);
        defer ref.deinit(allocator);
        const schema = try schemas.getParts(ref.qualifier, ref.name) orelse return error.TableNotFound;
        var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
        var compiled = try f.TableSelect.compile(allocator, text, ref.name, try schema.rowType(&fields), @splat(1), null);
        defer compiled.deinit();
    }
}

fn executeStepStatement(
    allocator: std.mem.Allocator,
    runtime: *g.DatabaseRuntime,
    observer: *g.Client,
    table: *c.DirectTableClient,
    context: Context,
    step: *M.StepReport,
    deadline: g.DatabaseRuntime.Deadline,
) !void {
    if (step.owner == .authorization_grant) {
        var location: f.Sql.Location = .{};
        const plan = try c.DirectAuthorizationSql.compile(table.*, context.namespace, step.sql, .{}, &location);
        if (plan.action != .authorization) return error.UnsupportedMigrationStatement;
        const authority: c.client.AuthorizationClient = .{
            .transport = table.authority,
            .realm = table.connection.scope.realm,
            .principal = table.connection.principal,
            .role = table.connection.role,
            .key = table.key,
        };
        var command: p.Authorization.Command = .{
            .begin = .{
                .role = plan.role,
                .expected_revision = plan.expected_revision,
                .action = plan.action.authorization,
            },
        };
        var change: ?u64 = null;
        for (0..256) |_| {
            try deadline.check(observer.transport.http.io);
            const observation = try authority.read(.identity);
            const response = try table.authority.submit(try p.Growth.sign(.{
                .realm = table.connection.scope.realm,
                .principal = plan.principal,
                .sequence = observation.principal_sequence + 1,
                .command = .{ .authorization = command },
            }, table.key));
            if (change == null) change = response.position;
            const outcome = (try authority.read(.{ .change = change.? })).body.authorization.body.change;
            command = switch (outcome.status) {
                .preparing => .{ .advance = change.? },
                .ready => .{ .publish = change.? },
                .published => {
                    step.operation_id = change.?;
                    step.commit_lsn = outcome.revision;
                    step.state = .applied;
                    return;
                },
                .abandoned => return error.GatewayMutationRejected,
            };
        }
        return error.AuthorizationStepBudget;
    }

    const host = context.session;
    var reference = g.StatementOperations.lookup(host, step.step_token, step.statement_digest) catch |err| {
        step.state = .uncertain;
        return err;
    };
    if (reference == null) {
        const prepared = try host.prepare(step.sql);
        defer host.destroy(prepared);
        switch (prepared.migrationPolicy()) {
            .unsupported => return error.MigrationSessionControlUnsupported,
            .read => {
                try consumeRead(host, prepared);
                step.state = .applied;
                return;
            },
            .operation => {},
        }
        const guard = if (step.computation) |value| try g.MigrationDataflow.guard(allocator, table.*, context.account_id, context.namespace, value) else null;
        var acceptance_possible = false;
        const admitted = g.StatementOperations.admitReviewed(host, prepared, &.{}, step.step_token, step.statement_digest, &acceptance_possible, guard) catch |err| {
            if (acceptance_possible) {
                step.state = .uncertain;
                step.diagnostic_code = "migration.outcome_unknown";
                step.diagnostic_message = "Statement admission may have succeeded; resume its original migration token";
                return error.MigrationOutcomeUnknown;
            }
            return err;
        };
        reference = .{ .id = admitted.identity.id, .kind = switch (admitted.identity.kind) {
            inline else => |kind| @field(g.SessionOperations.Kind, @tagName(kind)),
        }, .nonce = step.step_token };
    }
    const ref = reference.?;
    step.operation_id = ref.id;
    step.operation_kind = switch (ref.kind) {
        .connector, .catalog_view => return error.MigrationSessionControlUnsupported,
        inline else => |kind| @field(p.Migration.OperationKind, @tagName(kind)),
    };
    // Every error after accepted identity discovery preserves uncertainty. A
    // missing observation cannot settle an operation as rejected.
    errdefer step.state = .uncertain;
    while (true) {
        try deadline.check(runtime.io);
        const current = try g.StatementOperations.resumeOperation(host, ref);
        if (current.phase == .terminal) {
            if (current.outcome == .applied or current.outcome == .unchanged) {
                try consumeOperationResult(host, ref, current);
                try recordEvidence(allocator, context, step, ref);
                step.affected_rows = if (ref.kind == .dataflow) null else current.changed;
                step.state = .applied;
                return;
            }
            step.state = .failed;
            step.diagnostic_code = "migration.step_failed";
            step.diagnostic_message = "The original SQL owner rejected or cancelled this statement";
            // Return normally: the caller persists the authoritative terminal
            // failure without allowing errdefer to turn it into uncertainty.
            return;
        }
        runtime.io.sleep(.fromMilliseconds(5), .awake) catch {};
    }
}

fn consumeRead(host: *g.Session, prepared: *g.Session.Prepared) !void {
    const read = try host.openRead(prepared, &.{});
    defer host.closeRead(read);
    var rows: u64 = 0;
    while (true) {
        const batch = try read.nextBatch(api.max_rows);
        rows = try std.math.add(u64, rows, batch.len);
        if (batch.complete) break;
    }
    _ = try read.completion(rows);
    try read.validateDisclosure();
}

fn consumeOperationResult(host: *g.Session, reference: g.SessionOperations.Reference, result: api.Operation) !void {
    if (result.result_kind != .rows) return;
    const prepared = try host.allocator.create(g.Session.Prepared);
    prepared.* = g.StatementOperations.prepareResult(host, reference) catch |err| {
        host.allocator.destroy(prepared);
        return err;
    };
    // After construction destroy owns both the allocation and owner resources.
    defer host.destroy(prepared);
    try consumeRead(host, prepared);
}

fn recordEvidence(allocator: std.mem.Allocator, context: Context, step: anytype, reference: g.SessionOperations.Reference) !void {
    const host = context.session;
    step.operation_kind = switch (reference.kind) {
        .connector, .catalog_view => return error.MigrationSessionControlUnsupported,
        inline else => |kind| @field(p.Migration.OperationKind, @tagName(kind)),
    };
    if (reference.kind == .dataflow) {
        step.object_definition = try g.ManagedOperations.definition(host, reference.id);
        step.commit_lsn = null;
        return;
    }
    if (reference.kind != .table) return;
    var reader = try host.observer.source();
    const original = try reader.operation(reference.id);
    const intent = original.receipt.binding.intent;
    if (intent != .table and intent != .name_assertion) return;
    const response = try intent.operation(host.table, .inspect, 1);
    defer response.deinit();
    _ = try g.Terminal.fromReference(intent, response.value.result) orelse return error.MissingGatewayTerminal;
    if (response.value.result == .ddl and response.value.result.ddl == .committed) {
        step.object_definition = response.value.result.ddl.committed.resulting.interpretation;
        step.commit_lsn = response.value.result.ddl.committed.outcome.position.next_lsn;
    } else if (intent == .name_assertion) {
        step.object_definition = intent.name_assertion.expected;
    }
    _ = allocator;
}

fn verifyVersionSteps(
    allocator: std.mem.Allocator,
    table: *c.DirectTableClient,
    context: Context,
    version: *M.VersionReport,
    later_versions: []const M.VersionReport,
) !bool {
    // Only verify the final schema state of each table modified in this version
    // unless a later applied version in the inspected slice also modifies that table.
    const steps_mut = @constCast(version.steps);
    for (steps_mut, 0..) |*step, idx| {
        if (step.owner == .computation) {
            var superseded = false;
            for (version.steps[idx + 1 ..]) |later| if (later.owner == .computation and std.mem.eql(u8, later.object_name, step.object_name) and isStepApplied(later.state)) {
                superseded = true;
            };
            for (later_versions) |later_version| for (later_version.steps) |later| {
                if (later.owner == .computation and std.mem.eql(u8, later.object_name, step.object_name) and isStepApplied(later.state)) superseded = true;
            };
            if (!superseded) g.MigrationDataflow.verify(table.*, context.namespace, step.*) catch |err| {
                step.state = .already_diverged;
                version.state = .already_diverged;
                step.diagnostic_code = "migration.dataflow_drift";
                step.diagnostic_message = try std.fmt.allocPrint(allocator, "Dataflow '{s}' no longer matches its recorded definition/control: {s}", .{ step.object_name, @errorName(err) });
                return false;
            };
            step.state = .verified;
            continue;
        }
        if (step.owner == .schema_ddl and (step.effect == .create_table or step.effect == .alter_table or step.effect == .drop_table)) {
            var modified_later = false;
            for (version.steps[idx + 1 ..]) |later| {
                if (later.owner == .schema_ddl and sameTableObject(context.schema, later.object_name, step.object_name)) {
                    modified_later = true;
                    break;
                }
            }
            if (!modified_later) {
                outer: for (later_versions) |later_ver| {
                    for (later_ver.steps) |later_step| {
                        if (later_step.owner == .schema_ddl and
                            (later_step.state == .applied or later_step.state == .verified or later_step.state == .already_satisfied) and
                            sameTableObject(context.schema, later_step.object_name, step.object_name))
                        {
                            modified_later = true;
                            break :outer;
                        }
                    }
                }
            }
            if (modified_later) {
                step.state = .verified;
                continue;
            }
            const live_entry = try lookupLiveTable(allocator, table, context.schema, context.namespace, step.object_name);
            if (step.effect == .drop_table) {
                if (live_entry != null) {
                    step.state = .already_diverged;
                    step.diagnostic_code = "migration.verify_failed";
                    step.diagnostic_message = try std.fmt.allocPrint(allocator, "Table '{s}' still exists after DROP TABLE", .{step.object_name});
                    version.state = .already_diverged;
                    return false;
                }
                step.state = .verified;
                continue;
            }
            if (live_entry) |live| {
                const observed_fp = try DM.logicalFingerprint(live.schema);
                step.observed_schema_sha256 = observed_fp;
                if (step.expected_schema_sha256) |expected_fp| {
                    if (!std.mem.eql(u8, &expected_fp, &observed_fp)) {
                        step.state = .already_diverged;
                        step.diagnostic_code = "migration.schema_drift";
                        step.diagnostic_message = try std.fmt.allocPrint(allocator, "Postcondition schema fingerprint mismatch on table '{s}'", .{step.object_name});
                        version.state = .already_diverged;
                        return false;
                    }
                }
                step.state = .verified;
            } else {
                step.state = .already_diverged;
                step.diagnostic_code = "migration.verify_failed";
                step.diagnostic_message = try std.fmt.allocPrint(allocator, "Table '{s}' missing after migration step", .{step.object_name});
                version.state = .already_diverged;
                return false;
            }
        } else {
            step.state = .verified;
        }
    }
    return true;
}

fn applyMigrations(
    allocator: std.mem.Allocator,
    runtime: *g.DatabaseRuntime,
    observer: *g.Client,
    table: *c.DirectTableClient,
    context: Context,
    target: M.ObservedTarget,
    request: M.Request,
    deadline: g.DatabaseRuntime.Deadline,
) !M.Report {
    var plan = try buildPlanReport(allocator, table, context, target, request);
    plan.action = .apply;

    if (plan.outcome != .planned and plan.outcome != .inspected) {
        return plan;
    }

    if (request.expected_plan_digest) |expected_digest| {
        if (!std.mem.eql(u8, &expected_digest, &plan.plan_digest)) {
            plan.outcome = .drift_detected;
            plan.diagnostic_code = "migration.plan_digest_mismatch";
            plan.diagnostic_message = "Live catalog or source files changed since the migration plan was generated; re-run 'transit migrate plan'";
            return plan;
        }
    }

    var attempt_id: [16]u8 = undefined;
    if (request.attempt_id) |supplied| {
        attempt_id = supplied;
    } else {
        try runtime.io.randomSecure(&attempt_id);
    }
    plan.attempt_id = attempt_id;

    var any_applied = false;
    const versions_mut = @constCast(plan.versions);

    for (versions_mut) |*version| {
        const existing = try DM.readVersion(allocator, table.*, context.account_id, context.namespace, version.version_id);
        var expected_rev: ?p.DataLifecycle.Position = if (existing) |ex| ex.progress.revision else null;

        if (existing) |ex| {
            if (!std.mem.eql(u8, &ex.entry.source_sha256, &version.source_sha256)) {
                plan.outcome = .checksum_mismatch;
                plan.diagnostic_code = "migration.checksum_mismatch";
                plan.diagnostic_message = try std.fmt.allocPrint(allocator, "Migration {s} checksum mismatch against durable ledger", .{version.version_id});
                return plan;
            }
            if ((ex.entry.state == .claimed or ex.entry.state == .applying) and ex.entry.active_attempt_id != null and !std.mem.eql(u8, &ex.entry.active_attempt_id.?, &attempt_id)) {
                version.state = .claimed;
                version.active_attempt_id = ex.entry.active_attempt_id;
                plan.outcome = .claim_conflict;
                plan.diagnostic_code = "migration.claim_conflict";
                plan.diagnostic_message = try std.fmt.allocPrint(allocator, "Migration {s} is actively claimed by another runner attempt ({x})", .{ version.version_id, &ex.entry.active_attempt_id.? });
                plan.recovery_command = "transit migrate status";
                return plan;
            }
            if (ex.entry.state == .uncertain) {
                version.state = .uncertain;
                plan.outcome = .outcome_unknown;
                plan.diagnostic_code = "migration.outcome_unknown";
                plan.diagnostic_message = try std.fmt.allocPrint(allocator, "Migration {s} has an uncertain outcome; run 'transit migrate resume' before applying further migrations", .{version.version_id});
                plan.recovery_command = "transit migrate resume";
                return plan;
            }
            if (ex.entry.state == .failed) {
                version.state = .failed;
                plan.outcome = .step_failed;
                plan.diagnostic_code = "migration.previous_attempt_failed";
                plan.diagnostic_message = try std.fmt.allocPrint(allocator, "Migration {s} failed in a previous attempt; inspect with 'transit migrate status' or 'transit migrate resume'", .{version.version_id});
                plan.recovery_command = "transit migrate resume";
                return plan;
            }
            if (ex.entry.state == .verified) {
                version.state = .verified;
                continue;
            }
        }

        if (version.state == .already_satisfied) {
            if (existing == null or existing.?.entry.state != .verified) {
                if (try verifyVersionSteps(allocator, table, context, version, &.{})) {
                    version.state = .verified;
                    version.active_attempt_id = null;
                    const saved = saveReportVersion(allocator, table, context, version, expected_rev) catch |err| {
                        if (err == error.MigrationClaimConflict) {
                            plan.outcome = .claim_conflict;
                            plan.diagnostic_code = "migration.claim_conflict";
                            plan.diagnostic_message = "Concurrent migration runner claimed this version";
                            return plan;
                        }
                        return err;
                    };
                    version.verified_at_lsn = saved.revision.next_lsn;
                    _ = try saveReportVersion(allocator, table, context, version, saved.revision);
                } else {
                    plan.outcome = .drift_detected;
                    plan.diagnostic_code = "migration.schema_drift";
                    plan.diagnostic_message = "Postcondition verification detected schema drift";
                    return plan;
                }
            }
            continue;
        }

        // Claim the version before executing its steps.
        version.state = .claimed;
        version.active_attempt_id = attempt_id;
        var progress = saveReportVersion(allocator, table, context, version, expected_rev) catch |err| {
            if (err == error.MigrationClaimConflict) {
                plan.outcome = .claim_conflict;
                plan.diagnostic_code = "migration.claim_conflict";
                plan.diagnostic_message = try std.fmt.allocPrint(allocator, "Concurrent migration runner claimed version {s}", .{version.version_id});
                return plan;
            }
            return err;
        };
        expected_rev = progress.revision;

        version.state = .applying;
        const steps_mut = @constCast(version.steps);
        for (steps_mut) |*step| {
            if (step.state == .already_satisfied or step.state == .applied or step.state == .verified) continue;
            step.state = .applying;
            progress = try saveReportVersion(allocator, table, context, version, expected_rev);
            expected_rev = progress.revision;

            executeStepStatement(allocator, runtime, observer, table, context, step, deadline) catch |err| {
                if (err == error.MigrationOutcomeUnknown or step.state == .uncertain) {
                    if (step.diagnostic_message == null) step.diagnostic_message = try std.fmt.allocPrint(allocator, "Cannot observe the original migration statement: {s}; resume its original token", .{@errorName(err)});
                    version.state = .uncertain;
                    _ = saveReportVersion(allocator, table, context, version, expected_rev) catch {};
                    plan.outcome = .outcome_unknown;
                    plan.diagnostic_code = step.diagnostic_code orelse "migration.outcome_unknown";
                    plan.diagnostic_message = step.diagnostic_message orelse "Migration step outcome is uncertain";
                    plan.recovery_command = "transit migrate resume";
                    return plan;
                }
                step.state = .failed;
                version.state = .failed;
                version.active_attempt_id = null;
                _ = saveReportVersion(allocator, table, context, version, expected_rev) catch {};
                plan.outcome = .step_failed;
                plan.diagnostic_code = step.diagnostic_code orelse @errorName(err);
                plan.diagnostic_message = step.diagnostic_message orelse "Migration step failed";
                return plan;
            };

            if (step.state == .failed) {
                version.state = .failed;
                version.active_attempt_id = null;
                _ = try saveReportVersion(allocator, table, context, version, expected_rev);
                plan.outcome = .step_failed;
                plan.diagnostic_code = step.diagnostic_code;
                plan.diagnostic_message = step.diagnostic_message;
                return plan;
            }
            any_applied = true;
            progress = try saveReportVersion(allocator, table, context, version, expected_rev);
            expected_rev = progress.revision;
        }

        version.state = .applied;
        version.applied_at_lsn = expected_rev.?.next_lsn;
        if (!try verifyVersionSteps(allocator, table, context, version, &.{})) {
            version.active_attempt_id = null;
            _ = saveReportVersion(allocator, table, context, version, expected_rev) catch {};
            plan.outcome = .drift_detected;
            plan.diagnostic_code = "migration.verify_failed";
            plan.diagnostic_message = "Post-apply catalog verification failed";
            return plan;
        }
        version.state = .verified;
        version.active_attempt_id = null;
        version.verified_at_lsn = expected_rev.?.next_lsn;
        progress = try saveReportVersion(allocator, table, context, version, expected_rev);
        version.verified_at_lsn = progress.revision.next_lsn;
    }

    plan.outcome = if (any_applied) .applied else .already_satisfied;
    return plan;
}

fn statusReport(
    allocator: std.mem.Allocator,
    runtime: *g.DatabaseRuntime,
    observer: *g.Client,
    table: *c.DirectTableClient,
    context: Context,
    target: M.ObservedTarget,
    request: M.Request,
) !M.Report {
    _ = runtime;
    _ = observer;
    if (request.sources.len != 0) {
        var report = try buildPlanReport(allocator, table, context, target, request);
        report.action = .status;
        return report;
    }
    const recorded = try DM.listVersions(allocator, table.*, context.account_id, context.namespace);
    var versions = try allocator.alloc(M.VersionReport, recorded.len);
    var outcome: M.OutcomeKind = .inspected;
    var code: ?[]const u8 = null;
    var message: ?[]const u8 = null;
    var recovery: ?[]const u8 = null;

    for (recorded, 0..) |rec, i| {
        var steps = try allocator.alloc(M.StepReport, rec.steps.len);
        for (rec.steps, 0..) |step, j| {
            steps[j] = .{
                .step_index = step.step_index,
                .owner = @fromBackingInt(@intCast(@backingInt(step.owner))),
                .effect = @fromBackingInt(@intCast(@backingInt(step.effect))),
                .object_name = step.object_name,
                .sql = "",
                .line = 1,
                .column = 1,
                .statement_digest = step.statement_digest,
                .step_token = step.step_token,
                .state = @fromBackingInt(@intCast(@backingInt(step.state))),
                .operation_id = step.operation_id,
                .operation_kind = step.operation_kind,
                .computation = step.computation,
                .object_definition = step.object_definition,
                .commit_lsn = step.commit_lsn,
                .affected_rows = step.affected_rows,
                .expected_schema_sha256 = step.expected_schema_sha256,
                .observed_schema_sha256 = step.observed_schema_sha256,
                .diagnostic_code = step.diagnostic_code,
                .diagnostic_message = step.diagnostic_message,
            };
        }
        const vstate: M.VersionState = @fromBackingInt(@intCast(@backingInt(rec.state)));
        if (vstate == .uncertain or vstate == .claimed or vstate == .applying) {
            outcome = .outcome_unknown;
            code = "migration.outcome_unknown";
            message = "One or more migration versions have unresolved in-flight steps";
            recovery = "transit migrate resume";
        } else if (vstate == .failed and outcome == .inspected) {
            outcome = .step_failed;
            code = "migration.step_failed";
            message = "A recorded migration version is in failed state";
            recovery = "transit migrate resume";
        }
        versions[i] = .{
            .version_id = rec.version_id,
            .name = rec.name,
            .path = rec.version_id,
            .source_sha256 = rec.source_sha256,
            .plan_digest = rec.plan_digest,
            .state = vstate,
            .active_attempt_id = rec.active_attempt_id,
            .claimed_at_lsn = if (rec.claimed_at_lsn != 0) rec.claimed_at_lsn else null,
            .applied_at_lsn = rec.applied_at_lsn,
            .verified_at_lsn = rec.verified_at_lsn,
            .steps = steps,
        };
    }

    return .{
        .definition = p.Growth.current_definition,
        .action = .status,
        .outcome = outcome,
        .target = target,
        .plan_digest = computePlanDigest(target, versions),
        .versions = versions,
        .diagnostic_code = code,
        .diagnostic_message = message,
        .recovery_command = recovery,
    };
}

fn resumeExecution(
    allocator: std.mem.Allocator,
    runtime: *g.DatabaseRuntime,
    observer: *g.Client,
    table: *c.DirectTableClient,
    context: Context,
    target: M.ObservedTarget,
    request: M.Request,
    deadline: g.DatabaseRuntime.Deadline,
) !M.Report {
    var any_reconciled = false;
    const dir = try DM.readDirectory(allocator, table.*, context.account_id, context.namespace);
    for (dir.directory.versions) |version_id| {
        const inspected = (try DM.readVersion(allocator, table.*, context.account_id, context.namespace, version_id)) orelse continue;
        var entry = inspected.entry;
        var expected_rev = inspected.progress.revision;
        if (request.attempt_id) |req_attempt| {
            if (entry.active_attempt_id != null and !std.mem.eql(u8, &entry.active_attempt_id.?, &req_attempt)) continue;
        }
        if (entry.state != .claimed and entry.state != .applying and entry.state != .uncertain and entry.state != .failed) continue;
        any_reconciled = true;

        const steps_mut = try allocator.dupe(DM.StepReceipt, entry.steps);
        var all_settled = true;
        var any_failed = false;

        for (steps_mut) |*step| {
            if (step.state == .applied or step.state == .verified or step.state == .already_satisfied) continue;
            // Reconcile the deterministic step token in DirectCatalog.
            if (try g.StatementOperations.lookup(context.session, step.step_token, step.statement_digest)) |op_record| {
                const op_id = op_record.id;
                step.operation_id = op_id;
                const status = try g.StatementOperations.resumeOperation(context.session, op_record);
                if (status.phase == .terminal) {
                    step.affected_rows = if (op_record.kind == .dataflow) null else status.changed;
                    if (status.outcome == .applied or status.outcome == .unchanged) {
                        try consumeOperationResult(context.session, op_record, status);
                        try recordEvidence(allocator, context, step, op_record);
                        step.state = .applied;
                        step.diagnostic_code = null;
                        step.diagnostic_message = null;
                    } else if (request.sources.len != 0) {
                        // Previous token reached terminal rejection; derive a retry token bound to the current ledger revision.
                        var retry_hash = std.crypto.hash.sha2.Sha256.init(.{});
                        retry_hash.update("transit.migration.step.retry.v1\x00");
                        retry_hash.update(&step.step_token);
                        var rev_bytes: [8]u8 = undefined;
                        std.mem.writeInt(u64, &rev_bytes, expected_rev.next_lsn, .little);
                        retry_hash.update(&rev_bytes);
                        const retry_digest = retry_hash.finalResult();
                        step.step_token = retry_digest[0..16].*;
                        step.state = .pending;
                        step.operation_id = null;
                        step.operation_kind = null;
                        step.object_definition = null;
                        step.commit_lsn = null;
                        step.affected_rows = null;
                        step.diagnostic_code = null;
                        step.diagnostic_message = null;
                        all_settled = false;
                    } else {
                        step.state = .failed;
                        any_failed = true;
                    }
                } else {
                    step.state = .uncertain;
                    all_settled = false;
                }
            } else if (step.state == .applying or step.state == .uncertain or step.state == .claimed or (step.state == .failed and request.sources.len != 0)) {
                // Token was never bound before interruption; reset to pending so apply can run it cleanly.
                step.state = .pending;
                step.diagnostic_code = null;
                step.diagnostic_message = null;
                all_settled = false;
            } else {
                all_settled = false;
            }
        }

        entry.steps = steps_mut;
        if (any_failed) {
            entry.state = .failed;
            entry.active_attempt_id = null;
        } else if (all_settled) {
            entry.state = .verified;
            entry.active_attempt_id = null;
            entry.applied_at_lsn = expected_rev.next_lsn;
            entry.verified_at_lsn = expected_rev.next_lsn;
            for (steps_mut) |*step| step.state = .verified;
        } else {
            // Release stale claim so subsequent apply (below if sources supplied) can proceed with exact step tokens.
            entry.state = .pending;
            entry.active_attempt_id = null;
        }
        expected_rev = (try DM.saveVersion(allocator, table.*, context.account_id, entry, expected_rev)).revision;
    }

    if (request.sources.len != 0) {
        var apply_req = request;
        apply_req.kind = .apply;
        var report = try applyMigrations(allocator, runtime, observer, table, context, target, apply_req, deadline);
        report.action = .@"resume";
        if (report.outcome == .already_satisfied and any_reconciled) report.outcome = .applied;
        return report;
    }

    var report = try verifyMigrations(allocator, table, context, target, request);
    report.action = .@"resume";
    return report;
}

fn verifyMigrations(
    allocator: std.mem.Allocator,
    table: *c.DirectTableClient,
    context: Context,
    target: M.ObservedTarget,
    request: M.Request,
) !M.Report {
    if (request.sources.len != 0) {
        var plan = try buildPlanReport(allocator, table, context, target, request);
        plan.action = .verify;
        if (plan.outcome != .planned and plan.outcome != .inspected) return plan;
        for (plan.versions) |ver| {
            if (ver.state == .will_apply or ver.state == .pending) {
                plan.outcome = .drift_detected;
                plan.diagnostic_code = "migration.unapplied_version";
                plan.diagnostic_message = try std.fmt.allocPrint(allocator, "Migration {s} has not been applied to target schema '{s}'", .{ ver.version_id, context.schema });
                return plan;
            }
        }
        plan.outcome = .verified;
        return plan;
    }

    var status = try statusReport(allocator, undefined, undefined, table, context, target, request);
    status.action = .verify;
    if (status.outcome != .inspected) return status;

    const versions_mut = @constCast(status.versions);
    for (versions_mut, 0..) |*ver, v_idx| {
        if (!try verifyVersionSteps(allocator, table, context, ver, versions_mut[v_idx + 1 ..])) {
            status.outcome = .drift_detected;
            status.diagnostic_code = "migration.schema_drift";
            status.diagnostic_message = try std.fmt.allocPrint(allocator, "Live catalog schema drifted from recorded migration {s}", .{ver.version_id});
            return status;
        }
    }
    status.outcome = .verified;
    return status;
}

test "splitStatements separates multi-statement SQL while preserving comments, strings and line coordinates" {
    const t = std.testing;
    const sql_text =
        \\-- Initial schema comment; with semicolon
        \\CREATE TABLE IF NOT EXISTS accounts (
        \\    id INT64 PRIMARY KEY,
        \\    label TEXT DEFAULT 'a;b;c' NOT NULL
        \\);
        \\/* multi-line; comment */
        \\INSERT INTO accounts (id, label) VALUES (1, 'seed;value');
        \\SELECT id, label FROM accounts WHERE id = 1;
    ;
    const steps = try splitStatements(t.allocator, sql_text);
    defer {
        for (steps) |step| {
            t.allocator.free(step.object_name);
            t.allocator.free(step.sql);
        }
        t.allocator.free(steps);
    }
    try t.expectEqual(@as(usize, 3), steps.len);
    try t.expectEqual(M.StepOwner.schema_ddl, steps[0].owner);
    try t.expectEqual(M.StepEffect.create_table, steps[0].effect);
    try t.expectEqualStrings("accounts", steps[0].object_name);
    try t.expectEqual(@as(u32, 2), steps[0].line);

    try t.expectEqual(M.StepOwner.data_transform, steps[1].owner);
    try t.expectEqual(M.StepEffect.insert_rows, steps[1].effect);
    try t.expectEqualStrings("accounts", steps[1].object_name);
    try t.expectEqual(@as(u32, 7), steps[1].line);

    try t.expectEqual(M.StepOwner.verification, steps[2].owner);
    try t.expectEqual(M.StepEffect.verify_query, steps[2].effect);
    try t.expectEqualStrings("query", steps[2].object_name);
    try t.expectEqual(@as(u32, 8), steps[2].line);
}

test "migration adapters share dataflow grammar and defer other statements to SQL preparation" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const steps = try splitStatements(arena.allocator(),
        \\CREATE DATAFLOW "Projection" INTO output AS SELECT id FROM input;
        \\AUTHORIZE DATAFLOW "Projection";
        \\ACTIVATE DATAFLOW "Projection";
        \\SUSPEND DATAFLOW "Projection";
        \\RESUME DATAFLOW "Projection";
        \\REFRESH DATAFLOW "Projection";
        \\RETIRE DATAFLOW "Projection";
        \\SHOW DATAFLOW "Projection";
        \\EXPLAIN CREATE DATAFLOW next INTO output AS SELECT id FROM input;
        \\COMMIT OFFSET FROM events;
        \\SELECT 1;
        \\BEGIN;
        \\CREATE SOURCE future_source;
    );
    try t.expectEqual(@as(usize, 13), steps.len);
    for (steps[0..7]) |step| {
        try t.expectEqual(.computation, step.owner);
        try t.expectEqualStrings("Projection", step.object_name);
    }
    for (steps[7..]) |step| try t.expectEqual(.service, step.owner);
}

test "reviewed migration digest includes caller authority as well as catalog target" {
    const t = std.testing;
    const target: M.ObservedTarget = .{ .realm = 1, .resource = 2, .catalog = 3, .branch = 1, .namespace = 1, .database = "app", .schema = "public", .account = "owner", .principal = 7, .role = 9 };
    const expected = computePlanDigest(target, &.{});
    var changed = target;
    changed.principal += 1;
    try t.expect(!std.mem.eql(u8, &expected, &computePlanDigest(changed, &.{})));
    changed = target;
    changed.role = null;
    try t.expect(!std.mem.eql(u8, &expected, &computePlanDigest(changed, &.{})));
    changed = target;
    changed.account = "another";
    try t.expect(!std.mem.eql(u8, &expected, &computePlanDigest(changed, &.{})));
}

test "migration framing retains whole procedural bodies and source coordinates" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const sql =
        \\-- Header
        \\CREATE DATAFLOW action FROM QUEUE requests AS request AS BEGIN
        \\  BEGIN ATOMIC
        \\    IF TRUE THEN REQUIRE TRUE ELSE 'Denied'; END IF;
        \\  END;
        \\END;
        \\ACTIVATE DATAFLOW action;
    ;
    const steps = try splitStatements(arena.allocator(), sql);
    try t.expectEqual(2, steps.len);
    try t.expectEqual(2, steps[0].line);
    try t.expectEqual(7, steps[1].line);
    try t.expect(std.mem.endsWith(u8, steps[0].sql, "END"));
    // The computation owner validates the installed program profile.
    try t.expectEqual(.computation, steps[0].owner);
    try t.expectEqual(.computation, steps[1].owner);
    try t.expectError(error.UnterminatedSqlToken, splitStatements(arena.allocator(), "SELECT 1; /* missing end"));
}

fn allocationFailureFraming(allocator: std.mem.Allocator) !void {
    const steps = try splitStatements(allocator, "CREATE TABLE items (id BIGINT PRIMARY KEY); INSERT INTO items VALUES (1); SELECT 1;");
    defer allocator.free(steps);
    defer for (steps) |step| {
        allocator.free(step.object_name);
        allocator.free(step.sql);
    };
    try std.testing.expectEqual(3, steps.len);
}
test "migration framing releases partial output on every allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationFailureFraming, .{});
}
