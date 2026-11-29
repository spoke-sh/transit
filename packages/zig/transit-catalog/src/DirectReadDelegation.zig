//! Original-caller permission for one executor to capture/read/close one Table
//! pin. These bytes never replace current native caller or executor checks.
const std = @import("std");
const c = @import("root.zig");
const p = c.protocol;
const d = p.DataLifecycle;
const w = c.DirectTableProtocol;
const Self = @This();
pub const Borrow = @import("DirectReadBorrow.zig");

/// A Document grant names the immutable acquisition and its sole release.
pub const DocumentGrant = struct {
    kind: enum(u8) { revision, collection },
    partition: u32,
    document: [16]u8,
    request_digest: [32]u8,
    release_operation: u64,

    pub fn init(work: c.DirectDocumentData.Work, release_operation: u64) !DocumentGrant {
        try work.validate();
        const kind: @FieldType(DocumentGrant, "kind") = switch (work) {
            .read => |request| if (request.through_revision != null) .revision else return error.InvalidTableDelegation,
            .collection_read => .collection,
            else => return error.InvalidTableDelegation,
        };
        if (release_operation == 0 or release_operation == work.identity().operation) return error.InvalidTableDelegation;
        return .{ .kind = kind, .partition = work.target().partition, .document = if (work == .read) work.read.target.document else @splat(0), .request_digest = try p.Json.hashBounded("transit.document.delegated-read.v1", work, 8192), .release_operation = release_operation };
    }

    fn requireWork(self: DocumentGrant, binding: Binding, work: c.DirectDocumentData.Work) !void {
        const release = switch (work) {
            .read, .collection_read => {
                if (!std.meta.eql(work.identity(), binding.owner) or !std.meta.eql(self, try init(work, self.release_operation))) return error.TableDelegationDenied;
                return;
            },
            .read_release => |value| if (self.kind == .revision and std.meta.eql(value.target.document, self.document)) value.read else return error.TableDelegationDenied,
            .collection_release => |value| if (self.kind == .collection) value.read else return error.TableDelegationDenied,
            else => return error.TableDelegationDenied,
        };
        var expected = binding.owner;
        expected.operation = self.release_operation;
        if (!std.meta.eql(work.identity(), expected) or !std.meta.eql(release.owner, binding.owner)) return error.TableDelegationDenied;
    }

    fn requireReceipt(self: DocumentGrant, grant: Self, receipt: anytype) !void {
        const work: c.DirectDocumentData.Work = if (@TypeOf(receipt) == p.DocumentOperation.Read.Receipt) .{ .read = receipt.request } else .{ .collection_read = receipt.request };
        try self.requireWork(grant.binding, work);
        try grant.requireSource(work.target().interpretation, if (@TypeOf(receipt) == p.DocumentOperation.Read.Receipt) receipt.cut.accepted else receipt.cut.observed);
    }

    fn allow(self: DocumentGrant, grant: Self, request: c.DirectDocumentData.Request) !void {
        const target = request.target();
        if (!std.meta.eql(target.interpretation, grant.binding.interpretation) or target.partition != self.partition) return error.TableDelegationDenied;
        switch (request) {
            .apply => |value| try self.requireWork(grant.binding, value.work),
            .original => |work| try self.requireWork(grant.binding, work),
            .read_eligibility => |v| {
                if (v.work != .read and v.work != .collection_read or !std.meta.eql(v.expected, grant.binding.expected)) return error.TableDelegationDenied;
                try self.requireWork(grant.binding, v.work);
            },
            .retained_source => |source| switch (source) {
                inline else => |receipt| try self.requireReceipt(grant, receipt),
            },
            .row => |value| {
                const receipt = value.source orelse return error.TableDelegationDenied;
                if (value.max_bytes > receipt.request.max_bytes) return error.TableDelegationDenied;
                try self.requireReceipt(grant, receipt);
            },
            inline .cursor, .collection_cursor => |receipt| try self.requireReceipt(grant, receipt),
            inline .causal_cursor, .causal_page, .sequence_cursor, .sequence_child, .sequence_page, .ordered_cursor, .ordered_page, .ordered_node, .collection_page => |value| try self.requireReceipt(grant, value.receipt),
            .revision => |cursor| {
                if (self.kind != .revision or !std.meta.eql(cursor.read.owner, grant.binding.owner) or !std.meta.eql(cursor.coverage.cut.target.document, self.document)) return error.TableDelegationDenied;
                try grant.requireSource(target.interpretation, cursor.coverage.cut.accepted);
            },
            else => return error.TableDelegationDenied,
        }
    }
};

