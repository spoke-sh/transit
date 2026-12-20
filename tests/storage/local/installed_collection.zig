//! Stage tracked but unpublished objects in a joined, private installation.
//! No bootstrap, maintenance privileges, clock or collection entry point.
const std = @import("std");
const core = @import("transit_core");
const local = @import("transit_backend_local");

const Node = struct {
    local_directory: []const u8,
    genesis: core.growing.Genesis,
    storage: struct { limits: core.protocol.Storage.Limits },
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const dir = std.Io.Dir.cwd();
    const root = try dir.realPathFileAlloc(init.io, ".", arena);
    if (!std.mem.startsWith(u8, root, "/var/tmp/transit-server-proof-")) return error.WrongFixture;
    const path = try dir.realPathFileAlloc(init.io, "installation/data/native", arena);
    const expected = try std.fs.path.join(arena, &.{ root, "installation/data/native" });
    const config = try dir.readFileAlloc(init.io, "installation/node.json", arena, .limited(1024 * 1024));
    const node = try std.json.parseFromSliceLeaky(Node, arena, config, .{ .ignore_unknown_fields = true });
    if (!std.mem.eql(u8, expected, path) or !std.mem.eql(u8, node.local_directory, path)) return error.WrongFixture;
    const definition = try dir.readFileAlloc(init.io, "installation/data/native/.definition", arena, .limited(core.protocol.Growth.definition_bytes.len + 1));
    if (!std.mem.eql(u8, definition, &core.protocol.Growth.definition_bytes)) return error.IncompatibleDefinition;

    var owner = try local.Backend.open(init.gpa, init.io, dir, path, node.storage.limits);
    defer owner.deinit();
    var pages = try local.PageStore.init(&owner, 1);
    defer pages.deinit();
    var journal: local.Store = .{ .backend = &owner };
    const engine = try local.DataAuthority.Engine.open(&journal, &pages, node.genesis);
    const epoch = engine.head.storage_epoch;
    const native = try owner.allocations.current();
    const data = try owner.data_allocations.current();
    const body = "unpublished native block";
    try pages.begin(epoch, false);
    const block = try pages.stageBlock(try core.protocol.Blocks.Spec.of(body), body);
    try pages.finish();
    const key = "table-segments/unpublished.tseg";
    const segment: [65537]u8 = @splat('x');
    try owner.put(key, &segment, false);
    try owner.put("table/untouched.data", "independent owner bytes", false);

    const n = (try owner.allocations.at(native.tail)).item orelse return error.MissingBlock;
    const d = (try owner.data_allocations.at(data.tail)).item orelse return error.MissingSegment;
    if (n.epoch != epoch or n.kind != .block or !std.mem.eql(u8, &n.address, &block.location) or
        d.epoch != epoch or !std.mem.eql(u8, d.object_key.slice(), key) or
        try journal.tail() != engine.head.position) return error.UnexpectedPublication;
    const evidence = try std.json.Stringify.valueAlloc(arena, .{
        .genesis = engine.head.genesis,
        .epoch = epoch,
        .block = block.location,
        .native = native.tail,
        .data = data.tail,
    }, .{});
    try std.Io.File.stdout().writeStreamingAll(init.io, evidence);
}
