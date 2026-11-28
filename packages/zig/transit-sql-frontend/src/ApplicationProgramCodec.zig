//! Retained ordered instruction trees. SQL is provenance, never recovery input.
//! Structural validation precedes binding or execution, including for trees
//! supplied directly by a native caller rather than produced by the parser.
const std = @import("std");
const p = @import("transit_protocol");
const a = @import("ApplicationProgram.zig");
pub const max_bytes = 2 * 1024 * 1024;
const Envelope = struct {
    definition: p.Growth.Definition,
    source_digest: [32]u8,
    program: a.Program,
};
pub const Owned = struct {
    arena: std.heap.ArenaAllocator,
    source_digest: [32]u8,
    program: a.Program,
    pub fn deinit(self: *Owned) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

pub fn encode(allocator: std.mem.Allocator, program: a.Program, source_digest: [32]u8) ![]u8 {
    try validate(program);
    if (std.mem.allEqual(u8, &source_digest, 0)) return error.InvalidProgramNode;
    return p.Json.valueAllocBounded(allocator, Envelope{ .definition = p.Growth.current_definition, .source_digest = source_digest, .program = program }, max_bytes);
}

pub fn validateEncoding(bytes: []const u8) !void {
    // Bound the JSON syntax before its recursive typed decoder allocates or
    // descends. Escaped strings cannot hide structural depth from the scanner.
    if (bytes.len == 0 or bytes.len > max_bytes) return error.ProgramTooComplex;
    var scratch: [16384]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&scratch);
    var scanner = std.json.Scanner.initCompleteInput(fixed.allocator(), bytes);
    defer scanner.deinit();
    var depth: usize = 0;
    var tokens: usize = 0;
    while (true) {
        const token = try scanner.next();
        if (token == .end_of_document) break;
        tokens += 1;
        if (tokens > a.max_nodes * 128) return error.ProgramTooComplex;
        switch (token) {
            .object_begin, .array_begin => {
                depth += 1;
                if (depth > a.max_depth * 6 + 32) return error.ProgramTooDeep;
            },
            .object_end, .array_end => {
                if (depth == 0) return error.InvalidProgramNode;
                depth -= 1;
            },
            else => {},
        }
    }
}

pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) !Owned {
    try validateEncoding(bytes);
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const value = try std.json.parseFromSliceLeaky(Envelope, arena.allocator(), bytes, .{ .allocate = .alloc_always, .max_value_len = max_bytes });
    if (value.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    const canonical = try encode(allocator, value.program, value.source_digest);
    defer allocator.free(canonical);
    if (!std.mem.eql(u8, bytes, canonical)) return error.InvalidProgramNode;
    return .{ .arena = arena, .source_digest = value.source_digest, .program = value.program };
}

const Validator = struct {
    seen: std.StaticBitSet(a.max_nodes + 1) = .empty,
    count: usize = 0,
    nodes: u16,
    text_bytes: usize = 0,
    iteration: bool = false,
    bounded_predicate: bool = false,

    fn text(self: *Validator, value: []const u8, identifier: bool) !void {
        if (!std.unicode.utf8ValidateSlice(value) or std.mem.indexOfAny(u8, value, &.{ 0, 1 }) != null or
            (identifier and (value.len == 0 or value.len > 255))) return error.InvalidProgramNode;
        self.text_bytes = try std.math.add(usize, self.text_bytes, value.len);
        if (self.text_bytes > a.max_source_bytes) return error.ProgramTooComplex;
    }
    fn node(self: *Validator, id: a.Id, span: a.Span, depth: usize) !void {
        if (depth > a.max_depth) return error.ProgramTooDeep;
        if (id == 0 or id > self.nodes or self.seen.isSet(id) or span.start >= span.end or span.end > a.max_source_bytes)
            return error.InvalidProgramNode;
        self.seen.set(id);
        self.count += 1;
    }
    fn expressions(self: *Validator, values: []const *a.Expression, depth: usize) !void {
        if (values.len > a.max_arguments) return error.ProgramTooComplex;
        for (values) |value| try self.expression(value, depth);
    }
    fn expression(self: *Validator, value: *const a.Expression, depth: usize) anyerror!void {
        try self.node(value.id, value.span, depth);
        switch (value.value) {
            .null, .boolean, .integer, .uuid, .timestamp, .date, .interval => {},
            .decimal => |value_| try value_.validate(),
            .decimal_op => |op| {
                const result: @import("Types.zig").Type = .{ .decimal = op.result };
                try result.validate(.{});
                try self.expression(op.left, depth + 1);
                if (op.right) |right| try self.expression(right, depth + 1);
            },
            .text => |literal| try self.text(literal, false),
            .json => |literal| {
                try self.text(literal, false);
                try @import("BoundedJson.zig").validate(literal);
            },
            .bytes => |literal| {
                self.text_bytes = try std.math.add(usize, self.text_bytes, literal.bytes.len);
                if (self.text_bytes > a.max_source_bytes) return error.ProgramTooComplex;
            },
            .name => |name| try self.text(name, true),
            .field => |field| {
                try self.expression(field.base, depth + 1);
                try self.text(field.name, true);
            },
            .call => |call| {
                if (self.iteration or self.bounded_predicate) switch (call.function) {
                    .current_revision, .secret, .secret_current, .native_identity_allowed, .native_session_current, .native_binding_active => return error.UnsupportedProgramIteration,
                    else => {},
                };
                try self.expressions(call.arguments, depth + 1);
            },
            .unary => |unary| try self.expression(unary.operand, depth + 1),
            .binary => |binary| {
                try self.expression(binary.left, depth + 1);
                try self.expression(binary.right, depth + 1);
            },
            .case => |choice| {
                try self.expression(choice.condition, depth + 1);
                try self.expression(choice.yes, depth + 1);
                try self.expression(choice.no, depth + 1);
            },
            .text_cast => |operand| try self.expression(operand, depth + 1),
            .row => |values| try self.expressions(values, depth + 1),
        }
    }
    fn fields(self: *Validator, values: []const a.Field, depth: usize) !void {
        if (values.len > a.max_arguments) return error.ProgramTooComplex;
        for (values, 0..) |field, i| {
            try self.text(field.name, true);
            for (values[0..i]) |prior| if (std.mem.eql(u8, prior.name, field.name)) return error.DuplicateProgramField;
            try self.expression(field.value, depth);
        }
    }
    fn select(self: *Validator, query: a.Select, depth: usize) !void {
        if (query.cells and query.columns == null) return error.InvalidProgramNode;
        if (query.many) |many| {
            if (many.bound == 0 or many.bound > a.max_collection_rows) return error.InvalidProgramCollection;
            try self.text(many.order, true);
        }
        if (query.schema) |schema| try self.text(schema, true);
        try self.text(query.target, true);
        if (query.columns) |columns| {
            if (columns.len == 0 or columns.len > a.max_arguments) return error.ProgramTooComplex;
            for (columns) |name| try self.text(name, true);
        }
        if (query.predicate) |predicate| {
            const previous = self.bounded_predicate;
            self.bounded_predicate = query.many != null;
            defer self.bounded_predicate = previous;
            try self.expression(predicate, depth);
        }
    }
    fn block(self: *Validator, instructions: []const a.Instruction, depth: usize, atomic: bool) anyerror!void {
        if (depth > a.max_depth or instructions.len > a.max_nodes) return error.ProgramTooComplex;
        for (instructions) |instruction| {
            try self.node(instruction.id, instruction.span, depth);
            switch (instruction.value) {
                .let => |binding| {
                    try self.text(binding.name, true);
                    if (self.iteration and binding.value != .expression) return error.UnsupportedProgramIteration;
                    switch (binding.value) {
                        .expression => |value| try self.expression(value, depth + 1),
                        .get => |get| {
                            if (get.schema) |schema| try self.text(schema, true);
                            try self.text(get.target, true);
                            try self.expression(get.key, depth + 1);
                        },
                        .select => |query| {
                            if (query.many != null and !atomic) return error.UnsupportedProgramIteration;
                            try self.select(query, depth + 1);
                        },
                        .effect => |effect| {
                            if (atomic) return error.EffectInsideAtomic;
                            if (effect.sink_schema) |schema| try self.text(schema, true);
                            try self.text(effect.sink, true);
                            try self.expression(effect.identity, depth + 1);
                            try self.expression(effect.guard, depth + 1);
                            try self.fields(switch (effect.request) {
                                .form, .headers => |values| values,
                            }, depth + 1);
                        },
                    }
                },
                .require => |check| {
                    try self.expression(check.condition, depth + 1);
                    try self.text(check.refusal, true);
                },
                .atomic => |body| {
                    if (atomic) return error.NestedAtomicProgram;
                    try self.block(body, depth + 1, true);
                },
                .conditional => |choice| {
                    try self.expression(choice.condition, depth + 1);
                    try self.block(choice.yes, depth + 1, atomic);
                    try self.block(choice.no, depth + 1, atomic);
                },
                .iteration => |loop| {
                    if (!atomic or self.iteration) return error.UnsupportedProgramIteration;
                    try self.text(loop.name, true);
                    try self.text(loop.collection, true);
                    self.iteration = true;
                    defer self.iteration = false;
                    try self.block(loop.body, depth + 1, atomic);
                },
                .put => |put| {
                    if (!atomic) return error.MutationOutsideAtomic;
                    if (put.target_schema) |schema| try self.text(schema, true);
                    try self.text(put.target, true);
                    try self.expression(put.key, depth + 1);
                    try self.expression(put.value, depth + 1);
                    try self.fields(put.fields, depth + 1);
                    if (put.expected == .revision) try self.expression(put.expected.revision, depth + 1);
                },
                .insert => |insert| {
                    if (!atomic) return error.MutationOutsideAtomic;
                    if (insert.target_schema) |schema| try self.text(schema, true);
                    try self.text(insert.target, true);
                    try self.expressions(insert.values, depth + 1);
                    if (insert.conflict_columns.len > a.max_arguments) return error.ProgramTooComplex;
                    for (insert.conflict_columns) |column| try self.text(column, true);
                },
                .append => |append| {
                    if (!atomic) return error.MutationOutsideAtomic;
                    if (append.target_schema) |schema| try self.text(schema, true);
                    try self.text(append.target, true);
                    try self.expressions(append.values, depth + 1);
                },
                .handoff => |handoff| {
                    if (self.iteration) return error.UnsupportedProgramIteration;
                    if (!atomic) return error.MutationOutsideAtomic;
                    if (handoff.queue_schema) |schema| try self.text(schema, true);
                    try self.text(handoff.queue, true);
                    try self.expression(handoff.request, depth + 1);
                    try self.expression(handoff.effect, depth + 1);
                },
                .respond => |response| {
                    if (self.iteration) return error.UnsupportedProgramIteration;
                    if (response.status < 200 or response.status > 599) return error.InvalidProgramStatus;
                    try self.expression(response.request, depth + 1);
                    if (response.guard) |guard| try self.expression(guard, depth + 1);
                    switch (response.body) {
                        .empty => {},
                        .json, .location => |body| try self.expression(body, depth + 1),
                    }
                    if (response.cookies.len > 8) return error.ProgramTooComplex;
                    for (response.cookies, 0..) |cookie, i| {
                        try self.text(cookie.name, true);
                        for (cookie.name) |byte| if (!std.ascii.isAlphanumeric(byte) and byte != '_' and byte != '-') return error.InvalidProgramCookie;
                        for (response.cookies[0..i]) |prior| if (std.mem.eql(u8, prior.name, cookie.name)) return error.DuplicateProgramField;
                        if ((cookie.value == null) != (cookie.max_age == null)) return error.InvalidProgramCookie;
                        if (cookie.value) |value| try self.expression(value, depth + 1);
                        if (cookie.max_age) |age| try self.expression(age, depth + 1);
                    }
                },
                .respond_error => |response| {
                    if (self.iteration) return error.UnsupportedProgramIteration;
                    try self.expression(response.request, depth + 1);
                    try self.text(response.failure, true);
                    try self.text(response.profile, true);
                },
            }
        }
    }
};

pub fn validate(program: a.Program) !void {
    if (program.nodes == 0 or program.nodes > a.max_nodes) return error.ProgramTooComplex;
    var self: Validator = .{ .nodes = program.nodes };
    if (program.schema) |schema| try self.text(schema, true);
    try self.text(program.name, true);
    if (program.queue_schema) |schema| try self.text(schema, true);
    try self.text(program.queue, true);
    try self.text(program.input, true);
    if (program.deadline) |deadline| {
        try self.text(deadline, true);
        _ = try a.deadlineMilliseconds(deadline);
    }
    if (program.predicate) |predicate| try self.expression(predicate, 1);
    switch (program.body) {
        .instructions => |body| try self.block(body, 1, false),
        .page => |page| {
            if (page.select.many != null or page.select.cells) return error.UnsupportedProgramIteration;
            try self.select(page.select, 1);
            try self.expression(page.request, 1);
            try self.text(page.profile, true);
        },
    }
    if (program.failure) |failure| {
        try self.text(failure.name, true);
        try self.block(failure.instructions, 1, false);
    }
    if (self.count != program.nodes) return error.InvalidProgramNode;
    _ = try executionLimit(program);
}

/// A declaration's execution bound includes every possible loop iteration and
/// scope transition. Resolve immutable collection aliases without inventing
/// rows. Call only after structural validation (as validate does above).
pub fn executionLimit(program: a.Program) !u32 {
    const Work = struct {
        const Symbol = struct { name: []const u8, bound: u8 };
        symbols: [a.max_nodes]Symbol = undefined,
        count: usize = 0,
        iterates: bool = false,
        expanded_nodes: u32,
        declared_nodes: u16,
        fn lookup(self: *const @This(), name: []const u8) u8 {
            for (self.symbols[0..self.count]) |symbol| if (std.mem.eql(u8, name, symbol.name)) return symbol.bound;
            return 0;
        }
        fn block(self: *@This(), body: []const a.Instruction) anyerror!u32 {
            const start = self.count;
            defer self.count = start;
            var steps: u32 = 0;
            for (body) |instruction| {
                const cost: u32 = switch (instruction.value) {
                    .let => |binding| blk: {
                        const bound = switch (binding.value) {
                            .select => |query| if (query.many) |many| many.bound else 0,
                            .expression => |value| if (value.value == .name) self.lookup(value.value.name) else 0,
                            else => 0,
                        };
                        if (self.count == self.symbols.len) return error.ProgramTooComplex;
                        self.symbols[self.count] = .{ .name = binding.name, .bound = bound };
                        self.count += 1;
                        break :blk 1;
                    },
                    .atomic => |nested| 2 + try self.block(nested),
                    .conditional => |branch| 2 + @max(try self.block(branch.yes), try self.block(branch.no)),
                    .iteration => |loop| blk: {
                        const bound = self.lookup(loop.collection);
                        if (bound == 0) return error.InvalidProgramCollection;
                        self.iterates = true;
                        var nodes: Validator = .{ .nodes = self.declared_nodes, .iteration = true };
                        try nodes.block(loop.body, 1, true);
                        self.expanded_nodes += @as(u32, bound - 1) * @as(u32, @intCast(nodes.count));
                        if (self.expanded_nodes > a.max_execution_steps) return error.ProgramTooComplex;
                        break :blk 1 + @as(u32, bound) * (1 + try self.block(loop.body));
                    },
                    else => 1,
                };
                steps += cost;
                if (steps > a.max_execution_steps) return error.ProgramTooComplex;
            }
            return steps;
        }
    };
    var work: Work = .{ .expanded_nodes = program.nodes, .declared_nodes = program.nodes };
    var steps: u32 = 2; // root exit and a possible refusal transition
    if (program.body == .instructions) steps += try work.block(program.body.instructions);
    if (program.failure) |failure| steps += 1 + try work.block(failure.instructions);
    if (steps > a.max_execution_steps) return error.ProgramTooComplex;
    return if (work.iterates) steps else @as(u32, program.nodes) * 3;
}

test "retained application programs preserve exact instructions and reject changed boundaries" {
    const t = std.testing;
    const source = "CREATE DATAFLOW act FROM QUEUE jobs AS request AS BEGIN LET key = DIGEST('key'); BEGIN ATOMIC PUT INTO data KEY key VALUE ROW(1) IF ABSENT; END; END;";
    var parsed = try a.parse(t.allocator, source, null);
    defer parsed.deinit();
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(source, &digest, .{});
    const bytes = try encode(t.allocator, parsed.program, digest);
    defer t.allocator.free(bytes);
    var recovered = try decode(t.allocator, bytes);
    defer recovered.deinit();
    try t.expectEqualDeep(parsed.program, recovered.program);
    try t.expectEqualSlices(u8, &digest, &recovered.source_digest);
    var changed = recovered.program;
    changed.nodes += 1;
    try t.expectError(error.InvalidProgramNode, validate(changed));
    const atomic = changed.body.instructions[1];
    changed.body = .{ .instructions = atomic.value.atomic };
    try t.expectError(error.MutationOutsideAtomic, validate(changed));
    try t.expectError(error.MissingField, decode(t.allocator, "{}"));
    const duplicate = try t.allocator.dupe(u8, bytes);
    defer t.allocator.free(duplicate);
    // A foreign contract fingerprint is rejected before any instruction runs.
    const at = std.mem.indexOf(u8, duplicate, @tagName(p.Growth.current_definition)).?;
    duplicate[at] = if (duplicate[at] == 'a') 'b' else 'a';
    try t.expectError(error.InvalidEnumTag, decode(t.allocator, duplicate));
}

test "retained application trees reject aliases and cycles before serialization" {
    const t = std.testing;
    var parsed = try a.parse(t.allocator, "CREATE DATAFLOW act FROM QUEUE jobs AS request AS BEGIN LET n = 1 + 2; END;", null);
    defer parsed.deinit();
    const expression = parsed.program.body.instructions[0].value.let.value.expression;
    expression.value.binary.left = expression;
    try t.expectError(error.InvalidProgramNode, encode(t.allocator, parsed.program, @splat(3)));
}

test "retained application trees release partial ownership on allocation failure" {
    const Fixture = struct {
        fn run(allocator: std.mem.Allocator) !void {
            var parsed = try a.parse(allocator, "CREATE DATAFLOW act FROM QUEUE jobs AS request AS BEGIN LET n = 1 + 2; END;", null);
            defer parsed.deinit();
            const bytes = try encode(allocator, parsed.program, @splat(3));
            defer allocator.free(bytes);
            var retained = try decode(allocator, bytes);
            defer retained.deinit();
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Fixture.run, .{});
}

test "bounded many syntax and complete expanded work limits reject unsupported loops" {
    const t = std.testing;
    for ([_][]const u8{ "0", "65", "256", "-1", "1.5", "request.limit" }) |bound| {
        const source = try std.fmt.allocPrint(t.allocator, "CREATE DATAFLOW act FROM QUEUE jobs AS request AS BEGIN BEGIN ATOMIC LET batch MANY({s}) = SELECT id FROM items ORDER BY id; END; END;", .{bound});
        defer t.allocator.free(source);
        try t.expectError(error.InvalidProgramCollection, a.parse(t.allocator, source, null));
    }
    for ([_][]const u8{ "LET found = SELECT id FROM items;", "FOR other IN batch DO REQUIRE TRUE ELSE 'Bad'; END FOR;" }) |body| {
        const source = try std.fmt.allocPrint(t.allocator, "CREATE DATAFLOW act FROM QUEUE jobs AS request AS BEGIN BEGIN ATOMIC LET batch MANY(2) = SELECT id FROM items ORDER BY id; FOR item IN batch DO {s} END FOR; END; END;", .{body});
        defer t.allocator.free(source);
        try t.expectError(error.UnsupportedProgramIteration, a.parse(t.allocator, source, null));
    }
    var observed = try a.parse(t.allocator, "CREATE DATAFLOW act FROM QUEUE jobs AS request AS BEGIN BEGIN ATOMIC LET batch MANY(2) = SELECT id FROM items ORDER BY id; FOR item IN batch DO LET rev = CURRENT_REVISION(items, item.id); END FOR; END; END;", null);
    defer observed.deinit();
    try t.expectError(error.UnsupportedProgramIteration, validate(observed.program));
    var body: std.Io.Writer.Allocating = .init(t.allocator);
    defer body.deinit();
    for (0..100) |_| try body.writer.writeAll("REQUIRE TRUE ELSE 'No'; ");
    const source = try std.fmt.allocPrint(t.allocator, "CREATE DATAFLOW act FROM QUEUE jobs AS request AS BEGIN BEGIN ATOMIC LET batch MANY(64) = SELECT id FROM items ORDER BY id; FOR item IN batch DO {s} END FOR; END; END;", .{body.written()});
    defer t.allocator.free(source);
    var large = try a.parse(t.allocator, source, null);
    defer large.deinit();
    try t.expectError(error.ProgramTooComplex, validate(large.program));
}

test "bounded selection predicates cannot hide uncharged database observations" {
    const t = std.testing;
    for ([_][]const u8{
        "CURRENT_REVISION(items, 1) IS NULL",
        "FALSE AND CURRENT_REVISION(items, 1) IS NULL",
        "SECRET_CURRENT(SECRET('key'))",
    }) |predicate| {
        const source = try std.fmt.allocPrint(t.allocator, "CREATE DATAFLOW act FROM QUEUE jobs AS request AS BEGIN BEGIN ATOMIC LET batch MANY(2) = SELECT id FROM items WHERE {s} ORDER BY id; END; END;", .{predicate});
        defer t.allocator.free(source);
        var parsed = try a.parse(t.allocator, source, null);
        defer parsed.deinit();
        try t.expectError(error.UnsupportedProgramIteration, validate(parsed.program));
    }
    var allowed = try a.parse(t.allocator, "CREATE DATAFLOW act FROM QUEUE jobs AS request AS BEGIN BEGIN ATOMIC LET batch MANY(2) = SELECT id FROM items WHERE id > 0 AND id = request.id ORDER BY id; END; END;", null);
    defer allowed.deinit();
    try validate(allowed.program);
}