pub const Binding = struct {
    definition: p.Growth.Definition,
    connection: w.Connection,
    executor: u64,
    interpretation: d.Definition,
    expected: d.Position,
    selection: w.CaptureSelection = .exact,
    owner: d.Operation,
    /// A history grant follows this object from the original cut until closure.
    /// A snapshot grant authorizes only the exact originally captured cut.
    retention: c.storage.TablePartition.Retention,
    /// Application-owned immutable work commitment. The data owner enforces
    /// the Table/pin scope; this digest does not prove honest computation.
    purpose: [32]u8,
    /// Copy this exact retained pin into owner. The source is needed only on
    /// first acceptance; the independently owned copy survives source release.
    copied_from: ?c.storage.TablePartition.SnapshotHandle = null,
    projection: ?d.Definition = null,
    /// Binds a KV read to one binary prefix, original pin and exact source.
    kv_prefix: ?[32]u8 = null,
    document: ?DocumentGrant = null,

    pub fn jsonStringify(self: Binding, out: *std.json.Stringify) !void {
        try out.beginObject();
        inline for (@typeInfo(Binding).@"struct".field_names) |name| {
            if (comptime !std.mem.eql(u8, name, "kv_prefix") and !std.mem.eql(u8, name, "document")) {
                try out.objectField(name);
                try p.Json.write(@field(self, name), out);
            }
        }
        if (self.kv_prefix) |prefix| {
            try out.objectField("kv_prefix");
            try p.Json.write(prefix, out);
        }
        if (self.document) |document| {
            try out.objectField("document");
            try p.Json.write(document, out);
        }
        try out.endObject();
    }

    pub fn validate(self: Binding) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.connection.validate();
        try self.interpretation.validate();
        try self.expected.validate();
        try self.connection.object(self.interpretation.object);
        try self.connection.owner(self.owner);
        if (self.executor > p.max_counter or self.expected.next_lsn == 0 or std.mem.allEqual(u8, &self.purpose, 0)) return error.InvalidTableDelegation;
        if (self.selection == .current and self.retention != .snapshot) return error.InvalidTableDelegation;
        if (self.kv_prefix != null and (self.selection != .exact or self.retention != .snapshot or self.copied_from != null or self.projection != null)) return error.InvalidTableDelegation;
        if (self.document) |grant| {
            if (self.selection != .exact or self.retention != .snapshot or self.copied_from != null or self.projection != null or self.kv_prefix != null or
                grant.release_operation == 0 or grant.release_operation == self.owner.operation or std.mem.allEqual(u8, &grant.request_digest, 0) or
                (grant.kind == .collection and !std.mem.allEqual(u8, &grant.document, 0))) return error.InvalidTableDelegation;
        }
        if (self.projection) |target| {
            try target.validate();
            if (self.copied_from == null or !std.meta.eql(target.object, self.interpretation.object) or target.revision < self.interpretation.revision) return error.InvalidTableDelegation;
        }
        if (self.copied_from) |source| {
            try source.owner.validate();
            try source.content.validate();
            if (self.selection != .exact or self.retention != .snapshot or
                !std.meta.eql(source.owner.scope, self.connection.scope) or std.meta.eql(source.owner, self.owner)) return error.InvalidTableDelegation;
        }
    }
    pub fn context(self: Binding, allocator: std.mem.Allocator) ![32]u8 {
        try self.validate();
        const bytes = try p.Json.valueAlloc(allocator, self);
        defer allocator.free(bytes);
        var hash = std.crypto.hash.sha2.Sha256.init(.{});
        hash.update("transit.table.read-delegation.v1\x00");
        hash.update(bytes);
        return hash.finalResult();
    }
};

binding: Binding,
proof: p.Authorization.Proof,

