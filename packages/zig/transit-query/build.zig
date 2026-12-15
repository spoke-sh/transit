const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const station = b.dependency("transit_station", .{ .target = target, .optimize = optimize });
    const document = b.dependency("transit_station_document", .{ .target = target, .optimize = optimize });
    const catalog = b.dependency("transit_catalog", .{ .target = target, .optimize = optimize });
    const config = b.dependency("transit_config", .{ .target = target, .optimize = optimize });
    const query_direct = b.dependency("transit_query_direct", .{ .target = target, .optimize = optimize });
    const module = b.addModule("transit_query", .{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "transit_query_direct", .module = query_direct.module("transit_query_direct") }, .{ .name = "transit_config", .module = config.module("transit_config") }, .{ .name = "transit_station", .module = station.module("transit_station") }, .{ .name = "transit_station_document", .module = document.module("transit_station_document") }, .{ .name = "transit_catalog", .module = catalog.module("transit_catalog") } } });
    const filters = b.option([]const []const u8, "test-filter", "Run query tests whose names contain a filter") orelse &.{};
    const transactional = b.addModule("transit_query_transactional", .{
        .root_source_file = b.path("src/transactional/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "transit_query_direct", .module = query_direct.module("transit_query_direct") },
            .{ .name = "station_transaction_internal", .module = station.module("station_transaction_internal") },
        },
    });
    const transactional_tests = b.addTest(.{ .root_module = transactional, .filters = filters });
    const run_transactional = b.addRunArtifact(transactional_tests);
    b.step("test-transactional", "Check transactional Query Queue commands and executor").dependOn(&run_transactional.step);
    const tests = b.addTest(.{ .root_module = module, .filters = filters });
    b.step("test-unit", "Run query component tests").dependOn(&b.addRunArtifact(tests).step);
    const catalog_tests = b.addTest(.{ .filters = filters, .root_module = b.createModule(.{
        .root_source_file = b.path("src/native_catalog_query_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "transit_query", .module = module }},
    }) });
    const catalog_run = b.addRunArtifact(catalog_tests);
    b.step("test-catalog-query", "Verify durable catalog query authority and recovery").dependOn(&catalog_run.step);
    const api = b.addExecutable(.{ .name = "transit-query-api", .root_module = b.createModule(.{
        .root_source_file = b.path("src/export.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "transit_query", .module = module }},
    }) });
    b.installArtifact(api);
    const settings_contract = b.addExecutable(.{ .name = "transit-configuration-contract", .root_module = b.createModule(.{
        .root_source_file = b.path("src/settings_export.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "transit_query", .module = module }},
    }) });
    b.installArtifact(settings_contract);
    const check = b.step("check", "Compile the public query package");
    check.dependOn(&api.step);
    check.dependOn(&settings_contract.step);
    check.dependOn(&transactional_tests.step);
    const test_step = b.step("test", "Check public query contracts and bounded codecs");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    test_step.dependOn(&catalog_run.step);
    test_step.dependOn(&run_transactional.step);
    check.dependOn(&tests.step);
    check.dependOn(&catalog_tests.step);
}
