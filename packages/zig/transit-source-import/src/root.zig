//! Trusted component seam for already sealed finite HTTP observations. This
//! package has no dispatch, socket, credential resolver or scheduler capability.
pub const data = @import("transit_data_client");
pub const http = @import("transit_station_http");
pub const Input = @import("Saved.zig").Input;
pub const Saved = Input(@import("Saved.zig").Publication);
pub const JournalFor = @import("Journal.zig").For;
pub const Journal = JournalFor(Saved);
pub const ImportWithOrigin = @import("Importer.zig").WithOrigin;
pub const Importer = @import("Importer.zig").Importer;

test {
    _ = Saved;
    _ = Journal;
    _ = @import("import_test.zig");
}
