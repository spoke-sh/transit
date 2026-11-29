//! Shared request coordination inside one exclusive local data owner. A catalog
//! writer excludes row admission; independent Tables take shared directory access
//! and separate bounded lock stripes. These locks contain no durable identities.
const std = @import("std");
const c = @import("transit_catalog");
const backend = @import("transit_backend_local");
const Service = @import("LocalTableService.zig");
const LogWaits = @import("LocalLogWaits.zig");
const w = c.DirectTableProtocol;
pub const Protocol = w;
const Self = @This();
const Deadline = c.client.Deadline;
const stripe_count = 64;
pub const request_owners = 10;
const ResidentSlot = struct { mutex: std.Io.Mutex = .init, value: ?*Service.Resident = null };
pub const Config = struct {
    catalog: c.DirectCatalog.Configuration,
    registrar: struct { principal: u64, seed_file: []const u8, role: ?u64 = null },
    statement_scan_rows: u64 = 1_000_000,
    statement_scan_bytes: u64 = 64 * 1024 * 1024,
    client_token_quota: u64 = 1_000_000,
    transaction_limits: c.protocol.Transaction.Limits = c.DirectTransaction.default_limits,
    transaction_account_limits: c.DirectClientToken.TransactionReservations = .defaults,
    /// Optional explicit database identity; the registrar grants no DLQ rights.
    queue_transfers: ?@import("LocalQueueTransfers.zig").Config = null,
};

configuration: c.DirectCatalog.Configuration,
registrar: @FieldType(Service, "registrar"),
options: c.DirectCatalog.Options,
recovery: c.DirectCatalog.RecoveryState,
routing: c.DirectCatalog.Routing.Coverage = .{},
routing_mutex: std.Io.Mutex = .init,
recovery_mutex: std.Io.Mutex = .init,
directory: std.Io.RwLock = .init,
tables: [stripe_count]std.Io.Mutex = @splat(.init),
/// Disposable prefix per lock stripe. Name-only lookups borrow a stripe for
/// their hint too; the resolved object/partition must still match at open.
/// Collision causes full recovery, never a limit on durable Table population.
table_recovery: [stripe_count]?c.storage.TablePartition.RecoveryState = @splat(null),
stream_recovery: [stripe_count]?c.storage.StreamPartition.RecoveryState = @splat(null),
queue_recovery: [stripe_count]?c.storage.QueuePartition.RecoveryState = @splat(null),
residents: [request_owners]ResidentSlot = @splat(.{}),
control_residents: [2]ResidentSlot = @splat(.{}),
/// Retained caches and owner work have a separate aggregate bound from parsed
/// requests/responses. Data exhaustion cannot consume the control reserve.
resident_memory: @import("DirectRequestMemory.zig") = .{},
admission: ?*@import("DirectStorageMemory.zig") = null,
document_sources: c.DirectDocumentSourceService.Runtime = .{},
log_waits: ?*LogWaits = null,
queue_transfers: ?@import("LocalQueueTransfers.zig").Identity = null,

/// The embedding owner joins every request before closing retained workspaces.
pub fn deinit(self: *Self) void {
    self.document_sources.deinit();
    if (self.log_waits) |waits| waits.destroy();
    for (&self.residents) |*slot| if (slot.value) |resident| resident.destroy();
    for (&self.control_residents) |*slot| if (slot.value) |resident| resident.destroy();
    std.debug.assert(self.resident_memory.data.used.load(.acquire) == 0);
    std.debug.assert(self.resident_memory.control.used.load(.acquire) == 0);
    self.* = undefined;
}

