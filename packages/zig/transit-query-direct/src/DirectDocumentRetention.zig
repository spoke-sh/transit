//! Capture and release one original Document read under its signed executor.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const data = c.DirectDocumentData;
const Grant = c.DirectReadDelegation;
const doc = q.protocol.DocumentOperation;

pub const Acquisition = union(enum) {
    revision: doc.Read.Request,
    collection: doc.Read.Collection.Request,

    pub fn work(self: Acquisition) data.Work {
        return switch (self) {
            .revision => |r| .{ .read = r },
            .collection => |r| .{ .collection_read = r },
        };
    }
    pub fn require(self: Acquisition, grant: Grant) !void {
        try grant.allow(.{ .document_data = .{ .original = self.work() } });
    }
};

/// A named projection may follow the current revision or select one historical
/// revision. Binding freezes both the revision and the head used to locate it.
pub const Revision = struct {
    target: doc.Target,
    revision: ?u64,
    max_steps: u32,
    max_bytes: u32,

    pub fn validate(self: Revision) !void {
        try self.target.validate();
        if (self.revision == 0 or self.max_steps == 0 or self.max_bytes == 0) return error.InvalidDocumentRead;
    }
    pub fn observe(self: Revision, client: c.DirectTableClient) !doc.Cut {
        try self.validate();
        try client.connection.object(self.target.partition.interpretation.object);
        const response = try call(client, .{ .head = self.target });
        defer response.deinit();
        const head = response.value.result.document_data.head orelse return error.DocumentHistoryUnavailable;
        if (head != .live) return error.DocumentHistoryUnavailable;
        const cut = head.live.cut;
        try cut.requireRevision(self.revision orelse cut.accepted_revision);
        return cut;
    }
    pub fn bind(self: Revision, client: c.DirectTableClient, operation: q.protocol.DataLifecycle.Operation) !doc.Read.Request {
        try client.connection.owner(operation);
        const cut = try self.observe(client);
        const revision = self.revision orelse cut.accepted_revision;
        const request: doc.Read.Request = .{ .target = self.target, .operation = operation, .from_revision = revision, .through_revision = revision, .expected = cut.accepted, .max_steps = self.max_steps, .max_bytes = self.max_bytes };
        try request.validate();
        return request;
    }
};

pub const Projection = struct {
    /// Selectors are ordered exactly like the fields of the canonical Fuze STRUCT.
    selectors: []const q.DirectDocumentProjection.Selector,
    expand: ?[]const []const u8 = null,
    schema: c.DirectTableProtocol.Binary,

    pub fn decode(self: Projection, allocator: std.mem.Allocator) !q.fuze.Types.Decoded {
        if (self.selectors.len == 0 or self.selectors.len > q.fuze.TableSchema.max_columns) return error.InvalidDocumentProjection;
        const bytes = try self.schema.decode(allocator, q.fuze.Types.max_encoding_bytes);
        defer allocator.free(bytes);
        var schema = try q.fuze.Types.decode(allocator, bytes);
        errdefer schema.deinit();
        if (schema.type != .structure or schema.type.structure.len != self.selectors.len) return error.InvalidDocumentProjection;
        if (self.expand) |path| try c.DirectDocumentData.checkPath(path);
        for (self.selectors, schema.type.structure) |selector, field| {
            if (((selector == .element_path or selector == .element_identity) and self.expand == null) or (selector == .ordered_node and self.expand != null))
                return error.InvalidDocumentProjection;
            try selector.validate(field);
        }
        return schema;
    }
};
pub const Selection = struct {
    acquisition: Acquisition,
    projection: ?Projection,

    pub fn validate(self: Selection, allocator: std.mem.Allocator) !void {
        try self.acquisition.work().validate();
        if (self.acquisition == .collection) {
            if (self.projection != null) return error.InvalidQueryRequest;
            return;
        }
        const r = self.acquisition.revision;
        if (r.through_revision != r.from_revision) return error.DocumentSingleRevisionRequired;
        const projection = self.projection orelse return error.InvalidQueryRequest;
        var schema = try projection.decode(allocator);
        schema.deinit();
    }
};

pub const Retained = struct {
    receipt: data.ReadReceipt,
    authority: c.DirectReadAuthority,

    pub fn fingerprint(self: Retained, grant: Grant) ![32]u8 {
        try grant.allow(.{ .document_data = .{ .retained_source = self.receipt } });
        return self.sourceFingerprint();
    }

    pub fn sourceFingerprint(self: Retained) ![32]u8 {
        try self.receipt.validate();
        try self.authority.validate();
        return q.protocol.Json.hashBounded("transit.query.document.source.v1", self, 8192);
    }
};

pub fn call(client: c.DirectTableClient, request: data.Request) !c.DirectTableClient.OwnedResponse {
    const response = client.call(.{ .document_data = request }) catch |err| return q.DirectTableRetention.readFailure(client, err);
    errdefer response.deinit();
    if (response.value.result.document_data == .recovering) return error.DocumentRecoveryRequired;
    return response;
}

fn acquire(client: c.DirectTableClient, acquisition: Acquisition) !data.ReadReceipt {
    const response = try call(client, .{ .apply = .{ .work = acquisition.work(), .payload = null } });
    defer response.deinit();
    const receipt = response.value.result.document_data.receipt orelse return error.IncompleteSource;
    return data.ReadReceipt.fromOriginal(acquisition.work(), receipt);
}

pub fn pin(client: c.DirectTableClient, acquisition: Acquisition) !Retained {
    const receipt = try acquire(client, acquisition);
    const source = try call(client, .{ .retained_source = receipt });
    defer source.deinit();
    return .{ .receipt = receipt, .authority = source.value.result.document_data.retained_source.authority };
}

pub fn close(client: c.DirectTableClient, grant: Grant, acquisition: Acquisition, known: ?Retained) !void {
    const receipt = if (known) |original| original.receipt else original: {
        const observed = try call(client, .{ .read_eligibility = .{ .work = acquisition.work(), .expected = grant.binding.expected } });
        defer observed.deinit();
        switch (observed.value.result.document_data.read_eligibility.state) {
            .unavailable => return,
            .waiting => return error.IncompleteSource,
            .original, .eligible => break :original try acquire(client, acquisition),
        }
    };
    var release_id = grant.binding.owner;
    release_id.operation = grant.binding.document.?.release_operation;
    const response = try call(client, .{ .apply = .{ .work = receipt.release(release_id), .payload = null } });
    defer response.deinit();
}
