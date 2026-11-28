const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const exchange = b.dependency("transit_exchange", .{ .target = target, .optimize = optimize });
    const module = b.addModule("transit_station_http", .{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "transit_exchange", .module = exchange.module("transit_exchange") }, .{ .name = "transit_http", .module = b.dependency("transit_http", .{ .target = target, .optimize = optimize }).module("transit_http") } } });
    _ = b.addModule("transactional_http_internal", .{ .root_source_file = b.path("src/TransactionalWorker.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "transit_station_http", .module = module }, .{ .name = "exchange_transaction_internal", .module = exchange.module("exchange_transaction_internal") } } });
    const tests = b.addTest(.{ .root_module = module });
    b.step("test", "Check HTTP framing, capture and scope").dependOn(&b.addRunArtifact(tests).step);
    b.step("check", "Compile HTTP connector").dependOn(&tests.step);
}
