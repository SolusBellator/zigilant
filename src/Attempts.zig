//! Wrong guesses per device, against guessing passwords and codes. A device
//! is an IP address, so all phones behind one Wi-Fi count as one.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Attempts = @This();

/// Wrong guesses a device may make per minute.
pub const max_per_minute = 5;
/// Beyond this many devices, those without recent guesses are forgotten.
const max_devices = 10_000;

/// The times of the last wrong guesses, oldest first.
const Times = [max_per_minute]i64;

devices: std.StringHashMapUnmanaged(Times) = .empty,

pub fn deinit(a: *Attempts, gpa: Allocator) void {
    var keys = a.devices.keyIterator();
    while (keys.next()) |key| gpa.free(key.*);
    a.devices.deinit(gpa);
    a.* = undefined;
}

/// Longest result of `deviceOf`.
pub const max_device_len = 64;

/// The device to count an address's guesses for. An IPv6 address stands for
/// its /64 network: whoever has one can pick any of its 2^64 addresses.
pub fn deviceOf(buffer: *[max_device_len]u8, address: []const u8) []const u8 {
    const ip6 = std.Io.net.Ip6Address.parse(address, 0) catch {
        return address[0..@min(address.len, max_device_len)];
    };
    const b = ip6.bytes;
    // IPv4 in IPv6 form is still one IPv4 address.
    const v4_prefix = [_]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff };
    if (std.mem.eql(u8, b[0..12], &v4_prefix)) {
        return std.fmt.bufPrint(buffer, "{d}.{d}.{d}.{d}", .{ b[12], b[13], b[14], b[15] }) catch unreachable;
    }
    return std.fmt.bufPrint(buffer, "{x}:{x}:{x}:{x}::/64", .{
        std.mem.readInt(u16, b[0..2], .big),
        std.mem.readInt(u16, b[2..4], .big),
        std.mem.readInt(u16, b[4..6], .big),
        std.mem.readInt(u16, b[6..8], .big),
    }) catch unreachable;
}

pub fn blocked(a: *const Attempts, device: []const u8, now: i64) bool {
    const times = a.devices.get(device) orelse return false;
    return times[0] > now - 60;
}

pub fn fail(a: *Attempts, gpa: Allocator, device: []const u8, now: i64) Allocator.Error!void {
    if (a.devices.getPtr(device)) |times| {
        std.mem.copyForwards(i64, times[0 .. max_per_minute - 1], times[1..]);
        times[max_per_minute - 1] = now;
        return;
    }
    if (a.devices.count() >= max_devices) try a.forgetOld(gpa, now);

    const key = try gpa.dupe(u8, device);
    errdefer gpa.free(key);
    var times: Times = @splat(std.math.minInt(i64));
    times[max_per_minute - 1] = now;
    try a.devices.put(gpa, key, times);
}

fn forgetOld(a: *Attempts, gpa: Allocator, now: i64) Allocator.Error!void {
    var old: std.ArrayList([]const u8) = .empty;
    defer old.deinit(gpa);
    var it = a.devices.iterator();
    while (it.next()) |entry| {
        if (entry.value_ptr[max_per_minute - 1] <= now - 60) try old.append(gpa, entry.key_ptr.*);
    }
    for (old.items) |key| {
        _ = a.devices.remove(key);
        gpa.free(key);
    }
}

const testing = std.testing;

test "a device is blocked for a minute after too many wrong guesses" {
    var a: Attempts = .{};
    defer a.deinit(testing.allocator);
    const t0 = 1_800_000_000;

    for (0..max_per_minute - 1) |i| try a.fail(testing.allocator, "10.0.0.1", t0 + @as(i64, @intCast(i)));
    try testing.expect(!a.blocked("10.0.0.1", t0 + 10));
    try a.fail(testing.allocator, "10.0.0.1", t0 + 10);
    try testing.expect(a.blocked("10.0.0.1", t0 + 10));
    try testing.expect(!a.blocked("10.0.0.2", t0 + 10));

    // Free again once the oldest of the last guesses is a minute old.
    try testing.expect(a.blocked("10.0.0.1", t0 + 59));
    try testing.expect(!a.blocked("10.0.0.1", t0 + 60));
}

test "slow guessing is never blocked" {
    var a: Attempts = .{};
    defer a.deinit(testing.allocator);
    const t0 = 1_800_000_000;
    for (0..20) |i| {
        const now = t0 + @as(i64, @intCast(i)) * 15;
        try testing.expect(!a.blocked("10.0.0.1", now));
        try a.fail(testing.allocator, "10.0.0.1", now);
    }
}

test "an IPv6 network counts as one device" {
    var buffer: [max_device_len]u8 = undefined;
    try testing.expectEqualStrings("10.0.0.1", deviceOf(&buffer, "10.0.0.1"));
    try testing.expectEqualStrings("2001:db8:0:7::/64", deviceOf(&buffer, "2001:db8:0:7::1"));
    try testing.expectEqualStrings("2001:db8:0:7::/64", deviceOf(&buffer, "2001:0db8:0000:0007:abcd:1234:5678:9abc"));
    try testing.expectEqualStrings("192.0.2.4", deviceOf(&buffer, "::ffff:192.0.2.4"));
    try testing.expectEqualStrings("direct", deviceOf(&buffer, "direct"));
}

test "old devices are forgotten" {
    var a: Attempts = .{};
    defer a.deinit(testing.allocator);
    const t0 = 1_800_000_000;
    try a.fail(testing.allocator, "old", t0);
    try a.fail(testing.allocator, "recent", t0 + 100);
    try a.forgetOld(testing.allocator, t0 + 120);
    try testing.expectEqual(1, a.devices.count());
    try testing.expect(a.devices.contains("recent"));
}
