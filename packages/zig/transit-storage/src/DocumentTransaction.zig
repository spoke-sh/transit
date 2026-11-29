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
    row_keys: ?pages.Reference,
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
        inline for (.{ self.heads, self.row_keys, self.revisions, self.replicas, self.operations }) |maybe| if (maybe) |ref| {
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

    rows: @import("DocumentRowStatement.zig").Request,

    pub fn partition(self: Change) p.DocumentOperation.Partition {
        return switch (self) {
            .mutation => |v| v.target.partition,
            .deletion => |v| v.expected.target.partition,
            .rows => |v| v.basis.source.target,
        };
    }

    pub fn content(self: Change) ?d.Content {
        return switch (self) {
            .mutation => |v| v.payload,
            .rows => |v| v.plan,
            .deletion => null,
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
        try statement.transaction.requireObject(self.partition().interpretation.object);
        if (op.principal != statement.transaction.begin.principal or std.meta.eql(op, statement.transaction.begin) or
            !std.meta.eql(statement.intent, try self.digest())) return error.TransactionStatementConflict;
    }
};

/// Logical indexes only. Read leases, archive metadata, physical checkpoints
/// and other transactions' ownership stay with the live partition.
pub const Roots = struct {
    heads: ?pages.Reference,
    row_keys: ?pages.Reference,
    revisions: ?pages.Reference,
    replicas: ?pages.Reference,
    operations: ?pages.Reference,
    pub fn fromSource(source: Source) Roots {
        return .{ .heads = source.heads, .row_keys = source.row_keys, .revisions = source.revisions, .replicas = source.replicas, .operations = source.operations };
    }
    pub fn fromPartition(root: anytype) Roots {
        return .{ .heads = root.documents_root, .row_keys = root.row_keys, .revisions = root.revisions_root, .replicas = root.replicas_root, .operations = root.operations_root };
    }
    pub fn install(self: Roots, root: anytype) void {
        root.documents_root = self.heads;
        root.row_keys = self.row_keys;
        root.revisions_root = self.revisions;
        root.replicas_root = self.replicas;
        root.operations_root = self.operations;
    }
    pub fn validate(self: Roots) !void {
        inline for (.{ self.heads, self.row_keys, self.revisions, self.replicas, self.operations }) |maybe| if (maybe) |ref| {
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

/// Keyset reads are relative to the supplied lower bound in one exact
/// transaction workspace. The caller must keep the same revision across pages.
pub const Read = union(enum) {
    guard: p.DocumentOperation.Partition,
    head: p.DocumentOperation.Target,
    row: @import("DocumentRow.zig").Read,
    members: struct { target: p.DocumentOperation.Partition, after: ?[16]u8, limit: u8 },
    causal_path: struct { target: p.DocumentOperation.Target, path: []const []const u8 },

    pub fn partition(self: Read) p.DocumentOperation.Partition {
        return switch (self) {
            .guard => |v| v,
            .head => |v| v.partition,
            .row => |v| v.target,
            .members => |v| v.target,
            .causal_path => |v| v.target.partition,
        };
    }
    pub fn validate(self: Read) !void {
        switch (self) {
            inline .head, .guard => |v| try v.validate(),
            .row => |v| {
                try v.validate();
                if (v.source != null) return error.InvalidTransactionRead;
            },
            .members => |v| {
                try v.target.validate();
                if (v.limit == 0 or v.limit > max_members) return error.InvalidTransactionRead;
            },
            .causal_path => |v| {
                try v.target.validate();
                if (v.path.len == 0 or v.path.len > std.math.maxInt(u16)) return error.DocumentPathCapacity;
                for (v.path) |name| if (name.len == 0 or !std.unicode.utf8ValidateSlice(name)) return error.InvalidLogicalOperation;
            },
        }
    }
};
const max_members = 8;
const Head = p.DocumentOperation.Read.Collection.Head;
pub const ReadResult = union(enum) {
    guard: p.Transaction.DocumentGuard,
    head: ?Head,
    row: @import("DocumentRow.zig").View,
    members: struct { heads: [max_members]?Head = @splat(null), count: u8 = 0, complete: bool = false },
    causal_path: struct {
        head: ?Head,
        path: [32]u8,
        status: ?@import("transit_document").CausalTree(@import("DocumentIndex.zig")).Status,
        alternatives: u32,
    },

    pub fn validate(self: ReadResult, memory: std.mem.Allocator, request: Read) !void {
        try request.validate();
        switch (request) {
            .guard => |target| {
                if (self != .guard) return error.InvalidTransactionRead;
                try self.guard.validate();
                try self.guard.source.target.requireSame(target);
            },
            .row => |v| {
                if (self != .row) return error.InvalidTransactionRead;
                try self.row.validate(memory, v);
            },
            .head => |v| {
                if (self != .head) return error.InvalidTransactionRead;
                if (self.head) |head| {
                    try head.validate();
                    try v.requireHistorical(head.basis().target);
                }
            },
            .members => |v| {
                if (self != .members or self.members.count > v.limit or (self.members.count == 0 and !self.members.complete)) return error.InvalidTransactionRead;
                var previous = v.after;
                for (self.members.heads, 0..) |item, i| {
                    if ((item != null) != (i < self.members.count)) return error.InvalidTransactionRead;
                    const head = item orelse continue;
                    try head.validate();
                    const target = head.basis().target;
                    try v.target.requireHistorical(target.partition);
                    if (previous) |id| if (std.mem.order(u8, &id, &target.document) != .lt) return error.InvalidTransactionRead;
                    previous = target.document;
                }
            },
            .causal_path => |v| {
                if (self != .causal_path) return error.InvalidTransactionRead;
                const result = self.causal_path;
                if (!std.meta.eql(result.path, try @import("DocumentPartition.zig").pathHash(v.path))) return error.InvalidTransactionRead;
                if (result.head) |head| {
                    try head.validate();
                    try v.target.requireHistorical(head.basis().target);
                }
                if ((result.status != null) != (result.head != null and result.head.? == .live)) return error.InvalidTransactionRead;
                if (result.status) |status| {
                    switch (status) {
                        .conflict => if (result.alternatives < 2) return error.InvalidTransactionRead,
                        .value, .null_value => if (result.alternatives != 1) return error.InvalidTransactionRead,
                        .missing, .type_error => if (result.alternatives != 0) return error.InvalidTransactionRead,
                    }
                } else if (result.alternatives != 0) return error.InvalidTransactionRead;
            },
        }
    }
};

pub const Provisional = struct {
    statement: x.Statement,
    result: union(enum) {
        edit: struct { target: p.DocumentOperation.Target, revision: u64, state: ?d.Content },
        rows: struct { target: p.DocumentOperation.Partition, matched: u64, changed: u64, changes_digest: [32]u8 },
    },

    pub fn requireChange(self: Provisional, statement: x.Statement, change: Change) !void {
        try self.statement.validate();
        if (!std.meta.eql(statement, self.statement)) return error.TransactionStatementConflict;
        try change.requireStatement(statement);
        switch (self.result) {
            .edit => |edit| {
                const target = switch (change) {
                    .mutation => |mutation| mutation.target,
                    .deletion => |deletion| deletion.expected.target,
                    .rows => return error.InvalidTransactionWorkspace,
                };
                if (!std.meta.eql(target, edit.target) or edit.revision == 0 or (change == .mutation) != (edit.state != null)) return error.InvalidTransactionWorkspace;
                if (edit.state) |state| try state.validate();
            },
            .rows => |rows| {
                if (change != .rows or !std.meta.eql(change.partition(), rows.target) or rows.changed > rows.matched or (change.rows.kind != .update and rows.changed != rows.matched) or std.mem.allEqual(u8, &rows.changes_digest, 0)) return error.InvalidTransactionWorkspace;
            },
        }
    }
};

pub const Preparation = struct {
    definition: p.Growth.Definition,
    coordination: u64,
    binding: @import("TransactionDecisionLog.zig").Binding,
    guard: x.DocumentGuard,
    source: x.Pin,
    actions: x.Directory,
    predecessor: @import("DocumentPartitionRecord.zig").Root,
    successor: Roots,

    pub fn owner(self: Preparation) d.Operation {
        return self.binding.begin.identity.begin;
    }
    pub fn validate(self: Preparation) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.binding.validate();
        try self.predecessor.validate();
        try self.guard.validate();
        try self.successor.validate();
        try self.actions.validate();
        try self.source.content.validate();
        const target = self.guard.source.target;
        try self.binding.begin.identity.requireObject(target.interpretation.object);
        if (self.predecessor.transaction != null or self.predecessor.declared.retired or self.predecessor.reads_root == null or
            self.coordination == 0 or self.coordination == self.predecessor.initialization.partition or self.coordination == self.binding.begin.catalog.partition or
            !std.meta.eql(self.source.owner, self.owner()) or self.actions.count == 0 or self.actions.count > self.binding.attempt.last_statement or
            !std.meta.eql(self.predecessor.declared.declaration.interpretation, target.interpretation) or self.predecessor.initialization.ordinal != target.partition or
            self.predecessor.changed_next_lsn != self.guard.source.changed_next_lsn or !std.meta.eql(self.guard.source.heads_digest, if (self.predecessor.documents_root) |v| @as(?[32]u8, v.digest) else null) or
            self.guard.source.observed.partition != self.predecessor.initialization.partition or self.guard.source.observed.next_lsn > self.predecessor.next_lsn or
            std.meta.eql(self.predecessor.operations_root, self.successor.operations)) return error.InvalidDocumentTransaction;
        _ = try self.preparedPosition();
    }
    pub fn preparedPosition(self: Preparation) !d.Position {
        return .{ .partition = self.predecessor.initialization.partition, .next_lsn = try std.math.add(u64, self.predecessor.next_lsn, self.actions.count) };
    }
    pub fn prepared(self: Preparation, handle: x.Pin) !x.Prepared {
        if (!std.meta.eql(handle.owner, self.owner())) return error.TransactionIdentityConflict;
        const guard: x.Guard = .{ .document = self.guard };
        const value: x.Prepared = .{ .attempt = self.binding.attempt, .predecessor = guard, .target = guard.target(), .successor = handle.content, .position = try self.preparedPosition() };
        try value.validate();
        return value;
    }
    pub fn decision(self: Preparation, allocator: std.mem.Allocator, log: @import("TransitLog.zig").Log, objects: @import("TransitObjectStore.zig").ObjectStore, handle: x.Pin) !?x.Decision {
        var journal = try @import("TransactionDecisionLog.zig").init(allocator, log, objects, self.coordination, self.binding);
        try journal.recover();
        const outcome = journal.decision orelse return null;
        if (outcome.outcome == .committed) {
            var directory = try @import("TransactionDirectory.zig").init(allocator, objects, self.binding.begin.identity, .preparations, self.binding.begin.limits.participants, 1, 1024 * 1024);
            defer directory.deinit();
            try directory.restore(outcome.prepared);
            const expected = try self.prepared(handle);
            const selected = try directory.get(expected.target) orelse return error.InvalidTransactionPreparation;
            if (!std.meta.eql(selected.prepared, expected)) return error.InvalidTransactionPreparation;
        }
        return outcome;
    }
};
const PreparationCodec = @import("TransactionSourceCodec.zig").For(Preparation, "document-tx-preparations", "DTXPREP1", 32 * 1024, error.InvalidTransactionPreparation, error.TransactionPreparationMissing);
pub const stagePreparation = PreparationCodec.stageSource;
pub const loadPreparation = PreparationCodec.loadSource;
pub const preparationKey = PreparationCodec.sourceKey;
