const std = @import("std");
const c = @import("transit_catalog");
const fixture = @import("fixture_exchange_storage");
pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 4) return error.InvalidArgument;
    if (std.mem.eql(u8, args[2], "physical")) return fixture.physical(init, args[1], args[3]);
    if (std.mem.eql(u8, args[2], "lifecycle-physical")) return fixture.lifecycle.physicalAfterGc(init, args[1], args[3]);
    if (std.mem.eql(u8, args[2], "collection-mark")) return fixture.collectionMark(init, args[1], 10000, null);
    if (std.mem.eql(u8, args[2], "lifecycle-collection-mark")) return fixture.collectionMark(init, args[1], 10000, try std.fmt.allocPrint(init.arena.allocator(), "{s}.segments", .{args[3]}));
    const Profile = struct { definition: c.protocol.Growth.Definition, catalog: c.DirectCatalog.Configuration, role: u64 };
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, args[3], init.arena.allocator(), .limited(1024 * 1024));
    // The shared fixture profile contains unrelated scenario state. Its current
    // definition is still mandatory; no protocol input uses this relaxed parse.
    const profile = try std.json.parseFromSlice(Profile, init.gpa, bytes, .{ .ignore_unknown_fields = true });
    defer profile.deinit();
    if (profile.value.definition != c.protocol.Growth.current_definition) return error.IncompatibleDefinition;
    var budget: c.fuze.memory.Budget = .{ .parent = init.gpa, .limit = 32 * 1024 * 1024 };
    var probe: c.fuze.memory.AllocationProbe = .{ .parent = budget.allocator() };
    defer std.debug.print("{{\"allocator_peak_bytes\":{d},\"allocator_live_bytes\":{d}}}\n", .{ probe.peak_bytes, probe.live_bytes });
    var measured = init;
    measured.gpa = probe.allocator();
    var transport = c.client.Client.init(probe.allocator(), init.io, args[1]);
    defer transport.deinit();
    const client: c.DirectTableClient = .{ .allocator = probe.allocator(), .authority = &transport, .service = &transport, .connection = .{ .scope = profile.value.catalog.scope, .branch = 1, .audience = profile.value.catalog.audience, .principal = 101, .role = null }, .key = try c.protocol.Ed25519.KeyPair.generateDeterministic(@splat(29)) };
    const path = try std.fmt.allocPrint(init.arena.allocator(), "{s}.exchange-storage", .{args[3]});
    if (std.mem.eql(u8, args[2], "prepare")) return fixture.prepare(measured, client, profile.value.role, path);
    if (std.mem.eql(u8, args[2], "recover")) return fixture.recover(measured, client, path);
    if (std.mem.eql(u8, args[2], "verify")) return fixture.verify(measured, client, path);
    if (std.mem.startsWith(u8, args[2], "reader-")) return fixture.readerWork(measured, client, path, args[2]);
    if (std.mem.eql(u8, args[2], "growth")) return fixture.growth(measured, client, path);
    if (std.mem.eql(u8, args[2], "growth-read")) return fixture.growthRead(measured, client, path);
    if (std.mem.eql(u8, args[2], "retention-prepare")) return fixture.retention(measured, client, profile.value.role, path, false);
    if (std.mem.eql(u8, args[2], "retention-recover")) return fixture.retention(measured, client, profile.value.role, path, true);
    if (std.mem.startsWith(u8, args[2], "access-")) return fixture.access(measured, client, profile.value.catalog, path, args[2]);
    if (std.mem.eql(u8, args[2], "conflicts")) return fixture.conflicts(measured, client, path);
    if (std.mem.startsWith(u8, args[2], "tamper-")) return fixture.tampered(measured, client, path, args[2]);
    if (std.mem.eql(u8, args[2], "lifecycle-setup")) return fixture.lifecycle.setup(measured, client, profile.value.catalog, profile.value.role, path);
    if (std.mem.eql(u8, args[2], "lifecycle-faults")) return fixture.lifecycle.faults(measured, client, path);
    if (std.mem.eql(u8, args[2], "lifecycle-gc-setup")) return fixture.lifecycle.gcSetup(measured, client, profile.value.role, path);
    if (std.mem.eql(u8, args[2], "lifecycle-await-expiry")) return fixture.lifecycle.awaitExpiry(measured, client, path);
    if (std.mem.eql(u8, args[2], "lifecycle-verify-gc")) return fixture.lifecycle.verifyAfterGc(measured, client, path);
    return error.InvalidArgument;
}
