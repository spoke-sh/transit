//! The installed runner has no fault callback or hook storage. Native
//! qualification builds include hooks in their own executable.
const root = @import("root");
pub const enabled = @import("builtin").is_test or (@hasDecl(root, "station_fault_injection") and root.station_fault_injection);
pub const empty = if (enabled) null else {};

pub fn Slot(comptime Hook: type) type {
    return if (enabled) ?Hook else void;
}
