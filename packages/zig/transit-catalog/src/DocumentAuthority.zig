//! Direct Document privileges in the native authorization graph.
//! Distinguishes metadata inspection, retained revision reads, causal/versioned
//! mutations, finite merge-window checkpoint publication, and DDL administration.
const std = @import("std");
const c = @import("root.zig");
const p = c.protocol;
const a = c.TableAuthority;

pub const inspect: u64 = 1;
pub const read: u64 = 2;
pub const mutate: u64 = 4;
pub const checkpoint: u64 = 8;
pub const all_privileges: u64 = inspect | read | mutate | checkpoint;
pub const Access = enum { create, inspect, read, mutate, merge, checkpoint, administer };

pub fn requirements(
    profile: a.Profile,
    subject: p.Authorization.Subject,
    schema: a.Schema,
    object: ?a.Table,
    access: Access,
) !p.Authorization.Guard {
    if (access == .administer) return a.guard(subject, profile, schema, object, .alter);
    var result = try a.guard(subject, profile, schema, null, .schema);
    if (access == .create) {
        result.requirements[1].?.privileges |= a.create;
        if (object) |registered| {
            if (registered.id == 0 or registered.schema != schema.id) return error.InvalidCatalogIdentity;
            try c.Model.nativeId(registered.authorization);
            result.requirements[2] = .{ .object = a.reference(registered.authorization), .access = .ownership };
        }
        try result.validate();
        return result;
    }
    const target = object orelse return error.InvalidCatalogIdentity;
    if (target.id == 0 or target.schema != schema.id) return error.InvalidCatalogIdentity;
    try c.Model.nativeId(target.authorization);
    result.requirements[2] = .{
        .object = a.reference(target.authorization),
        .privileges = switch (access) {
            .inspect => inspect,
            .read => read,
            .mutate => mutate,
            .merge => read | mutate,
            .checkpoint => read | checkpoint,
            .create, .administer => unreachable,
        },
    };
    try result.validate();
    return result;
}

pub fn binding(scope: c.Model.Scope, id: u64) ![32]u8 {
    return a.binding(scope, .document, id);
}

test "document privileges distinguish inspection read mutation checkpoint and administration" {
    const t = std.testing;
    const profile: a.Profile = .{
        .database_domain = 1,
        .schema_domain = 2,
        .table_domain = 3,
        .stream_domain = 31,
        .queue_domain = 32,
        .kv_domain = 33,
        .connection_domain = 34,
        .source_domain = 35,
        .sink_domain = 36,
        .document_domain = 37,
        .database = 4,
        .initial_schema = 1,
        .initial_schema_authority = 5,
    };
    const schema: a.Schema = .{
        .scope = .{ .realm = 1, .resource = 7, .catalog = 9 },
        .id = 1,
        .authorization = 5,
        .name = try .init("public"),
        .revision = 1,
    };
    const object: a.Table = .{ .id = 42, .schema = 1, .authorization = 109 };
    const subject: p.Authorization.Subject = .{
        .accepted = .{ .pid = 3, .input = 1, .principal = 17 },
    };
    for ([_]struct { access: Access, expected: u64 }{
        .{ .access = .inspect, .expected = inspect },
        .{ .access = .read, .expected = read },
        .{ .access = .mutate, .expected = mutate },
        .{ .access = .merge, .expected = mutate | read },
        .{ .access = .checkpoint, .expected = read | checkpoint },
    }) |case| {
        const guard = try requirements(profile, subject, schema, object, case.access);
        try t.expectEqual(@as(u64, a.connect), guard.requirements[0].?.privileges);
        try t.expectEqual(@as(u64, a.usage), guard.requirements[1].?.privileges);
        try t.expectEqual(case.expected, guard.requirements[2].?.privileges);
        try t.expectEqual(p.Authorization.ObjectRef{ .kind = .domain, .id = 109 }, guard.requirements[2].?.object);
    }
    const create = try requirements(profile, subject, schema, null, .create);
    try t.expectEqual(@as(u64, a.usage | a.create), create.requirements[1].?.privileges);
    try t.expect(create.requirements[2] == null);
    try t.expectEqual(.ownership, (try requirements(profile, subject, schema, object, .administer)).requirements[2].?.access);

    try t.expectEqual(profile.document_domain, profile.domain(.document));
    try t.expectEqual(all_privileges, a.actions(.document));
    var collision = profile;
    collision.document_domain = collision.table_domain;
    try t.expectError(error.InvalidCatalogConfiguration, collision.validate());
    const doc_binding = try binding(schema.scope, 42);
    const stream_binding = try a.binding(schema.scope, .stream, 42);
    try t.expect(!std.mem.eql(u8, &doc_binding, &stream_binding));
    try t.expectError(error.InvalidCatalogIdentity, binding(schema.scope, 0));
}
