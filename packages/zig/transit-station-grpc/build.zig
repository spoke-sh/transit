const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const exchange = b.dependency("transit_exchange", .{ .target = target, .optimize = optimize });
    const grpc_dep = b.dependency("transit_grpc", .{ .target = target, .optimize = optimize });
    const station = b.dependency("transit_station", .{ .target = target, .optimize = optimize });
    const module = b.addModule("transit_station_grpc", .{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = optimize, .imports = &.{
        .{ .name = "transit_exchange", .module = exchange.module("transit_exchange") },
        .{ .name = "transit_grpc", .module = grpc_dep.module("transit_grpc") },
    } });
    const generator = b.addExecutable(.{ .name = "transit-grpc-bindings", .root_module = b.createModule(.{ .root_source_file = b.path("src/generate.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "transit_station_grpc", .module = module }} }) });
    b.installArtifact(generator);
    const generate = b.addRunArtifact(generator);
    if (b.option([]const u8, "descriptor", "Local FileDescriptorSet path")) |path| generate.addFileArg(.{ .cwd_relative = path });
    b.step("generate", "Generate request helpers from a local descriptor set").dependOn(&generate.step);
    const tests = b.addTest(.{ .root_module = module });
    const test_step = b.step("test", "Check finite RPC publication and capture");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    const check_step = b.step("check", "Compile RPC adapter");
    check_step.dependOn(&tests.step);

    const transactional = b.addModule("transit_station_grpc_transactional", .{
        .root_source_file = b.path("src/transactional/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "transit_grpc", .module = grpc_dep.module("transit_grpc") },
            .{ .name = "transit_exchange_storage", .module = exchange.module("transit_exchange_storage") },
            .{ .name = "station_transaction_internal", .module = station.module("station_transaction_internal") },
        },
    });
    const transactional_tests = b.addTest(.{ .root_module = transactional });
    const run_transactional = b.addRunArtifact(transactional_tests);
    b.step("test-transactional", "Check transactional RPC capture, replay, followup and executor").dependOn(&run_transactional.step);
    test_step.dependOn(&run_transactional.step);
    check_step.dependOn(&transactional_tests.step);
}
