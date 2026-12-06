const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const station = b.dependency("transit_station", .{ .target = target, .optimize = optimize });
    const module = b.addModule("transit_exchange", .{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "transit_station", .module = station.module("transit_station") }} });
    const tests = b.addTest(.{ .root_module = module });
    const test_step = b.step("test", "Check exchange capture, identity and cleanup");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    const check_step = b.step("check", "Compile exchange capture");
    check_step.dependOn(&tests.step);
    const protocol = b.dependency("transit_protocol", .{ .target = target, .optimize = optimize });
    // Compile the internal replacement independently: no Station/Publication
    // import is available to this root, and no new public module is exported.
    const transactional = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/transactional/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "transit_protocol", .module = protocol.module("transit_protocol") }},
    }) });
    const run_transactional = b.addRunArtifact(transactional);
    b.step("test-transactional", "Verify offline transactional capture records and recovery").dependOn(&run_transactional.step);
    test_step.dependOn(&run_transactional.step);
    check_step.dependOn(&transactional.step);
    const data = b.dependency("transit_data_client", .{ .target = target, .optimize = optimize });
    const storage = b.addModule("transit_exchange_storage", .{
        .root_source_file = b.path("src/transactional/storage_root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "transit_protocol", .module = protocol.module("transit_protocol") }, .{ .name = "transit_data_client", .module = data.module("transit_data_client") } },
    });
    const storage_tests = b.addTest(.{ .root_module = storage });
    b.step("test-storage", "Check private direct capture storage").dependOn(&b.addRunArtifact(storage_tests).step);
    test_step.dependOn(&b.addRunArtifact(storage_tests).step);
    check_step.dependOn(&storage_tests.step);
}
