//! Trusted SOURCE handoff from one observed, retained transactional HTTP attempt.
const std = @import("std");
const root = @import("transit_source_import");
const http_worker = @import("transactional_http_internal");
const Capture = http_worker.Capture;
const c = Capture.catalog;
const p = c.protocol;
const d = p.DataLifecycle;
const http = root.http;

pub const Reference = struct {
    directory: Capture.Directory,
    original: Capture.Observed,
    holder: Capture.Holder,

    /// Distinct immutable input to the same SOURCE journal and protected append.
    pub const format: u32 = 0x53485431; // SHT1
    pub fn validate(self: Reference) !void {
        try self.directory.control.validate();
        try self.directory.outbox.validate();
        try self.holder.object.validate();
        if (std.mem.allEqual(u8, &self.original.declaration, 0) or std.mem.allEqual(u8, &self.original.source.key, 0) or
            std.mem.allEqual(u8, &self.original.source.digest, 0) or self.original.coverage.bytes == 0 or
            self.holder.token == 0 or self.holder.principal == 0 or self.holder.purpose != .source or
            self.original.effect == 0 or self.original.attempt == 0 or self.original.coverage.members == 0 or
            self.original.terminal.ordinal != self.original.coverage.members - 1 or
            self.original.terminal.kind != @backingInt(http.Kind.completion) or self.original.terminal.code < 200 or self.original.terminal.code > 599 or
            !std.meta.eql(self.holder.object.object.scope, self.directory.control.object.scope) or
            !std.meta.eql(self.directory.control.object.scope, self.directory.outbox.interpretation.object.scope)) return error.InvalidSourceHandoff;
    }
    pub fn bytes(self: Reference) u64 {
        return self.original.coverage.bytes;
    }
    pub fn members(self: Reference) u64 {
        return self.original.coverage.members;
    }
    pub fn passParts(self: Reference) u64 {
        return self.members();
    }
    pub fn content(self: Reference) !d.Content {
        try self.validate();
        var buffer: [2048]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&buffer);
        var encoder: std.json.Stringify = .{ .writer = &writer };
        try p.Json.write(self.original, &encoder);
        return c.storage.LogBatch.content(writer.buffered());
    }
};

pub const Saved = root.Input(Reference);
/// Installation-selected verifier, exact input and signed identities. Key files
/// supply credentials only; every read and publication still verifies live grants.
pub const Registration = struct {
    definition: p.Growth.Definition,
    input: Saved,
    endpoint: [32]u8,
    writer: c.DirectTableProtocol.Connection,
    writer_seed_file: []const u8,
    reader_seed_file: []const u8,

    pub const max_bytes = Saved.max_bytes + 16 * 1024;
    pub fn validate(self: Registration, realm: u64) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.input.validate();
        try self.writer.validate();
        const connection = self.input.key.connection;
        if (realm != connection.scope.realm or !std.meta.eql(connection.scope, self.writer.scope) or
            connection.branch != self.writer.branch or connection.audience != self.writer.audience or
            self.writer.principal != self.input.source.executor or connection.principal != self.input.origin.holder.principal or
            std.mem.allEqual(u8, &self.endpoint, 0)) return error.InvalidSourceHandoff;
        for ([_][]const u8{ self.writer_seed_file, self.reader_seed_file }) |path| {
            if (!std.fs.path.isAbsolute(path) or path.len > 4096 or std.mem.indexOfScalar(u8, path, 0) != null) return error.InvalidSourceHandoff;
        }
    }
    pub fn digest(self: Registration) ![32]u8 {
        return p.Json.hashBounded("transit.source.registered-handoff.v1", self, max_bytes);
    }
};
pub const Journal = root.JournalFor(Saved);
pub const Importer = root.ImportWithOrigin(Origin, Saved, Reader);

