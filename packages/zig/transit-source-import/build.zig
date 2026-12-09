const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const data_dep = b.dependency("transit_data_client", .{ .target = target, .optimize = optimize });
    const exchange_dep = b.dependency("transit_exchange", .{ .target = target, .optimize = optimize });
    const http_dep = b.dependency("transit_station_http", .{ .target = target, .optimize = optimize });

    const module = b.addModule("transit_source_import", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "transit_data_client", .module = data_dep.module("transit_data_client") },
            .{ .name = "transit_station_http", .module = http_dep.module("transit_station_http") },
        },
    });
    const tx_module = b.addModule("transit_source_import_transactional", .{
        .root_source_file = b.path("src/transactional.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "transit_data_client", .module = data_dep.module("transit_data_client") },
            .{ .name = "transit_exchange_storage", .module = exchange_dep.module("transit_exchange_storage") },
            .{ .name = "transit_station_http_transactional", .module = http_dep.module("transit_station_http_transactional") },
        },
    });
    const tests = b.addTest(.{ .root_module = module });
    const tx_tests = b.addTest(.{ .root_module = tx_module });
    const check_step = b.step("check", "Compile the sealed SOURCE importer");
    check_step.dependOn(&tests.step);
    check_step.dependOn(&tx_tests.step);
    const test_step = b.step("test", "Prove retained HTTP handoff without dispatch");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    test_step.dependOn(&b.addRunArtifact(tx_tests).step);

    const process = b.addExecutable(.{ .name = "transit-source-capture-fixture", .root_module = b.createModule(.{
        .root_source_file = b.path("src/process_fixture.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "transit_data_client", .module = data_dep.module("transit_data_client") },
            .{ .name = "transit_station_http", .module = http_dep.module("transit_station_http") },
        },
    }) });
    const tx_process = b.addExecutable(.{ .name = "transit-source-capture-transactional-fixture", .root_module = b.createModule(.{
        .root_source_file = b.path("src/transactional_process_fixture.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "transit_data_client", .module = data_dep.module("transit_data_client") },
            .{ .name = "transit_exchange_storage", .module = exchange_dep.module("transit_exchange_storage") },
            .{ .name = "transit_station_http_transactional", .module = http_dep.module("transit_station_http_transactional") },
        },
    }) });
    const install = b.addInstallArtifact(process, .{});
    const tx_install = b.addInstallArtifact(tx_process, .{});
    const fixture_step = b.step("process-fixture", "Build the separate-process capture proof hosts");
    fixture_step.dependOn(&install.step);
    fixture_step.dependOn(&tx_install.step);
}
