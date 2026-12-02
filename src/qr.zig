//! QR codes in byte mode, versions 1 to 6, drawn as SVG with the Zig logo
//! in the middle when the error correction allows it.

const std = @import("std");

pub const max_len = 106;
const max_version = 6;
const max_size = 17 + 4 * max_version;

pub const Level = enum(u2) {
    // The values are the format bits.
    medium = 0b00,
    quartile = 0b11,
    high = 0b10,
};

/// `count` blocks of `data` codewords; the last `long` of them have one more.
const Blocks = struct { count: u8, data: u8, long: u8 = 0, ec: u8 };

fn blocksFor(level: Level) [max_version]Blocks {
    return switch (level) {
        .medium => .{
            .{ .count = 1, .data = 16, .ec = 10 },
            .{ .count = 1, .data = 28, .ec = 16 },
            .{ .count = 1, .data = 44, .ec = 26 },
            .{ .count = 2, .data = 32, .ec = 18 },
            .{ .count = 2, .data = 43, .ec = 24 },
            .{ .count = 4, .data = 27, .ec = 16 },
        },
        .quartile => .{
            .{ .count = 1, .data = 13, .ec = 13 },
            .{ .count = 1, .data = 22, .ec = 22 },
            .{ .count = 2, .data = 17, .ec = 18 },
            .{ .count = 2, .data = 24, .ec = 26 },
            .{ .count = 4, .data = 15, .long = 2, .ec = 18 },
            .{ .count = 4, .data = 19, .ec = 24 },
        },
        .high => .{
            .{ .count = 1, .data = 9, .ec = 17 },
            .{ .count = 1, .data = 16, .ec = 28 },
            .{ .count = 2, .data = 13, .ec = 22 },
            .{ .count = 4, .data = 9, .ec = 16 },
            .{ .count = 4, .data = 11, .long = 2, .ec = 22 },
            .{ .count = 4, .data = 15, .ec = 28 },
        },
    };
}

fn dataCodewords(b: Blocks) usize {
    return @as(usize, b.count) * b.data + b.long;
}

pub const Code = struct {
    size: u8,
    level: Level,
    dark: [max_size][max_size]bool = @splat(@splat(false)),
    function: [max_size][max_size]bool = @splat(@splat(false)),

    fn set(c: *Code, x: usize, y: usize, dark: bool) void {
        c.dark[y][x] = dark;
        c.function[y][x] = true;
    }

    /// Covering the middle is only safe with enough error correction.
    pub fn hasLogo(c: *const Code) bool {
        return c.level != .medium;
    }

    /// The modules hidden behind the logo: an odd-sized square in the middle.
    fn logoBox(c: *const Code) struct { start: usize, len: usize } {
        if (!c.hasLogo()) return .{ .start = 0, .len = 0 };
        var len: usize = (@as(usize, c.size) * 6 + 12) / 25;
        if (len % 2 == 0) len += 1;
        return .{ .start = (c.size - len) / 2, .len = len };
    }

    fn inFinder(c: *const Code, x: usize, y: usize) bool {
        const far = c.size - 7;
        return (x < 7 and y < 7) or (x >= far and y < 7) or (x < 7 and y >= far);
    }

    pub fn writeSvg(c: *const Code, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const quiet = 4;
        const ink = "#1d2330";
        const n = @as(usize, c.size) + 2 * quiet;
        const box = c.logoBox();

        try w.print(
            "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 {d} {d}\">" ++
                "<rect width=\"{d}\" height=\"{d}\" fill=\"#fff\"/>" ++
                "<path fill=\"" ++ ink ++ "\" shape-rendering=\"crispEdges\" d=\"",
            .{ n, n, n, n },
        );
        for (0..c.size) |y| {
            for (0..c.size) |x| {
                if (!c.dark[y][x] or c.inFinder(x, y)) continue;
                if (x -% box.start < box.len and y -% box.start < box.len) continue;
                try w.print("M{d} {d}h1v1h-1z", .{ x + quiet, y + quiet });
            }
        }
        try w.writeAll("\"/>");

        for ([_][2]usize{ .{ 0, 0 }, .{ c.size - 7, 0 }, .{ 0, c.size - 7 } }) |corner| {
            const x = corner[0] + quiet;
            const y = corner[1] + quiet;
            try w.print(
                "<rect x=\"{d}.5\" y=\"{d}.5\" width=\"6\" height=\"6\" rx=\"1.6\" fill=\"none\" stroke=\"" ++ ink ++ "\"/>" ++
                    "<rect x=\"{d}\" y=\"{d}\" width=\"3\" height=\"3\" rx=\"0.8\" fill=\"" ++ ink ++ "\"/>",
                .{ x, y, x + 2, y + 2 },
            );
        }

        if (box.len > 0) {
            // The Z mark is 153 x 140; it gets a margin of 0.6 modules.
            const width = @as(f64, @floatFromInt(box.len)) - 1.2;
            const scale = width / 153.0;
            const left = @as(f64, @floatFromInt(box.start + quiet)) + 0.6;
            const top = @as(f64, @floatFromInt(box.start + quiet)) + (@as(f64, @floatFromInt(box.len)) - 140.0 * scale) / 2.0;
            try w.print("<g transform=\"translate({d:.3} {d:.3}) scale({d:.5})\">{s}</g>", .{ left, top, scale, z_mark });
        }
        try w.writeAll("</svg>\n");
    }
};