/// The host selects one original poll, verifier and observed native attempt.
/// The host holds the common Catalog's serialized publication boundary while
/// constructing the destination guard. The configured reader owns the SOURCE hold.
pub const Origin = struct {
    writer: c.DirectTableClient,
    reader: c.DirectTableClient,
    destination: Journal,
    expected: struct { endpoint: [32]u8, poll: p.Source.Poll, attempt: d.Operation, verifier: d.Definition, reference: Reference },
    scratch: *std.heap.ArenaAllocator,

    verified: ?Capture = null,

    fn requireBinding(self: *Origin, saved: Saved) !void {
        if (!std.meta.eql(saved.origin, self.expected.reference) or !std.meta.eql(saved.poll, self.expected.poll) or
            !std.meta.eql(saved.attempt, self.expected.attempt) or !std.meta.eql(saved.verifier, self.expected.verifier) or
            !std.meta.eql(saved.source.interpretation, saved.origin.holder.object) or
            saved.attempt.principal != saved.source.executor or saved.attempt.operation != saved.origin.original.attempt or
            !std.meta.eql(saved.attempt.scope, saved.source.interpretation.object.scope) or
            self.reader.connection.principal != saved.origin.holder.principal or
            self.destination.policy.subject.principal() != self.reader.connection.principal or
            !std.meta.eql(self.reader.connection, saved.key.connection)) return error.SourceOriginalUnverified;
    }

    fn resolve(self: *Origin, saved: Saved) !Capture {
        try self.requireBinding(saved);
        _ = self.scratch.reset(.retain_capacity);
        const value = try Capture.discover(self.scratch, self.writer, saved.origin.directory, saved.origin.original.source.key);
        const scope: http.Service.Scope = .{ .method = switch (saved.source.http.method) {
            .GET => .GET,
        }, .target = saved.source.http.path };
        if (value.writer != saved.source.executor or value.protocol != http.protocol_format or
            !std.meta.eql(try value.digest(), saved.origin.original.declaration) or !std.meta.eql(value.endpoint, self.expected.endpoint) or
            !std.meta.eql(value.policy, try http_worker.policyDigest(scope))) return error.SourceOriginalUnverified;
        return value;
    }

    fn capture(self: *Origin, saved: Saved) !Capture {
        const observed = saved.origin.original;
        const value = try self.resolve(saved);
        if (!std.meta.eql(try value.observed(self.scratch, self.writer, self.reader), observed)) return error.SourceOriginalUnverified;
        return value;
    }
    pub fn authorize(self: *Origin, saved: Saved) !void {
        _ = try self.capture(saved);
    }
    pub fn retain(self: *Origin, saved: Saved) !void {
        try self.hold(saved, false);
    }
    pub fn release(self: *Origin, saved: Saved) !void {
        try self.hold(saved, true);
    }
    fn hold(self: *Origin, saved: Saved, release_hold: bool) !void {
        // A lost release can be resolved after the final holder retires the
        // capture. The durable holder tombstone still checks identity and rights.
        const value = if (release_hold) try self.resolve(saved) else try self.capture(saved);
        const coverage = try value.hold(self.scratch, self.writer, self.reader, saved.origin.holder, release_hold);
        if (!std.meta.eql(coverage, saved.origin.original.coverage)) return error.SourceOriginalUnverified;
    }
    pub fn guard(self: *Origin, allocator: std.mem.Allocator, required: p.Authorization.Guard, saved: Saved) !c.storage.PublicationGuard {
        try self.requireBinding(saved);
        const value = self.verified orelse return error.SourceOriginalUnverified;
        const policy = self.destination.policy;
        const catalog = self.destination.catalog;
        var kv = try catalog.kvAccess(allocator, value.state.object, .read, false, null, policy);
        defer kv.view.deinit();
        const state = try c.DirectKV.definition(&kv.view.table, kv.view.properties);
        const stream = try catalog.logAuthorization(allocator, .stream, value.stream, .read, policy);
        if (state.retired or stream.definition.stored.retired or state.namespace != value.namespace or
            stream.definition.properties.namespace != value.namespace or
            !std.meta.eql(state.interpretation.interpretation, value.state) or
            !std.meta.eql(stream.definition.stored.declaration.interpretation, value.stream.interpretation)) return error.SourceOriginalUnverified;
        const reads = try kv.requirements.merge(stream.requirements);
        return policy.make_guard(policy.context, allocator, try required.merge(reads), null);
    }
};

const Reader = struct {
    pub const Replay = struct {
        origin: *Origin,
        capture: Capture,
        cursor: Capture.Cursor,
        validator: http.Replay.Validator,
        done: bool = false,
        pub const Part = struct { kind: http.Kind, data: []const u8, complete: bool };
    };
    pub fn bind(origin: *Origin, saved: Saved, journal: Journal) !void {
        try origin.requireBinding(saved);
        if (!std.meta.eql(origin.destination.scope, journal.scope) or origin.destination.catalog != journal.catalog or origin.destination.policy.context != journal.policy.context or
            !std.meta.eql(origin.destination.policy.subject, journal.policy.subject)) return error.SourceOriginalUnverified;
    }
    pub fn preparePublication(origin: *Origin, saved: Saved) !void {
        origin.verified = null;
        const value = try origin.capture(saved);
        const held = try value.hold(origin.scratch, origin.writer, origin.reader, saved.origin.holder, false);
        if (!std.meta.eql(held, saved.origin.original.coverage)) return error.SourceOriginalUnverified;
        origin.verified = value;
    }
    pub fn verifyOriginal(origin: *Origin, saved: Saved) !void {
        try origin.requireBinding(saved);
        if (origin.verified == null) return error.SourceOriginalUnverified;
    }
    pub fn open(origin: *Origin, saved: Saved) !Replay {
        const value = try origin.capture(saved);
        const cursor = try value.open(origin.scratch, origin.reader);
        if (!std.meta.eql(cursor.basis, saved.origin.original.coverage) or cursor.disposition != .observed or
            !std.meta.eql(cursor.terminal, @as(?Capture.Terminal, saved.origin.original.terminal))) return error.SourceOriginalUnverified;
        return .{ .origin = origin, .capture = value, .cursor = cursor, .validator = .{ .terminal_status = saved.origin.original.terminal.code } };
    }
    pub fn read(replay: *Replay, scratch: *std.heap.ArenaAllocator) !?Replay.Part {
        if (replay.done) return null;
        const origin = replay.origin;
        const part = try (try replay.capture.buffer(scratch, origin.writer, origin.reader, replay.cursor)).disclose(replay.capture, scratch, origin.reader, &replay.cursor);
        if (part != .member) return error.HttpReplayGap;
        const kind = std.enums.fromInt(http.Kind, part.member.evidence.kind) orelse return error.InvalidHttpCapture;
        try replay.validator.push(kind, part.member.bytes);
        if (replay.cursor.through.members == replay.cursor.basis.members) {
            const end = try (try replay.capture.buffer(scratch, origin.writer, origin.reader, replay.cursor)).disclose(replay.capture, scratch, origin.reader, &replay.cursor);
            if (end != .end or end.end.disposition != .observed or kind != .completion) return error.HttpReplayGap;
            _ = try replay.validator.finish();
            replay.done = true;
        }
        return .{ .kind = kind, .data = part.member.bytes, .complete = replay.done };
    }
    pub fn bytes(part: *const Replay.Part) []const u8 {
        return part.data;
    }
};

test "compiled SOURCE handoff supplies the protected original and closure operations" {
    std.testing.refAllDecls(Origin);
    std.testing.refAllDecls(Importer);
    std.testing.refAllDecls(Reader);
}
