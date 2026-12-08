//! Network-free and secret-free transactional HTTP replay over
//! transit_exchange_storage.Reader.
const std = @import("std");
const root = @import("root.zig");
const http = root.http;
const x = root.storage;
const codec = root.codec;
const c = x.data.catalog;
const p = c.protocol;
const r = x.records;
const Store = x.Store;
const Reader = x.Reader;

pub const Policy = enum {
    captured,
    require_unredacted,
};

pub const Summary = struct {
    timing: http.Timing,
    omission: http.Omission,
    completion: http.Completion,
    response_body_bytes: u64,
    response_body_sha256: [32]u8,
};

pub const Validator = struct {
    terminal_status: u16,
    policy: Policy = .captured,
    current: ?root.Kind = null,
    buffer: [http.Request.maximum_head_bytes]u8 = undefined,
    used: usize = 0,
    template_bytes: u64 = 0,
    request_bytes: u64 = 0,
    response_bytes: u64 = 0,
    request_length: ?u64 = null,
    response_length: ?u64 = null,
    is_head: bool = false,
    heads: u8 = 0,
    status: u16 = 0,
    timing: ?http.Timing = null,
    omission: ?http.Omission = null,
    completion: ?http.Completion = null,
    body_hasher: std.crypto.hash.sha2.Sha256 = std.crypto.hash.sha2.Sha256.init(.{}),

    pub fn push(self: *Validator, kind: root.Kind, bytes: []const u8) !void {
        if (self.completion != null) return error.InvalidHttpCapture;
        if (self.current != kind) {
            if (self.current) |old| {
                try self.end(old);
                const allowed = switch (old) {
                    .request_template => kind == .request_head,
                    .request_head => kind == .request_body,
                    .request_body => kind == .response_head,
                    .response_head => kind == .response_body,
                    .response_body => kind == .response_trailers or kind == .timing,
                    .response_trailers => kind == .timing,
                    .timing => kind == .omission,
                    .omission => kind == .completion,
                    .completion => false,
                };
                if (!allowed) return error.HttpReplayGap;
            } else if (kind != .request_template) return error.HttpReplayGap;
            self.current = kind;
            self.used = 0;
        }
        switch (kind) {
            .request_template => self.template_bytes = try std.math.add(u64, self.template_bytes, bytes.len),
            .request_body => self.request_bytes = try std.math.add(u64, self.request_bytes, bytes.len),
            .response_body => {
                self.response_bytes = try std.math.add(u64, self.response_bytes, bytes.len);
                self.body_hasher.update(bytes);
            },
            .response_head => for (bytes) |byte| {
                if (self.used == self.buffer.len or self.status != 0) return error.InvalidHttpCapture;
                self.buffer[self.used] = byte;
                self.used += 1;
                if (std.mem.endsWith(u8, self.buffer[0..self.used], "\r\n\r\n")) {
                    const head = self.buffer[0..self.used];
                    if (head.len < 17 or !std.mem.startsWith(u8, head, "HTTP/1.1 ") or head[12] != ' ')
                        return error.InvalidHttpCapture;
                    const status = try std.fmt.parseInt(u16, head[9..12], 10);
                    if (status < 100 or status > 599 or status == 101 or self.heads == 5)
                        return error.InvalidHttpCapture;
                    self.heads += 1;
                    const length = try checkHeaders(head, false);
                    if (status >= 200) {
                        self.status = status;
                        self.response_length = length;
                    }
                    self.used = 0;
                }
            },
            else => {
                if (bytes.len > self.buffer.len - self.used) return error.InvalidHttpCapture;
                @memcpy(self.buffer[self.used..][0..bytes.len], bytes);
                self.used += bytes.len;
            },
        }
    }

    fn end(self: *Validator, kind: root.Kind) !void {
        const bytes = self.buffer[0..self.used];
        switch (kind) {
            .request_template => if (self.template_bytes == 0 or self.template_bytes > http.Request.maximum_head_bytes)
                return error.InvalidHttpCapture,
            .request_head => {
                const line_end = std.mem.indexOf(u8, bytes, "\r\n") orelse return error.InvalidHttpCapture;
                const line = bytes[0..line_end];
                const space = std.mem.indexOfScalar(u8, line, ' ') orelse return error.InvalidHttpCapture;
                const method = std.meta.stringToEnum(std.http.Method, line[0..space]) orelse return error.InvalidHttpCapture;
                if (!std.mem.endsWith(u8, line, " HTTP/1.1")) return error.InvalidHttpCapture;
                self.is_head = method == .HEAD;
                self.request_length = (try checkHeaders(bytes, false)) orelse return error.HttpReplayGap;
            },
            .request_body => if (self.request_length != self.request_bytes) return error.HttpReplayGap,
            .response_head => if (self.used != 0 or self.status == 0) return error.HttpReplayGap,
            .response_body => {},
            .response_trailers => {
                if (try checkHeaders(bytes, true) != null) return error.InvalidHttpCapture;
            },
            .timing => self.timing = try codec.decode(http.Timing, try p.Value.init(bytes)),
            .omission => self.omission = try codec.decode(http.Omission, try p.Value.init(bytes)),
            .completion => self.completion = try codec.decode(http.Completion, try p.Value.init(bytes)),
        }
    }

    pub fn finish(self: *Validator) !Summary {
        if (self.current != .completion) return error.HttpReplayGap;
        if (self.completion == null) try self.end(.completion);
        const comp = self.completion.?;
        if (comp.status != self.status or comp.status != self.terminal_status or
            comp.heads != self.heads or comp.request_bytes != self.request_bytes or
            comp.response_bytes != self.response_bytes)
            return error.HttpReplayGap;
        const no_body = self.is_head or comp.status == 204 or comp.status == 304;
        if ((comp.framing == .none) != no_body) return error.InvalidHttpCapture;
        if (comp.framing == .length and self.response_length != null and self.response_length.? != comp.response_bytes)
            return error.HttpReplayGap;
        const omitted = self.omission orelse return error.HttpReplayGap;
        const timed = self.timing orelse return error.HttpReplayGap;
        if (self.policy == .require_unredacted and (omitted.response_headers != 0 or omitted.request_secrets != 0))
            return error.HttpReplayGap;
        var hasher_copy = self.body_hasher;
        return .{
            .timing = timed,
            .omission = omitted,
            .completion = comp,
            .response_body_bytes = self.response_bytes,
            .response_body_sha256 = hasher_copy.finalResult(),
        };
    }
};

