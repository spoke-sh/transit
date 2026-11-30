//! Finite HTTP application over declared Station actors and a captured Exchange.
const std = @import("std");

pub fn main(init: std.process.Init) !void {
    try @import("exchange_caller").fixedMain(init, .http);
}
