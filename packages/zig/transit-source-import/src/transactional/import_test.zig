const std = @import("std");
const t = std.testing;
const runtime = @import("../fixture_runtime.zig");
const f = @import("../catalog_fixture.zig");
const root = @import("../transactional.zig");
const x = root.storage;
const c = root.data.catalog;
const p = c.protocol;
const d = p.DataLifecycle;
const q = p.StreamQueue;
const r = x.records;

const StoredChunk = struct {
    kind: root.http.Kind,
    bytes: []u8,
};

pub const TestOrigin = struct {
    allocator: std.mem.Allocator,
    access: *f.Access,
    original: r.Original,
    model: x.Store.Model,
    request_seal: r.Seal,
    response_seal: r.Seal,
    stream_cut: q.Cut,
    http_status: u16,
    attempt_id: u64 = 20,
    caller_hold: r.Hold,
    consumer_hold: ?r.Hold = null,
    request_chunks: std.ArrayList(StoredChunk) = .empty,
    response_chunks: std.ArrayList(StoredChunk) = .empty,
    expected: ?root.Saved = null,
    denied: bool = false,
    lose_hold: bool = false,
    lose_release: bool = false,

    pub const Cursor = struct {
        origin: *TestOrigin,
        in_response: bool = false,
        index: usize = 0,
    };

    pub fn deinit(self: *TestOrigin) void {
        for (self.request_chunks.items) |ch| self.allocator.free(ch.bytes);
        self.request_chunks.deinit(self.allocator);
        for (self.response_chunks.items) |ch| self.allocator.free(ch.bytes);
        self.response_chunks.deinit(self.allocator);
    }

    pub fn buildSealedHttp(
        allocator: std.mem.Allocator,
        access: *f.Access,
        body_len: usize,
        status: u16,
        omit_completion: bool,
    ) !TestOrigin {
        const cap_op: d.Operation = .{ .scope = f.scope, .principal = 1, .operation = 500 };
        const stream_part: q.Partition = .{
            .definition = p.Growth.current_definition,
            .interpretation = .{
                .object = .{ .scope = f.scope, .branch = 1, .object = 60 },
                .revision = 1,
                .digest = @splat(6),
            },
            .partition = 0,
        };
        const outbox_part: q.Partition = .{
            .definition = p.Growth.current_definition,
            .interpretation = .{
                .object = .{ .scope = f.scope, .branch = 1, .object = 61 },
                .revision = 1,
                .digest = @splat(7),
            },
            .partition = 0,
        };
        const inbox_part: q.Partition = .{
            .definition = p.Growth.current_definition,
            .interpretation = .{
                .object = .{ .scope = f.scope, .branch = 1, .object = 65 },
                .revision = 1,
                .digest = @splat(11),
            },
            .partition = 0,
        };
        const orig: r.Original = .{
            .capture = cap_op,
            .caller = 9,
            .input = .{
                .target = inbox_part,
                .operation = .{ .scope = f.scope, .principal = 1, .operation = 499 },
                .ordinal = 0,
            },
            .protocol = root.http.protocol_format,
            .metadata = .{
                .object = .{ .scope = f.scope, .branch = 1, .object = 62 },
                .revision = 1,
                .digest = @splat(8),
            },
            .stream = stream_part,
            .outbox = outbox_part,
            .destination = .{
                .object = .{ .scope = f.scope, .branch = 1, .object = 63 },
                .revision = 1,
                .digest = @splat(9),
            },
            .policy = .{
                .object = .{ .scope = f.scope, .branch = 1, .object = 64 },
                .revision = 1,
                .digest = @splat(10),
            },
            .deadline_ms = 100000,
            .parent = null,
            .limits = .{
                .chunk_bytes = 8192,
                .bytes = 8 * 1024 * 1024,
                .chunks = 65536,
                .followups = 1,
            },
        };

        var self: TestOrigin = .{
            .allocator = allocator,
            .access = access,
            .original = orig,
            .model = try x.Store.Model.init(orig),
            .request_seal = undefined,
            .response_seal = undefined,
            .stream_cut = undefined,
            .http_status = status,
            .caller_hold = undefined,
        };
        errdefer self.deinit();

        var req_cov = try r.Coverage.initial(orig, .request);
        var log_off: u64 = 0;
        const req_parts = [_]struct { kind: root.http.Kind, bytes: []const u8 }{
            .{ .kind = .request_template, .bytes = "{}" },
            .{ .kind = .request_head, .bytes = "GET /feed HTTP/1.1\r\nContent-Length: 0\r\n\r\n" },
            .{ .kind = .request_body, .bytes = "" },
        };
        var req_ord: u64 = 0;
        var req_off: u64 = 0;
        for (req_parts) |part| {
            const cut_val: q.Cut = .{
                .target = stream_part,
                .retained_from = 0,
                .next = log_off + 1,
                .accepted = .{ .partition = 1, .next_lsn = log_off + 1 },
            };
            const ch: r.Chunk = .{
                .capture = orig.capture,
                .direction = .request,
                .ordinal = req_ord,
                .kind = @backingInt(part.kind),
                .offset = req_off,
                .length = @intCast(part.bytes.len),
                .digest = r.digest(part.bytes),
                .record = .{ .target = stream_part, .operation = .{ .scope = f.scope, .principal = 1, .operation = 1000 + req_ord }, .ordinal = 0 },
                .log_offset = log_off,
                .cut = cut_val,
            };
            req_cov = try req_cov.append(orig, .request, ch, part.bytes);
            self.model = try self.model.apply(.{
                .expected_revision = self.model.revision,
                .event = .{ .chunk = ch },
            }, part.bytes);
            try self.request_chunks.append(allocator, .{
                .kind = part.kind,
                .bytes = try allocator.dupe(u8, part.bytes),
            });
            req_ord += 1;
            req_off += part.bytes.len;
            log_off += 1;
        }

        // Acquire independent .caller hold BEFORE sealing request (Model requires caller_holds > 0)!
        const caller_token: d.Operation = .{ .scope = f.scope, .principal = 1, .operation = 700 };
        const req_cut: q.Cut = .{
            .target = stream_part,
            .retained_from = 0,
            .next = log_off,
            .accepted = .{ .partition = 1, .next_lsn = log_off },
        };
        const ch_pending: r.Hold = .{
            .capture = orig.capture,
            .token = caller_token,
            .holder = orig.caller,
            .purpose = .caller,
            .cut = req_cut,
            .acquire = caller_token,
            .release = null,
            .phase = .pending,
            .acquired = null,
            .released = null,
        };
        self.model = try self.model.apply(.{
            .expected_revision = self.model.revision,
            .event = .{ .hold = .{ .before = null, .after = ch_pending } },
        }, "");
        var ch_held = ch_pending;
        ch_held.phase = .held;
        ch_held.acquired = .{ .bytes = 2, .sha256 = r.digest("ch") };
        self.model = try self.model.apply(.{
            .expected_revision = self.model.revision,
            .event = .{ .hold = .{ .before = ch_pending, .after = ch_held } },
        }, "");
        self.caller_hold = ch_held;

        self.request_seal = .{
            .capture = orig.capture,
            .direction = .request,
            .coverage = req_cov,
            .witness = .{ .bytes = 2, .sha256 = r.digest("rq") },
        };
        self.model = try self.model.apply(.{
            .expected_revision = self.model.revision,
            .event = .{ .seal = self.request_seal },
        }, "");

        const src: p.EffectAdmission.Source = .{
            .record = .{ .target = outbox_part, .operation = .{ .scope = f.scope, .principal = 1, .operation = 702 }, .ordinal = 0 },
            .offset = 0,
            .execution = .{
                .realm = f.scope.realm,
                .pid = orig.caller,
                .principal = 1,
                .generation = 1,
                .code = 1,
                .workload = null,
                .transaction = .{ .scope = f.scope, .principal = 1, .operation = 701 },
            },
            .row_sha256 = @splat(3),
        };
        const pend: r.Pending = .{
            .capture = orig.capture,
            .request = self.request_seal,
            .source = src,
            .commitment = try src.commitment(),
            .saved = .{ .bytes = 2, .sha256 = r.digest("sv") },
        };
        self.model = try self.model.apply(.{ .expected_revision = self.model.revision, .event = .{ .pending = pend } }, "");
        self.model = try self.model.apply(.{ .expected_revision = self.model.revision, .event = .{ .admitted = .{
            .pending = try pend.hash(),
            .effect = 19,
            .receipt = .{ .bytes = 2, .sha256 = r.digest("ad") },
        } } }, "");
        self.model = try self.model.apply(.{ .expected_revision = self.model.revision, .event = .acknowledge }, "");
        const att: r.Attempt = .{
            .effect = 19,
            .attempt = 20,
            .executor = 7,
            .generation = 1,
            .receipt = .{ .bytes = 2, .sha256 = r.digest("at") },
        };
        self.model = try self.model.apply(.{ .expected_revision = self.model.revision, .event = .{ .attempt = att } }, "");

        var resp_cov = try r.Coverage.initial(orig, .response);
        var resp_ord: u64 = 0;
        var resp_off: u64 = 0;
        const appendResp = struct {
            fn add(
                o: *TestOrigin,
                cov: *r.Coverage,
                ord: *u64,
                off: *u64,
                loff: *u64,
                sp: q.Partition,
                k: root.http.Kind,
                b: []const u8,
            ) !void {
                const cut_v: q.Cut = .{
                    .target = sp,
                    .retained_from = 0,
                    .next = loff.* + 1,
                    .accepted = .{ .partition = 1, .next_lsn = loff.* + 1 },
                };
                const ch: r.Chunk = .{
                    .capture = o.original.capture,
                    .direction = .response,
                    .ordinal = ord.*,
                    .kind = @backingInt(k),
                    .offset = off.*,
                    .length = @intCast(b.len),
                    .digest = r.digest(b),
                    .record = .{ .target = sp, .operation = .{ .scope = f.scope, .principal = 7, .operation = 2000 + ord.* }, .ordinal = 0 },
                    .log_offset = loff.*,
                    .cut = cut_v,
                };
                cov.* = try cov.append(o.original, .response, ch, b);
                o.model = try o.model.apply(.{
                    .expected_revision = o.model.revision,
                    .event = .{ .chunk = ch },
                }, b);
                try o.response_chunks.append(o.allocator, .{
                    .kind = k,
                    .bytes = try o.allocator.dupe(u8, b),
                });
                ord.* += 1;
                off.* += b.len;
                loff.* += 1;
            }
        }.add;

        var head_buf: [128]u8 = undefined;
        const head_text = if (status == 204)
            "HTTP/1.1 204 No Content\r\n\r\n"
        else
            try std.fmt.bufPrint(&head_buf, "HTTP/1.1 {d} Response\r\nContent-Length: {d}\r\n\r\n", .{ status, body_len });
        try appendResp(&self, &resp_cov, &resp_ord, &resp_off, &log_off, stream_part, .response_head, head_text);

        var chunk_buf: [8192]u8 = undefined;
        var written: usize = 0;
        while (written < body_len or resp_ord == 1) {
            const count = @min(chunk_buf.len, body_len - written);
            for (chunk_buf[0..count], 0..) |*byte, idx| {
                byte.* = @truncate((written + idx) *% 73 +% 19);
            }
            try appendResp(&self, &resp_cov, &resp_ord, &resp_off, &log_off, stream_part, .response_body, chunk_buf[0..count]);
            written += count;
            if (written >= body_len) break;
        }

        const timing_val = try root.http.codec.encode(root.http.http.Timing{ .started_ms = 100, .elapsed_ns = 100 });
        try appendResp(&self, &resp_cov, &resp_ord, &resp_off, &log_off, stream_part, .timing, timing_val.slice());
        const om_val = try root.http.codec.encode(root.http.http.Omission{ .request_secrets = 0, .response_headers = 0 });
        try appendResp(&self, &resp_cov, &resp_ord, &resp_off, &log_off, stream_part, .omission, om_val.slice());
        if (!omit_completion) {
            const comp_val = try root.http.codec.encode(root.http.http.Completion{
                .status = status,
                .heads = 1,
                .request_bytes = 0,
                .response_bytes = body_len,
                .framing = if (status == 204) .none else .length,
            });
            try appendResp(&self, &resp_cov, &resp_ord, &resp_off, &log_off, stream_part, .completion, comp_val.slice());
        }

        self.response_seal = .{
            .capture = orig.capture,
            .direction = .response,
            .coverage = resp_cov,
            .witness = .{ .bytes = 2, .sha256 = r.digest("rs") },
        };
        self.model = try self.model.apply(.{
            .expected_revision = self.model.revision,
            .event = .{ .seal = self.response_seal },
        }, "");
        self.model = try self.model.apply(.{
            .expected_revision = self.model.revision,
            .event = .{ .outcome = .{
                .effect = 19,
                .attempt = att,
                .disposition = .observed,
                .receipt = .{ .bytes = 2, .sha256 = r.digest("ou") },
                .seal = self.response_seal,
            } },
        }, "");
        self.model = try self.model.apply(.{
            .expected_revision = self.model.revision,
            .event = .complete,
        }, "");
        self.stream_cut = .{
            .target = stream_part,
            .retained_from = 0,
            .next = log_off,
            .accepted = .{ .partition = 1, .next_lsn = log_off },
        };
        return self;
    }

    pub fn authorize(self: *TestOrigin, saved: root.Saved) !void {
        if (self.denied) return error.CatalogDenied;
        const expected = self.expected orelse return error.SourceOriginalUnverified;
        if (!std.meta.eql(saved.origin, expected.origin) or
            !std.meta.eql(saved.poll, expected.poll) or
            !std.meta.eql(saved.attempt, expected.attempt))
            return error.SourceOriginalUnverified;
        if (self.model.retired) return error.ExchangeRetired;
        if (self.model.outcome == null or self.model.outcome.?.disposition != .observed)
            return error.SourceOriginalUnverified;
        if (self.attempt_id != saved.attempt.operation) return error.SourceOriginalUnverified;
    }

    const Guard = struct {
        origin: *TestOrigin,
        saved: root.Saved,
        base: c.storage.PublicationGuard,
    };

    pub fn guard(
        self: *TestOrigin,
        allocator: std.mem.Allocator,
        required: p.Authorization.Guard,
        saved: root.Saved,
    ) !c.storage.PublicationGuard {
        const ctx = try allocator.create(Guard);
        ctx.* = .{
            .origin = self,
            .saved = saved,
            .base = try f.Access.make(self.access, allocator, required, null),
        };
        return .{ .context = ctx, .acquire = acquireGuard, .release = unlockGuard };
    }

    fn acquireGuard(raw: *anyopaque) !c.storage.PublicationGuard.Fence {
        const ctx: *Guard = @ptrCast(@alignCast(raw));
        try ctx.origin.authorize(ctx.saved);
        return ctx.base.acquire(ctx.base.context);
    }

    fn unlockGuard(raw: *anyopaque) void {
        const ctx: *Guard = @ptrCast(@alignCast(raw));
        ctx.base.release(ctx.base.context);
    }

    pub fn retain(self: *TestOrigin, saved: root.Saved) !void {
        try self.authorize(saved);
        if (self.consumer_hold == null) {
            const h_pend: r.Hold = .{
                .capture = self.original.capture,
                .token = saved.origin.token,
                .holder = saved.origin.holder,
                .purpose = .consumer,
                .cut = saved.origin.cut,
                .acquire = saved.origin.token,
                .release = null,
                .phase = .pending,
                .acquired = null,
                .released = null,
            };
            self.model = try self.model.apply(.{
                .expected_revision = self.model.revision,
                .event = .{ .hold = .{ .before = null, .after = h_pend } },
            }, "");
            var h_held = h_pend;
            h_held.phase = .held;
            h_held.acquired = .{ .bytes = 2, .sha256 = r.digest("co") };
            self.model = try self.model.apply(.{
                .expected_revision = self.model.revision,
                .event = .{ .hold = .{ .before = h_pend, .after = h_held } },
            }, "");
            self.consumer_hold = h_held;
        }
        if (self.lose_hold) {
            self.lose_hold = false;
            return error.LostAcknowledgement;
        }
    }

    pub fn release(self: *TestOrigin, saved: root.Saved) !void {
        if (self.denied) return error.CatalogDenied;
        try t.expectEqualDeep(self.expected.?.origin, saved.origin);
        if (self.consumer_hold) |existing| {
            if (existing.phase != .released) {
                var cur = existing;
                const rel_op: d.Operation = .{
                    .scope = saved.origin.token.scope,
                    .principal = saved.origin.token.principal,
                    .operation = saved.origin.token.operation + 1,
                };
                if (cur.phase == .held) {
                    var h_rel = cur;
                    h_rel.phase = .releasing;
                    h_rel.release = rel_op;
                    self.model = try self.model.apply(.{
                        .expected_revision = self.model.revision,
                        .event = .{ .hold = .{ .before = cur, .after = h_rel } },
                    }, "");
                    cur = h_rel;
                }
                var h_done = cur;
                h_done.phase = .released;
                h_done.released = .{ .bytes = 2, .sha256 = r.digest("cr") };
                self.model = try self.model.apply(.{
                    .expected_revision = self.model.revision,
                    .event = .{ .hold = .{ .before = cur, .after = h_done } },
                }, "");
                self.consumer_hold = h_done;
            }
        }
        if (self.lose_release) {
            self.lose_release = false;
            return error.LostAcknowledgement;
        }
    }

    pub fn openPass(self: *TestOrigin, saved: root.Saved, _: u64) !Cursor {
        try self.authorize(saved);
        return .{ .origin = self };
    }

    pub fn readPart(self: *TestOrigin, cursor: *Cursor, buffer: []u8) !?root.Origin.Part {
        if (self.denied) return error.CatalogDenied;
        while (true) {
            const list = if (!cursor.in_response) self.request_chunks.items else self.response_chunks.items;
            if (cursor.index < list.len) {
                const item = list[cursor.index];
                cursor.index += 1;
                @memcpy(buffer[0..item.bytes.len], item.bytes);
                return .{ .kind = item.kind, .bytes = buffer[0..item.bytes.len] };
            }
            if (!cursor.in_response) {
                cursor.in_response = true;
                cursor.index = 0;
                continue;
            }
            return null;
        }
    }

    pub fn closePass(_: *TestOrigin, _: *Cursor) void {}
};

