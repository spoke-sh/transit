//! A disconnected editor persists a causal change before submitting its original
//! operation to the catalogued Document. Each invocation owns a bounded session.
const std = @import("std");
const data = @import("transit_data_client");
const c = data.catalog;
const p = c.protocol;
const doc = p.DocumentOperation;
const logical = @import("transit_document").LogicalChange;
const Saved = c.DirectDocumentClient.Saved;

const Edit = struct {
    object: logical.Dot = .root,
    field: []const u8 = "",
    sequence: ?logical.SequenceEdit = null,
    observed: []const logical.Dot = &.{},
    value: ?logical.Value,
};

const Change = struct { epoch: u64, base_revision: u64, sequence: u64, edits: []const Edit };
const Command = union(enum) {
    prepare: Change,
    publish,
    observe,
    resynchronize,
    head,
    pin: u64,
    release: u64,
    accepted_change: u64,
    checkpoint: doc.Cut,
    delete: doc.Cut,
    field: struct { pin: u64, path: []const []const u8 },
    text: struct { pin: u64, path: []const []const u8 },
};
const Config = struct {
    catalog: data.Catalog.Config,
    seed_file: []const u8,
    directory: []const u8,
    target: doc.Target,
    replica: [16]u8,
    operation: u64,
    command: Command,
    fn identity(self: Config, id: u64) p.DataLifecycle.Operation {
        return .{ .scope = self.catalog.connection.scope, .principal = self.catalog.connection.principal, .operation = id };
    }
};

