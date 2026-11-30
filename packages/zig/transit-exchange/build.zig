const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const station = b.dependency("transit_station", .{ .target = target, .optimize = optimize });
    const evidence = b.addModule("exchange_evidence", .{
        .root_source_file = b.path("src/Evidence.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "transit_protocol", .module = b.dependency("transit_protocol", .{ .target = target, .optimize = optimize }).module("transit_protocol") },
            .{ .name = "station_publication_content", .module = station.module("station_publication_content") },
            .{ .name = "station_frame", .module = station.module("station_frame") },
        },
    });
    const module = b.addModule("transit_exchange", .{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "transit_station", .module = station.module("station_process") }} });
    module.addImport("exchange_evidence", evidence);
    // Internal composition while the installed connector families migrate.
    _ = b.addModule("exchange_transaction_internal", .{
        .root_source_file = b.path("src/TransactionalCapture.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "exchange_evidence", .module = evidence }, .{ .name = "station_behavior", .module = station.module("transit_station") } },
    });
    const tests = b.addTest(.{ .root_module = module });
    const test_step = b.step("test", "Check exchange capture, identity and cleanup");
    const evidence_tests = b.addTest(.{ .root_module = evidence });
    test_step.dependOn(&b.addRunArtifact(evidence_tests).step);
    test_step.dependOn(&b.addRunArtifact(tests).step);
    b.step("check", "Compile exchange capture").dependOn(&tests.step);
}