pub fn savedInput(source: p.Source.Definition, origin: *const TestOrigin) root.Saved {
    const key: c.DirectClientToken.Key = .{
        .definition = p.Growth.current_definition,
        .connection = .{ .scope = f.scope, .branch = 1, .audience = 3, .principal = 1, .role = null },
        .account = @splat(97),
        .token = @splat(11),
    };
    var candidate = key;
    candidate.token = @splat(12);
    var publication = key;
    publication.token = @splat(13);
    const operation: d.Operation = .{ .scope = f.scope, .principal = 1, .operation = 90000 };
    var poll = operation;
    poll.operation += 1;
    var begin = operation;
    begin.operation += 2;
    var append = operation;
    append.operation += 3;
    var settlement = operation;
    settlement.operation += 4;
    return .{
        .definition = p.Growth.current_definition,
        .key = key,
        .namespace = 1,
        .operation = operation,
        .source = source,
        .poll = .{
            .definition = p.Growth.current_definition,
            .source = source.interpretation,
            .operation = poll,
            .capture_id = @splat(1),
            .sequence = 1,
            .control_epoch = 1,
            .due_ms = 100,
            .state = .captured,
        },
        .attempt = .{ .scope = f.scope, .principal = 7, .operation = 20 },
        .verifier = source.interpretation,
        .observed_at_ms = 100,
        .origin = .{
            .original = origin.original,
            .request_seal = origin.request_seal,
            .response_seal = origin.response_seal,
            .http_status = origin.http_status,
            .token = .{ .scope = f.scope, .principal = 1, .operation = 800 },
            .holder = 700,
            .from = 0,
            .cut = origin.stream_cut,
            .hold_base = 81000,
            .read_base = 82000,
        },
        .candidate = .{
            .key = candidate,
            .budget = .{ .bytes = 32 * 1024 * 1024 },
            .limits = .{ .work_bytes = 128 * 1024 * 1024, .work_pages = 100000 },
        },
        .publication = .{
            .key = publication,
            .begin = begin,
            .append = append,
            .settlement = settlement,
            .limits = .{
                .resident_bytes = 8 * 1024 * 1024,
                .workspace_bytes = 16 * 1024 * 1024,
                .participants = 1,
                .statements = 1,
                .savepoints = 1,
            },
            .budget = .{ .bytes = 16 * 1024 * 1024 },
        },
        .budget = .{ .bytes = 256 * 1024 },
        .work = .{ .bytes = 128 * 1024 * 1024, .parts = 1000000 },
    };
}

