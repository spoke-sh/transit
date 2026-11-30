//! Requester-owned authorization for one retained page or cancellation.
//! The service forwards the same signed current-authority query before and
//! after buffering. Only the original requester needs its signing key.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const p = q.protocol;
const a = p.Authorization;
const Slot = q.RetainedTableInput.Slot;
const Connection = c.DirectTableProtocol.Connection;
const Self = @This();

connection: Connection,
guard: a.Guard,
signature: [64]u8,

pub const Source = struct { basis: [32]u8, schema: [32]u8 };
pub const Cursor = struct {
    index: u64 = 0,
    rows: u64 = 0,
    previous: [32]u8 = @splat(0),
    done: bool = false,
    source: ?Source = null,

    pub fn validate(self: Cursor) !void {
        if (self.index == 0) {
            if (self.done or self.source != null or self.rows != 0 or !std.mem.allEqual(u8, &self.previous, 0)) return error.InvalidQueryCursor;
        } else if (self.source == null) return error.InvalidQueryCursor;
    }
};
pub const Action = union(enum) { read: Cursor, status, cancel };

fn context(connection: Connection, slot: Slot, action: Action) ![32]u8 {
    if (action == .read) try action.read.validate();
    _ = try slot.purpose();
    try connection.validate();
    try connection.owner(slot.job);
    try connection.object(slot.store.object);
    return p.Json.hashBounded("transit.query.retained-result.access.v1", .{ connection, slot, action }, 8192);
}

fn subject(viewer: c.DirectTableClient, slot: Slot, action: Action) !a.Subject {
    if (viewer.delegation != null or viewer.borrow != null or viewer.closure != null) return error.QueryDenied;
    const conn = viewer.connection;
    const signer: c.client.AuthorizationClient = .{ .transport = viewer.authority, .realm = conn.scope.realm, .principal = conn.principal, .role = conn.role, .key = viewer.key };
    return signer.proof(conn.audience, try context(conn, slot, action));
}

fn query(connection: Connection, guard: a.Guard) p.Growth.Query {
    return .{ .realm = connection.scope.realm, .principal = connection.principal, .kind = .{ .authorization = .{ .role = connection.role, .kind = .{ .check = guard } } } };
}

fn sign(viewer: c.DirectTableClient, guard: a.Guard) !Self {
    const signed = try p.Growth.signQuery(query(viewer.connection, guard), viewer.key);
    return .{ .connection = viewer.connection, .guard = guard, .signature = signed.signature };
}

pub fn read(viewer: c.DirectTableClient, slot: Slot, cursor: Cursor, authority: c.DirectReadAuthority, kind: c.DirectReadAuthority.Kind) !Self {
    return sourceAccess(viewer, slot, .{ .read = cursor }, &.{.{ .authority = authority, .kind = kind }});
}

pub const ReadSource = struct { authority: c.DirectReadAuthority, kind: c.DirectReadAuthority.Kind };

pub fn readPair(viewer: c.DirectTableClient, slot: Slot, cursor: Cursor, sources: [2]ReadSource) !Self {
    return sourceAccess(viewer, slot, .{ .read = cursor }, &sources);
}

/// Status never discloses data or counts. It requires the same current
/// privileges on every original source as a result read.
pub fn status(viewer: c.DirectTableClient, slot: Slot, sources: []const ReadSource) !Self {
    return sourceAccess(viewer, slot, .status, sources);
}

fn sourceAccess(viewer: c.DirectTableClient, slot: Slot, action: Action, sources: []const ReadSource) !Self {
    if (sources.len == 0 or sources.len > q.fuze.Relational.max_sources) return error.InvalidRelationalSources;
    const signer = try subject(viewer, slot, action);
    var guard = try sources[0].authority.readGuard(signer, sources[0].kind);
    for (sources[1..]) |source| guard = try guard.merge(try source.authority.readGuard(signer, source.kind));
    return sign(viewer, guard);
}

/// Sign the complete original source requirements for this read and cursor.
pub fn readGuard(viewer: c.DirectTableClient, slot: Slot, cursor: Cursor, requirements: a.Guard) !Self {
    var guard = requirements;
    guard.subject = try subject(viewer, slot, .{ .read = cursor });
    return sign(viewer, guard);
}

pub fn cancelGuard(signer: a.Subject, database: u64) !a.Guard {
    var guard: a.Guard = .{ .subject = signer, .requirements = @splat(null) };
    guard.requirements[0] = .{ .object = c.TableAuthority.reference(database), .privileges = c.TableAuthority.connect };
    try guard.validate();
    return guard;
}

pub fn cancel(viewer: c.DirectTableClient, slot: Slot, database: u64) !Self {
    return sign(viewer, try cancelGuard(try subject(viewer, slot, .cancel), database));
}

pub fn validate(self: Self, slot: Slot, action: Action) !void {
    try self.guard.validate();
    if (self.guard.subject != .signed) return error.QueryDenied;
    const claim = self.guard.subject.signed.claim;
    if (claim.realm != self.connection.scope.realm or claim.principal != self.connection.principal or
        claim.role != self.connection.role or claim.audience != self.connection.audience or
        !std.mem.eql(u8, &claim.context, &try context(self.connection, slot, action))) return error.QueryDenied;
}

pub fn check(self: Self, transport: *c.client.Client, slot: Slot, action: Action) !void {
    try self.validate(slot, action);
    const claim = self.guard.subject.signed.claim;
    const response = try transport.querySigned(.{ .query = query(self.connection, self.guard), .signature = self.signature });
    if (response.realm != claim.realm or response.body != .authorization or response.body.authorization.body != .check or
        !self.guard.subject.matches(response.body.authorization.body.check)) return error.QueryDenied;
}

/// The receipt determines all requirements, including the object that was
/// selected before a rename or retirement. A signed weaker guard rejects.
pub fn require(self: Self, connection: Connection, expected: a.Guard) !void {
    if (!std.meta.eql(connection, self.connection) or !std.meta.eql(self.guard, expected)) return error.QueryDenied;
}
