//! Verify one bounded protocol member and recheck access before advancing.
const std = @import("std");
const Capture = @import("TransactionalCapture.zig");
const Client = Capture.catalog.DirectTableClient;

pub fn Reader(comptime Adapter: type) type {
    return struct {
        const Self = @This();
        pub const Page = union(enum) {
            member: struct { ordinal: u32, kind: Adapter.Kind, bytes: []const u8 },
            complete: struct { coverage: Capture.Coverage, terminal: Adapter.Completion },

            fn identity(_: std.mem.Allocator, value: Page) !Page {
                return value;
            }
        };

        capture: Capture,
        cursor: Capture.Cursor,
        validator: Adapter.Validator,
        finished: bool = false,

        pub fn open(arena: *std.heap.ArenaAllocator, reader: Client, capture: Capture, chain: ?[32]u8, policy: Capture.ReplayPolicy) !Self {
            const cursor = try capture.observedCursor(arena, reader, chain);
            if (capture.protocol != Adapter.format) return error.WrongExchangeProtocol;
            return .{ .capture = capture, .cursor = cursor, .validator = try Adapter.init(cursor.terminal.?, policy) };
        }

        /// Member bytes belong to this call's arena. Completion requires the
        /// signed terminal coverage and protocol-specific validation.
        pub fn next(self: *Self, arena: *std.heap.ArenaAllocator, reader: Client) !Page {
            return self.nextAs(arena, reader, Page, Page.identity);
        }

        /// Bindings can encode the result in private scratch before the final
        /// authorization check. A refusal preserves the ordinal and verifier.
        pub fn nextAs(self: *Self, arena: *std.heap.ArenaAllocator, reader: Client, comptime Result: type, comptime encode: fn (std.mem.Allocator, Page) anyerror!Result) !Result {
            if (self.finished) return error.ExchangeReplayComplete;
            const buffered = try self.capture.buffer(arena, reader, self.cursor);
            var validator = self.validator;
            const page: Page = switch (buffered.data) {
                .member => |member| .{ .member = .{ .ordinal = member.evidence.ordinal, .kind = try Adapter.push(&validator, member.evidence.kind, member.bytes), .bytes = member.bytes } },
                .end => |end| .{ .complete = .{ .coverage = end.coverage, .terminal = try validator.finish() } },
            };
            const result = try encode(arena.allocator(), page);
            _ = try buffered.disclose(self.capture, arena, reader, &self.cursor);
            self.validator = validator;
            self.finished = page == .complete;
            return result;
        }
    };
}