/// Fresh authorization for closure of this exact original grant. It cannot
/// authorize snapshot disclosure or replace the grant used by accepted work.
/// Compact bytes travel in a bounded native cleanup command; all other claim
/// fields are reconstructed from the immutable original grant.
pub const Closure = struct {
    credential_epoch: u64,
    signature: [64]u8,
    pub const encoded_bytes = 72;

    pub fn context(original: Self, allocator: std.mem.Allocator) ![32]u8 {
        const bytes = try original.encode(allocator);
        var hash = std.crypto.hash.sha2.Sha256.init(.{});
        hash.update("transit.table.pin-closure.v1\x00");
        hash.update(&bytes);
        return hash.finalResult();
    }
    pub fn prepare(client: c.DirectTableClient, original: Self) !Closure {
        if (client.delegation != null or client.closure != null or client.borrow != null or !std.meta.eql(client.connection, original.binding.connection)) return error.InvalidTableDelegation;
        const native: c.client.AuthorizationClient = .{ .transport = client.authority, .realm = client.connection.scope.realm, .principal = client.connection.principal, .role = client.connection.role, .key = client.key };
        const signed = (try native.proof(client.connection.audience, try context(original, client.allocator))).signed;
        return .{ .credential_epoch = signed.claim.credential_epoch, .signature = signed.signature };
    }
    pub fn proof(self: Closure, original: Self, allocator: std.mem.Allocator) !p.Authorization.Proof {
        var claim = original.proof.claim;
        claim.credential_epoch = self.credential_epoch;
        claim.context = try context(original, allocator);
        try claim.validate();
        return .{ .claim = claim, .signature = self.signature };
    }
    pub fn allow(action: w.Action) !void {
        // Exact-frontier pin acquisition may be needed to tombstone an
        // uncertain original request. No schema or row disclosure is allowed.
        switch (action) {
            .pin, .retain_history, .pin_status, .release => {},
            .document_data => |request| switch (request) {
                .original, .apply, .read_eligibility => {},
                else => return error.TableDelegationDenied,
            },
            .kv => |request| switch (request) {
                .pin, .hold, .release => {},
                else => return error.TableDelegationDenied,
            },
            else => return error.TableDelegationDenied,
        }
    }
    pub fn encode(self: Closure) ![Closure.encoded_bytes]u8 {
        try p.Authorization.revision(self.credential_epoch);
        var bytes: [Closure.encoded_bytes]u8 = undefined;
        std.mem.writeInt(u64, bytes[0..8], self.credential_epoch, .little);
        bytes[8..].* = self.signature;
        return bytes;
    }
    pub fn decode(bytes: []const u8) !Closure {
        if (bytes.len != Closure.encoded_bytes) return error.InvalidTableDelegation;
        const value: Closure = .{ .credential_epoch = std.mem.readInt(u64, bytes[0..8], .little), .signature = bytes[8..][0..64].* };
        _ = try value.encode();
        return value;
    }
};

