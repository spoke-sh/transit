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
