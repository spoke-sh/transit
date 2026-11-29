//! Signed access to original, scoped Document source bytes. Only the storage
//! owner retains an incremental hash. Losing it restarts verification at zero.
const std = @import("std");
const c = @import("root.zig");
const s = c.DirectDocumentSource;
const w = c.DirectTableProtocol;
const Token = c.DirectClientToken;
const p = c.protocol;

pub const Attachment = struct {
    key: Token.Key,
    operation: p.DataLifecycle.Operation,
    descriptor: [32]u8,
    pub fn init(allocator: std.mem.Allocator, descriptor: s.Descriptor) !Attachment {
        return .{ .key = descriptor.key, .operation = descriptor.operation, .descriptor = (try descriptor.binding(allocator)).fingerprint };
    }
    pub fn validate(self: Attachment) !void {
        try self.key.validate();
        try self.key.connection.owner(self.operation);
        if (std.mem.allEqual(u8, &self.descriptor, 0)) return error.InvalidDocumentSource;
    }
};

pub const Request = union(enum) {
    reserve: s.Descriptor,
    inspect: s.Lookup,
    list: struct { selection: s.Selection, cursor: ?s.Cursor },
    upload: struct { control: s.Control, chunk: s.storage.Chunk, payload: w.Binary },
    verify: struct { control: s.Control, budget: s.StepBudget },
    read: struct { key: Token.Key, offset: u64 },
    close: s.Control,
    attach: Attachment,
    attached: Attachment,

    pub fn mutation(self: Request) bool {
        // Reading source bytes also publishes a durable work-budget charge.
        return self != .inspect and self != .list and self != .attached;
    }
    pub fn control(self: Request) bool {
        return self == .inspect or self == .list or self == .close or self == .attached;
    }
    pub fn identity(self: Request) ?p.DataLifecycle.Operation {
        return switch (self) {
            .reserve => self.reserve.operation,
            inline .attach, .attached => |value| value.operation,
            else => null,
        };
    }
    pub fn scope(self: Request) c.DirectRecord.Scope {
        return switch (self) {
            inline .reserve, .read, .close, .attach, .attached => |v| v.key.scope(),
            .inspect => |v| v.scope(),
            .list => |v| v.selection.scope,
            inline .verify, .upload => |v| v.control.key.scope(),
        };
    }
    pub fn validate(self: Request, connection: w.Connection) !void {
        const selected = self.scope();
        try selected.validate();
        if (!std.meta.eql(connection, selected.connection)) return error.CatalogIdentityConflict;
        switch (self) {
            .reserve => |v| try v.validate(),
            .inspect => |lookup| switch (lookup) {
                .key => |key| try key.validate(),
                .operation => |v| if (v.id < 2) return error.InvalidClientToken,
            },
            .list => |v| {
                try v.selection.validate();
                if (v.cursor) |cursor| if (!std.meta.eql(cursor.selection, v.selection) or cursor.after < 2) return error.InvalidDocumentSourceCursor;
            },
            .upload => |v| {
                try v.control.validate();
                try v.chunk.content.validate();
                if (v.chunk.content.bytes > s.storage.chunk_bytes or v.chunk.offset % s.storage.chunk_bytes != 0) return error.InvalidDocumentSourceChunk;
            },
            .verify => |v| {
                try v.control.validate();
                try v.budget.validate();
            },
            .read => |v| {
                try v.key.validate();
                if (v.offset % s.storage.chunk_bytes != 0) return error.InvalidDocumentSourceChunk;
            },
            inline .attach, .attached, .close => |v| try v.validate(),
        }
    }
};