const DestinationReader = struct {
    catalog: *c.DirectCatalog,
    access: *f.Access,
    connection: c.DirectTableProtocol.Connection,
    cached: ?c.DirectStream.Cached = null,
    lose_open: bool = true,
    lose_release: bool = true,

    fn call(raw: *anyopaque, output: *std.heap.ArenaAllocator, request: c.DirectSourceRead.Request) !root.data.Catalog.CaptureOutcome {
        const self: *DestinationReader = @ptrCast(@alignCast(raw));
        const result = try c.DirectSourceRead.apply(
            output.allocator(),
            output.allocator(),
            self.catalog,
            &self.cached,
            .{ .resident_pages = 1 },
            .{ .authority = try c.storage.LogRead.Authority.init(@splat(9)), .clock = null },
            self.connection,
            request,
            self.access.policy(),
        );
        if ((request == .open and self.lose_open) or (request == .close and self.lose_release)) {
            if (request == .open) self.lose_open = false else self.lose_release = false;
            return error.LostAcknowledgement;
        }
        return .{ .value = .{ .result = result }, .attempt = .{} };
    }
};

pub fn readPublished(catalog: *c.DirectCatalog, access: *f.Access, input: root.Saved, state: root.Journal.State) !void {
    const previous = access.principal;
    defer access.principal = previous;
    access.principal = 2;
    var connection = input.key.connection;
    connection.principal = 2;
    var transport: DestinationReader = .{ .catalog = catalog, .access = access, .connection = connection };
    defer if (transport.cached) |*cached| cached.deinit();
    var reader: root.data.CaptureReader = undefined;
    try reader.init(runtime.allocator(), .{
        .definition = p.Growth.current_definition,
        .connection = connection,
        .open = .{
            .reference = (try input.plan(state.manifest.?)).reference,
            .operation = .{ .scope = f.scope, .principal = 2, .operation = 100000 },
        },
        .release = .{ .scope = f.scope, .principal = 2, .operation = 100001 },
    }, .{ .context = &transport, .connection = connection, .call = DestinationReader.call });
    defer reader.deinit();
    try t.expectError(error.LostAcknowledgement, reader.open());
    try t.expect((try reader.observe()) != null);
    _ = try reader.open();
    var offset: u64 = 0;
    while (true) {
        const page = try reader.next(runtime.allocator());
        defer runtime.allocator().free(page.bytes);
        try t.expectEqual(offset, page.offset);
        for (page.bytes, 0..) |byte, i| {
            try t.expectEqual(@as(u8, @truncate((offset + i) *% 73 +% 19)), byte);
        }
        offset += page.bytes.len;
        if (page.complete) break;
    }
    try t.expectEqual(state.evidence.?.body.bytes, offset);
    try t.expectError(error.LostAcknowledgement, reader.close());
    try reader.close();
    try t.expect(reader.memory.peak <= root.data.CaptureReader.scratch_bytes);
}

