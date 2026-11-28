const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const http = b.dependency("transit_station_http", .{ .target = target, .optimize = optimize });
    const module = b.addModule("transit_source_import", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "transit_data_client", .module = b.dependency("transit_data_client", .{ .target = target, .optimize = optimize }).module("transit_data_client") },
            .{ .name = "transit_station_http", .module = http.module("transit_station_http") },
        },
    });
    const transactional = b.addModule("transactional_source_import_internal", .{
        .root_source_file = b.path("src/Transactional.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "transit_source_import", .module = module }, .{ .name = "transactional_http_internal", .module = http.module("transactional_http_internal") } },
    });
    const handoff_tests = b.addTest(.{ .root_module = transactional });
    b.step("check-transactional", "Compile transactional SOURCE handoff").dependOn(&handoff_tests.step);
    const tests = b.addTest(.{ .root_module = module });
    b.step("check", "Compile the sealed SOURCE importer").dependOn(&tests.step);
    const test_step = b.step("test", "Prove retained HTTP handoff without dispatch");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    test_step.dependOn(&b.addRunArtifact(handoff_tests).step);
    const process = b.addExecutable(.{ .name = "transit-source-capture-fixture", .root_module = b.createModule(.{
        .root_source_file = b.path("src/process_fixture.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "transit_data_client", .module = module.import_table.get("transit_data_client").? },
            .{ .name = "transit_station_http", .module = module.import_table.get("transit_station_http").? },
        },
    }) });
    const install = b.addInstallArtifact(process, .{});
    b.step("process-fixture", "Build the separate-process capture proof host").dependOn(&install.step);
}
