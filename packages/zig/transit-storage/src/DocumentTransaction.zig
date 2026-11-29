//! A pinned Document partition cut carries the logical roots required for
//! private evaluation. Read leases and other transactions are independent.
const std = @import("std");
const p = @import("transit_protocol");
const d = p.DataLifecycle;
const x = p.Transaction;
const Declaration = @import("DocumentDeclaration.zig");
const Initialization = @import("DocumentInitialization.zig");
const pages = @import("TreeStore.zig").pages;

pub const Source = struct {
    definition: p.Growth.Definition,
    identity: x.Identity,
    initialization: Initialization.Request,
    declared: Declaration.Stored,
    guard: x.DocumentGuard,
    heads: ?pages.Reference,
    revisions: ?pages.Reference,
    replicas: ?pages.Reference,
    operations: ?pages.Reference,

    pub fn validate(self: Source) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.identity.validate();
        try self.initialization.validate();
        try self.declared.validate();
        try self.guard.validate();
        const cut = self.guard.source;
        try self.identity.requireObject(cut.target.interpretation.object);
        if (self.declared.retired or !std.meta.eql(cut.target.interpretation, self.declared.declaration.interpretation) or
            cut.observed.partition != self.initialization.partition or cut.target.partition != self.initialization.ordinal or
            !std.meta.eql(self.initialization.declared.declaration.interpretation.object, cut.target.interpretation.object) or
            (self.heads == null) != (cut.heads_digest == null) or (self.heads != null and !std.meta.eql(self.heads.?.digest, cut.heads_digest.?))) return error.InvalidDocumentTransaction;
        inline for (.{ self.heads, self.revisions, self.replicas, self.operations }) |maybe| if (maybe) |ref| {
            if (std.mem.allEqual(u8, &ref.location, 0) or std.mem.allEqual(u8, &ref.digest, 0)) return error.InvalidDocumentTransaction;
        };
    }
};
const Codec = @import("TransactionSourceCodec.zig").For(Source, "document-tx-sources", "TXDSRC01", 32 * 1024, error.InvalidDocumentTransaction, error.DocumentTransactionSourceMissing);
pub const sourceKey = Codec.sourceKey;
pub const stageSource = Codec.stageSource;
pub const loadSource = Codec.loadSource;
pub const PinState = struct { handle: ?x.Pin = null, released: bool = false };

pub const Change = union(enum) {
    mutation: p.DocumentOperation.Mutation,
    deletion: p.DocumentOperation.Delete,

    pub fn target(self: Change) p.DocumentOperation.Target {
        return switch (self) {
            .mutation => |v| v.target,
            .deletion => |v| v.expected.target,
        };
    }

    pub fn operation(self: Change) d.Operation {
        return switch (self) {
            inline else => |v| v.operation,
        };
    }

    pub fn validate(self: Change) !void {
        switch (self) {
            inline else => |v| try v.validate(),
        }
    }

    pub fn digest(self: Change) ![32]u8 {
        try self.validate();
        var bytes: [8192]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&bytes);
        var json: std.json.Stringify = .{ .writer = &writer };
        try p.Json.write(self, &json);
        var hash = std.crypto.hash.sha2.Sha256.init(.{});
        hash.update("transit.transaction.document.statement.v1\x00");
        hash.update(&p.Growth.definition_bytes);
        hash.update(writer.buffered());
        return hash.finalResult();
    }

    pub fn requireStatement(self: Change, statement: x.Statement) !void {
        try statement.validate();
        const op = self.operation();
        try statement.transaction.requireObject(self.target().partition.interpretation.object);
        if (op.principal != statement.transaction.begin.principal or std.meta.eql(op, statement.transaction.begin) or
            !std.meta.eql(statement.intent, try self.digest())) return error.TransactionStatementConflict;
    }
};

/// Logical indexes only. Read leases, archive metadata, physical checkpoints
/// and other transactions' ownership stay with the live partition.
pub const Roots = struct {
    heads: ?pages.Reference,
    revisions: ?pages.Reference,
    replicas: ?pages.Reference,
    operations: ?pages.Reference,
    pub fn fromSource(source: Source) Roots {
        return .{ .heads = source.heads, .revisions = source.revisions, .replicas = source.replicas, .operations = source.operations };
    }
    pub fn fromPartition(root: anytype) Roots {
        return .{ .heads = root.documents_root, .revisions = root.revisions_root, .replicas = root.replicas_root, .operations = root.operations_root };
    }
    pub fn install(self: Roots, root: anytype) void {
        root.documents_root = self.heads;
        root.revisions_root = self.revisions;
        root.replicas_root = self.replicas;
        root.operations_root = self.operations;
    }
    pub fn validate(self: Roots) !void {
        inline for (.{ self.heads, self.revisions, self.replicas, self.operations }) |maybe| if (maybe) |ref| {
            if (std.mem.allEqual(u8, &ref.location, 0) or std.mem.allEqual(u8, &ref.digest, 0)) return error.InvalidDocumentTransaction;
        };
    }
};

pub const Workspace = struct {
    definition: p.Growth.Definition,
    identity: x.Identity,
    source: x.Pin,
    guard: x.DocumentGuard,
    roots: Roots,
    last_statement: u64,
    /// Private indexes can be read with the owning transaction's revision.
    position: d.Position,

    pub fn validate(self: Workspace) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.identity.validate();
        try self.source.content.validate();
        try self.guard.validate();
        try self.position.validate();
        try self.roots.validate();
        try self.identity.requireObject(self.guard.source.target.interpretation.object);
        if (!std.meta.eql(self.source.owner, self.identity.begin) or self.last_statement == 0 or self.position.partition != self.guard.source.observed.partition or
            self.position.next_lsn <= self.guard.source.observed.next_lsn) return error.InvalidTransactionWorkspace;
    }

    pub fn requireSource(self: Workspace, source: Source, pin: x.Pin) !void {
        try self.validate();
        if (!std.meta.eql(self.identity, source.identity) or !std.meta.eql(self.source, pin) or !std.meta.eql(self.guard, source.guard)) return error.InvalidTransactionWorkspace;
    }
};

pub const Provisional = struct {
    statement: x.Statement,
    target: p.DocumentOperation.Target,
    revision: u64,
    state: ?d.Content,
    pub fn validate(self: Provisional) !void {
        try self.statement.validate();
        try self.target.validate();
        try self.statement.transaction.requireObject(self.target.partition.interpretation.object);
        if (self.state) |v| try v.validate();
        if (self.revision == 0) return error.InvalidTransactionWorkspace;
    }
};
