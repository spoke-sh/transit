const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const flight_dep = b.dependency("transit_flight", .{ .target = target, .optimize = optimize });
    const grpc_dep = b.dependency("transit_station_grpc", .{ .target = target, .optimize = optimize });
    const module = b.addModule("transit_station_flight", .{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = optimize, .imports = &.{
        .{ .name = "transit_flight", .module = flight_dep.module("transit_flight") },
        .{ .name = "transit_station_grpc", .module = grpc_dep.module("transit_station_grpc") },
    } });
    const tx_module = b.addModule("transit_station_flight_transactional", .{ .root_source_file = b.path("src/transactional/root.zig"), .target = target, .optimize = optimize, .imports = &.{
        .{ .name = "transit_flight", .module = flight_dep.module("transit_flight") },
        .{ .name = "transit_station_grpc_transactional", .module = grpc_dep.module("transit_station_grpc_transactional") },
    } });
    const unit = b.addTest(.{ .root_module = module });
    const tx_unit = b.addTest(.{ .root_module = tx_module });
    const check_step = b.step("check", "Compile recorded Flight adapter");
    check_step.dependOn(&unit.step);
    check_step.dependOn(&tx_unit.step);
    const test_step = b.step("test", "Test recorded Flight adapter");
    test_step.dependOn(&b.addRunArtifact(unit).step);
    test_step.dependOn(&b.addRunArtifact(tx_unit).step);
}