pub const Result = union(enum) {
    observation: ?s.Observation,
    attachment: struct {
        descriptor: s.Descriptor,
        result: union(enum) { recovering: c.storage.DocumentPartition.RecoveryProgress, original: ?p.DocumentOperation.MutationReceipt },
    },
    page: s.Page,
    chunk: struct { key: Token.Key, offset: u64, content: p.DataLifecycle.Content, payload: w.Binary },

    pub fn validate(self: Result, allocator: std.mem.Allocator, request: Request) !void {
        switch (self) {
            .attachment => |v| {
                const expected = switch (request) {
                    inline .attached, .attach => |value| value,
                    else => return error.InvalidDocumentSource,
                };
                if (!std.meta.eql(expected, try Attachment.init(allocator, v.descriptor))) return error.InvalidDocumentSource;
                switch (v.result) {
                    .recovering => |progress| {
                        try progress.position.validate();
                        if (progress.complete or progress.examined > 64) return error.InvalidDocumentSource;
                    },
                    .original => |found| if (found) |receipt| {
                        const original = try v.descriptor.profileOriginal(allocator);
                        try receipt.requireMutation(try original.mutation(allocator));
                    } else if (request == .attach) return error.InvalidDocumentSource,
                }
            },
            .observation => |found| {
                if (request == .list or request == .read or request == .attach or request == .attached) return error.InvalidDocumentSource;
                const value = found orelse return if (request == .inspect) {} else error.InvalidDocumentSource;
                const descriptor = value.descriptor;
                try descriptor.validate();
                try value.entry.revision.validate();
                if (!std.meta.eql(request.scope(), descriptor.key.scope()) or !std.meta.eql(value.entry.target, descriptor.target) or
                    !std.meta.eql(value.entry.expected, descriptor.expected) or value.entry.id < 2 or value.entry.source_bytes != descriptor.source.bytes or
                    value.entry.ready_bytes > descriptor.source.bytes or value.work_bytes > descriptor.limits.work_bytes or value.work_pages > descriptor.limits.work_pages) return error.InvalidDocumentSource;
                if (value.staged) |chunk| try chunk.validate(descriptor.source.bytes);
                const key = switch (request) {
                    .reserve => |v| if (std.meta.eql(descriptor, v)) v.key else return error.InvalidDocumentSource,
                    .inspect => |lookup| switch (lookup) {
                        .key => |key| key,
                        .operation => |v| if (v.id == value.entry.id) descriptor.key else return error.InvalidDocumentSource,
                    },
                    inline .upload, .verify => |v| v.control.key,
                    .close => |v| v.key,
                    else => unreachable,
                };
                if (!std.meta.eql(key, descriptor.key)) return error.InvalidDocumentSource;
            },
            .page => |page| {
                if (request != .list or page.examined > 32) return error.InvalidDocumentSourceCursor;
                var last = if (request.list.cursor) |v| v.after else @as(u64, 1);
                var end = false;
                var count: usize = 0;
                for (page.entries) |entry| {
                    const item = entry orelse {
                        end = true;
                        continue;
                    };
                    try item.target.validate();
                    try item.revision.validate();
                    try request.list.selection.scope.connection.object(item.target.partition.interpretation.object);
                    if (end or item.id <= last or item.ready_bytes > item.source_bytes or
                        (request.list.selection.target != null and !std.meta.eql(request.list.selection.target.?, item.target))) return error.InvalidDocumentSourceCursor;
                    last = item.id;
                    count += 1;
                }
                if (count > page.examined) return error.InvalidDocumentSourceCursor;
                if (page.next) |v| if (!std.meta.eql(v.selection, request.list.selection) or v.after < last or v.after < 2) return error.InvalidDocumentSourceCursor;
            },
            .chunk => |v| {
                if (request != .read or !std.meta.eql(v.key, request.read.key) or v.offset != request.read.offset) return error.InvalidDocumentSourceChunk;
                const bytes = try v.payload.decode(allocator, s.storage.chunk_bytes);
                defer allocator.free(bytes);
                if (!std.meta.eql(c.storage.LogBatch.content(bytes), v.content)) return error.InvalidDocumentSourceChunk;
            },
        }
    }
};

