// SPDX-License-Identifier: Apache-2.0
// Holotheca query plugin: text filter.
// ABI: holotheca-spec/include/holotheca/plugin.h (v1).

const std = @import("std");

const HoloError = extern struct {
    code: c_int,
    message: ?[*:0]const u8,
};

const AllocFn = *const fn (?*anyopaque, usize) callconv(.c) ?*anyopaque;
const FreeFn = *const fn (?*anyopaque, ?*anyopaque) callconv(.c) void;
const ReadFileFn = *const fn (?*anyopaque, [*:0]const u8, *?[*]u8, *usize) callconv(.c) c_int;

const HoloHostApi = extern struct {
    ctx: ?*anyopaque,
    alloc: ?AllocFn,
    free: ?FreeFn,
    read_file: ?ReadFileFn,
};

const manifest =
    \\{"id":"query-text","kind":"operator","version":"0.1.0","abi":1,
    \\"capabilities":["text_search.v1"],
    \\"query_ops":["filter"]}
;

export fn holotheca_plugin_abi_version() callconv(.c) u32 {
    return 1;
}

export fn holotheca_plugin_describe() callconv(.c) [*:0]const u8 {
    return manifest;
}

fn fail(err: *HoloError, code: c_int, message: [*:0]const u8) c_int {
    err.* = .{ .code = code, .message = message };
    return code;
}

// JSON string escaping: the needle comes from the request and is echoed back,
// so it must be re-escaped before it becomes part of the response.
fn jsonEscaped(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (input) |byte| {
        switch (byte) {
            '"' => try out.appendSlice(allocator, "\\\""),
            '\\' => try out.appendSlice(allocator, "\\\\"),
            '\n' => try out.appendSlice(allocator, "\\n"),
            '\r' => try out.appendSlice(allocator, "\\r"),
            '\t' => try out.appendSlice(allocator, "\\t"),
            else => {
                if (byte < 0x20) {
                    var buffer: [6]u8 = undefined;
                    const hex = std.fmt.bufPrint(&buffer, "\\u{x:0>4}", .{byte}) catch unreachable;
                    try out.appendSlice(allocator, hex);
                } else {
                    try out.append(allocator, byte);
                }
            },
        }
    }
    return out.toOwnedSlice(allocator);
}

export fn holotheca_plugin_query(
    host: *const HoloHostApi,
    request: [*:0]const u8,
    response: *?[*:0]u8,
    err: *HoloError,
) callconv(.c) c_int {
    response.* = null;
    err.* = .{ .code = 0, .message = null };

    const allocator = std.heap.page_allocator;
    const parsed = std.json.parseFromSlice(
        std.json.Value,
        allocator,
        std.mem.span(request),
        .{},
    ) catch return fail(err, 1, "invalid JSON request");
    defer parsed.deinit();

    const root = parsed.value.object;
    const op_value = root.get("op") orelse return fail(err, 1, "missing op");
    if (!std.mem.eql(u8, op_value.string, "filter")) {
        return fail(err, 3, "unsupported op");
    }
    const text_value = root.get("text") orelse return fail(err, 1, "missing text");
    const needle_value = root.get("needle") orelse return fail(err, 1, "missing needle");
    const text = text_value.string;
    const needle = needle_value.string;

    var count: usize = 0;
    if (needle.len > 0) {
        var cursor: usize = 0;
        while (std.mem.indexOfPos(u8, text, cursor, needle)) |hit| {
            count += 1;
            cursor = hit + needle.len;
        }
    }

    const escaped_needle = jsonEscaped(allocator, needle) catch return fail(err, 4, "out of memory");
    defer allocator.free(escaped_needle);

    const out = std.fmt.allocPrint(
        allocator,
        "{{\"op\":\"filter\",\"count\":{d},\"needle\":\"{s}\"}}",
        .{ count, escaped_needle },
    ) catch return fail(err, 4, "out of memory");
    defer allocator.free(out);

    const alloc_fn = host.alloc orelse return fail(err, 4, "host alloc unavailable");
    const raw = alloc_fn(host.ctx, out.len + 1) orelse return fail(err, 4, "host alloc failed");
    const out_bytes: [*]u8 = @ptrCast(raw);
    @memcpy(out_bytes[0..out.len], out);
    out_bytes[out.len] = 0;
    response.* = @ptrCast(out_bytes);
    return 0;
}
