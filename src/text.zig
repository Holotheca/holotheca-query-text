// SPDX-License-Identifier: Apache-2.0
// Holotheca query plugin: text filter.
// ABI: holotheca-spec/include/holotheca/plugin.h (v2, binary data plane).

const std = @import("std");

const HoloError = extern struct {
    code: c_int,
    message: ?[*:0]const u8,
};

const AllocFn = *const fn (?*anyopaque, usize) callconv(.c) ?*anyopaque;
const FreeFn = *const fn (?*anyopaque, ?*anyopaque) callconv(.c) void;
const ReadFileFn = *const fn (?*anyopaque, [*:0]const u8, *?[*]u8, *usize) callconv(.c) c_int;
const ReadAtFn = *const fn (?*anyopaque, [*:0]const u8, usize, usize, *?[*]u8, *usize) callconv(.c) c_int;

const HoloHostApi = extern struct {
    ctx: ?*anyopaque,
    alloc: ?AllocFn,
    free: ?FreeFn,
    read_file: ?ReadFileFn,
    read_at: ?ReadAtFn,
};

const HoloCall = extern struct {
    op_id: u32,
    flags: u32,
    args: ?[*]const u8,
    args_len: usize,
};

const HoloResult = extern struct {
    data: ?[*]u8,
    len: usize,
};

const ABI: u32 = 3;
const MAX_FIELD: u32 = 1024 * 1024;

const manifest =
    \\{"id":"query-text","kind":"operator","version":"0.1.0","abi":3,
    \\"capabilities":["text_search.v1"],
    \\"query_ops":["filter","probe","absent"]}
;

export fn holotheca_plugin_abi_version() callconv(.c) u32 {
    return ABI;
}

export fn holotheca_plugin_describe() callconv(.c) [*:0]const u8 {
    return manifest;
}

fn opId(name: []const u8) u32 {
    var hash: u32 = 2166136261;
    for (name) |byte| {
        hash ^= byte;
        hash *%= 16777619;
    }
    return hash;
}

fn fail(err: *HoloError, code: c_int, message: [*:0]const u8) c_int {
    err.* = .{ .code = code, .message = message };
    return code;
}

fn readU32(bytes: []const u8) u32 {
    return @as(u32, bytes[0]) |
        (@as(u32, bytes[1]) << 8) |
        (@as(u32, bytes[2]) << 16) |
        (@as(u32, bytes[3]) << 24);
}

fn putU32(bytes: []u8, value: u32) void {
    bytes[0] = @truncate(value);
    bytes[1] = @truncate(value >> 8);
    bytes[2] = @truncate(value >> 16);
    bytes[3] = @truncate(value >> 24);
}

fn respondCaps(
    host: *const HoloHostApi,
    result: *HoloResult,
    names: []const []const u8,
    err: *HoloError,
) c_int {
    var total: usize = 4;
    for (names) |name| {
        total += 2 + name.len;
    }
    const alloc_fn = host.alloc orelse return fail(err, 4, "host alloc unavailable");
    const raw = alloc_fn(host.ctx, total) orelse return fail(err, 4, "host alloc failed");
    const out: [*]u8 = @ptrCast(raw);
    putU32(out[0..4], @intCast(names.len));
    var position: usize = 4;
    for (names) |name| {
        out[position] = @truncate(name.len);
        out[position + 1] = @truncate(name.len >> 8);
        position += 2;
        @memcpy(out[position .. position + name.len], name);
        position += name.len;
    }
    result.* = .{ .data = out, .len = total };
    return 0;
}

export fn holotheca_plugin_call(
    host: *const HoloHostApi,
    call: *const HoloCall,
    result: *HoloResult,
    err: *HoloError,
) callconv(.c) c_int {
    result.* = .{ .data = null, .len = 0 };
    err.* = .{ .code = 0, .message = null };

    if (call.flags != 0) {
        return fail(err, 1, "reserved flags must be zero");
    }
    if (call.op_id == opId("probe")) {
        if (call.args != null and call.args_len != 0) {
            return fail(err, 1, "probe takes no args");
        }
        return respondCaps(host, result, &.{"text_search.v1"}, err);
    }
    if (call.op_id == opId("absent")) {
        if (call.args != null and call.args_len != 0) {
            return fail(err, 1, "absent takes no args");
        }
        // No declared capability is known to be unavailable here.
        return respondCaps(host, result, &.{}, err);
    }
    if (call.op_id != opId("filter")) {
        return fail(err, 3, "unsupported op");
    }
    if (call.args == null or call.args_len < 8) {
        return fail(err, 1, "filter expects needle and text");
    }
    const args = call.args.?[0..call.args_len];
    const needle_len = readU32(args[0..4]);
    if (needle_len > MAX_FIELD or 4 + needle_len + 4 > args.len) {
        return fail(err, 1, "invalid needle length");
    }
    const needle = args[4 .. 4 + needle_len];
    const text_offset = 4 + needle_len;
    const text_len = readU32(args[text_offset .. text_offset + 4]);
    if (text_len > MAX_FIELD or text_offset + 4 + text_len != args.len) {
        return fail(err, 1, "invalid text length");
    }
    const text = args[text_offset + 4 ..][0..text_len];

    var count: u32 = 0;
    if (needle.len > 0) {
        var cursor: usize = 0;
        while (std.mem.indexOfPos(u8, text, cursor, needle)) |hit| {
            count +%= 1;
            cursor = hit + needle.len;
        }
    }

    const alloc_fn = host.alloc orelse return fail(err, 4, "host alloc unavailable");
    const raw = alloc_fn(host.ctx, 4) orelse return fail(err, 4, "host alloc failed");
    const out: [*]u8 = @ptrCast(raw);
    out[0] = @truncate(count);
    out[1] = @truncate(count >> 8);
    out[2] = @truncate(count >> 16);
    out[3] = @truncate(count >> 24);
    result.* = .{ .data = out, .len = 4 };
    return 0;
}
