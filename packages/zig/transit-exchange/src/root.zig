//! Durable finite captures above Station. This package cannot dispatch I/O.
pub const evidence = @import("exchange_evidence");
pub const Failure = evidence.Failure;
pub const PreparationFailure = evidence.PreparationFailure;
pub const PolicyDifference = evidence.PolicyDifference;
pub const AdmissionRejection = evidence.AdmissionRejection;
pub const OutcomeDiagnostic = evidence.OutcomeDiagnostic;
pub const codec = evidence.codec;
pub const Phase = evidence.Phase;
pub const Limits = evidence.Limits;
pub const Origin = evidence.Origin;
pub const Descriptor = evidence.Descriptor;
pub const Member = evidence.Member;
pub const Coverage = evidence.Coverage;
pub const station = @import("transit_station");
pub const p = station.protocol;
pub const Publication = station.Publication;
pub const Exchange = @import("Exchange.zig");
pub const Client = @import("Client.zig");
pub const Caller = @import("Caller.zig").For;
pub const Worker = @import("Worker.zig").For;
pub const Service = @import("Service.zig").For;
pub const Intent = struct {
    pub const magic = "EXI1";
    resource: u64,
    exchange: u64,
    segments: u32,
    bytes: u64,
    chain: [32]u8,
    pub fn validate(self: Intent) !void {
        if (self.resource == 0 or self.exchange == 0 or self.segments == 0) return error.InvalidExchangeRecord;
    }
    pub fn encode(self: Intent) !p.Value {
        return codec.encode(self);
    }
    pub fn decode(value: p.Value) !Intent {
        return codec.decode(Intent, value);
    }
};
test {
    _ = AdmissionRejection;
    _ = Client;
    _ = Failure;
    _ = @import("exchange_test.zig");
}
