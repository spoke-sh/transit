//! Finite SQL over an exact source cut. Only the signed requester can submit
//! the saved upload. Each result page independently checks current read access.
const std = @import("std");
const q = @import("transit_query_direct");
const p = q.protocol;
const c = q.catalog;
const d = p.DataLifecycle;
const Queue = q.RetainedTableQueue;
const Client = c.DirectTableClient;

const Intent = struct {
    definition: p.Growth.Definition,
    connection: c.DirectTableProtocol.Connection,
    registration: Queue,
    statement: q.RetainedTableSelect.Request,
    source: d.Definition,
    position: d.Position,
    authority: c.DirectReadAuthority,
    job: d.Operation,
    pin: d.Operation,
    enqueue: d.Operation,
    document_release: ?u64 = null,

    fn slot(self: Intent, allocator: std.mem.Allocator) !q.RetainedTableInput.Slot {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.registration.validate();
        try self.authority.validate();
        try self.connection.object(self.source.object);
        try self.connection.object(self.registration.store.object);
        try self.position.validate();
        const ids = [_]d.Operation{ self.job, self.pin, self.enqueue };
        for (ids, 0..) |id, index| {
            try self.connection.owner(id);
            for (ids[0..index]) |prior| if (id.operation == prior.operation) return error.QueryIdentityMismatch;
            if (self.document_release == id.operation) return error.QueryIdentityMismatch;
        }
        return .{ .definition = self.definition, .store = self.registration.store, .upload = self.registration.upload, .job = self.job, .source = 0, .request = try self.statement.commitment(allocator) };
    }
};

const Config = struct {
    url: []const u8,
    endpoint: []const u8,
    seed_file: []const u8,
    intent: Intent,
    recovery_file: []const u8,
    mode: enum { upload, read } = .upload,
};
const Recovery = struct { identity: [32]u8, request: Queue.Request };
const max_config = 8 * q.fuze.Sql.max_statement_bytes + 65536;
const max_recovery = 32768;

fn output(init: std.process.Init, value: anytype) !void {
    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    var json: std.json.Stringify = .{ .writer = &writer.interface };
    try p.Json.write(value, &json);
    try writer.interface.writeByte(10);
    try writer.interface.flush();
}

fn recover(init: std.process.Init, config: Config, client: Client, slot: q.RetainedTableInput.Slot) !Queue.Request {
    const a = init.arena.allocator();
    const identity = try p.Json.hashBounded("transit.example.state-query.intent.v1", config.intent, max_config);
    var parent = try std.Io.Dir.cwd().openDir(init.io, std.fs.path.dirname(config.recovery_file) orelse ".", .{ .iterate = true });
    defer parent.close(init.io);
    const directory: std.Io.File = .{ .handle = parent.handle, .flags = .{ .nonblocking = false } };
    const name = std.fs.path.basename(config.recovery_file);
    const saved = parent.readFileAlloc(init.io, name, a, .limited(max_recovery)) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    if (saved) |bytes| {
        const frozen = (try p.Json.parseFromSliceOwned(Recovery, a, bytes)).value;
        if (!std.meta.eql(identity, frozen.identity) or !std.meta.eql(slot, frozen.request.slot)) return error.RecoveryConfigurationChanged;
        try directory.sync(init.io);
        return frozen.request;
    }
    if (config.mode == .read) return error.MissingOriginalIntent;
    const intent = config.intent;
    const upload: q.RetainedSelectUpload = .{ .client = client, .slot = slot, .store = intent.registration.upload };
    if (upload.inspect(init.arena)) |_| return error.MissingOriginalIntent else |err| if (err != error.QueryUploadNotFound) return err;
    const request: Queue.Request = .{ .slot = slot, .admission = try slot.admitSelect(client, intent.statement, .{ .source = intent.source, .position = intent.position, .pin = intent.pin, .executor = intent.registration.connection.principal, .document_release = intent.document_release }) };
    const bytes = try p.Json.valueAllocBounded(a, Recovery{ .identity = identity, .request = request }, max_recovery);
    var staged = try parent.createFileAtomic(init.io, name, .{ .replace = false, .permissions = .fromMode(0o600) });
    defer staged.deinit(init.io);
    try staged.file.writeStreamingAll(init.io, bytes);
    try staged.file.sync(init.io);
    try q.storage.FilePublication.link(init.io, &staged);
    try directory.sync(init.io);
    return request;
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 2) return error.ExpectedConfiguration;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], a, .limited(max_config));
    const cfg = (try p.Json.parseFromSliceOwned(Config, a, bytes)).value;
    const slot = try cfg.intent.slot(a);
    var wire = c.client.Client.init(init.gpa, init.io, cfg.url);
    defer wire.deinit();
    wire.timeout_ms = 30000;
    var caller: Client = .{ .allocator = init.gpa, .authority = &wire, .service = &wire, .connection = cfg.intent.connection, .key = try c.client.readKey(init.gpa, init.io, cfg.seed_file) };
    defer std.crypto.secureZero(u8, std.mem.asBytes(&caller.key));
    const original = try recover(init, cfg, caller, slot);
    if (cfg.mode == .upload) {
        const receipt = try cfg.intent.registration.submitSelect(init.arena, caller, cfg.intent.enqueue, original, cfg.intent.statement);
        return output(init, .{ .job = slot.job, .receipt = receipt });
    }
    var endpoint = c.client.Client.init(init.gpa, init.io, cfg.endpoint);
    defer endpoint.deinit();
    endpoint.timeout_ms = 30000;
    const kind: c.DirectReadAuthority.Kind = if (cfg.intent.statement.document != null) .document else if (cfg.intent.statement.prefix != null) .kv else .table;
    var reader: q.RetainedResultService.Reader = .{ .slot = slot, .sources = .{ .single = .{ .authority = cfg.intent.authority, .kind = kind } } };
    const workspace = try a.alloc(u8, q.fuze.LogicalArrow.working_bytes);
    var page_arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer page_arena.deinit();
    while (!reader.cursor.done) {
        _ = page_arena.reset(.retain_capacity);
        const page = page_arena.allocator();
        const ordinal = reader.cursor.index;
        const batch = try reader.next(caller, &endpoint, page, workspace);
        var inferred = try q.fuze.LogicalInspect.infer(page, batch.arrow, workspace);
        defer inferred.deinit();
        var decoded = try q.fuze.LogicalInspect.decode(page, inferred.descriptor.type, batch.arrow, batch.rows, workspace);
        defer decoded.deinit();
        const fields = decoded.descriptor.type.structure;
        const columns = try page.alloc(q.fuze.QueryValues.Column, fields.len);
        for (columns, fields) |*column, field| column.* = try q.fuze.QueryValues.Column.fromNative(page, field);
        try output(init, .{ .ordinal = ordinal, .basis = batch.basis, .schema = batch.schema, .columns = columns, .cells = try q.fuze.QueryValues.rows(page, &decoded), .total = batch.total, .complete_coverage = reader.cursor.done });
    }
}