test "transactional sealed HTTP handoff copies complete responses with restart and independent consumer hold recovery" {
    for ([_]struct { bytes: usize, status: u16 }{
        .{ .bytes = 0, .status = 204 },
        .{ .bytes = 65537, .status = 200 },
        .{ .bytes = 1, .status = 404 },
        .{ .bytes = 65535, .status = 200 },
        .{ .bytes = 65536, .status = 503 },
        .{ .bytes = 4 * 1024 * 1024, .status = 200 },
    }) |case| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        var wal = try c.storage.LocalWal.LocalWal.openDiskWithOptions(runtime.allocator(), runtime.io(), tmp.dir, "wal", .{});
        defer wal.deinit();
        var objects = try c.storage.LocalSegmentStore.LocalSegmentStore.openDiskAt(runtime.allocator(), runtime.io(), tmp.dir, "objects");
        defer objects.deinit();
        var catalog = try f.owner(&wal, &objects);
        defer catalog.deinit();
        var access: f.Access = .{ .exclusive = true };
        try catalog.initialize(access.policy());
        const source = try f.captureSetup(&catalog, &access);
        var origin = try TestOrigin.buildSealedHttp(runtime.allocator(), &access, case.bytes, case.status, false);
        defer origin.deinit();
        const input = savedInput(source, &origin);
        origin.expected = input;
        origin.lose_hold = true;
        origin.lose_release = true;

        var admission: c.DirectSourceCapture.Admission = .{};
        var importer: root.Importer(TestOrigin) = undefined;
        try importer.init(runtime.allocator(), input, &origin, .{ .catalog = &catalog, .policy = access.policy() }, &admission);
        defer importer.deinit();

        var previous = root.Journal.State.initial;
        var faults: usize = 0;
        var injected: u16 = 0;
        for (0..2048) |_| {
            const bit = @as(u16, 1) << @intCast(@backingInt(previous.phase));
            if (injected & bit == 0) {
                injected |= bit;
                catalog.store.lose_reply = true;
            }
            const state = importer.step() catch |err| {
                catalog.store.lose_reply = false;
                if (err != error.LostAcknowledgement) return err;
                faults += 1;
                continue;
            };
            catalog.store.lose_reply = false;
            if (state.phase == .released) {
                try t.expectEqual(@as(u64, case.bytes), state.evidence.?.body.bytes);
                try t.expectEqual(case.status, state.evidence.?.http_status);
                try t.expectEqual(@as(u64, 0), state.outcome.?.append.?.first);
                try t.expectEqual(@as(u64, 1), state.outcome.?.append.?.next);
                break;
            }
            if (state.phase != previous.phase) {
                if (state.phase == .held) {
                    try t.expectError(error.ExchangeDependency, origin.model.apply(.{
                        .expected_revision = origin.model.revision,
                        .event = .retire,
                    }, ""));
                }
                previous = state;
                importer.deinit();
                catalog.deinit();
                catalog = try f.owner(&wal, &objects);
                try importer.init(runtime.allocator(), input, &origin, .{ .catalog = &catalog, .policy = access.policy() }, &admission);
            }
        } else return error.TestUnexpectedResult;

        try t.expect(faults >= 2);
        try t.expect(importer.memory.peak <= @TypeOf(importer).scratch_bytes);

        try t.expectEqual(.released, origin.consumer_hold.?.phase);
        try t.expectEqual(.held, origin.caller_hold.phase);
        try t.expectEqual(@as(u64, 1), origin.model.holds);
        try t.expectError(error.ExchangeDependency, origin.model.apply(.{
            .expected_revision = origin.model.revision,
            .event = .retire,
        }, ""));

        origin.denied = true;
        try readPublished(&catalog, &access, input, (try importer.inspect()).?.state);
        origin.denied = false;

        var arena: std.heap.ArenaAllocator = .init(runtime.allocator());
        defer arena.deinit();
        var selection: c.DirectClientToken.Selection = .{ .scope = input.key.scope(), .after = null, .pending = false };
        var found = false;
        while (true) {
            _ = arena.reset(.retain_capacity);
            const page = try importer.journal.list(arena.allocator(), selection);
            for (page.entries) |slot| if (slot) |entry| {
                if (std.meta.eql(entry.receipt.binding.key, input.key)) found = true;
            };
            selection.after = page.next orelse break;
        }
        try t.expect(found);
    }
}

