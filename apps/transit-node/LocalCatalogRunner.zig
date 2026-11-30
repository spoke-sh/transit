//! Explicit service execution over retained catalog work and the existing native
//! registration ledger. Inspection never enters this runner. Callers serialize
//! catalog DDL and the registrar's native sequence; its key grants no Table rights
//! to the original caller.
const std = @import("std");
const c = @import("transit_catalog");
const client = @import("transit_client");
const backend = @import("transit_backend_local");
const p = c.protocol;
const g = p.Growth;
const D = c.DirectCatalog;
const Engine = backend.DataAuthority.Engine;
const Self = @This();

engine: *Engine,
principal: u64,
key: p.Ed25519.KeyPair,
role: ?u64 = null,
/// Fault/race injection after preparing a native candidate, before its final
/// original-caller check. No deployment configuration exposes this callback.
after_prepare: ?struct { context: *anyopaque, run: *const fn (*anyopaque, *Engine) anyerror!void } = null,

const Transport = struct {
    engine: *Engine,
    pub fn query(self: *@This(), query_value: g.Query, key: p.Ed25519.KeyPair) !g.Response {
        return self.engine.query(try g.signQuery(query_value, key));
    }
};
pub const Result = struct { observation: D.Observation, native_steps: u16 };
pub const NamespaceResult = struct { observation: c.DirectNamespace.Observation, native_steps: u16 };
/// The step bound limits one request's work, not total registration progress.
/// A later explicit call resumes the same operation and native change record.
pub fn run(self: *Self, catalog: *D, binding: p.DataLifecycle.Binding, policy: D.Policy, step_limit: u16) !Result {
    return self.runInner(false, catalog, binding, policy, step_limit);
}
pub fn runNamespace(self: *Self, catalog: *D, binding: c.DirectNamespace.Binding, policy: D.Policy, step_limit: u16) !NamespaceResult {
    return self.runInner(true, catalog, binding, policy, step_limit);
}
/// Each iteration performs at most one native registration step or one private
/// partition initialization. The next call resumes the original accepted work.
pub fn runLog(self: *Self, catalog: *D, binding: p.DataLifecycle.Binding, policy: D.Policy, step_limit: u16) !c.DirectLog.Observation {
    return self.runPartition(c.DirectLog, catalog, binding, policy, step_limit);
}
pub fn runPartition(self: *Self, comptime Domain: type, catalog: *D, binding: p.DataLifecycle.Binding, policy: D.Policy, step_limit: u16) !Domain.Observation {
    if (step_limit == 0 or step_limit > 256) return error.InvalidCatalogStepBudget;
    var transport: Transport = .{ .engine = self.engine };
    const registrar: client.AuthorizationClientWithTransport(Transport) = .{ .transport = &transport, .realm = self.engine.genesis.realm, .principal = self.principal, .key = self.key, .role = self.role };
    for (0..step_limit) |_| {
        const observed = try catalog.partitionOperation(Domain, binding, .inspect, policy);
        if (observed != .operation or !observed.operation.pending()) return observed;
        const plan = if (binding.action == .create) try catalog.partitionRegistration(Domain, binding, policy) else null;
        if (plan == null) {
            _ = try catalog.partitionOperation(Domain, binding, .execute, policy);
            continue;
        }
        const next = registrar.registrationAt(plan.?.action, plan.?.authorization_revision) catch |err| {
            if (err == error.StaleAuthorizationRevision) return catalog.partitionOperation(Domain, binding, .inspect, policy);
            return err;
        };
        switch (next) {
            .ready => continue,
            .submit => |signed| {
                const prepared = self.engine.prepare(signed) catch |err| {
                    if (err == error.AlreadyCommitted or err == error.StaleAuthorizationRevision) continue;
                    return err;
                };
                if (self.after_prepare) |inject| try inject.run(inject.context, self.engine);
                const checked = try catalog.partitionRegistration(Domain, binding, policy) orelse continue;
                if (!std.meta.eql(checked.action, plan.?.action)) return error.CatalogIdentityConflict;
                if (checked.authorization_revision != plan.?.authorization_revision) continue;
                _ = self.engine.commit(prepared) catch |err| {
                    if (err == error.Conflict) continue;
                    return err;
                };
            },
        }
    }
    return catalog.partitionOperation(Domain, binding, .inspect, policy);
}
fn observe(comptime namespace: bool, catalog: *D, binding: anytype, policy: D.Policy) !(if (namespace) c.DirectNamespace.Observation else D.Observation) {
    return if (namespace) catalog.namespaceOperation(binding, .inspect, policy) else catalog.status(binding, policy);
}
fn registration(comptime namespace: bool, catalog: *D, binding: anytype, policy: D.Policy) !?D.Registration {
    return if (namespace) catalog.namespaceRegistration(binding, policy) else catalog.registration(binding, policy);
}
fn runInner(self: *Self, comptime namespace: bool, catalog: *D, binding: anytype, policy: D.Policy, step_limit: u16) !(if (namespace) NamespaceResult else Result) {
    if (step_limit == 0 or step_limit > 256) return error.InvalidCatalogStepBudget;
    var native_steps: u16 = 0;
    var attempts: u16 = 0;
    var transport: Transport = .{ .engine = self.engine };
    const registrar: client.AuthorizationClientWithTransport(Transport) = .{ .transport = &transport, .realm = self.engine.genesis.realm, .principal = self.principal, .key = self.key, .role = self.role };
    while (true) {
        const observed = try observe(namespace, catalog, binding, policy);
        if (!namespace) if (observed == .finalizing) {
            if (attempts == step_limit) return .{ .observation = observed, .native_steps = native_steps };
            attempts += 1;
            _ = try catalog.settle(binding, policy);
            continue;
        };
        const admitted = if (namespace) observed == .operation and observed.operation.phase == .admitted else observed == .admitted;
        if (!admitted) return .{ .observation = observed, .native_steps = native_steps };
        if (binding.action != .create) return .{ .observation = if (namespace) try catalog.namespaceOperation(binding, .execute, policy) else try catalog.perform(binding, policy), .native_steps = native_steps };
        const plan = try registration(namespace, catalog, binding, policy) orelse {
            if (!namespace) _ = try catalog.attachRegistration(binding, policy);
            return .{ .observation = if (namespace) try catalog.namespaceOperation(binding, .execute, policy) else try catalog.perform(binding, policy), .native_steps = native_steps };
        };
        if (attempts == step_limit) return .{ .observation = observed, .native_steps = native_steps };
        attempts += 1;
        const next = registrar.registrationAt(plan.action, plan.authorization_revision) catch |err| {
            // Changed policy has accepted no registrar step. A fresh loop must
            // establish the original caller's current rights again.
            if (err == error.StaleAuthorizationRevision) return .{ .observation = try observe(namespace, catalog, binding, policy), .native_steps = native_steps };
            return err;
        };
        switch (next) {
            .ready => continue,
            .submit => |signed| {
                const prepared = self.engine.prepare(signed) catch |err| {
                    if (err == error.AlreadyCommitted or err == error.StaleAuthorizationRevision) return .{ .observation = try observe(namespace, catalog, binding, policy), .native_steps = native_steps };
                    return err;
                };
                if (self.after_prepare) |inject| try inject.run(inject.context, self.engine);
                const checked = try registration(namespace, catalog, binding, policy) orelse continue;
                if (!std.meta.eql(checked.action, plan.action)) return error.CatalogIdentityConflict;
                if (checked.authorization_revision != plan.authorization_revision) return .{ .observation = try observe(namespace, catalog, binding, policy), .native_steps = native_steps };
                // The final check also covers resource retirement. Native CAS
                // rejects any later native change, even when it did not change
                // the authorization revision. Never reprepare behind that check.
                _ = self.engine.commit(prepared) catch |err| {
                    if (err == error.Conflict) return .{ .observation = try observe(namespace, catalog, binding, policy), .native_steps = native_steps };
                    return err;
                };
                native_steps += 1;
            },
        }
    }
}

