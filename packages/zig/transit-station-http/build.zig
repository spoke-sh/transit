const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const exchange = b.dependency("transit_exchange", .{ .target = target, .optimize = optimize });
    const http_dep = b.dependency("transit_http", .{ .target = target, .optimize = optimize });
    const station = b.dependency("transit_station", .{ .target = target, .optimize = optimize });
    const module = b.addModule("transit_station_http", .{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "transit_exchange", .module = exchange.module("transit_exchange") }, .{ .name = "transit_http", .module = http_dep.module("transit_http") } } });
    const tests = b.addTest(.{ .root_module = module });
    const test_step = b.step("test", "Check HTTP framing, capture and scope");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    const check_step = b.step("check", "Compile HTTP connector");
    check_step.dependOn(&tests.step);

    const transactional = b.addModule("transit_station_http_transactional", .{
        .root_source_file = b.path("src/transactional/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "transit_http", .module = http_dep.module("transit_http") },
            .{ .name = "transit_exchange_storage", .module = exchange.module("transit_exchange_storage") },
            .{ .name = "station_transaction_internal", .module = station.module("station_transaction_internal") },
        },
    });
    const transactional_tests = b.addTest(.{ .root_module = transactional });
    const run_transactional = b.addRunArtifact(transactional_tests);
    b.step("test-transactional", "Check transactional HTTP capture, replay and executor").dependOn(&run_transactional.step);
    test_step.dependOn(&run_transactional.step);
    check_step.dependOn(&transactional_tests.step);
}
