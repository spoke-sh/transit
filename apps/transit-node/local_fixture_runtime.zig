//! Test-only compositions can reopen the one joined native owner without a listener.
pub const Runtime = @import("Local.zig").Runtime;
pub const Config = @import("Local.zig").Config;
pub const Policy = @import("LocalCatalogPolicy.zig");
pub const telemetry = @import("transit_observability").telemetry;
pub const DataStore = @import("transit_backend_local").DataStore;