fn checkHeaders(bytes: []const u8, trailers: bool) !?u64 {
    if (!std.mem.endsWith(u8, bytes, "\r\n\r\n") and !(trailers and std.mem.eql(u8, bytes, "\r\n")))
        return error.InvalidHttpCapture;
    var lines = std.mem.splitSequence(u8, bytes, "\r\n");
    if (!trailers) {
        const line = lines.next().?;
        for (line) |byte| if (byte < 32 or byte > 126) return error.InvalidHttpCapture;
    }
    var length: ?u64 = null;
    var seen_length = false;
    var count: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0) break;
        count += 1;
        if (count > http.Request.maximum_headers) return error.HttpReplayOversize;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return error.InvalidHttpCapture;
        const name = line[0..colon];
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        try http.validateHeader(name, value);
        if (std.ascii.eqlIgnoreCase(name, "content-length")) {
            if (seen_length or trailers) return error.InvalidHttpCapture;
            seen_length = true;
            if (!std.mem.eql(u8, value, "{{omitted}}")) length = try std.fmt.parseInt(u64, value, 10);
        }
        if (trailers and (std.ascii.eqlIgnoreCase(name, "transfer-encoding") or std.ascii.eqlIgnoreCase(name, "trailer")))
            return error.InvalidHttpCapture;
    }
    return length;
}

fn openDirectionReader(
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    store: *Store,
    original: r.Original,
    direction: r.Direction,
    namespace: u64,
    account: [32]u8,
    base: u64,
) !Reader {
    for (0..8) |attempt| {
        const snap = (try store.snapshot(original)) orelse return error.ExchangeUnavailable;
        if (snap.head.request_seal == null or snap.head.response_seal == null) return error.IncompleteExchange;
        const saved = try Reader.prepare(store, snap, direction, namespace, account, base + attempt * 32);
        var reader = try Reader.init(allocator, client, saved);
        errdefer reader.deinit();
        try reader.stage();
        var conflicted = false;
        for (0..16) |_| {
            const opened = reader.open() catch |err| {
                if (err == error.Conflict) {
                    conflicted = true;
                    break;
                }
                return err;
            };
            if (opened) return reader;
        }
        if (!conflicted) return error.CaptureWorkBudget;
        for (0..16) |_| {
            if (try reader.close()) break;
        }
        reader.deinit();
    }
    return error.Conflict;
}

/// Replay a completed transactional HTTP exchange through public Stream/KV
/// readers without opening any network connection or touching secret files.
pub fn readExchange(
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    account: [32]u8,
    namespace: u64,
    base: u64,
    original: r.Original,
    expected_status: u16,
    policy: Policy,
) !Summary {
    if (original.protocol != root.protocol_format) return error.WrongExchangeProtocol;
    var store = Store.init(allocator, client);
    defer store.deinit();
    const state = (try store.stateSnapshot(original)) orelse return error.ExchangeUnavailable;
    if (state.state.model.retired) return error.ExchangeRetired;
    if (state.state.model.outcome == null or state.state.model.outcome.?.disposition != .observed)
        return error.IncompleteExchange;

    var validator: Validator = .{ .terminal_status = expected_status, .policy = policy };
    inline for (.{
        .{ r.Direction.request, base },
        .{ r.Direction.response, base + 256 },
    }) |dir_spec| {
        var reader = try openDirectionReader(allocator, client, &store, original, dir_spec[0], namespace, account, dir_spec[1]);
        defer reader.deinit();
        while (true) {
            const page = try reader.next(allocator);
            defer allocator.free(page.bytes);
            if (page.member) |member| {
                const kind = std.enums.fromInt(root.Kind, member.kind) orelse return error.InvalidHttpCapture;
                try validator.push(kind, page.bytes);
            }
            if (page.complete) break;
        }
        for (0..16) |_| {
            if (try reader.close()) break;
        } else return error.CaptureWorkBudget;
    }
    return validator.finish();
}