/// Metadata publication is one catalog append. Native registration may need
/// bounded preparation steps; an uncertain reply resumes this same proposal.
pub fn runDefinition(self: *Self, catalog: *D, request: c.DirectDefinition.Request, policy: D.Policy, step_limit: u16) !c.DirectDefinition.Observation {
    if (step_limit == 0 or step_limit > 256) return error.InvalidCatalogStepBudget;
    var transport: Transport = .{ .engine = self.engine };
    const registrar: client.AuthorizationClientWithTransport(Transport) = .{ .transport = &transport, .realm = self.engine.genesis.realm, .principal = self.principal, .key = self.key, .role = self.role };
    for (0..step_limit) |_| {
        const observed = try catalog.definitionOperation(request, .inspect, policy);
        if (observed == .operation) return observed;
        const plan = try catalog.definitionRegistration(request, policy);
        if (plan == null) return catalog.definitionOperation(request, .accept, policy);
        const next = registrar.registrationAt(plan.?.action, plan.?.authorization_revision) catch |err| {
            if (err == error.StaleAuthorizationRevision) return .registration_pending;
            return err;
        };
        switch (next) {
            .ready => continue,
            .submit => |signed| {
                const prepared = self.engine.prepare(signed) catch |err| {
                    if (err == error.AlreadyCommitted or err == error.StaleAuthorizationRevision) continue;
                    return err;
                };
                if (self.after_prepare) |inject| try inject.run(inject.context, self.engine);
                const checked = try catalog.definitionRegistration(request, policy) orelse continue;
                if (!std.meta.eql(checked.action, plan.?.action)) return error.CatalogIdentityConflict;
                if (checked.authorization_revision != plan.?.authorization_revision) continue;
                _ = self.engine.commit(prepared) catch |err| {
                    if (err == error.Conflict) continue;
                    return err;
                };
            },
        }
    }
    return .registration_pending;
}

