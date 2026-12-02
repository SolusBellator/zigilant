//! QR codes in byte mode with error correction level M, versions 1 to 6.
//! That is enough for a link of up to 106 bytes.

const std = @import("std");

pub const max_len = 106;
const max_version = 6;
const max_size = 17 + 4 * max_version;

/// Error correction level M, all blocks of a version have the same size.
const Version = struct { blocks: u8, data: u8, ec: u8 };
const versions = [max_version]Version{
    .{ .blocks = 1, .data = 16, .ec = 10 },
    .{ .blocks = 1, .data = 28, .ec = 16 },
    .{ .blocks = 1, .data = 44, .ec = 26 },
    .{ .blocks = 2, .data = 32, .ec = 18 },
    .{ .blocks = 2, .data = 43, .ec = 24 },
    .{ .blocks = 4, .data = 27, .ec = 16 },
};

pub const Code = struct {
    size: u8,
    dark: [max_size][max_size]bool = @splat(@splat(false)),
    function: [max_size][max_size]bool = @splat(@splat(false)),

    fn set(c: *Code, x: usize, y: usize, dark: bool) void {
        c.dark[y][x] = dark;
        c.function[y][x] = true;
    }

    pub fn writeSvg(c: *const Code, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const quiet = 4;
        const n = @as(usize, c.size) + 2 * quiet;
        try w.print(
            \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {d} {d}" shape-rendering="crispEdges">
        ++ "<path fill=\"#fff\" d=\"M0 0h{d}v{d}H0z\"/><path fill=\"#000\" d=\"", .{ n, n, n, n });
        for (0..c.size) |y| {
            for (0..c.size) |x| {
                if (c.dark[y][x]) try w.print("M{d} {d}h1v1h-1z", .{ x + quiet, y + quiet });
            }
        }
        try w.writeAll("\"/></svg>\n");
    }
};

pub fn encode(text: []const u8) error{TooLong}!Code {
    const bits = headerBits(text) + 8 * text.len;
    const index = for (versions, 0..) |v, i| {
        if (bits <= 8 * @as(usize, v.blocks) * v.data) break i;
    } else return error.TooLong;
    const version: u8 = @intCast(index + 1);
    const v = versions[index];

    var data_buf: [max_version * 32]u8 = undefined;
    const data = data_buf[0 .. @as(usize, v.blocks) * v.data];
    fillData(data, text);

    var all_buf: [256]u8 = undefined;
    const all = interleave(&all_buf, data, v);

    var code: Code = .{ .size = 17 + 4 * version };
    drawFunctionPatterns(&code, version);
    drawCodewords(&code, all);

    var best: Code = undefined;
    var best_penalty: u32 = std.math.maxInt(u32);
    for (0..8) |mask| {
        var candidate = code;
        applyMask(&candidate, @intCast(mask));
        drawFormatBits(&candidate, @intCast(mask));
        const p = penalty(&candidate);
        if (p < best_penalty) {
            best = candidate;
            best_penalty = p;
        }
    }
    return best;
}

/// Readers guess the character set of non-ASCII text unless it is marked
/// as UTF-8 (ECI 26).
fn isAscii(text: []const u8) bool {
    for (text) |c| {
        if (c >= 0x80) return false;
    }
    return true;
}

fn headerBits(text: []const u8) usize {
    const eci: usize = if (isAscii(text)) 0 else 12;
    return eci + 4 + 8;
}

/// Mode, length, the bytes, terminator and padding.
fn fillData(data: []u8, text: []const u8) void {
    var bits: BitWriter = .{ .out = data };
    if (!isAscii(text)) {
        bits.write(0b0111, 4);
        bits.write(26, 8);
    }
    bits.write(0b0100, 4);
    bits.write(@intCast(text.len), 8);
    for (text) |byte| bits.write(byte, 8);
    bits.write(0, @min(4, data.len * 8 - bits.len));
    bits.len = std.mem.alignForward(usize, bits.len, 8);
    var pad: u8 = 0xEC;
    while (bits.len < data.len * 8) : (pad ^= 0xEC ^ 0x11) bits.write(pad, 8);
}

const BitWriter = struct {
    out: []u8,
    len: usize = 0,

    fn write(b: *BitWriter, value: u32, count: usize) void {
        var i = count;
        while (i > 0) {
            i -= 1;
            const byte = b.len / 8;
            const shift: u3 = @intCast(7 - b.len % 8);
            if (b.len % 8 == 0) b.out[byte] = 0;
            b.out[byte] |= @as(u8, @intCast((value >> @intCast(i)) & 1)) << shift;
            b.len += 1;
        }
    }
};

/// Splits the data into blocks, adds error correction and interleaves them.
fn interleave(out: []u8, data: []const u8, v: Version) []u8 {
    var ec_buf: [4][32]u8 = undefined;
    const divisor = rsDivisor(v.ec);
    for (0..v.blocks) |b| {
        rsRemainder(data[b * v.data ..][0..v.data], divisor.slice(), ec_buf[b][0..v.ec]);
    }
    var n: usize = 0;
    for (0..v.data) |i| {
        for (0..v.blocks) |b| {
            out[n] = data[b * v.data + i];
            n += 1;
        }
    }
    for (0..v.ec) |i| {
        for (0..v.blocks) |b| {
            out[n] = ec_buf[b][i];
            n += 1;
        }
    }
    return out[0..n];
}

