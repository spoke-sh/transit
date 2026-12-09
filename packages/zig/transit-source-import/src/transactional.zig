//! Transactional SOURCE HTTP capture handoff over `transit_exchange_storage`
//! (`Reader` + `Holds` `.consumer`) and `transit_station_http_transactional`
//! (`Replay.Validator`). Zero native-turn `Exchange`, sockets, or credentials.
pub const data = @import("transit_data_client");
pub const storage = @import("transit_exchange_storage");
pub const http = @import("transit_station_http_transactional");
pub const Saved = @import("transactional/Saved.zig");
pub const Journal = @import("transactional/Journal.zig");
pub const Origin = @import("transactional/Origin.zig");
pub const Importer = @import("transactional/Importer.zig").Importer;

test {
    _ = Saved;
    _ = Journal;
    _ = Origin;
    _ = @import("transactional/import_test.zig");
}
