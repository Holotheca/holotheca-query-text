// SPDX-License-Identifier: Apache-2.0
// Holotheca query plugin: text filter (docs/ops-v1.md `filter`).
//
// ABI and primitives come from the SDK module; the op layout below is this
// operator's own contract.

const std = @import("std");
const sdk = @import("holo_sdk");

const MAX_FIELD: u32 = 1024 * 1024;

const manifest =
    \\{"id":"query-text","kind":"operator","version":"0.1.0","abi":4,
    \\"capabilities":["text_search.v1"],
    \\"query_ops":["filter","probe","absent"]}
;

export fn holotheca_plugin_abi_version() callconv(.c) u32 {
    return sdk.abi;
}

export fn holotheca_plugin_describe() callconv(.c) [*:0]const u8 {
    return manifest;
}

/// Counts non-overlapping occurrences: after a hit the scan continues past
/// the whole needle (`cursor = hit + needle.len`).
pub fn countOccurrences(needle: []const u8, text: []const u8) u32 {
    if (needle.len == 0) return 0;
    var count: u32 = 0;
    var cursor: usize = 0;
    while (std.mem.indexOfPos(u8, text, cursor, needle)) |hit| {
        count +%= 1;
        cursor = hit + needle.len;
    }
    return count;
}

export fn holotheca_plugin_call(
    host: *const sdk.HostApi,
    call: *const sdk.Call,
    result: *sdk.Result,
    err: *sdk.ErrorInfo,
) callconv(.c) i32 {
    sdk.raw.holo_sdk_result_clear(result);
    err.* = .{ .code = 0, .message = null };
    if (call.flags != 0) {
        return sdk.fail(err, sdk.INVALID, "reserved flags must be zero");
    }
    const h = sdk.Host.init(host);

    if (call.op_id == sdk.ops.probe) {
        if (call.args_len != 0) {
            return sdk.fail(err, sdk.INVALID, "probe takes no args");
        }
        return h.writeNames(&.{"text_search.v1"}, result, err);
    }
    if (call.op_id == sdk.ops.absent) {
        if (call.args_len != 0) {
            return sdk.fail(err, sdk.INVALID, "absent takes no args");
        }
        // No declared capability is known to be unavailable here.
        return h.writeNames(&.{}, result, err);
    }
    if (call.op_id != sdk.ops.filter) {
        return sdk.fail(err, sdk.UNSUPPORTED, "unsupported op");
    }
    if (call.args == null or call.args_len < 8) {
        return sdk.fail(err, sdk.INVALID, "filter expects needle and text");
    }
    const args = call.args[0..call.args_len];
    const needle_len = sdk.readU32le(args[0..4]);
    if (needle_len > MAX_FIELD or 4 + needle_len + 4 > args.len) {
        return sdk.fail(err, sdk.INVALID, "invalid needle length");
    }
    const needle = args[4 .. 4 + needle_len];
    const text_offset = 4 + needle_len;
    const text_len = sdk.readU32le(args[text_offset .. text_offset + 4]);
    if (text_len > MAX_FIELD or text_offset + 4 + text_len != args.len) {
        return sdk.fail(err, sdk.INVALID, "invalid text length");
    }
    const text = args[text_offset + 4 ..][0..text_len];

    const rc = h.setResult(4, result, err, "host alloc failed");
    if (rc != sdk.OK) return rc;
    sdk.writeU32le(result.data[0..4], countOccurrences(needle, text));
    return sdk.OK;
}

// ---------------------------------------------------------------- tests
fn fakeAlloc(ctx: ?*anyopaque, len: usize) callconv(.c) ?*anyopaque {
    _ = ctx;
    return std.c.malloc(if (len == 0) 1 else len);
}

fn fakeFree(ctx: ?*anyopaque, ptr: ?*anyopaque) callconv(.c) void {
    _ = ctx;
    std.c.free(ptr);
}

fn testHost() sdk.HostApi {
    return .{ .ctx = null, .alloc = fakeAlloc, .free = fakeFree, .read_file = null, .read_at = null };
}

fn callWith(api: *const sdk.HostApi, op: []const u8, args: []const u8, result: *sdk.Result, err: *sdk.ErrorInfo) i32 {
    var request = sdk.Call{
        .op_id = sdk.opIdRuntime(op),
        .flags = 0,
        .args = if (args.len == 0) null else args.ptr,
        .args_len = args.len,
    };
    return holotheca_plugin_call(api, &request, result, err);
}

fn filterArgs(allocator: std.mem.Allocator, needle: []const u8, text: []const u8) ![]u8 {
    const total = 4 + needle.len + 4 + text.len;
    const buffer = try allocator.alloc(u8, total);
    sdk.writeU32le(buffer[0..4], @intCast(needle.len));
    @memcpy(buffer[4 .. 4 + needle.len], needle);
    sdk.writeU32le(buffer[4 + needle.len ..][0..4], @intCast(text.len));
    @memcpy(buffer[8 + needle.len ..][0..text.len], text);
    return buffer;
}

test "the manifest agrees with the header ABI" {
    const text = std.mem.span(holotheca_plugin_describe());
    try std.testing.expect(std.mem.indexOf(u8, text, "\"abi\":4") != null);
    try std.testing.expectEqual(@as(u32, 4), sdk.abi);
}