pub fn init(self: *Self, allocator: std.mem.Allocator, io: std.Io, config: Config, engine: *backend.DataAuthority.Engine) !void {
    try config.catalog.validate();
    try config.transaction_limits.validate();
    if (config.queue_transfers) |transfers| try transfers.validate(config.transaction_limits);
    inline for (@typeInfo(c.DirectClientToken.TransactionReservations).@"struct".field_names) |name| {
        if (@field(config.transaction_account_limits, name) == 0) return error.InvalidTableConfiguration;
    }
    if (config.statement_scan_rows == 0 or config.statement_scan_bytes == 0 or config.client_token_quota == 0) return error.InvalidTableConfiguration;
    if (config.catalog.scope.realm != engine.genesis.realm or config.registrar.principal > c.protocol.max_counter) return error.InvalidTableConfiguration;
    if (config.registrar.role) |role| try c.protocol.Authorization.roleId(role);
    const key = try @import("transit_client").readKey(allocator, io, config.registrar.seed_file);
    const owner = engine.journal.backend;
    var control: backend.DataStore = .{ .backend = owner, .control = true };
    var data: backend.DataStore = .{ .backend = owner };
    const options: c.DirectCatalog.Options = .{ .client_token_quota = config.client_token_quota, .transaction_limits = config.transaction_limits, .transaction_account_limits = config.transaction_account_limits, .table = .{ .statement_scan_rows = config.statement_scan_rows, .statement_scan_bytes = config.statement_scan_bytes } };
    const catalog = try allocator.create(c.DirectCatalog);
    defer allocator.destroy(catalog);
    try catalog.initInPlace(allocator, config.catalog, control.log(), control.objects(), data.log(), data.objects(), options);
    defer catalog.deinit();
    // Validate retained configuration/history before listener readiness. This
    // does not initialize or execute an application's catalog declaration.
    try catalog.recover();
    const recovered = try catalog.recoveryState();
    const transfers: ?@import("LocalQueueTransfers.zig").Identity = if (config.queue_transfers) |value| .{ .principal = value.principal, .key = try @import("transit_client").readKey(allocator, io, value.seed_file), .role = value.role, .account = value.account, .limits = value.limits, .budget = value.budget } else null;
    self.* = .{ .configuration = config.catalog, .registrar = .{ .principal = config.registrar.principal, .key = key, .role = config.registrar.role }, .options = options, .recovery = recovered, .log_waits = try LogWaits.create(allocator, io), .queue_transfers = transfers };
}
/// Publication, policy changes and maintenance only prompt current checks.
pub fn notifyLogs(self: *Self) void {
    if (self.log_waits) |waits| waits.notify();
}
pub fn warm(self: *Self, engine: *backend.DataAuthority.Engine) !void {
    const owner = engine.journal.backend;
    if (self.residents[0].value == null) {
        self.residents[0].value = try Service.Resident.create(owner.allocator, self.ownerAdapter(false), self.resident_memory.request(owner.allocator, false), owner, self.configuration, self.options, self.recovery);
    }
    if (self.control_residents[0].value == null) {
        self.control_residents[0].value = try Service.Resident.create(owner.allocator, self.ownerAdapter(true), self.resident_memory.request(owner.allocator, true), owner, self.configuration, self.options, self.recovery);
    }
}
fn ownerAdapter(self: *Self, control: bool) ?*@import("transit_memory").Quota.Allocator {
    const owner = self.admission orelse return null;
    return if (control) &owner.control_allocator else &owner.data_allocator;
}
fn exclusive(action: w.Action) bool {
    return switch (action) {
        .branch, .transaction, .descriptor, .document_source => true,
        .record => |value| value == .stage_transaction,
        .historical_catalog => |value| value.mutation(),
        .kv_declaration => |value| value.mutation(),
        .document_declaration => |value| value.mutation(),
        .source => |value| value.mutation(),
        .client_token => |value| value == .bind,
        .client_progress => |value| value.mutation(),
        .initialize, .admit_ddl, .log_admit, .document_tree_admit, .check_set, .name_assertion, .name_preview => true,
        inline .log_operation, .document_tree_operation => |value| value.command != .inspect,
        .namespace_operation => |value| value.command != .inspect,
        .dependency_operation => |value| value.command != .inspect,
        .resource_operation => |value| value.command != .inspect,
        .admit_saved => |value| switch (value.binding.action) {
            .create, .alter, .rename, .drop => true,
            .insert, .update, .delete, .truncate => false,
        },
        .operation => |value| switch (value.binding.action) {
            .create, .alter, .rename, .drop => value.command != .inspect,
            .insert, .update, .delete, .truncate => false,
        },
        else => false,
    };
}
fn target(action: w.Action) ?u64 {
    return switch (action) {
        .historical_catalog => |value| switch (value) {
            .source => |input| input.object,
            .scan => |input| input.object,
            else => null,
        },
        inline .document_data, .stream => |value| value.target().interpretation.object.object,
        .capture_read => |value| value.reference().destination.object.object,
        .queue => |value| value.target().interpretation.object.object,
        .workload_result => |value| value.target().interpretation.object.object,
        .kv => |value| value.target().object,
        .kv_declaration => |value| value.declaration.binding.target.object,
        .document_declaration => |value| value.declaration.ddl.binding.target.object,
        .check => |value| if (value.target) |expected| expected.object.object else null,
        inline .observe, .read_current => |value| value.interpretation.object.object,
        inline .storage, .flush => |value| value.object.object,
        .read_authority => |value| value.object,
        .stage => |value| value.intent.work.binding().target.object,
        inline .admit_saved, .commit_saved => |value| value.binding.target.object,
        .preview => |value| value.binding.target.object,
        inline .preview_rows, .preview_statement, .admit_rows, .admit_statement => |value| value.binding.target.object,
        .operation => |value| value.binding.target.object,
        inline .log_preview, .log_admit, .log_operation, .document_tree_preview, .document_tree_admit, .document_tree_operation => |value| value.binding.target.object,
        inline .pin, .retain_history, .pin_status => |value| value.object.object,
        inline .scan, .column_scan, .filter_scan, .read_key, .key_range, .history, .projection_definitions, .projection_locations => |value| value.snapshot.object.object,
        inline .snapshot, .history_start, .history_source, .release => |value| value.object.object,
        .history_scan => |value| value.source.object.object,
        .client_progress => |value| if (value == .commit_table) value.commit_table.intent.table.binding.target.object else null,
        .client_token => |value| if (value == .bind) switch (value.bind.intent) {
            .table => |t_ref| t_ref.binding.target.object,
            .document => |d_ref| d_ref.binding.target.object,
            .kv => |k_ref| k_ref.binding.target.object,
            .workload => |w_ref| w_ref.binding.target().interpretation.object.object,
            .log => |l_ref| l_ref.binding.target.object,
            else => null,
        } else null,
        else => null,
    };
}
fn stripe(action: w.Action) ?usize {
    if (target(action)) |object| return @intCast(object % stripe_count);
    return switch (action) {
        // A name lookup discloses an observed definition, not a mutation. It
        // already tolerates concurrent row acceptance; this lock serializes
        // only its disposable hint. Catalog changes still require directory's
        // exclusive side, and DirectCatalog verifies identity and current rights.
        inline .lookup, .kv_lookup, .document_lookup, .log_lookup, .document_tree_lookup => |value| @intCast(std.hash.Wyhash.hash(value.namespace, value.name) % stripe_count),
        else => null,
    };
}
pub fn execute(self: *Self, io: std.Io, engine: *backend.DataAuthority.Engine, arena: *std.heap.ArenaAllocator, output_allocator: std.mem.Allocator, request: w.Request) ![]const u8 {
    return self.executeCapacity(io, engine, arena, output_allocator, request, false);
}
pub fn executeCapacity(self: *Self, io: std.Io, engine: *backend.DataAuthority.Engine, arena: *std.heap.ArenaAllocator, output_allocator: std.mem.Allocator, request: w.Request, control: bool) ![]const u8 {
    return self.executeMeasured(io, engine, arena, output_allocator, request, control, null);
}
pub fn executeMeasured(self: *Self, io: std.Io, engine: *backend.DataAuthority.Engine, arena: *std.heap.ArenaAllocator, output_allocator: std.mem.Allocator, request: w.Request, control: bool, memory_report: ?*?@import("DirectRequestMemory.zig").Report) ![]const u8 {
    return self.executeResult(.json, io, engine, arena, output_allocator, &request, control, memory_report, null);
}
pub fn executeTyped(self: *Self, io: std.Io, engine: *backend.DataAuthority.Engine, arena: *std.heap.ArenaAllocator, output_allocator: std.mem.Allocator, request: w.Request, control: bool, deadline: ?Deadline) !w.Response {
    return self.executeTypedRef(io, engine, arena, output_allocator, &request, control, deadline);
}
pub fn executeTypedRef(self: *Self, io: std.Io, engine: *backend.DataAuthority.Engine, arena: *std.heap.ArenaAllocator, output_allocator: std.mem.Allocator, request: *const w.Request, control: bool, deadline: ?Deadline) !w.Response {
    return self.executeResult(.typed, io, engine, arena, output_allocator, request, control, null, deadline);
}
fn executeResult(self: *Self, comptime format: Service.Output, io: std.Io, engine: *backend.DataAuthority.Engine, arena: *std.heap.ArenaAllocator, output_allocator: std.mem.Allocator, request: *const w.Request, control: bool, memory_report: ?*?@import("DirectRequestMemory.zig").Report, parent: ?Deadline) !Service.Result(format) {
    if (parent) |cap| try cap.check(io);
    const milliseconds: ?u32 = switch (request.action) {
        .stream => |value| if (value == .wait) value.wait.milliseconds else null,
        .queue => |value| if (value == .wait) value.wait.milliseconds else null,
        else => null,
    };
    if (milliseconds == null) {
        // Wake even when accepted work loses its reply. Read-only probes never
        // wake other probes; this is notification, not an idle polling loop.
        defer if ((request.action == .stream and request.action.stream.mutation()) or (request.action == .queue and request.action.queue.mutation()) or exclusive(request.action)) self.notifyLogs();
        // A cold catalog can require multiple bounded routing pages. Re-enter
        // only on the explicit pre-dispatch signal, with every owner lock
        // released and all temporary allocations recovered between attempts.
        if (self.executeSingle(format, io, engine, arena, output_allocator, request, control, memory_report, null, parent)) |result|
            return result
        else |err| if (err != error.ClientRoutingPageAdvanced) return err;
        var scratch: std.heap.ArenaAllocator = .init(arena.child_allocator);
        defer scratch.deinit();
        while (true) {
            try io.checkCancel();
            _ = scratch.reset(.retain_capacity);
            return self.executeSingle(format, io, engine, &scratch, output_allocator, request, control, memory_report, null, parent) catch |err| switch (err) {
                error.ClientRoutingPageAdvanced => continue,
                else => return err,
            };
        }
    }
    if (control) return error.InvalidRequest;
    const waits = self.log_waits orelse return if (request.action == .queue) error.QueueWaitUnavailable else error.StreamWaitUnavailable;
    const wait_target = switch (request.action) {
        .stream => |value| blk: {
            try value.validate(request.connection.principal, request.connection.scope);
            break :blk value.target();
        },
        .queue => |value| blk: {
            try value.validate(request.connection.principal, request.connection.scope);
            break :blk value.target();
        },
        else => unreachable,
    };
    const deadline = (std.Io.Timeout{ .duration = .{ .raw = .fromMilliseconds(milliseconds.?), .clock = .awake } }).toDeadline(io);
    // The parsed request belongs to arena. Reuse independent scratch for each
    // recheck so unrelated publications cannot accumulate request allocations.
    var scratch: std.heap.ArenaAllocator = .init(arena.child_allocator);
    defer scratch.deinit();
    var expired = false;
    while (true) {
        if (parent) |cap| try cap.check(io);
        _ = scratch.reset(.retain_capacity);
        expired = expired or deadline.toDurationFromNow(io).?.raw.nanoseconds <= 0;
        const ticket = try waits.register(wait_target);
        defer waits.release(ticket);
        var wake_after_ms: ?u64 = null;
        const result = self.executeSingle(format, io, engine, &scratch, output_allocator, request, false, memory_report, .{ .expired = expired, .registrations = try waits.count(ticket), .wake_after_ms = &wake_after_ms }, parent) catch |err| {
            if (err != error.StreamWaitPending and err != error.QueueWaitPending) {
                self.notifyLogs(); // Acceptance may precede a failed reply.
                return err;
            }
            // A scheduled visibility deadline can precede the caller deadline.
            // Both only trigger a fresh authorized, trusted-time recheck.
            const park: std.Io.Timeout = if (wake_after_ms) |hint| .{ .duration = .{
                .raw = .fromMilliseconds(@min(hint, milliseconds.?)),
                .clock = .awake,
            } } else deadline;
            const bounded = if (park.toDurationFromNow(io).?.raw.nanoseconds < deadline.toDurationFromNow(io).?.raw.nanoseconds) park else deadline;
            const capped = if (parent) |cap| cap.limit(.{ .until = bounded.toDeadline(io).deadline }).timeout() else bounded;
            switch (try waits.wait(ticket, capped)) {
                .changed, .timeout => {},
                .closed => return if (request.action == .queue) error.QueueWaitUnavailable else error.StreamWaitUnavailable,
            }
            continue;
        };
        self.notifyLogs();
        return result;
    }
}
fn residentMatches(resident: *const Service.Resident, action: *const w.Action) bool {
    if (target(action.*)) |object| return resident.hasObject(object);
    return switch (action.*) {
        inline .lookup, .kv_lookup, .document_lookup => |value| resident.hasTableName(value.namespace, value.name),
        else => false,
    };
}
fn acquireResident(io: std.Io, slots: []ResidentSlot, action: *const w.Action) !*ResidentSlot {
    for (slots) |*slot| {
        if (slot.mutex.tryLock()) {
            if (slot.value) |resident| if (residentMatches(resident, action)) return slot;
            slot.mutex.unlock(io);
        }
    }
    for (slots) |*slot| {
        if (slot.mutex.tryLock()) {
            if (slot.value != null) return slot;
            slot.mutex.unlock(io);
        }
    }
    for (slots) |*slot| {
        if (slot.mutex.tryLock()) return slot;
    }
    try slots[0].mutex.lock(io);
    return &slots[0];
}
noinline fn executeWriteAttempt(
    self: *Self,
    comptime format: Service.Output,
    service: *Service,
    arena: *std.heap.ArenaAllocator,
    output_allocator: std.mem.Allocator,
    request: *const w.Request,
    can_retry: bool,
) !Service.Result(format) {
    const saved_table_recoveries = self.table_recovery;
    const saved_stream_recoveries = self.stream_recovery;
    const saved_queue_recoveries = self.queue_recovery;
    return service.executeResultRef(format, arena, output_allocator, request) catch |err| {
        if ((err == error.AuthorizationChanged or err == error.TransactionAuthorityChanged or err == error.StaleStorageEpoch) and can_retry) {
            self.table_recovery = saved_table_recoveries;
            self.stream_recovery = saved_stream_recoveries;
            self.queue_recovery = saved_queue_recoveries;
        }
        return err;
    };
}
fn executeSingle(self: *Self, comptime format: Service.Output, io: std.Io, engine: *backend.DataAuthority.Engine, arena: *std.heap.ArenaAllocator, output_allocator: std.mem.Allocator, request: *const w.Request, control: bool, memory_report: ?*?@import("DirectRequestMemory.zig").Report, waiting: @FieldType(c.DirectStream.Environment, "waiting"), parent: ?Deadline) !Service.Result(format) {
    if (parent) |cap| try cap.check(io);
    if (control and request.transport().control == null) return error.InvalidRequest;
    const write = exclusive(request.action);
    if (write) try self.directory.lock(io) else try self.directory.lockShared(io);
    defer if (write) self.directory.unlock(io) else self.directory.unlockShared(io);
    if (parent) |cap| try cap.check(io);
    const index = if (write) null else stripe(request.action);
    const mutex = if (index) |slot| &self.tables[slot] else null;
    if (mutex) |lock| try lock.lock(io);
    defer if (mutex) |lock| lock.unlock(io);
    if (parent) |cap| try cap.check(io);
    try self.recovery_mutex.lock(io);
    var recovered = self.recovery;
    self.recovery_mutex.unlock(io);
    defer {
        self.recovery_mutex.lockUncancelable(io);
        defer self.recovery_mutex.unlock(io);
        if (recovered.root.next_lsn > self.recovery.root.next_lsn) self.recovery = recovered;
    }
    var options = self.options;
    options.routing = &self.routing;
    options.routing_gate = .{ .io = io, .mutex = &self.routing_mutex, .shared_reader = !write };
    if (write) {
        options.table_recoveries = &self.table_recovery;
        options.stream_recoveries = &self.stream_recovery;
        options.queue_recoveries = &self.queue_recovery;
    } else if (stripe(request.action)) |slot| {
        options.table_recovery = &self.table_recovery[slot];
        options.stream_recovery = &self.stream_recovery[slot];
        options.queue_recovery = &self.queue_recovery[slot];
    }
    // Storage owners contain no request pointers and can serve any free lane.
    // Their count is bounded independently of the durable Table population.
    const slots: []ResidentSlot = if (control) &self.control_residents else &self.residents;
    const resident = try acquireResident(io, slots, &request.action);
    defer resident.mutex.unlock(io);
    if (parent) |cap| try cap.check(io);
    if (resident.value) |value| value.probe.begin(false) else resident.value = Service.Resident.create(engine.journal.backend.allocator, self.ownerAdapter(control), self.resident_memory.request(engine.journal.backend.allocator, control), engine.journal.backend, self.configuration, options, recovered) catch |err| return if (err == error.TableResidentCapacity) (if (control) error.ControlCapacity else error.StorageQuota) else err;
    var discard_on_error = true;
    errdefer if (discard_on_error) {
        if (resident.value) |value| value.destroy();
        resident.value = null;
    };
    defer if (memory_report) |report| {
        if (resident.value) |value| report.* = @import("DirectRequestMemory.zig").Report.capture(&value.probe);
    };
    var scratch: std.heap.ArenaAllocator = .init(arena.child_allocator);
    defer scratch.deinit();
    for (0..16) |attempt| {
        if (attempt != 0) {
            _ = scratch.reset(.retain_capacity);
            if (resident.value) |value| {
                if (value.catalog.store.recovery_required) {
                    value.destroy();
                    resident.value = null;
                } else value.probe.begin(false);
            }
            if (resident.value == null) {
                resident.value = Service.Resident.create(engine.journal.backend.allocator, self.ownerAdapter(control), self.resident_memory.request(engine.journal.backend.allocator, control), engine.journal.backend, self.configuration, options, recovered) catch |err| return if (err == error.TableResidentCapacity) (if (control) error.ControlCapacity else error.StorageQuota) else err;
            }
        }
        var service: Service = .{ .engine = engine, .configuration = self.configuration, .registrar = self.registrar, .options = options, .recovery_state = &recovered, .resident = resident.value, .document_sources = &self.document_sources, .waiting = waiting };
        if (parent) |cap| try cap.check(io);
        const attempt_arena = if (attempt == 0) arena else &scratch;
        const can_retry = attempt + 1 < 16;
        const saved_table_recovery = if (options.table_recovery) |slot| slot.* else null;
        const saved_stream_recovery = if (options.stream_recovery) |slot| slot.* else null;
        const saved_queue_recovery = if (options.queue_recovery) |slot| slot.* else null;
        const outcome = if (options.table_recoveries != null)
            self.executeWriteAttempt(format, &service, attempt_arena, output_allocator, request, can_retry)
        else
            service.executeResultRef(format, attempt_arena, output_allocator, request);
        return outcome catch |err| {
            if ((err == error.AuthorizationChanged or err == error.TransactionAuthorityChanged or err == error.StaleStorageEpoch) and can_retry) {
                if (options.table_recovery) |slot| slot.* = saved_table_recovery;
                if (options.stream_recovery) |slot| slot.* = saved_stream_recovery;
                if (options.queue_recovery) |slot| slot.* = saved_queue_recovery;
                continue;
            }
            if (err == error.StreamWaitPending or err == error.QueueWaitPending or err == error.ClientRoutingRecovering or err == error.ClientRoutingPageAdvanced) discard_on_error = false;
            // A terminal probe can advance a bounded native replay without reaching
            // its receipt. No publication was attempted: retain that verified owner
            // so the next probe continues instead of replaying the same prefix.
            if (err == error.ClientOperationPending and (request.action == .workload_result or
                (request.action == .client_progress and request.action.client_progress == .update and !request.action.client_progress.update.pending)))
                discard_on_error = false;
            if (err == error.OutOfMemory and resident.value.?.memory.exhausted)
                return if (control) error.ControlCapacity else error.StorageQuota;
            return err;
        };
    }
    unreachable;
}

