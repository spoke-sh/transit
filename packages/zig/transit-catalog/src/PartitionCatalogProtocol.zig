//! Signed declarations and metadata for storage with a fixed partition range.
const std = @import("std");
const c = @import("root.zig");
const w = c.DirectTableProtocol;
const d = c.protocol.DataLifecycle;

pub fn For(comptime Domain: type) type {
    return struct {
        pub const Ddl = struct {
            binding: d.Binding,
            kind: Domain.Kind,
            namespace: u64,
            name: []const u8,
            action: union(enum) {
                create: struct { owner: u64, schema: w.Binary, configuration: Domain.Policy.Configuration, limits: Domain.Policy.Limits },
                alter: if (Domain == c.DirectDocumentTree)
                    struct { configuration: Domain.Policy.Configuration, limits: Domain.Policy.Limits, schema: ?w.Binary = null }
                else
                    struct { configuration: Domain.Policy.Configuration, limits: Domain.Policy.Limits },
                rename: []const u8,
                drop,
            },
            /// All decoding belongs to the supplied request arena.
            pub fn request(self: Ddl, allocator: std.mem.Allocator) !Domain.Request {
                return .{ .binding = self.binding, .intent = .{ .kind = self.kind, .namespace = self.namespace, .name = try .init(self.name), .action = switch (self.action) {
                    .create => |value| .{ .create = .{ .owner = value.owner, .schema = (try c.fuze.TableSchema.decode(allocator, try value.schema.decode(allocator, c.fuze.TableSchema.max_bytes))).schema, .configuration = value.configuration, .limits = value.limits } },
                    .alter => |value| blk: {
                        var alter: @FieldType(@FieldType(Domain.Intent, "action"), "alter") = .{ .configuration = value.configuration, .limits = value.limits };
                        if (Domain == c.DirectDocumentTree) {
                            if (value.schema) |schema| alter.schema = (try c.fuze.TableSchema.decode(allocator, try schema.decode(allocator, c.fuze.TableSchema.max_bytes))).schema;
                        }
                        break :blk .{ .alter = alter };
                    },
                    .rename => |value| .{ .rename = try .init(value) },
                    .drop => .drop,
                } } };
            }
            pub fn validate(self: Ddl, allocator: std.mem.Allocator, connection: w.Connection) !void {
                try connection.binding(self.binding);
                const value = try self.request(allocator);
                try value.intent.validate(value.binding);
                if (!std.mem.eql(u8, &try value.intent.digest(allocator), &self.binding.intent)) return error.DataIdentityConflict;
            }
            /// Encoded slices belong to the supplied request arena.
            pub fn encode(allocator: std.mem.Allocator, value: Domain.Request) !Ddl {
                try value.intent.validate(value.binding);
                if (!std.mem.eql(u8, &try value.intent.digest(allocator), &value.binding.intent)) return error.DataIdentityConflict;
                return .{ .binding = value.binding, .kind = value.intent.kind, .namespace = value.intent.namespace, .name = try allocator.dupe(u8, value.intent.name.slice()), .action = switch (value.intent.action) {
                    .create => |creation| blk: {
                        var buffer: [c.fuze.TableSchema.max_bytes]u8 = undefined;
                        break :blk .{ .create = .{ .owner = creation.owner, .schema = try w.Binary.encode(allocator, try creation.schema.encode(&buffer)), .configuration = creation.configuration, .limits = creation.limits } };
                    },
                    .alter => |value_| blk: {
                        var alter: @FieldType(@FieldType(Ddl, "action"), "alter") = .{ .configuration = value_.configuration, .limits = value_.limits };
                        if (Domain == c.DirectDocumentTree) {
                            if (value_.schema) |schema| {
                                var buffer: [c.fuze.TableSchema.max_bytes]u8 = undefined;
                                alter.schema = try w.Binary.encode(allocator, try schema.encode(&buffer));
                            }
                        }
                        break :blk .{ .alter = alter };
                    },
                    .rename => |name| .{ .rename = try allocator.dupe(u8, name.slice()) },
                    .drop => .drop,
                } };
            }
        };
        pub const Operation = struct { binding: d.Binding, command: enum { inspect, execute, cancel }, steps: u16 };
        pub const Definition = struct { declaration: Domain.Definition, schema: w.Binary };
        pub const Page = struct { entries: [8]?Domain.Definition, next: ?u64, position: d.Position };
        pub const PendingPage = struct { entries: [8]?Domain.Operation, next: ?u64, position: d.Position };

        pub fn validateMetadata(allocator: std.mem.Allocator, connection: w.Connection, value: Definition) !void {
            var owned = try decodeMetadata(allocator, connection, value);
            defer owned.deinit();
        }

        /// Reconstruct the exact declared schema and policy into caller-owned storage.
        /// This verifies the descriptor's commitment; it grants no current permission.
        pub fn decodeMetadata(allocator: std.mem.Allocator, connection: w.Connection, value: Definition) !Domain.Declaration.Owned {
            const definition = value.declaration;
            try definition.validate();
            try connection.object(definition.stored.declaration.interpretation.object);
            const schema_bytes = try value.schema.decode(allocator, c.fuze.TableSchema.max_bytes);
            defer allocator.free(schema_bytes);
            var decoded = try c.fuze.TableSchema.decode(allocator, schema_bytes);
            defer decoded.deinit();
            var properties: [Domain.Declaration.max_properties_bytes]u8 = undefined;
            var candidate = try Domain.Declaration.prepare(allocator, .{ .object = definition.stored.declaration.interpretation.object, .revision = definition.stored.declaration.interpretation.revision, .schema = decoded.schema, .properties = try definition.properties.encode(&properties), .configuration = definition.stored.declaration.configuration, .limits = definition.stored.declaration.limits, .retired = definition.stored.retired });
            errdefer candidate.deinit();
            if (!std.meta.eql(try candidate.stored(), definition.stored)) return error.InvalidTableResponse;
            return candidate;
        }
    };
}