const Editor = struct {
    config: Config,
    context: *data.Context,
    handle: data.Context.Handle,
    recovery: data.DocumentRecovery,
    output: *std.heap.ArenaAllocator,
    writer: *std.Io.Writer,

    fn print(self: Editor, value: anytype) !void {
        const bytes = try p.Json.valueAllocBounded(self.output.allocator(), value, c.DirectTableProtocol.max_response_bytes);
        try self.writer.writeAll(bytes);
        try self.writer.writeByte('\n');
    }

    fn record(self: Editor, work: c.DirectDocumentData.Work, payload: ?c.DirectTableProtocol.Binary) !Saved {
        const saved: Saved = .{ .definition = p.Growth.current_definition, .connection = self.config.catalog.connection, .work = work, .payload = payload };
        if (!std.meta.eql(work.target(), self.config.target.partition)) return error.ForeignDocumentTarget;
        return saved;
    }

    fn read(self: Editor, request: c.DirectDocumentData.Request) !c.DirectDocumentData.Result {
        const response = try self.context.callDocument(self.handle, self.output, request);
        return switch (response.value) {
            .result => |value| if (value == .recovering) error.DocumentRecovering else value,
            .failure => |failure| failure.cause,
        };
    }

    fn execute(self: Editor, saved: Saved) !void {
        const execution = try self.recovery.execute(self.context, self.handle, self.output, saved, .refuse);
        try self.result(execution);
    }

    fn result(self: Editor, execution: data.DocumentRecovery.Execution) !void {
        if (execution.persistence_failure) |failure| return failure;
        switch (execution.outcome.value) {
            .failure => |failure| {
                // The original remains on disk even when the reply was lost.
                if (execution.outcome.mutationAttempted()) try self.print(.{ .unresolved = self.config.operation, .cause = @errorName(failure.cause) });
                return failure.cause;
            },
            .result => |value| try self.print(value),
        }
    }

    fn pin(self: Editor, id: u64) !doc.Read.Receipt {
        const key = try data.DocumentRecovery.key(self.config.identity(id));
        var saved = try self.recovery.load(self.output.child_allocator, key);
        defer saved.deinit();
        if (!std.meta.eql(saved.original.value.connection, self.config.catalog.connection)) return error.ForeignDocumentReader;
        const receipt = saved.receipt orelse return error.DocumentReadPending;
        if (receipt != .read or !std.meta.eql(receipt.read.request.target, self.config.target)) return error.ForeignDocumentRead;
        return receipt.read;
    }

    fn prepare(self: Editor, change: Change) !void {
        if (change.edits.len == 0 or change.edits.len > 32 or change.sequence == 0) return error.InvalidDocumentEdit;
        const alloc = self.output.allocator();
        const edits = try alloc.alloc(logical.Operation, change.edits.len);
        for (change.edits, edits) |edit, *operation| {
            const observed = try alloc.alloc(u8, edit.observed.len * 26);
            for (edit.observed, 0..) |dot, i| observed[i * 26 ..][0..26].* = dot.bytes();
            operation.* = .{ .object = edit.object, .field = edit.field, .sequence = edit.sequence, .observed = observed, .value = edit.value };
        }
        const header: logical.Header = .{ .definition = p.Growth.definition_bytes, .document = self.config.target.document, .epoch = change.epoch, .replica = self.config.replica, .sequence = change.sequence, .preceding_sequence = change.sequence - 1, .operations = @intCast(edits.len) };
        const encoded = try logical.encode(header, edits, try alloc.alloc(u8, 65536));
        const saved = try self.record(.{ .mutation = .{ .target = self.config.target, .operation = self.config.identity(self.config.operation), .lineage = .{ .profile = .causal_crdt, .merge_epoch = header.epoch, .base_revision = change.base_revision, .parent_revision = null, .raw_span = null, .replica = .{ .id = header.replica, .epoch = header.epoch, .sequence = header.sequence, .preceding_sequence = header.preceding_sequence } }, .operations = header.operations, .payload = c.storage.LogBatch.content(encoded) } }, try c.DirectTableProtocol.Binary.encode(alloc, encoded));
        const attempt = try self.recovery.save(alloc, saved);
        try self.print(.{ .prepared = self.config.operation, .revision = attempt.revision });
    }

    fn run(self: Editor) !void {
        const config = self.config;
        const target = config.target;
        const op = config.identity(config.operation);
        const key = try data.DocumentRecovery.key(op);
        switch (config.command) {
            .prepare => |change| try self.prepare(change),
            .publish => {
                var loaded = try self.recovery.load(self.output.child_allocator, key);
                defer loaded.deinit();
                if (loaded.original.value.work != .mutation or !std.meta.eql(loaded.original.value.work.mutation.target, target)) return error.ForeignDocumentChange;
                try self.execute(loaded.original.value);
            },
            .observe => try self.result(try self.recovery.observe(self.context, self.handle, self.output, key, .refuse)),
            .head => try self.print(try self.read(.{ .head = target })),
            .resynchronize => try self.print(try self.read(.{ .resynchronize = .{ .target = target, .replica = config.replica } })),
            .pin => |revision| try self.execute(try self.record(.{ .read = .{ .operation = op, .target = target, .from_revision = revision, .through_revision = revision, .max_steps = 4096, .max_bytes = 65536 } }, null)),
            .release => |id| try self.execute(try self.record(.{ .read_release = .{ .target = target, .operation = op, .read = (try self.pin(id)).handle() } }, null)),
            .accepted_change => |id| try self.print(try self.read(.{ .accepted_change = try self.pin(id) })),
            .checkpoint => |cut| {
                try target.requireSame(cut.target);
                const preview = (try self.read(.{ .checkpoint_preview = .{ .target = target, .expected = cut } })).checkpoint_preview;
                const bytes = try preview.decode(self.output.allocator(), 65536);
                try self.execute(try self.record(.{ .checkpoint = .{ .operation = op, .target = target, .previous_epoch = cut.merge_epoch, .next_epoch = try std.math.add(u64, cut.merge_epoch, 1), .retained_from = cut.accepted_revision, .checkpoint_revision = cut.accepted_revision, .checkpoint = c.storage.LogBatch.content(bytes) } }, preview));
            },
            .delete => |cut| {
                try target.requireSame(cut.target);
                try self.execute(try self.record(.{ .deletion = .{ .operation = op, .expected = cut } }, null));
            },
            .field => |query| {
                const receipt = try self.pin(query.pin);
                var cursor = (try self.read(.{ .causal_cursor = .{ .receipt = receipt, .path = query.path } })).causal_cursor;
                while (!cursor.complete) {
                    const page = (try self.read(.{ .causal_page = .{ .receipt = receipt, .path = query.path, .cursor = cursor } })).causal_page orelse return error.DocumentPageMissing;
                    try self.print(page);
                    cursor = page.cursor;
                    _ = self.output.reset(.retain_capacity);
                }
            },
            .text => |query| {
                const receipt = try self.pin(query.pin);
                var cursor = (try self.read(.{ .sequence_cursor = .{ .receipt = receipt, .path = query.path, .selected = 0 } })).sequence_cursor;
                while (!cursor.complete) {
                    const page = (try self.read(.{ .sequence_page = .{ .receipt = receipt, .cursor = cursor } })).sequence_page orelse return error.DocumentPageMissing;
                    try self.print(page);
                    cursor = page.cursor;
                    _ = self.output.reset(.retain_capacity);
                }
            },
        }
    }
};

pub fn main(init: std.process.Init) !void {
    const alloc = init.arena.allocator();
    const args = try init.minimal.args.toSlice(alloc);
    if (args.len != 2) return error.ExpectedEditorConfiguration;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], alloc, .limited(256 * 1024));
    const config = (try p.Json.parseFromSlice(Config, alloc, bytes)).value;
    try config.target.validate();
    try config.catalog.connection.object(config.target.partition.interpretation.object);
    var key = try c.client.readKey(init.gpa, init.io, config.seed_file);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&key));
    var context = try data.Context.init(init.gpa, init.io, .{ .catalogs = 2, .active = .{ .data = 1, .control = 1 } });
    defer {
        context.close(.none) catch unreachable;
        context.deinit() catch unreachable;
    }
    const handle = try context.openCatalog(config.catalog, key.secret_key.seed());
    var parent = try std.Io.Dir.cwd().openDir(init.io, config.directory, .{ .follow_symlinks = false });
    defer parent.close(init.io);
    var store = try data.LocalRecoveryStore.open(init.gpa, init.io, parent, "originals", .{});
    defer store.deinit();
    var output = std.heap.ArenaAllocator.init(init.gpa);
    defer output.deinit();
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    defer stdout.interface.flush() catch {};
    const editor: Editor = .{ .config = config, .context = &context, .handle = handle, .recovery = .{ .store = &store }, .output = &output, .writer = &stdout.interface };
    try editor.run();
    try stdout.interface.flush();
}