/// Multiplication in GF(2^8) modulo x^8 + x^4 + x^3 + x^2 + 1.
fn gfMul(x: u8, y: u8) u8 {
    var z: u16 = 0;
    var i: u4 = 8;
    while (i > 0) {
        i -= 1;
        z = (z << 1) ^ ((z >> 7) * 0x11D);
        z ^= ((y >> @intCast(i)) & 1) * @as(u16, x);
    }
    return @intCast(z);
}

const Divisor = struct {
    coefficients: [32]u8,
    len: usize,

    fn slice(d: *const Divisor) []const u8 {
        return d.coefficients[0..d.len];
    }
};

/// The generator polynomial without its leading 1.
fn rsDivisor(degree: usize) Divisor {
    var d: Divisor = .{ .coefficients = @splat(0), .len = degree };
    const c = d.coefficients[0..degree];
    c[degree - 1] = 1;
    var root: u8 = 1;
    for (0..degree) |_| {
        for (0..degree) |j| {
            c[j] = gfMul(c[j], root);
            if (j + 1 < degree) c[j] ^= c[j + 1];
        }
        root = gfMul(root, 0x02);
    }
    return d;
}

fn rsRemainder(data: []const u8, divisor: []const u8, out: []u8) void {
    @memset(out, 0);
    for (data) |byte| {
        const factor = byte ^ out[0];
        std.mem.copyForwards(u8, out[0 .. out.len - 1], out[1..]);
        out[out.len - 1] = 0;
        for (out, divisor) |*o, d| o.* ^= gfMul(d, factor);
    }
}

fn drawFunctionPatterns(c: *Code, version: u8) void {
    const size = c.size;
    for (0..size) |i| {
        c.set(6, i, i % 2 == 0);
        c.set(i, 6, i % 2 == 0);
    }
    drawFinder(c, 3, 3);
    drawFinder(c, size - 4, 3);
    drawFinder(c, 3, size - 4);
    if (version >= 2) {
        const pos = 4 * @as(usize, version) + 10;
        drawAlignment(c, pos, pos);
    }
    // Reserves the format areas and sets the dark module.
    drawFormatBits(c, 0);
}

fn drawFinder(c: *Code, cx: usize, cy: usize) void {
    var dy: isize = -4;
    while (dy <= 4) : (dy += 1) {
        var dx: isize = -4;
        while (dx <= 4) : (dx += 1) {
            const x = @as(isize, @intCast(cx)) + dx;
            const y = @as(isize, @intCast(cy)) + dy;
            if (x < 0 or y < 0 or x >= c.size or y >= c.size) continue;
            const dist = @max(@abs(dx), @abs(dy));
            c.set(@intCast(x), @intCast(y), dist != 2 and dist != 4);
        }
    }
}

fn drawAlignment(c: *Code, cx: usize, cy: usize) void {
    for (0..5) |dy| {
        for (0..5) |dx| {
            const dist = @max(@abs(@as(isize, @intCast(dx)) - 2), @abs(@as(isize, @intCast(dy)) - 2));
            c.set(cx + dx - 2, cy + dy - 2, dist != 1);
        }
    }
}

fn drawFormatBits(c: *Code, mask: u3) void {
    // Level M is 0b00.
    const data: u32 = mask;
    var rem = data;
    for (0..10) |_| rem = (rem << 1) ^ ((rem >> 9) * 0x537);
    const bits = (data << 10 | rem) ^ 0x5412;
    const bit = struct {
        fn get(b: u32, i: usize) bool {
            return (b >> @intCast(i)) & 1 != 0;
        }
    }.get;

    const size = c.size;
    for (0..6) |i| c.set(8, i, bit(bits, i));
    c.set(8, 7, bit(bits, 6));
    c.set(8, 8, bit(bits, 7));
    c.set(7, 8, bit(bits, 8));
    for (9..15) |i| c.set(14 - i, 8, bit(bits, i));

    for (0..8) |i| c.set(size - 1 - i, 8, bit(bits, i));
    for (8..15) |i| c.set(8, size - 15 + i, bit(bits, i));
    c.set(8, size - 8, true);
}

/// Zigzags up and down in pairs of columns from the bottom right corner.
fn drawCodewords(c: *Code, data: []const u8) void {
    const size: usize = c.size;
    var i: usize = 0;
    var right: usize = size - 1;
    while (right >= 1) {
        if (right == 6) right = 5;
        for (0..size) |vert| {
            for (0..2) |j| {
                const x = right - j;
                const upward = (right + 1) & 2 == 0;
                const y = if (upward) size - 1 - vert else vert;
                if (!c.function[y][x] and i < data.len * 8) {
                    c.dark[y][x] = (data[i / 8] >> @intCast(7 - i % 8)) & 1 != 0;
                    i += 1;
                }
            }
        }
        if (right < 2) break;
        right -= 2;
    }
}

