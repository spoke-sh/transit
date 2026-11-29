//! Header grants are frozen with the route. File locations belong to an
//! installed executor and never enter the prepared request or capture.
const std = @import("std");
const http = @import("root.zig");
pub const Grant = struct { binding: []const u8, version: u64, header: []const u8 };
pub const File = struct { binding: []const u8, version: u64, header: []const u8, file: []const u8 };

pub fn validationFailure(failure: ?*?http.Service.Rejection, detail: http.Service.Rejection, err: anyerror) anyerror {
    if (failure) |slot| if (slot.* == null) {
        slot.* = detail.causedBy(err);
    };
    return err;
}
pub fn validateGrants(credentials: anytype, failure: ?*?http.Service.Rejection) !void {
    if (credentials.len > 16) return validationFailure(failure, http.Service.Rejection.detail(.denied, .maximum, "policy.credentials", .{ .unsigned = 16 }, .{ .unsigned = credentials.len }, error.HttpCredentialCapacity), error.HttpCredentialCapacity);
    for (credentials, 0..) |credential, i| {
        var path_bytes: [64]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_bytes, "policy.credentials[{d}]", .{i});
        if (credential.version == 0 or credential.binding.len == 0) return validationFailure(failure, http.Service.Rejection.detail(.denied, .decode, path, .{ .text = "binding and nonzero version" }, .redacted, error.InvalidHttpCredential), error.InvalidHttpCredential);
        http.validateHeader(credential.header, "") catch |err| return validationFailure(failure, http.Service.Rejection.detail(.denied, .decode, path, .{ .text = "valid credential header name" }, .redacted, err), err);
        for (credentials[0..i]) |previous| if (std.mem.eql(u8, previous.binding, credential.binding)) return validationFailure(failure, http.Service.Rejection.detail(.denied, .occupied, path, .{ .text = "unique credential binding" }, .redacted, error.DuplicateHttpCredential), error.DuplicateHttpCredential);
    }
}
pub fn validateRequest(credentials: anytype, tls: bool, request: http.Request, failure: ?*?http.Service.Rejection) !void {
    try validateGrants(credentials, failure);
    for (request.headers, 0..) |header, index| for (header.value, 0..) |piece, piece_index| if (piece == .secret) {
        var path_bytes: [80]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_bytes, "request.headers[{d}].value[{d}]", .{ index, piece_index });
        if (!tls) return validationFailure(failure, http.Service.Rejection.detail(.denied, .equal, "policy.tls", .{ .text = "true" }, .{ .text = "false" }, error.HttpCredentialRequiresTls), error.HttpCredentialRequiresTls);
        const secret = piece.secret;
        const binding = for (credentials) |credential| {
            if (std.mem.eql(u8, credential.binding, secret.binding) and credential.version == secret.version) break credential;
        } else return validationFailure(failure, http.Service.Rejection.detail(.denied, .available, path, .{ .text = "authorized credential reference" }, .redacted, error.HttpCredentialNotGranted), error.HttpCredentialNotGranted);
        if (!std.ascii.eqlIgnoreCase(header.name, binding.header)) return validationFailure(failure, http.Service.Rejection.detail(.denied, .equal, path, .redacted, .redacted, error.HttpCredentialNotGranted), error.HttpCredentialNotGranted);
    };
    for (request.headers, 0..) |header, index| {
        var credential_header = false;
        for ([_][]const u8{ "authorization", "proxy-authorization", "cookie", "x-api-key" }) |name| if (std.ascii.eqlIgnoreCase(header.name, name)) {
            credential_header = true;
        };
        for (credentials) |credential| if (std.ascii.eqlIgnoreCase(header.name, credential.header)) {
            credential_header = true;
        };
        const has_reference = for (header.value) |piece| {
            if (piece == .secret) break true;
        } else false;
        if (credential_header and !has_reference) {
            var path_bytes: [64]u8 = undefined;
            const path = try std.fmt.bufPrint(&path_bytes, "request.headers[{d}]", .{index});
            return validationFailure(failure, http.Service.Rejection.detail(.denied, .policy, path, .{ .text = "credential reference" }, .redacted, error.HttpCredentialReferenceRequired), error.HttpCredentialReferenceRequired);
        }
    }
}

pub fn validateFiles(grants: []const Grant, files: []const File) !void {
    if (files.len != grants.len or grants.len > 16) return error.InvalidHttpCredential;
    try validateGrants(files, null);
    for (files) |file| {
        if (!std.fs.path.isAbsolute(file.file)) return error.InvalidHttpCredential;
        for (grants) |grant| {
            if (file.version == grant.version and std.mem.eql(u8, file.binding, grant.binding) and std.ascii.eqlIgnoreCase(file.header, grant.header)) break;
        } else return error.HttpCredentialNotGranted;
    }
}

pub const Resolver = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    files: []const File,
    values: [16]?[]u8 = @splat(null),
    pub fn deinit(self: *Resolver) void {
        for (self.values) |value| if (value) |bytes| {
            std.crypto.secureZero(u8, bytes);
            self.gpa.free(bytes);
        };
    }
    pub fn resolve(raw: *anyopaque, secret: http.Request.Secret) ![]const u8 {
        const self: *Resolver = @ptrCast(@alignCast(raw));
        for (self.files, 0..) |credential, i| if (credential.version == secret.version and std.mem.eql(u8, credential.binding, secret.binding)) {
            if (self.values[i] == null) self.values[i] = try std.Io.Dir.cwd().readFileAlloc(self.io, credential.file, self.gpa, .limited(4096));
            // Exact credential file bytes: implicit trimming would alter secrets.
            return self.values[i].?;
        };
        return error.HttpCredentialNotGranted;
    }
};

test "frozen header grants and private file bindings constrain HTTP credential resolution" {
    const t = std.testing;
    const grants = [_]Grant{.{ .binding = "peer", .version = 7, .header = "Authorization" }};
    const file: File = .{ .binding = "peer", .version = 7, .header = "authorization", .file = "/private/credential" };
    try validateFiles(&grants, &.{file});
    var changed = file;
    changed.version = 8;
    try t.expectError(error.HttpCredentialNotGranted, validateFiles(&grants, &.{changed}));
    changed = file;
    changed.header = "X-Other";
    try t.expectError(error.HttpCredentialNotGranted, validateFiles(&grants, &.{changed}));
    changed = file;
    changed.file = "relative";
    try t.expectError(error.InvalidHttpCredential, validateFiles(&grants, &.{changed}));
    try t.expectError(error.InvalidHttpCredential, validateFiles(&grants, &.{}));
    const ref: http.Request.Piece = .{ .secret = .{ .binding = "peer", .version = 7 } };
    var req: http.Request = .{ .method = .POST, .target = &.{.{ .literal = "/resource" }}, .headers = &.{.{ .name = "Authorization", .value = &.{ .{ .literal = "Bearer " }, ref } }} };
    try validateRequest(&grants, true, req, null);
    try t.expectError(error.HttpCredentialRequiresTls, validateRequest(&grants, false, req, null));
    req.headers = &.{.{ .name = "X-Other", .value = &.{ref} }};
    try t.expectError(error.HttpCredentialNotGranted, validateRequest(&grants, true, req, null));
    req.headers = &.{.{ .name = "Proxy-Authorization", .value = &.{.{ .literal = "literal" }} }};
    try t.expectError(error.HttpCredentialReferenceRequired, validateRequest(&grants, true, req, null));
}
