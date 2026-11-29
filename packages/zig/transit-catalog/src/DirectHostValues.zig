//! Lossless host values for direct data operations. The database DTO
//! determines every member and variant. Foreign runtimes use decimal strings
//! for wide integers and lowercase hex for fixed binary identities.
const std = @import("std");
const c = @import("root.zig");
const p = c.protocol;
const d = p.DataLifecycle;
const h = c.DirectTableValues;
const v = c.TableValues;
const Allocator = std.mem.Allocator;

fn shared(comptime T: type) ?type {
    return switch (T) {
        d.Scope => h.Scope,
        d.Object => h.Object,
        d.Definition => h.Interpretation,
        d.Operation => h.Operation,
        d.Position => h.Position,
        d.Binding => h.Binding,
        d.Content => h.Content,
        c.DirectTableProtocol.Connection => h.Connection,
        else => null,
    };
}

pub fn Value(comptime T: type) type {
    @setEvalBranchQuota(100_000);
    if (shared(T)) |Host| return Host;
    if (T == c.TableAuthority.Name or T == c.storage.DocumentIndex.Value) return []const u8;
    if (T == c.DirectTableProtocol.Binary or T == p.QueuePredicate) return T;
    return switch (@typeInfo(T)) {
        .int => |i| if (i.bits > 53) []const u8 else T,
        .array => |a| if (a.child == u8) []const u8 else [a.len]Value(a.child),
        .pointer => |s| if (s.size != .slice) @compileError("Host handles cannot contain pointers") else if (s.child == u8) []const u8 else []const Value(s.child),
        .optional => |o| ?Value(o.child),
        inline .@"struct", .@"union" => |fields, tag| blk: {
            if (@hasDecl(T, "jsonStringify")) @compileError("Explicit host representation required for " ++ @typeName(T));
            var types: [fields.field_names.len]type = undefined;
            for (fields.field_types, 0..) |field, i| types[i] = Value(field);
            if (tag == .@"struct") break :blk @Struct(.auto, null, fields.field_names, &types, &@splat(.{}));
            break :blk @Union(.auto, fields.tag_type, fields.field_names, &types, &@splat(.{}));
        },
        .@"enum", .bool, .void, .float => T,
        else => @compileError("Unsupported host value " ++ @typeName(T)),
    };
}

/// All dynamic output belongs to the result arena. Even equal host and
/// database layouts may contain slices borrowed from a transient response.
pub fn foreign(comptime T: type, a: Allocator, input: T) !Value(T) {
    return foreignRef(T, a, &input);
}

/// The response arena owns the selected wire variant throughout conversion.
/// Walk fields by reference so nested handles never pass through copies of a
/// much wider union or its inactive storage.
pub fn foreignRef(comptime T: type, a: Allocator, input: *const T) !Value(T) {
    if (comptime shared(T)) |Host| return Host.foreign(a, input.*);
    if (T == c.TableAuthority.Name) {
        try input.validate();
        return a.dupe(u8, input.slice());
    }
    if (T == c.storage.DocumentIndex.Value) {
        try input.validate(false);
        return v.hex(a, input.slice());
    }
    if (T == p.QueuePredicate) {
        try input.validate();
        return input.*;
    }
    if (T == c.DirectTableProtocol.Binary) return .{ .base64 = try a.dupe(u8, input.base64) };
    switch (@typeInfo(T)) {
        .int => |i| return if (i.bits > 53) std.fmt.allocPrint(a, "{d}", .{input.*}) else input.*,
        .array => |s| {
            if (s.child == u8) return v.hex(a, input);
            var result: Value(T) = undefined;
            for (&result, input) |*out, *in| out.* = try foreignRef(s.child, a, in);
            return result;
        },
        .pointer => |s| {
            if (s.child == u8) return a.dupe(u8, input.*);
            const result = try a.alloc(Value(s.child), input.len);
            for (result, input.*) |*out, *in| out.* = try foreignRef(s.child, a, in);
            return result;
        },
        .optional => |o| return if (input.*) |*in| try foreignRef(o.child, a, in) else null,
        .@"struct" => |fields| {
            var result: Value(T) = undefined;
            inline for (fields.field_names, fields.field_types) |name, Field| @field(result, name) = try foreignRef(Field, a, &@field(input, name));
            return result;
        },
        .@"union" => return switch (input.*) {
            inline else => |*in, tag| @unionInit(Value(T), @tagName(tag), try foreignRef(@FieldType(T, @tagName(tag)), a, in)),
        },
        else => return input.*,
    }
}

/// The supplied arena owns decoded slices until the signed request completes.
pub fn native(comptime T: type, a: Allocator, input: Value(T)) !T {
    if (comptime shared(T) != null) return input.native();
    if (T == c.TableAuthority.Name) return .init(input);
    if (T == c.storage.DocumentIndex.Value) return .init(try v.unhex(a, input, 256));
    if (T == p.QueuePredicate) {
        try input.validate();
        return input;
    }
    if (T == c.DirectTableProtocol.Binary) return input;
    switch (@typeInfo(T)) {
        .int => |i| {
            if (i.bits <= 53) return input;
            if (input.len == 0 or input.len > 40) return error.InvalidCatalogInteger;
            const number = std.fmt.parseInt(T, input, 10) catch return error.InvalidCatalogInteger;
            var buf: [40]u8 = undefined;
            if (!std.mem.eql(u8, input, try std.fmt.bufPrint(&buf, "{d}", .{number}))) return error.InvalidCatalogInteger;
            return number;
        },
        .array => |s| {
            if (s.child == u8) {
                if (input.len != 2 * s.len) return error.InvalidCatalogIdentity;
                return (try v.unhex(a, input, s.len))[0..s.len].*;
            }
            var result: T = undefined;
            for (&result, input) |*out, in| out.* = try native(s.child, a, in);
            return result;
        },
        .pointer => |s| {
            if (s.child == u8) return input;
            const result = try a.alloc(s.child, input.len);
            for (result, input) |*out, in| out.* = try native(s.child, a, in);
            return result;
        },
        .optional => |o| return if (input) |in| try native(o.child, a, in) else null,
        .@"struct" => |fields| {
            var result: T = undefined;
            inline for (fields.field_names, fields.field_types) |name, Field| @field(result, name) = try native(Field, a, @field(input, name));
            return result;
        },
        .@"union" => return switch (input) {
            inline else => |in, tag| @unionInit(T, @tagName(tag), try native(@FieldType(T, @tagName(tag)), a, in)),
        },
        else => return input,
    }
}

test "Document host values preserve wide identities and reject altered integer and binary spellings" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const T = struct { offset: u64, id: [16]u8, marker: ?u64 };
    const value: T = .{ .offset = std.math.maxInt(u64), .id = @splat(0xfd), .marker = null };
    var wire = try foreign(T, a, value);
    try std.testing.expectEqualStrings("18446744073709551615", wire.offset);
    try std.testing.expectEqualDeep(value, try native(T, a, wire));
    wire.marker = "01";
    try std.testing.expectError(error.InvalidCatalogInteger, native(T, a, wire));
    wire.marker = null;
    wire.id = "FF";
    try std.testing.expectError(error.InvalidCatalogIdentity, native(T, a, wire));
}
