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