/// Bounded canonical storage for the original grant. Repeated claim fields are
/// constrained by validate; decoding never supplies a missing definition/epoch.
pub const encoded_bytes = 433;
pub fn encode(self: Self, allocator: std.mem.Allocator) ![encoded_bytes]u8 {
    try self.validate(allocator);
    var bytes: [encoded_bytes]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&bytes);
    try writer.writeAll("TRG1");
    try writer.writeAll(&p.Growth.definition_bytes);
    const connection = self.binding.connection;
    inline for (.{ "realm", "resource", "catalog" }) |field| try writer.writeInt(u64, @field(connection.scope, field), .little);
    try writer.writeInt(u64, connection.branch, .little);
    try writer.writeInt(u64, connection.audience, .little);
    try writer.writeInt(u64, connection.principal, .little);
    try writer.writeByte(@intFromBool(connection.role != null));
    try writer.writeInt(u64, connection.role orelse 0, .little);
    try writer.writeInt(u64, self.binding.executor, .little);
    try writer.writeInt(u64, self.binding.interpretation.object.object, .little);
    try writer.writeInt(u64, self.binding.interpretation.revision, .little);
    try writer.writeAll(&self.binding.interpretation.digest);
    try writer.writeInt(u64, self.binding.expected.partition, .little);
    try writer.writeInt(u64, self.binding.expected.next_lsn, .little);
    try writer.writeInt(u64, self.binding.owner.operation, .little);
    try writer.writeByte(@backingInt(self.binding.retention));
    try writer.writeByte(@backingInt(self.binding.selection));
    try writer.writeAll(&self.binding.purpose);
    try writer.writeInt(u64, self.proof.claim.credential_epoch, .little);
    try writer.writeAll(&self.proof.claim.context);
    try writer.writeAll(&self.proof.signature);
    try writer.writeByte(if (self.binding.document != null) 3 else if (self.binding.kv_prefix != null) 2 else @intFromBool(self.binding.copied_from != null));
    if (self.binding.copied_from) |source| {
        inline for (.{ "realm", "resource", "catalog" }) |field| try writer.writeInt(u64, @field(source.owner.scope, field), .little);
        try writer.writeInt(u64, source.owner.principal, .little);
        try writer.writeInt(u64, source.owner.operation, .little);
        try writer.writeInt(u64, source.content.bytes, .little);
        try writer.writeAll(&source.content.sha256);
    } else if (self.binding.kv_prefix) |digest| {
        try writer.writeAll(&digest);
        try writer.splatByteAll(0, 48);
    } else if (self.binding.document) |grant| {
        try writer.writeByte(@backingInt(grant.kind));
        try writer.writeInt(u32, grant.partition, .little);
        try writer.writeInt(u64, grant.release_operation, .little);
        try writer.writeAll(&grant.document);
        try writer.writeAll(&grant.request_digest);
        try writer.splatByteAll(0, 19);
    } else try writer.splatByteAll(0, 80);
    try writer.writeByte(@intFromBool(self.binding.projection != null));
    if (self.binding.projection) |target| {
        try writer.writeInt(u64, target.revision, .little);
        try writer.writeAll(&target.digest);
    } else try writer.splatByteAll(0, 40);
    std.debug.assert(writer.end == bytes.len);
    return bytes;
}
pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) !Self {
    if (bytes.len != encoded_bytes) return error.InvalidTableDelegation;
    var reader: std.Io.Reader = .fixed(bytes);
    if (!std.mem.eql(u8, try reader.take(4), "TRG1")) return error.InvalidTableDelegation;
    if (!std.mem.eql(u8, try reader.take(32), &p.Growth.definition_bytes)) return error.IncompatibleDefinition;
    var connection: w.Connection = .{
        .scope = .{ .realm = try reader.takeInt(u64, .little), .resource = try reader.takeInt(u64, .little), .catalog = try reader.takeInt(u64, .little) },
        .branch = try reader.takeInt(u64, .little),
        .audience = try reader.takeInt(u64, .little),
        .principal = try reader.takeInt(u64, .little),
        .role = null,
    };
    const present = try reader.takeByte();
    const role = try reader.takeInt(u64, .little);
    if (present > 1 or (present == 0 and role != 0)) return error.InvalidTableDelegation;
    if (present == 1) connection.role = role;
    const executor = try reader.takeInt(u64, .little);
    const interpretation: d.Definition = .{
        .object = .{ .scope = connection.scope, .branch = connection.branch, .object = try reader.takeInt(u64, .little) },
        .revision = try reader.takeInt(u64, .little),
        .digest = (try reader.takeArray(32)).*,
    };
    const expected: d.Position = .{ .partition = try reader.takeInt(u64, .little), .next_lsn = try reader.takeInt(u64, .little) };
    const operation = try reader.takeInt(u64, .little);
    const retention = std.enums.fromInt(c.storage.TablePartition.Retention, try reader.takeByte()) orelse return error.InvalidTableDelegation;
    const selection = std.enums.fromInt(w.CaptureSelection, try reader.takeByte()) orelse return error.InvalidTableDelegation;
    const purpose = (try reader.takeArray(32)).*;
    var result: Self = .{
        .binding = .{ .definition = p.Growth.current_definition, .connection = connection, .executor = executor, .interpretation = interpretation, .expected = expected, .selection = selection, .owner = .{ .scope = connection.scope, .principal = connection.principal, .operation = operation }, .retention = retention, .purpose = purpose },
        .proof = .{
            .claim = .{ .definition = p.Growth.current_definition, .realm = connection.scope.realm, .principal = connection.principal, .role = connection.role, .audience = connection.audience, .credential_epoch = try reader.takeInt(u64, .little), .context = (try reader.takeArray(32)).* },
            .signature = (try reader.takeArray(64)).*,
        },
    };
    const copied = try reader.takeByte();
    if (copied == 0) {
        if (!std.mem.allEqual(u8, try reader.take(80), 0)) return error.InvalidTableDelegation;
    } else if (copied == 1) {
        result.binding.copied_from = .{
            .owner = .{ .scope = .{ .realm = try reader.takeInt(u64, .little), .resource = try reader.takeInt(u64, .little), .catalog = try reader.takeInt(u64, .little) }, .principal = try reader.takeInt(u64, .little), .operation = try reader.takeInt(u64, .little) },
            .content = .{ .bytes = try reader.takeInt(u64, .little), .sha256 = (try reader.takeArray(32)).* },
        };
    } else if (copied == 2) {
        result.binding.kv_prefix = (try reader.takeArray(32)).*;
        if (!std.mem.allEqual(u8, try reader.take(48), 0)) return error.InvalidTableDelegation;
    } else if (copied == 3) {
        result.binding.document = .{
            .kind = std.enums.fromInt(@FieldType(DocumentGrant, "kind"), try reader.takeByte()) orelse return error.InvalidTableDelegation,
            .partition = try reader.takeInt(u32, .little),
            .release_operation = try reader.takeInt(u64, .little),
            .document = (try reader.takeArray(16)).*,
            .request_digest = (try reader.takeArray(32)).*,
        };
        if (!std.mem.allEqual(u8, try reader.take(19), 0)) return error.InvalidTableDelegation;
    } else return error.InvalidTableDelegation;
    const projected = try reader.takeByte();
    if (projected == 0) {
        if (!std.mem.allEqual(u8, try reader.take(40), 0)) return error.InvalidTableDelegation;
    } else if (projected == 1) {
        result.binding.projection = .{ .object = interpretation.object, .revision = try reader.takeInt(u64, .little), .digest = (try reader.takeArray(32)).* };
    } else return error.InvalidTableDelegation;
    try result.validate(allocator);
    return result;
}

