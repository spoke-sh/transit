//! Installed SOURCE verifier for one frozen, observed HTTP original. Origin reads
//! use ordinary signed endpoints. Only the journal and protected destination
//! operations borrow the live database owner.
const std = @import("std");
const node = @import("transit_node_role");
const source = @import("transactional_source_import_internal");
const http = @import("transactional_http_internal");
const c = http.Capture.catalog;
const p = c.protocol;
const telemetry = c.client.observability.telemetry;
const Files = @import("Files.zig");
const Installation = @import("Installation.zig");
const Variable = @import("Process.zig").Variable;
const registration_env = "TRANSIT_SOURCE_REGISTRATION";
const digest_env = "TRANSIT_SOURCE_REGISTRATION_DIGEST";
const status_env = "TRANSIT_SOURCE_REGISTRATION_STATUS";

pub fn environment(installation: *Installation, a: std.mem.Allocator) ![]const Variable {
    const file = installation.config.station.source_file orelse {
        if (installation.record.registered_source != null) return error.RegisteredSourceMissing;
        return &.{};
    };
    const io = installation.init.io;
    const reg = try Files.readBounded(source.Registration, io, a, file, source.Registration.max_bytes);
    try reg.validate(installation.config.realm);
    const digest = try reg.digest();
    if (installation.record.registered_source) |original| {
        if (!std.meta.eql(digest, original)) return error.RegisteredSourceChanged;
    } else {
        installation.record.registered_source = digest;
        try installation.save();
    }
    const args = try a.alloc(Variable, 3);
    args[0] = .{ .name = registration_env, .value = file };
    args[1] = .{ .name = digest_env, .value = try c.TableValues.hex(a, &digest) };
    args[2] = .{ .name = status_env, .value = try installation.path("source-status.json") };
    return args;
}

pub fn nodeMain(init: std.process.Init) !void {
    if (init.environ_map.get(registration_env) == null) return node.main(init);
    const status = telemetry.runService(init, "transit-node", .info, run);
    if (status != 0) std.process.exit(status);
}

const Mounted = struct {
    registration: source.Registration,
    digest: [32]u8,
    status: []const u8,
    last_phase: ?[]const u8 = null,

    fn report(self: *Mounted, local: *node.LocalRuntime, phase: ?[]const u8, failure: ?[]const u8) !void {
        _ = try Files.jsonIfChanged(local.init.io, local.init.gpa, self.status, .{ .definition = p.Growth.current_definition, .registration = self.digest, .phase = phase, .failure = failure });
    }
    fn serve(raw: *anyopaque, local: *node.LocalRuntime) anyerror!void {
        const self: *Mounted = @ptrCast(@alignCast(raw));
        try self.registration.validate(local.config.genesis.realm);
        // A configured original can be retried after an unavailable storage
        // owner, credential replacement or process loss. The journal chooses
        // the next transition. Observed terminal work has no idle polling loop.
        var delay: u32 = 100;
        while (true) {
            self.perform(local) catch |err| {
                if (err == error.Canceled or err == error.LocalWalReopenRequired) return err;
                try self.report(local, self.last_phase, @errorName(err));
                try local.init.io.sleep(.fromMilliseconds(delay), .awake);
                delay = @min(delay * 2, 30000);
                continue;
            };
            return;
        }
    }
    fn perform(self: *Mounted, local: *node.LocalRuntime) !void {
        const init = local.init;
        const reg = &self.registration;
        const saved = reg.input;
        var authority = c.client.Client.init(init.gpa, init.io, "http://127.0.0.1");
        defer authority.deinit();
        authority.local = local.endpoint();
        var data = c.client.Client.init(init.gpa, init.io, "http://127.0.0.1");
        defer data.deinit();
        data.local = local.endpoint();
        var writer: c.DirectTableClient = .{ .allocator = init.gpa, .authority = &authority, .service = &data, .connection = reg.writer, .key = try c.client.readKey(init.gpa, init.io, reg.writer_seed_file) };
        defer std.crypto.secureZero(u8, std.mem.asBytes(&writer.key));
        var reader = writer;
        reader.connection = saved.key.connection;
        reader.key = try c.client.readKey(init.gpa, init.io, reg.reader_seed_file);
        defer std.crypto.secureZero(u8, std.mem.asBytes(&reader.key));
        var nonce: [16]u8 = undefined;
        try init.io.randomSecure(&nonce);
        var claim = (try reader.signed(.initialize, nonce)).proof.claim;
        claim.context = self.digest;
        const borrow = try init.gpa.create(node.LocalCatalogBorrow);
        defer init.gpa.destroy(borrow);
        try borrow.init(local, try p.Authorization.Proof.sign(claim, reader.key), self.digest);
        defer borrow.deinit();
        const journal: source.Journal = .{ .catalog = &borrow.catalog, .policy = borrow.policy.policy(), .scope = .{ .context = borrow, .enter = node.LocalCatalogBorrow.enter, .check = node.LocalCatalogBorrow.check, .leave = node.LocalCatalogBorrow.leave } };
        var arena: std.heap.ArenaAllocator = .init(local.admission.allocator(false));
        defer arena.deinit();
        var origin: source.Origin = .{ .writer = writer, .reader = reader, .destination = journal, .expected = .{ .endpoint = reg.endpoint, .poll = saved.poll, .attempt = saved.attempt, .verifier = saved.verifier, .reference = saved.origin }, .scratch = &arena };
        var admission: c.DirectSourceCapture.Admission = .{ .limit = c.DirectSourceCapture.aggregate_resident_bytes };
        const importer = try local.admission.allocator(false).create(source.Importer);
        defer local.admission.allocator(false).destroy(importer);
        try importer.init(local.admission.allocator(false), saved, &origin, journal, &admission);
        defer importer.deinit();
        while (true) {
            const state = importer.step() catch |err| {
                if (err == error.OutOfMemory and importer.memory.exhausted) return error.SourceImporterMemoryBudget;
                return err;
            };
            self.last_phase = @tagName(state.phase);
            try self.report(local, self.last_phase, null);
            if (state.phase == .released) return;
        }
    }
};

fn run(init: std.process.Init, diagnostics: *telemetry.Runtime) !void {
    const a = init.arena.allocator();
    const file = init.environ_map.get(registration_env) orelse return error.RegisteredSourceMissing;
    const reg = try Files.readBounded(source.Registration, init.io, a, file, source.Registration.max_bytes);
    const expected = try c.DirectHostValues.native([32]u8, a, init.environ_map.get(digest_env) orelse return error.RegisteredSourceMissing);
    if (!std.meta.eql(expected, try reg.digest())) return error.RegisteredSourceChanged;
    var mounted: Mounted = .{ .registration = reg, .digest = expected, .status = init.environ_map.get(status_env) orelse return error.RegisteredSourceMissing };
    return node.runWith(init, diagnostics, .{ .context = &mounted, .run = Mounted.serve });
}
