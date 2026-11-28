//! Stream/Queue values carried by the existing signed catalog connection.
const c = @import("root.zig");
const Wire = @import("PartitionCatalogProtocol.zig").For(c.DirectLog);
pub const Ddl = Wire.Ddl;
pub const Operation = Wire.Operation;
pub const Definition = Wire.Definition;
pub const Page = Wire.Page;
pub const PendingPage = Wire.PendingPage;
pub const validateMetadata = Wire.validateMetadata;
pub const decodeMetadata = Wire.decodeMetadata;
