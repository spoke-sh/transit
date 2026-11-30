//! Station actors, behavior turns, calls and supervision over declared database resources.
pub const data = @import("transit_data_client");
pub const protocol = catalog.protocol;
pub const catalog = @import("transit_catalog");
pub const ResourceInstaller = @import("transactional/ResourceInstaller.zig");
pub const Actor = @import("transactional/Actor.zig");
pub const Turn = @import("transactional/Turn.zig");
pub const Effect = @import("transactional/Effect.zig");
pub const ControlKV = @import("transactional/ControlKV.zig");
pub const EffectDirectory = @import("transactional/EffectDirectory.zig");
pub const Envelope = @import("transactional/Envelope.zig");
pub const Wait = @import("transactional/Wait.zig");
pub const Timer = @import("transactional/Timer.zig");
pub const Runner = @import("transactional/Runner.zig");
pub const Inspection = @import("transactional/Inspection.zig");
pub const Observer = @import("transactional/Observer.zig");
pub const Pool = @import("transactional/Pool.zig");
pub const Registry = @import("transactional/Registry.zig");
pub const Supervisor = @import("transactional/Supervisor.zig");
pub const ServiceController = @import("transactional/ServiceController.zig");

test {
    _ = Actor;
    _ = Turn;
    _ = Envelope;
    _ = Effect;
    _ = EffectDirectory;
    _ = Wait;
    _ = Timer;
    _ = Runner;
    _ = Observer;
    _ = Pool;
    _ = Registry;
    _ = Supervisor;
    _ = ServiceController;
    _ = @import("transactional/calls_test.zig");
}