test "deadline expiry after directory admission releases the lock before owner dispatch" {
    const Fixture = struct {
        checks: usize = 0,
        fn now(raw: ?*anyopaque, clock: std.Io.Clock) std.Io.Timestamp {
            std.debug.assert(clock == .awake);
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.checks += 1;
            return .{ .nanoseconds = if (self.checks == 1) 0 else 100 };
        }
    };
    var fixture: Fixture = .{};
    var vtable = std.testing.io.vtable.*;
    vtable.now = Fixture.now;
    const io: std.Io = .{ .userdata = &fixture, .vtable = &vtable };
    var host: Self = undefined;
    host.directory = .init;
    var request: w.Request = undefined;
    request.action = .{ .column_scan = undefined };
    const deadline: Deadline = .{ .until = .{ .clock = .awake, .raw = .{ .nanoseconds = 100 } } };
    // All later owner state is deliberately absent: no dispatch or storage
    // access may occur after acquiring the lock consumes the remaining budget.
    try std.testing.expectError(error.AuthorityTimeout, host.executeSingle(.typed, io, undefined, undefined, std.testing.allocator, &request, false, null, null, deadline));
    try std.testing.expectEqual(2, fixture.checks);
    try std.testing.expect(host.directory.tryLock(io));
    host.directory.unlock(io);
}