const z_mark = blk: {
    const icon = @embedFile("icon.svg");
    const start = std.mem.find(u8, icon, "<g").?;
    const end = std.mem.findLast(u8, icon, "</g>").? + "</g>".len;
    break :blk icon[start..end];
};

/// Uses the strongest error correction that fits, so the logo can be shown.
pub fn encodeBest(text: []const u8) error{TooLong}!Code {
    return encode(text, .high) catch encode(text, .quartile) catch encode(text, .medium);
}

pub fn encode(text: []const u8, level: Level) error{TooLong}!Code {
    const table = blocksFor(level);
    const bits = headerBits(text) + 8 * text.len;
    const index = for (table, 0..) |b, i| {
        if (bits <= 8 * dataCodewords(b)) break i;
    } else return error.TooLong;
    const version: u8 = @intCast(index + 1);
    const blocks = table[index];

    var data_buf: [128]u8 = undefined;
    const data = data_buf[0..dataCodewords(blocks)];
    fillData(data, text);

    var all_buf: [256]u8 = undefined;
    const all = interleave(&all_buf, data, blocks);

    var code: Code = .{ .size = 17 + 4 * version, .level = level };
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
fn interleave(out: []u8, data: []const u8, b: Blocks) []u8 {
    var ec_buf: [4][32]u8 = undefined;
    var starts: [4]usize = undefined;
    var lens: [4]usize = undefined;
    const divisor = rsDivisor(b.ec);
    var pos: usize = 0;
    for (0..b.count) |k| {
        const len = @as(usize, b.data) + @intFromBool(k >= b.count - b.long);
        starts[k] = pos;
        lens[k] = len;
        rsRemainder(data[pos..][0..len], divisor.slice(), ec_buf[k][0..b.ec]);
        pos += len;
    }

    var n: usize = 0;
    for (0..@as(usize, b.data) + 1) |i| {
        for (0..b.count) |k| {
            if (i >= lens[k]) continue;
            out[n] = data[starts[k] + i];
            n += 1;
        }
    }
    for (0..b.ec) |i| {
        for (0..b.count) |k| {
            out[n] = ec_buf[k][i];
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
    const data: u32 = @as(u32, @backingInt(c.level)) << 3 | mask;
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

test "codewords per version" {
    const totals = [_]usize{ 26, 44, 70, 100, 134, 172 };
    for ([_]Level{ .medium, .quartile, .high }) |level| {
        for (blocksFor(level), totals) |b, total| {
            try testing.expectEqual(total, dataCodewords(b) + @as(usize, b.count) * b.ec);
        }
    }
}

test "data padding" {
    var data: [16]u8 = undefined;
    fillData(&data, "ab");
    try testing.expectEqualSlices(u8, &.{ 0x40, 0x26, 0x16, 0x20, 0xEC, 0x11, 0xEC }, data[0..7]);
}

test "uneven blocks are interleaved" {
    // Version 5-Q: two blocks of 15 and two of 16 codewords.
    const b = blocksFor(.quartile)[4];
    var data: [62]u8 = undefined;
    for (&data, 0..) |*d, i| d.* = @intCast(i);
    var out: [256]u8 = undefined;
    const all = interleave(&out, &data, b);
    try testing.expectEqual(134, all.len);
    try testing.expectEqualSlices(u8, &.{ 0, 15, 30, 46, 1, 16, 31, 47 }, all[0..8]);
    // Only the long blocks have a 16th codeword.
    try testing.expectEqualSlices(u8, &.{ 45, 61 }, all[60..62]);
}

test "the smallest version that fits is used" {
    try testing.expectEqual(21, (try encode(&@as([14]u8, @splat('a')), .medium)).size);
    try testing.expectEqual(25, (try encode(&@as([15]u8, @splat('a')), .medium)).size);
    try testing.expectEqual(41, (try encode(&@as([max_len]u8, @splat('a')), .medium)).size);
    try testing.expectError(error.TooLong, encode(&@as([max_len + 1]u8, @splat('a')), .medium));
    try testing.expectError(error.TooLong, encode(&@as([59]u8, @splat('a')), .high));
    // The UTF-8 marker takes 12 more bits: 13 bytes instead of 14 fit in version 1.
    try testing.expectEqual(21, (try encode("ö" ++ @as([11]u8, @splat('a')), .medium)).size);
    try testing.expectEqual(25, (try encode("ö" ++ @as([12]u8, @splat('a')), .medium)).size);
}

test "the logo needs enough error correction" {
    const short = try encodeBest("https://example.org/?code=123456");
    try testing.expectEqual(Level.high, short.level);
    try testing.expect(short.hasLogo());
    const long = try encodeBest(&@as([max_len]u8, @splat('a')));
    try testing.expectEqual(Level.medium, long.level);
    try testing.expect(!long.hasLogo());
}

test "finder patterns and timing" {
    const c = try encodeBest("https://example.org/?code=123456");
    for ([_][2]usize{ .{ 0, 0 }, .{ c.size - 7, 0 }, .{ 0, c.size - 7 } }) |corner| {
        const x, const y = corner;
        try testing.expect(c.dark[y][x] and c.dark[y + 6][x + 6] and c.dark[y + 3][x + 3]);
        try testing.expect(!c.dark[y + 1][x + 1]);
    }
    for (8..c.size - 8) |i| try testing.expectEqual(i % 2 == 0, c.dark[6][i]);
}
