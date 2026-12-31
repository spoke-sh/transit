//! Optional clock fault in the installed test server. LocalCollection.unit
//! reads the authorized checkpoint and samples its clock synchronously.
//! Fail that sample only. HTTP inspection and native collection use UTC.
const std = @import("std");
const local = @import("local");
const clock = @import("clock");

pub const Backend = local.Backend;
pub const Store = local.Store;
pub const PageStore = local.PageStore;
pub const DataStore = local.DataStore;
pub const DataAuthority = local.DataAuthority;
pub const StorageCollection = local.StorageCollection;
pub const PayloadStore = local.PayloadStore;

threadlocal var selected: ?u64 = null;

pub const DataCollection = struct {
    pub fn Collector(comptime Graph: type) type {
        const Direct = local.DataCollection.Collector(Graph);
        return struct {
            backend: *Backend,

            pub fn current(self: *@This()) !?Direct.State {
                var direct: Direct = .{ .backend = self.backend };
                const state = (try direct.current()) orelse return null;
                if (state.pending) |pending| {
                    if (!std.mem.eql(u8, pending.allocation.object_key.slice(), "table-segments/reused.tseg")) return state;
                    const target = std.c.getenv("TEST_TRANSIT_COLLECTION_CLOCK_CURSOR") orelse return state;
                    if (pending.cursor == try std.fmt.parseInt(u64, std.mem.span(target), 10)) selected = pending.cursor;
                }
                return state;
            }

            pub fn step(self: *@This(), engine: anytype, now: anytype) !bool {
                var direct: Direct = .{ .backend = self.backend };
                return direct.step(engine, now);
            }

            pub fn startAtActivity(self: *@This(), engine: anytype, position: u64, activity: u64) !void {
                var direct: Direct = .{ .backend = self.backend };
                return direct.startAtActivity(engine, position, activity);
            }
        };
    }
};

pub const transit_timex_size = clock.transit_timex_size;
pub const transit_timex_align = clock.transit_timex_align;
pub const transit_timex_status = clock.transit_timex_status;
pub const transit_timex_time = clock.transit_timex_time;
pub const transit_timex_maxerror = clock.transit_timex_maxerror;
pub const struct_timeval = clock.struct_timeval;
pub const TIME_ERROR = clock.TIME_ERROR;
pub const STA_UNSYNC = clock.STA_UNSYNC;
pub const STA_CLOCKERR = clock.STA_CLOCKERR;
pub const STA_NANO = clock.STA_NANO;

pub fn adjtimex(out: ?*clock.struct_timex) c_int {
    if (selected) |cursor| {
        selected = null;
        std.debug.print("Direct deletion cursor {d}: adjtimex unavailable\n", .{cursor});
        return -1;
    }
    return clock.adjtimex(out);
}