test "transactional HTTP handoff incomplete replay, exhausted recovery, revocation, admission saturation and body ceiling" {
    for ([_]bool{ false, true }) |incomplete| {
        var wal = c.storage.LocalWal.LocalWal.initMemory(runtime.allocator());
        defer wal.deinit();
        var objects = c.storage.LocalSegmentStore.LocalSegmentStore.initMemory(runtime.allocator());
        defer objects.deinit();
        var catalog = try f.owner(&wal, &objects);
        defer catalog.deinit();
        var access: f.Access = .{ .exclusive = true };
        try catalog.initialize(access.policy());
        const source = try f.captureSetup(&catalog, &access);
        var origin = try TestOrigin.buildSealedHttp(runtime.allocator(), &access, 65537, 200, incomplete);
        defer origin.deinit();
        var input = savedInput(source, &origin);
        input.work.bytes = 2 * try input.totalBytes();
        input.work.parts = 2 * try input.passParts();
        origin.expected = input;

        var admission: c.DirectSourceCapture.Admission = .{};
        var importer: root.Importer(TestOrigin) = undefined;
        try importer.init(runtime.allocator(), input, &origin, .{ .catalog = &catalog, .policy = access.policy() }, &admission);
        var importer_live = true;
        defer if (importer_live) importer.deinit();
        _ = try importer.step();
        if (incomplete) {
            try t.expectError(error.HttpReplayGap, importer.step());
        } else {
            importer.deinit();
            importer_live = false;
            var big_origin = try TestOrigin.buildSealedHttp(runtime.allocator(), &access, 3 * 1024 * 1024, 200, false);
            defer big_origin.deinit();
            var big_input = savedInput(source, &big_origin);
            big_input.key.token = @splat(21);
            big_input.candidate.key.token = @splat(22);
            big_input.publication.key.token = @splat(23);
            big_input.operation.operation = 91000;
            big_input.poll.operation.operation = 91001;
            big_input.publication.begin.operation = 91002;
            big_input.publication.append.operation = 91003;
            big_input.publication.settlement.operation = 91004;
            big_input.work.bytes = 2 * try big_input.totalBytes();
            big_input.work.parts = 2 * try big_input.passParts();
            big_origin.expected = big_input;

            var big_imp: root.Importer(TestOrigin) = undefined;
            try big_imp.init(runtime.allocator(), big_input, &big_origin, .{ .catalog = &catalog, .policy = access.policy() }, &admission);
            defer big_imp.deinit();
            _ = try big_imp.step();
            for (0..2) |_| {
                _ = try big_imp.step();
                big_imp.deinit();
                try big_imp.init(runtime.allocator(), big_input, &big_origin, .{ .catalog = &catalog, .policy = access.policy() }, &admission);
            }
            try t.expectError(error.SourceHandoffWorkLimit, big_imp.step());
            try t.expectEqual(null, try catalog.store.clientToken(big_input.candidate.key));
            _ = try big_imp.cancel();
            try t.expectEqual(.settled, (try big_imp.step()).phase);
            try t.expectEqual(.released, (try big_imp.step()).phase);
            continue;
        }
        try t.expectEqual(.held, (try importer.inspect()).?.state.phase);
        try t.expectEqual(null, try catalog.store.clientToken(input.candidate.key));
        _ = try importer.cancel();
        admission.limit = 0;
        try t.expectEqual(.settled, (try importer.step()).phase);
        try t.expectEqual(.released, (try importer.step()).phase);
        try t.expectEqual(.released, origin.consumer_hold.?.phase);
    }

    {
        var wal = c.storage.LocalWal.LocalWal.initMemory(runtime.allocator());
        defer wal.deinit();
        var objects = c.storage.LocalSegmentStore.LocalSegmentStore.initMemory(runtime.allocator());
        defer objects.deinit();
        var catalog = try f.owner(&wal, &objects);
        defer catalog.deinit();
        var access: f.Access = .{ .exclusive = true };
        try catalog.initialize(access.policy());
        const source = try f.captureSetup(&catalog, &access);

        // 4-importer Admission saturation
        var sat_origin = try TestOrigin.buildSealedHttp(runtime.allocator(), &access, 65537, 200, false);
        defer sat_origin.deinit();
        const sat_input = savedInput(source, &sat_origin);
        sat_origin.expected = sat_input;
        var admission: c.DirectSourceCapture.Admission = .{};
        const Imp = root.Importer(TestOrigin);
        var active: [4]Imp = undefined;
        var count: usize = 0;
        defer for (active[0..count]) |*imp| imp.deinit();
        for (&active) |*imp| {
            try imp.init(runtime.allocator(), sat_input, &sat_origin, .{ .catalog = &catalog, .policy = access.policy() }, &admission);
            count += 1;
        }
        var rejected: Imp = undefined;
        try t.expectError(error.SourceCaptureResidentLimit, rejected.init(runtime.allocator(), sat_input, &sat_origin, .{ .catalog = &catalog, .policy = access.policy() }, &admission));
        for (0..128) |_| {
            if ((try active[0].step()).phase == .released) break;
        } else return error.TestUnexpectedResult;
        for (active[0..count]) |*imp| imp.deinit();
        count = 0;

        // 4 MiB + 1 body limit rejection before candidate admission
        var over_origin = try TestOrigin.buildSealedHttp(runtime.allocator(), &access, 4 * 1024 * 1024 + 1, 200, false);
        defer over_origin.deinit();
        var over_input = savedInput(source, &over_origin);
        over_input.key.token = @splat(41);
        over_input.candidate.key.token = @splat(42);
        over_input.publication.key.token = @splat(43);
        over_input.operation.operation = 95000;
        over_input.poll.operation.operation = 95001;
        over_input.publication.begin.operation = 95002;
        over_input.publication.append.operation = 95003;
        over_input.publication.settlement.operation = 95004;
        over_origin.expected = over_input;
        var over_imp: Imp = undefined;
        try over_imp.init(runtime.allocator(), over_input, &over_origin, .{ .catalog = &catalog, .policy = access.policy() }, &admission);
        defer over_imp.deinit();
        for (0..32) |_| {
            _ = over_imp.step() catch |err| {
                try t.expectEqual(error.SourceCaptureWorkLimit, err);
                break;
            };
        } else return error.TestUnexpectedResult;
        try t.expectEqual(null, try catalog.store.clientToken(over_input.candidate.key));
        _ = try over_imp.cancel();
        try t.expectEqual(.settled, (try over_imp.step()).phase);
        try t.expectEqual(.released, (try over_imp.step()).phase);
    }
}

test "persisted transactional SOURCE import records reject missing or foreign compatibility definitions" {
    const encoded = try p.Json.valueAlloc(t.allocator, root.Journal.State.initial);
    defer t.allocator.free(encoded);
    const comma = std.mem.indexOfScalar(u8, encoded, ',').?;
    const missing = try std.mem.concat(t.allocator, u8, &.{ "{", encoded[comma + 1 ..] });
    defer t.allocator.free(missing);
    try t.expectError(error.MissingField, p.Json.parseFromSliceOwned(root.Journal.State, t.allocator, missing));

    const foreign = try std.mem.replaceOwned(u8, t.allocator, encoded, @tagName(p.Growth.current_definition), "foreign");
    defer t.allocator.free(foreign);
    try t.expectError(error.InvalidJsonShape, p.Json.parseFromSliceOwned(root.Journal.State, t.allocator, foreign));
}