/// Access to every slot and to the non-atomic source admission is serialized
/// by the host catalog writer. Slots are disposable and contain no authority.
pub const Runtime = struct {
    const Slot = struct { allocator: std.mem.Allocator, verifier: *s.Verifier };
    // Keep one admission for uploads and charged reads even under hash pressure.
    slots: [s.aggregate_resident_bytes / s.resident_bytes - 1]?Slot = @splat(null),
    admission: s.Admission = .{},
    victim: usize = 0,

    fn drop(self: *Runtime, index: usize) void {
        if (self.slots[index]) |slot| {
            slot.verifier.deinit();
            slot.allocator.destroy(slot.verifier);
            self.slots[index] = null;
        }
    }
    pub fn deinit(self: *Runtime) void {
        for (0..self.slots.len) |i| self.drop(i);
        std.debug.assert(self.admission.used == 0);
    }
    fn forget(self: *Runtime, key: Token.Key) void {
        for (self.slots, 0..) |slot, i| if (slot) |v| {
            if (std.meta.eql(v.verifier.key, key)) self.drop(i);
        };
    }
    fn verifier(self: *Runtime, allocator: std.mem.Allocator, key: Token.Key) !*s.Verifier {
        var free: ?usize = null;
        for (self.slots, 0..) |slot, i| {
            if (slot) |v| {
                if (std.meta.eql(v.verifier.key, key)) return v.verifier;
            } else if (free == null) free = i;
        }
        const index = free orelse self.victim;
        self.drop(index);
        self.victim = (index + 1) % self.slots.len;
        const active = try allocator.create(s.Verifier);
        errdefer allocator.destroy(active);
        active.* = try .init(key, &self.admission);
        self.slots[index] = .{ .allocator = allocator, .verifier = active };
        return active;
    }
};

const Access = struct {
    catalog: *c.DirectCatalog,
    policy: c.DirectCatalog.Policy,
    historical: bool,
    namespace: ?u64,
    fn guard(raw: *anyopaque, allocator: std.mem.Allocator, database: p.Authorization.Guard, target: ?p.DocumentOperation.Target, action: s.Access) !c.storage.PublicationGuard {
        const self: *@This() = @ptrCast(@alignCast(raw));
        const selected = target orelse return self.policy.make_guard(self.policy.context, allocator, database, null);
        const authorized = try self.catalog.documentAuthorization(allocator, selected.partition, switch (action) {
            .inspect => .inspect,
            .read => .read,
            .mutate => .mutate,
        }, self.policy);
        if (self.namespace) |namespace| if (namespace != authorized.definition.properties.namespace) return error.InvalidDocumentSource;
        if (!self.historical and (authorized.definition.stored.retired or
            !std.meta.eql(selected.partition.interpretation, authorized.definition.stored.declaration.interpretation))) return error.DocumentDeclarationConflict;
        return authorized.guard;
    }
};