pub fn validate(self: Self, allocator: std.mem.Allocator) !void {
    try self.binding.validate();
    try self.proof.claim.validate();
    const connection = self.binding.connection;
    const claim = self.proof.claim;
    if (claim.realm != connection.scope.realm or claim.principal != connection.principal or claim.role != connection.role or claim.audience != connection.audience or
        !std.mem.eql(u8, &claim.context, &try self.binding.context(allocator))) return error.InvalidTableDelegation;
}

/// The original caller signs once, before saving accepted work. Recovery must
/// retain this proof and its credential epoch; it must not sign as that caller
/// with the executor's key or silently replace a revoked delegation.
pub fn prepare(client: c.DirectTableClient, binding: Binding) !Self {
    try binding.validate();
    if (client.delegation != null or client.borrow != null or client.closure != null or !std.meta.eql(binding.connection, client.connection)) return error.InvalidTableDelegation;
    const native: c.client.AuthorizationClient = .{ .transport = client.authority, .realm = client.connection.scope.realm, .principal = client.connection.principal, .role = client.connection.role, .key = client.key };
    return .{ .binding = binding, .proof = (try native.proof(client.connection.audience, try binding.context(client.allocator))).signed };
}

pub fn requirePin(self: Self, object: d.Object, owner: d.Operation) !void {
    if (!std.meta.eql(object, self.binding.interpretation.object) or !std.meta.eql(owner, self.binding.owner)) return error.TableDelegationDenied;
}

pub fn requireSource(self: Self, interpretation: d.Definition, position: d.Position) !void {
    if (!std.meta.eql(interpretation, self.binding.interpretation) or position.partition != self.binding.expected.partition or
        (if (self.binding.selection == .exact) position.next_lsn != self.binding.expected.next_lsn else position.next_lsn < self.binding.expected.next_lsn)) return error.TableDelegationDenied;
}
pub fn requireHistory(self: Self, interpretation: d.Definition, position: d.Position) !void {
    if (self.binding.retention != .history or !std.meta.eql(interpretation.object, self.binding.interpretation.object) or
        position.partition != self.binding.expected.partition or position.next_lsn < self.binding.expected.next_lsn) return error.TableDelegationDenied;
    if (position.next_lsn == self.binding.expected.next_lsn) try self.requireSource(interpretation, position);
}

/// No name lookup, general metadata discovery, new target, mutation, policy
/// operation or delegation chain. The owner checks the retained root itself.
pub fn allow(self: Self, action: w.Action) !void {
    if (self.binding.document) |grant| {
        if (action != .document_data) return error.TableDelegationDenied;
        return grant.allow(self, action.document_data);
    }
    if (self.binding.kv_prefix) |digest| {
        if (action != .kv) return error.TableDelegationDenied;
        const request = action.kv;
        try self.requirePin(request.target(), request.identity() orelse return error.TableDelegationDenied);
        switch (request) {
            .prefix => |input| {
                if (!std.meta.eql(try c.DirectKV.Prefix.signedPrefix(input.prefix), digest)) return error.TableDelegationDenied;
            },
            .pin => |input| {
                if (!std.meta.eql(input.expected, self.binding.expected)) return error.TableDelegationDenied;
            },
            .hold => |input| try self.requireSource(input.interpretation, input.expected),
            .retained, .release => {},
            else => return error.TableDelegationDenied,
        }
        return;
    }
    switch (action) {
        inline .pin, .retain_history => |value, tag| {
            if ((tag == .retain_history) != (self.binding.retention == .history)) return error.TableDelegationDenied;
            if (value.selection != self.binding.selection) return error.TableDelegationDenied;
            if (value.interpretation) |interpretation| if (!std.meta.eql(interpretation, self.binding.interpretation)) return error.TableDelegationDenied;
            try self.requirePin(value.object, value.owner);
            if (!std.meta.eql(value.expected, self.binding.expected)) return error.TableDelegationDenied;
        },
        .history_start => |value| {
            if (self.binding.retention != .history) return error.TableDelegationDenied;
            try self.requirePin(value.object, value.handle.owner);
        },
        .history => |value| {
            if (self.binding.retention != .history or value.from.partition != self.binding.expected.partition or value.from.next_lsn < self.binding.expected.next_lsn) return error.TableDelegationDenied;
            try self.requirePin(value.snapshot.object, value.snapshot.handle.owner);
        },
        .history_source => |value| try self.requireHistoryPoint(value),
        .history_scan => |value| try self.requireHistoryPoint(value.source),
        .pin_status => |value| try self.requirePin(value.object, value.owner),
        inline .snapshot, .release => |value| try self.requirePin(value.object, value.handle.owner),
        inline .scan, .column_scan, .filter_scan, .read_key, .key_range => |value| try self.requirePin(value.snapshot.object, value.snapshot.handle.owner),
        .schema_projection => |request| {
            const target = self.binding.projection orelse return error.TableDelegationDenied;
            switch (request) {
                .prepare => |input| {
                    if (!std.meta.eql(input.source.interpretation, self.binding.interpretation) or input.target == null or !std.meta.eql(input.target.?.interpretation, target)) return error.TableDelegationDenied;
                },
                .scan => |input| {
                    if (!std.meta.eql(input.target.interpretation, target) or input.source != .snapshot) return error.TableDelegationDenied;
                    try self.requirePin(input.source.snapshot.object, input.source.snapshot.handle.owner);
                },
            }
        },
        .check_set => |values| for (values) |value| switch (value) {
            .snapshot => |snapshot| try self.requirePin(snapshot.object, snapshot.handle.owner),
            .access, .current_state, .current_document, .current_connector, .historical, .dependency => return error.TableDelegationDenied,
        },
        else => return error.TableDelegationDenied,
    }
}