test "probe and absent frames" {
    var api = testHost();
    var result = sdk.Result{};
    var err = sdk.ErrorInfo{};
    try std.testing.expectEqual(sdk.OK, callWith(&api, "probe", "", &result, &err));
    defer api.free.?(api.ctx, @ptrCast(result.data));
    var names = sdk.Names.open(result.data[0..result.len]) orelse return error.BadFrame;
    try std.testing.expectEqualStrings("text_search.v1", names.next().?);

    try std.testing.expectEqual(sdk.OK, callWith(&api, "absent", "", &result, &err));
    try std.testing.expectEqual(@as(u32, 0), sdk.readU32le(result.data[0..4]));
}

test "filter counts occurrences and ignores overlaps past a hit" {
    var api = testHost();
    var result = sdk.Result{};
    var err = sdk.ErrorInfo{};
    const allocator = std.testing.allocator;

    const args = try filterArgs(allocator, "abc", "abcabc");
    defer allocator.free(args);
    try std.testing.expectEqual(sdk.OK, callWith(&api, "filter", args, &result, &err));
    defer api.free.?(api.ctx, @ptrCast(result.data));
    try std.testing.expectEqual(@as(u32, 2), sdk.readU32le(result.data[0..4]));

    // "aaa" with needle "aa": one non-overlapping hit (the scan resumes after it).
    const overlapping = try filterArgs(allocator, "aa", "aaa");
    defer allocator.free(overlapping);
    try std.testing.expectEqual(sdk.OK, callWith(&api, "filter", overlapping, &result, &err));
    try std.testing.expectEqual(@as(u32, 1), sdk.readU32le(result.data[0..4]));

    // An empty needle is not an error; it counts zero.
    const empty = try filterArgs(allocator, "", "abc");
    defer allocator.free(empty);
    try std.testing.expectEqual(sdk.OK, callWith(&api, "filter", empty, &result, &err));
    try std.testing.expectEqual(@as(u32, 0), sdk.readU32le(result.data[0..4]));
}

test "filter rejects length mismatches and oversized fields" {
    var api = testHost();
    var result = sdk.Result{};
    var err = sdk.ErrorInfo{};
    const allocator = std.testing.allocator;

    const good = try filterArgs(allocator, "abc", "abc");
    defer allocator.free(good);
    // Declared needle longer than the buffer.
    const bad_needle = try allocator.dupe(u8, good);
    defer allocator.free(bad_needle);
    sdk.writeU32le(bad_needle[0..4], 99);
    try std.testing.expectEqual(sdk.INVALID, callWith(&api, "filter", bad_needle, &result, &err));
    try std.testing.expectEqualStrings("invalid needle length", std.mem.span(err.message.?));

    // Text length that does not add up to the argument length.
    const bad_text = try allocator.dupe(u8, good);
    defer allocator.free(bad_text);
    sdk.writeU32le(bad_text[7..11], 1);
    try std.testing.expectEqual(sdk.INVALID, callWith(&api, "filter", bad_text, &result, &err));
    try std.testing.expectEqualStrings("invalid text length", std.mem.span(err.message.?));

    // A field over the 1 MiB cap is refused before any allocation.
    const huge = try allocator.alloc(u8, 4 + 1 + 4);
    defer allocator.free(huge);
    sdk.writeU32le(huge[0..4], 1024 * 1024 + 1);
    try std.testing.expectEqual(sdk.INVALID, callWith(&api, "filter", huge, &result, &err));

    try std.testing.expectEqual(sdk.INVALID, callWith(&api, "filter", &[_]u8{ 0, 0 }, &result, &err));
    try std.testing.expectEqualStrings("filter expects needle and text", std.mem.span(err.message.?));
    try std.testing.expectEqual(sdk.UNSUPPORTED, callWith(&api, "get_page", "", &result, &err));
}

test "a field exactly at the 1 MiB bound is accepted" {
    var api = testHost();
    var result = sdk.Result{};
    var err = sdk.ErrorInfo{};
    const allocator = std.testing.allocator;
    const bound: usize = 1024 * 1024;
    const args = try allocator.alloc(u8, 4 + 1 + 4 + bound);
    defer allocator.free(args);
    sdk.writeU32le(args[0..4], 1);
    args[4] = 'a';
    sdk.writeU32le(args[5..9], @intCast(bound));
    @memset(args[9 .. 9 + bound], 'a');
    try std.testing.expectEqual(sdk.OK, callWith(&api, "filter", args, &result, &err));
    defer api.free.?(api.ctx, @ptrCast(result.data));
    try std.testing.expectEqual(@as(u32, @intCast(bound)), sdk.readU32le(result.data[0..4]));
}

test "countOccurrences matches a byte scan" {
    const cases = [_]struct { needle: []const u8, text: []const u8, want: u32 }{
        .{ .needle = "a", .text = "aaaa", .want = 4 },
        .{ .needle = "aa", .text = "aaaa", .want = 2 },
        .{ .needle = "ab", .text = "ababab", .want = 3 },
        .{ .needle = "abc", .text = "xabcx", .want = 1 },
        .{ .needle = "zzz", .text = "abc", .want = 0 },
        .{ .needle = "", .text = "abc", .want = 0 },
        .{ .needle = "国", .text = "中国中国", .want = 2 },
    };
    for (cases) |case| {
        try std.testing.expectEqual(case.want, countOccurrences(case.needle, case.text));
    }
}
