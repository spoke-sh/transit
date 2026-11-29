//! Provision and inspect the real worker through signed public operations only.
const std = @import("std");
const http = @import("transit_station_http");
const x = http.exchange;
const s = @import("transit_station");
const p = s.protocol;
const Admin = @import("fixture_growing_support").Admin(47);
const Caller = @import("fixture_http_caller");
const Registry = @import("fixture_http_registry");
const Saved = struct { pid: u64, resource: u64, generation: u64 = 2, caller: ?Caller.Saved = null, registry: ?Registry.Saved = null };
pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const root = try p.Ed25519.KeyPair.generateDeterministic(@splat(71));
    const worker = try p.Ed25519.KeyPair.generateDeterministic(@splat(72));
    var output_buffer: [4096]u8 = undefined;
    var output = std.Io.File.stdout().writerStreaming(init.io, &output_buffer);
    if (args.len == 2 and std.mem.eql(u8, args[1], "public")) {
        try std.json.Stringify.value(root.public_key.toBytes(), .{}, &output.interface);
        return output.interface.flush();
    }
    if (args.len != 4 and args.len != 5) return error.ExpectedAuthorityOperationState;
    var wire = s.client.Client.init(init.gpa, init.io, args[1]);
    defer wire.deinit();
    var admin: Admin = .{ .wire = &wire, .key = root };
    admin.sequence = (try admin.query(.{ .capabilities = {} })).principal_sequence;
    var saved: Saved = undefined;
    if (std.mem.eql(u8, args[2], "provision") or std.mem.eql(u8, args[2], "provision-public")) {
        const pid = try admin.submit(.{ .spawn = .{} });
        const resource = try admin.submit(.{ .create_resource = .{ .writer = pid, .owned = false } });
        saved = .{ .pid = pid, .resource = resource };
        _ = try admin.submit(.{ .grant = .{ .subject = 65536, .public_key = worker.public_key.toBytes(), .permissions = p.permission(.inspect) | p.permission(.execute) | p.permission(.publish) | p.permission(.send) | p.permission(.effect), .pid = saved.pid } });
        // Principal replacement invalidates previous resource grants by epoch.
        _ = try admin.submit(.{ .grant_resource = .{ .resource = saved.resource, .subject = 65536, .permissions = p.State.all_permissions } });
        _ = try admin.submit(.{ .grant_resource = .{ .resource = saved.resource, .subject = 0, .permissions = p.State.all_permissions } });
        _ = try admin.submit(.{ .associate = .{ .pid = pid, .name = try p.Value.init("state"), .resource = resource } });
        if (std.mem.eql(u8, args[2], "provision-public")) {
            saved.generation = 1;
        } else _ = try admin.submit(.{ .own = .{ .pid = pid, .expected_generation = 1, .worker = 65536 } });
    } else {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, args[3], init.arena.allocator(), .limited(4096));
        const parsed = try std.json.parseFromSlice(Saved, init.arena.allocator(), bytes, .{});
        saved = parsed.value;
        if (std.mem.eql(u8, args[2], "board-grant")) {
            _ = try admin.submit(.{ .grant = .{ .subject = 55, .public_key = (try p.Ed25519.KeyPair.generateDeterministic(@splat(74))).public_key.toBytes(), .permissions = p.permission(.inspect) } });
            _ = try admin.submit(.{ .grant_resource = .{ .resource = saved.resource, .subject = 55, .permissions = p.State.permission(.inspect) | p.State.permission(.read) } });
        } else if (std.mem.eql(u8, args[2], "board-revoke") or std.mem.eql(u8, args[2], "board-restore")) {
            _ = try admin.submit(.{ .grant_resource = .{ .resource = saved.resource, .subject = 55, .permissions = if (std.mem.eql(u8, args[2], "board-revoke")) p.State.permission(.inspect) else p.State.permission(.inspect) | p.State.permission(.read) } });
        } else if (std.mem.eql(u8, args[2], "position")) {
            try std.json.Stringify.value((try admin.query(.{ .capabilities = {} })).position, .{}, &output.interface);
            return output.interface.flush();
        } else if (std.mem.eql(u8, args[2], "call")) {
            if (args.len != 5) return error.MissingRequestConfiguration;
            saved.caller = try Caller.publish(init, &admin, saved.pid, saved.resource, args[4]);
            saved.generation = 3;
        } else if (std.mem.eql(u8, args[2], "name-caller")) {
            const binding = try Registry.apply(init, &admin, &saved.registry, .register, saved.caller.?.pid, 0);
            try std.testing.expectEqual(@as(u64, 1), binding.revision);
            try std.testing.expectEqual(saved.caller.?.pid, binding.destination.?);
        } else if (std.mem.eql(u8, args[2], "check-caller-name")) {
            const binding = try Registry.apply(init, &admin, &saved.registry, .lookup, 0, 0);
            try std.testing.expectEqual(@as(u64, 2), binding.revision);
            try std.testing.expectEqual(saved.caller.?.replacement.?, binding.destination.?);
        } else if (std.mem.eql(u8, args[2], "terminate-caller")) {
            _ = try admin.submit(.{ .terminate = saved.caller.?.pid });
            saved.caller.?.replacement = try admin.submit(.{ .spawn = .{} });
            if (saved.registry != null) {
                const binding = try Registry.apply(init, &admin, &saved.registry, .rebind, saved.caller.?.replacement.?, 1);
                try std.testing.expectEqual(@as(u64, 2), binding.revision);
            }
        } else if (std.mem.eql(u8, args[2], "receive")) {
            const outcome = try Caller.receive(init, &admin, saved.caller.?, saved.pid);
            try std.json.Stringify.value(.{ .outcome = outcome, .wire = try outcome.encode() }, .{}, &output.interface);
            return output.interface.flush();
        } else if (std.mem.eql(u8, args[2], "release-call")) {
            try Caller.release(init, &admin, &saved.caller.?, saved.pid, saved.resource);
        } else if (std.mem.eql(u8, args[2], "followup-call")) {
            try Caller.followup(init, &admin, &saved.caller.?, saved.pid, saved.resource, null);
        } else if (std.mem.eql(u8, args[2], "publish-followup")) {
            if (args.len != 5) return error.MissingRequestConfiguration;
            try Caller.followup(init, &admin, &saved.caller.?, saved.pid, saved.resource, args[4]);
        } else if (std.mem.eql(u8, args[2], "receive-rejection")) {
            const rejected = try Caller.receiveRejection(init, &admin, saved.caller.?, saved.pid);
            try std.json.Stringify.value(.{ .record = rejected, .diagnostic = try rejected.diagnostic() }, .{}, &output.interface);
            return output.interface.flush();
        } else if (std.mem.eql(u8, args[2], "receive-release")) {
            try std.json.Stringify.value(try Caller.receiveRelease(init, &admin, saved.caller.?, saved.pid), .{}, &output.interface);
            return output.interface.flush();
        } else if (std.mem.eql(u8, args[2], "revoke-capture") or std.mem.eql(u8, args[2], "restore-capture")) {
            _ = try admin.submit(.{ .grant_resource = .{ .resource = saved.resource, .subject = 65537, .permissions = if (std.mem.eql(u8, args[2], "revoke-capture")) 0 else p.State.permission(.inspect) | p.State.permission(.read) } });
        } else if (std.mem.eql(u8, args[2], "revoke-request") or std.mem.eql(u8, args[2], "restore-request")) {
            _ = try admin.submit(.{ .grant_resource = .{ .resource = saved.caller.?.resource, .subject = 65536, .permissions = if (std.mem.eql(u8, args[2], "revoke-request")) 0 else p.State.permission(.inspect) | p.State.permission(.read) } });
        } else if (std.mem.eql(u8, args[2], "own")) {
            _ = try admin.submit(.{ .own = .{ .pid = saved.pid, .expected_generation = saved.generation, .worker = 65536 } });
            saved.generation += 1;
        } else if (std.mem.eql(u8, args[2], "revoke")) {
            _ = try admin.submit(.{ .grant_resource = .{ .resource = saved.resource, .subject = 65536, .permissions = 0 } });
        } else if (std.mem.eql(u8, args[2], "restore")) {
            _ = try admin.submit(.{ .grant_resource = .{ .resource = saved.resource, .subject = 65536, .permissions = p.State.all_permissions } });
        } else if (std.mem.eql(u8, args[2], "diagnostics")) {
            var reader: x.Client = .{ .wire = &wire, .realm = 47, .principal = 65536, .key = worker };
            try std.json.Stringify.value(.{
                .capture_diagnostic = try reader.diagnostic(saved.resource, 1, http.protocol_format, .capture_failure),
                .effect_diagnostic = try reader.diagnostic(saved.resource, 1, http.protocol_format, .native_effect),
            }, .{}, &output.interface);
            return output.interface.flush();
        } else if (std.mem.eql(u8, args[2], "inspect") or std.mem.eql(u8, args[2], "replay") or std.mem.eql(u8, args[2], "caller-replay") or std.mem.eql(u8, args[2], "caller-retired")) {
            const is_caller = std.mem.startsWith(u8, args[2], "caller-");
            const principal: u64 = if (is_caller) 65537 else 65536;
            const permissions = if (is_caller) p.State.permission(.inspect) | p.State.permission(.read) else p.State.all_permissions;
            var reader: x.Client = .{ .wire = &wire, .realm = 47, .principal = principal, .key = if (is_caller) try p.Ed25519.KeyPair.generateDeterministic(@splat(73)) else worker };
            const descriptor = try reader.inspect(saved.resource, 1);
            if (!std.mem.eql(u8, args[2], "inspect")) {
                const reference: x.Client.Reference = .{ .resource = saved.resource, .exchange = 1, .chain = descriptor.chain };
                if (std.mem.eql(u8, args[2], "caller-retired")) {
                    try std.testing.expectError(error.ExchangeUnavailable, http.Replay.open(&reader, reference, .captured));
                    try output.interface.writeAll("true");
                    return output.interface.flush();
                }
                if (is_caller) {
                    try std.testing.expect(try reader.diagnostic(saved.resource, 1, http.protocol_format, .capture_failure) == null);
                    try std.testing.expectError(error.AccessDenied, reader.diagnostic(saved.resource, 1, http.protocol_format, .native_effect));
                }
                var replay = try http.Replay.open(&reader, reference, .captured);
                var hash = std.crypto.hash.sha2.Sha256.init(.{});
                var count: usize = 0;
                var checked_revoke = false;
                while (true) {
                    const part = (try replay.read()) orelse break;
                    if (part.kind == .response_body) {
                        hash.update(part.bytes.slice());
                        count += part.bytes.len;
                    }
                    if (part.complete) break;
                    if (!checked_revoke) {
                        _ = try admin.submit(.{ .grant_resource = .{ .resource = saved.resource, .subject = principal, .permissions = 0 } });
                        try std.testing.expectError(error.AccessDenied, replay.read());
                        _ = try admin.submit(.{ .grant_resource = .{ .resource = saved.resource, .subject = principal, .permissions = permissions } });
                        checked_revoke = true;
                        try std.testing.expectError(error.HttpReplayFailed, replay.read());
                        replay = try http.Replay.open(&reader, reference, .captured);
                        hash = .init(.{});
                        count = 0;
                    }
                }
                try std.testing.expect(checked_revoke);
                try std.testing.expect(replay.done);
                try std.testing.expectEqual(@as(u32, 1), replay.validator.omission.?.request_secrets);
                try output.interface.print("{{\"bytes\":{d},\"sha256\":\"{x}\"}}\n", .{ count, hash.finalResult() });
            } else {
                const effects = (try admin.query(.{ .effects = .{ .pid = saved.pid } })).body.effects;
                const effect = effects.entries[0] orelse return error.UnknownEffect;
                try output.interface.print("{{\"phase\":\"{s}\",\"effect\":\"{s}\",\"segments\":{d},\"collected\":{d}}}\n", .{ @tagName(descriptor.phase), @tagName(effect.phase), descriptor.segments, descriptor.collected });
            }
            return output.interface.flush();
        } else return error.UnknownOperation;
    }
    const bytes = try std.json.Stringify.valueAlloc(init.arena.allocator(), saved, .{});
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[3], .data = bytes });
    try output.interface.writeAll(bytes);
    try output.interface.writeByte('\n');
    try output.interface.flush();
}