fn applyMask(c: *Code, mask: u3) void {
    for (0..c.size) |y| {
        for (0..c.size) |x| {
            if (c.function[y][x]) continue;
            const invert = switch (mask) {
                0 => (x + y) % 2 == 0,
                1 => y % 2 == 0,
                2 => x % 3 == 0,
                3 => (x + y) % 3 == 0,
                4 => (x / 3 + y / 2) % 2 == 0,
                5 => x * y % 2 + x * y % 3 == 0,
                6 => (x * y % 2 + x * y % 3) % 2 == 0,
                7 => ((x + y) % 2 + x * y % 3) % 2 == 0,
            };
            c.dark[y][x] = c.dark[y][x] != invert;
        }
    }
}

/// The penalty rules of the standard, used to pick the mask.
fn penalty(c: *const Code) u32 {
    const size: usize = c.size;
    var result: u32 = 0;
    var dark: u32 = 0;

    for (0..2) |dir| {
        for (0..size) |a| {
            var run: u32 = 0;
            var prev = false;
            for (0..size) |b| {
                const m = if (dir == 0) c.dark[a][b] else c.dark[b][a];
                if (b > 0 and m == prev) {
                    run += 1;
                } else {
                    if (run >= 5) result += run - 2;
                    run = 1;
                }
                prev = m;
            }
            if (run >= 5) result += run - 2;

            var start: isize = -4;
            while (start < @as(isize, @intCast(size))) : (start += 1) {
                if (matches(c, dir, a, start, &.{ 1, 0, 1, 1, 1, 0, 1, 0, 0, 0, 0 }) or
                    matches(c, dir, a, start, &.{ 0, 0, 0, 0, 1, 0, 1, 1, 1, 0, 1 }))
                {
                    result += 40;
                }
            }
        }
    }

    for (0..size) |y| {
        for (0..size) |x| {
            dark += @intFromBool(c.dark[y][x]);
            if (x + 1 < size and y + 1 < size) {
                const m = c.dark[y][x];
                if (c.dark[y][x + 1] == m and c.dark[y + 1][x] == m and c.dark[y + 1][x + 1] == m) result += 3;
            }
        }
    }

    const percent = dark * 100 / (size * size);
    const off = if (percent > 50) percent - 50 else 50 - percent;
    result += @intCast(off / 5 * 10);
    return result;
}

/// Modules outside the code count as light.
fn matches(c: *const Code, dir: usize, line: usize, start: isize, pattern: []const u1) bool {
    for (pattern, 0..) |want, k| {
        const pos = start + @as(isize, @intCast(k));
        const m = if (pos < 0 or pos >= c.size)
            false
        else if (dir == 0)
            c.dark[line][@intCast(pos)]
        else
            c.dark[@intCast(pos)][line];
        if (m != (want == 1)) return false;
    }
    return true;
}

const testing = std.testing;

test "Reed-Solomon matches the 1-M example of the standard" {
    // "HELLO WORLD" in alphanumeric mode, from ISO/IEC 18004 Annex I.
    const data = [_]u8{ 32, 91, 11, 120, 209, 114, 220, 77, 67, 64, 236, 17, 236, 17, 236, 17 };
    var ec: [10]u8 = undefined;
    const divisor = rsDivisor(10);
    rsRemainder(&data, divisor.slice(), &ec);
    try testing.expectEqualSlices(u8, &.{ 196, 35, 39, 119, 235, 215, 231, 226, 93, 23 }, &ec);
}

test "data padding" {
    var data: [16]u8 = undefined;
    fillData(&data, "ab");
    try testing.expectEqualSlices(u8, &.{ 0x40, 0x26, 0x16, 0x20, 0xEC, 0x11, 0xEC }, data[0..7]);
}

test "the smallest version that fits is used" {
    try testing.expectEqual(21, (try encode(&@as([14]u8, @splat('a')))).size);
    try testing.expectEqual(25, (try encode(&@as([15]u8, @splat('a')))).size);
    try testing.expectEqual(41, (try encode(&@as([max_len]u8, @splat('a')))).size);
    try testing.expectError(error.TooLong, encode(&@as([max_len + 1]u8, @splat('a'))));
    // The UTF-8 marker takes 12 more bits: 13 bytes instead of 14 fit in version 1.
    try testing.expectEqual(21, (try encode("ö" ++ @as([11]u8, @splat('a')))).size);
    try testing.expectEqual(25, (try encode("ö" ++ @as([12]u8, @splat('a')))).size);
}

test "finder patterns and timing" {
    const c = try encode("https://example.org/?code=123456");
    for ([_][2]usize{ .{ 0, 0 }, .{ c.size - 7, 0 }, .{ 0, c.size - 7 } }) |corner| {
        const x, const y = corner;
        try testing.expect(c.dark[y][x] and c.dark[y + 6][x + 6] and c.dark[y + 3][x + 3]);
        try testing.expect(!c.dark[y + 1][x + 1]);
    }
    for (8..c.size - 8) |i| try testing.expectEqual(i % 2 == 0, c.dark[6][i]);
}
