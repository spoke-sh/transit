//! Station-free retained Query uploads, computation-owned Table/KV snapshot
//! pins, bounded Fuze single-source and multi-Table relational capture, and
//! pre-/post-buffer-authorized result readers over DirectKV + DirectStream.
pub const Records = @import("Records.zig");
pub const StreamStaging = @import("StreamStaging.zig");
pub const Upload = @import("Upload.zig");
pub const Pin = @import("Pin.zig");
pub const Source = @import("Source.zig");
pub const Capture = @import("Capture.zig");
pub const Result = @import("Result.zig");

test {
    const t = @import("std").testing;
    _ = @import("retained_test.zig");
    t.refAllDecls(@This());
    t.refAllDecls(Records);
    t.refAllDecls(StreamStaging);
    t.refAllDecls(Upload);
    t.refAllDecls(Pin);
    t.refAllDecls(Source);
    t.refAllDecls(Capture);
    t.refAllDecls(Result);
}
