//! Component caller for an explicitly configured trusted capture host. Native
//! services intentionally install only CaptureReader; no public mutation route.
const c = @import("transit_catalog");
const capture = c.DirectSourceCapture;
const Self = @This();
catalog: *c.DirectCatalog,
policy: c.DirectCatalog.Policy,
authority: capture.Authority,
scope: ?Scope = null,

/// A live storage host lends its catalog only for one protected operation.
/// Origin replay and hold acquisition run outside this borrow and can use
/// ordinary signed requests against the same live host.
pub const Scope = struct {
    context: *anyopaque,
    enter: *const fn (*anyopaque) anyerror!void,
    check: *const fn (*anyopaque) anyerror!void,
    leave: *const fn (*anyopaque) void,

    pub fn call(scope: ?Scope, comptime operation: anytype, args: anytype) anyerror!@typeInfo(@typeInfo(@TypeOf(operation)).@"fn".return_type.?).error_union.payload {
        const active = scope orelse return @call(.auto, operation, args);
        try active.enter(active.context);
        defer active.leave(active.context);
        const result = try @call(.auto, operation, args);
        try active.check(active.context);
        return result;
    }
};

pub fn reserve(self: Self, descriptor: capture.Descriptor) !capture.Observation {
    return Scope.call(self.scope, c.DirectCatalog.captureReserve, .{ self.catalog, descriptor, self.policy, self.authority });
}
pub fn inspect(self: Self, lookup: capture.Lookup) !?capture.Observation {
    return Scope.call(self.scope, c.DirectCatalog.captureInspect, .{ self.catalog, lookup, self.policy, self.authority });
}
pub fn upload(self: Self, request: capture.Upload) !capture.Observation {
    return Scope.call(self.scope, c.DirectCatalog.captureUpload, .{ self.catalog, request, self.policy, self.authority });
}
pub fn verify(self: Self, verifier: *capture.Verifier, work: capture.StepBudget) !capture.Observation {
    return Scope.call(self.scope, c.DirectCatalog.captureVerify, .{ self.catalog, verifier, work, self.policy, self.authority });
}
pub fn publish(self: Self, publication: c.DirectSourcePublication) !capture.Observation {
    return Scope.call(self.scope, c.DirectCatalog.capturePublish, .{ self.catalog, publication, self.policy, self.authority });
}
pub fn advance(self: Self, key: c.DirectClientToken.Key, command: c.DirectTransactionControl.Command, steps: u16) !capture.Observation {
    return Scope.call(self.scope, c.DirectCatalog.captureAdvance, .{ self.catalog, key, command, steps, self.policy, self.authority });
}
pub fn close(self: Self, control: capture.Control) !capture.Observation {
    return Scope.call(self.scope, c.DirectCatalog.captureClose, .{ self.catalog, control, self.policy, self.authority });
}