test "projected and filtered Table reads share the retained object's host lock" {
    const snapshot: w.Snapshot = .{ .object = .{ .scope = .{ .realm = 1, .resource = 2, .catalog = 3 }, .branch = 1, .object = 97 }, .handle = undefined };
    const projected: w.Action = .{ .column_scan = .{ .snapshot = snapshot, .columns = &.{0}, .after = null, .limits = .{} } };
    const filtered: w.Action = .{ .filter_scan = .{ .snapshot = snapshot, .plan = .{ .base64 = "" }, .fingerprint = @splat(0), .after = null, .limits = .{} } };
    try std.testing.expectEqual(@as(?u64, 97), target(projected));
    try std.testing.expectEqual(@as(?u64, 97), target(filtered));
    try std.testing.expect(!exclusive(projected) and !exclusive(filtered));
}

test "log lifecycle publication serializes the shared catalog directory" {
    const binding: c.protocol.DataLifecycle.Binding = .{
        .definition = c.protocol.Growth.current_definition,
        .identity = .{ .scope = .{ .realm = 1, .resource = 2, .catalog = 3 }, .principal = 0, .operation = 1 },
        .target = .{ .scope = .{ .realm = 1, .resource = 2, .catalog = 3 }, .branch = 1, .object = 97 },
        .action = .create,
        .expected_definition = null,
        .expected_data = null,
        .intent = @splat(1),
    };
    for ([_]@FieldType(c.DirectLogProtocol.Operation, "command"){ .inspect, .execute, .cancel }) |command| {
        const action: w.Action = .{ .log_operation = .{ .binding = binding, .command = command, .steps = 1 } };
        try std.testing.expectEqual(command != .inspect, exclusive(action));
        try std.testing.expectEqual(@as(?u64, 97), target(action));
    }
    // Admission changes the same names, operations and partition allocation
    // roots as Table DDL, even before native registration and initialization.
    const admission: w.Action = .{ .log_admit = .{ .binding = binding, .kind = .stream, .namespace = 1, .name = "events", .action = .drop } };
    try std.testing.expect(exclusive(admission));
    try std.testing.expectEqual(@as(?u64, 97), target(admission));
    const queue: w.Action = .{ .queue = .{ .mutate = .{ .work = .{ .claim = .{ .target = .{ .definition = c.protocol.Growth.current_definition, .interpretation = .{ .object = binding.target, .revision = 1, .digest = @splat(1) }, .partition = 3 }, .operation = binding.identity, .maximum = 1, .lease_ms = 100, .predicate = null } }, .payload = null } } };
    try std.testing.expect(!exclusive(queue));
    try std.testing.expectEqual(target(admission), target(queue));
    try std.testing.expectEqual(stripe(admission), stripe(queue));
}