pub fn runSource(self: *Self, catalog: *D, request: c.DirectSource.Request, policy: D.Policy, step_limit: u16) !c.DirectSource.Observation {
    if (step_limit == 0 or step_limit > 256) return error.InvalidCatalogStepBudget;
    var transport: Transport = .{ .engine = self.engine };
    const registrar: client.AuthorizationClientWithTransport(Transport) = .{ .transport = &transport, .realm = self.engine.genesis.realm, .principal = self.principal, .key = self.key, .role = self.role };
    for (0..step_limit) |_| {
        const observed = try catalog.sourceOperation(request, .inspect, policy);
        if (observed == .not_observed) return error.SourceReservationRequired;
        if (!observed.operation.pending()) return observed;
        const plan = try catalog.sourceRegistration(request, policy);
        if (plan == null) {
            const progress = try catalog.sourceOperation(request, .execute, policy);
            if (!progress.operation.pending()) return progress;
            continue;
        }
        const next = registrar.registrationAt(plan.?.action, plan.?.authorization_revision) catch |err| {
            if (err == error.StaleAuthorizationRevision) return catalog.sourceOperation(request, .inspect, policy);
            return err;
        };
        switch (next) {
            .ready => continue,
            .submit => |signed| {
                const prepared = self.engine.prepare(signed) catch |err| {
                    if (err == error.AlreadyCommitted or err == error.StaleAuthorizationRevision) continue;
                    return err;
                };
                if (self.after_prepare) |inject| try inject.run(inject.context, self.engine);
                const checked = try catalog.sourceRegistration(request, policy) orelse continue;
                if (!std.meta.eql(checked.action, plan.?.action)) return error.CatalogIdentityConflict;
                if (checked.authorization_revision != plan.?.authorization_revision) continue;
                _ = self.engine.commit(prepared) catch |err| {
                    if (err == error.Conflict) continue;
                    return err;
                };
            },
        }
    }
    return catalog.sourceOperation(request, .inspect, policy);
}