pub fn apply(output: std.mem.Allocator, retained: std.mem.Allocator, runtime: *Runtime, catalog: *c.DirectCatalog, slot: *?c.DirectDocumentData.Cached, secret: [32]u8, policy: c.DirectCatalog.Policy, request: Request) !Result {
    var access: Access = .{ .catalog = catalog, .policy = policy, .historical = request.control() or request == .read, .namespace = if (request == .reserve) request.reserve.namespace else null };
    const authority: s.Authority = .{ .context = &access, .admission = &runtime.admission, .make_guard = Access.guard };
    return switch (request) {
        inline .attached, .attach => |v, tag| attachment(retained, catalog, slot, secret, policy, authority, v, tag == .attach),
        .reserve => |v| .{ .observation = try catalog.documentSourceReserve(v, policy, authority) },
        .inspect => |v| .{ .observation = try catalog.documentSourceInspect(v, policy, authority) },
        .list => |v| .{ .page = try catalog.documentSourceList(v.selection, v.cursor, policy, authority) },
        .upload => |v| blk: {
            const bytes = try v.payload.decode(catalog.allocator, s.storage.chunk_bytes);
            defer catalog.allocator.free(bytes);
            break :blk .{ .observation = try catalog.documentSourceUpload(.{ .control = v.control, .chunk = v.chunk, .bytes = bytes }, policy, authority) };
        },
        .read => |v| blk: {
            const buffer = try catalog.allocator.alloc(u8, s.storage.chunk_bytes);
            defer catalog.allocator.free(buffer);
            const bytes = try catalog.documentSourceRead(v.key, v.offset, buffer, policy, authority);
            break :blk .{ .chunk = .{ .key = v.key, .offset = v.offset, .content = c.storage.LogBatch.content(bytes), .payload = try w.Binary.encode(output, bytes) } };
        },
        .verify => |v| blk: {
            const before = try catalog.documentSourceVerificationBasis(v.control, policy, authority);
            if (before.entry.phase != .uploading or !std.meta.eql(before.entry.revision, v.control.expected)) break :blk .{ .observation = before };
            const active = try runtime.verifier(retained, v.control.key);
            const observed = try catalog.documentSourceVerify(active, v.budget, policy, authority);
            if (active.done) runtime.forget(v.control.key);
            break :blk .{ .observation = observed };
        },
        .close => |v| blk: {
            const observed = try catalog.documentSourceClose(v, policy, authority);
            runtime.forget(v.key);
            break :blk .{ .observation = observed };
        },
    };
}

fn attachment(retained: std.mem.Allocator, catalog: *c.DirectCatalog, slot: *?c.DirectDocumentData.Cached, secret: [32]u8, policy: c.DirectCatalog.Policy, authority: s.Authority, expected: Attachment, apply_source: bool) !Result {
    var scratch: std.heap.ArenaAllocator = .init(catalog.allocator);
    defer scratch.deinit();
    const allocator = scratch.allocator();
    const observed = (try catalog.documentSourceInspect(.{ .key = expected.key }, policy, authority)) orelse return error.ClientOperationMissing;
    const descriptor = observed.descriptor;
    if (!std.meta.eql(expected, try Attachment.init(allocator, descriptor))) return error.ClientTokenConflict;
    const original = try descriptor.profileOriginal(allocator);
    const current = try catalog.documentAuthorization(allocator, descriptor.target.partition, if (apply_source) .mutate else .inspect, policy);
    const owner = switch (try c.DirectDocumentData.openPartition(catalog, descriptor.target.partition, current, slot, secret)) {
        .recovering => |v| return .{ .attachment = .{ .descriptor = descriptor, .result = .{ .recovering = v } } },
        .ready => |v| v,
    };
    if (try owner.originalOutcome(descriptor.operation, current.guard)) |found| {
        if (found != .mutation) return error.DocumentOperationConflict;
        try found.mutation.requireMutation(try original.mutation(allocator));
        return .{ .attachment = .{ .descriptor = descriptor, .result = .{ .original = found.mutation } } };
    }
    if (!apply_source) return .{ .attachment = .{ .descriptor = descriptor, .result = .{ .original = null } } };
    if (observed.entry.phase != .verified) return if (observed.entry.phase == .closed) error.OwnedRecordClosed else error.IncompleteDocumentFrame;
    var reader = try c.DirectCatalog.DocumentSourceReader.init(catalog, descriptor.key, policy, authority);
    defer reader.deinit();
    const workspace = try retained.alloc(u8, s.resident_bytes);
    defer retained.free(workspace);
    var fixed: std.heap.FixedBufferAllocator = .init(workspace);
    const window = try fixed.allocator().alloc(u8, s.storage.chunk_bytes);
    const receipt = try owner.applyProfileSource(original, fixed.allocator(), window, &reader, current.guard);
    return .{ .attachment = .{ .descriptor = descriptor, .result = .{ .original = receipt } } };
}
