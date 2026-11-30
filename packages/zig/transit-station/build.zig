const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const client = b.dependency("transit_client", .{ .target = target, .optimize = optimize });
    const frame = b.addModule("station_frame", .{
        .root_source_file = b.path("src/Frame.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "transit_client", .module = client.module("transit_client") }},
    });
    const fuze = b.dependency("transit_fuze", .{ .target = target, .optimize = optimize });
    const content = b.addModule("station_publication_content", .{ .root_source_file = b.path("src/PublicationContent.zig"), .target = target, .optimize = optimize });
    const process = b.addModule("station_process", .{
        .root_source_file = b.path("src/ProcessRuntime.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "transit_client", .module = client.module("transit_client") }, .{ .name = "transit_fuze", .module = fuze.module("transit_fuze") } },
    });
    process.addImport("station_frame", frame);
    process.addImport("station_publication_content", content);
    const process_tests = b.addTest(.{ .root_module = process });
    const catalog = b.dependency("transit_catalog", .{ .target = target, .optimize = optimize });
    const data = b.dependency("transit_data_client", .{ .target = target, .optimize = optimize });
    const module = b.addModule("transit_station", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "transit_catalog", .module = catalog.module("transit_catalog") }, .{ .name = "transit_data_client", .module = data.module("transit_data_client") } },
    });
    const tests = b.addTest(.{ .root_module = module });
    const run = b.addRunArtifact(tests);
    b.step("test-transactional", "Exercise database-owned Station behaviors").dependOn(&run.step);
    const test_step = b.step("test", "Exercise Station runtime and process components");
    test_step.dependOn(&run.step);
    test_step.dependOn(&b.addRunArtifact(process_tests).step);
    const check_step = b.step("check", "Compile standalone package tests without executing them");
    check_step.dependOn(&tests.step);
    check_step.dependOn(&process_tests.step);
}
