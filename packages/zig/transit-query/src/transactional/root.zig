//! Private transactional Query Queue consumer and host executor over
//! `transit_query_direct.retained` and `station_transaction_internal` (zero
//! `GenServer`, `Turn`, or `Publication` dependencies).
const std = @import("std");

pub const direct = @import("transit_query_direct");
pub const station = @import("station_transaction_internal");
pub const retained = direct.retained;
pub const Command = @import("Command.zig");
pub const Executor = @import("Executor.zig");

test {
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(Command);
    std.testing.refAllDecls(Executor);
}

test "transactional Query Queue commands and STE1 completions require current definition" {
    const t = std.testing;
    const p = direct.protocol;

    const cmd: Command.Command = .{
        .definition = p.Growth.current_definition,
        .job_id = 42,
        .action = .{ .submit = .{ .requester = 5, .upload_id = 7, .reply = null } },
    };
    const encoded_cmd = try p.Json.valueAlloc(t.allocator, cmd);
    defer t.allocator.free(encoded_cmd);
    const comma = std.mem.indexOfScalar(u8, encoded_cmd, ',').?;
    const missing = try std.mem.concat(t.allocator, u8, &.{ "{", encoded_cmd[comma + 1 ..] });
    defer t.allocator.free(missing);
    try t.expectError(error.MissingField, p.Json.parseFromSliceOwned(Command.Command, t.allocator, missing));

    const comp: Command.Completion = .{
        .definition = p.Growth.current_definition,
        .job_id = 42,
        .correlation = 99,
        .phase = .complete,
        .manifest_sha256 = @splat(0xab),
        .rows = 16,
        .segments = 2,
        .result_bytes = 1024,
    };
    try comp.validate();
    const encoded_comp = try p.Json.valueAlloc(t.allocator, comp);
    defer t.allocator.free(encoded_comp);
    const foreign = try std.mem.replaceOwned(u8, t.allocator, encoded_comp, @tagName(p.Growth.current_definition), "foreign");
    defer t.allocator.free(foreign);
    try t.expectError(error.InvalidJsonShape, p.Json.parseFromSliceOwned(Command.Completion, t.allocator, foreign));
}
