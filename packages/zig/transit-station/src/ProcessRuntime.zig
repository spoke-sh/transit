//! Station behaviors run in callers over the public Transit client.
pub const client = @import("transit_client");
pub const protocol = client.protocol;
pub const Frame = @import("station_frame");
pub const Turn = @import("Turn.zig");
pub const GenServer = @import("GenServer.zig");
pub const TableData = @import("TableData.zig");
pub const TableCandidate = @import("TableCandidate.zig");
pub const BlockRecord = @import("BlockRecord.zig");
pub const testing = if (@import("builtin").is_test) struct {
    pub const Blocks = @import("TestBlocks.zig");
} else struct {};
pub const TablePages = @import("TablePages.zig");
pub const TableHead = @import("TableHead.zig");
pub const TableHistory = @import("TableHistory.zig");
pub const TableChanges = @import("TableChanges.zig");
pub const TableReader = @import("TableReader.zig");
pub const TableCreation = @import("TableCreation.zig");
pub const TableWrite = @import("TableWrite.zig");
pub const TableCleanup = @import("TableCleanup.zig");
pub const Publication = @import("Publication.zig");
pub const PublicationReference = @import("PublicationReference.zig");
pub const ImmutableIndex = @import("ImmutableIndex.zig");
pub const PublicationParts = @import("PublicationParts.zig");
pub const PublicationUpload = @import("PublicationUpload.zig");
pub const Query = @import("Query.zig");
pub const Registry = @import("Registry.zig");
pub const Waiting = @import("Waiting.zig");
pub const Supervisor = @import("Supervisor.zig");
pub const Metadata = @import("Metadata.zig");
pub const fuze = @import("transit_fuze");
test {
    _ = TableData;
    _ = @import("table_pages_test.zig");
    _ = @import("growing_test.zig");
    _ = @import("query_growing_test.zig");
    _ = @import("publication_test.zig");
    _ = ImmutableIndex;
    _ = @import("index_test.zig");
    _ = Frame;
    _ = Turn;
    _ = GenServer;
    _ = Query;
    _ = Registry;
    _ = Waiting;
    _ = Supervisor;
    _ = Metadata;
}