fn requireHistoryPoint(self: Self, value: w.Historical) !void {
    if (self.binding.retention != .history or value.point.position.partition != self.binding.expected.partition or value.point.position.next_lsn < self.binding.expected.next_lsn) return error.TableDelegationDenied;
    try self.requirePin(value.object, value.point.lease.owner);
}

test "direct read delegation binds one caller role, executor, definition, pin and purpose" {
    const t = std.testing;
    const binding: Binding = .{
        .definition = p.Growth.current_definition,
        .connection = .{ .scope = .{ .realm = 1, .resource = 2, .catalog = 3 }, .branch = 1, .audience = 4, .principal = 5, .role = 6 },
        .executor = 7,
        .interpretation = .{ .object = .{ .scope = .{ .realm = 1, .resource = 2, .catalog = 3 }, .branch = 1, .object = 8 }, .revision = 9, .digest = @splat(10) },
        .expected = .{ .partition = 2, .next_lsn = 15 },
        .owner = .{ .scope = .{ .realm = 1, .resource = 2, .catalog = 3 }, .principal = 5, .operation = 11 },
        .retention = .snapshot,
        .purpose = @splat(12),
    };
    const key = try p.Ed25519.KeyPair.generateDeterministic(@splat(13));
    const original: Self = .{ .binding = binding, .proof = try p.Authorization.Proof.sign(.{
        .definition = p.Growth.current_definition,
        .realm = 1,
        .principal = 5,
        .credential_epoch = 14,
        .role = 6,
        .audience = 4,
        .context = try binding.context(t.allocator),
    }, key) };
    // Both scopes authenticate exactly the saved read request, including page
    // budgets and original identity. A retained executor has no write access.
    const partition: p.DocumentOperation.Partition = .{ .definition = binding.definition, .interpretation = binding.interpretation, .partition = 0 };
    const reads = [_]c.DirectDocumentData.Work{
        .{ .collection_read = .{ .target = partition, .operation = binding.owner, .max_steps = 9, .max_bytes = 1024, .page_heads = 1, .page_bytes = 512 } },
        .{ .read = .{ .target = .{ .partition = partition, .document = @splat(3) }, .operation = binding.owner, .from_revision = 1, .through_revision = 1, .max_steps = 9, .max_bytes = 1024 } },
    };
    for (reads) |read| {
        var scoped = original;
        scoped.binding.document = try DocumentGrant.init(read, 45);
        var claim = original.proof.claim;
        claim.context = try scoped.binding.context(t.allocator);
        scoped.proof = try p.Authorization.Proof.sign(claim, key);
        try t.expectEqualDeep(scoped, try decode(t.allocator, &try scoped.encode(t.allocator)));
        try scoped.allow(.{ .document_data = .{ .original = read } });
        try scoped.allow(.{ .document_data = .{ .apply = .{ .work = read, .payload = null } } });
        try t.expectError(error.TableDelegationDenied, scoped.allow(.{ .document_data = .{ .guard = partition } }));
        try t.expectError(error.TableDelegationDenied, original.allow(.{ .document_data = .{ .original = read } }));
        var changed = read;
        switch (changed) {
            inline .read, .collection_read => |*value| value.max_steps += 1,
            else => unreachable,
        }
        try t.expectError(error.TableDelegationDenied, scoped.allow(.{ .document_data = .{ .original = changed } }));
        const handle: p.DocumentOperation.Read.Handle = .{ .owner = binding.owner, .source = .{ .bytes = 1, .sha256 = @splat(72) } };
        var release_id = binding.owner;
        release_id.operation = 45;
        var release: c.DirectDocumentData.Work = switch (read) {
            .read => |v| .{ .read_release = .{ .target = v.target, .operation = release_id, .read = handle } },
            .collection_read => .{ .collection_release = .{ .target = partition, .operation = release_id, .read = handle } },
            else => unreachable,
        };
        try scoped.allow(.{ .document_data = .{ .original = release } });
        switch (release) {
            inline .read_release, .collection_release => |*v| v.operation.operation += 1,
            else => unreachable,
        }
        try t.expectError(error.TableDelegationDenied, scoped.allow(.{ .document_data = .{ .original = release } }));
    }
    try original.validate(t.allocator);
    try original.proof.verify(key.public_key.toBytes());
    var encoded = try original.encode(t.allocator);
    try t.expectEqualDeep(original, try decode(t.allocator, &encoded));
    try t.expectError(error.InvalidTableDelegation, decode(t.allocator, encoded[0 .. encoded.len - 1]));
    encoded[4] ^= 1;
    try t.expectError(error.IncompatibleDefinition, decode(t.allocator, &encoded));
    encoded = try original.encode(t.allocator);
    encoded[110] ^= 1;
    try t.expectError(error.InvalidTableDelegation, decode(t.allocator, &encoded));
    var limited = original;
    limited.binding.kv_prefix = try c.DirectKV.Prefix.commitment(&.{ 0, 255 });
    limited.proof.claim.context = try limited.binding.context(t.allocator);
    limited.proof = try p.Authorization.Proof.sign(limited.proof.claim, key);
    const kv_bytes = try limited.encode(t.allocator);
    try t.expectEqualDeep(limited, try decode(t.allocator, &kv_bytes));
    const handle: c.storage.TablePartition.SnapshotHandle = .{ .owner = binding.owner, .content = .{ .bytes = 1, .sha256 = @splat(31) } };
    const prefix_action: w.Action = .{ .kv = .{ .prefix = .{ .object = binding.interpretation.object, .source = handle, .prefix = .{ .base64 = "AP8=" }, .after = null, .limits = .{} } } };
    try limited.allow(prefix_action);
    try t.expectError(error.TableDelegationDenied, original.allow(prefix_action));
    try t.expectError(error.TableDelegationDenied, Closure.allow(prefix_action));
    var other_prefix = prefix_action;
    other_prefix.kv.prefix.prefix.base64 = "";
    try t.expectError(error.TableDelegationDenied, limited.allow(other_prefix));
    var other_owner = prefix_action;
    other_owner.kv.prefix.source.owner.operation += 1;
    try t.expectError(error.TableDelegationDenied, limited.allow(other_owner));
    try t.expectError(error.TableDelegationDenied, limited.allow(.{ .kv = .{ .get = .{ .object = binding.interpretation.object, .key = .{ .base64 = "AP8=" }, .source = handle } } }));
    try t.expectError(error.TableDelegationDenied, limited.allow(.{ .snapshot = .{ .object = binding.interpretation.object, .handle = handle } }));
    const hold: w.Action = .{ .kv = .{ .hold = .{ .object = binding.interpretation.object, .owner = binding.owner, .interpretation = binding.interpretation, .expected = binding.expected } } };
    try limited.allow(hold);
    try Closure.allow(hold);
    var foreign = hold;
    foreign.kv.hold.expected.next_lsn += 1;
    try t.expectError(error.TableDelegationDenied, limited.allow(foreign));
    var copy = original;
    copy.binding.copied_from = .{ .owner = .{ .scope = binding.connection.scope, .principal = 20, .operation = 21 }, .content = .{ .bytes = 200, .sha256 = @splat(22) } };
    copy.binding.projection = binding.interpretation;
    var copy_claim = original.proof.claim;
    copy_claim.context = try copy.binding.context(t.allocator);
    copy.proof = try p.Authorization.Proof.sign(copy_claim, key);
    try t.expectEqualDeep(copy, try decode(t.allocator, &try copy.encode(t.allocator)));
    try copy.proof.verify(key.public_key.toBytes());
    try copy.allow(.{ .pin = .{ .object = binding.interpretation.object, .owner = binding.owner, .expected = binding.expected, .selection = .exact } });
    try t.expectError(error.TableDelegationDenied, copy.allow(.{ .check_set = &.{.{ .current_state = .{
        .namespace = 1,
        .kind = .table,
        .guard = .{ .source = .{ .interpretation = binding.interpretation, .accepted = binding.expected }, .changed_lsn = binding.expected.next_lsn },
    } }} }));
    try t.expectError(error.TableDelegationDenied, copy.allow(.{ .check_set = &.{.{ .dependency = .{
        .source = binding.interpretation,
        .dependent = .{ .kind = .application, .interpretation = binding.interpretation },
        .privileges = c.TableAuthority.select,
    } }} }));
    try t.expectError(error.TableDelegationDenied, copy.allow(.{ .release = .{ .object = binding.interpretation.object, .handle = copy.binding.copied_from.? } }));
    const source_declaration: c.storage.TableDeclaration.Stored = .{ .kind = .table, .interpretation = binding.interpretation, .content = .{ .bytes = 200, .sha256 = binding.interpretation.digest }, .schema_fingerprint = @splat(30), .retired = false };
    try copy.allow(.{ .schema_projection = .{ .prepare = .{ .source = source_declaration, .target = source_declaration } } });
    var other_target = source_declaration;
    other_target.interpretation.digest[0] ^= 1;
    try t.expectError(error.TableDelegationDenied, copy.allow(.{ .schema_projection = .{ .prepare = .{ .source = source_declaration, .target = other_target } } }));
    var changed_copy = copy;
    changed_copy.binding.copied_from.?.content.sha256[0] ^= 1;
    try t.expectError(error.InvalidTableDelegation, changed_copy.validate(t.allocator));
    changed_copy = copy;
    changed_copy.binding.projection.?.revision += 1;
    try t.expectError(error.InvalidTableDelegation, changed_copy.validate(t.allocator));
    changed_copy = copy;
    changed_copy.binding.copied_from.?.owner = binding.owner;
    try t.expectError(error.InvalidTableDelegation, changed_copy.binding.validate());
    try original.requirePin(binding.interpretation.object, binding.owner);
    const rotated = try p.Ed25519.KeyPair.generateDeterministic(@splat(29));
    var closure_claim = original.proof.claim;
    closure_claim.credential_epoch += 1;
    closure_claim.context = try Closure.context(original, t.allocator);
    const closure_proof = try p.Authorization.Proof.sign(closure_claim, rotated);
    const closure: Closure = .{ .credential_epoch = closure_claim.credential_epoch, .signature = closure_proof.signature };
    try t.expectEqualDeep(closure_proof, try closure.proof(original, t.allocator));
    try (try closure.proof(original, t.allocator)).verify(rotated.public_key.toBytes());
    try t.expectEqualDeep(closure, try Closure.decode(&try closure.encode()));
    // A fresh cleanup signature cannot become an execution grant.
    var forged_read = original.proof;
    forged_read.claim.credential_epoch = closure.credential_epoch;
    forged_read.signature = closure.signature;
    try t.expectError(error.SignatureVerificationFailed, forged_read.verify(rotated.public_key.toBytes()));
    var substituted = original;
    substituted.proof.signature[0] ^= 1;
    try t.expectError(error.SignatureVerificationFailed, (try closure.proof(substituted, t.allocator)).verify(rotated.public_key.toBytes()));
    try Closure.allow(.{ .pin_status = .{ .object = binding.interpretation.object, .owner = binding.owner } });
    try t.expectError(error.TableDelegationDenied, Closure.allow(.{ .snapshot = .{ .object = binding.interpretation.object, .handle = .{ .owner = binding.owner, .content = .{ .bytes = 1, .sha256 = @splat(2) } } } }));
    var other = binding.owner;
    other.operation += 1;
    try t.expectError(error.TableDelegationDenied, original.requirePin(binding.interpretation.object, other));
    inline for (.{ "executor", "interpretation", "expected", "selection", "owner", "retention", "purpose", "connection" }) |field| {
        var changed = original;
        if (comptime std.mem.eql(u8, field, "executor")) changed.binding.executor += 1;
        if (comptime std.mem.eql(u8, field, "interpretation")) changed.binding.interpretation.revision += 1;
        if (comptime std.mem.eql(u8, field, "expected")) changed.binding.expected.next_lsn += 1;
        if (comptime std.mem.eql(u8, field, "selection")) changed.binding.selection = .current;
        if (comptime std.mem.eql(u8, field, "owner")) changed.binding.owner.operation += 1;
        if (comptime std.mem.eql(u8, field, "retention")) changed.binding.retention = .history;
        if (comptime std.mem.eql(u8, field, "purpose")) changed.binding.purpose[0] ^= 1;
        if (comptime std.mem.eql(u8, field, "connection")) changed.binding.connection.role = null;
        try t.expectError(error.InvalidTableDelegation, changed.validate(t.allocator));
    }
}
