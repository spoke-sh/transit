//! Native authority persistence through the shared local log/object boundaries.
pub const Backend = @import("Backend.zig");
pub const Store = @import("Store.zig");
pub const PageStore = @import("PageStore.zig");
pub const DataStore = @import("DataStore.zig");
pub const DataAuthority = @import("DataAuthority.zig");
pub const TestCutReplay = if (@import("builtin").is_test) @import("cut_replay_test.zig") else void;
pub const DataCuts = @import("DataCuts.zig");
pub const DataCollection = @import("DataCollection.zig");
pub const StorageCollection = @import("StorageCollection.zig");
pub const PayloadStore = @import("PayloadStore.zig");

test {
    _ = @import("UploadQueue.zig");
    _ = @import("native_test.zig");
    _ = @import("data_test.zig");
    _ = @import("collection_test.zig");
    _ = @import("payload_test.zig");
    _ = @import("data_allocations_test.zig");
    _ = @import("data_mark_work_test.zig");
    _ = @import("data_collection_test.zig");
}
